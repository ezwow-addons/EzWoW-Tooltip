--===========================================================================
-- EzWoW - Tooltip
-- Modules/SourceAndCollection.lua : what the item rows show, worked out from tables made beforehand
--===========================================================================
-- The item rows are drawn by row providers (Modules/ItemAndQuestExtras.lua, Core/Providers.lua). This file
-- holds what they read; nothing here adds a tooltip row, shows a tooltip or builds an index inside a fill.
-- * Names (NPC, object, quest, item, profession, place, faction): the name tables and the client's plain
--   getters. A name nobody has is looked up in the background (the game's hyperlink data, a few per frame)
--   and shows "loading" in its place until then; a failed look-up is remembered and tried again after 60 s.
--   Never a hidden tooltip.
-- * Indexes made in the background (Kit.Job: 3 ms a frame, 1 ms in combat): recipe spell -> its scroll
--   items, Korean title -> English title, Map Finder's English names, quests that give an item (shared
--   records). Made again when the table they come from changes.
-- * Collection state of an item (mount, toy, pet, recipe, appearance, owned), kept per item until something
--   it depends on changes (a learned recipe, bags, a new mount ...).
-- * Source texts (Data/SourceDB.lua records, shared records, the game's appearance source).
-- * Dungeon collection counts, counted in the background (the last count stays while a new one runs).
-- * The shared records' shop and drop lines: asked once per item and Shift state until the records change.
-- Each kind of data has a version; the row providers that read it are bumped when it changes, so their rows
-- are worked out again and filled in where they are.
-- The Resolve* / Check* / Is* exports serve the unit rows (Modules/Units/) and other EzWoW addons.
local _, ns = ...
local type, pairs, ipairs, tonumber, tostring, select, pcall, next = type, pairs, ipairs, tonumber, tostring, select, pcall, next
local format, concat, floor = string.format, table.concat, math.floor
local Kit = ns.Kit
local DropSourceInspector = ns.DropSourceInspector or {}
ns.DropSourceInspector = DropSourceInspector
local EventDispatcher = ns.events
local addon = EzWoW_Tooltip
local compat = ns.compat
local issecret = compat.issecret
local nosecret = compat.nosecret

local function EL(key) return addon.EL(key) end
local function activeLocale() return addon.GetActiveLocale() end
local function clientLocale()
    local ok, code = pcall(GetLocale)
    code = ok and nosecret(code) or nil
    if code == "enGB" then return "enUS" end
    if code == "esMX" then return "esES" end
    return code or "enUS"
end
local function now()
    local ok, t = pcall(GetTime)
    return ok and Kit.Num(t) or 0
end

-- the muted "loading" text a name or a row shows until its data comes (filled in where it is)
function DropSourceInspector.loadingText()
    return "|cff8398A6" .. EL("zcLoading") .. "|r"
end
local LOADING = DropSourceInspector.loadingText

function DropSourceInspector.cleanColors(text)
    if type(text) ~= "string" then return "" end
    return strtrim((text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")))
end

-- an item level row's label in any client language (the item level row reads the game's own row)
function DropSourceInspector.hasForeignIlvlLabel(plainLeft)
    if type(plainLeft) ~= "string" or plainLeft == "" then return false end
    local lower = string.lower(plainLeft)
    return plainLeft:find("아이템 레벨", 1, true)
        or lower:find("^item level")
        or lower:find("^gegenstandsstufe")
        or lower:find("^niveau d'objet")
        or lower:find("^nivel de objeto")
        or plainLeft:find("Уровень предмет", 1, true)
        or plainLeft:find("物品等级", 1, true)
        or plainLeft:find("物品等級", 1, true)
end

-----------------------------------------------------------------------------
-- Data versions: a row provider names what it reads (Items.Listen); a change bumps it (its rows are worked
-- out again and filled in place, once per frame)
-----------------------------------------------------------------------------
local Items = DropSourceInspector
-- (lines: a shared records' answer worked out in the background, DropSourceInspector.sharedItemLines)
Items.ver = Items.ver or { names = 0, items = 0, collect = 0, bags = 0, share = 0, zone = 0, index = 0, auction = 0, lines = 0 }
local listeners = {}

function Items.Listen(what, providerId)
    local list = listeners[what]
    if not list then
        list = {}
        listeners[what] = list
    end
    for _, id in ipairs(list) do if id == providerId then return end end
    list[#list + 1] = providerId
end

function Items.Bump(what)
    Items.ver[what] = (Items.ver[what] or 0) + 1
    local provider = addon.Provider
    if type(provider) ~= "table" or type(provider.Bump) ~= "function" then return end
    for _, id in ipairs(listeners[what] or {}) do provider.Bump(id) end
end

-- the same bump at most once per frame (bursts of bag and collection events)
local pendingBumps = {}
function Items.BumpSoon(what)
    if pendingBumps[what] then return end
    pendingBumps[what] = true
    Kit.Defer("EzWoW-Tooltip:bump:" .. what, function()
        pendingBumps[what] = nil
        Items.Bump(what)
    end)
end

-----------------------------------------------------------------------------
-- Names
-----------------------------------------------------------------------------
local mapNameCache = {}
local LIVE_RETRY = 60

local SKILL_TO_SPELL = {
    [129] = 3273, [164] = 2018, [165] = 2108, [171] = 2259, [182] = 2366, [185] = 2550, [186] = 2575,
    [197] = 3908, [202] = 4036, [333] = 7411, [356] = 7620, [393] = 8613, [633] = 1809,
    [9787] = 9787, [9788] = 9788, [10656] = 10656, [10658] = 10658, [10660] = 10660,
    [17039] = 17039, [17040] = 17040, [17041] = 17041, [20219] = 20219, [20222] = 20222,
}

local PROF_FALLBACK_KO = {
    [129] = "응급치료", [164] = "대장기술", [165] = "가죽세공", [171] = "연금술",
    [182] = "약초채집", [185] = "요리", [186] = "채광", [197] = "재봉술",
    [202] = "기계공학", [333] = "마법부여", [356] = "낚시", [393] = "무두질",
}

local PROF_FALLBACK_EN = {
    [129] = "First Aid", [164] = "Blacksmithing", [165] = "Leatherworking", [171] = "Alchemy",
    [182] = "Herbalism", [185] = "Cooking", [186] = "Mining", [197] = "Tailoring",
    [202] = "Engineering", [333] = "Enchanting", [356] = "Fishing", [393] = "Skinning",
}

local HOLIDAY_NAMES_KO = {
    [-37]  = "다크문 축제", [-559] = "어린이 주간", [-574] = "겨울맞이 축제", [-576] = "할로윈 축제",
    [-577] = "추수절", [-579] = "온누리에 사랑을", [-580] = "달의 축제", [-582] = "한여름 불꽃축제",
    [-583] = "귀족의 정원", [-588] = "가시덤불 골짜기 낚시왕 대회",
}

local HOLIDAY_NAMES_EN = {
    [-37]  = "Darkmoon Faire", [-559] = "Children's Week", [-574] = "Feast of Winter Veil",
    [-576] = "Hallow's End", [-577] = "Harvest Festival", [-579] = "Love is in the Air",
    [-580] = "Lunar Festival", [-582] = "Midsummer Fire Festival", [-583] = "Noblegarden",
    [-588] = "Stranglethorn Fishing Extravaganza",
}

local function plainName(v)
    local s = Kit.Str(v)
    if not s or s == "" then return nil end
    return s
end

-- a name table of this addon in the language asked for (only Korean and English exist)
local function tableName(base, id, lang)
    local ko, en = addon[base .. "_koKR"], addon[base .. "_enUS"]
    if lang == "koKR" then return type(ko) == "table" and plainName(ko[id]) or nil end
    if lang == "enUS" then return type(en) == "table" and plainName(en[id]) or nil end
    return nil
end
-- any language (the last resort): Korean on a Korean setting, else English
local function anyTableName(base, id)
    local ko, en = addon[base .. "_koKR"], addon[base .. "_enUS"]
    if activeLocale() == "koKR" and type(ko) == "table" and plainName(ko[id]) then return plainName(ko[id]) end
    return type(en) == "table" and plainName(en[id]) or nil
end

function DropSourceInspector.hasValidResolvedName(text)
    if type(text) ~= "string" or text == "" or text == UNKNOWN then return false end
    if text:find("Retrieving", 1, true) or text:find("불러오는", 1, true) or text:find("^NPC #") then return false end
    if RETRIEVING_ITEM_INFO and text == RETRIEVING_ITEM_INFO then return false end
    return true
end

-- live names: id -> name, or false (not known; tried again after LIVE_RETRY seconds)
local live = { npc = {}, quest = {} }
local liveRetry = { npc = {}, quest = {} }
-- Keep positive and negative results in the same bounded cache. Retrying an
-- expired name updates the existing slot. Eviction also clears its deadline.
local LIVE_LIMIT, LIVE_BACKLOG = 512, 256
local liveOrder = { npc = { cursor = 0 }, quest = { cursor = 0 } }
local function rememberLive(kind, id, value, retry)
    local values, deadlines, order = live[kind], liveRetry[kind], liveOrder[kind]
    if values[id] == nil then
        local i = order.cursor % LIVE_LIMIT + 1
        local old = order[i]
        if old then values[old], deadlines[old] = nil, nil end
        order.cursor, order[i] = i, id
    end
    values[id], deadlines[id] = value, retry
end
local liveQueue, liveQueued, head, count = {}, {}, 1, 0
local LIVE_JOB = "EzWoW-Tooltip:names"

local function liveLink(kind, id)
    if kind == "npc" then return format("unit:Creature-0-0-0-0-%d-0000000000", id) end
    return "quest:" .. id
end

function DropSourceInspector.resolveLive(kind, id)
    local info = _G.C_TooltipInfo
    if type(info) ~= "table" or type(info.GetHyperlink) ~= "function" then return nil end
    local ok, data = pcall(info.GetHyperlink, liveLink(kind, id))
    if not ok or type(data) ~= "table" or Kit.IsSecret(data) then return nil end
    local okLine, text = pcall(function() return data.lines[1].leftText end)
    text = okLine and plainName(text) or nil
    if DropSourceInspector.hasValidResolvedName(text) then return text end
    return nil
end

local function liveJob()
    local got = 0
    while count > 0 do
        local entry = liveQueue[head]
        liveQueue[head] = nil
        head, count = head % LIVE_BACKLOG + 1, count - 1
        local kind, id = entry[1], entry[2]
        liveQueued[kind .. id] = nil
        -- The quest log may have supplied a title while this was queued.
        if type(live[kind][id]) ~= "string" then
            local name = DropSourceInspector.resolveLive(kind, id)
            local retry
            if not name then retry = now() + LIVE_RETRY end
            rememberLive(kind, id, name or false, retry)
        end
        got = got + 1
        if got % 8 == 0 then Items.BumpSoon("names") end
        Kit.Pause()
    end
end

local function queueLive(kind, id)
    local key = kind .. id
    if liveQueued[key] then return true end
    local state = live[kind][id]
    if state == false and now() < (liveRetry[kind][id] or 0) then return false end
    if type(_G.C_TooltipInfo) ~= "table" or type(_G.C_TooltipInfo.GetHyperlink) ~= "function" then
        rememberLive(kind, id, false, now() + LIVE_RETRY)
        return false
    end
    -- A full queue will trigger a refresh as it drains. Never mark a skipped
    -- request as queued, so the next visible lookup can submit it again.
    if count == LIVE_BACKLOG then return false end
    liveQueued[key] = true
    liveQueue[(head + count - 1) % LIVE_BACKLOG + 1] = { kind, id }
    count = count + 1
    if not Kit.JobBusy(LIVE_JOB) then
        Kit.Job(LIVE_JOB, liveJob, { budget = 2, combatBudget = 1, done = function() Items.BumpSoon("names") end })
    end
    return true
end
DropSourceInspector.liveNames = live

-- NPC name: name, pending (true while a look-up for it is running)
function DropSourceInspector.npcName(npcID)
    npcID = Kit.Num(npcID)
    if not npcID or npcID <= 0 then return nil, false end
    local lang = activeLocale()
    local fromTable = tableName("NpcNameDB", npcID, lang)
    if fromTable then return fromTable, false end
    local seen = live.npc[npcID]
    if type(seen) == "string" then return seen, false end
    if queueLive("npc", npcID) then return nil, true end
    return anyTableName("NpcNameDB", npcID), false
end

-- Object names come only from the name tables: the Korean table on a Korean setting, the English one
-- otherwise (never Korean on another language). nil when the object has no known name.
function DropSourceInspector.determineObjectName(objID)
    objID = Kit.Num(objID)
    if not objID or objID <= 0 then return nil end
    local name = (activeLocale() == "koKR" and tableName("ObjectNameDB", objID, "koKR"))
        or tableName("ObjectNameDB", objID, "enUS")
    return name
end

-- quest title: title, pending
function DropSourceInspector.questName(questID)
    questID = Kit.Num(questID)
    if not questID or questID <= 0 then return nil, false end
    local seen = live.quest[questID]
    if type(seen) == "string" then return seen, false end
    local log = _G.C_QuestLog
    if type(log) == "table" and type(log.GetTitleForQuestID) == "function" then
        local ok, title = pcall(log.GetTitleForQuestID, questID)
        title = ok and plainName(title) or nil
        if title then
            rememberLive("quest", questID, title)
            return title, false
        end
    end
    if type(_G.QuestUtils_GetQuestName) == "function" then
        local ok, title = pcall(_G.QuestUtils_GetQuestName, questID)
        title = ok and plainName(title) or nil
        if title then
            rememberLive("quest", questID, title)
            return title, false
        end
    end
    local fromTable = tableName("QuestNameDB", questID, activeLocale())
    if fromTable then return fromTable, false end
    if queueLive("quest", questID) then return nil, true end
    return anyTableName("QuestNameDB", questID), false
end

-- item names (reagents, token rewards): the client's name, else the table's while the item loads (same
-- language only), else "loading" until it comes
local itemWaitOwner = {}
local function onItemReady() Items.BumpSoon("items") end
function DropSourceInspector.itemName(itemID)
    itemID = Kit.Num(itemID)
    if not itemID or itemID <= 0 then return nil, false end
    local info, state = Kit.Items.Get(itemID)
    if state == "ok" and info and info.name then return info.name, false end
    local lang = activeLocale()
    local fromTable = tableName("ReagentNameDB", itemID, lang)
    if state == "loading" then
        if fromTable and lang == clientLocale() then return fromTable, false end
        Kit.Items.OnReady(itemID, itemWaitOwner, onItemReady)
        return nil, true
    end
    return fromTable or anyTableName("ReagentNameDB", itemID), false
end

function DropSourceInspector.determineLocationName(locID)
    locID = Kit.Num(locID)
    if not locID or locID == 0 then return nil end
    local cached = mapNameCache[locID]
    if cached then return cached end
    local displayName, databaseFallback
    local mapAPI = _G.C_Map
    local function mapInfoName(id)
        if not (mapAPI and mapAPI.GetMapInfo) then return nil end
        local ok, info = pcall(mapAPI.GetMapInfo, id)
        return ok and type(info) == "table" and plainName(info.name) or nil
    end
    local function areaName(id)
        if not (mapAPI and mapAPI.GetAreaInfo) then return nil end
        local ok, name = pcall(mapAPI.GetAreaInfo, id)
        return ok and plainName(name) or nil
    end
    if locID < 0 then
        local instID = -locID
        local instEntry = addon.InstanceMapDB and addon.InstanceMapDB[instID]
        if type(_G.EJ_GetInstanceInfo) == "function" then
            local ok, name = pcall(_G.EJ_GetInstanceInfo, instID)
            displayName = ok and plainName(name) or nil
        end
        if not displayName and type(instEntry) == "table" then
            local mapID, areaID, koName, enName = instEntry[1], instEntry[2], instEntry[3], instEntry[4]
            if mapID and mapID > 0 then displayName = mapInfoName(mapID) end
            if not displayName and areaID and areaID > 0 then displayName = areaName(areaID) end
            if not displayName then
                local knownName = activeLocale() == "koKR" and koName or enName
                databaseFallback = plainName(knownName)
            end
        end
    else
        displayName = mapInfoName(locID) or areaName(locID)
    end
    if displayName then
        mapNameCache[locID] = displayName
        return displayName
    end
    return databaseFallback
end

local professionCache = {}
function DropSourceInspector.determineProfessionName(profID)
    profID = Kit.Num(profID)
    if not profID or profID <= 0 then return nil end
    local key = activeLocale() .. profID
    if professionCache[key] then return professionCache[key] end
    local spellID = SKILL_TO_SPELL[profID] or profID
    local name
    local spellAPI = _G.C_Spell
    if spellAPI and type(spellAPI.GetSpellName) == "function" then
        local ok, n = pcall(spellAPI.GetSpellName, spellID)
        name = ok and plainName(n) or nil
    end
    if not name and type(_G.GetSpellInfo) == "function" then
        local ok, n = pcall(_G.GetSpellInfo, spellID)
        name = ok and type(n) == "string" and plainName(n) or nil
    end
    if name then
        professionCache[key] = name
        return name
    end
    local fallbackNames = (activeLocale() == "koKR") and PROF_FALLBACK_KO or PROF_FALLBACK_EN
    return fallbackNames[profID] or PROF_FALLBACK_EN[profID] or format("Skill #%d", profID)
end

addon.FACTION_FALLBACK_KO = {
    [59] = "토륨 대장조합", [87] = "붉은해적단", [270] = "잔달라 부족",
    [509] = "아라소르 연맹", [510] = "포세이큰 파멸단", [529] = "은빛여명회",
    [576] = "나무구렁 요새", [609] = "세나리온 의회", [729] = "서리늑대 부족",
    [730] = "스톰파이크 경비대", [749] = "히드락시안 물의 군주",
    [889] = "전쟁노래 정찰대", [890] = "은빛날개 파수대",
    [909] = "다크문 유랑단", [910] = "노즈도르무 혈족",
}

local FACTION_FALLBACK_EN = {
    [59] = "Thorium Brotherhood", [87] = "Bloodsail Buccaneers", [270] = "Zandalar Tribe",
    [509] = "The League of Arathor", [510] = "The Defilers", [529] = "Argent Dawn",
    [576] = "Timbermaw Hold", [609] = "Cenarion Circle", [729] = "Frostwolf Clan",
    [730] = "Stormpike Guard", [749] = "Hydraxian Waterlords",
    [889] = "Warsong Outriders", [890] = "Silverwing Sentinels",
    [909] = "Darkmoon Faire", [910] = "Brood of Nozdormu",
}
local STANDING_FALLBACK = {
    koKR = { [5] = "우호적", [6] = "매우 우호적", [7] = "확고한 동맹", [8] = "확고한 동맹" },
    enUS = { [5] = "Friendly", [6] = "Honored", [7] = "Revered", [8] = "Exalted" },
}

function DropSourceInspector.determineFactionAndStanding(factionID, standingID)
    local facName
    local rep = _G.C_Reputation
    if rep and type(rep.GetFactionDataByID) == "function" then
        local ok, data = pcall(rep.GetFactionDataByID, factionID)
        facName = ok and type(data) == "table" and plainName(data.name) or nil
    elseif type(_G.GetFactionInfoByID) == "function" then
        local ok, name = pcall(_G.GetFactionInfoByID, factionID)
        facName = ok and plainName(name) or nil
    end
    if not facName then
        facName = (activeLocale() == "koKR" and addon.FACTION_FALLBACK_KO[factionID])
            or FACTION_FALLBACK_EN[factionID] or format("Faction #%d", factionID)
    end
    local standLabel = (standingID and standingID > 0 and plainName(_G["FACTION_STANDING_LABEL" .. standingID])) or nil
    if not standLabel then
        local labels = STANDING_FALLBACK[activeLocale()] or STANDING_FALLBACK.enUS
        standLabel = standingID and labels[standingID] or nil
    end
    return facName, standLabel
end

function DropSourceInspector.hasQuestCompleted(questID)
    questID = Kit.Num(questID)
    if not questID or questID <= 0 then return false end
    local log = _G.C_QuestLog
    local fn = (log and log.IsQuestFlaggedCompleted) or _G.IsQuestFlaggedCompleted
    if type(fn) ~= "function" then return false end
    local ok, done = pcall(fn, questID)
    return ok and Kit.Bool(done) == true
end

function DropSourceInspector.hasRecipeSpellLearned(spellID)
    spellID = Kit.Num(spellID)
    if not spellID or spellID <= 0 then return false end
    for _, fn in ipairs({ (_G.IsPlayerSpell or false), (_G.IsSpellKnown or false),
                          (_G.C_SpellBook and _G.C_SpellBook.IsSpellKnown or false) }) do
        if type(fn) == "function" then
            local ok, known = pcall(fn, spellID)
            if ok and Kit.Bool(known) == true then return true end
        end
    end
    local trade = _G.C_TradeSkillUI
    if trade and type(trade.GetRecipeInfo) == "function" then
        local ok, info = pcall(trade.GetRecipeInfo, spellID)
        if ok and type(info) == "table" and Kit.Bool(info.learned) == true then return true end
    end
    return false
end

-----------------------------------------------------------------------------
-- Indexes made in the background (never in a fill). Each has the table it came from; another table (the
-- shared data addon put its own in place, Map Finder replaced its data) makes it again.
-----------------------------------------------------------------------------
Items.index = Items.index or {}
local index = Items.index
local building = {}

local function pause() Kit.Pause() end

local SMALL_WORDS = { a = true, an = true, the = true, of = true, ["in"] = true, on = true, to = true, ["for"] = true,
                      ["and"] = true, by = true, with = true, from = true, at = true }

function DropSourceInspector.titleCaseEnglish(s)
    if type(s) ~= "string" or s == "" then return s end
    local n = 0
    return (s:gsub("([%w']+)", function(w)
        n = n + 1
        local lw = w:lower()
        if n > 1 and SMALL_WORDS[lw] then return lw end
        return lw:sub(1, 1):upper() .. lw:sub(2)
    end))
end

local BUILDERS = {
    -- recipe spell -> { scroll item, ... }
    scrolls = {
        from = function() return addon.RecipeItemDB end,
        build = function(src)
            local out = {}
            for itemID, spell in pairs(type(src) == "table" and src or {}) do
                if type(itemID) == "number" and type(spell) == "number" then
                    local list = out[spell]
                    if not list then
                        list = {}
                        out[spell] = list
                    end
                    list[#list + 1] = itemID
                end
                pause()
            end
            return out
        end,
    },
    -- Korean title -> English title
    dualTitle = {
        from = function() return addon.DualNameTitleDB end,
        wanted = function() return not (addon.db and addon.db.item and addon.db.item.showDualName == false) end,
        build = function(src)
            local rev = {}
            for enLower, koStr in pairs(type(src) == "table" and src or {}) do
                if type(koStr) == "string" and koStr ~= "" and not rev[koStr] then
                    rev[koStr] = DropSourceInspector.titleCaseEnglish(enLower)
                end
                pause()
            end
            return rev
        end,
    },
    -- English names in EzWoW - Map Finder's data: kind -> id -> name
    mapFinderEnglish = {
        from = function() return _G.EzWoWMapFinderData end,
        wanted = function() return not (addon.db and addon.db.item and addon.db.item.showDualName == false) end,
        build = function(data)
            local api = _G.EzWoWMapFinderAPI
            if api and api.EntityIndex and api.EntityIndex() then return {} end
            local out = { item = {}, npc = {}, quest = {}, object = {} }
            if type(data) ~= "table" then return out end
            for i = 1, #data do
                local rec = data[i]
                if type(rec) == "table" and rec.id and rec.kind and type(rec.names) == "table"
                    and rec.names.enUS and out[rec.kind] then
                    out[rec.kind][rec.id] = rec.names.enUS
                end
                if i % 4 == 0 then pause() end
            end
            return out
        end,
    },
    -- item -> { quest, ... } from the shared quest reward records (this character's, received and shipped)
    questRewards = {
        from = function()
            local share = _G.EzWoW_Share
            return type(share) == "table" and type(share.Seed) == "function" and share.Seed("rewards") or false
        end,
        changes = true,   -- (records come in during play: made again on the shared data's notice)
        wanted = function() return not (addon.db and addon.db.item and addon.db.item.showSourceInfo == false) end,
        build = function(seed) return DropSourceInspector.buildQuestRewardIndex(seed) end,
    },
}
DropSourceInspector.BUILDERS = BUILDERS

function DropSourceInspector.buildQuestRewardIndex(seed)
    local items = {}
    local function add(questID, list)
        for _, id in ipairs(type(list) == "table" and list or {}) do
            if type(id) == "number" then
                local quests = items[id]
                if not quests then
                    quests = {}
                    items[id] = quests
                end
                local known = false
                for _, q in ipairs(quests) do if q == questID then known = true end end
                if not known and #quests < 5 then quests[#quests + 1] = questID end
            end
        end
    end
    local share = _G.EzWoW_Share
    if type(share) == "table" and type(share.Store) == "function" and type(share.GetQuestRewards) == "function" then
        local okRows, rows = pcall(share.Store, "W")
        -- (the quest numbers first: records may come in while the job waits for a frame)
        local quests = {}
        for questID in pairs(okRows and type(rows) == "table" and rows or {}) do
            if type(questID) == "number" then quests[#quests + 1] = questID end
        end
        for _, questID in ipairs(quests) do
            local okRw, rw = pcall(share.GetQuestRewards, questID)
            if okRw and type(rw) == "table" then
                add(questID, rw.r)
                add(questID, rw.c)
            end
            pause()
        end
    end
    for questID, row in pairs(type(seed) == "table" and seed or {}) do
        if type(questID) == "number" and type(row) == "table" then
            add(questID, row.r)
            add(questID, row.c)
        end
        pause()
    end
    return items
end

-- (re)made in the background when missing, from another table, or marked changed
local rewardGeneration = 0
function DropSourceInspector.Build(name, force)
    local b = BUILDERS[name]
    if not b or building[name] then return false end
    if b.wanted and not b.wanted() then return false end
    local src, generation = b.from(), rewardGeneration
    local have = index[name]
    if have and have.from == src and not have.dirty and not force then return false end
    local key = "EzWoW-Tooltip:index:" .. name
    if Kit.JobBusy(key) then return false end
    building[name] = true
    local value
    local queued = Kit.Job(key, function() value = b.build(src) end, {
        budget = 3, combatBudget = 1,
        done = function(ok)
            building[name] = nil
            if ok then
                local changed = name == "questRewards" and generation ~= rewardGeneration
                index[name] = { value = value, from = src, at = now(), dirty = changed }
                if changed then
                    Kit.Defer("EzWoW-Tooltip:index-rewards", function() DropSourceInspector.Build(name) end)
                end
                Items.Bump("index")
            end
        end,
    })
    if not queued then building[name] = nil end
    return queued == true
end

-- the index now (nil until the first one is made); asking starts a build when it is missing or old
function DropSourceInspector.Index(name)
    local have = index[name]
    local b = BUILDERS[name]
    if b and (not have or have.dirty or have.from ~= b.from()) and not building[name] then
        Kit.Defer("EzWoW-Tooltip:index-ask:" .. name, function() DropSourceInspector.Build(name) end)
    end
    return have and have.value or nil
end

-- every index, at login (a moment after, so the login frame stays short)
function DropSourceInspector.prepareLookups()
    for name in pairs(BUILDERS) do DropSourceInspector.Build(name) end
    DropSourceInspector.warmUp()
end

-- The look-ups the rows use that answer slowly the first time in a session (the dungeon journal's names, the
-- collections, and behind the shared records the map addon's name table, made on its first call): asked once
-- in the background after login, so the first tooltip does not pay for them (2026-12-03 dev check: a first
-- source row took 22 ms).
function DropSourceInspector.warmUp()
    local key = "EzWoW-Tooltip:warm"
    if DropSourceInspector.warmed or Kit.JobBusy(key) then return false end
    return Kit.Job(key, function()
        local places = {}
        for instID in pairs(type(addon.InstanceMapDB) == "table" and addon.InstanceMapDB or {}) do
            if type(instID) == "number" then places[#places + 1] = instID end
        end
        for _, instID in ipairs(places) do
            DropSourceInspector.determineLocationName(-instID)
            pause()
        end
        -- (one item through every collection check: the mount, toy, pet and appearance look-ups)
        DropSourceInspector.verifyItemCollectionStatus(6948, nil, true)
        pause()
        DropSourceInspector.hasRecipeSpellLearned(2259)
        pause()
        local share = _G.EzWoW_Share
        if type(share) == "table" and type(share.SourceName) == "function" then pcall(share.SourceName, "n1") end
    end, { budget = 3, combatBudget = 1, done = function() DropSourceInspector.warmed = true end })
end

function DropSourceInspector.resolveDualTitleReverse() return DropSourceInspector.Index("dualTitle") end
function DropSourceInspector.mapFinderEnglishNames() return DropSourceInspector.Index("mapFinderEnglish") end

function DropSourceInspector.sharedQuestRewards(itemID)
    local idx = DropSourceInspector.Index("questRewards")
    return idx and idx[itemID]
end

function DropSourceInspector.resolveEmfEnglishName(kind, id)
    if not id or not _G.EzWoWMapFinderData then return nil end
    local api = _G.EzWoWMapFinderAPI
    if api and api.EntityIndex then
        local all = api.EntityIndex()
        local e = all and all[kind] and all[kind][id]
        if e then return e.names and e.names.enUS end
    end
    local idx = DropSourceInspector.mapFinderEnglishNames()
    return idx and idx[kind] and idx[kind][id]
end

function DropSourceInspector.containsHangul(s)
    return type(s) == "string" and s:find("[\234-\237][\128-\191][\128-\191]") ~= nil
end

-----------------------------------------------------------------------------
-- Korean / English name after the title (a game row edited in the fill, before the game shows it; never
-- on the one-line "retrieving" answer)
-----------------------------------------------------------------------------
function DropSourceInspector.appendDualNameToTitle(tip, kind, id)
    local iCfg = addon.db and addon.db.item
    if iCfg and iCfg.showDualName == false then return end
    if type(tip) ~= "table" or type(tip.GetName) ~= "function" then return end
    local okNum, count = pcall(tip.NumLines, tip)
    count = okNum and Kit.Num(count) or 0
    if count < 1 then return end
    local line1 = addon.LineRegions(tip, 1)
    if not line1 then return end
    local rawTitle = nosecret(line1:GetText())
    if type(rawTitle) ~= "string" or rawTitle == "" then return end
    if rawTitle:find("|cff9EB0BC(", 1, true) then return end
    if RETRIEVING_ITEM_INFO and rawTitle:find(RETRIEVING_ITEM_INFO, 1, true) then return end

    local clean = rawTitle
        :gsub("|T.-|t%s*", "")
        :gsub("|c%x%x%x%x%x%x%x%x", "")
        :gsub("|r", "")
        :gsub("%s*%[×%d+%]$", "")
        :gsub("^%s+", "")
        :gsub("%s+$", "")
    if clean == "" then return end

    id = Kit.Num(id)
    local koName, enName
    local emf = _G.EzWoWMapFinderTranslations
    local emfKo = type(emf) == "table" and emf.koKR or nil
    if kind == "item" and id then
        koName = tableName("ReagentNameDB", id, "koKR") or (emfKo and emfKo.item and emfKo.item[id])
        enName = tableName("ReagentNameDB", id, "enUS") or DropSourceInspector.resolveEmfEnglishName("item", id)
    elseif kind == "spell" and id then
        koName = tableName("SpellNameDB", id, "koKR")
        enName = tableName("SpellNameDB", id, "enUS")
    elseif kind == "npc" and id then
        koName = tableName("NpcNameDB", id, "koKR") or (emfKo and emfKo.npc and emfKo.npc[id])
        enName = tableName("NpcNameDB", id, "enUS") or DropSourceInspector.resolveEmfEnglishName("npc", id)
    elseif kind == "quest" and id then
        koName = tableName("QuestNameDB", id, "koKR") or (emfKo and emfKo.quest and emfKo.quest[id])
        enName = tableName("QuestNameDB", id, "enUS") or DropSourceInspector.resolveEmfEnglishName("quest", id)
    end
    if not koName and type(addon.DualNameTitleDB) == "table" then
        koName = addon.DualNameTitleDB[clean:lower()]
    end
    if not enName then
        local rev = DropSourceInspector.resolveDualTitleReverse()
        enName = rev and rev[clean]
    end
    local altName = DropSourceInspector.containsHangul(clean) and enName or koName
    if type(altName) == "string" and altName ~= "" and altName:lower() ~= clean:lower() and not rawTitle:find(altName, 1, true) then
        line1:SetText(format("%s |cff9EB0BC(%s)|r", rawTitle, altName))
    end
end

-----------------------------------------------------------------------------
-- Collection state, kept per item until something it depends on changes (Items.ver.collect)
-----------------------------------------------------------------------------
local function itemCount(itemID, includeBank)
    local fn = (_G.C_Item and _G.C_Item.GetItemCount) or _G.GetItemCount
    if type(fn) ~= "function" then return 0 end
    local ok, n = pcall(fn, itemID, includeBank)
    return ok and Kit.Num(n) or 0
end
DropSourceInspector.itemCount = itemCount

local function badge(hex, key, ...)
    if select("#", ...) > 0 then return format("|cff" .. hex .. "[" .. EL(key) .. "]|r", ...) end
    return format("|cff%s[%s]|r", hex, EL(key))
end

local function computeCollectionStatus(itemID, itemLink, isZoneCheck)
    local linkOrID = itemLink or itemID
    local mounts = _G.C_MountJournal
    local mountSpell = addon.MountItemDB and addon.MountItemDB[itemID]
    local mountID
    if mounts and type(mounts.GetMountFromItem) == "function" then
        local ok, mID = pcall(mounts.GetMountFromItem, itemID)
        mountID = ok and Kit.Num(mID) or nil
    end
    if not mountID and mountSpell and mounts and type(mounts.GetMountFromSpell) == "function" then
        local ok, mID = pcall(mounts.GetMountFromSpell, mountSpell)
        mountID = ok and Kit.Num(mID) or nil
    end
    if mountID and mountID > 0 and mounts and type(mounts.GetMountInfoByID) == "function" then
        local ok, _, _, _, _, _, _, _, _, _, _, collected = pcall(mounts.GetMountInfoByID, mountID)
        if ok then
            local has = Kit.Bool(collected) == true
            return has, has and badge("AEE26A", "mountDone") or badge("EA837E", "mountMiss")
        end
    end

    local isToy = addon.ToyItemDB and addon.ToyItemDB[itemID]
    if not isToy and _G.C_ToyBox and type(_G.C_ToyBox.GetToyInfo) == "function" then
        local ok, toyID = pcall(_G.C_ToyBox.GetToyInfo, itemID)
        isToy = ok and Kit.Num(toyID) ~= nil
    end
    if isToy and type(_G.PlayerHasToy) == "function" then
        local ok, has = pcall(_G.PlayerHasToy, itemID)
        if ok then
            has = Kit.Bool(has) == true
            return has, has and badge("AEE26A", "toyDone") or badge("EA837E", "toyMiss")
        end
    end

    local pets = _G.C_PetJournal
    local speciesID = addon.PetItemDB and addon.PetItemDB[itemID]
    if not speciesID and pets and type(pets.GetPetInfoByItemID) == "function" then
        local ok, _, _, _, _, _, _, _, _, _, _, _, _, spID = pcall(pets.GetPetInfoByItemID, itemID)
        speciesID = ok and Kit.Num(spID) or nil
    end
    if speciesID and speciesID > 0 and pets and type(pets.GetNumCollectedInfo) == "function" then
        local ok, numCollected, limit = pcall(pets.GetNumCollectedInfo, speciesID)
        if ok and numCollected ~= nil then
            local nCol = Kit.Num(numCollected) or 0
            local nLim = Kit.Num(limit) or 3
            if nCol > 0 then return true, badge("AEE26A", "petDone", nCol, nLim) end
            return false, badge("EA837E", "petMiss")
        end
    end

    local recipeSpell = addon.RecipeItemDB and addon.RecipeItemDB[itemID]
    if type(recipeSpell) == "number" and recipeSpell > 0 then
        local learned = DropSourceInspector.hasRecipeSpellLearned(recipeSpell)
        return learned, learned and badge("AEE26A", "recipeDone") or badge("EA837E", "recipeMiss")
    end

    local craftedRaw = addon.CraftedItemDB and addon.CraftedItemDB[itemID]
    local craftedSpellID = type(craftedRaw) == "string" and tonumber((strsplit("|", craftedRaw))) or nil
    local craftedBadge, craftedLearned
    if craftedSpellID and craftedSpellID > 0 then
        craftedLearned = DropSourceInspector.hasRecipeSpellLearned(craftedSpellID)
        craftedBadge = craftedLearned and badge("AEE26A", "recipeDone") or badge("EA837E", "recipeMiss")
    end

    local tm = _G.C_TransmogCollection
    if tm and type(tm.GetItemInfo) == "function" then
        local appearanceID, sourceID
        local ok, aID, sID = pcall(tm.GetItemInfo, linkOrID)
        if ok then appearanceID, sourceID = Kit.Num(aID), Kit.Num(sID) end
        if not sourceID and itemLink and itemLink ~= itemID then
            local ok2, aID2, sID2 = pcall(tm.GetItemInfo, itemID)
            if ok2 then appearanceID, sourceID = Kit.Num(aID2), Kit.Num(sID2) end
        end
        if sourceID and sourceID > 0 then
            local exact = false
            if type(tm.PlayerHasTransmogItemModifiedAppearance) == "function" then
                local okH, has = pcall(tm.PlayerHasTransmogItemModifiedAppearance, sourceID)
                exact = okH and Kit.Bool(has) == true
            end
            if not exact and type(tm.GetSourceInfo) == "function" then
                local okI, info = pcall(tm.GetSourceInfo, sourceID)
                exact = okI and type(info) == "table" and Kit.Bool(info.isCollected) == true
            end
            if exact then return true, badge("AEE26A", "tmogDone") end
            local shared = false
            if appearanceID and appearanceID > 0 and type(tm.GetAllAppearanceSources) == "function"
                and type(tm.PlayerHasTransmogItemModifiedAppearance) == "function" then
                local okS, sources = pcall(tm.GetAllAppearanceSources, appearanceID)
                if okS and type(sources) == "table" and not Kit.IsSecret(sources) then
                    for _, alt in ipairs(sources) do
                        local okA, has = pcall(tm.PlayerHasTransmogItemModifiedAppearance, alt)
                        if okA and Kit.Bool(has) == true then
                            shared = true
                            break
                        end
                    end
                end
            end
            if not shared and type(tm.PlayerHasTransmogByItemInfo) == "function" then
                local okB, has = pcall(tm.PlayerHasTransmogByItemInfo, linkOrID)
                shared = okB and Kit.Bool(has) == true
            end
            if shared then return true, badge("4BC8E8", "tmogShared") end
            return false, badge("EA837E", "tmogMiss")
        end
    end

    local equippable = false
    local instant = compat.GetItemInfoInstant
    if instant then
        local okI, _, _, _, equipLoc = pcall(instant, linkOrID)
        equipLoc = okI and Kit.Str(equipLoc) or nil
        equippable = equipLoc ~= nil and equipLoc ~= "" and equipLoc ~= "INVTYPE_NON_EQUIP" and equipLoc ~= "INVTYPE_BAG"
    end
    if equippable or isZoneCheck then
        local equipped = false
        local fn = (_G.C_Item and _G.C_Item.IsEquippedItemByID) or _G.IsEquippedItem
        if type(fn) == "function" then
            local okE, v = pcall(fn, itemID)
            equipped = okE and Kit.Bool(v) == true
        end
        if equipped then return true, badge("AEE26A", "itemEquipped") end
        local owned = itemCount(itemID, true)
        if owned > 0 then return true, badge("AEE26A", "itemOwned", owned) end
        return false, badge("EA837E", "itemMissing")
    end
    if craftedBadge and isZoneCheck then return craftedLearned, craftedBadge end
    return nil, nil
end

local collectMemo, collectMemoVer, collectMemoN = {}, -1, 0
-- collected (true / false / nil), badge text (nil: no badge)
function DropSourceInspector.verifyItemCollectionStatus(itemID, itemLink, isZoneCheck)
    itemID = Kit.Num(itemID)
    if not itemID then return nil, nil end
    if collectMemoVer ~= Items.ver.collect or collectMemoN > 2000 then
        collectMemo, collectMemoVer, collectMemoN = {}, Items.ver.collect, 0
    end
    local key = itemID .. "|" .. tostring(Kit.Str(itemLink) or "") .. (isZoneCheck and "|z" or "")
    local hit = collectMemo[key]
    if hit then return hit[1], hit[2] end
    local ok, collected, text = pcall(computeCollectionStatus, itemID, Kit.Str(itemLink), isZoneCheck)
    if not ok then collected, text = nil, nil end
    collectMemo[key] = { collected, text }
    collectMemoN = collectMemoN + 1
    return collected, text
end

-----------------------------------------------------------------------------
-- Source texts. acc = { pending = true when a name in the text is still loading }.
-----------------------------------------------------------------------------
-- Free text stored in the source data (vendor kinds, gathering notes, some drop notes) is written in
-- Korean. On other languages the common ones are shown in English and the rest is left out.
local DATA_TEXT_EN = {
    ["하이잘 정상"] = "Hyjal Summit", ["지하 심굴"] = "Barrow Deeps",
    ["잃어버린 시간의 대대"] = "Time-Lost Battalion",
    ["일반몹"] = "Trash mobs", ["모든 보스"] = "All bosses", ["월드 보스"] = "World bosses",
    ["전 지역"] = "All zones", ["고레벨 지역"] = "High-level zones", ["직업 기술 도서"] = "Class books",
    ["몬스터 및 보스 드랍"] = "Monsters and bosses", ["인간형 몬스터 드랍"] = "Humanoids",
    ["거미 몬스터 드랍"] = "Spiders", ["야수 몬스터 드랍"] = "Beasts", ["언데드 몬스터 드랍"] = "Undead",
    ["야수 몬스터 무두질"] = "Skinning beasts", ["고급 장비 마력 추출"] = "Disenchanting uncommon gear",
    ["희귀 장비 마력 추출"] = "Disenchanting rare gear", ["영웅 장비 마력 추출"] = "Disenchanting epic gear",
    ["방어구 마력 추출"] = "Disenchanting armor", ["장비 마력 추출"] = "Disenchanting gear",
    ["약초 채집"] = "Herbalism", ["마법부여"] = "Enchanting",
    ["대도시"] = "Cities", ["대도시 · 마을"] = "Cities · Towns", ["대도시 · 여관"] = "Cities · Inns",
    ["여관주인 · 음료 상인"] = "Innkeepers · Drink vendors",
    ["구리 광맥"] = "Copper Vein", ["주석 광맥"] = "Tin Vein", ["은 광맥"] = "Silver Vein",
    ["철 광맥"] = "Iron Deposit", ["금 광맥"] = "Gold Vein", ["미스릴 광맥"] = "Mithril Deposit",
    ["진은 광맥"] = "Truesilver Deposit", ["토륨 광맥"] = "Thorium Vein", ["풍부한 토륨 광맥"] = "Rich Thorium Vein",
    ["화산 심장부"] = "Molten Core", ["검은날개 둥지"] = "Blackwing Lair", ["낙스라마스"] = "Naxxramas",
    ["안퀴라즈 사원"] = "Temple of Ahn'Qiraj", ["안퀴라즈 폐허"] = "Ruins of Ahn'Qiraj",
    ["놈리건"] = "Gnomeregan", ["통곡의 동굴"] = "Wailing Caverns", ["죽음의 폐광"] = "The Deadmines",
    ["검은바위 나락"] = "Blackrock Depths", ["스칼로맨스"] = "Scholomance", ["실리더스"] = "Silithus",
    ["운고로 분화구"] = "Un'Goro Crater", ["저습지"] = "Wetlands", ["달라란"] = "Dalaran",
    ["심장부 사냥개"] = "Core Hound", ["아주어고스"] = "Azuregos", ["레손"] = "Lethon",
    ["에메리스"] = "Emeriss", ["이손드레"] = "Ysondre", ["타에라"] = "Taerar",
}

function DropSourceInspector.dataText(text)
    if type(text) ~= "string" or text == "" then return nil end
    if activeLocale() == "koKR" or not DropSourceInspector.containsHangul(text) then return text end
    local base, levelRange = text:match("^(.-)( %(Lv %d+~%d+%))$")
    local english = DATA_TEXT_EN[base or text]
    if english then return english .. (base and levelRange or "") end
    return nil
end

-- Instance keys in the data ("BlackwingLair", "TheTempleofAhnQiraj") as words.
function DropSourceInspector.prettyZoneKey(key)
    if type(key) ~= "string" or key == "" then return nil end
    if key:find(" ", 1, true) or DropSourceInspector.containsHangul(key) then return key end
    return (key:gsub("(%l)of(%u)", "%1 of %2"):gsub("(%l)(%u)", "%1 %2"))
end

-- "[label] first > second": the parts that are known; the label alone when nothing else is (the label is
-- never repeated as the name).
function DropSourceInspector.composeLabeledRecord(tagHex, tagText, firstName, secondName, secondHex, tailText)
    local head = format("|cff%s[%s]|r", tagHex, tagText)
    tailText = tailText or ""
    if firstName and secondName then
        return format("%s |cffEDF4F7%s|r |cff8398A6>|r |cff%s%s|r%s", head, firstName, secondHex, secondName, tailText)
    elseif firstName or secondName then
        return format("%s |cffEDF4F7%s|r%s", head, firstName or secondName, tailText)
    end
    return head .. tailText
end

-- a name for a text: the name, the "loading" text while it is looked up (acc.pending), or nil
local function npcFor(id, acc)
    local name, pending = DropSourceInspector.npcName(id)
    if name then return name end
    if pending then
        if acc then acc.pending = true end
        return LOADING()
    end
    return nil
end
local function questFor(id, acc)
    local name, pending = DropSourceInspector.questName(id)
    if name then return name end
    if pending then
        if acc then acc.pending = true end
        return LOADING()
    end
    return nil
end
local function itemFor(id, acc)
    local name, pending = DropSourceInspector.itemName(id)
    if name then return name end
    if pending then
        if acc then acc.pending = true end
        return LOADING()
    end
    return nil
end
DropSourceInspector.npcFor, DropSourceInspector.questFor, DropSourceInspector.itemFor = npcFor, questFor, itemFor

local function skillText(subID)
    if subID <= 0 then return nil end
    if activeLocale() == "koKR" then return format("숙련 %d", subID) end
    local extra = addon.EXTRA_LOCALE and addon.EXTRA_LOCALE[activeLocale()]
    return format((extra and extra.srcSkillFmt) or "Skill %d", subID)
end

function DropSourceInspector.composeSingleSourceRecord(recordItem, acc)
    if type(recordItem) ~= "string" or recordItem == "" then return nil, nil end
    local kind, locStr, subStr, extraStr, coordStr = strsplit(":", recordItem)
    local locID = tonumber(locStr) or 0
    local subID = tonumber(subStr) or 0
    local extraID = tonumber(extraStr) or 0
    local coordTxt = (coordStr and coordStr ~= "") and format(" |cff8398A6(%s)|r", coordStr) or ""

    if kind == "D" then
        local instName = DropSourceInspector.determineLocationName(-locID) or format("Instance #%d", locID)
        local targetName
        if subID > 0 then
            targetName = npcFor(subID, acc)
        elseif extraID > 0 then
            targetName = DropSourceInspector.determineObjectName(extraID)
        end
        if targetName then
            local drop = targetName ~= LOADING() and (subID > 0 and "n" .. subID or "o" .. extraID) or nil
            return format("|cffC9A4EF[%s]|r |cffEDF4F7%s|r |cff8398A6>|r |cffF1BD57%s|r%s", EL("srcDungeon"), instName, targetName, coordTxt), -locID, drop
        end
        return format("|cffC9A4EF[%s]|r |cffEDF4F7%s|r%s", EL("srcDungeon"), instName, coordTxt), -locID

    elseif kind == "DN" then
        local zName = DropSourceInspector.dataText(DropSourceInspector.prettyZoneKey(locStr))
        local bName = (extraID > 0) and npcFor(extraID, acc) or nil
        bName = bName or DropSourceInspector.dataText(subStr)
        return DropSourceInspector.composeLabeledRecord("C9A4EF", EL("srcMob"), zName, bName, "F1BD57", coordTxt), nil

    elseif kind == "G" then
        local profName = DropSourceInspector.determineProfessionName(locID) or EL("srcGather")
        local skill = (subID > 0) and format(" (%d)", subID) or ""
        local locName = (extraID > 0) and DropSourceInspector.determineLocationName(extraID) or nil
        local desc = DropSourceInspector.dataText(coordStr)
        if desc and locName then
            return format("|cffAEE26A[%s]|r |cffEDF4F7%s%s|r |cff8398A6·|r |cffF1BD57%s|r |cff8398A6(%s)|r", EL("srcGather"), profName, skill, desc, locName), (extraID > 0 and extraID or nil)
        elseif desc then
            return format("|cffAEE26A[%s]|r |cffEDF4F7%s%s|r |cff8398A6·|r |cffF1BD57%s|r", EL("srcGather"), profName, skill, desc), nil
        elseif locName then
            return format("|cffAEE26A[%s]|r |cffEDF4F7%s%s|r |cff8398A6·|r |cffF1BD57%s|r", EL("srcGather"), profName, skill, locName), (extraID > 0 and extraID or nil)
        end
        return format("|cffAEE26A[%s]|r |cffEDF4F7%s%s|r", EL("srcGather"), profName, skill), nil

    elseif kind == "FS" then
        local locName = DropSourceInspector.determineLocationName(locID)
        local skill = skillText(subID)
        local rateTxt = (coordStr and coordStr ~= "") and coordStr or nil
        local meta = (rateTxt and skill) and (rateTxt .. " · " .. skill) or (rateTxt or skill)
        local metaStr = meta and format(" |cff8398A6(%s)|r", meta) or ""
        return DropSourceInspector.composeLabeledRecord("4BC8E8", EL("srcFishing"), locName, nil, nil, metaStr), (locID > 0 and locID or nil)

    elseif kind == "F" then
        local facName, standName = DropSourceInspector.determineFactionAndStanding(locID, subID)
        if standName then
            return format("|cffAEE26A[%s]|r |cffEDF4F7%s|r |cff8398A6·|r |cffF1BD57%s|r", EL("srcFaction"), facName, standName), nil
        end
        return format("|cffAEE26A[%s]|r |cffEDF4F7%s|r", EL("srcFaction"), facName), nil

    elseif kind == "TK" then
        local tokName = (locID > 0) and itemFor(locID, acc) or nil
        local instName = (subID > 0) and DropSourceInspector.determineLocationName(-subID) or nil
        local bossName = (extraID > 0) and npcFor(extraID, acc) or nil
        if instName and not tokName then
            return DropSourceInspector.composeLabeledRecord("C9A4EF", EL("srcToken"), instName, bossName, "F1BD57", coordTxt), -subID
        elseif instName and bossName then
            return format("|cffC9A4EF[%s]|r |cffEDF4F7%s|r |cff8398A6>|r |cffF1BD57%s|r |cff8398A6·|r |cff4BC8E8%s|r%s", EL("srcToken"), instName, bossName, tokName, coordTxt), -subID
        elseif instName then
            return format("|cffC9A4EF[%s]|r |cffEDF4F7%s|r |cff8398A6·|r |cff4BC8E8%s|r%s", EL("srcToken"), instName, tokName, coordTxt), -subID
        end
        if not tokName then
            return format("|cffC9A4EF[%s]|r%s", EL("srcToken"), coordTxt), nil
        end
        return format("|cffC9A4EF[%s]|r |cff4BC8E8%s|r%s", EL("srcToken"), tokName, coordTxt), nil

    elseif kind == "Q" or kind == "QI" then
        local tagLabel = (kind == "Q") and EL("srcQuest") or EL("srcQuestObj")
        local locName = DropSourceInspector.determineLocationName(locID)
        local qTitle = questFor(subID, acc)
        local qBadge = DropSourceInspector.hasQuestCompleted(subID) and format(" |cffAEE26A[%s]|r", EL("collected")) or ""
        local parts = {}
        if locName then parts[#parts + 1] = format("|cffEDF4F7%s|r", locName) end
        if qTitle then parts[#parts + 1] = format("|cffF1BD57%s|r", qTitle) end
        if kind == "QI" and extraID > 0 then
            local mob = npcFor(extraID, acc)
            if mob then parts[#parts + 1] = format("|cffA7B9C5%s|r", mob) end
        end
        return format("|cffF1BD57[%s]|r %s%s%s", tagLabel, concat(parts, " |cff8398A6>|r "), coordTxt, qBadge), (locID ~= 0 and locID or nil)

    elseif kind == "V" then
        local locName = DropSourceInspector.determineLocationName(locID)
        local npc = (subID > 0) and npcFor(subID, acc) or nil
        return DropSourceInspector.composeLabeledRecord("AEE26A", EL("srcVendor"), locName, npc, "AEE26A", coordTxt), (locID ~= 0 and locID or nil)

    elseif kind == "VN" then
        local zName = DropSourceInspector.dataText(locStr)
        local vName = (extraID > 0) and npcFor(extraID, acc) or nil
        vName = vName or DropSourceInspector.dataText(subStr)
        return DropSourceInspector.composeLabeledRecord("AEE26A", EL("srcVendor"), zName, vName, "AEE26A"), nil

    elseif kind == "M" then
        local locName = DropSourceInspector.determineLocationName(locID)
        local npc = (subID > 0) and npcFor(subID, acc) or nil
        return DropSourceInspector.composeLabeledRecord("EA837E", EL("srcMob"), locName, npc, "EA837E", coordTxt), (locID ~= 0 and locID or nil),
            npc and npc ~= LOADING() and "n" .. subID or nil

    elseif kind == "O" then
        local locName = DropSourceInspector.determineLocationName(locID)
        local objName = (subID > 0) and DropSourceInspector.determineObjectName(subID) or nil
        local tagText = format("|cff4BC8E8[%s]|r", EL("srcObject"))
        if locName and objName then
            return format("%s |cffEDF4F7%s|r |cff8398A6>|r |cff4BC8E8%s|r%s", tagText, locName, objName, coordTxt), (locID ~= 0 and locID or nil), "o" .. subID
        elseif locName or objName then
            return format("%s |cffEDF4F7%s|r%s", tagText, locName or objName, coordTxt), (locID ~= 0 and locID or nil), objName and "o" .. subID or nil
        end
        -- nothing known but the kind: the label alone (never "Object Object")
        return tagText .. coordTxt, nil

    elseif kind == "P" then
        local profName = DropSourceInspector.determineProfessionName(locID) or EL("srcProf")
        local skill = (subID > 0) and format(" (%d)", subID) or ""
        local locName = (extraID > 0) and DropSourceInspector.determineLocationName(extraID) or nil
        if locName then
            return format("|cff4BC8E8[%s]|r |cffEDF4F7%s%s|r |cff8398A6· %s|r", EL("srcProf"), profName, skill, locName), (extraID > 0 and extraID or nil)
        end
        return format("|cff4BC8E8[%s]|r |cffEDF4F7%s%s|r", EL("srcProf"), profName, skill), nil

    elseif kind == "PVP" then
        local locName = (locID > 0 and DropSourceInspector.determineLocationName(locID)) or DropSourceInspector.dataText(coordStr)
        local cTxt = (locID > 0) and coordTxt or ""
        return DropSourceInspector.composeLabeledRecord("EA837E", EL("srcPvP"), locName, nil, nil, cTxt), nil

    elseif kind == "H" then
        local hName = (activeLocale() == "koKR" and HOLIDAY_NAMES_KO[locID]) or HOLIDAY_NAMES_EN[locID] or nil
        local mapName = (extraID > 0) and DropSourceInspector.determineLocationName(extraID) or nil
        return DropSourceInspector.composeLabeledRecord("4BC8E8", EL("srcHoliday"), hName, mapName, "A7B9C5", coordTxt), nil

    elseif kind == "W" then
        return format("|cffA7B9C5[%s]|r", EL("srcWorld")), nil
    end
    return nil, nil
end

function DropSourceInspector.determineFactionRecipeSource(rSrc)
    if type(rSrc) ~= "string" or rSrc == "" then return nil end
    local aPart, hPart = rSrc:match("^@A:(.-)~@H:(.+)$")
    if aPart and hPart then
        local fac = type(UnitFactionGroup) == "function" and Kit.Str((UnitFactionGroup("player"))) or nil
        if fac == "Alliance" then return aPart end
        if fac == "Horde" then return hPart end
        return aPart .. " / " .. hPart
    end
    return (rSrc:gsub("@A:", "|cff4BC8E8[A]|r "):gsub("@H:", "|cffEA837E[H]|r "):gsub("@A ", "|cff4BC8E8[A]|r "):gsub("@H ", "|cffEA837E[H]|r "))
end

-- every source record of a recipe's scroll items (Shift), from the index made in the background
function DropSourceInspector.recipeScrollSources(spellID, itemID, acc)
    local scrolls = DropSourceInspector.Index("scrolls")
    if not scrolls then return nil end
    local parts, seen, own = {}, {}, {}
    -- records the item itself already lists (a quest that gives both) stay there
    local ownRaw = itemID and addon.ItemSourceDB and addon.ItemSourceDB[itemID]
    if type(ownRaw) == "string" then
        for rec in ownRaw:gmatch("([^;]+)") do own[rec] = true end
    end
    for _, scrollID in ipairs(scrolls[spellID] or {}) do
        local raw = addon.ItemSourceDB and addon.ItemSourceDB[scrollID]
        if type(raw) == "string" and raw ~= "" then
            for rec in raw:gmatch("([^;]+)") do
                if not own[rec] and #parts < 8 then
                    local text = DropSourceInspector.composeSingleSourceRecord(rec, acc)
                    if type(text) == "string" and text ~= "" and not seen[text] then
                        seen[text] = true
                        parts[#parts + 1] = text
                    end
                end
            end
        end
    end
    if #parts == 0 then return nil end
    return parts
end

-----------------------------------------------------------------------------
-- The shared records' lines (Libs/EzWoWShare), worked out in the background, never in a fill: one look-up
-- names every shop and every creature an item drops from (hundreds for cloth, each through the map addon's
-- name look-up; 3-22 ms in game, 2026-12-03 dev check: the source, recipe, reagent and shop rows went to
-- the background for the session). A row reads what is there for the item / recipe and Shift state:
--   * the answer of the current version (records, names, a 10 s step: the shops are sorted by distance)
--   * else the last answer while the newer one is worked out (no "loading" in between)
--   * else nothing yet (ready = false): the row waits for it (a loading place) or guesses (sources)
-- Asked when a fill starts (Core/Tip.lua prefetch, also while the show delay holds our rows), so with the
-- delay the answer is there when the rows are drawn. A new answer that differs bumps "lines".
-----------------------------------------------------------------------------
local sharedMemo, sharedMemoN, memoKeys, memoCursor = {}, 0, {}, 0
local sharedQueue, sharedQueued = {}, {}
local SHARED_JOB = "EzWoW-Tooltip:sharedLines"
local NO_LINES = {}
local function shareLib()
    local share = _G.EzWoW_Share
    return type(share) == "table" and share or nil
end

-- (the names in those lines come from this addon's name service too: a name looked up since counts)
local function memoKey() return Items.ver.share .. ":" .. Items.ver.names .. ":" .. floor(now() / 10) end

local function shiftDown()
    local f = _G.IsShiftKeyDown
    if type(f) ~= "function" then return false end
    local ok, down = pcall(f)
    return ok and Kit.Bool(down) == true
end

-- plain text of an answer (an answer that says the same is not news)
local function linesText(lines)
    local parts = {}
    for _, line in ipairs(lines) do
        if type(line) == "table" then
            parts[#parts + 1] = tostring(line[1]) .. "\1" .. tostring(line[2])
            for _, more in ipairs(type(line[3]) == "table" and line[3] or NO_LINES) do parts[#parts + 1] = tostring(more) end
        end
    end
    return concat(parts, "\2")
end

-- one look-up (the Shift state of now: the library reads it itself)
local function askShared(kind, arg, shift, key)
    local share = shareLib()
    if not share then return end
    local fn = kind == "i" and share.ItemSourceLines or share.RecipeSourceLines
    if type(fn) ~= "function" then return end
    local ver = memoKey()
    local ok, lines
    if share.LookupVersion then
        -- The resolver can cross a frame boundary while looking up hundreds
        -- of names. Resume it outside pcall so Lua 5.1 can yield safely.
        local worker = coroutine.create(function()
            if kind == "r" and share.RecipeLinesFor then
                return share.RecipeLinesFor(shift, coroutine.yield, arg)
            end
            return fn(arg, shift, coroutine.yield)
        end)
        repeat
            ok, lines = coroutine.resume(worker)
            if ok and coroutine.status(worker) ~= "dead" then Kit.Pause() end
        until not ok or coroutine.status(worker) == "dead"
    else
        ok, lines = pcall(fn, arg)
        if shiftDown() ~= shift then return end
    end
    if not ok then return end
    if ver ~= memoKey() then
        -- A new directory arrived during a multi-frame answer. Request the
        -- current version for visible subjects instead of publishing stale rows.
        Items.BumpSoon("lines")
        return
    end
    lines = (ok and type(lines) == "table" and not Kit.IsSecret(lines)) and lines or {}
    local vendor, seenDrop = false, nil
    local first = lines[1]
    if kind == "i" and type(first) == "table" and type(share.Text) == "function" then
        local okT, soldBy = pcall(share.Text, "soldBy")
        vendor = okT and first[1] == soldBy
        local line = lines[vendor and 2 or 1]
        if line and not line[3] and type(share.Lookup) == "function" then
            local okLabel, label = pcall(share.Text, "droppedBy")
            if okLabel and label == line[1] then
                local okIndex, index = pcall(share.Lookup, "drops")
                local ids = okIndex and type(index) == "table" and index[arg]
                if type(ids) == "table" and #ids == 1 then seenDrop = Kit.Str(ids[1]) end
            end
        end
    end
    local old = sharedMemo[key]
    if not old then
        memoCursor = memoCursor % 384 + 1
        local expired = memoKeys[memoCursor]
        if expired then sharedMemo[expired] = nil else sharedMemoN = sharedMemoN + 1 end
        memoKeys[memoCursor] = key
    end
    local text = linesText(lines)
    sharedMemo[key] = { ver = ver, lines = lines, vendor = vendor, text = text, seenDrop = seenDrop }
    if not old or old.text ~= text or old.vendor ~= vendor or old.seenDrop ~= seenDrop then Items.BumpSoon("lines") end
end

local function sharedJob()
    while sharedQueue[1] do
        local e = table.remove(sharedQueue, 1)
        askShared(e.kind, e.arg, e.shift, e.key)
        sharedQueued[e.key] = nil
        Kit.Pause()
    end
end

local function queueShared(kind, arg, key, shift)
    if sharedQueued[key] then return end
    sharedQueued[key] = true
    if #sharedQueue >= 32 then
        local stale = table.remove(sharedQueue)
        sharedQueued[stale.key] = nil
    end
    table.insert(sharedQueue, 1, { kind = kind, arg = arg, key = key, shift = shift })
    if not Kit.JobBusy(SHARED_JOB) then
        Kit.Job(SHARED_JOB, sharedJob, { budget = 1, combatBudget = 0.45, interactive = true })
    end
end

-- lines, vendor (the first line is the shops line), ready (false: nothing worked out yet)
local function sharedAnswer(kind, arg, shift)
    shift = shift and true or false
    local key = kind .. (shift and "1" or "0") .. tostring(arg)
    local m = sharedMemo[key]
    if m and m.ver == memoKey() then return m.lines, m.vendor, true, m.seenDrop end
    queueShared(kind, arg, key, shift)
    if m then return m.lines, m.vendor, true, m.seenDrop end
    return NO_LINES, false, false
end

-- lines { { label, text, more }, ... }, true when the first one is the shops line, ready
function DropSourceInspector.sharedItemLines(itemID, shift)
    local share = shareLib()
    if not share or type(share.ItemSourceLines) ~= "function" or not Kit.Num(itemID) then return NO_LINES, false, true end
    return sharedAnswer("i", itemID, shift)
end

-- lines, ready
function DropSourceInspector.sharedRecipeLines(spellName, shift)
    local share = shareLib()
    if not share or type(share.RecipeSourceLines) ~= "function" or type(spellName) ~= "string" then return NO_LINES, true end
    local lines, _, ready = sharedAnswer("r", spellName, shift)
    return lines, ready
end

-- the shops the records know for the item (an index the library made in the background; no names asked)
function DropSourceInspector.sharedVendorsKnown(itemID)
    local share = shareLib()
    if not share or type(share.GetVendors) ~= "function" then return false end
    if type(share.ShowsTooltips) == "function" then
        local okS, shows = pcall(share.ShowsTooltips)
        if not okS or not shows then return false end
    end
    local ok, list = pcall(share.GetVendors, itemID)
    return ok and type(list) == "table" and list[1] ~= nil
end

-- true when the shared records draw a "sold by" line for the item (named shops, lines on); before the first
-- answer is worked out: whether the records know a shop for it (their names are nearly always known)
function DropSourceInspector.sharedVendorLineShown(itemID, shift)
    local _, vendor, ready = DropSourceInspector.sharedItemLines(itemID, shift)
    if ready then return vendor == true end
    return DropSourceInspector.sharedVendorsKnown(itemID)
end

-- How many lines the shared records will give an item, from the library's indexes alone (no names): the
-- places a row keeps while its first answer is worked out. One line for the shops, one for the creatures it
-- drops from; with Shift the lists open into more lines (three names a line, ten names at most).
function DropSourceInspector.sharedLinesGuess(itemID, shift)
    local share = shareLib()
    if not share then return 0 end
    if type(share.ShowsTooltips) == "function" then
        local okS, shows = pcall(share.ShowsTooltips)
        if not okS or not shows then return 0 end
    end
    -- (the indexes themselves: the library's getters copy every source, 666 for silk cloth; the getters only
    -- for a library whose index has another shape)
    local n = 0
    for _, name in ipairs({ "vendors", "drops" }) do
        local list
        local okL, built = false, nil
        if type(share.Lookup) == "function" then okL, built = pcall(share.Lookup, name) end
        local index = okL and type(built) == "table" and (name == "vendors" and built.rev or (name == "drops" and built)) or nil
        if type(index) == "table" then
            list = index[itemID]
        elseif okL and type(built) == "table" then
            local getter = name == "vendors" and share.GetVendors or share.GetDropSources
            if type(getter) == "function" then
                local ok, got = pcall(getter, itemID)
                list = ok and got or nil
            end
        end
        local count = type(list) == "table" and #list or 0
        if count > 0 then
            n = n + 1
            if shift then n = n + floor((math.min(count, 10) - 1) / 3) end
        end
    end
    return n
end

-- the same for a recipe's scrolls (the library's scroll index by recipe name, then each scroll's shops and
-- drops): 0 when the records know none
function DropSourceInspector.sharedRecipeGuess(spellName, shift)
    local share = shareLib()
    if not share or type(spellName) ~= "string" or type(share.Lookup) ~= "function" then return 0 end
    local ok, built = pcall(share.Lookup, "scrolls")
    local index = ok and type(built) == "table" and type(built.index) == "table" and built.index or nil
    local ids = index and index[(spellName:lower():gsub("^%s+", ""):gsub("%s+$", ""))]
    if type(ids) ~= "table" then return 0 end
    local most = 0
    for _, id in ipairs(ids) do most = math.max(most, DropSourceInspector.sharedLinesGuess(id, shift)) end
    return most
end

-- the name of the spell a crafted item's or a recipe spell's record names (C_Spell, plain)
local function recipeSpellName(spellID)
    local spellAPI = _G.C_Spell
    if not (spellAPI and type(spellAPI.GetSpellName) == "function") then return nil end
    local ok, n = pcall(spellAPI.GetSpellName, spellID)
    return ok and plainName(n) or nil
end
DropSourceInspector.recipeSpellName = recipeSpellName

-- A fill starts (Core/Tip.lua): the shared lines it will read are asked for now, in the background (while
-- the show delay holds the rows, the answer comes before they are drawn). Only queues.
function DropSourceInspector.Prefetch(kind, id)
    id = Kit.Num(id)
    if not id or id <= 0 or not shareLib() then return end
    local shift = shiftDown()
    local craftRaw
    if kind == "item" then
        DropSourceInspector.sharedItemLines(id, shift)
        craftRaw = addon.CraftedItemDB and addon.CraftedItemDB[id]
    elseif kind == "spell" then
        craftRaw = addon.RecipeSpellDB and addon.RecipeSpellDB[id]
    end
    local spellID = type(craftRaw) == "string" and tonumber((strsplit("|", craftRaw))) or nil
    if spellID and spellID > 0 then DropSourceInspector.sharedRecipeLines(recipeSpellName(spellID), shift) end
end

-- what the background has worked out (tests, developer check)
function DropSourceInspector.SharedLinesStats()
    return { kept = sharedMemoN, waiting = #sharedQueue }
end

if ns.Tip and type(ns.Tip.Prefetch) == "table" then
    ns.Tip.Prefetch.item = function(id) DropSourceInspector.Prefetch("item", id) end
    ns.Tip.Prefetch.spell = function(id) DropSourceInspector.Prefetch("spell", id) end
end

-----------------------------------------------------------------------------
-- Crafted items, reagent use, all sources of an item
-----------------------------------------------------------------------------
-- reagents "id:n,..." -> "name have/need · ..." (up to 5)
function DropSourceInspector.composeReagentLine(reagStr, acc)
    if type(reagStr) ~= "string" or reagStr == "" then return nil end
    local parts = {}
    for pairStr in reagStr:gmatch("([^,]+)") do
        local ridStr, needStr = strsplit(":", pairStr)
        local rid = tonumber(ridStr)
        local need = tonumber(needStr) or 1
        if rid and rid > 0 and #parts < 5 then
            -- (an item the game says does not exist is left out)
            local name = itemFor(rid, acc)
            if name then
                local have = itemCount(rid, true)
                local cntCol = (have >= need) and "AEE26A" or "EA837E"
                parts[#parts + 1] = format("|cffEDF4F7%s|r |cff%s%d/%d|r", name, cntCol, have, need)
            end
        end
    end
    if #parts == 0 then return nil end
    return concat(parts, " |cff8398A6·|r ")
end

-- profession line, recipe source (a text or a list of texts), reagents line, learned
function DropSourceInspector.composeCraftedExtras(rawCraft, itemID, shift, acc)
    if type(rawCraft) ~= "string" or rawCraft == "" then return nil, nil, nil, false end
    local spellStr, profStr, skillStr, catKo, catEn, reagStr, srcKo, srcEn = strsplit("|", rawCraft)
    local spellID = tonumber(spellStr) or 0
    local profID = tonumber(profStr) or 0
    local skillLvl = tonumber(skillStr) or 0
    local lang = activeLocale()
    local learned = (spellID > 0) and DropSourceInspector.hasRecipeSpellLearned(spellID) or false
    local learnBadge = (spellID > 0)
        and (learned and format(" |cffAEE26A[%s]|r", EL("recipeDone")) or format(" |cffEA837E[%s]|r", EL("recipeMiss")))
        or ""

    local profName = DropSourceInspector.determineProfessionName(profID) or EL("srcProf")
    local skill = (skillLvl > 0) and format(" (%d)", skillLvl) or ""
    -- Korean text only on a Korean setting; English otherwise (never the other way round)
    local catName = (lang == "koKR") and ((catKo and catKo ~= "" and catKo) or catEn) or catEn
    local profLine
    if catName and catName ~= "" then
        profLine = format("|cff4BC8E8[%s]|r |cffEDF4F7%s%s|r |cff8398A6· %s|r%s", EL("srcProf"), profName, skill, catName, learnBadge)
    else
        profLine = format("|cff4BC8E8[%s]|r |cffEDF4F7%s%s|r%s", EL("srcProf"), profName, skill, learnBadge)
    end

    local rSrc = (lang == "koKR") and ((srcKo and srcKo ~= "" and srcKo) or srcEn) or srcEn
    rSrc = DropSourceInspector.determineFactionRecipeSource(rSrc)
    -- one line per source: with Shift every source of the recipe scroll itself
    local recipeParts = {}
    local full = (spellID > 0 and shift) and DropSourceInspector.recipeScrollSources(spellID, itemID, acc) or nil
    if full then
        for _, text in ipairs(full) do recipeParts[#recipeParts + 1] = text end
    elseif rSrc and rSrc ~= "" then
        recipeParts[#recipeParts + 1] = format("|cffF1BD57%s|r", rSrc)
    end
    -- the recipe scroll's shops and drops EzWoW users saw in the game (worked out in the background: until
    -- the first answer the recipe rows wait, acc.waitLines)
    if spellID > 0 then
        local spellName = recipeSpellName(spellID)
        local lines, ready = DropSourceInspector.sharedRecipeLines(spellName, shift)
        if not ready and acc then acc.waitLines = DropSourceInspector.sharedRecipeGuess(spellName, shift) end
        for _, row in ipairs(lines) do
            if type(row) == "table" and type(row[1]) == "string" and type(row[2]) == "string" then
                recipeParts[#recipeParts + 1] = format("|cffA7B9C5%s:|r |cffEDF4F7%s|r", row[1], row[2])
                for _, line in ipairs(type(row[3]) == "table" and row[3] or {}) do
                    if type(line) == "string" then recipeParts[#recipeParts + 1] = "|cffEDF4F7" .. line .. "|r" end
                end
            end
        end
    end
    local recipeSrcLine
    if #recipeParts == 1 then
        recipeSrcLine = recipeParts[1]
    elseif #recipeParts > 1 then
        recipeSrcLine = recipeParts
    end
    local reagLine = DropSourceInspector.composeReagentLine(reagStr, acc)
    return profLine, recipeSrcLine, reagLine, learned
end

function DropSourceInspector.composeReagentUsage(itemID)
    local raw = addon.ReagentUsageDB and addon.ReagentUsageDB[itemID]
    if type(raw) ~= "string" or raw == "" then return nil end
    local parts = {}
    for pairStr in raw:gmatch("([^,]+)") do
        local pidStr, cntStr = strsplit(":", pairStr)
        local profIDVal = tonumber(pidStr)
        local count = tonumber(cntStr) or 0
        if profIDVal and profIDVal > 0 and count > 0 and #parts < 4 then
            local pName = DropSourceInspector.determineProfessionName(profIDVal) or ("#" .. profIDVal)
            parts[#parts + 1] = format("|cffEDF4F7" .. EL("recipesFmt") .. "|r", pName, count)
        end
    end
    if #parts == 0 then return nil end
    return concat(parts, " |cff8398A6·|r ")
end

-- sources { text }, recipe source, reagents line, place key of the first source (negative: a dungeon)
-- (one source: the tooltip shows one "source" row since 2026-12-12; a second one only asked for names
-- nobody saw, and each name that came refilled the tooltip)
DropSourceInspector.MAX_SOURCES = 1
function DropSourceInspector.composeItemSources(itemID, itemLink, shift, acc)
    local most = DropSourceInspector.MAX_SOURCES
    local out = {}
    local primaryLocKey
    local craftedRaw = addon.CraftedItemDB and addon.CraftedItemDB[itemID]
    local profLine, recipeSrcLine, reagLine, learned
    if craftedRaw then
        profLine, recipeSrcLine, reagLine, learned = DropSourceInspector.composeCraftedExtras(craftedRaw, itemID, shift, acc)
        if profLine then out[#out + 1] = profLine end
        -- learned: no reagents line
        if learned then reagLine = nil end
    end

    local raw = addon.ItemSourceDB and addon.ItemSourceDB[itemID]
    if type(raw) == "string" and raw ~= "" then
        if raw:find("^FS:") and raw:find(";FS:") then
            local fsParts = {}
            for rec in raw:gmatch("([^;]+)") do
                local _, locStr, subStr, _, coordStr = strsplit(":", rec)
                local locID = tonumber(locStr) or 0
                local subID = tonumber(subStr) or 0
                local locName = DropSourceInspector.determineLocationName(locID)
                if locName then
                    if not primaryLocKey and locID > 0 then primaryLocKey = locID end
                    local skill = skillText(subID)
                    local rateTxt = (coordStr and coordStr ~= "") and coordStr or nil
                    local meta = (rateTxt and skill) and (rateTxt .. " · " .. skill) or (rateTxt or skill)
                    fsParts[#fsParts + 1] = format("|cffEDF4F7%s|r%s", locName, meta and format(" |cff8398A6(%s)|r", meta) or "")
                end
            end
            if #fsParts > 0 then
                out[#out + 1] = format("|cff4BC8E8[%s]|r %s", EL("srcFishing"), concat(fsParts, " |cff8398A6/|r "))
            end
        elseif raw:find("^G:") and raw:find(";G:") then
            local zones = {}
            local gProfID, gSkill = 0, 0
            for rec in raw:gmatch("([^;]+)") do
                local kind, locStr, subStr, extraStr, coordStr = strsplit(":", rec)
                if kind == "G" then
                    gProfID = tonumber(locStr) or gProfID
                    gSkill = tonumber(subStr) or gSkill
                    local zID = tonumber(extraStr) or 0
                    local zName = (zID > 0 and DropSourceInspector.determineLocationName(zID)) or DropSourceInspector.dataText(coordStr)
                    if zName then zones[#zones + 1] = zName end
                end
            end
            if gProfID > 0 and #zones > 0 then
                local profName = DropSourceInspector.determineProfessionName(gProfID) or EL("srcGather")
                local skill = (gSkill > 0) and format(" (%d)", gSkill) or ""
                out[#out + 1] = format("|cffAEE26A[%s]|r |cffEDF4F7%s%s|r |cff8398A6·|r |cffF1BD57%s|r", EL("srcGather"), profName, skill, concat(zones, ", "))
            end
        else
            -- shops seen in the game sell it: their line (shared records) stands for the vendors, the older
            -- vendor records are left out; only when that line is really shown
            local skipVendors = DropSourceInspector.sharedVendorLineShown(itemID, shift)
            for rec in raw:gmatch("([^;]+)") do
                if skipVendors and (rec:find("^V:") or rec:find("^VN:")) then
                    -- left out
                elseif #out < most and not (profLine and rec:find("^P:")) then
                    local text, locKey, drop = DropSourceInspector.composeSingleSourceRecord(rec, acc)
                    if locKey and not primaryLocKey then primaryLocKey = locKey end
                    if text and text ~= out[1] then
                        out[#out + 1] = text
                        if drop and acc then
                            acc.dropKeys = acc.dropKeys or {}
                            acc.dropKeys[#out] = drop
                        end
                    end
                end
            end
        end
    end

    -- quests that give it, from EzWoW users' records (when the data names no quest)
    if #out < most and not (type(raw) == "string" and (raw:find("^Q:") or raw:find(";Q:"))) then
        for _, questID in ipairs(DropSourceInspector.sharedQuestRewards(itemID) or {}) do
            if #out >= most then break end
            local title = questFor(questID, acc)
            if title then
                local done = DropSourceInspector.hasQuestCompleted(questID) and format(" |cffAEE26A[%s]|r", EL("collected")) or ""
                out[#out + 1] = format("|cffF1BD57[%s]|r |cffF1BD57%s|r%s", EL("srcQuest"), title, done)
            end
        end
    end
    local tm = _G.C_TransmogCollection
    if #out == 0 and tm and type(tm.GetItemInfo) == "function" then
        local ok, _, sourceID = pcall(tm.GetItemInfo, itemLink or itemID)
        sourceID = ok and Kit.Num(sourceID) or nil
        if sourceID and sourceID > 0 and type(tm.GetAppearanceSourceDrops) == "function" then
            local okD, drops = pcall(tm.GetAppearanceSourceDrops, sourceID)
            local first = okD and type(drops) == "table" and not Kit.IsSecret(drops) and drops[1]
            if type(first) == "table" then
                local inst, enc = plainName(first.instance), plainName(first.encounter)
                if inst and enc then
                    out[#out + 1] = format("|cffC9A4EF[%s]|r |cffEDF4F7%s|r |cff8398A6>|r |cffF1BD57%s|r", EL("srcDungeon"), inst, enc)
                elseif inst or enc then
                    out[#out + 1] = format("|cffC9A4EF[%s]|r |cffEDF4F7%s|r", EL("srcDungeon"), inst or enc)
                end
            end
        end
        -- nothing else known (new Forever items): the game's own kind of source from the appearance collection
        if #out == 0 and sourceID and sourceID > 0 and type(tm.GetSourceInfo) == "function" then
            local okI, info = pcall(tm.GetSourceInfo, sourceID)
            local sourceType = okI and type(info) == "table" and Kit.Num(info.sourceType) or nil
            local text = sourceType and sourceType > 0 and plainName(_G["TRANSMOG_SOURCE_" .. sourceType]) or nil
            if text then out[#out + 1] = format("|cff8398A6[%s]|r", text) end
        end
    end
    return out, recipeSrcLine, reagLine, primaryLocKey
end

-----------------------------------------------------------------------------
-- Dungeon collection: counted in the background (Kit.Job); a row shows "loading" until the first count of
-- a place is done and is filled in where it is (2026-11-26, user: a late line pushed the rows below it down).
-- A count is made again when what it depends on changed (Items.ver.collect); the old one shows meanwhile.
-----------------------------------------------------------------------------
addon._zcCache = addon._zcCache or {}
local zoneCounts = addon._zcCache       -- locKey -> { summary, missing, time, ver, done }
local zoneBusy = {}

-- summary text, the missing ones text (nil, nil: nothing to show)
function DropSourceInspector.countZoneCollection(locKey, rawZ)
    local locName = DropSourceInspector.determineLocationName(locKey)
    if not locName or locName == "" then return nil, nil end
    local itemsPart, recipesPart, questsPart = strsplit("|", rawZ)
    local totalItems, doneItems, totalRec, doneRec, totalQ, doneQ = 0, 0, 0, 0, 0, 0
    local missList = {}
    if itemsPart and itemsPart ~= "" then
        for idStr in itemsPart:gmatch("(%d+)") do
            local id = tonumber(idStr)
            if id and id > 0 then
                totalItems = totalItems + 1
                pause()
                if DropSourceInspector.verifyItemCollectionStatus(id, nil, true) == true then
                    doneItems = doneItems + 1
                elseif #missList < 3 then
                    local info, state = Kit.Items.Get(id)
                    if state == "ok" and info and info.name then
                        local q = info.quality
                        local qc = q and _G.ITEM_QUALITY_COLORS and _G.ITEM_QUALITY_COLORS[q]
                        local hex = (type(qc) == "table" and type(qc.hex) == "string") and qc.hex or "|cffEDF4F7"
                        missList[#missList + 1] = format("%s[%s]|r", hex, info.name)
                    end
                end
            end
        end
    end
    if recipesPart and recipesPart ~= "" then
        for pairStr in recipesPart:gmatch("([^,]+)") do
            local rItemStr, rSpellStr = strsplit(":", pairStr)
            local rItemID = tonumber(rItemStr) or 0
            local rSpellID = tonumber(rSpellStr) or 0
            if rSpellID > 0 then
                totalRec = totalRec + 1
                pause()
                if DropSourceInspector.hasRecipeSpellLearned(rSpellID) then
                    doneRec = doneRec + 1
                elseif #missList < 3 then
                    local rName
                    if rItemID > 0 then
                        local info, state = Kit.Items.Get(rItemID)
                        rName = state == "ok" and info and info.name or nil
                    end
                    if not rName and _G.C_Spell and type(_G.C_Spell.GetSpellName) == "function" then
                        local ok, n = pcall(_G.C_Spell.GetSpellName, rSpellID)
                        rName = ok and plainName(n) or nil
                    end
                    if rName then missList[#missList + 1] = format("|cff4BC8E8[%s]|r", rName) end
                end
            end
        end
    end
    if questsPart and questsPart ~= "" then
        for qStr in questsPart:gmatch("(%d+)") do
            local qid = tonumber(qStr)
            if qid and qid > 0 then
                totalQ = totalQ + 1
                pause()
                if DropSourceInspector.hasQuestCompleted(qid) then
                    doneQ = doneQ + 1
                elseif #missList < 3 then
                    local title = DropSourceInspector.questName(qid)
                    if title then missList[#missList + 1] = format("|cffF1BD57[%s]|r", title) end
                end
            end
        end
    end
    local total = totalItems + totalRec + totalQ
    if total <= 0 then return nil, nil end
    local done = doneItems + doneRec + doneQ
    local pct = floor((done / total) * 100 + 0.5)
    local pctCol = (pct == 100) and "AEE26A" or ((pct >= 50) and "F1BD57" or "4BC8E8")
    local parts = {}
    if totalItems > 0 then parts[#parts + 1] = format(EL("zcItemsFmt"), doneItems, totalItems) end
    if totalRec > 0 then parts[#parts + 1] = format(EL("zcRecipesFmt"), doneRec, totalRec) end
    if totalQ > 0 then parts[#parts + 1] = format(EL("zcQuestsFmt"), doneQ, totalQ) end
    local summary = format("|cffEDF4F7%s|r |cff%s%d%%|r |cff8398A6(%s)|r", locName, pctCol, pct, concat(parts, " · "))
    local missing
    if done < total and #missList > 0 then
        local rem = (total - done) - #missList
        missing = concat(missList, " |cff8398A6·|r ") .. ((rem > 0) and format(" |cff8398A6(+%d)|r", rem) or "")
    end
    return summary, missing
end

local function startZoneCount(locKey, rawZ)
    if zoneBusy[locKey] then return end
    local key = "EzWoW-Tooltip:zone:" .. locKey
    if Kit.JobBusy(key) then return end
    zoneBusy[locKey] = true
    local ver = Items.ver.collect
    local summary, missing
    local queued = Kit.Job(key, function()
        summary, missing = DropSourceInspector.countZoneCollection(locKey, rawZ)
    end, {
        budget = 3, combatBudget = 1,
        done = function(ok)
            zoneBusy[locKey] = nil
            local old = zoneCounts[locKey]
            if ok then
                zoneCounts[locKey] = { summary = summary, missing = missing, time = now(), ver = ver, done = true }
            elseif old then
                old.ver = ver
            else
                zoneCounts[locKey] = { time = now(), ver = ver, done = true }
            end
            if not old or not old.done or old.summary ~= summary then Items.Bump("zone") end
        end,
    })
    if not queued then zoneBusy[locKey] = nil end
end

-- summary, missing, pending (true: the first count of the place still runs)
function DropSourceInspector.resolveZoneCollectionSummary(locKey)
    locKey = Kit.Num(locKey)
    if not locKey or locKey == 0 then return nil, nil, false end
    local rawZ = addon.ZoneCollectDB and addon.ZoneCollectDB[locKey]
    if type(rawZ) ~= "string" or rawZ == "" then return nil, nil, false end
    local c = zoneCounts[locKey]
    if not c or c.ver ~= Items.ver.collect then startZoneCount(locKey, rawZ) end
    if c and c.done then return c.summary, c.missing, false end
    return nil, nil, zoneBusy[locKey] == true
end

-----------------------------------------------------------------------------
-- Exports (other files of this addon, the unit rows, other EzWoW addons read some of them)
-----------------------------------------------------------------------------
-- (old shape: always a text; "NPC #id" only when nothing is known and no look-up runs)
function DropSourceInspector.determineNpcName(npcID)
    npcID = Kit.Num(npcID)
    if not npcID or npcID <= 0 then return nil end
    local name, pending = DropSourceInspector.npcName(npcID)
    if name then return name end
    if pending then return LOADING() end
    return format("NPC #%d", npcID)
end
function DropSourceInspector.determineQuestName(questID)
    questID = Kit.Num(questID)
    if not questID or questID <= 0 then return nil end
    local title, pending = DropSourceInspector.questName(questID)
    if title then return title end
    if pending then return LOADING() end
    return format("#%d", questID)
end
function DropSourceInspector.determineReagentName(itemID)
    itemID = Kit.Num(itemID)
    if not itemID or itemID <= 0 then return nil end
    return DropSourceInspector.itemName(itemID) or LOADING()
end

addon.StripColors = DropSourceInspector.cleanColors
addon.FormatCraftedExtras = function(raw, itemID)
    local shift = ns.Tip and ns.Tip.ShiftDown and ns.Tip.ShiftDown() or false
    return DropSourceInspector.composeCraftedExtras(raw, itemID, shift)
end
addon.ResolveLocationName = DropSourceInspector.determineLocationName
addon.ResolveNpcName = DropSourceInspector.determineNpcName
addon.ResolveObjectName = DropSourceInspector.determineObjectName
addon.ResolveQuestName = DropSourceInspector.determineQuestName
addon.ResolveReagentName = DropSourceInspector.determineReagentName
addon.ResolveProfessionName = DropSourceInspector.determineProfessionName
addon.IsQuestCompleted = DropSourceInspector.hasQuestCompleted
addon.IsRecipeSpellLearned = DropSourceInspector.hasRecipeSpellLearned
addon.AppendDualNameToTitle = DropSourceInspector.appendDualNameToTitle
addon.CheckItemCollectionStatus = DropSourceInspector.verifyItemCollectionStatus
addon.FormatReagentUsage = DropSourceInspector.composeReagentUsage
addon.FormatItemSources = function(itemID, link)
    local shift = ns.Tip and ns.Tip.ShiftDown and ns.Tip.ShiftDown() or false
    return DropSourceInspector.composeItemSources(itemID, link, shift)
end
addon.QueryItemCountSafe = (_G.C_Item and _G.C_Item.GetItemCount) or _G.GetItemCount
addon.GetZoneCollectionSummary = DropSourceInspector.resolveZoneCollectionSummary
-- what the rows read (for a row provider of another addon, read only)
addon.ItemsData = DropSourceInspector

-- Names for the shared "drops from" records (creatures and objects), in the player's language, from this
-- addon's name tables (a name looked up in the background shows once it is known)
function DropSourceInspector.sharedSourceName(kind, id)
    id = Kit.Num(id)
    if not id or id <= 0 then return nil end
    if kind == "object" then return DropSourceInspector.determineObjectName(id) end
    if kind == "npc" then return (DropSourceInspector.npcName(id)) end
    return nil
end

do
    local share = _G.EzWoW_Share
    if type(share) == "table" then
        share.nameResolvers = share.nameResolvers or {}
        table.insert(share.nameResolvers, DropSourceInspector.sharedSourceName)
    end
end

-----------------------------------------------------------------------------
-- Shared Data (optional EzWoW-Data)
-- The tables come from Data\SourceDB.lua. When EzWoW-Data is installed and its table format is the one this
-- file understands, a table is pointed at the shared copy once its module has loaded, only when the bundled
-- one is missing or empty (the bundled table comes with every release). This addon's own modules are loaded
-- right after login only when a bundled table they stand in for is missing or empty (never during combat;
-- EzWoW-Data runs a load asked for in combat when combat ends). The name modules are large: used once
-- another addon loaded them. Rows only read addon.<table>; nothing is ever loaded from a fill.
-----------------------------------------------------------------------------
local SHARED_FORMAT = 2
local SHARED_TABLES = {
    Core = { instances = "InstanceMapDB" },
    ItemSources = { sources = "ItemSourceDB", tokens = "TokenRewardDB", mounts = "MountItemDB",
                    pets = "PetItemDB", toys = "ToyItemDB", zoneCollect = "ZoneCollectDB" },
    NpcInfo = { npcInfo = "NpcSourceDB", questSources = "QuestSourceDB" },
    Crafting = { crafted = "CraftedItemDB", spells = "RecipeSpellDB", reagentUsage = "ReagentUsageDB",
                 recipeItems = "RecipeItemDB" },
    NameExtras = { spell_koKR = "SpellNameDB_koKR", spell_enUS = "SpellNameDB_enUS", fromEn = "DualNameTitleDB" },
    ["Names-koKR"] = { npc = "NpcNameDB_koKR", object = "ObjectNameDB_koKR", quest = "QuestNameDB_koKR",
                       item = "ReagentNameDB_koKR" },
    ["Names-enUS"] = { npc = "NpcNameDB_enUS", object = "ObjectNameDB_enUS", quest = "QuestNameDB_enUS",
                       item = "ReagentNameDB_enUS" },
}
local SHARED_LOAD = { "ItemSources", "NpcInfo", "Crafting", "NameExtras" }
local SHARED_IF_LOADED = { "Core", "Names-koKR", "Names-enUS" }

function DropSourceInspector.sharedDataAPI()
    local D = _G.EzWoW_Data
    if type(D) ~= "table" or D.formatVersion ~= SHARED_FORMAT then return nil end
    for _, fn in ipairs({ "Load", "Peek", "OnModuleLoaded" }) do
        if type(D[fn]) ~= "function" then return nil end
    end
    return D
end

function DropSourceInspector.useSharedModule(moduleName, m)
    if type(m) ~= "table" or (moduleName ~= "Core" and m.formatVersion ~= SHARED_FORMAT) then return end
    local changed = false
    for sharedName, ownName in pairs(SHARED_TABLES[moduleName] or {}) do
        local t = m[sharedName]
        local own = addon[ownName]
        if type(t) == "table" and (type(own) ~= "table" or next(own) == nil) then
            addon[ownName] = t
            changed = true
        end
    end
    -- (indexes made from a replaced table are made again: their source differs now)
    if changed then
        mapNameCache = {}
        Items.Bump("index")
        Kit.Defer("EzWoW-Tooltip:index-shared", DropSourceInspector.prepareLookups)
    end
end

function DropSourceInspector.watchSharedModules()
    local D = DropSourceInspector.sharedDataAPI()
    if not D then return end
    for _, moduleName in ipairs(SHARED_IF_LOADED) do
        pcall(D.OnModuleLoaded, moduleName, DropSourceInspector.useSharedModule)
    end
end

function DropSourceInspector.needsSharedModule(moduleName)
    for _, ownName in pairs(SHARED_TABLES[moduleName] or {}) do
        local own = addon[ownName]
        if type(own) ~= "table" or next(own) == nil then return true end
    end
    return false
end

function DropSourceInspector.loadSharedData()
    local D = DropSourceInspector.sharedDataAPI()
    if not D then return end
    for _, moduleName in ipairs(SHARED_LOAD) do
        if DropSourceInspector.needsSharedModule(moduleName) then
            pcall(D.Load, moduleName, function(_, ok)   -- (at login only, never from a fill)
                if not ok then return end
                local isOk, m = pcall(D.Peek, moduleName)
                if isOk then DropSourceInspector.useSharedModule(moduleName, m) end
            end)
        end
    end
end

-----------------------------------------------------------------------------
-- Events: what changes the data (bumped at most once a frame)
-----------------------------------------------------------------------------
local COLLECT_EVENTS = { "NEW_MOUNT_ADDED", "COMPANION_LEARNED", "NEW_PET_ADDED", "PET_JOURNAL_LIST_UPDATE",
    "TOYS_UPDATED", "NEW_TOY_ADDED", "TRANSMOG_COLLECTION_UPDATED", "TRANSMOG_COLLECTION_SOURCE_ADDED",
    "NEW_RECIPE_LEARNED", "LEARNED_SPELL_IN_TAB", "SKILL_LINES_CHANGED", "TRADE_SKILL_LIST_UPDATE",
    "QUEST_TURNED_IN", "PLAYER_EQUIPMENT_CHANGED" }
local BAG_EVENTS = { "BAG_UPDATE_DELAYED", "PLAYERBANKSLOTS_CHANGED", "BANKFRAME_OPENED", "PLAYERREAGENTBANKSLOTS_CHANGED" }

local DataEvents = {}
for _, ev in ipairs(COLLECT_EVENTS) do
    Kit.On(DataEvents, ev, function() Items.BumpSoon("collect") end)
end
for _, ev in ipairs(BAG_EVENTS) do
    Kit.On(DataEvents, ev, function()
        Items.BumpSoon("bags")
        Items.BumpSoon("collect")
    end)
end

do
    local share = _G.EzWoW_Share
    if type(share) == "table" and type(share.RegisterCallback) == "function" then
        share.RegisterCallback("EzWoW-Tooltip:items", function(kinds)
            if type(kinds) ~= "table" then return end
            if kinds.rewards or kinds.W then
                rewardGeneration = rewardGeneration + 1
                local idx = index.questRewards
                if idx then idx.dirty = true end
                Kit.Defer("EzWoW-Tooltip:index-rewards", function() DropSourceInspector.Build("questRewards") end)
            end
            if kinds.drops or kinds.vendors or kinds.M or kinds.P or kinds.names or kinds.tooltip then
                Items.BumpSoon("share")
            end
        end)
        if type(share.OnLookupReady) == "function" then
            share.OnLookupReady("EzWoW-Tooltip:lines", function(name)
                if name == "drops" or name == "vendors" or name == "scrolls" or name == "npcSpots" then
                    Items.BumpSoon("share")
                end
            end)
        end
    end
end

pcall(DropSourceInspector.watchSharedModules)
Kit.On(DataEvents, "PLAYER_LOGIN", function()
    DropSourceInspector.loadSharedData()
    -- every index for the item rows, in the background, before the first tooltip asks for it
    if C_Timer and C_Timer.After then
        C_Timer.After(2, function() DropSourceInspector.prepareLookups() end)
    else
        DropSourceInspector.prepareLookups()
    end
end)
