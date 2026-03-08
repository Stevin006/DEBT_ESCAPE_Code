--[[
	BossFightServer  [ModuleScript — ServerScriptService]
	Handles: HP management, damage validation, phase tracking,
	         tool giving, try-again / quit, session guard.

	Public API (call from the main server Script):
	    require(script).startFight(player)
]]

local Players           = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

-- ── References ────────────────────────────────────────────────────────────────
local finalB      = workspace:WaitForChild("FinalB")
local bill        = finalB:WaitForChild("Bill")
local playerSpawn = finalB:WaitForChild("PlayerSpawn")

-- ── Constants ─────────────────────────────────────────────────────────────────
local BILL_MAX_HP = 300
local HIT_DAMAGE  = 10

-- ── Remote Events (stored alongside other game events) ────────────────────────
local events = ReplicatedStorage:WaitForChild("Events")

local function getOrMakeEvent(name)
	local e = events:FindFirstChild(name)
	if e then return e end
	e = Instance.new("RemoteEvent")
	e.Name   = name
	e.Parent = events
	return e
end

local StartBossFight = getOrMakeEvent("StartBossFight")
local BossHit        = getOrMakeEvent("BossHit")
local BossHPUpdate   = getOrMakeEvent("BossHPUpdate")
local PhaseChange    = getOrMakeEvent("PhaseChange")
local BossDefeated   = getOrMakeEvent("BossDefeated")
local TryAgain       = getOrMakeEvent("TryAgain")
local QuitFight      = getOrMakeEvent("QuitFight")

-- ── Bill HP (NumberValue lives inside the Bill model) ─────────────────────────
local billHP = bill:FindFirstChild("HP")
if not billHP then
	billHP        = Instance.new("NumberValue")
	billHP.Name   = "HP"
	billHP.Value  = BILL_MAX_HP
	billHP.Parent = bill
end

-- ── Session State ─────────────────────────────────────────────────────────────
local activeSessions = {}   -- [Player] = true
local fightActive    = false
local currentPhase   = 1

local function hpToPhase(hp)
	if hp > 200 then return 1
	elseif hp > 100 then return 2
	else return 3 end
end

-- ── Helpers ───────────────────────────────────────────────────────────────────
local function giveMoneyGun(player)
	local bp = player:FindFirstChild("Backpack")
	if not bp then return end
	local old = bp:FindFirstChild("MoneyGun")
		or (player.Character and player.Character:FindFirstChild("MoneyGun"))
	if old then old:Destroy() end

	local tool          = Instance.new("Tool")
	tool.Name           = "MoneyGun"
	tool.RequiresHandle = true
	tool.ToolTip        = "Click to shoot Bill!"

	-- The brick the player visibly holds
	local handle          = Instance.new("Part")
	handle.Name           = "Handle"
	handle.Size           = Vector3.new(0.35, 0.35, 1.1)
	handle.Material       = Enum.Material.Neon
	handle.Color          = Color3.fromRGB(0, 210, 80)
	handle.CastShadow     = false
	handle.CanCollide     = false
	handle.Parent         = tool

	tool.Parent = bp
end

local function removeMoneyGun(player)
	local bp  = player:FindFirstChild("Backpack")
	local chr = player.Character
	if bp  then local t = bp:FindFirstChild("MoneyGun");  if t then t:Destroy() end end
	if chr then local t = chr:FindFirstChild("MoneyGun"); if t then t:Destroy() end end
end

local function teleportToArena(player)
	local chr = player.Character
	if not chr then return end
	local hrp = chr:FindFirstChild("HumanoidRootPart")
	local hum = chr:FindFirstChild("Humanoid")
	if not hrp then return end
	hrp.CFrame = playerSpawn.CFrame * CFrame.new(0, 5, 0)
	-- Restore full Roblox health and give brief invincibility so the
	-- arena environment cannot kill the player during the transition
	if hum then hum.Health = hum.MaxHealth end
	local ff = Instance.new("ForceField")
	ff.Visible = false
	ff.Parent  = chr
	game:GetService("Debris"):AddItem(ff, 4)
end

-- ── Reset & Start ─────────────────────────────────────────────────────────────
local function resetFight()
	billHP.Value = BILL_MAX_HP
	currentPhase = 1
	fightActive  = true
	BossHPUpdate:FireAllClients(billHP.Value, BILL_MAX_HP, currentPhase)
end

local function startFight(player)
	if activeSessions[player] then return end
	activeSessions[player] = true
	resetFight()
	giveMoneyGun(player)
	teleportToArena(player)
	task.delay(0.5, function()
		StartBossFight:FireClient(player)
	end)
end

-- ── Boss Hit Validation ───────────────────────────────────────────────────────
BossHit.OnServerEvent:Connect(function(player)
	if not activeSessions[player] then return end
	if not fightActive              then return end
	if billHP.Value <= 0            then return end

	billHP.Value = math.max(0, billHP.Value - HIT_DAMAGE)
	local newPhase = hpToPhase(billHP.Value)

	BossHPUpdate:FireAllClients(billHP.Value, BILL_MAX_HP, currentPhase)

	if newPhase ~= currentPhase then
		currentPhase = newPhase
		PhaseChange:FireAllClients(currentPhase)
	end

	if billHP.Value <= 0 then
		fightActive = false
		BossDefeated:FireAllClients()
	end
end)

-- ── Try Again ─────────────────────────────────────────────────────────────────
TryAgain.OnServerEvent:Connect(function(player)
	if not activeSessions[player] then return end
	resetFight()
	giveMoneyGun(player)
	teleportToArena(player)
	task.delay(0.5, function()
		StartBossFight:FireClient(player)
	end)
end)

-- ── Quit ──────────────────────────────────────────────────────────────────────
QuitFight.OnServerEvent:Connect(function(player)
	activeSessions[player] = nil
	removeMoneyGun(player)
	local chr = player.Character
	if chr then
		local hrp = chr:FindFirstChild("HumanoidRootPart")
		local sp  = workspace:FindFirstChild("SpawnLocation")
		if hrp and sp then
			hrp.CFrame = sp.CFrame * CFrame.new(0, 5, 0)
		end
	end
end)

-- ── Player Leaving ────────────────────────────────────────────────────────────
Players.PlayerRemoving:Connect(function(player)
	activeSessions[player] = nil
end)

-- ── Public API ────────────────────────────────────────────────────────────────
return { startFight = startFight }
