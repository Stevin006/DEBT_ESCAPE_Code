--[[
	BillBlaster
	ModuleScript in ReplicatedStorage.Modules

	OOP client class for the "Bill Blaster" minigame (DEBT//ESCAPE).
	Teaches the Debt Avalanche method: always pay off the highest interest debt first.

	GAME RULES:
	  • Multiple bubbles float up at once. Pop them highest-rate first.
	  • The hint always shows the highest-rate bubble CURRENTLY ON SCREEN.
	  • Popping out of order  → -75 pts, -5s timer, combo reset.
	  • Bubble escapes top   → -50 pts, -3s timer (you missed it).
	  • 3 correct in a row   → ×1.5 combo multiplier.

	ALL POSITIONS are read from live BillBlasterModel Parts — move the model freely.
]]

local Players           = game:GetService("Players")
local TweenService      = game:GetService("TweenService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService        = game:GetService("RunService")

-- ── Constants ──────────────────────────────────────────────────────────────────

local GAME_DURATION        = 60   -- seconds
local TIME_PENALTY         = 5    -- seconds lost on wrong-order pop
local ESCAPE_TIME_PENALTY  = 3    -- seconds lost when a bubble escapes unclicked
local POINTS_CORRECT       = 150
local POINTS_WRONG         = -75
local ESCAPE_POINTS        = -50  -- points lost when a bubble escapes
local COMBO_THRESHOLD      = 3
local COMBO_MULTIPLIER     = 1.5
local BUBBLE_DIAMETER      = 4    -- studs

-- Debt types (used for random spawning; colors shown on bubbles)
local DEBTS = {
	{ name = "Payday Loan",  rate = 35, color = Color3.fromRGB(220, 50,  50)  },
	{ name = "Credit Card",  rate = 20, color = Color3.fromRGB(255, 140,  0)  },
	{ name = "Car Loan",     rate =  6, color = Color3.fromRGB(230, 220, 40)  },
	{ name = "Student Loan", rate =  4, color = Color3.fromRGB( 80, 200, 80)  },
	{ name = "Mortgage",     rate =  3, color = Color3.fromRGB(  0, 200, 220) },
	{ name = "Medical Bill", rate =  0, color = Color3.fromRGB( 80, 120, 255) },
}

-- Difficulty phases: { startTime, maxBubbles, spawnInterval, riseTime }
local PHASES = {
	{ startTime =  0, maxBubbles = 2, spawnInterval = 5.0, riseTime = 8.0 },
	{ startTime = 15, maxBubbles = 4, spawnInterval = 3.5, riseTime = 6.0 },
	{ startTime = 35, maxBubbles = 6, spawnInterval = 2.5, riseTime = 4.0 },
}

-- ── BillBlaster class ──────────────────────────────────────────────────────────

local BillBlaster = {}
BillBlaster.__index = BillBlaster

function BillBlaster.new()
	local self = setmetatable({}, BillBlaster)
	self._model         = nil
	self._cameraPart    = nil
	self._spawnPlane    = nil
	self._exitPart      = nil
	self._riseHeight    = 0
	self._spreadAxis    = Vector3.new(1, 0, 0)
	self._forwardDir    = Vector3.new(0, 0, 1)
	self._hrp           = nil
	self._humanoid      = nil
	self._score         = 0
	self._comboCount    = 0
	self._isRunning     = false
	self._startTime     = 0
	self._activeBubbles = {}
	self._screenGui     = nil
	self._endEvent      = nil
	return self
end

--- Called each time StartBillBlaster fires.
function BillBlaster:setup()
	local events   = ReplicatedStorage:WaitForChild("Events")
	self._endEvent = events:WaitForChild("BillBlasterEnded")

	local player    = Players.LocalPlayer
	local character = player.Character or player.CharacterAdded:Wait()
	self._hrp       = character:WaitForChild("HumanoidRootPart")
	self._humanoid  = character:WaitForChild("Humanoid")

	self._model      = workspace:WaitForChild("BillBlasterModel")
	self._cameraPart = self._model:WaitForChild("CameraPart")
	self._spawnPlane = self._model:WaitForChild("SpawnPlane")
	self._exitPart   = self._model:WaitForChild("ExitPart")

	-- Rise height: bubbles travel this far above the spawn plane before escaping
	local verticalGap = math.abs(self._cameraPart.Position.Y - self._spawnPlane.Position.Y)
	self._riseHeight  = verticalGap * 2 + 10

	-- Spread axis: SpawnPlane's local RightVector (handles any model rotation)
	self._spreadAxis = self._spawnPlane.CFrame.RightVector

	-- Forward direction: horizontal vector from SpawnPlane toward camera,
	-- scaled by 1.5× bubble diameter so bubbles are always in front of the wall
	local toCam      = self._cameraPart.Position - self._spawnPlane.Position
	local horizDir   = Vector3.new(toCam.X, 0, toCam.Z).Unit
	self._forwardDir = horizDir * (BUBBLE_DIAMETER * 1.5)

	self._score         = 0
	self._comboCount    = 0
	self._isRunning     = false
	self._activeBubbles = {}

	self:_freezePlayer()
	self:_hideOtherPlayers()
	self:_lockCamera()
	self:_buildUI()
	self:_startGame()
end

-- ── Player Management ─────────────────────────────────────────────────────────

function BillBlaster:_freezePlayer()
	self._humanoid.WalkSpeed  = 0
	self._humanoid.JumpHeight = 0
	self._hrp.Anchored        = true
end

function BillBlaster:_unfreezePlayer()
	self._humanoid.WalkSpeed  = 16
	self._humanoid.JumpHeight = 7.2
	self._hrp.Anchored        = false
end

function BillBlaster:_hideOtherPlayers()
	local local_ = Players.LocalPlayer
	for _, p in ipairs(Players:GetPlayers()) do
		if p ~= local_ and p.Character then
			for _, part in ipairs(p.Character:GetDescendants()) do
				if part:IsA("BasePart") then
					part.LocalTransparencyModifier = 1
				end
			end
		end
	end
end

function BillBlaster:_restoreOtherPlayers()
	local local_ = Players.LocalPlayer
	for _, p in ipairs(Players:GetPlayers()) do
		if p ~= local_ and p.Character then
			for _, part in ipairs(p.Character:GetDescendants()) do
				if part:IsA("BasePart") then
					part.LocalTransparencyModifier = 0
				end
			end
		end
	end
end

-- ── Camera ────────────────────────────────────────────────────────────────────

function BillBlaster:_lockCamera()
	local cam      = workspace.CurrentCamera
	cam.CameraType = Enum.CameraType.Scriptable
	cam.CFrame     = self._cameraPart.CFrame
end

function BillBlaster:_unlockCamera()
	workspace.CurrentCamera.CameraType = Enum.CameraType.Custom
end

-- ── Target Detection ──────────────────────────────────────────────────────────

-- Returns the debt info { name, rate } for the highest-rate bubble currently
-- on screen. Optionally excludes one bubble (e.g. one just clicked).
function BillBlaster:_findNextTarget(excludeBubble)
	local maxRate = -1
	local maxName = nil
	for _, b in ipairs(self._activeBubbles) do
		if b and b.Parent and b ~= excludeBubble then
			local rate = b:GetAttribute("Rate")
			if rate and rate > maxRate then
				maxRate = rate
				maxName = b:GetAttribute("DebtName")
			end
		end
	end
	if maxRate < 0 then return nil end
	return { rate = maxRate, name = maxName }
end

-- ── UI ────────────────────────────────────────────────────────────────────────

function BillBlaster:_buildUI()
	local playerGui = Players.LocalPlayer:WaitForChild("PlayerGui")
	local old = playerGui:FindFirstChild("BillBlasterGui")
	if old then old:Destroy() end

	local gui = Instance.new("ScreenGui")
	gui.Name           = "BillBlasterGui"
	gui.ResetOnSpawn   = false
	gui.IgnoreGuiInset = true
	gui.Parent         = playerGui
	self._screenGui    = gui

	local function addCorner(parent, radius)
		local c = Instance.new("UICorner")
		c.CornerRadius = UDim.new(0, radius or 8)
		c.Parent = parent
	end

	-- Score (top right)
	local scoreBg = Instance.new("Frame")
	scoreBg.Size                   = UDim2.new(0, 200, 0, 48)
	scoreBg.Position               = UDim2.new(1, -210, 0, 10)
	scoreBg.BackgroundColor3       = Color3.fromRGB(10, 10, 10)
	scoreBg.BackgroundTransparency = 0.35
	scoreBg.BorderSizePixel        = 0
	scoreBg.Parent                 = gui
	addCorner(scoreBg)

	local scoreLabel = Instance.new("TextLabel")
	scoreLabel.Name                   = "ScoreLabel"
	scoreLabel.Size                   = UDim2.new(1, 0, 1, 0)
	scoreLabel.BackgroundTransparency = 1
	scoreLabel.TextColor3             = Color3.fromRGB(255, 255, 255)
	scoreLabel.Font                   = Enum.Font.GothamBold
	scoreLabel.TextSize               = 22
	scoreLabel.Text                   = "Score: 0"
	scoreLabel.Parent                 = scoreBg
	self._scoreLabel = scoreLabel

	-- Timer bar (top center)
	local timerBg = Instance.new("Frame")
	timerBg.Size                   = UDim2.new(0, 400, 0, 18)
	timerBg.Position               = UDim2.new(0.5, -200, 0, 15)
	timerBg.BackgroundColor3       = Color3.fromRGB(40, 40, 40)
	timerBg.BackgroundTransparency = 0.2
	timerBg.BorderSizePixel        = 0
	timerBg.Parent                 = gui
	addCorner(timerBg, 9)

	local timerBar = Instance.new("Frame")
	timerBar.Name             = "TimerBar"
	timerBar.Size             = UDim2.new(1, 0, 1, 0)
	timerBar.BackgroundColor3 = Color3.fromRGB(80, 200, 80)
	timerBar.BorderSizePixel  = 0
	timerBar.Parent           = timerBg
	addCorner(timerBar, 9)
	self._timerBar = timerBar

	-- Next target hint (bottom center)
	local hintBg = Instance.new("Frame")
	hintBg.Size                   = UDim2.new(0, 440, 0, 52)
	hintBg.Position               = UDim2.new(0.5, -220, 1, -72)
	hintBg.BackgroundColor3       = Color3.fromRGB(10, 10, 10)
	hintBg.BackgroundTransparency = 0.35
	hintBg.BorderSizePixel        = 0
	hintBg.Parent                 = gui
	addCorner(hintBg, 10)

	local hintLabel = Instance.new("TextLabel")
	hintLabel.Name                   = "HintLabel"
	hintLabel.Size                   = UDim2.new(1, 0, 1, 0)
	hintLabel.BackgroundTransparency = 1
	hintLabel.TextColor3             = Color3.fromRGB(255, 255, 255)
	hintLabel.Font                   = Enum.Font.Gotham
	hintLabel.TextSize               = 18
	hintLabel.Text                   = "Waiting for bubbles..."
	hintLabel.Parent                 = hintBg
	self._hintLabel = hintLabel

	-- Combo indicator (top left)
	local comboLabel = Instance.new("TextLabel")
	comboLabel.Name                   = "ComboLabel"
	comboLabel.Size                   = UDim2.new(0, 240, 0, 40)
	comboLabel.Position               = UDim2.new(0, 10, 0, 10)
	comboLabel.BackgroundTransparency = 1
	comboLabel.TextColor3             = Color3.fromRGB(255, 200, 0)
	comboLabel.Font                   = Enum.Font.GothamBold
	comboLabel.TextSize               = 24
	comboLabel.Text                   = ""
	comboLabel.TextXAlignment         = Enum.TextXAlignment.Left
	comboLabel.Parent                 = gui
	self._comboLabel = comboLabel

	-- Penalty flash label (centre screen, shows "-5s!" or "MISSED!")
	local penaltyLabel = Instance.new("TextLabel")
	penaltyLabel.Name                   = "PenaltyLabel"
	penaltyLabel.Size                   = UDim2.new(0, 220, 0, 50)
	penaltyLabel.Position               = UDim2.new(0.5, -110, 0.5, -60)
	penaltyLabel.BackgroundTransparency = 1
	penaltyLabel.TextColor3             = Color3.fromRGB(255, 80, 80)
	penaltyLabel.Font                   = Enum.Font.GothamBold
	penaltyLabel.TextSize               = 36
	penaltyLabel.Text                   = ""
	penaltyLabel.ZIndex                 = 12
	penaltyLabel.Parent                 = gui
	self._penaltyLabel = penaltyLabel

	-- Wrong-pop vignette (full-screen red flash)
	local vignette = Instance.new("Frame")
	vignette.Name                   = "Vignette"
	vignette.Size                   = UDim2.new(1, 0, 1, 0)
	vignette.BackgroundColor3       = Color3.fromRGB(200, 0, 0)
	vignette.BackgroundTransparency = 1
	vignette.BorderSizePixel        = 0
	vignette.ZIndex                 = 10
	vignette.Parent                 = gui
	self._vignette = vignette
end

function BillBlaster:_updateScore()
	if self._scoreLabel then
		self._scoreLabel.Text = "Score: " .. self._score
	end
end

-- Recalculates the hint from whatever bubbles are currently on screen.
-- Pass the just-clicked/escaped bubble to exclude it from the scan.
function BillBlaster:_updateHint(excludeBubble)
	if not self._hintLabel then return end
	local target = self:_findNextTarget(excludeBubble)
	if target then
		self._hintLabel.Text = string.format("Pop next:  %s  (%d%%)", target.name, target.rate)
	else
		self._hintLabel.Text = "Waiting for bubbles..."
	end
end

function BillBlaster:_updateCombo()
	if not self._comboLabel then return end
	if self._comboCount >= COMBO_THRESHOLD then
		self._comboLabel.Text = string.format("COMBO  x%.1f!", COMBO_MULTIPLIER)
		TweenService:Create(self._comboLabel, TweenInfo.new(0.08, Enum.EasingStyle.Back, Enum.EasingDirection.Out), { TextSize = 30 }):Play()
		task.delay(0.12, function()
			if self._comboLabel then
				TweenService:Create(self._comboLabel, TweenInfo.new(0.12), { TextSize = 24 }):Play()
			end
		end)
	else
		self._comboLabel.Text = ""
	end
end

function BillBlaster:_flashVignette()
	if not self._vignette then return end
	self._vignette.BackgroundTransparency = 0.45
	TweenService:Create(self._vignette, TweenInfo.new(0.4, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), { BackgroundTransparency = 1 }):Play()
end

function BillBlaster:_flashPenaltyLabel(text)
	local lbl = self._penaltyLabel
	if not lbl then return end
	lbl.Text             = text
	lbl.TextTransparency = 0
	lbl.Position         = UDim2.new(0.5, -110, 0.5, -60)
	TweenService:Create(lbl, TweenInfo.new(0.8, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		TextTransparency = 1,
		Position         = UDim2.new(0.5, -110, 0.5, -120),
	}):Play()
end

-- ── Game Loop ─────────────────────────────────────────────────────────────────

function BillBlaster:_startGame()
	self._isRunning = true
	self._startTime = tick()
	local lastSpawn = self._startTime - 999

	-- Timer drain + end trigger
	task.spawn(function()
		while self._isRunning do
			local elapsed   = tick() - self._startTime
			local remaining = math.max(0, GAME_DURATION - elapsed)
			local ratio     = remaining / GAME_DURATION

			if self._timerBar then
				self._timerBar.Size = UDim2.new(ratio, 0, 1, 0)
				local r = math.min(1, 2 * (1 - ratio))
				local g = math.min(1, 2 * ratio)
				self._timerBar.BackgroundColor3 = Color3.new(r, g, 0)
			end

			if elapsed >= GAME_DURATION then
				self:_endGame()
				return
			end

			RunService.Heartbeat:Wait()
		end
	end)

	-- Spawn scheduler: fills ALL empty slots up to maxBubbles each interval
	task.spawn(function()
		while self._isRunning do
			local elapsed = tick() - self._startTime
			local phase   = self:_getPhase(elapsed)

			-- Purge dead refs and count alive bubbles
			local alive = 0
			for i = #self._activeBubbles, 1, -1 do
				local b = self._activeBubbles[i]
				if b and b.Parent then
					alive += 1
				else
					table.remove(self._activeBubbles, i)
				end
			end

			if (tick() - lastSpawn) >= phase.spawnInterval then
				lastSpawn = tick()
				local toSpawn = phase.maxBubbles - alive
				for _ = 1, toSpawn do
					task.spawn(function()
						self:_spawnBubble(phase.riseTime)
					end)
				end
			end

			task.wait(0.2)
		end
	end)
end

function BillBlaster:_getPhase(elapsed)
	local phase = PHASES[1]
	for _, p in ipairs(PHASES) do
		if elapsed >= p.startTime then phase = p end
	end
	return phase
end

-- ── Bubble Spawning ───────────────────────────────────────────────────────────

-- Returns a spawn position that doesn't overlap any existing active bubble,
-- or nil if no valid position was found after maxAttempts tries.
function BillBlaster:_findSpawnPos(halfWidth)
	local planeCF = self._spawnPlane.CFrame
	for _ = 1, 15 do
		local offsetX   = math.random(-halfWidth, halfWidth)
		local candidate = planeCF.Position
			+ self._spreadAxis * offsetX
			+ Vector3.new(0, BUBBLE_DIAMETER / 2, 0)
			+ self._forwardDir

		-- Check distance along the spread axis only (bubbles share the same Y at spawn)
		local overlaps = false
		for _, b in ipairs(self._activeBubbles) do
			if b and b.Parent then
				local delta = b.Position - candidate
				-- Project delta onto the spread axis to get lateral separation
				local lateralDist = math.abs(delta:Dot(self._spreadAxis))
				if lateralDist < BUBBLE_DIAMETER * 1.2 then
					overlaps = true
					break
				end
			end
		end

		if not overlaps then
			return candidate
		end
	end
	return nil  -- all positions tried were overlapping; skip this spawn
end

function BillBlaster:_spawnBubble(riseTime)
	local planeSize = self._spawnPlane.Size
	local halfWidth = math.max(12, math.floor(planeSize.X / 2) - BUBBLE_DIAMETER)

	local spawnPos = self:_findSpawnPos(halfWidth)
	if not spawnPos then return end  -- no room; skip

	local debtData = DEBTS[math.random(1, #DEBTS)]
	local targetPos = spawnPos + Vector3.new(0, self._riseHeight, 0)

	-- ── Part ─────────────────────────────────────────────────────────────────
	local bubble      = Instance.new("Part")
	bubble.Name       = "BillBlasterBubble"
	bubble.Shape      = Enum.PartType.Ball
	bubble.Size       = Vector3.new(BUBBLE_DIAMETER, BUBBLE_DIAMETER, BUBBLE_DIAMETER)
	bubble.Color      = debtData.color
	bubble.Material   = Enum.Material.SmoothPlastic
	bubble.Anchored   = true
	bubble.CanCollide = false
	bubble.CastShadow = false
	bubble.Position   = spawnPos
	bubble.Parent     = workspace

	bubble:SetAttribute("Rate",     debtData.rate)
	bubble:SetAttribute("DebtName", debtData.name)

	-- ── BillboardGui ──────────────────────────────────────────────────────────
	local billboard       = Instance.new("BillboardGui")
	billboard.Size        = UDim2.new(0, 130, 0, 80)
	billboard.StudsOffset = Vector3.new(0, 0.5, 0)
	billboard.AlwaysOnTop = true
	billboard.Parent      = bubble

	local nameLabel                  = Instance.new("TextLabel")
	nameLabel.Size                   = UDim2.new(1, 0, 0.42, 0)
	nameLabel.BackgroundTransparency = 1
	nameLabel.TextColor3             = Color3.fromRGB(255, 255, 255)
	nameLabel.Font                   = Enum.Font.GothamBold
	nameLabel.TextScaled             = true
	nameLabel.TextStrokeTransparency = 0.4
	nameLabel.Text                   = debtData.name
	nameLabel.Parent                 = billboard

	local rateLabel                  = Instance.new("TextLabel")
	rateLabel.Size                   = UDim2.new(1, 0, 0.58, 0)
	rateLabel.Position               = UDim2.new(0, 0, 0.42, 0)
	rateLabel.BackgroundTransparency = 1
	rateLabel.TextColor3             = Color3.fromRGB(255, 255, 255)
	rateLabel.Font                   = Enum.Font.GothamBold
	rateLabel.TextScaled             = true
	rateLabel.TextStrokeTransparency = 0.4
	rateLabel.Text                   = debtData.rate .. "%"
	rateLabel.Parent                 = billboard

	-- ── ClickDetector ─────────────────────────────────────────────────────────
	local clickDetector                 = Instance.new("ClickDetector")
	clickDetector.MaxActivationDistance = 200
	clickDetector.Parent                = bubble

	table.insert(self._activeBubbles, bubble)

	-- Update hint now that a new bubble is on screen
	self:_updateHint()

	clickDetector.MouseClick:Connect(function()
		if not self._isRunning then return end
		if not bubble.Parent then return end
		clickDetector:Destroy()
		self:_onBubbleClicked(bubble, debtData)
	end)

	-- ── Tween upward ─────────────────────────────────────────────────────────
	local tween = TweenService:Create(bubble, TweenInfo.new(riseTime, Enum.EasingStyle.Linear), { Position = targetPos })
	tween.Completed:Connect(function(state)
		if state == Enum.PlaybackState.Completed and bubble.Parent then
			-- Bubble escaped — penalise for missing it
			if self._isRunning then
				self._score     = math.max(0, self._score + ESCAPE_POINTS)
				self._startTime = self._startTime - ESCAPE_TIME_PENALTY
				self._comboCount = 0
				self:_updateScore()
				self:_updateCombo()
				self:_flashVignette()
				self:_flashPenaltyLabel("MISSED!  -" .. ESCAPE_TIME_PENALTY .. "s")
			end
			bubble:Destroy()
			self:_updateHint(bubble)
		end
	end)
	tween:Play()
end

-- ── Click Handling ────────────────────────────────────────────────────────────

function BillBlaster:_onBubbleClicked(bubble, debtData)
	-- The correct pop is whichever bubble on screen has the HIGHEST rate right now.
	-- The clicked bubble is still in _activeBubbles at this point, so it's included
	-- in the search — if it's the highest, _findNextTarget returns its rate.
	local target = self:_findNextTarget()

	if target and debtData.rate == target.rate then
		-- ── Correct pop ──────────────────────────────────────────────────────
		self._comboCount += 1
		local multiplier  = (self._comboCount >= COMBO_THRESHOLD) and COMBO_MULTIPLIER or 1
		self._score      += math.floor(POINTS_CORRECT * multiplier)
	else
		-- ── Wrong order ───────────────────────────────────────────────────────
		self._score      = math.max(0, self._score + POINTS_WRONG)
		self._comboCount = 0
		self._startTime  = self._startTime - TIME_PENALTY
		self:_flashVignette()
		self:_flashPenaltyLabel("-" .. TIME_PENALTY .. "s!")
	end

	self:_updateScore()
	self:_updateHint(bubble)   -- exclude just-popped bubble from hint recalculation
	self:_updateCombo()
	self:_popBubble(bubble)
end

function BillBlaster:_popBubble(bubble)
	local tween = TweenService:Create(bubble, TweenInfo.new(0.2, Enum.EasingStyle.Back, Enum.EasingDirection.In), { Size = Vector3.new(0.05, 0.05, 0.05) })
	tween.Completed:Connect(function()
		if bubble and bubble.Parent then bubble:Destroy() end
	end)
	tween:Play()
end

-- ── End Game ──────────────────────────────────────────────────────────────────

function BillBlaster:_endGame()
	if not self._isRunning then return end
	self._isRunning = false

	for _, bubble in ipairs(self._activeBubbles) do
		if bubble and bubble.Parent then bubble:Destroy() end
	end
	self._activeBubbles = {}

	self:_showEndScreen()

	task.delay(3, function()
		self:_cleanup()
		if self._exitPart and self._hrp then
			self._hrp.CFrame = self._exitPart.CFrame + Vector3.new(0, 3, 0)
		end
		self._endEvent:FireServer(self._score)
	end)
end

function BillBlaster:_showEndScreen()
	local overlay = Instance.new("Frame")
	overlay.Size                   = UDim2.new(1, 0, 1, 0)
	overlay.BackgroundColor3       = Color3.fromRGB(0, 0, 0)
	overlay.BackgroundTransparency = 0.45
	overlay.BorderSizePixel        = 0
	overlay.ZIndex                 = 20
	overlay.Parent                 = self._screenGui

	local titleLabel = Instance.new("TextLabel")
	titleLabel.Size                   = UDim2.new(0, 500, 0, 80)
	titleLabel.Position               = UDim2.new(0.5, -250, 0.33, 0)
	titleLabel.BackgroundTransparency = 1
	titleLabel.TextColor3             = Color3.fromRGB(255, 220, 60)
	titleLabel.Font                   = Enum.Font.GothamBold
	titleLabel.TextSize               = 52
	titleLabel.Text                   = "Time's Up!"
	titleLabel.ZIndex                 = 21
	titleLabel.Parent                 = self._screenGui

	local finalScore = Instance.new("TextLabel")
	finalScore.Size                   = UDim2.new(0, 500, 0, 60)
	finalScore.Position               = UDim2.new(0.5, -250, 0.48, 0)
	finalScore.BackgroundTransparency = 1
	finalScore.TextColor3             = Color3.fromRGB(255, 255, 255)
	finalScore.Font                   = Enum.Font.GothamBold
	finalScore.TextSize               = 36
	finalScore.Text                   = "Final Score: " .. self._score
	finalScore.ZIndex                 = 21
	finalScore.Parent                 = self._screenGui

	local tipLabel = Instance.new("TextLabel")
	tipLabel.Size                   = UDim2.new(0, 640, 0, 50)
	tipLabel.Position               = UDim2.new(0.5, -320, 0.62, 0)
	tipLabel.BackgroundTransparency = 1
	tipLabel.TextColor3             = Color3.fromRGB(140, 255, 160)
	tipLabel.Font                   = Enum.Font.Gotham
	tipLabel.TextSize               = 20
	tipLabel.Text                   = '"Highest interest first = less money lost!"'
	tipLabel.ZIndex                 = 21
	tipLabel.Parent                 = self._screenGui
end

function BillBlaster:_cleanup()
	if self._screenGui then
		self._screenGui:Destroy()
		self._screenGui = nil
	end
	self:_unfreezePlayer()
	self:_restoreOtherPlayers()
	self:_unlockCamera()
end

return BillBlaster
