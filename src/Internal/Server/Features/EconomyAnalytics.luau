--!strict

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local Validation = require(script.Parent.Parent.Validation)

export type EconomyContext = {
	TransactionType: (string | EnumItem)?,
	ItemSku: (string | number)?,
	CustomFields: {[any]: any}?,
	Skip: boolean?,
}

export type EconomyAnalyticsSettings = {
	Currencies: {[any]: string}?,
	DefaultTransactionType: (string | EnumItem)?,
	MaxEventsPerPlayerPerMinute: number?,
	Debug: boolean?,
}

export type TrackerOptions = {
	Settings: EconomyAnalyticsSettings?,
	AnalyticsService: any?,
	IsStudio: boolean?,
	IsMutationBlocked: ((player: Player) -> boolean)?,
	IsServerOnlyPath: ((path: string) -> boolean)?,
}

export type Tracker = {
	Enabled: boolean,
	Track: (player: Player) -> boolean,
	Untrack: (player: Player) -> (),
	IsTracking: (player: Player) -> boolean,
	FlushPending: (player: Player) -> (),
	WithEconomyContext: (player: Player, context: EconomyContext, fn: (...any) -> ...any) -> ...any,
	Destroy: () -> (),
}

type Currency = {
	path: string,
	name: string,
}

type ResolvedContext = {
	skip: boolean,
	transactionType: string,
	itemSku: string?,
	customFields: {[string]: string}?,
}

type EconomyEvent = {
	flow: Enum.AnalyticsEconomyFlowType,
	currency: string,
	amount: number,
	endingBalance: number,
	transactionType: string,
	itemSku: string?,
	customFields: {[string]: string}?,
}

type TrackedPlayer = {
	connections: {any},
	balances: {[string]: number},
	contexts: {ResolvedContext},
	tokens: number,
	refilledAt: number,
	pending: {[string]: EconomyEvent},
	pendingOrder: {string},
	drainThread: thread?,
}

local DEFAULT_TRANSACTION_TYPE = Enum.AnalyticsEconomyTransactionType.Gameplay.Name
local DEFAULT_MAX_EVENTS_PER_PLAYER_PER_MINUTE = 20
local MAX_CURRENCIES = 10
local CUSTOM_FIELD_KEYS: {[string]: boolean} = {
	CustomField01 = true,
	CustomField02 = true,
	CustomField03 = true,
}

local EconomyAnalytics = {}

local IsFiniteNumber = Validation.IsFiniteNumber

local function ResolveTransactionType(value: any, fallback: string): string
	if typeof(value) == "EnumItem" then
		return (value :: any).Name
	end

	if type(value) == "string" and value ~= "" then
		return value
	end

	return fallback
end

local function ResolveItemSku(value: any): string?
	if type(value) == "string" and value ~= "" then
		return value
	end

	if IsFiniteNumber(value) then
		return tostring(value)
	end

	return nil
end

local function ResolveCustomFields(value: any): {[string]: string}?
	if type(value) ~= "table" then
		return nil
	end

	local fields: {[string]: string} = {}
	local count = 0

	for key, fieldValue in value do
		local name = if typeof(key) == "EnumItem" then (key :: any).Name else key
		if type(name) ~= "string" or CUSTOM_FIELD_KEYS[name] ~= true then
			continue
		end

		local text: string? = nil
		if type(fieldValue) == "string" then
			text = fieldValue
		elseif type(fieldValue) == "boolean" or IsFiniteNumber(fieldValue) then
			text = tostring(fieldValue)
		end

		if text ~= nil and text ~= "" then
			fields[name] = text
			count += 1
		end
	end

	return if count > 0 then fields else nil
end

local function ResolveContext(context: any, defaultTransactionType: string): ResolvedContext
	if type(context) ~= "table" then
		if context ~= nil then
			warn("[PlayerState] WithEconomyContext context must be a table; using the default transaction type")
		end

		return {
			skip = false,
			transactionType = defaultTransactionType,
			itemSku = nil,
			customFields = nil,
		}
	end

	return {
		skip = context.Skip == true,
		transactionType = ResolveTransactionType(context.TransactionType, defaultTransactionType),
		itemSku = ResolveItemSku(context.ItemSku),
		customFields = ResolveCustomFields(context.CustomFields),
	}
