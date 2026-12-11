--===========================================================================
-- EzWoW - Tooltip
-- Core/Tip.lua : one post-call per tooltip data type, the tooltips that get
-- our rows, and what a tooltip shows now (its context for the row providers)
--===========================================================================
-- The game fills a tooltip, then calls the post-calls of its data type, then
-- shows it. This file owns those post-calls (one per type). Each fill:
--   1. every EzWoW tooltip line off (data sharing setting)  -> nothing
--   2. not a tooltip we decorate (another addon's hidden scan tooltip, a
--      forbidden one)                                       -> nothing
--   3. data added below another thing (not the tooltip's primary data)
--                                                           -> nothing
--   4. what the fill will read from the background is asked for (Tip.Prefetch),
--      and the signal "tooltip:fill" (kind) is sent (never held)
--   5. the handlers added with compat.AddTooltipPostCall, in the order they
--      were added: in-place edits of the game's own rows (the unit card, the
--      aura caster row, title icons and names)
--   6. the signal "tooltip:block": Core/Block.lua draws our own row block
--      (held while the show delay waits, Modules/AnchorPosition.lua)
-- Nothing here shows, hides or re-owns a tooltip: the game shows it right
-- after its post-calls.
local _, ns = ...
local type, pairs, ipairs, tostring, pcall = type, pairs, ipairs, tostring, pcall
local Kit = ns.Kit
local compat = ns.compat
local bus = ns.events
local addon = _G.EzWoW_Tooltip

local Tip = {}
ns.Tip = Tip
addon.Tip = Tip

-- data type (Enum.TooltipDataType key) -> kind used by the row providers
Tip.KINDS = {
    Item = "item", Unit = "unit", Spell = "spell", UnitAura = "aura",
    Quest = "quest", Object = "object", MinimapMouseover = "minimap",
}

-- the game's tooltips that get our rows (looked up by name: some exist only later)
local GAME_TIPS = { "GameTooltip", "ItemRefTooltip", "ShoppingTooltip1", "ShoppingTooltip2",
    "ItemRefShoppingTooltip1", "ItemRefShoppingTooltip2", "WorldMapTooltip", "NamePlateTooltip" }
local COMPARISON = { ShoppingTooltip1 = true, ShoppingTooltip2 = true,
    ItemRefShoppingTooltip1 = true, ItemRefShoppingTooltip2 = true }
-- tooltips the EzWoW addons show themselves (made when first needed)
-- (EzWoWDevCheckTip: the developer check's sample tooltip, which must carry the rows it checks)
local OWN_TIPS = { "EzWoWChatTranslatorPlayerTooltip", "EzWoWDevCheckTip" }

local weak = { __mode = "k" }
local kindOf = setmetatable({}, weak)    -- tooltip -> "game" | "own" | "tracked" | false
local inPost = setmetatable({}, weak)    -- tooltip -> data type while its post-call runs
local legacy = {}                        -- data type -> { handler, ... } (old row modules)
local hooked = {}                        -- data type -> true once our post-call is in the game

-- every EzWoW tooltip line can be turned off at once (Game Menu > Options > AddOns > EzWoW - Data Sharing)
function Tip.LinesOn()
    local share = _G.EzWoW_Share
    if type(share) ~= "table" or type(share.TooltipLinesOn) ~= "function" then return true end
    local ok, on = pcall(share.TooltipLinesOn)
    return not ok or on ~= false
end

-- IsForbidden is the only method that is safe to call on a forbidden frame
function Tip.Forbidden(frame)
    if frame == nil then return false end
    if Kit.IsSecret(frame) or type(frame) ~= "table" then return true end
    local f = frame.IsForbidden
    if type(f) ~= "function" then return false end
    local ok, r = pcall(f, frame)
    return not ok or Kit.IsSecret(r) or r == true
end

local function nameOf(frame)
    local f = type(frame) == "table" and frame.GetName
    if type(f) ~= "function" then return nil end
    local ok, n = pcall(f, frame)
    return ok and Kit.Str(n) or nil
end
Tip.NameOf = nameOf

-- a field of the game's tooltip data (its metatable may raise; the table may be secret)
local function dataField(data, key)
    if type(data) ~= "table" or Kit.IsSecret(data) then return nil end
    local ok, v = pcall(function() return data[key] end)
    if not ok then return nil end
    return v
end

local classify

-- another EzWoW addon's own shown tooltip (or one the look skins) gets our rows too; a skinned tooltip that
-- is the game's or an EzWoW addon's stays that
function Tip.Allow(tipFrame, how)
    if type(tipFrame) ~= "table" or Kit.IsSecret(tipFrame) then return end
    how = how or "own"
    if how == "tracked" then
        local known = kindOf[tipFrame]
        if known == nil then known = classify(tipFrame) end
        if known then
            kindOf[tipFrame] = known
            return
        end
    end
    kindOf[tipFrame] = how
end

function classify(tipFrame)
    for _, name in ipairs(GAME_TIPS) do
        if _G[name] == tipFrame then return "game" end
    end
    for _, name in ipairs(OWN_TIPS) do
        if _G[name] == tipFrame then return "own" end
    end
    for _, tracked in ipairs(addon.tooltips or {}) do
        if tracked == tipFrame then return "tracked" end
    end
    return false
end

-- the game's own tooltips always; the others only while they have an owner and a place (a hidden
-- scanning tooltip is owned with ANCHOR_NONE and no points)
local function anchored(tipFrame)
    local okP, points = pcall(tipFrame.GetNumPoints, tipFrame)
    points = okP and Kit.Num(points) or 0
    if points > 0 then return true end
    if type(tipFrame.GetAnchorType) == "function" then
        local okA, anchorType = pcall(tipFrame.GetAnchorType, tipFrame)
        anchorType = okA and Kit.Str(anchorType) or nil
        if anchorType and anchorType ~= "ANCHOR_NONE" then return true end
    end
    return false
