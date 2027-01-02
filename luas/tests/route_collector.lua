local records = dofile("luas/CRNCollector/Scripts/records.lua")

local function guid(number)
    return { A = number, B = 0, C = 0, D = 0 }
end

local function valid() return true end

local node = { NodeGuid = guid(-1), JunctionGuid = guid(0) }
function node.GetPosition(_, point)
    point.X, point.Y, point.Z = 10.5, -20, 30
    return true
end

local ribbon = {
    RibbonGuid = guid(3), StartNodeGuid = guid(1), EndNodeGuid = node.NodeGuid,
    bIsShownOn2DMap = true, CachedStartPosition = { X = 0.5, Y = -20, Z = 30 },
    Curve = { IsValid = valid, StartTangent2D = { X = 1, Y = 0 }, Length = 10 }
}
local endpoint = records.node(node, "tile-b")
local segment = records.ribbon(ribbon, "tile-a")
assert(endpoint.id == "FFFFFFFF000000000000000000000000" and not endpoint.junctionId)
assert(segment.endNodeId == endpoint.id and segment.tileId ~= endpoint.tileId)
assert(segment.start.x + segment.tangent.x * segment.lengthCm == endpoint.position.x)
assert(not pcall(records.node, { NodeGuid = guid(0), GetPosition = node.GetPosition }, "tile-b"))

local function class(name)
    return function() return { GetFName = function() return name end } end
end
local junction = {
    GetClass = class("NetworkTurnoutJunction"), JctGuid = guid(4), bManuallyControlled = false,
    IngoingRibbonConnection = { RibbonGuid = ribbon.RibbonGuid, Start = false },
    OutgoingRibbonConnection = { RibbonGuid = guid(5), Start = true },
    TurnoutRibbonConnection = { RibbonGuid = guid(6), Start = true }
}
local switch = records.junction(junction, "tile-b")
assert(switch.ports.IngoingRibbonConnection.ribbonId == segment.id)
assert(switch.ports.IngoingRibbonConnection.start == false and not switch.currentState)

ribbon.IsValid = valid
local signal = {
    PropertyGuid = guid(7), SignalId = "P 12", SignalDisplayID = "P12", Location = 0.75,
    GetOwner = function() return ribbon end, GetClass = class("SignalModel"),
    GetDirectionOnRibbon = function() return 0 end, GetRouteCount = function() return 3 end,
    bBidirectional = false, bHiddenOnRouteMap = false
}
local first = records.signal(signal, ribbon)
signal.PropertyGuid = guid(8)
local second = records.signal(signal, ribbon)
assert(first.number == second.number and first.id ~= second.id and first.direction == 0)
signal.PropertyGuid, signal.bBidirectional = guid(0), true
local fallback = records.signal(signal, ribbon)
assert(fallback.id:match("^anchor:") and fallback.direction == nil and fallback.ribbonId == segment.id)
local actor = {
    GetFullName = function() return "TrackNetworkActor /Route/Tracks_x-4_y9.Map:Tile" end,
    WorldLocation = { X = -400000, Y = 900000, Z = 0 }, GetFName = function() return "Lever_1" end,
    K2_GetActorLocation = function() return { X = 25, Y = -3, Z = 30 } end
}
local tile = records.tile(actor)
assert(tile.gridX == -4 and tile.gridY == 9)
local lever = { JunctionReference = { JunctionReference = guid(4) }, GetJunctionStateCount = function() return 2 end }
local handle = records.lever(lever, actor, actor.WorldLocation)
assert(handle.junctionId == switch.id and handle.position.x == -399975 and handle.position.y == 899997)

local capture = dofile("luas/CRNCollector/Scripts/capture.lua")
local stream = capture.new("/Route/Test.Test", "2027-01-02T00:00:00Z")
stream.add(segment)
assert(stream.report.unresolved.node == 2)
stream.add(endpoint)
stream.add(endpoint)
assert(stream.report.unresolved.node == 1 and stream.report.duplicateIds.node == 1)
stream.add(switch)
stream.add(handle)
assert(stream.report.unresolved.ribbon == 2 and stream.report.unresolved.junction == 0)
local batch = stream.drain(false)
assert(batch:find('"routeId":"/Route/Test"') and not batch:find('"summary"'))
assert(stream.drain(false) == "")
first.displayId = 'P"\\\n\t\0'
stream.add(first)
stream.add(second)
stream.add(fallback)
assert(not pcall(stream.add, { kind = "signal", location = 0/0 }))
local last = stream.drain(true)
assert(last:find('P\\"\\\\\\u000A\\u0009\\u0000', 1, true))
assert(last:find('"kind":"summary"') and stream.report.counts.signal == 3)
assert(stream.report.issues.fallbackSignalId == 1 and not stream.report.duplicateIds.signal)
assert(stream.report.issues.repeatedSignalNumber == 2)

