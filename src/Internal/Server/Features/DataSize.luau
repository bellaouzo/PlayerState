--!strict

local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")

local Signal = require(script.Parent.Parent.Parent.Parent.Replica.Signal) :: any

local DEFAULT_WARNING_BYTES = 3_000_000
local DATASTORE_LIMIT_BYTES = 4_194_304
local SESSION_CLEANUP_DELAY = 60

type Session = {
	profile: any,
	warned: boolean,
	connections: {any},
}

local DataSize = {}

local function ResolveThreshold(config: any): number?
	local value = if type(config) == "table" then config.DataSizeWarningBytes else nil
	if value == nil then
		return DEFAULT_WARNING_BYTES
	end

	if value == false or value == 0 then
		return nil
	end

	if type(value) == "number" and value > 0 and value == value then
		return value
	end

	warn(`[PlayerState] Server.DataSizeWarningBytes must be a positive number, 0 or false. Using the default of {DEFAULT_WARNING_BYTES}.`)
	return DEFAULT_WARNING_BYTES
end

local function Release(session: Session): ()
	local connections = session.connections
	session.connections = {}
	for _, connection in connections do
		pcall(function()
			connection:Disconnect()
		end)
	end
end

function DataSize.Install(PlayerState: any, internals: any): ()
	local DataUtils = internals.DataUtils
	local runtimeRoots: {string} = if type(internals.RuntimeRoots) == "table" then internals.RuntimeRoots else {}
	local threshold = ResolveThreshold(internals.Config)

	local hasNestedRuntimeRoots = false
	for _, root in runtimeRoots do
		if type(root) == "string" and string.find(root, ".", 1, true) then
			hasNestedRuntimeRoots = true
			break
		end
	end

	local function BuildSavedView(data: {[any]: any}): any
		if hasNestedRuntimeRoots then
			return DataUtils.CloneWithoutRoots(data, runtimeRoots)
		end

		local view: {[any]: any} = {}
		for key, value in data do
			view[key] = value
		end

		for _, root in runtimeRoots do
			view[root] = nil
		end

		return view
	end

	local function Measure(data: any): number?
		if type(data) ~= "table" then
			return nil
		end

		local ok, encoded = pcall(function(): string
			return HttpService:JSONEncode(BuildSavedView(data))
		end)

		if ok and type(encoded) == "string" then
			return #encoded
		end

		return nil
	end

	local DataSizeWarning = Signal.New()
	local sessions: {[Player]: Session} = {}

	local function Check(player: Player, session: Session, limit: number): ()
		if session.warned or sessions[player] ~= session then
			return
		end

		local size = Measure(session.profile.Data)
		if size == nil or size < limit then
			return
		end

		session.warned = true
		Release(session)

		warn(`[PlayerState] {player.Name}'s saved data is about {size} bytes, over the {limit} byte warning threshold (the DataStore limit is {DATASTORE_LIMIT_BYTES} bytes)`)
		DataSizeWarning:Fire(player, size, limit)
	end

	local function Attach(player: Player): ()
		if threshold == nil or not PlayerState.IsPlayerDataReady(player) then
			return
		end
		local limit: number = threshold

		local profile = PlayerState.GetProfile(player)
		if not profile then
			return
		end

		local existing = sessions[player]
		if existing ~= nil then
			if existing.profile == profile then
				return
			end
			Release(existing)
		end

		local session: Session = {
			profile = profile,
			warned = false,
			connections = {},
		}
		sessions[player] = session

		local onSave = profile.OnSave
		if type(onSave) == "table" and onSave.Connect then
			table.insert(session.connections, onSave:Connect(function()
				Check(player, session, limit)
			end))
		end

		local onSessionEnd = profile.OnSessionEnd
		if type(onSessionEnd) == "table" and onSessionEnd.Connect then
			table.insert(session.connections, onSessionEnd:Connect(function()
				task.defer(function()
					if sessions[player] == session then
						sessions[player] = nil
					end
					Release(session)
				end)
			end))
		end

		task.defer(Check, player, session, limit)
	end

	PlayerState.DataSizeWarning = DataSizeWarning

	PlayerState.GetDataSize = function(player: Player): number?
		if not PlayerState.IsPlayerDataReady(player) then
			return nil
		end

		local profile = PlayerState.GetProfile(player)
		if not profile then
			return nil
		end

		return Measure(profile.Data)
	end

	if threshold == nil then
		return
	end

	PlayerState.ProfileLoaded:Connect(function(player: Player)
		Attach(player)
	end)

	Players.PlayerRemoving:Connect(function(player: Player)
		local session = sessions[player]
		if session == nil then
			return
		end

		task.delay(SESSION_CLEANUP_DELAY, function()
			if sessions[player] == session then
				sessions[player] = nil
			end
			Release(session)
		end)
	end)

	for _, player in Players:GetPlayers() do
		Attach(player)
	end
end

return DataSize
