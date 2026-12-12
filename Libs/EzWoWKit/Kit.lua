--===========================================================================
-- EzWoW shared : Libs/EzWoWKit/Kit.lua
-- Small building blocks for the EzWoW addons. The same file ships in each
-- addon that uses it; the newest copy fills the shared table (_G.EzWoWKit)
-- and the older copies use it.
--===========================================================================
-- 1. Combat: InCombat(), AfterCombat(key, fn) (protected changes wait for the
--    end of combat, in order, one per key), IsForever().
-- 2. Secret values: IsSecret, Num, Str, Bool (nil for a secret or unusable
--    value) and Tri (yes / no / unknown; unknown never turns into no).
-- 3. Kit.Items: item data that arrives late or is forgotten by the client.
--    "loading" until the game answers, "missing" only on the game's word, a
--    value once seen is kept.
-- 4. Defer(key, fn) on the next frame, Job(key, fn, opts) spread over frames.
-- 5. On / OnUnit / Off: events; a missing event never breaks the file.
-- 6. Kit.Dev: the read-only developer API (_G.EzWoW_DevAPI).
-- 7. Kit.CVar: game settings changed by an addon and given back.
-- 8. Migrate(db, steps): numbered saved-data steps, each once.
-- 9. Cut(text, maxBytes): never splits a UTF-8 character.
--
-- Rules for the addons:
-- * Call through the table (Kit.Items.Get(...)); do not keep a function of
--   it in a local: a newer copy loaded later replaces the functions.
-- * No API raises. Errors inside the functions handed to the kit (queued,
--   deferred, jobs, events, callbacks) go to the game's error handler with
--   their stack and never stop the others.
-- * Nothing runs per frame while there is nothing to do.
-- * Everything kept between calls lives in lib._state, shared by every copy,
--   so a newer copy keeps what an older one queued. A newer version keeps
--   the shape of _state (adds fields, never renames them).
local ADDON_NAME, ns = ...
local type, pairs, ipairs, next, pcall, xpcall, select, tonumber, tostring, setmetatable =
    type, pairs, ipairs, next, pcall, xpcall, select, tonumber, tostring, setmetatable
local floor, huge, min, max = math.floor, math.huge, math.min, math.max
local sort, remove = table.sort, table.remove
local unpack = unpack or table.unpack
local co_create, co_resume, co_status, co_running, co_yield =
    coroutine.create, coroutine.resume, coroutine.status, coroutine.running, coroutine.yield

local LIB_VERSION = 2

-- one table for every copy, so a newer copy loaded later updates the
-- functions the older addons already hold
local lib = _G.EzWoWKit
if type(lib) ~= "table" then
    lib = {}
    _G.EzWoWKit = lib
end
if type(ns) == "table" then ns.Kit = lib end
if type(lib.hosts) ~= "table" then lib.hosts = {} end
if type(ADDON_NAME) == "string" then lib.hosts[ADDON_NAME] = LIB_VERSION end
if (tonumber(lib.version) or 0) >= LIB_VERSION then return end
lib.version = LIB_VERSION
lib.owner = type(ADDON_NAME) == "string" and ADDON_NAME or nil

-----------------------------------------------------------------------------
-- Shared state (kept by a newer copy)
-----------------------------------------------------------------------------
local S = lib._state
if type(S) ~= "table" then
    S = {}
    lib._state = S
end

local function field(t, name)
    local v = t[name]
    if type(v) ~= "table" then
        v = {}
        t[name] = v
    end
    return v
end

local WEAK_KEYS = { __mode = "k" }
local function weakField(t, name)
    local v = t[name]
    if type(v) ~= "table" then
        v = setmetatable({}, WEAK_KEYS)
        t[name] = v
    end
    return v
end

-----------------------------------------------------------------------------
-- Errors: every function handed to the kit runs through xpcall; the error
-- goes to the game's handler (with the stack of the error) and the caller
-- goes on.
-----------------------------------------------------------------------------
local function report(err)
    local get = geterrorhandler
    local handler = type(get) == "function" and get() or nil
    if type(handler) == "function" then pcall(handler, err) end
    return err
end

-- the game's xpcall passes extra arguments on; plain Lua 5.1 does not
local XPCALL_ARGS
do
    local ok, v = xpcall(function(a) return a end, report, true)
    XPCALL_ARGS = ok and v == true
end

local function safecall(fn, ...)
    if type(fn) ~= "function" then return false end
    local n = select("#", ...)
    if n == 0 then return xpcall(fn, report) end
    if XPCALL_ARGS then return xpcall(fn, report, ...) end
    local args = { ... }
    return xpcall(function() return fn(unpack(args, 1, n)) end, report)
end

-- Kit.SafeCall(fn, ...): ok, results... (an error goes to the game's handler)
lib.SafeCall = safecall

local function now()
    local f = GetTime
    if type(f) == "function" then
        local ok, t = pcall(f)
        if ok and type(t) == "number" then return t end
    end
    return 0
end

local function clockMs()
    local f = debugprofilestop
    if type(f) == "function" then
        local ok, t = pcall(f)
        if ok and type(t) == "number" then return t end
    end
    return now() * 1000
end

-- a game function: C_Space.Name first, the old global only as a fallback
local function gameFn(space, name, legacy)
    local t = _G[space]
    local f = type(t) == "table" and t[name] or nil
    if type(f) ~= "function" and legacy then f = _G[legacy] end
    if type(f) == "function" then return f end
    return nil
end

-----------------------------------------------------------------------------
-- 2. Secret values
-- A secret value may be handed to the game's own functions (SetText,
-- SetValue, SetAlphaFromBoolean ...) but never compared, joined or indexed.
-- The secret test always comes first, even before a test against nil.
-----------------------------------------------------------------------------
local function isSecret(v)
    local check = issecretvalue
    if type(check) == "function" then
        local ok, r = pcall(check, v)
        if ok and r then return true end
    end
    if type(v) == "table" then
        local tcheck = issecrettable
        if type(tcheck) == "function" then
            local ok, r = pcall(tcheck, v)
            if ok and r then return true end
        end
    end
    return false
end

