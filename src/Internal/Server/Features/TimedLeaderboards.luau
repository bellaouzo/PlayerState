--!strict

local LeaderboardPeriods = require(script.Parent.Parent.Parent.Shared.LeaderboardPeriods)
local Validation = require(script.Parent.Parent.Validation)

export type Board = {
	Id: string,
	Stat: string,
	Period: string,
	Mode: string,
	StoreName: string,
	ScopePrefix: string,
}

export type SavedEntry = {
	Key: string,
	Mode: string,
	Score: number?,
}

export type LeaderboardEntry = {
	userId: number,
	score: number,
	rank: number,
}

type ActiveStore = {
	Key: string,
	Store: any,
	WriteId: string,
}

type PlayerTrack = {
	userId: number,
	data: any,
	replica: any,
	lastSeen: {[string]: any},
	ranks: {[string]: number?},
	connections: {any},
	memory: {[string]: any},
}

export type TrackerOptions = {
	Boards: {Board},
	LeaderboardModule: any,
	ReadStat: (replica: any, statName: string) -> any,
	GetTime: (() -> number)?,
	ValidateReplica: ((replica: any?) -> boolean)?,
}

export type Tracker = {
	HasBoard: (statName: string, period: string) -> boolean,
	GetStatNames: () -> {string},
	StartPlayer: (player: any, data: any, replica: any) -> (),
	StopPlayer: (player: any) -> (),
	AddConnection: (player: any, connection: any) -> (),
	OnStatChanged: (player: any, statName: string, newValue: any) -> (),
	Rollover: () -> {string},
	SyncAll: () -> (),
	SyncPlayer: (player: any) -> (),
	WriteAll: () -> (),
	GetLeaderboard: (statName: string, limit: number?, period: string) -> {LeaderboardEntry},
	GetPlayerRank: (player: any, statName: string, period: string) -> number?,
	GetPlayerScore: (player: any, statName: string, period: string) -> number?,
}

local MAX_STORE_NAME_LENGTH = 50
local DEFAULT_MODE = "Earned"
local TOP_COUNT = 100
local MODE_LOOKUP: {[string]: boolean} = {
	Earned = true,
	Highest = true,
}

local TimedLeaderboards = {}

local IsFiniteNumber = Validation.IsFiniteNumber
local IsValidStatPath = Validation.IsValidWritePath

function TimedLeaderboards.ParseBoards(timedStats: any, dataStoreName: any, isServerOnlyPath: ((path: string) -> boolean)?): {Board}
	local boards: {Board} = {}
	if timedStats == nil then
		return boards
	end

	if typeof(timedStats) ~= "table" then
		warn(`[PlayerState] Leaderboard.TimedStats must be a list of entries like Stat = "Coins", Period = "Daily". Got {typeof(timedStats)}. Timed leaderboards are off.`)
		return boards
	end

	if typeof(dataStoreName) ~= "string" or dataStoreName == "" then
		warn("[PlayerState] Leaderboard.DataStoreName must be a non-empty string to use Leaderboard.TimedStats. Timed leaderboards are off.")
		return boards
	end

	local seen: {[string]: boolean} = {}

	for index, entry in timedStats do
		local label = `Leaderboard.TimedStats[{tostring(index)}]`

		if typeof(entry) ~= "table" then
			warn(`[PlayerState] {label} must be a table like Stat = "Coins", Period = "Daily". Skipping it.`)
			continue
		end

		local stat = entry.Stat
		if not IsValidStatPath(stat) then
			warn(`[PlayerState] {label}.Stat must be a data path string like "Coins" or "Stats.Kills". Skipping it.`)
			continue
		end

		local period = entry.Period
		if not LeaderboardPeriods.IsPeriod(period) then
			warn(`[PlayerState] {label}.Period must be "Daily", "Weekly" or "Monthly", got {tostring(period)}. Skipping it.`)
			continue
		end

		local mode = entry.Mode
		if mode == nil then
			mode = DEFAULT_MODE
		elseif typeof(mode) ~= "string" or MODE_LOOKUP[mode] ~= true then
			warn(`[PlayerState] {label}.Mode must be "Earned" or "Highest", got {tostring(mode)}. Skipping it.`)
			continue
		end

		if isServerOnlyPath ~= nil and isServerOnlyPath(stat) then
			warn(`[PlayerState] {label}.Stat "{stat}" is under a server-only root, which leaderboards can't watch. Skipping it.`)
			continue
		end

		local id = LeaderboardPeriods.BoardKey(stat, period)
		if seen[id] then
			warn(`[PlayerState] {label} repeats the {period} board for "{stat}". Only one Mode per stat and period is allowed. Skipping it.`)
			continue
		end

		local storeName = dataStoreName .. "_" .. string.gsub(stat, "%.", "_")
		if #storeName > MAX_STORE_NAME_LENGTH then
			warn(`[PlayerState] {label} needs the OrderedDataStore name "{storeName}", which is longer than {MAX_STORE_NAME_LENGTH} characters. Use a shorter Leaderboard.DataStoreName or stat path. Skipping it.`)
			continue
		end

		seen[id] = true
		table.insert(boards, {
			Id = id,
			Stat = stat,
			Period = period,
			Mode = mode,
			StoreName = storeName,
			ScopePrefix = if mode == "Highest" then period .. "_Highest_" else period .. "_",
		})
	end

	return boards
