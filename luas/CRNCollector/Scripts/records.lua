local records = {}

local function guid(value)
    if not value then return nil end
    local encoded = string.format("%08X%08X%08X%08X", value.A & 0xffffffff, value.B & 0xffffffff,
        value.C & 0xffffffff, value.D & 0xffffffff)
    if encoded ~= "00000000000000000000000000000000" then return encoded end
end

local function position(vector)
    return { x = assert(vector.X), y = assert(vector.Y), z = vector.Z }
end

local function text(value)
    if type(value) == "string" then return value end
    if value then return value:ToString() end
end

local function className(object)
    return text(object:GetClass():GetFName())
end

function records.tile(actor)
    local path = actor:GetFullName():match("^%S+ (.+)$")
    assert(path and path ~= "", "missing tile path")
    local tileX, tileY = path:match("_x(%-?%d+)_y(%-?%d+)")
    return {
        kind = "tile", id = path, gridX = tonumber(tileX), gridY = tonumber(tileY),
        worldLocation = position(actor.WorldLocation)
    }
end

function records.node(node, tileId)
    local point = {}
    local located = node:GetPosition(point)
    return {
        kind = "node", id = assert(guid(node.NodeGuid), "missing NodeGuid"), tileId = tileId,
        position = located and position(point) or nil, junctionId = guid(node.JunctionGuid)
    }
end

function records.ribbon(ribbon, tileId)
    local curve = ribbon.Curve
    local record = {
        kind = "ribbon", id = assert(guid(ribbon.RibbonGuid), "missing RibbonGuid"), tileId = tileId,
        startNodeId = assert(guid(ribbon.StartNodeGuid), "missing StartNodeGuid"),
        endNodeId = assert(guid(ribbon.EndNodeGuid), "missing EndNodeGuid"),
        shownOnMap = ribbon.bIsShownOn2DMap, start = position(ribbon.CachedStartPosition)
    }
    if curve and curve:IsValid() then
        local tangent = curve.StartTangent2D
        record.tangent = { x = assert(tangent.X), y = assert(tangent.Y) }
        record.lengthCm = assert(curve.Length)
    end
    return record
end

local turnout = { "IngoingRibbonConnection", "OutgoingRibbonConnection" }
local crossing = { "IngoingRibbonConnection1", "OutgoingRibbonConnection1",
    "IngoingRibbonConnection2", "OutgoingRibbonConnection2" }
local junctionPorts = {
    NetworkTurnoutJunction = { turnout[1], turnout[2], "TurnoutRibbonConnection" },
    Network3WayJunction = { turnout[1], turnout[2], "TurnoutRibbon1Connection", "TurnoutRibbon2Connection" },
    NetworkCrossingJunction = crossing,
    NetworkSingleSlipJunction = { "CrossingRibbonConnection1", "CrossingRibbonConnection2",
        "SlippingRibbonConnection", table.unpack(crossing) },
    NetworkDoubleSlipJunction = { "CrossingRibbonConnection1", "CrossingRibbonConnection2",
        "CrossingRibbonConnection3", "CrossingRibbonConnection4", "SlippingRibbonConnection1",
        "SlippingRibbonConnection2", table.unpack(crossing) }
}

function records.junction(junction, tileId)
    local class = className(junction)
    local ports = {}
    for _, field in ipairs(junctionPorts[class] or {}) do
        local connection = junction[field]
        local ribbonId = guid(connection.RibbonGuid)
        if ribbonId then ports[field] = { ribbonId = ribbonId, start = connection.Start } end
    end
    return {
        kind = "junction", id = assert(guid(junction.JctGuid), "missing JctGuid"), tileId = tileId,
        class = class, manual = junction.bManuallyControlled, ports = ports
    }
end

function records.signal(property, ribbon)
    local ribbonId = assert(guid(ribbon.RibbonGuid), "signal without RibbonGuid")
    local number = text(property.SignalId) or ""
    local location = assert(property.Location, "signal without location")
    local bidirectional = property.bBidirectional
    local direction = not bidirectional and property:GetDirectionOnRibbon() or nil
    local propertyId = guid(property.PropertyGuid)
    local id = propertyId or string.format("anchor:%s:%.9g:%s:%s", ribbonId, location,
        bidirectional and "both" or tostring(direction), number)
    return {
        kind = "signal", id = id, ribbonId = ribbonId, number = number,
        displayId = text(property.SignalDisplayID), class = className(property), location = location,
        bidirectional = bidirectional, direction = direction, hidden = property.bHiddenOnRouteMap,
        routeCount = property:GetRouteCount()
    }
end

local function actorPosition(actor, origin)
    local point = actor:K2_GetActorLocation()
    return { x = point.X + origin.X, y = point.Y + origin.Y, z = point.Z + origin.Z }
end

function records.lever(lever, actor, origin)
    return {
        kind = "lever", junctionId = assert(guid(lever.JunctionReference.JunctionReference), "unlinked lever"),
        actorName = text(actor:GetFName()), manual = lever.bManualLever, stateCount = lever:GetJunctionStateCount(),
        position = actorPosition(actor, origin)
    }
end

function records.signalModel(signalId, actor, origin)
    return {
        kind = "signalModel", signalId = signalId, class = className(actor), position = actorPosition(actor, origin)
    }
end

return records