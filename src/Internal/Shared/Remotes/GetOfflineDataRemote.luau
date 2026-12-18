--!strict

local DataStoreService = game:GetService("DataStoreService")
local Players = game:GetService("Players")

local Registry = require(script.Parent.Registry)

local REMOTE_NAME = "GetOfflineData"
local RATE_LIMIT_CALLS = 10
local RATE_LIMIT_WINDOW_SECONDS = 10
local CACHE_SECONDS = 30
local CACHE_PRUNE_THRESHOLD = 200
local SERVER_READ_LIMIT = 30
local SERVER_READ_WINDOW_SECONDS = 60
local GET_BUDGET_RESERVE = 20
local MAX_IN_FLIGHT_PER_PLAYER = 2

local OfflineDataRemote = {}

function OfflineDataRemote.SetupServer(playerState: any): ()
	local DataUtils = require(script.Parent.Parent.Parent.Server.DataUtils) :: any
	local Config = require(script.Parent.Parent.ConfigResolver).Resolve(script.Parent.Parent.Parent.Parent.PlayerStateConfig) :: any

	local serverConfig = Config.Server
	local hiddenRoots: {string} = {}
	local seenRoots: {[string]: boolean} = {}

	for _, roots in {
		DataUtils.ResolveServerOnlyRoots(serverConfig.ServerOnlyRoots),
		DataUtils.ResolveRuntimeNonPersistentRoots(serverConfig.RuntimeNonPersistentRoots),
	} do
		for _, root in roots do
			if not seenRoots[root] then
				seenRoots[root] = true
				table.insert(hiddenRoots, root)
			end
		end
	end

	local accessConfig = if typeof(serverConfig.ClientOfflineData) == "table" then serverConfig.ClientOfflineData else {}
	local allowOffline = accessConfig.AllowOffline == true
	local canRead = if typeof(accessConfig.CanRead) == "function" then accessConfig.CanRead else nil

	local callWindows: {[Player]: {startedAt: number, count: number}} = {}
	local inFlightCounts: {[Player]: number} = {}
	local cachedResults: {[number]: {data: any, expiresAt: number}} = {}
	local cachedCount = 0
	local pruneThreshold = CACHE_PRUNE_THRESHOLD
	local serverReadWindowStartedAt = -math.huge
	local serverReadCount = 0

	local function isAllowed(player: Player, requestedUserId: number, isOnline: boolean): boolean
		if canRead then
			local ok, allowed = pcall(canRead, player, requestedUserId)
			if not ok then
				warn(`[PlayerState] ClientOfflineData.CanRead errored: {allowed}`)
				return false
			end
			return allowed == true
		end

		return isOnline or requestedUserId == player.UserId or allowOffline
	end

	local function tryReserveStoreRead(): boolean
		local now = os.clock()
		if now - serverReadWindowStartedAt >= SERVER_READ_WINDOW_SECONDS then
			serverReadWindowStartedAt = now
			serverReadCount = 0
		end

		if serverReadCount >= SERVER_READ_LIMIT then
			return false
		end

		local ok, budget = pcall(DataStoreService.GetRequestBudgetForRequestType, DataStoreService, Enum.DataStoreRequestType.GetAsync)
		if ok and typeof(budget) == "number" and budget < GET_BUDGET_RESERVE then
			return false
		end

		serverReadCount += 1
		return true
	end

	local function isRateLimited(player: Player): boolean
		local now = os.clock()
		local window = callWindows[player]

		if not window or now - window.startedAt >= RATE_LIMIT_WINDOW_SECONDS then
			callWindows[player] = { startedAt = now, count = 1 }
			return false
		end

		if window.count >= RATE_LIMIT_CALLS then
			return true
		end

		window.count += 1
		return false
	end

	local function pruneCache(now: number): ()
		for userId, entry in cachedResults do
			if entry.expiresAt <= now then
				cachedResults[userId] = nil
				cachedCount -= 1
			end
		end

		pruneThreshold = math.max(CACHE_PRUNE_THRESHOLD, cachedCount * 2)
	end

	local function releaseInFlight(player: Player): ()
		local count = inFlightCounts[player]
		if count == nil then
			return
		end

		if count <= 1 then
			inFlightCounts[player] = nil
		else
			inFlightCounts[player] = count - 1
		end
	end

	Players.PlayerRemoving:Connect(function(player: Player)
		callWindows[player] = nil
		inFlightCounts[player] = nil
	end)

	local function serveRequest(player: Player, requestedUserId: number): any?
		local isOnline = Players:GetPlayerByUserId(requestedUserId :: any) ~= nil
		if not isAllowed(player, requestedUserId, isOnline) then
			return nil
		end

		local now = os.clock()

		if not isOnline then
			local cached = cachedResults[requestedUserId]
			if cached and cached.expiresAt > now then
				return cached.data
			end

			if not tryReserveStoreRead() then
				return nil
			end
		end

		local data = playerState.GetOfflineData(requestedUserId)
		if typeof(data) ~= "table" then
			return data
		end

		local visibleData = DataUtils.CloneWithoutRoots(data, hiddenRoots)

		if not isOnline then
			if cachedResults[requestedUserId] == nil then
				cachedCount += 1
			end
			cachedResults[requestedUserId] = { data = visibleData, expiresAt = now + CACHE_SECONDS }

			if cachedCount > pruneThreshold then
				pruneCache(now)
			end
		end

		return visibleData
	end

	Registry.BindRemoteFunction(REMOTE_NAME, function(player: Player, userId: unknown): any?
		if typeof(userId) ~= "number" then
			return nil
		end

		local requestedUserId = userId :: number
		if requestedUserId ~= requestedUserId or requestedUserId == 0 or requestedUserId % 1 ~= 0 then
			return nil
		end

		if isRateLimited(player) then
			return nil
		end

		local activeCount = inFlightCounts[player] or 0
		if activeCount >= MAX_IN_FLIGHT_PER_PLAYER then
			return nil
		end
		inFlightCounts[player] = activeCount + 1

		local ok, result = pcall(serveRequest, player, requestedUserId)
		releaseInFlight(player)

		if not ok then
			error(result, 0)
		end

		return result
	end)
end

function OfflineDataRemote.Invoke(userId: number): any?
	return Registry.InvokeRemoteFunction(REMOTE_NAME, userId)
end

return OfflineDataRemote
