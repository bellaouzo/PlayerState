--!strict

local Validation = require(script.Parent.Validation)
local DataUtils = require(script.Parent.DataUtils)
local OfflineData = require(script.Parent.OfflineData)
local DataWipe = require(script.Parent.DataWipe)
local State = require(script.Parent.State)

type PlayerData = any
type LeaderboardEntry = {
	userId: number,
	score: number,
	rank: number,
}

local replicas = State.replicas
local profiles = State.profiles

local PlayerState: any
local CONFIG: any
local profileStore: any
local LeaderboardModule: any
local BatchModule: any
local _IsLeaderboardEnabled: () -> boolean
local _GetWritableReplica: (player: Player) -> any
local _IsValidWritePath: (path: any) -> boolean
local _IsLeaderstatsPath: (path: string) -> boolean
local _RejectInvalidNumber: (value: any, apiName: string, path: string) -> boolean
local GetPathKeys: (path: string) -> {string}
local GetNestedValue: (data: any, path: string) -> any
local RUNTIME_NON_PERSISTENT_ROOTS: {string}
local CLEAN_KEEP_ROOTS: {string}

local ColdApi = {}

local function _QueueTrackedOfflineScores(userId: number, data: any): ()
	if not _IsLeaderboardEnabled() then
		return
	end

	for _, statName in LeaderboardModule.GetTrackedStats() do
		local score = GetNestedValue(data, statName)
		if typeof(score) == "number" then
			LeaderboardModule.QueueOfflineScore(statName, userId, score)
		end
	end
end

local function _QueueTrackedOfflineScoresUnder(userId: number, path: string, data: any): ()
	local statNames: {string} = {}
	if LeaderboardModule.IsStatTracked(path) then
		table.insert(statNames, path)
	end
	local nested = LeaderboardModule.GetTrackedStatsUnder(path)
	if nested ~= nil then
		for _, statName in nested do
			table.insert(statNames, statName)
		end
	end

	for _, statName in statNames do
		local score = GetNestedValue(data, statName)
		if typeof(score) == "number" then
			LeaderboardModule.QueueOfflineScore(statName, userId, score)
		end
	end
end

local function _SyncAllTrackedFromReplica(replica: any): ()
	if not _IsLeaderboardEnabled() then
		return
	end

	for _, statName in LeaderboardModule.GetTrackedStats() do
		local score = GetNestedValue(replica.Data, statName)
		if typeof(score) == "number" then
			LeaderboardModule.UpdateReplicaLeaderboardScore(replica, statName, score)
		end
	end
end

function ColdApi.GetOfflineData(userId: number): PlayerData?
	return OfflineData.GetOfflineData(
		userId,
		CONFIG,
		profileStore,
		function(player: Player)
			return PlayerState.GetAll(player)
		end
	)
end

function ColdApi.SetOfflineData(userId: number, path: string, value: any): boolean
	if not _IsValidWritePath(path) then
		warn(`[PlayerState] SetOfflineData rejected invalid path "{path}"`)
		return false
	end

	if _IsLeaderstatsPath(path) then
		warn(`[PlayerState] Cannot set offline value for leaderstats path "{path}". Change the actual data source that the leaderstat references instead.`)
		return false
	end

	if DataUtils.IsPathInRuntimeRoots(path, RUNTIME_NON_PERSISTENT_ROOTS) then
		warn(`[PlayerState] Cannot set offline value for runtime-only path "{path}"`)
		return false
	end

	if _RejectInvalidNumber(value, "SetOfflineData", path) then
		return false
	end

	return OfflineData.SetOfflineData(
		userId,
		path,
		value,
		CONFIG,
		profileStore,
		function(player: Player, p: string, v: any)
			return PlayerState.SetPath(player, p, v)
		end,
		GetPathKeys,
		function(data: any, template: any)
			if CONFIG.CleanExtraFields then
				DataUtils.CleanData(data, template, CLEAN_KEEP_ROOTS)
			end
		end,
		function(data: any)
			_QueueTrackedOfflineScoresUnder(userId, path, data)
		end
	)
end

