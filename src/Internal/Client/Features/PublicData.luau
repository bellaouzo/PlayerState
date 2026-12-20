--!strict

local Players = game:GetService("Players")

local Utils = require(script.Parent.Parent.Parent.Shared.Utils)
local CreatePathCache = require(script.Parent.Parent.Parent.Shared.PathCache)
local ListenerRegistry = require(script.Parent.Parent.Parent.Shared.ListenerRegistry)
local Signal = require(script.Parent.Parent.Parent.Parent.Replica.Signal)

export type Connection = {
	Connected: boolean,
	Disconnect: (self: Connection) -> (),
}

export type Callback = (newValue: any, oldValue: any, info: any) -> ()

type Watcher = {
	pathKeys: {string},
	callback: Callback,
}

type Entry = {
	registry: ListenerRegistry.Registry,
	watchers: {[Connection]: Watcher},
}

local TOKEN_NAME = "PlayerStatePublic"
local ROOT_PATH = "."

local PublicData = {}

PublicData.TokenName = TOKEN_NAME

local function LookupKey(container: {[any]: any}, key: string): any
	local value = container[key]
	if value == nil then
		local numericKey = tonumber(key)
		if numericKey ~= nil then
			value = container[numericKey]
		end
	end
	return value
end

function PublicData.HasPublicRoots(publicRoots: any): boolean
	if typeof(publicRoots) ~= "table" then
		return false
	end

	for _, root in publicRoots do
		if typeof(root) == "string" and root ~= "" and not string.find(root, ".", 1, true) then
			return true
		end
	end

	return false
end

function PublicData.ResolveUserId(playerOrUserId: any): number?
	if typeof(playerOrUserId) == "Instance" then
		if playerOrUserId:IsA("Player") then
			return (playerOrUserId :: Player).UserId
		end
		return nil
	end

	if typeof(playerOrUserId) == "number" and playerOrUserId == playerOrUserId and playerOrUserId % 1 == 0 then
		return playerOrUserId
	end

	return nil
end

function PublicData.ReadPath(data: any, pathKeys: {string}): any
	if typeof(data) ~= "table" then
		return nil
	end

	local keyCount = #pathKeys
	if keyCount == 0 then
		return data
	end

	if keyCount == 1 then
		return data[pathKeys[1]]
	end

	local current = data
	for _, key in pathKeys do
		if typeof(current) ~= "table" then
			return nil
		end
		current = LookupKey(current, key)
		if current == nil then
			return nil
		end
	end

	return current
end

