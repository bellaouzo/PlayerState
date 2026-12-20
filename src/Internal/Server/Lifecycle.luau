--!strict

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local Utils = require(script.Parent.Parent.Shared.Utils)
local Validation = require(script.Parent.Validation)
local DataUtils = require(script.Parent.DataUtils)
local Leaderstats = require(script.Parent.Leaderstats)
local DataWipe = require(script.Parent.DataWipe)
local LegacyMigration = require(script.Parent.LegacyMigration)
local TestPlayers = require(script.Parent.TestPlayers)
local State = require(script.Parent.State)

type PlayerData = any
type ProfileStoreProfile = any
type MigrationResultInfo = LegacyMigration.MigrationResult

local replicas = State.replicas
local profiles = State.profiles
local loadedProfileUserIds = State.loadedProfileUserIds
local mutationBlockedByPlayer = State.mutationBlockedByPlayer
local initInFlight = State.initInFlight
local releasingPlayers = State.releasingPlayers
local pendingReadyConnections = State.pendingReadyConnections
local saveDataThrottles = State.saveDataThrottles
local releasedPlayers = State.releasedPlayers
local endedProfiles = State.endedProfiles
local playerRegistries = State.playerRegistries
local dataWaiters = State.dataWaiters
local loadedProfiles = State.loadedProfiles
local testPlayerSeeds = State.testPlayerSeeds
local Flags = State.Flags

local savesInFlight: {[any]: {[string]: any}} = DataUtils.PendingRuntimeCaptures

local PlayerState: any
local CONFIG: any
local ProfileService: any
local ReplicaServer: any
local profileStore: any
local PlayerDataToken: any
local LeaderboardModule: any
local BatchModule: any
local BeforeSave: any
local BeforeRelease: any
local ProfileLoaded: any
local ProfileUnloaded: any
local MigrationResult: any
local _IsShuttingDown: () -> boolean
local _IsLeaderboardEnabled: () -> boolean
local _GetPlayerProfile: (player: Player) -> ProfileStoreProfile?
local _DataForRoot: (profile: ProfileStoreProfile, root: string) -> any
local _IsValidWritePath: (path: any) -> boolean
local _IsLeaderstatsPath: (path: string) -> boolean
local _ReplicaWrite: (method: any, replica: any, ...any) -> boolean
local GetPathKeys: (path: string) -> {string}
local GetNestedValue: (data: any, path: string) -> any
local SERVER_ONLY_ROOTS: {string}
local RUNTIME_NON_PERSISTENT_ROOTS: {string}
local CLEAN_KEEP_ROOTS: {string}
local SAVE_DATA_MIN_INTERVAL: number
local START_SESSION_TIMEOUT: number
local RELEASE_FLAG_LIFETIME: number
local _ResolveViewedUserSettings: () -> (number, boolean)
local leaderboardPeriodicStarted = false

local Lifecycle = {}

local function _FireReleaseHooks(player: Player, data: PlayerData)
	if releasedPlayers[player] then
		return
	end

	releasedPlayers[player] = true
	BeforeRelease:Fire(player, data)
	BeforeSave:Fire(player, data)
end

local function _EndProfileSession(profile: ProfileStoreProfile): ()
	if endedProfiles[profile] then
		return
	end

	endedProfiles[profile] = true
	profile:EndSession()
end

local function _SetupRuntimeSaveProtection(profile: ProfileStoreProfile): ()
	DataUtils.AttachRuntimeSaveProtection(profile, RUNTIME_NON_PERSISTENT_ROOTS, (ProfileService :: any).OnError)
end

local function _WakeDataWaiters(player: Player): ()
	local waiters = dataWaiters[player]
	if not waiters then
		return
	end

	dataWaiters[player] = nil
	for waiter in waiters do
		if not waiter.done then
			waiter.done = true
			task.spawn(waiter.thread)
		end
	end
end

local function _ResolveEffectiveProfileUserId(player: Player, viewedUserId: number): number
	if viewedUserId == 0 then
		return player.UserId
	end

	if not RunService:IsStudio() then
		warn("[PlayerState] CONFIG.ViewedUser.ViewedUserId is Studio-only. Falling back to player's own profile.")
		return player.UserId
	end

	return viewedUserId
end

