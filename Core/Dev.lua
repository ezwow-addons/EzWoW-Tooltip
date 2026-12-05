--===========================================================================
-- EzWoW - Tooltip
-- Core/Dev.lua : what the developer check may read (read only), and test rows for the row block
--===========================================================================
-- Kit.Dev.Register publishes this as _G.EzWoW_DevAPI.addons["EzWoW-Tooltip"] (api 1); every answer is a
-- plain copy. The check addon reads: CardBorders(), IsWaiting(tip), TagText(); and when it knows them:
-- IsOwnTooltip(tip), Windows(), Slash(), Block(tip) (our row block's texts), Providers(), SelfTest(),
-- GrownRows(tip) (the live rows our block added in this hover: growth by design, Core/Block.lua Block.Grown).
-- New answers are added beside the old ones under the same api number (2026-12-03: GrownRows): a check that
-- does not know one never asks for it, and a check that knows it finds it missing in an older copy.
local _, ns = ...
local type, pairs, ipairs, tostring, pcall = type, pairs, ipairs, tostring, pcall
local Kit = ns.Kit
local addon = _G.EzWoW_Tooltip

local Dev = {}
ns.Dev = Dev

local CHECK_TIPS = { "GameTooltip", "ShoppingTooltip1", "ShoppingTooltip2", "ItemRefTooltip",
                     "ItemRefShoppingTooltip1", "ItemRefShoppingTooltip2" }

local function cardMode()
    local renderer = ns.CardThemeRenderer
    if renderer and renderer.CardMode then return renderer.CardMode() == true end
    local g = addon.db and addon.db.general
    return type(g) == "table" and g.borderCorner ~= "default"
end

local function shownTip(tip)
    if type(tip) ~= "table" or (tip.IsForbidden and tip:IsForbidden()) then return false end
    local ok, v = pcall(tip.IsShown, tip)
    return ok and Kit.Bool(v) == true
end

-- frames of ours on tooltips that take the mouse (must be none)
function Dev.MouseFrames()
    local out = {}
    for frame in pairs(addon.attachedFrames or {}) do
        if type(frame.IsMouseEnabled) == "function" then
            local ok, on = pcall(frame.IsMouseEnabled, frame)
            if ok and on == true then out[#out + 1] = tostring(ns.Tip.NameOf(frame) or "frame") end
        end
    end
    return out
end

-- a transparent tooltip we placed (waiting for the show delay, kept transparent) over the mouse
function Dev.CoversMouse(tip)
    local engine = ns.AnchorPlacementEngine
    if not (engine and engine.rectIn) or type(GetCursorPosition) ~= "function" then return false end
    local r = engine.rectIn(tip, UIParent)
    if not r then return false end
    local x, y = GetCursorPosition()
    local okS, s = pcall(UIParent.GetEffectiveScale, UIParent)
    s = okS and Kit.Num(s) or 1
    x, y = Kit.Num(x), Kit.Num(y)
    if not x or not y then return false end
    x, y = x / s, y / s
    return x >= r[1] and x <= r[3] and y >= r[2] and y <= r[4]
end

-- the invariants this part keeps, now (plain answer)
function Dev.SelfTest()
    local problems = {}
    local function bad(msg) problems[#problems + 1] = msg end
    if type(Kit) ~= "table" or not Kit.version then bad("kit missing") end
    local hooked = ns.Tip and ns.Tip.HookedTypes() or {}
    if not hooked[1] then bad("no tooltip post-call in the game") end
    if not (ns.Settings and ns.Settings.IsLoaded()) then bad("settings not loaded") end
    for _, name in ipairs(Dev.MouseFrames()) do bad("takes the mouse: " .. name) end
    if cardMode() then
        for _, name in ipairs(CHECK_TIPS) do
            local tip = _G[name]
            local nine = shownTip(tip) and tip.NineSlice
            if nine then
                local ok, a = pcall(nine.GetAlpha, nine)
                a = ok and Kit.Num(a) or 0
                if a > 0.01 then bad(name .. ": the game's border is visible in the card look") end
            end
        end
    end
    local waiting = addon.IsTooltipWaiting and addon.IsTooltipWaiting(GameTooltip)
    if waiting and shownTip(GameTooltip) and Dev.CoversMouse(GameTooltip) then
        local engine = ns.AnchorPlacementEngine
        bad("a waiting tooltip lies under the mouse" .. ((engine and engine.isFollowing and engine.isFollowing(GameTooltip)) and " (following)" or ""))
    end
    return { ok = problems[1] == nil, problems = problems, hooked = hooked,
             providers = ns.Providers and ns.Providers.List() or {}, kit = Kit.Stats and Kit.Stats() or nil }
end

Kit.Dev.Register("EzWoW-Tooltip", {
    api = 1,
    IsWaiting = function(tip) return addon.IsTooltipWaiting and addon.IsTooltipWaiting(tip) == true or false end,
    CardBorders = function() return cardMode() end,
    TagText = function() return "EzWoW - " end,
    IsOwnTooltip = function(tip) return ns.Tip.IsOwn(tip) == true end,
    Windows = function() return { "EzWoWTooltipConfig", "EzWoWTooltipStaticAnchor", "EzWoWTooltipDonate" } end,
    Slash = function() return { "EZWOWTOOLTIP" } end,
    Block = function(tip) return ns.Block.Rows(tip) end,
    GrownRows = function(tip) return ns.Block.Grown(tip) end,
    Providers = function() return ns.Providers.List() end,
    SelfTest = function() return Dev.SelfTest() end,
})

-----------------------------------------------------------------------------
-- /ezt blocktest: two test rows under item and unit tooltips (developer check of the row block in game:
-- room under the game's rows, refills every 0.2 s, Shift, combat, a row filled in 1 s later in place)
-----------------------------------------------------------------------------
local testOn = false
local firstAsked = {}

local function now()
    local ok, t = pcall(GetTime)
    return ok and Kit.Num(t) or 0
end

function Dev.BlockTest(on)
    if on == nil then on = not testOn end
    testOn = on and true or false
    if testOn then
        addon.RegisterProvider({
            id = "EzWoW-Tooltip:blocktest:now", kinds = { "item", "unit" }, slot = "id", order = 1,
            enabled = function() return testOn end,
            rows = function(ctx)
                return { { text = "|cff4BC8E8" .. addon.EL("blockTestNow") .. "|r  " .. tostring(ctx.subject), r = 1, g = 1, b = 1 } }
            end,
        })
        addon.RegisterProvider({
            id = "EzWoW-Tooltip:blocktest:late", kinds = { "item", "unit" }, slot = "id", order = 2,
            enabled = function() return testOn end,
            has = function() return 1 end,
            rows = function(ctx)
                local t = firstAsked[ctx.subject]
                if not t then
                    firstAsked[ctx.subject] = now()
                    if C_Timer and C_Timer.After then
                        C_Timer.After(1, function() addon.Provider.Bump("EzWoW-Tooltip:blocktest:late") end)
                    end
                    return addon.Provider.PENDING
                end
                if now() - t < 1 then return addon.Provider.PENDING end
                return { { text = "|cffAEE26A" .. addon.EL("blockTestLate") .. "|r", r = 1, g = 1, b = 1 } }
            end,
        })
    else
        firstAsked = {}
    end
    if ns.Block then ns.Block.RefreshAll() end
    return testOn
end
