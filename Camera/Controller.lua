--!strict
-- Lakitu camera port for Nobonet's sm64-roblox fork.
-- Keeps camera coordinates in SM64 units until the final CFrame conversion.

local Controller = {}
Controller.__index = Controller

local SHORT_TO_RAD = (2 * math.pi) / 0x10000
local FRAME_RATE = 30
local DEFAULT_ZOOM = 800
local ZOOM_OUT_DISTANCE = 400
local FOCUS_HEIGHT = 125
local CAMERA_WALL_OFFSET = 10
local CAMERA_WALL_RADIUS = 80
local CAMERA_PITCH_LIMIT = 0x3E00

local function clamp(value: number, minimum: number, maximum: number): number
	return math.max(minimum, math.min(maximum, value))
end

-- C integer division truncates toward zero; math.floor does not for negatives.
local function trunc(value: number): number
	return if value < 0 then math.ceil(value) else math.floor(value)
end

local function frameAlpha(multiplier: number, frameScale: number): number
	return 1 - ((1 - multiplier) ^ frameScale)
end

local function approachFloat(current: number, target: number, multiplier: number, frameScale: number): number
	local alpha = frameAlpha(multiplier, frameScale)
	return current + (target - current) * alpha
end

local function approachSymmetric(util: any, current: number, target: number, increment: number): number
	local difference = util.SignedShort(target - current)
	local step = math.max(0, increment)

	if difference > 0 then
		if difference <= step then
			return util.SignedShort(target)
		end
		return util.SignedShort(current + step)
	elseif difference < 0 then
		if -difference <= step then
			return util.SignedShort(target)
		end
		return util.SignedShort(current - step)
	end

	return util.SignedShort(target)
end

local function approachAngleAsymptotic(util: any, current: number, target: number, divisor: number): number
	if divisor == 0 then
		return util.SignedShort(target)
	end

	local difference = util.SignedShort(current - target)
	return util.SignedShort(current - trunc(difference / divisor))
end

local function sinS16(util: any, angle: number): number
	return util.Sins(util.SignedShort(angle))
end

-- SM64's cosine is the sine table shifted by a quarter turn.
-- Nobonet's Util.Coss currently calculates an unquantized math.cos, so use Sins
-- with the quarter-turn offset to preserve the original SM64 table precision.
local function cosS16(util: any, angle: number): number
	return util.Sins(util.SignedShort(angle + 0x4000))
end

local function vecGetDistAndAngle(util: any, from: Vector3, to: Vector3): (number, number, number)
	return util.Vec3GetDistAndAngle(from, to, 0, 0, 0)
end

local function vecSetDistAndAngle(util: any, from: Vector3, distance: number, pitch: number, yaw: number): Vector3
	return Vector3.new(
		from.X + distance * cosS16(util, pitch) * sinS16(util, yaw),
		from.Y + distance * sinS16(util, pitch),
		from.Z + distance * cosS16(util, pitch) * cosS16(util, yaw)
	)
end

local function rotateInXZ(util: any, vector: Vector3, yaw: number): Vector3
	local sine = sinS16(util, yaw)
	local cosine = cosS16(util, yaw)
	return Vector3.new(
		vector.Z * sine + vector.X * cosine,
		vector.Y,
		vector.Z * cosine - vector.X * sine
	)
end

local function calcAvoidYaw(util: any, yawFromMario: number, wallYaw: number): number
	local yawDifference = util.SignedShort(wallYaw - yawFromMario + 0x4000)
	local result = if yawDifference < 0 then wallYaw else wallYaw + 0x8000
	return util.SignedShort(result)
end

local function getRenderMarioPosition(util: any, player: Player, mario: any): Vector3
	local character = player.Character
	if not character then
		return mario.Position
	end

	-- The fork renders Mario at an interpolated PivotTo position and stores the
	-- inverse graphics displacement in Humanoid.CameraOffset. Undo that offset
	-- to recover the interpolated gameplay position (not the decorative GfxPos).
	local worldPosition = character:GetPivot().Position
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if humanoid then
		local developerOffset = humanoid:GetAttribute("CameraOffset")
		if typeof(developerOffset) ~= "Vector3" then
			developerOffset = Vector3.zero
		end
		worldPosition += humanoid.CameraOffset - developerOffset
	end

	return util.ToSM64(worldPosition)
