--===========================================================================
-- EzWoW - Tooltip
-- Modules/CardStyle.lua : the EzWoW card look of the tooltips (backdrop, border, header band, fonts)
--===========================================================================
-- Every tooltip we style gets textures of ours on the tooltip itself (fill, header band, gloss, edges, top
-- bar, corner brackets); its text rows are never touched.
-- * The game's own border (NineSlice) is never hidden or shown by us: in the card look it is made fully
--   transparent (alpha 0). The game's backdrop-style functions show it again with every style change, from
--   secure code too (the casting bar); with alpha 0 that changes nothing, so no late repaint is needed and no
--   default border shows for a frame (2026-11-18 and 11-26: a border flash on comparison tooltips).
-- * Colours (item quality, class, reaction, spell) are set by the fill. When the game clears the tooltip the
--   default colours come back only if the fill that follows did not set its own by the next frame (a refill
--   keeps its colour without a default-coloured frame in between); hiding the tooltip gives them back at once.
-- * State lives in side tables, never in fields of the game's frames.
local addonName, ns = ...
local type, pairs, ipairs, tonumber, pcall = type, pairs, ipairs, tonumber, pcall
local Kit = ns.Kit
local addon = _G.EzWoW_Tooltip
local compat = ns.compat
local bus = ns.events
local PAL = addon.PALETTE
local tooltipCards = compat.tooltipCards   -- tooltip -> its card (never a field on the frame)

local CardThemeRenderer = ns.CardThemeRenderer or {}
ns.CardThemeRenderer = CardThemeRenderer

local WHITE = "Interface\\Buttons\\WHITE8X8"
local HEADER_HEIGHT = 28
local BAND_GAP = 3
local BAND_MAX = 96
local BRACKET_LEN = 10

function CardThemeRenderer.savedDB() return addon.db and addon.db.general end

local function setShown(region, on)
    if not region then return end
    if on then region:Show() else region:Hide() end
end
CardThemeRenderer.assignShown = setShown

-- the game's border: alpha only (0 in the card look); its centre stays transparent (our fill is the background)
function CardThemeRenderer.assignNativeVisible(tip, visible)
    local nine = tip.NineSlice
    if nine then
        if nine.SetAlpha then pcall(nine.SetAlpha, nine, visible and 1 or 0) end
        local center = nine.Center
        if center and center.SetAlpha then pcall(center.SetAlpha, center, 0) end
    end
end

local function texture(tip, layer, sub)
    local t = tip:CreateTexture(nil, layer, nil, sub)
    t:SetTexture(WHITE)
    return t
end