end

function Tip.Allowed(tipFrame)
    if type(tipFrame) ~= "table" or Kit.IsSecret(tipFrame) or Tip.Forbidden(tipFrame) then return false end
    local how = kindOf[tipFrame]
    if how == nil then
        how = classify(tipFrame)
        -- (an unknown frame is asked again later: it may be tracked or named meanwhile)
        if how then kindOf[tipFrame] = how end
    end
    if how == "game" then return true end
    if how == "own" or how == "tracked" then return anchored(tipFrame) end
    return false
end

function Tip.IsOwn(tipFrame)
    return Tip.Allowed(tipFrame) and kindOf[tipFrame] == "own"
end

function Tip.IsComparison(tipFrame)
    local name = nameOf(tipFrame)
    return name ~= nil and COMPARISON[name] == true and _G[name] == tipFrame
end

-- true while the post-call of this tooltip runs (the game shows it right after: no Show of ours needed)
function Tip.InPostCall(tipFrame)
    return inPost[tipFrame] ~= nil
end

-- the data the post-call got is the tooltip's own (true), added below another thing (false), or not
-- readable (nil: secret)
function Tip.IsPrimary(tipFrame, data)
    local f = tipFrame.GetPrimaryTooltipData
    if type(f) ~= "function" then return true end
    local ok, primary = pcall(f, tipFrame)
    if not ok or primary == nil then return true end
    if Kit.IsSecret(primary) or Kit.IsSecret(data) then return nil end
    return primary == data
end

