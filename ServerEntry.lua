--[[
	DEBT//ESCAPE — Server entry point
	Instantiates and starts all server-side systems.

	MoneyManager         tracks each player's global debt balance (-$10,000 start).
	BudgetFactoryServer  handles the Budget Factory conveyor-belt minigame.
	BillBlasterServer    handles the Bill Blaster bubble-popping minigame.
	SideHustleServer     handles the Side Hustle lemonade stand minigame.
	FinanceWallServer    handles the Finance Wall vocabulary minigame.
	BossFightServer      handles the final Bill boss fight.
]]

local ReplicatedStorage   = game:GetService("ReplicatedStorage")

local MoneyManager        = require(script.Parent.MoneyManager)
local BudgetFactoryServer = require(script.Parent.BudgetFactoryServer)
local BillBlasterServer   = require(script.Parent.BillBlasterServer)
local SideHustleServer    = require(script.Parent.SideHustleServer)
local FinanceWallServer   = require(script.Parent.FinanceWallServer)
local BossFightServer     = require(script.Parent.BossFightServer)

-- Initialise the money system first so it's ready before minigames start
local moneyManager = MoneyManager.new()
moneyManager:setup()

-- Expose globally so minigame servers can call moneyManager:addMoney(player, amount)
_G.MoneyManager = moneyManager

BudgetFactoryServer.new():setup()
BillBlasterServer.new():setup()
SideHustleServer.new():setup()
FinanceWallServer.new():setup()

-- ── Boss Fight — triggered by the "Start Game" button ─────────────────────────
local startGameEvent = ReplicatedStorage:WaitForChild("RemoteEvent")

startGameEvent.OnServerEvent:Connect(function(player)
	print("BOSS EVENT STARTED")
	BossFightServer.startFight(player)
end)
