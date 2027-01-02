local train, ue, helpers, root, log, remote, catalogData = ...
local bridge = {}
local serial, worldKey, generation, binding, armed = 0, nil, 0, nil, false
local sequence, lastError = 0, nil
local started = os.time()
local lastRequest, lastTick, heartbeat, response
local removed, cleanupPending
local linkWorld, localPlayer, localOrigin
local routes, vehicles, selected = {}, {}, nil
local views = {}
if not catalogData then
    local file = assert(ue.io.open(root .. "Scripts/playtest-v2.tsv", "rb"))
    catalogData = file:read(32769)
    file:close()
end
assert(catalogData and #catalogData <= 32768, "invalid catalog")
for row in catalogData:gmatch("[^\r\n]+") do
    local fields = {}
    for field in row:gmatch("[^\t]+") do fields[#fields + 1] = field end
    local kind, key, value, flag, path = table.unpack(fields)
    if kind == "route" then
        routes[key] = true
    elseif kind == "view" then
        assert(not views[key] and (#fields == 5 or #fields == 6), "invalid local view")
        views[key] = fields
    else
        assert(kind == "car" and key:match("^%d%d%d$") and value:match("^%d+$"), "bad vehicle catalog")
        local list = vehicles[key] or {}
        local asset = assert(path:match("/(RVD_[%w_%-]+)$"), "bad RVD path")
        list[#list + 1] = { definition = path .. "." .. asset, reverse = flag == "1", vehicleId = value, unit = asset }
        vehicles[key] = list
    end
end

local function meshPath(mount, path)
    local asset = assert(path:match("^[%w_]+/([%w_+%-]+)$"), "invalid local mesh")
    return mount .. "View/Models/" .. path .. "." .. asset
end

for _, list in pairs(vehicles) do
    for _, car in ipairs(list) do
        local fields = views[car.vehicleId]
        if fields then
            local mount = assert(car.definition:match("^(/[%w_]+/)"))
            local view = assert(fields[3]:match("^RVV_[%w_%-]+$"))
            car.view = mount .. "View/" .. view .. "." .. view .. "_C"
            car.meshes = { SK_RailVehicle = meshPath(mount, fields[4]), SK_Interior = meshPath(mount, fields[5]) }
            if fields[6] then car.meshes.SK_Cab = meshPath(mount, fields[6]) end
        end
    end
end

local function valid(object)
    return object and object:IsValid()
end

local function originOf(controller)
    local gameplay = ue.StaticFindObject("/Script/Engine.Default__GameplayStatics")
    return gameplay:GetWorldOriginLocation(controller)
end

local function pose(actor, origin)
    local point, rotation = actor:K2_GetActorLocation(), actor:K2_GetActorRotation()
    return { point.X + origin.X, point.Y + origin.Y, point.Z + origin.Z,
        rotation.Yaw, rotation.Pitch, rotation.Roll }
end

local function line(values)
    local fields = {}
    for index, value in ipairs(values) do
        if type(value) == "number" then
            assert(math.abs(value) < math.huge, "invalid position")
            fields[index] = string.format("%.9f", value):gsub(",", "."):gsub("%.?0+$", "")
        else
            fields[index] = value
        end
    end
    return table.concat(fields, "\t")
end

local function check(models, seatIndex)
    assert(seatIndex == 1 or seatIndex == #models, "end cab required")
    local definitions = {}
    for index, model in ipairs(models) do
        local definition = model.CreatedFromPtr
        assert(valid(definition), "missing RVD at car " .. index)
        definitions[index] = definition:GetFullName():match("^%S+ (/.+)$")
    end
    local layout = train.layout(models, error)
    for series, list in pairs(vehicles) do
        local matches = #list == #models
        for index, car in ipairs(list) do
            if not matches or car.definition ~= definitions[index] or car.reverse ~= layout[index].reverseEstimated then
                matches = false
                break
            end
        end
        if matches then return series end
    end
    error("unsupported formation, order or orientation")
end

function bridge.arm()
    if not localPlayer or not heartbeat or os.time() - heartbeat > 3 then
        log("LIVE join the same route in the driver client first")
        return
    end
    if binding then
        log("LIVE still bound; remove the native train first")
        return
    end
    armed = not armed
    log(armed and "LIVE armed for your next parked driver cab" or "LIVE disarmed")
end

function bridge.stop()
    binding, worldKey, armed, removed = nil, nil, false, nil
    localPlayer, localOrigin = nil, nil
end

function bridge.sample()
    local controller = helpers.GetPlayerController()
    assert(valid(controller), "no player")
    local world = controller:GetWorld()
    assert(valid(world), "no world")
    local path = world:GetFullName():match("^%S+ (/[^.]+)%.")
    if worldKey ~= world:GetAddress() then
        bridge.stop()
        generation, worldKey = generation + 1, world:GetAddress()
    end
    if not routes[path] or (selected and selected ~= path) then
        localPlayer, localOrigin, armed = nil, nil, false
        return "CRN2\t" .. generation .. "\toutside\nEND\n"
    end
    local pawn = controller:K2_GetPawn()
    assert(valid(pawn), "no pawn")
    local origin = originOf(controller)
    local player = pose(pawn, origin)
    localPlayer, localOrigin = player, { X = origin.X, Y = origin.Y, Z = origin.Z }
    local velocity = pawn:GetVelocity()
    local speed = math.sqrt(velocity.X^2 + velocity.Y^2 + velocity.Z^2) / 100
    local atCab, models, seat = pcall(train.formation, controller)
    if armed and atCab and not binding then
        local ok, result = pcall(check, models, seat)
        if ok then
            serial = serial + 1
            binding = { cars = models, seat = seat, serial = serial, series = result }
            removed = nil
            armed = false
            log("LIVE cab confirmed BR" .. result .. " cars=" .. #models)
        elseif result ~= lastError then
            lastError = result
            log("LIVE cab rejected: " .. tostring(result))
        end
    end
    local body, active, state, trainSpeed = {}, false, removed and "removed" or "none", 0
    if binding then
        local gone = 0
        active = atCab and #models == #binding.cars
        for index, model in ipairs(binding.cars) do
            local ok, exists = pcall(function() return valid(model) and not model:IsActorBeingDestroyed() end)
            if not ok then error("cannot verify bound vehicle") end
            if not exists then
                gone = gone + 1
            else
                if active and models[index]:GetAddress() ~= model:GetAddress() then active = false end
                local view = model:GetViewActor()
                if valid(view) then body[#body + 1] = line(pose(view, origin)) end
            end
        end
        if gone == #binding.cars then
            state, active = "removed", false
        elseif #body == #binding.cars then
            state = "bound"
            trainSpeed = binding.cars[1].RailVehiclePhysicsComponent:GetForwardsVelocity()
        else
            state, body, active = "pending", {}, false
        end
    end
    sequence = sequence + 1
    local header = line({ "CRN2", generation, sequence, path, player[1], player[2], player[3], player[4], speed,
        state, binding and binding.serial or removed or 0, active and 1 or 0, binding and binding.seat or 0,
        #body, trainSpeed, binding and binding.series or "0" })
    if binding and state == "removed" then removed, binding = binding.serial, nil end
    return header .. "\n" .. table.concat(body, "\n") .. "\nEND\n"
end

local function parse(data)
    if not data or #data > 8192 or data:sub(-5) ~= "\nEND\n" then return end
    local nonce, stamp, tick, session, trainId, route, series, body = data:match(
        "^CRN2\t([a-f0-9]+)\t(%d+)\t(%d+)\t([%d-]+)\t(%d+)\t([^\t\n]+)\t(%d+)\n(.*)END\n$")
    if not nonce or #nonce ~= 32 or #tick > 16 or #trainId > 19 or not routes[route]
        or math.abs(os.time() - tonumber(stamp)) > 3 then
        return
    end
    if trainId == "0" and series ~= "0" or trainId ~= "0" and not vehicles[series] then return end
    if lastRequest == nonce and tonumber(tick) <= lastTick then return end
    local poses = {}
    for row in body:gmatch("([^\n]+)\n") do
        local fields = {}
        for field in row:gmatch("[^\t]+") do
            local value = tonumber(field)
            if not value or not (math.abs(value) <= (#fields < 3 and 1e9 or 360)) then return end
            fields[#fields + 1] = value
        end
        if #fields ~= 6 or #poses >= 32 then return end
        poses[#poses + 1] = fields
    end
    if #poses ~= (trainId == "0" and 0 or #vehicles[series]) then return end
    return { nonce = nonce, tick = tick, session = session, remote = trainId, route = route,
        series = series, poses = poses }
end

local function report(failure)
    if lastError ~= failure then
        log("LIVE " .. tostring(failure))
        lastError = failure
    end
end

function bridge.poll()
    if response then
        local output, failure = ue.io.open(root .. "crn-link-out.tsv", "wb")
        if output then
            local written, detail = output:write(response)
            local closed, closeError = output:close()
            if not written or not closed then report(detail or closeError) end
        else
            report(failure)
        end
        response = nil
    end
    local file = ue.io.open(root .. "crn-link-in.tsv", "rb")
    local request
    if file then
        local data = file:read(8193)
        file:close()
        request = parse(data)
    end
    if request then
        lastRequest, lastTick, heartbeat = request.nonce, tonumber(request.tick), os.time()
        return request
    end
    if heartbeat and os.time() - heartbeat > 3 then
        heartbeat, armed = nil, false
        return { expired = true }
    end
    if cleanupPending then return { expired = true } end
end

local function remotePoses(positions)
    local poses, nearby = {}, false
    for index, values in ipairs(positions) do
        local dx, dy, dz = values[1] - localPlayer[1], values[2] - localPlayer[2], values[3] - localPlayer[3]
        if dx * dx + dy * dy + dz * dz < 150000^2 then nearby = true end
        if index > 1 then
            local previous = positions[index - 1]
            local distance = math.sqrt((values[1] - previous[1])^2 + (values[2] - previous[2])^2
                + (values[3] - previous[3])^2)
            if #positions == 4 then
                if distance < 1300 or distance > 1850 then return end
            elseif distance < 2200 or distance > 2800 then return end
        end
        poses[index] = {
            position = { X = values[1] - localOrigin.X, Y = values[2] - localOrigin.Y, Z = values[3] - localOrigin.Z },
            rotation = { Yaw = values[4], Pitch = values[5], Roll = values[6] }
        }
    end
    if nearby then return poses end
end

function bridge.connected()
    return heartbeat ~= nil or cleanupPending == true
end

local function updateRemote(id, poses, series)
    if not remote then return end
    remote.remote(id, poses, series, vehicles[series], generation)
    cleanupPending = remote.pending()
end

function bridge.tick(request)
    if request.expired then
        updateRemote(nil)
        return
    end
    if selected and selected ~= request.route then
        bridge.stop()
        linkWorld = nil
    end
    selected = request.route
    local ok, frame = pcall(bridge.sample)
    if not ok then
        updateRemote(nil)
        report(frame)
        return
    end
    local session = started .. "-" .. generation
    if remote then
        local poses
        if localPlayer and request.session == session and request.remote ~= "0" and linkWorld == worldKey then
            poses = remotePoses(request.poses)
        end
        updateRemote(poses and request.remote or nil, poses, request.series)
    end
    linkWorld = worldKey
    response = frame:sub(1, -5) .. "END\t" .. request.nonce .. "\t" .. request.tick .. "\t" .. session .. "\n"
end

return bridge