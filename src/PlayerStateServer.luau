--!strict

--[[
	PlayerStateServer - Server-side player data access

	Documentation: https://playerstate.netlify.app/api/server/
--]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local IS_SERVER = RunService:IsServer()
if not IS_SERVER then
	error("[PlayerStateServer] This module can only be used on the server")
end

local ProfileService = require(script.Parent.ProfileStore)
local ReplicaServer = require(script.Parent.Replica.ReplicaServer)
local Signal = require(script.Parent.Replica.Signal)
local Config = require(script.Parent.Internal.Shared.ConfigResolver).Resolve(script.Parent:FindFirstChild("PlayerStateConfig") :: ModuleScript?, script.Parent) :: any

local CreatePathCache = require(script.Parent.Internal.Shared.PathCache)
local ListenerRegistry = require(script.Parent.Internal.Shared.ListenerRegistry)
local Utils = require(script.Parent.Internal.Shared.Utils)
local Validation = require(script.Parent.Internal.Server.Validation)
local DataUtils = require(script.Parent.Internal.Server.DataUtils)
local ArrayOps = require(script.Parent.Internal.Server.Array)
local DictOps = require(script.Parent.Internal.Server.Dict)
local CreateBatchModule = require(script.Parent.Internal.Server.Batch)
local CreateLeaderboardModule = require(script.Parent.Internal.Server.Leaderboard)
local ColdApi = require(script.Parent.Internal.Server.ColdApi)
local LegacyMigration = require(script.Parent.Internal.Server.LegacyMigration)
local DebugState = require(script.Parent.Internal.Server.DebugState)
local TestPlayers = require(script.Parent.Internal.Server.TestPlayers)
local SharedSession = require(script.Parent.Internal.Server.SharedSession)
local ServerConfig = require(script.Parent.Internal.Server.ServerConfig)
local State = require(script.Parent.Internal.Server.State)
local Lifecycle = require(script.Parent.Internal.Server.Lifecycle)
local DataTypes = require(script.Parent.Internal.Shared.DataTypes)
local EconomyAnalyticsTypes = require(script.Parent.Internal.Server.Features.EconomyAnalytics)

export type PlayerData = typeof(require(script.Parent.DefaultData))
export type SharedSessionData = {[string]: any}

export type ProfileStoreProfile = {
	Data: PlayerData,
	OnSessionEnd: RBXScriptSignal,
	AddUserId: (self: ProfileStoreProfile, userId: number) -> (),
	Reconcile: (self: ProfileStoreProfile) -> (),
	EndSession: (self: ProfileStoreProfile) -> (),
	IsActive: (self: ProfileStoreProfile) -> boolean,
	MessageHandler: (self: ProfileStoreProfile, fn: (message: any, processed: () -> ()) -> ()) -> (),
}

export type ProfileStoreInstance = any

export type ReplicaInstance = ReplicaServer.Replica

export type ArrayPath = string
export type DictPath = string  
export type ValuePath = string
export type DataKey = DataTypes.DataKey
export type DataPath = DataTypes.DataPath
export type NumberPath = DataTypes.NumberPath
export type TablePath = DataTypes.TablePath
export type SharedKey = DataTypes.SharedKey
export type SharedPath = DataTypes.SharedPath
export type ChangeInfo = {
	action: "Set" | "SetValues" | "TableInsert" | "TableRemove",
	path: {any},
	index: number?,
}
export type ChangeCallback = (newValue: any, oldValue: any, info: ChangeInfo | {any}?) -> ()

export type BatchOperation = {
	path: DataPath,
	value: any,
}

export type BatchUpdateOperation = {
	path: NumberPath,
	operation: "Increment" | "Decrement",
	amount: number?,
}

export type LeaderboardEntry = {
	userId: number,
	score: number,
	rank: number,
}

export type MigrationResultInfo = LegacyMigration.MigrationResult
export type LeaderboardPeriod = "Daily" | "Weekly" | "Monthly"
export type EconomyContext = EconomyAnalyticsTypes.EconomyContext

export type PlayerStateServer = {
	SaveData: (player: Player) -> boolean,
	Init: (player: Player, existingData: PlayerData?) -> boolean,
	Set: (player: Player, key: DataKey, value: any) -> boolean,
	Get: (player: Player, key: DataKey) -> any,
	SetPath: (player: Player, path: DataPath, value: any) -> boolean,
	GetPath: (player: Player, path: DataPath) -> any,
	OnChanged: (player: Player, pathOrKey: DataPath, callback: ChangeCallback) -> Connection?,
	SetValues: (player: Player, values: {[string]: any}) -> boolean,
	BatchSetValues: (player: Player, operations: {BatchOperation}) -> boolean,
	BatchUpdateValues: (player: Player, operations: {BatchUpdateOperation}) -> boolean,
	Increment: (player: Player, path: NumberPath, amount: number?) -> boolean,
	Decrement: (player: Player, path: NumberPath, amount: number?) -> boolean,
	FlushBatch: (player: Player) -> boolean,
	AddToArray: (player: Player, arrayPath: TablePath, item: any) -> boolean,
	RemoveFromArray: (player: Player, arrayPath: TablePath, index: number) -> boolean,
	UpdateArrayItem: (player: Player, arrayPath: TablePath, index: number, newItem: any) -> boolean,
	SetInDict: (player: Player, dictPath: TablePath, key: string | number, value: any) -> boolean,
	GetFromDict: (player: Player, dictPath: TablePath, key: string | number) -> any,
	RemoveFromDict: (player: Player, dictPath: TablePath, key: string | number) -> boolean,
	Clone: (value: any, deep: boolean?) -> any,
	GetReplica: (player: Player) -> ReplicaInstance?,
	GetProfile: (player: Player) -> ProfileStoreProfile?,
	GetAll: (player: Player) -> PlayerData?,
	GetOfflineData: (userId: number) -> PlayerData?,
	IsPlayerDataReady: (player: Player) -> boolean,
	ClearPathCache: () -> (),
	UpdateLeaderboard: (player: Player, statName: NumberPath, score: number) -> boolean,
	GetLeaderboard: (statName: NumberPath, topCount: number, period: LeaderboardPeriod?) -> {LeaderboardEntry},
	GetPlayerRank: (player: Player, statName: NumberPath, period: LeaderboardPeriod?) -> number?,
	GetLeaderboardScore: (player: Player, statName: NumberPath, period: LeaderboardPeriod) -> number?,
	GetLeaderboardResetTime: (period: LeaderboardPeriod) -> number?,
	SetOfflineData: (userId: number, path: DataPath, value: any) -> boolean,
	WipePlayerData: (player: Player) -> boolean,
	WipeOfflinePlayerData: (userId: number) -> boolean,
	SetShared: (key: SharedKey, value: any) -> boolean,
	GetShared: (key: SharedKey) -> any,
	SetSharedPath: (path: SharedPath, value: any) -> boolean,
	GetSharedPath: (path: SharedPath) -> any,
	SetSharedValues: (values: {[string]: any}) -> boolean,
	OnSharedChanged: (pathOrKey: SharedPath, callback: ChangeCallback) -> Connection?,
	GetSharedReplica: () -> ReplicaInstance?,
	GetSharedAll: () -> SharedSessionData?,
	IsSharedReady: () -> boolean,
	GetPublicReplica: (player: Player) -> ReplicaInstance?,
	WithEconomyContext: (player: Player, context: EconomyContext, fn: (...any) -> ...any) -> ...any,
	DeleteUserData: (userId: number) -> (boolean, {string}?),
	RegisterUserDataEraser: (name: string, eraser: ((userId: number) -> (boolean?, string?))?) -> (),
	Update: ((player: Player, fn: (draft: any) -> any) -> boolean) & ((player: Player, path: DataPath, fn: (draft: any) -> any) -> boolean),
	Transfer: (fromPlayer: Player, toPlayer: Player, path: NumberPath, amount: number) -> boolean,
	TransferItem: (fromPlayer: Player, toPlayer: Player, fromPath: TablePath, keyOrIndex: string | number, toPath: TablePath?) -> boolean,
	OnChangedOnce: (player: Player, pathOrKey: DataPath, callback: ChangeCallback) -> Connection?,
	WaitFor: (player: Player, path: DataPath, predicate: any?, timeout: number?) -> any,
	GetDataSize: (player: Player) -> number?,
	CreateTestPlayer: (data: {[string]: any}?, name: string?) -> Player?,
	RemoveTestPlayer: (player: Player) -> boolean,
	IsTestPlayer: (player: Player) -> boolean,
	DataSizeWarning: DataSizeWarningSignal,

	BeforeSave: BeforeSaveSignal,
	BeforeRelease: BeforeReleaseSignal,
	ProfileLoaded: ProfileLoadedSignal,
	ProfileUnloaded: ProfileUnloadedSignal,
	MigrationResult: MigrationResultSignal,
}

export type Connection = {
	Disconnect: (self: Connection) -> ()
}
export type Signal = {
	Connect: (self: Signal, listener: (...any) -> ()) -> (Connection),
	Fire: (self: Signal, ...any) -> (),
	GetListenerCount: (self: Signal) -> (number),
}
export type BeforeSaveSignal = {
	Connect: (self: BeforeSaveSignal, listener: (player: Player, data: PlayerData) -> ()) -> (Connection),
	Fire: (self: BeforeSaveSignal, player: Player, data: PlayerData) -> (),
	GetListenerCount: (self: BeforeSaveSignal) -> (number),
}
export type BeforeReleaseSignal = {
	Connect: (self: BeforeReleaseSignal, listener: (player: Player, data: PlayerData) -> ()) -> (Connection),
	Fire: (self: BeforeReleaseSignal, player: Player, data: PlayerData) -> (),
	GetListenerCount: (self: BeforeReleaseSignal) -> (number),
}
export type ProfileLoadedSignal = {
	Connect: (self: ProfileLoadedSignal, listener: (player: Player, data: PlayerData) -> ()) -> (Connection),
	Fire: (self: ProfileLoadedSignal, player: Player, data: PlayerData) -> (),
	GetListenerCount: (self: ProfileLoadedSignal) -> (number),
}
export type ProfileUnloadedSignal = {
	Connect: (self: ProfileUnloadedSignal, listener: (player: Player, data: PlayerData) -> ()) -> (Connection),
	Fire: (self: ProfileUnloadedSignal, player: Player, data: PlayerData) -> (),
	GetListenerCount: (self: ProfileUnloadedSignal) -> (number),
}
export type DataSizeWarningSignal = {
	Connect: (self: DataSizeWarningSignal, listener: (player: Player, sizeBytes: number, limitBytes: number) -> ()) -> (Connection),
	Fire: (self: DataSizeWarningSignal, player: Player, sizeBytes: number, limitBytes: number) -> (),
	GetListenerCount: (self: DataSizeWarningSignal) -> (number),
}
export type MigrationResultSignal = {
	Connect: (self: MigrationResultSignal, listener: (player: Player, result: MigrationResultInfo, data: PlayerData) -> ()) -> (Connection),
	Fire: (self: MigrationResultSignal, player: Player, result: MigrationResultInfo, data: PlayerData) -> (),
	GetListenerCount: (self: MigrationResultSignal) -> (number),
}

local CONFIG = Config.Server
local serverConfig = ServerConfig.Build(CONFIG, DataUtils)
local AUTO_CLONE_TABLES = serverConfig.AUTO_CLONE_TABLES
local RUNTIME_NON_PERSISTENT_ROOTS = serverConfig.RUNTIME_NON_PERSISTENT_ROOTS
local SERVER_ONLY_ROOTS = serverConfig.SERVER_ONLY_ROOTS
local SERVER_ONLY_ROOT_LOOKUP = serverConfig.SERVER_ONLY_ROOT_LOOKUP
local SERVER_ONLY_NESTED_PATHS = serverConfig.SERVER_ONLY_NESTED_PATHS
local SERVER_ONLY_HIDDEN_UNDER = serverConfig.SERVER_ONLY_HIDDEN_UNDER
local HAS_SERVER_ONLY = serverConfig.HAS_SERVER_ONLY
local HAS_NESTED_SERVER_ONLY = serverConfig.HAS_NESTED_SERVER_ONLY
local SKIP_UNCHANGED_WRITES = serverConfig.SKIP_UNCHANGED_WRITES
local RUNTIME_ROOT_LOOKUP = serverConfig.RUNTIME_ROOT_LOOKUP

local savesInFlight: {[any]: {[string]: any}} = DataUtils.PendingRuntimeCaptures

local replicas: { [Player]: ReplicaInstance } = State.replicas
local profiles: { [Player]: ProfileStoreProfile } = State.profiles
local loadedProfileUserIds: {[Player]: number} = State.loadedProfileUserIds
local mutationBlockedByPlayer: {[Player]: boolean} = State.mutationBlockedByPlayer
local initInFlight: {[Player]: boolean} = State.initInFlight
local releasingPlayers: {[Player]: boolean} = State.releasingPlayers
local pendingReadyConnections: {[Player]: any} = State.pendingReadyConnections
local saveDataThrottles: {[Player]: {lastSaveAt: number, deferred: thread?}} = State.saveDataThrottles
local playerRegistries: {[Player]: any} = State.playerRegistries
local dataWaiters: {[Player]: {[any]: boolean}} = State.dataWaiters
local Flags = State.Flags
local profileStore: ProfileStoreInstance

local BeforeSave = Signal.New() :: BeforeSaveSignal
local BeforeRelease = Signal.New() :: BeforeReleaseSignal
local ProfileLoaded = Signal.New() :: ProfileLoadedSignal
local ProfileUnloaded = Signal.New() :: ProfileUnloadedSignal
local MigrationResult = Signal.New() :: MigrationResultSignal

local PathCacheModule = CreatePathCache(if type(CONFIG.MaxCacheSize) == "number" then CONFIG.MaxCacheSize else 1000)
local GetPathKeys = PathCacheModule.GetPathKeys

local function _DataForRoot(profile: ProfileStoreProfile, root: string): any
	local capture = savesInFlight[profile]
	if capture ~= nil and RUNTIME_ROOT_LOOKUP[root] == true then
		return capture
	end

	return profile.Data
end

local function _IsLeaderstatsPath(path: string): boolean
	return string.byte(path, 1) == 108 and (path == "leaderstats" or string.sub(path, 1, 12) == "leaderstats.")
end

local function _IsUnchangedPrimitive(current: any, value: any): boolean
	return current == value and typeof(value) ~= "table" and value == value
end

local function _RejectInvalidNumber(value: any, apiName: string, path: string): boolean
	if Validation.IsInvalidNumber(value) then
		warn(`[PlayerState] {apiName} rejected {value} at "{path}": NaN and infinite numbers can't be saved`)
		return true
	end

	if type(value) == "table" and Validation.ContainsInvalidNumber(value) then
		warn(`[PlayerState] {apiName} rejected a table at "{path}" that contains NaN or infinite numbers, which can't be saved`)
		return true
	end

	return false
end

local function _RejectNonStringArgument(value: any, apiName: string, argumentName: string): boolean
	if type(value) == "string" then
		return false
	end

	warn(`[PlayerState] {apiName} {argumentName} must be a string, got {typeof(value)}`)
	return true
end

local function _WouldLeaveArrayHole(container: any, key: any, value: any): boolean
	return value == nil and type(key) == "number" and typeof(container) == "table" and key >= 1 and key < #container
end

local function _GetParentNode(data: any, pathKeys: {any}): any
	local node = data
	for i = 1, #pathKeys - 1 do
		if typeof(node) ~= "table" then
			return nil
		end
		node = node[pathKeys[i]]
	end

	return if typeof(node) == "table" then node else nil
end

local function _WarnArrayHole(apiName: string, path: string): ()
	warn(`[PlayerState] {apiName} can't set "{path}" to nil because it would leave a hole in the array. Use RemoveFromArray instead`)
end

local function _ResolveDictKey(container: any, key: string | number): any
	if typeof(key) == "number" then
		local stringKey = tostring(key)
		if typeof(container) ~= "table" or key % 1 ~= 0 then
			return stringKey
		end

		if container[key] ~= nil then
			return key
		end

		if container[stringKey] ~= nil then
			return stringKey
		end

		if #container > 0 or typeof(next(container)) == "number" then
			return key
		end

		return stringKey
	end

	if typeof(container) == "table" and container[key] == nil then
		local numericKey = tonumber(key)
		if numericKey ~= nil and numericKey % 1 == 0 and container[numericKey] ~= nil and tostring(numericKey) == key then
			return numericKey
		end
	end

	return key
end

local function _IsValidWritePath(path: any): boolean
	if type(path) ~= "string" or path == "" then
		return false
	end

	return string.byte(path, 1) ~= 46 and string.byte(path, -1) ~= 46 and string.find(path, "..", 1, true) == nil
end

local function _ResolveArrayPathKeys(profile: ProfileStoreProfile, path: string): any
	local pathKeys = GetPathKeys(path)
	if #pathKeys < 2 then
		return pathKeys
	end

	return DataUtils.ResolvePathKeys(_DataForRoot(profile, pathKeys[1]), pathKeys)
end

local function _IsArrayIndex(index: any, maxIndex: number): boolean
	return type(index) == "number" and index >= 1 and index <= maxIndex and index % 1 == 0
end

local function GetNestedValue(data: any, path: string): any
	local keys = GetPathKeys(path)
	return DataUtils.GetNestedValue(data, keys)
end

local function IsServerOnlyPath(path: string): boolean
	if not HAS_SERVER_ONLY or typeof(path) ~= "string" or path == "" then
		return false
	end

	local dotIndex = string.find(path, ".", 1, true)
	local root = if dotIndex then string.sub(path, 1, dotIndex - 1) else path

	if SERVER_ONLY_ROOT_LOOKUP[root] == true then
		return true
	end

	if not HAS_NESTED_SERVER_ONLY or not dotIndex then
		return false
	end

	for _, nestedPath in SERVER_ONLY_NESTED_PATHS do
		local length = #nestedPath
		if path == nestedPath or (#path > length and string.byte(path, length + 1) == 46 and string.sub(path, 1, length) == nestedPath) then
			return true
		end
	end

	return false
end

local function IsServerOnlyRoot(root: string): boolean
	return SERVER_ONLY_ROOT_LOOKUP[root] == true
end

local function CloneForReplica(value: any): any
	if typeof(value) == "table" then
		return Utils.DeepClone(value)
	end

	return value
end

local CloneForProfile = CloneForReplica

local function CloneForReplicaAt(path: string, value: any): any
	if typeof(value) ~= "table" then
		return value
	end

	if HAS_NESTED_SERVER_ONLY then
		local hidden = SERVER_ONLY_HIDDEN_UNDER[path]
		if hidden ~= nil then
			return DataUtils.CloneWithoutRoots(value, hidden)
		end
	end

	return Utils.DeepClone(value)
end

local function _ChildPath(parentPath: string, key: any): string
	return parentPath .. "." .. tostring(key)
end

local function _ReplicaWrite(method: any, replica: any, ...: any): boolean
	local ok, result = pcall(method, replica, ...)
	return ok and result ~= false
end

local function _IsShuttingDown(): boolean
	return Flags.isShuttingDown or (ProfileService :: any).IsClosing == true
end

local function _IsLeaderboardEnabled(): boolean
	local leaderboard = CONFIG.Leaderboard
	return if leaderboard and leaderboard.Enabled then true else false
end

local LeaderboardModule = CreateLeaderboardModule(
	CONFIG,
	Validation.ValidatePlayer,
	Validation.ValidateReplica,
	function()
		if Flags.activeTestPlayers == 0 then
			return replicas
		end

		local filtered = {}
		for player, replica in replicas do
			if not TestPlayers.IsTestPlayer(player) then
				filtered[player] = replica
			end
		end
		return filtered
	end,
	GetNestedValue
)

local function _SyncTrackedUnder(replica: any, path: string): ()
	local statNames = LeaderboardModule.GetTrackedStatsUnder(path)
	if statNames == nil then
		return
	end

	for _, statName in statNames do
		local value = GetNestedValue(replica.Data, statName)
		if typeof(value) == "number" then
			LeaderboardModule.UpdateReplicaLeaderboardScore(replica, statName, value)
		end
	end
end

local function _SyncTrackedAfterWrite(replica: any, path: string): ()
	if LeaderboardModule.IsStatTracked(path) then
		local current = GetNestedValue(replica.Data, path)
		if typeof(current) == "number" then
			LeaderboardModule.UpdateReplicaLeaderboardScore(replica, path, current)
			return
		end
	end

	_SyncTrackedUnder(replica, path)
end

local BatchModule = CreateBatchModule(
	CONFIG,
	GetPathKeys,
	Validation.ValidateReplica,
	function(player: Player)
		return replicas[player]
	end,
	function(player: Player, operations: {CreateBatchModule.BatchOperation})
		if not _IsLeaderboardEnabled() then
			return
		end

		local replica = replicas[player]
		if not replica then
			return
		end

		for _, op in operations do
			_SyncTrackedAfterWrite(replica, op.path)
		end
	end
)

local PlayerState: PlayerStateServer = {} :: PlayerStateServer

local PlayerDataToken = ReplicaServer.Token("PlayerData") :: any

SharedSession.Install(PlayerState, {
	Config = CONFIG,
	ReplicaServer = ReplicaServer,
	Utils = Utils,
	DataUtils = DataUtils,
	ListenerRegistry = ListenerRegistry,
	ValidateReplica = Validation.ValidateReplica,
	GetPathKeys = GetPathKeys,
	GetNestedValue = GetNestedValue,
	CloneForReplica = CloneForReplica,
	ReplicaWrite = _ReplicaWrite,
	IsValidWritePath = _IsValidWritePath,
	AutoCloneTables = AUTO_CLONE_TABLES,
})

profileStore = ProfileService.New(
	CONFIG.DataStore.Name,
	CONFIG.Profile.Template :: any
)

if CONFIG.DataStore.Scope == "Testing" then
	profileStore = profileStore.Mock
	print("[PlayerState] Testing Scope: Using ProfileStore with mock data")
elseif CONFIG.DataStore.Scope ~= "Production" then
	warn(`[PlayerState] CONFIG.DataStore.Scope is "{tostring(CONFIG.DataStore.Scope)}", which is neither "Production" nor "Testing" (case-sensitive). Using live data as if it were "Production".`)
end

LeaderboardModule.InitializeLeaderboards()

local REMOTES_MODULES_FOLDER = script.Parent.Internal.Shared.Remotes
local REMOTE_REGISTRY_MODULE_NAME = "Registry"

local function _CollectRemoteModules(): {ModuleScript}
	local remoteModuleScripts: {ModuleScript} = {}

	for _, child in REMOTES_MODULES_FOLDER:GetChildren() do
		if child:IsA("ModuleScript") and child.Name ~= REMOTE_REGISTRY_MODULE_NAME then
			table.insert(remoteModuleScripts, child)
		end
	end

	table.sort(remoteModuleScripts, function(a: ModuleScript, b: ModuleScript): boolean
		return a.Name < b.Name
	end)

	return remoteModuleScripts
end

type RemoteModule = {
	SetupServer: ((playerState: PlayerStateServer) -> ())?,
}

local function _SetupRemoteModules(playerState: PlayerStateServer): ()
	for _, moduleScript in _CollectRemoteModules() do
		local remoteModule: RemoteModule? = require(moduleScript) :: any
		if typeof(remoteModule) == "table" then
			local setupServer = remoteModule.SetupServer
			if typeof(setupServer) == "function" then
				setupServer(playerState)
			end
		end
	end
end

local function _WaitForPlayerData(player: Player, maxWaitTime: number?): boolean
	if PlayerState.IsPlayerDataReady(player) then
		return true
	end

	if _IsShuttingDown() then
		return false
	end

	local waitTime: number = maxWaitTime or CONFIG.DataWaitTimeout or 10
	local deadline = os.clock() + waitTime

	while not PlayerState.IsPlayerDataReady(player) do
		if player.Parent ~= Players or releasingPlayers[player] or _IsShuttingDown() then
			return false
		end

		local remaining = deadline - os.clock()
		if remaining <= 0 then
			warn(`[PlayerState] Timeout waiting for {player.Name}'s data to load`)
			return false
		end

		local waiters = dataWaiters[player]
		if not waiters then
			waiters = {}
			dataWaiters[player] = waiters
		end

		local waiter = { thread = coroutine.running(), done = false }
		waiters[waiter] = true

		task.delay(remaining, function()
			if waiter.done then
				return
			end
			waiter.done = true
			waiters[waiter] = nil
			if dataWaiters[player] == waiters and next(waiters) == nil then
				dataWaiters[player] = nil
			end
			task.spawn(waiter.thread)
		end)

		coroutine.yield()
	end

	return true
end

local function _GetPlayerProfile(player: Player): ProfileStoreProfile?
	if not Validation.ValidatePlayer(player) then
		return nil
	end

	local profile = profiles[player]
	if Validation.ValidateProfile(profile) then
		return profile
	end

	if not _WaitForPlayerData(player) then
		return nil
	end

	profile = profiles[player]
	if not Validation.ValidateProfile(profile) then
		warn(`[PlayerState] No valid profile found for {player.Name}`)
		return nil
	end

	return profile
end

local function _GetPlayerReplica(player: Player): ReplicaInstance?
	if not Validation.ValidatePlayer(player) then
		local profile = profiles[player]
		if profile and Validation.ValidateProfile(profile) then
			local replica = replicas[player]

			if Validation.ValidateReplica(replica) then
				return replica
			end
		end

		return nil
	end

	if not _WaitForPlayerData(player) then
		return nil
	end

	local replica = replicas[player]
	if not Validation.ValidateReplica(replica) then
		warn(`[PlayerState] No valid replica found for {player.Name}`)
		return nil
	end

	return replica
end

local function _CanMutatePlayerData(player: Player): boolean
	if mutationBlockedByPlayer[player] ~= true then
		return true
	end

	warn(`[PlayerState] Blocked write for {player.Name} while viewing user {loadedProfileUserIds[player]} (ReadOnly mode).`)
	return false
end

local function _GetWritableReplica(player: Player): ReplicaInstance?
	if not _CanMutatePlayerData(player) then
		return nil
	end

	local replica = _GetPlayerReplica(player)
	if replica ~= nil and not _CanMutatePlayerData(player) then
		return nil
	end

	return replica
end

local function _GetWritableState(player: Player): (ProfileStoreProfile?, ReplicaInstance?)
	if not Validation.ValidatePlayer(player) then
		return nil, nil
	end

	if not _CanMutatePlayerData(player) then
		return nil, nil
	end

	local profile = profiles[player]
	local replica = replicas[player]
	if Validation.ValidateProfile(profile) and Validation.ValidateReplica(replica) then
		return profile, replica
	end

	if not _WaitForPlayerData(player) then
		return nil, nil
	end

	if not _CanMutatePlayerData(player) then
		return nil, nil
	end

	profile = profiles[player]
	replica = replicas[player]

	if Validation.ValidateProfile(profile) and Validation.ValidateReplica(replica) then
		return profile, replica
	end

	warn(`[PlayerState] No valid profile or replica found for {player.Name}`)
	return nil, nil
end

Lifecycle.Install(PlayerState, {
	Config = CONFIG,
	ServerConfig = serverConfig,
	ProfileService = ProfileService,
	ReplicaServer = ReplicaServer,
	ProfileStore = profileStore,
	PlayerDataToken = PlayerDataToken,
	LeaderboardModule = LeaderboardModule,
	BatchModule = BatchModule,
	BeforeSave = BeforeSave,
	BeforeRelease = BeforeRelease,
	ProfileLoaded = ProfileLoaded,
	ProfileUnloaded = ProfileUnloaded,
	MigrationResult = MigrationResult,
	IsShuttingDown = _IsShuttingDown,
	IsLeaderboardEnabled = _IsLeaderboardEnabled,
	GetPlayerProfile = _GetPlayerProfile,
	DataForRoot = _DataForRoot,
	IsValidWritePath = _IsValidWritePath,
	IsLeaderstatsPath = _IsLeaderstatsPath,
	ReplicaWrite = _ReplicaWrite,
	GetPathKeys = GetPathKeys,
	GetNestedValue = GetNestedValue,
})

local function _FlushPendingBatch(player: Player): ()
	if BatchModule.HasPendingBatch(player) then
		BatchModule.FlushBatch(player)
	end
end

local function _ReplicaParentExists(replica: ReplicaInstance, pathKeys: {string}): boolean
	local node: any = replica.Data
	for i = 1, #pathKeys - 1 do
		node = node[pathKeys[i]]
		if typeof(node) ~= "table" then
			return false
		end
	end

	return true
end

local function _GetPlayerRegistry(player: Player, replica: ReplicaInstance): any
	local registry = playerRegistries[player]
	if registry then
		return registry
	end

	registry = ListenerRegistry.new({
		getPathKeys = GetPathKeys,
		cloneValues = AUTO_CLONE_TABLES == true,
		readValue = function(pathKeys: {string}, pathOrKey: string): any
			if #pathKeys > 0 and Validation.ValidatePlayer(player) then
				local profile = profiles[player]
				if Validation.ValidateProfile(profile) then
					local data: any = (profile :: ProfileStoreProfile).Data
					local capture = savesInFlight[profile]
					if capture ~= nil and RUNTIME_ROOT_LOOKUP[pathKeys[1]] == true then
						data = capture
					end

					local result = DataUtils.GetNestedValue(data, pathKeys)
					if AUTO_CLONE_TABLES and typeof(result) == "table" then
						return Utils.DeepClone(result)
					end

					return result
				end
			end

			return PlayerState.GetPath(player, pathOrKey)
		end,
	})
	playerRegistries[player] = registry
	registry:Bind(replica)

	return registry
end

local function _SetPathKeysInternal(player: Player, profile: ProfileStoreProfile, replica: ReplicaInstance, path: ValuePath, pathKeys: {string}, value: any): boolean
	if _IsLeaderstatsPath(path) then
		warn(`[PlayerState] Cannot directly modify leaderstats path "{path}". Change the actual data source that the leaderstat references instead.`)
		return false
	end

	if _RejectInvalidNumber(value, "SetPath", path) then
		return false
	end

	if not _IsValidWritePath(path) then
		warn(`[PlayerState] SetPath rejected invalid path "{path}"`)
		return false
	end

	local keyCount = #pathKeys
	local root = pathKeys[1]

	if HAS_SERVER_ONLY and (SERVER_ONLY_ROOT_LOOKUP[root] == true or (HAS_NESTED_SERVER_ONLY and keyCount >= 2 and IsServerOnlyPath(path))) then
		local resolvedKeys = DataUtils.ResolvePathKeys(profile.Data, pathKeys)
		if not DataUtils.CanSetNestedValue(profile.Data, resolvedKeys) then
			warn(`[PlayerState] SetPath operation failed for {player.Name}: "{path}" goes through a value that is not a table`)
			return false
		end
		if value == nil and keyCount >= 2 then
			local parentNode = _GetParentNode(profile.Data, resolvedKeys)
			if parentNode == nil then
				return true
			end
			if _WouldLeaveArrayHole(parentNode, resolvedKeys[keyCount], value) then
				_WarnArrayHole("SetPath", path)
				return false
			end
		end
		DataUtils.SetNestedValue(profile.Data, resolvedKeys :: any, CloneForProfile(value))
		return true
	end

	local data: any = profile.Data
	local capture = savesInFlight[profile]
	if capture ~= nil and RUNTIME_ROOT_LOOKUP[root] == true then
		data = capture
	end

	if keyCount == 1 then
		if SKIP_UNCHANGED_WRITES and _IsUnchangedPrimitive(data[root], value) then
			return true
		end

		_FlushPendingBatch(player)

		local previousValue = data[root]
		data[root] = CloneForProfile(value)

		if not _ReplicaWrite(replica.Set, replica, {root}, CloneForReplicaAt(path, value)) then
			data[root] = previousValue
			warn(`[PlayerState] SetPath operation failed for {player.Name}`)
			return false
		end

		_SyncTrackedAfterWrite(replica, path)

		return true
	end

	if SKIP_UNCHANGED_WRITES and _IsUnchangedPrimitive(DataUtils.GetNestedValue(data, pathKeys), value) then
		return true
	end

	_FlushPendingBatch(player)

	pathKeys = DataUtils.ResolvePathKeys(data, pathKeys) :: any

	local node: any = replica.Data
	local missingIndex: number? = nil

	for i = 1, keyCount - 1 do
		local child = node[pathKeys[i]]
		if child == nil then
			missingIndex = i
			break
		end
		if typeof(child) ~= "table" then
			warn(`[PlayerState] SetPath operation failed for {player.Name}`)
			return false
		end
		node = child
	end

	local lastKey = pathKeys[keyCount]
	local profileNode: any = data
	local profileMissingIndex: number? = nil
	for i = 1, keyCount - 1 do
		local child = profileNode[pathKeys[i]]
		if typeof(child) ~= "table" then
			profileMissingIndex = i
			break
		end
		profileNode = child
	end

	if value == nil then
		if profileMissingIndex then
			return true
		end

		if _WouldLeaveArrayHole(profileNode, lastKey, value) then
			_WarnArrayHole("SetPath", path)
			return false
		end
	end

	local previousValue: any = nil
	local previousBranch: any = nil
	if profileMissingIndex then
		previousBranch = profileNode[pathKeys[profileMissingIndex]]
		local createdNode: any = profileNode
		for i = profileMissingIndex, keyCount - 1 do
			local created = {}
			createdNode[pathKeys[i]] = created
			createdNode = created
		end
		createdNode[lastKey] = CloneForProfile(value)
	else
		previousValue = profileNode[lastKey]
		profileNode[lastKey] = CloneForProfile(value)
	end

	local replicated
	if missingIndex then
		local subtree = CloneForReplicaAt(path, value)
		for i = keyCount, missingIndex + 1, -1 do
			subtree = { [pathKeys[i]] = subtree }
		end

		replicated = _ReplicaWrite(replica.Set, replica, table.move(pathKeys, 1, missingIndex, 1, {}), subtree)
	else
		replicated = _ReplicaWrite(replica.Set, replica, table.clone(pathKeys), CloneForReplicaAt(path, value))
	end

	if not replicated then
		if profileMissingIndex then
			profileNode[pathKeys[profileMissingIndex]] = previousBranch
		else
			profileNode[lastKey] = previousValue
		end
		warn(`[PlayerState] SetPath operation failed for {player.Name}`)
		return false
	end

	_SyncTrackedAfterWrite(replica, path)

	return true
end

function PlayerState.Set(player: Player, key: string, value: any): boolean
	if _RejectNonStringArgument(key, "Set", "key") then
		return false
	end

	local profile, replica = _GetWritableState(player)
	if not profile or not replica then
		return false
	end

	if string.find(key, ".", 1, true) then
		warn(`[PlayerState] Detected path syntax in Set() call. Use SetPath() instead for nested paths like "{key}"`)
		return false
	end

	if _IsLeaderstatsPath(key) then
		warn(`[PlayerState] Cannot directly modify leaderstats. Change the actual data source that the leaderstat references instead.`)
		return false
	end

	if _RejectInvalidNumber(value, "Set", key) then
		return false
	end

	local data = profile.Data :: any

	if IsServerOnlyRoot(key) then
		data[key] = CloneForProfile(value)
		return true
	end

	local capture = savesInFlight[profile]
	if capture ~= nil and RUNTIME_ROOT_LOOKUP[key] == true then
		data = capture
	end

	if SKIP_UNCHANGED_WRITES and _IsUnchangedPrimitive(data[key], value) then
		return true
	end

	_FlushPendingBatch(player)

	local previousValue = data[key]
	data[key] = CloneForProfile(value)

	if not _ReplicaWrite(replica.Set, replica, {key}, CloneForReplicaAt(key, value)) then
		data[key] = previousValue
		warn(`[PlayerState] Set operation failed for {player.Name}`)
		return false
	end

	_SyncTrackedAfterWrite(replica, key)

	return true
end

function PlayerState.Get(player: Player, key: string): any
	if not player or player.Parent ~= Players then
		return nil
	end

	if _RejectNonStringArgument(key, "Get", "key") then
		return nil
	end

	local profile = _GetPlayerProfile(player)
	if not profile then
		return nil
	end

	local data: any = profile.Data
	local capture = savesInFlight[profile]
	if capture ~= nil and RUNTIME_ROOT_LOOKUP[key] == true then
		data = capture
	end

	local value = data[key]

	if AUTO_CLONE_TABLES and typeof(value) == "table" then
		return Utils.DeepClone(value)
	end

	return value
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

function PlayerState.SetPath(player: Player, path: ValuePath, value: any): boolean
	if _RejectNonStringArgument(path, "SetPath", "path") then
		return false
	end

	local profile, replica = _GetWritableState(player)
	if not profile or not replica then
		return false
	end

	return _SetPathKeysInternal(player, profile, replica, path, GetPathKeys(path), value)
end

function PlayerState.GetPath(player: Player, path: ValuePath): any
	if _RejectNonStringArgument(path, "GetPath", "path") then
		return nil
	end

	local profile = _GetPlayerProfile(player)
	if not profile then
		return nil
	end

	local result
	local dotIndex = string.find(path, ".", 1, true)
	local data: any = profile.Data
	local capture = savesInFlight[profile]
	if capture ~= nil and RUNTIME_ROOT_LOOKUP[if dotIndex then string.sub(path, 1, dotIndex - 1) else path] == true then
		data = capture
	end

	if not dotIndex then
		result = data[path]
	else
		result = GetNestedValue(data, path)
	end

	if AUTO_CLONE_TABLES and typeof(result) == "table" then
		return Utils.DeepClone(result)
	end

	return result
end

function PlayerState.OnChanged(player: Player, pathOrKey: string, callback: ChangeCallback): Connection?
	if not Validation.ValidatePlayer(player) then
		return nil
	end

	if type(pathOrKey) ~= "string" then
		warn("[PlayerState] OnChanged pathOrKey must be a string")
		return nil
	end

	if type(callback) ~= "function" then
		warn("[PlayerState] OnChanged callback must be a function")
		return nil
	end

	local replica = _GetPlayerReplica(player)
	if not replica then
		return nil
	end

	return _GetPlayerRegistry(player, replica):Connect(pathOrKey, callback)
end

function PlayerState.SetValues(player: Player, values: {[string]: any}): boolean
	if typeof(values) ~= "table" then
		warn("[PlayerState] SetValues values must be a table")
		return false
	end

	local profile, replica = _GetWritableState(player)
	if not profile or not replica then
		return false
	end

	local replicatedValues: {[string]: any} = {}

	local hasReplicatedKey = false
	for key: any, value in values do
		if type(key) ~= "string" or key == "" or string.find(key, ".", 1, true) then
			warn(`[PlayerState] SetValues rejected key "{tostring(key)}": keys must be non-empty strings without "." (use SetPath or BatchSetValues for nested paths)`)
			return false
		end

		if _IsLeaderstatsPath(key) then
			warn(`[PlayerState] Cannot directly modify leaderstats key "{key}" in SetValues. Change the actual data source that the leaderstat references instead.`)
			return false
		end

		if _RejectInvalidNumber(value, "SetValues", key) then
			return false
		end

		if not hasReplicatedKey and not IsServerOnlyRoot(key) then
			hasReplicatedKey = true
		end
	end

	if hasReplicatedKey then
		_FlushPendingBatch(player)
	end

	local data = profile.Data :: any
	local capture = savesInFlight[profile]
	local previousValues: {[string]: any} = {}

	for key, value in values do
		local target = if capture ~= nil and RUNTIME_ROOT_LOOKUP[key] == true then capture else data
		previousValues[key] = target[key]
		target[key] = CloneForProfile(value)

		if not IsServerOnlyRoot(key) then
			replicatedValues[key] = CloneForReplicaAt(key, value)
		end
	end

	if not next(replicatedValues) then
		return true
	end

	if not _ReplicaWrite(replica.SetValues, replica, {}, replicatedValues) then
		for key in values do
			local target = if capture ~= nil and RUNTIME_ROOT_LOOKUP[key] == true then capture else data
			target[key] = previousValues[key]
		end
		warn(`[PlayerState] SetValues operation failed for {player.Name}`)
		return false
	end

	for key in replicatedValues do
		_SyncTrackedAfterWrite(replica, key)
	end

	return true
end

local function _BatchValueAllowsChildren(value: any, pathKeys: {string}, fromDepth: number, toDepth: number): boolean
	local node = value
	for depth = fromDepth, toDepth do
		if node == nil then
			return true
		end
		if typeof(node) ~= "table" then
			return false
		end

		local key = pathKeys[depth]
		local child = node[key]
		if child == nil then
			local numericKey = tonumber(key)
			if numericKey ~= nil then
				child = node[numericKey]
			end
		end
		node = child
	end

	return node == nil or typeof(node) == "table"
end

local function _BatchSetValuesInternal(player: Player, profile: ProfileStoreProfile, operations: {BatchOperation}): boolean
	if typeof(operations) ~= "table" then
		warn("[PlayerState] BatchSetValues operations must be a table")
		return false
	end

	for _, operation in operations do
		if typeof(operation) ~= "table" or type(operation.path) ~= "string" then
			warn("[PlayerState] BatchSetValues operations must be tables with a string path")
			return false
		end

		if _IsLeaderstatsPath(operation.path) then
			warn(`[PlayerState] Cannot directly modify leaderstats path "{operation.path}" in BatchSetValues. Change the actual data source that the leaderstat references instead.`)
			return false
		end

		if _RejectInvalidNumber(operation.value, "BatchSetValues", operation.path) then
			return false
		end

		if not _IsValidWritePath(operation.path) then
			warn(`[PlayerState] BatchSetValues rejected invalid path "{operation.path}"`)
			return false
		end
	end

	local latestOpByPath: {[string]: number} = {}
	for index, operation in operations do
		local pathKeys = GetPathKeys(operation.path)
		local keyCount = #pathKeys
		if keyCount >= 2 then
			local latestIndex = 0
			local latestDepth = 0
			local prefix = pathKeys[1]
			for depth = 1, keyCount - 1 do
				if depth > 1 then
					prefix = prefix .. "." .. pathKeys[depth]
				end
				local earlierIndex = latestOpByPath[prefix]
				if earlierIndex ~= nil and earlierIndex > latestIndex then
					latestIndex = earlierIndex
					latestDepth = depth
				end
			end

			if latestIndex > 0 then
				if not _BatchValueAllowsChildren(operations[latestIndex].value, pathKeys, latestDepth + 1, keyCount - 1) then
					warn(`[PlayerState] BatchSetValues failed for {player.Name}: "{operation.path}" goes through a value that an earlier operation in the same batch set to something that is not a table`)
					return false
				end
			else
				local data = _DataForRoot(profile, pathKeys[1])
				if not DataUtils.CanSetNestedValue(data, DataUtils.ResolvePathKeys(data, pathKeys)) then
					warn(`[PlayerState] BatchSetValues failed for {player.Name}: "{operation.path}" goes through a value that is not a table`)
					return false
				end
			end
		end
		latestOpByPath[operation.path] = index
	end

	for _, operation in operations do
		local path = operation.path
		local value = operation.value
		local pathKeys = GetPathKeys(path)
		local data = _DataForRoot(profile, pathKeys[1])
		local resolvedKeys: {any} = if #pathKeys >= 2 then DataUtils.ResolvePathKeys(data, pathKeys) else pathKeys

		if value == nil and #resolvedKeys >= 2 and _GetParentNode(data, resolvedKeys) == nil then
			continue
		end

		DataUtils.SetNestedValue(data, resolvedKeys :: any, CloneForProfile(value))

		if not IsServerOnlyPath(path) then
			BatchModule.ScheduleBatchOperation(player, {
				path = path,
				value = CloneForReplicaAt(path, value),
				keys = if resolvedKeys ~= pathKeys then resolvedKeys else nil,
			})
		end
	end

	return true
end

function PlayerState.BatchSetValues(player: Player, operations: {BatchOperation}): boolean
	local profile, replica = _GetWritableState(player)
	if not profile or not replica then
		return false
	end

	return _BatchSetValuesInternal(player, profile, operations)
end

function PlayerState.BatchUpdateValues(player: Player, operations: {BatchUpdateOperation}): boolean
	local profile, replica = _GetWritableState(player)
	if not profile or not replica then
		return false
	end

	if typeof(operations) ~= "table" then
		warn("[PlayerState] BatchUpdateValues operations must be a table")
		return false
	end

	local batchOperations: {BatchOperation} = {}
	local pendingValues: {[string]: number} = {}

	for _, op in operations do
		if typeof(op) ~= "table" or type(op.path) ~= "string" then
			warn("[PlayerState] BatchUpdateValues operations must be tables with a string path")
			return false
		end

		if op.amount ~= nil and type(op.amount) ~= "number" then
			warn(`[PlayerState] BatchUpdateValues amount for "{op.path}" must be a number`)
			return false
		end

		local currentValue: any = pendingValues[op.path]
		if currentValue == nil then
			local opKeys = GetPathKeys(op.path)
			currentValue = DataUtils.GetNestedValue(_DataForRoot(profile, opKeys[1]), opKeys)
		end

		if typeof(currentValue) ~= "number" then
			warn(`[PlayerState] Cannot {op.operation} non-numeric value at path: {op.path}`)
			return false
		end

		local amount = if op.amount ~= nil then op.amount else 1
		local newValue: number

		if op.operation == "Increment" then
			newValue = currentValue + amount
		elseif op.operation == "Decrement" then
			newValue = currentValue - amount
		else
			warn(`[PlayerState] Invalid operation type: {op.operation}`)
			return false
		end

		pendingValues[op.path] = newValue
		table.insert(batchOperations, {
			path = op.path,
			value = newValue,
		})
	end

	local success = _BatchSetValuesInternal(player, profile, batchOperations)

	BatchModule.FlushBatch(player)

	return success
end

function PlayerState.FlushBatch(player: Player): boolean
	if not Validation.ValidatePlayer(player) then
		return false
	end

	if not _GetWritableReplica(player) then
		return false
	end

	BatchModule.FlushBatch(player)
	return true
end

local function _RejectCollectionPath(path: any, apiName: string): boolean
	if _RejectNonStringArgument(path, apiName, "path") then
		return true
	end

	if _IsLeaderstatsPath(path) then
		warn(`[PlayerState] {apiName} cannot modify leaderstats path "{path}". Change the actual data source that the leaderstat references instead.`)
		return true
	end

	if not _IsValidWritePath(path) then
		warn(`[PlayerState] {apiName} rejected invalid path "{path}"`)
		return true
	end

	return false
end

local function _CloneEntryForReplica(parentPath: string, key: any, value: any): any
	if HAS_NESTED_SERVER_ONLY then
		return CloneForReplicaAt(_ChildPath(parentPath, key), value)
	end

	return CloneForReplica(value)
end

function PlayerState.AddToArray(player: Player, arrayPath: ArrayPath, item: any): boolean
	if _RejectCollectionPath(arrayPath, "AddToArray") then
		return false
	end

	local profile, replica = _GetWritableState(player)
	if not profile or not replica then
		return false
	end

	if _RejectInvalidNumber(item, "AddToArray", arrayPath) then
		return false
	end

	local pathKeys = _ResolveArrayPathKeys(profile, arrayPath)
	local array = DataUtils.GetNestedValue(_DataForRoot(profile, pathKeys[1]), pathKeys)
	if typeof(array) ~= "table" then
		warn(`[PlayerState] AddToArray path "{arrayPath}" is not an array for {player.Name}`)
		return false
	end

	if IsServerOnlyPath(arrayPath) then
		table.insert(array, CloneForProfile(item))
		return true
	end

	_FlushPendingBatch(player)

	table.insert(array, CloneForProfile(item))

	local success, result = ArrayOps.AddToArray(replica, pathKeys, _CloneEntryForReplica(arrayPath, #array, item))
	if not success then
		table.remove(array)
		warn(`[PlayerState] AddToArray operation failed for {player.Name}: {result}`)
		return false
	end

	_SyncTrackedUnder(replica, arrayPath)

	return success
end

function PlayerState.RemoveFromArray(player: Player, arrayPath: ArrayPath, index: number): boolean
	if _RejectCollectionPath(arrayPath, "RemoveFromArray") then
		return false
	end

	local profile, replica = _GetWritableState(player)
	if not profile or not replica then
		return false
	end

	local pathKeys = _ResolveArrayPathKeys(profile, arrayPath)
	local array = DataUtils.GetNestedValue(_DataForRoot(profile, pathKeys[1]), pathKeys)
	if typeof(array) ~= "table" then
		warn(`[PlayerState] RemoveFromArray path "{arrayPath}" is not an array for {player.Name}`)
		return false
	end

	if not _IsArrayIndex(index, #array) then
		warn(`[PlayerState] RemoveFromArray index {index} is out of range for "{arrayPath}" ({#array} items) for {player.Name}`)
		return false
	end

	if IsServerOnlyPath(arrayPath) then
		table.remove(array, index)
		return true
	end

	_FlushPendingBatch(player)

	local previousLength = #array
	local removedLocally, removedValue = pcall(table.remove, array, index)
	if not removedLocally then
		warn(`[PlayerState] RemoveFromArray operation failed for {player.Name}: {removedValue}`)
		return false
	end

	local success, result = ArrayOps.RemoveFromArray(replica, pathKeys, index)
	if not success then
		if #array < previousLength then
			table.insert(array, index, removedValue)
		end
		warn(`[PlayerState] RemoveFromArray operation failed for {player.Name}: {result}`)
		return false
	end

	_SyncTrackedUnder(replica, arrayPath)

	return success
end

function PlayerState.UpdateArrayItem(player: Player, arrayPath: ArrayPath, index: number, newItem: any): boolean
	if _RejectCollectionPath(arrayPath, "UpdateArrayItem") then
		return false
	end

	local profile, replica = _GetWritableState(player)
	if not profile or not replica then
		return false
	end

	if _RejectInvalidNumber(newItem, "UpdateArrayItem", arrayPath) then
		return false
	end

	local pathKeys = _ResolveArrayPathKeys(profile, arrayPath)
	local array = DataUtils.GetNestedValue(_DataForRoot(profile, pathKeys[1]), pathKeys)
	if typeof(array) ~= "table" then
		warn(`[PlayerState] UpdateArrayItem path "{arrayPath}" is not an array for {player.Name}`)
		return false
	end

	if not _IsArrayIndex(index, #array + 1) then
		warn(`[PlayerState] UpdateArrayItem index {index} is out of range for "{arrayPath}" ({#array} items) for {player.Name}`)
		return false
	end

	if _WouldLeaveArrayHole(array, index, newItem) then
		_WarnArrayHole("UpdateArrayItem", _ChildPath(arrayPath, index))
		return false
	end

	if IsServerOnlyPath(arrayPath) then
		array[index] = CloneForProfile(newItem)
		return true
	end

	_FlushPendingBatch(player)

	local previousItem = array[index]
	array[index] = CloneForProfile(newItem)

	local success = ArrayOps.UpdateArrayItem(replica, pathKeys, index, _CloneEntryForReplica(arrayPath, index, newItem))
	if not success then
		array[index] = previousItem
		warn(`[PlayerState] UpdateArrayItem operation failed for {player.Name}`)
		return false
	end

	_SyncTrackedUnder(replica, arrayPath)

	return true
end

local function _RejectDictKey(key: any, apiName: string): boolean
	if type(key) == "string" or type(key) == "number" then
		return false
	end

	warn(`[PlayerState] {apiName} key must be a string or number, got {typeof(key)}`)
	return true
end

function PlayerState.SetInDict(player: Player, dictPath: DictPath, key: string | number, value: any): boolean
	if _RejectCollectionPath(dictPath, "SetInDict") or _RejectDictKey(key, "SetInDict") then
		return false
	end

	local profile, replica = _GetWritableState(player)
	if not profile or not replica then
		return false
	end

	if _RejectInvalidNumber(value, "SetInDict", dictPath) then
		return false
	end

	local pathKeys = _ResolveArrayPathKeys(profile, dictPath)
	local prior = DataUtils.GetNestedValue(_DataForRoot(profile, pathKeys[1]), pathKeys)

	if prior ~= nil and typeof(prior) ~= "table" then
		warn(`[PlayerState] SetInDict path "{dictPath}" is not a dictionary for {player.Name}`)
		return false
	end

	if prior == nil and not DataUtils.CanSetNestedValue(_DataForRoot(profile, pathKeys[1]), pathKeys) then
		warn(`[PlayerState] SetInDict failed for {player.Name}: "{dictPath}" goes through a value that is not a table`)
		return false
	end

	local entryKey = _ResolveDictKey(prior, key)
	if prior ~= nil and _WouldLeaveArrayHole(prior, entryKey, value) then
		_WarnArrayHole("SetInDict", _ChildPath(dictPath, entryKey))
		return false
	end

	if IsServerOnlyPath(dictPath) or (HAS_NESTED_SERVER_ONLY and IsServerOnlyPath(_ChildPath(dictPath, entryKey))) then
		if prior == nil then
			DataUtils.SetNestedValue(profile.Data, pathKeys, {[entryKey] = CloneForProfile(value)})
			warn(`[PlayerState] Created new dictionary at path "{dictPath}" for {player.Name}`)
		else
			prior[entryKey] = CloneForProfile(value)
		end

		return true
	end

	_FlushPendingBatch(player)

	if not _ReplicaParentExists(replica, pathKeys) then
		warn(`[PlayerState] SetInDict operation failed for {player.Name}`)
		return false
	end

	if SKIP_UNCHANGED_WRITES and prior ~= nil and _IsUnchangedPrimitive(prior[entryKey], value) then
		return true
	end

	local previousEntry = if prior ~= nil then prior[entryKey] else nil
	if prior == nil then
		DataUtils.SetNestedValue(_DataForRoot(profile, pathKeys[1]), pathKeys, {[entryKey] = CloneForProfile(value)})
	else
		prior[entryKey] = CloneForProfile(value)
	end

	local success = DictOps.SetInDict(replica, pathKeys, entryKey, _CloneEntryForReplica(dictPath, entryKey, value))

	if not success then
		if prior == nil then
			DataUtils.SetNestedValue(_DataForRoot(profile, pathKeys[1]), pathKeys, nil)
		else
			prior[entryKey] = previousEntry
		end
		warn(`[PlayerState] SetInDict operation failed for {player.Name}`)
		return false
	end

	if prior == nil then
		warn(`[PlayerState] Created new dictionary at path "{dictPath}" for {player.Name}`)
	end

	_SyncTrackedUnder(replica, dictPath)

	return true
end

function PlayerState.GetFromDict(player: Player, dictPath: DictPath, key: string | number): any
	if _RejectNonStringArgument(dictPath, "GetFromDict", "path") or _RejectDictKey(key, "GetFromDict") then
		return nil
	end

	local profile = _GetPlayerProfile(player)
	if not profile then
		return nil
	end

	local stringKey = if typeof(key) == "number" then tostring(key) else key

	local currentDict
	local dotIndex = string.find(dictPath, ".", 1, true)
	local data: any = profile.Data
	local capture = savesInFlight[profile]
	if capture ~= nil and RUNTIME_ROOT_LOOKUP[if dotIndex then string.sub(dictPath, 1, dotIndex - 1) else dictPath] == true then
		data = capture
	end

	if not dotIndex then
		currentDict = data[dictPath]
	else
		currentDict = GetNestedValue(data, dictPath)
	end

	if typeof(currentDict) ~= "table" then
		return nil
	end

	local result = currentDict[stringKey]
	if result == nil then
		if typeof(key) == "number" then
			result = currentDict[key]
		else
			local numericKey = tonumber(key)
			if numericKey ~= nil and tostring(numericKey) == key then
				result = currentDict[numericKey]
			end
		end
	end

	if AUTO_CLONE_TABLES and typeof(result) == "table" then
		return Utils.DeepClone(result)
	end

	return result
end

function PlayerState.RemoveFromDict(player: Player, dictPath: DictPath, key: string | number): boolean
	if _RejectCollectionPath(dictPath, "RemoveFromDict") or _RejectDictKey(key, "RemoveFromDict") then
		return false
	end

	local profile, replica = _GetWritableState(player)
	if not profile or not replica then
		return false
	end

	local pathKeys = _ResolveArrayPathKeys(profile, dictPath)
	local dict = DataUtils.GetNestedValue(_DataForRoot(profile, pathKeys[1]), pathKeys)

	if typeof(dict) ~= "table" then
		warn(`[PlayerState] RemoveFromDict failed - path is not a dictionary for {player.Name}`)
		return false
	end

	local entryKey = _ResolveDictKey(dict, key)
	if _WouldLeaveArrayHole(dict, entryKey, nil) then
		warn(`[PlayerState] RemoveFromDict can't remove index {entryKey} from "{dictPath}" because it would leave a hole in the array. Use RemoveFromArray instead`)
		return false
	end

	if IsServerOnlyPath(dictPath) or (HAS_NESTED_SERVER_ONLY and IsServerOnlyPath(_ChildPath(dictPath, entryKey))) then
		dict[entryKey] = nil
		return true
	end

	_FlushPendingBatch(player)

	local previousEntry = dict[entryKey]
	dict[entryKey] = nil

	local success = DictOps.RemoveFromDict(replica, pathKeys, entryKey)

	if not success then
		dict[entryKey] = previousEntry
		warn(`[PlayerState] RemoveFromDict failed - path is not a dictionary for {player.Name}`)
		return false
	end

	_SyncTrackedUnder(replica, dictPath)

	return true
end

function PlayerState.GetReplica(player: Player): ReplicaInstance?
	return _GetPlayerReplica(player)
end

function PlayerState.GetProfile(player: Player): ProfileStoreProfile?
	return _GetPlayerProfile(player)
end

function PlayerState.GetAll(player: Player): PlayerData?
	if not Validation.ValidatePlayer(player) then
		local profile = profiles[player]
		if profile and Validation.ValidateProfile(profile) then
			return profile.Data
		end
		return nil
	end

	local profile = _GetPlayerProfile(player)
	if not profile then
		return nil
	end

	return profile.Data
end

function PlayerState.IsPlayerDataReady(player: Player): boolean
	return Validation.ValidatePlayer(player) and Validation.ValidateProfile(profiles[player]) and Validation.ValidateReplica(replicas[player])
end

function PlayerState.ClearPathCache(): ()
	PathCacheModule.ClearCache()
end

ColdApi.Install(PlayerState, {
	Config = CONFIG,
	ServerConfig = serverConfig,
	ProfileStore = profileStore,
	LeaderboardModule = LeaderboardModule,
	BatchModule = BatchModule,
	IsLeaderboardEnabled = _IsLeaderboardEnabled,
	GetWritableReplica = _GetWritableReplica,
	IsValidWritePath = _IsValidWritePath,
	IsLeaderstatsPath = _IsLeaderstatsPath,
	RejectInvalidNumber = _RejectInvalidNumber,
	GetPathKeys = GetPathKeys,
	GetNestedValue = GetNestedValue,
})

function PlayerState.Increment(player: Player, path: ValuePath, amount: number?): boolean
	if not player then
		warn("[PlayerState] Invalid player for Increment")
		return false
	end

	if _RejectNonStringArgument(path, "Increment", "path") then
		return false
	end

	if amount ~= nil and type(amount) ~= "number" then
		warn(`[PlayerState] Increment amount must be a number, got {typeof(amount)}`)
		return false
	end

	local profile, replica = _GetWritableState(player)
	if not profile or not replica then
		return false
	end

	local pathKeys = GetPathKeys(path)
	local currentValue = DataUtils.GetNestedValue(_DataForRoot(profile, pathKeys[1]), pathKeys)
	if typeof(currentValue) ~= "number" then
		warn(`[PlayerState] Cannot increment non-numeric value at path: {path}`)
		return false
	end

	local incrementAmount = if amount ~= nil then amount else 1
	local newValue = currentValue + incrementAmount

	return _SetPathKeysInternal(player, profile, replica, path, pathKeys, newValue)
end

function PlayerState.Decrement(player: Player, path: ValuePath, amount: number?): boolean
	if amount ~= nil and type(amount) ~= "number" then
		warn(`[PlayerState] Decrement amount must be a number, got {typeof(amount)}`)
		return false
	end

	local decrementAmount = if amount ~= nil then amount else 1

	return PlayerState.Increment(player, path, -decrementAmount)
end

Players.PlayerRemoving:Connect(Lifecycle.ReleasePlayer)

game:BindToClose(Lifecycle.HandleClose)

DebugState.GetServerCounts = function(): {[string]: number}
	local function count(map: {[any]: any}): number
		local total = 0
		for _ in map do
			total += 1
		end
		return total
	end

	local leaderboardCounts = LeaderboardModule.GetDebugCounts()

	return {
		replicas = count(replicas),
		profiles = count(profiles),
		loadedProfileUserIds = count(loadedProfileUserIds),
		mutationBlockedByPlayer = count(mutationBlockedByPlayer),
		initInFlight = count(initInFlight),
		releasingPlayers = count(releasingPlayers),
		pendingReadyConnections = count(pendingReadyConnections),
		saveDataThrottles = count(saveDataThrottles),
		playerRegistries = count(playerRegistries),
		dataWaiters = count(dataWaiters),
		newReadyPlayerListeners = (ReplicaServer.NewReadyPlayer :: any):GetListenerCount(),
		leaderboardPending = leaderboardCounts.pending,
		leaderboardLastWritten = leaderboardCounts.lastWritten,
		leaderboardWarned = leaderboardCounts.warned,
	}
end

PlayerState.BeforeSave = BeforeSave
PlayerState.BeforeRelease = BeforeRelease
PlayerState.ProfileLoaded = ProfileLoaded
PlayerState.ProfileUnloaded = ProfileUnloaded
PlayerState.MigrationResult = MigrationResult

local featureInternals = {
	Config = CONFIG,
	RunBatchUnbounded = BatchModule.RunUnbounded,
	GetProfileStore = function(): ProfileStoreInstance
		return profileStore
	end,
	LeaderboardModule = LeaderboardModule,
	GetPathKeys = GetPathKeys,
	IsServerOnlyPath = IsServerOnlyPath,
	IsLeaderstatsPath = _IsLeaderstatsPath,
	IsValidWritePath = _IsValidWritePath,
	RuntimeRoots = RUNTIME_NON_PERSISTENT_ROOTS,
	ServerOnlyRoots = SERVER_ONLY_ROOTS,
	IsShuttingDown = _IsShuttingDown,
	GetLoadedProfileUserId = function(player: Player): number?
		return loadedProfileUserIds[player]
	end,
	IsMutationBlocked = function(player: Player): boolean
		return mutationBlockedByPlayer[player] == true
	end,
	GetRuntimeCapture = function(profile: any): {[string]: any}?
		return savesInFlight[profile]
	end,
	IsTestPlayer = TestPlayers.IsTestPlayer,
	DataUtils = DataUtils,
	Utils = Utils,
}

for _, feature in {
	require(script.Parent.Internal.Server.Features.UserDeletion),
	require(script.Parent.Internal.Server.Features.TimedLeaderboards),
	require(script.Parent.Internal.Server.Features.EconomyAnalytics),
	require(script.Parent.Internal.Server.Features.PublicData),
	require(script.Parent.Internal.Server.Features.Update),
	require(script.Parent.Internal.Server.Features.Transfer),
	require(script.Parent.Internal.Server.Features.DataSize),
} :: {any} do
	feature.Install(PlayerState, featureInternals)
end

require(script.Parent.Internal.Shared.ListenerHelpers).InstallServer(PlayerState, featureInternals)

_SetupRemoteModules(PlayerState)

return PlayerState
