-- Disables the button on click. StartCutscene (StarterPlayerScripts) handles
-- the actual animation, camera, and server event firing.
local fired = false
local startButton = script.Parent

local blurInstance  = Instance.new("BlurEffect")
blurInstance.Size   = 50
blurInstance.Parent = game.Lighting

script.Parent.Parent.Parent.DebtHud.Enabled = false

startButton.MouseButton1Click:Connect(function()
	if fired then return end
	fired = true
	startButton.Active = false
	startButton.Text = "Starting..."
	task.wait(0.75)
	script.Parent.Parent.Parent.DebtHud.Enabled = true
	blurInstance:Destroy()
	script.Parent.Parent.ImageLabel:Destroy()
	script.Parent.Parent.TextButton:Destroy()
end)
