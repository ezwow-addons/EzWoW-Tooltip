--===========================================================================
-- EzWoW - Tooltip
-- Modules/ModelPreview.lua : 3D Player & Creature Model Preview Frame on Unit Tooltips
--===========================================================================
local _, ns = ...
local type, pairs, ipairs, tonumber, tostring, select, pcall = type, pairs, ipairs, tonumber, tostring, select, pcall

local UnitModelPreviewer = ns.UnitModelPreviewer or {}
ns.UnitModelPreviewer = UnitModelPreviewer
local TooltipEngine = EzWoW_Tooltip
local PlatformBridge = ns.compat
local EventDispatcher = ns.events
local nosecret = PlatformBridge.nosecret
local Kit = ns.Kit

-- One width for every unit and every fill. It used to follow the tooltip's height, read back while our row
-- block was not laid out yet (the show delay hands it in after the unit): the game's refill a moment later
-- read the full height and widened the column, so every world unit's tooltip grew 8-12 px about 0.1 s after
-- it showed (2026-12-03 dev check: "UIParent ... 576x178 -> 584x178", every hover).
local PREVIEW_WIDTH      = 84
local EDGE_INSET_LEFT    = 2
local EDGE_INSET_TOP     = 3
local EDGE_INSET_BOTTOM  = 2
local TEXT_GAP_PADDING   = 8
local PREVIEW_PADDING    = PREVIEW_WIDTH + TEXT_GAP_PADDING
UnitModelPreviewer.WIDTH, UnitModelPreviewer.PADDING = PREVIEW_WIDTH, PREVIEW_PADDING

local previewContainer = nil
local playerModelWidget = nil
local activeOwnerTooltip = nil
local activeOwner = nil          -- the tooltip's owner when the unit came (another owner: the card goes)
local activeModelGUID = nil
local clearPending = false       -- the tooltip was cleared: the card goes next frame unless the same unit came back
local inLayoutSync = false

function UnitModelPreviewer.HeaderInset(tipFrame)
    if activeOwnerTooltip == tipFrame and previewContainer and previewContainer:IsShown() then
        return PREVIEW_PADDING
    end
    return 0
end
local modelAlpha = nil           -- the model's own alpha as last set (nil: set it again)

-- A 3D model is drawn whatever alpha its frames have: the tooltip went transparent (the mouse left the unit, the
-- show delay still waiting) and its model stayed on the screen, following the mouse for 2 s (2026-12-04 user
-- video 05:26, "툴팁은 없어지는데 3d는 남아 있네"). The model takes the alpha the tooltip is drawn with (the game's
-- fade too), and 0 while the tooltip is kept transparent.
local function drawnAlpha()
    local tip = activeOwnerTooltip or GameTooltip
    if not previewContainer or not previewContainer:IsShown() or not tip or not tip:IsShown() then return 0 end
    if TooltipEngine.GateAlpha and TooltipEngine.GateAlpha(tip) == 0 then return 0 end
    if TooltipEngine.IsTooltipWaiting and TooltipEngine.IsTooltipWaiting(tip) then return 0 end
    local ok, a = pcall(previewContainer.GetEffectiveAlpha, previewContainer)
    a = ok and Kit.Num(a) or 1
    if a < 0.02 then return 0 end
    return math.min(1, a)
end

function UnitModelPreviewer.syncModelAlpha()
    if not playerModelWidget then return end
    local a = drawnAlpha()
    if a == modelAlpha then return end
    modelAlpha = a
    if type(playerModelWidget.SetModelAlpha) == "function" then
        pcall(playerModelWidget.SetModelAlpha, playerModelWidget, a)
    else
        -- (a client without a model alpha: shown or not)
        playerModelWidget:SetShown(a > 0)
    end
end

-- Runs a layout step with inLayoutSync set; the flag is always cleared,
-- even when the step raises an error (the error is still reported).
local function runLayoutSync(fn, ...)
    inLayoutSync = true
    local ok, err = pcall(fn, ...)
    inLayoutSync = false
    if not ok and type(geterrorhandler) == "function" then geterrorhandler()(err) end
end

-- Modern tooltips take a left padding (SetPadding(right, bottom, left, top)) and then lay every
-- line out to the right of it themselves; GetPadding returns four values there. Older clients
-- only take (right, bottom), so the text lines have to be moved by hand instead.
local leftPaddingSupported
local function SupportsLeftPadding(tipFrame)
    if leftPaddingSupported ~= nil then return leftPaddingSupported end
    leftPaddingSupported = false
    if tipFrame and tipFrame.SetPadding and tipFrame.GetPadding then
        local isCallOk, valueCount = pcall(function() return select("#", tipFrame:GetPadding()) end)
        leftPaddingSupported = (isCallOk and valueCount >= 4) and true or false
    end
    return leftPaddingSupported
