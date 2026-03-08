--[[
	BudgetFactory
	ModuleScript in ReplicatedStorage.Modules

	OOP client class for the "Budget Factory" minigame (DEBT//ESCAPE).
	Teaches the 50/30/20 budgeting rule through a conveyor-belt catching game.

	USAGE (in your own LocalScript):
	──────────────────────────────────────────────────────────────────────
	    local BudgetFactory = require(game.ReplicatedStorage.Modules.BudgetFactory)
	    local startEvent    = game.ReplicatedStorage:WaitForChild("StartBudgetFactory")

	    local factory = BudgetFactory.new()

	    startEvent.OnClientEvent:Connect(function()
	        factory:setup()
	    end)
	──────────────────────────────────────────────────────────────────────

	ALL POSITIONS are derived from live FactoryGame part CFrames in new().
	Moving or rotating the model in Studio requires no code changes.

	CAMERA:
	  Place/orient the "CameraPart" Part inside FactoryGame however you like.
	  The camera will be locked to its exact CFrame during play.

	PLAYER POSITIONS:
	  Anchored at each belt's catch end, facing down the belt toward incoming items.
	  ← / → arrow keys teleport between the three positions.

	BELT SCHEDULE:
	  Converyor1  position 2  Needs   (blue)   active from t=0
	  Converyor2  position 1  Wants   (red)    active from t=20s
	  Converyor3  position 3  Savings (green)  active from t=40s

	CONTROLS:
	  ← / →       move between catch positions
	  1 / 2 / 3   select Wants / Needs / Savings bucket
	  (all other locomotion disabled: WalkSpeed=0, JumpHeight=0, HRP anchored)
]]

local Players           = game:GetService("Players")
local UserInputService  = game:GetService("UserInputService")
local TweenService      = game:GetService("TweenService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Debris            = game:GetService("Debris")

math.randomseed(tick())

-- ── Non-positional constants ──────────────────────────────────────────────────

local GAME_DURATION   = 60
local ITEM_HALF_SIZE  = 0.5   -- item part half-height, added above belt surface
local CHAR_HIP_HEIGHT = 2.5   -- HumanoidRootPart height above floor for R15
local PLAYER_X_OFFSET = 1.5   -- studs past belt catch-end where player stands
local EXIT_X_OFFSET   = 8     -- studs before belt spawn-end for exit teleport

local BELT_SCHEDULE = {
	{ converyor = "Converyor1", category = "Needs",   itemFolder = "Needs",   itemName = "needItem",    position = 2, startsAtTime = 0  },
	{ converyor = "Converyor2", category = "Wants",   itemFolder = "Wants",   itemName = "WantItem",    position = 1, startsAtTime = 20 },
	{ converyor = "Converyor3", category = "Savings", itemFolder = "Savings", itemName = "SavingsItem", position = 3, startsAtTime = 40 },
}

local PHASES = {
	{ maxTime = 20, minInterval = 6, maxInterval = 9, tweenDuration = 5   },  -- 0–20 s  easy
	{ maxTime = 40, minInterval = 4, maxInterval = 7, tweenDuration = 4   },  -- 20–40 s moderate
	{ maxTime = 60, minInterval = 3, maxInterval = 5, tweenDuration = 3   },  -- 40–60 s challenging
}

local ITEM_NAMES = {
	Needs   = { "Rent", "Groceries", "Electric Bill", "Medicine", "Phone Bill", "Internet" },
	Wants   = { "Netflix", "Sneakers", "Coffee", "Concert Ticket", "Video Games", "Takeout" },
	Savings = { "Emergency Fund", "Investment", "Retirement", "Rainy Day", "Stocks" },
}

local BUCKET_COLORS = {
	Needs   = BrickColor.new("Really red"),
	Wants   = BrickColor.new("Electric blue"),
	Savings = BrickColor.new("Lime green"),
}

-- ── Geometry helper ───────────────────────────────────────────────────────────

-- Derives all belt geometry from the part's live CFrame.
-- Works regardless of where/how the model is placed in the world.
local function computeBeltGeometry(part)
	local cf         = part.CFrame
	local size       = part.Size
	local halfLength = size.Z / 2
	local halfHeight = size.Y / 2

	-- The belt's length axis is its local +Z direction in world space.
	-- (LookVector = local -Z, so negate it)
	local beltDir = -cf.LookVector

	local endA = cf.Position + beltDir * halfLength
	local endB = cf.Position - beltDir * halfLength

	-- Items travel in +beltDir; pick the end with the lower projection as startPos
	local startPos, endPos
	if endA:Dot(beltDir) < endB:Dot(beltDir) then
		startPos = endA ; endPos = endB
	else
		startPos = endB ; endPos = endA
	end

	return {
		startPos  = startPos,
		endPos    = endPos,
		topY      = cf.Position.Y + halfHeight,
		floorY    = cf.Position.Y - halfHeight,
		centerZ   = cf.Position.Z,
		beltDir   = beltDir,
	}
end

-- ── Class ─────────────────────────────────────────────────────────────────────

local BudgetFactory = {}
BudgetFactory.__index = BudgetFactory

function BudgetFactory.new()
	local self        = setmetatable({}, BudgetFactory)
	local player      = Players.LocalPlayer
	local factoryGame = workspace:WaitForChild("FactoryGame")

	self._player      = player
	self._factoryGame = factoryGame
	self._endEvent    = ReplicatedStorage:WaitForChild("BudgetFactoryEnded")

	-- Camera reference part — position and orient this Part in Studio to taste.
	-- The camera will lock to its exact CFrame during play.
	self._cameraPart  = factoryGame:WaitForChild("CameraPart")

	-- ── Resolve belt geometry from live part CFrames ──────────────────────────

	self._belts          = {}
	local geoByPosition  = {}
	local modelItems     = factoryGame:WaitForChild("Items")

	for _, sched in ipairs(BELT_SCHEDULE) do
		local part         = factoryGame:WaitForChild(sched.converyor)
		local geo          = computeBeltGeometry(part)
		local playerY      = geo.floorY + CHAR_HIP_HEIGHT
		local itemTemplate = modelItems
			:WaitForChild(sched.itemFolder)
			:WaitForChild(sched.itemName)

		local belt = {
			part         = part,
			category     = sched.category,
			itemTemplate = itemTemplate,
			position     = sched.position,
			startsAtTime = sched.startsAtTime,
			spawnPos     = Vector3.new(geo.startPos.X, geo.topY + ITEM_HALF_SIZE, geo.startPos.Z),
			catchPos     = Vector3.new(geo.endPos.X,   geo.topY + ITEM_HALF_SIZE, geo.endPos.Z),
			playerY      = playerY,
			centerZ      = geo.centerZ,
			geo          = geo,
		}

		table.insert(self._belts, belt)
		geoByPosition[sched.position] = { belt = belt, geo = geo }
	end

	-- Player CFrames: anchored at catch end, facing down the belt toward incoming items
	-- CFrame.lookAt(standPos, lookAtPos) points the character's front toward the belt start
	self._playerPositions = {}
	for pos, data in pairs(geoByPosition) do
		local geo     = data.geo
		local belt    = data.belt
		local standBase = geo.endPos + geo.beltDir * PLAYER_X_OFFSET
		local standPos  = Vector3.new(standBase.X, belt.playerY, standBase.Z)
		-- Face toward the spawn end (items come from that direction)
		local lookTarget = Vector3.new(geo.startPos.X, belt.playerY, geo.startPos.Z)
		self._playerPositions[pos] = CFrame.lookAt(standPos, lookTarget)
	end

	-- Exit CFrame: just outside the factory at the spawn end, along the belt direction
	local refGeo   = self._belts[1].geo
	local exitBase = refGeo.startPos - refGeo.beltDir * EXIT_X_OFFSET
	self._exitCFrame = CFrame.new(
		exitBase.X,
		refGeo.floorY + CHAR_HIP_HEIGHT,
		exitBase.Z
	)

	-- ── Game state ────────────────────────────────────────────────────────────
	self._gameActive      = false
	self._currentPos      = 2
	self._currentBucket   = nil
	self._score           = 0
	self._activeItems     = {}
	self._connections     = {}
	self._screenGui       = nil
	self._bucketPart      = nil
	self._startTick       = 0
	self._prevWalkSpeed   = 16
	self._prevJumpHeight  = 16
	self._prevAnchored    = false

	return self
end

-- ── Public API ────────────────────────────────────────────────────────────────

function BudgetFactory:setup()
	if self._gameActive then return end

	local character = self._player.Character
	if not character then return end
	local hrp      = character:FindFirstChild("HumanoidRootPart")
	local humanoid = character:FindFirstChild("Humanoid")
	if not hrp or not humanoid then return end

	self._gameActive    = true
	self._score         = 0
	self._currentPos    = 2
	self._currentBucket = nil
	self._activeItems   = {}
	self._connections   = {}
	self._startTick     = tick()

	-- Freeze all locomotion: WalkSpeed, JumpHeight, and anchor the root part.
	-- Anchoring prevents physics from moving the player between our teleports.
	self._prevWalkSpeed  = humanoid.WalkSpeed
	self._prevJumpHeight = humanoid.JumpHeight
	self._prevAnchored   = hrp.Anchored
	humanoid.WalkSpeed   = 0
	humanoid.JumpHeight  = 0
	hrp.Anchored         = true

	-- Hide all OTHER players' characters for the duration of the minigame.
	-- The local player's character is never touched.
	self:_setAllPlayersVisible(false)

	-- If a new player joins mid-game, hide their character immediately
	local joinConn = Players.PlayerAdded:Connect(function(plr)
		if not self._gameActive then return end
		local char = plr.Character or plr.CharacterAdded:Wait()
		if not char then return end
		for _, part in ipairs(char:GetDescendants()) do
			if part:IsA("BasePart") then
				part.LocalTransparencyModifier = 1
			end
		end
	end)
	table.insert(self._connections, joinConn)

	-- If an existing player respawns mid-game, hide their new character too
	for _, plr in ipairs(Players:GetPlayers()) do
		if plr == self._player then continue end
		local respawnConn = plr.CharacterAdded:Connect(function(char)
			if not self._gameActive then return end
			for _, part in ipairs(char:GetDescendants()) do
				if part:IsA("BasePart") then
					part.LocalTransparencyModifier = 1
				end
			end
		end)
		table.insert(self._connections, respawnConn)
	end
	-- Guard: clean up gracefully if character is removed mid-game
	local charConn = character.AncestryChanged:Connect(function(_, parent)
		if not parent and self._gameActive then
			self:_cleanup(nil)
		end
	end)
	table.insert(self._connections, charConn)

	-- Teleport to starting position (Converyor1 / Needs, position 2), facing belt
	hrp.CFrame = self._playerPositions[self._currentPos]

	-- Lock camera to CameraPart's CFrame
	self:_lockCamera()

	self:_buildHUD()
	self:_updateBucketUI()
	self:_updatePosUI()
	self:_setupInput()

	for _, belt in ipairs(self._belts) do
		task.spawn(function() self:_beltLoop(belt) end)
	end
	task.spawn(function() self:_timerLoop() end)
end

-- ── Private: timing ───────────────────────────────────────────────────────────

function BudgetFactory:_getElapsed()
	return tick() - self._startTick
end

function BudgetFactory:_getPhase()
	local elapsed = self:_getElapsed()
	for _, phase in ipairs(PHASES) do
		if elapsed < phase.maxTime then return phase end
	end
	return PHASES[#PHASES]
end

-- ── Private: camera ───────────────────────────────────────────────────────────

function BudgetFactory:_lockCamera()
	local camera      = workspace.CurrentCamera
	camera.CameraType = Enum.CameraType.Scriptable
	-- Use the exact CFrame of CameraPart — move/rotate it in Studio to adjust the view
	camera.CFrame     = self._cameraPart.CFrame
end

function BudgetFactory:_restoreCamera()
	local camera       = workspace.CurrentCamera
	camera.CameraType  = Enum.CameraType.Custom
	camera.FieldOfView = 70
	local char = self._player.Character
	if char then
		local hum = char:FindFirstChild("Humanoid")
		if hum then camera.CameraSubject = hum end
	end
end

-- ── Private: character visibility ─────────────────────────────────────────────

-- Hides or shows all player characters on this client using LocalTransparencyModifier.
-- This is purely client-side and does not replicate to other players.
function BudgetFactory:_setAllPlayersVisible(visible)
	local modifier = visible and 0 or 1
	for _, plr in ipairs(Players:GetPlayers()) do
		if plr == self._player then continue end  -- never affect the local player
		local char = plr.Character
		if not char then continue end             -- player may have left or not spawned yet
		for _, part in ipairs(char:GetDescendants()) do
			if part:IsA("BasePart") then
				part.LocalTransparencyModifier = modifier
			end
		end
	end
end
-- ── Private: bucket ───────────────────────────────────────────────────────────

function BudgetFactory:_setBucket(category)
	if self._bucketPart then
		self._bucketPart:Destroy()
		self._bucketPart = nil
	end
	self._currentBucket = category
	if not category then return end

	local character = self._player.Character
	if not character then return end
	local rightHand = character:FindFirstChild("RightHand")
	if not rightHand then return end

	local bucket      = Instance.new("Part")
	bucket.Name       = "BucketVisual"
	bucket.BrickColor = BUCKET_COLORS[category]
	bucket.Material   = Enum.Material.SmoothPlastic
	bucket.Size       = Vector3.new(1.2, 1.2, 1.2)
	bucket.CanCollide = false
	bucket.Anchored   = false
	bucket.CastShadow = false
	bucket.Parent     = character

	local weld    = Instance.new("Weld")
	weld.Part0    = rightHand
	weld.Part1    = bucket
	weld.C0       = CFrame.new(0, -1.2, 0)
	weld.Parent   = bucket

	self._bucketPart = bucket
end

-- ── Private: HUD ──────────────────────────────────────────────────────────────

function BudgetFactory:_buildHUD()
	local gui           = Instance.new("ScreenGui")
	gui.Name            = "BudgetFactoryHUD"
	gui.ResetOnSpawn    = false

	local frame                   = Instance.new("Frame")
	frame.Name                    = "HUD"
	frame.Size                    = UDim2.new(0, 270, 0, 200)
	frame.Position                = UDim2.new(0, 14, 0, 14)
	frame.BackgroundColor3        = Color3.fromRGB(8, 8, 8)
	frame.BackgroundTransparency  = 0.12
	frame.BorderSizePixel         = 0
	frame.Parent                  = gui

	local corner          = Instance.new("UICorner")
	corner.CornerRadius   = UDim.new(0, 8)
	corner.Parent         = frame

	local pad             = Instance.new("UIPadding")
	pad.PaddingLeft       = UDim.new(0, 12)
	pad.PaddingRight      = UDim.new(0, 12)
	pad.PaddingTop        = UDim.new(0, 10)
	pad.PaddingBottom     = UDim.new(0, 10)
	pad.Parent            = frame

	local layout          = Instance.new("UIListLayout")
	layout.SortOrder      = Enum.SortOrder.LayoutOrder
	layout.Padding        = UDim.new(0, 4)
	layout.Parent         = frame

	local function row(name, text, order)
		local lbl                  = Instance.new("TextLabel")
		lbl.Name                   = name
		lbl.Size                   = UDim2.new(1, 0, 0, 34)
		lbl.BackgroundTransparency = 1
		lbl.Text                   = text
		lbl.TextColor3             = Color3.fromRGB(0, 220, 80)
		lbl.TextScaled             = true
		lbl.Font                   = Enum.Font.GothamBold
		lbl.TextXAlignment         = Enum.TextXAlignment.Left
		lbl.LayoutOrder            = order
		lbl.Parent                 = frame
	end

	row("Title",    "BUDGET FACTORY",      1)
	row("Timer",    "TIME: 60",            2)
	row("Score",    "SCORE: 0",            3)
	row("Bucket",   "BUCKET: None",        4)
	row("Position", "POS: Center (Needs)", 5)

	gui.Parent      = self._player.PlayerGui
	self._screenGui = gui
end

function BudgetFactory:_updateTimerUI(remaining)
	if not self._screenGui then return end
	local lbl = self._screenGui.HUD:FindFirstChild("Timer")
	if lbl then lbl.Text = "TIME: " .. math.ceil(remaining) end
end

function BudgetFactory:_updateScoreUI()
	if not self._screenGui then return end
	local lbl = self._screenGui.HUD:FindFirstChild("Score")
	if lbl then lbl.Text = "SCORE: " .. self._score end
end

function BudgetFactory:_updateBucketUI()
	if not self._screenGui then return end
	local lbl = self._screenGui.HUD:FindFirstChild("Bucket")
	if not lbl then return end
	if self._currentBucket then
		local colorMap = {
			Needs   = Color3.fromRGB(255,  9,   9),
			Wants   = Color3.fromRGB(9,  137, 207),
			Savings = Color3.fromRGB(0,  255,  0),
		}
		lbl.Text       = "BUCKET: " .. self._currentBucket
		lbl.TextColor3 = colorMap[self._currentBucket]
	else
		lbl.Text       = "BUCKET: None"
		lbl.TextColor3 = Color3.fromRGB(0, 220, 80)
	end
end

function BudgetFactory:_updatePosUI()
	if not self._screenGui then return end
	local lbl    = self._screenGui.HUD:FindFirstChild("Position")
	local labels = { "Left (Wants)", "Center (Needs)", "Right (Savings)" }
	if lbl then lbl.Text = "POS: " .. (labels[self._currentPos] or "?") end
end

-- ── Private: floating +100 text ───────────────────────────────────────────────

function BudgetFactory:_showFloatingText(worldPos)
	local anchor        = Instance.new("Part")
	anchor.Anchored     = true
	anchor.Transparency = 1
	anchor.CanCollide   = false
	anchor.Size         = Vector3.new(1, 1, 1)
	anchor.Position     = worldPos + Vector3.new(0, 2, 0)
	anchor.Parent       = workspace

	local billboard       = Instance.new("BillboardGui")
	billboard.Size        = UDim2.new(0, 100, 0, 50)
	billboard.AlwaysOnTop = true
	billboard.Adornee     = anchor
	billboard.Parent      = anchor

	local lbl                  = Instance.new("TextLabel")
	lbl.Size                   = UDim2.new(1, 0, 1, 0)
	lbl.BackgroundTransparency = 1
	lbl.Text                   = "+100"
	lbl.TextColor3             = Color3.fromRGB(0, 255, 80)
	lbl.TextScaled             = true
	lbl.Font                   = Enum.Font.GothamBold
	lbl.Parent                 = billboard

	Debris:AddItem(anchor, 2)
end

-- ── Private: item spawning ────────────────────────────────────────────────────

function BudgetFactory:_spawnItem(belt, tweenDuration)
	if not self._gameActive then return end

	-- Use the item template resolved from FactoryGame.Items in new()
	local template = belt.itemTemplate
	if not template then return end

	local namePool = ITEM_NAMES[belt.category]
	local itemName = namePool[math.random(1, #namePool)]

	local item        = template:Clone()
	item.Name         = itemName
	item.Anchored     = true
	item.CanCollide   = false
	item.Position     = belt.spawnPos
	item.Parent       = workspace

	local billboard       = Instance.new("BillboardGui")
	billboard.Name        = "ItemLabel"
	billboard.Size        = UDim2.new(0, 140, 0, 44)
	billboard.StudsOffset = Vector3.new(0, 1.5, 0)
	billboard.AlwaysOnTop = false
	billboard.Parent      = item

	local bg                   = Instance.new("Frame")
	bg.Size                    = UDim2.new(1, 0, 1, 0)
	bg.BackgroundColor3        = Color3.fromRGB(0, 0, 0)
	bg.BackgroundTransparency  = 0.35
	bg.BorderSizePixel         = 0
	bg.Parent                  = billboard

	local lbl                  = Instance.new("TextLabel")
	lbl.Size                   = UDim2.new(1, 0, 1, 0)
	lbl.BackgroundTransparency = 1
	lbl.Text                   = itemName
	lbl.TextColor3             = Color3.fromRGB(255, 255, 255)
	lbl.TextScaled             = true
	lbl.Font                   = Enum.Font.Gotham
	lbl.Parent                 = bg

	local entry = { part = item, tween = nil, active = true }
	table.insert(self._activeItems, entry)

	local tweenInfo = TweenInfo.new(tweenDuration, Enum.EasingStyle.Linear)
	local tween     = TweenService:Create(item, tweenInfo, { Position = belt.catchPos })
	entry.tween     = tween

	tween.Completed:Connect(function(state)
		if not entry.active then return end
		if state ~= Enum.PlaybackState.Completed then return end

		local caught = false
		local char = self._player.Character
		if char then
			local hrp = char:FindFirstChild("HumanoidRootPart")
			if hrp then
				local onThisBelt = (self._currentPos == belt.position)
				caught = onThisBelt and (self._currentBucket == belt.category)
			end
		end

		if caught then
			print("VFX: Caught " .. itemName)
			self._score = self._score + 200
			self:_showFloatingText(item.Position)
			self:_updateScoreUI()
		else
			print("VFX: Missed " .. itemName)
		end

		entry.active = false
		item:Destroy()
		for i, e in ipairs(self._activeItems) do
			if e == entry then table.remove(self._activeItems, i) break end
		end
	end)

	tween:Play()
end

-- ── Private: belt loop ────────────────────────────────────────────────────────

function BudgetFactory:_beltLoop(belt)
	while self._gameActive and self:_getElapsed() < belt.startsAtTime do
		task.wait(0.25)
	end
	if not self._gameActive then return end

	task.wait(math.random() * 2)  -- random initial offset to desync parallel belts

	while self._gameActive do
		local phase    = self:_getPhase()
		local interval = phase.minInterval
			+ math.random() * (phase.maxInterval - phase.minInterval)

		task.spawn(function() self:_spawnItem(belt, phase.tweenDuration) end)
		task.wait(interval)
	end
end

-- ── Private: input ────────────────────────────────────────────────────────────

function BudgetFactory:_setupInput()
	local conn = UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if gameProcessed or not self._gameActive then return end

		local key = input.KeyCode

		if key == Enum.KeyCode.Left then
			if self._currentPos < 3 then
				self._currentPos = self._currentPos + 1
				local char = self._player.Character
				if char then
					local hrp = char:FindFirstChild("HumanoidRootPart")
					if hrp then
						hrp.Anchored = true
						hrp.CFrame   = self._playerPositions[self._currentPos]
					end
				end
				self:_updatePosUI()
			end

		elseif key == Enum.KeyCode.Right then
			if self._currentPos > 1 then
				self._currentPos = self._currentPos - 1
				local char = self._player.Character
				if char then
					local hrp = char:FindFirstChild("HumanoidRootPart")
					if hrp then
						hrp.Anchored = true
						hrp.CFrame   = self._playerPositions[self._currentPos]
					end
				end
				self:_updatePosUI()
			end

		elseif key == Enum.KeyCode.One   then self:_setBucket("Wants")   self:_updateBucketUI()
		elseif key == Enum.KeyCode.Two   then self:_setBucket("Needs")   self:_updateBucketUI()
		elseif key == Enum.KeyCode.Three then self:_setBucket("Savings") self:_updateBucketUI()
		end
	end)

	table.insert(self._connections, conn)
end

-- ── Private: win screen ───────────────────────────────────────────────────────

function BudgetFactory:_showWinScreen(finalScore)
	for _, entry in ipairs(self._activeItems) do
		if entry.tween then entry.tween:Pause() end
	end

	local gui           = Instance.new("ScreenGui")
	gui.Name            = "BudgetFactoryWin"
	gui.ResetOnSpawn    = false

	local frame                   = Instance.new("Frame")
	frame.Size                    = UDim2.new(0, 440, 0, 230)
	frame.Position                = UDim2.new(0.5, -220, 0.5, -115)
	frame.BackgroundColor3        = Color3.fromRGB(8, 8, 8)
	frame.BackgroundTransparency  = 0.05
	frame.BorderSizePixel         = 0
	frame.Parent                  = gui

	local corner          = Instance.new("UICorner")
	corner.CornerRadius   = UDim.new(0, 12)
	corner.Parent         = frame

	local title                   = Instance.new("TextLabel")
	title.Size                    = UDim2.new(1, 0, 0.5, 0)
	title.BackgroundTransparency  = 1
	title.Text                    = "FACTORY CLEARED"
	title.TextColor3              = Color3.fromRGB(0, 220, 80)
	title.TextScaled              = true
	title.Font                    = Enum.Font.GothamBold
	title.Parent                  = frame

	local scoreLabel                  = Instance.new("TextLabel")
	scoreLabel.Size                   = UDim2.new(1, 0, 0.5, 0)
	scoreLabel.Position               = UDim2.new(0, 0, 0.5, 0)
	scoreLabel.BackgroundTransparency = 1
	scoreLabel.Text                   = "FINAL SCORE: " .. finalScore
	scoreLabel.TextColor3             = Color3.fromRGB(0, 220, 80)
	scoreLabel.TextScaled             = true
	scoreLabel.Font                   = Enum.Font.Gotham
	scoreLabel.Parent                 = frame

	gui.Parent = self._player.PlayerGui
	return gui
end

-- ── Private: cleanup ──────────────────────────────────────────────────────────

function BudgetFactory:_cleanup(character)
	self._gameActive = false

	for _, conn in ipairs(self._connections) do conn:Disconnect() end
	self._connections = {}

	for _, entry in ipairs(self._activeItems) do
		if entry.tween then entry.tween:Cancel() end
		if entry.part and entry.part.Parent then entry.part:Destroy() end
	end
	self._activeItems = {}

	self:_setBucket(nil)

	if self._screenGui then
		self._screenGui:Destroy()
		self._screenGui = nil
	end

	-- Restore humanoid locomotion and unanchor the root part
	local char = character or self._player.Character
	if char then
		local hum = char:FindFirstChild("Humanoid")
		local hrp = char:FindFirstChild("HumanoidRootPart")
		if hum then
			hum.WalkSpeed  = self._prevWalkSpeed
			hum.JumpHeight = self._prevJumpHeight
		end
		if hrp then
			hrp.Anchored = self._prevAnchored
		end
	end

	self:_setAllPlayersVisible(true)
	self:_restoreCamera()
end

-- ── Private: timer / game-over ────────────────────────────────────────────────

function BudgetFactory:_timerLoop()
	while self._gameActive do
		local remaining = GAME_DURATION - self:_getElapsed()
		if remaining <= 0 then break end
		self:_updateTimerUI(remaining)
		task.wait(0.1)
	end

	if not self._gameActive then return end

	self._gameActive = false

	for _, conn in ipairs(self._connections) do conn:Disconnect() end
	self._connections = {}

	self:_updateTimerUI(0)

	local finalScore = self._score
	local winGui     = self:_showWinScreen(finalScore)

	task.wait(3)

	winGui:Destroy()

	local char = self._player.Character
	self:_cleanup(char)

	-- Teleport to exit: prefer a Part named "Exit" inside FactoryGame,
	-- otherwise use the computed position just outside the factory entrance
	if char then
		local hrp = char:FindFirstChild("HumanoidRootPart")
		if hrp then
			local exitPart = self._factoryGame:FindFirstChild("Exit")
			hrp.CFrame = exitPart
				and exitPart.CFrame + Vector3.new(0, 3, 0)
				or  self._exitCFrame
		end
	end

	self._endEvent:FireServer(self._score)
end

return BudgetFactory
