--!strict

local Players = game:GetService("Players")

export type UserDataEraser = (userId: number) -> (boolean?, string?)

export type DeleterOptions = {
	Config: any,
	ProfileStore: any?,
	GetProfileStore: (() -> any)?,
	DataStoreService: any?,
	LeaderboardModule: any?,
	PlayerState: any?,
	GetLoadedProfileUserId: ((player: Player) -> number?)?,
	IsShuttingDown: (() -> boolean)?,
	KickMessage: string?,
	SessionTimeout: number?,
	ReleaseTimeout: number?,
	BudgetTimeout: number?,
	RetryDelays: {number}?,
}

export type Deleter = {
	DeleteUserData: (userId: number) -> (boolean, {string}?),
	RegisterUserDataEraser: (name: string, eraser: UserDataEraser?) -> (),
}

type LegacyTarget = {
	storeName: string,
	scope: string?,
	label: string,
	key: string,
}

local DEFAULT_KICK_MESSAGE = "Your saved data is being deleted."
local DEFAULT_SESSION_TIMEOUT = 90
local DEFAULT_RELEASE_TIMEOUT = 30
local DEFAULT_BUDGET_TIMEOUT = 10
local DEFAULT_RETRY_DELAYS = {1, 2}
local LEADERBOARD_FLUSH_TIMEOUT = 10
local SESSION_RETRY_SECONDS = 1
local RELEASE_POLL_SECONDS = 0.1
local BUDGET_POLL_SECONDS = 0.5
local MAX_SAFE_USER_ID = 2 ^ 53

local UserDeletion = {}

function UserDeletion.IsValidUserId(userId: any): boolean
	return type(userId) == "number"
		and userId == userId
		and userId > 0
		and userId < MAX_SAFE_USER_ID
		and userId % 1 == 0
end

function UserDeletion.ResolveLeaderboardStoreNames(serverConfig: any): {[string]: string}
	local names: {[string]: string} = {}
	local leaderboard = if type(serverConfig) == "table" then serverConfig.Leaderboard else nil
	if type(leaderboard) ~= "table" then
		return names
	end

	local baseName = leaderboard.DataStoreName
	local trackedStats = leaderboard.TrackedStats
	if type(baseName) ~= "string" or baseName == "" or type(trackedStats) ~= "table" then
		return names
	end

	for _, statName in trackedStats do
		if type(statName) == "string" and statName ~= "" then
			local suffix = string.gsub(statName, "%.", "_")
			names[statName] = baseName .. "_" .. suffix
		end
	end

	return names
end

function UserDeletion.ResolveLegacyTargets(serverConfig: any, userId: number): {LegacyTarget}
	local targets: {LegacyTarget} = {}
	local legacy = if type(serverConfig) == "table" then serverConfig.LegacyDataStore else nil
	if type(legacy) ~= "table" or legacy.enabled ~= true then
		return targets
	end

	local storeName = legacy.store
	if type(storeName) ~= "string" or storeName == "" then
		return targets
	end

	local scopes: {string?} = {}
	local scopeCount = 0
	local seenScopes: {[string]: boolean} = {}

	local function addScope(scope: any): ()
		local resolved = if type(scope) == "string" and scope ~= "" then scope else ""
		if seenScopes[resolved] then
			return
		end
		seenScopes[resolved] = true
		scopeCount += 1
		scopes[scopeCount] = if resolved == "" then nil else resolved
	end

	addScope(legacy.scope)
	local advanced = legacy.advanced
	if type(advanced) == "table" and type(advanced.scope) == "string" and advanced.scope ~= "" then
		addScope(advanced.scope)
	end

	local patterns: {any} = if type(legacy.keys) == "table" and #legacy.keys > 0 then legacy.keys else {"{UserId}"}
	local userIdString = tostring(userId)
	local keys: {string} = {}
	local seenKeys: {[string]: boolean} = {}

	for _, pattern in patterns do
		if type(pattern) ~= "string" or pattern == "" then
			continue
		end

		local key = string.gsub(pattern, "{UserId}", userIdString)
		if key ~= "" and not seenKeys[key] then
			seenKeys[key] = true
			table.insert(keys, key)
		end
	end

	for index = 1, scopeCount do
		local scope = scopes[index]
		local label = if scope ~= nil then `{storeName}/{scope}` else storeName
		for _, key in keys do
			table.insert(targets, {
				storeName = storeName,
				scope = scope,
				label = label,
				key = key,
			})
		end
	end

	return targets
