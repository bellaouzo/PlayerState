--!strict

local Players = game:GetService("Players")

type Operation = {
	path: string,
	value: any,
}

local Update = {}

local function IsPathKey(key: any): boolean
	return type(key) == "string" and key ~= "" and string.find(key, ".", 1, true) == nil
end

local function HasOnlyPathKeys(value: {[any]: any}): boolean
	for key in value do
		if not IsPathKey(key) then
			return false
		end
	end

	return true
end

local function CanDescend(oldValue: any, newValue: any): boolean
	return type(oldValue) == "table" and type(newValue) == "table" and HasOnlyPathKeys(oldValue) and HasOnlyPathKeys(newValue)
end

local function DeepEqual(a: any, b: any): boolean
	if rawequal(a, b) then
		return true
	end

	if type(a) ~= "table" or type(b) ~= "table" then
		return a ~= a and b ~= b
	end

	for key, value in a do
		if not DeepEqual(value, b[key]) then
			return false
		end
	end

	for key in b do
		if a[key] == nil then
			return false
		end
	end

	return true
end

local function FindProblem(value: any, stack: {[any]: boolean}): string?
	if type(value) == "number" then
		if value ~= value or value == math.huge or value == -math.huge then
			return "a NaN or infinite number"
		end
		return nil
	end

	if type(value) ~= "table" then
		return nil
	end

	if stack[value] then
		return "a table that contains itself"
	end

	stack[value] = true
	for _, child in value do
		local problem = FindProblem(child, stack)
		if problem ~= nil then
			return problem
		end
	end
	stack[value] = nil

	return nil
end

local DiffInto: (oldTable: {[any]: any}, newTable: {[any]: any}, prefix: string, operations: {Operation}) -> ()

local function DiffValue(oldValue: any, newValue: any, path: string, operations: {Operation}): ()
	if rawequal(oldValue, newValue) then
		return
	end

	if CanDescend(oldValue, newValue) then
		DiffInto(oldValue, newValue, path .. ".", operations)
		return
	end

	if DeepEqual(oldValue, newValue) then
		return
	end

	table.insert(operations, {path = path, value = newValue})
end

DiffInto = function(oldTable: {[any]: any}, newTable: {[any]: any}, prefix: string, operations: {Operation}): ()
	for key, newValue in newTable do
		if IsPathKey(key) then
			DiffValue(oldTable[key], newValue, prefix .. key, operations)
		end
	end

	for key in oldTable do
		if IsPathKey(key) and newTable[key] == nil then
			table.insert(operations, {path = prefix .. key, value = nil})
		end
	end
end

function Update.Install(PlayerState: any, internals: any): ()
	local Utils = internals.Utils
	local RunBatchUnbounded = internals.RunBatchUnbounded

	local CloneValue = Utils.CloneIfTable

	local function Reject(player: Player, message: string): boolean
		warn(`[PlayerState] Update rejected for {player.Name}, nothing was changed: {message}`)
		return false
	end

	local function ReadRootView(player: Player): {[any]: any}?
		local profile = PlayerState.GetProfile(player)
		if not profile then
			return nil
		end

		local data = profile.Data
		if type(data) ~= "table" then
			return nil
		end

		local view: {[any]: any} = {}
		for key, value in data do
			view[key] = value
		end

		local getCapture = internals.GetRuntimeCapture
		local capture = if getCapture then getCapture(profile) else nil
		if type(capture) == "table" then
			for root, value in capture do
				if IsPathKey(root) then
					view[root] = value
				end
			end
		end

		return view
	end

	local function Apply(player: Player, pending: {Operation}): boolean
		if #pending == 0 then
			return true
		end

		if not PlayerState.IsPlayerDataReady(player) then
			return Reject(player, "their data is no longer loaded")
		end

		local operations: {Operation} = {}
		for _, operation in pending do
			if operation.value ~= nil or PlayerState.GetPath(player, operation.path) ~= nil then
				table.insert(operations, operation)
			end
		end

		if #operations == 0 then
			return true
		end

		local ok, applied = RunBatchUnbounded(PlayerState.BatchSetValues, player, operations)

		if not ok then
			warn(`[PlayerState] Update failed for {player.Name}: {applied}`)
			return false
		end

		if applied ~= true then
			return false
		end

		PlayerState.FlushBatch(player)

		return true
	end

	PlayerState.Update = function(player: Player, pathOrFn: any, maybeFn: any): boolean
		local path: string? = nil
		local fn: any = pathOrFn
		if type(pathOrFn) == "string" then
			path = pathOrFn
			fn = maybeFn
		end

		if type(fn) ~= "function" then
			warn("[PlayerState] Update needs a function: Update(player, fn) or Update(player, path, fn)")
			return false
		end

		if typeof(player) ~= "Instance" or not player:IsA("Player") or player.Parent ~= Players then
			return false
		end

		if internals.IsMutationBlocked(player) then
			warn(`[PlayerState] Blocked Update for {player.Name} (ReadOnly mode).`)
			return false
		end

		local current: any
		if path ~= nil then
			if not internals.IsValidWritePath(path) then
				return Reject(player, `invalid path "{path}"`)
			end

			if internals.IsLeaderstatsPath(path) then
				return Reject(player, `"{path}" is a leaderstats path. Change the actual data source that the leaderstat references instead.`)
			end

			if not PlayerState.GetProfile(player) then
				return false
			end

			current = PlayerState.GetPath(player, path)
		else
			current = ReadRootView(player)
			if current == nil then
				return false
			end
		end

		local base = CloneValue(current)
		local draft = CloneValue(current)

		local ok, result = pcall(fn, draft)
		if not ok then
			warn(`[PlayerState] Update function errored for {player.Name}, nothing was changed: {result}`)
			return false
		end

		if result ~= nil then
			draft = result
		end

		local operations: {Operation} = {}
		if path ~= nil then
			DiffValue(base, draft, path, operations)
		else
			if type(draft) ~= "table" then
				return Reject(player, "the function must edit the data table in place or return a table")
			end

			for key in draft do
				if not IsPathKey(key) and base[key] == nil then
					return Reject(player, `top-level key {tostring(key)} can't be written. Data keys must be non-empty strings without dots.`)
				end
			end

			DiffInto(base, draft, "", operations)
		end

		for _, operation in operations do
			if internals.IsLeaderstatsPath(operation.path) then
				return Reject(player, `it changes leaderstats path "{operation.path}". Change the actual data source that the leaderstat references instead.`)
			end

			if not internals.IsValidWritePath(operation.path) then
				return Reject(player, `invalid path "{operation.path}"`)
			end

			local problem = FindProblem(operation.value, {})
			if problem ~= nil then
				return Reject(player, `"{operation.path}" contains {problem}`)
			end
		end

		for _, operation in operations do
			operation.value = CloneValue(operation.value)
		end

		return Apply(player, operations)
	end
end

return Update
