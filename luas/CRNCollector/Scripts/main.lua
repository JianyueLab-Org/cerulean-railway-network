local ue = _ENV
local helpers = ue.require("UEHelpers")

local function modRoot()
    local source = debug and debug.getinfo and debug.getinfo(1, "S").source or ""
    local path = source:gsub("^@", ""):gsub("\\", "/")
    local folder = "ue4ss/Mods/CRNCollector/"
    for _, candidate in ipairs({ path:match("^(.*)Scripts/main%.lua$") or false,
        folder, "Mods/CRNCollector/", "TS2Prototype/Binaries/Win64/" .. folder,
        "WindowsNoEditor/TS2Prototype/Binaries/Win64/" .. folder }) do
        local probe = candidate and io.open(candidate .. "Scripts/records.lua", "rb")
        if probe then
            probe:close()
            return candidate
        end
    end
    error("[CRN] Cannot locate CRNCollector/Scripts/records.lua")
end

local root = modRoot()
local records = assert(loadfile(root .. "Scripts/records.lua", "t"))()
local capture = assert(loadfile(root .. "Scripts/capture.lua", "t"))()
local newScan = assert(loadfile(root .. "Scripts/scan.lua", "t"))(records, ue)
local train = assert(loadfile(root .. "Scripts/train.lua", "t"))(capture, ue)
local job = { queued = false, finished = false, mode = nil }
local stream, output

local function reset()
    job.mode, job.queued, job.finished = nil, false, false
    job.step, job.stamp, job.path, job.failure = nil, nil, nil, nil
    stream, output = nil, nil
end

local function log(message)
    print("[CRN] " .. message .. "\n")
end

local preview, live
local liveQueued = false
local previewQueued, previewPending, nextMaintenance = false, false, 0
local function previewTick(manual)
    if previewQueued or job.mode or liveQueued or (live and live.connected()) then
        if manual then log("BR406 BUSY") end
        return
    end
    previewQueued = true
    local scheduled, failure = pcall(ue.ExecuteInGameThread, function()
        local ok, detail = pcall(function()
            if not preview then
                local layout = assert(loadfile(root .. "Scripts/br406.lua", "t"))()
                local session = assert(loadfile(root .. "Scripts/br406_session.lua", "t"))
                preview = session(layout, ue, helpers, root, log)
            end
            if manual then preview.press() else preview.maintain() end
            previewPending = preview.pending()
        end)
        previewQueued = false
        if not ok then log("BR406 ERROR " .. tostring(detail)) end
    end)
    if not scheduled then
        previewQueued = false
        log("BR406 SCHEDULE_ERROR " .. tostring(failure))
    end
end

local function exists(path)
    local file = io.open(path, "rb")
    if not file then return false end
    file:close()
    return true
end

local function openOutput()
    for suffix = 1, 999 do
        local path = root .. string.format("crn-%s-%s-%03d.jsonl", job.mode, job.stamp, suffix)
        if not exists(path) and not exists(path .. ".part") then
            job.path = path
            output = assert(io.open(path .. ".part", "wb"))
            log("Writing " .. path .. ".part")
            return
        end
    end
    error("No free capture filename")
end

local function scanStep()
    local controller = helpers.GetPlayerController()
    assert(controller and controller:IsValid(), "enter a route first")
    local world = controller:GetWorld()
    assert(world and world:IsValid(), "no loaded world")
    if not job.step then
        local path = world:GetFullName():match("^%S+ (/.+)$")
        assert(path and not path:find("FrontendLevel", 1, true), "enter a route first")
        local now = os.time()
        job.stamp = os.date("!%Y%m%dT%H%M%SZ", now)
        local timestamp = os.date("!%Y-%m-%dT%H:%M:%SZ", now)
        if job.mode == "train" then
            stream, job.step = train.start(world, controller, path, timestamp)
            return
        end
        stream = capture.new(path, timestamp)
        job.step = newScan(world, stream)
        log("Scanning " .. path)
    end
    job.finished = job.step(world, controller)
