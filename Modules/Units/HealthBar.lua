--===========================================================================
-- EzWoW - Tooltip
-- Modules/Units/HealthBar.lua : the health bar under unit tooltips (look, class / reaction colour, HP text)
--===========================================================================
-- * The unit is the one of the tooltip's last unit fill (Modules/Units/Card.lua); a health change never
--   looks the unit up again (it used to walk the raid for the tooltip's unit on every change).
-- * Health can be secret (the player's too, out of combat): the values only go to the game's own functions
--   (number formatting, the text setter); never compared or joined here. When the game refuses them, the
--   text hides.
-- * The colour is worked out once per unit; a health change only puts it back if the game changed it.
local _, ns = ...
local type, pcall, tonumber = type, pcall, tonumber
local Kit = ns.Kit
local compat = ns.compat
local bus = ns.events
local addon = _G.EzWoW_Tooltip
local U = ns.Units
local PAL = addon.PALETTE

local Bar = ns.UnitHealthBar or {}
ns.UnitHealthBar = Bar

local statusBar = _G.GameTooltipStatusBar
local parts
local barUnit, barGUID, wantColor

local function general()
    local db = addon.db
    return type(db) == "table" and type(db.general) == "table" and db.general or nil
end

-- the unit of the unit tooltip now; with none known: the mouseover unit (no lookup)
function Bar.Unit()
    return barUnit or "mouseover"
end

local function abbreviate(v)
    local f = _G.AbbreviateLargeNumbers
    if type(f) == "function" then return f(v) end
    return v
end

function Bar.SyncText()
    if not parts then return end
    local g = general()
    local text = parts.text
    local okHide, forceHide = pcall(function() return statusBar.forceHideText end)
    if not g or not g.statusbarText or (okHide and forceHide == true) then
        text:Hide()
        return
    end
    local unit = Bar.Unit()
    if U.Bool(UnitExists, unit) ~= true then
        text:SetText("")
        text:Hide()
        return
    end
    text:Show()
    -- (both may be secret: handed on as they are)
    local okV, hp, maxHp = pcall(function() return UnitHealth(unit), UnitHealthMax(unit) end)
    if not okV then text:Hide() return end
    local dead = U.Bool(UnitIsDeadOrGhost, unit) == true
    local ok
    if dead then
        ok = pcall(function()
            text:SetFormattedText("|cff999999%s|r  |cffEA837E[%s]|r", abbreviate(maxHp), _G.DEAD or "Dead")
        end)
    else
        ok = pcall(function()
            text:SetFormattedText("|cffAEE26AHP|r  %s / %s", abbreviate(hp), abbreviate(maxHp))
        end)
    end
    if not ok and not pcall(text.SetFormattedText, text, "|cffAEE26AHP|r  %s / %s", hp, maxHp) then text:Hide() end
end

local function sameColor(r, g, b)
    if type(statusBar.GetStatusBarColor) ~= "function" then return false end
    local ok, cr, cg, cb = pcall(statusBar.GetStatusBarColor, statusBar)
    if not ok then return false end
    cr, cg, cb = Kit.Num(cr), Kit.Num(cg), Kit.Num(cb)
    return cr ~= nil and cg ~= nil and cb ~= nil
        and math.abs(cr - r) < 0.005 and math.abs(cg - g) < 0.005 and math.abs(cb - b) < 0.005
end

function Bar.ApplyColor()
    if not wantColor or not statusBar then return end
    local r, g, b = wantColor[1], wantColor[2], wantColor[3]
    if not sameColor(r, g, b) then statusBar:SetStatusBarColor(r, g, b) end
end

-- class colour for players, reaction colour for the rest ("auto"); worked out once per unit
function Bar.ColorFor(unit)
    local g = general()
    wantColor = nil
    if not g or g.statusbarColor ~= "auto" or not statusBar or addon:IsUnitRestricted(unit) then return end
    local c
    if U.Bool(UnitIsPlayer, unit) then
        local _, classFile = U.ClassOf(unit)
        c = classFile and _G.RAID_CLASS_COLORS and _G.RAID_CLASS_COLORS[classFile]
    else
        local reaction = U.Num(UnitReaction, unit, "player")
        c = reaction and _G.FACTION_BAR_COLORS and _G.FACTION_BAR_COLORS[reaction]
    end
    if type(c) == "table" and Kit.Num(c.r) then wantColor = { c.r, c.g, c.b } end
    Bar.ApplyColor()
end

-- the unit fill of GameTooltip (Modules/Units/Card.lua)
function Bar.SetUnit(unit, guid)
    if type(unit) ~= "string" then return end
    barUnit = unit
    if guid ~= barGUID or not wantColor then
        barGUID = guid
        Bar.ColorFor(unit)
    else
        Bar.ApplyColor()
    end
    Bar.SyncText()
end

function Bar.Anchor()
    local g = general()
    if not parts or not g then return end
    local h = tonumber(g.statusbarHeight) or 8
    statusBar:ClearAllPoints()
    if h <= 0 then
        statusBar:SetAlpha(0)
        return
    end
    statusBar:SetAlpha(1)
    statusBar:SetHeight(h)
    local x, y = tonumber(g.statusbarOffsetX) or 0, tonumber(g.statusbarOffsetY) or 0
    if g.statusbarPosition == "top" then
        statusBar:SetPoint("BOTTOMLEFT", GameTooltip, "TOPLEFT", 1 + x, 2 + y)
        statusBar:SetPoint("BOTTOMRIGHT", GameTooltip, "TOPRIGHT", -1 + x, 2 + y)
    else
        statusBar:SetPoint("TOPLEFT", GameTooltip, "BOTTOMLEFT", 1 + x, -2 + y)
        statusBar:SetPoint("TOPRIGHT", GameTooltip, "BOTTOMRIGHT", -1 + x, -2 + y)
    end
end

function Bar.Assemble()
    if parts or not statusBar then return end
    parts = {}
    parts.back = statusBar:CreateTexture(nil, "BACKGROUND")
    parts.back:SetAllPoints()
    parts.back:SetColorTexture(0.04, 0.06, 0.08, 0.95)
    parts.rule = statusBar:CreateTexture(nil, "BORDER")
    parts.rule:SetPoint("TOPLEFT", statusBar, "TOPLEFT", 0, 1)
    parts.rule:SetPoint("TOPRIGHT", statusBar, "TOPRIGHT", 0, 1)
    parts.rule:SetHeight(1)
    parts.rule:SetColorTexture(PAL.border[1], PAL.border[2], PAL.border[3], 1)
    parts.text = statusBar:CreateFontString(nil, "OVERLAY")
    parts.text:SetPoint("CENTER", statusBar, "CENTER", 0, 0)
    statusBar:HookScript("OnShow", function() Bar.ApplyColor(); Bar.SyncText() end)
    statusBar:HookScript("OnValueChanged", function() Bar.ApplyColor(); Bar.SyncText() end)
end

function Bar.StyleText()
    local g = general()
    if not parts or not g then return end
    local face = _G.STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF"
    pcall(parts.text.SetFont, parts.text, face, tonumber(g.statusbarFontSize) or 10,
        compat.FontFlag(g.statusbarFontFlag or "THINOUTLINE"))
end

bus:attachTrigger("tooltip.statusbar.height", function() Bar.Assemble(); Bar.Anchor() end)
bus:attachTrigger("tooltip.statusbar.position", function() Bar.Assemble(); Bar.Anchor() end)
bus:attachTrigger("tooltip.statusbar.text", function() Bar.Assemble(); Bar.SyncText() end)
bus:attachTrigger("tooltip.statusbar.font", function() Bar.Assemble(); Bar.StyleText() end)
bus:attachTrigger("tooltip.statusbar.texture", function(_, file)
    Bar.Assemble()
    if statusBar then statusBar:SetStatusBarTexture(file or (addon.MEDIA .. "StatusBar")) end
end)
bus:attachTrigger("tooltip:cleared, tooltip:hide", function(_, tip)
    if tip == GameTooltip then barUnit = nil end
end)