function CardThemeRenderer.assembleCard(tip)
    local card = { bgColor = { PAL.panel[1], PAL.panel[2], PAL.panel[3], 0.92 }, bgFile = WHITE,
                   edgeColor = { PAL.border[1], PAL.border[2], PAL.border[3], 1 }, edgeSize = 1, mode = "angular",
                   gloss = nil }
    card.fill = texture(tip, "BACKGROUND", -8)
    card.fill:SetAllPoints(tip)
    card.band = tip:CreateTexture(nil, "BACKGROUND", nil, -7)
    card.band:SetTexture(addon.MEDIA .. "HeaderBg")
    card.band:SetVertexColor(0.26, 0.35, 0.28, 0.85)
    card.bandRule = texture(tip, "BACKGROUND", -6)
    card.bandRule:SetHeight(1)
    card.bandRule:SetVertexColor(PAL.accent[1], PAL.accent[2], PAL.accent[3], 0.38)
    card.glossTex = texture(tip, "BACKGROUND", -5)
    card.glossTex:SetBlendMode("ADD")
    if card.glossTex.SetGradient and _G.CreateColor then
        card.glossTex:SetGradient("VERTICAL", _G.CreateColor(0, 0, 0, 0), _G.CreateColor(1, 1, 1, 0.12))
    elseif card.glossTex.SetGradientAlpha then
        card.glossTex:SetGradientAlpha("VERTICAL", 0, 0, 0, 0, 1, 1, 1, 0.12)
    end
    card.edges = {}
    for _, side in ipairs({ "top", "bottom", "left", "right" }) do
        card.edges[side] = texture(tip, "BORDER", 1)
    end
    card.topBar = texture(tip, "BORDER", 2)
    card.topBar:SetHeight(2)
    card.topBar:SetVertexColor(PAL.accent[1], PAL.accent[2], PAL.accent[3], 0.95)
    card.brackets = {}
    for _, corner in ipairs({ "TOPLEFT", "TOPRIGHT", "BOTTOMLEFT", "BOTTOMRIGHT" }) do
        local h, v = texture(tip, "BORDER", 3), texture(tip, "BORDER", 3)
        h:SetSize(BRACKET_LEN, 2)
        h:SetPoint(corner, tip, corner, 0, 0)
        v:SetSize(2, BRACKET_LEN)
        v:SetPoint(corner, tip, corner, 0, 0)
        for _, piece in ipairs({ h, v }) do
            piece:SetVertexColor(PAL.accent[1], PAL.accent[2], PAL.accent[3], 0.95)
            card.brackets[#card.brackets + 1] = piece
        end
    end
    return card
end

-- header band (band + gloss + accent rule): only our own textures are anchored
function CardThemeRenderer.anchorBand(tip, card)
    local e = card.edgeSize
    local h = math.max(e + 1, card.bandHeight or HEADER_HEIGHT)
    local left = math.max(e, card.bandInset or 0)
    card.band:ClearAllPoints()
    card.band:SetPoint("TOPLEFT", tip, "TOPLEFT", left, -e)
    card.band:SetPoint("BOTTOMRIGHT", tip, "TOPRIGHT", -e, -h)
    card.bandRule:ClearAllPoints()
    card.bandRule:SetPoint("TOPLEFT", tip, "TOPLEFT", math.max(left, 6), -h)
    card.bandRule:SetPoint("TOPRIGHT", tip, "TOPRIGHT", -6, -h)
    card.glossTex:ClearAllPoints()
    card.glossTex:SetPoint("TOPLEFT", tip, "TOPLEFT", left, -e)
    card.glossTex:SetPoint("BOTTOMRIGHT", tip, "TOPRIGHT", -e, -h)
end

function CardThemeRenderer.layoutCard(tip, card)
    local e = card.edgeSize
    local edges = card.edges
    edges.top:ClearAllPoints();    edges.top:SetPoint("TOPLEFT", tip, "TOPLEFT");       edges.top:SetPoint("TOPRIGHT", tip, "TOPRIGHT");       edges.top:SetHeight(e)
    edges.bottom:ClearAllPoints(); edges.bottom:SetPoint("BOTTOMLEFT", tip, "BOTTOMLEFT"); edges.bottom:SetPoint("BOTTOMRIGHT", tip, "BOTTOMRIGHT"); edges.bottom:SetHeight(e)
    edges.left:ClearAllPoints();   edges.left:SetPoint("TOPLEFT", tip, "TOPLEFT");       edges.left:SetPoint("BOTTOMLEFT", tip, "BOTTOMLEFT");   edges.left:SetWidth(e)
    edges.right:ClearAllPoints();  edges.right:SetPoint("TOPRIGHT", tip, "TOPRIGHT");    edges.right:SetPoint("BOTTOMRIGHT", tip, "BOTTOMRIGHT"); edges.right:SetWidth(e)
    CardThemeRenderer.anchorBand(tip, card)
    card.topBar:ClearAllPoints()
    card.topBar:SetPoint("TOPLEFT", tip, "TOPLEFT", e, -e)
    card.topBar:SetPoint("TOPRIGHT", tip, "TOPRIGHT", -e, -e)
end

local function visibleEdge(line, edge)
    if not line then return nil end
    local ok, shown = Kit.SafeCall(line.IsShown, line)
    if ok and Kit.Bool(shown) == true then
        local measured, value = Kit.SafeCall(line[edge], line)
        return measured and Kit.Num(value) or nil
    end
end

-- Keep the title rule in the gap between rows. When the game reports no gap,
-- tint only the title area and omit the rule.
function CardThemeRenderer.measureBand(tip)
    local name = Kit.Str(tip.GetName and tip:GetName())
    local ok, top = Kit.SafeCall(tip.GetTop, tip)
    top = ok and Kit.Num(top) or nil
    if not top or not name or name == "" then return HEADER_HEIGHT, false end
    local bottom = visibleEdge(_G[name .. "TextLeft1"], "GetBottom")
    if not bottom then return HEADER_HEIGHT, false end
    local rightBottom = visibleEdge(_G[name .. "TextRight1"], "GetBottom")
    if rightBottom then bottom = math.min(bottom, rightBottom) end
    local depth = math.max(1, math.ceil(top - bottom))
    local nextTop = math.max(visibleEdge(_G[name .. "TextLeft2"], "GetTop") or -math.huge,
        visibleEdge(_G[name .. "TextRight2"], "GetTop") or -math.huge)
    local limit = math.floor(top - nextTop - 1)
    local h = math.min(depth + BAND_GAP, BAND_MAX, limit)
    return math.max(1, h), h > depth
end

function CardThemeRenderer.refreshBand(tip)
    local card = tip and tooltipCards[tip]
    if not card then return end
    local h, rule = CardThemeRenderer.measureBand(tip)
    local model = ns.UnitModelPreviewer
    local inset = model and model.HeaderInset and model.HeaderInset(tip) or 0
    if h ~= card.bandHeight or inset ~= card.bandInset then
        card.bandHeight, card.bandInset = h, inset
        CardThemeRenderer.anchorBand(tip, card)
    end
    card.bandHasRule = rule
    setShown(card.bandRule, card.mode ~= "default" and rule)
end

-- row 1 gets its final size on the next layout pass: measured again once next frame (one pass for all)
local bandNext = setmetatable({}, { __mode = "k" })
function CardThemeRenderer.flushBands()
    local list = bandNext
    bandNext = setmetatable({}, { __mode = "k" })
    for tip in pairs(list) do
        local ok, isShown = pcall(tip.IsShown, tip)
        if ok and Kit.Bool(isShown) then CardThemeRenderer.refreshBand(tip) end
    end
end

-- measured again next frame (Core/Block.lua after it drew: the rows can move with no size change)
function CardThemeRenderer.QueueBand(tip)
    if not tip or not tooltipCards[tip] then return end
    bandNext[tip] = true
    Kit.Defer("EzWoW-Tooltip:band", CardThemeRenderer.flushBands)
end

local function sameColor(a, b)
    return a and b and a[1] == b[1] and a[2] == b[2] and a[3] == b[3] and a[4] == b[4]
end

-- The gloss is a gradient: SetAlpha(0) does not make it transparent (2026-12-04 video: a tooltip made
-- transparent while the game faded it out left a white band behind). While a tooltip is held transparent
-- (Modules/AnchorPosition.lua) the gloss is hidden instead.
local glossHeld = setmetatable({}, { __mode = "k" })
local function glossWanted(tip, card)
    return card.glossOn ~= false and not glossHeld[tip]
end

function CardThemeRenderer.holdGloss(tip, hold)
    if type(tip) ~= "table" then return end
    hold = hold and true or nil
    if glossHeld[tip] == hold then return end
    glossHeld[tip] = hold
    local card = tooltipCards[tip]
    if card then setShown(card.glossTex, glossWanted(tip, card)) end
end

function CardThemeRenderer.paintCard(tip, card)
    local bg = card.bgColor
    if card.bgFile == WHITE then
        card.fill:SetColorTexture(bg[1], bg[2], bg[3], bg[4] or 1)
    else
        card.fill:SetTexture(card.bgFile)
        card.fill:SetVertexColor(bg[1], bg[2], bg[3], bg[4] or 1)
    end
    local angular = card.mode ~= "default"
    local ec = card.edgeColor
    for _, edge in pairs(card.edges) do
        edge:SetVertexColor(ec[1], ec[2], ec[3], ec[4] or 1)
        setShown(edge, angular)
    end
    -- (one colour for the card: the corner marks and the top bar take the border's colour when the fill gave
    -- one - item quality, class, reaction; with the plain border they keep the EzWoW green. 2026-12-12 user
    -- screenshot: a blue border with green corners)
    local mark = PAL.accent
    local g = CardThemeRenderer.savedDB()
    local plain = g and type(g.borderColor) == "table" and sameColor(ec, { g.borderColor[1], g.borderColor[2],
        g.borderColor[3], g.borderColor[4] or 1 })
    if not plain and ec[1] and ec[2] and ec[3] then mark = ec end
    for _, piece in ipairs(card.brackets) do
        piece:SetVertexColor(mark[1], mark[2], mark[3], 0.95)
        setShown(piece, angular)
    end
    card.topBar:SetVertexColor(mark[1], mark[2], mark[3], 0.95)
    setShown(card.topBar, angular)
    setShown(card.band, angular)
    setShown(card.bandRule, angular and card.bandHasRule == true)
    setShown(card.glossTex, glossWanted(tip, card))
    CardThemeRenderer.assignNativeVisible(tip, not angular)
    if not angular and tip.NineSlice and tip.NineSlice.SetBorderColor then
        pcall(tip.NineSlice.SetBorderColor, tip.NineSlice, ec[1], ec[2], ec[3], ec[4] or 1)
    end
end

-- the tooltips that compare with equipped gear (next to item tooltips)
local COMPARISON_TOOLTIPS = { "ShoppingTooltip1", "ShoppingTooltip2", "ItemRefShoppingTooltip1", "ItemRefShoppingTooltip2" }
function CardThemeRenderer.isComparisonTooltip(tip)
    for _, name in ipairs(COMPARISON_TOOLTIPS) do
        if tip == _G[name] then return true end
    end
    return false
end

-- Safe to restyle? Forbidden tooltips are off limits; tooltips built from an inherited forbidden layout
-- do not say so but read their size back secret.
function CardThemeRenderer.isTooltipUsable(tip)
    if type(tip) ~= "table" or Kit.IsSecret(tip) then return false end
    if tip.IsForbidden then
        local ok, forbidden = pcall(tip.IsForbidden, tip)
        if not ok or forbidden then return false end
    end
    if tip.GetWidth then
        local ok, w = pcall(tip.GetWidth, tip)
        if not ok or Kit.IsSecret(w) then return false end
    end
    return true
end

-- default colours back after a clear, unless the next fill set its own (one pass next frame)
local restorePending = setmetatable({}, { __mode = "k" })   -- tooltip -> { border = true, bg = true }
local hooked = {}

function CardThemeRenderer.flushRestores()
    local list = restorePending
    restorePending = setmetatable({}, { __mode = "k" })
    for tip, channels in pairs(list) do
        CardThemeRenderer.restoreChannels(tip, channels.border, channels.bg)
    end
end

function CardThemeRenderer.restoreChannels(tip, border, bg)
    local g = CardThemeRenderer.savedDB()
    local card = tip and tooltipCards[tip]
    if not g or not card then return end
    local changed = false
    if border then
        local c = g.borderColor
        local want = { c[1], c[2], c[3], c[4] or 1 }
        if not sameColor(card.edgeColor, want) then card.edgeColor, changed = want, true end
    end
    if bg then
        local c = g.background
        local want = { c[1], c[2], c[3], c[4] or 1 }
        if not sameColor(card.bgColor, want) then card.bgColor, changed = want, true end
    end
    if changed then CardThemeRenderer.paintCard(tip, card) end
end

local function onCleared(tip)
    if tooltipCards[tip] then
        restorePending[tip] = { border = true, bg = true }
        Kit.Defer("EzWoW-Tooltip:theme", CardThemeRenderer.flushRestores)
    end
    bus:trigger("tooltip:cleared", tip)
end

local function onHidden(tip)
    restorePending[tip] = nil
    CardThemeRenderer.restoreChannels(tip, true, true)
    bus:trigger("tooltip:hide", tip)
end

local function onShown(tip)
    local card = tooltipCards[tip]
    if card then
        -- (a comparison tooltip shown again keeps none of our border unless painted; the game's border alpha
        -- is put back to ours)
        if CardThemeRenderer.isComparisonTooltip(tip) then
            CardThemeRenderer.paintCard(tip, card)
        elseif card.mode ~= "default" then
            CardThemeRenderer.assignNativeVisible(tip, false)
        end
        CardThemeRenderer.refreshBand(tip)
        bandNext[tip] = true
        Kit.Defer("EzWoW-Tooltip:band", CardThemeRenderer.flushBands)
    end
    bus:trigger("tooltip:show", tip)
end

function CardThemeRenderer.skin(tip)
    if not CardThemeRenderer.isTooltipUsable(tip) then return nil end
    if tooltipCards[tip] then return tooltipCards[tip] end
    local card = CardThemeRenderer.assembleCard(tip)
    tooltipCards[tip] = card
    CardThemeRenderer.layoutCard(tip, card)
    CardThemeRenderer.paintCard(tip, card)
    if not hooked[tip] then
        hooked[tip] = true
        tip:HookScript("OnShow", onShown)
        if tip:HasScript("OnSizeChanged") then tip:HookScript("OnSizeChanged", CardThemeRenderer.refreshBand) end
        tip:HookScript("OnHide", onHidden)
        if tip:HasScript("OnTooltipCleared") then tip:HookScript("OnTooltipCleared", onCleared) end
        if tip:HasScript("OnTooltipSetQuest") then
            tip:HookScript("OnTooltipSetQuest", function(self) bus:trigger("tooltip:quest", self) end)
        end
    end
    addon.TrackTooltip(tip)
    bus:trigger("tooltip:init", tip)
    return card
end
addon.SkinTooltip = CardThemeRenderer.skin

function addon:ApplyTooltipBorderColor(tip, r, g, b, a)
    local card = CardThemeRenderer.skin(tip)
    if not card then return end
    local pending = restorePending[tip]
    if pending then pending.border = nil end
    local want = { tonumber(r) or 1, tonumber(g) or 1, tonumber(b) or 1, tonumber(a) or 1 }
    if sameColor(card.edgeColor, want) then return end
    card.edgeColor = want
    CardThemeRenderer.paintCard(tip, card)
end

function addon:ApplyTooltipBackgroundColor(tip, r, g, b, a)
    local card = CardThemeRenderer.skin(tip)
    if not card then return end
    local pending = restorePending[tip]
    if pending then pending.bg = nil end
    local prev = card.bgColor
    local want = { tonumber(r) or prev[1], tonumber(g) or prev[2], tonumber(b) or prev[3], tonumber(a) or prev[4] }
    if sameColor(prev, want) then return end
    card.bgColor = want
    CardThemeRenderer.paintCard(tip, card)
end

function addon:RestoreDefaultTooltipTheme(tip)
    if tip then CardThemeRenderer.restoreChannels(tip, true, true) end
end

bus:attachTrigger("tooltip.style.init", function(_, tip) CardThemeRenderer.skin(tip) end)

bus:attachTrigger("tooltip.scale", function(_, tip, scale)
    if tip and tip.SetScale then tip:SetScale(tonumber(scale) or 1) end
end)

bus:attachTrigger("tooltip.style.mask", function(_, tip, enabled)
    local card = CardThemeRenderer.skin(tip)
    if card then
        card.glossOn = enabled and true or false
        setShown(card.glossTex, glossWanted(tip, card))
    end
end)

bus:attachTrigger("tooltip.style.background, tooltip.style.bg.color", function(_, tip, r, g, b, a)
    addon:ApplyTooltipBackgroundColor(tip, r, g, b, a)
end)

bus:attachTrigger("tooltip.style.bgfile", function(_, tip, key)
    local card = CardThemeRenderer.skin(tip)
    if not card then return end
    card.bgFile = addon.bgs[key] or (type(key) == "string" and key:find("\\", 1, true) and key) or WHITE
    CardThemeRenderer.paintCard(tip, card)
end)

bus:attachTrigger("tooltip.style.border.size", function(_, tip, size)
    local card = CardThemeRenderer.skin(tip)
    if not card then return end
    card.edgeSize = math.max(1, math.min(6, tonumber(size) or 1))
    CardThemeRenderer.layoutCard(tip, card)
end)

bus:attachTrigger("tooltip.style.border.corner", function(_, tip, mode)
    local card = CardThemeRenderer.skin(tip)
    if not card then return end
    card.mode = (mode == "default") and "default" or "angular"
    CardThemeRenderer.paintCard(tip, card)
end)

bus:attachTrigger("tooltip.style.border.color", function(_, tip, r, g, b, a)
    addon:ApplyTooltipBorderColor(tip, r, g, b, a)
end)

-- the card look (the game's border made transparent) is on
function CardThemeRenderer.CardMode()
    local g = CardThemeRenderer.savedDB()
    return type(g) ~= "table" or g.borderCorner ~= "default"
end

-----------------------------------------------------------------------------
-- Fonts: only when the player changed a tooltip font (font addons keep theirs otherwise)
-----------------------------------------------------------------------------
local fontDefaults = {}
local committedFace = {}   -- the face this addon last set on each object
function CardThemeRenderer.commitFont(object, face, size, flag)
    if not object or not object.GetFont then return end
    local allDefault = face == "default" and size == "default" and flag == "default"
    if allDefault and not fontDefaults[object] then return end
    if not fontDefaults[object] then fontDefaults[object] = { object:GetFont() } end
    local base = fontDefaults[object]
    local currentFace = object:GetFont()
    local defaultFace = base[1]
    if currentFace and currentFace ~= committedFace[object] then
        defaultFace = currentFace   -- someone else changed the face since: respect it
    end
    local newFace = (face ~= "default" and _G[face] and _G[face].GetFont and (_G[face]:GetFont())) or defaultFace
    local newSize = (size ~= "default" and tonumber(size)) or base[2]
    local newFlag = (flag ~= "default" and compat.FontFlag(flag)) or base[3]
    if newFace and newSize then
        -- (a missing font file raises on this client)
        if pcall(object.SetFont, object, newFace, newSize, newFlag or "") then
            committedFace[object] = object:GetFont()
        end
    end
end

bus:attachTrigger("tooltip.style.font.header", function(_, _, face, size, flag)
    CardThemeRenderer.commitFont(_G.GameTooltipHeaderText, face, size, flag)
end)
bus:attachTrigger("tooltip.style.font.body", function(_, _, face, size, flag)
    CardThemeRenderer.commitFont(_G.GameTooltipText, face, size, flag)
    CardThemeRenderer.commitFont(_G.GameTooltipTextSmall, face, size, flag)
end)

-----------------------------------------------------------------------------
-- The health bar under unit tooltips: Modules/Units/HealthBar.lua (it takes the unit of the unit fill and
-- the "tooltip.statusbar.*" signals sent from addon:ApplyTooltipCardStyle below)
-----------------------------------------------------------------------------

-----------------------------------------------------------------------------
-- More of the game's tooltips in the same look (option, at load)
-----------------------------------------------------------------------------
local EXTRA_FRAMES = {
    "EmbeddedItemTooltip", "FriendsTooltip", "ReputationParagonTooltip", "BattlePetTooltip",
    "FloatingBattlePetTooltip", "FloatingPetBattleAbilityTooltip", "QuickKeybindTooltip",
    "SettingsTooltip", "SmallTextTooltip", "GameSmallHeaderTooltip",
}

function CardThemeRenderer.skinExtraFrames()
    local g = CardThemeRenderer.savedDB()
    if not g or not g.skinMoreFrames then return end
    for _, name in ipairs(EXTRA_FRAMES) do
        local f = _G[name]
        if f and f.CreateTexture and not tooltipCards[f] then addon.TrackTooltip(f) end
    end
end

function addon:ApplyTooltipCardStyle()
    local g = CardThemeRenderer.savedDB()
    if not g then return end
    CardThemeRenderer.skinExtraFrames()
    for _, tip in ipairs(self.tooltips) do
        CardThemeRenderer.skin(tip)
        bus:trigger("tooltip.scale", tip, g.scale)
        bus:trigger("tooltip.style.mask", tip, g.mask)
        bus:trigger("tooltip.style.bgfile", tip, g.bgfile)
        bus:trigger("tooltip.style.border.corner", tip, g.borderCorner)
        bus:trigger("tooltip.style.border.size", tip, g.borderSize)
        bus:trigger("tooltip.style.border.color", tip, unpack(g.borderColor))
        bus:trigger("tooltip.style.background", tip, unpack(g.background))
    end
    bus:trigger("tooltip.style.font.header", GameTooltip, g.headerFont, g.headerFontSize, g.headerFontFlag)
    bus:trigger("tooltip.style.font.body", GameTooltip, g.bodyFont, g.bodyFontSize, g.bodyFontFlag)
    bus:trigger("tooltip.statusbar.texture", g.statusbarTexture)
    bus:trigger("tooltip.statusbar.font", g.statusbarFont, g.statusbarFontSize, g.statusbarFontFlag)
    bus:trigger("tooltip.statusbar.height", g.statusbarHeight)
    bus:trigger("tooltip.statusbar.text", g.statusbarText)
end

bus:attachTrigger("EZWOW_TOOLTIP_GENERAL_INIT, tooltip:variables:loaded", function() addon:ApplyTooltipCardStyle() end)

-----------------------------------------------------------------------------
-- The game's backdrop style (called from secure code too, e.g. the casting bar): in the card look the
-- border's alpha goes back to 0 at once (a C call: nothing of the caller's is touched). In the game's own
-- look our border colour goes on next frame (that call runs the game's Lua).
-----------------------------------------------------------------------------
local repaintNext = setmetatable({}, { __mode = "k" })
function CardThemeRenderer.flushRepaints()
    local list = repaintNext
    repaintNext = setmetatable({}, { __mode = "k" })
    for tip in pairs(list) do
        local card = tooltipCards[tip]
        if card and CardThemeRenderer.isTooltipUsable(tip) then CardThemeRenderer.paintCard(tip, card) end
    end
end

function CardThemeRenderer.reassert(tip)
    if not tip or Kit.IsSecret(tip) or type(tip) ~= "table" then return end
    local card = tooltipCards[tip]
    if not card then return end
    if card.mode ~= "default" then
        local nine = tip.NineSlice
        if nine and nine.SetAlpha then pcall(nine.SetAlpha, nine, 0) end
        return
    end
    repaintNext[tip] = true
    Kit.Defer("EzWoW-Tooltip:repaint", CardThemeRenderer.flushRepaints)
end
if type(_G.SharedTooltip_SetBackdropStyle) == "function" then
    hooksecurefunc("SharedTooltip_SetBackdropStyle", function(tip) CardThemeRenderer.reassert(tip) end)
end
if type(_G.GameTooltip_SetBackdropStyle) == "function" then
    hooksecurefunc("GameTooltip_SetBackdropStyle", function(tip) CardThemeRenderer.reassert(tip) end)
end
