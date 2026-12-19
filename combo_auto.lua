--[[
  Key-prompt auto presser (Matcha, external / no hooks)

  When the key prompt panel appears (the small vertical box listing keys such
  as X, Z, C with a draining bar on its left), it presses the keys in order,
  top to bottom, waiting for the game to take each key before pressing the
  next. The bar is only a time limit (every correct key refills it), so the
  safest timing is "as soon as the key is shown".

  How it finds the panel: a group of labels whose text is a single letter
  that APPEARS on screen while the script is running. Letter labels already
  on screen when the script starts (key hints and the like) are ignored until
  they disappear and come back. Once a panel has taken a key, the script
  remembers which ScreenGui it lives in (combo_auto_root.txt) and from then on
  only watches that one, so it reacts within a frame.

  Settings (optional, set before running):
    _G.ComboAuto = { firstDelay = 0.15, between = 0.05, retry = 0.45 }
      firstDelay: wait after the panel appears before the first key (it fades in)
      between:    wait after the game takes a key before pressing the next
      retry:      press the same key again if the game hasn't taken it by then

  Log:  <matcha workspace>/combo_auto_log.txt
  Stop: _G.ComboAutoRunId = "stop"
]]

local VERSION = "v2"
local G = (type(getgenv) == "function" and getgenv()) or _G
local RUN_ID = tostring(type(tick) == "function" and tick() or 0) .. "-" .. tostring(math.random(1, 1e9))
G.ComboAutoRunId = RUN_ID
_G.ComboAutoRunId = RUN_ID
local function stillCurrent() return G.ComboAutoRunId == RUN_ID and _G.ComboAutoRunId == RUN_ID end

local cfg = (type(_G.ComboAuto) == "table" and _G.ComboAuto) or {}
local FIRST_DELAY = tonumber(cfg.firstDelay) or 0.15
local BETWEEN = tonumber(cfg.between) or 0.05
local RETRY = tonumber(cfg.retry) or 0.45
local MAX_RETRIES = 2
local HOLD = 0.03             -- how long each key is held down
local SCAN_CHUNK = 400        -- objects per loop for the slow whole-HUD search
local ROOT_FILE = "combo_auto_root.txt"

-------------------------------------------------------------------------------
-- log
-------------------------------------------------------------------------------
local LOG_FILE = "combo_auto_log.txt"
local lines, dirty, flushedUpTo, started = {}, false, 0, false
local function log(...)
    local parts = {}
    for i = 1, select("#", ...) do parts[i] = tostring((select(i, ...))) end
    if #lines < 40000 then lines[#lines + 1] = table.concat(parts, " "); dirty = true end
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

local LP = game:GetService("Players").LocalPlayer
local function playerGui() return LP and LP:FindFirstChild("PlayerGui") end

local function letterOf(o)
    local cls = get(o, "ClassName")
    if cls ~= "TextLabel" and cls ~= "TextButton" then return nil end
    local t = get(o, "Text")
    if type(t) ~= "string" then return nil end
    local l = t:match("^%s*(%a)%s*$")
    return l and l:upper() or nil
end

-- shown on screen? Visible can read as nil in Matcha, so only "false" hides;
-- also hidden when (nearly) fully transparent, faded out by a CanvasGroup,
-- or zero-sized. Checks the label and up to 4 ancestors.
local function shown(o)
    local cur = o
    for i = 0, 4 do
        if not cur then break end
        local cls = get(cur, "ClassName")
        if cls == "ScreenGui" then
            if get(cur, "Enabled") == false then return false end
            break
        end
        if get(cur, "Visible") == false then return false end
        local gt = get(cur, "GroupTransparency")
        if type(gt) == "number" and gt > 0.9 then return false end
        if i == 0 then
            local tt = get(cur, "TextTransparency")
            if type(tt) == "number" and tt > 0.9 then return false end
            local w, h = xy(get(cur, "AbsoluteSize"))
            if w and (w < 1 or h < 1) then return false end
        end
        cur = get(cur, "Parent")
    end
    return true
end

