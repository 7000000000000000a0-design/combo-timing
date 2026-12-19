--[[
  Key-prompt recorder (Matcha, external / no hooks)

  Records the key prompt panel (the small vertical box with key letters such
  as X / Z / C and a draining bar on its left) while you play yourself:
    * every time a panel with single-letter keys appears: a map of the whole
      panel (names, classes, positions, sizes, text)
    * ~60 times a second while it is up: every object in the panel whose
      position, size, text or visibility changed (size also read from memory,
      which is current, so the draining bar is exact)
    * every key you press (A-Z, Space, Shift, mouse buttons), press and release
  It never presses anything.

  Log:  <matcha workspace>/combo_record_log.txt
  Stop: _G.ComboRecRunId = "stop"
]]

local VERSION = "v1"
local G = (type(getgenv) == "function" and getgenv()) or _G
local RUN_ID = tostring(type(tick) == "function" and tick() or 0) .. "-" .. tostring(math.random(1, 1e9))
G.ComboRecRunId = RUN_ID
_G.ComboRecRunId = RUN_ID
local function stillCurrent() return G.ComboRecRunId == RUN_ID and _G.ComboRecRunId == RUN_ID end

local SAMPLE_EVERY = 1 / 60
local SCAN_CHUNK = 300        -- objects checked per loop while searching
local MAX_LINES = 80000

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
local function inHud(o)
    local cur = o
    for _ = 1, 30 do
        if not cur then return false end
        if get(cur, "ClassName") == "ScreenGui" then return true end
        cur = get(cur, "Parent")
    end
    return false
end

local memOK = type(memory_read) == "function"
local function memUDim2(obj, off)
    if not memOK then return nil end
    local a = get(obj, "Address")
    if type(a) ~= "number" then return nil end
    local ok, xs, xo, ys, yo = pcall(function()
        return memory_read("float", a + off), memory_read("int", a + off + 4),
            memory_read("float", a + off + 8), memory_read("int", a + off + 12)
    end)
    if not ok then return nil end
    return string.format("%.4f,%d,%.4f,%d", xs, xo, ys, yo)
end

local function letterOf(o)
    local cls = get(o, "ClassName")
    if cls ~= "TextLabel" and cls ~= "TextButton" then return nil end
    local t = get(o, "Text")
    if type(t) ~= "string" then return nil end
    local l = t:match("^%s*(%a)%s*$")
    return l and l:upper() or nil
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
-- finding the panel: walk PlayerGui a chunk at a time looking for
-- single-letter labels; the panel is the label's grandparent (box -> column)
-------------------------------------------------------------------------------
local scanList, scanPos, scanFound = nil, 1, {}
-- climb up to 3 levels from the letter, but never to something big (the
-- whole HUD); the panel in the video has well under 100 objects
local function panelOf(label)
    local best = get(label, "Parent") or label
    local cur = best
    for _ = 1, 2 do
        local up = get(cur, "Parent")
        if not up or get(up, "ClassName") == "ScreenGui" or get(up, "ClassName") == "PlayerGui" then break end
        if #desc(up) > 120 then break end
        best, cur = up, up
    end
    return best
