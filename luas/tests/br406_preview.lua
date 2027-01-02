local preview = dofile("luas/CRNCollector/Scripts/br406.lua")
local file = assert(io.open(arg[1] or "datas/crn-br406-preview-v1.tsv", "rb"))
local data = file:read("*a")
file:close()
local cars = preview.parse(data)
assert(#cars == 8 and cars[8].reverse and math.abs(cars[8].offsetCm - 17420.014) < 0.01)
assert(cars[1].meshes.SK_RailVehicle == cars[8].meshes.SK_RailVehicle)
assert(cars[1].meshes.SK_Interior ~= cars[8].meshes.SK_Interior)
assert(not pcall(preview.parse, data:gsub("KAH_DB_ICE3M", "Invalid", 1)))
assert(not pcall(preview.parse, data .. "extra"))
local network, ribbon = {}, { RibbonReference = { A = 1, B = 2, C = 3, D = 4 }, RibbonLocation = 0.5 }
function network.AdvanceTrackLocation(_, _, seed, distance, direction, point, success, remaining)
    assert(seed.RibbonLocation == 0.5 and seed.RibbonReference.D == 4)
    point.distance = distance
    success.OutSuccess, remaining.OutDistanceRemaining = true, direction == 1 and 0 or 100
end
function network.GetTransformAtTrackLocation(_, _, point, transform)
    transform.Translation = { X = point.distance, Y = 0, Z = 0 }
    return true
end
assert(not pcall(preview.poses, cars, network, {}, ribbon, 0))
local poses = preview.poses(cars, network, {}, ribbon, 1)
assert(poses[1].rotation.Yaw == 0 and math.abs(poses[8].rotation.Yaw) == 180)
assert(math.abs(poses[8].position.X - 3000) < 0.01)
assert(math.abs(poses[1].position.X - 20420.014) < 0.01)

local sequence = 0
local function object(class, path)
    sequence = sequence + 1
    local address = sequence
    return {
        IsValid = function() return true end,
        GetAddress = function() return address end,
        GetFullName = function() return "Object " .. path end,
        IsA = function(_, expected)
            return expected == class or (class == "/Script/Engine.SkeletalMeshComponent"
                and expected == "/Script/Engine.SceneComponent")
        end
    }
end
local function component(path, offset)
    local part = object("/Script/Engine.SkeletalMeshComponent")
    part.bVisible, part.bHiddenInGame = true, false
    part.SkeletalMesh = object("/Script/Engine.SkeletalMesh", path)
    part.RelativeLocation = { X = offset, Y = 0, Z = 0 }
    part.RelativeRotation, part.RelativeScale3D = {}, { X = 1, Y = 1, Z = 1 }
    part.bAbsoluteLocation, part.bAbsoluteRotation, part.bAbsoluteScale = false, false, false
    part.GetNumMaterials = function() return 1 end
    part.GetMaterial = function(_, slot) assert(slot == 0) return object("material") end
    return part
end
local mathLibrary = {}
function mathLibrary.MakeTransform(_, position, rotation)
    return { Translation = position, Rotation = rotation }
end
function mathLibrary.ComposeTransforms(_, child, parent)
    return { Translation = { X = parent.Translation.X + child.Translation.X, Y = 0, Z = 0 },
        Rotation = parent.Rotation }
end
local function blueprint(car)
    local view = object("/Script/Engine.BlueprintGeneratedClass", car.view)
    local base = object("/Script/Engine.BlueprintGeneratedClass", "/Test/Base.Base_C")
    view.GetSuperStruct = function() return base end
    base.GetSuperStruct = function() return nil end
    local root = component(nil, 5)
    root.GetFName = function() return "Native" end
    root.AttachSocketName = "None"
    view.GetCDO = function()
        local defaults = object("defaults")
        defaults.RootComponent = root
        return defaults
    end
    local script = object("script")
    script.AllNodes = {}
    base.SimpleConstructionScript = script
    local nodes = { SK_RailVehicle = {}, SK_Interior = {} }
    for key, path in pairs(car.meshes) do
        local node = object("node")
        node.InternalVariableName, node.ParentComponentOrVariableName = key, "Native"
        node.AttachToName, node.ChildNodes = "None", {}
        node.ComponentTemplate = component(path, 1)
        nodes[key] = node
        script.AllNodes[#script.AllNodes + 1] = node
    end
    nodes.SK_RailVehicle.ChildNodes = { nodes.SK_Interior }
    nodes.SK_RailVehicle.ComponentTemplate = component("/Test/Wrong.Wrong", 50)
    local handler = object("overrides")
    handler.Records = { { ComponentKey = { OwnerClass = base, SCSVariableName = "SK_RailVehicle" },
        ComponentTemplate = component(car.meshes.SK_RailVehicle, 2) } }
    view.InheritableComponentHandler = handler
    return view, nodes
end
local view, nodes = blueprint(cars[1])
local parts = preview.parts(cars[1], view, mathLibrary)
assert(#parts == 4 and parts[1].pose.Translation.X == 7 and parts[2].pose.Translation.X == 8)
assert(parts[1].materials[0])
nodes.SK_Interior.AttachToName = "Socket"
assert(not pcall(preview.parts, cars[1], view, mathLibrary))
nodes.SK_Interior.AttachToName = "None"
view.InheritableComponentHandler = nil
assert(not pcall(preview.parts, cars[1], view, mathLibrary))
print("BR406: layout, poses, inherited meshes and local transforms OK")

local function soft(path)
    return { path = path, GetObjectID = function()
        return { GetSubPathString = function() return "" end, GetAssetPathName = function() return path end }
    end }
end

local function mock(formation)
    formation = formation or cars
    local state = { requests = 0, loads = 0, actors = {}, log = {}, available = false, tableData = data, failAt = 0 }
    local controller, world = object("controller"), object("world", "/Test/Map.Map")
    state.world = world
    controller.GetWorld = function() return state.world end
    controller.K2_GetPawn = function() return object("/Script/TS2Prototype.DriverPawn") end
    local content, system, timetable = object("content"), object("system"), object("timetable")
    mathLibrary.IsValid, network.IsValid = function() return true end, function() return true end
    local actorClass = object("skeletal actor")
    local libraries = {
        ["/Script/TS2Prototype.Default__DLCManagementFunctionLibrary"] = content,
        ["/Script/TS2Prototype.Default__TimetableRuntimeExtensionLibrary"] = timetable,
        ["/Script/TS2Prototype.Default__NetworkBlueprintFunctionLibrary"] = network,
        ["/Script/Engine.Default__KismetSystemLibrary"] = system,
        ["/Script/Engine.Default__KismetMathLibrary"] = mathLibrary,
        ["/Script/Engine.SkeletalMeshActor"] = actorClass
    }
    local entries, assets = {}, {}
    for index, car in ipairs(formation) do
        entries[index] = { NumberOfVehicles = 1, bAbstract = false, SoftObject = soft(car.definition) }
        local definition = object("/Script/TS2Prototype.RailVehicleDefinition", car.definition)
        definition.ViewActorAsset = soft(car.view)
        assets[car.definition], assets[car.view] = definition, blueprint(car)
    end
    state.entries, state.assets = entries, assets
    content.GetFullCachedContentList = function() return { { RailVehicles = entries } } end
    content.GetAllCachedTrainEntries = function() end
    function content.RequestContentLoad(_, current, reference, category, target, release)
        assert(controller == current and reference == entries[1].SoftObject)
        assert(category == 12 and target == 1 and release == 1)
        state.requests = state.requests + 1
    end
    content.IsAssetPathLoadable = function() return state.available end
    function system.LoadAsset_Blocking(_, reference)
        state.loads = state.loads + 1
        return assert(assets[reference.path])
    end
    system.LoadClassAsset_Blocking = system.LoadAsset_Blocking
    function timetable.FindTrainSpawnLocationNearDriverPawn(_, _, _, out)
        out.RibbonReference, out.RibbonLocation = ribbon.RibbonReference, ribbon.RibbonLocation
        return true
    end
    function world.SpawnActor(_, class)
        assert(class == actorClass and state.loads == 2 * #formation * state.requests)
        local actor, target = object("actor"), object("target")
        actor.removed = false
        actor.SkeletalMeshComponent = target
        state.actors[#state.actors + 1] = actor
        local ordinal = #state.actors
        actor.SetActorHiddenInGame = function(_, hidden) actor.hidden = hidden end
        actor.SetLifeSpan = function(_, seconds) assert(seconds == 130) end
        actor.SetActorEnableCollision = function(_, value) assert(value == false) end
        actor.SetActorTickEnabled = actor.SetActorEnableCollision
        actor.IsActorBeingDestroyed = function() return actor.removed == true end
        actor.K2_DestroyActor = function() assert(not actor.removed) actor.removed = true end
        actor.K2_SetActorTransform = function(_, transform)
            actor.pose = transform
            return ordinal ~= state.failAt
        end
        target.SetMobility = function(_, mode) assert(mode == 2) end
        target.SetCollisionEnabled = function(_, mode) assert(mode == 0) end
        target.SetSimulatePhysics = actor.SetActorEnableCollision
        target.SetComponentTickEnabled = actor.SetActorEnableCollision
        target.SetAnimationMode = function(_, mode) assert(mode == 1) end
        target.SetSkeletalMesh = function(_, mesh) target.SkeletalMesh = mesh end
        target.SetMaterial = function(_, slot, material) assert(slot == 0 and material:IsValid()) end
        return actor
    end
    local ue = { io = {} }
    function ue.io.open(path, mode)
        assert(path:match("/crn%-br406%-preview%-v1%.tsv$") and mode == "rb")
        return { read = function() return state.tableData end, close = function() end }
    end
    ue.StaticFindObject = function(path) return libraries[path] end
    function ue.FindAllOf(class)
        assert(class == "RailVehicleComponent")
        return {}
    end
    local helpers = { GetPlayerController = function() return controller end }
    state.controller, state.ue = controller, ue
    local function log(message) state.log[#state.log + 1] = message end
    local module = assert(loadfile("luas/CRNCollector/Scripts/br406_session.lua"))
    state.session = module(preview, ue, helpers, "test/", log)
    function state.expect(pattern)
        local last = state.log[#state.log]
        assert(last:find(pattern, 1, true), last)
    end
    return state
end

local function ready(state)
    state.session.press()
    state.expect("BR406 ARMED")
    assert(state.requests == 0)
    state.session.press()
    state.expect("REQUEST_RETURNED")
    state.session.press()
    state.expect("WAITING")
    state.available = true
    state.session.press()
    state.expect("READY")
    assert(state.loads == 0 and #state.actors == 0 and state.requests == 1)
end

local success = mock()
ready(success)
success.session.press()
success.expect("CREATED cars=8 meshes=20")
assert(success.session.pending() and #success.actors == 20 and success.requests == 1)
assert(math.abs(success.actors[17].pose.Rotation.Yaw) == 180)
for _, actor in ipairs(success.actors) do assert(actor.hidden == false) end
success.session.press()
success.session.maintain()
success.expect("CLEARED")
for _, actor in ipairs(success.actors) do assert(actor.removed and actor.hidden) end
success.session.press()
assert(success.requests == 1 and #success.actors == 20)

local missing = mock()
missing.entries[8] = nil
missing.session.press()
missing.expect("catalogue missing")
assert(missing.requests == 0 and missing.loads == 0)
local mismatch = mock()
ready(mismatch)
mismatch.assets[cars[8].view].InheritableComponentHandler = nil
mismatch.session.press()
mismatch.expect("LOCKED")
assert(#mismatch.actors == 0)
local rollback = mock()
ready(rollback)
rollback.failAt = 6
rollback.session.press()
rollback.expect("rollback")
rollback.session.maintain()
rollback.expect("CLEARED")
assert(#rollback.actors == 6)
for _, actor in ipairs(rollback.actors) do assert(actor.removed) end
local changed = mock()
ready(changed)
changed.world = object("world", "/Other/Test.Test")
changed.session.press()
changed.expect("world changed")
assert(changed.loads == 0 and #changed.actors == 0)
print("BR406: source-free DLC, 20 visual actors, missing content, mismatch, rollback and cleanup OK")

local remote = mock()
remote.available = true
remote.session.remote("42", poses, "406", cars, 1)
remote.session.remote("42", poses, "406", cars, 1)
remote.expect("NETWORK_CREATED train=42")
local before = remote.actors[1].pose.Translation.X
poses[1].position.X = poses[1].position.X + 120
remote.session.remote("42", poses, "406", cars, 1)
assert(#remote.actors == 20 and remote.actors[1].pose.Translation.X == before + 120)
remote.session.remote(nil)
remote.session.remote(nil)
remote.expect("CLEARED")
for _, actor in ipairs(remote.actors) do assert(actor.removed) end
print("BR406: remote spawn, movement and removal OK")

for _, series in ipairs({ "440", "401" }) do
    local count = series == "440" and 4 or 11
    local mount = series == "440" and "/NWB_DB_BR440/" or "/NWB_DB_ICE1/"
    local formation, frames = {}, {}
    for index = 1, count do
        local unit = series == "401" and (index == 4 or index == 5) and 2 or index
        local reverse = index == count or (series == "440" and index == 3)
        local meshes = { SK_RailVehicle = mount .. "Exterior" .. unit, SK_Interior = mount .. "Interior" .. unit }
        if index == 1 or index == count then meshes.SK_Cab = mount .. "Cab" end
        formation[index] = { unit = tostring(unit), definition = mount .. "RVD_" .. unit,
            view = mount .. "RVV_" .. unit, reverse = reverse, meshes = meshes }
        frames[index] = { position = { X = -index * 1600, Y = 0, Z = 0 }, rotation = { Yaw = reverse and 180 or 0 } }
    end
    local state = mock(formation)
    state.available = true
    state.session.remote("51", frames, series, formation, 1)
    state.session.remote("51", frames, series, formation, 1)
    state.expect("BR" .. series .. " NETWORK_CREATED train=51 cars=" .. count)
    assert(#state.actors == 2 * count + 2)
    assert(state.actors[6].pose.Rotation.Yaw == (series == "440" and 180 or 0))
    state.session.remote("51", frames, series, formation, 2)
    state.session.remote(nil)
    state.expect("CLEARED")
    for _, actor in ipairs(state.actors) do assert(actor.removed) end
    local nextWorld = object("world", "/Other/Test.Test")
    nextWorld.SpawnActor = state.world.SpawnActor
    state.world = nextWorld
    state.session.remote("51", frames, series, formation, 2)
    state.session.remote("51", frames, series, formation, 2)
    state.expect("NETWORK_CREATED train=51")
    assert(state.requests == 2)
end
print("BR440 and BR401: distinct per-car poses, repeated RVD, cleanup and new world OK")

local integrated = mock()
local host = assert(loadfile("luas/tests/collector_host.lua"))(integrated.ue, integrated.controller)
integrated.available = true
for _ = 1, 4 do
    host.preview()
    host.preview()
    host.tick()
end
assert(#integrated.actors == 20 and integrated.requests == 1)
host.train()
host.route()
host.tick()
host.preview()
host.tick()
for _, actor in ipairs(integrated.actors) do assert(actor.removed) end
assert(not next(host.files))
print("BR406: UE4SS hotkey integration OK")