--===========================================================================
-- EzWoW - Tooltip
-- Modules/LinksAndIDs.lua : title decorations (icon, Korean / English name, quality border) and the ID and
-- mount rows (row providers of our block)
--===========================================================================
-- The game's first row is edited in the post-call of each fill, before the game shows the tooltip (an icon
-- before it, the name in the other language after it); the game writes that row again on every fill, so the
-- edit is made again with it and never moves a row. Everything else here is a row of our block:
-- * ID rows (items, spells, auras, quest links) when "always show IDs" is on or Shift / Ctrl / Alt is
--   held (a modifier draws only our block again).
-- * The mount rows of a mount aura (where it comes from, collected, its description).
-- KeepItemLines (Core/Base.lua) runs first in an item fill: a one-line "retrieving" answer of an item shown
-- a moment ago gets its game rows back.
-- Nothing here shows, hides, re-owns or refreshes a tooltip.
local addonName, ns = ...
local type, pairs, ipairs, tonumber, tostring, select, pcall = type, pairs, ipairs, tonumber, tostring, select, pcall
local Kit = ns.Kit

local EntryIdentifierAppender = ns.EntryIdentifierAppender or {}
ns.EntryIdentifierAppender = EntryIdentifierAppender
local platformHelper = ns.compat
local bus = ns.events
local addon = EzWoW_Tooltip

local issecret, nosecret, anysecret = platformHelper.issecret, platformHelper.nosecret, platformHelper.anysecret
local GetItemInfo, GetItemInfoInstant = platformHelper.GetItemInfo, platformHelper.GetItemInfoInstant
local GetItemQualityColor = platformHelper.GetItemQualityColor
local GetSpellTexture = platformHelper.GetSpellTexture
local resolveQuestLevel = platformHelper.GetQuestLevel
local format = string.format

-----------------------------------------------------------------------------
-- Prefix Title Icon
-----------------------------------------------------------------------------

function EntryIdentifierAppender.prefixTitleIcon(tip, tex)
    tex = nosecret(tex)
    if not tex or tex == "" or not tip then return end
    local tipName = tip.GetName and tip:GetName()
    if type(tipName) ~= "string" or issecret(tipName) then return end
    local line1 = _G[tipName .. "TextLeft1"]
    local titleText = line1 and nosecret(line1:GetText())
    if not titleText or titleText == "" then return end
    local tag = format("|T%s:16:16:0:0:32:32:2:30:2:30|t ", tostring(tex))
    if not titleText:find("^|T") then
        line1:SetFormattedText("%s%s", tag, titleText)
    end
end

-----------------------------------------------------------------------------
-- Extract Item Quality
-----------------------------------------------------------------------------

-- The game forgets an item's data now and then and has it back a moment later (2026-12-01, user video: the white
-- border of an equipped bag's tooltip went off and on every few refills). The quality seen last stays.
local qualitySeen = {}
function EntryIdentifierAppender.extractItemQuality(link)
    link = nosecret(link)
    if not link then return nil, nil end
    local _, _, quality, _, _, _, _, _, _, tex = GetItemInfo(link)
    quality = nosecret(quality)
    local itemID = tonumber(tostring(link):match("item:(%d+)")) or tonumber(link)
    if not tex then
        tex = select(5, GetItemInfoInstant(link))
    end
    if not quality and itemID and C_Item and C_Item.GetItemQualityByID then
        local ok, q = pcall(C_Item.GetItemQualityByID, itemID)
        if ok then quality = tonumber(nosecret(q)) end
    end
    if not quality then
        -- (links name their color by the quality: |cnIQ1:|Hitem:...)
        quality = tonumber((tostring(link):match("|cnIQ(%d+):")))
    end
    if not quality then
        local hex = tostring(link):match("|c([%x]+)|H")
        if hex and #hex >= 8 then
            local rgb = hex:sub(3):lower()
            for q = 0, 8 do
                local _, _, _, qHex = GetItemQualityColor(q)
                if qHex and qHex:lower():find(rgb, 1, true) then
                    quality = q
                    break
                end
            end
        end
    end
    if itemID then
        if quality then qualitySeen[itemID] = quality else quality = qualitySeen[itemID] end
    end
    return quality, tex
end

