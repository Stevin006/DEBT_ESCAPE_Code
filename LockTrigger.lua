local Players         = game:GetService("Players")
local BossFightServer = require(game.ServerScriptService.BossFightServer)

local triggered = false

script.Parent.Touched:Connect(function(hit)
	if triggered then return end
	local player = Players:GetPlayerFromCharacter(hit.Parent)
	if not player then return end
	triggered = true
	BossFightServer.startFight(player)
end)