-- What a fill will need that is worked out in the background (the shared records' lines of an item, an
-- NPC's collection count) is asked for when the fill starts: kind -> fn(id, data). Only queues work; runs
-- also while the show delay holds our rows, so the answers are there when the rows are drawn.
Tip.Prefetch = Tip.Prefetch or {}

local function prefetch(kind, data)
    local fn = kind and Tip.Prefetch[kind]
    if type(fn) ~= "function" then return end
    local id = dataField(data, "id")
    if kind == "unit" then id = dataField(data, "guid") end
    if Kit.IsSecret(id) or id == nil then return end
    Kit.SafeCall(fn, id, data)
end

-- one post-call of a data type
function Tip.OnPostCall(typeKey, tipFrame, data)
    if not Tip.LinesOn() then
        local block = ns.Block
        if block then block.Drop(tipFrame) end
        return
    end
    if not Tip.Allowed(tipFrame) then return end
    local primary = Tip.IsPrimary(tipFrame, data)
    if primary == false then return end
    inPost[tipFrame] = typeKey
    if primary == true then prefetch(Tip.KINDS[typeKey], data) end
    -- (what the tooltip shows now, for the parts that leave with another kind: the unit's model card; never
    -- held by the show delay)
    Kit.SafeCall(bus.trigger, bus, "tooltip:fill", tipFrame, Tip.KINDS[typeKey], primary == true and data or nil)
    local list = legacy[typeKey]
    if list then
        for i = 1, #list do Kit.SafeCall(list[i], tipFrame, data) end
    end
    if primary == true and Tip.KINDS[typeKey] then
        Kit.SafeCall(bus.trigger, bus, "tooltip:block", tipFrame, Tip.KINDS[typeKey], data)
    end
    inPost[tipFrame] = nil
end

local function hookType(typeKey)
    if hooked[typeKey] then return true end
    local proc = _G.TooltipDataProcessor
    local enum = _G.Enum and _G.Enum.TooltipDataType
    local id = type(enum) == "table" and enum[typeKey] or nil
    if type(proc) ~= "table" or type(proc.AddTooltipPostCall) ~= "function" or id == nil then return false end
    local ok = pcall(proc.AddTooltipPostCall, id, function(tipFrame, data)
        local fn = Tip.OnPostCall
        if fn then fn(typeKey, tipFrame, data) end
    end)
    if ok then hooked[typeKey] = true end
    return ok
end

-- A handler for a data type that edits the game's own rows in place (compat.AddTooltipPostCall). true
-- when the game's post-calls exist on this client (else the caller uses the old script hook).
function Tip.AddLegacy(typeKey, handler)
    if type(typeKey) ~= "string" or type(handler) ~= "function" then return false end
    if not hookType(typeKey) then return false end
    local list = legacy[typeKey]
    if not list then
        list = {}
        legacy[typeKey] = list
    end
    list[#list + 1] = handler
    return true
end

-- data types whose post-call is in the game (developer check)
function Tip.HookedTypes()
    local out = {}
    for typeKey in pairs(hooked) do out[#out + 1] = typeKey end
    table.sort(out)
    return out
end

for typeKey in pairs(Tip.KINDS) do hookType(typeKey) end

-----------------------------------------------------------------------------
-- What a fill shows: the context handed to the row providers
--   ctx.tip, ctx.kind, ctx.data (the game's tooltip data, read only), ctx.owner,
--   ctx.subject ("item:6948", "unit:<guid>", ...), ctx.compare (a comparison tooltip),
--   ctx.shift (Shift held), item: ctx.id, ctx.link; unit: ctx.guid, ctx.unit;
--   spell / aura / quest / object: ctx.id.
--   ctx:Item(id) -> Kit.Items.Get(id) and, while it is loading, the block fills in again once it comes.
-----------------------------------------------------------------------------
local Ctx = {}
Ctx.__index = Ctx

function Ctx:Item(itemID)
    local info, state = Kit.Items.Get(itemID or self.id)
    if state == "loading" then
        local id = Kit.Num(itemID or self.id)
        if id then self.waits[id] = true end
    end
    return info, state
end

local function shiftDown()
    local f = _G.IsShiftKeyDown
    if type(f) ~= "function" then return false end
    local ok, down = pcall(f)
    return ok and Kit.Bool(down) == true
end
Tip.ShiftDown = shiftDown

local function ownerOf(tipFrame)
    local f = tipFrame.GetOwner
    if type(f) ~= "function" then return nil end
    local ok, owner = pcall(f, tipFrame)
    if not ok or Kit.IsSecret(owner) then return nil end
    return owner
end
Tip.OwnerOf = ownerOf

-- -> ctx, or nil when nothing can be said about what the tooltip shows (secret identity)
function Tip.Context(tipFrame, kind, data)
    if type(kind) ~= "string" then return nil end
    local ctx = setmetatable({ tip = tipFrame, kind = kind, data = data, owner = ownerOf(tipFrame),
        compare = Tip.IsComparison(tipFrame), shift = shiftDown(), waits = {} }, Ctx)
    if kind == "item" then
        local okItem, _, link, id = pcall(compat.GetTooltipItem, tipFrame, data)
        link = okItem and Kit.Str(link) or nil
        id = okItem and Kit.Num(id) or nil
        if not id and link then id = Kit.Num(link:match("item:(%d+)")) end
        if not id then id = Kit.Num(dataField(data, "id")) end
        if not id or id <= 0 then return nil end
        ctx.id, ctx.link = id, link
        ctx.subject = "item:" .. id
        ctx.variant = link or ""
    elseif kind == "unit" then
        local guid = Kit.Str(dataField(data, "guid"))
        if not guid or guid == "" then return nil end
        local okUnit, _, unit = pcall(compat.GetTooltipUnit, tipFrame, data)
        ctx.guid, ctx.unit = guid, okUnit and Kit.Str(unit) or nil
        ctx.subject = "unit:" .. guid
    elseif kind == "minimap" then
        ctx.subject = "minimap"
    elseif kind == "object" and not Kit.Num(dataField(data, "id")) then
        -- (a world object's data may carry no ID: told apart by its name, ContextExtras.object)
        ctx.subject = "object:"
    else
        local id = Kit.Num(dataField(data, "id"))
        if not id then return nil end
        ctx.id = id
        ctx.subject = kind .. ":" .. tostring(id)
    end
    -- what one kind adds (items: the stack shown in the variant, Modules/ItemAndQuestExtras.lua)
    local extra = Tip.ContextExtras and Tip.ContextExtras[kind]
    if extra then Kit.SafeCall(extra, ctx) end
    return ctx
end
