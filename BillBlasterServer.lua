--[[
	BillBlasterServer
	ModuleScript in ServerScriptService

	OOP server class for the Bill Blaster minigame (DEBT//ESCAPE).
	Teaches the Debt Avalanche method through a bubble-popping clicking game.

	Responsibilities:
	  - Create RemoteEvents (StartBillBlaster, BillBlasterEnded) in ReplicatedStorage/Events
	  - Attach ProximityPrompt to BillBlasterModel/TriggerPart at runtime
	  - Route StartBillBlaster to the triggering client only
	  - Session guard (blocks re-entry mid-game)
	  - Re-enable ProximityPrompt when client signals game over
]]

local Players           = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local BillBlasterServer = {}
BillBlasterServer.__index = BillBlasterServer

function BillBlasterServer.new()
	local self = setmetatable({}, BillBlasterServer)
	self._activeSessions = {}  -- [Player] = true during an active session
	self._startEvent     = nil
	self._endEvent       = nil
	self._prompt         = nil
	return self
end

--- Call once at server startup.
function BillBlasterServer:setup()
	self:_setupRemoteEvents()
	self:_setupProximityPrompt()
	self:_setupPlayerCleanup()
end

-- ── Private ────────────────────────────────────────────────────────────────────

function BillBlasterServer:_getOrCreate(parent, className, name)
	local found = parent:FindFirstChild(name)
	if found and found.ClassName == className then return found end
	if found then found:Destroy() end
	local inst  = Instance.new(className)
	inst.Name   = name
	inst.Parent = parent
	return inst
end

function BillBlasterServer:_setupRemoteEvents()
	-- Dedicated Events folder to avoid naming conflicts with other minigames
	local eventsFolder = self:_getOrCreate(ReplicatedStorage, "Folder", "Events")
	self._startEvent   = self:_getOrCreate(eventsFolder, "RemoteEvent", "StartBillBlaster")
	self._endEvent     = self:_getOrCreate(eventsFolder, "RemoteEvent", "BillBlasterEnded")

	self._endEvent.OnServerEvent:Connect(function(player, score)
		self._activeSessions[player] = nil
		-- Award score to the player's global debt counter
		if _G.MoneyManager and typeof(score) == "number" and score > 0 then
			_G.MoneyManager:addMoney(player, score)
		end
		-- Re-enable the ProximityPrompt so the player can play again
		if self._prompt then
			self._prompt.Enabled = true
		end
	end)
end

function BillBlasterServer:_setupProximityPrompt()
	local model       = workspace:WaitForChild("BillBlasterModel")
	local triggerPart = model:WaitForChild("TriggerPart")

	-- Remove any leftover prompt from a previous run
	local stale = triggerPart:FindFirstChildOfClass("ProximityPrompt")
	if stale then stale:Destroy() end

	local prompt                 = Instance.new("ProximityPrompt")
	prompt.ActionText            = "Play"
	prompt.ObjectText            = "Bill Blaster"
	prompt.HoldDuration          = 0.5
	prompt.MaxActivationDistance = 12
	prompt.Parent                = triggerPart

	self._prompt = prompt

	prompt.Triggered:Connect(function(player)
		if self._activeSessions[player] then return end  -- block re-entry mid-game
		self._activeSessions[player] = true
		prompt.Enabled = false  -- prevent others from triggering during session
		self._startEvent:FireClient(player)
	end)
end

function BillBlasterServer:_setupPlayerCleanup()
	Players.PlayerRemoving:Connect(function(player)
		self._activeSessions[player] = nil
	end)
end

return BillBlasterServer
