local preview = {}
local mount = "/KAH_DB_ICE3M/"
local slots = { "SK_RailVehicle", "SK_Interior", "SK_Cab", "SK_Coupler" }

function preview.parse(data)
    assert(#data <= 16384 and not data:find("%z"), "invalid BR406 table size or encoding")
    local lines = {}
    for line in data:gsub("\r\n", "\n"):gmatch("([^\n]*)\n") do lines[#lines + 1] = line end
    assert(data:sub(-1) == "\n" and #lines == 9 and lines[1] == "crn.br406.preview.v1", "invalid BR406 table")
    local cars, seen, offset = {}, {}, 0
    for index = 1, 8 do
        local fields = {}
        for field in (lines[index + 1] .. "\t"):gmatch("([^\t]*)\t") do fields[#fields + 1] = field end
        local ends = index == 1 or index == 8
        local label = "BR406 car " .. index .. ": "
        assert(#fields == (ends and 9 or 7) and fields[1] == tostring(index), label .. "invalid columns or order")
        local distance = tonumber(fields[2])
        assert(distance and (index == 1 and distance == 0 or index > 1 and distance >= 2000 and distance <= 3000),
            label .. "bad origin distance")
        assert(fields[3] == "0" or fields[3] == "1", label .. "invalid orientation")
        local unit = fields[4]:match("/RVD_KAH_DB_ICE3M_([A-Za-z]+%-%d)%.")
        assert(unit and not seen[unit] and (unit:match("^EndCar") ~= nil) == ends, label .. "invalid unit")
        seen[unit] = true
        local definition, view = "RVD_KAH_DB_ICE3M_" .. unit, "RVV_KAH_DB_ICE3M_" .. unit
        assert(fields[4] == mount .. "Data/RailVehicleDefinition/" .. definition .. "." .. definition,
            label .. "invalid definition")
        assert(fields[5] == mount .. "View/" .. view .. "." .. view .. "_C", label .. "invalid view")
        offset = offset + distance
        local car = { definition = fields[4], view = fields[5], unit = unit, reverse = fields[3] == "1",
            offsetCm = offset, meshes = {} }
        for column = 6, #fields do
            local mesh = fields[column]
            local folder, name, object = mesh:match("^/KAH_DB_ICE3M/View/Models/([%w_/-]*)(SK_[%w_-]+)%.([%w_-]+)$")
            assert(name and name == object and (folder == "" or folder == "Interiors/"), label .. "invalid mesh")
            car.meshes[slots[column - 5]] = mesh
        end
        cars[index] = car
    end
    return cars
end

local function scalar(out)
    local key, value = next(out)
    assert(key ~= nil and next(out, key) == nil, "unknown track output")
    return value
end

local function sample(network, controller, ribbon, direction, distance)
    local guid = ribbon.RibbonReference
    local seed = { RibbonReference = { A = guid.A, B = guid.B, C = guid.C, D = guid.D },
        RibbonLocation = ribbon.RibbonLocation }
    local point, success, remaining = {}, {}, {}
    network:AdvanceTrackLocation(controller, seed, distance, direction, point, success, remaining)
    local rest = scalar(remaining)
    assert(scalar(success) == true and type(rest) == "number" and rest >= 0 and rest <= 0.01,
        "track incomplete at " .. distance .. " cm; remaining=" .. tostring(rest))
    local transform = {}
    assert(network:GetTransformAtTrackLocation(controller, point, transform) == true, "missing track transform")
    local location = assert(rawget(transform, "Translation"), "missing track translation")
    return { X = location.X, Y = location.Y, Z = location.Z }
end

local function length(first, second)
    return math.sqrt((first.X - second.X)^2 + (first.Y - second.Y)^2 + (first.Z - second.Z)^2)
end

function preview.poses(cars, network, controller, ribbon, direction)
    local poses = {}
    for index, car in ipairs(cars) do
        local distance = 3000 + cars[#cars].offsetCm - car.offsetCm
        local center = sample(network, controller, ribbon, direction, distance)
        local before = sample(network, controller, ribbon, direction, distance - 600)
        local after = sample(network, controller, ribbon, direction, distance + 600)
        assert(math.abs(length(before, after) - 1200) < 60, "bad track tangent at car " .. index)
        if index > 1 then
            local expected = car.offsetCm - cars[index - 1].offsetCm
            assert(math.abs(length(poses[index - 1].position, center) - expected) < 100,
                "discontinuous track at car " .. index)
        end
        if car.reverse then before, after = after, before end
        local dx, dy, dz = after.X - before.X, after.Y - before.Y, after.Z - before.Z
        local horizontal = math.sqrt(dx * dx + dy * dy)
        assert(horizontal > 1, "vertical track")
        poses[index] = { position = center, rotation = {
            Yaw = math.deg(math.atan(dy, dx)), Pitch = math.deg(math.atan(dz, horizontal)), Roll = 0
        } }
    end
    return poses
end

local function valid(object)
    return object and object:IsValid()
end

local function name(value)
    if type(value) == "string" then return value end
    return value:ToString()
end

function preview.each(array, limit, visit)
    local count = #array
    assert(count <= limit, "array exceeds budget: " .. count)
    for index = 1, count do
        local item = array[index]
        local ok, kind = pcall(function() return item:type() end)
        if ok and (kind == "RemoteUnrealParam" or kind == "LocalUnrealParam") then item = item:get() end
        visit(item)
    end
end

local function sceneNodes(view)
    local chain, nodes, children = {}, {}, {}
    while valid(view) and view:IsA("/Script/Engine.BlueprintGeneratedClass") do
        assert(#chain < 8, "view inheritance limit")
        table.insert(chain, 1, view)
        view = view:GetSuperStruct()
    end
    for _, class in ipairs(chain) do
        local script = class.SimpleConstructionScript
        if valid(script) then
            preview.each(script.AllNodes, 256, function(node)
                assert(valid(node), "invalid view node")
                local component = node.ComponentTemplate
                if not valid(component) or not component:IsA("/Script/Engine.SceneComponent") then return end
                local key = name(node.InternalVariableName)
                assert(not nodes[key], "duplicate view node: " .. key)
                nodes[key] = { owner = class:GetAddress(), component = component, socket = name(node.AttachToName),
                    parent = name(node.ParentComponentOrVariableName), address = node:GetAddress() }
                preview.each(node.ChildNodes, 256, function(child)
                    local address = child:GetAddress()
                    assert(not children[address], "multiple attachment parents: " .. key)
                    children[address] = key
                end)
            end)
        end
        local handler = class.InheritableComponentHandler
        if valid(handler) then
            local replaced = {}
            preview.each(handler.Records, 256, function(record)
                local key = name(record.ComponentKey.SCSVariableName)
                local entry = nodes[key]
                if not entry then return end
                local owner = record.ComponentKey.OwnerClass
                assert(not replaced[key] and valid(owner) and owner:GetAddress() == entry.owner,
                    "ambiguous inherited component: " .. key)
                replaced[key] = true
                entry.component = record.ComponentTemplate
            end)
        end
    end
    for _, entry in pairs(nodes) do entry.parent = children[entry.address] or entry.parent end
    return nodes
end

local function nativeParents(view)
    local defaults = view:GetCDO()
    assert(valid(defaults), "view defaults missing")
    local parents = {}
    local function visit(component, depth)
        if not valid(component) then return "None" end
        assert(depth < 16, "native parent cycle or limit")
        local key = name(component:GetFName())
        assert(not parents[key] or parents[key].component:GetAddress() == component:GetAddress(),
            "duplicate native parent: " .. key)
        parents[key] = { component = component, parent = visit(component.AttachParent, depth + 1),
            socket = name(component.AttachSocketName) }
        return key
    end
    visit(defaults.RootComponent, 0)
    visit(defaults.RailVehicleViewComponent, 0)
    return parents
end

function preview.parts(car, view, mathLibrary)
    local nodes, native = sceneNodes(view), nil
    local poses, visiting = {}, {}
    local function relative(key, depth)
        if poses[key] then return poses[key] end
        assert(depth < 16 and not visiting[key], "attachment cycle or limit: " .. key)
        visiting[key] = true
        local entry = nodes[key]
        if not entry then
            native = native or nativeParents(view)
            entry = assert(native[key], "missing attachment: " .. key)
        end
        local component = entry.component
        assert(valid(component) and component:IsA("/Script/Engine.SceneComponent"), "invalid attachment: " .. key)
        assert(entry.socket == "None" or entry.socket == "", "unsupported socket: " .. key .. ":" .. entry.socket)
        assert(component.bAbsoluteLocation == false and component.bAbsoluteRotation == false
            and component.bAbsoluteScale == false, "unsupported absolute transform: " .. key)
        local pose = mathLibrary:MakeTransform(component.RelativeLocation, component.RelativeRotation,
            component.RelativeScale3D)
        if entry.parent ~= "None" and entry.parent ~= "" then
            pose = mathLibrary:ComposeTransforms(pose, relative(entry.parent, depth + 1))
        end
        poses[key] = pose
        return pose
    end

    local parts = {}
    for _, key in ipairs(slots) do
        local expected = car.meshes[key]
        if expected then
            local entry = assert(nodes[key], "missing captured slot: " .. key)
            local component = entry.component
            assert(valid(component) and component:IsA("/Script/Engine.SkeletalMeshComponent"), "not skeletal: " .. key)
            assert(component.bVisible == true and component.bHiddenInGame == false, "hidden template: " .. key)
            local mesh = component.SkeletalMesh
            assert(valid(mesh) and mesh:IsA("/Script/Engine.SkeletalMesh"), "missing mesh: " .. key)
            local actual = mesh:GetFullName():match("^%S+ (/.+)$")
            assert(actual == expected, "mesh mismatch: " .. key .. " got " .. tostring(actual))
            local materials, count = {}, component:GetNumMaterials()
            assert(count >= 0 and count <= 32, "invalid material count")
            for slot = 0, count - 1 do
                local material = component:GetMaterial(slot)
                if valid(material) then materials[slot] = material end
            end
            parts[#parts + 1] = { key = key, mesh = mesh, materials = materials, pose = relative(key, 0) }
        end
    end
    return parts
end

return preview