end

local function getFloorHeight(util: any, position: Vector3): (number?, RaycastResult?)
	local height, result = util.FindFloor(position)
	if result then
		return height, result
	end
	return nil, nil
end

function Controller.new(mario: any, util: any, enums: any, player: Player): any
	local camera = workspace.CurrentCamera
	assert(camera, "CurrentCamera is not available")

	local marioPosition = getRenderMarioPosition(util, player, mario)
	local yaw = util.SignedShort(mario.FaceAngle.Y + 0x8000)
	local initialPosition = vecSetDistAndAngle(util, marioPosition, 420, 0x1200, yaw)
	local initialFocus = marioPosition + Vector3.new(0, FOCUS_HEIGHT, 0)

	local self = setmetatable({
		Mario = mario,
		Util = util,
		Enums = enums,
		Player = player,
		Camera = camera,
		Enabled = false,
		Mode = "CLOSE",
		ZoomedOut = false,
		ZoomAmount = 0,
		ZoomDistance = DEFAULT_ZOOM,
		SideButtonYaw = 0,
		RotateLeft = false,
		RotateRight = false,
		Yaw = yaw,
		YawSpeed = 0x400,
		AvoidYawVelocity = 0,
		PanDistance = 0,
		CameraPosition = initialPosition,
		CameraFocus = initialFocus,
		GoalPosition = initialPosition,
		GoalFocus = initialFocus,
		CurrentPosition = initialPosition,
		CurrentFocus = initialFocus,
		RenderPosition = initialPosition,
		RenderFocus = initialFocus,
		PositionHorizontalSpeed = 0.3,
		PositionVerticalSpeed = 0.3,
		FocusHorizontalSpeed = 0.3,
		FocusVerticalSpeed = 0.3,
		MetalBelowWater = false,
		NearWall = false,
		CollidedWithWall = false,
		ShakeMagnitude = Vector3.zero,
		ShakePhase = Vector3.zero,
		ShakeVelocity = Vector3.new(0x800, 0x800, 0x800),
		ShakeDecay = Vector3.new(4, 4, 4),
		Roll = 0,
		RaycastParams = RaycastParams.new(),
		RenderStepName = "SM64_LakituCamera",
		PreviousCameraType = camera.CameraType,
		PreviousCameraSubject = camera.CameraSubject,
	}, Controller)

	self.RaycastParams.FilterType = Enum.RaycastFilterType.Exclude
	self.RaycastParams.RespectCanCollide = true
	self.RaycastParams.IgnoreWater = true
	self.RaycastParams.FilterDescendantsInstances = if player.Character then { player.Character } else {}

	return self
end

function Controller:_getFrameScale(dt: number): number
	return clamp(dt * FRAME_RATE, 0, 3)
end

function Controller:_updateCharacterFilter()
	local character = self.Player.Character
	self.RaycastParams.FilterDescendantsInstances = if character then { character } else {}
end

function Controller:_handleInput(actionName: string, inputState: Enum.UserInputState): Enum.ContextActionResult
	if inputState ~= Enum.UserInputState.Begin then
		return Enum.ContextActionResult.Sink
	end

	if actionName == "SM64CameraLeft" then
		if self.RotateRight then
			self.RotateRight = false
		else
			self.RotateLeft = true
			if self.SideButtonYaw == 0 then
				self.SideButtonYaw = 0x1000
			end
		end
	elseif actionName == "SM64CameraRight" then
		if self.RotateLeft then
			self.RotateLeft = false
		else
			self.RotateRight = true
			if self.SideButtonYaw == 0 then
				self.SideButtonYaw = -0x1000
			end
		end
	elseif actionName == "SM64CameraUp" then
		self.ZoomedOut = false
		self.ZoomAmount = DEFAULT_ZOOM
		self.ZoomDistance = DEFAULT_ZOOM
	elseif actionName == "SM64CameraDown" then
		self.ZoomedOut = true
		self.ZoomAmount = DEFAULT_ZOOM + ZOOM_OUT_DISTANCE
		self.ZoomDistance = DEFAULT_ZOOM + ZOOM_OUT_DISTANCE
	end

	return Enum.ContextActionResult.Sink
