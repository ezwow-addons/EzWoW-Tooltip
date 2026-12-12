--===========================================================================
-- EzWoW - Tooltip
-- Core/Base.lua : Core Tooltip Registry, Class/Race Badges, Color Engine & Line Helpers
--===========================================================================
local addonName, ns = ...

-- The "EzWoW - ..." name line at the end of tooltip additions is drawn small.
-- Shared by the EzWoW addons: the first one loaded sets it up.
if not (_G.EzWoWTooltipTagSizer and (tonumber(_G.EzWoWTooltipTagSizer.version) or 0) >= 4) then
    local sizer = {}
    sizer.version = 4
    _G.EzWoWTooltipTagSizer = sizer
    local smallFont
    local original = setmetatable({}, { __mode = "k" })   -- font string -> its own font object
    local function tagFont()
        if not smallFont and CreateFont then
            smallFont = _G.EzWoWTooltipTagFont or CreateFont("EzWoWTooltipTagFont")
            smallFont:CopyFontObject(GameTooltipTextSmall or GameTooltipText)
            local path, _, flags = smallFont:GetFont()
            if path then smallFont:SetFont(path, 8, flags) end
        end
        return smallFont
    end
    local function isTag(text)
        if type(text) ~= "string" or (issecretvalue and issecretvalue(text)) then return false end
        return text:find("^EzWoW %- ") ~= nil
    end
    -- the size goes on the line itself too: a size another addon put on the
    -- line (a font addon) would stay over the font object otherwise
    local function setSize(fs, font)
        if not (font and font.GetFont and fs.SetFont) then return end
        local path, size, flags = font:GetFont()
        if path and size then fs:SetFont(path, size, flags or "") end
    end
    local function fit(fs, tag)
        if not fs then return end
        if tag then
            if not original[fs] then original[fs] = fs:GetFontObject() or GameTooltipText end
            if tagFont() then
                fs:SetFontObject(smallFont)
                setSize(fs, smallFont)
            end
            fs:SetTextColor(0.5, 0.5, 0.5)
        elseif original[fs] then
            fs:SetFontObject(original[fs])
            setSize(fs, original[fs])
            original[fs] = nil
        end
    end
    function sizer.Refit(tip)
        local name = tip and tip.GetName and tip:GetName()
        if type(name) ~= "string" then return end
        local ok, count = pcall(tip.NumLines, tip)
        if not ok or type(count) ~= "number" or (issecretvalue and issecretvalue(count)) then return end
        for i = 1, count do
            local right = _G[name .. "TextRight" .. i]
            if right then fit(right, isTag(right:GetText())) end
            -- line 1 is the tooltip's title: a left "EzWoW - ..." there stays big
            local left = _G[name .. "TextLeft" .. i]
            if left then fit(left, i > 1 and isTag(left:GetText())) end
        end
    end
    local function restore(tip)
        local name = tip and tip.GetName and tip:GetName()
        if type(name) ~= "string" then return end
        local rightPrefix, leftPrefix = name .. "TextRight", name .. "TextLeft"
        for fs, font in pairs(original) do
            local fsName = fs.GetName and fs:GetName()
            if type(fsName) == "string" and (fsName:find(rightPrefix, 1, true) == 1 or fsName:find(leftPrefix, 1, true) == 1) then
                fs:SetFontObject(font)
                setSize(fs, font)
                original[fs] = nil
            end
        end
    end
    for _, tip in ipairs({ GameTooltip, ItemRefTooltip, ShoppingTooltip1, ShoppingTooltip2 }) do
        if tip then
            pcall(hooksecurefunc, tip, "Show", function(self) pcall(sizer.Refit, self) end)
            pcall(tip.HookScript, tip, "OnTooltipCleared", function(self) pcall(restore, self) end)
        end
    end
end
local type, pairs, ipairs, tonumber, tostring, select, pcall = type, pairs, ipairs, tonumber, tostring, select, pcall