end

function TimedLeaderboards.IsEntryCurrent(entry: any, mode: string, key: string): boolean
	if typeof(entry) ~= "table" or entry.Key ~= key or entry.Mode ~= mode then
		return false
	end

	local score = entry.Score
	if mode == "Highest" then
		return score == nil or IsFiniteNumber(score)
	end

	return IsFiniteNumber(score)
end

function TimedLeaderboards.FreshEntry(mode: string, key: string, heldValue: any): SavedEntry
	local score: number? = 0
	if mode == "Highest" then
		score = if IsFiniteNumber(heldValue) then heldValue else nil
	end

	return {
		Key = key,
		Mode = mode,
		Score = score,
	}
end

function TimedLeaderboards.ApplyValue(entry: SavedEntry, mode: string, previous: any, current: any): boolean
	if not IsFiniteNumber(current) then
		return false
	end

	if mode == "Highest" then
		local score = entry.Score
		if score == nil or current > score then
			entry.Score = current
			return true
		end

		return false
	end

	local base = if IsFiniteNumber(previous) then previous else 0
	local delta = current - base
	if delta > 0 then
		entry.Score = (entry.Score or 0) + delta
		return true
	end

	return false
end

function TimedLeaderboards.CreateTracker(options: TrackerOptions): Tracker
	local boards = options.Boards
	local leaderboardModule = options.LeaderboardModule
	local readStat = options.ReadStat
	local getTime: () -> number = options.GetTime or os.time
	local validateReplica: (replica: any?) -> boolean = options.ValidateReplica or function(replica: any?): boolean
		return replica ~= nil
	end

	local boardsById: {[string]: Board} = {}
	local boardsByStat: {[string]: {Board}} = {}
	local statNames: {string} = {}
	local activeStores: {[string]: ActiveStore} = {}
	local boardKeys: {[string]: string} = {}
	local warnedStores: {[string]: boolean} = {}
	local tracks: {[any]: PlayerTrack} = {}

	for _, board in boards do
		boardsById[board.Id] = board

		local list = boardsByStat[board.Stat]
		if list == nil then
			list = {}
			boardsByStat[board.Stat] = list
			table.insert(statNames, board.Stat)
		end
		table.insert(list, board)

		boardKeys[board.Id] = LeaderboardPeriods.GetPeriodInfo(board.Period, getTime())
	end

	local function CurrentKey(board: Board): (string, number)
		local key, _, endsAt = LeaderboardPeriods.GetPeriodInfo(board.Period, getTime())
		return key, endsAt
	end

	local function WriteIdFor(board: Board, key: string): string
		return board.Id .. "#" .. key
	end

	local function GetActiveStore(board: Board): ActiveStore?
		local key = CurrentKey(board)
		local active = activeStores[board.Id]
		if active ~= nil and active.Key == key then
			return active
		end

		local scope = board.ScopePrefix .. key
		local ok, store = pcall(leaderboardModule.GetOrderedStore, board.StoreName, scope)
		if not ok or store == nil then
			local warnKey = WriteIdFor(board, key)
			if not warnedStores[warnKey] then
				warnedStores[warnKey] = true
				warn(`[PlayerState] Couldn't open the {board.Period} leaderboard store for "{board.Stat}" ({board.StoreName}, scope {scope}): {tostring(store)}`)
			end
			return nil
		end

		if active ~= nil then
			leaderboardModule.ForgetBoard(active.WriteId)
		end

		local newActive: ActiveStore = {
			Key = key,
			Store = store,
			WriteId = WriteIdFor(board, key),
		}
		activeStores[board.Id] = newActive

		return newActive
	end

	local function GetSavedBoards(track: PlayerTrack, create: boolean): {[string]: any}?
		local data = track.data
		if typeof(data) ~= "table" then
			return track.memory
		end

		local root = data._PlayerState
		if root == nil then
			if not create then
				return nil
			end
			root = {}
			data._PlayerState = root
		elseif typeof(root) ~= "table" then
			return track.memory
		end

		local saved = root.Leaderboards
		if saved == nil then
			if not create then
				return nil
			end
			saved = {}
			root.Leaderboards = saved
		elseif typeof(saved) ~= "table" then
			return track.memory
		end

		return saved
	end

	local function ReadEntry(track: PlayerTrack, board: Board): any
		local saved = GetSavedBoards(track, false)
		local entry = if saved ~= nil then saved[board.Id] else nil
		return if typeof(entry) == "table" then entry else nil
	end

	local function Refresh(track: PlayerTrack, board: Board): (SavedEntry, boolean)
		local key = CurrentKey(board)
		local entry = ReadEntry(track, board)
		if entry ~= nil and TimedLeaderboards.IsEntryCurrent(entry, board.Mode, key) then
			return entry :: SavedEntry, false
		end

		if entry ~= nil and typeof(entry.Key) == "string" then
			leaderboardModule.ReleaseBoardScore(WriteIdFor(board, entry.Key), track.userId)
		end

		local fresh = TimedLeaderboards.FreshEntry(board.Mode, key, track.lastSeen[board.Stat])
		local saved = GetSavedBoards(track, true)
		if saved ~= nil then
			saved[board.Id] = fresh
		end
		track.ranks[board.Id] = nil

		return fresh, true
	end

	local function QueueScore(track: PlayerTrack, board: Board, entry: SavedEntry): ()
		local score = entry.Score
		if score == nil then
			return
		end
		if board.Mode ~= "Highest" and score <= 0 then
			return
		end

		local active = GetActiveStore(board)
		if active == nil or active.Key ~= entry.Key then
			return
		end

		leaderboardModule.QueueBoardScore(active.WriteId, active.Store, track.userId, score)
	end

	local function PublishRank(track: PlayerTrack, board: Board, entry: SavedEntry): ()
		local replica = track.replica
		if not validateReplica(replica) then
			return
		end

		local _, endsAt = CurrentKey(board)
		local rank = track.ranks[board.Id]
		local score = entry.Score

		local ranksRoot = (replica.Data :: any)._LeaderboardRanks
		local current = if typeof(ranksRoot) == "table" then ranksRoot[board.Id] else nil
		if typeof(current) == "table" and current.rank == rank and current.score == score and current.resetsAt == endsAt then
			return
		end

		leaderboardModule.SetReplicaRuntimeValue(replica, "_LeaderboardRanks", board.Id, {
			rank = rank,
			score = score,
			resetsAt = endsAt,
		})
	end

	local function ClearTopList(track: PlayerTrack, board: Board): ()
		local replica = track.replica
		if not validateReplica(replica) then
			return
		end

		local lists = (replica.Data :: any)._Leaderboards
		local current = if typeof(lists) == "table" then lists[board.Id] else nil
		if typeof(current) == "table" and next(current) == nil then
			return
		end

		leaderboardModule.SetReplicaRuntimeValue(replica, "_Leaderboards", board.Id, {})
	end

	local function ApplyBoard(track: PlayerTrack, board: Board, entries: {LeaderboardEntry}, ranksByUser: {[number]: number}): ()
		local replica = track.replica
		if not validateReplica(replica) then
			return
		end

		local lists = (replica.Data :: any)._Leaderboards
		local currentList = if typeof(lists) == "table" then lists[board.Id] else nil
		if not leaderboardModule.AreLeaderboardEntriesEqual(currentList, entries) then
			leaderboardModule.SetReplicaRuntimeValue(replica, "_Leaderboards", board.Id, leaderboardModule.CopyLeaderboardEntries(entries))
		end

		local entry = Refresh(track, board)
		track.ranks[board.Id] = ranksByUser[track.userId]
		PublishRank(track, board, entry)
	end

	local function FetchBoard(board: Board): ({LeaderboardEntry}?, {[number]: number})
		local ranksByUser: {[number]: number} = {}
		local active = GetActiveStore(board)
		if active == nil then
			return nil, ranksByUser
		end

		local entries, available = leaderboardModule.GetBoardLeaderboard(active.WriteId, active.Store, TOP_COUNT, true)
		if available == false then
			return nil, ranksByUser
		end

		for _, entry in entries do
			ranksByUser[entry.userId] = entry.rank
		end

		return entries, ranksByUser
	end

	local tracker = {} :: Tracker

	function tracker.HasBoard(statName: string, period: string): boolean
		return typeof(statName) == "string" and typeof(period) == "string" and boardsById[LeaderboardPeriods.BoardKey(statName, period)] ~= nil
	end

	function tracker.GetStatNames(): {string}
		return table.clone(statNames)
	end

	function tracker.AddConnection(player: any, connection: any): ()
		local track = tracks[player]
		if track == nil then
			if connection ~= nil then
				pcall(connection.Disconnect, connection)
			end
			return
		end

		table.insert(track.connections, connection)
	end

	local function DisconnectTrack(track: PlayerTrack): ()
		for _, connection in track.connections do
			pcall(connection.Disconnect, connection)
		end
		table.clear(track.connections)
	end

	function tracker.StartPlayer(player: any, data: any, replica: any): ()
		local existing = tracks[player]
		if existing ~= nil then
			DisconnectTrack(existing)
		end

		local track: PlayerTrack = {
			userId = player.UserId,
			data = data,
			replica = replica,
			lastSeen = {},
			ranks = {},
			connections = {},
			memory = {},
		}
		tracks[player] = track

		if validateReplica(replica) then
			for _, statName in statNames do
				local value = readStat(replica, statName)
				if IsFiniteNumber(value) then
					track.lastSeen[statName] = value
				end
			end
		end

		for _, board in boards do
			local entry = Refresh(track, board)
			QueueScore(track, board, entry)
			PublishRank(track, board, entry)
		end
	end

	function tracker.StopPlayer(player: any): ()
		local track = tracks[player]
		if track == nil then
			return
		end

		tracks[player] = nil
		DisconnectTrack(track)

		for _, board in boards do
			local entry = ReadEntry(track, board)
			if entry == nil or typeof(entry.Key) ~= "string" then
				continue
			end

			if TimedLeaderboards.IsEntryCurrent(entry, board.Mode, CurrentKey(board)) then
				QueueScore(track, board, entry)
			end

			leaderboardModule.ReleaseBoardScore(WriteIdFor(board, entry.Key), track.userId)
		end
	end

	function tracker.OnStatChanged(player: any, statName: string, newValue: any): ()
		local track = tracks[player]
		if track == nil then
			return
		end

		local statBoards = boardsByStat[statName]
		if statBoards == nil then
			return
		end

		local previous = track.lastSeen[statName]

		for _, board in statBoards do
			local entry, rolled = Refresh(track, board)
			local changed = TimedLeaderboards.ApplyValue(entry, board.Mode, previous, newValue)
			if changed or rolled then
				QueueScore(track, board, entry)
				PublishRank(track, board, entry)
			end
		end

		if newValue == nil or IsFiniteNumber(newValue) then
			track.lastSeen[statName] = newValue
		end
	end

	function tracker.Rollover(): {string}
		local rolledBoards: {Board} = {}
		local rolledIds: {string} = {}

		for _, board in boards do
			local key = CurrentKey(board)
			if boardKeys[board.Id] ~= key then
				boardKeys[board.Id] = key
				table.insert(rolledBoards, board)
				table.insert(rolledIds, board.Id)
				GetActiveStore(board)
			end
		end

		for _, track in tracks do
			for _, board in boards do
				local entry, rolled = Refresh(track, board)
				if rolled then
					QueueScore(track, board, entry)
					PublishRank(track, board, entry)
				end
			end

			for _, board in rolledBoards do
				ClearTopList(track, board)
			end
		end

		return rolledIds
	end

	function tracker.SyncAll(): ()
		if next(tracks) == nil then
			return
		end

		tracker.Rollover()

		for _, board in boards do
			local entries, ranksByUser = FetchBoard(board)
			if entries == nil then
				continue
			end

			for _, track in tracks do
				ApplyBoard(track, board, entries, ranksByUser)
			end
		end
	end

	function tracker.SyncPlayer(player: any): ()
		for _, board in boards do
			if tracks[player] == nil then
				return
			end

			local entries, ranksByUser = FetchBoard(board)
			local track = tracks[player]
			if entries == nil or track == nil then
				continue
			end

			ApplyBoard(track, board, entries, ranksByUser)
		end
	end

	function tracker.WriteAll(): ()
		for _, track in tracks do
			for _, board in boards do
				local entry, rolled = Refresh(track, board)
				QueueScore(track, board, entry)
				if rolled then
					PublishRank(track, board, entry)
				end
			end
		end
	end

	function tracker.GetLeaderboard(statName: string, limit: number?, period: string): {LeaderboardEntry}
		local board = boardsById[LeaderboardPeriods.BoardKey(statName, period)]
		if board == nil then
			return {}
		end

		local active = GetActiveStore(board)
		if active == nil then
			return {}
		end

		local entries = leaderboardModule.GetBoardLeaderboard(active.WriteId, active.Store, if limit ~= nil then limit else TOP_COUNT)
		return entries
	end

	function tracker.GetPlayerRank(player: any, statName: string, period: string): number?
		local userId = player.UserId
		for _, entry in tracker.GetLeaderboard(statName, TOP_COUNT, period) do
			if entry.userId == userId then
				return entry.rank
			end
		end

		return nil
	end

	function tracker.GetPlayerScore(player: any, statName: string, period: string): number?
		local track = tracks[player]
		local board = boardsById[LeaderboardPeriods.BoardKey(statName, period)]
		if track == nil or board == nil then
			return nil
		end

		local entry = Refresh(track, board)
		return entry.Score
	end

	return tracker
