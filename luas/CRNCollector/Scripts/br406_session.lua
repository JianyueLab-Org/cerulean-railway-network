local preview, ue, helpers, root, log = ...
local session = {}
local phase = "idle"
local cars, worldKey, deadline, tableData, submitted
local actors = {}
local remoteId, remoteParts, refreshAt
local remoteSeries, remoteGeneration
local requested, unavailable = {}, {}

local function label()
    return "BR" .. (remoteSeries or "406")
end

local function valid(object)
    return object and object:IsValid()
end

local function library(path)
    local object = ue.StaticFindObject(path)
    assert(valid(object), "missing " .. path)
    return object
end

local function context()
    local controller = helpers.GetPlayerController()
    assert(valid(controller), "enter free roam first")
    local world = controller:GetWorld()
    assert(valid(world) and not world:GetFullName():find("FrontendLevel", 1, true), "enter free roam first")
    if worldKey then assert(world:GetAddress() == worldKey, "world changed; restart game") end
    return controller, world
end

local function readTable()
    local file = assert(ue.io.open(root .. "crn-br406-preview-v1.tsv", "rb"))
    local data = file:read(16385)
    file:close()
    assert(data and #data <= 16384, "empty or oversized preview table")
    return data
end

local function text(value)
    if type(value) == "string" then return value end
    return value:ToString()
end

local function referencePath(reference)
    local id = reference:GetObjectID()
    if text(id:GetSubPathString()) == "" then return text(id:GetAssetPathName()) end
end

local function catalogue(content, controller)
    local wanted, found, scanned = {}, {}, 0
    for _, car in ipairs(cars) do wanted[car.definition] = true end
    local function inspect(entry)
        scanned = scanned + 1
        assert(scanned <= 16384, "DLC catalogue too large")
        if entry.bAbstract ~= false or entry.NumberOfVehicles ~= 1 then return end
        local reference = entry.SoftObject
        local path = referencePath(reference)
        if wanted[path] then found[path] = reference end
    end
    local cached = content:GetFullCachedContentList(controller)
    preview.each(cached, 512, function(packageInfo) preview.each(packageInfo.RailVehicles, 512, inspect) end)
    local additional = {}
    for _, car in ipairs(cars) do
        if not found[car.definition] then
            content:GetAllCachedTrainEntries(controller, additional, false)
            preview.each(additional, 4096, inspect)
            break
        end
    end
    for _, car in ipairs(cars) do
        assert(found[car.definition], "DLC catalogue missing: " .. car.definition)
    end
    return found
end

local function railSet(world)
    local keys = {}
    preview.each(ue.FindAllOf("RailVehicleComponent") or {}, 512, function(component)
        if valid(component) then
            local owner = component:GetOwner()
            if valid(owner) then
                local scene = owner:GetWorld()
                if valid(scene) and scene:GetAddress() == world:GetAddress() then
                    keys[component:GetAddress()] = true
                end
            end
        end
    end)
    return keys
end

local function load(reference, path, system, class)
    assert(referencePath(reference) == path, "reference changed: " .. path)
    local asset = ue.StaticFindObject(path)
    if not valid(asset) then
        if class == "/Script/Engine.BlueprintGeneratedClass" then
            asset = system:LoadClassAsset_Blocking(reference)
        else
            asset = system:LoadAsset_Blocking(reference)
        end
    end
    assert(valid(asset) and asset:IsA(class) and asset:GetFullName():match("^%S+ (/.+)$") == path,
        "missing or mismatched DLC asset: " .. path)
    return asset
end

local function assemble(references, mathLibrary)
    local system = library("/Script/Engine.Default__KismetSystemLibrary")
    local parts, count = {}, 0
    for index, car in ipairs(cars) do
        log(label() .. " LOAD car=" .. index .. " unit=" .. car.unit)
        local definition = load(references[car.definition], car.definition, system,
            "/Script/TS2Prototype.RailVehicleDefinition")
        local view = load(definition.ViewActorAsset, car.view, system, "/Script/Engine.BlueprintGeneratedClass")
        parts[index] = preview.parts(car, view, mathLibrary)
        count = count + #parts[index]
        local offset = car.offsetCm and string.format(" offsetCm=%.3f", car.offsetCm) or ""
        log(string.format("%s MATCH car=%d meshes=%d%s reverse=%s", label(), index, #parts[index],
            offset, tostring(car.reverse)))
    end
    local expected = (not remoteSeries or remoteSeries == "406") and 20 or #cars * 2 + 2
    assert(count == expected, "incomplete captured skeletal components")
    return parts
end

local function placement(controller)
    local pawn = controller:K2_GetPawn()
    assert(valid(pawn) and pawn:IsA("/Script/TS2Prototype.DriverPawn"), "stand near a clear track in free roam")
    local timetable = library("/Script/TS2Prototype.Default__TimetableRuntimeExtensionLibrary")
    local network = library("/Script/TS2Prototype.Default__NetworkBlueprintFunctionLibrary")
    local ribbon = {}
    assert(timetable:FindTrainSpawnLocationNearDriverPawn(pawn, 5000, ribbon, {}) == true, "no track near player")
    for direction = 0, 1 do
        local ok, poses = pcall(preview.poses, cars, network, controller, ribbon, direction)
        if ok then
            log("BR406 TRACK direction=" .. direction .. " originDistances=30..204m")
            return poses
        end
        log("BR406 TRACK_REJECT direction=" .. direction .. " " .. tostring(poses))
    end
    error("both directions incomplete; use a clear 225m stretch")
end

local function spawn(world, parts, poses, mathLibrary)
    local baseline = railSet(world)
    local actorClass = library("/Script/Engine.SkeletalMeshActor")
    for index, group in ipairs(parts) do
        local pose = poses[index]
        local body = mathLibrary:MakeTransform(pose.position, pose.rotation, { X = 1, Y = 1, Z = 1 })
        for _, part in ipairs(group) do
            assert(valid(part.mesh), "mesh unloaded at " .. part.key)
            local transform = mathLibrary:ComposeTransforms(part.pose, body)
            local actor = world:SpawnActor(actorClass, pose.position, pose.rotation)
            assert(valid(actor), "failed to create visual actor: " .. part.key)
            actors[#actors + 1] = actor
            actor:SetActorHiddenInGame(true)
            actor:SetLifeSpan(130)
            actor:SetActorEnableCollision(false)
            actor:SetActorTickEnabled(false)
            local target = actor.SkeletalMeshComponent
            assert(valid(target), "actor has no skeletal component")
            target:SetMobility(2)
            target:SetCollisionEnabled(0)
            target:SetSimulatePhysics(false)
            target:SetComponentTickEnabled(false)
            target:SetAnimationMode(1)
            target:SetSkeletalMesh(part.mesh, true)
            assert(valid(target.SkeletalMesh) and target.SkeletalMesh:GetAddress() == part.mesh:GetAddress(),
                "mesh readback failed: " .. part.key)
            for slot, material in pairs(part.materials) do
                assert(valid(material), "material unloaded: " .. part.key)
                target:SetMaterial(slot, material)
            end
            assert(actor:K2_SetActorTransform(transform, false, {}, true), "placement failed: " .. part.key)
        end
    end
    local after = railSet(world)
    for key in pairs(after) do assert(baseline[key], "rail simulation object added") end
    for key in pairs(baseline) do assert(after[key], "rail simulation object removed") end
    for _, actor in ipairs(actors) do actor:SetActorHiddenInGame(false) end
end

local function clear(reason)
    local failures = 0
    for _, actor in ipairs(actors) do
        local ok = pcall(function()
            if valid(actor) and not actor:IsActorBeingDestroyed() then
                actor:SetActorHiddenInGame(true)
                actor:K2_DestroyActor()
            end
        end)
        if not ok then failures = failures + 1 end
    end
    phase, deadline = "cleanup", os.time() + 3
    log(label() .. " CLEANUP_REQUESTED " .. reason .. " actors=" .. #actors .. " errors=" .. failures)
end

function session.maintain()
    if phase == "active" then
        local same = pcall(context)
        if not same or os.time() >= deadline then clear(same and "timeout" or "world change") end
    elseif phase == "cleanup" then
        local unresolved = 0
        for _, actor in ipairs(actors) do
            local ok, present = pcall(function() return valid(actor) and not actor:IsActorBeingDestroyed() end)
            if not ok or present then unresolved = unresolved + 1 end
        end
        if unresolved == 0 then
            actors, phase = {}, remoteId and "network" or "finished"
            remoteId, remoteParts = nil, nil
            log(label() .. " CLEARED")
        elseif os.time() >= deadline then
            phase = "failed"
            log(label() .. " CLEANUP_UNCONFIRMED actors=" .. unresolved .. "; restart game")
        end
    end
end

function session.pending()
    return phase == "active" or phase == "cleanup"
end

local function networkCars(series, entries)
    if series == "406" then
        local captured = preview.parse(readTable())
        if entries then
            assert(#entries == #captured, "ICE 3M catalog size mismatch")
            for index, item in ipairs(captured) do
                assert(item.definition == entries[index].definition and item.reverse == entries[index].reverse,
                    "ICE 3M catalog mismatch at car " .. index)
            end
        end
        return captured
    end
    local mount = series == "440" and "/NWB_DB_BR440/" or "/NWB_DB_ICE1/"
    assert(entries and #entries == (series == "440" and 4 or 11), "missing local formation")
    for index, car in ipairs(entries) do
        assert(car.definition:sub(1, #mount) == mount and car.view and car.view:sub(1, #mount) == mount,
            "unexpected local asset at car " .. index)
        assert(car.meshes and car.meshes.SK_RailVehicle and car.meshes.SK_Interior, "missing main meshes")
        assert((car.meshes.SK_Cab ~= nil) == (index == 1 or index == #entries), "invalid cab placement")
    end
    return entries
end

function session.remote(id, poses, series, entries, generation)
    if phase == "failed" or phase == "finished" then return end
    if phase == "cleanup" then session.maintain() return end
    if series ~= "406" and series ~= "440" and series ~= "401" then id = nil end
    if remoteId and (id ~= remoteId or series ~= remoteSeries or generation ~= remoteGeneration) then
        clear("remote removed")
        return
    end
    if generation ~= remoteGeneration then
        requested, unavailable, remoteGeneration = {}, {}, generation
        phase, worldKey, remoteSeries, cars = "idle", nil, nil, nil
    end
    if not id or unavailable[series] then return end
    if series ~= remoteSeries then
        remoteSeries, phase, cars = series, "idle", nil
    end
    local ok, failure = pcall(function()
        local controller, world = context()
        local mathLibrary = library("/Script/Engine.Default__KismetMathLibrary")
        local content = library("/Script/TS2Prototype.Default__DLCManagementFunctionLibrary")
        if phase == "idle" then
            worldKey = world:GetAddress()
            cars = networkCars(series, entries)
            assert(#poses == #cars, "remote pose count mismatch")
            if not requested[series] then
                local references = catalogue(content, controller)
                content:RequestContentLoad(controller, references[cars[1].definition], 12, 1, 1)
                requested[series] = true
                log(label() .. " NETWORK_REQUEST")
            end
            phase, deadline = "requested", os.time() + 30
            return
        end
        assert(cars and #poses == #cars, "remote pose count mismatch")
        if phase == "requested" then
            assert(os.time() <= deadline, "network content not ready")
            for _, car in ipairs(assert(cars)) do
                if not content:IsAssetPathLoadable(controller, car.meshes.SK_RailVehicle) then return end
            end
            phase = "network"
        end
        if phase == "network" then
            remoteId = id
            remoteParts = assemble(catalogue(content, controller), mathLibrary)
            spawn(world, remoteParts, poses, mathLibrary)
            phase, refreshAt = "following", os.time() + 30
            log(label() .. " NETWORK_CREATED train=" .. id .. " cars=" .. #cars .. " meshes=" .. #actors)
            return
        end
        assert(phase == "following" and id == remoteId, "remote state changed")
        local ordinal = 0
        local refresh = os.time() >= refreshAt
        for index, group in ipairs(remoteParts) do
            local pose = poses[index]
            local body = mathLibrary:MakeTransform(pose.position, pose.rotation, { X = 1, Y = 1, Z = 1 })
            for _, part in ipairs(group) do
                ordinal = ordinal + 1
                local actor = actors[ordinal]
                assert(valid(actor), "proxy actor unloaded")
                if refresh then actor:SetLifeSpan(130) end
                local transform = mathLibrary:ComposeTransforms(part.pose, body)
                assert(actor:K2_SetActorTransform(transform, false, {}, true), "proxy transform failed")
            end
        end
        if refresh then refreshAt = os.time() + 30 end
    end)
    if not ok then
        log(label() .. " NETWORK_ERROR " .. tostring(failure))
        unavailable[series] = true
        remoteId = nil
        if #actors > 0 then clear("network error") else phase = "idle" end
    end
end

local function advance()
    if phase == "active" then clear("manual") return end
    if phase == "cleanup" then return end
    assert(phase ~= "failed" and phase ~= "finished", "preview closed; restart game")
    local controller, world = context()
    local content = library("/Script/TS2Prototype.Default__DLCManagementFunctionLibrary")
    local now = os.time()
    if phase == "idle" or (phase == "armed" and now > deadline) then
        tableData = readTable()
        cars = preview.parse(tableData)
        catalogue(content, controller)
        worldKey, deadline, phase = world:GetAddress(), now + 15, "armed"
        log("BR406 ARMED cars=8; Ctrl+Shift+O again within 15s requests local DLC; no train spawn")
        return
    end
    assert(readTable() == tableData, "preview table changed; restart game")
    local references = catalogue(content, controller)
    if phase == "armed" then
        assert(not submitted, "DLC request already submitted")
        submitted = true
        log("BR406 REQUEST " .. cars[1].definition)
        content:RequestContentLoad(controller, references[cars[1].definition], 12, 1, 1)
        phase = "requested"
        log("BR406 REQUEST_RETURNED; wait for DLC, Ctrl+Shift+O checks readiness")
        return
    end
    for _, car in ipairs(cars) do
        if content:IsAssetPathLoadable(controller, car.meshes.SK_RailVehicle) ~= true then
            phase = "requested"
            log("BR406 WAITING " .. car.unit .. "; no new request or spawn")
            return
        end
    end
    if phase ~= "ready" or now > deadline then
        placement(controller)
        phase, deadline = "ready", now + 20
        log("BR406 READY; Ctrl+Shift+O again within 20s loads templates and places at current track; may hitch")
        return
    end
    local mathLibrary = library("/Script/Engine.Default__KismetMathLibrary")
    phase = "loading"
    local parts = assemble(references, mathLibrary)
    local poses = placement(controller)
    spawn(world, parts, poses, mathLibrary)
    phase, deadline = "active", os.time() + 120
    log("BR406 CREATED cars=8 meshes=" .. #actors .. " railSet=unchanged; Ctrl+Shift+O removes; 120s lifetime")
end

function session.press()
    local ok, failure = pcall(advance)
    if not ok then
        log("BR406 ERROR phase=" .. phase .. " " .. tostring(failure))
        if #actors > 0 and phase ~= "cleanup" and phase ~= "failed" then
            clear("rollback")
        elseif phase == "loading" or (phase == "armed" and submitted) then
            phase = "failed"
            log("BR406 LOCKED; restart game before another asset load")
        end
    end
end

return session