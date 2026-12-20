--!strict

local Players = game:GetService("Players")

local ReplicaServer = require(script.Parent.Parent.Parent.Parent.Replica.ReplicaServer)
local Utils = require(script.Parent.Parent.Parent.Shared.Utils)

export type MirrorHandle = {
	Disconnect: (self: MirrorHandle) -> (),
}

type PlayerBinding = {
	source: any,
	replica: any,
	handle: MirrorHandle,
	profileData: any,
}

local TOKEN_NAME = "PlayerStatePublic"

local EXCLUDED_ROOTS: {[string]: string} = {
	leaderstats = "leaderstats is a display mapping, not player data",
}

local PublicData = {}

PublicData.TokenName = TOKEN_NAME

local CloneValue = Utils.CloneIfTable

local function TopLevelRoot(path: string): string
	local dotIndex = string.find(path, ".", 1, true)
	if dotIndex then
		return string.sub(path, 1, dotIndex - 1)
	end

	return path
end

function PublicData.ResolveRoots(publicRoots: any, serverOnlyRoots: {string}?): ({string}, {string})
	local resolved: {string} = {}
	local warnings: {string} = {}

	if publicRoots == nil then
		return resolved, warnings
	end

	if typeof(publicRoots) ~= "table" then
		table.insert(warnings, `Server.PublicRoots must be a list of top-level data keys, got {typeof(publicRoots)}. Public data is off.`)
		return resolved, warnings
	end

	local blocked: {[string]: boolean} = {}
	if typeof(serverOnlyRoots) == "table" then
		for _, root in serverOnlyRoots do
			if typeof(root) == "string" and root ~= "" then
				blocked[TopLevelRoot(root)] = true
			end
		end
	end

	local seen: {[string]: boolean} = {}

	for _, root in publicRoots do
		if typeof(root) ~= "string" or root == "" then
			table.insert(warnings, `Server.PublicRoots entry {tostring(root)} is not a non-empty string and is ignored.`)
		elseif string.find(root, ".", 1, true) then
			table.insert(warnings, `Server.PublicRoots entry "{root}" is ignored. Only top-level keys can be public; use "{TopLevelRoot(root)}" to publish that whole root.`)
		elseif EXCLUDED_ROOTS[root] ~= nil then
			table.insert(warnings, `Server.PublicRoots entry "{root}" is ignored: {EXCLUDED_ROOTS[root]}.`)
		elseif blocked[root] then
			table.insert(warnings, `Server.PublicRoots entry "{root}" is ignored because it holds server-only data (ServerOnlyRoots). Server-only data is never published.`)
		elseif not seen[root] then
			seen[root] = true
			table.insert(resolved, root)
		end
	end

	return resolved, warnings
end

function PublicData.BuildLookup(roots: {string}): {[string]: boolean}
	local lookup: {[string]: boolean} = {}
	for _, root in roots do
		lookup[root] = true
	end

	return lookup
end

function PublicData.Snapshot(sourceData: any, roots: {string}): {[string]: any}
	local snapshot: {[string]: any} = {}
	if typeof(sourceData) ~= "table" then
		return snapshot
	end

	for _, root in roots do
		local value = sourceData[root]
		if value ~= nil then
			snapshot[root] = CloneValue(value)
		end
	end

	return snapshot
end

function PublicData.MirrorChange(target: any, lookup: {[string]: boolean}, action: string, path: {any}, param1: any, param2: any): boolean
	if #path == 0 then
		if action ~= "SetValues" or typeof(param1) ~= "table" then
			return true
		end

		local filtered: {[string]: any}? = nil
		for key, value in param1 do
			if type(key) == "string" and lookup[key] == true then
				local values = filtered or {}
				values[key] = CloneValue(value)
				filtered = values
			end
		end

		if filtered == nil then
			return true
		end

		return (pcall(target.SetValues, target, {}, filtered))
	end

	local root = path[1]
	if type(root) ~= "string" or lookup[root] ~= true then
		return true
	end

	local mirroredPath = table.clone(path)

	if action == "Set" then
		return (pcall(target.Set, target, mirroredPath, CloneValue(param1)))
	elseif action == "SetValues" then
		if typeof(param1) ~= "table" then
			return true
		end
		return (pcall(target.SetValues, target, mirroredPath, CloneValue(param1)))
	elseif action == "TableInsert" then
		return (pcall(target.TableInsert, target, mirroredPath, CloneValue(param1), param2))
	elseif action == "TableRemove" then
		if type(param2) ~= "number" then
			return false
		end
		return (pcall(target.TableRemove, target, mirroredPath, param2))
	end

	return true
