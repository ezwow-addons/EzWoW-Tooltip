--===========================================================================
-- EzWoW - Tooltip
-- Modules/Units/Common.lua : what the unit rows share (the unit of a fill, options, colours, row texts)
--===========================================================================
-- The unit rows (Modules/Units/*.lua) are row providers of our block (Core/Providers.lua, Core/Block.lua):
-- they only look things up and answer with row data. The card (name, guild, level rows) is the one part
-- that stays on the game's own rows: it is written in place during the game's fill (Modules/Units/Card.lua).
-- Every unit value can be secret on this client: it is read through Kit.Str / Num / Bool (nil when secret or
-- unusable) and "unknown" never turns into "no".
local _, ns = ...
local type, pairs, ipairs, tonumber, tostring, select, pcall = type, pairs, ipairs, tonumber, tostring, select, pcall
local Kit = ns.Kit
local compat = ns.compat
local addon = _G.EzWoW_Tooltip

local U = ns.Units or {}
ns.Units = U
addon.Units = U

U.TEXT, U.MUTED, U.DIM = "EDF4F7", "A7B9C5", "8398A6"

-- the row tags (a dot and an invisible kind code: the kinds of the earlier releases)
U.TAGS = {
    ilvl = compat.LineTag("000101"), mount = compat.LineTag("000102"), speed = compat.LineTag("000103"),
    pvp = compat.LineTag("000104"), cast = compat.LineTag("000105"), threat = compat.LineTag("000106"),
    caster = compat.LineTag("00010a"), alive = compat.LineTag("00010b"), track = compat.LineTag("00010c"),
    notable = compat.LineTag("00010d"), zone = compat.LineTag("000115"), target = compat.LineTag("000121"),
    targetby = compat.LineTag("000122"), talent = compat.LineTag("000123", false, "AEE26A"),
}

-- the provider ids of this part (another addon's provider for the same slot wins over ours: see Stands)
U.ID = "EzWoW-Tooltip:unit:"

-- a counter that changes with every unit fill and with what changes every unit row (end of combat,
-- talents): the rows of the unit providers are worked out again then (Core/Providers.lua keeps rows per
-- version)
U.fillSerial = 0
U.serial = 0
function U.Version() return tostring(U.fillSerial) .. ":" .. tostring(U.serial) end
function U.Changed()
    U.serial = U.serial + 1
    if ns.Block then ns.Block.RefreshAll() end
end

-----------------------------------------------------------------------------
-- Reading the game (never raises; secret -> nil)
-----------------------------------------------------------------------------
function U.Str(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, v = pcall(fn, ...)
    if not ok then return nil end
    return Kit.Str(v)
end
function U.Num(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, v = pcall(fn, ...)
    if not ok then return nil end
    return Kit.Num(v)
end
function U.Bool(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, v = pcall(fn, ...)
    if not ok then return nil end
    return Kit.Bool(v)
end
-- a field of a table the game handed us (its metatable may raise; the table may be secret)
function U.Field(t, key)
    if type(t) ~= "table" or Kit.IsSecret(t) then return nil end
    local ok, v = pcall(function() return t[key] end)
    if not ok or Kit.IsSecret(v) then return nil end
    return v
end

function U.Now()
    local ok, t = pcall(GetTime)
    return ok and Kit.Num(t) or 0
end

function U.ClassOf(unit)
    local ok, name, file = pcall(UnitClass, unit)
    if not ok then return nil, nil end
    return Kit.Str(name), Kit.Str(file)
end

-- the token of the thing a fill shows, now: the fill's own token while it still names that GUID (a world
-- unit's "mouseover" moves on), else the game's token for the GUID; nil when the unit is gone
function U.Token(ctx)
    local guid = ctx and ctx.guid
    if not guid then return nil end
    local unit = ctx.unit
    if unit and U.Str(UnitGUID, unit) == guid then return unit end
    local token = U.Str(_G.UnitTokenFromGUID, guid)
    if token and U.Str(UnitGUID, token) == guid then return token end
    return nil
end

-- the unit of a fill when its identity is readable (decided once per fill); -> token, isPlayer
function U.Ready(ctx)
    if not ctx or ctx.kind ~= "unit" then return nil end
    local unit = U.Token(ctx)
    if not unit then return nil end
    if ctx.restricted == nil then
        local restricted = addon:IsUnitRestricted(unit)
        if restricted then
            -- (a group token can be locked in instances while mouseover / target / focus are not)
            local ok, alt = pcall(addon.ReadableUnit, addon, unit, ctx.data)
            if ok and type(alt) == "string" and alt ~= unit and not addon:IsUnitRestricted(alt) then
                ctx.unit, unit, restricted = alt, alt, false
            end
        end
        ctx.restricted = restricted and true or false
        ctx.isPlayer = not restricted and U.Bool(UnitIsPlayer, unit) == true
    end
    if ctx.restricted then return nil end
    return unit, ctx.isPlayer
end

function U.IsSelf(unit, guid)
    if U.Bool(UnitIsUnit, unit, "player") then return true end
    return guid ~= nil and guid == U.Str(UnitGUID, "player")
end

-- "Creature-0-server-instance-zoneUID-npcID-spawnUID" -> kind, zoneUID, npcID, spawnUID
function U.ParseGUID(guid)
    if type(guid) ~= "string" or Kit.IsSecret(guid) then return nil end
    local kind, _, _, _, zoneUID, npcID, spawnUID = strsplit("-", guid)
    return kind, zoneUID, tonumber(npcID), spawnUID
end

function U.IsCreatureGUID(guid)
    local kind = U.ParseGUID(guid)
    return kind == "Creature" or kind == "Vehicle"
end

-----------------------------------------------------------------------------
-- Options (the keys of every earlier release)
-----------------------------------------------------------------------------
function U.Cfg(isPlayer)
    local db = addon.db
    local u = type(db) == "table" and db.unit
    if type(u) ~= "table" then return nil end
    if isPlayer then return u.player end
    return u.npc
end

function U.On(isPlayer, key)
    local c = U.Cfg(isPlayer)
    return c == nil or c[key] ~= false
end

-- the option of a row for players and for NPCs (the options window writes both)
function U.OnAny(key)
    return U.On(true, key) or U.On(false, key)
end

-----------------------------------------------------------------------------
-- Colours and texts
-----------------------------------------------------------------------------
function U.Hex(r, g, b) return addon:GetHexColor(r, g, b) end

function U.Paint(text, hex)
    if text == nil then return nil end
    return "|cff" .. hex .. text .. "|r"
end

function U.ClassColor(classFile)
    local colors = _G.CUSTOM_CLASS_COLORS or _G.RAID_CLASS_COLORS
    local c = classFile and type(colors) == "table" and colors[classFile]
    if type(c) == "table" and Kit.Num(c.r) then return c.r, c.g, c.b end
    return 1, 1, 1
end

function U.ReactionColor(reaction)
    local c = _G.FACTION_BAR_COLORS and _G.FACTION_BAR_COLORS[reaction or 4]
    if type(c) == "table" and Kit.Num(c.r) then return c.r, c.g, c.b end
    return 1, 0.82, 0
end

function U.LevelColor(level)
    if not level or level < 0 then return 1, 0.1, 0.1 end
    local f = _G.GetCreatureDifficultyColor
    if type(f) == "function" then
        local ok, c = pcall(f, level)
        if ok and type(c) == "table" and Kit.Num(c.r) then return c.r, c.g, c.b end
    end
    return 1, 1, 1
end

function U.Plain(text)
    if type(text) ~= "string" then return text end
    return (text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""))
end

-- the parts that are there, one space between (nil parts are skipped wherever they are)
function U.Join(...)
    local out = {}
    for i = 1, select("#", ...) do
        local part = select(i, ...)
        if type(part) == "string" and part ~= "" then out[#out + 1] = part end
    end
    return table.concat(out, " ")
end

function U.EL(key)
    local f = addon.EL
    if type(f) == "function" then return f(key) end
    return key
end

function U.Icon(icon)
    local f = addon.FormatIcon
    if type(f) == "function" then return f(icon) or "" end
    return ""
end

-- one row of our block: tag + "Label:" + value
function U.Row(tag, label, value)
    return { text = tag .. "|cff" .. U.MUTED .. label .. ":|r " .. (value or ""), r = 1, g = 1, b = 1 }
end

-- the name to show for a unit: "Name Surname" (the client's display name, else UnitName's two values)
function U.DisplayName(unit)
    local ok, shown = pcall(compat.UnitNameAndRealm, unit)
    shown = ok and Kit.Str(shown) or nil
    if shown and shown ~= "" then return shown end
    return U.Str(UnitName, unit)
end

-- who a unit is, for the target rows: you, a player in class colour, else the name in reaction colour
function U.UnitLabel(unit)
    if U.Bool(UnitIsUnit, unit, "player") then
        return U.Paint(">> " .. (_G.YOU or "You") .. " <<", "ea837e")
    end
    local name = U.Str(UnitName, unit)
    if not name then return nil end
    if U.Bool(UnitIsPlayer, unit) then
        name = U.DisplayName(unit) or name
        local _, classFile = U.ClassOf(unit)
        return U.Paint(name, U.Hex(U.ClassColor(classFile)))
    end
    return U.Paint(name, U.Hex(U.ReactionColor(U.Num(UnitReaction, unit, "player"))))
end

-----------------------------------------------------------------------------
-- Another provider for one of our slots (another addon's, or this addon's item side when it draws the same
-- row for units too) wins: ours stays out, so a row is never drawn twice. The developer test rows do not count.
-----------------------------------------------------------------------------
local othersAt, others = -1, {}
local function ours(id)
    return id:find("^EzWoW%-Tooltip:unit:") or id:find("^EzWoW%-Tooltip:aura:") or id:find(":blocktest:", 1, true)
end
function U.Stands(kind, slot)
    local now = U.Now()
    if now - othersAt > 1 then
        othersAt, others = now, {}
        for _, p in ipairs(ns.Providers and ns.Providers.List() or {}) do
            local id = tostring(p.id)
            if not p.disabled and not ours(id) then
                for k in tostring(p.kinds):gmatch("[^,]+") do others[k .. ":" .. tostring(p.slot)] = true end
            end
        end
    end
    return others[kind .. ":" .. slot] == true
end
function U.ForgetStands() othersAt = -1 end

-- every built-in provider of this part (registered once; the same id again replaces it)
function U.Provide(spec)
    spec.builtin = true
    spec.id = U.ID .. spec.key
    spec.key = nil
    if type(addon.RegisterProvider) == "function" then return addon.RegisterProvider(spec) end
    return nil
end
