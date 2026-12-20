--!strict

local Players = game:GetService("Players")

local Signal = require(script.Parent.Parent.Parent.Parent.Replica.Signal)

local LOAD_ERROR_ATTRIBUTE = "PlayerStateLoadError"
local DEFAULT_SLOW_LOAD_SECONDS = 10

local LoadState = {}

function LoadState.ResolveSlowLoadSeconds(clientConfig: any): number?
	local configured = if typeof(clientConfig) == "table" then clientConfig.SlowLoadWarningSeconds else nil
	if configured == nil then
		return DEFAULT_SLOW_LOAD_SECONDS
	end

	if type(configured) ~= "number" or configured ~= configured or configured <= 0 or configured == math.huge then
		return nil
	end

	return configured
end

function LoadState.Install(PlayerState: any, internals: any): ()
	local changed = Signal.New()
	local state = "Loading"
	local reason: string? = nil

	local function setState(newState: string, newReason: string?): ()
		if state == newState and reason == newReason then
			return
		end

		state = newState
		reason = newReason

		if newState == "Failed" and internals.MarkLoadFailed ~= nil then
			internals.MarkLoadFailed()
		end

		changed:Fire(newState, newReason)
	end

	PlayerState.LoadStateChanged = changed

	function PlayerState.GetLoadState(): (string, string?)
		return state, reason
	end

	local player = Players.LocalPlayer

	local function readLoadError(): boolean
		local value = if player then player:GetAttribute(LOAD_ERROR_ATTRIBUTE) else nil
		if type(value) == "string" and value ~= "" then
			setState("Failed", value)
			return true
		end

		return false
	end

	if player then
		player:GetAttributeChangedSignal(LOAD_ERROR_ATTRIBUTE):Connect(readLoadError)
	end

	internals.DataReadyEvent.Event:Connect(function()
		if state ~= "Failed" then
			setState("Ready", nil)
		end
	end)

	if not readLoadError() and internals.IsDataReadyFlag() then
		setState("Ready", nil)
	end

	local slowSeconds = LoadState.ResolveSlowLoadSeconds((internals.Config :: any).Client)
	if slowSeconds ~= nil then
		task.delay(slowSeconds, function()
			if state == "Loading" then
				warn(`[PlayerState] Player data still hasn't loaded after {slowSeconds} seconds. Make sure the server calls PlayerState.Init(player) for every player.`)
				setState("Loading", "Slow")
			end
		end)
	end
end

return LoadState
