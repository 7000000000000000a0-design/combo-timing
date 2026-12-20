--[[
  Ritual key prompt auto presser v3 (Matcha, external / no hooks)

  From your recordings, the key prompt is:
    PlayerGui ... RitualGui (BillboardGui)
      Panel (CanvasGroup) > Body
        Fill            the draining time bar
        Keys > Key1, Key2, ...  each with Glyph (TextLabel, the letter)
  It only lives ~1.5 s, so this script looks for RitualGui EVERY frame (a
  cheap lookup once it knows where RitualGui gets parented) and presses the
  Glyph letters in order Key1, Key2, ... as soon as each key exists.

  Every press is logged together with how the key looked before and after
  (tile / glyph / flash transparency and colour), so the next log shows
  exactly how the game marks a key as done.

  Settings (optional, set before running):
    _G.ComboAuto = { firstDelay = 0.08, between = 0.10, retry = 0.55 }
      firstDelay: wait after the prompt appears before the first key
      between:    wait between keys
      retry:      press a key again if it's still on the panel this long after

  Log:  <matcha workspace>/combo_auto_log.txt
  Stop: _G.ComboAutoRunId = "stop"
]]

local VERSION = "v8"
local G = (type(getgenv) == "function" and getgenv()) or _G
local RUN_ID = tostring(type(tick) == "function" and tick() or 0) .. "-" .. tostring(math.random(1, 1e9))
G.ComboAutoRunId = RUN_ID
_G.ComboAutoRunId = RUN_ID
local function stillCurrent() return G.ComboAutoRunId == RUN_ID and _G.ComboAutoRunId == RUN_ID end

local cfg = (type(_G.ComboAuto) == "table" and _G.ComboAuto) or {}
local FIRST_DELAY = tonumber(cfg.firstDelay) or 0.08
local BETWEEN = tonumber(cfg.between) or 0.10
local HOLD = 0.03
local GUI_NAME = "RitualGui"
local SCAN_CHUNK = 500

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
    if obj == nil then return nil end
    local ok, v = pcall(function() return obj[prop] end)
    if ok then return v end
    return nil
end
local function child(obj, name)
    if not obj then return nil end
    local ok, c = pcall(function() return obj:FindFirstChild(name) end)
    return ok and c or nil
end
local function kids(obj)
    local ok, l = pcall(function() return obj:GetChildren() end)
    return ok and type(l) == "table" and l or {}
end
local function desc(obj)
    local ok, l = pcall(function() return obj:GetDescendants() end)
    return ok and type(l) == "table" and l or {}
end
local function addr(obj) return tostring(get(obj, "Address") or obj) end
local function num(v) return type(v) == "number" and string.format("%.2f", v) or "-" end
local function col(c)
    if c == nil then return "-" end
    local r, g, b = get(c, "R"), get(c, "G"), get(c, "B")
    if type(r) ~= "number" then return "-" end
    return string.format("%d/%d/%d", r * 255, g * 255, b * 255)
end

local LP = game:GetService("Players").LocalPlayer
local function playerGui() return LP and LP:FindFirstChild("PlayerGui") end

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
-- the prompt
-------------------------------------------------------------------------------
-- where RitualGui gets parented: PlayerGui first; otherwise found by a slow
-- background walk of PlayerGui, after which its parent is checked every frame
local homes = {}
do
    local pg = playerGui()
    if pg then homes[1] = pg end