local function address(key) return function() return key end end
local world = { IsValid = valid, GetAddress = address(9911234) }
local otherWorld = { IsValid = valid, GetAddress = address(9911235) }
function world.GetFullName() return "World /Route/Test.Test" end
function otherWorld.GetFullName() return "World /Other/Map.Map" end
local levelWorld = { IsValid = valid, GetAddress = address(9911238) }
function levelWorld.GetFullName() return "World /Route/Tracks_x-4_y9.Map" end
local foreignTile = {
    IsValid = valid, GetWorld = function() return otherWorld end,
    GetFullName = function() return "TrackNetworkActor /Other/Tracks_x-4_y9.Map:Tile" end
}
local function levelOf(owner)
    return function() return { IsValid = valid, OwningWorld = owner } end
end
actor.IsValid, actor.GetWorld, actor.GetClass = valid, function() return levelWorld end, class("SignalActor")
actor.Nodes, actor.Ribbons, actor.Junctions = { node }, { ribbon }, { junction }
local staleTile = setmetatable({ GetOuter = levelOf(otherWorld) }, { __index = actor })
local streamedActor = setmetatable({
    GetOuter = levelOf(world), GetFullName = function() return "Lever /Shared/Signals.Map:Lever" end,
    GetWorld = function() error("actor world unavailable") end
}, { __index = actor })
node.IsValid, junction.IsValid = valid, valid
ribbon.GetAddress = address(9911236)
signal.IsValid, signal.GetAddress = valid, address(9911237)
local ownerRibbon = { IsValid = valid, GetAddress = address(9911239), RibbonGuid = ribbon.RibbonGuid }
signal.GetOwner = function() return ownerRibbon end
lever.IsValid, lever.GetOwner = valid, function() return streamedActor end
local model = { IsValid = valid, GetOwner = lever.GetOwner }
function model.GetSignalModel(_, out)
    out.SignalModel = signal
    return true
end
local foreignSignal = setmetatable({
    GetOwner = function() return { IsValid = valid, RibbonGuid = guid(42) } end
}, { __index = signal })
local objects = {
    TrackNetworkActor = { foreignTile, staleTile, actor }, NetworkSignalProperty = { foreignSignal, signal },
    NetworkSignalComponent = { model }, JunctionLeverComponent = { lever }
}
local ue = {}
function ue.FindAllOf(name) return assert(objects[name]) end
function ue.StaticFindObject(path)
    assert(path == "/Script/Engine.Default__GameplayStatics")
    return { GetWorldOriginLocation = function(_, _) return actor.WorldLocation end }
end
local newScan = assert(loadfile("luas/CRNCollector/Scripts/scan.lua"))(records, ue)
local scene = capture.new("/Route/Test.Test", "2027-01-02T00:00:00Z")
local step = newScan(world, scene)
assert(not pcall(step, otherWorld, {}))
local ticks = 1
while not step(world, {}) do
    ticks = ticks + 1
    assert(ticks < 20)
end
assert(scene.report.counts.tile == 1, "streamed route tile was dropped or foreign tile included")
for kind, count in pairs(scene.report.counts) do assert(count == 1, kind) end
assert(scene.report.issues.outsideWorld == 2 and scene.report.issues.routePackageMatch == 1)
assert(scene.report.issues.levelWorldMatch == 2 and scene.report.issues.actorWorldRead == 2)
assert(scene.report.issues.signalOutsideTiles == 1 and scene.report.unresolved.signal == 0)
assert(not scene.drain(true):find("991123", 1, true))

actor.Junctions = {}
node.GetRibbonCount = function() return 3 end
node.GetJunction = function() return junction end
local linkedScene = capture.new("/Route/Test.Test", "2027-01-02T00:00:00Z")
local linkedStep = newScan(world, linkedScene)
for _ = 1, 20 do if linkedStep(world, {}) then break end end
assert(linkedScene.report.counts.junction == 1 and linkedScene.report.issues.nodeJunctionFallback == 1)
assert(linkedScene.report.unresolved.junction == 0 and not linkedScene.report.duplicateIds.junction)
actor.Junctions = { junction }

local currentWorld = world
local controller = { IsValid = valid, GetWorld = function() return currentWorld end }
local host = assert(loadfile("luas/tests/collector_host.lua"))(ue, controller)
local files, published, press, tick = host.files, host.published, host.route, host.tick
tick()
assert(not next(files))
press()
press()
host.train()
for _ = 1, 12 do tick() end
assert(#published == 1 and published[1]:find("crn-route-", 1, true))
local output = files[published[1]].data
assert(output:match('^%{[^\n]+"kind":"manifest"') and output:match('"kind":"summary"[^\n]*\n$'))
press()
tick()
currentWorld = otherWorld
tick()
tick()
assert(#published == 1)
local partial = false
for path, file in pairs(files) do
    if path:match("%.part$") then partial = file.closed and not file.data:find('"kind":"summary"') end
end
assert(partial, "world change must leave only a closed partial file")
currentWorld = world
press()
for _ = 1, 12 do tick() end
assert(#published == 2 and published[1] ~= published[2])
if arg[1] == "--jsonl" then io.write(output) end
print("route collector: geometry, devices, capture stream, world scan and UE4SS entry OK")