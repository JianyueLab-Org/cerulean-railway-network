local records, ue = ...
local groups = {
    { field = "Nodes", read = records.node },
    { field = "Ribbons", read = records.ribbon },
    { field = "Junctions", read = records.junction }
}
local stages = { "TrackNetworkActor", "NetworkSignalProperty", "NetworkSignalComponent", "JunctionLeverComponent" }

local function owningWorldKey(actor)
    local level = actor:GetOuter()
    if not level or not level:IsValid() then return end
    local owner = level.OwningWorld
    if owner and owner:IsValid() then return owner:GetAddress() end
end

local function newScan(world, stream)
    local worldKey = world:GetAddress()
    local routeRoot = world:GetFullName():match("^%S+ (/[^/]+/)")
    local ribbons, signals = {}, {}
    local stage, objects, index = 1, nil, 1
    local tileId, groupIndex, memberIndex

    local function inWorld(actor)
        if not actor or not actor:IsValid() then
            stream.issue("invalidActor")
            return false
        end
        local ok, matches = pcall(function()
            local owner = actor:GetWorld()
            return owner and owner:IsValid() and owner:GetAddress() == worldKey
        end)
        if ok and matches then return true end
        if not ok then stream.issue("actorWorldRead", matches) end
        local name = actor:GetFullName()
        local readable, levelWorld = pcall(owningWorldKey, actor)
        if readable and levelWorld then
            if levelWorld == worldKey then
                stream.issue("levelWorldMatch", name)
                return true
            end
        elseif routeRoot and routeRoot ~= "/Game/" and name:match("^%S+ (/[^/]+/)") == routeRoot
            and not name:find("Default__", 1, true) and not name:find("Archetype", 1, true) then
            stream.issue("routePackageMatch", name)
            return true
        end
        stream.issue("outsideWorld", name)
        return false
    end

    local function readMember(member, group)
        assert(member and member:IsValid(), "invalid tile member")
        local record = group.read(member, tileId)
        stream.add(record)
        if record.kind == "ribbon" then ribbons[record.id] = true end
    end

    local function readNodeJunction(node)
        if node:GetRibbonCount() <= 2 then return end
        local junction = node:GetJunction()
        if not junction or not junction:IsValid() then return end
        local record = records.junction(junction, tileId)
        if not stream.hasJunction(record.id) then
            stream.add(record)
            stream.issue("nodeJunctionFallback")
        end
    end

    local function readTile(actor)
        if not tileId then
            if not inWorld(actor) then return true end
            local tile = records.tile(actor)
            stream.add(tile)
            tileId, groupIndex, memberIndex = tile.id, 1, 1
        end
        local group = groups[groupIndex]
        local members = actor[group.field] or {}
        if memberIndex > #members then
            groupIndex, memberIndex = groupIndex + 1, 1
            return groupIndex > #groups
        end
        local member = members[memberIndex]
        local ok, failure = pcall(readMember, member, group)
        memberIndex = memberIndex + 1
        if not ok then
            stream.issue(group.field, failure)
        elseif group.field == "Nodes" and #(actor.Junctions or {}) == 0 then
            local linked, detail = pcall(readNodeJunction, member)
            if not linked then stream.issue("nodeJunctionRead", detail) end
        end
        return false
    end

    local function readDevice(object, origin)
        if stage == 2 then
            local owner = object:GetOwner()
            if not owner or not owner:IsValid() then
                stream.issue("signalWithoutOwner")
                return
            end
            local signal = records.signal(object, owner)
            if ribbons[signal.ribbonId] then
                stream.add(signal)
                signals[object:GetAddress()] = signal.id
            else
                stream.issue("signalOutsideTiles", signal.ribbonId)
            end
            return
        end
        local actor = object:GetOwner()
        if not inWorld(actor) then return end
        if stage == 3 then
            local out = {}
            local model = object:GetSignalModel(out) and rawget(out, "SignalModel")
            if model and model:IsValid() then
                local id = signals[model:GetAddress()]
                if id then
                    stream.add(records.signalModel(id, actor, origin))
                    return
                end
            end
            stream.issue("unlinkedSignalModel")
        else
            stream.add(records.lever(object, actor, origin))
        end
    end

    return function(currentWorld, controller)
        assert(currentWorld:GetAddress() == worldKey, "world changed during capture")
        local deadline = os.clock() + 0.005
        local class = stages[stage]
        if not objects then
            objects = ue.FindAllOf(class) or {}
            print(string.format("[CRN] %s: %d candidates\n", class, #objects))
        end
        local origin
        if stage >= 3 then
            local gameplay = ue.StaticFindObject("/Script/Engine.Default__GameplayStatics")
            origin = gameplay:GetWorldOriginLocation(controller)
        end
        for _ = 1, 128 do
            if index > #objects then
                if stage == #stages then return true end
                stage, objects, index = stage + 1, nil, 1
                break
            end
            local object = objects[index]
            local finished = true
            if object and object:IsValid() then
                local ok, result = pcall(stage == 1 and readTile or readDevice, object, origin)
                if not ok then
                    stream.issue(class, result)
                elseif stage == 1 then
                    finished = result == true
                end
            else
                stream.issue("invalidObject")
            end
            if finished then index, tileId = index + 1, nil end
            if os.clock() >= deadline then break end
        end
        return false
    end
end

return newScan