local function _SetLoadError(player: Player, reason: string): ()
	pcall(player.SetAttribute, player, "PlayerStateLoadError", reason)
end

function Lifecycle.Init(player: Player, existingData: PlayerData?): boolean
	if not Validation.ValidatePlayer(player) then return false end

	if profiles[player] or replicas[player] then
		warn(`[PlayerState] {player.Name} already initialized`)
		return false
	end

	if existingData then
		error("[PlayerState] existingData is not supported")
	end

	if initInFlight[player] then
		warn(`[PlayerState] Init already running for {player.Name}`)
		return false
	end

	initInFlight[player] = true

	local viewedUserId, viewedReadOnly = _ResolveViewedUserSettings()
	local effectiveProfileUserId = _ResolveEffectiveProfileUserId(player, viewedUserId)
	local profileKey = CONFIG.Profile.Key .. "_" .. effectiveProfileUserId
	local isViewingAnotherUser = effectiveProfileUserId ~= player.UserId
	local isMutationBlocked = isViewingAnotherUser and viewedReadOnly

	if isViewingAnotherUser then
		local viewedModeLabel = if viewedReadOnly then "read-only" else "writable"
		local viewedUserDisplay = tostring(effectiveProfileUserId)
		local ok, viewedUsername = pcall(Players.GetNameFromUserIdAsync, Players, effectiveProfileUserId :: any)
		if ok and type(viewedUsername) == "string" then
			viewedUserDisplay = `{viewedUsername} ({effectiveProfileUserId})`
		end

		print(`[PlayerState] {player.Name} is loading viewed profile {viewedUserDisplay} ({viewedModeLabel}).`)
	end

	local function isLoadCancelled(): boolean
		return _IsShuttingDown() or releasingPlayers[player] == true or player.Parent ~= Players
	end

	local isTestPlayer = TestPlayers.IsTestPlayer(player)

	local function attach(profile: ProfileStoreProfile)
		if isViewingAnotherUser and not isTestPlayer then
			LeaderboardModule.SetUserExcluded(player.UserId, true)
		end

		profiles[player] = profile
		loadedProfileUserIds[player] = effectiveProfileUserId
		mutationBlockedByPlayer[player] = isMutationBlocked

		_SetupRuntimeSaveProtection(profile)

		if replicas[player] then
			pcall(replicas[player].Destroy, replicas[player])
		end
		local replica = ReplicaServer.New({
			Token = PlayerDataToken,
			Data = DataUtils.CloneWithoutRoots(profile.Data, SERVER_ONLY_ROOTS),
			Tags = { UserId = player.UserId, PlayerName = player.Name },
		})
		replicas[player] = replica

		if _IsLeaderboardEnabled() and not isTestPlayer then
			LeaderboardModule.EnqueueTrackedStatsFromReplica(replica)
		end

		local previousReadyConnection = pendingReadyConnections[player]
		if previousReadyConnection then
			pendingReadyConnections[player] = nil
			previousReadyConnection:Disconnect()
		end

		if ReplicaServer.ReadyPlayers[player] then
			replica:Subscribe(player)
		else
			local conn: typeof(ReplicaServer.NewReadyPlayer:Connect(function(_: Player) end))
			conn = ReplicaServer.NewReadyPlayer:Connect(function(p: Player)
				if p ~= player then
					return
				end

				conn:Disconnect()
				if pendingReadyConnections[player] == conn then
					pendingReadyConnections[player] = nil
				end

				if replica:IsActive() then
					replica:Subscribe(player)
				end
			end)
			pendingReadyConnections[player] = conn
		end

		if not isTestPlayer then
			local ls = if typeof((profile.Data :: any).leaderstats) == "table" then player:FindFirstChild("leaderstats") else nil
			if ls then
				pcall(function()
					ls:Destroy()
				end)
			end

			Leaderstats.SetupLeaderstatsSync(
				player,
				replica,
				function(p: Player)
					return profiles[p]
				end,
				Validation.ValidateProfile,
				GetNestedValue,
				CONFIG.LeaderstatsOrder,
				SERVER_ONLY_ROOTS
			)
		end

		if _IsLeaderboardEnabled() and not isTestPlayer then
			if not leaderboardPeriodicStarted then
				leaderboardPeriodicStarted = true
				LeaderboardModule.StartPeriodicUpdates()
			else
				task.spawn(LeaderboardModule.SyncReplicaLeaderboardRanks, player, replica)
			end
		end

		local registry = playerRegistries[player]
		if registry then
			registry:Bind(replica)
		end

		loadedProfiles[profile] = true
		ProfileLoaded:Fire(player, profile.Data)

		_WakeDataWaiters(player)
	end

	local function startSession(): (boolean, any)
		local sessionStart = os.clock()
		local sessionOptions = {
			Cancel = function(): boolean
				return isLoadCancelled() or os.clock() - sessionStart >= START_SESSION_TIMEOUT
			end,
		}

		if isTestPlayer then
			local mockStore = (profileStore :: any).Mock or profileStore
			local ok, prof = pcall(function()
				return mockStore:StartSessionAsync(`PlayerStateTest_{player.UserId}`, sessionOptions)
			end)
			if not ok or not prof then
				return ok, prof
			end

			local seed = testPlayerSeeds[player]
			testPlayerSeeds[player] = nil
			if typeof(seed) == "table" then
				local data = prof.Data :: any
				for key, value in Utils.DeepClone(seed) do
					data[key] = value
				end
			end

			return true, prof
		end

		if not isMutationBlocked then
			return pcall(function()
				return profileStore:StartSessionAsync(profileKey, sessionOptions)
			end)
		end

		local readOk, viewedProfile = pcall(function()
			return profileStore:GetAsync(profileKey)
		end)
		if not readOk then
			return false, viewedProfile
		end

		local viewStore = (profileStore :: any).Mock or profileStore
		local ok, prof = pcall(function()
			return viewStore:StartSessionAsync(`PlayerStateView_{effectiveProfileUserId}_{player.UserId}`, sessionOptions)
		end)
		if not ok or not prof then
			return ok, prof
		end

		local viewedData = if viewedProfile then viewedProfile.Data else nil
		if typeof(viewedData) == "table" then
			local data = prof.Data :: any
			table.clear(data)
			for key, value in Utils.DeepClone(viewedData) do
				data[key] = value
			end
		else
			warn(`[PlayerState] No saved data found for viewed user {effectiveProfileUserId}; showing default data.`)
		end

		return true, prof
	end

	local function openSession(): (ProfileStoreProfile?, string?)
		local ok, profOrErr = startSession()

		if not ok or not profOrErr then
			if not isLoadCancelled() then
				warn(`[PlayerState] StartSession failed for {player.Name}: {profOrErr}`)
			end
			return nil, nil
		end

		local prof: ProfileStoreProfile = profOrErr
		local migrationResult: MigrationResultInfo
		local loadedSnapshot = Utils.DeepClone(prof.Data)

		local function releaseUnchanged(): ()
			local data = prof.Data :: any
			if typeof(data) == "table" and typeof(loadedSnapshot) == "table" then
				table.clear(data)
				for key, value in loadedSnapshot do
					data[key] = value
				end
			end
			pcall(prof.EndSession, prof)
		end

		local setupOk, setupErr = pcall(function()
			prof:AddUserId(effectiveProfileUserId)
			prof:Reconcile()

			if CONFIG.CleanExtraFields then
				DataUtils.CleanData(prof.Data, CONFIG.Profile.Template, CLEAN_KEEP_ROOTS)
			end

			migrationResult = LegacyMigration.TryMigrateProfile(
				prof.Data,
				CONFIG.Profile.Template,
				effectiveProfileUserId,
				player,
				CONFIG.LegacyDataStore,
				RUNTIME_NON_PERSISTENT_ROOTS
			)

			if migrationResult.applied and CONFIG.CleanExtraFields then
				DataUtils.CleanData(prof.Data, CONFIG.Profile.Template, CLEAN_KEEP_ROOTS)
			end

			local templateLeaderstats = (CONFIG.Profile.Template :: any).leaderstats
			if typeof(templateLeaderstats) == "table" then
				(prof.Data :: any).leaderstats = Utils.DeepClone(templateLeaderstats)
			else
				(prof.Data :: any).leaderstats = nil
			end

			DataUtils.RemoveRuntimeRoots(prof.Data, RUNTIME_NON_PERSISTENT_ROOTS)
			DataUtils.ApplyRuntimeRootDefaults(prof.Data, CONFIG.Profile.Template, RUNTIME_NON_PERSISTENT_ROOTS)
		end)

		if not setupOk then
			warn(`[PlayerState] Profile setup failed for {player.Name}: {setupErr}`)
			releaseUnchanged()
			return nil, nil
		end

		local migrationReason = migrationResult.reason
		local dataStoresReachable = not isTestPlayer
			and not isMutationBlocked
			and CONFIG.DataStore.Scope ~= "Testing"
			and (ProfileService :: any).DataStoreState == "Access"
		if LegacyMigration.ShouldKickOnFailure(CONFIG.LegacyDataStore, migrationReason, dataStoresReachable) then
			if migrationReason == "fetch_failed" then
				warn(`[PlayerState] Legacy data for {player.Name} could not be read; releasing the session so it can be migrated on rejoin`)
			else
				warn(`[PlayerState] Legacy migration for {player.Name} failed ({migrationReason}); releasing the session because LegacyDataStore.advanced.kickOnFailure is on`)
			end
			releaseUnchanged()
			return nil, "legacy_fetch_failed"
		end

		MigrationResult:Fire(player, migrationResult, prof.Data)

		return prof, nil
	end

	local function bindMessageHandler(profile: ProfileStoreProfile)
		profile:MessageHandler(function(message, processed)
			if profiles[player] ~= profile or not profile:IsActive() then
				return
			end

			if mutationBlockedByPlayer[player] == true then
				return
			end

			if typeof(message) ~= "table" then
				return
			end

			if message.Type == "SetData" then
				local path = message.Path
				if
					type(path) ~= "string"
					or not _IsValidWritePath(path)
					or _IsLeaderstatsPath(path)
					or DataUtils.IsPathInRuntimeRoots(path, RUNTIME_NON_PERSISTENT_ROOTS)
					or Validation.ContainsInvalidNumber(message.Value)
				then
					warn(`[PlayerState] Dropped invalid offline SetData message for "{path}" for {player.Name}`)
					processed()
					return
				end

				local messageKeys = GetPathKeys(path)
				if #messageKeys >= 2 then
					local messageData = _DataForRoot(profile, messageKeys[1])
					if not DataUtils.CanSetNestedValue(messageData, DataUtils.ResolvePathKeys(messageData, messageKeys)) then
						warn(`[PlayerState] Dropped offline SetData message for "{path}" for {player.Name}: the path goes through a value that is not a table`)
						processed()
						return
					end
				end

				if PlayerState.SetPath(player, path, message.Value) then
					processed()
				else
					warn(`[PlayerState] Offline SetData message for "{path}" could not be applied for {player.Name}; it will be retried on the next load`)
				end
			elseif message.Type == "WipeData" then
				DataWipe.ApplyWipeMessage(player, profile, CONFIG, replicas, BatchModule.DropPlayerBatch, _ReplicaWrite, PlayerState)
				processed()
			end
		end)
	end

	local function bindProfileHooks(profile: ProfileStoreProfile)
		profile.OnSessionEnd:Connect(function()
			if loadedProfiles[profile] then
				loadedProfiles[profile] = nil
				local runtimeCapture = savesInFlight[profile]
				if runtimeCapture ~= nil then
					DataUtils.RestoreRuntimeRoots(profile.Data, runtimeCapture)
					ProfileUnloaded:Fire(player, profile.Data)
					DataUtils.RemoveRuntimeRoots(profile.Data, RUNTIME_NON_PERSISTENT_ROOTS)
				else
					ProfileUnloaded:Fire(player, profile.Data)
				end
			end

			if _IsShuttingDown() or releasingPlayers[player] or profiles[player] ~= profile then
				return
			end

			if player:IsDescendantOf(Players) then
				_SetLoadError(player, "SessionEnded")
				player:Kick("Profile session ended - rejoin to continue playing")
			end
		end)
	end

	local profile, failureReason = openSession()
	if not profile then
		initInFlight[player] = nil
		if player:IsDescendantOf(Players) and not _IsShuttingDown() then
			if failureReason == "legacy_fetch_failed" then
				_SetLoadError(player, "LegacyDataUnavailable")
				player:Kick("Couldn't load your saved data - please rejoin")
			else
				_SetLoadError(player, "LoadFailed")
				player:Kick("Failed to load data - please rejoin")
			end
		end

		return false
	end

	bindProfileHooks(profile)

	if not player:IsDescendantOf(Players) or releasingPlayers[player] or _IsShuttingDown() then
		DataUtils.RemoveRuntimeRoots(profile.Data, RUNTIME_NON_PERSISTENT_ROOTS)
		profile:EndSession()
		initInFlight[player] = nil

		return false
	end

	if not profile:IsActive() then
		initInFlight[player] = nil
		_SetLoadError(player, "SessionEnded")
		player:Kick("Profile session ended - rejoin to continue playing")

		return false
	end

	attach(profile)
	bindMessageHandler(profile)

	initInFlight[player] = nil
	return true