end

local function finish(report)
    local counts = report.counts
    if job.mode == "train" then
        local status = next(report.issues) and "PARTIAL" or "DONE"
        log(string.format("TRAIN %s cars=%d definitions=%d views=%d doors=%d skeletal=%d animated=%d file=%s",
            status, counts.car, report.carsWithDefinition, report.carsWithView, counts.door, counts.skeletal,
            report.animatedComponents, job.path))
    else
        local status = counts.ribbon == 0 and "EMPTY" or "DONE"
        log(string.format("%s tiles=%d nodes=%d ribbons=%d junctions=%d levers=%d signals=%d models=%d file=%s",
            status, counts.tile, counts.node, counts.ribbon, counts.junction, counts.lever,
            counts.signal, counts.signalModel, job.path))
    end
end

local function closeOutput(file)
    return file:close()
end

local function advance()
    if job.failure then error(job.failure) end
    if stream then
        if not output then openOutput() end
        local data = stream.drain(job.finished)
        if #data > 0 then assert(output:write(data)) end
        if job.finished then
            assert(closeOutput(output))
            output = nil
            assert(os.rename(job.path .. ".part", job.path))
            finish(stream.report)
            reset()
            return
        end
    end
    job.queued = true
    ue.ExecuteInGameThread(function()
        local ok, failure = pcall(scanStep)
        if not ok then job.failure = tostring(failure) end
        job.queued = false
    end)
end

local function startLive()
    local layout = assert(loadfile(root .. "Scripts/br406.lua", "t"))()
    local remote = assert(loadfile(root .. "Scripts/br406_session.lua", "t"))(layout, ue, helpers, root, log)
    return assert(loadfile(root .. "Scripts/live.lua", "t"))(train, ue, helpers, root, log, remote)
end

local function pollLive()
    if not live or liveQueued or job.mode or previewQueued or previewPending then return end
    local request = live.poll()
    if not request then return end
    liveQueued = true
    local ok, failure = pcall(ue.ExecuteInGameThread, function()
        local completed, detail = pcall(live.tick, request)
        liveQueued = false
        if not completed then log("LIVE ERROR " .. tostring(detail)) end
    end)
    if not ok then
        liveQueued = false
        log("LIVE SCHEDULE_ERROR " .. tostring(failure))
    end
end

ue.LoopAsync(40, function()
    pollLive()
    if not previewQueued and previewPending and os.time() >= nextMaintenance then
        nextMaintenance = os.time() + 1
        previewTick(false)
    end
    if job.mode and not job.queued then
        local ok, failure = pcall(advance)
        if not ok then
            if output then pcall(closeOutput, output) end
            reset()
            log("ERROR " .. tostring(failure))
        end
    end
    return false
end)

local function request(mode)
    if job.mode or previewQueued or previewPending or liveQueued or (live and live.connected()) then
        log("Capture already running")
        return
    end
    job.mode = mode
    log(mode == "train" and "TRAIN capture requested" or "Capture requested")
end

local modifiers = { ue.ModifierKey.CONTROL, ue.ModifierKey.SHIFT }
ue.RegisterKeyBind(ue.Key.F10, modifiers, function() request("route") end)
ue.RegisterKeyBind(ue.Key.Y, modifiers, function() request("train") end)
ue.RegisterKeyBind(ue.Key.O, modifiers, function() previewTick(true) end)
local loaded, module = pcall(startLive)
if loaded then
    live = module
    ue.RegisterKeyBind(ue.Key.U, modifiers, function() live.arm() end)
    log("Ready: CRN LIVE bridge; Ctrl+Shift+U arms your next driver cab")
else
    log("LIVE unavailable " .. tostring(module))
end
log("Ready: Ctrl+Shift+F10 captures the loaded route")
log("Ready: Ctrl+Shift+Y captures the parked driver's train")
log("Ready: Ctrl+Shift+O BR406 local visual preview (experimental)")