--[[
  Key-prompt recorder v2 (Matcha, external / no hooks)

  v1 only looked for labels whose text is one letter. Your first log showed
  the key prompt panel is not made that way (you pressed X/Z several times
  and no new letter label ever appeared), so v2 records EVERYTHING that
  appears or changes in your HUD:
    * a full pass over PlayerGui about every second: every object that is
      new, gone, or whose position / size / text / image changed
    * anything that changed becomes "hot" for 4 s and is then recorded
      60 times a second (size also read from memory, so a draining bar is
      exact)
    * every key you press (A-Z, Space, Shift, Ctrl, Tab, mouse buttons)
  It never presses anything. The first pass (what's already on screen) is
  only counted, not logged, to keep the log small.

  Log:  <matcha workspace>/combo_record_log.txt
  Stop: _G.ComboRecRunId = "stop"
]]

local VERSION = "v2"
local G = (type(getgenv) == "function" and getgenv()) or _G
local RUN_ID = tostring(type(tick) == "function" and tick() or 0) .. "-" .. tostring(math.random(1, 1e9))
G.ComboRecRunId = RUN_ID
_G.ComboRecRunId = RUN_ID
local function stillCurrent() return G.ComboRecRunId == RUN_ID and _G.ComboRecRunId == RUN_ID end

local SAMPLE_EVERY = 1 / 60
local SCAN_CHUNK = 250        -- objects read per loop during a full pass
local HOT_FOR = 4             -- seconds an object stays tracked at 60 Hz
local MAX_HOT = 120
local MAX_LINES = 120000

-------------------------------------------------------------------------------
-- log
-------------------------------------------------------------------------------
local LOG_FILE = "combo_record_log.txt"
local lines, dirty, flushedUpTo, started = {}, false, 0, false
local function log(...)
    local parts = {}
    for i = 1, select("#", ...) do parts[i] = tostring((select(i, ...))) end
    if #lines < MAX_LINES then lines[#lines + 1] = table.concat(parts, " "); dirty = true end
end
local function flush()
    if not dirty or type(writefile) ~= "function" then return end
    dirty = false
    if type(appendfile) == "function" and started then
        local chunk = {}
        for i = flushedUpTo + 1, #lines do chunk[#chunk + 1] = lines[i] end
        if #chunk > 0 then pcall(appendfile, LOG_FILE, "\n" .. table.concat(chunk, "\n")) end
    else
        pcall(writefile, LOG_FILE, table.concat(lines, "\n"))
        started = true
    end
    flushedUpTo = #lines
end

-------------------------------------------------------------------------------
-- helpers
-------------------------------------------------------------------------------
local clock = (type(tick) == "function" and tick) or os.clock
local wait_ = (task and task.wait) or wait
local function get(obj, prop)
    local ok, v = pcall(function() return obj[prop] end)
    if ok then return v end
    return nil
end
local function xy(v)
    if v == nil then return nil end
    local x, y = get(v, "X"), get(v, "Y")
    if type(x) == "number" and type(y) == "number" then return x, y end
    return nil
end
local function desc(obj)
    local ok, l = pcall(function() return obj:GetDescendants() end)
    return ok and type(l) == "table" and l or {}
end
local function fullName(obj)
    local ok, n = pcall(function() return obj:GetFullName() end)
    return ok and n or tostring(get(obj, "Name"))
end
local function addr(obj) return tostring(get(obj, "Address") or obj) end

local memOK = type(memory_read) == "function"
local function memUDim2(obj, off)
    if not memOK then return "" end
    local a = get(obj, "Address")
    if type(a) ~= "number" then return "" end
    local ok, xs, xo, ys, yo = pcall(function()
        return memory_read("float", a + off), memory_read("int", a + off + 4),
            memory_read("float", a + off + 8), memory_read("int", a + off + 12)
    end)
    if not ok then return "" end
    return string.format("%.4f,%d,%.4f,%d", xs, xo, ys, yo)
end

local TEXTY = { TextLabel = true, TextButton = true, TextBox = true }
local IMAGEY = { ImageLabel = true, ImageButton = true }
local SKIP = { UICorner = true, UIStroke = true, UIGradient = true, UIPadding = true, UIScale = true,
    UIAspectRatioConstraint = true, UIListLayout = true, UIGridLayout = true, UISizeConstraint = true,
    UITextSizeConstraint = true, LocalScript = true, ModuleScript = true, Script = true, Folder = true,
    UIFlexItem = true, UIPageLayout = true, UITableLayout = true, StringValue = true, NumberValue = true,
    BoolValue = true, IntValue = true, ObjectValue = true, Configuration = true, Sound = true }

-- one-line state: position, size, text or image
local function stateOf(o, cls)
    local x, y = xy(get(o, "AbsolutePosition"))
    local w, h = xy(get(o, "AbsoluteSize"))
    local s = string.format("%s,%s %sx%s", x and math.floor(x) or "-", y and math.floor(y) or "-",
        w and math.floor(w) or "-", h and math.floor(h) or "-")
    if TEXTY[cls] then
        local t = get(o, "Text")
        if type(t) == "string" then s = s .. " '" .. t:sub(1, 30) .. "'" end
    elseif IMAGEY[cls] then
        local im = get(o, "Image")
        if type(im) == "string" then s = s .. " img=" .. (im:match("%d+$") or im:sub(-20)) end
    end
    return s
end

-------------------------------------------------------------------------------
-- input
-------------------------------------------------------------------------------
local UIS = game:GetService("UserInputService")
local LP = game:GetService("Players").LocalPlayer
local KEYS = {}
for c = string.byte("A"), string.byte("Z") do KEYS[#KEYS + 1] = { string.char(c), c } end
for _, k in ipairs({ { "Space", 0x20 }, { "Shift", 0x10 }, { "Ctrl", 0x11 }, { "Tab", 0x09 },
    { "Mouse1", 0x01 }, { "Mouse2", 0x02 }, { "Mouse3", 0x04 } }) do KEYS[#KEYS + 1] = k end
local function pressed(name, vk)
    if type(iskeypressed) == "function" then
        local ok, v = pcall(iskeypressed, vk)
        if ok and type(v) == "boolean" then return v end
    end
    if vk == 0x01 or vk == 0x02 then
        local ok, v = pcall(function()
            return UIS:IsMouseButtonPressed(vk == 1 and Enum.UserInputType.MouseButton1 or Enum.UserInputType.MouseButton2)
        end)
        return ok and v == true
    end
    local kc = name == "Ctrl" and "LeftControl" or name == "Shift" and "LeftShift" or name
    local ok, v = pcall(function() return UIS:IsKeyDown(Enum.KeyCode[kc]) end)
    return ok and v == true
end
local keyState = {}

-------------------------------------------------------------------------------
-- main loop
-------------------------------------------------------------------------------
log("started combo recorder", VERSION, "memory_read:", type(memory_read), "iskeypressed:", type(iskeypressed),
    "player:", LP and LP.Name)
print("[ComboRec] v2 recording to " .. LOG_FILE .. " (stop: _G.ComboRecRunId = \"stop\")")

local t0 = clock()
local prefix = ""
do
    local pg = LP and LP:FindFirstChild("PlayerGui")
    if pg then prefix = fullName(pg) .. "." end
end
local function short(o)
    local n = fullName(o)
    return n:sub(1, #prefix) == prefix and n:sub(#prefix + 1) or n
end

local known = {}         -- [address] = { obj, cls, state, name }
local passNo = 0
local scanList, scanPos, scanSeen = nil, 1, nil
local hot = {}           -- [address] = { obj, cls, name, untilT, last }
local nextSample, lastFlush = 0, 0

local function makeHot(a, info, t)
    local h = hot[a]
    if h then h.untilT = t + HOT_FOR; return end
    local n = 0
    for _ in pairs(hot) do n = n + 1 end
    if n >= MAX_HOT then return end
    hot[a] = { obj = info.obj, cls = info.cls, name = info.name, untilT = t + HOT_FOR }
end

while stillCurrent() do
    local t = clock()
    local rel = t - t0
    if t - lastFlush > 1 then lastFlush = t; flush() end

    -- inputs every loop, logged on change
    for _, k in ipairs(KEYS) do
        local down = pressed(k[1], k[2])
        if down ~= (keyState[k[1]] or false) then
            keyState[k[1]] = down
            log(string.format("%.3f INPUT %s %s", rel, k[1], down and "DOWN" or "UP"))
        end
    end

    -- full pass over PlayerGui, a chunk per loop
    if not scanList then
        local pg = LP and LP:FindFirstChild("PlayerGui")
        scanList = pg and desc(pg) or {}
        scanPos, scanSeen = 1, {}
        passNo = passNo + 1
    end
    local stop = math.min(#scanList, scanPos + SCAN_CHUNK - 1)
    local changes = {}
    for i = scanPos, stop do
        local o = scanList[i]
        local cls = get(o, "ClassName")
        if cls and not SKIP[cls] then
            local a = addr(o)
            scanSeen[a] = true
            local st = stateOf(o, cls)
            local k = known[a]
            if not k then
                k = { obj = o, cls = cls, state = st, name = short(o) }
                known[a] = k
                if passNo > 1 then
                    changes[#changes + 1] = "NEW " .. k.name .. " [" .. cls .. "] " .. st
                    makeHot(a, k, t)
                end
            elseif k.state ~= st then
                changes[#changes + 1] = k.name .. " " .. st
                k.state = st
                makeHot(a, k, t)
            end
        end
    end
    scanPos = stop + 1
    if scanPos > #scanList then
        local gone = {}
        for a, k in pairs(known) do
            if not scanSeen[a] then
                gone[#gone + 1] = k.name
                known[a] = nil
                hot[a] = nil
            end
        end
        if #gone > 0 and passNo > 1 then
            changes[#changes + 1] = "GONE " .. table.concat(gone, ", ", 1, math.min(#gone, 60))
                .. (#gone > 60 and (" +" .. (#gone - 60)) or "")
        end
        if passNo == 1 then
            local n = 0
            for _ in pairs(known) do n = n + 1 end
            log(string.format("%.3f first pass: %d HUD objects (not logged)", rel, n))
        end
        scanList = nil
    end
    if #changes > 0 then log(string.format("%.3f SCAN %s", rel, table.concat(changes, " ; "))) end

    -- hot objects at 60 Hz
    if t >= nextSample then
        nextSample = t + SAMPLE_EVERY
        local out = {}
        for a, h in pairs(hot) do
            if t > h.untilT then
                hot[a] = nil
            else
                local st = stateOf(h.obj, h.cls) .. " m=" .. memUDim2(h.obj, 0x2C8)
                if st ~= h.last then
                    h.last = st
                    out[#out + 1] = h.name .. " " .. st
                end
            end
        end
        if #out > 0 then log(string.format("%.3f HOT %s", rel, table.concat(out, " ; "))) end
    end

    wait_()
end
flush()
print("[ComboRec] stopped")