end

local function ResolveCurrencies(settings: any, isServerOnlyPath: ((path: string) -> boolean)?): {Currency}
	local currencies: {Currency} = {}
	local configured = if type(settings) == "table" then settings.Currencies else nil
	if type(configured) ~= "table" then
		return currencies
	end

	local seenPaths: {[string]: boolean} = {}
	local names: {[string]: boolean} = {}
	local nameCount = 0

	for key, value in configured do
		local path: string? = nil
		local name: string? = nil

		if type(key) == "string" and type(value) == "string" then
			path = key
			name = value
		elseif type(key) == "number" and type(value) == "string" then
			path = value
			name = value
		end

		if path == nil or name == nil or path == "" or name == "" then
			warn(`[PlayerState] EconomyAnalytics.Currencies entry {tostring(key)} is ignored; use ["Data.Path"] = "CurrencyName"`)
			continue
		end

		if seenPaths[path] then
			continue
		end

		if isServerOnlyPath ~= nil and isServerOnlyPath(path) then
			warn(`[PlayerState] EconomyAnalytics currency path "{path}" is in a ServerOnlyRoots root, which does not fire OnChanged, so it can't be tracked`)
			continue
		end

		seenPaths[path] = true
		table.insert(currencies, { path = path, name = name })

		if not names[name] then
			names[name] = true
			nameCount += 1
		end
	end

	if nameCount > MAX_CURRENCIES then
		warn(`[PlayerState] EconomyAnalytics has {nameCount} currency names; Roblox only charts {MAX_CURRENCIES} per experience. Use CustomFields to split one currency instead`)
	end

	table.sort(currencies, function(a: Currency, b: Currency): boolean
		return a.path < b.path
	end)

	return currencies
end

local function ResolveMaxEventsPerMinute(settings: any): number
	local value = if type(settings) == "table" then settings.MaxEventsPerPlayerPerMinute else nil
	if type(value) ~= "number" or value ~= value or value <= 0 then
		return DEFAULT_MAX_EVENTS_PER_PLAYER_PER_MINUTE
	end

	if value == math.huge then
		return math.huge
	end

	return math.max(1, math.floor(value))
end

