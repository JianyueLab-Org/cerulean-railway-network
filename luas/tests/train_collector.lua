local capture = dofile("luas/CRNCollector/Scripts/capture.lua")
local ue = {}
local train = assert(loadfile("luas/CRNCollector/Scripts/train.lua"))(capture, ue)

local function object(key)
    return { IsValid = function() return true end, GetAddress = function() return key end }
end

local seat, view, vehicle = object(900001), object(900002), object(900003)
seat.SeatRole = 1
local pawn = object(900004)
local controller = { K2_GetPawn = function() return pawn end }
local attached, source, formation = seat, nil, {}
pawn.GetAttachedSeatComponent = function() return attached end
seat.GetOwner = function() return view end
view.RailVehicleViewComponent = object(900005)
view.RailVehicleViewComponent.GetRailVehicleComponent = function() return vehicle end
vehicle.GetOwner = function() return source end
vehicle.GetFormation = function(_, mode)
    assert(mode == 2)
    return formation
end

local function consist(count, occupied)
    formation = {}
    for index = 1, count do formation[index] = object(910000 + index) end
    source = formation[occupied]
    vehicle.GetOwner = function() return source end
    formation[occupied] = {
        type = function() return "RemoteUnrealParam" end,
        get = function() return source end
    }
    local models, seatIndex = train.formation(controller)
    assert(#models == count and seatIndex == occupied and models[occupied] == source)
    return models
end

local function rejected(reason)
    local ok, failure = pcall(train.formation, controller)
    assert(not ok and tostring(failure):find(reason, 1, true), tostring(failure))
end

consist(4, 4)
consist(8, 3)
attached = nil
rejected("driver's seat")
attached = seat
seat.SeatRole = 3
rejected("SeatRole=3")
seat.SeatRole = 1
formation[1] = source
rejected("duplicate")
formation = { object(920000) }
rejected("not in formation")
formation = {}
rejected("formation size")

local function asset(path)
    return { IsValid = function() return true end, GetFullName = function() return "Asset " .. path end }
end

local function soft(path)
    return { GetObjectID = function()
        return { GetSubPathString = function() return "" end, GetAssetPathName = function() return path end }
    end }
end

local function parked(count, series)
    local models = consist(count, count)
    for index, model in ipairs(models) do
        local origin = 100000 - (index - 1) * 1600
        local body = index == count and view or object(930000 + index)
        body.K2_GetActorLocation = function() return { X = origin, Y = 32, Z = -10 } end
        body.GetActorForwardVector = function() return { X = index == count and -1 or 1, Y = 0, Z = 0 } end
        body.GetClass = function() return asset("/" .. series .. "/View.Body_C") end
        model.GetViewActor = function() return body end
        model.GetClass = function() return asset("/" .. series .. "/Model.Body_C") end
        local component = index == count and vehicle or object(940000 + index)
        if component ~= vehicle then component.GetOwner = function() return model end end
        component.GetForwardsVelocity = function() return 0 end
        component.GetLengthBetweenCouplers = function() return 16 end
        model.RailVehiclePhysicsComponent = component
        local definition = "/" .. series .. "/Data/Unit.Unit"
        model.CreatedFromPtr = asset(definition)
        model.CreatedFromPtr.GetApproximateLength = function() return 1600 end
        model.CreatedFromPtr.ViewActorAsset = soft("/" .. series .. "/View.Body_C")
        model.CreatedFrom = soft(definition)
    end
    return models
end

local models = parked(4, "BR422")
local cars = train.layout(models, error)
assert(cars[1].reverseEstimated == false and not cars[1].previousOriginDistanceCm)
assert(cars[4].reverseEstimated == true and cars[4].previousOriginDistanceCm == 1600)
train.describe(cars[1], models[1], models[1]:GetViewActor(), error)
assert(cars[1].couplerLengthRaw == 16 and cars[1].approximateLengthRaw == 1600)
assert(cars[1].mount == "BR422" and cars[1].viewClass == cars[1].viewAsset)
models = parked(8, "BR406")
models[2].CreatedFromPtr = nil
cars = train.layout(models, error)
train.describe(cars[2], models[2], models[2]:GetViewActor(), error)
assert(cars[2].definitionSource == "CreatedFrom" and cars[2].definition == "/BR406/Data/Unit.Unit")
models[3].RailVehiclePhysicsComponent.GetForwardsVelocity = function() return -0.5 end
assert(not pcall(train.layout, models, error))

local stamp = "2027-01-02T00:00:00Z"
local stream = capture.train("/Test/Map.Map", stamp, 8, 8)
assert(stream.drain(false):find('"format":"crn.train.capture"', 1, true))
for _, car in ipairs(cars) do stream.add(car) end
assert(stream.report.counts.car == 8 and stream.drain(true):find('"kind":"summary"'))

local world = object(950001)
local worldPath = "/Test/Map.Map"
function ue.StaticFindObject(path)
    return { IsValid = function() return true end, path = path }
end
local function equipped(count, series)
    local members = parked(count, series)
    for index, model in ipairs(members) do
        local door = object(960000 + index)
        door.GetFName = function() return series == "BR422" and "PassengerDoor_FL" or "OtherDoor" end
        door.GetClass = function() return asset("/Script/TS2Prototype.RailVehicleDoorComponent") end
        door.IsA = function(_, class) return class == "/Script/TS2Prototype.RailVehicleDoorComponent" end
        door.Side, door.Type = 0, 1
        model.K2_GetComponentsByClass = function(_, class)
            if class.path == "/Script/TS2Prototype.DoorV2Component" then return { door } end
            return {}
        end
        local mesh = object(970000 + index)
        mesh.GetFName = function() return "SK_Test" end
        mesh.SkeletalMesh = asset("/" .. series .. "/Meshes/Body.Body")
        mesh.AnimClass = asset("/" .. series .. "/Animation/Body.Body_C")
        local body = model:GetViewActor()
        body.K2_GetComponentsByClass = function(_, class)
            assert(class.path == "/Script/Engine.SkeletalMeshComponent")
            return { mesh }
        end
    end
    return members
end

local function sample(count, series)
    equipped(count, series)
    local data, step = train.start(world, controller, worldPath, stamp)
    local output = data.drain(false)
    for index = 1, count do
        local done = step(world, controller)
        assert(done == (index == count))
        output = output .. data.drain(done)
    end
    assert(data.report.counts.door == count and data.report.counts.skeletal == count)
    assert(data.report.carsWithDefinition == count and data.report.carsWithView == count)
    assert(data.report.animatedComponents == count and not next(data.report.issues))
    assert(output:find('"sideRaw":0') and output:find('"typeRaw":1'))
    assert(not output:find("91000") and not output:find("origin\"") and not output:find("velocity"))
    return output
end

local four = sample(4, "BR422")
assert(four:find("PassengerDoor_FL"))
local eight = sample(8, "BR406")
assert(eight:find("OtherDoor") and not eight:find("BR422"))
if arg[1] == "--jsonl" then io.write(eight) end
local _, changed = train.start(world, controller, worldPath, stamp)
assert(not pcall(changed, object(999999), controller))
formation[1], formation[2] = formation[2], formation[1]
assert(not pcall(changed, world, controller))

local incomplete = equipped(4, "BR406")
incomplete[1].CreatedFromPtr = nil
incomplete[1].CreatedFrom = soft("/Test/Map.Map:PersistentLevel.Vehicle_1")
incomplete[2].GetViewActor = function() return nil end
incomplete[3].K2_GetComponentsByClass = function() return {} end
local unanimated = incomplete[4]:GetViewActor():K2_GetComponentsByClass({path = "/Script/Engine.SkeletalMeshComponent"})
unanimated[1].AnimClass = nil
local data, step = train.start(world, controller, worldPath, stamp)
for index = 1, 4 do assert(step(world, controller) == (index == 4)) end
local issues = data.report.issues
assert(issues.missingDefinition == 1 and issues.missingPose == 1 and issues.missingViewClass == 1)
assert(issues.noSkeletalComponents == 1 and issues.noDoorComponents == 1 and issues.noAnimationClasses == 1)
assert(data.report.counts.car == 4 and data.report.carsWithDefinition == 3 and data.report.carsWithView == 3)
local partialData = data.drain(true)
assert(not partialData:find("PersistentLevel", 1, true))
if arg[1] == "--partial-jsonl" then io.write(partialData) end

controller.IsValid = function() return true end
controller.GetWorld = function() return world end
world.GetFullName = function() return "World " .. worldPath end
local host = assert(loadfile("luas/tests/collector_host.lua"))(ue, controller)
attached = nil
host.train()
host.tick()
host.tick()
assert(not next(host.files))
attached = seat
equipped(4, "BR422")
host.train()
host.route()
host.tick()
host.tick()
attached = nil
host.tick()
host.tick()
local partial, file = next(host.files)
assert(partial and file, "interrupted train capture should leave a temporary file")
assert(partial:match("crn%-train%-.+%.jsonl%.part$") and file.closed and #host.published == 0)
assert(not file.data:find('"kind":"summary"'))
attached = seat
for _, count in ipairs({ 4, 8 }) do
    equipped(count, count == 4 and "BR422" or "BR406")
    host.train()
    host.train()
    host.route()
    for _ = 1, count + 2 do host.tick() end
    local path = host.published[#host.published]
    assert(path:match("crn%-train%-.+%.jsonl$"))
    local result = host.files[path].data
    assert(result:find('"carCount":' .. count) and result:match('"kind":"summary"[^\n]*\n$'))
end
assert(#host.published == 2 and host.published[1] ~= host.published[2])
print("train collector: formation, car metadata, components and scene guards OK")