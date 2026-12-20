--!strict

type MockEntry = {
	key: string,
	value: number,
}

local MOCK_PAGE_SIZE_LIMIT = 100

local LeaderboardMockStore = {}

local function CheckMockNumber(value: any, methodName: string): number
	if typeof(value) ~= "number" or value ~= value or value == math.huge or value == -math.huge then
		error(`ValueNotNumeric: mock OrderedDataStore {methodName} needs a finite number, got {tostring(value)}`)
	end

	return value
end

local function CreateMockOrderedStore(): any
	local values: {[string]: number} = {}
	local store: any = {}

	function store.SetAsync(_self: any, key: any, value: any): ()
		values[tostring(key)] = CheckMockNumber(value, "SetAsync")
	end

	function store.UpdateAsync(_self: any, key: any, transform: (current: number?) -> any): number?
		local keyString = tostring(key)
		local newValue = transform(values[keyString])
		if newValue == nil then
			return nil
		end

		local checked = CheckMockNumber(newValue, "UpdateAsync")
		values[keyString] = checked
		return checked
	end

	function store.IncrementAsync(_self: any, key: any, delta: any): number
		local keyString = tostring(key)
		local amount = CheckMockNumber(if delta == nil then 1 else delta, "IncrementAsync")
		local newValue = (values[keyString] or 0) + amount
		values[keyString] = newValue
		return newValue
	end

	function store.GetAsync(_self: any, key: any): number?
		return values[tostring(key)]
	end

	function store.RemoveAsync(_self: any, key: any): number?
		local keyString = tostring(key)
		local previous = values[keyString]
		values[keyString] = nil
		return previous
	end

	function store.GetSortedAsync(_self: any, ascending: boolean, pageSize: number, minValue: number?, maxValue: number?): any
		if typeof(pageSize) ~= "number" or pageSize ~= pageSize or pageSize < 1 or pageSize > MOCK_PAGE_SIZE_LIMIT then
			error(`mock OrderedDataStore GetSortedAsync pageSize must be 1 to {MOCK_PAGE_SIZE_LIMIT}, got {tostring(pageSize)}`)
		end

		local size = math.floor(pageSize)
		local sorted: {MockEntry} = {}
		for key, value in values do
			if (minValue == nil or value >= minValue) and (maxValue == nil or value <= maxValue) then
				table.insert(sorted, {key = key, value = value})
			end
		end

		table.sort(sorted, function(a: MockEntry, b: MockEntry): boolean
			if a.value ~= b.value then
				return if ascending then a.value < b.value else a.value > b.value
			end

			return a.key < b.key
		end)

		local offset = 0
		local pages: any = {
			IsFinished = #sorted <= size,
		}

		function pages.GetCurrentPage(_pagesSelf: any): {MockEntry}
			local page: {MockEntry} = {}
			for index = offset + 1, math.min(offset + size, #sorted) do
				local entry = sorted[index]
				table.insert(page, {key = entry.key, value = entry.value})
			end

			return page
		end

		function pages.AdvanceToNextPageAsync(pagesSelf: any): ()
			if pagesSelf.IsFinished then
				error("mock OrderedDataStore pages are already finished")
			end

			offset += size
			pagesSelf.IsFinished = offset + size >= #sorted
		end

		return pages
	end

	return store
end

local function CreateMockOrderedDataStores(): any
	local stores: {[string]: any} = {}
	local service: any = {}

	function service.GetOrderedDataStore(_self: any, name: any, scope: any): any
		if typeof(name) ~= "string" or name == "" then
			error("mock OrderedDataStore name must be a non-empty string")
		end

		local scopeName = if typeof(scope) == "string" and scope ~= "" then scope else "global"
		local id = name .. "\0" .. scopeName
		local store = stores[id]
		if store == nil then
			store = CreateMockOrderedStore()
			stores[id] = store
		end

		return store
	end

	function service.GetRequestBudgetForRequestType(_self: any, _requestType: any): number
		return math.huge
	end

	return service
end

LeaderboardMockStore.CheckMockNumber = CheckMockNumber
LeaderboardMockStore.CreateMockOrderedStore = CreateMockOrderedStore
LeaderboardMockStore.CreateMockOrderedDataStores = CreateMockOrderedDataStores

return LeaderboardMockStore