end

function TimedLeaderboards.CreateEraser(boards: {Board}, leaderboardModule: any, getTime: (() -> number)?): (userId: number) -> (boolean, string?)
	local now: () -> number = getTime or os.time

	return function(userId: number): (boolean, string?)
		if typeof(userId) ~= "number" then
			return false, "userId must be a number"
		end

		local cancelWrites = leaderboardModule.CancelUserWrites
		if typeof(cancelWrites) == "function" then
			pcall(cancelWrites, userId)
		end

		local key = tostring(userId)
		local failures: {string} = {}
		local time = now()

		for _, board in boards do
			local currentKey, startsAt = LeaderboardPeriods.GetPeriodInfo(board.Period, time)
			local previousKey = LeaderboardPeriods.GetPeriodInfo(board.Period, startsAt - 1)

			for _, periodKey in {currentKey, previousKey} do
				local scope = board.ScopePrefix .. periodKey
				local ok, err = pcall(function()
					local store = leaderboardModule.GetOrderedStore(board.StoreName, scope)
					store:RemoveAsync(key)
				end)
				if not ok then
					table.insert(failures, `{board.StoreName} ({scope}): {tostring(err)}`)
				end
			end
		end

		if #failures > 0 then
			return false, "Timed leaderboard removal failed for " .. table.concat(failures, "; ")
		end

		return true, nil
	end
