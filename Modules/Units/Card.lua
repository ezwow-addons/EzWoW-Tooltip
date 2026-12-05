--===========================================================================
-- EzWoW - Tooltip
-- Modules/Units/Card.lua : the unit card on the game's own rows (name, guild, level, group zone)
--===========================================================================
-- The game writes a unit tooltip's name, guild, level and faction rows; the card shows the same in the
-- EzWoW look on those rows: icons, the name with its surname, class / reaction / level colours. It is
-- written in place, inside the game's fill (the unit post-call, before the game lays the tooltip out and
-- shows it): no row of ours is added to the game's list and nothing has to be shown again.
-- * The rows are read from the fill's tooltip data (a row's own text only when the data has none).
-- * Only the game's own rows of this fill are written; rows other addons added stay where they are.
-- * A card row that does not fit on the game's rows goes into our block ("card" slot, Core/Block.lua).
-- * The tooltip's border and background take the class / reaction colour; the health bar and the 3D model
--   card get the unit ("tooltip:unit").
-- Every other unit row is a row provider of our block (Modules/Units/Rows.lua, Talents.lua).
local _, ns = ...
local type, pairs, ipairs, tonumber, tostring, select, pcall = type, pairs, ipairs, tonumber, tostring, select, pcall
local format = string.format
local Kit = ns.Kit
local compat = ns.compat
local bus = ns.events
local addon = _G.EzWoW_Tooltip
local U = ns.Units

local Card = ns.UnitCard or {}
ns.UnitCard = Card

local TEXT_HEX, MUTED_HEX = "edf4f7", "a7b9c5"
local overflow = setmetatable({}, { __mode = "k" })    -- tooltip -> { guid, rows } (card rows with no game row left)

-----------------------------------------------------------------------------
-- The game's rows of this fill
-----------------------------------------------------------------------------
local function colorOf(c, region)
    if type(c) == "table" and not Kit.IsSecret(c) then
        local r, g, b = Kit.Num(U.Field(c, "r")), Kit.Num(U.Field(c, "g")), Kit.Num(U.Field(c, "b"))
        if r and g and b then return { r, g, b } end
    end
    if region then
        local ok, r, g, b = pcall(region.GetTextColor, region)
        r, g, b = ok and Kit.Num(r), ok and Kit.Num(g), ok and Kit.Num(b)
        if r and g and b then return { r, g, b } end
    end
    return { 1, 1, 1 }
end

local function regionText(region)
    if not region then return nil end
    local ok, t = pcall(region.GetText, region)
    return ok and Kit.Str(t) or nil
end

local function regionShown(region)
    if not region then return false end
    local ok, v = pcall(region.IsShown, region)
    return ok and Kit.Bool(v) == true
end