-- a plain number (numeric text too), nil for a secret, NaN or infinite value
local function num(v)
    if isSecret(v) then return nil end
    local t = type(v)
    if t == "string" then
        v = tonumber(v)
        t = type(v)
    end
    if t ~= "number" or v ~= v or v == huge or v == -huge then return nil end
    return v
end

-- a plain string ("" stays ""), a number as text, nil for anything else
local function str(v)
    if isSecret(v) then return nil end
    local t = type(v)
    if t == "string" then return v end
    if t == "number" and v == v then return tostring(v) end
    return nil
end

-- true / false, a number as "not 0", nil for a secret or anything else
local function bool(v)
    if isSecret(v) then return nil end
    local t = type(v)
    if t == "boolean" then return v end
    if t == "number" and v == v then return v ~= 0 end
    return nil
end

-- usable as a table key (not nil, not secret, not NaN)
local function validKey(k)
    if isSecret(k) or k == nil then return false end
    if type(k) == "number" and k ~= k then return false end
    return true
end

lib.IsSecret = isSecret
lib.Num = num
lib.Str = str
lib.Bool = bool

-- Tri-state facts: true = yes, false = no, nil = unknown. Unknown never
-- turns into no: "not usable" is drawn only for Tri.IsFalse(usable).
local Tri = type(lib.Tri) == "table" and lib.Tri or {}
lib.Tri = Tri

Tri.Of = bool
function Tri.IsTrue(v) return bool(v) == true end
function Tri.IsFalse(v) return bool(v) == false end
function Tri.Known(v) return bool(v) ~= nil end
function Tri.Not(v)
    local b = bool(v)
    if b == nil then return nil end
    return not b
end
-- false when one is false, true when all are true, else unknown
function Tri.And(...)
    local unknown = false
    for i = 1, select("#", ...) do
        local b = bool((select(i, ...)))
        if b == false then return false end
        if b == nil then unknown = true end
    end
    if unknown then return nil end
    return true
end
-- true when one is true, false when all are false, else unknown
function Tri.Or(...)
    local unknown = false
    for i = 1, select("#", ...) do
        local b = bool((select(i, ...)))
        if b == true then return true end
        if b == nil then unknown = true end
    end
    if unknown then return nil end
    return false
end
-- the new answer when it is known, else the last known one
function Tri.Keep(new, last)
    local b = bool(new)
    if b ~= nil then return b end
    return bool(last)
end

local function plainValue(v)
    if isSecret(v) then return nil end
    local t = type(v)
    if t == "boolean" or t == "string" then return v end
    if t == "number" and v == v then return v end
    return nil
end

-- Kit.Facts(maxAge): the last known plain value per key. An unknown answer
-- (nil, secret) keeps the last value; with maxAge (seconds) a value older
-- than that counts as unknown again.
--   f:Set(key, v) -> the value kept   f:Get(key) -> value, age   f:Forget(key)   f:Wipe()
function lib.Facts(maxAge)
    local store = { values = {}, at = {} }
    local limit = num(maxAge)
    if limit and limit <= 0 then limit = nil end
    local function get(_, key)
        if not validKey(key) then return nil end
        local v = store.values[key]
        if v == nil then return nil end
        local age = now() - (store.at[key] or 0)
        if age < 0 then age = 0 end
        if limit and age > limit then
            store.values[key], store.at[key] = nil, nil
            return nil
        end
        return v, age
    end
    store.Get = get
    store.Set = function(_, key, v)
        if not validKey(key) then return nil end
        local p = plainValue(v)
        if p == nil then return (get(nil, key)) end
        store.values[key], store.at[key] = p, now()
        return p
    end
    store.Forget = function(_, key)
        if validKey(key) then store.values[key], store.at[key] = nil, nil end
    end
    store.Wipe = function()
        store.values, store.at = {}, {}
    end
    return store
end

