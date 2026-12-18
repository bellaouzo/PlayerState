--!strict

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local OUTSIDE_CONFIG_NAME = "PlayerStateConfig"

local requireModule = require :: any

local resolvedConfigs: {[ModuleScript]: any} = {}

local ConfigResolver = {}

function ConfigResolver.PickModule(bundled: ModuleScript, candidate: Instance?): ModuleScript
	if candidate ~= nil and candidate ~= bundled and candidate:IsA("ModuleScript") then
		return candidate :: ModuleScript
	end

	return bundled
end

function ConfigResolver.Resolve(bundled: ModuleScript): any
	local cached = resolvedConfigs[bundled]
	if cached ~= nil then
		return cached
	end

	local chosen = ConfigResolver.PickModule(bundled, ReplicatedStorage:FindFirstChild(OUTSIDE_CONFIG_NAME))
	local config: any = nil

	if chosen ~= bundled then
		local ok, result = pcall(requireModule, chosen)
		if not ok then
			warn(`[PlayerState] ReplicatedStorage.PlayerStateConfig errored while loading, using the bundled config instead: {result}`)
		elseif typeof(result) ~= "table" then
			warn(`[PlayerState] ReplicatedStorage.PlayerStateConfig must return a table, got {typeof(result)}. Using the bundled config instead`)
		else
			config = result
		end
	end

	if config == nil then
		config = requireModule(bundled)
	end

	resolvedConfigs[bundled] = config
	return config
end

return ConfigResolver