end

function PublicData.Resync(target: any, sourceData: any, roots: {string}): ()
	if typeof(sourceData) ~= "table" then
		return
	end

	for _, root in roots do
		pcall(target.Set, target, {root}, CloneValue(sourceData[root]))
	end
end

function PublicData.Bind(source: any, target: any, roots: {string}): MirrorHandle
	local lookup = PublicData.BuildLookup(roots)
	local connections: {any} = {}
	local active = true

	local function OnChange(action: string, path: {any}, param1: any, param2: any): ()
		if not active then
			return
		end

		if not PublicData.MirrorChange(target, lookup, action, path, param1, param2) then
			PublicData.Resync(target, source.Data, roots)
		end
	end

	table.insert(connections, source:OnPath({}, false, OnChange))
	for _, root in roots do
		table.insert(connections, source:OnPath({root}, true, OnChange))
	end

	local handle = {} :: MirrorHandle

	function handle.Disconnect(_self: MirrorHandle): ()
		if not active then
			return
		end

		active = false
		for _, connection in connections do
			connection:Disconnect()
		end
		table.clear(connections)
	end

	return handle
end

function PublicData.Install(PlayerState: any, internals: any): ()
	local config = internals.Config
	local serverOnlyRoots = internals.ServerOnlyRoots

	local roots, warnings = PublicData.ResolveRoots(config.PublicRoots, serverOnlyRoots)
	for _, message in warnings do
		warn(`[PlayerState] {message}`)
	end

	local bindings: {[Player]: PlayerBinding} = {}

	function PlayerState.GetPublicReplica(player: Player): any
		local binding = bindings[player]
		if binding and binding.replica:IsActive() then
			return binding.replica
		end

		return nil
	end

	if #roots == 0 then
		return
	end

	local token = ReplicaServer.Token(TOKEN_NAME) :: any

	local function Unbind(player: Player): ()
		local binding = bindings[player]
		if not binding then
			return
		end

		bindings[player] = nil
		binding.handle:Disconnect()
		pcall(binding.replica.Destroy, binding.replica)
	end

	local function BindPlayer(player: Player, profileData: any): ()
		if player.Parent ~= Players then
			return
		end

		if internals.IsTestPlayer ~= nil and internals.IsTestPlayer(player) then
			return
		end

		local source = PlayerState.GetReplica(player)
		if source == nil or not source:IsActive() then
			return
		end

		local existing = bindings[player]
		if existing and existing.source == source and existing.replica:IsActive() then
			existing.profileData = profileData
			return
		end

		Unbind(player)

		local replica = ReplicaServer.New({
			Token = token,
			Tags = { UserId = player.UserId },
			Data = PublicData.Snapshot(source.Data, roots),
		})

		bindings[player] = {
			source = source,
			replica = replica,
			handle = PublicData.Bind(source, replica, roots),
			profileData = profileData,
		}

		replica:Replicate()
	end

	PlayerState.ProfileLoaded:Connect(function(player: Player, data: any)
		BindPlayer(player, data)
	end)

	PlayerState.ProfileUnloaded:Connect(function(player: Player, data: any)
		local binding = bindings[player]
		if not binding or not (binding.profileData == nil or rawequal(binding.profileData, data)) then
			return
		end

		task.defer(function()
			local current = bindings[player]
			if current ~= binding then
				return
			end

			if PlayerState.IsPlayerDataReady(player) and binding.source:IsActive() then
				return
			end

			Unbind(player)
		end)
	end)

	Players.PlayerRemoving:Connect(Unbind)

	for _, player in Players:GetPlayers() do
		if PlayerState.IsPlayerDataReady(player) then
			task.spawn(BindPlayer, player, nil)
		end
	end
end

return PublicData
