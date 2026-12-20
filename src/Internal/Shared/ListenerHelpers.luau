--!strict

local Players = game:GetService("Players")

local SERVER_ONLY_POLL_INTERVAL = 0.1

type Waiter = {
	done: boolean,
	waiting: boolean,
	result: any,
	thread: thread,
	connections: {any},
	timers: {thread},
}

local ListenerHelpers = {}

local function NewWaiter(): Waiter
	return {
		done = false,
		waiting = false,
		result = nil,
		thread = coroutine.running(),
		connections = {},
		timers = {},
	}
end

local function Finish(waiter: Waiter, value: any): ()
	if waiter.done then
		return
	end

	waiter.done = true
	waiter.result = value

	local connections = waiter.connections
	waiter.connections = {}
	for _, connection in connections do
		pcall(function()
			connection:Disconnect()
		end)
	end

	local current = coroutine.running()
	local timers = waiter.timers
	waiter.timers = {}
	for _, timer in timers do
		if timer ~= current then
			pcall(task.cancel, timer)
		end
	end

	if waiter.waiting then
		waiter.waiting = false
		task.spawn(waiter.thread)
	end
end

local function Await(waiter: Waiter): any
	while not waiter.done do
		waiter.waiting = true
		coroutine.yield()
	end

	waiter.waiting = false

	return waiter.result
end

local function Evaluate(waiter: Waiter, value: any, predicate: any): ()
	if waiter.done then
		return
	end

	if predicate == nil then
		if value ~= nil then
			Finish(waiter, value)
		end
		return
	end

	if type(predicate) == "function" then
		local ok, matched = pcall(predicate, value)
		if not ok then
			warn(`[PlayerState] WaitFor predicate errored, returning nil: {matched}`)
			Finish(waiter, nil)
		elseif matched then
			Finish(waiter, value)
		end
		return
	end

	if value == predicate then
		Finish(waiter, value)
	end
end

local function IsValidTimeout(timeout: any): boolean
	return timeout == nil or (type(timeout) == "number" and timeout == timeout and timeout >= 0)
end

local function ConnectOnce(connect: (handler: (...any) -> ()) -> any, callback: any): any
	local fired = false
	local connection: any = nil

	connection = connect(function(...: any)
		if fired then
			return
		end

		fired = true
		if connection ~= nil then
			connection:Disconnect()
		end

		callback(...)
	end)

	if fired and connection ~= nil then
		connection:Disconnect()
	end

	return connection
end

function ListenerHelpers.InstallServer(PlayerState: any, internals: any): ()
	PlayerState.OnChangedOnce = function(player: Player, path: string, callback: (newValue: any, oldValue: any, info: any) -> ()): any
		if type(callback) ~= "function" then
			warn("[PlayerState] OnChangedOnce callback must be a function")
			return nil
		end

		return ConnectOnce(function(handler: (...any) -> ())
			return PlayerState.OnChanged(player, path, handler)
		end, callback)
	end

	PlayerState.WaitFor = function(player: Player, path: string, predicate: any?, timeout: number?): any
		if typeof(player) ~= "Instance" or not player:IsA("Player") then
			warn("[PlayerState] WaitFor needs a Player")
			return nil
		end

		if type(path) ~= "string" then
			warn("[PlayerState] WaitFor path must be a string")
			return nil
		end

		if not IsValidTimeout(timeout) then
			warn("[PlayerState] WaitFor timeout must be nil or a number >= 0")
			return nil
		end

		if player.Parent ~= Players then
			return nil
		end

		local waiter = NewWaiter()
		local subscribed = false

		local function Check(): ()
			if waiter.done then
				return
			end

			if player.Parent ~= Players then
				Finish(waiter, nil)
				return
			end

			if not PlayerState.IsPlayerDataReady(player) then
				return
			end

			Evaluate(waiter, PlayerState.GetPath(player, path), predicate)
		end

		local function Subscribe(): ()
			if subscribed or waiter.done or not PlayerState.IsPlayerDataReady(player) then
				return
			end

			subscribed = true
			local connection = PlayerState.OnChanged(player, path, function()
				Check()
			end)
			if connection ~= nil then
				table.insert(waiter.connections, connection)
			end
		end

		Check()
		if waiter.done then
			return waiter.result
		end

		if timeout ~= nil and timeout <= 0 then
			return nil
		end

		table.insert(waiter.connections, Players.PlayerRemoving:Connect(function(leaving: Player)
			if leaving == player then
				Finish(waiter, nil)
			end
		end))

		Subscribe()
		if not subscribed then
			table.insert(waiter.connections, PlayerState.ProfileLoaded:Connect(function(loaded: Player)
				if loaded == player then
					Subscribe()
					Check()
				end
			end))
		end

		local isServerOnlyPath = internals.IsServerOnlyPath
		if isServerOnlyPath ~= nil and isServerOnlyPath(path) then
			table.insert(waiter.timers, task.spawn(function()
				while not waiter.done do
					task.wait(SERVER_ONLY_POLL_INTERVAL)
					Check()
				end
			end))
		end

		if timeout ~= nil then
			table.insert(waiter.timers, task.delay(timeout, Finish, waiter, nil))
		end

		return Await(waiter)
	end
end

function ListenerHelpers.InstallClient(PlayerState: any, internals: any): ()
	PlayerState.OnChangedOnce = function(path: string, callback: (newValue: any, oldValue: any, info: any) -> ()): any
		if type(callback) ~= "function" then
			warn("[PlayerState] OnChangedOnce callback must be a function")
			return nil
		end

		return ConnectOnce(function(handler: (...any) -> ())
			return PlayerState.OnChanged(path, handler)
		end, callback)
	end

	PlayerState.WaitFor = function(path: string, predicate: any?, timeout: number?): any
		if type(path) ~= "string" then
			warn("[PlayerState] WaitFor path must be a string")
			return nil
		end

		if not IsValidTimeout(timeout) then
			warn("[PlayerState] WaitFor timeout must be nil or a number >= 0")
			return nil
		end

		local waiter = NewWaiter()

		local function Check(): ()
			if waiter.done or not PlayerState.IsReady() then
				return
			end

			Evaluate(waiter, PlayerState.GetPath(path), predicate)
		end

		Check()
		if waiter.done then
			return waiter.result
		end

		if timeout ~= nil and timeout <= 0 then
			return nil
		end

		local connection = PlayerState.OnChanged(path, function()
			Check()
		end)
		if connection ~= nil then
			table.insert(waiter.connections, connection)
		end

		if not PlayerState.IsReady() then
			task.spawn(function()
				internals.WaitForData()
				Check()
			end)
		end

		if timeout ~= nil then
			table.insert(waiter.timers, task.delay(timeout, Finish, waiter, nil))
		end

		return Await(waiter)
	end
end

return ListenerHelpers