function EntryIdentifierAppender.onItemTooltip(tip, link)
    link = link or select(2, platformHelper.GetTooltipItem(tip))
    if not link or issecret(link) then return end
    local quality, tex = EntryIdentifierAppender.extractItemQuality(link)
    local cfg = addon.db and addon.db.item or {}
    if cfg.coloredItemBorder then
        quality = nosecret(quality)
        if quality and quality >= 0 then
            local r, g, b = GetItemQualityColor(quality)
            bus:trigger("tooltip.style.border.color", tip, r, g, b)
        elseif addon.db and addon.db.general and addon.db.general.borderColor then
            bus:trigger("tooltip.style.border.color", tip, unpack(addon.db.general.borderColor))
        end
    end
    if cfg.showItemIcon and tex then
        EntryIdentifierAppender.prefixTitleIcon(tip, tex)
    end
end

-- the title of an item: icon, quality border, the name in the other language
function EntryIdentifierAppender.decorateItem(tip, link)
    EntryIdentifierAppender.onItemTooltip(tip, link)
    local itemID = type(link) == "string" and tonumber(link:match("item:(%d+)")) or nil
    if addon.AppendDualNameToTitle then addon.AppendDualNameToTitle(tip, "item", itemID) end
end

-- The item post-call: the game rows kept first, then the title decorated in the fill itself (the game lays
-- the title out with it right after; never held for the show delay, which would edit a title already laid
-- out), then the signal others listen to (the model preview of the unit side leaves).
platformHelper.AddTooltipPostCall("Item", "OnTooltipSetItem", function(tip, data)
    if not addon.IsDecoratableTooltip(tip) then return end
    -- the game's one-line "retrieving" answer for an item shown in full a moment ago: its rows stay
    -- (Core/Base.lua KeepItemLines); before anything of this addon is added
    local okKeep, kept = false, false
    if addon.KeepItemLines then okKeep, kept = pcall(addon.KeepItemLines, tip, data) end
    -- a comparison tooltip left at that line: shown again once the item's data is there (Core/Base.lua)
    if not (okKeep and kept) and addon.WatchCompareStub then pcall(addon.WatchCompareStub, tip, data) end
    local _, link = platformHelper.GetTooltipItem(tip, data)
    if link then
        EntryIdentifierAppender.decorateItem(tip, link)
        bus:trigger("tooltip:item", tip, link)
    end
end)

-- An item shown inside another tooltip (an embedded item frame): its rows go on the tooltip it sits in,
-- when that one shows no item of its own.
if type(_G.EmbeddedItemTooltip_OnTooltipSetItem) == "function" then
    hooksecurefunc("EmbeddedItemTooltip_OnTooltipSetItem", function(sub)
        if type(sub) ~= "table" or type(sub.GetParent) ~= "function" then return end
        local okP, parentFrame = pcall(sub.GetParent, sub)
        if not okP or not addon.IsDecoratableTooltip(parentFrame) then return end
        local own = type(parentFrame.GetPrimaryTooltipData) == "function" and select(2, pcall(parentFrame.GetPrimaryTooltipData, parentFrame))
        local itemType = Enum and Enum.TooltipDataType and Enum.TooltipDataType.Item
        if type(own) == "table" and not issecret(own) and nosecret(own.type) == itemType then return end
        local inner = type(sub.Tooltip) == "table" and sub.Tooltip or sub
        local okD, data = false, nil
        if type(inner.GetPrimaryTooltipData) == "function" then okD, data = pcall(inner.GetPrimaryTooltipData, inner) end
        if okD and type(data) == "table" and not issecret(data) then
            bus:trigger("tooltip:block", parentFrame, "item", data)
        end
    end)
end

-----------------------------------------------------------------------------
-- Spells: background and border colours, icon, the other language's name
-----------------------------------------------------------------------------

function EntryIdentifierAppender.onSpellTooltip(tip, spellId)
    local activeCfg = addon.db and addon.db.spell or {}
    if activeCfg.background then
        local c = activeCfg.background
        bus:trigger("tooltip.style.bg.color", tip, c[1], c[2], c[3], c[4])
    end
    if activeCfg.borderColor then
        local c = activeCfg.borderColor
        bus:trigger("tooltip.style.border.color", tip, c[1], c[2], c[3], c[4])
    end
    if activeCfg.showIcon then
        spellId = nosecret(spellId) or select(2, platformHelper.GetTooltipSpell(tip))
        EntryIdentifierAppender.prefixTitleIcon(tip, GetSpellTexture(spellId))
    end
end

-- (decorated in the fill like items; the signal after it is for the others listening)
platformHelper.AddTooltipPostCall("Spell", "OnTooltipSetSpell", function(tip, data)
    if not addon.IsDecoratableTooltip(tip) then return end
    local _, spellId = platformHelper.GetTooltipSpell(tip, data)
    EntryIdentifierAppender.onSpellTooltip(tip, spellId)
    if addon.AppendDualNameToTitle then addon.AppendDualNameToTitle(tip, "spell", tonumber(nosecret(spellId))) end
    bus:trigger("tooltip:spell", tip, spellId)
end)

