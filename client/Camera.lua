local UserInputService = game:GetService("UserInputService")
local Enums = require(script.Parent.Enums)
local Util = require(script.Parent.Util)
local CameraEnums = Enums.Camera
local CameraMode = CameraEnums.Mode
local CameraFlag = CameraEnums.Flag
local CameraMove = CameraEnums.Move
local CameraShake = CameraEnums.Shake
local Action = Enums.Action
local ActionFlags = Enums.ActionFlags
local Camera = {}
local FULL_TURN = 0x10000
local HALF_TURN = 0x8000
local QUARTER_TURN = 0x4000
local FLOOR_LOWER_LIMIT = -11000
local DEFAULT_ZOOM_DISTANCE = 800
local ZOOM_OUT_DISTANCE = 400
local State = {
	Initialized = false,
	Mode = CameraMode.FREE_ROAM,
	GoalPos = Vector3.zero,
	GoalFocus = Vector3.zero,
	CurPos = Vector3.zero,
	CurFocus = Vector3.zero,
	OutputPos = Vector3.zero,
	OutputFocus = Vector3.zero,
	RenderPrevPos = Vector3.zero,
	RenderPrevFocus = Vector3.zero,
	Yaw = 0,
	NextYaw = 0,
	YawSpeed = 0x400,
	AvoidYawVel = 0,
	SideButtonYaw = 0,
	ZoomAmount = 0,
	PanDistance = 0,
	MovementFlags = 0,
	StatusFlags = 0,
	PosHSpeed = 0.3,
	PosVSpeed = 0.3,
	FocHSpeed = 0.3,
	FocVSpeed = 0.3,
	PitchShakeMagnitude = 0,
	PitchShakePhase = 0,
	PitchShakeVel = 0,
	PitchShakeDecay = 0,
	YawShakeMagnitude = 0,
	YawShakePhase = 0,
	YawShakeVel = 0,
	YawShakeDecay = 0,
	RollShakeMagnitude = 0,
	RollShakePhase = 0,
	RollShakeVel = 0,
	RollShakeDecay = 0,
	Roll = 0,
	FieldOfView = 45,
	FovShakeAmplitude = 0,
	FovShakePhase = 0,
	FovShakeSpeed = 0,
	FovShakeDecay = 0,
	LastMarioPosition = Vector3.zero,
	LastMarioAction = 0,
}
local function s16(value: number): number
	local whole = math.modf(value)
	return Util.SignedShort(whole)
end
local function hasFlag(value: number, flag: number): boolean
	return bit32.band(value, flag) ~= 0
end
local function approachFloatAsymptotic(current: number, target: number, multiplier: number): number
	multiplier = math.min(multiplier, 1)
	return current + (target - current) * multiplier
end
local function approachShort(current: number, target: number, increment: number): number
	return Util.ApproachShort(current, target, math.abs(increment))
end
local function approachShortAsymptotic(current: number, target: number, divisor: number): number
	if divisor == 0 then
		return s16(target)
	end
	local difference = s16(current - target)
	difference = s16(difference - math.modf(difference / divisor))
	return s16(difference + target)
end
local function getDistAndAngles(from: Vector3, to: Vector3): (number, number, number)
	local delta = to - from
	local horizontal = math.sqrt(delta.X * delta.X + delta.Z * delta.Z)
	local distance = delta.Magnitude
	local pitch = Util.Atan2s(horizontal, delta.Y)
	local yaw = Util.Atan2s(delta.Z, delta.X)
	return distance, pitch, yaw
end
local function setDistAndAngles(from: Vector3, distance: number, pitch: number, yaw: number): Vector3
	local pitchCos = Util.Coss(pitch)
	return from + Vector3.new(
		distance * pitchCos * Util.Sins(yaw),
		distance * Util.Sins(pitch),
		distance * pitchCos * Util.Coss(yaw)
	)
end
local function calculateYaw(from: Vector3, to: Vector3): number
	return Util.Atan2s(to.Z - from.Z, to.X - from.X)
end
local function horizontalDistance(a: Vector3, b: Vector3): number
	local dx = b.X - a.X
	local dz = b.Z - a.Z
	return math.sqrt(dx * dx + dz * dz)
