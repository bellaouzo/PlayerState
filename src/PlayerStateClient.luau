--!strict

--[[
	PlayerStateClient - Client-side player data access
	
	Documentation: https://playerstate.netlify.app/api/client/
--]]

local RunService = game:GetService("RunService")

local dataReadyEvent = Instance.new("BindableEvent")
local dataWakeEvent = Instance.new("BindableEvent")
local sharedReadyEvent = Instance.new("BindableEvent")

local IS_CLIENT = RunService:IsClient()
if not IS_CLIENT then
	error("[PlayerStateClient] This module can only be used on the client")
end

local ReplicaClient = require(script.Parent.Replica.ReplicaClient)
local Config = require(script.Parent.Internal.Shared.ConfigResolver).Resolve(script.Parent:FindFirstChild("PlayerStateConfig") :: ModuleScript?, script.Parent) :: any

local Utils = require(script.Parent.Internal.Shared.Utils)
local CreatePathCache = require(script.Parent.Internal.Shared.PathCache)
local ListenerRegistry = require(script.Parent.Internal.Shared.ListenerRegistry)
local Validation = require(script.Parent.Internal.Client.Validation)
local Leaderboard = require(script.Parent.Internal.Client.Leaderboard)
local OfflineDataRemote = require(script.Parent.Internal.Shared.Remotes.GetOfflineDataRemote)
local DataTypes = require(script.Parent.Internal.Shared.DataTypes)

export type PlayerData = typeof(require(script.Parent.DefaultData))
export type ReplicaInstance = ReplicaClient.Replica
export type ValuePath = string
export type DataKey = DataTypes.ClientDataKey
export type DataPath = DataTypes.ClientDataPath
export type TablePath = DataTypes.ClientTablePath
export type NumberPath = DataTypes.ClientNumberPath
export type SharedKey = DataTypes.SharedKey
export type SharedPath = DataTypes.SharedPath
export type LeaderboardPeriod = "Daily" | "Weekly" | "Monthly"
export type LeaderboardInfo = {
	rank: number?,
	score: number?,
	statName: string,
	period: string?,
	resetsAt: number?,
}
export type LeaderboardEntry = {
	userId: number,
	score: number,
	rank: number,
}
export type ChangeInfo = {
	action: "Set" | "SetValues" | "TableInsert" | "TableRemove",
	path: {string},
	index: number?,
}

export type PlayerStateClient = {
	Get: (key: DataKey) -> any,
	GetPath: (path: DataPath) -> any,
	GetFromDict: (dictPath: TablePath, key: string | number) -> any,
	Clone: (value: any, deep: boolean?) -> any,
	OnChanged: (pathOrKey: DataPath, callback: (newValue: any, oldValue: any, info: ChangeInfo | {string}?) -> ()) -> ReplicaClient.Connection?,
	GetReplica: () -> ReplicaInstance?,
	GetAll: () -> PlayerData?,
	GetOfflineData: (userId: number) -> PlayerData?,
	IsReady: () -> boolean,
	GetShared: (key: SharedKey) -> any,
	GetSharedPath: (path: SharedPath) -> any,
	OnSharedChanged: (pathOrKey: SharedPath, callback: (newValue: any, oldValue: any, info: ChangeInfo | {string}?) -> ()) -> ReplicaClient.Connection?,
	GetSharedReplica: () -> ReplicaInstance?,
	GetSharedAll: () -> {[string]: any}?,
	IsSharedReady: () -> boolean,
	ClearCache: () -> (),
	GetLeaderboardInfo: (statName: NumberPath, period: LeaderboardPeriod?) -> LeaderboardInfo?,
	GetLeaderboard: (statName: NumberPath, limit: number?, period: LeaderboardPeriod?) -> {LeaderboardEntry},
	GetLeaderboardResetTime: (period: LeaderboardPeriod) -> number?,
	GetLoadState: () -> (LoadState, string?),
	LoadStateChanged: LoadStateChangedSignal,
	GetPublic: (player: Player | number, path: string) -> any,
	GetPublicAll: (player: Player | number) -> {[string]: any}?,
	OnPublicChanged: (player: Player | number, pathOrKey: string, callback: (newValue: any, oldValue: any, info: ChangeInfo | {string}?) -> ()) -> ReplicaClient.Connection?,
	PublicDataAdded: PublicDataAddedSignal,
	OnChangedOnce: (pathOrKey: DataPath, callback: (newValue: any, oldValue: any, info: ChangeInfo | {string}?) -> ()) -> ReplicaClient.Connection?,
	WaitFor: (path: DataPath, predicate: any?, timeout: number?) -> any,
}