-- A tooltip drawn again in place (the game's refresh, e.g. on Shift) may not
-- show again: the name-line sizes are set once more after it
do
    local sizer = _G.EzWoWTooltipTagSizer
    for _, tip in ipairs({ GameTooltip, ItemRefTooltip, ShoppingTooltip1, ShoppingTooltip2 }) do
        if tip and type(tip.RefreshData) == "function" and sizer and sizer.Refit then
            pcall(hooksecurefunc, tip, "RefreshData", function(self) pcall(sizer.Refit, self) end)
        end
    end
end

local TooltipEngine = ns.TooltipEngine or {}
ns.TooltipEngine = TooltipEngine
local PlatformBridge = ns.compat

local TooltipEngine = {}
_G.EzWoW_Tooltip = TooltipEngine
_G.EzWoW_Tooltip = TooltipEngine
ns.addon = TooltipEngine

TooltipEngine.compat = PlatformBridge
TooltipEngine.events = ns.events
TooltipEngine.MEDIA  = "Interface\\AddOns\\" .. (addonName or "EzWoW-Tooltip") .. "\\Media\\"

TooltipEngine.L = setmetatable({}, {
    __index = function(_, key)
        return key
    end,
})

TooltipEngine.PALETTE = {
    panel   = { 18 / 255, 24 / 255, 31 / 255 },    
    panel2  = { 29 / 255, 40 / 255, 49 / 255 },    
    border  = { 52 / 255, 76 / 255, 91 / 255 },    
    accent  = { 174 / 255, 226 / 255, 106 / 255 }, 
    text    = { 237 / 255, 244 / 255, 247 / 255 }, 
    muted   = { 167 / 255, 185 / 255, 197 / 255 }, 
    warn    = { 231 / 255, 124 / 255, 112 / 255 }, 
    off     = { 99 / 255, 114 / 255, 123 / 255 },  
}

TooltipEngine.tooltips = {}

function TooltipEngine.TrackTooltip(tipFrame)
    if not tipFrame then return end
    for _, existing in ipairs(TooltipEngine.tooltips) do
        if existing == tipFrame then return end
    end
    TooltipEngine.tooltips[#TooltipEngine.tooltips + 1] = tipFrame
    -- (a tooltip skinned later gets our rows too: Core/Tip.lua)
    if ns.Tip and ns.Tip.Allow then ns.Tip.Allow(tipFrame, "tracked") end
end

-- A frame of ours on or near a tooltip never takes the mouse: the thing under the cursor would lose it,
-- its tooltip would go and come back (cursor and tooltip flicker). Kept in a list for the developer check.
TooltipEngine.attachedFrames = setmetatable({}, { __mode = "k" })
function TooltipEngine.NoMouse(frame)
    if type(frame) ~= "table" then return frame end
    if frame.EnableMouse then pcall(frame.EnableMouse, frame, false) end
    if frame.SetMouseMotionEnabled then pcall(frame.SetMouseMotionEnabled, frame, false) end
    if frame.SetMouseClickEnabled then pcall(frame.SetMouseClickEnabled, frame, false) end
    TooltipEngine.attachedFrames[frame] = true
    return frame
end

local DEFAULT_TOOLTIP_NAMES = {
    "GameTooltip",
    "ItemRefTooltip",
    "ShoppingTooltip1",
    "ShoppingTooltip2",
    "ItemRefShoppingTooltip1",
    "ItemRefShoppingTooltip2",
    "WorldMapTooltip",
    "NamePlateTooltip",
}
for _, globalName in ipairs(DEFAULT_TOOLTIP_NAMES) do
    TooltipEngine.TrackTooltip(_G[globalName])
end

-- Some features now belong to another EzWoW addon. While that addon is loaded it runs the
-- feature and this one stays out of the way. Ask at event time, not at file load: an addon
-- that loads after this one is not reported as loaded yet.
function TooltipEngine.IsOtherAddOnLoaded(name)
    local isLoaded = (C_AddOns and C_AddOns.IsAddOnLoaded) or _G.IsAddOnLoaded
    if type(isLoaded) ~= "function" or type(name) ~= "string" then return false end
    local ok, loadedOrLoading, loaded = pcall(isLoaded, name)
    return ok and (loadedOrLoading or loaded) and true or false
end

-- The other addon runs the feature only when it has it: an older version of
-- it without the option leaves the feature to this addon (mixed versions).
function TooltipEngine.OwnsOption(name)
    if not TooltipEngine.IsOtherAddOnLoaded(name) then return false end
    if name == "EzWoW-Bags" then
        -- (its settings get every default at load: an older Bags has no auto-sell)
        local bags = _G.EzWoW_Bags
        return type(bags) == "table" and type(bags.cfg) == "table" and bags.cfg.autoSellJunk ~= nil
    elseif name == "EzWoW-ErrorCatcher" then
        local catcher = _G.EzWoW_ErrorCatcher
        return type(catcher) == "table" and type(catcher.ShouldHideIssueReport) == "function"
    end
    return true
end

-- Tooltip post-calls fire for every tooltip, including hidden scanning
-- tooltips that other addons read lines from. Only the game's tooltips and the
-- EzWoW ones get rows (Core/Tip.lua); before that file is there: the tracked
-- UI tooltips, or other tooltips while they are actually anchored on screen.
function TooltipEngine.IsDecoratableTooltip(tipFrame)
    if ns.Tip and ns.Tip.Allowed then return ns.Tip.Allowed(tipFrame) end
    if type(tipFrame) ~= "table" then return false end
    if tipFrame.IsForbidden and tipFrame:IsForbidden() then return false end
    for _, existing in ipairs(TooltipEngine.tooltips) do
        if existing == tipFrame then return true end
    end
    local frameName = tipFrame.GetName and PlatformBridge.nosecret(tipFrame:GetName())
    if type(frameName) == "string" and frameName:lower():find("scan", 1, true) then return false end
    if type(tipFrame.IsVisible) ~= "function" or not tipFrame:IsVisible() then return false end
    if type(tipFrame.GetNumPoints) == "function" and tipFrame:GetNumPoints() == 0 then return false end
    if type(tipFrame.GetLeft) == "function" and not tipFrame:GetLeft() then return false end
    return true
end

function TooltipEngine.composeMediaBadge(assetName, iconSize, cropInset)
    local margin = cropInset or 2
    local maxCoord = 64 - margin
    return ("|T%s%s:%d:%d:0:0:64:64:%d:%d:%d:%d|t"):format(
        TooltipEngine.MEDIA, assetName, iconSize, iconSize, margin, maxCoord, margin, maxCoord
    )
end

TooltipEngine.icons = {
    Alliance   = TooltipEngine.composeMediaBadge("FactionAlliance", 16),
    Horde      = TooltipEngine.composeMediaBadge("FactionHorde", 16),
    Neutral    = TooltipEngine.composeMediaBadge("FactionNeutral", 16, 4),
    pvp        = TooltipEngine.composeMediaBadge("BadgePvP", 15, 4),
    questboss  = TooltipEngine.composeMediaBadge("BadgeQuest", 16, 4),
    friend     = TooltipEngine.composeMediaBadge("BadgeFriend", 15, 4),
    bnetfriend = TooltipEngine.composeMediaBadge("BadgeBNet", 15, 4),
    TANK       = TooltipEngine.composeMediaBadge("RoleTank", 15, 4),
    HEALER     = TooltipEngine.composeMediaBadge("RoleHealer", 15, 4),
    DAMAGER    = TooltipEngine.composeMediaBadge("RoleDamager", 15, 4),
}

TooltipEngine.bgs = {
    solid   = "Interface\\Buttons\\WHITE8X8",
    gradual = "Interface\\Buttons\\GreyscaleRamp64",
    dark    = "Interface\\DialogFrame\\UI-DialogBox-Background-Dark",
    alpha   = "Interface\\Tooltips\\UI-Tooltip-Background",
    rock    = "Interface\\FrameGeneral\\UI-Background-Rock",
    marble  = "Interface\\FrameGeneral\\UI-Background-Marble",
}

local SUPPORTED_CLASS_ICONS = {
    WARRIOR = true, PALADIN = true, HUNTER = true, ROGUE = true, PRIEST = true,
    DEATHKNIGHT = true, SHAMAN = true, MAGE = true, WARLOCK = true, MONK = true,
    DRUID = true, DEMONHUNTER = true, EVOKER = true,
}
TooltipEngine.CUSTOM_CLASSES = SUPPORTED_CLASS_ICONS

local SUPPORTED_RACE_ICONS = {
    HUMAN = "Human", DWARF = "Dwarf", NIGHTELF = "NightElf", GNOME = "Gnome",
    ORC = "Orc", SCOURGE = "Scourge", UNDEAD = "Undead", TAUREN = "Tauren", TROLL = "Troll",
    SKYBORNE = "Skyborne", SKYBORNEALLIANCE = "Skyborne", SKYBORNEHORDE = "Skyborne",
    HIGHORDER = "Skyborne", HIGHORDERSKYBORNE = "Skyborne", WINDSHAPER = "Skyborne",
    WINDSHAPERSKYBORNE = "Skyborne",
}
TooltipEngine.CUSTOM_RACES = SUPPORTED_RACE_ICONS

function TooltipEngine:GetClassIcon(classToken)
    if type(classToken) ~= "string" then return nil end
    local upperToken = classToken:upper()
    if SUPPORTED_CLASS_ICONS[upperToken] then
        return TooltipEngine.composeMediaBadge("Class_" .. upperToken, 16)
    end
    local tcoords = _G.CLASS_ICON_TCOORDS and _G.CLASS_ICON_TCOORDS[upperToken]
    if tcoords then
        return ("|TInterface\\TargetingFrame\\UI-Classes-Circles:15:15:0:0:256:256:%d:%d:%d:%d|t"):format(
            tcoords[1] * 256, tcoords[2] * 256, tcoords[3] * 256, tcoords[4] * 256
        )
    end
    return nil
end

function TooltipEngine:GetRaceIcon(raceToken)
    if type(raceToken) ~= "string" then return nil end
    local cleanKey = (raceToken:gsub("[%s_%-]", "")):upper()
    local fileSuffix = SUPPORTED_RACE_ICONS[cleanKey]
    if fileSuffix then
        return TooltipEngine.composeMediaBadge("Race_" .. fileSuffix, 16)
    end
    return nil
end

function TooltipEngine.clampUnitRange(numVal)
    local nodeEntry = tonumber(numVal) or 1
    if nodeEntry < 0 then return 0 elseif nodeEntry > 1 then return 1 end
    return nodeEntry
end

function TooltipEngine.safecolor(r, g, b, a)
    return TooltipEngine.clampUnitRange(r), TooltipEngine.clampUnitRange(g), TooltipEngine.clampUnitRange(b), TooltipEngine.clampUnitRange(a)
end

function TooltipEngine:GetHexColor(r, g, b)
    if type(r) == "table" then
        if r.r then
            r, g, b = r.r, r.g, r.b
        else
            r, g, b = r[1], r[2], r[3]
        end
    end
    return ("%02x%02x%02x"):format(
        TooltipEngine.clampUnitRange(r) * 255, TooltipEngine.clampUnitRange(g) * 255, TooltipEngine.clampUnitRange(b) * 255
    )
end

function TooltipEngine:GetRGBColor(hexStr)
    if type(hexStr) ~= "string" or not hexStr:match("^%x%x%x%x%x%x$") then
        return 1, 1, 1
    end
    return tonumber(hexStr:sub(1, 2), 16) / 255,
           tonumber(hexStr:sub(3, 4), 16) / 255,
           tonumber(hexStr:sub(5, 6), 16) / 255
end

function TooltipEngine:Paint(labelStr, r, g, b)
    if not labelStr then return nil end
    return "|cff" .. self:GetHexColor(r, g, b) .. labelStr .. "|r"
end

function TooltipEngine.LineRegions(tipFrame, lineIdx)
    local baseName = tipFrame and tipFrame:GetName()
    if not baseName then return nil, nil end
    return _G[baseName .. "TextLeft" .. lineIdx], _G[baseName .. "TextRight" .. lineIdx]
end

-- The "EzWoW - Tooltip" name line. On a tooltip the game fills with its data (an item, a unit ...) our row
-- block (Core/Block.lua) ends with it: another EzWoW part that put rows of its own on that fill (the shared
-- library's rows, through _G.EzWoWTooltipAttribute) asks for it here, and the block draws it, also when it
-- has no rows of its own. A tooltip an EzWoW window fills itself (no game data) gets it as its last row,
-- once per display. No row is moved or read back for it.
TooltipEngine.ATTRIBUTION_TEXT = "EzWoW - Tooltip"
local ATTRIBUTION_R, ATTRIBUTION_G, ATTRIBUTION_B = 0.5, 0.5, 0.5
local nameAsked = PlatformBridge.weakTable()      -- tooltip -> the name line was asked for on this fill
local nameAdded = PlatformBridge.weakTable()      -- tooltip -> the name line row was added (own tooltips)
local clearHooked = PlatformBridge.weakTable()
local unpackValues = unpack or table.unpack

function TooltipEngine.IsAttributionText(text)
    if text == nil or PlatformBridge.issecret(text) then return false end
    return text == TooltipEngine.ATTRIBUTION_TEXT
end

local function attributionRegions(tipFrame, tipName, lineIdx)
    return _G[tipName .. "TextLeft" .. lineIdx], _G[tipName .. "TextRight" .. lineIdx]
end

local function rowText(tipFrame, tipName, index)
    local region = attributionRegions(tipFrame, tipName, index)
    return region and PlatformBridge.nosecret(region:GetText())
end

-- The client can put two bag headers above the primary item. Trust its
-- recorded item row when there is a prefix, never an unrelated appended item.
local function itemTitleIndex(tipFrame, tipName, data, first)
    local text = PlatformBridge.nosecret(first.leftText)
    if type(text) ~= "string" then return nil end
    local index = tonumber(PlatformBridge.nosecret(first.lineIndex))
    if index and index > 1 then
        if ns.Tip.IsPrimary(tipFrame, data) == true then return index end
    elseif rowText(tipFrame, tipName, 1) == text then
        return 1
    end
end

-- one game row written with a copy taken earlier (KeepItemLines below)
local function writeLine(tipFrame, tipName, lineIdx, lineCopy)
    local leftRegion, rightRegion = attributionRegions(tipFrame, tipName, lineIdx)
    if not leftRegion then return end
    leftRegion:SetText(lineCopy.leftText)
    leftRegion:SetTextColor(unpackValues(lineCopy.leftColor))
    -- word wrap is left alone: the game reuses these rows for later tooltips,
    -- and a row set to no-wrap cuts every long line it shows later with "..."
    if lineCopy.leftShown then leftRegion:Show() else leftRegion:Hide() end
    if rightRegion then
        rightRegion:SetText(lineCopy.rightText)
        if lineCopy.rightColor then rightRegion:SetTextColor(unpackValues(lineCopy.rightColor)) end
        if lineCopy.rightShown then rightRegion:Show() else rightRegion:Hide() end
    end
end

-- other EzWoW addons' lines on item and unit tooltips (Libs/EzWoWShare) share this one name line
_G.EzWoWTooltipAttribute = function(tipFrame)
    if TooltipEngine.AttributeTooltip then return TooltipEngine.AttributeTooltip(tipFrame) end
end

-- the name line was asked for on this fill of the game's data (Core/Block.lua draws it)
function TooltipEngine.NameLineAsked(tipFrame)
    return nameAsked[tipFrame] == true
end

local function hookClear(tipFrame)
    if clearHooked[tipFrame] or type(tipFrame.HookScript) ~= "function" then return end
    if tipFrame.HasScript and not tipFrame:HasScript("OnTooltipCleared") then return end
    clearHooked[tipFrame] = true
    tipFrame:HookScript("OnTooltipCleared", function(self) nameAsked[self], nameAdded[self] = nil, nil end)
end

local function hasGameData(tipFrame)
    local f = tipFrame.GetPrimaryTooltipData
    if type(f) ~= "function" then return false end
    local ok, data = pcall(f, tipFrame)
    return ok and data ~= nil
end

function TooltipEngine.AttributeTooltip(tipFrame)
    if not TooltipEngine.IsDecoratableTooltip(tipFrame) then return end
    hookClear(tipFrame)
    local block = ns.Block
    if block and hasGameData(tipFrame) then
        if not nameAsked[tipFrame] then
            nameAsked[tipFrame] = true
            -- (the block of this fill drawn already: drawn again with the name line)
            block.Refresh(tipFrame)
        end
        return
    end
    if nameAdded[tipFrame] or type(tipFrame.AddDoubleLine) ~= "function" then return end
    -- one name line per tooltip: none when our block draws it on this tooltip or the game's rows have it
    -- (2026-12-03 dev check: "EzWoW - Tooltip" twice)
    if block and ((type(block.TagShown) == "function" and block.TagShown(tipFrame))
        or (type(block.GameHasTag) == "function" and block.GameHasTag(tipFrame))) then
        nameAdded[tipFrame] = true
        return
    end
    tipFrame:AddDoubleLine(" ", TooltipEngine.ATTRIBUTION_TEXT, 0, 0, 0, ATTRIBUTION_R, ATTRIBUTION_G, ATTRIBUTION_B)
    nameAdded[tipFrame] = true
end

-- The game sometimes answers the refill of an item tooltip it showed in full a moment ago with nothing but
-- the red "Retrieving item information" line (it lets go of the item's data for a moment and takes it up
-- again). A bag slot's tooltip, filled again every 0.2 s while the mouse rests on it, then turned into that
-- one line and back, shrinking and growing each time (2026-11-29 user video: 늘푸른 주머니, five times in
-- three seconds; the dev check saw the same on character slots, quest rewards and chat links).
-- The rows the game put on a tooltip for an item are remembered at each full fill. When the same item on
-- the same owner then comes as that one line, the remembered rows take its place (the first row written
-- over, the rest added the way they were), and this addon's lines follow as on any fill. Kept for
-- STUB_KEEP_FOR seconds after the last full fill: an item whose data really is not there shows the game's line.
local STUB_KEEP_FOR = 3.0
local LONG_ROW = 60                             -- bytes: a row this long with no game line to tell wraps
local fullLooks = PlatformBridge.weakTable()    -- tooltip -> { owner, id, at, n, rows }
TooltipEngine.stubKept = { count = 0 }          -- how often, when and for which item (dev check)

-- -> true: the tooltip came as the one-line answer and has its last full rows again
function TooltipEngine.KeepItemLines(tipFrame, tooltipData)
    local stub = _G.RETRIEVING_ITEM_INFO
    if type(tipFrame) ~= "table" or type(tooltipData) ~= "table" or type(tooltipData.lines) ~= "table"
        or type(stub) ~= "string" or stub == "" then return false end
    local tipName = tipFrame.GetName and PlatformBridge.nosecret(tipFrame:GetName())
    local first = tooltipData.lines[1]
    local firstText = type(first) == "table" and first.leftText or nil
    local id = tooltipData.id
    if type(tipName) ~= "string" or PlatformBridge.anysecret(firstText, id) or type(firstText) ~= "string" then return false end
    id = tonumber(id)
    local okNum, count = pcall(tipFrame.NumLines, tipFrame)
    count = okNum and tonumber(PlatformBridge.nosecret(count)) or nil
    local okOwner, owner = pcall(tipFrame.GetOwner, tipFrame)
    owner = okOwner and owner or nil
    local start = itemTitleIndex(tipFrame, tipName, tooltipData, first)
    if not id or not count or not start or start > count or rowText(tipFrame, tipName, start) ~= firstText then return false end
    local itemCount = count - start + 1
    local now = GetTime and GetTime() or 0

    if firstText ~= stub then
        -- a full fill: its rows as they are now (the game's, before this addon adds its own)
        local look = fullLooks[tipFrame]
        if not look then look = { rows = {} }; fullLooks[tipFrame] = look end
        look.n = 0
        for index = start, count do
            local leftRegion, rightRegion = attributionRegions(tipFrame, tipName, index)
            if not leftRegion then return false end
            local leftText = leftRegion:GetText()
            local lr, lg, lb = leftRegion:GetTextColor()
            local rightText, rr, rg, rb, rightShown
            if rightRegion then
                rightText = rightRegion:GetText()
                rr, rg, rb = rightRegion:GetTextColor()
                rightShown = rightRegion:IsShown()
            end
            if PlatformBridge.anysecret(leftText, lr, lg, lb, rightText, rr, rg, rb) then return false end
            local position = index - start + 1
            local row = look.rows[position]
            if not row then row = { leftColor = {}, rightColor = {} }; look.rows[position] = row end
            row.leftText, row.leftShown = leftText, leftRegion:IsShown() and true or false
            row.leftColor[1], row.leftColor[2], row.leftColor[3], row.leftColor[4] = lr or 1, lg or 1, lb or 1, 1
            row.rightText, row.rightShown = rightText, rightShown and true or false
            row.rightColor[1], row.rightColor[2], row.rightColor[3], row.rightColor[4] = rr or 1, rg or 1, rb or 1, 1
            -- (how the row was added is not readable from the row: CanWordWrap() is true for every row here)
            row.wrap = (type(leftText) == "string" and #leftText >= LONG_ROW) or nil
            row.offset = nil
        end
        -- wrap and indent of the game's own lines: from the line data (it carries the row it went to)
        local sameCount = #tooltipData.lines == itemCount
        for position, lineData in ipairs(tooltipData.lines) do
            if type(lineData) == "table" then
                local index = tonumber(PlatformBridge.nosecret(lineData.lineIndex)) or (sameCount and start + position - 1)
                local row = index and index >= start and index <= count and look.rows[index - start + 1]
                if row then
                    row.wrap = PlatformBridge.nosecret(lineData.wrapText) == true or nil
                    row.offset = tonumber(PlatformBridge.nosecret(lineData.leftOffset))
                end
            end
        end
        look.owner, look.id, look.at, look.n = owner, id, now, itemCount
        return false
    end

    -- the one-line answer
    local look = fullLooks[tipFrame]
    if not look or (look.n or 0) < 2 or look.id ~= id or look.owner ~= owner
        or now < look.at or now - look.at > STUB_KEEP_FOR then return false end
    for position = 1, math.min(itemCount, look.n) do
        writeLine(tipFrame, tipName, start + position - 1, look.rows[position])
    end
    for position = itemCount + 1, look.n do
        local row = look.rows[position]
        local leftColor, rightColor = row.leftColor, row.rightColor
        local leftText = type(row.leftText) == "string" and row.leftText or " "
        if TooltipEngine.IsAttributionText(row.rightText) or TooltipEngine.IsAttributionText(row.leftText) then
            -- (our name line is never put back in the game's rows: the row block draws it)
        elseif row.rightShown and type(row.rightText) == "string" and row.rightText ~= "" then
            tipFrame:AddDoubleLine(leftText, row.rightText, leftColor[1], leftColor[2], leftColor[3],
                rightColor[1], rightColor[2], rightColor[3])
        else
            tipFrame:AddLine(leftText, leftColor[1], leftColor[2], leftColor[3], row.wrap, row.offset)
        end
    end
    if count > 1 then
        -- rows written over keep the font of what they held: sized for what they hold now
        local sizer = _G.EzWoWTooltipTagSizer
        if sizer and sizer.Refit then pcall(sizer.Refit, tipFrame) end
    end
    local kept = TooltipEngine.stubKept
    kept.count, kept.at, kept.id = (kept.count or 0) + 1, now, id
    return true
end

-- A refresh can return an incomplete set section, including only one of a bag item's pieces.
-- Retain the complete section for the verified item and lookup source until the game supplies it again.
do
    local Kit = ns.Kit
    local processor = _G.TooltipDataProcessor
    local itemType = Enum and Enum.TooltipDataType and Enum.TooltipDataType.Item
    local lineTypes = Enum and Enum.TooltipDataLineType
    local lastSet, pendingSet
    local replacements = setmetatable({}, { __mode = "k" })
    local equippedSets, comparedSets, itemSets, bagSets, itemSetCount = {}, {}, {}, {}, 0
    local ITEM_SET_CACHE_LIMIT = 64
    local WARM_EQUIPMENT = "EzWoW-Tooltip:equipment-sets"
    local warmPending = false

    local function setPattern(format)
        if type(format) ~= "string" or format == "" then return nil end
        return "^" .. format:gsub("%%%d*%$?([ds])", "\1%1")
            :gsub("[%^%$%(%)%%%.%[%]%*%+%-%?]", "%%%0")
            :gsub("\1d", "(%%d+)"):gsub("\1s", "(.+)") .. "$"
    end

    local headerPattern = setPattern(_G.ITEM_SET_NAME or "%s (%d/%d)")
    local bonusPattern = setPattern(_G.ITEM_SET_BONUS)
    local inactivePattern = setPattern(_G.ITEM_SET_BONUS_GRAY)

    local function lineText(line, isTitle)
        if type(line) ~= "table" or Kit.IsSecret(line) then return nil end
        local lineType = Kit.Num(line.type)
        local blank = lineType == lineTypes.Blank or (lineTypes.Separator and lineType == lineTypes.Separator)
        if not isTitle and lineType ~= lineTypes.None and (not lineTypes.DisabledLine or lineType ~= lineTypes.DisabledLine)
            and not blank then return nil end
        if Kit.IsSecret(line.leftText) or Kit.IsSecret(line.rightText) then return nil end
        if type(line.rightText) == "string" and line.rightText ~= "" then return nil end
        local text = Kit.Str(line.leftText)
        if not text then return blank and "" or nil end
        return text:gsub("|cn[%w_]+:", ""):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):match("^%s*(.-)%s*$")
    end

    local function isBonus(text)
        return (inactivePattern and text:match(inactivePattern)) or (bonusPattern and text:match(bonusPattern))
    end

    local function setSection(lines, knownName, findSmall)
        local fallbackTotal, fallbackFirst, candidateName, candidateTotal, candidateFirst
        for i = 2, #lines do
            local text = lineText(lines[i])
            local name, worn, total
            if text then name, worn, total = text:match(headerPattern) end
            worn, total = tonumber(worn), tonumber(total)
            if name and worn and total and worn <= total and total <= #lines - i then
                local endOfPieces = i + total
                local valid = true
                for j = i + 1, endOfPieces do
                    local piece = lineText(lines[j])
                    if not piece or piece == "" or isBonus(piece) then valid = false; break end
                end
                if valid then
                    local last, required = endOfPieces, 0
                    for j = last + 1, #lines do
                        local text = lineText(lines[j])
                        local bonus = text and isBonus(text)
                        if not text or (text ~= "" and not bonus) then break end
                        if bonus then
                            last = j
                            required = math.max(required, tonumber(bonus) or 0)
                        end
                    end
                    if last > endOfPieces then return name, total, i, last, total > 0 and required <= total, required end
                    if name == knownName then
                        fallbackTotal, fallbackFirst = total, i
                    elseif findSmall and not candidateName then
                        candidateName, candidateTotal, candidateFirst = name, total, i
                    end
                end
            end
        end
        if fallbackFirst then return knownName, fallbackTotal, fallbackFirst, fallbackFirst + fallbackTotal, false end
        if candidateName then
            return candidateName, candidateTotal, candidateFirst, candidateFirst + candidateTotal, false, nil, true
        end
    end

    -- The game can send a tiny first list without its bonus rows. Verify the
    -- header with the game's set name before treating it as a set at all.
    local function setIDFor(item, name)
        if not (item and C_Item and C_Item.GetItemInfo and C_Item.GetItemSetInfo) then return nil end
        local ok, setID = Kit.SafeCall(function() return select(16, C_Item.GetItemInfo(item)) end)
        setID = ok and Kit.Num(setID)
        if not setID or setID <= 0 then return nil end
        local found, setName = Kit.SafeCall(C_Item.GetItemSetInfo, setID)
        if found and Kit.Str(setName) == name then return setID end
    end

    local function copySet(lines, first, last)
        local rows = {}
        for i = first, last do
            local line = lines[i]
            local color = line.leftColor
            if Kit.IsSecret(color) then return nil end
            color = color or _G.NORMAL_FONT_COLOR
            local r, g, b
            if color then
                if type(color) ~= "table" then return nil end
                r, g, b = Kit.Num(color.r), Kit.Num(color.g), Kit.Num(color.b)
                if not (r and g and b) then return nil end
            end
            rows[#rows + 1] = { text = Kit.Str(line.leftText) or " ", r = r, g = g, b = b,
                wrap = Kit.Bool(line.wrapText), offset = Kit.Num(line.leftOffset) }
        end
        return rows
    end

    local function clearFill()
        lastSet, replacements[_G.GameTooltip], pendingSet = nil, nil, nil
    end

    local function replaceSet(tip, lines, first, last, rows)
        local consumed = {}
        for i = first, last do consumed[lines[i]] = true end
        replacements[tip] = { first = lines[first], consumed = consumed, rows = rows }
    end

    local function rememberEquipment(name, total, rows, lines, first, slot, link)
        local known = equippedSets[name]
        if known and total < known.total then return end
        local links = known and known.links or {}
        local members = {}
        for i = first + 1, first + total do members[lineText(lines[i])] = true end
        links[slot] = link
        equippedSets[name] = { total = total, rows = rows, links = links, members = members,
            setID = known and known.setID or setIDFor(link, name) }
    end

    local function warmEquipment()
        local api = C_TooltipInfo and C_TooltipInfo.GetInventoryItem
        if not warmPending or type(api) ~= "function" or Kit.InCombat() then return end
        warmPending = false
        Kit.Job(WARM_EQUIPMENT, function()
            for slot = 1, 19 do
                if Kit.InCombat() then warmPending = true; return end
                local okLink, item = pcall(_G.GetInventoryItemLink, "player", slot)
                local link = okLink and Kit.Str(item)
                link = link and link:match("(item:[%d:%-]+)")
                if link then
                    local ok, data = pcall(api, "player", slot)
                    local lines = ok and type(data) == "table" and not Kit.IsSecret(data) and data.lines
                    if type(lines) == "table" and not Kit.IsSecret(lines) then
                        local name, total, first, last, complete = setSection(lines)
                        local rows = complete and copySet(lines, first, last)
                        if rows and not equippedSets[name] then
                            rememberEquipment(name, total, rows, lines, first, slot, link)
                        end
                    end
                end
                Kit.Pause()
            end
        end)
    end

    local function invalidateEquipment()
        clearFill()
        equippedSets, comparedSets, itemSets, bagSets, itemSetCount = {}, {}, {}, {}, 0
        wipe(replacements)
        Kit.CancelJob(WARM_EQUIPMENT)
        warmPending = true
        warmEquipment()
    end

    local function characterEquipmentSlot(owner)
        local ok, name = pcall(owner.GetName, owner)
        name = ok and Kit.Str(name)
        if not name or not name:match("^Character%a+%d*Slot$") or _G[name] ~= owner then return nil end
        local okSlot, slot = pcall(owner.GetID, owner)
        slot = okSlot and Kit.Num(slot)
        return slot and slot >= 1 and slot <= 19 and slot or nil
    end

    function TooltipEngine.IsSetLoading(tip)
        if not pendingSet or tip ~= _G.GameTooltip then return false end
        local ok, data = Kit.SafeCall(tip.GetPrimaryTooltipData, tip)
        return ok and not Kit.IsSecret(data) and data == pendingSet
    end

    local function prepareEquippedComparison(tip, data)
        local tipCore = ns.Tip
        if not tipCore or tipCore.Forbidden(tip) or not tipCore.LinesOn() or not tipCore.IsComparison(tip) then return end
        if Kit.IsSecret(data) or type(data) ~= "table" or tipCore.IsPrimary(tip, data) ~= true then return end
        replacements[tip] = nil
        local lines = data.lines
        if Kit.IsSecret(lines) or type(lines) ~= "table" then return end
        local name, total, first, last, complete = setSection(lines, nil, true)
        if not name then return end
        local id = Kit.Num(data.id)
        local link = Kit.Str(data.hyperlink)
        local setID = setIDFor(link and link ~= "" and link or id, name)
        local cached = equippedSets[name]
        if cached and not ((setID and setID == cached.setID)
            or (not setID and cached.members[lineText(lines[1], true)])) then cached = nil end
        local known = setID and comparedSets[setID]
        if known and (not cached or known.total > cached.total) then cached = known end
        if cached and (not complete or total < cached.total) then
            replaceSet(tip, lines, first, last, cached.rows)
        elseif setID and complete and (not known or total > known.total) then
            local rows = copySet(lines, first, last)
            if rows then comparedSets[setID] = { total = total, rows = rows } end
        end
    end

    local function prepareSet(tip, data)
        if tip ~= _G.GameTooltip then return prepareEquippedComparison(tip, data) end
        local tipCore = ns.Tip
        if not tipCore or tipCore.Forbidden(tip) or not tipCore.LinesOn() then clearFill(); return end
        local ok, info = Kit.SafeCall(tip.GetPrimaryTooltipInfo, tip)
        if not ok or type(info) ~= "table" or Kit.IsSecret(info) or Kit.IsSecret(info.tooltipData)
            or type(data) ~= "table" or Kit.IsSecret(data) or info.tooltipData ~= data then return end
        replacements[tip], pendingSet = nil, nil
        local getter, args = Kit.Str(info.getterName), info.getterArgs
        if type(args) ~= "table" or Kit.IsSecret(args) then args = {} end
        local slot, owner = Kit.Num(args[2]), tipCore.OwnerOf(tip)
        local lines = data.lines
        if not owner or type(lines) ~= "table" or Kit.IsSecret(lines) then clearFill(); return end

        local id, guid = Kit.Num(data.id), Kit.Str(data.guid)
        local okName, ownerName = Kit.SafeCall(owner.GetName, owner)
        ownerName = okName and Kit.Str(ownerName)
        local bagSlot = ownerName and ownerName:match("^EzWoWBagsSlot%d+$")
        local location, linkAPI, link
        if getter == "GetInventoryItem" and Kit.Str(args[1]) == "player" then
            location, linkAPI = "player", _G.GetInventoryItemLink
            slot = slot or characterEquipmentSlot(owner)
        elseif not getter then
            slot = characterEquipmentSlot(owner)
            if slot then
                location, linkAPI = "player", _G.GetInventoryItemLink
            elseif id and lastSet and lastSet.owner == owner and lastSet.id == id and type(lastSet.location) == "number" then
                location, slot = lastSet.location, lastSet.slot
                linkAPI = C_Container and C_Container.GetContainerItemLink
            end
        elseif getter == "GetBagItem" then
            location = Kit.Num(args[1])
            linkAPI = C_Container and C_Container.GetContainerItemLink
        elseif getter == "GetHyperlink" then
            location, slot, link = "link", 0, Kit.Str(args[1])
        elseif getter == "GetItemByID" then
            local requested = Kit.Num(args[1])
            if requested then location, slot, link = "id", 0, "item:" .. requested end
        end
        -- Native refills can switch accessors. Derive the live bag and slot
        -- from the owned button when the primary data still matches its item.
        local entry = bagSlot and owner.ezEntry
        if type(location) ~= "number" and location ~= "player" and id and type(entry) == "table"
            and not Kit.IsSecret(entry) and Kit.Num(entry.id) == id then
            location, slot = Kit.Num(entry.bag), Kit.Num(entry.slot)
            linkAPI = C_Container and C_Container.GetContainerItemLink
        end
        -- A gear list row has its own link even if a native refill omits its getter.
        if location == nil and id and id > 0 and (Kit.Bool(owner.isGearRow) or Kit.Bool(owner.isSearchRow)) then
            local rowLink = Kit.Str(owner.link)
            if rowLink and tonumber(rowLink:match("item:(%d+)")) == id then
                location, slot, link = "link", 0, rowLink
            end
        end
        if location == nil or not slot then clearFill(); return end

        if linkAPI then
            local okLink, item = pcall(linkAPI, location, slot)
            link = okLink and Kit.Str(item)
        end
        -- Color, label and hyperlink wrappers are display data, not part of the item variant.
        link = link and link:match("(item:[%d:%-]+)")
        if type(location) == "number" and (not link or id and link == "item:" .. id) then
            local hyperlink = Kit.Str(data.hyperlink)
            local dataLink = hyperlink and hyperlink:match("(item:[%d:%-]+)")
            if id and dataLink and tonumber(dataLink:match("item:(%d+)")) == id then link = dataLink end
        end
        -- The same bag item can lose its full link while C_TooltipInfo refills it.
        -- Reuse the verified variant only if the game still identifies the same instance.
        if type(location) == "number" and id and guid and lastSet and lastSet.owner == owner
            and lastSet.location == location and lastSet.slot == slot and lastSet.id == id and lastSet.guid == guid
            and (not link or link == "item:" .. id) then
            link = lastSet.link
        end
        local linkID = link and tonumber(link:match("item:(%d+)"))
        local bag = type(location) == "number"
        if Kit.IsSecret(data.id) or (linkID and id and id > 0 and id ~= linkID) then clearFill(); return end
        local itemID = linkID or (bag and id)
        if not itemID or itemID <= 0 then clearFill(); return end
        local cacheKey = link and location ~= "player" and (bag and "bag" or location) .. ":" .. link
        local known = cacheKey and itemSets[cacheKey]
        local sameSlot = lastSet and lastSet.owner == owner and lastSet.location == location
            and lastSet.slot == slot and lastSet.link == link
            and (not lastSet.guid or not guid or lastSet.guid == guid)
        local knownName = sameSlot and lastSet.name or (known and known.name)
        local checkHeader = bag or location == "link" or location == "player"
        local name, total, first, last, complete, required, needsVerification = setSection(lines, knownName, checkHeader)
        -- A bag refill can return only the ID or change its hyperlink form.
        -- A set ID checked against the current item and header is invariant across those accessors.
        local setID
        if name and (bag or needsVerification) then
            local item = link and link ~= "item:" .. itemID and link or itemID
            setID = (sameSlot and lastSet.name == name and lastSet.setID)
                or (known and known.name == name and known.setID) or setIDFor(item, name)
        end
        if not name or (needsVerification and not setID) then
            -- Text can be absent for one refill; keep the last verified set for this same slot.
            if not sameSlot then clearFill() end
            return
        end
        if needsVerification and bag and total >= 4 then complete = true end
        local cached
        if sameSlot and lastSet.name == name then
            cached = lastSet
        elseif known and known.name == name then
            cached = known
        elseif bag and setID and bagSets[setID] then
            cached = bagSets[setID]
        elseif location == "player" then
            local known = equippedSets[name]
            if known and (known.links[slot] == link
                or (not known.links[slot] and known.members[lineText(lines[1], true)])) then
                cached = known
            end
        end
        -- Keep a cold one-to-three-piece answer hidden for a native refill. The
        -- display gate still has a timeout for a genuine small set or a cold item.
        if checkHeader and not cached and total < 4 then pendingSet = data end
        if cached and (total < cached.total or not complete) then
            if location == "player" and cached.links then cached.links[slot] = link end
            replaceSet(tip, lines, first, last, cached.rows)
        elseif complete then
            local rows = copySet(lines, first, last)
            lastSet = rows and { owner = owner, location = location, slot = slot, link = link,
                id = itemID, guid = guid, name = name, setID = setID, total = total, rows = rows } or nil
            if rows and location == "player" then
                rememberEquipment(name, total, rows, lines, first, slot, link)
            elseif rows and (cacheKey or (bag and setID)) then
                local snapshot = { name = name, setID = setID, total = total, rows = rows }
                if (cacheKey and not itemSets[cacheKey]) or (not cacheKey and not bagSets[setID]) then
                    if itemSetCount >= ITEM_SET_CACHE_LIMIT then itemSets, bagSets, itemSetCount = {}, {}, 0 end
                    itemSetCount = itemSetCount + 1
                end
                if cacheKey then itemSets[cacheKey] = snapshot end
                if bag and setID then bagSets[setID] = snapshot end
            end
        else
            lastSet = nil
            if total == 0 or (required or 0) > total then
                pendingSet = data
            end
        end
    end

    local function restoreSetLine(tip, line)
        local replacement = replacements[tip]
        if not replacement or Kit.IsSecret(line) or not replacement.consumed[line] then return end
        if line == replacement.first then
            for _, row in ipairs(replacement.rows) do tip:AddLine(row.text, row.r, row.g, row.b, row.wrap, row.offset) end
        end
        replacement.consumed[line] = nil
        return true
    end

    if Kit and itemType and lineTypes and lineTypes.None and lineTypes.Blank and headerPattern and bonusPattern
        and inactivePattern and type(processor) == "table" and type(processor.AddTooltipPreCall) == "function"
        and type(processor.AddLinePreCall) == "function" and _G.GameTooltip then
        processor.AddTooltipPreCall(itemType, prepareSet)
        processor.AddLinePreCall(lineTypes.None, restoreSetLine)
        processor.AddLinePreCall(lineTypes.Blank, restoreSetLine)
        if lineTypes.Separator then processor.AddLinePreCall(lineTypes.Separator, restoreSetLine) end
        if lineTypes.DisabledLine then processor.AddLinePreCall(lineTypes.DisabledLine, restoreSetLine) end
        Kit.On(TooltipEngine, "PLAYER_REGEN_ENABLED", warmEquipment)
        Kit.On(TooltipEngine, "PLAYER_EQUIPMENT_CHANGED", invalidateEquipment)
        Kit.On(TooltipEngine, "PLAYER_ENTERING_WORLD", invalidateEquipment)
        _G.GameTooltip:HookScript("OnHide", function()
            -- The game can hide and reopen the tooltip for the same item during a refill.
            replacements[_G.GameTooltip], pendingSet = nil, nil
        end)
    end
end

-- A trade countdown is sent both as a typed line and as plain text
-- on item refills. Keep it as one native row with a deterministic wrap.
do
    local Kit = ns.Kit
    local processor = _G.TooltipDataProcessor
    local lineTypes = Enum and Enum.TooltipDataLineType
    local format = Kit and Kit.Str(_G.BIND_TRADE_TIME_REMAINING)
    local prefix = format and format:match("^(.-)%%[%d%$]*s")

    local function wrapTrade(tip, line)
        if tip ~= GameTooltip or not ns.Tip or not ns.Block or ns.Tip.Forbidden(tip)
            or Kit.IsSecret(line) or type(line) ~= "table" then return end
        local text = Kit.Str(line.leftText)
        if not text then return end
        if Kit.Num(line.type) ~= lineTypes.TradeTimeRemaining then
            local plain = text:gsub("^|c%x%x%x%x%x%x%x%x", ""):gsub("^|cn[%w_]+:", "")
            if not prefix or prefix == "" or plain:sub(1, #prefix) ~= prefix then return end
        end
        local owner = ns.Tip.OwnerOf(tip)
        local ok, name = Kit.SafeCall(owner and owner.GetName, owner)
        name = ok and Kit.Str(name)
        if not name or not name:match("^EzWoWBagsSlot%d+$") then return end
        local color, right = line.leftColor, line.rightText
        if Kit.IsSecret(right) or (right and right ~= "") or Kit.IsSecret(color) then return end
        color = color or _G.NORMAL_FONT_COLOR
        local r, g, b
        if color then
            if type(color) ~= "table" then return end
            r, g, b = Kit.Num(color.r), Kit.Num(color.g), Kit.Num(color.b)
            if not (r and g and b) then return end
        end
        local offset = Kit.Num(line.leftOffset)
        tip:AddLine(ns.Block.WrapBagTradeNote(tip, text, offset), r, g, b, true, offset)
        return true
    end

    if Kit and lineTypes and processor and type(processor.AddLinePreCall) == "function" then
        if lineTypes.TradeTimeRemaining then processor.AddLinePreCall(lineTypes.TradeTimeRemaining, wrapTrade) end
        if lineTypes.None and prefix and prefix ~= "" then processor.AddLinePreCall(lineTypes.None, wrapTrade) end
    end
end

-- A comparison tooltip (the equipped item beside an item's tooltip) is filled by the game only when the
-- main tooltip is filled again. When the equipped item's data was away it came as the one red "Retrieving
-- item information" line and stayed so while the mouse rested on an icon that does not fill its tooltip
-- again (2026-12-04 user screenshot: a dungeon loot icon). The item's data is asked for, and the comparison
-- is shown again when the answer comes (or after a short wait), at most COMPARE_TRIES times for one item on
-- one main tooltip and owner.
local COMPARE_TIPS = {
    ShoppingTooltip1 = true, ShoppingTooltip2 = true,
    ItemRefShoppingTooltip1 = true, ItemRefShoppingTooltip2 = true,
}
local COMPARE_TRIES = 3
local COMPARE_WAIT = { 0.5, 1.0, 2.0 }          -- seconds to the next try when no load answer comes first
local compareWatch = PlatformBridge.weakTable() -- comparison tooltip -> { tip, main, owner, id, tries, token }
local compareEvents
TooltipEngine.compareRetries = 0                -- comparisons shown again (dev check, tests)

local function frameOwner(frame)
    if type(frame) ~= "table" or type(frame.GetOwner) ~= "function" then return nil end
    local ok, owner = pcall(frame.GetOwner, frame)
    return ok and owner or nil
end

local function frameShown(frame)
    if type(frame) ~= "table" or type(frame.IsShown) ~= "function" then return false end
    local ok, isShown = pcall(frame.IsShown, frame)
    return ok and PlatformBridge.nosecret(isShown) == true
end

local function firstRowText(tipFrame)
    local tipName = tipFrame.GetName and PlatformBridge.nosecret(tipFrame:GetName())
    if type(tipName) ~= "string" then return nil end
    return rowText(tipFrame, tipName, 1)
end

-- the game's one-line answer (this addon may have put the item's icon in front of it)
local function isStubRow(text)
    local stub = _G.RETRIEVING_ITEM_INFO
    return type(text) == "string" and type(stub) == "string" and stub ~= "" and text:find(stub, 1, true) ~= nil
end

-- An item whose use spell the game has not loaded yet: the game leaves its "Use:" row out and fills the
-- tooltip again when the spell comes (2026-12-12 dev check: a vendor item's "사용 효과: ..." row came 89 ms
-- after the tooltip showed, 216x210 -> 245x251). The spell is asked for, and the show delay waits for that
-- fill like for the one-line answer; a spell that does not come within SPELL_GIVE_UP is not waited for again.
local SPELL_GIVE_UP = 0.6
local spellAsked, spellOrder, spellCursor = {}, {}, 0
TooltipEngine.spellWaits = { count = 0 }         -- how often the show delay waited for a use spell (dev check)

function TooltipEngine.ItemSpellLoading(data)
    local itemAPI, spellAPI = _G.C_Item, _G.C_Spell
    if type(itemAPI) ~= "table" or type(spellAPI) ~= "table" then return false end
    local getSpell, isCached = itemAPI.GetItemSpell, spellAPI.IsSpellDataCached
    if type(getSpell) ~= "function" or type(isCached) ~= "function" or type(data) ~= "table" then return false end
    local itemType = Enum and Enum.TooltipDataType and Enum.TooltipDataType.Item
    if itemType == nil or PlatformBridge.nosecret(data.type) ~= itemType then return false end
    local id = tonumber(PlatformBridge.nosecret(data.id))
    if not id or id <= 0 then return false end
    local okSpell, _, spellID = pcall(getSpell, id)
    spellID = okSpell and tonumber(PlatformBridge.nosecret(spellID)) or nil
    if not spellID or spellID <= 0 then return false end
    local okCached, cached = pcall(isCached, spellID)
    if not okCached or PlatformBridge.nosecret(cached) ~= false then return false end
    local now = GetTime and GetTime() or 0
    local first = spellAsked[spellID]
    if not first then
        spellCursor = spellCursor % 256 + 1
        if spellOrder[spellCursor] then spellAsked[spellOrder[spellCursor]] = nil end
        spellOrder[spellCursor], spellAsked[spellID] = spellID, now
        local waits = TooltipEngine.spellWaits
        waits.count, waits.at, waits.item, waits.spell = waits.count + 1, now, id, spellID
        if type(spellAPI.RequestLoadSpellData) == "function" then pcall(spellAPI.RequestLoadSpellData, spellID) end
        return true
    end
    return now - first < SPELL_GIVE_UP
end

function TooltipEngine.IsItemLoading(tipFrame)
    if not tipFrame or ns.Tip.Forbidden(tipFrame) then return false end
    if isStubRow(firstRowText(tipFrame)) then return true end
    local getter = tipFrame.GetPrimaryTooltipData
    if tipFrame ~= GameTooltip or type(getter) ~= "function" then return false end
    local ok, data = pcall(getter, tipFrame)
    data = ok and PlatformBridge.nosecret(data)
    if type(data) ~= "table" then return false end
    if TooltipEngine.ItemSpellLoading(data) then return true, "spell" end
    if type(PlatformBridge.nosecret(data.lines)) ~= "table" then return false end
    local first = PlatformBridge.nosecret(data.lines[1])
    if type(first) ~= "table" or not isStubRow(PlatformBridge.nosecret(first.leftText)) then return false end
    local index = tonumber(PlatformBridge.nosecret(first.lineIndex))
    local tipName = tipFrame.GetName and PlatformBridge.nosecret(tipFrame:GetName())
    return index and index > 1 and type(tipName) == "string" and isStubRow(rowText(tipFrame, tipName, index)) or false
end

local function compareStuck(w)
    local tipFrame = w.tip
    return compareWatch[tipFrame] == w and frameShown(tipFrame) and frameShown(w.main)
        and frameOwner(tipFrame) == w.main and frameOwner(w.main) == w.owner
        and TooltipEngine.IsItemLoading(tipFrame)
end

local function retryCompare(w, token)
    if w.token ~= token then return end
    w.token = nil
    if not compareStuck(w) then return end
    local showCompare = _G.GameTooltip_ShowCompareItem
    if type(showCompare) ~= "function" then return end
    w.tries = w.tries + 1
    TooltipEngine.compareRetries = TooltipEngine.compareRetries + 1
    -- (the anchor the game used for this main tooltip; its own default otherwise)
    local manager = _G.TooltipComparisonManager
    local anchor = type(manager) == "table" and manager.tooltip == w.main and manager.anchorFrame or nil
    pcall(showCompare, w.main, anchor)
end

local function onCompareItemLoad(_, _, rawID)
    local id = tonumber(PlatformBridge.nosecret(rawID))
    local waiting = false
    for _, w in pairs(compareWatch) do
        if w.token then
            waiting = true
            if w.id == id then
                local token = w.token
                C_Timer.After(0.05, function() retryCompare(w, token) end)
            end
        end
    end
    if not waiting and compareEvents then pcall(compareEvents.UnregisterEvent, compareEvents, "ITEM_DATA_LOAD_RESULT") end
end

-- the item post-call on a comparison tooltip; -> true when it came as the one-line answer and is watched
function TooltipEngine.WatchCompareStub(tipFrame, tooltipData)
    if type(tipFrame) ~= "table" or type(tooltipData) ~= "table" then return false end
    local tipName = tipFrame.GetName and PlatformBridge.nosecret(tipFrame:GetName())
    if not COMPARE_TIPS[tipName] or not isStubRow(firstRowText(tipFrame)) then return false end
    local id = tonumber(PlatformBridge.nosecret(tooltipData.id))
    local main = frameOwner(tipFrame)
    if not id or not main then return false end
    local owner = frameOwner(main)
    local w = compareWatch[tipFrame]
    if not w or w.main ~= main or w.owner ~= owner or w.id ~= id then
        w = { tip = tipFrame, main = main, owner = owner, id = id, tries = 0 }
        compareWatch[tipFrame] = w
    end
    if w.tries >= COMPARE_TRIES or w.token then return true end
    local token = {}
    w.token = token
    if not compareEvents and type(CreateFrame) == "function" then
        compareEvents = CreateFrame("Frame")
        compareEvents:SetScript("OnEvent", onCompareItemLoad)
    end
    if compareEvents then pcall(compareEvents.RegisterEvent, compareEvents, "ITEM_DATA_LOAD_RESULT") end
    local request = C_Item and C_Item.RequestLoadItemDataByID
    if type(request) == "function" then pcall(request, id) end
    C_Timer.After(COMPARE_WAIT[w.tries + 1] or 2, function() retryCompare(w, token) end)
    return true
end

-- A group token ("party1") can be locked inside instances while the same person
-- read through "mouseover" / "target" / "focus" is not. Returns a readable token
-- for the same unit, or the original one.
function TooltipEngine:ReadableUnit(unitToken, tooltipData)
    if not self:IsUnitRestricted(unitToken) then return unitToken end
    local guid = tooltipData and PlatformBridge.nosecret(tooltipData.guid)
    if not guid and unitToken and not PlatformBridge.issecret(unitToken) then
        guid = PlatformBridge.nosecret(UnitGUID(unitToken))
    end
    for _, alt in ipairs({ "mouseover", "target", "focus" }) do
        if alt ~= unitToken and not self:IsUnitRestricted(alt) then
            local altGUID = PlatformBridge.nosecret(UnitGUID(alt))
            local same = guid and altGUID and altGUID == guid
            if not same and not guid and unitToken then
                local ok, isSame = pcall(UnitIsUnit, alt, unitToken)
                same = ok and PlatformBridge.nosecret(isSame) == true
            end
            if same then return alt end
        end
    end
    return unitToken
end

function TooltipEngine:IsUnitRestricted(unitToken)
    if PlatformBridge.issecret(unitToken) or type(unitToken) ~= "string" or unitToken == "" then return true end
    if PlatformBridge.anysecret(UnitName(unitToken)) or PlatformBridge.anysecret(UnitClass(unitToken)) or PlatformBridge.anysecret(UnitRace(unitToken)) then
        return true
    end
    return PlatformBridge.anysecret(
        UnitSex(unitToken),
        UnitGUID(unitToken),
        UnitPVPName(unitToken),
        UnitCreatureType(unitToken),
        UnitIsPlayer(unitToken),
        UnitLevel(unitToken),
        UnitReaction(unitToken, "player")
    )
end

function TooltipEngine.DeepCopy(inputVal)
    if type(inputVal) ~= "table" then return inputVal end
    local cloned = {}
    for entryKey, entryValue in pairs(inputVal) do
        cloned[TooltipEngine.DeepCopy(entryKey)] = TooltipEngine.DeepCopy(entryValue)
    end
    return cloned
end

function TooltipEngine:MergeVariable(schemaTable, destTable)
    if type(destTable) ~= "table" then destTable = {} end
    if type(schemaTable) ~= "table" then return destTable end
    for entryKey, defaultVal in pairs(schemaTable) do
        local existingVal = destTable[entryKey]
        if existingVal == nil then
            destTable[entryKey] = TooltipEngine.DeepCopy(defaultVal)
        elseif type(existingVal) == "table" and type(defaultVal) == "table" then
            self:MergeVariable(defaultVal, existingVal)
        end
    end
    return destTable
end
