--!strict

local Transfer = {}

local function IsPlayer(value: any): boolean
	return typeof(value) == "Instance" and value:IsA("Player")
end

local function FindStoredKey(container: {[any]: any}, key: any): any
	if container[key] ~= nil then
		return key
	end

	if type(key) == "number" then
		local stringKey = tostring(key)
		if container[stringKey] ~= nil then
			return stringKey
		end
	elseif type(key) == "string" then
		local numericKey = tonumber(key)
		if numericKey ~= nil and tostring(numericKey) == key and container[numericKey] ~= nil then
			return numericKey
		end
	end

	return nil
end

function Transfer.Install(PlayerState: any, internals: any): ()
	local Utils = internals.Utils
	local DataUtils = internals.DataUtils

	local CloneValue = Utils.CloneIfTable

	local function CheckPlayers(apiName: string, fromPlayer: any, toPlayer: any): boolean
		if not IsPlayer(fromPlayer) or not IsPlayer(toPlayer) then
			warn(`[PlayerState] {apiName} needs two Player objects`)
			return false
		end

		for _, player in {fromPlayer :: Player, toPlayer :: Player} do
			if not PlayerState.IsPlayerDataReady(player) then
				warn(`[PlayerState] {apiName} failed: {player.Name}'s data is not loaded on this server`)
				return false
			end

			if internals.IsMutationBlocked(player) then
				warn(`[PlayerState] Blocked {apiName} for {player.Name} (ReadOnly mode).`)
				return false
			end
		end

		return true
	end

	local function CheckPath(apiName: string, path: any): boolean
		if type(path) ~= "string" or not internals.IsValidWritePath(path) then
			warn(`[PlayerState] {apiName} rejected invalid path "{tostring(path)}"`)
			return false
		end

		if internals.IsLeaderstatsPath(path) then
			warn(`[PlayerState] {apiName} can't move leaderstats path "{path}". Change the actual data source that the leaderstat references instead.`)
			return false
		end

		return true
	end

	local function Restore(apiName: string, player: Player, path: string, snapshot: any): ()
		if not PlayerState.SetPath(player, path, snapshot) then
			warn(`[PlayerState] {apiName} rollback failed for {player.Name} at "{path}"; their data may be out of sync`)
		end
	end

	PlayerState.Transfer = function(fromPlayer: Player, toPlayer: Player, path: string, amount: number): boolean
		if not CheckPlayers("Transfer", fromPlayer, toPlayer) or not CheckPath("Transfer", path) then
			return false
		end

		if type(amount) ~= "number" or amount ~= amount or amount <= 0 or amount == math.huge then
			warn(`[PlayerState] Transfer amount must be a finite positive number, got {tostring(amount)}`)
			return false
		end

		local fromValue = PlayerState.GetPath(fromPlayer, path)
		if type(fromValue) ~= "number" then
			warn(`[PlayerState] Transfer failed: "{path}" is not a number for {fromPlayer.Name}`)
			return false
		end

		if type(PlayerState.GetPath(toPlayer, path)) ~= "number" then
			warn(`[PlayerState] Transfer failed: "{path}" is not a number for {toPlayer.Name}`)
			return false
		end

		if fromValue < amount then
			return false
		end

		if not PlayerState.Decrement(fromPlayer, path, amount) then
			return false
		end

		if PlayerState.Increment(toPlayer, path, amount) then
			return true
		end

		Restore("Transfer", fromPlayer, path, fromValue)
		warn(`[PlayerState] Transfer of {amount} at "{path}" from {fromPlayer.Name} to {toPlayer.Name} failed and was rolled back`)

		return false
	end

	PlayerState.TransferItem = function(fromPlayer: Player, toPlayer: Player, fromPath: string, keyOrIndex: string | number, toPath: string?): boolean
		local destinationPath: string = if toPath == nil then fromPath else toPath

		if not CheckPlayers("TransferItem", fromPlayer, toPlayer) then
			return false
		end

		if not CheckPath("TransferItem", fromPath) or not CheckPath("TransferItem", destinationPath) then
			return false
		end

		local source = PlayerState.GetPath(fromPlayer, fromPath)
		if type(source) ~= "table" then
			warn(`[PlayerState] TransferItem failed: "{fromPath}" is not a table for {fromPlayer.Name}`)
			return false
		end

		local destination = PlayerState.GetPath(toPlayer, destinationPath)
		local snapshot = CloneValue(source)

		if type(keyOrIndex) == "number" and keyOrIndex % 1 == 0 and DataUtils.IsArray(source) then
			local index = keyOrIndex :: number
			if index < 1 or index > #source then
				warn(`[PlayerState] TransferItem index {index} is out of range for "{fromPath}" ({#source} items) for {fromPlayer.Name}`)
				return false
			end

			if type(destination) ~= "table" or (next(destination) ~= nil and not DataUtils.IsArray(destination)) then
				warn(`[PlayerState] TransferItem failed: "{destinationPath}" is not an array for {toPlayer.Name}`)
				return false
			end

			local item = CloneValue(source[index])

			if not PlayerState.RemoveFromArray(fromPlayer, fromPath, index) then
				return false
			end

			if PlayerState.AddToArray(toPlayer, destinationPath, item) then
				return true
			end

			Restore("TransferItem", fromPlayer, fromPath, snapshot)
			warn(`[PlayerState] TransferItem from "{fromPath}" to "{destinationPath}" failed and was rolled back`)

			return false
		end

		if type(keyOrIndex) ~= "string" and type(keyOrIndex) ~= "number" then
			warn(`[PlayerState] TransferItem key must be a string or number, got {typeof(keyOrIndex)}`)
			return false
		end

		local storedKey = FindStoredKey(source, keyOrIndex)
		if storedKey == nil then
			warn(`[PlayerState] TransferItem failed: "{fromPath}" has no entry "{tostring(keyOrIndex)}" for {fromPlayer.Name}`)
			return false
		end

		if destination ~= nil and type(destination) ~= "table" then
			warn(`[PlayerState] TransferItem failed: "{destinationPath}" is not a dictionary for {toPlayer.Name}`)
			return false
		end

		if type(destination) == "table" and FindStoredKey(destination, keyOrIndex) ~= nil then
			warn(`[PlayerState] TransferItem failed: {toPlayer.Name} already has "{tostring(keyOrIndex)}" in "{destinationPath}"`)
			return false
		end

		local item = CloneValue(source[storedKey])
		local destinationKey = if type(storedKey) == "number" then tostring(storedKey) else storedKey

		local removed
		if type(storedKey) == "string" then
			removed = PlayerState.RemoveFromDict(fromPlayer, fromPath, storedKey)
		else
			removed = PlayerState.SetPath(fromPlayer, `{fromPath}.{tostring(storedKey)}`, nil)
		end

		if not removed then
			return false
		end

		if PlayerState.SetInDict(toPlayer, destinationPath, destinationKey, item) then
			return true
		end

		Restore("TransferItem", fromPlayer, fromPath, snapshot)
		warn(`[PlayerState] TransferItem from "{fromPath}" to "{destinationPath}" failed and was rolled back`)

		return false
	end
end

return Transfer
