--!strict
-- Entry point for the optional Lakitu camera module.
-- Place this folder at client/Camera inside Nobonet's sm64-roblox project.

local Players = game:GetService("Players")
local Core = script.Parent.Parent

local player = Players.LocalPlayer
assert(player, "SM64 Lakitu camera must run on the client")

local Util = require(Core.Util)
local Enums = require(Core.Enums)
local CameraController = require(script.Controller)

-- init.server.lua (RunContext = Client) publishes this after initializing Mario.
while shared.LocalMario == nil do
	task.wait()
end

local mario = shared.LocalMario
local controller = CameraController.new(mario, Util, Enums, player)
controller:Start()

-- Other client modules can trigger source-style camera shake without changing
-- the movement driver. Example: shared.SM64Camera:Shake(Vector3.new(0x60, 0, 0x30), 0x800, 4)
shared.SM64Camera = controller

script.Destroying:Connect(function()
	controller:Stop()
	if shared.SM64Camera == controller then
		shared.SM64Camera = nil
	end
end)
