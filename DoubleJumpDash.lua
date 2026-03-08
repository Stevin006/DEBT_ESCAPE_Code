--[[
	DoubleJump  [LocalScript — StarterPlayerScripts]
	Allows one extra jump when the player is airborne (FloorMaterial == Air).
]]

local Players          = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")

local player = Players.LocalPlayer

local DOUBLE_JUMP_Y = 50  -- upward velocity for the second jump

local hasDoubleJumped = false
local humanoid        = nil
local hrp             = nil

local function setup(char)
	humanoid      = char:WaitForChild("Humanoid")
	hrp           = char:WaitForChild("HumanoidRootPart")
	hasDoubleJumped = false

	humanoid.StateChanged:Connect(function(_, new)
		if new == Enum.HumanoidStateType.Landed
		or new == Enum.HumanoidStateType.Running
		or new == Enum.HumanoidStateType.RunningNoPhysics then
			hasDoubleJumped = false
		end
	end)
end

UserInputService.JumpRequest:Connect(function()
	if not humanoid or not hrp then return end
	if hasDoubleJumped then return end
	if humanoid.FloorMaterial ~= Enum.Material.Air then return end

	hasDoubleJumped = true
	local vel = hrp.AssemblyLinearVelocity
	hrp.AssemblyLinearVelocity = Vector3.new(vel.X, DOUBLE_JUMP_Y, vel.Z)
end)

player.CharacterAdded:Connect(setup)
if player.Character then
	task.spawn(setup, player.Character)
end
