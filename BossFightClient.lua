--[[
	BossFightClient  [LocalScript — StarterPlayerScripts]
	Systems:
	  1.  UI building (boss HP bar, player HP bar)
	  2.  Dialogue panel + typewriter effect + screen fade/flash
	  3.  Camera — fixed at CameraPart, rotates to track player
	  4.  Idle animation — Bill sin-wave float on Heartbeat
	  5.  Blinking — two independent coroutines, one per OuterEye
	  6.  Phase transition VFX — Bill flashes, camera shakes
	  7.  Player damage system with per-source debounce
	  8.  Attack 1 — Sweep Ray
	  9.  Attack 2 — Money Bag Bombs
	  10. Attack 3 — Debt Wall
	  11. Attack loop — randomised, phase-aware
	  12. MoneyGun — raycast on click, fires BossHit to server
	  13. Player death screen (TRY AGAIN / QUIT)
	  14. Boss death / win sequence
]]

local Players           = game:GetService("Players")
local RunService        = game:GetService("RunService")
local TweenService      = game:GetService("TweenService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

-- ── References ────────────────────────────────────────────────────────────────
local player      = Players.LocalPlayer
local camera      = workspace.CurrentCamera
local finalB      = workspace:WaitForChild("FinalB")
local bill        = finalB:WaitForChild("Bill")
local floorPart   = finalB:WaitForChild("Floor")
local cameraPart  = finalB:WaitForChild("CameraPart")
local playerSpawn = finalB:WaitForChild("PlayerSpawn")

-- OuterEye MeshParts — white discs that "close" during a blink
local rightOuterEye = bill:WaitForChild("RightEye"):WaitForChild("OuterEye")
local leftOuterEye  = bill:WaitForChild("LeftEye"):WaitForChild("OuterEye")

-- Mouth Part — used as the sweep-ray origin
local mouthPart = nil
for _, c in ipairs(bill:GetChildren()) do
	if c:IsA("BasePart") and c.Name == "Mouth" then
		mouthPart = c; break
	end
end

-- ── Remote Events ────────────────────────────────────────────────────────────
local events         = ReplicatedStorage:WaitForChild("Events")
local StartBossFight = events:WaitForChild("StartBossFight")
local BossHit        = events:WaitForChild("BossHit")
local BossHPUpdate   = events:WaitForChild("BossHPUpdate")
local PhaseChange    = events:WaitForChild("PhaseChange")
local BossDefeated   = events:WaitForChild("BossDefeated")
local TryAgain       = events:WaitForChild("TryAgain")
local QuitFight      = events:WaitForChild("QuitFight")

-- ── Constants ─────────────────────────────────────────────────────────────────
local BILL_MAX_HP   = 300
local PLAYER_MAX_HP = 100
local RAY_LENGTH    = 90
local BLAST_RADIUS  = 8
local WHITE_EYE     = Color3.fromRGB(248, 248, 248)
local BLACK_EYE     = Color3.fromRGB(0, 0, 0)

-- Arena bounds for attack spawning (centred on player spawn area)
local ARENA_X      = playerSpawn.Position.X
local ARENA_Z      = playerSpawn.Position.Z
local ARENA_HALF_X = 80
local ARENA_HALF_Z = 55
local FLOOR_TOP_Y  = floorPart.Position.Y + floorPart.Size.Y / 2 + 1

-- Bill's preserved rotation (Rotation 180, 90, 0)
local BILL_BASE_ROT = CFrame.Angles(math.rad(180), math.rad(90), 0)

-- Attack pause between moves per phase
local PHASE_PAUSE = { [1] = 4.0, [2] = 2.5, [3] = 1.5 }

-- Per-phase attack parameters
local ATTACK_PARAMS = {
	[1] = { sweepCount = 1, sweepDur = 3.0, bagCount = 1, bagWarn = 1.5, wallCount = 1, wallSpeed = 55  },
	[2] = { sweepCount = 1, sweepDur = 2.0, bagCount = 2, bagWarn = 1.5, wallCount = 1, wallSpeed = 80  },
	[3] = { sweepCount = 2, sweepDur = 1.5, bagCount = 3, bagWarn = 1.0, wallCount = 2, wallSpeed = 110 },
}

-- ── State ─────────────────────────────────────────────────────────────────────
local fightActive       = false
local idleActive        = false
local blinkActive       = false
local attackActive      = false
local billBasePos       = bill.Position
local billCurrentHP     = BILL_MAX_HP
local playerHP          = PLAYER_MAX_HP
local currentPhase      = 1
local lastAttackIdx     = nil
local gunCooldown       = false
local activeAttackParts = {}
local heartbeatConn     = nil
local attackThread      = nil
local screenGui         = nil
local damageDebounce    = {}

-- ── ─────────────────────────────────────────────────────────────────────────
-- SECTION 1 — UI HELPERS & HUD
-- ─────────────────────────────────────────────────────────────────────────────

-- Generic instance builders so repeated UI code stays compact
local function makeFrame(parent, props)
	local f = Instance.new("Frame")
	for k, v in pairs(props) do f[k] = v end
	f.Parent = parent
	return f
end

local function makeLabel(parent, props)
	local l = Instance.new("TextLabel")
	for k, v in pairs(props) do l[k] = v end
	l.Parent = parent
	return l
end

local function makeButton(parent, props)
	local b = Instance.new("TextButton")
	for k, v in pairs(props) do b[k] = v end
	b.Parent = parent
	return b
end

local function buildHUD()
	local old = player.PlayerGui:FindFirstChild("BossFightUI")
	if old then old:Destroy() end

	screenGui                = Instance.new("ScreenGui")
	screenGui.Name           = "BossFightUI"
	screenGui.ResetOnSpawn   = false
	screenGui.IgnoreGuiInset = true
	screenGui.Parent         = player.PlayerGui

	-- Boss HP bar — top centre, orange
	local bossFrame = makeFrame(screenGui, {
		Name = "BossHP", Size = UDim2.new(0, 400, 0, 28),
		Position = UDim2.new(0.5, -200, 0, 14),
		BackgroundColor3 = Color3.fromRGB(15, 15, 15), BorderSizePixel = 0,
	})
	makeFrame(bossFrame, {
		Name = "Bar", Size = UDim2.new(1, 0, 1, 0),
		BackgroundColor3 = Color3.fromRGB(255, 150, 0), BorderSizePixel = 0,
	})
	makeLabel(bossFrame, {
		Name = "Label", Size = UDim2.new(1, 0, 1, 0),
		BackgroundTransparency = 1, Text = "BILL  300 / 300",
		TextColor3 = Color3.fromRGB(0, 0, 0), Font = Enum.Font.GothamBold,
		TextScaled = true, ZIndex = 2,
	})

	-- Player HP bar — bottom centre, red
	local plrFrame = makeFrame(screenGui, {
		Name = "PlayerHP", Size = UDim2.new(0, 300, 0, 22),
		Position = UDim2.new(0.5, -150, 1, -48),
		BackgroundColor3 = Color3.fromRGB(15, 15, 15), BorderSizePixel = 0,
	})
	makeFrame(plrFrame, {
		Name = "Bar", Size = UDim2.new(1, 0, 1, 0),
		BackgroundColor3 = Color3.fromRGB(210, 30, 30), BorderSizePixel = 0,
	})
	makeLabel(plrFrame, {
		Name = "Label", Size = UDim2.new(1, 0, 1, 0),
		BackgroundTransparency = 1, Text = "HP  100 / 100",
		TextColor3 = Color3.fromRGB(255, 255, 255), Font = Enum.Font.GothamBold,
		TextScaled = true, ZIndex = 2,
	})
end

local function updateBossBar(hp)
	if not screenGui then return end
	local f = screenGui:FindFirstChild("BossHP")
	if not f then return end
	TweenService:Create(f.Bar, TweenInfo.new(0.2), {
		Size = UDim2.new(math.clamp(hp / BILL_MAX_HP, 0, 1), 0, 1, 0),
	}):Play()
	f.Label.Text = "BILL  " .. hp .. " / " .. BILL_MAX_HP
end

local function updatePlayerBar(hp)
	if not screenGui then return end
	local f = screenGui:FindFirstChild("PlayerHP")
	if not f then return end
	TweenService:Create(f.Bar, TweenInfo.new(0.2), {
		Size = UDim2.new(math.clamp(hp / PLAYER_MAX_HP, 0, 1), 0, 1, 0),
	}):Play()
	f.Label.Text = "HP  " .. math.max(0, hp) .. " / " .. PLAYER_MAX_HP
end

-- ── ─────────────────────────────────────────────────────────────────────────
-- SECTION 2 — DIALOGUE & SCREEN EFFECTS
-- ─────────────────────────────────────────────────────────────────────────────

local dialoguePanel = nil   -- holds the active cloned ScreenGui

local function showDialogue()
	if dialoguePanel then dialoguePanel:Destroy() end

	-- Clone the shared Dialouge template; hide the image since Bill has no portrait
	local template   = player.PlayerGui:WaitForChild("Dialouge")
	dialoguePanel    = template:Clone()
	dialoguePanel.Name    = "BossDialogue"
	dialoguePanel.Enabled = true
	dialoguePanel.Parent  = player.PlayerGui

	local frame = dialoguePanel:WaitForChild("Frame")

	local img = frame:FindFirstChildOfClass("ImageLabel")
	if img then img.Visible = false end

	-- Set name label to "Bill" and return the wider TextLabel (dialogue content)
	local contentLabel = nil
	local nameLabel    = nil
	local best = 0
	for _, child in ipairs(frame:GetChildren()) do
		if child:IsA("TextLabel") then
			if child.Size.X.Scale > best then
				best = child.Size.X.Scale
				contentLabel = child
			else
				nameLabel = child
			end
		end
	end

	if nameLabel    then nameLabel.Text    = "Bill" end
	if contentLabel then contentLabel.Text = ""     end
	return contentLabel
end

local function hideDialogue()
	if dialoguePanel then dialoguePanel:Destroy(); dialoguePanel = nil end
end


local function typewrite(textLabel, text, charDelay)
	charDelay = charDelay or 0.05
	textLabel.Text = ""
	for i = 1, #text do
		textLabel.Text = string.sub(text, 1, i)
		task.wait(charDelay)
	end
end

local function fadeScreen(toBlack, dur)
	if not screenGui then return end
	local f = screenGui:FindFirstChild("Fade")
	if not f then
		f = makeFrame(screenGui, {
			Name = "Fade", Size = UDim2.new(1, 0, 1, 0),
			BackgroundColor3 = Color3.fromRGB(0, 0, 0),
			BorderSizePixel = 0, ZIndex = 60, BackgroundTransparency = 1,
		})
	end
	TweenService:Create(f, TweenInfo.new(dur or 1), {
		BackgroundTransparency = toBlack and 0 or 1,
	}):Play()
end

local function flashWhite(dur)
	if not screenGui then return end
	local f = makeFrame(screenGui, {
		Size = UDim2.new(1, 0, 1, 0),
		BackgroundColor3 = Color3.fromRGB(255, 255, 255),
		BorderSizePixel = 0, ZIndex = 58, BackgroundTransparency = 0,
	})
	TweenService:Create(f, TweenInfo.new(dur or 0.4), { BackgroundTransparency = 1 }):Play()
	game:GetService("Debris"):AddItem(f, dur or 0.4)
end

-- ── ─────────────────────────────────────────────────────────────────────────
-- SECTION 3 — CAMERA
-- ─────────────────────────────────────────────────────────────────────────────

local function startCameraTracking()
	camera.CameraType = Enum.CameraType.Scriptable
	if heartbeatConn then heartbeatConn:Disconnect() end
	heartbeatConn = RunService.Heartbeat:Connect(function()
		local char = player.Character
		if not char then return end
		local hrp = char:FindFirstChild("HumanoidRootPart")
		local hum = char:FindFirstChild("Humanoid")
		if not hrp then return end
		-- Skip tracking while character is dead (prevents camera floating upward)
		if hum and hum.Health <= 0 then return end
		-- Fixed position at CameraPart; rotates each frame to face the player
		camera.CameraType = Enum.CameraType.Scriptable
		camera.CFrame = CFrame.lookAt(cameraPart.Position, hrp.Position, Vector3.new(0, 1, 0))
	end)
end	

-- ── ─────────────────────────────────────────────────────────────────────────
-- SECTION 4 — IDLE ANIMATION (sin-wave float)
-- ─────────────────────────────────────────────────────────────────────────────

local function startIdleAnimation()
	idleActive = true
	task.spawn(function()
		while idleActive do
			local yOff = math.sin(tick() * 1.2) * 1.5
			bill.CFrame = CFrame.new(billBasePos + Vector3.new(0, yOff, 0)) * BILL_BASE_ROT
			RunService.Heartbeat:Wait()
		end
	end)
end

local function stopIdleAnimation()
	idleActive = false
end

-- ── ─────────────────────────────────────────────────────────────────────────
-- SECTION 5 — BLINKING (two independent coroutines)
-- ─────────────────────────────────────────────────────────────────────────────

local function startBlinking()
	blinkActive = true
	task.spawn(function()
		while blinkActive do
			task.wait(math.random(2, 5) + math.random())
			if not blinkActive then break end
			-- Both eyes close together
			local t1 = TweenService:Create(rightOuterEye, TweenInfo.new(0.1), { Color = BLACK_EYE })
			local t2 = TweenService:Create(leftOuterEye,  TweenInfo.new(0.1), { Color = BLACK_EYE })
			t1:Play(); t2:Play(); t1.Completed:Wait()
			task.wait(0.05)
			-- Both eyes open together
			local t3 = TweenService:Create(rightOuterEye, TweenInfo.new(0.1), { Color = WHITE_EYE })
			local t4 = TweenService:Create(leftOuterEye,  TweenInfo.new(0.1), { Color = WHITE_EYE })
			t3:Play(); t4:Play(); t3.Completed:Wait()
		end
	end)
end

local function stopBlinking()
	blinkActive = false
	rightOuterEye.Color = WHITE_EYE
	leftOuterEye.Color  = WHITE_EYE
end

-- ── ─────────────────────────────────────────────────────────────────────────
-- SECTION 6 — PHASE TRANSITION VFX
-- ─────────────────────────────────────────────────────────────────────────────

local function doPhaseTransition()
	-- Bill flashes white 3 times
	task.spawn(function()
		local origColor = bill.Color
		for _ = 1, 3 do
			TweenService:Create(bill, TweenInfo.new(0.1), { Color = Color3.fromRGB(255, 255, 255) }):Play()
			task.wait(0.2)
			TweenService:Create(bill, TweenInfo.new(0.1), { Color = origColor }):Play()
			task.wait(0.2)
		end
	end)
	-- Brief camera shake
	task.spawn(function()
		for _ = 1, 6 do
			camera.CFrame = camera.CFrame
				* CFrame.new((math.random() - 0.5) * 0.8, (math.random() - 0.5) * 0.8, 0)
			task.wait(0.05)
		end
	end)
end

-- ── ─────────────────────────────────────────────────────────────────────────
-- SECTION 7 — PLAYER DAMAGE
-- ─────────────────────────────────────────────────────────────────────────────

local function damagePlayer(amount, source)
	if damageDebounce[source] then return end
	damageDebounce[source] = true
	task.delay(1, function() damageDebounce[source] = nil end)

	playerHP = math.max(0, playerHP - amount)
	updatePlayerBar(playerHP)

	if playerHP <= 0 then
		task.spawn(onPlayerDeath)   -- defined below; looked up at call-time
	end
end

-- ── ─────────────────────────────────────────────────────────────────────────
-- SECTION 8 — ATTACK HELPERS
-- ─────────────────────────────────────────────────────────────────────────────

local function trackPart(p) table.insert(activeAttackParts, p) end

local function clearAttacks()
	for _, p in ipairs(activeAttackParts) do
		if p and p.Parent then p:Destroy() end
	end
	activeAttackParts = {}
end

local function randomArenaPos()
	local x = ARENA_X + (math.random() * 2 - 1) * ARENA_HALF_X
	local z = ARENA_Z + (math.random() * 2 - 1) * ARENA_HALF_Z
	return Vector3.new(x, FLOOR_TOP_Y, z)
end

-- ── ─────────────────────────────────────────────────────────────────────────
-- SECTION 9 — ATTACK 1: FLOOR LASERS
--   Warning: eyes flash red for 1 second.
--   3–4 thin neon beams span the full arena width and slide linearly across
--   the floor from Bill's side toward the player. Jump to survive.
--   Touches player = 25 damage (1-second debounce per beam).
-- ─────────────────────────────────────────────────────────────────────────────

local function doFloorLasers()
	if not (fightActive and attackActive) then return end

	-- Warning: eyes turn red for 1 s
	TweenService:Create(rightOuterEye, TweenInfo.new(0.2), { Color = Color3.fromRGB(255, 0, 0) }):Play()
	TweenService:Create(leftOuterEye,  TweenInfo.new(0.2), { Color = Color3.fromRGB(255, 0, 0) }):Play()
	task.wait(1)
	TweenService:Create(rightOuterEye, TweenInfo.new(0.1), { Color = WHITE_EYE }):Play()
	TweenService:Create(leftOuterEye,  TweenInfo.new(0.1), { Color = WHITE_EYE }):Play()
	if not (fightActive and attackActive) then return end

	local laserCount  = math.random(3, 4)
	local laserStartZ = bill.Position.Z - 8
	local laserEndZ   = playerSpawn.Position.Z - 55
	local travelTime  = math.abs(laserEndZ - laserStartZ) / 50   -- 50 studs/s, linear
	local arenaWidth  = ARENA_HALF_X * 2

	local accumulated = 0
	for i = 1, laserCount do
		local spawnAt = accumulated
		task.delay(spawnAt, function()
			if not (fightActive and attackActive) then return end

			local beam        = Instance.new("Part")
			beam.Name         = "FloorLaser"
			beam.Size         = Vector3.new(arenaWidth, 1.8, 1.2)
			beam.Material     = Enum.Material.Neon
			beam.Color        = Color3.fromRGB(255, 30, 30)
			beam.Anchored     = true
			beam.CanCollide   = true
			beam.CastShadow   = false
			beam.CFrame       = CFrame.new(ARENA_X, FLOOR_TOP_Y + 0.9, laserStartZ)
			beam.Parent       = workspace
			trackPart(beam)

			beam.Touched:Connect(function(hit)
				local char = player.Character
				if not char or not hit:IsDescendantOf(char) then return end
				damagePlayer(25, "FloorLaser_" .. i)
			end)

			local t = TweenService:Create(beam,
				TweenInfo.new(travelTime, Enum.EasingStyle.Linear),
				{ CFrame = CFrame.new(ARENA_X, FLOOR_TOP_Y + 0.9, laserEndZ) }
			)
			t:Play()
			t.Completed:Wait()
			if beam.Parent then
				beam:Destroy()
				for j, p in ipairs(activeAttackParts) do
					if p == beam then table.remove(activeAttackParts, j); break end
				end
			end
		end)
		if i < laserCount then
			accumulated = accumulated + (math.random() * 0.3 + 0.3)  -- 0.3–0.6 s stagger
		end
	end

	-- Wait for last laser to finish (max accumulated delay + travel + buffer)
	task.wait(accumulated + travelTime + 0.4)
end

-- ── ─────────────────────────────────────────────────────────────────────────
-- SECTION 10 — ATTACK 2: MONEY BAG BOMBS
--   Warning: neon red ring on floor shrinks to zero over warnDuration.
--   On impact: proximity check, 35 damage if within BLAST_RADIUS.
-- ─────────────────────────────────────────────────────────────────────────────

local function spawnOneBag(warnDuration)
	local targetPos = randomArenaPos()

	-- Bezier arc: sphere travels from above Bill down to target
	local arcStart    = bill.Position + Vector3.new(0, 12, 0)
	local arcMid      = Vector3.new(
		(arcStart.X + targetPos.X) / 2,
		math.max(arcStart.Y, targetPos.Y) + 45,   -- peak of the arc
		(arcStart.Z + targetPos.Z) / 2
	)

	local sphere          = Instance.new("Part")
	sphere.Name           = "MoneyBagSphere"
	sphere.Shape          = Enum.PartType.Ball
	sphere.Size           = Vector3.new(2.2, 2.2, 2.2)
	sphere.Material       = Enum.Material.Neon
	sphere.Color          = Color3.fromRGB(255, 200, 0)
	sphere.Anchored       = true
	sphere.CanCollide     = false
	sphere.CastShadow     = false
	sphere.Position       = arcStart
	sphere.Parent         = workspace
	trackPart(sphere)

	-- Warning ring — bigger radius, stays at full size until ball lands
	local ringRadius      = BLAST_RADIUS * 3
	local ring            = Instance.new("Part")
	ring.Name             = "BombWarning"
	ring.Shape            = Enum.PartType.Cylinder
	ring.Size             = Vector3.new(0.4, ringRadius * 2, ringRadius * 2)
	ring.Material         = Enum.Material.Neon
	ring.Color            = Color3.fromRGB(255, 30, 30)
	ring.Anchored         = true
	ring.CanCollide       = false
	ring.CastShadow       = false
	ring.CFrame           = CFrame.new(targetPos) * CFrame.Angles(0, 0, math.rad(90))
	ring.Parent           = workspace
	trackPart(ring)

	-- Animate sphere along quadratic Bezier: B(t) = (1-t)²·P0 + 2(1-t)t·P1 + t²·P2
	-- Ring stays static until sphere arrives, then collapses
	task.spawn(function()
		local startTime = tick()
		while true do
			local t = math.clamp((tick() - startTime) / warnDuration, 0, 1)
			local u = 1 - t
			sphere.Position = u*u * arcStart + 2*u*t * arcMid + t*t * targetPos
			if t >= 1 then break end
			RunService.Heartbeat:Wait()
		end

		-- Ball landed — quick ring collapse then destroy
		if ring.Parent then
			TweenService:Create(ring, TweenInfo.new(0.15), { Size = Vector3.new(0.4, 0, 0) }):Play()
			game:GetService("Debris"):AddItem(ring, 0.18)
			for i, p in ipairs(activeAttackParts) do
				if p == ring then table.remove(activeAttackParts, i); break end
			end
		end
		if sphere.Parent then
			sphere:Destroy()
			for i, p in ipairs(activeAttackParts) do
				if p == sphere then table.remove(activeAttackParts, i); break end
			end
		end
		if not (fightActive and attackActive) then return end

		local char = player.Character
		if char then
			local hrp = char:FindFirstChild("HumanoidRootPart")
			if hrp then
				-- Compare XZ distance only so floor-level targetPos vs raised HRP doesn't matter
				local dx = hrp.Position.X - targetPos.X
				local dz = hrp.Position.Z - targetPos.Z
				if math.sqrt(dx*dx + dz*dz) <= BLAST_RADIUS * 3 then
					damagePlayer(35, "MoneyBag_" .. math.floor(targetPos.X) .. "_" .. math.floor(targetPos.Z))
				end
			end
		end
	end)
end

local function doMoneyBags(_, warnDuration)
	-- Always rain 3–4 balls with a staggered delay between each spawn
	local count = math.random(3, 4)
	local accumulated = 0
	for i = 1, count do
		local spawnAt = accumulated
		task.delay(spawnAt, function()
			if fightActive and attackActive then
				spawnOneBag(warnDuration)
			end
		end)
		if i < count then
			accumulated = accumulated + (math.random() * 0.3 + 0.2)  -- 0.2–0.5 s stagger
		end
	end
	task.wait(accumulated + warnDuration + 0.3)
end

-- ── ─────────────────────────────────────────────────────────────────────────
-- SECTION 11 — ATTACK 3: DEBT WALL
--   Warning: neon green arrow on floor points toward the safe gap (2 s).
--   Wall: two red Part segments spanning the arena width with one gap.
--   Tweens from near Bill toward the camera. Touches player = 40 damage.
-- ─────────────────────────────────────────────────────────────────────────────

local function buildWallSeg(cx, width, startZ)
	local seg = Instance.new("Part")
	seg.Name       = "DebtWall"
	seg.Size       = Vector3.new(width, 12, 2)
	seg.Material   = Enum.Material.Neon
	seg.Color      = Color3.fromRGB(255, 30, 30)
	seg.Anchored   = true
	seg.CanCollide = true
	seg.CastShadow = false
	seg.CFrame     = CFrame.new(cx, FLOOR_TOP_Y + 6, startZ)
	seg.Parent     = workspace
	trackPart(seg)

	seg.Touched:Connect(function(hit)
		local char = player.Character
		if not char or not hit:IsDescendantOf(char) then return end
		damagePlayer(40, "DebtWall")
	end)

	return seg
end

local function doDebtWall(wallCount, wallSpeed)
	for w = 1, wallCount do
		if not (fightActive and attackActive) then return end

		local gapOnRight = (math.random(1, 2) == 1)
		local gapWidth   = 20
		local arenaLeft  = ARENA_X - ARENA_HALF_X
		local arenaRight = ARENA_X + ARENA_HALF_X
		-- Gap centre sits 40% of the way to either side
		local gapCenter  = gapOnRight and (ARENA_X + ARENA_HALF_X * 0.5)
		                              or  (ARENA_X - ARENA_HALF_X * 0.5)
		local gapL = gapCenter - gapWidth / 2
		local gapR = gapCenter + gapWidth / 2

		-- Arrow pointing toward the safe side
		local arrow = Instance.new("Part")
		arrow.Name       = "DebtArrow"
		arrow.Size       = Vector3.new(2, 0.3, 5)
		arrow.Material   = Enum.Material.Neon
		arrow.Color      = Color3.fromRGB(0, 255, 80)
		arrow.Anchored   = true
		arrow.CanCollide = false
		arrow.CFrame     = CFrame.new(ARENA_X, FLOOR_TOP_Y, ARENA_Z)
			* CFrame.Angles(0, gapOnRight and math.rad(90) or math.rad(-90), 0)
		arrow.Parent = workspace
		trackPart(arrow)

		task.wait(2)
		if arrow.Parent then
			arrow:Destroy()
			for i, p in ipairs(activeAttackParts) do
				if p == arrow then table.remove(activeAttackParts, i); break end
			end
		end
		if not (fightActive and attackActive) then return end

		-- Wall travels from near Bill toward the camera
		local wallStartZ = bill.Position.Z - 10
		local wallEndZ   = playerSpawn.Position.Z - 50
		local tweenTime  = math.abs(wallEndZ - wallStartZ) / wallSpeed

		local segments = {}
		local leftWidth = gapL - arenaLeft
		if leftWidth > 1 then
			table.insert(segments, buildWallSeg(arenaLeft + leftWidth / 2, leftWidth, wallStartZ))
		end
		local rightWidth = arenaRight - gapR
		if rightWidth > 1 then
			table.insert(segments, buildWallSeg(gapR + rightWidth / 2, rightWidth, wallStartZ))
		end

		local tweens = {}
		local zShift = Vector3.new(0, 0, wallEndZ - wallStartZ)
		for _, seg in ipairs(segments) do
			local t = TweenService:Create(seg,
				TweenInfo.new(tweenTime, Enum.EasingStyle.Quad, Enum.EasingDirection.In),
				{ CFrame = seg.CFrame + zShift }
			)
			t:Play()
			table.insert(tweens, t)
		end

		if #tweens > 0 then tweens[1].Completed:Wait() end

		for _, seg in ipairs(segments) do
			if seg.Parent then
				seg:Destroy()
				for i, p in ipairs(activeAttackParts) do
					if p == seg then table.remove(activeAttackParts, i); break end
				end
			end
		end

		if w < wallCount then task.wait(0.5) end
	end
end

-- ── ─────────────────────────────────────────────────────────────────────────
-- SECTION 12 — ATTACK LOOP
-- ─────────────────────────────────────────────────────────────────────────────

local function startAttackLoop()
	attackActive = true
	attackThread = task.spawn(function()
		while attackActive and fightActive do
			task.wait(PHASE_PAUSE[currentPhase] or 4)
			if not (attackActive and fightActive) then break end

			-- Random attack, never repeat the previous one
			local pool = {}
			for i = 1, 3 do
				if i ~= lastAttackIdx then table.insert(pool, i) end
			end
			local chosen = pool[math.random(#pool)]
			lastAttackIdx = chosen

			local p = ATTACK_PARAMS[currentPhase]
			if chosen == 1 then
			doFloorLasers()
			elseif chosen == 2 then
				doMoneyBags(p.bagCount, p.bagWarn)
			elseif chosen == 3 then
				doDebtWall(p.wallCount, p.wallSpeed)
			end
		end
	end)
end

local function stopAttackLoop()
	attackActive = false
	if attackThread then
		task.cancel(attackThread)
		attackThread = nil
	end
	clearAttacks()
end

-- ── ─────────────────────────────────────────────────────────────────────────
-- SECTION 13 — MONEY GUN
--   Tool.Activated → raycast from camera through mouse → hit Bill → BossHit.
--   0.3-second cooldown, Bill flashes white on confirmed hit.
-- ─────────────────────────────────────────────────────────────────────────────

local function connectMoneyGun(tool)
	tool.Activated:Connect(function()
		if gunCooldown or not fightActive then return end
		gunCooldown = true

		local mouse     = player:GetMouse()
		local origin    = camera.CFrame.Position
		local direction = (mouse.Hit.Position - origin).Unit * 500

		local params = RaycastParams.new()
		params.FilterDescendantsInstances = { player.Character }
		params.FilterType = Enum.RaycastFilterType.Exclude

		local result    = workspace:Raycast(origin, direction, params)
		local hitPos    = result and result.Position or (origin + direction)

		-- Laser beam from Handle to hit point
		local handle = tool:FindFirstChild("Handle")
		local laserStart = handle and handle.Position or origin
		local laserDist  = (hitPos - laserStart).Magnitude
		if laserDist > 0.1 then
			local laser           = Instance.new("Part")
			laser.Name            = "MoneyGunLaser"
			laser.Size            = Vector3.new(0.12, 0.12, laserDist)
			laser.Material        = Enum.Material.Neon
			laser.Color           = Color3.fromRGB(0, 255, 100)
			laser.Anchored        = true
			laser.CanCollide      = false
			laser.CastShadow      = false
			laser.CFrame          = CFrame.new((laserStart + hitPos) / 2, hitPos)
			laser.Parent          = workspace
			-- Fade out quickly
			TweenService:Create(laser, TweenInfo.new(0.12), { Transparency = 1 }):Play()
			game:GetService("Debris"):AddItem(laser, 0.14)
		end

		-- Damage Bill if hit
		if result then
			local hit = result.Instance
			if hit == bill or hit:IsDescendantOf(bill) then
				task.spawn(function()
					local orig = bill.Color
					bill.Color = Color3.fromRGB(255, 255, 255)
					task.wait(0.1)
					if bill.Parent then bill.Color = orig end
				end)
				BossHit:FireServer()
			end
		end

		task.delay(0.3, function() gunCooldown = false end)
	end)
end

local function watchForMoneyGun()
	-- Already in backpack on initial load
	local existing = player.Backpack:FindFirstChild("MoneyGun")
	if existing then connectMoneyGun(existing) end

	-- Added after TryAgain (server re-creates the tool)
	player.Backpack.ChildAdded:Connect(function(item)
		if item.Name == "MoneyGun" then connectMoneyGun(item) end
	end)
end

-- ── ─────────────────────────────────────────────────────────────────────────
-- SECTION 14 — PLAYER DEATH
-- ─────────────────────────────────────────────────────────────────────────────

function onPlayerDeath()
	if not fightActive then return end
	fightActive = false
	stopAttackLoop()

	fadeScreen(true, 1)
	task.wait(1.3)

	-- Show defeat text with auto-restart countdown; QUIT exits immediately
	local panel = makeFrame(screenGui, {
		Name = "DeathPanel", Size = UDim2.new(0, 500, 0, 220),
		Position = UDim2.new(0.5, -250, 0.5, -110),
		BackgroundColor3 = Color3.fromRGB(5, 5, 5),
		BackgroundTransparency = 0.05, BorderSizePixel = 0, ZIndex = 40,
	})
	makeLabel(panel, {
		Size = UDim2.new(1, 0, 0.40, 0),
		BackgroundTransparency = 1, Text = "DEFEATED BY BILL",
		TextColor3 = Color3.fromRGB(210, 30, 30),
		Font = Enum.Font.GothamBold, TextScaled = true, ZIndex = 41,
	})
	local subLabel = makeLabel(panel, {
		Size = UDim2.new(1, 0, 0.22, 0), Position = UDim2.new(0, 0, 0.42, 0),
		BackgroundTransparency = 1, Text = "Restarting in 3...",
		TextColor3 = Color3.fromRGB(160, 160, 160),
		Font = Enum.Font.Gotham, TextScaled = true, ZIndex = 41,
	})
	local quitBtn = makeButton(panel, {
		Size = UDim2.new(0.36, 0, 0.24, 0), Position = UDim2.new(0.32, 0, 0.72, 0),
		BackgroundColor3 = Color3.fromRGB(120, 20, 20),
		Text = "QUIT", TextColor3 = Color3.fromRGB(255, 255, 255),
		Font = Enum.Font.GothamBold, TextScaled = true, ZIndex = 41,
	})

	local quit = false
	quitBtn.MouseButton1Click:Connect(function()
		quit = true
		panel:Destroy()
		QuitFight:FireServer()
		cleanupFight()
		camera.CameraType = Enum.CameraType.Custom
	end)

	-- Countdown then auto-restart
	for i = 3, 1, -1 do
		if quit then return end
		subLabel.Text = "Restarting in " .. i .. "..."
		task.wait(1)
	end
	if quit then return end

	panel:Destroy()
	fadeScreen(false, 0.5)
	playerHP    = PLAYER_MAX_HP
	gunCooldown = false
	TryAgain:FireServer()
end

-- ── ─────────────────────────────────────────────────────────────────────────
-- SECTION 15 — BOSS DEATH / WIN SEQUENCE
-- ─────────────────────────────────────────────────────────────────────────────

local function onBossDefeated()
	fightActive = false
	stopAttackLoop()
	stopIdleAnimation()
	stopBlinking()

	-- Freeze Bill in resting pose
	bill.CFrame = CFrame.new(bill.Position) * BILL_BASE_ROT

	-- Death dialogue
	local t = showDialogue()
	task.wait(0.3)
	typewrite(t, "NOOOO... this cannot be...")
	task.wait(1.5)
	t.Text = ""
	typewrite(t, "You may have won... but debt never dies...")
	task.wait(1.5)
	hideDialogue()

	-- Camera zooms slowly into Bill's face over 5 seconds
	camera.CameraType = Enum.CameraType.Scriptable
	if heartbeatConn then heartbeatConn:Disconnect(); heartbeatConn = nil end
	TweenService:Create(camera, TweenInfo.new(5, Enum.EasingStyle.Quad, Enum.EasingDirection.InOut), {
		CFrame = CFrame.lookAt(
			bill.Position + Vector3.new(0, 6, -25),
			bill.Position + Vector3.new(0, 4, 0)
		),
	}):Play()

	-- Eyes flicker black/white during the zoom
	task.spawn(function()
		local endTime = tick() + 5
		while tick() < endTime do
			rightOuterEye.Color = BLACK_EYE
			leftOuterEye.Color  = BLACK_EYE
			task.wait(0.08)
			rightOuterEye.Color = WHITE_EYE
			leftOuterEye.Color  = WHITE_EYE
			task.wait(0.08)
		end
	end)

	task.wait(5)
	flashWhite(0.5)
	task.wait(0.25)
	print("VFX: Bill explosion")
	if bill.Parent then bill:Destroy() end

	fadeScreen(true, 1.5)
	task.wait(2)

	-- Win screen
	local winPanel = makeFrame(screenGui, {
		Name = "WinPanel", Size = UDim2.new(0, 560, 0, 280),
		Position = UDim2.new(0.5, -280, 0.5, -140),
		BackgroundColor3 = Color3.fromRGB(5, 5, 5),
		BackgroundTransparency = 0.05, BorderSizePixel = 0, ZIndex = 40,
	})
	makeLabel(winPanel, {
		Size = UDim2.new(1, 0, 0.35, 0),
		BackgroundTransparency = 1, Text = "DEBT ESCAPED",
		TextColor3 = Color3.fromRGB(0, 220, 80),
		Font = Enum.Font.GothamBold, TextScaled = true, ZIndex = 41,
	})
	makeLabel(winPanel, {
		Size = UDim2.new(1, 0, 0.22, 0), Position = UDim2.new(0, 0, 0.37, 0),
		BackgroundTransparency = 1, Text = "You have broken free from Bill's grip.",
		TextColor3 = Color3.fromRGB(160, 160, 160),
		Font = Enum.Font.Gotham, TextScaled = true, ZIndex = 41,
	})
	local retBtn = makeButton(winPanel, {
		Size = UDim2.new(0.5, 0, 0.22, 0), Position = UDim2.new(0.25, 0, 0.72, 0),
		BackgroundColor3 = Color3.fromRGB(0, 160, 50),
		Text = "RETURN TO WORLD", TextColor3 = Color3.fromRGB(255, 255, 255),
		Font = Enum.Font.GothamBold, TextScaled = true, ZIndex = 41,
	})
	retBtn.MouseButton1Click:Connect(function()
		winPanel:Destroy()
		QuitFight:FireServer()
		cleanupFight()
		camera.CameraType = Enum.CameraType.Custom
	end)

	fadeScreen(false, 1)
end

-- ── ─────────────────────────────────────────────────────────────────────────
-- SECTION 16 — CLEANUP
-- ─────────────────────────────────────────────────────────────────────────────

function cleanupFight()
	fightActive   = false
	attackActive  = false
	idleActive    = false
	blinkActive   = false
	clearAttacks()
	if heartbeatConn then heartbeatConn:Disconnect(); heartbeatConn = nil end
	if screenGui and screenGui.Parent then screenGui:Destroy(); screenGui = nil end
end

-- ── ─────────────────────────────────────────────────────────────────────────
-- SECTION 17 — OPENING SEQUENCE & START HANDLER
-- ─────────────────────────────────────────────────────────────────────────────

local function runFight()
	-- Reset all state for a clean run
	playerHP       = PLAYER_MAX_HP
	billCurrentHP  = BILL_MAX_HP
	currentPhase   = 1
	lastAttackIdx  = nil
	gunCooldown    = false
	billBasePos    = bill.Position
	damageDebounce = {}

	buildHUD()
	updateBossBar(billCurrentHP)
	updatePlayerBar(playerHP)

	-- Opening: camera faces Bill directly for the dialogue
	camera.CameraType = Enum.CameraType.Scriptable
	camera.CFrame = CFrame.lookAt(cameraPart.Position, bill.Position, Vector3.new(0, 1, 0))

	local t = showDialogue()
	task.wait(0.4)
	typewrite(t, "You thought this was the end...")
	task.wait(1.5)
	t.Text = ""
	typewrite(t, "You will NEVER escape me!")
	task.wait(1)
	hideDialogue()

	-- Fight begins: camera tracks player from CameraPart
	fightActive = true
	startCameraTracking()
	startIdleAnimation()
	startBlinking()
	startAttackLoop()
end

-- ── Remote Event Listeners ────────────────────────────────────────────────────

StartBossFight.OnClientEvent:Connect(function()
	-- Tear down any in-progress fight before restarting
	if heartbeatConn then heartbeatConn:Disconnect(); heartbeatConn = nil end
	stopAttackLoop()
	clearAttacks()
	task.spawn(runFight)
end)

BossHPUpdate.OnClientEvent:Connect(function(hp, _, phase)
	billCurrentHP = hp
	currentPhase  = phase
	updateBossBar(hp)
end)

PhaseChange.OnClientEvent:Connect(function(newPhase)
	currentPhase = newPhase
	doPhaseTransition()
end)

BossDefeated.OnClientEvent:Connect(function()
	task.spawn(onBossDefeated)
end)

-- Set up MoneyGun listening on script load; persists across TryAgain cycles
watchForMoneyGun()
