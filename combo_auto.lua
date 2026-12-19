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

local VERSION = "v7"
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
print("[ComboAuto] v7 running (stop: _G.ComboAutoRunId = \"stop\")")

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
        local prevAlive = prevGui ~= nil and get(prevGui, "Parent") ~= nil
        local sameAsLast = prevSeq == seq and prevAlive and t - prevAt < DUP_WINDOW
        local dup = handled[a] or (sameAsLast and prevDone)
        local resume = (not dup) and sameAsLast and nextIdx > 1 and nextIdx < 99
        cur, curAddr = gui, a
        lastSeq = seq
        if resume then
            -- copy of a prompt we're half way through: carry on from the next key
            handled[a] = true
            log(string.format("%.3f copy of the current prompt keys=%s, continuing at key %d", rel, seq, nextIdx))
        elseif dup then
            seenAt, nextAt, lastPress = t, t + FIRST_DELAY, nil
            nextIdx = 99
            log(string.format("%.3f duplicate prompt keys=%s (%.2f s after the last one), not pressing", rel, seq,
                t - prevAt))
        else
            seenAt, nextAt, lastPress = t, t + FIRST_DELAY, nil
            pressedAt, tries = {}, {}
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
        -- how did the last pressed key change? (logged once, ~80 ms later)
        if lastPress and t - lastPress.t > 0.08 and not lastPress.after then
            lastPress.after = true
            log(string.format("%.3f   after %s: %s | fill=%s", rel, lastPress.letter, keyLook(ks[lastPress.i]),
                tostring(fillOf(p))))
        end
        -- v7: a key the game didn't take. A taken key disappears from the
        -- panel ~0.25-0.33 s after its press; in the v6 log a Z press was
        -- dropped and Z sat there until the bar ran out (prompt failed). So a
        -- pressed key still there after RETRY gets pressed again (max 2 more).
        for j = 1, nextIdx - 1 do
            local kj = ks[j]
            if kj and kj.letter and pressedAt[j] then
                if t - pressedAt[j] >= RETRY and (tries[j] or 0) < MAX_RETRIES and robloxFocused() then
                    tries[j] = (tries[j] or 0) + 1
                    log(string.format("%.3f   Key%d %s still there %.0f ms after its press, pressing again (retry %d) | fill=%s",
                        rel, j, kj.letter, (t - pressedAt[j]) * 1000, tries[j], tostring(fillOf(p))))
                    press(kj.letter)
                    pressedAt[j] = t
                    nextAt = math.max(nextAt, t + BETWEEN)
                end
                break   -- only the first key still waiting
            end
        end
        local k = ks[nextIdx]
        if k and k.letter and t >= nextAt and robloxFocused() then
            log(string.format("%.3f   press Key%d %s (%.0f ms after prompt) before: %s | fill=%s", rel, nextIdx,
                k.letter, (t - seenAt) * 1000, keyLook(k), tostring(fillOf(p))))
            press(k.letter)
            lastPress = { i = nextIdx, letter = k.letter, t = t }
            pressedAt[nextIdx] = t
            nextIdx = nextIdx + 1
            nextAt = t + BETWEEN
            if not ks[nextIdx] then prevDone = true end
        end
    end

    wait_()
end
flush()
print("[ComboAuto] stopped")
