--[[
	DEBT//ESCAPE — Client entry point (StarterPlayerScripts)
	Listens for each minigame's start event and delegates to the appropriate module.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local events            = ReplicatedStorage:WaitForChild("Events")

-- ── Budget Factory ────────────────────────────────────────────────────────────
local BudgetFactory = require(ReplicatedStorage.Modules.BudgetFactory)
local factory       = BudgetFactory.new()

ReplicatedStorage:WaitForChild("StartBudgetFactory").OnClientEvent:Connect(function()
	factory:setup()
end)

-- ── Bill Blaster ──────────────────────────────────────────────────────────────
local BillBlaster = require(ReplicatedStorage.Modules.BillBlaster)
local blaster     = BillBlaster.new()

events:WaitForChild("StartBillBlaster").OnClientEvent:Connect(function()
	blaster:setup()
end)

-- ── Side Hustle ───────────────────────────────────────────────────────────────
local SideHustle = require(ReplicatedStorage.Modules.SideHustle)
local hustle     = SideHustle.new()

events:WaitForChild("StartSideHustle").OnClientEvent:Connect(function()
	hustle:setup()
end)

-- ── Finance Wall ──────────────────────────────────────────────────────────────
local FinanceWall = require(ReplicatedStorage.Modules.FinanceWall)
local financeWall = FinanceWall.new()

events:WaitForChild("StartFinanceWall").OnClientEvent:Connect(function()
	financeWall:setup()
end)