-- -> the rows { left, leftColor, right, rightColor, unreadable } and how many of the tooltip's rows are the
-- game's own of this fill; nil when the name row cannot be read
function Card.Extract(tip, data)
    local total = 0
    local okN, n = pcall(tip.NumLines, tip)
    total = okN and Kit.Num(n) or 0
    local lines = U.Field(data, "lines")
    if type(lines) ~= "table" then lines = nil end
    local count = total
    if lines then
        local okL, len = pcall(function() return #lines end)
        if okL and Kit.Num(len) then count = math.min(total, len) end
    end
    local out = {}
    for i = 1, count do
        local left, right = addon.LineRegions(tip, i)
        if not left then break end
        local dl = lines and U.Field(lines, i)
        local text = Kit.Str(U.Field(dl, "leftText"))
        local color
        if text then
            color = colorOf(U.Field(dl, "leftColor"), left)
        else
            text = regionText(left)
            color = colorOf(nil, left)
        end
        if not text then
            if i == 1 then return nil end
            out[i] = { left = "", leftColor = { 1, 1, 1 }, unreadable = true }
        else
            local e = { left = text, leftColor = color }
            local rt = Kit.Str(U.Field(dl, "rightText"))
            if rt and rt ~= "" then
                e.right, e.rightColor = rt, colorOf(U.Field(dl, "rightColor"), right)
            elseif not dl and regionShown(right) then
                local t = regionText(right)
                if t and t ~= "" then e.right, e.rightColor = t, colorOf(nil, right) end
            end
            -- (the "EzWoW - ..." name line of another addon is not unit data)
            if i > 1 and addon.IsAttributionText and addon.IsAttributionText(e.right) then e.unreadable = true end
            out[i] = e
        end
    end
    return out, #out
end

-----------------------------------------------------------------------------
-- What the card says
-----------------------------------------------------------------------------
local function raidIcon(unit)
    local idx = U.Num(_G.GetRaidTargetIndex, unit)
    local list = _G.ICON_LIST
    if idx and type(list) == "table" and list[idx] then return list[idx] .. "0|t" end
    return nil
end

local function friendBadge(unit, guid)
    if not guid then return nil end
    local fl = _G.C_FriendList
    if fl and U.Bool(fl.IsFriend, guid) then return addon.icons.friend end
    local bn = _G.C_BattleNet and _G.C_BattleNet.GetAccountInfoByGUID
    if type(bn) == "function" and guid ~= U.Str(UnitGUID, "player") then
        local ok, info = pcall(bn, guid)
        if ok and Kit.Bool(U.Field(info, "isFriend")) then return addon.icons.bnetfriend end
    end
    return nil
end

-- the zone of a group member (from the raid roster)
local function groupZone(unit, first, shown)
    if not U.Bool(IsInGroup) or not first then return nil end
    -- (UnitInRaid answers the raid index, nil outside the raid)
    local okR, raidIndex = pcall(UnitInRaid, unit)
    local inRaid = okR and not Kit.IsSecret(raidIndex) and raidIndex ~= nil and raidIndex ~= false
    if not (U.Bool(UnitInParty, unit) or inRaid) then return nil end
    for i = 1, U.Num(GetNumGroupMembers) or 0 do
        local ok, rosterName, _, _, _, _, _, zone = pcall(GetRaidRosterInfo, i)
        rosterName, zone = ok and Kit.Str(rosterName), ok and Kit.Str(zone)
        if rosterName and (rosterName == first or rosterName == shown) then return zone end
    end
    return nil
end

function Card.Collect(unit, guid)
    local info = { unit = unit, guid = guid }
    info.isPlayer = U.Bool(UnitIsPlayer, unit) == true
    info.firstName = U.Str(UnitName, unit)
    info.name = U.DisplayName(unit)
    info.level = U.Num(UnitLevel, unit) or 0
    info.levelText = info.level >= 0 and tostring(info.level) or "??"
    info.className, info.classFile = U.ClassOf(unit)
    local okR, raceName, raceFile = pcall(UnitRace, unit)
    info.raceName, info.raceFile = okR and Kit.Str(raceName), okR and Kit.Str(raceFile)
    local okF, factionGroup, factionName = pcall(UnitFactionGroup, unit)
    info.factionGroup, info.factionName = okF and Kit.Str(factionGroup), okF and Kit.Str(factionName)
    info.reaction = U.Num(UnitReaction, unit, "player")
    info.classification = U.Str(UnitClassification, unit)
    info.creature = U.Str(UnitCreatureType, unit)
    info.dead = U.Bool(UnitIsDeadOrGhost, unit) == true
    if info.isPlayer then
        local okG, guild, rank = pcall(GetGuildInfo, unit)
        info.guild, info.guildRank = okG and Kit.Str(guild), okG and Kit.Str(rank)
        info.afk = U.Bool(UnitIsAFK, unit) == true
        info.dnd = U.Bool(UnitIsDND, unit) == true
        info.offline = U.Bool(UnitIsConnected, unit) == false
        info.zone = groupZone(unit, info.firstName, info.name)
        local role = U.Str(_G.UnitGroupRolesAssigned, unit)
        info.role = (role and role ~= "NONE") and role or nil
    end
    return info
end

-- UnitPVPName (title + name) comes without the surname for far-away players: the full name goes in place of
-- the first name, the title stays
function Card.WithSurname(pvpName, fullName, firstName)
    if type(pvpName) ~= "string" or pvpName == "" then return fullName end
    if type(fullName) ~= "string" or fullName == "" or pvpName:find(fullName, 1, true) then return pvpName end
    local at = type(firstName) == "string" and firstName ~= "" and pvpName:find(firstName, 1, true)
    if not at then return fullName end
    return pvpName:sub(1, at - 1) .. fullName .. pvpName:sub(at + #firstName)
end

function Card.PlayerRows(info, lines, cfg)
    local unit = info.unit
    local rows = {}
    local cr, cg, cb = U.ClassColor(info.classFile)
    local classHex = U.Hex(cr, cg, cb)
    local display = Card.WithSurname(U.Str(UnitPVPName, unit), info.name, info.firstName)
        or info.name or info.firstName or U.Plain(lines[1].left) or ""
    display = strtrim((display:gsub("^%s*<[^>]+>%s*", ""):gsub("%s*<[^>]+>%s*$", "")))
    if display == "" then display = info.name or info.firstName or U.Plain(lines[1].left) or "" end
    rows[1] = U.Join(
        friendBadge(unit, info.guid), raidIcon(unit),
        info.role and addon.icons[info.role] or nil,
        U.Bool(UnitIsPVPFreeForAll, unit) and addon.icons.pvp or nil,
        info.factionGroup and addon.icons[info.factionGroup] or nil,
        addon:GetClassIcon(info.classFile),
        U.Paint(display, classHex),
        info.afk and U.Paint("[" .. (_G.AFK or "AFK") .. "]", "f1bd57") or nil,
        info.dnd and U.Paint("[" .. (_G.DND or "DND") .. "]", "ea837e") or nil,
        info.offline and U.Paint("[" .. (_G.FRIENDS_LIST_OFFLINE or "Offline") .. "]", "8899a6") or nil)
    if info.guild then
        rows[#rows + 1] = U.Join(compat.LineBullet(false, "AEE26A"), U.Paint("<" .. info.guild .. ">", "c9a4ef"),
            info.guildRank and U.Paint("· " .. info.guildRank, MUTED_HEX) or nil)
    end
    local factionHex = "e5b200"
    if info.factionGroup ~= "Neutral" then
        local okP, mine = pcall(UnitFactionGroup, "player")
        factionHex = (okP and Kit.Str(mine) == info.factionGroup) and "00cc33" or "dd3300"
    end
    local raceName = (not cfg or cfg.showRaceName ~= false) and info.raceName or nil
    rows[#rows + 1] = U.Join(
        U.Paint("Lv." .. info.levelText, U.Hex(U.LevelColor(info.level))),
        addon:GetRaceIcon(info.raceFile),
        U.Paint(raceName, TEXT_HEX),
        info.className and U.Paint(info.className, classHex) or nil,
        info.factionName and U.Paint("[" .. info.factionName .. "]", factionHex) or nil)
    if info.zone then
        rows[#rows + 1] = U.Join(compat.LineBullet(false), U.Paint(info.zone, MUTED_HEX))
    end
    return rows
end

function Card.NpcRows(info, lines, levelIdx)
    local unit = info.unit
    local rows = {}
    local quest = U.Bool(_G.UnitIsQuestBoss, unit) and addon.icons.questboss or nil
    local c = lines[1].leftColor
    rows[1] = U.Join(raidIcon(unit), quest, U.Paint(info.name or U.Plain(lines[1].left), U.Hex(c[1], c[2], c[3])))
    if levelIdx and levelIdx >= 3 and lines[2] and lines[2].left and lines[2].left ~= "" then
        rows[#rows + 1] = U.Join(compat.LineBullet(true, "AEE26A"), U.Paint("<" .. U.Plain(lines[2].left) .. ">", "7adad4"))
    end
    local tag
    if info.level < 0 or info.classification == "worldboss" then
        tag = U.Paint("[" .. (_G.BOSS or "Boss") .. "]", "ea837e")
    elseif info.classification == "rareelite" or info.classification == "rare" then
        tag = U.Paint("[" .. (_G.GARRISON_MISSION_RARE or _G.ITEM_QUALITY3_DESC or "Rare") .. "]", "c9a4ef")
    elseif info.classification == "elite" then
        tag = U.Paint("[" .. (_G.ELITE or "Elite") .. "]", "f1bd57")
    end
    local okS, sr, sg, sb = pcall(UnitSelectionColor, unit)
    sr, sg, sb = okS and Kit.Num(sr) or 1, okS and Kit.Num(sg) or 1, okS and Kit.Num(sb) or 1
    local reactionLabel = info.reaction and _G["FACTION_STANDING_LABEL" .. info.reaction]
    rows[#rows + 1] = U.Join(
        U.Paint("Lv." .. info.levelText, U.Hex(U.LevelColor(info.level))),
        tag,
        info.creature and U.Paint("· " .. info.creature, U.Hex(sr, sg, sb)) or nil,
        reactionLabel and U.Paint("[" .. reactionLabel .. "]", U.Hex(U.ReactionColor(info.reaction))) or nil)
    return rows
end

local function startsWith(text, prefix)
    return type(text) == "string" and type(prefix) == "string" and prefix ~= "" and text:sub(1, #prefix) == prefix
end

function Card.LevelLine(lines, info)
    for i = 2, #lines do
        local text = U.Plain(lines[i].left)
        if startsWith(text, _G.LEVEL) then return i end
        if text and info.levelText and text:find(info.levelText, 1, true)
            and ((info.className and text:find(info.className, 1, true))
              or (info.creature and text:find(info.creature, 1, true))) then
            return i
        end
    end
    return nil
end

-- the game's rows the card replaces
function Card.Dropped(lines, info, levelIdx)
    local drop = { [1] = true }
    if levelIdx then drop[levelIdx] = true end
    for i = 2, #lines do
        local text = U.Plain(lines[i].left)
        if text then
            local t = strtrim(text)
            if info.isPlayer then
                if info.guild and t:find(info.guild, 1, true) then drop[i] = true end
                if info.className and t == info.className then drop[i] = true end
                if info.raceName and t == info.raceName then drop[i] = true end
                if info.raceName and info.className and t == (info.raceName .. " " .. info.className) then drop[i] = true end
            end
            if info.factionName and t == info.factionName then drop[i] = true end
            if _G.PVP and t == _G.PVP then drop[i] = true end
        end
    end
    if not info.isPlayer and levelIdx and levelIdx >= 3 then drop[2] = true end
    return drop
end

-----------------------------------------------------------------------------
-- Writing the card on the game's rows (inside the fill)
-----------------------------------------------------------------------------
local function gray(text) return "|cff999999" .. U.Plain(text) .. "|r" end

-- rows (card texts) and kept (the game's rows that stay) on rows 1..n; what does not fit -> overflow rows
function Card.Write(tip, rows, kept, n, dead)
    local tr, tg, tb = addon:GetRGBColor(TEXT_HEX)
    local seq = {}
    for _, text in ipairs(rows) do seq[#seq + 1] = { card = true, text = dead and gray(text) or text } end
    for _, line in ipairs(kept) do seq[#seq + 1] = { line = line } end
    local spill = {}
    for i = 1, math.max(n, #seq) do
        local e = seq[i]
        if i > n then
            if e.card then
                spill[#spill + 1] = { text = e.text, r = tr, g = tg, b = tb }
            else
                local c = e.line.leftColor
                spill[#spill + 1] = { text = e.line.left, r = c[1], g = c[2], b = c[3], right = e.line.right,
                    rr = e.line.rightColor and e.line.rightColor[1], rg = e.line.rightColor and e.line.rightColor[2],
                    rb = e.line.rightColor and e.line.rightColor[3] }
            end
        else
            local left, right = addon.LineRegions(tip, i)
            if left then
                if e and e.card then
                    left:SetText(e.text)
                    left:SetTextColor(tr, tg, tb)
                    left:Show()
                    if right then right:SetText(nil); right:Hide() end
                elseif e then
                    local line = e.line
                    left:SetText(line.left)
                    left:SetTextColor(line.leftColor[1], line.leftColor[2], line.leftColor[3])
                    left:Show()
                    if right then
                        if line.right then
                            right:SetText(line.right)
                            local c = line.rightColor or { 1, 1, 1 }
                            right:SetTextColor(c[1], c[2], c[3])
                            right:Show()
                        else
                            right:SetText(nil); right:Hide()
                        end
                    end
                else
                    left:SetText(nil)
                    if right then right:SetText(nil); right:Hide() end
                end
            end
        end
    end
    return spill
end

function Card.Recolor(tip, info, cfg)
    local general = addon.db and addon.db.general
    if type(general) ~= "table" or type(cfg) ~= "table" then return end
    local bg = general.background
    local alpha = (type(cfg.background) == "table" and tonumber(cfg.background.alpha)) or bg[4]
    if info.dead and cfg.grayForDead then
        addon:ApplyTooltipBorderColor(tip, 0.6, 0.6, 0.6, 1)
        addon:ApplyTooltipBackgroundColor(tip, 0.1, 0.1, 0.1, alpha)
        return
    end
    addon:ApplyTooltipBackgroundColor(tip, bg[1], bg[2], bg[3], alpha)
    if info.isPlayer and cfg.coloredBorder == "class" then
        addon:ApplyTooltipBorderColor(tip, U.ClassColor(info.classFile))
    elseif not info.isPlayer and cfg.coloredBorder == "reaction" then
        local r, g, b = U.ReactionColor(info.reaction)
        addon:ApplyTooltipBorderColor(tip, r, g, b, 1)
    end
end

-- -> true when the card was written
function Card.Populate(tip, unit, data, guid)
    local lines, n = Card.Extract(tip, data)
    if not lines or not lines[1] or not lines[1].left then return false end
    local info = Card.Collect(unit, guid)
    local cfg = U.Cfg(info.isPlayer)
    local levelIdx = Card.LevelLine(lines, info)
    local drop = Card.Dropped(lines, info, levelIdx)
    local rows = info.isPlayer and Card.PlayerRows(info, lines, cfg) or Card.NpcRows(info, lines, levelIdx)
    local kept = {}
    for i = 2, #lines do
        if not drop[i] and not lines[i].unreadable then kept[#kept + 1] = lines[i] end
    end
    local dead = info.dead and cfg and cfg.grayForDead
    local spill = Card.Write(tip, rows, kept, n, dead)
    overflow[tip] = spill[1] and { guid = guid, rows = spill } or nil
    compat.tooltipUnitRows[tip] = math.min(#rows, n)
    Card.Recolor(tip, info, cfg)
    return true
end

-----------------------------------------------------------------------------
-- Rows another addon put on the unit tooltip before us, in this fill: an item level, mount or M+ row in
-- the EzWoW look, "Completionist" rows hidden (unit.player.hideCompletionist). Only text changes in place.
-----------------------------------------------------------------------------
local function foreignIlvl(plain)
    local lower = plain:lower()
    return plain:find("아이템 레벨", 1, true) or lower:find("^item level") or lower:find("^gegenstandsstufe")
        or lower:find("^niveau d'objet") or lower:find("^nivel de objeto") or plain:find("Уровень предмет", 1, true)
        or plain:find("物品等级", 1, true) or plain:find("物品等級", 1, true)
end

local function completionist(plain, plainRight)
    if plain:find("Completionist", 1, true) or plain:find("완벽주의자", 1, true) or plain:find("完美主义", 1, true)
        or plain:find("完美主義", 1, true) then
        return true
    end
    return plainRight ~= nil and plainRight:match("^%d+%s*/%s*%d+%s*%([%d%.]+%%%)$") ~= nil
end

function Card.CleanRows(tip, unit, first)
    local cfg = U.Cfg(true)
    local hideComp = cfg == nil or cfg.hideCompletionist ~= false
    local showIlvl = cfg == nil or cfg.showItemLevel ~= false
    local okN, total = pcall(tip.NumLines, tip)
    total = okN and Kit.Num(total) or 0
    for i = math.max(first, 2), total do
        local left, right = addon.LineRegions(tip, i)
        local lt = regionText(left)
        local rt = regionShown(right) and regionText(right) or nil
        -- (an "EzWoW - ..." name line and our own tagged rows stay)
        if lt and lt ~= "" and not lt:find("|cff0001", 1, true) and not (addon.IsAttributionText and addon.IsAttributionText(rt)) then
            local pl = strtrim(U.Plain(lt))
            local pr = rt and strtrim(U.Plain(rt)) or nil
            local function empty()
                left:SetText(nil)
                if right then right:SetText(nil); right:Hide() end
            end
            if hideComp and completionist(pl, pr) then
                empty()
            elseif foreignIlvl(pl) then
                local v = tonumber((pr and pr:match("(%d+%.?%d*)")) or pl:match("(%d+%.?%d*)"))
                if not showIlvl then
                    empty()
                elseif v and v > 0 then
                    left:SetText(addon:FormatPlayerIlvlAndGearRating(unit, v))
                    if right then right:SetText(nil); right:Hide() end
                end
            elseif pr and pr ~= "" and (pl == "Mount:" or pl == "탈것:") then
                left:SetText(U.TAGS.mount .. "|cff" .. U.MUTED .. U.EL("mount") .. ":|r |cff" .. U.TEXT .. rt .. "|r")
                right:SetText(nil); right:Hide()
            elseif pr and pr ~= "" and (pl == "M+ Score:" or pl == "쐐기 점수:") then
                left:SetText(U.TAGS.pvp .. "|cff" .. U.MUTED .. U.EL("mythicScore") .. ":|r " .. rt)
                right:SetText(nil); right:Hide()
            end
        end
    end
end

-- the card rows that found no game row (our block's "card" slot)
function Card.Overflow(tip, guid)
    local o = overflow[tip]
    if o and o.guid == guid then return o.rows end
    return nil
end

-----------------------------------------------------------------------------
-- /ezt debug: the next unit tooltip's rows (also kept in EzWoW_TooltipDB.layoutDump to read after /reload)
-----------------------------------------------------------------------------
local function describe(region, tip)
    if not region then return "-" end
    local function num(v)
        v = Kit.Num(v)
        return v and ("%.1f"):format(v) or "?"
    end
    local parts = { regionShown(region) and "shown" or "hidden" }
    local okN, count = pcall(region.GetNumPoints, region)
    for p = 1, (okN and Kit.Num(count) or 0) do
        local ok, point, rel, relPoint, x, y = pcall(region.GetPoint, region, p)
        if ok then
            local relName = rel == tip and "TIP" or (type(rel) == "table" and rel.GetName and rel:GetName()) or tostring(rel)
            parts[#parts + 1] = ("%s>%s.%s(%s,%s)"):format(tostring(point), tostring(relName), tostring(relPoint), num(x), num(y))
        end
    end
    local okW, w = pcall(region.GetWidth, region)
    local okH, h = pcall(region.GetHeight, region)
    parts[#parts + 1] = ("size(%s x %s)"):format(num(okW and w), num(okH and h))
    return table.concat(parts, " ")
end

function Card.Dump(tip, caption)
    local okN, total = pcall(tip.NumLines, tip)
    total = okN and Kit.Num(total) or 0
    print(("|cffAEE26AEzWoW - Tooltip|r debug (%s): %d lines"):format(caption, total))
    local db = _G.EzWoW_TooltipDB
    local record
    if type(db) == "table" then
        db.layoutDump = type(db.layoutDump) == "table" and db.layoutDump or {}
        if caption == "game" then wipe(db.layoutDump) end
        local pad = "?"
        if tip.GetPadding then
            local ok, a, b, c, d = pcall(tip.GetPadding, tip)
            if ok then pad = table.concat({ tostring(Kit.Num(a)), tostring(Kit.Num(b)), tostring(Kit.Num(c)), tostring(Kit.Num(d)) }, ",") end
        end
        local okW, w = pcall(tip.GetWidth, tip)
        local okH, h = pcall(tip.GetHeight, tip)
        record = { caption = caption, time = date("%H:%M:%S"),
                   tip = ("size(%.1f x %.1f) padding=%s"):format(okW and Kit.Num(w) or 0, okH and Kit.Num(h) or 0, pad) }
        db.layoutDump[#db.layoutDump + 1] = record
    end
    local function show(v)
        if v == nil then return "nil" end
        if Kit.IsSecret(v) then return "<protected>" end
        return (tostring(v):gsub("|", "||"))
    end
    for i = 1, total do
        local left, right = addon.LineRegions(tip, i)
        local lt = left and select(2, pcall(left.GetText, left))
        local rt = right and select(2, pcall(right.GetText, right))
        print(("  %d: [%s] [%s]"):format(i, show(lt), show(rt)))
        if record then
            record[#record + 1] = ("%d L[%s] %s || R[%s] %s"):format(i, show(lt), describe(left, tip), show(rt), describe(right, tip))
        end
    end
    -- our block's rows
    for i, row in ipairs(ns.Block and ns.Block.Rows(tip) or {}) do
        local line = ("  block %d: [%s] [%s]"):format(i, show(row.text), show(row.right))
        print(line)
        if record then record[#record + 1] = line end
    end
end

-----------------------------------------------------------------------------
-- The unit fill (the unit post-call, Core/Tip.lua)
-----------------------------------------------------------------------------
function Card.OnFill(tip, data)
    U.fillSerial = U.fillSerial + 1
    overflow[tip] = nil
    compat.tooltipUnitRows[tip] = nil
    -- (the card look is on the tooltips the look skins)
    if not compat.tooltipCards[tip] then return end
    local guid = Kit.Str(U.Field(data, "guid"))
    local okU, _, unit = pcall(compat.GetTooltipUnit, tip, data)
    unit = okU and Kit.Str(unit) or nil
    if unit then
        local okR, readable = pcall(addon.ReadableUnit, addon, unit, data)
        if okR and type(readable) == "string" then unit = readable end
    end
    if not unit or addon:IsUnitRestricted(unit) then return end
    guid = guid or U.Str(UnitGUID, unit)
    local debug = addon.debugNextUnit and tip == GameTooltip
    if debug then
        addon.debugNextUnit = false
        Card.Dump(tip, "game")
    end
    if Card.Populate(tip, unit, data, guid) and tip == GameTooltip then
        Card.CleanRows(tip, unit, (compat.tooltipUnitRows[tip] or 1) + 1)
    end
    -- an NPC's name in the other language on its name row (item side: Modules/SourceAndCollection.lua)
    if guid and U.IsCreatureGUID(guid) and tip == GameTooltip and type(addon.AppendDualNameToTitle) == "function" then
        local _, _, npcID = U.ParseGUID(guid)
        pcall(addon.AppendDualNameToTitle, tip, "npc", npcID)
    end
    if tip == GameTooltip and ns.UnitHealthBar then ns.UnitHealthBar.SetUnit(unit, guid) end
    -- the 3D model card (Modules/ModelPreview.lua); held with our block while the show delay waits
    bus:trigger("tooltip:unit", tip, unit)
    if debug then
        Card.Dump(tip, "EzWoW")
        if C_Timer and C_Timer.After then C_Timer.After(0.5, function() Card.Dump(tip, "0.5s later") end) end
    end
end

-- after the 3D model card took the unit (this file loads after Modules/ModelPreview.lua): lay it out
bus:attachTrigger("tooltip:unit", function(_, tip) bus:trigger("tooltip:layout", tip) end)

bus:attachTrigger("tooltip:cleared, tooltip:hide", function(_, tip)
    if tip then compat.tooltipUnitRows[tip] = nil end
end)

compat.AddTooltipPostCall("Unit", "OnTooltipSetUnit", Card.OnFill)

-- the card rows that did not fit (rare: a group zone row on a short game card)
U.Provide({
    key = "card", kinds = "unit", slot = "card",
    version = U.Version,
    rows = function(ctx) return Card.Overflow(ctx.tip, ctx.guid) end,
})