function PublicData.Install(PlayerState: any, internals: any): ()
	local config = internals.Config
	local serverConfig = if typeof(config) == "table" then config.Server else nil
	local clientConfig = if typeof(config) == "table" and typeof(config.Client) == "table" then config.Client else {}
	local enabled = PublicData.HasPublicRoots(if typeof(serverConfig) == "table" then serverConfig.PublicRoots else nil)
	local autoCloneTables = clientConfig.AutoCloneTables == true
	local pathCache = CreatePathCache(if typeof(clientConfig.MaxPathCacheSize) == "number" then clientConfig.MaxPathCacheSize else 1000)

	local publicDataAdded = Signal.New()
	PlayerState.PublicDataAdded = publicDataAdded

	local replicasByUserId: {[number]: any} = {}
	local lastDataByUserId: {[number]: any} = {}
	local entries: {[number]: Entry} = {}
	local pendingAdded: {[number]: boolean} = {}
	local warnedDisabled = false

	local function CloneIfTable(value: any): any
		if autoCloneTables and typeof(value) == "table" then
			return Utils.DeepClone(value)
		end
		return value
	end

	local function WarnDisabled(apiName: string): ()
		if warnedDisabled then
			return
		end
		warnedDisabled = true
		warn(`[PlayerState] {apiName} needs Server.PublicRoots in PlayerStateConfig. Public data is off, so it returns nil.`)
	end

	local function ResolveUserIdOrWarn(playerOrUserId: any, apiName: string): number?
		local userId = PublicData.ResolveUserId(playerOrUserId)
		if userId == nil then
			warn(`[PlayerState] {apiName} expects a Player or a UserId number`)
		end
		return userId
	end

	local function GetActiveReplica(userId: number): any
		local replica = replicasByUserId[userId]
		if replica ~= nil and replica:IsActive() then
			return replica
		end
		return nil
	end

	local function PathKeysFor(pathOrKey: string): {string}
		if pathOrKey == ROOT_PATH then
			return {}
		end
		return pathCache.GetPathKeys(pathOrKey)
	end

	local function NotifyWatchers(entry: Entry, newData: any, oldData: any): ()
		local snapshot: {Watcher} = {}
		for _, watcher in entry.watchers do
			table.insert(snapshot, watcher)
		end

		for _, watcher in snapshot do
			local newValue = PublicData.ReadPath(newData, watcher.pathKeys)
			local oldValue = if oldData ~= nil then PublicData.ReadPath(oldData, watcher.pathKeys) else nil
			if newValue ~= oldValue or typeof(newValue) == "table" or typeof(oldValue) == "table" then
				task.spawn(watcher.callback, CloneIfTable(newValue), CloneIfTable(oldValue), {action = "Set", path = table.clone(watcher.pathKeys)})
			end
		end
	end

	local function RemoveEntry(userId: number, entry: Entry): ()
		if entries[userId] ~= entry then
			return
		end
		entries[userId] = nil
		for connection in entry.watchers do
			connection.Connected = false
		end
		table.clear(entry.watchers)
		entry.registry:Clear()
	end

	local function GetEntry(userId: number): Entry
		local existing = entries[userId]
		if existing then
			return existing
		end

		local entry: Entry = {
			registry = ListenerRegistry.new({
				getPathKeys = PathKeysFor,
				readValue = function(pathKeys: {string}, _pathOrKey: string): any
					local replica = GetActiveReplica(userId)
					if replica == nil then
						return nil
					end
					return CloneIfTable(PublicData.ReadPath(replica.Data, pathKeys))
				end,
			}),
			watchers = {},
		}
		entries[userId] = entry

		local replica = GetActiveReplica(userId)
		if replica ~= nil then
			entry.registry:Bind(replica)
		end

		return entry
	end

	local function FireAdded(userId: number): ()
		local player = Players:GetPlayerByUserId(userId)
		if player then
			pendingAdded[userId] = nil
			publicDataAdded:Fire(player)
		else
			pendingAdded[userId] = true
		end
	end

	local function OnPublicReplica(replica: any): ()
		if not replica:IsActive() then
			return
		end

		local tags = replica.Tags
		local userId = if typeof(tags) == "table" then tags.UserId else nil
		if typeof(userId) ~= "number" then
			return
		end

		local previous = replicasByUserId[userId]
		local oldData = if previous ~= nil and previous ~= replica then previous.Data else lastDataByUserId[userId]

		replicasByUserId[userId] = replica
		lastDataByUserId[userId] = nil

		replica.Maid:Add(function()
			if replicasByUserId[userId] ~= replica then
				return
			end
			replicasByUserId[userId] = nil
			if Players:GetPlayerByUserId(userId) then
				lastDataByUserId[userId] = replica.Data
			end
			local entry = entries[userId]
			if entry then
				entry.registry:Unbind()
			end
		end)

		local entry = entries[userId]
		if entry then
			entry.registry:Bind(replica)
			NotifyWatchers(entry, replica.Data, oldData)
		end

		FireAdded(userId)
	end

	function PlayerState.GetPublic(player: Player | number, path: string): any
		if not enabled then
			WarnDisabled("GetPublic")
			return nil
		end

		local userId = ResolveUserIdOrWarn(player, "GetPublic")
		if userId == nil then
			return nil
		end

		if type(path) ~= "string" then
			warn("[PlayerState] GetPublic path must be a string")
			return nil
		end

		local replica = GetActiveReplica(userId)
		if replica == nil then
			return nil
		end

		return CloneIfTable(PublicData.ReadPath(replica.Data, PathKeysFor(path)))
	end

	function PlayerState.GetPublicAll(player: Player | number): {[string]: any}?
		if not enabled then
			WarnDisabled("GetPublicAll")
			return nil
		end

		local userId = ResolveUserIdOrWarn(player, "GetPublicAll")
		if userId == nil then
			return nil
		end

		local replica = GetActiveReplica(userId)
		if replica == nil then
			return nil
		end

		return Utils.DeepClone(replica.Data)
	end

	function PlayerState.OnPublicChanged(player: Player | number, pathOrKey: string, callback: Callback): Connection?
		if not enabled then
			WarnDisabled("OnPublicChanged")
			return nil
		end

		local userId = ResolveUserIdOrWarn(player, "OnPublicChanged")
		if userId == nil then
			return nil
		end

		if typeof(player) == "Instance" and (player :: Player).Parent ~= Players then
			warn("[PlayerState] OnPublicChanged was called for a player who is not in the game")
			return nil
		end

		if type(pathOrKey) ~= "string" then
			warn("[PlayerState] OnPublicChanged pathOrKey must be a string")
			return nil
		end

		if type(callback) ~= "function" then
			warn("[PlayerState] OnPublicChanged callback must be a function")
			return nil
		end

		local entry = GetEntry(userId)
		local inner = entry.registry:Connect(pathOrKey, callback)

		local connection = {} :: Connection
		connection.Connected = true

		function connection.Disconnect(_self: Connection): ()
			if not connection.Connected then
				return
			end
			connection.Connected = false
			inner:Disconnect()
			entry.watchers[connection] = nil
			if next(entry.watchers) == nil then
				RemoveEntry(userId, entry)
			end
		end

		entry.watchers[connection] = {
			pathKeys = table.clone(PathKeysFor(pathOrKey)),
			callback = callback,
		}

		return connection
	end

	if not enabled then
		return
	end

	internals.ReplicaClient.OnNew(TOKEN_NAME, OnPublicReplica)

	Players.PlayerAdded:Connect(function(player: Player)
		local userId = player.UserId
		if pendingAdded[userId] then
			pendingAdded[userId] = nil
			if GetActiveReplica(userId) ~= nil then
				publicDataAdded:Fire(player)
			end
		end
	end)

	Players.PlayerRemoving:Connect(function(player: Player)
		local userId = player.UserId
		pendingAdded[userId] = nil
		lastDataByUserId[userId] = nil
		local entry = entries[userId]
		if entry then
			RemoveEntry(userId, entry)
		end
	end)
end

return PublicData
