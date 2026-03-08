--[[
	SideHustle
	ModuleScript in ReplicatedStorage/Modules

	OOP client class for the "Side Hustle Simulator" minigame (DEBT//ESCAPE).
	Teaches: Revenue, Cost, Profit, price elasticity, inventory management.

	USAGE (in StarterPlayerScripts LocalScript):
	    local SideHustle = require(ReplicatedStorage.Modules.SideHustle)
	    local game_ = SideHustle.new()
	    events.StartSideHustle.OnClientEvent:Connect(function()
	        game_:setup()
	    end)

	Model structure read at runtime from workspace.SideHustleModel:
	    CameraPart, StandPart, CustomerSpawnPart, CustomerDespawnPart, ExitPart
]]

local Players           = game:GetService("Players")
local TweenService      = game:GetService("TweenService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService        = game:GetService("RunService")

-- ── Constants ─────────────────────────────────────────────────────────────────

local GAME_DURATION   = 90    -- seconds
local STARTING_CASH   = 500   -- cents ($5.00 seed money)
local RESTOCK_COST    = 200   -- cents ($2.00)
local RESTOCK_AMOUNT  = 10    -- cups refilled
local STARTING_STOCK  = 10

local PRICE_MIN   = 50    -- cents ($0.50)
local PRICE_MAX   = 500   -- cents ($5.00)
local PRICE_STEP  = 25    -- cents ($0.25)
local PRICE_START = 150   -- cents ($1.50)

local REWARD_MULTIPLIER = 4  -- multiply profit before awarding to MoneyManager

local WALK_ANIM_ID = "" -- Set to a valid asset ID (number as string) when available

-- Difficulty phases: { endTime, spawnRate (s), patience (s), maxQueue }
local PHASES = {
	{ endTime = 30, spawnRate = 8, patience = 10, maxQueue = 2 },
	{ endTime = 67, spawnRate = 5, patience = 7,  maxQueue = 3 },
	{ endTime = 90, spawnRate = 3, patience = 5,  maxQueue = 4 },
}

-- ── Constructor ───────────────────────────────────────────────────────────────

local SideHustle = {}
SideHustle.__index = SideHustle

function SideHustle.new()
	local self = setmetatable({}, SideHustle)

	-- Economy (all in cents)
	self._cash        = STARTING_CASH
	self._revenue     = 0
	self._costs       = 0
	self._stock       = STARTING_STOCK
	self._priceCents  = PRICE_START

	-- Game state
	self._gameActive   = false
	self._timeLeft     = GAME_DURATION
	self._served       = 0
	self._lost         = 0

	-- NPC queue
	self._queue        = {}   -- { npc, maxPrice } entries waiting
	self._atStand      = nil  -- current NPC model at stand, or nil
	self._willBuy      = false
	self._patienceLeft = 0
	self._patienceMax  = 10

	-- UI references
	self._screenGui    = nil
	self._cashLabel    = nil
	self._revLabel     = nil
	self._costsLabel   = nil
	self._timerLabel   = nil
	self._stockFill    = nil
	self._restockBtn   = nil
	self._priceLabel   = nil
	self._serveBtn     = nil
	self._servePulse   = nil  -- active tween for serve button pulse

	-- Connection cleanup
	self._connections  = {}

	-- Model parts (set in setup)
	self._cameraPart   = nil
	self._standPart    = nil
	self._spawnPart    = nil
	self._despawnPart  = nil
	self._exitPart     = nil

	-- Player
	self._player       = Players.LocalPlayer
	self._hrp          = nil
	self._humanoid     = nil
	self._oldCamType   = nil

	-- Remote events
	self._endEvent     = nil

	return self
end

-- ── Public ────────────────────────────────────────────────────────────────────

--- Entry point — called when StartSideHustle fires.
function SideHustle:setup()
	-- Read model parts from workspace
	local model          = workspace:WaitForChild("SideHustleModel")
	self._cameraPart     = model:WaitForChild("CameraPart")
	self._standPart      = model:WaitForChild("StandPart")
	self._spawnPart      = model:WaitForChild("CustomerSpawnPart")
	self._despawnPart    = model:WaitForChild("CustomerDespawnPart")
	self._exitPart       = model:WaitForChild("ExitPart")

	local events         = ReplicatedStorage:WaitForChild("Events")
	self._endEvent       = events:WaitForChild("SideHustleEnded")

	-- Freeze player
	local char           = self._player.Character or self._player.CharacterAdded:Wait()
	self._hrp            = char:WaitForChild("HumanoidRootPart")
	self._humanoid       = char:WaitForChild("Humanoid")
	self._humanoid.WalkSpeed  = 0
	self._humanoid.JumpHeight = 0
	self._hrp.Anchored        = true

	-- Lock camera to CameraPart
	self._oldCamType = workspace.CurrentCamera.CameraType
	workspace.CurrentCamera.CameraType = Enum.CameraType.Scriptable
	workspace.CurrentCamera.CFrame     = self._cameraPart.CFrame

	-- Hide other players
	for _, p in ipairs(Players:GetPlayers()) do
		if p ~= self._player and p.Character then
			for _, part in ipairs(p.Character:GetDescendants()) do
				if part:IsA("BasePart") then
					part.LocalTransparencyModifier = 1
				end
			end
		end
	end

	-- Build HUD
	self:_buildUI()

	-- Start loops
	self._gameActive = true
	task.spawn(function() self:_gameLoop() end)
	task.spawn(function() self:_spawnLoop() end)
end

-- ── Private — helpers ─────────────────────────────────────────────────────────

--- Format an integer number of cents as a dollar string.
function SideHustle:_fmt(cents)
	local sign    = cents < 0 and "-$" or "$"
	local abs     = math.abs(cents)
	local dollars = math.floor(abs / 100)
	local c       = abs % 100
	return sign .. dollars .. "." .. string.format("%02d", c)
end

--- Return the current difficulty phase table based on elapsed time.
function SideHustle:_phase()
	local elapsed = GAME_DURATION - self._timeLeft
	for _, p in ipairs(PHASES) do
		if elapsed < p.endTime then return p end
	end
	return PHASES[#PHASES]
end

--- Roll a random maximum price this customer is willing to pay.
function SideHustle:_rollMaxPrice()
	local steps = (PRICE_MAX - PRICE_MIN) / PRICE_STEP
	return PRICE_MIN + math.random(0, steps) * PRICE_STEP
end

--- Play the walk animation on an NPC if WALK_ANIM_ID is set.
--- Returns the AnimationTrack so the caller can stop it, or nil if no ID.
function SideHustle:_playWalkAnim(npc)
	if WALK_ANIM_ID == "" then return nil end
	local humanoid = npc:FindFirstChildOfClass("Humanoid")
	if not humanoid then return nil end
	local animator = humanoid:FindFirstChildOfClass("Animator")
	if not animator then return nil end
	local anim = Instance.new("Animation")
	anim.AnimationId = "rbxassetid://" .. WALK_ANIM_ID
	local track = animator:LoadAnimation(anim)
	track:Play()
	return track
end

-- ── Private — game loops ──────────────────────────────────────────────────────

function SideHustle:_gameLoop()
	local lastTick = tick()

	while self._gameActive and self._timeLeft > 0 do
		RunService.Heartbeat:Wait()
		local now = tick()
		local dt  = now - lastTick
		lastTick  = now

		self._timeLeft = math.max(0, self._timeLeft - dt)

		-- Drain patience for the customer currently at the stand
		if self._atStand and self._willBuy and self._stock > 0 then
			self._patienceLeft = self._patienceLeft - dt
			self:_updatePatienceBar()
			if self._patienceLeft <= 0 then
				self:_missCustomer()
			end
		end

		self:_refreshUI()
	end

	if self._gameActive then
		self:_endGame()
	end
end

function SideHustle:_spawnLoop()
	-- Short initial delay so the first customer appears quickly
	task.wait(3)
	while self._gameActive do
		self:_trySpawn()
		local phase = self:_phase()
		task.wait(phase.spawnRate)
		if not self._gameActive then break end
	end
end

-- ── Private — NPC management ─────────────────────────────────────────────────

function SideHustle:_trySpawn()
	local phase    = self:_phase()
	local inLine   = #self._queue + (self._atStand and 1 or 0)
	if inLine >= phase.maxQueue then return end

	local template = ReplicatedStorage:FindFirstChild("CustomerNPC")
	if not template then return end

	local npc = template:Clone()
	npc.Parent = workspace

	local hrp = npc:FindFirstChild("HumanoidRootPart")
	if not hrp then npc:Destroy(); return end

	-- Lock Y to spawn height to prevent sinking or rising during walk
	local groundY    = self._spawnPart.Position.Y + 5
	local spawnPos   = Vector3.new(self._spawnPart.Position.X, groundY, self._spawnPart.Position.Z)
	local despawnPos = Vector3.new(self._despawnPart.Position.X, groundY, self._despawnPart.Position.Z)
	local lineDir    = despawnPos - spawnPos
	-- Project StandPart onto SpawnPart->DespawnPart line so NPCs stay on the path
	local toStand    = Vector3.new(self._standPart.Position.X, groundY, self._standPart.Position.Z) - spawnPos
	local projDist   = lineDir.Magnitude > 0 and toStand:Dot(lineDir.Unit) or 0
	local standPos   = spawnPos + lineDir.Unit * math.clamp(projDist, 0, lineDir.Magnitude)
	local dir        = standPos - spawnPos

	-- Face direction of travel at placement
	hrp.CFrame = dir.Magnitude > 0.01
		and CFrame.lookAt(spawnPos, standPos)
		or  CFrame.new(spawnPos)

	local maxPrice = self:_rollMaxPrice()

	-- Show the max price this NPC is willing to pay above their head
	do
		local _head = npc:FindFirstChild("Head")
		if _head then
			local _bg = _head:FindFirstChildOfClass("BillboardGui")
			if _bg then
				_bg.Size = UDim2.new(0, 200, 0, 110)
				local _bar = _bg:FindFirstChild("PatienceBarBg")
				if _bar then _bar.Position = UDim2.new(0, 5, 0, 90) end
				local _lbl = Instance.new("TextLabel")
				_lbl.Name                   = "PriceLabel"
				_lbl.Size                   = UDim2.new(1, 0, 0, 36)
				_lbl.Position               = UDim2.new(0, 0, 0, 42)
				_lbl.BackgroundTransparency = 1
				_lbl.TextColor3             = Color3.fromRGB(255, 255, 255)
				_lbl.Font                   = Enum.Font.GothamBold
				_lbl.TextSize               = 32
				_lbl.Text                   = "💰 " .. self:_fmt(maxPrice)
				_lbl.Parent                 = _bg
			end
		end
	end

	-- Walk speed proportional to distance so it looks natural
	local dist     = dir.Magnitude
	local walkTime = math.max(1, dist / 8)

	-- Play walk animation if a valid ID is configured
	local walkTrack = self:_playWalkAnim(npc)

	local targetCFrame = dir.Magnitude > 0.01
		and CFrame.lookAt(standPos, standPos + dir.Unit)
		or  CFrame.new(standPos)

	local tween = TweenService:Create(
		hrp,
		TweenInfo.new(walkTime, Enum.EasingStyle.Linear),
		{ CFrame = targetCFrame }
	)
	tween:Play()

	tween.Completed:Connect(function()
		if walkTrack then walkTrack:Stop() end
		if not self._gameActive then npc:Destroy(); return end
		if self._atStand == nil then
			self:_customerArrived(npc, maxPrice)
		else
			table.insert(self._queue, { npc = npc, maxPrice = maxPrice })
		end
	end)
end

function SideHustle:_customerArrived(npc, maxPrice)
	-- Despawn if the player's price exceeds what this customer will pay, or no stock
	if self._priceCents > maxPrice or self._stock <= 0 then
		self:_setMood(npc, "😤")
		self._lost += 1
		self:_despawn(npc)
		task.delay(0.5, function() self:_nextCustomer() end)
		return
	end

	self._atStand      = npc
	self._willBuy      = true

	-- Face the stand while waiting
	local _hrp = npc:FindFirstChild("HumanoidRootPart")
	if _hrp then
		local faceTarget = Vector3.new(self._standPart.Position.X, _hrp.Position.Y, self._standPart.Position.Z)
		if (faceTarget - _hrp.Position).Magnitude > 0.01 then
			_hrp.CFrame = CFrame.lookAt(_hrp.Position, faceTarget)
		end
	end

	local phase        = self:_phase()
	self._patienceMax  = phase.patience
	self._patienceLeft = phase.patience

	self:_setMood(npc, "😊")
	self:_updatePatienceBar()

	-- Show pulsing serve button
	if self._serveBtn then
		self._serveBtn.Visible = true
		self:_startServePulse()
	end
end

function SideHustle:_nextCustomer()
	if not self._gameActive then return end
	self._atStand = nil
	self._willBuy = false
	if self._serveBtn then
		self._serveBtn.Visible = false
		self:_stopServePulse()
	end
	if #self._queue > 0 then
		local next_ = table.remove(self._queue, 1)
		self:_customerArrived(next_.npc, next_.maxPrice)
	end
end

function SideHustle:_serve()
	if not self._atStand or not self._willBuy or self._stock <= 0 then return end

	local npc         = self._atStand
	self._atStand     = nil
	self._willBuy     = false
	self._cash        = self._cash    + self._priceCents
	self._revenue     = self._revenue + self._priceCents
	self._stock       = self._stock   - 1
	self._served      = self._served  + 1

	self:_setMood(npc, "😊")
	if self._serveBtn then
		self._serveBtn.Visible = false
		self:_stopServePulse()
	end
	self:_despawn(npc)
	task.delay(0.3, function() self:_nextCustomer() end)
end

function SideHustle:_missCustomer()
	if not self._atStand then return end
	local npc      = self._atStand
	self._atStand  = nil
	self._willBuy  = false
	self._lost     = self._lost + 1

	self:_setMood(npc, "😤")
	if self._serveBtn then
		self._serveBtn.Visible = false
		self:_stopServePulse()
	end
	self:_despawn(npc)
	task.delay(0.3, function() self:_nextCustomer() end)
end

function SideHustle:_restock()
	if self._cash < RESTOCK_COST then return end
	self._cash   = self._cash  - RESTOCK_COST
	self._costs  = self._costs + RESTOCK_COST
	self._stock  = RESTOCK_AMOUNT
end

function SideHustle:_despawn(npc)
	local hrp = npc:FindFirstChild("HumanoidRootPart")
	if not hrp then npc:Destroy(); return end
	local groundY    = hrp.Position.Y
	local fromPos    = Vector3.new(hrp.Position.X, groundY, hrp.Position.Z)
	local despawnPos = Vector3.new(self._despawnPart.Position.X, groundY, self._despawnPart.Position.Z)
	local dist       = (despawnPos - fromPos).Magnitude
	local dir        = despawnPos - fromPos
	local targetCFrame = dir.Magnitude > 0.01
		and CFrame.lookAt(despawnPos, despawnPos + dir.Unit)
		or  CFrame.new(despawnPos)
	local walkTrack = self:_playWalkAnim(npc)
	local t = TweenService:Create(
		hrp,
		TweenInfo.new(math.max(1, dist / 10), Enum.EasingStyle.Linear),
		{ CFrame = targetCFrame }
	)
	t:Play()
	t.Completed:Connect(function()
		if walkTrack then walkTrack:Stop() end
		npc:Destroy()
	end)
end

function SideHustle:_setMood(npc, emoji)
	local head = npc:FindFirstChild("Head")
	if not head then return end
	local bg   = head:FindFirstChildOfClass("BillboardGui")
	if not bg then return end
	local lbl  = bg:FindFirstChild("MoodLabel")
	if lbl then lbl.Text = emoji end
end

function SideHustle:_updatePatienceBar()
	if not self._atStand then return end
	local head = self._atStand:FindFirstChild("Head")
	if not head then return end
	local bg   = head:FindFirstChildOfClass("BillboardGui")
	if not bg then return end
	local barBg = bg:FindFirstChild("PatienceBarBg")
	if not barBg then return end
	local fill  = barBg:FindFirstChild("PatienceBarFill")
	if not fill then return end

	local ratio = math.clamp(self._patienceLeft / self._patienceMax, 0, 1)
	fill.Size             = UDim2.new(ratio, 0, 1, 0)
	fill.BackgroundColor3 = ratio > 0.4
		and Color3.fromRGB(80, 200, 80)
		or  Color3.fromRGB(220, 60, 60)

	-- Mood shifts as patience drains
	local moodLabel = bg:FindFirstChild("MoodLabel")
	if moodLabel then
		moodLabel.Text = ratio > 0.6 and "😊" or ratio > 0.3 and "😐" or "😤"
	end
end

-- ── Private — UI ──────────────────────────────────────────────────────────────

function SideHustle:_buildUI()
	local gui            = Instance.new("ScreenGui")
	gui.Name             = "SideHustleGui"
	gui.ResetOnSpawn     = false
	gui.DisplayOrder     = 10
	gui.Parent           = self._player.PlayerGui
	self._screenGui      = gui

	-- ── Top bar ──────────────────────────────────────────────────────────────
	local topBar                      = Instance.new("Frame")
	topBar.Size                       = UDim2.new(1, 0, 0, 50)
	topBar.BackgroundColor3           = Color3.fromRGB(10, 10, 10)
	topBar.BackgroundTransparency     = 0.3
	topBar.BorderSizePixel            = 0
	topBar.Parent                     = gui

	local function topLabel(xScale)
		local l                       = Instance.new("TextLabel")
		l.Size                        = UDim2.new(0.25, 0, 1, 0)
		l.Position                    = UDim2.new(xScale, 0, 0, 0)
		l.BackgroundTransparency      = 1
		l.TextColor3                  = Color3.fromRGB(255, 255, 255)
		l.Font                        = Enum.Font.GothamBold
		l.TextScaled                  = true
		l.Parent                      = topBar
		return l
	end

	self._cashLabel  = topLabel(0)
	self._revLabel   = topLabel(0.25)
	self._costsLabel = topLabel(0.5)
	self._timerLabel = topLabel(0.75)

	-- ── Bottom bar ───────────────────────────────────────────────────────────
	local bottomBar                   = Instance.new("Frame")
	bottomBar.Size                    = UDim2.new(1, 0, 0, 100)
	bottomBar.Position                = UDim2.new(0, 0, 1, -100)
	bottomBar.BackgroundColor3        = Color3.fromRGB(10, 10, 10)
	bottomBar.BackgroundTransparency  = 0.3
	bottomBar.BorderSizePixel         = 0
	bottomBar.Parent                  = gui

	-- Stock label
	local stockTitle                  = Instance.new("TextLabel")
	stockTitle.Size                   = UDim2.new(0, 160, 0, 18)
	stockTitle.Position               = UDim2.new(0, 12, 0, 8)
	stockTitle.BackgroundTransparency = 1
	stockTitle.TextColor3             = Color3.fromRGB(220, 220, 220)
	stockTitle.Font                   = Enum.Font.GothamBold
	stockTitle.TextSize               = 14
	stockTitle.Text                   = "🍋 Stock"
	stockTitle.Parent                 = bottomBar

	-- Stock bar background
	local stockBg                     = Instance.new("Frame")
	stockBg.Size                      = UDim2.new(0, 160, 0, 18)
	stockBg.Position                  = UDim2.new(0, 12, 0, 30)
	stockBg.BackgroundColor3          = Color3.fromRGB(50, 50, 50)
	stockBg.BorderSizePixel           = 0
	stockBg.Parent                    = bottomBar
	Instance.new("UICorner", stockBg).CornerRadius = UDim.new(0, 4)

	-- Stock bar fill
	local stockFill                   = Instance.new("Frame")
	stockFill.Size                    = UDim2.new(1, 0, 1, 0)
	stockFill.BackgroundColor3        = Color3.fromRGB(80, 200, 80)
	stockFill.BorderSizePixel         = 0
	stockFill.Parent                  = stockBg
	Instance.new("UICorner", stockFill).CornerRadius = UDim.new(0, 4)
	self._stockFill = stockFill

	-- Restock button
	local restockBtn                  = Instance.new("TextButton")
	restockBtn.Size                   = UDim2.new(0, 130, 0, 34)
	restockBtn.Position               = UDim2.new(0, 12, 0, 56)
	restockBtn.BackgroundColor3       = Color3.fromRGB(220, 160, 30)
	restockBtn.TextColor3             = Color3.fromRGB(255, 255, 255)
	restockBtn.Font                   = Enum.Font.GothamBold
	restockBtn.TextSize               = 15
	restockBtn.Text                   = "RESTOCK $2.00"
	restockBtn.BorderSizePixel        = 0
	restockBtn.Parent                 = bottomBar
	Instance.new("UICorner", restockBtn).CornerRadius = UDim.new(0, 6)
	self._restockBtn = restockBtn

	table.insert(self._connections, restockBtn.MouseButton1Click:Connect(function()
		self:_restock()
	end))

	-- Price label
	local priceLabel                  = Instance.new("TextLabel")
	priceLabel.Size                   = UDim2.new(0, 130, 0, 28)
	priceLabel.Position               = UDim2.new(0.5, -65, 0, 8)
	priceLabel.BackgroundTransparency = 1
	priceLabel.TextColor3             = Color3.fromRGB(255, 220, 80)
	priceLabel.Font                   = Enum.Font.GothamBold
	priceLabel.TextSize               = 20
	priceLabel.Text                   = "Price: $1.50"
	priceLabel.Parent                 = bottomBar
	self._priceLabel = priceLabel

	-- Minus button
	local minusBtn                    = Instance.new("TextButton")
	minusBtn.Size                     = UDim2.new(0, 40, 0, 34)
	minusBtn.Position                 = UDim2.new(0.5, -110, 0, 40)
	minusBtn.BackgroundColor3         = Color3.fromRGB(180, 60, 60)
	minusBtn.TextColor3               = Color3.fromRGB(255, 255, 255)
	minusBtn.Font                     = Enum.Font.GothamBold
	minusBtn.TextSize                 = 22
	minusBtn.Text                     = "−"
	minusBtn.BorderSizePixel          = 0
	minusBtn.Parent                   = bottomBar
	Instance.new("UICorner", minusBtn).CornerRadius = UDim.new(0, 6)

	-- Plus button
	local plusBtn                     = Instance.new("TextButton")
	plusBtn.Size                      = UDim2.new(0, 40, 0, 34)
	plusBtn.Position                  = UDim2.new(0.5, 70, 0, 40)
	plusBtn.BackgroundColor3          = Color3.fromRGB(60, 180, 60)
	plusBtn.TextColor3                = Color3.fromRGB(255, 255, 255)
	plusBtn.Font                      = Enum.Font.GothamBold
	plusBtn.TextSize                  = 22
	plusBtn.Text                      = "+"
	plusBtn.BorderSizePixel           = 0
	plusBtn.Parent                    = bottomBar
	Instance.new("UICorner", plusBtn).CornerRadius = UDim.new(0, 6)

	table.insert(self._connections, minusBtn.MouseButton1Click:Connect(function()
		self._priceCents = math.max(PRICE_MIN, self._priceCents - PRICE_STEP)
	end))
	table.insert(self._connections, plusBtn.MouseButton1Click:Connect(function()
		self._priceCents = math.min(PRICE_MAX, self._priceCents + PRICE_STEP)
	end))

	-- Serve button (center, just above the bottom bar)
	local serveBtn                    = Instance.new("TextButton")
	serveBtn.Size                     = UDim2.new(0, 220, 0, 60)
	serveBtn.Position                 = UDim2.new(0.5, -110, 1, -170)
	serveBtn.BackgroundColor3         = Color3.fromRGB(255, 200, 0)
	serveBtn.TextColor3               = Color3.fromRGB(20, 20, 20)
	serveBtn.Font                     = Enum.Font.GothamBold
	serveBtn.TextSize                 = 28
	serveBtn.Text                     = "🍋 SERVE!"
	serveBtn.BorderSizePixel          = 0
	serveBtn.Visible                  = false
	serveBtn.Parent                   = gui
	Instance.new("UICorner", serveBtn).CornerRadius = UDim.new(0, 10)
	self._serveBtn = serveBtn

	table.insert(self._connections, serveBtn.MouseButton1Click:Connect(function()
		self:_serve()
	end))
end

function SideHustle:_startServePulse()
	if self._servePulse then self._servePulse:Cancel() end
	if not self._serveBtn then return end
	self._servePulse = TweenService:Create(
		self._serveBtn,
		TweenInfo.new(0.4, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true),
		{ Size = UDim2.new(0, 240, 0, 66) }
	)
	self._servePulse:Play()
end

function SideHustle:_stopServePulse()
	if self._servePulse then
		self._servePulse:Cancel()
		self._servePulse = nil
	end
	if self._serveBtn then
		self._serveBtn.Size = UDim2.new(0, 220, 0, 60)
	end
end

function SideHustle:_refreshUI()
	if not self._screenGui then return end

	-- Top bar
	self._cashLabel.Text  = "💰 " .. self:_fmt(self._cash)
	self._revLabel.Text   = "📈 " .. self:_fmt(self._revenue)
	self._costsLabel.Text = "📉 " .. self:_fmt(self._costs)
	local secs = math.ceil(self._timeLeft)
	self._timerLabel.Text = string.format("⏱ %d:%02d", math.floor(secs / 60), secs % 60)

	-- Stock bar
	local ratio = self._stock / RESTOCK_AMOUNT
	self._stockFill.Size             = UDim2.new(ratio, 0, 1, 0)
	self._stockFill.BackgroundColor3 = self._stock <= 2
		and Color3.fromRGB(220, 60, 60)
		or  Color3.fromRGB(80, 200, 80)

	-- Price
	self._priceLabel.Text = "Price: " .. self:_fmt(self._priceCents)

	-- Restock button dims when unaffordable
	self._restockBtn.BackgroundTransparency = self._cash < RESTOCK_COST and 0.5 or 0

	-- Serve button — show only when ready and in stock
	if self._atStand and self._willBuy and self._stock > 0 then
		if not self._serveBtn.Visible then
			self._serveBtn.Visible = true
			self:_startServePulse()
		end
	elseif self._stock <= 0 or not self._willBuy then
		if self._serveBtn.Visible then
			self._serveBtn.Visible = false
			self:_stopServePulse()
		end
	end
end

-- ── Private — end game ────────────────────────────────────────────────────────

function SideHustle:_endGame()
	self._gameActive = false

	-- Clear the NPC queue
	for _, entry in ipairs(self._queue) do
		if entry.npc and entry.npc.Parent then entry.npc:Destroy() end
	end
	self._queue = {}
	if self._atStand and self._atStand.Parent then
		self._atStand:Destroy()
		self._atStand = nil
	end

	-- Profit = Revenue − Costs − seed money
	local profit = self._revenue - self._costs - STARTING_CASH
	-- Fire score to server (profit in cents; MoneyManager treats 1 cent = $0.01 reduction)
	self._endEvent:FireServer(math.max(0, profit) * REWARD_MULTIPLIER)

	-- Show end screen, then clean up after 4 seconds
	self:_showEndScreen(profit)
	task.delay(4, function() self:_cleanup() end)
end

function SideHustle:_showEndScreen(profit)
	if not self._screenGui then return end

	local overlay                     = Instance.new("Frame")
	overlay.Size                      = UDim2.new(1, 0, 1, 0)
	overlay.BackgroundColor3          = Color3.fromRGB(0, 0, 0)
	overlay.BackgroundTransparency    = 0.45
	overlay.ZIndex                    = 20
	overlay.Parent                    = self._screenGui

	local function endLabel(text, yPos, size, color)
		local l                       = Instance.new("TextLabel")
		l.Size                        = UDim2.new(0, 560, 0, size)
		l.Position                    = UDim2.new(0.5, -280, yPos, 0)
		l.BackgroundTransparency      = 1
		l.TextColor3                  = color
		l.Font                        = Enum.Font.GothamBold
		l.TextSize                    = size * 0.6
		l.TextWrapped                 = true
		l.Text                        = text
		l.ZIndex                      = 21
		l.Parent                      = self._screenGui
		return l
	end

	endLabel("🍋 Side Hustle Complete!",        0.28, 60, Color3.fromRGB(255, 220, 0))
	endLabel("Profit: " .. self:_fmt(profit),   0.42, 50,
		profit >= 0 and Color3.fromRGB(80, 220, 80) or Color3.fromRGB(220, 80, 80))
	endLabel("Served: " .. self._served .. "  |  Lost: " .. self._lost,
		0.54, 36, Color3.fromRGB(200, 200, 200))
	endLabel("💡 Profit = Revenue − Costs. Every business runs on this formula!",
		0.64, 30, Color3.fromRGB(180, 180, 255))
end

function SideHustle:_cleanup()
	-- Disconnect UI events
	for _, c in ipairs(self._connections) do c:Disconnect() end
	self._connections = {}

	-- Destroy HUD
	if self._screenGui then
		self._screenGui:Destroy()
		self._screenGui = nil
	end

	-- Restore camera
	workspace.CurrentCamera.CameraType = self._oldCamType or Enum.CameraType.Custom

	-- Unfreeze player
	if self._humanoid then
		self._humanoid.WalkSpeed  = 16
		self._humanoid.JumpHeight = 17
	end
	if self._hrp then self._hrp.Anchored = false end

	-- Unhide other players
	for _, p in ipairs(Players:GetPlayers()) do
		if p ~= self._player and p.Character then
			for _, part in ipairs(p.Character:GetDescendants()) do
				if part:IsA("BasePart") then
					part.LocalTransparencyModifier = 0
				end
			end
		end
	end

	-- Teleport to exit
	if self._hrp and self._exitPart then
		self._hrp.CFrame = self._exitPart.CFrame + Vector3.new(0, 3, 0)
	end

	-- Clean up any stray NPCs left in workspace
	for _, obj in ipairs(workspace:GetChildren()) do
		if obj.Name == "CustomerNPC" then obj:Destroy() end
	end
end

return SideHustle
