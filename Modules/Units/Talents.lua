--===========================================================================
-- EzWoW - Tooltip
-- Modules/Units/Talents.lua : the talent and item level rows of player tooltips
--===========================================================================
-- Talents on Forever: the Classic talent design on the current engine. Each class has one trait tree that
-- holds its three Classic trees side by side (four columns each, a wider gap between the trees). Read:
--   own player: the active trait config, else the Classic talent tabs; kept 2 s (tooltips refill often)
--   another player: only from inspect data (Modules/Units/Inspect.lua)
-- A count over what the unit's level allows (one point per level from 10, at most 51) is wrong data and
-- never shown; some clients answer an inspect with the player's own talents: a tree of our own class's
-- set when the unit has another class, or our own three numbers for a unit of our class, are not taken.
-- When nothing can be read, a guess may be shown, always marked "(guess)" and never kept as an answer:
--   * a buff only the unit's own talent gives it (cast by itself; party auras need the unit as their caster)
--   * role and gear (gear only with inspect data). Classic rules: no class has a default tree, stances,
--     forms and other spells every player of the class has never count, shields do not make a paladin a
--     protection paladin, every hunter has a pet.
local _, ns = ...
local type, pairs, ipairs, tonumber, tostring, select, pcall = type, pairs, ipairs, tonumber, tostring, select, pcall
local format, floor, max, min = string.format, math.floor, math.max, math.min
local Kit = ns.Kit
local compat = ns.compat
local addon = _G.EzWoW_Tooltip
local U = ns.Units
local Inspect = ns.UnitInspect

local Talents = ns.UnitTalents or {}
ns.UnitTalents = Talents
Talents.serial = 0

local MAX_POINTS = 51
local OWN_TTL = 2

-- the three trees of each class, left to right as in the trait tree
local CLASS_TREES = {
    WARRIOR = {
        icons = { 132355, 132347, 132341 },
        koKR = { "무기", "분노", "방어" }, enUS = { "Arms", "Fury", "Protection" },
        deDE = { "Waffen", "Furor", "Schutz" }, frFR = { "Armes", "Fureur", "Protection" },
        esES = { "Armas", "Furia", "Protección" }, ruRU = { "Оружие", "Неистовство", "Защита" },
        zhCN = { "武器", "狂怒", "防护" }, zhTW = { "武器", "狂怒", "防護" },
    },
    PALADIN = {
        icons = { 135920, 135893, 135873 },
        koKR = { "신성", "보호", "징벌" }, enUS = { "Holy", "Protection", "Retribution" },
        deDE = { "Heilig", "Schutz", "Vergeltung" }, frFR = { "Sacré", "Protection", "Vindicte" },
        esES = { "Sagrado", "Protección", "Reprensión" }, ruRU = { "Свет", "Защита", "Воздаяние" },
        zhCN = { "神圣", "防护", "惩戒" }, zhTW = { "神聖", "防護", "懲戒" },
    },
    HUNTER = {
        icons = { 132164, 132222, 132215 },
        koKR = { "야수", "사격", "생존" }, enUS = { "Beast Mastery", "Marksmanship", "Survival" },
        deDE = { "Tierherrschaft", "Treffsicherheit", "Überleben" }, frFR = { "Maîtrise des bêtes", "Précision", "Survie" },
        esES = { "Bestias", "Puntería", "Supervivencia" }, ruRU = { "Повелитель зверей", "Стрельба", "Выживание" },
        zhCN = { "野兽控制", "射击", "生存" }, zhTW = { "野獸控制", "射擊", "生存" },
    },
    ROGUE = {
        icons = { 132292, 132090, 132320 },
        koKR = { "암살", "전투", "잠행" }, enUS = { "Assassination", "Combat", "Subtlety" },
        deDE = { "Meucheln", "Kampf", "Täuschung" }, frFR = { "Assassinat", "Combat", "Finesse" },
        esES = { "Asesinato", "Combate", "Sutileza" }, ruRU = { "Ликвидация", "Бой", "Скрытность" },
        zhCN = { "奇袭", "战斗", "敏锐" }, zhTW = { "刺殺", "戰鬥", "敏銳" },
    },
    PRIEST = {
        icons = { 135940, 135920, 136207 },
        koKR = { "수양", "신성", "암흑" }, enUS = { "Discipline", "Holy", "Shadow" },
        deDE = { "Disziplin", "Heilig", "Schatten" }, frFR = { "Discipline", "Sacré", "Ombre" },
        esES = { "Disciplina", "Sagrado", "Sombra" }, ruRU = { "Послушание", "Свет", "Тьма" },
        zhCN = { "戒律", "神圣", "暗影" }, zhTW = { "戒律", "神聖", "暗影" },
    },
    SHAMAN = {
        icons = { 136048, 136051, 136052 },
        koKR = { "정기", "고양", "복원" }, enUS = { "Elemental", "Enhancement", "Restoration" },
        deDE = { "Elementar", "Verstärkung", "Wiederherstellung" }, frFR = { "Élémentaire", "Amélioration", "Restauration" },
        esES = { "Elemental", "Mejora", "Restauración" }, ruRU = { "Стихии", "Совершенствование", "Исцеление" },
        zhCN = { "元素", "增强", "恢复" }, zhTW = { "元素", "增強", "恢復" },
    },
    MAGE = {
        icons = { 135932, 135810, 135846 },
        koKR = { "비전", "화염", "냉기" }, enUS = { "Arcane", "Fire", "Frost" },
        deDE = { "Arkan", "Feuer", "Frost" }, frFR = { "Arcanes", "Feu", "Givre" },
        esES = { "Arcano", "Fuego", "Escarcha" }, ruRU = { "Тайная магия", "Огонь", "Лед" },
        zhCN = { "奥术", "火焰", "冰霜" }, zhTW = { "秘法", "火焰", "冰霜" },
    },
    WARLOCK = {
        icons = { 136145, 136172, 136186 },
        koKR = { "고통", "악마", "파괴" }, enUS = { "Affliction", "Demonology", "Destruction" },
        deDE = { "Gebrechen", "Dämonologie", "Zerstörung" }, frFR = { "Affliction", "Démonologie", "Destruction" },
        esES = { "Aflicción", "Demonología", "Destrucción" }, ruRU = { "Колдовство", "Демонология", "Разрушение" },
        zhCN = { "痛苦", "恶魔学识", "毁灭" }, zhTW = { "痛苦", "惡魔學識", "毀滅" },
    },
    DRUID = {
        icons = { 136096, 132276, 136041 },
        koKR = { "조화", "야성", "회복" }, enUS = { "Balance", "Feral", "Restoration" },
        deDE = { "Gleichgewicht", "Wildheit", "Wiederherstellung" }, frFR = { "Équilibre", "Farouche", "Restauration" },
        esES = { "Equilibrio", "Feral", "Restauración" }, ruRU = { "Баланс", "Сила зверя", "Исцеление" },
        zhCN = { "平衡", "野性", "恢复" }, zhTW = { "平衡", "野性", "恢復" },
    },
}
Talents.CLASS_TREES = CLASS_TREES