end

function Lifecycle.SaveData(player: Player): boolean
	local profile = _GetPlayerProfile(player)
	if not profile then
		return false
	end

	BeforeSave:Fire(player, profile.Data)

	if not profile:IsActive() then
		return false
	end

	local throttle = saveDataThrottles[player]
	if not throttle then
		throttle = { lastSaveAt = -math.huge, deferred = nil }
		saveDataThrottles[player] = throttle
	end

	if throttle.deferred then
		return true
	end

	local now = os.clock()
	local remaining = throttle.lastSaveAt + SAVE_DATA_MIN_INTERVAL - now
	if remaining <= 0 then
		throttle.lastSaveAt = now
		profile:Save()
		return true
	end

	throttle.deferred = task.delay(remaining, function()
		throttle.deferred = nil
		if saveDataThrottles[player] ~= throttle or profiles[player] ~= profile or not profile:IsActive() then
			return
		end

		throttle.lastSaveAt = os.clock()
		profile:Save()
	end)

	return true
end

local function _ReleasePlayer(player: Player): ()
	releasingPlayers[player] = true

	local readyConnection = pendingReadyConnections[player]
	if readyConnection then
		pendingReadyConnections[player] = nil
		readyConnection:Disconnect()
	end

	local releasingProfile = profiles[player]
	local loadedUserId = loadedProfileUserIds[player]
	local wasViewingAnotherUser = loadedUserId ~= nil and loadedUserId ~= player.UserId
	local sessionTakenOver = releasingProfile ~= nil
		and endedProfiles[releasingProfile] ~= true
		and not _IsShuttingDown()
		and not releasingProfile:IsActive()
	local isTestPlayer = TestPlayers.IsTestPlayer(player)

	if sessionTakenOver and not isTestPlayer then
		LeaderboardModule.SetUserExcluded(player.UserId, true)
	end

	if releasingProfile and not sessionTakenOver then
		_FireReleaseHooks(player, releasingProfile.Data)
	end

	BatchModule.ClearPlayerBatch(player)

	LeaderboardModule.UpdatePlayerLeaderboard(player)

	if (sessionTakenOver or wasViewingAnotherUser) and not isTestPlayer then
		LeaderboardModule.SetUserExcluded(player.UserId, false)
	end

	if profiles[player] then
		_EndProfileSession(profiles[player])
		profiles[player] = nil
	end
	loadedProfileUserIds[player] = nil
	mutationBlockedByPlayer[player] = nil
	local saveThrottle = saveDataThrottles[player]
	if saveThrottle then
		saveDataThrottles[player] = nil
		if saveThrottle.deferred then
			task.cancel(saveThrottle.deferred)
			saveThrottle.deferred = nil
		end
	end

	if replicas[player] then
		replicas[player]:Destroy()
		replicas[player] = nil
	end

	local registry = playerRegistries[player]
	if registry then
		playerRegistries[player] = nil
		registry:Clear()
	end

	_WakeDataWaiters(player)

	releasedPlayers[player] = nil

	task.delay(RELEASE_FLAG_LIFETIME, function()
		releasingPlayers[player] = nil
		initInFlight[player] = nil
	end)