end
local MAX_PANELS = 8
local function scanStep()
    if not scanList then
        local pg = LP and LP:FindFirstChild("PlayerGui")
        scanList = pg and desc(pg) or {}
        scanPos, scanFound = 1, {}
    end
    local stop = math.min(#scanList, scanPos + SCAN_CHUNK - 1)
    for i = scanPos, stop do
        local o = scanList[i]
        local l = letterOf(o)
        if l and inHud(o) then scanFound[#scanFound + 1] = { obj = o, letter = l } end
    end
    scanPos = stop + 1
    if scanPos > #scanList then
        local found = scanFound
        scanList = nil
        return found
    end
    return nil
end

local function describe(d)
    local x, y = xy(get(d, "AbsolutePosition"))
    local w, h = xy(get(d, "AbsoluteSize"))
    local text = get(d, "Text")
    return string.format("%s [%s] pos=%s,%s size=%s,%s vis=%s%s",
        fullName(d), tostring(get(d, "ClassName")),
        x and math.floor(x) or "-", y and math.floor(y) or "-", w and math.floor(w) or "-", h and math.floor(h) or "-",
        tostring(get(d, "Visible")), type(text) == "string" and (" text=" .. text:sub(1, 40)) or "")
end

-------------------------------------------------------------------------------
-- main loop
-------------------------------------------------------------------------------
log("started combo recorder", VERSION, "memory_read:", type(memory_read), "iskeypressed:", type(iskeypressed),
    "player:", LP and LP.Name)
print("[ComboRec] recording to " .. LOG_FILE .. " (stop: _G.ComboRecRunId = \"stop\")")

local panels = {}      -- [address] = { obj, name, mapped }
local lastLetters = ""
local last, lastBox, nameOf = {}, {}, {}
local nextSample, lastFlush = 0, 0
local t0 = clock()

while stillCurrent() do
    local t = clock()
    if t - lastFlush > 1 then lastFlush = t; flush() end

    -- inputs every loop, logged on change
    for _, k in ipairs(KEYS) do
        local down = pressed(k[1], k[2])
        if down ~= (keyState[k[1]] or false) then
            keyState[k[1]] = down
            log(string.format("%.3f INPUT %s %s", t - t0, k[1], down and "DOWN" or "UP"))
        end
    end

    -- search for letter labels (spread over several loops)
    local found = scanStep()
    if found then
        local sig = {}
        for _, f in ipairs(found) do
            local p = panelOf(f.obj)
            local a = addr(p)
            local count = 0
            for _ in pairs(panels) do count = count + 1 end
            if not panels[a] and count < MAX_PANELS then
                panels[a] = { obj = p, name = fullName(p) }
                log(string.format("%.3f PANEL candidate %s (key %s at %s)", t - t0, panels[a].name, f.letter,
                    fullName(f.obj)))
            end
            local x, y = xy(get(f.obj, "AbsolutePosition"))
            sig[#sig + 1] = string.format("%s@%s,%s vis=%s", f.letter, x and math.floor(x) or "-",
                y and math.floor(y) or "-", tostring(get(f.obj, "Visible")))
        end
        local s = table.concat(sig, " ")
        if s ~= lastLetters then
            lastLetters = s
            log(string.format("%.3f LETTERS %s", t - t0, s == "" and "(none)" or s))
        end
    end

    -- track every candidate panel's objects at 60 Hz
    if t >= nextSample then
        nextSample = t + SAMPLE_EVERY
        local changes, seen = {}, {}
        for pa, pinfo in pairs(panels) do
            if not pinfo.mapped then
                pinfo.mapped = true
                log("map of", pinfo.name)
                log("  " .. describe(pinfo.obj))
                local n = 0
                for _, d in ipairs(desc(pinfo.obj)) do
                    n = n + 1
                    if n > 300 then log("  ...more"); break end
                    log("  " .. describe(d))
                end
            end
            local prefix = pinfo.name .. "."
            local list = desc(pinfo.obj)
            table.insert(list, 1, pinfo.obj)
            for _, d in ipairs(list) do
                local a = addr(d)
                if not seen[a] then
                    seen[a] = true
                    local x, y = xy(get(d, "AbsolutePosition"))
                    if x then
                        local w, h = xy(get(d, "AbsoluteSize"))
                        local text = get(d, "Text")
                        local vis = get(d, "Visible")
                        local box = string.format("%d,%d %dx%d v=%s%s", math.floor(x), math.floor(y),
                            math.floor(w or 0), math.floor(h or 0), tostring(vis),
                            type(text) == "string" and (" '" .. text:sub(1, 20) .. "'") or "")
                        local state = box .. "|" .. (memUDim2(d, 0x2C8) or "")
                        if last[a] ~= state then
                            if not last[a] then
                                local n = fullName(d)
                                nameOf[a] = n:sub(1, #prefix) == prefix and n:sub(#prefix + 1) or n
                                changes[#changes + 1] = "NEW " .. nameOf[a] .. " [" .. tostring(get(d, "ClassName")) .. "] " .. state
                            else
                                changes[#changes + 1] = nameOf[a] .. " " .. state
                            end
                            last[a] = state
                        end
                    end
                end
            end
            -- panel destroyed?
            if not inHud(pinfo.obj) then
                log(string.format("%.3f PANEL gone %s", t - t0, pinfo.name))
                panels[pa] = nil
            end
        end
        for a in pairs(last) do
            if not seen[a] then changes[#changes + 1] = "GONE " .. tostring(nameOf[a]); last[a] = nil end
        end
        if #changes > 0 then
            log(string.format("%.3f F %s", t - t0, table.concat(changes, " ; ")))
        end
    end

    wait_()
end
flush()
print("[ComboRec] stopped")