-- Buffs a player has only through a talent of its own (Classic spell IDs; tree 1 / 2 / 3). party = the buff
-- can come from someone else too (a party aura, a buff cast on others): it counts only with the unit itself
-- as its caster. Not here: stances, forms, Righteous Fury and other spells every player of the class learns,
-- pet buffs, and spells of later expansions.
local TALENT_BUFFS = {
    PRIEST = { [15473] = { 3 }, [14751] = { 1 }, [10060] = { 1, party = true } },       -- Shadowform, Inner Focus, Power Infusion
    DRUID = { [24858] = { 1 }, [17116] = { 3 } },                                         -- Moonkin Form, Nature's Swiftness
    HUNTER = { [19506] = { 2, party = true }, [20905] = { 2, party = true }, [20906] = { 2, party = true }, -- Trueshot Aura
               [19263] = { 3 } },                                                         -- Deterrence
    PALADIN = { [20375] = { 3 }, [20915] = { 3 }, [20918] = { 3 }, [20919] = { 3 }, [20920] = { 3 }, -- Seal of Command
                [20218] = { 3, party = true },                                            -- Sanctity Aura
                [20925] = { 2 }, [20927] = { 2 }, [20928] = { 2 },                        -- Holy Shield
                [20216] = { 1 } },                                                        -- Divine Favor
    MAGE = { [11426] = { 3 }, [13031] = { 3 }, [13032] = { 3 }, [13033] = { 3 },          -- Ice Barrier
             [11129] = { 2 }, [12042] = { 1 }, [12043] = { 1 } },                         -- Combustion, Arcane Power, Presence of Mind
    WARLOCK = { [19028] = { 2, party = true }, [25228] = { 2, party = true },             -- Soul Link
                [18288] = { 1 }, [17941] = { 1 } },                                       -- Amplify Curse, Shadow Trance
    WARRIOR = { [12292] = { 2 }, [12328] = { 1 } },                                       -- Death Wish, Sweeping Strikes
    SHAMAN = { [16166] = { 1 }, [16188] = { 3 },                                          -- Elemental Mastery, Nature's Swiftness
               [16257] = { 2 }, [16277] = { 2 }, [16278] = { 2 }, [16279] = { 2 }, [16280] = { 2 } }, -- Flurry
    ROGUE = { [13750] = { 2 }, [13877] = { 2 }, [14177] = { 1 }, [14278] = { 3 } },       -- Adrenaline Rush, Blade Flurry, Cold Blood, Ghostly Strike
}
Talents.TALENT_BUFFS = TALENT_BUFFS

