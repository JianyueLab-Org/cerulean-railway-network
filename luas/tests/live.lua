local root = "luas/CRNCollector/Scripts/"
local function object(key)
    return { IsValid = function() return true end, GetAddress = function() return key end }
end
local names = { "422_FrontCabUnit", "432_Pantograph", "432_NoPantograph", "422_RearCabUnit" }
local world, pawn, controller = object(1), object(2), object(3)
local map = "World /KolnAachen/Map/KolnAachenMap.KolnAachenMap"
world.GetFullName = function() return map end
controller.GetWorld = function() return world end
controller.K2_GetPawn = function() return pawn end
pawn.GetVelocity = function() return { X = 100, Y = 0, Z = 0 } end
pawn.K2_GetActorLocation = function() return { X = 10, Y = 20, Z = 30 } end
pawn.K2_GetActorRotation = function() return { Yaw = 90, Pitch = 0, Roll = 0 } end
local ue = { StaticFindObject = function()
    return { GetWorldOriginLocation = function() return { X = -5000, Y = 0, Z = 0 } end }
end }
local models = {}
local attached
pawn.GetAttachedSeatComponent = function() return attached end
for index, unit in ipairs(names) do
    local model, view, component = object(10 + index), object(20 + index), object(30 + index)
    model.IsActorBeingDestroyed = function() return false end
    model.GetViewActor = function() return view end
    model.CreatedFromPtr = object(40 + index)
    local name = "RVD_NRM_DB_BR" .. unit
    model.CreatedFromPtr.GetFullName = function()
        return "Asset /NRM_DB_BR422/Data/RailVehicleDefinition/" .. name .. "." .. name
    end
    model.RailVehiclePhysicsComponent = component
    component.GetOwner = function() return model end
    component.GetLengthBetweenCouplers = function() return 15.77 end
    component.GetForwardsVelocity = function() return 0 end
    component.GetFormation = function() return models end
    view.K2_GetActorLocation = function() return { X = 10000 - 1577 * index, Y = 0, Z = 0 } end
    view.K2_GetActorRotation = pawn.K2_GetActorRotation
    view.GetActorForwardVector = function() return { X = index == 4 and -1 or 1, Y = 0, Z = 0 } end
    view.RailVehicleViewComponent = object(50 + index)
    view.RailVehicleViewComponent.GetRailVehicleComponent = function() return component end
    models[index] = model
end
local seat = object(100)
seat.SeatRole = 1
seat.GetOwner = function() return models[1]:GetViewActor() end
local train = assert(loadfile(root .. "train.lua"))({}, ue)
local helpers = { GetPlayerController = function() return controller end }
local proxyId, proxyPoses, pending
local remote = { pending = function() return pending end }
function remote.remote(id, poses)
    pending = proxyId ~= nil and id == nil
    proxyId, proxyPoses = id, poses
end
local live = assert(loadfile(root .. "live.lua"))(train, ue, helpers, root, print, remote)
assert(live.sample():find("\t-4990\t20\t30\t90\t1\tnone\t",1,true))
local nonce = string.rep("a", 32)
local request, output = nil, ""
ue.io = { open = function(path, mode)
    if mode == "rb" then
        assert(path == root .. "crn-link-in.tsv")
        return { read = function() return request end, close = function() return true end }
    end
    assert(path == root .. "crn-link-out.tsv")
    return { write = function(_, data) output = data return true end, close = function() return true end }
end }
local function packet(stamp, tick)
    return "CRN1\t" .. nonce .. "\t" .. stamp .. "\t" .. tick .. "\t0\t0\nEND\n"
end
request = packet(os.time() - 100, 1)
assert(not live.poll())
request = packet(os.time(), 1)
live.tick(assert(live.poll()))
assert(not live.poll() and output:find("\nEND\t" .. nonce .. "\t1\t", 1, true))
live.arm()
attached = seat
if arg[1] == "--frame" then
    request = packet(os.time(), 2)
    live.tick(assert(live.poll()))
    live.poll()
    io.write(output)
end
assert(live.sample():find("\tbound\t1\t1\t1\t4\t",1,true))
attached = nil
assert(live.sample():find("\tbound\t1\t0\t1\t4\t",1,true))
local original = models[2].GetViewActor
models[2].GetViewActor = function() return nil end
assert(live.sample():find("\tpending\t",1,true))
models[2].GetViewActor = original
for _, model in ipairs(models) do model.IsActorBeingDestroyed = function() return true end end
assert(live.sample():find("\tremoved\t",1,true))
assert(live.sample():find("\tremoved\t",1,true))
local session = assert(output:match("\t(%d+%-%d+)\n$"))
local function peerPacket(tick, worldSession, start)
    local rows = { table.concat({ "CRN1", nonce, os.time(), tick, worldSession, "42" }, "\t") }
    for index = 1, 8 do
        rows[#rows + 1] = table.concat({ start - (index - 1) * 2483, 5, 10, index == 8 and 180 or 0, 0, 0 }, "\t")
    end
    return table.concat(rows, "\n") .. "\nEND\n"
end
request = peerPacket(3, "0", -4900)
live.tick(assert(live.poll()))
assert(not proxyId, "previous world must not display a train")
request = peerPacket(4, session, 500000)
live.tick(assert(live.poll()))
assert(not proxyId, "distant train")
request = peerPacket(5, session, -4900)
live.tick(assert(live.poll()))
assert(proxyId == "42" and #proxyPoses == 8 and proxyPoses[1].position.X == 100)
assert(proxyPoses[8].rotation.Yaw == 180)
live.tick({ expired = true })
assert(not proxyId and pending, "link loss requests cleanup")
live.tick(assert(live.poll()))
assert(not pending and not live.poll(), "finish cleanup even without a running driver client")
world.GetAddress = function() return 888 end
map = "World /Other/Map.Map"
assert(live.sample():find("\toutside\n",1,true))
print("CRN live player, cab, walking, missing view and despawn OK")