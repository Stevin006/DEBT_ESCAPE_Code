--[[
	IntroDialogue  [LocalScript — StarterPlayerScripts]
	Runs AFTER StartCutscene finishes (waits for the CutsceneDone BindableEvent).
	Clones the Dialouge ScreenGui, fills in the player's avatar + display name,
	then plays 3 intro lines with a typewriter effect. Click/Space to advance.
]]

local Players          = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")

local player = Players.LocalPlayer

local CHAR_DELAY = 0.035

local LINES = {
	{ text = "...Hm? Where am I? This place doesn't look familiar at all..." },
	{ text = "Wait — my balance is NEGATIVE?! $10,000 in debt?! How did this even happen?!" },
	{ text = "There are challenges here... If I complete them and prove I know my finances, maybe I can escape this debt." },
}

-- ── Helpers ───────────────────────────────────────────────────────────────────

local function getLabels(frame)
	local labels = {}
	for _, child in ipairs(frame:GetChildren()) do
		if child:IsA("TextLabel") then
			table.insert(labels, child)
		end
	end
	-- Wider label = dialogue content, narrower = speaker name
	table.sort(labels, function(a, b)
		return a.Size.X.Scale > b.Size.X.Scale
	end)
	return labels[1], labels[2]   -- contentLabel, nameLabel
end

local function waitForAdvance()
	local done = false
	local conn = UserInputService.InputBegan:Connect(function(input, processed)
		if processed then return end
		if input.UserInputType == Enum.UserInputType.MouseButton1
		or input.UserInputType == Enum.UserInputType.Touch
		or input.KeyCode == Enum.KeyCode.Space
		or input.KeyCode == Enum.KeyCode.Return then
			done = true
		end
	end)
	repeat task.wait(0.05) until done
	conn:Disconnect()
end

local function typewrite(label, text)
	label.Text = ""
	for i = 1, #text do
		label.Text = string.sub(text, 1, i)
		task.wait(CHAR_DELAY)
	end
end

-- ── Main ──────────────────────────────────────────────────────────────────────

-- Wait for StartCutscene to create and fire the signal
local cutsceneDone = player.PlayerGui:WaitForChild("CutsceneDone")
cutsceneDone.Event:Wait()

-- Clone the template (disabled copy already in PlayerGui from StarterGui)
local template = player.PlayerGui:WaitForChild("Dialouge")
local gui      = template:Clone()
gui.Name       = "IntroDialogueClone"
gui.Enabled    = true
gui.Parent     = player.PlayerGui

local frame                   = gui:WaitForChild("Frame")
local contentLabel, nameLabel = getLabels(frame)

-- Fill in player avatar thumbnail
local imageLabel = frame:FindFirstChildOfClass("ImageLabel")
if imageLabel then
	local ok, thumbUrl = pcall(function()
		return Players:GetUserThumbnailAsync(
			player.UserId,
			Enum.ThumbnailType.HeadShot,
			Enum.ThumbnailSize.Size420x420
		)
	end)
	if ok then imageLabel.Image = thumbUrl end
end

-- Fill in player display name
if nameLabel then
	nameLabel.Text = player.DisplayName
end

-- Play each line
for _, line in ipairs(LINES) do
	typewrite(contentLabel, line.text)
	waitForAdvance()
	task.wait(0.1)
end

gui:Destroy()
