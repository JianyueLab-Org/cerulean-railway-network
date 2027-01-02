local capture = {}

local function escape(character)
    if character == '"' or character == "\\" then return "\\" .. character end
    return string.format("\\u%04X", string.byte(character))
end

local function encode(value)
    if type(value) == "string" then
        assert(utf8.len(value), "invalid UTF-8")
        return '"' .. value:gsub('[%z\1-\31"\\]', escape) .. '"'
    end
    if type(value) == "boolean" then return tostring(value) end
    if type(value) == "number" then
        assert(math.abs(value) < math.huge, "non-finite number")
        return (string.format("%.17g", value):gsub(",", "."))
    end
    assert(type(value) == "table", "unsupported value: " .. type(value))
    local fields = {}
    for key, item in pairs(value) do
        assert(type(key) == "string", "expected object fields")
        fields[#fields + 1] = encode(key) .. ":" .. encode(item)
    end
    table.sort(fields)
    return "{" .. table.concat(fields, ",") .. "}"
end

local function increment(counters, key)
    counters[key] = (counters[key] or 0) + 1
end

local function writer(manifest, report)
    local lines = { encode(manifest) }
    local stream = { report = report }

    function stream.issue(code, detail)
        increment(report.issues, code)
        if detail and report.issues[code] == 1 then
            print("[CRN] " .. code .. ": " .. tostring(detail) .. "\n")
        end
    end

    function stream.add(record)
        lines[#lines + 1] = encode(record)
        increment(report.counts, record.kind)
    end

    function stream.drain(final)
        if final then lines[#lines + 1] = encode(report) end
        if #lines == 0 then return "" end
        local batch = table.concat(lines, "\n") .. "\n"
        lines = {}
        return batch
    end

    return stream
end

function capture.train(worldPath, timestamp, count, seatIndex)
    local report = {
        kind = "summary", counts = { car = 0, door = 0, skeletal = 0 }, issues = {},
        carsWithDefinition = 0, carsWithView = 0, animatedComponents = 0
    }
    local stream = writer({
        kind = "manifest", format = "crn.train.capture", schemaVersion = 1, scope = "driver",
        world = worldPath, capturedAtUtc = timestamp, order = "FrontToBack", carCount = count, seatCarIndex = seatIndex
    }, report)
    local append = stream.add
    function stream.add(record)
        append(record)
        if record.kind == "car" then
            if record.definition then report.carsWithDefinition = report.carsWithDefinition + 1 end
            if record.viewClass then report.carsWithView = report.carsWithView + 1 end
        elseif record.kind == "skeletal" and record.animClass then
            report.animatedComponents = report.animatedComponents + 1
        end
    end
    return stream
end

function capture.new(worldPath, timestamp)
    local report = {
        kind = "summary",
        counts = { tile = 0, node = 0, ribbon = 0, junction = 0, signal = 0, lever = 0, signalModel = 0 },
        duplicateIds = {}, unresolved = { node = 0, ribbon = 0, junction = 0, signal = 0 }, issues = {}
    }
    local known = { tile = {}, node = {}, ribbon = {}, junction = {}, signal = {} }
    local numbers = {}
    local stream = writer({
        kind = "manifest", format = "crn.route.capture", schemaVersion = 1, scope = "loaded",
        world = worldPath, routeId = assert(worldPath:match("^(/[^.]+)%."), "invalid world path"),
        capturedAtUtc = timestamp, coordinates = "tsw-far-cm"
    }, report)
    local append = stream.add

    function stream.hasJunction(id)
        return known.junction[id] == true
    end

    local function reference(kind, id)
        if id and known[kind][id] == nil then
            known[kind][id] = false
            increment(report.unresolved, kind)
        end
    end

    function stream.add(record)
        append(record)
        local kind, id = record.kind, record.id
        if id then
            if known[kind][id] then
                increment(report.duplicateIds, kind)
            elseif known[kind][id] == false then
                report.unresolved[kind] = report.unresolved[kind] - 1
            end
            known[kind][id] = true
        end
        reference("node", record.startNodeId)
        reference("node", record.endNodeId)
        reference("junction", record.junctionId)
        reference("ribbon", record.ribbonId)
        reference("signal", record.signalId)
        if kind == "junction" then
            if not next(record.ports) then stream.issue("noPorts") end
            for _, port in pairs(record.ports) do reference("ribbon", port.ribbonId) end
        elseif kind == "signal" then
            if id:match("^anchor:") then stream.issue("fallbackSignalId") end
            if record.number == "" then
                stream.issue("unnumberedSignal")
            elseif numbers[record.number] then
                stream.issue("repeatedSignalNumber")
            else
                numbers[record.number] = true
            end
        elseif kind == "node" and not record.position then
            stream.issue("noPosition")
        elseif kind == "ribbon" and not record.tangent then
            stream.issue("noCurve")
        end
    end

    return stream
end

return capture