end

function Controller:_getCameraWallStatus(marioPosition: Vector3, candidatePosition: Vector3, yawFromMario: number): (number, number)
	local util = self.Util
	local coarseRadius = 150
	local fineRadius = 100
	local nearWall = false
	local closestFineWall: RaycastResult? = nil

	-- Eight samples mirror rotate_camera_around_walls() in camera.c.
	for step = 0, 7 do
		local alpha = step / 8
		local sample = marioPosition:Lerp(candidatePosition, alpha)
		local _, coarseWall = util.FindWallCollisions(sample, 100, coarseRadius)
		coarseRadius = math.min(250, coarseRadius + 30)

		if coarseWall then
			if step >= 5 then
				nearWall = true
			end

			local _, fineWall = util.FindWallCollisions(sample, 100, fineRadius)
			fineRadius = math.min(200, fineRadius + 20)
			if fineWall then
				closestFineWall = fineWall
			end
		end
	end

	local rayOrigin = marioPosition + Vector3.new(0, 100, 0)
	local rayDirection = (candidatePosition + Vector3.new(0, 100, 0)) - rayOrigin
	local sightBlock = util.RaycastSM64(rayOrigin, rayDirection, self.RaycastParams, workspace)

	if sightBlock then
		local wall = sightBlock
		if closestFineWall and (closestFineWall.Position - marioPosition).Magnitude < (sightBlock.Position - marioPosition).Magnitude then
			wall = closestFineWall
		end

		local wallNormalYaw = util.Atan2s(wall.Normal.Z, wall.Normal.X)
		local wallYaw = util.SignedShort(wallNormalYaw + 0x4000)
		local avoidYaw = util.SignedShort(calcAvoidYaw(util, yawFromMario, wallYaw) + 0x8000)
		return 3, avoidYaw
	end

	return if nearWall then 1 else 0, yawFromMario
end

function Controller:_calcFloorOffsets(marioPosition: Vector3, candidatePosition: Vector3): (number, number, number?)
	local mario = self.Mario
	local util = self.Util
	local floorHeight: number? = if mario.Floor then mario.FloorHeight else nil

	-- calc_y_to_curr_floor() asks for water at Mario's X/Z, not just the
	-- cached Mario.WaterLevel. Use the fork's spatial query when available.
	local marioWaterHeight = mario.WaterLevel
	if type(util.GetWaterLevel) == "function" then
		marioWaterHeight = util.GetWaterLevel(marioPosition)
	end

	local actionFlags = self.Enums.ActionFlags
	local metalWater = false
	if actionFlags and actionFlags.METAL_WATER and mario.Action then
		metalWater = mario.Action:Has(actionFlags.METAL_WATER)
	end

	if floorHeight and type(marioWaterHeight) == "number" and marioWaterHeight > -10000 and not metalWater then
		floorHeight = math.max(floorHeight, marioWaterHeight)
	end

	local posOffset = 0
	local focusOffset = 0
	if floorHeight then
		local difference = floorHeight - marioPosition.Y
		posOffset = clamp(difference, -200, 200)
		focusOffset = clamp(difference * 0.9, -200, 200)
	end

	local marioFloorCameraHeight = if floorHeight then floorHeight + FOCUS_HEIGHT else nil
	local cameraFloorHeight: number? = nil
	local cameraFloor, cameraFloorResult = getFloorHeight(util, candidatePosition + Vector3.new(0, 50, 0))
	if cameraFloor and cameraFloorResult then
		cameraFloorHeight = cameraFloor + FOCUS_HEIGHT
	end

	-- The original samples five points along the Mario-to-Lakitu segment and
	-- retains the highest floor encountered.
	if marioFloorCameraHeight then
		for _, alpha in { 0.1, 0.3, 0.5, 0.7, 0.9 } do
			local sample = candidatePosition:Lerp(marioPosition, alpha)
			local sampleFloor, sampleResult = getFloorHeight(util, sample)
			if sampleFloor and sampleResult then
				marioFloorCameraHeight = math.max(marioFloorCameraHeight, sampleFloor + FOCUS_HEIGHT)
			end
		end
	end

	-- camera.c queries water at Lakitu's X/Z separately from Mario's water
	-- height. The hysteresis thresholds and METAL_WATER action flag are kept.
	local cameraWaterHeight: number? = nil
	if type(util.GetWaterLevel) == "function" then
		local waterHeight = util.GetWaterLevel(candidatePosition)
		if type(waterHeight) == "number" and waterHeight > -10000 then
			cameraWaterHeight = waterHeight + FOCUS_HEIGHT
		end
	end

	if cameraWaterHeight and marioFloorCameraHeight then
		local distanceFromWater = cameraWaterHeight - marioFloorCameraHeight
		if not self.MetalBelowWater then
			if distanceFromWater > 800 and metalWater then
				self.MetalBelowWater = true
			end
		elseif distanceFromWater < 400 or not metalWater then
			self.MetalBelowWater = false
		end
	elseif not cameraWaterHeight then
		self.MetalBelowWater = false
	end

	if cameraWaterHeight and not self.MetalBelowWater then
		cameraFloorHeight = math.max(cameraFloorHeight or -10000, cameraWaterHeight)
	end

	-- The original additionally checks whether Mario's floor triangle lies
	-- behind the focus-to-camera segment before lifting the camera. Roblox's
	-- RaycastResult does not expose that SM64 triangle-plane test, so this
	-- fallback keeps the camera above the highest sampled floor.
	if marioFloorCameraHeight and (cameraFloorHeight == nil or cameraFloorHeight <= marioFloorCameraHeight) then
		cameraFloorHeight = marioFloorCameraHeight
	end

	return posOffset, focusOffset, cameraFloorHeight
