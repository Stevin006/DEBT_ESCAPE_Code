--[[
	BudgetFactoryServer
	ModuleScript in ServerScriptService

	OOP server class for the Budget Factory minigame.
	Responsibilities:
	  - Create and own all ReplicatedStorage assets (RemoteEvents, item templates)
	  - Attach the ProximityPrompt to Converyor1 (center belt / entry point)
	  - Route StartBudgetFactory to the triggering client only
	  - Track active sessions to prevent double-triggers
	  - Release sessions when client signals game-over or player disconnects
]]

local Players           = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local BudgetFactoryServer = {}
BudgetFactoryServer.__index = BudgetFactoryServer

function BudgetFactoryServer.new()
	local self = setmetatable({}, BudgetFactoryServer)
	self._activeSessions = {}  -- [Player] = true while a session is running
	self._startEvent     = nil
	self._endEvent       = nil
	return self
end

--- Call once to initialise everything.
function BudgetFactoryServer:setup()
	self:_setupRemoteEvents()
	self:_setupItemTemplates()
	self:_setupProximityPrompt()
	self:_setupPlayerCleanup()
end

-- ── Private ───────────────────────────────────────────────────────────────────

function BudgetFactoryServer:_getOrCreate(parent, className, name)
	local found = parent:FindFirstChild(name)
	if found and found.ClassName == className then return found end
	if found then found:Destroy() end
	local inst  = Instance.new(className)
	inst.Name   = name
	inst.Parent = parent
	return inst
end

function BudgetFactoryServer:_setupRemoteEvents()
	self._startEvent = self:_getOrCreate(ReplicatedStorage, "RemoteEvent", "StartBudgetFactory")
	self._endEvent   = self:_getOrCreate(ReplicatedStorage, "RemoteEvent", "BudgetFactoryEnded")

	self._endEvent.OnServerEvent:Connect(function(player, score)
		self._activeSessions[player] = nil
		-- Award score to the player's global debt counter
		if _G.MoneyManager and typeof(score) == "number" and score > 0 then
			_G.MoneyManager:addMoney(player, score)
		end
	end)
end

function BudgetFactoryServer:_setupItemTemplates()
	local folder = self:_getOrCreate(ReplicatedStorage, "Folder", "Items")

	local templates = {
		{ name = "NeedsItem",   color = "Bright blue",  category = "Needs"   },
		{ name = "WantsItem",   color = "Bright red",   category = "Wants"   },
		{ name = "SavingsItem", color = "Bright green", category = "Savings" },
	}

	for _, t in ipairs(templates) do
		local existing = folder:FindFirstChild(t.name)
		if existing then existing:Destroy() end

		local part        = Instance.new("Part")
		part.Name         = t.name
		part.BrickColor   = BrickColor.new(t.color)
		part.Material     = Enum.Material.SmoothPlastic
		part.Size         = Vector3.new(2, 1, 2)
		part.Anchored     = true
		part.CanCollide   = false
		part.CastShadow   = false

		local cat         = Instance.new("StringValue")
		cat.Name          = "Category"
		cat.Value         = t.category
		cat.Parent        = part

		part.Parent = folder
	end
end

function BudgetFactoryServer:_setupProximityPrompt()
	local factoryGame = workspace:WaitForChild("FactoryGame")
	local promptPart  = factoryGame:WaitForChild("Converyor1")

	local stale = promptPart:FindFirstChildOfClass("ProximityPrompt")
	if stale then stale:Destroy() end

	local prompt                 = Instance.new("ProximityPrompt")
	prompt.ActionText            = "Play Budget Factory"
	prompt.ObjectText            = "Budget Factory"
	prompt.HoldDuration          = 0.5
	prompt.MaxActivationDistance = 12
	prompt.Parent                = promptPart

	prompt.Triggered:Connect(function(player)
		if self._activeSessions[player] then return end
		self._activeSessions[player] = true
		self._startEvent:FireClient(player)
	end)
end

function BudgetFactoryServer:_setupPlayerCleanup()
	Players.PlayerRemoving:Connect(function(player)
		self._activeSessions[player] = nil
	end)
end

return BudgetFactoryServer