end
local function rotateInXZ(source: Vector3, yaw: number): Vector3
	local sinYaw = Util.Sins(yaw)
	local cosYaw = Util.Coss(yaw)
	return Vector3.new(
		source.Z * sinYaw + source.X * cosYaw,
		source.Y,
		source.Z * cosYaw - source.X * sinYaw
	)
end
local function offsetRotated(from: Vector3, offset: Vector3, faceAngle: Vector3int16): Vector3
	local sinPitch = Util.Sins(faceAngle.X)
	local cosPitch = Util.Coss(faceAngle.X)
	local pitchRotated2 = -(offset.Z * cosPitch - offset.Y * sinPitch)
	local pitchRotated1 = offset.Z * sinPitch + offset.Y * cosPitch
	local pitchRotated0 = offset.X
	local sinYaw = Util.Sins(faceAngle.Y)
	local cosYaw = Util.Coss(faceAngle.Y)
	return Vector3.new(
		from.X + pitchRotated2 * sinYaw + pitchRotated0 * cosYaw,
		from.Y + pitchRotated1,
		from.Z + pitchRotated2 * cosYaw - pitchRotated0 * sinYaw
	)
end
local function approachVector(current: Vector3, goal: Vector3, horizontalMultiplier: number, verticalMultiplier: number): Vector3
	return Vector3.new(
		current.X + (goal.X - current.X) * horizontalMultiplier,
		current.Y + (goal.Y - current.Y) * verticalMultiplier,
		current.Z + (goal.Z - current.Z) * horizontalMultiplier
	)
end
local function approachCameraHeight(currentY: number, goalY: number, increment: number): number
	if not hasFlag(State.StatusFlags, CameraFlag.SMOOTH_MOVEMENT) then
		return goalY
	end
	if currentY < goalY then
		return math.min(goalY, currentY + increment)
	end
	return math.max(goalY, currentY - increment)
end
local function calculateFloorOffsets(mario): (number, number)
	local floorHeight = mario.FloorHeight
	local isMetalWater = mario.Action:Has(ActionFlags.METAL_WATER)
	if not isMetalWater and mario.WaterLevel > floorHeight then
		floorHeight = mario.WaterLevel
	end
	local difference = floorHeight - mario.Position.Y
	local positionOffset = math.clamp(difference, -200, 200)
	local focusOffset = math.clamp(difference * 0.9, -200, 200)
	return positionOffset, focusOffset
end
local function calcAvoidYaw(yawFromMario: number, wallYaw: number): number
	local yawDifference = s16(wallYaw - yawFromMario + QUARTER_TURN)
	if yawDifference < 0 then
		return wallYaw
	end
	return s16(wallYaw + HALF_TURN)