end

function Controller:_updateDefaultCamera(marioPosition: Vector3, frameScale: number): (Vector3, Vector3, number)
	local util = self.Util
	local mario = self.Mario
	local cameraPosition = self.CameraPosition
	local distance, pitch, yaw = vecGetDistAndAngle(util, marioPosition, cameraPosition)
	local zoomDistance = if self.ZoomedOut then DEFAULT_ZOOM + ZOOM_OUT_DISTANCE else DEFAULT_ZOOM

	if self.ZoomAmount == 0 then
		if distance > zoomDistance then
			distance = math.max(zoomDistance, distance - 50 * frameScale)
		end
	else
		self.ZoomAmount = math.max(0, self.ZoomAmount - 30 * frameScale)
		distance = distance + clamp(zoomDistance - distance, -30 * frameScale, 30 * frameScale)
	end

	local stickX = if mario.Controller then mario.Controller.StickX else 0
	local stickY = if mario.Controller then mario.Controller.StickY else 0
	local nextYawVelocity = if self.Mode == "FREE_ROAM" then 0xC0 else 0x100
	if stickX ~= 0 or stickY ~= 0 then
		nextYawVelocity = 0x20
	end

	if self.SideButtonYaw ~= 0 then
		if self.SideButtonYaw < 0 then
			yaw = util.SignedShort(yaw + 0x200 * frameScale)
		elseif self.SideButtonYaw > 0 then
			yaw = util.SignedShort(yaw - 0x200 * frameScale)
		end
		self.SideButtonYaw = approachSymmetric(util, self.SideButtonYaw, 0, 0x100 * frameScale)
		nextYawVelocity = 0
	end

	self.YawSpeed = 0x400
	local horizontalDistance = Vector3.new(cameraPosition.X - marioPosition.X, 0, cameraPosition.Z - marioPosition.Z).Magnitude
	local closeToMario = false

	if horizontalDistance < 250 then
		local push = 250 - horizontalDistance
		cameraPosition += Vector3.new(sinS16(util, yaw) * push, 0, cosS16(util, yaw) * push)
		if self.SideButtonYaw == 0 then
			nextYawVelocity = 0x1000
			self.YawSpeed = 0
			distance, pitch, yaw = vecGetDistAndAngle(util, marioPosition, cameraPosition)
		end
		closeToMario = true
	end

	if stickY > -16 then
		self.Yaw = yaw
	end

	local posOffset, focusOffset = self:_calcFloorOffsets(marioPosition, cameraPosition)
	local yawGoal = util.SignedShort(mario.FaceAngle.Y + 0x8000)
	local wallStatus, avoidYaw = self:_getCameraWallStatus(marioPosition, cameraPosition, yaw)

	local yawVelocity = 0
	if wallStatus == 3 then
		local previousYaw = yaw
		self.CollidedWithWall = true
		yaw = approachAngleAsymptotic(util, yaw, avoidYaw, 10)
		self.AvoidYawVelocity = util.SignedShort(previousYaw - yaw) / 0x100
	else
		if mario.ForwardVel == 0 then
			if self.CollidedWithWall then
				local yawDirection = if util.SignedShort(yawGoal - yaw) / 2 >= 0 then -1 else 1
				if (self.AvoidYawVelocity > 0 and yawDirection > 0) or (self.AvoidYawVelocity < 0 and yawDirection < 0) then
					yawVelocity = nextYawVelocity
				end
			else
				yawVelocity = nextYawVelocity
			end
		else
			if nextYawVelocity == 0x1000 then
				yawVelocity = nextYawVelocity
			end
			self.CollidedWithWall = false
		end

		if wallStatus ~= 0 then
			yawVelocity *= 2
		end
		if closeToMario and wallStatus ~= 0 then
			yawVelocity = 0
		end
		if yawVelocity ~= 0 then
			yaw = approachSymmetric(util, yaw, yawGoal, yawVelocity * frameScale)
		end
	end

	if wallStatus == 0 and not self.CollidedWithWall then
		distance = approachFloat(distance, zoomDistance - 100, 0.05, frameScale)
	end

	local candidate = vecSetDistAndAngle(util, marioPosition, distance, pitch, yaw)
	candidate += Vector3.new(0, posOffset + FOCUS_HEIGHT, 0)

	-- Match collide_with_walls(): use the fork's collision solver to displace the
	-- desired camera point away from nearby walls.
	local resolvedPosition = util.FindWallCollisions(candidate, CAMERA_WALL_OFFSET, CAMERA_WALL_RADIUS)
	if (resolvedPosition - candidate).Magnitude > 0.001 then
		self.CollidedWithWall = true
	end
	candidate = resolvedPosition

	local focus = marioPosition + Vector3.new(0, FOCUS_HEIGHT + focusOffset, 0)

	local _, _, cameraFloorHeight = self:_calcFloorOffsets(marioPosition, candidate)
	-- In camera.c the horizontal candidate comes from the spherical position,
	-- but its Y is retained from c->pos and moved toward the floor target by
	-- approach_camera_height() (at most 20 SM64 units per 30 Hz frame).
	local cameraY = self.CameraPosition.Y
	if cameraFloorHeight then
		local targetY = cameraFloorHeight
		if self.Mode == "FREE_ROAM" then
			targetY += if self.ZoomedOut then 375 else 100
		end
		local heightStep = 20 * frameScale
		if cameraY < targetY then
			cameraY = math.min(targetY, cameraY + heightStep)
		else
			cameraY = math.max(targetY, cameraY - heightStep)
		end
	end
	local gasHeight = self.Mario.GasLevel
	if type(gasHeight) == "number" and gasHeight > -10000 and gasHeight + 130 > cameraY then
		cameraY = gasHeight + 130
	end
	candidate = Vector3.new(candidate.X, cameraY, candidate.Z)

	-- Limit Lakitu's horizontal lag to 50 SM64 units.
	local goalHorizontal = Vector3.new(self.GoalPosition.X, candidate.Y, self.GoalPosition.Z)
	local horizontalDelta = candidate - goalHorizontal
	if horizontalDelta.Magnitude > 50 then
		candidate = goalHorizontal + horizontalDelta.Unit * 50
	end

	-- Respect ceilings, maintaining the 150-unit camera clearance from camera.c.
	local ceilHeight, ceiling = util.FindCeil(candidate)
	if ceiling and candidate.Y > ceilHeight - 150 then
		candidate = Vector3.new(candidate.X, ceilHeight - 150, candidate.Z)
	end

	self.NearWall = wallStatus == 1 or wallStatus == 3
	return candidate, focus, yaw
