--!strict

local Players = game:GetService("Players")

local FIRST_TEST_USER_ID = -1000000

local TestPlayers = {}

local nextUserId = FIRST_TEST_USER_ID
local testPlayers: {[any]: boolean} = setmetatable({}, { __mode = "k" }) :: any

function TestPlayers.NextUserId(): number
	local userId = nextUserId
	nextUserId -= 1
	return userId
end

function TestPlayers.IsTestPlayer(player: any): boolean
	return player ~= nil and testPlayers[player] == true
end

function TestPlayers.New(userId: number, name: string, onRemove: (proxy: any, message: string?) -> ()): any
	local attributes: {[string]: any} = {}
	local proxy: any = {
		UserId = userId,
		Name = name,
		DisplayName = name,
		ClassName = "Player",
		Parent = Players,
	}

	function proxy.IsA(_self: any, className: string): boolean
		return className == "Player" or className == "Instance"
	end

	function proxy.IsDescendantOf(self: any, ancestor: Instance): boolean
		return self.Parent ~= nil and (ancestor == Players or ancestor == game)
	end

	function proxy.FindFirstChild(_self: any, _name: string): Instance?
		return nil
	end

	function proxy.GetAttribute(_self: any, attribute: string): any
		return attributes[attribute]
	end

	function proxy.SetAttribute(_self: any, attribute: string, value: any): ()
		attributes[attribute] = value
	end

	function proxy.GetAttributes(_self: any): {[string]: any}
		return table.clone(attributes)
	end

	function proxy.Kick(self: any, message: string?): ()
		onRemove(self, message)
	end

	function proxy.Destroy(self: any): ()
		onRemove(self, nil)
	end

	setmetatable(proxy, {
		__tostring = function(): string
			return name
		end,
	})

	testPlayers[proxy] = true
	return proxy
end

return TestPlayers