end

local function AlignTooltipTextColumn(tipFrame, xOffset)
    if not tipFrame then return end
    -- With left padding the client positions the lines; moving them as well would double the shift.
    if SupportsLeftPadding(tipFrame) then return end
    local baseName = tipFrame.GetName and tipFrame:GetName()
    if not baseName then return end
    local numLines = (tipFrame.NumLines and tipFrame:NumLines()) or 0
    local maxScan = math.max(numLines, 30)
    -- Only move the horizontal start of lines the client anchors to the tooltip itself.
    -- Lines chained to the line above follow it, and the vertical layout (which the
    -- Mainline engine computes itself) is never touched: re-chaining every line with
    -- ClearAllPoints() mixed up the offsets and made rows overlap.
    for i = 1, maxScan do
        local left = _G[baseName .. "TextLeft" .. i]
        if not left then break end
        if (left:GetNumPoints() or 0) == 1 then
            local point, relTo, relPoint, xOfs, yOfs = left:GetPoint(1)
            if relTo == tipFrame and (point == "TOPLEFT" or point == "LEFT") and xOfs ~= xOffset then
                left:SetPoint(point, relTo, relPoint, xOffset, yOfs or 0)
            end
        end
    end
end

-- The model's room on the left. Written only when it differs from what the tooltip has (the row block keeps
-- its own bottom padding on top of it and is told through its SetPadding post-hook); the minimum width is the
-- row block's (Core/Block.lua), never touched here.
function UnitModelPreviewer.refreshTooltipPadding(tipFrame, padWidth)
    if not tipFrame or not tipFrame.SetPadding then return end
    padWidth = padWidth or 0
    if SupportsLeftPadding(tipFrame) then
        local okP, r, _, l, t = pcall(tipFrame.GetPadding, tipFrame)
        r, l, t = okP and Kit.Num(r) or nil, okP and Kit.Num(l) or nil, okP and Kit.Num(t) or nil
        if r == 0 and t == 0 and l and math.abs(l - padWidth) < 0.5 then return end
        -- room for the model on the left; the client keeps every line clear of it
        pcall(tipFrame.SetPadding, tipFrame, 0, 0, padWidth, 0)
    else
        -- legacy: widen on the right, AlignTooltipTextColumn then shifts the lines
        pcall(tipFrame.SetPadding, tipFrame, padWidth, 0)
    end
end

-- the tooltip's data is the unit the model shows (a refill of it is under way or done)
function UnitModelPreviewer.showsModelUnit(tipFrame)
    if not activeModelGUID or type(tipFrame.GetPrimaryTooltipData) ~= "function" then return nil end
    local ok, data = pcall(tipFrame.GetPrimaryTooltipData, tipFrame)
    if not ok or PlatformBridge.issecret(data) then return nil end
    if type(data) ~= "table" then
        -- A Show before the game has refilled any rows is inconclusive. Written lines with no
        -- primary data are a separate tooltip and must not inherit the creature's model.
        local okLines, lines = pcall(tipFrame.NumLines, tipFrame)
        if okLines and (Kit.Num(lines) or 0) > 0 then return false end
        return nil
    end
    local okG, guid = pcall(function() return data.guid end)
    guid = okG and Kit.Str(guid) or nil
    if guid and guid ~= "" then return guid == activeModelGUID end
    local unitType = Enum and Enum.TooltipDataType and Enum.TooltipDataType.Unit
    local dataType = Kit.Num(data.type)
    if unitType ~= nil and dataType ~= nil and dataType ~= unitType then return false end
end