function EconomyAnalytics.CreateTracker(playerState: any, options: TrackerOptions?): Tracker
	local resolvedOptions: TrackerOptions = options or {}
	local settings: any = resolvedOptions.Settings
	local currencies = ResolveCurrencies(settings, resolvedOptions.IsServerOnlyPath)
	local enabled = #currencies > 0
	local isMutationBlocked = resolvedOptions.IsMutationBlocked or function(_player: Player): boolean
		return false
	end

	local analytics: any = resolvedOptions.AnalyticsService
	local injected = analytics ~= nil
	if analytics == nil and enabled then
		analytics = game:GetService("AnalyticsService")
	end

	local isStudio = if resolvedOptions.IsStudio ~= nil then resolvedOptions.IsStudio else RunService:IsStudio()
	local sendEvents = injected or not isStudio
	local debugPrint = type(settings) == "table" and settings.Debug == true
	local defaultTransactionType = ResolveTransactionType(if type(settings) == "table" then settings.DefaultTransactionType else nil, DEFAULT_TRANSACTION_TYPE)
	local maxPerMinute = ResolveMaxEventsPerMinute(settings)
	local unlimited = maxPerMinute == math.huge
	local refillPerSecond = if unlimited then 0 else maxPerMinute / 60

	local tracked: {[Player]: TrackedPlayer} = {}
	local warnedLogFailure = false

	local function Emit(player: Player, event: EconomyEvent): ()
		if debugPrint then
			local sku = if event.itemSku then ` sku={event.itemSku}` else ""
			print(`[PlayerState] Economy {event.flow.Name} {player.Name} {event.currency} {event.amount} -> {event.endingBalance} ({event.transactionType}{sku})`)
		end

		if not sendEvents then
			return
		end

		local ok, err = pcall(
			analytics.LogEconomyEvent,
			analytics,
			player,
			event.flow,
			event.currency,
			event.amount,
			event.endingBalance,
			event.transactionType,
			event.itemSku,
			event.customFields
		)

		if not ok and not warnedLogFailure then
			warnedLogFailure = true
			warn(`[PlayerState] AnalyticsService:LogEconomyEvent failed: {err}`)
		end
	end

	local function Refill(state: TrackedPlayer): ()
		local now = os.clock()
		state.tokens = math.min(maxPerMinute, state.tokens + (now - state.refilledAt) * refillPerSecond)
		state.refilledAt = now
	end

	local function EmitAllPending(player: Player, state: TrackedPlayer): ()
		local order = state.pendingOrder
		local pending = state.pending
		state.pendingOrder = {}
		state.pending = {}

		for _, key in order do
			local event = pending[key]
			if event ~= nil then
				Emit(player, event)
			end
		end
	end

	local function Drain(player: Player, state: TrackedPlayer): ()
		while tracked[player] == state and #state.pendingOrder > 0 do
			Refill(state)
			if state.tokens < 1 then
				task.wait((1 - state.tokens) / refillPerSecond)
				continue
			end

			local key = table.remove(state.pendingOrder, 1) :: string
			local event = state.pending[key]
			state.pending[key] = nil
			if event ~= nil then
				state.tokens -= 1
				Emit(player, event)
			end
		end

		if state.drainThread == coroutine.running() then
			state.drainThread = nil
		end
	end

	local function Record(player: Player, state: TrackedPlayer, event: EconomyEvent): ()
		if unlimited then
			Emit(player, event)
			return
		end

		Refill(state)
		if #state.pendingOrder == 0 and state.tokens >= 1 then
			state.tokens -= 1
			Emit(player, event)
			return
		end

		local key = `{event.flow.Name}\0{event.currency}\0{event.transactionType}\0{event.itemSku or ""}`
		local existing = state.pending[key]
		if existing ~= nil then
			existing.amount += event.amount
			existing.endingBalance = event.endingBalance
			existing.customFields = event.customFields
		else
			state.pending[key] = event
			table.insert(state.pendingOrder, key)
		end

		if state.drainThread == nil then
			local thread = coroutine.create(Drain)
			state.drainThread = thread
			task.spawn(thread, player, state)
		end
	end

	local function OnBalanceChanged(player: Player, state: TrackedPlayer, currency: Currency, newValue: any): ()
		local path = currency.path

		if type(newValue) ~= "number" then
			state.balances[path] = nil
			return
		end

		if not IsFiniteNumber(newValue) then
			return
		end

		local previous = state.balances[path]
		state.balances[path] = newValue

		if previous == nil or previous == newValue then
			return
		end

		if isMutationBlocked(player) then
			return
		end

		local contexts = state.contexts
		local context = contexts[#contexts]
		if context ~= nil and context.skip then
			return
		end

		local delta = newValue - previous
		if not IsFiniteNumber(delta) or delta == 0 then
			return
		end

		Record(player, state, {
			flow = if delta > 0 then Enum.AnalyticsEconomyFlowType.Source else Enum.AnalyticsEconomyFlowType.Sink,
			currency = currency.name,
			amount = math.abs(delta),
			endingBalance = math.max(newValue, 0),
			transactionType = if context ~= nil then context.transactionType else defaultTransactionType,
			itemSku = if context ~= nil then context.itemSku else nil,
			customFields = if context ~= nil then context.customFields else nil,
		})
	end

	local function Untrack(player: Player): ()
		local state = tracked[player]
		if state == nil then
			return
		end

		tracked[player] = nil

		for _, connection in state.connections do
			pcall(connection.Disconnect, connection)
		end
		table.clear(state.connections)

		local drainThread = state.drainThread
		state.drainThread = nil
		if drainThread ~= nil and drainThread ~= coroutine.running() then
			pcall(task.cancel, drainThread)
		end

		EmitAllPending(player, state)
		table.clear(state.contexts)
	end

	local function Track(player: Player): boolean
		if not enabled then
			return false
		end

		if typeof(player) ~= "Instance" or not player:IsA("Player") then
			return false
		end

		if isMutationBlocked(player) or not playerState.IsPlayerDataReady(player) then
			return false
		end

		Untrack(player)

		local state: TrackedPlayer = {
			connections = {},
			balances = {},
			contexts = {},
			tokens = if unlimited then 0 else maxPerMinute,
			refilledAt = os.clock(),
			pending = {},
			pendingOrder = {},
			drainThread = nil,
		}
		tracked[player] = state

		for _, currency in currencies do
			local current = playerState.GetPath(player, currency.path)
			if IsFiniteNumber(current) then
				state.balances[currency.path] = current
			end

			local connection = playerState.OnChanged(player, currency.path, function(newValue: any)
				if tracked[player] ~= state then
					return
				end

				OnBalanceChanged(player, state, currency, newValue)
			end)

			if tracked[player] ~= state then
				if connection then
					connection:Disconnect()
				end
				return false
			end

			if connection then
				table.insert(state.connections, connection)
			end
		end

		return true
	end

	local function IsTracking(player: Player): boolean
		return tracked[player] ~= nil
	end

	local function FlushPending(player: Player): ()
		local state = tracked[player]
		if state == nil then
			return
		end

		local drainThread = state.drainThread
		state.drainThread = nil
		if drainThread ~= nil and drainThread ~= coroutine.running() then
			pcall(task.cancel, drainThread)
		end

		EmitAllPending(player, state)
	end

	local function WithEconomyContext(player: Player, context: EconomyContext, fn: (...any) -> ...any): ...any
		if type(fn) ~= "function" then
			error("[PlayerState] WithEconomyContext expects a function as its third argument", 2)
		end

		local state = if enabled then tracked[player] else nil
		if state == nil then
			return fn()
		end

		local resolved = ResolveContext(context, defaultTransactionType)
		table.insert(state.contexts, resolved)

		local results = table.pack(pcall(fn))

		if tracked[player] == state and playerState.IsPlayerDataReady(player) and not isMutationBlocked(player) then
			pcall(playerState.FlushBatch, player)
		end

		local index = table.find(state.contexts, resolved)
		if index ~= nil then
			table.remove(state.contexts, index)
		end

		if not results[1] then
			error(results[2], 0)
		end

		return table.unpack(results, 2, results.n)
	end

	local function Destroy(): ()
		local players: {Player} = {}
		for player in tracked do
			table.insert(players, player)
		end

		for _, player in players do
			Untrack(player)
		end
	end

	return {
		Enabled = enabled,
		Track = Track,
		Untrack = Untrack,
		IsTracking = IsTracking,
		FlushPending = FlushPending,
		WithEconomyContext = WithEconomyContext,
		Destroy = Destroy,
	}
end

function EconomyAnalytics.Install(playerState: any, internals: any): Tracker
	local config = internals.Config
	local settings = if type(config) == "table" then config.EconomyAnalytics else nil

	local tracker = EconomyAnalytics.CreateTracker(playerState, {
		Settings = settings,
		IsMutationBlocked = if internals.IsMutationBlocked or internals.IsTestPlayer
			then function(player: Player): boolean
				return (internals.IsMutationBlocked ~= nil and internals.IsMutationBlocked(player))
					or (internals.IsTestPlayer ~= nil and internals.IsTestPlayer(player))
			end
			else nil,
		IsServerOnlyPath = internals.IsServerOnlyPath,
	})

	playerState.WithEconomyContext = tracker.WithEconomyContext

	if not tracker.Enabled then
		return tracker
	end

	playerState.ProfileLoaded:Connect(function(player: Player)
		tracker.Track(player)
	end)

	playerState.ProfileUnloaded:Connect(function(player: Player)
		tracker.Untrack(player)
	end)

	Players.PlayerRemoving:Connect(function(player: Player)
		tracker.Untrack(player)
	end)

	for _, player in Players:GetPlayers() do
		if playerState.IsPlayerDataReady(player) and not tracker.IsTracking(player) then
			task.spawn(tracker.Track, player)
		end
	end

	return tracker
end

return EconomyAnalytics
