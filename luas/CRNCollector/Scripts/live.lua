local train, ue, helpers, root, log, remote = ...
local bridge = {}
local serial, worldKey, generation, binding, armed = 0, nil, 0, nil, false
local sequence, lastError = 0, nil
local started = os.time()
local lastRequest, lastTick, heartbeat, response
local removed, cleanupPending
local linkWorld, localPlayer, localOrigin
local vehicles = {
    [4] = { "NRM_DB_BR422", "NRM_DB_BR422_FrontCabUnit", "NRM_DB_BR432_Pantograph",
        "NRM_DB_BR432_NoPantograph", "NRM_DB_BR422_RearCabUnit" },
    [8] = { "KAH_DB_ICE3M", "KAH_DB_ICE3M_EndCar-0", "KAH_DB_ICE3M_TransformerCar-1",
        "KAH_DB_ICE3M_ConverterCar-2", "KAH_DB_ICE3M_MiddleCar-3", "KAH_DB_ICE3M_MiddleCar-8",
        "KAH_DB_ICE3M_ConverterCar-7", "KAH_DB_ICE3M_TransformerCar-6", "KAH_DB_ICE3M_EndCar-5" }
}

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
    local list = assert(vehicles[#models], "only standard BR422 and ICE 3M are enabled")
    assert(seatIndex == 1 or seatIndex == #models, "end cab required")
    for index, model in ipairs(models) do
        local definition = model.CreatedFromPtr
        local asset = "RVD_" .. list[index + 1]
        local expected = "/" .. list[1] .. "/Data/RailVehicleDefinition/" .. asset .. "." .. asset
        assert(valid(definition) and definition:GetFullName():match("^%S+ (/.+)$") == expected,
            "unexpected RVD at car " .. index)
    end
    local layout = train.layout(models, error)
    for index, car in ipairs(layout) do
        assert(car.reverseEstimated == (index == #models), "unexpected car direction")
    end
end

function bridge.arm()
    if not worldKey or not heartbeat or os.time() - heartbeat > 3 then
        log("LIVE connect the driver client in Koln-Aachen first")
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
    if path ~= "/KolnAachen/Map/KolnAachenMap" then
        return "CRN1\t" .. generation .. "\toutside\nEND\n"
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
        local ok, failure = pcall(check, models, seat)
        if ok then
            serial = serial + 1
            binding = { cars = models, seat = seat, serial = serial }
            removed = nil
            armed = false
            log("LIVE cab confirmed cars=" .. #models)
        elseif failure ~= lastError then
            lastError = failure
            log("LIVE cab rejected: " .. tostring(failure))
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
    local header = line({ "CRN1", generation, sequence, path, player[1], player[2], player[3], player[4], speed,
        state, binding and binding.serial or removed or 0, active and 1 or 0, binding and binding.seat or 0,
        #body, trainSpeed })
    if binding and state == "removed" then removed, binding = binding.serial, nil end
    return header .. "\n" .. table.concat(body, "\n") .. "\nEND\n"
end

local function parse(data)
    if not data or #data > 8192 or data:sub(-5) ~= "\nEND\n" then return end
    local nonce, stamp, tick, session, trainId, body = data:match(
        "^CRN1\t([a-f0-9]+)\t(%d+)\t(%d+)\t([%d-]+)\t(%d+)\n(.*)END\n$")
    if not nonce or #nonce ~= 32 or #tick > 16 or #trainId > 19 or math.abs(os.time() - tonumber(stamp)) > 3 then
        return
    end
    if lastRequest == nonce and tonumber(tick) <= lastTick then return end
    local poses = {}
    for row in body:gmatch("([^\n]+)\n") do
        local fields = {}
        for field in row:gmatch("[^\t]+") do
            local value = tonumber(field)
            if not value or not (math.abs(value) <= (#fields < 3 and 1e9 or 360)) then return end
            fields[#fields + 1] = value
        end
        if #fields ~= 6 or #poses >= 8 then return end
        poses[#poses + 1] = fields
    end
    if #poses ~= (trainId == "0" and 0 or 8) then return end
    return { nonce = nonce, tick = tick, session = session, remote = trainId, poses = poses }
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
            if distance < 2200 or distance > 2800 then return end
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

local function updateRemote(id, poses)
    if not remote then return end
    remote.remote(id, poses)
    cleanupPending = remote.pending()
end

function bridge.tick(request)
    if request.expired then
        updateRemote(nil)
        return
    end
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
        updateRemote(poses and request.remote or nil, poses)
    end
    linkWorld = worldKey
    response = frame:sub(1, -5) .. "END\t" .. request.nonce .. "\t" .. request.tick .. "\t" .. session .. "\n"
end

return bridge