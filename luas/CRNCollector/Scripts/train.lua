local capture, ue = ...
local train = {}

local function valid(object)
    return object and object:IsValid()
end

local function unwrap(value)
    local ok, kind = pcall(function() return value:type() end)
    if ok and (kind == "RemoteUnrealParam" or kind == "LocalUnrealParam") then return value:get() end
    return value
end

local function text(value)
    if type(value) == "string" then return value end
    return value:ToString()
end

local function optional(read)
    local ok, result = pcall(read)
    if ok then return result end
end

local function asset(path)
    if path and not path:find("Default__", 1, true) then
        return path:match("^/[^/:]+/[^:]+%.[^/.:]+$")
    end
end

local function objectPath(object)
    if valid(object) then return asset(object:GetFullName():match("^%S+ (/.+)$")) end
end

local function softPath(reference)
    local id = reference:GetObjectID()
    if text(id:GetSubPathString()) == "" then return asset(text(id:GetAssetPathName())) end
end

local function finite(value)
    return type(value) == "number" and math.abs(value) < math.huge
end

local function positive(read)
    local value = optional(read)
    if finite(value) and value > 0 then return value end
end

function train.formation(controller)
    local pawn = controller:K2_GetPawn()
    assert(valid(pawn), "no player pawn; return to the cab")
    local seat = optional(function() return pawn:GetAttachedSeatComponent() end)
    assert(valid(seat), "sit in the driver's seat first")
    local role = seat.SeatRole
    assert(role == 1, "driver's seat required (SeatRole=" .. tostring(role) .. ")")
    local view = seat:GetOwner()
    assert(valid(view) and valid(view.RailVehicleViewComponent), "seat is not attached to a train")
    local vehicle = view.RailVehicleViewComponent:GetRailVehicleComponent()
    assert(valid(vehicle), "seated vehicle unavailable")
    local source = vehicle:GetOwner()
    assert(valid(source), "seated vehicle model unavailable")
    local formation = vehicle:GetFormation(2)
    local count = formation and #formation or 0
    assert(count >= 1 and count <= 32, "unsupported formation size: " .. count)
    local models, seen, seatIndex = {}, {}, nil
    for index = 1, count do
        local model = unwrap(formation[index])
        assert(valid(model), "missing formation member: " .. index)
        local key = model:GetAddress()
        assert(not seen[key], "duplicate formation member: " .. index)
        seen[key] = true
        if key == source:GetAddress() then seatIndex = index end
        models[index] = model
    end
    assert(seatIndex, "seated vehicle not in formation")
    return models, seatIndex, seat:GetAddress()
end

local function physics(model, view)
    local component = optional(function() return model.RailVehiclePhysicsComponent end)
    if not valid(component) and valid(view) then
        component = view.RailVehicleViewComponent:GetRailVehicleComponent()
    end
    local owner = valid(component) and component:GetOwner()
    assert(valid(owner) and owner:GetAddress() == model:GetAddress(), "vehicle binding changed")
    local speed = component:GetForwardsVelocity()
    assert(finite(speed) and math.abs(speed) < 0.03, "stop the entire train before capture")
    return component
end

local function vector(value)
    local point = { x = value.X, y = value.Y, z = value.Z }
    assert(finite(point.x) and finite(point.y) and finite(point.z), "invalid view vector")
    return point
end

local function orientation(front, rear, forward)
    local dx, dy, dz = front.x - rear.x, front.y - rear.y, front.z - rear.z
    local distance = math.sqrt(dx * dx + dy * dy + dz * dz)
    if not finite(distance) or distance < 1 then return end
    local cosine = (dx * forward.x + dy * forward.y + dz * forward.z) / distance
    if math.abs(cosine) >= 0.8 then return cosine < 0, distance end
    return nil, distance
end

function train.layout(models, issue)
    local cars, poses = {}, {}
    for index, model in ipairs(models) do
        local view = model:GetViewActor()
        local component = physics(model, view)
        local car = { kind = "car", carIndex = index }
        car.couplerLengthRaw = positive(function() return component:GetLengthBetweenCouplers() end)
        if not car.couplerLengthRaw then issue("missingCouplerLength", index) end
        if valid(view) then
            poses[index] = optional(function()
                return { origin = vector(view:K2_GetActorLocation()), forward = vector(view:GetActorForwardVector()) }
            end)
        end
        if not poses[index] then issue("missingPose", index) end
        cars[index] = car
    end
    for index, car in ipairs(cars) do
        local pose = poses[index]
        if pose and poses[index - 1] then
            car.reverseEstimated, car.previousOriginDistanceCm =
                orientation(poses[index - 1].origin, pose.origin, pose.forward)
        elseif pose and poses[index + 1] then
            car.reverseEstimated = orientation(pose.origin, poses[index + 1].origin, pose.forward)
        end
        if #cars > 1 and car.reverseEstimated == nil then issue("unknownOrientation", index) end
        if index > 1 and not car.previousOriginDistanceCm then issue("missingOriginDistance", index) end
    end
    return cars
end

