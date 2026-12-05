--===========================================================================
-- EzWoW - Tooltip
-- Modules/Units/AuraCaster.lua : who cast a buff or debuff ("Caster: name" on aura tooltips)
--===========================================================================
-- Where the caster comes from, first found wins:
--   1. the aura itself (its source unit), found by the aura the tooltip was asked for (the game's tooltip
--      request: unit + aura instance or index), else by the aura button that owns the tooltip
--   2. what was learned about the player's own auras as they came (UNIT_AURA with its list of changes:
--      only the auras that changed are read; no scan of every aura on each change), kept for this session
--      by aura instance and, for /reload, by spell with its end time (at most 200, two hours)
--   3. a friendly player who cast that spell less than 5 s before the aura came
--   4. a guess, marked as a guess and never kept: the class whose spell it is (on your own aura the nearest
--      friendly player of that class), or "another player" for a buff with a duration
-- In combat the game hides auras from addons: only what was learned before is used.
-- The game writes the caster's name itself on aura tooltips when it knows it (setting "show aura caster
-- names", turned on with this option and given back when it is turned off): that row is written over in
-- place in the EzWoW look; otherwise the caster row is in our block.
local _, ns = ...
local type, pairs, ipairs, tonumber, tostring, select, pcall = type, pairs, ipairs, tonumber, tostring, select, pcall
local format = string.format
local Kit = ns.Kit
local compat = ns.compat
local bus = ns.events
local addon = _G.EzWoW_Tooltip
local U = ns.Units

local Caster = ns.AuraCaster or {}
ns.AuraCaster = Caster
Caster.serial = 0

local KEEP_SECONDS = 7200
local KEEP_MAX = 200
local CAST_WINDOW = 5

-- buffs only one class gives (Classic ranks; none of later expansions, none deleted on Forever: the
-- paladin blessings of salvation, light and sanctuary and their greater forms)
local CLASS_SPELLS = {
    PRIEST = {
        1243, 1244, 1245, 2791, 10937, 10938, 21562, 21564,             -- Power Word: / Prayer of Fortitude
        14752, 14818, 14819, 27841, 27681,                              -- Divine Spirit, Prayer of Spirit
        976, 10957, 10958, 27683,                                       -- (Prayer of) Shadow Protection
        6346, 10060, 552, 1706, 14893, 15357, 15359,                    -- Fear Ward, Power Infusion, Abolish Disease, Levitate, Inspiration
        17, 592, 600, 3747, 6065, 6066, 10898, 10899, 10900, 10901,     -- Power Word: Shield
        139, 6074, 6075, 6076, 6077, 6078, 10927, 10928, 10929, 25315,  -- Renew
    },
    MAGE = {
        1459, 1460, 1461, 10156, 10157, 23028,                          -- Arcane Intellect / Brilliance
        604, 8450, 8451, 10173, 10174, 1008, 8455, 10169, 10170,        -- Dampen / Amplify Magic
        130,                                                            -- Slow Fall
    },
    DRUID = {
        1126, 5232, 6756, 5234, 8907, 9884, 9885, 21849, 21850,         -- Mark / Gift of the Wild
        467, 782, 1075, 8914, 9756, 9910,                               -- Thorns
        774, 1058, 1430, 2090, 2091, 3627, 8910, 9839, 9840, 9841, 25299, -- Rejuvenation
        8936, 8938, 8939, 8940, 8941, 9750, 9856, 9857, 9858,           -- Regrowth
        2893, 29166, 17007, 24932, 24907,                               -- Abolish Poison, Innervate, Leader of the Pack, Moonkin Aura
    },
    PALADIN = {
        19740, 19834, 19835, 19836, 19837, 19838, 25291, 25782, 25916,  -- (Greater) Blessing of Might
        19742, 19850, 19852, 19853, 19854, 25290, 25894, 25918,         -- (Greater) Blessing of Wisdom
        20217, 25898,                                                   -- (Greater) Blessing of Kings
        1022, 5599, 10278, 1044, 6940, 20729,                           -- Protection, Freedom, Sacrifice
        465, 10290, 643, 10291, 1032, 10292, 10293,                     -- Devotion Aura
        7294, 10298, 10299, 10300, 10301,                               -- Retribution Aura
        19746, 19876, 19895, 19896, 19888, 19897, 19898, 19891, 19899, 19900, 20218, -- other auras
    },
    WARLOCK = {
        5697, 132, 2970, 11743,                                         -- Unending Breath, Detect Invisibility
        20707, 20762, 20763, 20764, 20765,                              -- Soulstone
        6307, 7804, 7805, 11766, 11767, 19480,                          -- Blood Pact, Paranoia
    },
    SHAMAN = { 131, 546 },                                              -- Water Breathing / Walking
    WARRIOR = { 6673, 5242, 6192, 11549, 11550, 11551, 25289 },         -- Battle Shout
    HUNTER = { 19506, 20905, 20906, 13159, 20043, 20190 },              -- Trueshot Aura, Aspect of the Pack / Wild
}
local SPELL_CLASS = {}
for class, list in pairs(CLASS_SPELLS) do
    for _, id in ipairs(list) do SPELL_CLASS[id] = class end