-- the panel a letter belongs to: up to 3 levels above it, never the whole HUD
local function panelOf(label)
    local best = get(label, "Parent") or label
    local cur = best
    for _ = 1, 2 do
        local up = get(cur, "Parent")
        if not up then break end
        local cls = get(up, "ClassName")
        if cls == "ScreenGui" or cls == "PlayerGui" then break end
        if #desc(up) > 120 then break end
        best, cur = up, up
    end
    return best
end
local function screenGuiOf(o)
    local cur = o
    for _ = 1, 30 do
        if not cur then return nil end
        if get(cur, "ClassName") == "ScreenGui" then return cur end
        cur = get(cur, "Parent")
    end
    return nil
end

-------------------------------------------------------------------------------
-- keys
-------------------------------------------------------------------------------
local function robloxFocused()
    if type(isrbxactive) == "function" then
        local ok, v = pcall(isrbxactive)
        if ok and type(v) == "boolean" then return v end
    end
    return true
end
local function press(letter)
    if type(keypress) ~= "function" then return false end
    local vk = string.byte(letter)
    pcall(keypress, vk)
    wait_(HOLD)
    if type(keyrelease) == "function" then pcall(keyrelease, vk) end
    return true
end

-------------------------------------------------------------------------------
-- finding letter labels
-------------------------------------------------------------------------------
-- learned root (fast): the ScreenGui the panel lives in
local root, rootName = nil, nil
if type(readfile) == "function" then
    local ok, s = pcall(readfile, ROOT_FILE)
    if ok and type(s) == "string" and #s > 0 then rootName = s:gsub("%s+$", "") end
end
local function findRoot()
    if not rootName then return nil end
    local pg = playerGui()
    return pg and pg:FindFirstChild(rootName)
end

