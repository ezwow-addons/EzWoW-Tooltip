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
    local titleRegion = attributionRegions(tipFrame, tipName, 1)
    local shownFirst = titleRegion and titleRegion:GetText()
    -- only a tooltip that starts with this item (not one the item was added to, below other lines)
    if not id or not count or count < 1 or PlatformBridge.issecret(shownFirst) or shownFirst ~= firstText then return false end
    local now = GetTime and GetTime() or 0

    if firstText ~= stub then
        -- a full fill: its rows as they are now (the game's, before this addon adds its own)
        local look = fullLooks[tipFrame]
        if not look then look = { rows = {} }; fullLooks[tipFrame] = look end
        look.n = 0
        for index = 1, count do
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
            local row = look.rows[index]
            if not row then row = { leftColor = {}, rightColor = {} }; look.rows[index] = row end
            row.leftText, row.leftShown = leftText, leftRegion:IsShown() and true or false
            row.leftColor[1], row.leftColor[2], row.leftColor[3], row.leftColor[4] = lr or 1, lg or 1, lb or 1, 1
            row.rightText, row.rightShown = rightText, rightShown and true or false
            row.rightColor[1], row.rightColor[2], row.rightColor[3], row.rightColor[4] = rr or 1, rg or 1, rb or 1, 1
            -- (how the row was added is not readable from the row: CanWordWrap() is true for every row here)
            row.wrap = (type(leftText) == "string" and #leftText >= LONG_ROW) or nil
            row.offset = nil
        end
        -- wrap and indent of the game's own lines: from the line data (it carries the row it went to)
        local sameCount = #tooltipData.lines == count
        for position, lineData in ipairs(tooltipData.lines) do
            if type(lineData) == "table" then
                local index = tonumber(PlatformBridge.nosecret(lineData.lineIndex)) or (sameCount and position) or nil
                local row = index and index <= count and look.rows[index]
                if row then
                    row.wrap = PlatformBridge.nosecret(lineData.wrapText) == true or nil
                    row.offset = tonumber(PlatformBridge.nosecret(lineData.leftOffset))
                end
            end
        end
        look.owner, look.id, look.at, look.n = owner, id, now, count
        return false
    end

    -- the one-line answer
    local look = fullLooks[tipFrame]
    if not look or (look.n or 0) < 2 or look.id ~= id or look.owner ~= owner
        or now < look.at or now - look.at > STUB_KEEP_FOR then return false end
    for index = 1, math.min(count, look.n) do
        writeLine(tipFrame, tipName, index, look.rows[index])
    end
    for index = count + 1, look.n do
        local row = look.rows[index]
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
    local region = attributionRegions(tipFrame, tipName, 1)
    local text = region and region:GetText()
    if PlatformBridge.issecret(text) then return nil end
    return text
end

-- the game's one-line answer (this addon may have put the item's icon in front of it)
local function isStubRow(text)
    local stub = _G.RETRIEVING_ITEM_INFO
    return type(text) == "string" and type(stub) == "string" and stub ~= "" and text:find(stub, 1, true) ~= nil
end

local function compareStuck(w)
    local tipFrame = w.tip
    return compareWatch[tipFrame] == w and frameShown(tipFrame) and frameShown(w.main)
        and frameOwner(tipFrame) == w.main and frameOwner(w.main) == w.owner
        and isStubRow(firstRowText(tipFrame))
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