end
Caster.SPELL_CLASS = SPELL_CLASS
local NAME_CLASS = {}        -- spell name -> class (made after login, in the background)

-----------------------------------------------------------------------------
-- What is known (session: by aura instance; saved: by spell and end time)
-----------------------------------------------------------------------------
local byInstance = {}        -- auraInstanceID (the player's) -> record
local noSource = {}          -- auraInstanceID -> { spellId, name, exp, at } (came without a caster)
local casts = { byId = {}, byName = {} }    -- recent friendly casts

local function saved()
    local db = _G.EzWoW_TooltipDB
    if type(db) ~= "table" then return nil end
    if type(db.auraCasters) ~= "table" then db.auraCasters = {} end
    return db.auraCasters
end

local function epoch()
    local f = _G.time
    if type(f) ~= "function" then return 0 end
    local ok, t = pcall(f)
    return ok and Kit.Num(t) or 0
end

-- at most KEEP_MAX records, none older than KEEP_SECONDS
function Caster.Prune()
    local db = saved()
    if not db then return end
    local now = epoch()
    local list = {}
    for key, rec in pairs(db) do
        if type(rec) ~= "table" or type(rec.name) ~= "string" or type(rec.ts) ~= "number" or now - rec.ts > KEEP_SECONDS then
            db[key] = nil
        else
            list[#list + 1] = { key, rec.ts }
        end
    end
    if #list > KEEP_MAX then
        table.sort(list, function(a, b) return a[2] < b[2] end)
        for i = 1, #list - KEEP_MAX do db[list[i][1]] = nil end
    end
end

local savedCount = 0
local function remember(spellId, spellName, instanceID, exp, name, class, isPlayer)
    if type(name) ~= "string" or name == "" then return end
    local rec = { name = name, class = class, isPlayer = isPlayer ~= false, exp = exp and math.floor(exp + 0.5) or 0, ts = epoch() }
    if instanceID then byInstance[instanceID] = rec end
    local db = saved()
    if db then
        if spellId then db["id:" .. tostring(spellId)] = rec end
        if type(spellName) == "string" and spellName ~= "" then db["nm:" .. spellName] = rec end
        savedCount = savedCount + 1
        if savedCount >= 50 then
            savedCount = 0
            Caster.Prune()
        end
    end
    Caster.serial = Caster.serial + 1
end

function Caster.NameAndClass(unit)
    if type(unit) ~= "string" or unit == "" or U.Bool(UnitExists, unit) ~= true then return nil end
    local name = U.DisplayName(unit)
    if not name or name == "" then return nil end
    local isPlayer = U.Bool(UnitIsPlayer, unit) == true
    local class
    if isPlayer then
        local _, file = U.ClassOf(unit)
        class = file
    end
    return name, class, isPlayer
end

local function readAura(aura)
    return {
        id = Kit.Num(U.Field(aura, "auraInstanceID")),
        spellId = Kit.Num(U.Field(aura, "spellId")),
        name = Kit.Str(U.Field(aura, "name")),
        exp = Kit.Num(U.Field(aura, "expirationTime")) or 0,
        dur = Kit.Num(U.Field(aura, "duration")) or 0,
        source = Kit.Str(U.Field(aura, "sourceUnit")),
        harmful = Kit.Bool(U.Field(aura, "isHarmful")) == true,
    }
end

-- a cast seen within the window for this aura
local function recentCast(spellId, name)
    local c = (spellId and casts.byId[spellId]) or (name and casts.byName[name])
    if c and U.Now() - c.at <= CAST_WINDOW then return c end
    return nil
end

-- one aura of the player that came or changed
function Caster.Learn(a)
    if not a.id then return end
    if a.source then
        local name, class, isPlayer = Caster.NameAndClass(a.source)
        if name then
            remember(a.spellId, a.name, a.id, a.exp, name, class, isPlayer)
            noSource[a.id] = nil
            return
        end
    end
    local c = recentCast(a.spellId, a.name)
    if c then
        remember(a.spellId, a.name, a.id, a.exp, c.name, c.class, true)
        noSource[a.id] = nil
        return
    end
    -- (a cast may still come a moment later)
    noSource[a.id] = { spellId = a.spellId, name = a.name, exp = a.exp, at = U.Now() }
end

local function aurasOpen()
    if Kit.InCombat() then return false end
    if compat.AurasRestricted and compat.AurasRestricted() then return false end
    return type(C_UnitAuras) == "table"
end

-- UNIT_AURA of the player: only what changed is read
function Caster.OnPlayerAura(info)
    if not aurasOpen() then return end
    if type(info) ~= "table" or Kit.IsSecret(info) or U.Field(info, "isFullUpdate") then
        -- (login, a loading screen: everything once)
        if type(C_UnitAuras.GetAuraDataByIndex) ~= "function" then return end
        for _, filter in ipairs({ "HELPFUL", "HARMFUL" }) do
            for i = 1, 40 do
                local ok, aura = pcall(C_UnitAuras.GetAuraDataByIndex, "player", i, filter)
                if not ok or type(aura) ~= "table" then break end
                local a = readAura(aura)
                if a.id and not byInstance[a.id] then Caster.Learn(a) end
            end
        end
        return
    end
    local added = U.Field(info, "addedAuras")
    if type(added) == "table" then
        for i = 1, 40 do
            local aura = U.Field(added, i)
            if aura == nil then break end
            Caster.Learn(readAura(aura))
        end
    end
    local updated = U.Field(info, "updatedAuraInstanceIDs")
    if type(updated) == "table" and type(C_UnitAuras.GetAuraDataByAuraInstanceID) == "function" then
        for i = 1, 40 do
            local id = Kit.Num(U.Field(updated, i))
            if not id then break end
            -- (re-read only an aura whose caster is not known yet)
            if not byInstance[id] then
                local ok, aura = pcall(C_UnitAuras.GetAuraDataByAuraInstanceID, "player", id)
                if ok and type(aura) == "table" then Caster.Learn(readAura(aura)) end
            end
        end
    end
    local removed = U.Field(info, "removedAuraInstanceIDs")
    if type(removed) == "table" then
        for i = 1, 40 do
            local id = Kit.Num(U.Field(removed, i))
            if not id then break end
            byInstance[id], noSource[id] = nil, nil
        end
    end
end

-- a friendly player cast something: kept 5 s (an aura that came without a caster just before gets it)
function Caster.OnCast(unit, spellId)
    unit, spellId = Kit.Str(unit), Kit.Num(spellId)
    if not unit or unit == "player" or not spellId or spellId <= 0 then return end
    if U.Bool(UnitIsPlayer, unit) ~= true or U.Bool(UnitIsFriend, "player", unit) ~= true then return end
    if U.Bool(UnitIsUnit, unit, "player") then return end
    local name, class = Caster.NameAndClass(unit)
    if not name then return end
    local c = { name = name, class = class, at = U.Now() }
    casts.byId[spellId] = c
    local spellName = C_Spell and U.Str(C_Spell.GetSpellName, spellId)
    if spellName then casts.byName[spellName] = c end
    local now = U.Now()
    for id, a in pairs(noSource) do
        if now - a.at > CAST_WINDOW then
            noSource[id] = nil
        elseif a.spellId == spellId or (spellName and a.name == spellName) then
            remember(a.spellId, a.name, id, a.exp, name, class, true)
            noSource[id] = nil
        end
    end
end

-- what is known of an aura of the player (by instance; after /reload by spell with the same end time)
function Caster.Known(instanceID, spellId, spellName, exp)
    local rec = instanceID and byInstance[instanceID]
    if rec then return rec end
    local db = saved()
    if not db then return nil end
    rec = (spellId and db["id:" .. tostring(spellId)]) or (spellName and db["nm:" .. spellName])
    if type(rec) ~= "table" or type(rec.name) ~= "string" then return nil end
    if type(rec.ts) ~= "number" or epoch() - rec.ts > KEEP_SECONDS then return nil end
    -- (the same application: its end time matches; another application of the spell may be someone else's)
    if exp and exp > 0 and rec.exp and rec.exp > 0 and math.abs(rec.exp - exp) > 5 then return nil end
    return rec
end

-----------------------------------------------------------------------------
-- The text
-----------------------------------------------------------------------------
function Caster.Display(name, class, isPlayer, sourceUnit)
    if not name or name == "" then return nil end
    if isPlayer or class then
        local hex = "ffedf4f7"
        if class and type(GetClassColor) == "function" then
            local ok, _, _, _, h = pcall(GetClassColor, class)
            hex = ok and Kit.Str(h) or hex
        end
        local icon = class and addon:GetClassIcon(class) or ""
        return format("%s|c%s%s|r", icon ~= "" and (icon .. " ") or "", hex, name)
    elseif sourceUnit then
        local ok, r, g, b = pcall(GameTooltip_UnitColor, sourceUnit)
        local hex = (ok and Kit.Num(r)) and addon:GetHexColor(r, g, b) or "edf4f7"
        return format("|cff%s%s|r", hex, name)
    end
    return format("|cffedf4f7%s|r", name)
end

local function guessMark() return format(" |cff%s(%s)|r", U.DIM, U.EL("unitGuess")) end

local function nearestOfClass(class)
    for _, token in ipairs({ "mouseover", "target", "focus", "party1", "party2", "party3", "party4" }) do
        if U.Bool(UnitExists, token) and U.Bool(UnitIsPlayer, token) and U.Bool(UnitIsFriend, "player", token)
            and not U.Bool(UnitIsUnit, token, "player") then
            local _, c = U.ClassOf(token)
            if c == class then
                local name, file, isPlayer = Caster.NameAndClass(token)
                if name then return name, file, isPlayer end
            end
        end
    end
    return nil
end

local function className(class)
    local m = _G.LOCALIZED_CLASS_NAMES_MALE or _G.LOCALIZED_CLASS_NAMES_FEMALE
    return (type(m) == "table" and m[class]) or class
end

-- the aura a tooltip was asked for: unit, index, filter, instance (from the game's request, else the owner)
local AURA_GETTERS = {
    GetUnitAura = "index", GetUnitBuff = "index", GetUnitDebuff = "index",
    GetUnitBuffByAuraInstanceID = "instance", GetUnitDebuffByAuraInstanceID = "instance",
    GetUnitAuraByAuraInstanceID = "instance",
}
function Caster.Asked(tip, data)
    local q = { unit = Kit.Str(U.Field(data, "unit")), index = Kit.Num(U.Field(data, "index")),
                filter = Kit.Str(U.Field(data, "filter")), instance = Kit.Num(U.Field(data, "auraInstanceID")) }
    if type(tip.GetPrimaryTooltipInfo) == "function" then
        local ok, info = pcall(tip.GetPrimaryTooltipInfo, tip)
        local getter = ok and Kit.Str(U.Field(info, "getterName"))
        local args = ok and U.Field(info, "getterArgs")
        local how = getter and AURA_GETTERS[getter]
        if how and type(args) == "table" then
            q.unit = Kit.Str(U.Field(args, 1)) or q.unit
            if how == "index" then
                q.index = Kit.Num(U.Field(args, 2)) or q.index
                q.filter = Kit.Str(U.Field(args, 3)) or q.filter
                    or (getter == "GetUnitDebuff" and "HARMFUL") or (getter == "GetUnitBuff" and "HELPFUL") or nil
            else
                q.instance = Kit.Num(U.Field(args, 2)) or q.instance
                if getter == "GetUnitDebuffByAuraInstanceID" then q.filter = q.filter or "HARMFUL" end
            end
        end
    end
    local owner = ns.Tip and ns.Tip.OwnerOf(tip)
    if owner and not (ns.Tip.Forbidden(owner)) then
        local bi = U.Field(owner, "buttonInfo")
        q.unit = q.unit or Kit.Str(U.Field(owner, "unit")) or Kit.Str(U.Field(bi, "unit"))
        if not q.unit and type(U.Field(owner, "GetAttribute")) == "function" then q.unit = U.Str(owner.GetAttribute, owner, "unit") end
        q.instance = q.instance or Kit.Num(U.Field(owner, "auraInstanceID")) or Kit.Num(U.Field(bi, "auraInstanceID"))
        q.index = q.index or Kit.Num(U.Field(bi, "index"))
        if not q.filter then
            local bt = Kit.Str(U.Field(owner, "buttonType"))
            q.filter = Kit.Str(U.Field(owner, "filter")) or ((bt == "DEBUFF" or bt == "HARMFUL") and "HARMFUL") or nil
            if not q.filter and type(U.Field(owner, "GetFilter")) == "function" then q.filter = U.Str(owner.GetFilter, owner) end
        end
    end
    return q
end

-- -> display text, the caster's plain name (nil for a guess), how it was found
function Caster.Resolve(q, spellId, title)
    local aura, auraUnit
    if aurasOpen() and q.unit then
        if q.instance and type(C_UnitAuras.GetAuraDataByAuraInstanceID) == "function" then
            local ok, a = pcall(C_UnitAuras.GetAuraDataByAuraInstanceID, q.unit, q.instance)
            if ok and type(a) == "table" then aura, auraUnit = a, q.unit end
        end
        if not aura and q.index and type(C_UnitAuras.GetAuraDataByIndex) == "function" then
            for _, f in ipairs(q.filter and { q.filter } or { "HELPFUL", "HARMFUL" }) do
                local ok, a = pcall(C_UnitAuras.GetAuraDataByIndex, q.unit, q.index, f)
                if ok and type(a) == "table" then
                    local id = Kit.Num(U.Field(a, "spellId"))
                    if not spellId or not id or id == spellId then
                        aura, auraUnit = a, q.unit
                        q.filter = f
                        break
                    end
                end
            end
        end
    end
    local a = aura and readAura(aura) or { exp = 0, dur = 0 }
    spellId = spellId or a.spellId
    title = title or a.name
    local instance = q.instance or a.id
    local onPlayer = (auraUnit or q.unit) == nil or U.Bool(UnitIsUnit, auraUnit or q.unit, "player") == true
    -- 1. the aura's own caster
    if a.source then
        local name, class, isPlayer = Caster.NameAndClass(a.source)
        if name then
            if onPlayer then remember(spellId, title, instance, a.exp, name, class, isPlayer) end
            return Caster.Display(name, class, isPlayer, a.source), name, "source"
        end
    end
    -- 2. learned (the cache knows the player's own auras: on another unit only the exact instance)
    local rec
    if onPlayer then
        rec = Caster.Known(instance, spellId, title, a.exp > 0 and a.exp or nil)
    elseif instance and byInstance[instance] then
        rec = byInstance[instance]
    end
    if rec then return Caster.Display(rec.name, rec.class, rec.isPlayer, nil), rec.name, "known" end
    -- 3. guesses (never kept)
    local class = (spellId and SPELL_CLASS[spellId]) or (title and NAME_CLASS[title])
    if class then
        if onPlayer then
            local name, file, isPlayer = nearestOfClass(class)
            if name then return Caster.Display(name, file, isPlayer, nil) .. guessMark(), nil, "guess" end
        end
        local hex = "ffedf4f7"
        if type(GetClassColor) == "function" then
            local ok, _, _, _, h = pcall(GetClassColor, class)
            hex = ok and Kit.Str(h) or hex
        end
        local icon = addon:GetClassIcon(class) or ""
        local colored = format("%s|c%s%s|r", icon ~= "" and (icon .. " ") or "", hex, className(class))
        return format(U.EL("otherPlayer"), colored), nil, "class"
    end
    if onPlayer and aura and q.filter ~= "HARMFUL" and not a.harmful and a.dur > 0 then
        return format("|cffedf4f7%s|r", U.EL("otherPlayerOnly")), nil, "other"
    end
    return nil
end

-----------------------------------------------------------------------------
-- The aura fill (UnitAura post-call): the game's own caster row written over in place, or our block's row
-----------------------------------------------------------------------------
local fills = setmetatable({}, { __mode = "k" })   -- tooltip -> { id, text, inPlace }

local function enabled()
    local s = addon.db and addon.db.spell
    return not (type(s) == "table" and s.showAuraCaster == false)
end

local function captionText(display)
    return U.TAGS.caster .. "|cff" .. U.MUTED .. U.EL("caster") .. ":|r " .. display
end

-- the game's caster row of this fill: a short row (2nd on) whose text holds the caster's name
local function gameCasterRow(tip, data, plain)
    if not plain or plain == "" then return nil end
    local lines = U.Field(data, "lines")
    if type(lines) ~= "table" then return nil end
    for i = 2, 30 do
        local line = U.Field(lines, i)
        if line == nil then break end
        local text = Kit.Str(U.Field(line, "leftText"))
        if text and #text < 90 and text:find(plain, 1, true) then return i end
    end
    return nil
end

function Caster.OnAuraFill(tip, data)
    Caster.serial = Caster.serial + 1
    fills[tip] = nil
    if tip ~= GameTooltip then return end
    local spellId = Kit.Num(U.Field(data, "id"))
    -- the spell's other-language name on the title, the icon, mount lines and ID (item side files)
    if type(addon.AppendDualNameToTitle) == "function" then pcall(addon.AppendDualNameToTitle, tip, "spell", spellId) end
    local ids = ns.EntryIdentifierAppender
    if ids and type(ids.onAuraTooltip) == "function" then pcall(ids.onAuraTooltip, tip, spellId) end
    if not enabled() then return end
    local ok, display, plain = pcall(Caster.Resolve, Caster.Asked(tip, data), spellId, nil)
    if not ok or not display then return end
    local fill = { id = spellId, text = captionText(display) }
    local row = gameCasterRow(tip, data, plain)
    local left = row and addon.LineRegions(tip, row)
    if left then
        left:SetText(fill.text)
        fill.inPlace = true
    end
    fills[tip] = fill
end

compat.AddTooltipPostCall("UnitAura", nil, Caster.OnAuraFill)
-- (another owner shows the same spell: its caster is worked out again)
hooksecurefunc(GameTooltip, "SetOwner", function() Caster.serial = Caster.serial + 1 end)

-- an aura shown as a spell (some aura buttons fill the tooltip with the spell): the owner tells
local AURA_OWNER_NAMES = { "BuffButton", "DebuffButton", "AuraButton" }
local AURA_PARENT_NAMES = { "BuffFrame", "DebuffFrame", "AuraContainer", "AuraFrame" }
local function auraOwner(tip)
    local owner = ns.Tip and ns.Tip.OwnerOf(tip)
    if not owner or ns.Tip.Forbidden(owner) then return nil end
    if U.Field(owner, "auraInstanceID") or U.Field(owner, "buttonInfo") then return owner end
    if type(U.Field(owner, "GetFilter")) == "function" and U.Str(owner.GetFilter, owner) then return owner end
    local name = ns.Tip.NameOf(owner)
    for _, n in ipairs(AURA_OWNER_NAMES) do
        if name and name:find(n, 1, true) then return owner end
    end
    local parent
    if type(U.Field(owner, "GetParent")) == "function" then
        local okP, p = pcall(owner.GetParent, owner)
        if okP and type(p) == "table" and not Kit.IsSecret(p) then parent = p end
    end
    local pName = parent and not ns.Tip.Forbidden(parent) and ns.Tip.NameOf(parent)
    for _, n in ipairs(AURA_PARENT_NAMES) do
        if pName and pName:find(n, 1, true) then return owner end
    end
    return false
end

-- the row of our block: aura tooltips (when the game's own caster row was not there) and spell tooltips of
-- aura buttons
U.Provide({
    key = "caster", kinds = { "aura", "spell" }, slot = "caster",
    enabled = enabled,
    -- (the same spell on another unit or button is another caster: worked out per fill)
    version = function() return tostring(Caster.serial) end,
    rows = function(ctx)
        if ctx.tip ~= GameTooltip then return nil end
        if ctx.kind == "aura" then
            local f = fills[ctx.tip]
            if not f or f.id ~= ctx.id or f.inPlace then return nil end
            return { { text = f.text, r = 1, g = 1, b = 1 } }
        end
        local owner = auraOwner(ctx.tip)
        local q
        if owner then
            q = Caster.Asked(ctx.tip, nil)
        elseif owner == nil and SPELL_CLASS[ctx.id] then
            -- (no owner: one of the class buffs, on the player)
            q = { unit = "player", filter = "HELPFUL" }
        else
            return nil
        end
        local ok, display = pcall(Caster.Resolve, q, ctx.id, nil)
        if not ok or not display then return nil end
        return { { text = captionText(display), r = 1, g = 1, b = 1 } }
    end,
})

-----------------------------------------------------------------------------
-- The game's setting "show aura caster names": on with this option, given back when it is turned off
-- (only while it is still the value set here: Kit.CVar)
-----------------------------------------------------------------------------
local CVAR = "tooltipShowAuraCasterNames"
local function cvarStore()
    local db = _G.EzWoW_TooltipDB
    if type(db) ~= "table" then return nil end
    if type(db.kitCVars) ~= "table" then db.kitCVars = {} end
    return db.kitCVars
end

function addon.SynchronizeAuraCasterCVar()
    local store = cvarStore()
    if not store or not (ns.Settings and ns.Settings.IsLoaded()) then return end
    if enabled() then
        Kit.CVar.Set(store, CVAR, "1")
    else
        Kit.CVar.Restore(store, CVAR)
    end
end

bus:attachTrigger("EZWOW_TOOLTIP_GENERAL_INIT", function() addon.SynchronizeAuraCasterCVar() end)

-----------------------------------------------------------------------------
-- Events
-----------------------------------------------------------------------------
Kit.OnUnit(Caster, "UNIT_AURA", "player", function(_, _, unit, info)
    if unit == "player" then Caster.OnPlayerAura(info) end
end)
Kit.On(Caster, "UNIT_SPELLCAST_SUCCEEDED", function(_, _, unit, _, spellId) Caster.OnCast(unit, spellId) end)
Kit.On(Caster, "PLAYER_ENTERING_WORLD", function()
    Caster.Prune()
    Caster.OnPlayerAura(nil)
end)
-- the class of a spell by its name too (an aura known only by its title): made after login, in the background
Kit.On(Caster, "PLAYER_LOGIN", function()
    Kit.Job("EzWoW-Tooltip:casterNames", function()
        local n = 0
        for id, class in pairs(SPELL_CLASS) do
            local name = C_Spell and U.Str(C_Spell.GetSpellName, id)
            if name and name ~= "" then NAME_CLASS[name] = class end
            n = n + 1
            if n % 20 == 0 then Kit.Pause() end
        end
    end, { budget = 2, combatBudget = 1 })
end)

-- developer check / tests
function Caster.Stats()
    local n, waiting = 0, 0
    for _ in pairs(byInstance) do n = n + 1 end
    for _ in pairs(noSource) do waiting = waiting + 1 end
    local kept = 0
    for _ in pairs(saved() or {}) do kept = kept + 1 end
    return { instances = n, waiting = waiting, saved = kept }
end