end
local function rotateCameraAroundWalls(marioPosition: Vector3, cameraPosition: Vector3, yawRange: number): (number, number)
	local yawFromMario = calculateYaw(marioPosition, cameraPosition)
	local status = 0
	local avoidYaw = yawFromMario
	local checkDistance = 0
	local coarseRadius = 150
	local fineRadius = 100
	State.StatusFlags = bit32.band(State.StatusFlags, bit32.bnot(CameraFlag.CAM_NEAR_WALL))
	for step = 0, 7 do
		local sample = marioPosition:Lerp(cameraPosition, checkDistance)
		local _, coarseHit, coarseWalls = Util.FindWallCollisions(sample, 100, coarseRadius)
		coarseRadius = math.min(250, coarseRadius + 30)
		if #coarseWalls > 0 then
			local wall = coarseWalls[#coarseWalls] or coarseHit
			if step >= 5 then
				State.StatusFlags = bit32.bor(State.StatusFlags, CameraFlag.CAM_NEAR_WALL)
				if status == 0 and wall then
					status = 1
					local wallYaw = s16(Util.Atan2s(wall.Normal.Z, wall.Normal.X) + QUARTER_TURN)
					avoidYaw = s16(calcAvoidYaw(yawFromMario, wallYaw) + HALF_TURN)
				end
			end
			local _, fineHit, fineWalls = Util.FindWallCollisions(sample, 100, fineRadius)
			fineRadius = math.min(200, fineRadius + 20)
			if #fineWalls > 0 then
				local rayOrigin = marioPosition + Vector3.yAxis * 100
				local rayDirection = cameraPosition - marioPosition
				local obstruction = Util.RaycastSM64(rayOrigin, rayDirection)
				local fineWall = fineWalls[#fineWalls] or fineHit
				local wallNormal = if obstruction then obstruction.Normal elseif fineWall then fineWall.Normal else nil
				if obstruction and wallNormal and math.abs(wallNormal.Y) < 0.7 then
					local horizontalWallYaw = Util.Atan2s(wallNormal.Z, wallNormal.X)
					local wallYaw = s16(horizontalWallYaw + QUARTER_TURN)
					avoidYaw = s16(calcAvoidYaw(yawFromMario, wallYaw) + HALF_TURN)
					avoidYaw = approachShort(avoidYaw, horizontalWallYaw, yawRange)
					status = 3
					break
				end
			end
		end
		checkDistance += 0.125
	end
	return status, avoidYaw
end
local function collideWithWalls(position: Vector3): (Vector3, boolean)
	local resolvedPosition, _, walls = Util.FindWallCollisions(position, 10, 80)
	return resolvedPosition, #walls > 0
end
local function findFloorHeight(position: Vector3): (number, RaycastResult?)
	local height, floor = Util.FindFloor(position - Vector3.yAxis * 100)
	if not floor then
		return FLOOR_LOWER_LIMIT, nil
	end
	return height, floor
end
local function panAheadOfPlayer(mario, cameraPosition: Vector3, focus: Vector3): Vector3
	local distance, _, cameraToMarioYaw = getDistAndAngles(cameraPosition, mario.Position)
	local pan = Vector3.new(0, 0, Util.Sins(0x0C00) * distance)
	pan = rotateInXZ(pan, mario.FaceAngle.Y)
	pan = rotateInXZ(pan, s16(-cameraToMarioYaw))
	pan = Vector3.new(pan.X, 0, 0)
	local action = mario.Action()
	local onPole = mario.Action:Has(ActionFlags.ON_POLE)
	if action == Action.LONG_JUMP or (onPole and action ~= Action.TOP_OF_POLE) then
		pan = -pan
	end
	local targetPan = pan.X
	State.PanDistance = approachFloatAsymptotic(State.PanDistance, targetPan, 0.025)
	local finalPan = rotateInXZ(Vector3.new(State.PanDistance, 0, 0), cameraToMarioYaw)
	return focus + finalPan
end
local function updateDefaultCamera(mario): (Vector3, Vector3, number)
	local marioPosition = mario.Position
	local cameraPosition = State.GoalPos
	local focus = State.GoalFocus
	local yawGoal = s16(mario.FaceAngle.Y + HALF_TURN)
	local distance, pitch, yaw = getDistAndAngles(marioPosition, cameraPosition)
	local ceilingHeight, ceilingHit = Util.FindCeil(State.GoalPos, State.GoalPos.Y)
	local zoomDistance = DEFAULT_ZOOM_DISTANCE
	if hasFlag(State.MovementFlags, CameraMove.ZOOMED_OUT) then
		zoomDistance += ZOOM_OUT_DISTANCE
	end
	if mario.Action:Has(ActionFlags.HANGING) or mario.Action() == Action.RIDING_HOOT then
		zoomDistance *= 0.8
	end
	if State.ZoomAmount == 0 then
		if distance > zoomDistance then
			distance = math.max(zoomDistance, distance - 50)
		end
	else
		State.ZoomAmount = math.max(0, State.ZoomAmount - 30)
		if distance > zoomDistance then
			distance = math.max(zoomDistance, distance - 30)
		end
		if distance < zoomDistance then
			distance = math.min(zoomDistance, distance + 30)
		end
	end
	local nextYawVelocity = if State.Mode == CameraMode.FREE_ROAM then 0xC0 else 0x100
	if mario.Controller.StickX ~= 0 or mario.Controller.StickY ~= 0 then
		nextYawVelocity = 0x20
	end
	if State.SideButtonYaw == 0 then
	else
		if State.SideButtonYaw < 0 then
			yaw = s16(yaw + 0x200)
		elseif State.SideButtonYaw > 0 then
			yaw = s16(yaw - 0x200)
		end
		State.SideButtonYaw = approachShort(State.SideButtonYaw, 0, 0x100)
		nextYawVelocity = 0
	end
	State.YawSpeed = 0x400
	local distanceXZ = horizontalDistance(marioPosition, cameraPosition)
	local closeToMario = false
	if distanceXZ < 250 then
		local push = 250 - distanceXZ
		cameraPosition += Vector3.new(push * Util.Sins(yaw), 0, push * Util.Coss(yaw))
		if State.SideButtonYaw == 0 then
			nextYawVelocity = 0x1000
			State.YawSpeed = 0
			distance, pitch, yaw = getDistAndAngles(marioPosition, cameraPosition)
		end
		closeToMario = true
	end
	local positionFloorOffset, focusFloorOffset = calculateFloorOffsets(mario)
	local avoidStatus, avoidYaw = rotateCameraAroundWalls(marioPosition, cameraPosition, 0x600)
	local yawVelocity = 0
	if avoidStatus == 3 then
		local previousYaw = yaw
		State.StatusFlags = bit32.bor(State.StatusFlags, CameraFlag.COLLIDED_WITH_WALL)
		yaw = approachShortAsymptotic(yaw, avoidYaw, 10)
		State.AvoidYawVel = s16((previousYaw - yaw) / 0x100)
	else
		if mario.ForwardVel == 0 then
			if hasFlag(State.StatusFlags, CameraFlag.COLLIDED_WITH_WALL) then
				local yawDirection = if math.modf((yawGoal - yaw) / 0x100) >= 0 then -1 else 1
				if (State.AvoidYawVel > 0 and yawDirection > 0) or (State.AvoidYawVel < 0 and yawDirection < 0) then
					yawVelocity = nextYawVelocity
				end
			else
				yawVelocity = nextYawVelocity
			end
		else
			if nextYawVelocity == 0x1000 then
				yawVelocity = nextYawVelocity
			end
			State.StatusFlags = bit32.band(State.StatusFlags, bit32.bnot(CameraFlag.COLLIDED_WITH_WALL))
		end
		if avoidStatus ~= 0 then
			yawVelocity = s16(yawVelocity + yawVelocity)
		end
		if closeToMario and avoidStatus ~= 0 then
			yawVelocity = 0
		end
		if yawVelocity ~= 0 then
			yaw = approachShort(yaw, yawGoal, yawVelocity)
		end
	end
	if avoidStatus == 0 and not hasFlag(State.StatusFlags, CameraFlag.COLLIDED_WITH_WALL) then
		distance = approachFloatAsymptotic(distance, zoomDistance - 100, 0.05)
	end
	cameraPosition = setDistAndAngles(marioPosition, distance, pitch, yaw)
	cameraPosition += Vector3.yAxis * (positionFloorOffset + 125)
	local resolvedPosition, collided = collideWithWalls(cameraPosition)
	cameraPosition = resolvedPosition
	if collided then
		State.StatusFlags = bit32.bor(State.StatusFlags, CameraFlag.COLLIDED_WITH_WALL)
	end
	focus = marioPosition + Vector3.yAxis * (125 + focusFloorOffset)
	local marioFloorHeight = if mario.Floor then mario.FloorHeight + 125 else FLOOR_LOWER_LIMIT
	local cameraFloor, cameraFloorHit = findFloorHeight(cameraPosition + Vector3.yAxis * 50)
	local cameraFloorHeight = if cameraFloorHit then cameraFloor + 125 else FLOOR_LOWER_LIMIT
	local floorAlongPath = marioFloorHeight
	for sampleIndex = 1, 5 do
		local amount = sampleIndex * 0.2 - 0.1
		local samplePosition = cameraPosition:Lerp(marioPosition, amount)
		local sampleFloor, sampleHit = findFloorHeight(samplePosition)
		if sampleHit then
			local sampleHeight = sampleFloor + 125
			if sampleHeight > floorAlongPath then
				floorAlongPath = sampleHeight
			end
		end
	end
	local waterHeight = Util.GetWaterLevel(cameraPosition)
	if waterHeight ~= FLOOR_LOWER_LIMIT then
		waterHeight += 125
		local distanceFromWater = waterHeight - floorAlongPath
		local metalWater = mario.Action:Has(ActionFlags.METAL_WATER)
		if not hasFlag(State.MovementFlags, CameraMove.METAL_BELOW_WATER) then
			if distanceFromWater > 800 and metalWater then
				State.MovementFlags = bit32.bor(State.MovementFlags, CameraMove.METAL_BELOW_WATER)
			end
		else
			if distanceFromWater < 400 or not metalWater then
				State.MovementFlags = bit32.band(State.MovementFlags, bit32.bnot(CameraMove.METAL_BELOW_WATER))
			end
		end
		if not hasFlag(State.MovementFlags, CameraMove.METAL_BELOW_WATER) and cameraFloorHeight < waterHeight then
			cameraFloorHeight = waterHeight
		end
	else
		State.MovementFlags = bit32.band(State.MovementFlags, bit32.bnot(CameraMove.METAL_BELOW_WATER))
	end
	local positionHeight = 0
	if State.Mode == CameraMode.FREE_ROAM then
		positionHeight = if hasFlag(State.MovementFlags, CameraMove.ZOOMED_OUT) then 375 else 100
	end
	local gasHeight = Util.FindTaggedPlane(cameraPosition, "PoisonGasCloud")
	if gasHeight ~= FLOOR_LOWER_LIMIT and gasHeight + 130 > cameraPosition.Y then
		cameraPosition = Vector3.new(cameraPosition.X, gasHeight + 130, cameraPosition.Z)
	end
	local action = mario.Action()
	if mario.Action:Has(ActionFlags.HANGING) or action == Action.RIDING_HOOT then
		cameraFloorHeight = marioPosition.Y + 400
		if State.Mode == CameraMode.FREE_ROAM then
			cameraFloorHeight -= 100
		end
		focus = marioPosition
	end
	if mario.Action:Has(ActionFlags.ON_POLE) and mario.PoleObj then
		local polePosition = Util.ToSM64(mario.PoleObj.Position)
		cameraFloorHeight = polePosition.Y + 125
		if marioPosition.Y - 100 > cameraFloorHeight then
			cameraFloorHeight = marioPosition.Y - 100
		end
		focus = marioPosition
	end
	if cameraFloorHeight ~= FLOOR_LOWER_LIMIT then
		cameraPosition = Vector3.new(
			cameraPosition.X,
			approachCameraHeight(cameraPosition.Y, cameraFloorHeight + positionHeight, 20),
			cameraPosition.Z
		)
	end
	local lagOffset = cameraPosition - State.GoalPos
	if lagOffset.Magnitude > 50 then
		cameraPosition = State.GoalPos + lagOffset.Unit * 50
	end
	local focusDistance, focusPitch, focusYaw = getDistAndAngles(focus, cameraPosition)
	if focusDistance > zoomDistance then
		cameraPosition = setDistAndAngles(focus, zoomDistance, focusPitch, focusYaw)
	end
	if ceilingHit and ceilingHeight < 10000 then
		local ceilingLimit = ceilingHeight - 150
		if cameraPosition.Y > ceilingLimit then
			cameraPosition = Vector3.new(cameraPosition.X, ceilingLimit, cameraPosition.Z)
		end
	end
	State.NextYaw = yaw
	return cameraPosition, focus, yaw
end
local function incrementShakeOffset(phase: number, increment: number): number
	if increment == -0x8000 then
		return s16(bit32.band(phase, 0x8000) + 0xC000)
	end
	return s16(phase + increment)
end
local function applyPitchShake(position: Vector3, focus: Vector3): (Vector3, Vector3)
	if State.PitchShakeMagnitude == 0 then
		return position, focus
	end
	local distance, pitch, yaw = getDistAndAngles(position, focus)
	pitch = s16(pitch + State.PitchShakeMagnitude * Util.Sins(State.PitchShakePhase))
	focus = setDistAndAngles(position, distance, pitch, yaw)
	State.PitchShakePhase = incrementShakeOffset(State.PitchShakePhase, State.PitchShakeVel)
	State.PitchShakeMagnitude = approachShort(State.PitchShakeMagnitude, 0, State.PitchShakeDecay)
	if State.PitchShakeMagnitude == 0 then
		State.PitchShakePhase = 0
	end
	return position, focus
end
local function applyYawShake(position: Vector3, focus: Vector3): (Vector3, Vector3)
	if State.YawShakeMagnitude == 0 then
		return position, focus
	end
	local distance, pitch, yaw = getDistAndAngles(position, focus)
	yaw = s16(yaw + State.YawShakeMagnitude * Util.Sins(State.YawShakePhase))
	focus = setDistAndAngles(position, distance, pitch, yaw)
	State.YawShakePhase = incrementShakeOffset(State.YawShakePhase, State.YawShakeVel)
	State.YawShakeMagnitude = approachShort(State.YawShakeMagnitude, 0, State.YawShakeDecay)
	if State.YawShakeMagnitude == 0 then
		State.YawShakePhase = 0
	end
	return position, focus
end
local function applyRollShake(): number
	if State.RollShakeMagnitude == 0 then
		return 0
	end
	State.RollShakePhase = incrementShakeOffset(State.RollShakePhase, State.RollShakeVel)
	local roll = State.RollShakeMagnitude * Util.Sins(State.RollShakePhase)
	State.RollShakeMagnitude = approachShort(State.RollShakeMagnitude, 0, State.RollShakeDecay)
	if State.RollShakeMagnitude == 0 then
		State.RollShakePhase = 0
	end
	return s16(roll)
end
function Camera.Reset(mario)
	local initialOffset = Vector3.new(0, 125, 400)
	local initialPosition = offsetRotated(mario.Position, initialOffset, mario.FaceAngle)
	local floorHeight, floorHit = findFloorHeight(mario.Position + Vector3.yAxis * 100)
	if floorHit then
		initialPosition = Vector3.new(initialPosition.X, floorHeight + 125, initialPosition.Z)
	end
	State.GoalPos = initialPosition
	State.GoalFocus = mario.Position
	State.CurPos = initialPosition
	State.CurFocus = mario.Position
	State.OutputPos = initialPosition
	State.OutputFocus = mario.Position
	State.RenderPrevPos = initialPosition
	State.RenderPrevFocus = mario.Position
	State.Yaw = calculateYaw(mario.Position, initialPosition)
	State.NextYaw = State.Yaw
	State.YawSpeed = 0x400
	State.AvoidYawVel = 0
	State.SideButtonYaw = 0
	State.ZoomAmount = 0
	State.PanDistance = 0
	State.MovementFlags = 0
	State.StatusFlags = 0
	State.PosHSpeed = 0.3
	State.PosVSpeed = 0.3
	State.FocHSpeed = 0.3
	State.FocVSpeed = 0.3
	State.Roll = 0
	State.FieldOfView = 45
	State.FovShakeAmplitude = 0
	State.FovShakePhase = 0
	State.FovShakeSpeed = 0
	State.FovShakeDecay = 0
	State.PitchShakeMagnitude = 0
	State.PitchShakePhase = 0
	State.PitchShakeVel = 0
	State.PitchShakeDecay = 0
	State.YawShakeMagnitude = 0
	State.YawShakePhase = 0
	State.YawShakeVel = 0
	State.YawShakeDecay = 0
	State.RollShakeMagnitude = 0
	State.RollShakePhase = 0
	State.RollShakeVel = 0
	State.RollShakeDecay = 0
	State.FieldOfView = 45
	State.LastMarioPosition = mario.Position
	State.LastMarioAction = mario.Action()
	State.Initialized = true
end
function Camera.SetPitchShake(magnitude: number, decay: number, increment: number)
	magnitude = s16(magnitude)
	if State.PitchShakeMagnitude < magnitude then
		State.PitchShakeMagnitude = magnitude
		State.PitchShakeDecay = s16(decay)
		State.PitchShakeVel = s16(increment)
	end
end
function Camera.SetYawShake(magnitude: number, decay: number, increment: number)
	magnitude = s16(magnitude)
	if math.abs(magnitude) > math.abs(State.YawShakeMagnitude) then
		State.YawShakeMagnitude = magnitude
		State.YawShakeDecay = s16(decay)
		State.YawShakeVel = s16(increment)
	end
end
function Camera.SetRollShake(magnitude: number, decay: number, increment: number)
	magnitude = s16(magnitude)
	if State.RollShakeMagnitude < magnitude then
		State.RollShakeMagnitude = magnitude
		State.RollShakeDecay = s16(decay)
		State.RollShakeVel = s16(increment)
	end
end
function Camera.SetFovShake(amplitude: number, decay: number, speed: number)
	if amplitude > State.FovShakeAmplitude then
		State.FovShakeAmplitude = amplitude
		State.FovShakeDecay = decay
		State.FovShakeSpeed = s16(speed)
	end
end
function Camera.ShakeFromHit(shakeType: number, mario)
	local isUnderwater = mario.Action:Has(ActionFlags.SWIMMING) or mario.Action:Has(ActionFlags.METAL_WATER)
	if shakeType == CameraShake.ATTACK then
		State.FocHSpeed = 0
		State.PosHSpeed = 0
	elseif shakeType == CameraShake.HIT_FROM_BELOW then
		State.FocHSpeed = 0.07
		State.PosHSpeed = 0.07
	elseif shakeType == CameraShake.FALL_DAMAGE then
		Camera.SetPitchShake(0x60, 0x3, -0x8000)
		Camera.SetRollShake(0x60, 0x3, -0x8000)
	elseif shakeType == CameraShake.GROUND_POUND then
		Camera.SetPitchShake(0x60, 0xC, -0x8000)
	elseif shakeType == CameraShake.SMALL_DAMAGE then
		Camera.SetYawShake(if isUnderwater then 0x200 else 0x80, if isUnderwater then 0x10 else 0x8, if isUnderwater then 0x1000 else 0x4000)
		Camera.SetRollShake(if isUnderwater then 0x400 else 0x80, if isUnderwater then 0x20 else 0x8, if isUnderwater then 0x1000 else 0x4000)
		Camera.SetFovShake(0x100, 0x30, -0x8000)
		State.FocHSpeed = 0
		State.PosHSpeed = 0
	elseif shakeType == CameraShake.MED_DAMAGE then
		Camera.SetYawShake(if isUnderwater then 0x400 else 0x100, if isUnderwater then 0x20 else 0x10, if isUnderwater then 0x1000 else 0x4000)
		Camera.SetRollShake(if isUnderwater then 0x600 else 0x100, if isUnderwater then 0x30 else 0x10, if isUnderwater then 0x1000 else 0x4000)
		Camera.SetFovShake(0x180, 0x40, -0x8000)
		State.FocHSpeed = 0
		State.PosHSpeed = 0
	elseif shakeType == CameraShake.LARGE_DAMAGE then
		Camera.SetYawShake(if isUnderwater then 0x600 else 0x180, if isUnderwater then 0x30 else 0x20, if isUnderwater then 0x1000 else 0x4000)
		Camera.SetRollShake(if isUnderwater then 0x800 else 0x200, if isUnderwater then 0x40 else 0x20, if isUnderwater then 0x1000 else 0x4000)
		Camera.SetFovShake(0x200, 0x50, -0x8000)
		State.FocHSpeed = 0
		State.PosHSpeed = 0
	elseif shakeType == CameraShake.SHOCK then
		local rng = Random.new()
		Camera.SetPitchShake(rng:NextInteger(0, 63), 0x8, -0x8000)
		Camera.SetYawShake(rng:NextInteger(0, 63), 0x8, -0x8000)
	end
end
function Camera.Step(mario)
	if not State.Initialized then
		Camera.Reset(mario)
	end
	State.RenderPrevPos = State.OutputPos
	State.RenderPrevFocus = State.OutputFocus
	State.YawSpeed = 0x400
	local newPosition, newFocus, newYaw = updateDefaultCamera(mario)
	newFocus = panAheadOfPlayer(mario, newPosition, newFocus)
	State.GoalPos = newPosition
	State.GoalFocus = newFocus
	State.NextYaw = newYaw
	State.Yaw = approachShort(State.Yaw, State.NextYaw, State.YawSpeed)
	State.CurPos = approachVector(State.CurPos, newPosition, State.PosHSpeed, State.PosVSpeed)
	State.CurFocus = approachVector(State.CurFocus, newFocus, State.FocHSpeed, State.FocVSpeed)
	State.FocHSpeed = approachFloatAsymptotic(State.FocHSpeed, 0.8, 0.05)
	State.FocVSpeed = approachFloatAsymptotic(State.FocVSpeed, 0.3, 0.05)
	State.PosHSpeed = approachFloatAsymptotic(State.PosHSpeed, 0.3, 0.05)
	State.PosVSpeed = approachFloatAsymptotic(State.PosVSpeed, 0.3, 0.05)
	State.StatusFlags = bit32.bor(State.StatusFlags, CameraFlag.SMOOTH_MOVEMENT)
	local outputPosition = State.CurPos
	local outputFocus = State.CurFocus
	outputPosition, outputFocus = applyPitchShake(outputPosition, outputFocus)
	outputPosition, outputFocus = applyYawShake(outputPosition, outputFocus)
	State.Roll = applyRollShake()
	local outputDistance, outputPitch, outputYaw = getDistAndAngles(outputPosition, outputFocus)
	outputPitch = math.clamp(outputPitch, -0x3E00, 0x3E00)
	outputFocus = setDistAndAngles(outputPosition, outputDistance, outputPitch, outputYaw)
	local floorHeight, floorHit = findFloorHeight(outputPosition + Vector3.yAxis * 20)
	if floorHit then
		outputPosition = Vector3.new(outputPosition.X, math.max(outputPosition.Y, floorHeight + 100), outputPosition.Z)
	end
	if State.FovShakeAmplitude ~= 0 then
		local fovOffset = Util.Coss(State.FovShakePhase) * State.FovShakeAmplitude / 0x100
		State.FovShakePhase = s16(State.FovShakePhase + State.FovShakeSpeed)
		State.FovShakeAmplitude = math.max(0, State.FovShakeAmplitude - State.FovShakeDecay)
		State.FieldOfView = 45 + fovOffset
	else
		State.FovShakePhase = 0
		State.FieldOfView = 45
	end
	State.OutputPos = outputPosition
	State.OutputFocus = outputFocus
	State.LastMarioPosition = mario.Position
	State.LastMarioAction = mario.Action()
end
function Camera.Render(alpha: number?)
	if not State.Initialized then
		return
	end
	local currentCamera = workspace.CurrentCamera
	if not currentCamera then
		return
	end
	local blend = math.clamp(alpha or 1, 0, 1)
	local position = State.RenderPrevPos:Lerp(State.OutputPos, blend)
	local focus = State.RenderPrevFocus:Lerp(State.OutputFocus, blend)
	local robloxPosition = Util.ToRoblox(position)
	local robloxFocus = Util.ToRoblox(focus)
	local rollRadians = State.Roll * math.pi / 0x8000
	currentCamera.CameraType = Enum.CameraType.Scriptable
	currentCamera.FieldOfView = State.FieldOfView
	currentCamera.CFrame = CFrame.lookAt(robloxPosition, robloxFocus) * CFrame.Angles(0, 0, rollRadians)
end
local function handleArrowInput(input: InputObject, gameProcessed: boolean)
	if gameProcessed or UserInputService:GetFocusedTextBox() then
		return
	end
	if input.KeyCode == Enum.KeyCode.Left then
		State.SideButtonYaw = 0x1000
	elseif input.KeyCode == Enum.KeyCode.Right then
		State.SideButtonYaw = -0x1000
	elseif input.KeyCode == Enum.KeyCode.Down then
		State.MovementFlags = bit32.bor(State.MovementFlags, CameraMove.ZOOMED_OUT)
		State.ZoomAmount = DEFAULT_ZOOM_DISTANCE + ZOOM_OUT_DISTANCE
	elseif input.KeyCode == Enum.KeyCode.Up then
		State.MovementFlags = bit32.band(State.MovementFlags, bit32.bnot(CameraMove.ZOOMED_OUT))
		State.ZoomAmount = DEFAULT_ZOOM_DISTANCE
	end
end
UserInputService.InputBegan:Connect(handleArrowInput)
return Camera