end
local scanList, scanPos = nil, 1
local function slowFind()
    if not scanList then
        local pg = playerGui()
        scanList = pg and desc(pg) or {}
        scanPos = 1
    end
    local stop = math.min(#scanList, scanPos + SCAN_CHUNK - 1)
    for i = scanPos, stop do
        local o = scanList[i]
        if get(o, "Name") == GUI_NAME then
            local p = get(o, "Parent")
            if p then
                local known = false
                for _, h in ipairs(homes) do if addr(h) == addr(p) then known = true end end
                if not known then
                    homes[#homes + 1] = p
                    log("RitualGui found under", tostring(get(p, "Name")), "- now checked every frame")
                end
                scanList = nil
                return o
            end
        end
    end
    scanPos = stop + 1
    if scanPos > #scanList then scanList = nil end
    return nil
end

local function findGui()
    for _, h in ipairs(homes) do
        local g = child(h, GUI_NAME)
        if g then return g end
    end
    return nil
end

-- v4: Matcha's FindFirstChild returns nothing under this BillboardGui (v3's
-- log: prompt seen, keys empty), but GetDescendants works (the recorder saw
-- every part). Descendants come depth-first, Key1, Tile, Slot, Flash, Glyph,
-- Key2, ..., so each Glyph / Tile / Flash belongs to the last KeyN before it.
local function parts(gui)
    local p = { keys = {} }
    local curKey
    for _, d in ipairs(desc(gui)) do
        local name = tostring(get(d, "Name"))
        local n = tonumber(name:match("^Key(%d+)$"))
        if n then
            curKey = { obj = d }
            p.keys[n] = curKey
        elseif name == "Fill" then
            p.fill = d
        elseif curKey and (name == "Glyph" or name == "Tile" or name == "Flash") then
            curKey[name:lower()] = d
        end
    end
    for _, k in pairs(p.keys) do
        local t = k.glyph and get(k.glyph, "Text")
        local letter = type(t) == "string" and t:match("^%s*(%a)%s*$")
        k.letter = letter and letter:upper() or nil
        k.rawText = t
    end
    return p
end

local function keyLook(k)
    if not k then return "none" end
    return string.format("tile=%s/%s glyph=%s/%s flash=%s",
        num(get(k.tile, "BackgroundTransparency")), col(get(k.tile, "BackgroundColor3")),
        num(get(k.glyph, "TextTransparency")), col(get(k.glyph, "TextColor3")),
        num(get(k.flash, "BackgroundTransparency")))
end
local function fillOf(p)
    local s = p.fill and get(p.fill, "AbsoluteSize")
    local h = s and get(s, "Y")
    return type(h) == "number" and math.floor(h) or "-"
end
local function seqOf(p)
    local seq, n = {}, 0
    for i in pairs(p.keys) do if i > n then n = i end end
    for i = 1, n do
        local k = p.keys[i]
        seq[i] = k and (k.letter or ("[" .. tostring(k.rawText) .. "]")) or "_"
    end
    return table.concat(seq)
end

-------------------------------------------------------------------------------
-- main loop
-------------------------------------------------------------------------------
log("started combo auto", VERSION, "keypress:", type(keypress), "firstDelay", FIRST_DELAY, "between", BETWEEN)
print("[ComboAuto] v8 running (stop: _G.ComboAutoRunId = \"stop\")")

local t0 = clock()
local cur, curAddr = nil, nil
local seenAt, nextIdx, nextAt, lastPress = 0, 1, 0, nil
local lastSeq = ""
local handled = {}            -- RitualGui addresses already answered
local prevSeq, prevAt, prevDone, prevGui = nil, -1e9, false, nil
local DUP_WINDOW = 1.5
local pressedAt, tries = {}, {}   -- per key index of the current prompt
local RETRY = tonumber(cfg.retry) or 0.55
local MAX_RETRIES = 2
local waiting, doneAt, dupAt = nil, nil, nil   -- doneAt unused, kept nil
local lastOwnPress = -1e9
local REBUILD_WINDOW = 0.35   -- new RitualGui this soon after our press = rebuild
local DUP_GRACE = 0.9         -- an ignored copy still up with keys after this was real
local lastFlush = 0

while stillCurrent() do
    local t = clock()
    local rel = t - t0
    if t - lastFlush > 1 then lastFlush = t; flush() end

    local gui = findGui()
    if not gui then slowFind() end

    if gui and addr(gui) ~= curAddr then
        local a = addr(gui)
        local p = parts(gui)
        local seq = seqOf(p)
        -- The game sometimes puts up a second RitualGui ~0.2 s into the same
        -- prompt, WHILE the first is still up (v4 pressed it again: 2 extra
        -- keys). v5 skipped anything within 1.5 s, which also skipped real
        -- prompts that came 0.5 s after the last one closed. v6: it's only a
        -- copy if the previous prompt's RitualGui is still there.
        -- v8: the game also rebuilds the RitualGui (new one, bar at 0) within
        -- ~0.2 s of one of OUR presses; count that as the same prompt too.
        local prevAlive = prevGui ~= nil and get(prevGui, "Parent") ~= nil
        local rebuilt = prevSeq == seq and t - lastOwnPress < REBUILD_WINDOW
        local sameAsLast = prevSeq == seq and ((prevAlive and t - prevAt < DUP_WINDOW) or rebuilt)
        local dup = handled[a] or (sameAsLast and prevDone)
        local resume = (not dup) and sameAsLast and nextIdx > 1 and nextIdx < 99
        cur, curAddr = gui, a
        lastSeq = seq
        if resume then
            -- copy of a prompt we're half way through: carry on from the next key
            handled[a] = true
            waiting = nil
            log(string.format("%.3f copy of the current prompt keys=%s, continuing at key %d", rel, seq, nextIdx))
        elseif dup then
            seenAt, nextAt, lastPress = t, t + FIRST_DELAY, nil
            pressedAt, tries, waiting = {}, {}, nil
            nextIdx, dupAt = 99, t
            log(string.format("%.3f duplicate prompt keys=%s (%.2f s after the last one), not pressing", rel, seq,
                t - prevAt))
        else
            seenAt, nextAt, lastPress = t, t + FIRST_DELAY, nil
            pressedAt, tries, waiting, doneAt = {}, {}, nil, nil
            nextIdx = 1
            handled[a] = true
            prevSeq, prevAt, prevDone, prevGui = seq, t, false, gui
            log(string.format("%.3f PROMPT keys=%s fill=%s", rel, seq, tostring(fillOf(p))))
        end
        -- what's inside, once per prompt (for the next fix if keys are empty)
        local names = {}
        for i, d in ipairs(desc(gui)) do
            if i > 40 then break end
            names[#names + 1] = tostring(get(d, "Name")) .. ":" .. tostring(get(d, "ClassName"))
        end
        log("    contents: " .. (#names > 0 and table.concat(names, " ") or "(GetDescendants returned nothing)"))
    elseif not gui and cur then
        if nextIdx < 99 then
            log(string.format("%.3f prompt closed after %.2f s, %d keys pressed", rel, t - seenAt, nextIdx - 1))
        end
        cur, curAddr = nil, nil
    end

    if cur then
        local p = parts(cur)
        local ks = p.keys
        local seq = seqOf(p)
        if seq ~= lastSeq then
            lastSeq = seq
            log(string.format("%.3f   keys now %s", rel, seq))
        end
        local fillNow = tonumber(fillOf(p))
        -- v8: one key at a time. After a press, wait until the game takes it
        -- (the key disappears from the panel, ~0.25 s) before the next one,
        -- so a key the game already counted is never pressed again. (v7 sent
        -- the 2nd Z of a "ZZ" prompt the 1st Z had already finished; that
        -- extra Z started a new ritual, which it answered, over and over.)
        if waiting then
            local kw = ks[waiting.i]
            if not (kw and kw.letter) then
                waiting = nil                    -- taken
                nextAt = math.max(nextAt, t + 0.03)
            elseif t - waiting.t >= RETRY and (tries[waiting.i] or 0) < MAX_RETRIES and robloxFocused() then
                tries[waiting.i] = (tries[waiting.i] or 0) + 1
                log(string.format("%.3f   Key%d %s still there %.0f ms after its press, pressing again (retry %d) | fill=%s",
                    rel, waiting.i, kw.letter, (t - waiting.t) * 1000, tries[waiting.i], tostring(fillNow)))
                press(kw.letter)
                lastOwnPress = t
                waiting.t, waiting.fill = t, fillNow
            end
        end
        -- an ignored copy that's still up with keys after DUP_GRACE was real
        if nextIdx == 99 and dupAt and t - dupAt > DUP_GRACE then
            local k1 = nil
            for i = 1, 8 do if ks[i] and ks[i].letter then k1 = i; break end end
            if k1 then
                log(string.format("%.3f   ignored prompt %s still up after %.1f s, answering it", rel, seq, t - dupAt))
                nextIdx, nextAt, pressedAt, tries, waiting, doneAt = k1, t, {}, {}, nil, nil
                handled[curAddr] = true
            end
            dupAt = nil
        end
        local k = ks[nextIdx]
        if nextIdx < 99 and not waiting and not doneAt and k and k.letter and t >= nextAt and robloxFocused() then
            log(string.format("%.3f   press Key%d %s (%.0f ms after prompt) | fill=%s", rel, nextIdx,
                k.letter, (t - seenAt) * 1000, tostring(fillNow)))
            press(k.letter)
            lastOwnPress = t
            lastPress = { i = nextIdx, letter = k.letter, t = t }
            pressedAt[nextIdx] = t
            waiting = { i = nextIdx, letter = k.letter, t = t, fill = fillNow }
            nextIdx = nextIdx + 1
            nextAt = t + BETWEEN
            if not ks[nextIdx] then prevDone = true end
        end
    end

    wait_()
end
flush()
print("[ComboAuto] stopped")
