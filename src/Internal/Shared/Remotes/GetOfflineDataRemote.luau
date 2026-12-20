--!strict

local DataStoreService = game:GetService("DataStoreService")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local Registry = require(script.Parent.Registry)

local REMOTE_NAME = "GetOfflineData"
local RATE_LIMIT_CALLS = 10
local RATE_LIMIT_WINDOW_SECONDS = 10
local CACHE_SECONDS = 30
local SERVER_READ_LIMIT = 30
local PLAYER_READ_LIMIT = 10
local SERVER_READ_WINDOW_SECONDS = 60
local GET_BUDGET_RESERVE = 20
local MAX_IN_FLIGHT_PER_PLAYER = 2
local MAX_SAFE_USER_ID = 2 ^ 53
local QUEUE_COMPACT_MIN = 64

export type ReadLimiter = {
	CanReserve: (key: any, now: number) -> boolean,
	Commit: (key: any) -> (),
}

export type ResultCache = {
	Get: (userId: number, now: number) -> (boolean, any),
	Set: (userId: number, data: any, now: number) -> (),
	Count: () -> number,
}

local OfflineDataRemote = {}

OfflineDataRemote.SERVER_READ_LIMIT = SERVER_READ_LIMIT
OfflineDataRemote.PLAYER_READ_LIMIT = PLAYER_READ_LIMIT
OfflineDataRemote.CACHE_SECONDS = CACHE_SECONDS

function OfflineDataRemote.IsValidUserId(userId: unknown, allowNegative: boolean): boolean
	if typeof(userId) ~= "number" then
		return false
	end

	local id = userId :: number
	if id ~= id or id == 0 or id % 1 ~= 0 or math.abs(id) > MAX_SAFE_USER_ID then
		return false
	end

	return id > 0 or allowNegative
end

function OfflineDataRemote.NewReadLimiter(serverLimit: number, perKeyLimit: number, windowSeconds: number): ReadLimiter
	local windowStartedAt = -math.huge
	local serverCount = 0
	local keyCounts: {[any]: number} = {}

	local function CanReserve(key: any, now: number): boolean
		if now - windowStartedAt >= windowSeconds then
			windowStartedAt = now
			serverCount = 0
			table.clear(keyCounts)
		end

		if serverCount >= serverLimit then
			return false
		end

		return (keyCounts[key] or 0) < perKeyLimit
	end

	local function Commit(key: any): ()
		serverCount += 1
		keyCounts[key] = (keyCounts[key] or 0) + 1
	end

	return {
		CanReserve = CanReserve,
		Commit = Commit,
	}
end

function OfflineDataRemote.NewResultCache(ttlSeconds: number): ResultCache
	local entries: {[number]: {data: any, expiresAt: number}} = {}
	local count = 0
	local queueIds: {number} = {}
	local queueExpiries: {number} = {}
	local head = 1

	local function Prune(now: number): ()
		local size = #queueIds
		while head <= size and queueExpiries[head] <= now do
			local userId = queueIds[head]
			local entry = entries[userId]
			if entry ~= nil and entry.expiresAt == queueExpiries[head] then
				entries[userId] = nil
				count -= 1
			end
			head += 1
		end

		if head > QUEUE_COMPACT_MIN and head > size / 2 then
			table.move(queueIds, head, size, 1)
			table.move(queueExpiries, head, size, 1)
			local kept = size - head + 1
			for index = size, kept + 1, -1 do
				queueIds[index] = nil
				queueExpiries[index] = nil
			end
			head = 1
		end
	end

	local function Get(userId: number, now: number): (boolean, any)
		local entry = entries[userId]
		if entry ~= nil and entry.expiresAt > now then
			return true, entry.data
		end

		return false, nil
	end

	local function Set(userId: number, data: any, now: number): ()
		Prune(now)

		local expiresAt = now + ttlSeconds
		if entries[userId] == nil then
			count += 1
		end
		entries[userId] = {data = data, expiresAt = expiresAt}
		table.insert(queueIds, userId)
		table.insert(queueExpiries, expiresAt)
	end

	local function Count(): number
		return count
	end

	return {
		Get = Get,
		Set = Set,
		Count = Count,
	}
end

function OfflineDataRemote.SetupServer(playerState: any): ()
	local DataUtils = require(script.Parent.Parent.Parent.Server.DataUtils) :: any
	local packageRoot = script.Parent.Parent.Parent.Parent
	local Config = require(script.Parent.Parent.ConfigResolver).Resolve(packageRoot:FindFirstChild("PlayerStateConfig") :: ModuleScript?, packageRoot) :: any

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
	local allowNegativeIds = RunService:IsStudio()

	local callWindows: {[Player]: {startedAt: number, count: number}} = {}
	local inFlightCounts: {[Player]: number} = {}
	local resultCache = OfflineDataRemote.NewResultCache(CACHE_SECONDS)
	local readLimiter = OfflineDataRemote.NewReadLimiter(SERVER_READ_LIMIT, PLAYER_READ_LIMIT, SERVER_READ_WINDOW_SECONDS)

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

	local function tryReserveStoreRead(player: Player): boolean
		if not readLimiter.CanReserve(player.UserId, os.clock()) then
			return false
		end

		local ok, budget = pcall(DataStoreService.GetRequestBudgetForRequestType, DataStoreService, Enum.DataStoreRequestType.GetAsync)
		if ok and typeof(budget) == "number" and budget < GET_BUDGET_RESERVE then
			return false
		end

		readLimiter.Commit(player.UserId)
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
			local hit, cachedData = resultCache.Get(requestedUserId, now)
			if hit then
				return cachedData
			end

			if not tryReserveStoreRead(player) then
				return nil
			end
		end

		local data = playerState.GetOfflineData(requestedUserId)
		if data ~= nil and typeof(data) ~= "table" then
			return data
		end

		local visibleData = if data ~= nil then DataUtils.CloneWithoutRoots(data, hiddenRoots) else nil

		if not isOnline then
			resultCache.Set(requestedUserId, visibleData, now)
		end

		return visibleData
	end

	Registry.BindRemoteFunction(REMOTE_NAME, function(player: Player, userId: unknown): any?
		if not OfflineDataRemote.IsValidUserId(userId, allowNegativeIds) then
			return nil
		end

		local requestedUserId = userId :: number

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
