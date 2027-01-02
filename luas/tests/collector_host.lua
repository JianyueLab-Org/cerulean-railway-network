local ue, controller = ...
local files, published, keys = {}, {}, {}
local poll, pending
ue.Key = { F10 = 10, Y = 89, O = 79, U = 85 }
ue.ModifierKey = { CONTROL = 1, SHIFT = 2 }
local previewIO = rawget(ue, "io")
ue.io = {}
ue.os = setmetatable({}, { __index = os })
setmetatable(ue, { __index = _G })

function ue.require(module)
    assert(module == "UEHelpers")
    return { GetPlayerController = function() return controller end }
end
function ue.RegisterKeyBind(key, modifiers, callback)
    assert(not keys[key] and modifiers[1] == ue.ModifierKey.CONTROL and modifiers[2] == ue.ModifierKey.SHIFT)
    keys[key] = callback
end
function ue.LoopAsync(interval, callback)
    assert(interval > 0 and not poll)
    poll = callback
end
function ue.ExecuteInGameThread(callback)
    assert(not pending, "overlapping game-thread work")
    pending = callback
end

function ue.io.open(path, mode)
    if path:match("Scripts/records%.lua$") and mode == "rb" then return io.open(path, mode) end
    if path:match("Scripts/playtest%-v2%.tsv$") and mode == "rb" then
        return io.open("protocols/playtest-v2.tsv", mode)
    end
    if previewIO and path:match("crn%-br406%-preview%-v1%.tsv$") then return previewIO.open(path, mode) end
    if mode == "rb" then return files[path] end
    assert(mode == "wb" and not files[path] and path:match("%.jsonl%.part$"))
    local file = { data = "" }
    function file:write(data)
        assert(not self.closed)
        self.data = self.data .. data
        return self
    end
    function file:close() self.closed = true return true end
    files[path] = file
    return file
end
function ue.os.rename(source, destination)
    assert(files[source].closed and not files[destination] and source == destination .. ".part")
    files[destination], files[source] = files[source], nil
    published[#published + 1] = destination
    return true
end
local function tick()
    assert(poll() == false)
    if pending then
        assert(poll() == false)
        local callback = pending
        pending = nil
        callback()
    end
end
assert(loadfile("luas/CRNCollector/Scripts/main.lua", "t", ue))()
return { route = assert(keys[ue.Key.F10]), train = assert(keys[ue.Key.Y]), preview = assert(keys[ue.Key.O]),
    arm = assert(keys[ue.Key.U]),
    tick = tick, files = files, published = published }