export type PublicDataAddedSignal = {
	Connect: (self: PublicDataAddedSignal, listener: (player: Player) -> ()) -> ReplicaClient.Connection,
}

export type LoadState = "Loading" | "Ready" | "Failed"
export type LoadStateChangedSignal = {
	Connect: (self: LoadStateChangedSignal, listener: (state: LoadState, reason: string?) -> ()) -> ReplicaClient.Connection,
}

local localReplica: ReplicaInstance?
local sharedReplica: ReplicaInstance?
local dataReady: boolean = false
local sharedReady: boolean = false
local loadFailed: boolean = false

local PathCacheModule = CreatePathCache(Config.Client.MaxPathCacheSize or 1000)
local AUTO_CLONE_TABLES = Config.Client.AutoCloneTables == true

local PlayerState: PlayerStateClient = {} :: PlayerStateClient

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

local function ReadNestedValue(data: any, keys: {string}): any
	local current = data

	for _, key in keys do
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

local function ReadPathKeys(data: any, keys: {string}): any
	if #keys == 1 then
		return data[keys[1]]
	end

	return ReadNestedValue(data, keys)
end

local function CloneIfTable(value: any): any
	if AUTO_CLONE_TABLES and typeof(value) == "table" then
		return Utils.DeepClone(value)
	end
	return value
end

local PlayerDataListeners = ListenerRegistry.new({
	getPathKeys = PathCacheModule.GetPathKeys,
	readValue = function(pathKeys: {string}, pathOrKey: string): any
		local replica = localReplica
		if dataReady and replica and replica:IsActive() then
			return CloneIfTable(ReadPathKeys(replica.Data, pathKeys))
		end
		return PlayerState.GetPath(pathOrKey)
	end,
	cloneValues = AUTO_CLONE_TABLES,
})

local SharedListeners = ListenerRegistry.new({
	getPathKeys = PathCacheModule.GetPathKeys,
	readValue = function(pathKeys: {string}, pathOrKey: string): any
		local replica = sharedReplica
		if sharedReady and replica and replica:IsActive() then
			return CloneIfTable(ReadPathKeys(replica.Data, pathKeys))
		end
		return PlayerState.GetSharedPath(pathOrKey)
	end,
	cloneValues = AUTO_CLONE_TABLES,
})

ReplicaClient.OnNew("PlayerData", function(replica)
	localReplica = replica
	dataReady = true

	PlayerDataListeners:Bind(replica)

	dataReadyEvent:Fire()
	dataWakeEvent:Fire()

	print("[PlayerState] Client data is ready")
end)

ReplicaClient.OnNew("SharedSession", function(replica)
	sharedReplica = replica
	sharedReady = true

	SharedListeners:Bind(replica)

	sharedReadyEvent:Fire()

	print("[PlayerState] Shared session is ready")
end)
ReplicaClient.RequestData()

local function IsDataReadyFlag(): boolean
	return dataReady
end

local function GetLocalReplicaRef(): ReplicaInstance?
	return localReplica
end

local function IsLoadFailedFlag(): boolean
	return loadFailed
end

local function MarkLoadFailed(): ()
	if loadFailed then
		return
	end

	loadFailed = true
	dataWakeEvent:Fire()
end

local function IsSharedReadyFlag(): boolean
	return sharedReady
end

local function GetSharedReplicaRef(): ReplicaInstance?
	return sharedReplica
end

