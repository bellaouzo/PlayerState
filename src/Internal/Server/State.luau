--!strict

export type Flags = {
	isShuttingDown: boolean,
	activeTestPlayers: number,
}

local State = {
	replicas = {} :: {[any]: any},
	profiles = {} :: {[any]: any},
	loadedProfileUserIds = {} :: {[any]: number},
	mutationBlockedByPlayer = {} :: {[any]: boolean},
	initInFlight = {} :: {[any]: boolean},
	releasingPlayers = {} :: {[any]: boolean},
	pendingReadyConnections = {} :: {[any]: any},
	saveDataThrottles = {} :: {[any]: {lastSaveAt: number, deferred: thread?}},
	releasedPlayers = {} :: {[any]: boolean},
	endedProfiles = setmetatable({}, { __mode = "k" }) :: any,
	playerRegistries = {} :: {[any]: any},
	dataWaiters = {} :: {[any]: {[any]: boolean}},
	loadedProfiles = setmetatable({}, { __mode = "k" }) :: any,
	testPlayerSeeds = {} :: {[any]: any},
	Flags = {
		isShuttingDown = false,
		activeTestPlayers = 0,
	} :: Flags,
}

return State