end

local function GetRequestType(name: string): EnumItem?
	local ok, item = pcall(function()
		return (Enum.DataStoreRequestType :: any)[name]
	end)

	return if ok then item else nil
end

function UserDeletion.CreateDeleter(options: DeleterOptions): Deleter
	local serverConfig = options.Config
	local dataStores: any = options.DataStoreService or game:GetService("DataStoreService")
	local leaderboardModule = options.LeaderboardModule
	local playerState = options.PlayerState
	local getLoadedProfileUserId = options.GetLoadedProfileUserId
	local isShuttingDown = options.IsShuttingDown
	local kickMessage = options.KickMessage or DEFAULT_KICK_MESSAGE
	local sessionTimeout = options.SessionTimeout or DEFAULT_SESSION_TIMEOUT
	local releaseTimeout = options.ReleaseTimeout or DEFAULT_RELEASE_TIMEOUT
	local budgetTimeout = options.BudgetTimeout or DEFAULT_BUDGET_TIMEOUT
	local retryDelays = options.RetryDelays or DEFAULT_RETRY_DELAYS

	local erasers: {[string]: UserDataEraser} = {}
	local eraserOrder: {string} = {}
	local deleting: {[number]: boolean} = {}

	local function IsTesting(): boolean
		local dataStore = if type(serverConfig) == "table" then serverConfig.DataStore else nil
		return type(dataStore) == "table" and dataStore.Scope == "Testing"
	end

	local function GetProfileStore(): any
		local getProfileStore = options.GetProfileStore
		if getProfileStore ~= nil then
			return getProfileStore()
		end

		return options.ProfileStore
	end

	local function WaitForBudget(requestType: EnumItem?): ()
		if requestType == nil or type(dataStores.GetRequestBudgetForRequestType) ~= "function" then
			return
		end

		local deadline = os.clock() + budgetTimeout
		while true do
			local ok, budget = pcall(dataStores.GetRequestBudgetForRequestType, dataStores, requestType)
			if not ok or type(budget) ~= "number" or budget >= 1 or os.clock() >= deadline then
				return
			end

			task.wait(BUDGET_POLL_SECONDS)
		end
	end

	local function RemoveWithRetry(store: any, key: string, requestType: EnumItem?): (boolean, any)
		local lastError: any = nil
		local attempts = #retryDelays + 1

		for attempt = 1, attempts do
			WaitForBudget(requestType)

			local ok, result = pcall(store.RemoveAsync, store, key)
			if ok and result ~= false then
				return true, nil
			end

			lastError = if ok then "RemoveAsync returned false" else result

			local waitSeconds = retryDelays[attempt]
			if waitSeconds ~= nil and attempt < attempts then
				task.wait(waitSeconds)
			end
		end

		return false, lastError
	end

	local function ReleaseOnlineSessions(userId: number): boolean
		local watched: {{player: Player, profile: any}} = {}

		for _, player in Players:GetPlayers() do
			local loadedUserId = if getLoadedProfileUserId ~= nil then getLoadedProfileUserId(player) else nil
			if player.UserId ~= userId and loadedUserId ~= userId then
				continue
			end

			local profile: any = nil
			if playerState ~= nil and playerState.IsPlayerDataReady(player) then
				profile = playerState.GetProfile(player)
			end

			table.insert(watched, { player = player, profile = profile })
			pcall(player.Kick, player, kickMessage)
		end

		if #watched == 0 then
			return true
		end

		local deadline = os.clock() + releaseTimeout
		while true do
			local allReleased = true
			for _, entry in watched do
				if entry.player.Parent == Players then
					allReleased = false
					break
				end

				local profile = entry.profile
				if profile ~= nil then
					local ok, active = pcall(profile.IsActive, profile)
					if ok and active then
						allReleased = false
						break
					end
				end
			end

			if allReleased then
				return true
			end

			if os.clock() >= deadline then
				return false
			end

			task.wait(RELEASE_POLL_SECONDS)
		end
	end

	local function DeleteProfile(userId: number): (boolean, any)
		local store = GetProfileStore()
		if store == nil then
			return false, "no profile store"
		end

		local profileConfig = if type(serverConfig) == "table" then serverConfig.Profile else nil
		local baseKey = if type(profileConfig) == "table" then profileConfig.Key else nil
		if type(baseKey) ~= "string" or baseKey == "" then
			return false, "Config.Server.Profile.Key is not set"
		end

		local profileKey = baseKey .. "_" .. tostring(userId)

		local readOk, existing = pcall(store.GetAsync, store, profileKey)
		if readOk and existing == nil then
			return true, nil
		end

		local deadline = os.clock() + sessionTimeout
		local profile: any = nil
		local lastError: any = "session could not be started"

		while os.clock() < deadline do
			local ok, result = pcall(store.StartSessionAsync, store, profileKey, {
				Cancel = function(): boolean
					return os.clock() >= deadline
				end,
			})

			if ok then
				profile = result
				break
			end

			lastError = result
			if isShuttingDown ~= nil and isShuttingDown() then
				break
			end

			task.wait(SESSION_RETRY_SECONDS)
		end

		if profile == nil then
			return false, lastError
		end

		pcall(function()
			table.clear(profile.Data)
			local userIds = profile.UserIds
			if type(userIds) == "table" then
				for _, id in table.clone(userIds) do
					profile:RemoveUserId(id)
				end
			end
		end)

		pcall(profile.EndSession, profile)

		return RemoveWithRetry(store, profileKey, nil)
	end

	local function DeleteLeaderboardEntries(userId: number, failures: {string}, testing: boolean): ()
		local storeNames = UserDeletion.ResolveLeaderboardStoreNames(serverConfig)
		if next(storeNames) == nil then
			return
		end

		if leaderboardModule ~= nil then
			local cancelWrites = leaderboardModule.CancelUserWrites
			if type(cancelWrites) == "function" then
				pcall(cancelWrites, userId)
			elseif type(leaderboardModule.FlushPendingWrites) == "function" then
				pcall(leaderboardModule.FlushPendingWrites, LEADERBOARD_FLUSH_TIMEOUT)
			end
		end

		local statNames: {string} = {}
		for statName in storeNames do
			table.insert(statNames, statName)
		end
		table.sort(statNames)

		local getMockStore = if leaderboardModule ~= nil then leaderboardModule.GetOrderedStore else nil
		if testing and type(getMockStore) ~= "function" then
			for _, statName in statNames do
				warn(`[PlayerState] DeleteUserData skipped leaderboard "{statName}" for user {userId}: Testing scope never touches real leaderboard stores and no mock store is available`)
				table.insert(failures, `leaderboard:{statName}`)
			end
			return
		end

		local requestType = if testing then nil else GetRequestType("SetIncrementSortedAsync")
		local key = tostring(userId)

		for _, statName in statNames do
			local storeOk: boolean, store: any
			if testing then
				storeOk, store = pcall(getMockStore, storeNames[statName])
			else
				storeOk, store = pcall(dataStores.GetOrderedDataStore, dataStores, storeNames[statName])
			end
			if not storeOk or store == nil then
				warn(`[PlayerState] DeleteUserData could not open leaderboard store for "{statName}": {store}`)
				table.insert(failures, `leaderboard:{statName}`)
				continue
			end

			local removed, err = RemoveWithRetry(store, key, requestType)
			if not removed then
				warn(`[PlayerState] DeleteUserData could not remove user {userId} from leaderboard "{statName}": {err}`)
				table.insert(failures, `leaderboard:{statName}`)
			end
		end
	end

	local function DeleteLegacyKeys(userId: number, failures: {string}): ()
		local targets = UserDeletion.ResolveLegacyTargets(serverConfig, userId)
		if #targets == 0 then
			return
		end

		local requestType = GetRequestType("SetIncrementAsync")
		local stores: {[string]: any} = {}

		for _, target in targets do
			local store = stores[target.label]
			if store == nil then
				local ok, result = pcall(function()
					if target.scope ~= nil then
						return dataStores:GetDataStore(target.storeName, target.scope)
					end

					return dataStores:GetDataStore(target.storeName)
				end)

				if not ok or result == nil then
					warn(`[PlayerState] DeleteUserData could not open legacy store "{target.label}": {result}`)
					table.insert(failures, `legacy:{target.label}:{target.key}`)
					continue
				end

				store = result
				stores[target.label] = store
			end

			local removed, err = RemoveWithRetry(store, target.key, requestType)
			if not removed then
				warn(`[PlayerState] DeleteUserData could not remove legacy key "{target.key}" from "{target.label}": {err}`)
				table.insert(failures, `legacy:{target.label}:{target.key}`)
			end
		end
	end

	local function RunErasers(userId: number, failures: {string}): ()
		for _, name in table.clone(eraserOrder) do
			local eraser = erasers[name]
			if eraser == nil then
				continue
			end

			local ok, result, message = pcall(eraser, userId)
			if not ok or result == false then
				local reason = if not ok then result else message
				warn(`[PlayerState] DeleteUserData eraser "{name}" failed for user {userId}: {reason}`)
				table.insert(failures, `eraser:{name}`)
			end
		end
	end

	local function DeleteUserData(userId: number): (boolean, {string}?)
		if not UserDeletion.IsValidUserId(userId) then
			warn(`[PlayerState] DeleteUserData expects a positive integer userId, got {tostring(userId)}`)
			return false, { "invalid_user_id" }
		end

		if isShuttingDown ~= nil and isShuttingDown() then
			warn("[PlayerState] DeleteUserData can't run while the server is shutting down")
			return false, { "shutting_down" }
		end

		if deleting[userId] then
			warn(`[PlayerState] DeleteUserData is already running for user {userId}`)
			return false, { "in_progress" }
		end

		deleting[userId] = true

		local failures: {string} = {}
		local testing = IsTesting()

		local ok, err = pcall(function()
			if not ReleaseOnlineSessions(userId) then
				warn(`[PlayerState] DeleteUserData timed out waiting for user {userId} to leave this server`)
				table.insert(failures, "online_release")
			end

			local profileRemoved, profileErr = DeleteProfile(userId)
			if not profileRemoved then
				warn(`[PlayerState] DeleteUserData could not remove the profile for user {userId}: {profileErr}`)
				table.insert(failures, "profile")
			end

			DeleteLeaderboardEntries(userId, failures, testing)

			if not testing then
				DeleteLegacyKeys(userId, failures)
			elseif #UserDeletion.ResolveLegacyTargets(serverConfig, userId) > 0 then
				warn(`[PlayerState] DeleteUserData skipped the legacy DataStore keys for user {userId}: Testing scope never deletes from real DataStores`)
				table.insert(failures, "legacy:skipped_testing")
			end

			RunErasers(userId, failures)
		end)

		deleting[userId] = nil

		if not ok then
			warn(`[PlayerState] DeleteUserData errored for user {userId}: {err}`)
			table.insert(failures, "error")
		end

		if #failures > 0 then
			return false, failures
		end

		return true, nil
	end

	local function RegisterUserDataEraser(name: string, eraser: UserDataEraser?): ()
		if type(name) ~= "string" or name == "" then
			error("[PlayerState] RegisterUserDataEraser expects a non-empty name", 2)
		end

		if eraser ~= nil and type(eraser) ~= "function" then
			error("[PlayerState] RegisterUserDataEraser expects a function or nil", 2)
		end

		local index = table.find(eraserOrder, name)

		if eraser == nil then
			erasers[name] = nil
			if index ~= nil then
				table.remove(eraserOrder, index)
			end
			return
		end

		erasers[name] = eraser
		if index == nil then
			table.insert(eraserOrder, name)
		end
	end

	return {
		DeleteUserData = DeleteUserData,
		RegisterUserDataEraser = RegisterUserDataEraser,
	}
end

function UserDeletion.Install(playerState: any, internals: any): Deleter
	local deleter = UserDeletion.CreateDeleter({
		Config = internals.Config,
		GetProfileStore = internals.GetProfileStore,
		LeaderboardModule = internals.LeaderboardModule,
		PlayerState = playerState,
		GetLoadedProfileUserId = internals.GetLoadedProfileUserId,
		IsShuttingDown = internals.IsShuttingDown,
	})

	playerState.DeleteUserData = deleter.DeleteUserData
	playerState.RegisterUserDataEraser = deleter.RegisterUserDataEraser

	return deleter
end

return UserDeletion