local function WaitForData(): boolean
	local replica = localReplica
	if dataReady and replica and replica:IsActive() then
		return true
	end

	return Validation.WaitForData(IsDataReadyFlag, Validation.ValidateReplica, GetLocalReplicaRef, dataWakeEvent, IsLoadFailedFlag)
end

local function WaitForSharedData(): boolean
	local replica = sharedReplica
	if sharedReady and replica and replica:IsActive() then
		return true
	end

	return Validation.WaitForData(IsSharedReadyFlag, Validation.ValidateReplica, GetSharedReplicaRef, sharedReadyEvent)
end

local function ValidateSharedPathOrKey(pathOrKey: string, apiName: string): boolean
	if type(pathOrKey) ~= "string" then
		warn(`[PlayerState] {apiName} pathOrKey must be a string`)
		return false
	end

	return true
end

local function WarnNonString(value: any, apiName: string, argName: string, playerMessage: string): ()
	if typeof(value) == "Instance" and value:IsA("Player") then
		warn(playerMessage)
	else
		warn(`[PlayerState] {apiName} {argName} must be a string, got {typeof(value)}`)
	end
end

function PlayerState.Get(key: string): any
	if type(key) ~= "string" then
		WarnNonString(key, "Get", "key", `[PlayerState] Player object detected as first parameter in Get(). Client-side Get() only takes a key string.`)
		return nil
	end

	if not WaitForData() then
		return nil
	end

	if string.find(key, ".", 1, true) then
		warn(`[PlayerState] Detected path syntax in Get() call. Use GetPath() instead for nested paths like "{key}"`)
		return nil
	end

	return CloneIfTable((localReplica :: ReplicaInstance).Data[key])
end

function PlayerState.Clone(value: any, deep: boolean?): any
	if typeof(value) ~= "table" then
		return value
	end

	if deep then
		return Utils.DeepClone(value)
	end

	return table.clone(value)
end

function PlayerState.GetPath(path: ValuePath): any
	if type(path) ~= "string" then
		WarnNonString(path, "GetPath", "path", `[PlayerState] Player object detected as first parameter in GetPath(). Client-side GetPath() only takes a path string. Use server-side PlayerState.GetPath(player, path) instead.`)
		return nil
	end

	if not WaitForData() then
		return nil
	end

	local replicaData = (localReplica :: ReplicaInstance).Data

	local result
	if not string.find(path, ".", 1, true) then
		result = replicaData[path]
	else
		result = ReadNestedValue(replicaData, PathCacheModule.GetPathKeys(path))
	end

	return CloneIfTable(result)
end

function PlayerState.GetFromDict(dictPath: ValuePath, key: string | number): any
	if type(dictPath) ~= "string" then
		WarnNonString(dictPath, "GetFromDict", "dictPath", `[PlayerState] Player object detected as first parameter in GetFromDict(). Client-side GetFromDict() only takes a dictPath string. Use server-side PlayerState.GetFromDict(player, dictPath, key) instead.`)
		return nil
	end

	if not WaitForData() then
		return nil
	end

	local stringKey = if typeof(key) == "number" then tostring(key) else key

	local replicaData = (localReplica :: ReplicaInstance).Data
	local current = ReadNestedValue(replicaData, PathCacheModule.GetPathKeys(dictPath))

	if typeof(current) ~= "table" then
		return nil
	end

	local result = LookupKey(current, stringKey)

	return CloneIfTable(result)
end

function PlayerState.GetShared(key: string): any
	if not WaitForSharedData() then
		return nil
	end

	if not ValidateSharedPathOrKey(key, "GetShared") then
		return nil
	end

	if string.find(key, ".", 1, true) then
		warn(`[PlayerState] Detected path syntax in GetShared() call. Use GetSharedPath() instead for nested paths like "{key}"`)
		return nil
	end

	return CloneIfTable((sharedReplica :: ReplicaInstance).Data[key])
end

