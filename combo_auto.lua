--[[
  Ritual key prompt auto presser (Matcha, external / no hooks)

  The key prompt (from your recordings):
    PlayerGui ... RitualGui (BillboardGui)
      Panel (CanvasGroup) > Body
        Fill            the draining time bar
        Keys > Key1, Key2, ...  each with Glyph (TextLabel, the letter)
  A key vanishes from the panel once the game has taken it.

  v10 rules (learned from the logs):
    * RitualGui is looked up every frame; every new one is a new prompt
      (the "copies" v5-v9 skipped were your next cast arriving early)
    * press the FIRST key still on the panel, then wait for it to vanish
      before the next one, so a key the game already took is never repeated
    * if the bar jumps up when a key is taken, the prompt is complete: stop
      ("ZZ" prompts finish on the first Z; a 2nd Z lands in your next prompt)
    * a key still there RETRY after its press is pressed again (max 2 more)
  v12: after X the move's blast freezes the bar and keys are ignored; the
    next key goes in as soon as the bar drains again. Each prompt's bar
    trace is logged when it closes.

  Settings (optional, set before running):
    _G.ComboAuto = { firstDelay = 0.25, between = 0.03, retry = 0.55 }

  Log:  <matcha workspace>/combo_auto_log.txt
  Stop: _G.ComboAutoRunId = "stop"
]]

local VERSION = "v13"
local G = (type(getgenv) == "function" and getgenv()) or _G
local RUN_ID = tostring(type(tick) == "function" and tick() or 0) .. "-" .. tostring(math.random(1, 1e9))
G.ComboAutoRunId = RUN_ID
_G.ComboAutoRunId = RUN_ID
local function stillCurrent() return G.ComboAutoRunId == RUN_ID and _G.ComboAutoRunId == RUN_ID end

local cfg = (type(_G.ComboAuto) == "table" and _G.ComboAuto) or {}
-- v13: wait before the FIRST key. At 80 ms the game sometimes rejects it
-- (bar freezes, blast, you fall over, prompt lost). This goes up 50 ms each
-- time that happens (max 0.6 s) and is remembered while Roblox stays open.
local FIRST_DELAY = tonumber(cfg.firstDelay) or tonumber(G.ComboAutoFirstDelay) or 0.25
local BETWEEN = tonumber(cfg.between) or 0.03
local HOLD = 0.03
local RETRY = tonumber(cfg.retry) or 0.55
local MAX_RETRIES = 2
local FILL_JUMP = 12          -- bar rising this much as a key is taken = prompt done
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
log("started combo auto", VERSION, "keypress:", type(keypress), "firstDelay", FIRST_DELAY, "between", BETWEEN,
    "retry", RETRY)
print("[ComboAuto] " .. VERSION .. " running (stop: _G.ComboAutoRunId = \"stop\")")

local t0 = clock()
local cur, curAddr = nil, nil
local seenAt, nextAt, lastSeq = 0, 0, ""
local waiting, doneAt, pressCount, blockedLogged = nil, nil, 0, false
local tries = {}
local lastOwnPress = -1e9
local lastFlush = 0
local ack, fillTrace, lastFillT = nil, {}, nil
local hist = {}
local firstPressT, freezeChecked = nil, true
local DRAIN_LOOK = 0.06   -- compare the bar with this long ago
local DRAIN_MIN = 2       -- it must have dropped this much (frozen bar jitters by 1)
local ACK_WAIT = tonumber(cfg.ackWait) or 0.6    -- press anyway after this

