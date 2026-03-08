--[[
	StartCutscene  [LocalScript — StarterPlayerScripts]
	Fires when the player clicks the Start Game button:
	  1. Wait 1 second
	  2. Anchor the character
	  3. Show cinematic black bars (top + bottom)
	  4. Play animation 92946969645636; camera tracks the player's head via CFrame.lookAt
	  5. Restore camera, remove bars, and unanchor once the animation ends
	  (Does NOT start the boss fight — button is purely a cutscene trigger now)
]]

local Players    = game:GetService("Players")
local RunService = game:GetService("RunService")

local player = Players.LocalPlayer
local camera = workspace.CurrentCamera

local ANIM_ID     = "rbxassetid://92946969645636"
local BAR_SIZE    = 0.1   -- fraction of screen height for each black bar

-- ── Cinematic bars ────────────────────────────────────────────────────────────

local function makeBars()
	local gui                = Instance.new("ScreenGui")
	gui.Name                 = "CinematicBars"
	gui.ResetOnSpawn         = false
	gui.IgnoreGuiInset       = true
	gui.DisplayOrder         = 100
	gui.Parent               = player.PlayerGui

	local top                = Instance.new("Frame")
	top.Name                 = "Top"
	top.Size                 = UDim2.new(1, 0, BAR_SIZE, 0)
	top.Position             = UDim2.new(0, 0, 0, 0)
	top.BackgroundColor3     = Color3.new(0, 0, 0)
	top.BorderSizePixel      = 0
	top.ZIndex               = 101
	top.Parent               = gui

	local bottom             = Instance.new("Frame")
	bottom.Name              = "Bottom"
	bottom.Size              = UDim2.new(1, 0, BAR_SIZE, 0)
	bottom.Position          = UDim2.new(0, 0, 1 - BAR_SIZE, 0)
	bottom.BackgroundColor3  = Color3.new(0, 0, 0)
	bottom.BorderSizePixel   = 0
	bottom.ZIndex            = 101
	bottom.Parent            = gui

	return gui
end

-- ── Main ──────────────────────────────────────────────────────────────────────

local screenGui = player.PlayerGui:WaitForChild("ScreenGui")
local button    = screenGui:WaitForChild("TextButton")

-- BindableEvent placed in PlayerGui so IntroDialogue can find it
local cutsceneDone    = Instance.new("BindableEvent")
cutsceneDone.Name     = "CutsceneDone"
cutsceneDone.Parent   = player.PlayerGui

local fired = false

button.MouseButton1Click:Connect(function()
	if fired then return end
	fired = true

	local char     = player.Character or player.CharacterAdded:Wait()
	local hrp      = char:WaitForChild("HumanoidRootPart")
	local humanoid = char:WaitForChild("Humanoid")
	local animator = humanoid:WaitForChild("Animator")
	local head     = char:WaitForChild("Head")

	task.wait(1)

	hrp.Anchored = true

	-- Cinematic bars appear
	local barsGui = makeBars()

	-- Load and play animation
	local anim       = Instance.new("Animation")
	anim.AnimationId = ANIM_ID
	local track      = animator:LoadAnimation(anim)
	track:Play()

	-- Fixed camera position — low, slightly to the side, in front of character
	local camPos = (hrp.CFrame * CFrame.new(5, 1, -9)).Position

	camera.CameraType = Enum.CameraType.Scriptable

	-- Track head every frame with CFrame.lookAt
	local conn = RunService.Heartbeat:Connect(function()
		if not head.Parent then return end
		camera.CFrame = CFrame.lookAt(camPos, head.Position)
	end)

	-- Wait for animation to finish
	track.Stopped:Wait()

	-- Clean up
	conn:Disconnect()
	hrp.Anchored      = false
	camera.CameraType = Enum.CameraType.Custom
	barsGui:Destroy()

	-- Signal IntroDialogue that the cutscene is done
	cutsceneDone:Fire()
end)