function ColdApi.WipePlayerData(player: Player): boolean
	if not _GetWritableReplica(player) then
		return false
	end

	BatchModule.DropPlayerBatch(player)

	return DataWipe.WipePlayerData(
		player,
		CONFIG,
		function(p: Player)
			return profiles[p]
		end,
		function(p: Player)
			return replicas[p]
		end,
		Validation.ValidatePlayer,
		Validation.ValidateProfile,
		Validation.ValidateReplica,
		_SyncAllTrackedFromReplica
	)
end

function ColdApi.WipeOfflinePlayerData(userId: number): boolean
	return DataWipe.WipeOfflinePlayerData(
		userId,
		CONFIG,
		profileStore,
		PlayerState.WipePlayerData,
		function(data: any, template: any)
			if CONFIG.CleanExtraFields then
				DataUtils.CleanData(data, template, CLEAN_KEEP_ROOTS)
			end
		end,
		function(data: any)
			_QueueTrackedOfflineScores(userId, data)
		end
	)
end

function ColdApi.UpdateLeaderboard(player: Player, statName: string, score: number): boolean
	if not _IsLeaderboardEnabled() then
		warn("[PlayerState] Leaderboard functionality is disabled")
		return false
	end

	if not LeaderboardModule.IsStatTracked(statName) then
		warn(`[PlayerState] Stat "{statName}" is not configured as a tracked leaderboard stat. Add it to CONFIG.Leaderboard.TrackedStats`)
		return false
	end

	return PlayerState.SetPath(player, statName, score)
end

function ColdApi.GetLeaderboard(statName: string, limit: number): {LeaderboardEntry}
	if not _IsLeaderboardEnabled() then
		return {}
	end

	if not LeaderboardModule.IsStatTracked(statName) then
		warn(`[PlayerState] Stat "{statName}" is not configured as a tracked leaderboard stat. Add it to CONFIG.Leaderboard.TrackedStats`)
		return {}
	end

	return LeaderboardModule.GetLeaderboardInternal(statName, limit)
end

function ColdApi.GetPlayerRank(player: Player, statName: string): number?
	if not _IsLeaderboardEnabled() then
		return nil
	end

	if not LeaderboardModule.IsStatTracked(statName) then
		warn(`[PlayerState] Stat "{statName}" is not configured as a tracked leaderboard stat. Add it to CONFIG.Leaderboard.TrackedStats`)
		return nil
	end

	if not Validation.ValidatePlayer(player) then
		return nil
	end

	local leaderboard = PlayerState.GetLeaderboard(statName, 100)

	for _, entry in (leaderboard) do
		if entry.userId == player.UserId then
			return entry.rank
		end
	end

	return nil
end

function ColdApi.Install(playerState: any, ctx: any): ()
	PlayerState = playerState
	CONFIG = ctx.Config
	profileStore = ctx.ProfileStore
	LeaderboardModule = ctx.LeaderboardModule
	BatchModule = ctx.BatchModule
	_IsLeaderboardEnabled = ctx.IsLeaderboardEnabled
	_GetWritableReplica = ctx.GetWritableReplica
	_IsValidWritePath = ctx.IsValidWritePath
	_IsLeaderstatsPath = ctx.IsLeaderstatsPath
	_RejectInvalidNumber = ctx.RejectInvalidNumber
	GetPathKeys = ctx.GetPathKeys
	GetNestedValue = ctx.GetNestedValue
	RUNTIME_NON_PERSISTENT_ROOTS = ctx.ServerConfig.RUNTIME_NON_PERSISTENT_ROOTS
	CLEAN_KEEP_ROOTS = ctx.ServerConfig.CLEAN_KEEP_ROOTS

	playerState.GetOfflineData = ColdApi.GetOfflineData
	playerState.SetOfflineData = ColdApi.SetOfflineData
	playerState.WipePlayerData = ColdApi.WipePlayerData
	playerState.WipeOfflinePlayerData = ColdApi.WipeOfflinePlayerData
	playerState.UpdateLeaderboard = ColdApi.UpdateLeaderboard
	playerState.GetLeaderboard = ColdApi.GetLeaderboard
	playerState.GetPlayerRank = ColdApi.GetPlayerRank
end

return ColdApi
