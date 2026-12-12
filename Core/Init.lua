--===========================================================================
-- EzWoW - Tooltip
-- Core/Init.lua : saved settings (account or per character), numbered moves of old values, reset
--===========================================================================
-- EzWoW_TooltipDB (account) holds the settings and this addon's data (auction prices, aura casters, the
-- window's place ...); EzWoW_TooltipPerCharDB holds a character's own settings while the account setting
-- "per character" is on. The key names are the ones of every earlier release: users keep their settings,
-- and other EzWoW addons read some of them (Bags, BestGearFinder, ProfessionRecipes, SmartFishing,
-- ErrorCatcher).
-- * Old values are moved once each by numbered steps (Kit.Migrate, marks in kitSteps); every load also
--   fixes values that cannot be used (sanitize).
-- * A reset gives every setting its default again and keeps the language and all data keys.
-- * Switching "per character" never replaces the saved tables (other addons hold them).
local addonName, ns = ...
local type, pairs, ipairs, tonumber, tostring, next = type, pairs, ipairs, tonumber, tostring, next
local Kit = ns.Kit
local addon = _G.EzWoW_Tooltip
local bus = ns.events

local CoreBootstrap = ns.CoreBootstrap or {}
ns.CoreBootstrap = CoreBootstrap
local Settings = {}
ns.Settings = Settings
addon.Settings = Settings

local DEFAULT_STATUSBAR_TEX = addon.MEDIA .. "StatusBar"

-- keys of the account table that are data, not settings: never copied per character, kept by a reset
Settings.DATA_KEYS = {
    "auctionPrices", "auctionTimes", "auctionLastScan", "auctionQuantities", "auctionQuantityTime",
    "auctionReplicateAt", "migratedEquipCompare", "equipCompareDefaultOff", "equipCompareCVarSet",
    "EzWoWBagsPriceScopes", "auraCasters", "windowPos", "layoutDump", "kitSteps",
}

-- values that cannot be used are fixed on every load (not a one-time move)
function CoreBootstrap.sanitizeSavedConfig(configTbl)
    local gen = type(configTbl) == "table" and configTbl.general
    if type(gen) ~= "table" then return end
    local barTex = gen.statusbarTexture
    if type(barTex) == "string" then
        if barTex:find("\\EzWoW_Tooltip\\", 1, true) then
            gen.statusbarTexture = (barTex:gsub("\\EzWoW_Tooltip\\", "\\" .. (addonName or "EzWoW-Tooltip") .. "\\"))
        elseif not barTex:find("\\", 1, true) then
            gen.statusbarTexture = DEFAULT_STATUSBAR_TEX
        end
    end
    if type(gen.scale) == "string" then gen.scale = tonumber(gen.scale) or 1 end
    if gen.borderCorner ~= "angular" and gen.borderCorner ~= "default" then gen.borderCorner = "angular" end
end

local LEGACY_CURSOR = { BOTTOMRIGHT = "topLeft", BOTTOM = "topCenter", BOTTOMLEFT = "topRight",
                        TOPRIGHT = "bottomLeft", TOP = "bottomCenter", TOPLEFT = "bottomRight" }

-- numbered one-time moves (each runs once per table; a failed one runs again next time)
Settings.STEPS = {
    -- 1: the show delay's old default 0.25 s became 0.1 s (2026-11-27: tooltips came up later than the
    --    game's own); a value chosen after that change stays (older versions marked it hoverDelayFrom025)
    [1] = function(db)
        local gen = db.general
        if type(gen) ~= "table" then return true end
        if gen.hoverDelayFrom025 == nil then
            if tonumber(gen.hoverDelay) == 0.25 then gen.hoverDelay = 0.1 end
            gen.hoverDelayFrom025 = true
        end
        return true
    end,
    -- 2: the old ways to say "follow the mouse": position "cursorRight" and a bare corner (cp) become
    --    position "cursor" with a direction
    [2] = function(db)
        local gen = db.general
        local anc = type(gen) == "table" and gen.anchor
        if type(anc) ~= "table" then return true end
        if anc.position == "cursorRight" then
            anc.position = "cursor"
            if anc.cursorDir == nil then anc.cursorDir = "bottomRight" end
        end
        if anc.position == "cursor" and anc.cursorDir == nil and type(anc.cp) == "string" then
            anc.cursorDir = LEGACY_CURSOR[anc.cp] or "topRight"
        end
        return true
    end,
    -- 3: a tooltip goes the moment the mouse leaves its thing (2026-12-03, user: "대상에서 떼면 바로 없어지게"):
    --    the fade-out a saved setting still had on is turned off once; turning it on again later stays
    [3] = function(db)
        local gen = db.general
        if type(gen) ~= "table" then return true end
        if gen.fadeOut ~= nil then gen.fadeOut = false end
        return true
    end,
    -- 4: the card's background was 0.92 opaque and the window behind showed through (2026-12-12 user
    --    screenshot): the old default becomes 0.97; a value the player chose stays
    [4] = function(db)
        local function lift(c, key)
            if type(c) == "table" and type(c[key]) == "number" and math.abs(c[key] - 0.92) < 0.001 then c[key] = 0.97 end
        end
        if type(db.general) == "table" then lift(db.general.background, 4) end
        if type(db.spell) == "table" then lift(db.spell.background, 4) end
        if type(db.unit) == "table" then
            for _, who in ipairs({ "player", "npc" }) do
                if type(db.unit[who]) == "table" then lift(db.unit[who].background, "alpha") end
            end
        end
        return true
    end,
}