end

Lifecycle.ReleasePlayer = _ReleasePlayer

local function _RemoveTestPlayer(player: any, _message: string?): ()
	if player.Parent == nil then
		return
	end

	player.Parent = nil
	testPlayerSeeds[player] = nil
	_ReleasePlayer(player)
	Flags.activeTestPlayers = math.max(Flags.activeTestPlayers - 1, 0)
end

function Lifecycle.CreateTestPlayer(data: {[string]: any}?, name: string?): Player?
	if data ~= nil and typeof(data) ~= "table" then
		warn("[PlayerState] CreateTestPlayer data must be a table or nil")
		return nil
	end

	local userId = TestPlayers.NextUserId()
	local displayName = if type(name) == "string" and name ~= "" then name else `TestPlayer{-userId}`
	local player = TestPlayers.New(userId, displayName, _RemoveTestPlayer)

	Flags.activeTestPlayers += 1
	LeaderboardModule.SetUserExcluded(userId, true)
	testPlayerSeeds[player] = data

	if not PlayerState.Init(player) then
		_RemoveTestPlayer(player)
		return nil
	end

	return player :: Player
end

function Lifecycle.RemoveTestPlayer(player: Player): boolean
	if not TestPlayers.IsTestPlayer(player) then
		warn("[PlayerState] RemoveTestPlayer only accepts players made with CreateTestPlayer")
		return false
	end

	_RemoveTestPlayer(player)
	return true