end

function Controller:_applyPanAhead(marioPosition: Vector3, cameraPosition: Vector3, focus: Vector3, frameScale: number): Vector3
	local util = self.Util
	local distance, _, yaw = vecGetDistAndAngle(util, cameraPosition, marioPosition)
	local pan = Vector3.new(0, 0, sinS16(util, 0x0C00) * distance)
	pan = rotateInXZ(util, pan, self.Mario.FaceAngle.Y)
	pan = rotateInXZ(util, pan, util.SignedShort(-yaw))
	pan = Vector3.new(pan.X, 0, 0)

	local action = self.Mario.Action()
	local actionEnums = self.Enums.Action
	local reversePan = false
	if actionEnums then
		if actionEnums.LONG_JUMP and action == actionEnums.LONG_JUMP then
			reversePan = true
		end
		if self.Mario.PoleObj and actionEnums.TOP_OF_POLE ~= action then
			reversePan = true
		end
	end
	if reversePan then
		pan = -pan
	end

	self.PanDistance = approachFloat(self.PanDistance, pan.X, 0.025, frameScale)
	local panVector = rotateInXZ(util, Vector3.new(self.PanDistance, 0, 0), util.SignedShort(yaw))
	return focus + panVector
end

function Controller:_incrementShakePhase(value: number, increment: number): number
	if increment == -0x8000 then
		return bit32.band(value, 0x8000) + 0xC000
	end
	return self.Util.SignedShort(value + increment)