-- slow path: chunked walk of all of PlayerGui
local scanList, scanPos, scanFound = nil, 1, {}
local function slowScan()
    if not scanList then
        local pg = playerGui()
        scanList = pg and desc(pg) or {}
        scanPos, scanFound = 1, {}
    end
    local stop = math.min(#scanList, scanPos + SCAN_CHUNK - 1)
    for i = scanPos, stop do
        local o = scanList[i]
        if letterOf(o) then scanFound[#scanFound + 1] = o end
    end
    scanPos = stop + 1
    if scanPos > #scanList then
        local f = scanFound
        scanList = nil
        return f
    end
    return nil
end

-- known letter labels (address -> object), refreshed by the scans
local known = {}
local function absorb(list)
    local fresh = {}
    for _, o in ipairs(list) do fresh[addr(o)] = o end
    known = fresh
end

-- group the visible letters by panel, each sorted top to bottom
local function visibleGroups()
    local groups = {}
    for a, o in pairs(known) do
        if get(o, "Parent") == nil or not screenGuiOf(o) then
            -- destroyed, or its box was removed from the HUD
            known[a] = nil
        else
            local l = letterOf(o)
            if l and shown(o) then
                local x, y = xy(get(o, "AbsolutePosition"))
                if x then
                    local p = panelOf(o)
                    local pa = addr(p)
                    local g = groups[pa]
                    if not g then g = { panel = p, keys = {} }; groups[pa] = g end
                    g.keys[#g.keys + 1] = { obj = o, addr = a, letter = l, x = x, y = y }
                end
            end
        end
    end
    -- the game also spells words out one letter per label ("PRESS ANY KEY",
    -- "CLICK TO CHOOSE"): those rows are horizontal. The key prompt is a
    -- vertical column, so drop groups whose letters sit on one row or that
    -- are too long to be a prompt.
    for pa, g in pairs(groups) do
        local minY, maxY = math.huge, -math.huge
        for _, k in ipairs(g.keys) do
            if k.y < minY then minY = k.y end
            if k.y > maxY then maxY = k.y end
        end
        if #g.keys > 8 or (#g.keys >= 2 and maxY - minY < 8) then groups[pa] = nil end
    end
    for _, g in pairs(groups) do
        table.sort(g.keys, function(p, q)
            if math.abs(p.y - q.y) > 4 then return p.y < q.y end
            return p.x < q.x
        end)
        local s = {}
        for i, k in ipairs(g.keys) do s[i] = k.letter end
        g.seq = table.concat(s)
    end
    return groups
end

-------------------------------------------------------------------------------
-- main loop
-------------------------------------------------------------------------------
log("started combo auto", VERSION, "keypress:", type(keypress), "learned root:", tostring(rootName),
    "firstDelay", FIRST_DELAY, "between", BETWEEN, "retry", RETRY)
print("[ComboAuto] running (stop: _G.ComboAutoRunId = \"stop\")")

local t0 = clock()
local state = {}          -- [panel address] = { static, armedAt, ... }
local firstScanDone = false
local firstPass = true    -- letters visible on the first pass are static hints
local lastFlush = 0

while stillCurrent() do
    local t = clock()
    if t - lastFlush > 1 then lastFlush = t; flush() end

    -- refresh the label list: learned root every loop, else the slow walk
    if not root or get(root, "Parent") == nil then root = findRoot() end
    if root then
        local list = {}
        for _, o in ipairs(desc(root)) do
            if letterOf(o) then list[#list + 1] = o end
        end
        absorb(list)
        firstScanDone = true
    else
        local f = slowScan()
        if f then absorb(f); firstScanDone = true end
    end

    if firstScanDone then
        local groups = visibleGroups()
        -- panels that disappeared
        for pa, st in pairs(state) do
            if not groups[pa] then
                if st.armedAt and st.pressed > 0 then
                    log(string.format("%.3f panel closed after %d keys (%s)", t - t0, st.pressed, st.done))
                end
                state[pa] = nil
            end
        end
        local isFirst = firstPass
        for pa, g in pairs(groups) do
            local st = state[pa]
            if not st then
                -- first time we see this panel visible
                st = { pressed = 0, done = "", tries = 0 }
                state[pa] = st
                if firstPass and not rootName then
                    -- already on screen at start: a static hint, not a prompt
                    st.static = true
                    log(string.format("%.3f ignoring letters already on screen: %s in %s", t - t0, g.seq,
                        fullName(g.panel)))
                else
                    st.armedAt = t
                    log(string.format("%.3f PANEL %s keys=%s", t - t0, fullName(g.panel), g.seq))
                end
            end
            if st.armedAt and t - st.armedAt >= FIRST_DELAY and robloxFocused() then
                local top = g.keys[1]
                local sig = top.addr .. top.letter .. #g.keys
                local changed = st.lastSig ~= nil and st.lastSig ~= sig
                if changed then
                    -- the game took the previous key
                    log(string.format("%.3f   took %s after %.0f ms; now %s", t - t0, st.lastLetter,
                        (t - st.pressAt) * 1000, g.seq))
                    st.done = st.done .. st.lastLetter
                    st.lastSig, st.tries = nil, 0
                    st.nextAt = t + BETWEEN
                    if not root then
                        local sg = screenGuiOf(g.panel)
                        if sg then
                            root, rootName = sg, tostring(get(sg, "Name"))
                            if type(writefile) == "function" then pcall(writefile, ROOT_FILE, rootName) end
                            log("learned panel ScreenGui:", rootName)
                        end
                    end
                end
                local due = (st.lastSig == nil and t >= (st.nextAt or 0))
                    or (st.lastSig == sig and t - st.pressAt >= RETRY and st.tries < MAX_RETRIES)
                if due then
                    if st.lastSig == sig then
                        st.tries = st.tries + 1
                        log(string.format("%.3f   %s not taken after %.0f ms, pressing again", t - t0, top.letter,
                            (t - st.pressAt) * 1000))
                    end
                    st.lastSig, st.lastLetter, st.pressAt = sig, top.letter, t
                    st.pressed = st.pressed + 1
                    log(string.format("%.3f   press %s (%.0f ms after panel)", t - t0, top.letter,
                        (t - st.armedAt) * 1000))
                    press(top.letter)
                end
            end
        end
        if isFirst then firstPass = false end
    end

    wait_()
end
flush()
print("[ComboAuto] stopped")