-----------------------------------------------------------------------------
-- Texts
-----------------------------------------------------------------------------
local function lang()
    local pref = addon.db and addon.db.general and addon.db.general.language or "auto"
    if pref == "auto" or type(pref) ~= "string" then pref = U.Str(GetLocale) or "enUS" end
    if pref == "esMX" then pref = "esES" end
    return pref
end

function Talents.TreeInfo(class, idx)
    local info = class and CLASS_TREES[class]
    if not info then return nil, nil end
    local names = info[lang()] or info.enUS
    return names[idx], info.icons[idx]
end

local function icon(tex)
    if not tex then return "" end
    return format("|T%s:14:14:0:0:64:64:4:60:4:60|t ", tostring(tex))
end

-- (the options window's words, set at load: Talent / NoTalent)
local function label()
    return addon.L and addon.L.Talent or "Talent"
end

-- the tree with the most points (ties: the left one; the right one only when it has more than both)
function Talents.Primary(a, b, c)
    if b > a and b >= c then return 2 end
    if c > a and c > b then return 3 end
    return 1
end

-- a read: { pts = { a, b, c }, names = {...} or nil, icons = {...} or nil } -> text
function Talents.Summary(rec, class)
    local a, b, c = rec.pts[1], rec.pts[2], rec.pts[3]
    if a + b + c <= 0 then
        local none = addon.L and addon.L.NoTalent or "-"
        return format("|cff8899A6%s (0/0/0)|r", none), nil
    end
    local p = Talents.Primary(a, b, c)
    local name, tex = Talents.TreeInfo(class, p)
    name = (rec.names and rec.names[p]) or name or ""
    tex = (rec.icons and rec.icons[p]) or tex
    return format("%s|cff%s%s|r |cffAEE26A(%d/%d/%d)|r", icon(tex), U.TEXT, name, a, b, c), name
end

function Talents.GuessText(class, tree)
    local name, tex = Talents.TreeInfo(class, tree)
    if not name then return nil end
    return format("%s|cff%s%s|r |cff%s(%s)|r", icon(tex), U.TEXT, name, U.DIM, U.EL("unitGuess"))
end

function Talents.Row(text)
    return U.Row(U.TAGS.talent, label(), text)
end

-----------------------------------------------------------------------------
-- Reading the talents
-----------------------------------------------------------------------------
function Talents.MaxPoints(unit)
    local level = unit and U.Num(UnitLevel, unit)
    if level and level > 0 then return max(0, min(MAX_POINTS, level - 9)) end
    return MAX_POINTS
end

local function plausible(total, unit)
    return total > 0 and total <= Talents.MaxPoints(unit)
end

-- the Classic talent tabs (clients without trait trees): pts, names, icons
function Talents.ReadTabs(isInspect)
    if type(GetNumTalentTabs) ~= "function" or type(GetTalentTabInfo) ~= "function" then return nil end
    local tabs = U.Num(GetNumTalentTabs, isInspect)
    if not tabs or tabs < 1 then return nil end
    local pts, names, icons = { 0, 0, 0 }, {}, {}
    for tab = 1, min(tabs, 3) do
        local ok, a1, a2, a3, a4, a5 = pcall(GetTalentTabInfo, tab, isInspect)
        if ok and a1 ~= nil and not compat.anysecret(a1, a2, a3, a4, a5) then
            local name, tex, spent
            if type(a1) == "number" then
                name, tex, spent = a2, a4, tonumber(a5) or 0
            else
                name, tex, spent = a1, a2, tonumber(a3) or 0
            end
            if spent == 0 and type(GetNumTalents) == "function" and type(GetTalentInfo) == "function" then
                local n = U.Num(GetNumTalents, tab, isInspect) or 0
                for i = 1, n do
                    local okI, r1, _, _, _, r5 = pcall(GetTalentInfo, tab, i, isInspect)
                    if okI then
                        if type(r1) == "table" then
                            spent = spent + (Kit.Num(U.Field(r1, "rank")) or 0)
                        else
                            spent = spent + (Kit.Num(r5) or 0)
                        end
                    end
                end
            end
            pts[tab] = spent
            names[tab] = (type(name) == "string" and name ~= "") and name or nil
            icons[tab] = tex
        end
    end
    return pts, names, icons
end

local function rankSpent(configID, nodeID, info, isInspect)
    if Kit.Bool(info.isVisible) ~= true then return 0 end
    local enum = Enum and Enum.TraitNodeType
    if enum and info.type == enum.SubTreeSelection then return 0 end
    if Kit.Bool(info.isFree) then return 0 end
    local bought = Kit.Num(info.ranksPurchased)
    if bought then return max(0, bought) end
    local rank = 0
    local committed = info.entryIDsWithCommittedRanks
    if type(committed) == "table" and committed[1] ~= nil then
        rank = Kit.Num(info.activeRank) or Kit.Num(info.currentRank) or 0
    elseif isInspect then
        rank = Kit.Num(info.currentRank) or Kit.Num(info.activeRank)
            or (type(info.activeEntry) == "table" and Kit.Num(info.activeEntry.rank)) or 0
    end
    if rank > 0 and C_Traits.GetNodeCost then
        local ok, costs = pcall(C_Traits.GetNodeCost, configID, nodeID)
        if ok and type(costs) == "table" and costs[1] == nil then return 0 end
    end
    return rank
end

-- column positions -> the two splits between the three trees (the wide gaps between them)
function Talents.Splits(xs)
    if #xs < 3 then
        local lo, hi = xs[1], xs[#xs]
        local span = max(1, hi - lo)
        return lo + span / 3, lo + 2 * span / 3
    end
    local gaps, sorted = {}, {}
    for i = 1, #xs - 1 do
        gaps[i] = xs[i + 1] - xs[i]
        sorted[i] = gaps[i]
    end
    table.sort(sorted)
    local typical = sorted[max(1, floor((#sorted + 1) / 2))]
    local splits = {}
    if typical and typical > 0 then
        for i = 1, #gaps do
            if gaps[i] >= typical * 2.5 then
                splits[#splits + 1] = xs[i]
                if #splits == 2 then break end
            end
        end
    end
    if #splits == 2 then return splits[1], splits[2] end
    return xs[max(1, floor(#xs / 3))], xs[max(2, floor(2 * #xs / 3))]
end

local function treePoints(configID, treeID, isInspect)
    local ok, nodes = pcall(C_Traits.GetTreeNodes, treeID)
    if not ok or type(nodes) ~= "table" or nodes[1] == nil then return nil end
    local list, seen, xs = {}, {}, {}
    for _, nodeID in ipairs(nodes) do
        local okI, info = pcall(C_Traits.GetNodeInfo, configID, nodeID)
        if okI and type(info) == "table" and Kit.Bool(info.isVisible) == true and not info.subTreeID then
            local x = Kit.Num(info.posX) or 0
            if x > 0 then
                list[#list + 1] = { x = x, spent = rankSpent(configID, nodeID, info, isInspect) }
                if not seen[x] then
                    seen[x] = true
                    xs[#xs + 1] = x
                end
            end
        end
    end
    if not list[1] then return nil end
    table.sort(xs)
    local s1, s2 = Talents.Splits(xs)
    local pts = { 0, 0, 0 }
    for _, node in ipairs(list) do
        local t = (node.x <= s1 and 1) or (node.x <= s2 and 2) or 3
        pts[t] = pts[t] + node.spent
    end
    return pts, #list
end

-- one trait config -> pts and the trees it holds (the class tree is the largest)
function Talents.ReadConfig(configID, isInspect)
    if not configID or type(C_Traits) ~= "table" or type(C_Traits.GetConfigInfo) ~= "function" then return nil end
    local ok, info = pcall(C_Traits.GetConfigInfo, configID)
    local trees = ok and type(info) == "table" and info.treeIDs
    if type(trees) ~= "table" or trees[1] == nil then return nil end
    local best, bestN = nil, 0
    for _, treeID in ipairs(trees) do
        local pts, n = treePoints(configID, treeID, isInspect)
        if pts and n > bestN then best, bestN = pts, n end
    end
    if not best then return nil end
    local key = {}
    for i, t in ipairs(trees) do key[i] = tostring(t) end
    return best, table.concat(key, ",")
end

local function ownConfigID()
    if type(C_ClassTalents) ~= "table" then return nil end
    return U.Num(C_ClassTalents.GetActiveConfigID)
end

local function hasTraits()
    return type(C_Traits) == "table" and C_Traits.GetConfigInfo and C_Traits.GetTreeNodes and C_Traits.GetNodeInfo
end

-- the own player's talents, read fresh: { pts, names, icons } or nil
function Talents.ReadOwn()
    if hasTraits() then
        local pts = Talents.ReadConfig(ownConfigID(), false)
        if pts and pts[1] + pts[2] + pts[3] <= Talents.MaxPoints("player") then return { pts = pts } end
    end
    local pts, names, icons = Talents.ReadTabs(false)
    if pts and pts[1] + pts[2] + pts[3] <= Talents.MaxPoints("player") then
        return { pts = pts, names = names, icons = icons }
    end
    return nil
end

local own = { at = -100, rec = nil }
function Talents.Own()
    local now = U.Now()
    if now - own.at >= OWN_TTL then
        own.at, own.rec = now, Talents.ReadOwn()
    end
    return own.rec
end

-- another player's talents from the inspect data the client holds now: { pts, names, icons } or nil
function Talents.ReadInspect(unit, class)
    local _, ownClass = U.ClassOf("player")
    local mine = Talents.Own()
    local function ownBack(pts)
        -- (the client answered with our own talents)
        return class == ownClass and mine ~= nil and mine.pts[1] == pts[1] and mine.pts[2] == pts[2] and mine.pts[3] == pts[3]
    end
    if hasTraits() then
        local ownID = ownConfigID()
        local _, ownTrees = Talents.ReadConfig(ownID, false)
        local tc = Constants and Constants.TraitConsts
        local candidates = { (tc and tc.INSPECT_TRAIT_CONFIG_ID) or -1 }
        if type(C_ClassTalents) == "table" then
            local id = U.Num(C_ClassTalents.GetInspectConfigID)
            if id then candidates[#candidates + 1] = id end
        end
        local tried = {}
        for _, id in ipairs(candidates) do
            if not tried[id] and id ~= ownID then
                tried[id] = true
                local pts, trees = Talents.ReadConfig(id, true)
                if pts and plausible(pts[1] + pts[2] + pts[3], unit) and not ownBack(pts)
                    and not (class ~= ownClass and trees ~= nil and trees == ownTrees) then
                    return { pts = pts }
                end
            end
        end
    end
    local pts, names, icons = Talents.ReadTabs(true)
    if pts and plausible(pts[1] + pts[2] + pts[3], unit) and not ownBack(pts) then
        if class ~= ownClass then
            local _, ownNames = Talents.ReadTabs(false)
            if ownNames and names[1] and ownNames[1] == names[1] and ownNames[2] == names[2] then return nil end
        end
        return { pts = pts, names = names, icons = icons }
    end
    return nil
end

-----------------------------------------------------------------------------
-- Guesses (shown with "(guess)", never kept)
-----------------------------------------------------------------------------
local function auraTree(unit, class)
    local list = TALENT_BUFFS[class]
    if not list or Kit.InCombat() then return nil end
    if type(C_UnitAuras) ~= "table" or type(C_UnitAuras.GetAuraDataByIndex) ~= "function" then return nil end
    if compat.AurasRestricted and compat.AurasRestricted() then return nil end
    for i = 1, 40 do
        local ok, aura = pcall(C_UnitAuras.GetAuraDataByIndex, unit, i, "HELPFUL")
        if not ok or type(aura) ~= "table" then break end
        local id = Kit.Num(U.Field(aura, "spellId"))
        local hit = id and list[id]
        if hit then
            local source = Kit.Str(U.Field(aura, "sourceUnit"))
            local own = source ~= nil and U.Bool(UnitIsUnit, source, unit) == true
            if own or (not hit.party and source == nil) then return hit[1] end
        end
    end
    return nil
end

local function itemOf(unit, slot)
    local id = U.Num(GetInventoryItemID, unit, slot)
    if id then return id end
    return U.Str(GetInventoryItemLink, unit, slot)
end

local function instant(item)
    if not item or type(compat.GetItemInfoInstant) ~= "function" then return nil end
    local ok, _, _, _, equipLoc, _, classID, subClassID = pcall(compat.GetItemInfoInstant, item)
    if not ok then return nil end
    return Kit.Str(equipLoc), Kit.Num(classID), Kit.Num(subClassID)
end

local ROGUE_COMBAT_WEAPONS = { [0] = true, [4] = true, [7] = true, [13] = true }   -- axe, mace, sword, fist (one hand)

-- role and gear -> tree (gear only while the client holds this player's inspect data)
function Talents.GearTree(unit, class, withGear)
    local role = U.Str(_G.UnitGroupRolesAssigned, unit)
    if role == "NONE" then role = nil end
    local mhLoc, mhClass, mhSub, ohLoc, ohClass
    if withGear then
        mhLoc, mhClass, mhSub = instant(itemOf(unit, 16))
        ohLoc, ohClass = instant(itemOf(unit, 17))
    end
    local twoHand = mhLoc == "INVTYPE_2HWEAPON"
    local shield = ohLoc == "INVTYPE_SHIELD"
    local offWeapon = ohClass == 2 or ohLoc == "INVTYPE_WEAPON" or ohLoc == "INVTYPE_WEAPONOFFHAND"
    if class == "WARRIOR" then
        if role == "TANK" or shield then return 3 end
        if offWeapon then return 2 end
        if twoHand then return 1 end
    elseif class == "PALADIN" then
        if role == "HEALER" then return 1 end
        if role == "TANK" then return 2 end
        if twoHand then return 3 end
    elseif class == "ROGUE" then
        if mhClass == 2 and mhSub and ROGUE_COMBAT_WEAPONS[mhSub] then return 2 end
    elseif class == "PRIEST" then
        if role == "DAMAGER" then return 3 end
        if role == "HEALER" then return 2 end
    elseif class == "SHAMAN" then
        if twoHand then return 2 end
        if role == "HEALER" then return 3 end
        if role == "DAMAGER" then return 1 end
    elseif class == "DRUID" then
        if role == "TANK" then return 2 end
        if role == "HEALER" then return 3 end
    end
    -- (HUNTER, MAGE, WARLOCK: nothing in their gear or role tells a tree)
    return nil
end

function Talents.Guess(unit, class, withGear)
    if not class or not CLASS_TREES[class] then return nil end
    return auraTree(unit, class) or Talents.GearTree(unit, class, withGear)
end

-----------------------------------------------------------------------------
-- Item level and gear score
-----------------------------------------------------------------------------
local EQUIP_SLOTS = { 1, 2, 3, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18 }   -- (no shirt, no tabard)

local function levelOf(link)
    local lvl
    if C_Item and C_Item.GetDetailedItemLevelInfo then lvl = U.Num(C_Item.GetDetailedItemLevelInfo, link) end
    if not lvl and compat.GetItemInfo then
        local ok, _, _, _, l = pcall(compat.GetItemInfo, link)
        lvl = ok and Kit.Num(l) or nil
    end
    return lvl
end

-- the mean item level of what a unit wears (one decimal), or nil
function Talents.ItemLevel(unit)
    local total, n = 0, 0
    for _, slot in ipairs(EQUIP_SLOTS) do
        local link = U.Str(GetInventoryItemLink, unit, slot)
        local lvl = link and levelOf(link)
        if lvl and lvl > 0 then
            total, n = total + lvl, n + 1
        end
    end
    if n > 0 then return floor(total / n * 10 + 0.5) / 10 end
    return nil
end

local SLOT_WEIGHT = {
    [1] = 1.0, [3] = 0.75, [5] = 1.0, [7] = 1.0, [6] = 0.75, [8] = 0.75, [10] = 0.75,
    [2] = 0.55, [9] = 0.55, [11] = 0.55, [12] = 0.55, [13] = 0.55, [14] = 0.55, [15] = 0.55,
    [16] = 1.0, [17] = 1.0, [18] = 0.35,
}
local QUALITY_FACTOR = { [0] = 0.4, [1] = 0.6, [2] = 0.85, [3] = 1.0, [4] = 1.15, [5] = 1.3, [6] = 1.3, [7] = 1.0 }
local SCORE_TIERS = { { 400, "9d9d9d" }, { 700, "ffffff" }, { 950, "1eff00" }, { 1150, "0070dd" }, { 1400, "a335ee" } }
local MIN_SLOTS_FOR_OTHERS = 8

-- -> score, or nil and true while an item's data is still loading
function addon:CalculateUnitAverageItemLevel(unit)
    local isSelf = U.Bool(UnitIsUnit, unit, "player") == true
    local total, slots, waiting = 0, 0, false
    local twoHand, offHand = false, false
    local entries = {}
    for slot, weight in pairs(SLOT_WEIGHT) do
        local link = U.Str(GetInventoryItemLink, unit, slot)
        if link then
            local ok, _, _, quality, _, _, _, _, _, equipLoc = pcall(compat.GetItemInfo, link)
            quality = ok and Kit.Num(quality) or nil
            local lvl = levelOf(link)
            if not quality or not lvl then
                waiting = true
            else
                entries[slot] = { weight = weight, level = lvl, quality = quality }
                if slot == 16 and Kit.Str(equipLoc) == "INVTYPE_2HWEAPON" then twoHand = true end
                if slot == 17 then offHand = true end
            end
        end
    end
    for slot, e in pairs(entries) do
        local weight = e.weight
        if slot == 16 and twoHand and not offHand then weight = 2.0 end
        total = total + weight * e.level * (QUALITY_FACTOR[e.quality] or 1)
        slots = slots + 1
    end
    if waiting then return nil, true end
    if slots == 0 or (not isSelf and slots < MIN_SLOTS_FOR_OTHERS) then return nil end
    return floor(total + 0.5)
end

function addon:GetGearRatingColorHex(score)
    score = tonumber(score) or 0
    for _, tier in ipairs(SCORE_TIERS) do
        if score < tier[1] then return tier[2] end
    end
    return "ff8000"
end

local function showScore()
    local c = U.Cfg(true)
    return c == nil or c.showGearRating ~= false
end

function Talents.IlvlText(ilvl, score)
    local value = format("|cff%s%.1f|r", U.TEXT, ilvl)
    if score and score > 0 and showScore() then
        value = value .. format("|cff%s(%d)|r", addon:GetGearRatingColorHex(score), score)
    end
    return value
end

-- (name kept: the item side converts the game's own item level rows with it)
function addon:FormatPlayerIlvlAndGearRating(unit, ilvl)
    ilvl = tonumber(ilvl)
    if not ilvl or ilvl <= 0 then return nil end
    local score = unit and showScore() and self:CalculateUnitAverageItemLevel(unit) or nil
    return U.TAGS.ilvl .. "|cff" .. U.MUTED .. U.EL("ilvl") .. ":|r " .. Talents.IlvlText(ilvl, score)
end

function Talents.OwnIlvl()
    local ilvl = Talents.ItemLevel("player")
    if not ilvl and type(GetAverageItemLevel) == "function" then
        local ok, _, equipped = pcall(GetAverageItemLevel)
        equipped = ok and Kit.Num(equipped) or nil
        if equipped and equipped > 0 then ilvl = floor(equipped * 10 + 0.5) / 10 end
    end
    return ilvl
end

-- what Modules/Units/Inspect.lua keeps of an answer: talents, item level, gear score, items still loading
Inspect.reader = function(unit, guid)
    local _, class = U.ClassOf(unit)
    local talent = Talents.ReadInspect(unit, class)
    local ilvl = Talents.ItemLevel(unit)
    if not ilvl and C_PaperDollInfo and C_PaperDollInfo.GetInspectItemLevel then
        local v = U.Num(C_PaperDollInfo.GetInspectItemLevel, unit)
        if v and v > 0 then ilvl = floor(v * 10 + 0.5) / 10 end
    end
    local score, waiting = addon:CalculateUnitAverageItemLevel(unit)
    return talent, ilvl, score, waiting
end

-----------------------------------------------------------------------------
-- The rows
-----------------------------------------------------------------------------
local PENDING = addon.Provider and addon.Provider.PENDING

local function shownPlayer(ctx)
    if ctx.tip ~= GameTooltip then return nil end
    local unit, isPlayer = U.Ready(ctx)
    if not unit or not isPlayer then return nil end
    return unit
end

function Talents.Rows(ctx)
    local unit = shownPlayer(ctx)
    if not unit then return nil end
    local _, class = U.ClassOf(unit)
    if not class then return nil end
    if U.IsSelf(unit, ctx.guid) then
        local rec = Talents.Own()
        if rec then return { Talents.Row((Talents.Summary(rec, class))) } end
        local tree = Talents.Guess(unit, class, true)
        local text = tree and Talents.GuessText(class, tree)
        return text and { Talents.Row(text) } or nil
    end
    local state = Inspect.Want(ctx.guid, unit)
    local data = Inspect.Data(ctx.guid)
    if data and data.talent then return { Talents.Row((Talents.Summary(data.talent, class))) } end
    if state == "waiting" then return PENDING end
    local tree = Talents.Guess(unit, class, Inspect.Holds(ctx.guid))
    local text = tree and Talents.GuessText(class, tree)
    if text then return { Talents.Row(text) } end
    -- (waits for the end of combat: the place is kept and filled then)
    if state == "deferred" then return PENDING end
    -- (asked and no answer, or an answer that could not be used: a dim "-" in its place)
    if state == "gaveup" or state == "ready" then return { Talents.Row("|cff" .. U.DIM .. "-|r") } end
    return nil
end

local function ilvlRow(value)
    return U.Row(U.TAGS.ilvl, U.EL("ilvl"), value)
end

function Talents.IlvlRows(ctx)
    local unit = shownPlayer(ctx)
    if not unit then return nil end
    if U.IsSelf(unit, ctx.guid) then
        local ilvl = Talents.OwnIlvl()
        if not ilvl then return nil end
        local score = showScore() and addon:CalculateUnitAverageItemLevel("player") or nil
        return { ilvlRow(Talents.IlvlText(ilvl, score)) }
    end
    local state = Inspect.Want(ctx.guid, unit)
    local data = Inspect.Data(ctx.guid)
    if data and data.ilvl then return { ilvlRow(Talents.IlvlText(data.ilvl, data.score)) } end
    if state == "waiting" or state == "deferred" then return PENDING end
    if state == "gaveup" or state == "ready" then return { ilvlRow("|cff" .. U.DIM .. "-|r") } end
    return nil
end

local function version()
    return U.Version() .. ":" .. tostring(Inspect.serial) .. ":" .. tostring(Talents.serial)
end

-- The room the loading rows keep for their answer (2026-12-03 dev check: a player's tooltip got 102 px wider
-- when the inspect answer filled "..." in, 351x145 -> 453x161): the widest filled text this player can get,
-- the longest tree name of the class with two-digit points, and an item level with a gear rating. The block
-- measures it with its own font (Core/Block.lua: a placeholder's second answer).
function Talents.ReserveText(ctx)
    local unit = ctx and U.Token(ctx)
    local _, class = U.ClassOf(unit)
    local widest, tex
    for i = 1, 3 do
        local name, t = Talents.TreeInfo(class, i)
        if type(name) == "string" and (not widest or #name > #widest) then widest, tex = name, t end
    end
    if not widest then widest, tex = "WWWWWWWW", nil end
    return Talents.Row(format("%s|cff%s%s|r |cffAEE26A(00/00/00)|r", icon(tex), U.TEXT, widest)).text
end

function Talents.IlvlReserve()
    local value = format("|cff%s%.1f|r", U.TEXT, 88.8)
    if showScore() then value = value .. format("|cff%s(%d)|r", U.TEXT, 888) end
    return ilvlRow(value).text
end

U.Provide({
    key = "talent", kinds = "unit", slot = "talent", budgetMs = 8,
    enabled = function() return U.On(true, "showTalent") end,
    has = function() return 1 end,
    placeholder = function(ctx) return Talents.Row("|cff" .. U.DIM .. "...|r").text, Talents.ReserveText(ctx) end,
    version = version,
    rows = Talents.Rows,
})

U.Provide({
    key = "ilvl", kinds = "unit", slot = "ilvl", budgetMs = 4,
    enabled = function() return U.On(true, "showItemLevel") end,
    has = function() return 1 end,
    placeholder = function() return ilvlRow("|cff" .. U.DIM .. U.EL("zcLoading") .. "|r").text, Talents.IlvlReserve() end,
    version = version,
    rows = Talents.IlvlRows,
})

-- For other EzWoW addons (EzWoW - Group Finder): the name of the player's main talent tree, or nil when no
-- points are spent or the tree can't be read.
function addon.GetPlayerTalentTreeName()
    local rec = Talents.Own()
    if not rec then return nil end
    local a, b, c = rec.pts[1], rec.pts[2], rec.pts[3]
    if a + b + c <= 0 then return nil end
    local _, class = U.ClassOf("player")
    local _, name = Talents.Summary(rec, class)
    if name == "" then return nil end
    return name
end

-- the player's talents changed: read again
local function ownChanged()
    own.at = -100
    Talents.serial = Talents.serial + 1
end
for _, ev in ipairs({ "PLAYER_TALENT_UPDATE", "PLAYER_SPECIALIZATION_CHANGED", "TRAIT_CONFIG_UPDATED",
    "ACTIVE_COMBAT_CONFIG_CHANGED", "PLAYER_LEVEL_UP", "CHARACTER_POINTS_CHANGED" }) do
    Kit.On(Talents, ev, ownChanged)
end