end

function Controller:_applyShakes(position: Vector3, focus: Vector3, frameScale: number): (Vector3, Vector3, number)
	local util = self.Util
	local magnitude = self.ShakeMagnitude
	local phase = self.ShakePhase
	local velocity = self.ShakeVelocity
	local decay = self.ShakeDecay

	-- The C functions mutate the focus vector, not Lakitu's base position.
	-- Pitch and yaw are applied sequentially, each recalculating the spherical
	-- angles after the previous axis has changed the focus.
	if magnitude.X ~= 0 then
		local distance, pitch, yaw = vecGetDistAndAngle(util, position, focus)
		pitch = util.SignedShort(pitch + magnitude.X * sinS16(util, phase.X))
		focus = vecSetDistAndAngle(util, position, distance, pitch, yaw)
	end
	if magnitude.Y ~= 0 then
		local distance, pitch, yaw = vecGetDistAndAngle(util, position, focus)
		yaw = util.SignedShort(yaw + magnitude.Y * sinS16(util, phase.Y))
		focus = vecSetDistAndAngle(util, position, distance, pitch, yaw)
	end

	local roll = 0
	if magnitude.X ~= 0 then
		phase = Vector3.new(self:_incrementShakePhase(phase.X, velocity.X * frameScale), phase.Y, phase.Z)
		magnitude = Vector3.new(approachSymmetric(util, magnitude.X, 0, decay.X * frameScale), magnitude.Y, magnitude.Z)
		if magnitude.X == 0 then
			phase = Vector3.new(0, phase.Y, phase.Z)
		end
	end
	if magnitude.Y ~= 0 then
		phase = Vector3.new(phase.X, self:_incrementShakePhase(phase.Y, velocity.Y * frameScale), phase.Z)
		magnitude = Vector3.new(magnitude.X, approachSymmetric(util, magnitude.Y, 0, decay.Y * frameScale), magnitude.Z)
		if magnitude.Y == 0 then
			phase = Vector3.new(phase.X, 0, phase.Z)
		end
	end
	if magnitude.Z ~= 0 then
		phase = Vector3.new(phase.X, phase.Y, self:_incrementShakePhase(phase.Z, velocity.Z * frameScale))
		roll = magnitude.Z * sinS16(util, phase.Z)
		magnitude = Vector3.new(magnitude.X, magnitude.Y, approachSymmetric(util, magnitude.Z, 0, decay.Z * frameScale))
		if magnitude.Z == 0 then
			phase = Vector3.new(phase.X, phase.Y, 0)
		end
	end

	self.ShakeMagnitude = magnitude
	self.ShakePhase = phase
	return position, focus, roll