function PlayerState.GetSharedPath(path: ValuePath): any
	if not WaitForSharedData() then
		return nil
	end

	if not ValidateSharedPathOrKey(path, "GetSharedPath") then
		return nil
	end

	local replicaData = (sharedReplica :: ReplicaInstance).Data

	local result
	if not string.find(path, ".", 1, true) then
		result = replicaData[path]
	else
		result = ReadNestedValue(replicaData, PathCacheModule.GetPathKeys(path))
	end

	return CloneIfTable(result)
end

function PlayerState.OnChanged(pathOrKey: string, callback: (newValue: any, oldValue: any, fullPath: {string}?) -> ()): ReplicaClient.Connection?
	if not ValidateSharedPathOrKey(pathOrKey, "OnChanged") then
		return nil
	end

	if type(callback) ~= "function" then
		warn("[PlayerState] OnChanged callback must be a function")
		return nil
	end

	return PlayerDataListeners:Connect(pathOrKey, callback)
end

function PlayerState.GetReplica(): ReplicaInstance?
	if not Validation.ValidateReplica(localReplica) then
		return nil
	end

	return localReplica
end

function PlayerState.OnSharedChanged(pathOrKey: string, callback: (newValue: any, oldValue: any, fullPath: {string}?) -> ()): ReplicaClient.Connection?
	if not ValidateSharedPathOrKey(pathOrKey, "OnSharedChanged") then
		return nil
	end

	if type(callback) ~= "function" then
		warn("[PlayerState] OnSharedChanged callback must be a function")
		return nil
	end

	return SharedListeners:Connect(pathOrKey, callback)
end

function PlayerState.GetAll(): PlayerData?
	if not WaitForData() then
		return nil
	end

	return (localReplica :: ReplicaInstance).Data
end

function PlayerState.GetSharedReplica(): ReplicaInstance?
	if not Validation.ValidateReplica(sharedReplica) then
		return nil
	end

	return sharedReplica
end

function PlayerState.GetSharedAll(): {[string]: any}?
	if not WaitForSharedData() then
		return nil
	end

	return (sharedReplica :: ReplicaInstance).Data
end

function PlayerState.GetOfflineData(userId: number): PlayerData?
	if not userId or userId == 0 then
		warn("[PlayerState] Invalid userId for GetOfflineData")
		return nil
	end

	local ok, result = pcall(function()
		return OfflineDataRemote.Invoke(userId)
	end)

	if not ok then
		warn(`[PlayerState] GetOfflineData Invoke failed: {result}`)
		return nil
	end

	return result :: PlayerData?
end

function PlayerState.IsReady(): boolean
	return dataReady and Validation.ValidateReplica(localReplica)
end

function PlayerState.IsSharedReady(): boolean
	return sharedReady and Validation.ValidateReplica(sharedReplica)
end

function PlayerState.ClearCache(): ()
	PathCacheModule.ClearCache()
end

function PlayerState.GetLeaderboardInfo(statName: string): LeaderboardInfo?
	if not WaitForData() then
		print("[PlayerState] GetLeaderboardInfo failed: No data")
		return nil
	end

	return Leaderboard.GetLeaderboardInfo(localReplica, statName)
end

function PlayerState.GetLeaderboard(statName: string, limit: number?): {LeaderboardEntry}
	if not WaitForData() then
		return {}
	end

	return Leaderboard.GetLeaderboard(localReplica, statName, limit)
end

local featureInternals = {
	Config = Config,
	WaitForData = WaitForData,
	IsDataReadyFlag = IsDataReadyFlag,
	GetLocalReplicaRef = GetLocalReplicaRef,
	ReplicaClient = ReplicaClient,
	DataReadyEvent = dataReadyEvent,
	IsLoadFailedFlag = IsLoadFailedFlag,
	MarkLoadFailed = MarkLoadFailed,
}

require(script.Parent.Internal.Client.Features.LoadState).Install(PlayerState, featureInternals)
require(script.Parent.Internal.Client.Features.TimedLeaderboards).Install(PlayerState, featureInternals)
require(script.Parent.Internal.Client.Features.PublicData).Install(PlayerState, featureInternals)
require(script.Parent.Internal.Shared.ListenerHelpers).InstallClient(PlayerState, featureInternals)

return PlayerState
