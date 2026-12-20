--!strict

export type Context = {
	Config: any,
	ReplicaServer: any,
	Utils: any,
	DataUtils: any,
	ListenerRegistry: any,
	ValidateReplica: (replica: any?) -> boolean,
	GetPathKeys: (path: string) -> {string},
	GetNestedValue: (data: any, path: string) -> any,
	CloneForReplica: (value: any) -> any,
	ReplicaWrite: (method: any, replica: any, ...any) -> boolean,
	IsValidWritePath: (path: any) -> boolean,
	AutoCloneTables: any,
}

local SharedSession = {}

function SharedSession.Install(PlayerState: any, ctx: Context): ()
	local CONFIG = ctx.Config
	local ReplicaServer = ctx.ReplicaServer
	local Utils = ctx.Utils
	local DataUtils = ctx.DataUtils
	local ListenerRegistry = ctx.ListenerRegistry
	local ValidateReplica = ctx.ValidateReplica
	local GetPathKeys = ctx.GetPathKeys
	local GetNestedValue = ctx.GetNestedValue
	local CloneForReplica = ctx.CloneForReplica
	local _ReplicaWrite = ctx.ReplicaWrite
	local _IsValidWritePath = ctx.IsValidWritePath
	local AUTO_CLONE_TABLES = ctx.AutoCloneTables

	local SharedSessionToken = ReplicaServer.Token("SharedSession") :: any

	local sharedSessionTemplate = if typeof(CONFIG.SharedSession) == "table" then CONFIG.SharedSession else {}

	local sharedReplica = ReplicaServer.New({
		Token = SharedSessionToken,
		Data = Utils.DeepClone(sharedSessionTemplate),
		Tags = { Name = "SharedSession" },
	})
	sharedReplica:Replicate()

	local sharedRegistry: any = nil

	local function _ValidateSharedPathOrKey(pathOrKey: string, apiName: string): boolean
		if type(pathOrKey) ~= "string" then
			warn(`[PlayerState] {apiName} pathOrKey must be a string`)
			return false
		end

		return true
	end

	local function _GetSharedRegistry(): any
		if sharedRegistry then
			return sharedRegistry
		end

		sharedRegistry = ListenerRegistry.new({
			getPathKeys = GetPathKeys,
			cloneValues = AUTO_CLONE_TABLES == true,
			readValue = function(_pathKeys: {string}, pathOrKey: string): any
				return PlayerState.GetSharedPath(pathOrKey)
			end,
		})
		sharedRegistry:Bind(sharedReplica)

		return sharedRegistry
	end

	function PlayerState.SetShared(key: string, value: any): boolean
		if not _ValidateSharedPathOrKey(key, "SetShared") then
			return false
		end

		if string.find(key, ".", 1, true) then
			warn(`[PlayerState] Detected path syntax in SetShared() call. Use SetSharedPath() instead for nested paths like "{key}"`)
			return false
		end

		if not _ReplicaWrite(sharedReplica.Set, sharedReplica, {key}, CloneForReplica(value)) then
			warn("[PlayerState] SetShared operation failed")
			return false
		end

		return true
	end

	function PlayerState.GetShared(key: string): any
		if not _ValidateSharedPathOrKey(key, "GetShared") then
			return nil
		end

		if string.find(key, ".", 1, true) then
			warn(`[PlayerState] Detected path syntax in GetShared() call. Use GetSharedPath() instead for nested paths like "{key}"`)
			return nil
		end

		local value = (sharedReplica.Data :: any)[key]

		if AUTO_CLONE_TABLES and typeof(value) == "table" then
			return Utils.DeepClone(value)
		end

		return value
	end

	function PlayerState.SetSharedPath(path: string, value: any): boolean
		if not _ValidateSharedPathOrKey(path, "SetSharedPath") then
			return false
		end

		if not _IsValidWritePath(path) then
			warn(`[PlayerState] SetSharedPath rejected invalid path "{path}"`)
			return false
		end

		local pathKeys: {any} = if string.find(path, ".", 1, true) then table.clone(DataUtils.ResolvePathKeys(sharedReplica.Data, GetPathKeys(path))) else {path}

		local node: any = sharedReplica.Data
		for i = 1, #pathKeys - 1 do
			local child = node[pathKeys[i]]
			if child == nil then
				local subtree = CloneForReplica(value)
				for j = #pathKeys, i + 1, -1 do
					subtree = { [pathKeys[j]] = subtree }
				end

				if not _ReplicaWrite(sharedReplica.Set, sharedReplica, table.move(pathKeys, 1, i, 1, {}), subtree) then
					warn("[PlayerState] SetSharedPath operation failed")
					return false
				end

				return true
			end
			if typeof(child) ~= "table" then
				break
			end
			node = child
		end

		if not _ReplicaWrite(sharedReplica.Set, sharedReplica, pathKeys, CloneForReplica(value)) then
			warn("[PlayerState] SetSharedPath operation failed")
			return false
		end

		return true
	end

	function PlayerState.GetSharedPath(path: string): any
		if not _ValidateSharedPathOrKey(path, "GetSharedPath") then
			return nil
		end

		local result
		if not string.find(path, ".", 1, true) then
			result = (sharedReplica.Data :: any)[path]
		else
			result = GetNestedValue(sharedReplica.Data, path)
		end

		if AUTO_CLONE_TABLES and typeof(result) == "table" then
			return Utils.DeepClone(result)
		end

		return result
	end

	function PlayerState.SetSharedValues(values: {[string]: any}): boolean
		if typeof(values) ~= "table" then
			warn("[PlayerState] SetSharedValues values must be a table")
			return false
		end

		local replicatedValues: {[string]: any} = {}
		for key, value in values do
			replicatedValues[key] = CloneForReplica(value)
		end

		if not _ReplicaWrite(sharedReplica.SetValues, sharedReplica, {}, replicatedValues) then
			warn("[PlayerState] SetSharedValues operation failed")
			return false
		end

		return true
	end

	function PlayerState.OnSharedChanged(pathOrKey: string, callback: (...any) -> ()): any
		if not _ValidateSharedPathOrKey(pathOrKey, "OnSharedChanged") then
			return nil
		end

		if type(callback) ~= "function" then
			warn("[PlayerState] OnSharedChanged callback must be a function")
			return nil
		end

		return _GetSharedRegistry():Connect(pathOrKey, callback)
	end

	function PlayerState.GetSharedReplica(): any
		if not ValidateReplica(sharedReplica) then
			return nil
		end

		return sharedReplica
	end

	function PlayerState.GetSharedAll(): {[string]: any}?
		if not ValidateReplica(sharedReplica) then
			return nil
		end

		return sharedReplica.Data
	end

	function PlayerState.IsSharedReady(): boolean
		return ValidateReplica(sharedReplica)
	end
end

return SharedSession