end

function Controller:Shake(magnitude: Vector3, phaseVelocity: number?, decay: number?)
	local speed = phaseVelocity or 0x800
	local decayRate = decay or 4
	local current = self.ShakeMagnitude

	local newMagnitude = current
	local newVelocity = self.ShakeVelocity
	local newDecay = self.ShakeDecay
	local newPhase = self.ShakePhase

	if math.abs(magnitude.X) > math.abs(current.X) then
		newMagnitude = Vector3.new(magnitude.X, newMagnitude.Y, newMagnitude.Z)
		newVelocity = Vector3.new(speed, newVelocity.Y, newVelocity.Z)
		newDecay = Vector3.new(decayRate, newDecay.Y, newDecay.Z)
		newPhase = Vector3.new(0, newPhase.Y, newPhase.Z)
	end
	if math.abs(magnitude.Y) > math.abs(current.Y) then
		newMagnitude = Vector3.new(newMagnitude.X, magnitude.Y, newMagnitude.Z)
		newVelocity = Vector3.new(newVelocity.X, speed, newVelocity.Z)
		newDecay = Vector3.new(newDecay.X, decayRate, newDecay.Z)
		newPhase = Vector3.new(newPhase.X, 0, newPhase.Z)
	end
	if math.abs(magnitude.Z) > math.abs(current.Z) then
		newMagnitude = Vector3.new(newMagnitude.X, newMagnitude.Y, magnitude.Z)
		newVelocity = Vector3.new(newVelocity.X, newVelocity.Y, speed)
		newDecay = Vector3.new(newDecay.X, newDecay.Y, decayRate)
		newPhase = Vector3.new(newPhase.X, newPhase.Y, 0)
	end

	self.ShakeMagnitude = newMagnitude
	self.ShakeVelocity = newVelocity
	self.ShakeDecay = newDecay
	self.ShakePhase = newPhase
end

function Controller:SetMode(modeName: string)
	assert(modeName == "CLOSE" or modeName == "FREE_ROAM", `Unsupported normal camera mode: {modeName}`)
	self.Mode = modeName
end

function Controller:_step(dt: number)
	local frameScale = self:_getFrameScale(dt)
	local marioPosition = getRenderMarioPosition(self.Util, self.Player, self.Mario)
	local candidate, focus, nextYaw = self:_updateDefaultCamera(marioPosition, frameScale)

	self.GoalPosition = candidate
	self.GoalFocus = self:_applyPanAhead(marioPosition, candidate, focus, frameScale)
	self.Yaw = approachSymmetric(self.Util, self.Yaw, nextYaw, self.YawSpeed * frameScale)

	-- update_lakitu(): horizontal/vertical asymptotic movement toward the goals.
	self.CurrentPosition = Vector3.new(
		approachFloat(self.CurrentPosition.X, candidate.X, self.PositionHorizontalSpeed, frameScale),
		approachFloat(self.CurrentPosition.Y, candidate.Y, self.PositionVerticalSpeed, frameScale),
		approachFloat(self.CurrentPosition.Z, candidate.Z, self.PositionHorizontalSpeed, frameScale)
	)
	self.CurrentFocus = Vector3.new(
		approachFloat(self.CurrentFocus.X, self.GoalFocus.X, self.FocusHorizontalSpeed, frameScale),
		approachFloat(self.CurrentFocus.Y, self.GoalFocus.Y, self.FocusVerticalSpeed, frameScale),
		approachFloat(self.CurrentFocus.Z, self.GoalFocus.Z, self.FocusHorizontalSpeed, frameScale)
	)

	self.FocusHorizontalSpeed = approachFloat(self.FocusHorizontalSpeed, 0.8, 0.05, frameScale)
	self.FocusVerticalSpeed = approachFloat(self.FocusVerticalSpeed, 0.3, 0.05, frameScale)
	self.PositionHorizontalSpeed = approachFloat(self.PositionHorizontalSpeed, 0.3, 0.05, frameScale)
	self.PositionVerticalSpeed = approachFloat(self.PositionVerticalSpeed, 0.3, 0.05, frameScale)

	-- camera.c applies shakes and pitch clamping to rendered copies only;
	-- the underlying curPos/curFocus stay smooth and never accumulate shake.
	local renderPosition, renderFocus, roll = self:_applyShakes(self.CurrentPosition, self.CurrentFocus, frameScale)

	-- Match update_lakitu(): after shake, prevent the rendered camera from
	-- dropping below a floor by keeping it at least 100 units above that floor.
	local floorHeight, floorResult = getFloorHeight(self.Util, renderPosition + Vector3.new(0, 20, 0))
	if floorHeight and floorResult and renderPosition.Y < floorHeight + 100 then
		renderPosition = Vector3.new(renderPosition.X, floorHeight + 100, renderPosition.Z)
	end

	local viewDistance, viewPitch, viewYaw = vecGetDistAndAngle(self.Util, renderPosition, renderFocus)
	if viewPitch > CAMERA_PITCH_LIMIT then
		viewPitch = CAMERA_PITCH_LIMIT
	elseif viewPitch < -CAMERA_PITCH_LIMIT then
		viewPitch = -CAMERA_PITCH_LIMIT
	end
	renderFocus = vecSetDistAndAngle(
		self.Util,
		renderPosition,
		viewDistance,
		viewPitch,
		viewYaw
	)

	self.RenderPosition = renderPosition
	self.RenderFocus = renderFocus
	self.Roll = roll
	self.CameraPosition = candidate
	self.CameraFocus = self.GoalFocus
