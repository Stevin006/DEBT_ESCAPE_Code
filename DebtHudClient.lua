--[[
	DebtHudClient
	LocalScript in StarterGui.DebtHud

	Listens for UpdateMoney events from the server and updates the debt display.
	- Red text while the player is in debt (balance < 0)
	- Green text once debt is cleared (balance >= 0)

	When balance first reaches >= 0: plays the Lock unlock cutscene —
	camera flies above the Lock model, the parts inside Folder fade out
	and are destroyed, then the camera returns to normal.
]]

local Players           = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService      = game:GetService("TweenService")

local player = Players.LocalPlayer
local camera = workspace.CurrentCamera
local gui    = script.Parent

local debtFrame   = gui:WaitForChild("DebtFrame")
local amountLabel = debtFrame:WaitForChild("AmountLabel")

amountLabel.TextColor3 = Color3.fromRGB(255, 80, 80)

local COLOR_DEBT  = Color3.fromRGB(255, 80,  80)   -- red while in debt
local COLOR_CLEAR = Color3.fromRGB(80,  220, 80)   -- green when escaped

local debtCleared = false   -- cutscene fires only once

-- ── Helpers ───────────────────────────────────────────────────────────────────

local function formatMoney(amount)
	local prefix    = amount < 0 and "-$" or "$"
	local abs       = math.abs(amount)
	local formatted = tostring(math.floor(abs))
	formatted = formatted:reverse():gsub("(%d%d%d)", "%1,"):reverse()
	if formatted:sub(1, 1) == "," then
		formatted = formatted:sub(2)
	end
	return prefix .. formatted
end

-- ── Lock cutscene ─────────────────────────────────────────────────────────────

local function playLockCutscene()
	local lock   = workspace:FindFirstChild("Lock")
	if not lock then return end
	local folder = lock:FindFirstChild("Folder")
	if not folder then return end

	-- Collect every BasePart inside the Folder
	local parts = {}
	for _, obj in ipairs(folder:GetChildren()) do
		if obj:IsA("BasePart") then
			table.insert(parts, obj)
		end
	end
	if #parts == 0 then return end

	-- Place camera above the Lock, looking at its centre
	local lockCF, _  = lock:GetBoundingBox()
	local lockCenter  = lockCF.Position
	local camPos      = lockCenter + Vector3.new(0, 45, 25)

	camera.CameraType = Enum.CameraType.Scriptable
	camera.CFrame     = CFrame.lookAt(camPos, lockCenter)

	-- Fade all parts out together over 2.5 s (Quad/In — gentle then accelerating)
	local FADE_TIME = 2.5
	local finished  = 0

	for _, part in ipairs(parts) do
		local t = TweenService:Create(
			part,
			TweenInfo.new(FADE_TIME, Enum.EasingStyle.Quad, Enum.EasingDirection.In),
			{ Transparency = 1 }
		)
		t.Completed:Connect(function()
			finished += 1
		end)
		t:Play()
	end

	-- Wait until every tween completes
	repeat task.wait(0.05) until finished >= #parts

	-- Destroy only the Folder inside the Lock (not the Lock model itself)
	if folder.Parent then folder:Destroy() end

	task.wait(2)

	-- Return camera to the player
	camera.CameraType = Enum.CameraType.Custom
end

-- ── Balance display ───────────────────────────────────────────────────────────

local function updateDisplay(balance)
	amountLabel.Text       = formatMoney(balance)
	amountLabel.TextColor3 = balance < 0 and COLOR_DEBT or COLOR_CLEAR

	TweenService:Create(
		amountLabel,
		TweenInfo.new(0.1, Enum.EasingStyle.Back, Enum.EasingDirection.Out),
		{ TextTransparency = 0 }
	):Play()

	-- Trigger the cutscene exactly once when debt is first cleared
	if balance >= 0 and not debtCleared then
		debtCleared = true
		task.spawn(playLockCutscene)
	end
end

-- ── Events ────────────────────────────────────────────────────────────────────

local eventsFolder = ReplicatedStorage:WaitForChild("Events")
local updateEvent  = eventsFolder:WaitForChild("UpdateMoney")

updateEvent.OnClientEvent:Connect(updateDisplay)