end

function TimedLeaderboards.Install(PlayerState: any, internals: any): ()
	local config = internals.Config
	local leaderboardConfig = if typeof(config) == "table" then config.Leaderboard else nil
	local enabled = typeof(leaderboardConfig) == "table" and leaderboardConfig.Enabled == true
	local leaderboardModule = internals.LeaderboardModule
	local getPathKeys = internals.GetPathKeys
	local dataUtils = internals.DataUtils

	local boards: {Board} = {}
	if enabled then
		boards = TimedLeaderboards.ParseBoards(leaderboardConfig.TimedStats, leaderboardConfig.DataStoreName, internals.IsServerOnlyPath)
	end

	local tracker = TimedLeaderboards.CreateTracker({
		Boards = boards,
		LeaderboardModule = leaderboardModule,
		ReadStat = function(replica: any, statName: string): any
			return dataUtils.GetNestedValue(replica.Data, getPathKeys(statName))
		end,
		ValidateReplica = Validation.ValidateReplica,
	})

	local function CheckBoard(statName: any, period: any, apiName: string): boolean
		if not enabled then
			return false
		end

		if not LeaderboardPeriods.IsPeriod(period) then
			warn(`[PlayerState] {apiName} period must be "Daily", "Weekly" or "Monthly", got {tostring(period)}`)
			return false
		end

		if not tracker.HasBoard(statName, period) then
			warn(`[PlayerState] Stat "{tostring(statName)}" has no {period} leaderboard. Add an entry with Stat = "{tostring(statName)}" and Period = "{period}" to CONFIG.Leaderboard.TimedStats`)
			return false
		end

		return true
	end

	local originalGetLeaderboard = PlayerState.GetLeaderboard
	local originalGetPlayerRank = PlayerState.GetPlayerRank

	PlayerState.GetLeaderboard = function(statName: string, limit: number, period: string?): {LeaderboardEntry}
		if period == nil then
			return originalGetLeaderboard(statName, limit)
		end

		if not CheckBoard(statName, period, "GetLeaderboard") then
			return {}
		end

		return tracker.GetLeaderboard(statName, limit, period)
	end

	PlayerState.GetPlayerRank = function(player: Player, statName: string, period: string?): number?
		if period == nil then
			return originalGetPlayerRank(player, statName)
		end

		if not CheckBoard(statName, period, "GetPlayerRank") then
			return nil
		end

		if not Validation.ValidatePlayer(player) then
			return nil
		end

		return tracker.GetPlayerRank(player, statName, period)
	end

	PlayerState.GetLeaderboardScore = function(player: Player, statName: string, period: string): number?
		if not CheckBoard(statName, period, "GetLeaderboardScore") then
			return nil
		end

		if not Validation.ValidatePlayer(player) then
			return nil
		end

		return tracker.GetPlayerScore(player, statName, period)
	end

	PlayerState.GetLeaderboardResetTime = function(period: string): number?
		if not LeaderboardPeriods.IsPeriod(period) then
			warn(`[PlayerState] GetLeaderboardResetTime period must be "Daily", "Weekly" or "Monthly", got {tostring(period)}`)
			return nil
		end

		local _, _, endsAt = LeaderboardPeriods.GetPeriodInfo(period, os.time())
		return endsAt
	end

	if #boards == 0 then
		return
	end

	local registerEraser = PlayerState.RegisterUserDataEraser
	if typeof(registerEraser) == "function" then
		registerEraser("TimedLeaderboards", TimedLeaderboards.CreateEraser(boards, leaderboardModule, nil))
	end

	leaderboardModule.AddExtension({
		SyncAll = tracker.SyncAll,
		WriteAll = tracker.WriteAll,
		PlayerLeaving = tracker.StopPlayer,
	})

	PlayerState.ProfileLoaded:Connect(function(player: Player, data: any)
		if internals.IsMutationBlocked(player) then
			return
		end

		local replica = PlayerState.GetReplica(player)
		if replica == nil then
			return
		end

		tracker.StartPlayer(player, data, replica)

		for _, statName in tracker.GetStatNames() do
			local connection = PlayerState.OnChanged(player, statName, function(newValue: any)
				tracker.OnStatChanged(player, statName, newValue)
			end)
			if connection ~= nil then
				tracker.AddConnection(player, connection)
			end
		end

		task.spawn(tracker.SyncPlayer, player)
	end)

	task.spawn(function()
		while true do
			local now = os.time()
			local _, _, endsAt = LeaderboardPeriods.GetPeriodInfo("Daily", now)
			task.wait(math.max(endsAt - now, 0) + 1)

			if internals.IsShuttingDown() then
				return
			end

			tracker.Rollover()
		end
	end)
end

return TimedLeaderboards
