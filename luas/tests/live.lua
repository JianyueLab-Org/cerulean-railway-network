local root = "luas/CRNCollector/Scripts/"
local function object(key)
    return { IsValid = function() return true end, GetAddress = function() return key end }
end
local series = arg[2] or "422"
local originalRoute = "/KolnAachen/Map/KolnAachenMap"
local newRoute = "/NurnbergWurzburg/Map/NuernbergWuerzburgMap"
local route = originalRoute
local prefix = "/NRM_DB_BR422/Data/RailVehicleDefinition/RVD_NRM_DB_BR"
local names = { "422_FrontCabUnit", "432_Pantograph", "432_NoPantograph", "422_RearCabUnit" }
local gap = 1577
if series == "440" then
    route, gap = newRoute, 1640
    prefix = "/NWB_DB_BR440/Data/RailVehicleDefinition/RVD_NWB_DB_BR"
    names = { "440_0", "441_0", "441_5", "440_5" }
elseif series == "401" then
    route, gap = newRoute, 2640
    prefix = "/NWB_DB_ICE1/Data/RVD/RVD_NWB_DB_ICE1_"
    names = { "401_Head1", "Coach_802", "Coach_802_WON2", "Coach_802", "Coach_802", "Coach_802_9",
        "Coach_804", "Coach_803", "Coach_801_WON12", "Coach_801", "401_Head2" }
end
local world, pawn, controller = object(1), object(2), object(3)
local map = "World " .. route .. "." .. route:match("([^/]+)$")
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
    local path = prefix .. unit
    model.CreatedFromPtr.GetFullName = function()
        return "Asset " .. path .. "." .. path:match("([^/]+)$")
    end
    model.RailVehiclePhysicsComponent = component
    component.GetOwner = function() return model end
    component.GetLengthBetweenCouplers = function() return gap / 100 end
    component.GetForwardsVelocity = function() return 0 end
    component.GetFormation = function() return models end
    local reverse = index == #names or (series == "440" and index == 3)
    view.K2_GetActorLocation = function() return { X = 10000 - gap * index, Y = 0, Z = 0 } end
    view.K2_GetActorRotation = function() return { Yaw = reverse and 180 or 0, Pitch = 0, Roll = 0 } end
    view.GetActorForwardVector = function() return { X = reverse and -1 or 1, Y = 0, Z = 0 } end
    view.RailVehicleViewComponent = object(50 + index)
    view.RailVehicleViewComponent.GetRailVehicleComponent = function() return component end
    models[index] = model
end
local seat = object(100)
seat.SeatRole = 1
seat.GetOwner = function() return models[1]:GetViewActor() end
local train = assert(loadfile(root .. "train.lua"))({}, ue)
local helpers = { GetPlayerController = function() return controller end }
local proxyId, proxyPoses, pending, proxySeries, proxyCars
local remote = { pending = function() return pending end }
function remote.remote(id, poses, remoteType, cars)
    pending = proxyId ~= nil and id == nil
    proxyId, proxyPoses = id, poses
    proxySeries, proxyCars = remoteType, cars
end
local catalog = assert(io.open("protocols/playtest-v2.tsv", "rb"))
local live = assert(loadfile(root .. "live.lua"))(train, ue, helpers, root, print, remote, catalog:read("*a"))
catalog:close()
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
    return "CRN2\t" .. nonce .. "\t" .. stamp .. "\t" .. tick .. "\t0\t0\t" .. route .. "\t0\nEND\n"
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
assert(live.sample():find("\tbound\t1\t1\t1\t" .. #names .. "\t0\t" .. series .. "\n",1,true))
attached = nil
assert(live.sample():find("\tbound\t1\t0\t1\t" .. #names .. "\t0\t" .. series .. "\n",1,true))
local original = models[2].GetViewActor
models[2].GetViewActor = function() return nil end
assert(live.sample():find("\tpending\t",1,true))
models[2].GetViewActor = original
for _, model in ipairs(models) do model.IsActorBeingDestroyed = function() return true end end
assert(live.sample():find("\tremoved\t",1,true))
assert(live.sample():find("\tremoved\t",1,true))
local session = assert(output:match("\t(%d+%-%d+)\n$"))
local function peerPacket(tick, worldSession, start, remoteType, count)
    local header = { "CRN2", nonce, os.time(), tick, worldSession, "42", route, remoteType or "406" }
    local rows = { table.concat(header, "\t") }
    local size = count or 8
    local spacing = size == 4 and 1640 or size == 11 and 2640 or 2483
    for index = 1, size do
        rows[#rows + 1] = table.concat({ start - (index - 1) * spacing, 5, 10, index == size and 180 or 0, 0, 0 }, "\t")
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
route = route == originalRoute and newRoute or originalRoute
map = "World " .. route .. "." .. route:match("([^/]+)$")
assert(live.sample():find("\toutside\n",1,true), "new map must not report to old room")
request = packet(os.time(), 6)
live.tick(assert(live.poll()))
assert(live.sample():find(route,1,true))
assert(not live.poll())
session = assert(output:match("\t(%d+%-%d+)\n$"))
request = peerPacket(7, session, -4900, "440", 4)
live.tick(assert(live.poll()))
assert(proxySeries == "440" and #proxyPoses == 4 and proxyCars[3].reverse)
assert(proxyCars[1].meshes.SK_RailVehicle:find("440-5+0", 1, true))
request = peerPacket(8, session, -4900, "401", 11)
live.tick(assert(live.poll()))
assert(proxySeries == "401" and #proxyPoses == 11 and proxyCars[2].definition == proxyCars[5].definition)
assert(proxyCars[11].view:find("401_5",1,true))
request = peerPacket(9, session, -4900, "401", 4)
assert(not live.poll(), "wrong count for series")
print("CRN live player, cab, walking, missing view and despawn OK")