-- quest links: the title in the other language
platformHelper.AddTooltipPostCall("Quest", nil, function(tip, data)
    if not addon.IsDecoratableTooltip(tip) or type(data) ~= "table" or issecret(data) then return end
    local questID = tonumber(nosecret(data.id))
    if questID and questID > 0 and addon.AppendDualNameToTitle then addon.AppendDualNameToTitle(tip, "quest", questID) end
end)

-- auras: the spell's icon before the title (no aura API: works in combat)
platformHelper.AddTooltipPostCall("UnitAura", nil, function(tip, data)
    if not addon.IsDecoratableTooltip(tip) or type(data) ~= "table" or issecret(data) then return end
    EntryIdentifierAppender.onAuraTooltip(tip, data.id)
end)

-- (also called from the unit side's aura post-call; only the icon: the rows come from the providers below)
function EntryIdentifierAppender.onAuraTooltip(tip, spellId)
    spellId = tonumber(nosecret(spellId))
    if not tip or not spellId then return end
    if addon.db and addon.db.spell and addon.db.spell.showIcon then
        EntryIdentifierAppender.prefixTitleIcon(tip, GetSpellTexture(spellId))
    end
end

if ItemRefTooltip and ItemRefTooltip.SetHyperlink then
    hooksecurefunc(ItemRefTooltip, "SetHyperlink", function(tip, link)
        link = nosecret(link)
        if type(link) ~= "string" or not (addon.db and addon.db.quest and addon.db.quest.coloredQuestBorder) then return end
        local schema, entityID, level = link:match("|?H?(%a+):(%d+):([%-%d]+)")
        if schema and schema:lower() == "quest" then
            level = tonumber(level)
            if not level or level < 0 then
                level = resolveQuestLevel(tonumber(entityID))
            end
            local colorRGB = GetQuestDifficultyColor(level and level > 0 and level or UnitLevel("player"))
            if colorRGB then
                bus:trigger("tooltip.style.border.color", tip, colorRGB.r, colorRGB.g, colorRGB.b)
            end
        end
    end)
end

-----------------------------------------------------------------------------
-- ID rows
-----------------------------------------------------------------------------
local ID_LABELS = {
    item        = ID or "ID",
    spell       = STAT_CATEGORY_SPELL or "Spell",
    aura        = STAT_CATEGORY_SPELL or "Spell",
    quest       = QUESTS_LABEL or "Quest",
    achievement = ACHIEVEMENT_BUTTON or "Achievement",
    npc         = "NPC",
}

local function modifierDown(fnName)
    local fn = _G[fnName]
    if type(fn) ~= "function" then return false end
    local ok, down = pcall(fn)
    return ok and Kit.Bool(down) == true
end

function EntryIdentifierAppender.wantIDRow()
    local gen = addon.db and addon.db.general
    return (gen and gen.alwaysShowIdInfo) or modifierDown("IsShiftKeyDown") or modifierDown("IsControlKeyDown")
        or modifierDown("IsAltKeyDown")
end

function EntryIdentifierAppender.idRowText(kind, rawId)
    local label = rawget(addon.L, kind .. ".id") or ID_LABELS[kind] or ID or "ID"
    return format("%s: |cffffffff%s|r", label, tostring(rawId))
end

local function idRow(kind, id)
    return { text = EntryIdentifierAppender.idRowText(kind, id), r = 1, g = 0.82, b = 0 }
end

-- the recipe a recipe result tooltip shows (its spell row under the item's own ID)
local RECIPE_GETTERS = { GetRecipeResultItem = true, GetRecipeReagentItem = false }
local function recipeOf(tip)
    if type(tip) ~= "table" or type(tip.GetPrimaryTooltipInfo) ~= "function" then return nil end
    local ok, info = pcall(tip.GetPrimaryTooltipInfo, tip)
    if not ok or type(info) ~= "table" or issecret(info) then return nil end
    local getter = nosecret(info.getterName)
    local args = info.getterArgs
    if not (getter and RECIPE_GETTERS[getter]) or type(args) ~= "table" then return nil end
    return tonumber(nosecret(args[1]))
end

local function npcOf(guid)
    if type(guid) ~= "string" then return nil end
    local kind, npcId = guid:match("^(%a+)%-[^%-]*%-[^%-]*%-[^%-]*%-[^%-]*%-(%d+)")
    if kind == "Creature" or kind == "Vehicle" then return tonumber(npcId) end
    return nil
end
EntryIdentifierAppender.npcOf = npcOf

local function modifierState()
    return (modifierDown("IsControlKeyDown") and "c" or "") .. (modifierDown("IsAltKeyDown") and "a" or "")
        .. ((addon.db and addon.db.general and addon.db.general.alwaysShowIdInfo) and "1" or "0")
end

local idSpec = {
    -- (an NPC's ID row is a unit row: Modules/Units/Rows.lua)
    id = "EzWoW-Tooltip:id", api = 1, kinds = { "item", "spell", "aura", "quest" }, slot = "id", builtin = true,
    version = function() return addon.GetActiveLocale() .. modifierState() end,
    rows = function(ctx)
        if not EntryIdentifierAppender.wantIDRow() then return nil end
        local kind = ctx.kind
        if not ctx.id then return nil end
        local out = { idRow(kind, ctx.id) }
        if kind == "item" then
            local recipe = recipeOf(ctx.tip)
            if recipe and recipe > 0 then out[2] = idRow("spell", recipe) end
        end
        return out
    end,
}
addon.RegisterProvider(idSpec)

-- Ctrl / Alt pressed or let go: the ID rows follow (Shift is handled by the block itself)
Kit.On(EntryIdentifierAppender, "MODIFIER_STATE_CHANGED", function(_, _, key)
    if key ~= "LCTRL" and key ~= "RCTRL" and key ~= "LALT" and key ~= "RALT" then return end
    local gen = addon.db and addon.db.general
    if gen and gen.alwaysShowIdInfo then return end
    if ns.Block and ns.Block.OnShift then ns.Block.OnShift() end
end)

-- a quest log title's tooltip (the game writes it by hand: no tooltip data) gets the quest's ID row
if type(_G.QuestMapLogTitleButton_OnEnter) == "function" then
    hooksecurefunc("QuestMapLogTitleButton_OnEnter", function(btn)
        local questID = type(btn) == "table" and tonumber(nosecret(btn.questID)) or nil
        if questID and questID > 0 and GameTooltip and addon.IsDecoratableTooltip(GameTooltip) then
            bus:trigger("tooltip:block", GameTooltip, "quest", { id = questID, ezQuestLog = true })
        end
    end)
end

-----------------------------------------------------------------------------
-- Mount auras: where the mount comes from, whether it is collected (read when shown), its description
-----------------------------------------------------------------------------
local mountBySpell

local mountSpec = {
    id = "EzWoW-Tooltip:mount", api = 1, kinds = "aura", slot = "mount", builtin = true,
    ready = function() return mountBySpell ~= nil end,
    -- (the mount table, made in the background after login)
    prepare = function(pause)
        local journal = _G.C_MountJournal
        local out = {}
        if journal and type(journal.GetMountIDs) == "function" and type(journal.GetMountInfoByID) == "function" then
            local ok, ids = pcall(journal.GetMountIDs)
            for _, mountID in ipairs(ok and type(ids) == "table" and ids or {}) do
                local okI, _, spellID = pcall(journal.GetMountInfoByID, mountID)
                spellID = okI and Kit.Num(spellID) or nil
                if spellID then out[spellID] = mountID end
                pause()
            end
        end
        mountBySpell = out
    end,
    version = function() return addon.GetActiveLocale() end,
    rows = function(ctx)
        local journal = _G.C_MountJournal
        local mountID = mountBySpell and mountBySpell[ctx.id]
        if not mountID or not journal or type(journal.GetMountInfoExtraByID) ~= "function" then return nil end
        local okExtra, _, desc, source = pcall(journal.GetMountInfoExtraByID, mountID)
        if not okExtra then return nil end
        local out = { { text = " ", r = 1, g = 1, b = 1 } }
        source, desc = Kit.Str(source), Kit.Str(desc)
        if source and source ~= "" then out[#out + 1] = { text = source, r = 1, g = 1, b = 1 } end
        -- (read now: a mount learned since login)
        local okInfo, _, _, _, _, _, _, _, _, _, _, collected = pcall(journal.GetMountInfoByID, mountID)
        if okInfo and Kit.Bool(collected) == true then
            out[#out + 1] = { text = COLLECTED or "Collected", r = 0.1, g = 1, b = 0.1 }
        end
        if desc and desc ~= "" then out[#out + 1] = { text = desc, r = 1, g = 0.82, b = 0, wrap = true } end
        return out
    end,
}
addon.RegisterProvider(mountSpec)
EntryIdentifierAppender.mountSpec = mountSpec
