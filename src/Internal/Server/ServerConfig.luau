--!strict

local ServerConfig = {}

export type ServerConfigValues = {
	AUTO_CLONE_TABLES: any,
	RUNTIME_NON_PERSISTENT_ROOTS: {string},
	SERVER_ONLY_ROOTS: {string},
	SERVER_ONLY_ROOT_LOOKUP: {[string]: boolean},
	SERVER_ONLY_NESTED_PATHS: {string},
	SERVER_ONLY_HIDDEN_UNDER: {[string]: {string}},
	HAS_SERVER_ONLY: boolean,
	HAS_NESTED_SERVER_ONLY: boolean,
	SKIP_UNCHANGED_WRITES: boolean,
	RUNTIME_ROOT_LOOKUP: {[string]: boolean},
	CLEAN_KEEP_ROOTS: {string},
	SAVE_DATA_MIN_INTERVAL: number,
	START_SESSION_TIMEOUT: number,
	RELEASE_FLAG_LIFETIME: number,
	ResolveViewedUserSettings: () -> (number, boolean),
}

function ServerConfig.Build(CONFIG: any, DataUtils: any): ServerConfigValues
	local AUTO_CLONE_TABLES = CONFIG.AutoCloneTables
	local RUNTIME_NON_PERSISTENT_ROOTS: {string} = DataUtils.ResolveRuntimeNonPersistentRoots(CONFIG.RuntimeNonPersistentRoots)
	local SERVER_ONLY_ROOTS: {string} = DataUtils.ResolveServerOnlyRoots(CONFIG.ServerOnlyRoots)
	local SERVER_ONLY_ROOT_LOOKUP: {[string]: boolean} = {}
	local SERVER_ONLY_NESTED_PATHS: {string} = {}
	local SERVER_ONLY_HIDDEN_UNDER: {[string]: {string}} = {}

	for _, root in SERVER_ONLY_ROOTS do
		if string.find(root, ".", 1, true) then
			table.insert(SERVER_ONLY_NESTED_PATHS, root)
		else
			SERVER_ONLY_ROOT_LOOKUP[root] = true
		end
	end

	for _, nestedPath in SERVER_ONLY_NESTED_PATHS do
		local segments = string.split(nestedPath, ".")
		local prefix = ""
		for depth = 1, #segments - 1 do
			prefix = if depth == 1 then segments[1] else prefix .. "." .. segments[depth]
			local hidden = SERVER_ONLY_HIDDEN_UNDER[prefix]
			if hidden == nil then
				hidden = {}
				SERVER_ONLY_HIDDEN_UNDER[prefix] = hidden
			end
			table.insert(hidden, table.concat(segments, ".", depth + 1))
		end
	end

	local HAS_SERVER_ONLY = #SERVER_ONLY_ROOTS > 0
	local HAS_NESTED_SERVER_ONLY = #SERVER_ONLY_NESTED_PATHS > 0
	local SKIP_UNCHANGED_WRITES = CONFIG.SkipUnchangedWrites == true
	local RUNTIME_ROOT_LOOKUP: {[string]: boolean} = {}

	for _, root in RUNTIME_NON_PERSISTENT_ROOTS do
		if not string.find(root, ".", 1, true) then
			RUNTIME_ROOT_LOOKUP[root] = true
		end
	end

	if typeof(CONFIG.Leaderboard) == "table" and typeof(CONFIG.Leaderboard.SyncInterval) == "number" and CONFIG.Leaderboard.SyncInterval < 60 then
		warn("[PlayerState] SyncInterval should be >= 60 seconds for optimal performance. Setting to 60.")

		CONFIG.Leaderboard.SyncInterval = 60
	end

	if typeof(CONFIG.Leaderboard) == "table" then
		local lb = CONFIG.Leaderboard :: any
		if lb.FullLeaderboardWriteInterval == nil and type(lb.ReconcileInterval) == "number" then
			lb.FullLeaderboardWriteInterval = lb.ReconcileInterval
		end
		if type(lb.FullLeaderboardWriteInterval) == "number" and lb.FullLeaderboardWriteInterval > 0 and lb.FullLeaderboardWriteInterval < 60 then
			warn("[PlayerState] FullLeaderboardWriteInterval should be >= 60 seconds when enabled. Setting to 60.")
			lb.FullLeaderboardWriteInterval = 60
		end
	end

	local function _ResolveCleanKeepRoots(): {string}
		local keepRoots: {string} = { "_Migration", "_PlayerState" }
		local seen: {[string]: boolean} = { _Migration = true, _PlayerState = true }

		local function addRoot(path: any)
			if typeof(path) ~= "string" or path == "" then
				return
			end
			local dotIndex = string.find(path, ".", 1, true)
			local root = if dotIndex then string.sub(path, 1, dotIndex - 1) else path
			if not seen[root] then
				seen[root] = true
				table.insert(keepRoots, root)
			end
		end

		local legacyConfig = CONFIG.LegacyDataStore
		if typeof(legacyConfig) == "table" then
			local advanced = (legacyConfig :: any).advanced
			local marker = if typeof(advanced) == "table" then advanced.marker else nil
			if typeof(marker) == "table" then
				addRoot(marker.path)
			end
		end

		for _, root in RUNTIME_NON_PERSISTENT_ROOTS do
			addRoot(root)
		end

		return keepRoots
	end

	local function _ResolveViewedUserSettings(): (number, boolean)
		local viewedConfig = CONFIG.ViewedUser
		if typeof(viewedConfig) ~= "table" then
			return 0, true
		end

		local viewedUserId = viewedConfig.ViewedUserId
		if typeof(viewedUserId) ~= "number" then
			if viewedUserId ~= nil then
				warn("[PlayerState] CONFIG.ViewedUser.ViewedUserId must be a number. Falling back to 0.")
			end

			viewedUserId = 0
		end

		viewedUserId = math.floor(viewedUserId)
		if viewedUserId < 0 then
			warn("[PlayerState] CONFIG.ViewedUser.ViewedUserId cannot be negative. Falling back to 0.")

			viewedUserId = 0
		end

		local readOnly = viewedConfig.ReadOnly
		if typeof(readOnly) ~= "boolean" then
			if readOnly ~= nil then
				warn("[PlayerState] CONFIG.ViewedUser.ReadOnly must be a boolean. Falling back to true.")
			end

			readOnly = true
		end

		return viewedUserId, readOnly
	end

	return {
		AUTO_CLONE_TABLES = AUTO_CLONE_TABLES,
		RUNTIME_NON_PERSISTENT_ROOTS = RUNTIME_NON_PERSISTENT_ROOTS,
		SERVER_ONLY_ROOTS = SERVER_ONLY_ROOTS,
		SERVER_ONLY_ROOT_LOOKUP = SERVER_ONLY_ROOT_LOOKUP,
		SERVER_ONLY_NESTED_PATHS = SERVER_ONLY_NESTED_PATHS,
		SERVER_ONLY_HIDDEN_UNDER = SERVER_ONLY_HIDDEN_UNDER,
		HAS_SERVER_ONLY = HAS_SERVER_ONLY,
		HAS_NESTED_SERVER_ONLY = HAS_NESTED_SERVER_ONLY,
		SKIP_UNCHANGED_WRITES = SKIP_UNCHANGED_WRITES,
		RUNTIME_ROOT_LOOKUP = RUNTIME_ROOT_LOOKUP,
		CLEAN_KEEP_ROOTS = _ResolveCleanKeepRoots(),
		SAVE_DATA_MIN_INTERVAL = 6,
		START_SESSION_TIMEOUT = 120,
		RELEASE_FLAG_LIFETIME = 10,
		ResolveViewedUserSettings = _ResolveViewedUserSettings,
	}
end

return ServerConfig
