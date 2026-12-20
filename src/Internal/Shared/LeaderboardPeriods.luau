--!strict

export type Period = "Daily" | "Weekly" | "Monthly"

local SECONDS_PER_DAY = 86400

local PERIOD_LOOKUP: {[string]: boolean} = {
	Daily = true,
	Weekly = true,
	Monthly = true,
}

local LeaderboardPeriods = {}

LeaderboardPeriods.Periods = {"Daily", "Weekly", "Monthly"}

function LeaderboardPeriods.IsPeriod(value: any): boolean
	return typeof(value) == "string" and PERIOD_LOOKUP[value] == true
end

function LeaderboardPeriods.BoardKey(statName: string, period: string): string
	return statName .. "@" .. period
end

function LeaderboardPeriods.DaysFromCivil(year: number, month: number, day: number): number
	local y = if month <= 2 then year - 1 else year
	local era = math.floor(y / 400)
	local yearOfEra = y - era * 400
	local shiftedMonth = if month > 2 then month - 3 else month + 9
	local dayOfYear = math.floor((153 * shiftedMonth + 2) / 5) + day - 1
	local dayOfEra = yearOfEra * 365 + math.floor(yearOfEra / 4) - math.floor(yearOfEra / 100) + dayOfYear

	return era * 146097 + dayOfEra - 719468
end

function LeaderboardPeriods.CivilFromDays(days: number): (number, number, number)
	local z = days + 719468
	local era = math.floor(z / 146097)
	local dayOfEra = z - era * 146097
	local yearOfEra = math.floor((dayOfEra - math.floor(dayOfEra / 1460) + math.floor(dayOfEra / 36524) - math.floor(dayOfEra / 146096)) / 365)
	local dayOfYear = dayOfEra - (365 * yearOfEra + math.floor(yearOfEra / 4) - math.floor(yearOfEra / 100))
	local shiftedMonth = math.floor((5 * dayOfYear + 2) / 153)
	local day = dayOfYear - math.floor((153 * shiftedMonth + 2) / 5) + 1
	local month = if shiftedMonth < 10 then shiftedMonth + 3 else shiftedMonth - 9
	local year = yearOfEra + era * 400
	if month <= 2 then
		year += 1
	end

	return year, month, day
end

local function FormatDay(days: number): string
	local year, month, day = LeaderboardPeriods.CivilFromDays(days)
	return string.format("%04d-%02d-%02d", year, month, day)
end

function LeaderboardPeriods.GetPeriodInfo(period: string, now: number): (string, number, number)
	local day = math.floor(math.floor(now) / SECONDS_PER_DAY)

	if period == "Weekly" then
		local startDay = day - (day + 3) % 7
		return FormatDay(startDay), startDay * SECONDS_PER_DAY, (startDay + 7) * SECONDS_PER_DAY
	elseif period == "Monthly" then
		local year, month = LeaderboardPeriods.CivilFromDays(day)
		local startDay = LeaderboardPeriods.DaysFromCivil(year, month, 1)
		local nextYear = if month == 12 then year + 1 else year
		local nextMonth = if month == 12 then 1 else month + 1
		local endDay = LeaderboardPeriods.DaysFromCivil(nextYear, nextMonth, 1)
		return string.format("%04d-%02d", year, month), startDay * SECONDS_PER_DAY, endDay * SECONDS_PER_DAY
	end

	return FormatDay(day), day * SECONDS_PER_DAY, (day + 1) * SECONDS_PER_DAY
end

return LeaderboardPeriods
