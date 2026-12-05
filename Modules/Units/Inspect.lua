--===========================================================================
-- EzWoW - Tooltip
-- Modules/Units/Inspect.lua : one inspect queue for the talent and item level rows
--===========================================================================
-- Another player's talents and gear are known only after an inspect request (NotifyInspect) and its answer
-- (INSPECT_READY). Before 2026-12-03 three parts of this addon sent their own requests with their own
-- timing: the server dropped requests sent less than a second apart, answers were read for the wrong
-- player, and the tooltip was laid out again three times per answer.
-- * One place sends, for one player at a time: the player the tooltip shows now (a newer one replaces an
--   older one that was not sent yet).
-- * At most one request a little over every second, counting every request (the inspect window's and
--   other addons' too); never in combat: it waits for the end of combat and goes out then if the tooltip
--   still shows that player; never while the player's own inspect window is open (it would take its data).
-- * The client holds one player's inspect data: it is read only when the last request and the last answer
--   are both that player's.
-- * Answers are kept per GUID for 120 s. No answer within 3 s: given up (the rows say so), asked again on
--   a later hover after 10 s.
local _, ns = ...
local type, pairs, ipairs, tonumber, tostring, pcall = type, pairs, ipairs, tonumber, tostring, pcall
local Kit = ns.Kit
local compat = ns.compat
local addon = _G.EzWoW_Tooltip
local U = ns.Units

local Inspect = ns.UnitInspect or {}
ns.UnitInspect = Inspect

Inspect.MIN_GAP = 1.1     -- seconds between two requests (the server drops faster ones)
Inspect.WAIT = 3          -- seconds an answer may take
Inspect.RETRY = 10        -- a player whose answer did not come is asked again after this
Inspect.TTL = 120         -- an answer is kept this long
Inspect.MAX_KEPT = 300

local S = {
    want = nil,           -- { guid, unit, state = "waiting" | "ready" | "gaveup", sentAt, deferred }
    reqGUID = nil,        -- the last request (anyone's)
    readyGUID = nil,      -- the last answer
    lastSend = -100,
    cache = {}, cacheN = 0,
    asked = {},           -- guid -> time we last asked and got no answer
    timer = false,
    sending = false,
}
Inspect.serial = 0
Inspect.sends = 0         -- requests sent from here (developer check, tests)

local function changed(guid)
    Inspect.serial = Inspect.serial + 1
    if ns.Block and guid then ns.Block.RefreshSubject("unit:" .. guid) end
end

-- a player can be asked about at all (in range, connected, no inspect window of ours open); combat only
-- delays the request
function Inspect.CanAsk(unit, inCombatToo)
    if type(unit) ~= "string" or type(_G.NotifyInspect) ~= "function" or type(_G.CanInspect) ~= "function" then
        return false
    end
    if not inCombatToo and Kit.InCombat() then return false end
    local frame = _G.InspectFrame
    if frame and type(frame.IsShown) == "function" then
        local ok, shown = pcall(frame.IsShown, frame)
        if ok and Kit.Bool(shown) then return false end
    end
    local spells = _G.PlayerSpellsFrame
    if spells and type(spells.IsInspecting) == "function" then
        local ok, inspecting = pcall(spells.IsInspecting, spells)
        if ok and Kit.Bool(inspecting) then return false end
    end
    if U.Bool(_G.CanInspect, unit) ~= true then return false end
    if U.Bool(_G.UnitIsConnected, unit) == false then return false end
    return true
end

local function fresh(guid)
    local c = guid and S.cache[guid]
    if c and U.Now() - c.time < Inspect.TTL then return c end
    return nil
end

-- what is known of a player: the kept answer (talent points, item level, gear score), or nil
function Inspect.Data(guid) return fresh(guid) end

-- the client holds this player's inspect data now
function Inspect.Holds(guid)
    return guid ~= nil and S.readyGUID == guid and S.reqGUID == guid
end

-- "ready" | "waiting" | "deferred" (waits for the end of combat) | "gaveup" | "none"
function Inspect.State(guid)
    if fresh(guid) then return "ready" end
    local w = S.want
    if w and w.guid == guid and w.state == "waiting" then
        return w.deferred and "deferred" or "waiting"
    end
    local t = S.asked[guid]
    if t and U.Now() - t < Inspect.RETRY then return "gaveup" end
    return "none"
end

local function giveUp(w)
    if S.want ~= w or w.state ~= "waiting" then return end
    w.state = "gaveup"
    S.asked[w.guid] = U.Now()
    changed(w.guid)
end

local function resolve(w)
    local unit = w.unit
    if unit and U.Str(UnitGUID, unit) == w.guid then return unit end
    unit = U.Str(_G.UnitTokenFromGUID, w.guid)
    if unit and U.Str(UnitGUID, unit) == w.guid then
        w.unit = unit
        return unit
    end
    for _, token in ipairs({ "mouseover", "target", "focus" }) do
        if U.Str(UnitGUID, token) == w.guid then
            w.unit = token
            return token
        end
    end
    return nil
end

local function keep(guid, entry)
    if not S.cache[guid] then S.cacheN = S.cacheN + 1 end
    if S.cacheN > Inspect.MAX_KEPT then
        local now = U.Now()
        local n = 0
        for g, c in pairs(S.cache) do
            if now - c.time >= Inspect.TTL then S.cache[g] = nil else n = n + 1 end
        end
        if n > Inspect.MAX_KEPT then S.cache, n = {}, 0 end
        S.cacheN = n + 1
    end
    S.cache[guid] = entry
end

-- read what the client holds for this player (the talent and item level parts read it: Modules/Units/Talents.lua)
function Inspect.Read(guid, unit)
    local reader = Inspect.reader
    local entry = { time = U.Now() }
    if type(reader) == "function" then
        local ok, talent, ilvl, score, waiting = pcall(reader, unit, guid)
        if ok then entry.talent, entry.ilvl, entry.score, entry.itemsWaiting = talent, ilvl, score, waiting end
    end
    keep(guid, entry)
    local w = S.want
    if w and w.guid == guid then w.state = "ready" end
    S.asked[guid] = nil
    changed(guid)
    -- the gear score waits for item data: read again while the client still holds this player's data
    if entry.itemsWaiting and not entry.retried and C_Timer and C_Timer.After then
        entry.retried = true
        C_Timer.After(1, function()
            if Inspect.Holds(guid) and S.cache[guid] == entry then
                local u = resolve({ guid = guid, unit = unit })
                if u and type(reader) == "function" then
                    local ok, talent, ilvl, score, waiting = pcall(reader, u, guid)
                    if ok then
                        entry.talent = talent or entry.talent
                        entry.ilvl, entry.score, entry.itemsWaiting = ilvl or entry.ilvl, score or entry.score, waiting
                        changed(guid)
                    end
                end
            end
        end)
    end
    return entry
end

-- send the request of the player wanted now, when it may go
function Inspect.Pump()
    local w = S.want
    if not w or w.state ~= "waiting" or w.sentAt then return end
    if Kit.InCombat() then
        if not w.deferred then
            w.deferred = true
            changed(w.guid)
        end
        Kit.AfterCombat("EzWoW-Tooltip:inspect", Inspect.Pump)
        return
    end
    local wasDeferred = w.deferred
    w.deferred = nil
    local unit = resolve(w)
    if not unit or not Inspect.CanAsk(unit) then
        giveUp(w)
        return
    end
    -- the client still holds this player's data (an earlier request of anyone's): read it, no request
    if Inspect.Holds(w.guid) then
        Inspect.Read(w.guid, unit)
        return
    end
    local gap = U.Now() - S.lastSend
    if gap < Inspect.MIN_GAP then
        if not S.timer and C_Timer and C_Timer.After then
            S.timer = true
            C_Timer.After(Inspect.MIN_GAP - gap + 0.05, function()
                S.timer = false
                Inspect.Pump()
            end)
        end
        if wasDeferred then changed(w.guid) end
        return
    end
    w.sentAt = U.Now()
    Inspect.sends = Inspect.sends + 1
    S.sending = true
    pcall(_G.NotifyInspect, unit)
    S.sending = false
    if wasDeferred then changed(w.guid) end
    if C_Timer and C_Timer.After then
        C_Timer.After(Inspect.WAIT + 0.05, function() giveUp(w) end)
    end
end

-- The tooltip shows this player: its data is wanted. -> the state (Inspect.State)
function Inspect.Want(guid, unit)
    if not guid then return "none" end
    local state = Inspect.State(guid)
    if state ~= "none" then return state end
    if not Inspect.CanAsk(unit, true) then return "none" end
    S.want = { guid = guid, unit = unit, state = "waiting" }
    Inspect.Pump()
    return Inspect.State(guid)
end

-- the tooltip moved on: a request that did not go out yet is dropped (one sent stays: its answer is kept)
function Inspect.Drop()
    local w = S.want
    if w and w.state == "waiting" and not w.sentAt then
        S.want = nil
        Kit.CancelAfterCombat("EzWoW-Tooltip:inspect")
    end
end

-- forget a player's kept answer (the own player's talents changed, a test)
function Inspect.Forget(guid)
    if guid then
        if S.cache[guid] then S.cacheN = S.cacheN - 1 end
        S.cache[guid] = nil
        S.asked[guid] = nil
    else
        S.cache, S.cacheN, S.asked = {}, 0, {}
    end
