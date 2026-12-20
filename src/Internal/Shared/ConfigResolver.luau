--!strict

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local OUTSIDE_CONFIG_NAME = "PlayerStateConfig"
local OUTSIDE_DEFAULT_DATA_NAME = "PlayerStateDefaultData"
local BUNDLED_DEFAULT_DATA_NAME = "DefaultData"
local DEFAULT_LEADERBOARD_SYNC_INTERVAL = 60
local FILLED_SECTIONS = {"Server", "Client"}

local requireModule = require :: any

local resolvedConfigs: {[Instance]: any} = {}

local ConfigResolver = {}

function ConfigResolver.PickModule(bundled: ModuleScript?, candidate: Instance?): ModuleScript?
	if candidate ~= nil and candidate ~= bundled and candidate:IsA("ModuleScript") then
		return candidate :: ModuleScript
	end

	return bundled
end

function ConfigResolver.ApplyDefaultData(config: any, bundledTemplate: any, outsideTemplate: any): boolean
	if typeof(config) ~= "table" or typeof(outsideTemplate) ~= "table" then
		return false
	end

	local server = config.Server
	if typeof(server) ~= "table" then
		return false
	end

	local profile = server.Profile
	if typeof(profile) ~= "table" then
		return false
	end

	local current = profile.Template
	if rawequal(current, outsideTemplate) then
		return true
	end

	if current == nil or (bundledTemplate ~= nil and rawequal(current, bundledTemplate)) then
		profile.Template = outsideTemplate
		return true
	end

	return false
end

function ConfigResolver.FillDefaults(config: any, bundledConfig: any): any
	if typeof(config) ~= "table" then
		return config
	end

	local useBundled = typeof(bundledConfig) == "table" and not rawequal(config, bundledConfig)

	for _, sectionName in FILLED_SECTIONS do
		local section = config[sectionName]
		if typeof(section) ~= "table" then
			section = {}
			config[sectionName] = section
		end

		local bundledSection = if useBundled then bundledConfig[sectionName] else nil
		if typeof(bundledSection) == "table" then
			for key, value in bundledSection do
				if typeof(value) ~= "table" and section[key] == nil then
					section[key] = value
				end
			end
		end
	end

	local server = config.Server
	local leaderboard = server.Leaderboard
	if typeof(leaderboard) ~= "table" then
		server.Leaderboard = {Enabled = false, TrackedStats = {}}
	else
		local syncInterval = leaderboard.SyncInterval
		if type(syncInterval) ~= "number" or syncInterval ~= syncInterval or syncInterval <= 0 then
			leaderboard.SyncInterval = DEFAULT_LEADERBOARD_SYNC_INTERVAL
		end
	end

	return config
end

local function loadOutsideTable(module: ModuleScript, label: string): any
	local ok, result = pcall(requireModule, module)
	if not ok then
		error(`[PlayerState] ReplicatedStorage.{label} errored while loading. PlayerState won't start with a broken {label}, so player data isn't loaded with the wrong settings: {result}`, 0)
	end

	if typeof(result) ~= "table" then
		error(`[PlayerState] ReplicatedStorage.{label} must return a table, got {typeof(result)}`, 0)
	end

	return result
end

local function loadBundledTable(module: ModuleScript?): any
	if module == nil then
		return nil
	end

	local ok, result = pcall(requireModule, module)
	if ok and typeof(result) == "table" then
		return result
	end

	return nil
end

local function resolveDefaultData(root: Instance?, config: any)
	local bundledModule = if root ~= nil then root:FindFirstChild(BUNDLED_DEFAULT_DATA_NAME) else nil
	local bundledTemplate: any = nil
	if bundledModule ~= nil and bundledModule:IsA("ModuleScript") then
		bundledTemplate = loadBundledTable(bundledModule :: ModuleScript)
	end

	local outsideModule = ReplicatedStorage:FindFirstChild(OUTSIDE_DEFAULT_DATA_NAME)
	if outsideModule ~= nil and outsideModule:IsA("ModuleScript") and outsideModule ~= bundledModule then
		local outsideTemplate = loadOutsideTable(outsideModule :: ModuleScript, OUTSIDE_DEFAULT_DATA_NAME)
		if not ConfigResolver.ApplyDefaultData(config, bundledTemplate, outsideTemplate) then
			warn(`[PlayerState] ReplicatedStorage.{OUTSIDE_DEFAULT_DATA_NAME} is ignored because PlayerStateConfig sets its own Server.Profile.Template`)
		end
		return
	end

	if bundledTemplate ~= nil then
		ConfigResolver.ApplyDefaultData(config, nil, bundledTemplate)
	end
end

function ConfigResolver.Resolve(bundled: ModuleScript?, root: Instance?): any
	local packageRoot: Instance? = root or (if bundled ~= nil then bundled.Parent else nil)
	local cacheKey: Instance? = bundled or packageRoot
	if cacheKey ~= nil then
		local cached = resolvedConfigs[cacheKey]
		if cached ~= nil then
			return cached
		end
	end

	local chosen = ConfigResolver.PickModule(bundled, ReplicatedStorage:FindFirstChild(OUTSIDE_CONFIG_NAME))
	if chosen == nil then
		error(`[PlayerState] No PlayerStateConfig found. Put a PlayerStateConfig ModuleScript in ReplicatedStorage or keep the one bundled with PlayerState`, 0)
	end

	local config: any
	local bundledConfig: any = nil
	if chosen ~= bundled then
		config = loadOutsideTable(chosen :: ModuleScript, OUTSIDE_CONFIG_NAME)
		bundledConfig = loadBundledTable(bundled)
	else
		config = requireModule(chosen)
	end

	resolveDefaultData(packageRoot, config)
	ConfigResolver.FillDefaults(config, bundledConfig)

	if cacheKey ~= nil then
		resolvedConfigs[cacheKey] = config
	end
	return config
end

return ConfigResolver
