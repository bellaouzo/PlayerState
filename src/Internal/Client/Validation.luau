--!strict

local Validation = {}

function Validation.ValidateReplica(replica: any?): boolean
	return replica ~= nil and replica:IsActive()
end

function Validation.WaitForData(
	dataReady: () -> boolean,
	validateReplica: (replica: any?) -> boolean,
	getReplica: () -> any?,
	readyEvent: BindableEvent?,
	isFailed: (() -> boolean)?
): boolean
	if dataReady() and validateReplica(getReplica()) then
		return true
	end

	if isFailed ~= nil and isFailed() then
		return false
	end

	if readyEvent ~= nil then
		readyEvent.Event:Wait()
		if dataReady() and validateReplica(getReplica()) then
			return true
		end
	end

	while not (dataReady() and validateReplica(getReplica())) do
		if isFailed ~= nil and isFailed() then
			return false
		end
		task.wait(0.05)
	end

	return true
end

return Validation
