--!strict

local Players = game:GetService("Players")

local Validation = {}

function Validation.ValidatePlayer(player: Player): boolean
	return player and player.Parent == Players
end

function Validation.ValidateReplica(replica: any?): boolean
	return replica ~= nil and replica:IsActive()
end

function Validation.ValidateProfile(profile: any?): boolean
	return profile ~= nil and profile:IsActive()
end

function Validation.IsInvalidNumber(value: any): boolean
	return type(value) == "number" and (value ~= value or value == math.huge or value == -math.huge)
end

local MAX_INVALID_NUMBER_DEPTH = 64

local function TableHasInvalidNumber(value: {[any]: any}, depth: number, seen: {[any]: boolean}): boolean
	if depth > MAX_INVALID_NUMBER_DEPTH or seen[value] then
		return false
	end

	seen[value] = true

	for key, child in value do
		if type(key) == "number" and (key == math.huge or key == -math.huge) then
			return true
		end

		if type(child) == "number" then
			if child ~= child or child == math.huge or child == -math.huge then
				return true
			end
		elseif type(child) == "table" then
			if TableHasInvalidNumber(child, depth + 1, seen) then
				return true
			end
		end
	end

	return false
end

function Validation.ContainsInvalidNumber(value: any): boolean
	if type(value) == "table" then
		return TableHasInvalidNumber(value, 1, {})
	end

	return Validation.IsInvalidNumber(value)
end

function Validation.IsFiniteNumber(value: any): boolean
	return type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
end

function Validation.IsValidWritePath(path: any): boolean
	if type(path) ~= "string" or path == "" then
		return false
	end

	return string.byte(path, 1) ~= 46 and string.byte(path, -1) ~= 46 and string.find(path, "..", 1, true) == nil
end

return Validation