end

function Lifecycle.IsTestPlayer(player: Player): boolean
	return TestPlayers.IsTestPlayer(player)
end

function Lifecycle.HandleClose(): ()
	Flags.isShuttingDown = true

	for player, profile in profiles do
		if profile then
			_FireReleaseHooks(player, profile.Data)
		end
	end

	for player in profiles do
		BatchModule.ProcessBatchOperations(player)
	end

	LeaderboardModule.CancelPeriodicUpdates()

	LeaderboardModule.UpdateAllLeaderboards()

	for _, profile in profiles do
		if profile then
			_EndProfileSession(profile)
		end
	end

	LeaderboardModule.FlushPendingWrites(20)
end

function Lifecycle.Install(playerState: any, ctx: any): ()
	PlayerState = playerState
	CONFIG = ctx.Config
	ProfileService = ctx.ProfileService
	ReplicaServer = ctx.ReplicaServer
	profileStore = ctx.ProfileStore
	PlayerDataToken = ctx.PlayerDataToken
	LeaderboardModule = ctx.LeaderboardModule
	BatchModule = ctx.BatchModule
	BeforeSave = ctx.BeforeSave
	BeforeRelease = ctx.BeforeRelease
	ProfileLoaded = ctx.ProfileLoaded
	ProfileUnloaded = ctx.ProfileUnloaded
	MigrationResult = ctx.MigrationResult
	_IsShuttingDown = ctx.IsShuttingDown
	_IsLeaderboardEnabled = ctx.IsLeaderboardEnabled
	_GetPlayerProfile = ctx.GetPlayerProfile
	_DataForRoot = ctx.DataForRoot
	_IsValidWritePath = ctx.IsValidWritePath
	_IsLeaderstatsPath = ctx.IsLeaderstatsPath
	_ReplicaWrite = ctx.ReplicaWrite
	GetPathKeys = ctx.GetPathKeys
	GetNestedValue = ctx.GetNestedValue

	local serverConfig = ctx.ServerConfig
	SERVER_ONLY_ROOTS = serverConfig.SERVER_ONLY_ROOTS
	RUNTIME_NON_PERSISTENT_ROOTS = serverConfig.RUNTIME_NON_PERSISTENT_ROOTS
	CLEAN_KEEP_ROOTS = serverConfig.CLEAN_KEEP_ROOTS
	SAVE_DATA_MIN_INTERVAL = serverConfig.SAVE_DATA_MIN_INTERVAL
	START_SESSION_TIMEOUT = serverConfig.START_SESSION_TIMEOUT
	RELEASE_FLAG_LIFETIME = serverConfig.RELEASE_FLAG_LIFETIME
	_ResolveViewedUserSettings = serverConfig.ResolveViewedUserSettings

	playerState.Init = Lifecycle.Init
	playerState.SaveData = Lifecycle.SaveData
	playerState.CreateTestPlayer = Lifecycle.CreateTestPlayer
	playerState.RemoveTestPlayer = Lifecycle.RemoveTestPlayer
	playerState.IsTestPlayer = Lifecycle.IsTestPlayer
end

return Lifecycle