end

function Controller:_render()
	local camera = workspace.CurrentCamera
	if not camera then
		return
	end
	self.Camera = camera

	local position = self.Util.ToRoblox(self.RenderPosition)
	local focus = self.Util.ToRoblox(self.RenderFocus)
	if (focus - position).Magnitude < 0.001 then
		focus = position + Vector3.new(0, 0, -1)
	end

	local cf = CFrame.lookAt(position, focus)
	if self.Roll ~= 0 then
		cf *= CFrame.Angles(0, 0, self.Roll * SHORT_TO_RAD)
	end
	camera.CFrame = cf
	camera.Focus = CFrame.new(focus)
end

function Controller:Start()
	if self.Enabled then
		return
	end
	self.Enabled = true
	self:_updateCharacterFilter()
	self.PreviousCameraType = self.Camera.CameraType
	self.PreviousCameraSubject = self.Camera.CameraSubject
	self.Camera.CameraType = Enum.CameraType.Scriptable

	local ContextActionService = game:GetService("ContextActionService")
	local bind = function(actionName: string, state: Enum.UserInputState): Enum.ContextActionResult
		return self:_handleInput(actionName, state)
	end
	ContextActionService:BindActionAtPriority("SM64CameraLeft", bind, false, 3000, Enum.KeyCode.Left)
	ContextActionService:BindActionAtPriority("SM64CameraRight", bind, false, 3000, Enum.KeyCode.Right)
	ContextActionService:BindActionAtPriority("SM64CameraUp", bind, false, 3000, Enum.KeyCode.Up)
	ContextActionService:BindActionAtPriority("SM64CameraDown", bind, false, 3000, Enum.KeyCode.Down)

	local RunService = game:GetService("RunService")
	RunService:BindToRenderStep(self.RenderStepName, Enum.RenderPriority.Camera.Value + 1, function(dt: number)
		if not self.Enabled then
			return
		end
		self:_updateCharacterFilter()
		self:_step(dt)
		self:_render()
	end)
end

function Controller:Stop()
	if not self.Enabled then
		return
	end
	self.Enabled = false

	local ContextActionService = game:GetService("ContextActionService")
	ContextActionService:UnbindAction("SM64CameraLeft")
	ContextActionService:UnbindAction("SM64CameraRight")
	ContextActionService:UnbindAction("SM64CameraUp")
	ContextActionService:UnbindAction("SM64CameraDown")

	game:GetService("RunService"):UnbindFromRenderStep(self.RenderStepName)

	local camera = workspace.CurrentCamera
	if camera then
		camera.CameraType = self.PreviousCameraType
		camera.CameraSubject = self.PreviousCameraSubject
	end
end

return Controller