end

-- every inspect request (ours, the inspect window's, another addon's) changes whose data the client holds
if type(_G.NotifyInspect) == "function" then
    hooksecurefunc("NotifyInspect", function(unit)
        S.lastSend = U.Now()
        local guid = U.Str(UnitGUID, unit)
        if guid ~= S.readyGUID then S.readyGUID = nil end
        S.reqGUID = guid
    end)
end
if type(_G.ClearInspectPlayer) == "function" then
    hooksecurefunc("ClearInspectPlayer", function()
        S.readyGUID, S.reqGUID = nil, nil
    end)
end

function Inspect.OnReady(guid)
    guid = Kit.Str(guid)
    if not guid then return end
    -- an answer for an older request: a newer one is on its way
    if S.reqGUID and S.reqGUID ~= guid then return end
    S.reqGUID, S.readyGUID = guid, guid
    local w = S.want
    if w and w.guid == guid and w.state ~= "ready" then
        local unit = resolve(w)
        if unit then Inspect.Read(guid, unit) end
    end
end

Kit.On(Inspect, "INSPECT_READY", function(_, _, guid) Inspect.OnReady(guid) end)

-- developer check: plain state
function Inspect.Stats()
    local w = S.want
    return { sends = Inspect.sends, want = w and w.guid or nil, state = w and w.state or nil,
             deferred = w and w.deferred or false, kept = S.cacheN, reqGUID = S.reqGUID, readyGUID = S.readyGUID }
end
