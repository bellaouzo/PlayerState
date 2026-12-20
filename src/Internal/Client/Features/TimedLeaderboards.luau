--!strict

local Leaderboard = require(script.Parent.Parent.Leaderboard)
local LeaderboardPeriods = require(script.Parent.Parent.Parent.Shared.LeaderboardPeriods)

local TimedLeaderboards = {}

local function CheckPeriod(period: any, apiName: string): boolean
	if LeaderboardPeriods.IsPeriod(period) then
		return true
	end

	warn(`[PlayerState] {apiName} period must be "Daily", "Weekly" or "Monthly", got {tostring(period)}`)
	return false
end

function TimedLeaderboards.Install(PlayerState: any, internals: any): ()
	local originalGetLeaderboard = PlayerState.GetLeaderboard
	local originalGetLeaderboardInfo = PlayerState.GetLeaderboardInfo

	PlayerState.GetLeaderboard = function(statName: string, limit: number?, period: string?): {Leaderboard.LeaderboardEntry}
		if period == nil then
			return originalGetLeaderboard(statName, limit)
		end

		if typeof(statName) ~= "string" or not CheckPeriod(period, "GetLeaderboard") then
			return {}
		end

		if not internals.WaitForData() then
			return {}
		end

		return Leaderboard.GetLeaderboard(internals.GetLocalReplicaRef(), LeaderboardPeriods.BoardKey(statName, period), limit)
	end

	PlayerState.GetLeaderboardInfo = function(statName: string, period: string?): Leaderboard.LeaderboardInfo?
		if period == nil then
			return originalGetLeaderboardInfo(statName)
		end

		if typeof(statName) ~= "string" or not CheckPeriod(period, "GetLeaderboardInfo") then
			return nil
		end

		if not internals.WaitForData() then
			return nil
		end

		return Leaderboard.GetTimedLeaderboardInfo(internals.GetLocalReplicaRef(), statName, period)
	end

	PlayerState.GetLeaderboardResetTime = function(period: string): number?
		if not CheckPeriod(period, "GetLeaderboardResetTime") then
			return nil
		end

		local _, _, endsAt = LeaderboardPeriods.GetPeriodInfo(period, workspace:GetServerTimeNow())
		return endsAt
	end
end

return TimedLeaderboards