-- settings keys only: price, caster and window data stay in the account table
function CoreBootstrap.settingsView(srcTbl, schemaTbl)
    local out = {}
    for k in pairs(schemaTbl) do out[k] = srcTbl[k] end
    return out
end

-- a character table keeps settings keys only (older versions copied data into it)
function CoreBootstrap.dropDataKeys(charTbl, schemaTbl)
    if type(charTbl) ~= "table" then return end
    for k in pairs(charTbl) do
        if schemaTbl[k] == nil and k ~= "kitSteps" then charTbl[k] = nil end
    end
end

local function savedTable(name)
    local t = _G[name]
    if type(t) ~= "table" or Kit.IsSecret(t) then
        t = {}
        _G[name] = t
    end
    return t
end

local loaded = false
function Settings.IsLoaded() return loaded end

-- the table the addon reads its settings from (addon.db)
function Settings.Rebuild()
    local account, char = savedTable("EzWoW_TooltipDB"), savedTable("EzWoW_TooltipPerCharDB")
    if type(account.general) == "table" and account.general.SavedVariablesPerCharacter then
        CoreBootstrap.dropDataKeys(char, addon.defaultDB)
        addon.db = addon:MergeVariable(addon.DeepCopy(CoreBootstrap.settingsView(account, addon.defaultDB)), char)
    else
        addon.db = account
    end
    return addon.db
end

local function announce()
    bus:trigger("tooltip:variables:loaded")
    bus:trigger("EZWOW_TOOLTIP_GENERAL_INIT")
end

function Settings.Load()
    local defaults = addon.defaultDB
    local account, char = savedTable("EzWoW_TooltipDB"), savedTable("EzWoW_TooltipPerCharDB")
    CoreBootstrap.sanitizeSavedConfig(account)
    Kit.Migrate(account, Settings.STEPS)
    addon:MergeVariable(defaults, account)
    account.version = defaults.version
    CoreBootstrap.dropDataKeys(char, defaults)   -- data copies left by older versions
    if next(char) ~= nil then
        CoreBootstrap.sanitizeSavedConfig(char)
        Kit.Migrate(char, Settings.STEPS)
    end
    Settings.Rebuild()
    loaded = true
    announce()
end

-- name kept: other code asks for it
function addon:LoadSettings() return Settings.Load() end

-- every setting back to its default (the language stays); data keys stay
function Settings.Reset()
    local keepLang = addon.db and addon.db.general and addon.db.general.language or "auto"
    local defaults = addon.defaultDB
    local account, char = savedTable("EzWoW_TooltipDB"), savedTable("EzWoW_TooltipPerCharDB")
    for key in pairs(defaults) do account[key] = nil end
    addon:MergeVariable(defaults, account)
    account.general.language = keepLang
    -- (one-time moves stay done: the reset values are the new ones)
    account.general.hoverDelayFrom025 = true
    for key in pairs(defaults) do char[key] = nil end
    Settings.Rebuild()
    announce()
end

-- per character on / off: the character's table starts from the account's settings
function Settings.SetPerCharacter(on)
    local account = savedTable("EzWoW_TooltipDB")
    if type(account.general) ~= "table" then return end
    account.general.SavedVariablesPerCharacter = on and true or false
    Settings.Rebuild()
    announce()
end

Kit.On(Settings, "ADDON_LOADED", function(_, _, name)
    if name == addonName and not loaded then Settings.Load() end
end)
Kit.On(Settings, "VARIABLES_LOADED", function()
    if not loaded then Settings.Load() end
end)