function UnitModelPreviewer.preparePreviewWidgets()
    if previewContainer then return end
    previewContainer = CreateFrame("Frame", nil, GameTooltip)
    if TooltipEngine.NoMouse then TooltipEngine.NoMouse(previewContainer) end
    previewContainer:SetFrameLevel(GameTooltip:GetFrameLevel() + 2)
    previewContainer:Hide()

    local backdropTex = previewContainer:CreateTexture(nil, "BACKGROUND")
    backdropTex:SetAllPoints(previewContainer)
    backdropTex:SetColorTexture(0.03, 0.05, 0.07, 0.45)

    local rightRule = previewContainer:CreateTexture(nil, "BORDER")
    rightRule:SetWidth(1)
    rightRule:SetPoint("TOPRIGHT", previewContainer, "TOPRIGHT", 0, 0)
    rightRule:SetPoint("BOTTOMRIGHT", previewContainer, "BOTTOMRIGHT", 0, 0)
    rightRule:SetColorTexture(0.32, 0.45, 0.52, 0.60)
    previewContainer.rightRule = rightRule

    playerModelWidget = CreateFrame("PlayerModel", nil, previewContainer)
    if TooltipEngine.NoMouse then TooltipEngine.NoMouse(playerModelWidget) end
    playerModelWidget:SetPoint("TOPLEFT", previewContainer, "TOPLEFT", 1, -1)
    playerModelWidget:SetPoint("BOTTOMRIGHT", previewContainer, "BOTTOMRIGHT", -1, 1)
    -- (each frame while the card is up: the tooltip's alpha changes without a call of ours - the game's fade)
    previewContainer:SetScript("OnUpdate", UnitModelPreviewer.syncModelAlpha)

    if GameTooltip and type(GameTooltip.Show) == "function" then
        hooksecurefunc(GameTooltip, "Show", function(tipFrame)
            if inLayoutSync then return end
            -- (cleared and shown with another thing than the unit: gone before its first frame; another addon's
            -- Show in the middle of the unit's refill keeps it)
            if clearPending and tipFrame == activeOwnerTooltip and UnitModelPreviewer.showsModelUnit(tipFrame) == false then
                UnitModelPreviewer.dismissPreviewWidget()
                return
            end
            if tipFrame == activeOwnerTooltip and previewContainer and previewContainer:IsShown() then
                UnitModelPreviewer.layoutPreviewInTooltip(tipFrame)
            end
        end)
    end
end

function UnitModelPreviewer.layoutPreviewInTooltip(tipFrame)
    if not previewContainer or not previewContainer:IsShown() or not tipFrame then return end
    if inLayoutSync then return end

    runLayoutSync(function()
        -- 1. (a client without a left padding: lines back at x=10 so its Show measures them clean)
        AlignTooltipTextColumn(tipFrame, 10)
        UnitModelPreviewer.refreshTooltipPadding(tipFrame, PREVIEW_PADDING)
        -- (with a left padding the client lays the rows out for it itself, as for our row block: no Show of
        -- ours; only a client without it is laid out again here)
        if not SupportsLeftPadding(tipFrame) and tipFrame:IsShown() then
            pcall(tipFrame.Show, tipFrame)
        end

        -- 2. Anchor 3D preview container flush to the far left of the tooltip from top to bottom
        previewContainer:ClearAllPoints()
        previewContainer:SetPoint("TOPLEFT", tipFrame, "TOPLEFT", EDGE_INSET_LEFT, -EDGE_INSET_TOP)
        previewContainer:SetPoint("BOTTOMLEFT", tipFrame, "BOTTOMLEFT", EDGE_INSET_LEFT, EDGE_INSET_BOTTOM)
        previewContainer:SetWidth(PREVIEW_WIDTH)

        -- 3. (a client without a left padding: the lines move into a column right of the model)
        AlignTooltipTextColumn(tipFrame, EDGE_INSET_LEFT + PREVIEW_PADDING)
        local card = ns.CardThemeRenderer
        if card and card.QueueBand then card.QueueBand(tipFrame) end
    end)
end

function UnitModelPreviewer.dismissPreviewWidget()
    activeModelGUID = nil
    activeOwner = nil
    clearPending = false
    if previewContainer and previewContainer:IsShown() then
        previewContainer:Hide()
        if playerModelWidget and playerModelWidget.ClearModel then
            pcall(playerModelWidget.ClearModel, playerModelWidget)
        end
    end
    -- Only undo our own layout; a tooltip we never shifted keeps the client's padding and anchors.
    local tipFrame = activeOwnerTooltip
    if tipFrame then
        runLayoutSync(function()
            AlignTooltipTextColumn(tipFrame, 10)
            UnitModelPreviewer.refreshTooltipPadding(tipFrame, 0)
            local card = ns.CardThemeRenderer
            if card and card.QueueBand then card.QueueBand(tipFrame) end
        end)
    end
    activeOwnerTooltip = nil
end

function UnitModelPreviewer.hasModelPreviewEnabledForUnit(unitToken)
    if not TooltipEngine.db or TooltipEngine:IsUnitRestricted(unitToken) then
        return false
    end
    if not nosecret(UnitIsVisible(unitToken)) then
        return false
    end
    local unitGroup = nosecret(UnitIsPlayer(unitToken)) and TooltipEngine.db.unit.player or TooltipEngine.db.unit.npc
    return unitGroup and unitGroup.showModel and true or false
end

local function ownerOf(tipFrame)
    local ok, owner = pcall(tipFrame.GetOwner, tipFrame)
    if not ok or PlatformBridge.issecret(owner) then return nil end
    return owner
end

EventDispatcher:attachTrigger("tooltip:unit", function(_, tipFrame, unitToken)
    if tipFrame ~= GameTooltip then return end
    clearPending = false
    if not UnitModelPreviewer.hasModelPreviewEnabledForUnit(unitToken) then
        UnitModelPreviewer.dismissPreviewWidget()
        return
    end
    UnitModelPreviewer.preparePreviewWidgets()
    local guid = nosecret(UnitGUID(unitToken))
    -- (the game fills a unit's tooltip again while it is up: the same unit keeps its model, no new load)
    local sameUnitShown = previewContainer:IsShown() and activeOwnerTooltip == tipFrame and guid and guid == activeModelGUID
    if not sameUnitShown then
        local isCallOk = pcall(playerModelWidget.SetUnit, playerModelWidget, unitToken)
        if not isCallOk then
            UnitModelPreviewer.dismissPreviewWidget()
            return
        end
        if playerModelWidget.SetPortraitZoom then pcall(playerModelWidget.SetPortraitZoom, playerModelWidget, 0) end
        if playerModelWidget.SetCamDistanceScale then pcall(playerModelWidget.SetCamDistanceScale, playerModelWidget, 1.05) end
        if playerModelWidget.SetFacing then pcall(playerModelWidget.SetFacing, playerModelWidget, -0.35) end
        activeModelGUID = guid
        modelAlpha = nil
        previewContainer:Show()
    end
    activeOwnerTooltip = tipFrame
    activeOwner = ownerOf(tipFrame)
    -- (before its first frame: a tooltip still waiting for the show delay has no model on the screen)
    UnitModelPreviewer.syncModelAlpha()
    -- Keep lines at x=10 during tooltip:unit so subsequent Show() measures cleanly before shifting
    AlignTooltipTextColumn(tipFrame, 10)
    UnitModelPreviewer.refreshTooltipPadding(tipFrame, PREVIEW_PADDING)
end)

EventDispatcher:attachTrigger("tooltip:show, tooltip:layout", function(_, tipFrame)
    if tipFrame == activeOwnerTooltip then
        UnitModelPreviewer.layoutPreviewInTooltip(tipFrame)
    end
end)

-- The game clears the tooltip at every fill. A refill of the same unit follows in the same frame and keeps
-- the card (before: the card went at the clear and came back with the unit, its model loaded again); any
-- other fill, a hide or another owner takes it away at once; a clear followed by nothing, next frame.
function UnitModelPreviewer.flushClear()
    if clearPending then UnitModelPreviewer.dismissPreviewWidget() end
end

EventDispatcher:attachTrigger("tooltip:cleared", function(_, tipFrame)
    if tipFrame ~= GameTooltip or not activeOwnerTooltip then return end
    clearPending = true
    if Kit and Kit.Defer then
        Kit.Defer("EzWoW-Tooltip:model-clear", UnitModelPreviewer.flushClear)
    else
        UnitModelPreviewer.dismissPreviewWidget()
    end
end)

EventDispatcher:attachTrigger("tooltip:hide, tooltip:item, tooltip:spell, tooltip:quest", function(_, tipFrame)
    if tipFrame == GameTooltip then
        UnitModelPreviewer.dismissPreviewWidget()
    end
end)

-- a fill of anything but a unit (Core/Tip.lua, never held by the show delay)
EventDispatcher:attachTrigger("tooltip:fill", function(_, tipFrame, kind)
    if tipFrame == GameTooltip and kind ~= "unit" and activeOwnerTooltip then
        UnitModelPreviewer.dismissPreviewWidget()
    end
end)

if GameTooltip and type(GameTooltip.SetOwner) == "function" then
    hooksecurefunc(GameTooltip, "SetOwner", function(tipFrame, owner)
        if activeOwnerTooltip == tipFrame and (PlatformBridge.issecret(owner) or owner ~= activeOwner) then
            UnitModelPreviewer.dismissPreviewWidget()
        end
    end)
end