function train.describe(car, model, view, issue)
    local index = assert(car.carIndex)
    local definition = optional(function() return model.CreatedFromPtr end)
    car.definition = optional(function() return objectPath(definition) end)
    if car.definition then
        car.definitionSource = "CreatedFromPtr"
        car.viewAsset = optional(function() return softPath(definition.ViewActorAsset) end)
        car.approximateLengthRaw = positive(function() return definition:GetApproximateLength() end)
        local version = optional(function() return definition.VersionNumber end)
        if finite(version) and version >= 0 and version % 1 == 0 then car.definitionVersion = version end
    else
        car.definition = optional(function() return softPath(model.CreatedFrom) end)
        if car.definition then car.definitionSource = "CreatedFrom" end
    end
    if car.definition then
        car.mount = car.definition:match("^/([^/]+)/")
    else
        issue("missingDefinition", index)
    end
    car.modelClass = optional(function() return objectPath(model:GetClass()) end)
    if valid(view) then car.viewClass = optional(function() return objectPath(view:GetClass()) end) end
    if not car.viewClass then issue("missingViewClass", index) end
end

local function doorRecord(component, name)
    local class = assert(objectPath(component:GetClass()), "door class unavailable")
    local record = { kind = "door", name = name, class = class }
    if component:IsA("/Script/TS2Prototype.RailVehicleDoorComponent") then
        local side, category = component.Side, component.Type
        if finite(side) then record.sideRaw = side end
        if finite(category) then record.typeRaw = category end
    end
    return record
end

local function skeletalRecord(component, name)
    local mesh = optional(function() return objectPath(component.SkeletalMesh) end)
    local animation = optional(function()
        local instance = component:GetAnimInstance()
        if valid(instance) then return objectPath(instance:GetClass()) end
    end) or optional(function() return objectPath(component.AnimClass) end)
    return { kind = "skeletal", name = name, mesh = mesh, animClass = animation }
end

local function collect(stream, index, owner, classPath, describe)
    local function read(value)
        local component = unwrap(value)
        assert(valid(component), "invalid component")
        local name = text(component:GetFName())
        assert(type(name) == "string" and name ~= "", "component name unavailable")
        local record = describe(component, name)
        record.carIndex = index
        stream.add(record)
    end
    local ok, failure = pcall(function()
        local class = ue.StaticFindObject(classPath)
        assert(valid(class), "component class unavailable")
        local components = owner:K2_GetComponentsByClass(class)
        local count = #components
        assert(count <= 96, "component limit exceeded: " .. count)
        for ordinal = 1, count do
            local success, detail = pcall(read, components[ordinal])
            if not success then stream.issue("componentRead", index .. ": " .. tostring(detail)) end
        end
    end)
    if not ok then stream.issue("componentList", index .. " " .. classPath .. ": " .. tostring(failure)) end
end

local doorClasses = { "/Script/TS2Prototype.DoorV2Component", "/Script/TS2Prototype.DoorComponent",
    "/Script/TS2Prototype.DoorBaseComponent" }

local function sampleCar(stream, car, model)
    local index, counts, reverse = car.carIndex, stream.report.counts, car.reverseEstimated
    local view = model:GetViewActor()
    physics(model, view)
    train.describe(car, model, view, stream.issue)
    stream.add(car)
    local doors, meshes, animated = counts.door, counts.skeletal, stream.report.animatedComponents
    for _, classPath in ipairs(doorClasses) do collect(stream, index, model, classPath, doorRecord) end
    if valid(view) then
        collect(stream, index, view, "/Script/Engine.SkeletalMeshComponent", skeletalRecord)
    end
    doors, meshes = counts.door - doors, counts.skeletal - meshes
    if doors == 0 then stream.issue("noDoorComponents", index) end
    if meshes == 0 then
        stream.issue("noSkeletalComponents", index)
    elseif stream.report.animatedComponents == animated then
        stream.issue("noAnimationClasses", index)
    end
    print(string.format("[CRN] TRAIN car=%d reverseEstimated=%s doors=%d skeletal=%d rvd=%s\n",
        index, tostring(reverse), doors, meshes, car.definition or "unavailable"))
end

function train.start(world, controller, path, timestamp)
    local models, seatIndex, seatKey = train.formation(controller)
    local worldKey, keys = world:GetAddress(), {}
    for index, model in ipairs(models) do keys[index] = model:GetAddress() end
    local stream = capture.train(path, timestamp, #models, seatIndex)
    local cars = train.layout(models, stream.issue)
    local index = 1
    print(string.format("[CRN] TRAIN FrontToBack cars=%d seatCarIndex=%d\n", #cars, seatIndex))

    local function step(currentWorld, currentController)
        assert(currentWorld:GetAddress() == worldKey, "world changed during train capture")
        local current, occupied, seat = train.formation(currentController)
        assert(seat == seatKey and occupied == seatIndex, "driver seat changed during capture")
        assert(#current == #keys, "formation size changed during capture")
        for position, model in ipairs(current) do
            assert(model:GetAddress() == keys[position], "formation changed at car " .. position)
        end
        sampleCar(stream, cars[index], current[index])
        if index == #cars then
            for _, model in ipairs(current) do physics(model, model:GetViewActor()) end
            return true
        end
        index = index + 1
        return false
    end
    return stream, step
end

return train