-----------------------------------------------------------------------------
-- 5. Events
-- Kit.On(target, event, fn): target is your own frame (the event is
-- registered on it, so the game counts the time to your addon) or any other
-- value as an owner (served by the kit's frame). fn(target, event, ...).
-- One handler per target and event; a second call replaces it.
-- Kit.OnUnit(target, event, units, fn): units = "player" or { "party1", ... }.
-- Kit.Off(target, event).
-- Back: true when registered, false when the event is unknown to the client.
-- Do not hand the kit a frame of the game, and do not SetScript("OnEvent") on
-- a frame after handing it to the kit.
-----------------------------------------------------------------------------
local EV = field(S, "events")
field(EV, "subs")            -- event -> { { owner, fn }, ... } (kit frame)
field(EV, "registered")      -- event -> true (on the kit frame)
field(EV, "unitFrames")      -- unit -> kit frame of that unit
field(EV, "unitSubs")        -- unit -> event -> { { owner, fn }, ... }
field(EV, "unitMode")        -- unit -> event -> "unit" | "filter"
weakField(EV, "frameHandlers") -- your frame -> event -> { fn, units }
weakField(EV, "hooked")      -- your frame -> true once the kit's dispatcher is on it

local function isFrameNow(t)
    return type(t.RegisterEvent) == "function" and type(t.UnregisterEvent) == "function"
        and type(t.SetScript) == "function"
end
local function isFrame(t)
    if type(t) ~= "table" or isSecret(t) then return false end
    local ok, r = pcall(isFrameNow, t)
    return ok and r == true
end

-- the lists are copied on change, so a handler that subscribes or leaves
-- while an event is handed out does not disturb that event
local function addSub(map, event, owner, fn)
    local old, list, replaced = map[event], {}, false
    if old then
        for i = 1, #old do
            local s = old[i]
            if s.owner == owner then
                s.fn = nil
                if not replaced then
                    list[#list + 1] = { owner = owner, fn = fn }
                    replaced = true
                end
            elseif s.fn then
                list[#list + 1] = s
            end
        end
    end
    if not replaced then list[#list + 1] = { owner = owner, fn = fn } end
    map[event] = list
end

-- true when the owner had one
local function dropSub(map, event, owner)
    local old = map[event]
    if not old then return false end
    local list, found = {}, false
    for i = 1, #old do
        local s = old[i]
        if s.owner == owner then
            s.fn = nil
            found = true
        elseif s.fn then
            list[#list + 1] = s
        end
    end
    map[event] = list[1] and list or nil
    return found
end

local function handOut(list, event, ...)
    for i = 1, #list do
        local s = list[i]
        if s.fn then safecall(s.fn, s.owner, event, ...) end
    end
end

lib._SharedEvent = function(event, ...)
    local list = EV.subs[event]
    if list then handOut(list, event, ...) end
end

lib._UnitEvent = function(unit, event, ...)
    local byEvent = EV.unitSubs[unit]
    local list = byEvent and byEvent[event]
    if not list then return end
    local mode = EV.unitMode[unit]
    if mode and mode[event] == "filter" then
        local u = ...
        if isSecret(u) or u ~= unit then return end
    end
    handOut(list, event, ...)
end

lib._FrameEvent = function(frame, event, ...)
    local handlers = EV.frameHandlers[frame]
    local h = handlers and handlers[event]
    if not h then return end
    if h.units then
        local u = ...
        if isSecret(u) or u == nil or not h.units[u] then return end
    end
    safecall(h.fn, frame, event, ...)
end

local function sharedEvent(_, event, ...)
    local f = lib._SharedEvent
    if f then f(event, ...) end
end
local function frameDispatch(frame, event, ...)
    local f = lib._FrameEvent
    if f then f(frame, event, ...) end
end

local function newFrame()
    if type(CreateFrame) ~= "function" then return nil end
    local ok, f = pcall(CreateFrame, "Frame")
    if ok and type(f) == "table" then return f end
    return nil
end

local function sharedFrame()
    local f = EV.frame
    if not f then
        f = newFrame()
        if not f then return nil end
        EV.frame = f
        pcall(f.SetScript, f, "OnEvent", sharedEvent)
    end
    return f
end

local function unitFrame(unit)
    local f = EV.unitFrames[unit]
    if not f then
        f = newFrame()
        if not f then return nil end
        EV.unitFrames[unit] = f
        pcall(f.SetScript, f, "OnEvent", function(_, event, ...)
            local fn = lib._UnitEvent
            if fn then fn(unit, event, ...) end
        end)
    end
    return f
end

local function validEvent(event)
    return not isSecret(event) and type(event) == "string" and event ~= ""
end

-- "player" or { "party1", "party2" } -> plain list of unit tokens
local function unitList(units)
    if isSecret(units) then return nil end
    local list = {}
    if type(units) == "string" then
        if units ~= "" then list[1] = units end
    elseif type(units) == "table" then
        local ok = pcall(function()
            for i = 1, 40 do
                local u = units[i]
                if isSecret(u) or type(u) ~= "string" then break end
                if u ~= "" then list[#list + 1] = u end
            end
        end)
        if not ok then return nil end
    end
    if not list[1] then return nil end
    return list
end

local function frameOn(frame, event, fn, units)
    local ok, filter = false, nil
    if units then
        if #units <= 2 and type(frame.RegisterUnitEvent) == "function" then
            ok = pcall(frame.RegisterUnitEvent, frame, event, units[1], units[2])
        end
        if not ok then
            -- (no unit registration on this client, or more than two units)
            ok = pcall(frame.RegisterEvent, frame, event)
            if ok then
                filter = {}
                for _, u in ipairs(units) do filter[u] = true end
            end
        end
    else
        ok = pcall(frame.RegisterEvent, frame, event)
    end
    if not ok then return false end
    local handlers = EV.frameHandlers[frame]
    if not handlers then
        handlers = {}
        EV.frameHandlers[frame] = handlers
    end
    handlers[event] = { fn = fn, units = filter }
    if not EV.hooked[frame] then
        local okGet, cur = false, nil
        if type(frame.GetScript) == "function" then okGet, cur = pcall(frame.GetScript, frame, "OnEvent") end
        if okGet and cur ~= nil and type(frame.HookScript) == "function" then
            pcall(frame.HookScript, frame, "OnEvent", frameDispatch)
        else
            pcall(frame.SetScript, frame, "OnEvent", frameDispatch)
        end
        EV.hooked[frame] = true
    end
    return true
end

function lib.On(target, event, fn)
    if not validKey(target) or not validEvent(event) or type(fn) ~= "function" then return false end
    if isFrame(target) then return frameOn(target, event, fn, nil) end
    local f = sharedFrame()
    if not f then return false end
    if not EV.registered[event] then
        if not pcall(f.RegisterEvent, f, event) then return false end
        EV.registered[event] = true
    end
    addSub(EV.subs, event, target, fn)
    return true
end

local function dropUnitSub(unit, event, owner)
    local byEvent = EV.unitSubs[unit]
    if not (byEvent and dropSub(byEvent, event, owner)) then return false end
    if not byEvent[event] then
        local f = EV.unitFrames[unit]
        if f then pcall(f.UnregisterEvent, f, event) end
        local mode = EV.unitMode[unit]
        if mode then mode[event] = nil end
    end
    return true
end

function lib.OnUnit(target, event, units, fn)
    if not validKey(target) or not validEvent(event) or type(fn) ~= "function" then return false end
    local list = unitList(units)
    if not list then return false end
    if isFrame(target) then return frameOn(target, event, fn, list) end
    local wanted = {}
    for _, u in ipairs(list) do wanted[u] = true end
    -- the owner's units for this event are the ones of this call
    for unit in pairs(EV.unitSubs) do
        if not wanted[unit] then dropUnitSub(unit, event, target) end
    end
    local any = false
    for _, unit in ipairs(list) do
        local f = unitFrame(unit)
        if f then
            local mode = field(EV.unitMode, unit)
            if not mode[event] then
                local ok = type(f.RegisterUnitEvent) == "function" and pcall(f.RegisterUnitEvent, f, event, unit)
                if ok then
                    mode[event] = "unit"
                elseif pcall(f.RegisterEvent, f, event) then
                    mode[event] = "filter"
                end
            end
            if mode[event] then
                addSub(field(EV.unitSubs, unit), event, target, fn)
                any = true
            end
        end
    end
    return any
end

function lib.Off(target, event)
    if not validKey(target) or not validEvent(event) then return false end
    if isFrame(target) then
        local handlers = EV.frameHandlers[target]
        if not (handlers and handlers[event]) then return false end
        handlers[event] = nil
        pcall(target.UnregisterEvent, target, event)
        return true
    end
    local removed = dropSub(EV.subs, event, target)
    if removed and not EV.subs[event] and EV.registered[event] then
        EV.registered[event] = nil
        local f = EV.frame
        if f then pcall(f.UnregisterEvent, f, event) end
    end
    for unit in pairs(EV.unitSubs) do
        if dropUnitSub(unit, event, target) then removed = true end
    end
    return removed
end

-- the owners the kit itself uses (shared, so a newer copy replaces them)
local OWNERS = field(S, "owners")
local OWNER_COMBAT = field(OWNERS, "combat")
local OWNER_ITEMS = field(OWNERS, "items")

-----------------------------------------------------------------------------
-- 1. Combat
-- Kit.AfterCombat(key, fn): out of combat fn runs at once; in combat it waits
-- for PLAYER_REGEN_ENABLED. One entry per key: a later fn for a waiting key
-- replaces it and keeps the first place. Entries run in the order they came,
-- each through xpcall. fn reads the state it needs when it runs.
-- Back: true = ran now, false = waits, nil = no function.
-----------------------------------------------------------------------------
local CQ = field(S, "combat")
field(CQ, "list")
field(CQ, "keys")

function lib.InCombat()
    local f = InCombatLockdown
    if type(f) ~= "function" then return false end
    local ok, r = pcall(f)
    if not ok then return false end
    if isSecret(r) then return true end
    return r and true or false
end

local function regenEvent()
    local f = lib._CombatEnded
    if f then f() end
end

local function watchCombatEnd()
    if CQ.list[1] then
        lib.On(OWNER_COMBAT, "PLAYER_REGEN_ENABLED", regenEvent)
    else
        lib.Off(OWNER_COMBAT, "PLAYER_REGEN_ENABLED")
    end
end

local function drain()
    if CQ.draining then return end
    CQ.draining = true
    while CQ.list[1] do
        if lib.InCombat() then break end
        local e = remove(CQ.list, 1)
        if e.key ~= nil and CQ.keys[e.key] == e then CQ.keys[e.key] = nil end
        safecall(e.fn)
    end
    CQ.draining = false
    watchCombatEnd()
end
lib._CombatEnded = drain

function lib.AfterCombat(key, fn)
    if type(fn) ~= "function" then return nil end
    if key ~= nil and not validKey(key) then return nil end
    local e = key ~= nil and CQ.keys[key] or nil
    if e then e.fn = fn end
    if CQ.draining or lib.InCombat() then
        if not e then
            e = { key = key, fn = fn }
            CQ.list[#CQ.list + 1] = e
            if key ~= nil then CQ.keys[key] = e end
            if not CQ.draining then watchCombatEnd() end
        end
        return false
    end
    -- out of combat: what waits runs first, in its order, then this
    if CQ.list[1] then drain() end
    if not e then safecall(fn) end
    return true
end

-- true when an entry was waiting
function lib.CancelAfterCombat(key)
    if not validKey(key) then return false end
    local e = CQ.keys[key]
    if not e then return false end
    CQ.keys[key] = nil
    for i = 1, #CQ.list do
        if CQ.list[i] == e then
            remove(CQ.list, i)
            break
        end
    end
    if not CQ.draining then watchCombatEnd() end
    return true
end

-- the WoW Forever client (interface 16000-16999; the project ID changed between builds)
function lib.IsForever()
    if S.forever ~= nil then return S.forever end
    local f = GetBuildInfo
    if type(f) ~= "function" then return false end
    local ok, _, _, _, iface = pcall(f)
    iface = ok and num(iface) or nil
    if not iface then return false end
    S.forever = iface >= 16000 and iface <= 16999
    return S.forever
end

-----------------------------------------------------------------------------
-- 4. Work on the next frame and work spread over frames
-- One hidden frame runs it; it is shown only while something waits.
-- Kit.Defer(key, fn): fn runs once on the next frame; a later fn for a
-- waiting key replaces it.
-- Kit.Job(key, fn, opts): fn runs as a coroutine, a few milliseconds per
-- frame. Inside it Kit.Pause() hands the frame back once the time is used
-- (never call Pause inside pcall). One job per key at a time.
--   opts.budget (ms, default 3), opts.combatBudget (ms, default 1),
--   opts.done(ok, resultOrError) when it ends.
-- Back: true = queued, nil = no function or a job of that key runs already.
-----------------------------------------------------------------------------
local SC = field(S, "sched")
field(SC, "dlist")
field(SC, "dkeys")
field(SC, "jobs")
field(SC, "jobKeys")

local BUDGET, COMBAT_BUDGET, MAX_BUDGET = 3, 1, 50

local function driverTick()
    local f = lib._Tick
    if f then f() end
end

local function driver()
    local f = SC.driver
    if not f then
        f = newFrame()
        if not f then return nil end
        SC.driver = f
        pcall(f.Hide, f)
        pcall(f.SetScript, f, "OnUpdate", driverTick)
    end
    return f
end

local function wake()
    local f = driver()
    if f then
        pcall(f.Show, f)
        return
    end
    -- (no frame to run on: the game's timer, else at once)
    local after = C_Timer and C_Timer.After
    if type(after) ~= "function" or not pcall(after, 0, driverTick) then driverTick() end
end

function lib.Defer(key, fn)
    if type(fn) ~= "function" then return false end
    if key ~= nil and not validKey(key) then return false end
    if key ~= nil then
        local e = SC.dkeys[key]
        if e then
            e.fn = fn
            return true
        end
    end
    local e = { key = key, fn = fn }
    SC.dlist[#SC.dlist + 1] = e
    if key ~= nil then SC.dkeys[key] = e end
    wake()
    return true
end

local function budget(v)
    v = num(v)
    if not v or v <= 0 then return nil end
    return min(v, MAX_BUDGET)
end

local function budgetOf(job, combat)
    if combat then return job.combatBudget or COMBAT_BUDGET end
    return job.budget or BUDGET
end

-- a field of a table handed in (its metatable may raise)
local function readOpt(t, name)
    local ok, v = pcall(function() return t[name] end)
    if ok then return v end
    return nil
end
local function writeOpt(t, name, v)
    return (pcall(function() t[name] = v end))
end

function lib.Job(key, fn, opts)
    if type(fn) ~= "function" then return nil end
    if key ~= nil and not validKey(key) then return nil end
    if key ~= nil and SC.jobKeys[key] then return nil end
    if isSecret(opts) or type(opts) ~= "table" then opts = nil end
    local done = opts and readOpt(opts, "done")
    local job = {
        key = key,
        co = co_create(fn),
        budget = opts and budget(readOpt(opts, "budget")) or nil,
        combatBudget = opts and budget(readOpt(opts, "combatBudget")) or nil,
        done = type(done) == "function" and done or nil,
    }
    -- Interactive work should not wait behind a full catalog rebuild.
    job.interactive = opts and readOpt(opts, "interactive") == true
    if job.interactive and not SC.running then
        local i = 1
        while SC.jobs[i] and SC.jobs[i].interactive do i = i + 1 end
        table.insert(SC.jobs, i, job)
    else
        SC.jobs[#SC.jobs + 1] = job
    end
    if key ~= nil then SC.jobKeys[key] = job end
    wake()
    return true
end

function lib.JobBusy(key)
    return validKey(key) and SC.jobKeys[key] ~= nil or false
end

-- the job stops (its done is not called); true when one was there
function lib.CancelJob(key)
    if not validKey(key) then return false end
    local job = SC.jobKeys[key]
    if not job then return false end
    SC.jobKeys[key] = nil
    job.cancelled = true
    if SC.running ~= job.co then
        for i = 1, #SC.jobs do
            if SC.jobs[i] == job then
                remove(SC.jobs, i)
                break
            end
        end
    end
    return true
end

-- inside a job: yields once this frame's time is used; true when it yielded
function lib.Pause()
    local cur = SC.running
    if not cur or co_running() ~= cur then return false end
    if clockMs() < (SC.deadline or 0) then return false end
    co_yield()
    return true
end

local function dropJob(job)
    for i = 1, #SC.jobs do
        if SC.jobs[i] == job then
            remove(SC.jobs, i)
            break
        end
    end
    if job.key ~= nil and SC.jobKeys[job.key] == job then SC.jobKeys[job.key] = nil end
end

local function runJobs()
    local jobs = SC.jobs
    if not jobs[1] then return end
    local combat = lib.InCombat()
    local cap = 0
    for i = 1, #jobs do cap = max(cap, budgetOf(jobs[i], combat)) end
    local share = _G.EzWoW_Share
    if share and share.WorkBudget then cap = min(cap, share.WorkBudget("kit", combat)) end
    local stop = clockMs() + cap
    local i = 1
    while SC.jobs[i] do
        local job = SC.jobs[i]
        if job.cancelled then
            dropJob(job)
        else
            local t = clockMs()
            if t >= stop then break end
            SC.running, SC.deadline = job.co, min(t + budgetOf(job, combat), stop)
            local ok, result = co_resume(job.co)
            SC.running = nil
            if job.cancelled then
                dropJob(job)
            elseif not ok or co_status(job.co) == "dead" then
                dropJob(job)
                if not ok then report(result) end
                if job.done then safecall(job.done, ok, result) end
            else
                i = i + 1
            end
        end
    end
end

lib._Tick = function()
    local list = SC.dlist
    if list[1] then
        SC.dlist, SC.dkeys = {}, {}
        for i = 1, #list do safecall(list[i].fn) end
    end
    runJobs()
    if not SC.dlist[1] and not SC.jobs[1] then
        local f = SC.driver
        if f then pcall(f.Hide, f) end
    end
end

-----------------------------------------------------------------------------
-- 3. Item data
-- Kit.Items.Get(itemID) -> info, state
--   state "ok": the name is known; "loading": the game was asked and has not
--   answered (a slow answer stays "loading"); "missing": only when the game
--   says so (DoesItemExistByID false, or a load answer with success false).
--   info (read only, the same table every time, filled in as data comes):
--   id, name, link, quality, icon, classID, subClassID, equipLoc, stackCount,
--   sellPrice, bindType, itemLevel. A value once seen is kept: the client
--   forgets item data now and then, the info does not.
-- Kit.Items.Request(itemID): asks the game, at most once per 5 s per item.
-- Kit.Items.OnReady(itemID, owner, fn): fn(owner, itemID, info, state) once,
--   on the frame after the item leaves "loading" (next frame when it already
--   has). Kept weakly by owner: use the owner argument, do not capture the
--   owner in fn, or it is never let go.
-- The load events are listened to only while an answer is awaited.
-----------------------------------------------------------------------------
local Items = type(lib.Items) == "table" and lib.Items or {}
lib.Items = Items

local IT = field(S, "items")
field(IT, "seen")     -- id -> info
field(IT, "full")     -- id -> true once the game's whole answer was read
field(IT, "inst")     -- id -> true once the always-known part was read
field(IT, "missing")  -- id -> true on the game's word
field(IT, "asked")    -- id -> time of the last request
field(IT, "pending")  -- id -> time of the first request not answered yet
field(IT, "waiters")  -- id -> owner -> fn (weak by owner)
field(IT, "ready")    -- id -> true: its callbacks run on the next frame

local RETRY, GIVE_UP = 5, 60
local FLUSH_KEY = "EzWoWKit.items"

local function itemID(v)
    if isSecret(v) then return nil end
    if type(v) == "string" then
        v = tonumber(v) or tonumber(v:match("item:(%d+)") or "")
    end
    if type(v) ~= "number" or v ~= v or v < 1 or v > 2147483647 or v ~= floor(v) then return nil end
    return v
end

local function plainText(v)            -- a string, "" included
    if isSecret(v) or type(v) ~= "string" then return nil end
    return v
end
local function iconOf(v)
    if isSecret(v) then return nil end
    if type(v) == "number" and v == v then return v end
    if type(v) == "string" and v ~= "" then return v end
    return nil
end
local function put(info, key, v)
    if v ~= nil then info[key] = v end
end

local function readItem(id)
    local info = IT.seen[id]
    if not info then
        info = { id = id }
        IT.seen[id] = info
    end
    if IT.full[id] then return info end
    if not IT.inst[id] then
        local f = gameFn("C_Item", "GetItemInfoInstant", "GetItemInfoInstant")
        if f then
            local ok, rid, _, _, equipLoc, icon, classID, subClassID = pcall(f, id)
            if ok and rid ~= nil then
                put(info, "equipLoc", plainText(equipLoc))
                put(info, "icon", iconOf(icon))
                put(info, "classID", num(classID))
                put(info, "subClassID", num(subClassID))
                IT.inst[id] = true
            end
        end
    end
    local f = gameFn("C_Item", "GetItemInfo", "GetItemInfo")
    if f then
        local ok, name, link, quality, itemLevel, _, _, _, stackCount, equipLoc, icon, sellPrice, classID, subClassID, bindType =
            pcall(f, id)
        name = ok and str(name) or nil
        if name and name ~= "" then
            info.name = name
            put(info, "link", str(link))
            put(info, "quality", num(quality))
            put(info, "itemLevel", num(itemLevel))
            put(info, "stackCount", num(stackCount))
            put(info, "equipLoc", plainText(equipLoc))
            put(info, "icon", iconOf(icon))
            put(info, "sellPrice", num(sellPrice))
            put(info, "classID", num(classID))
            put(info, "subClassID", num(subClassID))
            put(info, "bindType", num(bindType))
            IT.full[id] = true
            return info
        end
    end
    -- the parts the client may know one by one
    if not info.name then
        local g = gameFn("C_Item", "GetItemNameByID")
        local ok, name = false, nil
        if g then ok, name = pcall(g, id) end
        name = ok and str(name) or nil
        if name and name ~= "" then info.name = name end
    end
    if info.quality == nil then
        local g = gameFn("C_Item", "GetItemQualityByID")
        local ok, q = false, nil
        if g then ok, q = pcall(g, id) end
        put(info, "quality", ok and num(q) or nil)
    end
    if info.icon == nil then
        local g = gameFn("C_Item", "GetItemIconByID", "GetItemIcon")
        local ok, icon = false, nil
        if g then ok, icon = pcall(g, id) end
        put(info, "icon", ok and iconOf(icon) or nil)
    end
    if info.stackCount == nil then
        local g = gameFn("C_Item", "GetItemMaxStackSizeByID")
        local ok, n = false, nil
        if g then ok, n = pcall(g, id) end
        put(info, "stackCount", ok and num(n) or nil)
    end
    return info
end

local function flushReady()
    local f = lib._ItemsFlush
    if f then f() end
end

local function itemEvent(_, event, rawID, success)
    local f = lib._ItemEvent
    if f then f(event, rawID, success) end
end

local function itemsRetry()
    IT.timer = nil
    local f = lib._ItemsRetry
    if f then f() end
end

local function listen()
    local want = next(IT.pending) ~= nil
    if want and not IT.listening then
        IT.listening = true
        lib.On(OWNER_ITEMS, "ITEM_DATA_LOAD_RESULT", itemEvent)
        lib.On(OWNER_ITEMS, "GET_ITEM_INFO_RECEIVED", itemEvent)
    elseif not want and IT.listening then
        IT.listening = nil
        lib.Off(OWNER_ITEMS, "ITEM_DATA_LOAD_RESULT")
        lib.Off(OWNER_ITEMS, "GET_ITEM_INFO_RECEIVED")
    end
    -- one timer while answers are awaited: asks again for the items someone
    -- waits for, and lets go of the ones unanswered for a minute
    if want and not IT.timer then
        local after = C_Timer and C_Timer.After
        if type(after) == "function" then
            IT.timer = true
            if not pcall(after, RETRY, itemsRetry) then IT.timer = nil end
        end
    end
end

local function settle(id)
    IT.pending[id] = nil
    local w = IT.waiters[id]
    if w and next(w) ~= nil then
        IT.ready[id] = true
        lib.Defer(FLUSH_KEY, flushReady)
    elseif w then
        IT.waiters[id] = nil   -- (every owner was let go)
    end
    listen()
end

function Items.Get(itemID_)
    local id = itemID(itemID_)
    if not id then return nil, "missing" end
    local info = readItem(id)
    if info.name then
        IT.missing[id] = nil
        -- (answered without an event, or after it was let go: the waiting callbacks run)
        if IT.pending[id] or IT.waiters[id] then settle(id) end
        return info, "ok"
    end
    if IT.missing[id] then return info, "missing" end
    local exists = gameFn("C_Item", "DoesItemExistByID")
    if exists then
        local ok, r = pcall(exists, id)
        if ok and not isSecret(r) and r == false then
            IT.missing[id] = true
            if IT.pending[id] or IT.waiters[id] then settle(id) end
            return info, "missing"
        end
    end
    Items.Request(id)
    return info, "loading"
end

-- true when the game was asked now
function Items.Request(itemID_)
    local id = itemID(itemID_)
    if not id or IT.full[id] then return false end
    local f = gameFn("C_Item", "RequestLoadItemDataByID")
    if not f then return false end
    local t = now()
    -- awaited from now on (also when it was asked a moment ago)
    if not IT.pending[id] then IT.pending[id] = t end
    listen()
    local last = IT.asked[id]
    if last and t >= last and t - last < RETRY then return false end
    IT.asked[id] = t
    return pcall(f, id) and true or false
end

function Items.OnReady(itemID_, owner, fn)
    local id = itemID(itemID_)
    if not id or not validKey(owner) or type(fn) ~= "function" then return nil end
    local _, state = Items.Get(id)
    local w = IT.waiters[id]
    if not w then
        w = setmetatable({}, WEAK_KEYS)
        IT.waiters[id] = w
    end
    w[owner] = fn
    if state ~= "loading" then
        IT.ready[id] = true
        lib.Defer(FLUSH_KEY, flushReady)
    end
    return state
end

-- drops what is kept of an item (for code that walks very many items)
function Items.Forget(itemID_)
    local id = itemID(itemID_)
    if not id then return false end
    IT.seen[id], IT.full[id], IT.inst[id], IT.missing[id], IT.asked[id] = nil, nil, nil, nil, nil
    if IT.pending[id] then
        IT.pending[id] = nil
        listen()
    end
    return true
end

function Items.PendingCount()
    local n = 0
    for _ in pairs(IT.pending) do n = n + 1 end
    return n
end

lib._ItemEvent = function(_, rawID, success)
    local id = num(rawID)
    if not id or not (IT.pending[id] or IT.waiters[id]) then return end
    if not isSecret(success) and success == false then
        local info = IT.seen[id]
        if not (info and info.name) then IT.missing[id] = true end
        settle(id)
        return
    end
    local info = readItem(id)
    if info.name then
        IT.missing[id] = nil
        settle(id)
    end
    -- (no name yet: still awaited; the timer looks again)
end

lib._ItemsRetry = function()
    local t = now()
    for id, first in pairs(IT.pending) do
        local info = readItem(id)
        if info.name then
            IT.missing[id] = nil
            settle(id)
        elseif t < first or t - first > GIVE_UP then
            IT.pending[id] = nil
        else
            local w = IT.waiters[id]
            if w and next(w) ~= nil then Items.Request(id) end
        end
    end
    listen()
end

lib._ItemsFlush = function()
    local ready = IT.ready
    if next(ready) == nil then return end
    IT.ready = {}
    for id in pairs(ready) do
        local w = IT.waiters[id]
        if w then
            local info, state = Items.Get(id)
            if state ~= "loading" then
                IT.waiters[id] = nil
                local calls = {}
                for owner, fn in pairs(w) do
                    calls[#calls + 1] = owner
                    calls[#calls + 1] = fn
                end
                for i = 1, #calls, 2 do safecall(calls[i + 1], calls[i], id, info, state) end
            end
        end
    end
end

-----------------------------------------------------------------------------
-- 6. Developer API (read by the developer check addon)
-- Kit.Dev.Register(addonName, provider): provider = { api = n, Name = fn ... }
--   is published as _G.EzWoW_DevAPI.addons[addonName]. Every call goes
--   through the kit: the answer is a plain copy (secret values become the
--   text "secret", frames and functions are left out) and an error goes to
--   the game's handler instead of the caller.
-- Kit.Dev.Note(addonName, kind, key, msg, extra): a record for the check
--   addon when it is loaded (false when nobody listens).
-- Kit.Dev.Plain(v): the plain copy used for the answers.
-----------------------------------------------------------------------------
local Dev = type(lib.Dev) == "table" and lib.Dev or {}
lib.Dev = Dev

local MAX_DEPTH, MAX_ITEMS = 8, 20000

local function looksLikeFrame(t)
    if type(rawget(t, 0)) == "userdata" then return true end
    local ok, r = pcall(function() return type(t.GetObjectType) == "function" end)
    return not ok or r
end

local function plainCopy(v, depth, seen, count)
    if isSecret(v) then return "secret" end
    local t = type(v)
    if t == "string" or t == "boolean" then return v end
    if t == "number" then
        if v ~= v then return nil end
        return v
    end
    if t ~= "table" or depth > MAX_DEPTH or looksLikeFrame(v) then return nil end
    if seen[v] then return seen[v] end
    local out = {}
    seen[v] = out
    for k, x in next, v do
        count.n = count.n + 1
        if count.n > MAX_ITEMS then break end
        local kt = type(k)
        if not isSecret(k) and (kt == "string" or kt == "boolean" or (kt == "number" and k == k)) then
            local c = plainCopy(x, depth + 1, seen, count)
            if c ~= nil then out[k] = c end
        end
    end
    return out
end

local function plain(v)
    local ok, c = pcall(plainCopy, v, 1, {}, { n = 0 })
    if ok then return c end
    return nil
end
Dev.Plain = plain

local function devCall(f, ...)
    local r = { n = 0 }
    local function pack(...)
        r.n = select("#", ...)
        for i = 1, r.n do r[i] = (select(i, ...)) end
    end
    pack(safecall(f, ...))
    if not r[1] then return nil end
    local out = {}
    for i = 2, r.n do out[i - 1] = plain(r[i]) end
    return unpack(out, 1, r.n - 1)
end

local function registry()
    local reg = _G.EzWoW_DevAPI
    if type(reg) ~= "table" or isSecret(reg) then
        reg = {}
        _G.EzWoW_DevAPI = reg
    end
    if type(reg.addons) ~= "table" then reg.addons = {} end
    return reg
end

function Dev.Register(addonName, provider)
    if isSecret(addonName) or type(addonName) ~= "string" or addonName == "" then return nil end
    if isSecret(provider) or type(provider) ~= "table" then return nil end
    local entry = setmetatable({ api = num(readOpt(provider, "api")) or 1 }, {
        __index = function(_, name)
            local f = readOpt(provider, name)
            if type(f) ~= "function" then return nil end
            return function(...) return devCall(f, ...) end
        end,
    })
    local ok = pcall(function() registry().addons[addonName] = entry end)
    if not ok then return nil end
    return entry
end

function Dev.Note(addonName, kind, key, msg, extra)
    local reg = _G.EzWoW_DevAPI
    if type(reg) ~= "table" or isSecret(reg) then return false end
    local f = readOpt(reg, "Note")
    if type(f) ~= "function" then return false end
    local x = plain(extra)
    return safecall(f, str(addonName), plain(kind), plain(key), plain(msg),
        type(x) == "table" and x or nil) and true or false
end

-----------------------------------------------------------------------------
-- 7. Game settings (CVars)
-- Kit.CVar.Set(store, name, value): store is a table of the addon's saved
--   data kept for this (e.g. db.cvars). It records the value before the
--   change and ours; a later Set keeps the first original unless the player
--   changed the setting in between.
-- Kit.CVar.Restore(store, name): gives the original back, only while the
--   setting still has our value (a value the player chose stays).
-- Kit.CVar.RestoreAll(store): every record of the store.
-- In combat both wait for its end (one entry per store and name, the last
-- call wins). Back: true when done now, else false and why ("combat",
-- "unknown", "changed", "failed", "none", "store", "name", "value").
-----------------------------------------------------------------------------
local CVar = type(lib.CVar) == "table" and lib.CVar or {}
lib.CVar = CVar
weakField(S, "cvarKeys")   -- store -> name -> queue key

local function validName(name)
    return not isSecret(name) and type(name) == "string" and name ~= ""
end

local function cvarGet(name)
    local f = gameFn("C_CVar", "GetCVar", "GetCVar")
    if not f then return nil end
    local ok, v = pcall(f, name)
    if not ok then return nil end
    return str(v)
end

local function cvarSet(name, value)
    local f = gameFn("C_CVar", "SetCVar", "SetCVar")
    if not f then return false end
    local ok, r = pcall(f, name, value)
    if not ok or r == false then return false end
    return true
end

local function cvarKey(store, name)
    local per = S.cvarKeys[store]
    if not per then
        per = {}
        S.cvarKeys[store] = per
    end
    local k = per[name]
    if not k then
        k = {}
        per[name] = k
    end
    return k
end

local function validStore(store)
    return not isSecret(store) and type(store) == "table"
end

function CVar.Get(name)
    if not validName(name) then return nil end
    return cvarGet(name)
end

function CVar.Set(store, name, value)
    if not validStore(store) then return false, "store" end
    if not validName(name) then return false, "name" end
    local want = str(value)
    if type(value) == "boolean" then want = value and "1" or "0" end
    if not want then return false, "value" end
    if lib.InCombat() then
        lib.AfterCombat(cvarKey(store, name), function() CVar.Set(store, name, value) end)
        return false, "combat"
    end
    local cur = cvarGet(name)
    if cur == nil then return false, "unknown" end
    local old = readOpt(store, name)
    local orig = type(old) == "table" and str(readOpt(old, "orig")) or nil
    local ours = type(old) == "table" and str(readOpt(old, "ours")) or nil
    -- no record yet, or the player changed it after us: the value now is the one to give back
    if ours == nil or ours ~= cur or orig == nil then orig = cur end
    if cur ~= want and not cvarSet(name, want) then return false, "failed" end
    -- (the client may write the value its own way: "0.50" -> "0.5")
    writeOpt(store, name, { orig = orig, ours = cvarGet(name) or want })
    return true
end

function CVar.Restore(store, name)
    if not validStore(store) then return false, "store" end
    if not validName(name) then return false, "name" end
    local rec = readOpt(store, name)
    if type(rec) ~= "table" then return false, "none" end
    if lib.InCombat() then
        lib.AfterCombat(cvarKey(store, name), function() CVar.Restore(store, name) end)
        return false, "combat"
    end
    local cur = cvarGet(name)
    local orig, ours = str(readOpt(rec, "orig")), str(readOpt(rec, "ours"))
    if cur == nil then
        writeOpt(store, name, nil)
        return false, "unknown"
    end
    if ours == nil or cur ~= ours then
        writeOpt(store, name, nil)
        return false, "changed"
    end
    if orig ~= nil and orig ~= cur and not cvarSet(name, orig) then return false, "failed" end
    writeOpt(store, name, nil)
    return true
end

-- the number of settings given back
function CVar.RestoreAll(store)
    if not validStore(store) then return 0 end
    local names = {}
    for name, rec in next, store do
        if validName(name) and type(rec) == "table" and type(readOpt(rec, "ours")) == "string" then
            names[#names + 1] = name
        end
    end
    local n = 0
    for _, name in ipairs(names) do
        if CVar.Restore(store, name) then n = n + 1 end
    end
    return n
end

-----------------------------------------------------------------------------
-- 8. Saved data steps
-- Kit.Migrate(db, steps [, markKey]): steps = { [1] = fn(db), [2] = ... }.
-- Each step runs once, in number order; it is marked in db[markKey]
-- (default "kitSteps") only when it ran without an error and did not return
-- false. The first failed step stops the run (later steps may need it); it
-- is tried again next time. Back: true when all are done, else false and the
-- number of the failed step.
-----------------------------------------------------------------------------
function lib.Migrate(db, steps, markKey)
    if not validStore(db) or not validStore(steps) then return false, nil end
    if not validName(markKey) then markKey = "kitSteps" end
    local done = readOpt(db, markKey)
    if isSecret(done) or type(done) ~= "table" then
        done = {}
        if not writeOpt(db, markKey, done) then return false, nil end
    end
    local order = {}
    for n, fn in next, steps do
        if type(n) == "number" and n == n and type(fn) == "function" then order[#order + 1] = { n, fn } end
    end
    sort(order, function(a, b) return a[1] < b[1] end)
    for _, step in ipairs(order) do
        local n = step[1]
        if not readOpt(done, n) then
            local ok, r = safecall(step[2], db)
            if not ok or r == false then return false, n end
            writeOpt(done, n, true)
        end
    end
    return true, nil
end

-----------------------------------------------------------------------------
-- 9. Text
-- Kit.Cut(text, maxBytes [, suffix]): at most maxBytes bytes, cut before a
-- whole character (UTF-8); with suffix ("...") the suffix is added when the
-- text was cut, inside maxBytes. Colour codes are not looked at.
-----------------------------------------------------------------------------
function lib.Cut(text, maxBytes, suffix)
    if isSecret(text) or type(text) ~= "string" then return nil end
    local limit = num(maxBytes)
    if not limit then return text end
    limit = floor(limit)
    if limit < 0 then limit = 0 end
    if #text <= limit then return text end
    local tail = ""
    if not isSecret(suffix) and type(suffix) == "string" and #suffix <= limit then
        tail = suffix
        limit = limit - #suffix
    end
    local cut, back = limit, 0
    while cut > 0 and back < 4 do
        local b = text:byte(cut + 1)
        if not b or b < 0x80 or b >= 0xC0 then break end   -- not inside a character
        cut, back = cut - 1, back + 1
    end
    if back >= 4 then cut = limit end   -- (broken text: no character start nearby)
    return text:sub(1, cut) .. tail
end

-----------------------------------------------------------------------------
-- What the kit holds now (plain values, for the developer check)
-----------------------------------------------------------------------------
function lib.Stats()
    local function count(t)
        local n = 0
        for _ in pairs(t) do n = n + 1 end
        return n
    end
    local f = SC.driver
    local okShown, shown = false, nil
    if f and type(f.IsShown) == "function" then okShown, shown = pcall(f.IsShown, f) end
    return {
        version = lib.version, owner = lib.owner,
        afterCombat = #CQ.list, deferred = #SC.dlist, jobs = #SC.jobs,
        itemsPending = count(IT.pending), itemsKnown = count(IT.seen), itemsListening = IT.listening == true,
        driverShown = okShown and shown == true or false,
    }
end

-- frames made by an older copy run this copy's code from now on
if SC.driver then pcall(SC.driver.SetScript, SC.driver, "OnUpdate", driverTick) end
if EV.frame then pcall(EV.frame.SetScript, EV.frame, "OnEvent", sharedEvent) end