while stillCurrent() do
    local t = clock()
    local rel = t - t0
    if t - lastFlush > 1 then lastFlush = t; flush() end

    local gui = findGui()
    if not gui then slowFind() end

    if gui and addr(gui) ~= curAddr then
        if cur then
            log(string.format("%.3f   (replaced by a new prompt after %.2f s, %d presses) bar ms:fill %s", rel,
                t - seenAt, pressCount, table.concat(fillTrace, " ")))
        end
        cur, curAddr = gui, addr(gui)
        local p = parts(gui)
        lastSeq = seqOf(p)
        seenAt, waiting, doneAt, pressCount, blockedLogged, tries = t, nil, nil, 0, false, {}
        ack, fillTrace, lastFillT, hist = nil, {}, nil, {}
        firstPressT, freezeChecked = nil, true
        -- if one of our presses went out just now it may land in this prompt:
        -- give the panel time to show that before pressing
        nextAt = math.max(t + FIRST_DELAY, lastOwnPress + 0.3)
        log(string.format("%.3f PROMPT keys=%s fill=%s", rel, lastSeq, tostring(fillOf(p))))
    elseif not gui and cur then
        log(string.format("%.3f prompt closed after %.2f s, %d presses | bar ms:fill %s", rel, t - seenAt, pressCount,
            table.concat(fillTrace, " ")))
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

        if waiting then
            local kw = ks[waiting.i]
            if not (kw and kw.letter) then
                -- taken; a jump in the bar means the whole prompt is done
                if waiting.fill and waiting.fill >= 120 and fillNow and fillNow > waiting.fill + FILL_JUMP then
                    doneAt = t
                    log(string.format("%.3f   bar jumped %d -> %d after %s: prompt complete, not pressing the rest",
                        rel, waiting.fill, fillNow, waiting.letter))
                end
                -- v11: the key vanishing is only the animation. The game's
                -- confirmation is the bar dropping a step (~160 -> ~131). In
                -- the v10 log every X Z where Z went in while the bar still
                -- read ~160 failed (closed at 0.69 s, no jump); the one where
                -- Z went in at 131 worked. So wait for that drop (max ACK_WAIT).
                if not doneAt then
                    ack = { since = t }
                end
                waiting = nil
                nextAt = math.max(nextAt, t + BETWEEN)
            elseif t - waiting.t >= RETRY and (tries[waiting.i] or 0) < MAX_RETRIES and robloxFocused() then
                tries[waiting.i] = (tries[waiting.i] or 0) + 1
                log(string.format("%.3f   Key%d %s still there %.0f ms after its press, pressing again (retry %d) | fill=%s",
                    rel, waiting.i, kw.letter, (t - waiting.t) * 1000, tries[waiting.i], tostring(fillNow)))
                press(kw.letter)
                lastOwnPress = t
                pressCount = pressCount + 1
                waiting.t, waiting.fill = t, fillNow
            end
        end

        -- "complete" but a key is still there 0.5 s later: the bar fooled us
        if doneAt and t - doneAt > 0.5 then
            for i = 1, 8 do
                if ks[i] and ks[i].letter then
                    log(string.format("%.3f   prompt still wants %s, carrying on", rel, seq))
                    break
                end
            end
            doneAt = nil
        end

        -- bar history, to tell "draining" from "frozen"
        if fillNow then
            hist[#hist + 1] = { t, fillNow }
            if #hist > 90 then table.remove(hist, 1) end
        end
        if ack then
            -- v12: from your 12-02 clip, after X the move's blast plays and
            -- the bar FREEZES (~0.11-0.40 s in); keys pressed then are
            -- ignored, and the panel closes ~0.3 s after the freeze ends.
            -- So press the next key as soon as the bar is draining again.
            local old = nil
            for j = #hist, 1, -1 do
                if t - hist[j][1] >= DRAIN_LOOK then old = hist[j][2]; break end
            end
            if fillNow and old and fillNow <= old - DRAIN_MIN then
                log(string.format("%.3f   bar draining (%d -> %d), %.0f ms after the key vanished: next key",
                    rel, old, fillNow, (t - ack.since) * 1000))
                ack = nil
            elseif t - ack.since >= ACK_WAIT then
                log(string.format("%.3f   no bar drop %.0f ms after the key vanished (fill %s), pressing next anyway",
                    rel, (t - ack.since) * 1000, tostring(fillNow)))
                ack = nil
            else
                ack.prev = fillNow or ack.prev
            end
        end
        -- bar trace for this prompt (logged when it closes)
        if fillNow and (not lastFillT or math.abs(fillNow - lastFillT) >= 3) then
            lastFillT = fillNow
            if #fillTrace < 120 then
                fillTrace[#fillTrace + 1] = string.format("%d:%d", math.floor((t - seenAt) * 1000), fillNow)
            end
        end

        -- did the game take the first key? A frozen bar 40-200 ms after it = no
        if firstPressT and not freezeChecked and t - firstPressT >= 0.2 then
            freezeChecked = true
            local old = nil
            for j = 1, #hist do
                if hist[j][1] >= firstPressT + 0.04 then old = hist[j][2]; break end
            end
            if old and fillNow and math.abs(old - fillNow) < 2 then
                local before = FIRST_DELAY
                FIRST_DELAY = math.min(0.6, FIRST_DELAY + 0.05)
                G.ComboAutoFirstDelay = FIRST_DELAY
                log(string.format("%.3f   bar froze after the first key (%d -> %d): the game rejected it. First key delay %.0f -> %.0f ms",
                    rel, old, fillNow, before * 1000, FIRST_DELAY * 1000))
            else
                log(string.format("%.3f   first key taken (bar %s -> %s)", rel, tostring(old), tostring(fillNow)))
            end
        end

        if not waiting and not doneAt and not ack and t >= nextAt then
            local i, k = nil, nil
            for j = 1, 8 do
                if ks[j] and ks[j].letter then i, k = j, ks[j]; break end
            end
            if k then
                if robloxFocused() then
                    log(string.format("%.3f   press Key%d %s (%.0f ms after prompt) | fill=%s", rel, i, k.letter,
                        (t - seenAt) * 1000, tostring(fillNow)))
                    press(k.letter)
                    lastOwnPress = t
                    pressCount = pressCount + 1
                    if pressCount == 1 then firstPressT, freezeChecked = t, false end
                    waiting = { i = i, letter = k.letter, t = t, fill = fillNow }
                elseif not blockedLogged then
                    blockedLogged = true
                    log(string.format("%.3f   Roblox isn't the focused window, can't press %s", rel, k.letter))
                end
            end
        end
    end

    wait_()
end
flush()
print("[ComboAuto] stopped")
