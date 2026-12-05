--===========================================================================
-- EzWoW - Tooltip
-- Modules/ItemAndQuestExtras.lua : the item, recipe spell and quest rows (row providers of our block)
--===========================================================================
-- Every row here is a row provider (Core/Providers.lua): it answers from data made beforehand
-- (Modules/SourceAndCollection.lua, Kit.Items, the saved auction prices) and the block draws it under the
-- game's rows (Core/Block.lua). Nothing here adds a game row, shows / hides / re-owns / refreshes a
-- tooltip, looks things up in a hidden tooltip or builds an index.
-- * Rows are kept per item (and its link, the stack shown, Shift) until the data they read changes; the
--   game's 0.2 s refills of a bag slot or a bar button cost nothing.
-- * A row whose data is not there yet holds its place with a "loading" row and is filled in where it is
--   when the data comes (item data, a dungeon count, a name looked up in the background).
-- * What the rows of one hover are is decided by its first fill; Shift draws only our block again.
-- * The stack shown comes from the tooltip (its item's place, what it was asked to show, its owner), not
--   from the frame under the mouse.
-- * Rows of other EzWoW addons drawn in this block through their old calls: Best Gear Finder (gear rows,
--   and the sources it covers), Profession Recipes (craft cost; its own "used in" and recipe status leave
--   ours out), Bags (price trend in the auction row). An addon that registers its own row provider later
--   takes the place of its adapter here (same slot).
local _, ns = ...
local type, pairs, ipairs, tonumber, tostring, select, pcall = type, pairs, ipairs, tonumber, tostring, select, pcall
local format, concat, floor = string.format, table.concat, math.floor
local Kit = ns.Kit
local addon = EzWoW_Tooltip
local compat = ns.compat
local Data = ns.DropSourceInspector
local EventDispatcher = ns.events
local ItemQuestEnricher = ns.ItemQuestEnricher or {}
ns.ItemQuestEnricher = ItemQuestEnricher

local PENDING = addon.Provider.PENDING
local function EL(key) return addon.EL(key) end
local function LOADING() return Data.loadingText() end
local function itemCfg() return (addon.db and addon.db.item) or {} end
local function now()
    local ok, t = pcall(GetTime)
    return ok and Kit.Num(t) or 0
end

-- EzWoW - Bags reads this flag: when set, its price trend is appended to the auction price row here.
addon.appendsBagsTrend = true
local nosecret = compat.nosecret

-- The game's bag bar shows the equipped bags with SetInventoryItem: each bag's data is asked for once when
-- it becomes equipped, so its first tooltip is not the one-line "retrieving" answer (2026-12-01). Events only.
do
    local equippedBags = {}

    local function requestEquippedBags()
        if not GetInventoryItemID then return end
        local request = C_Item and C_Item.RequestLoadItemDataByID or compat.GetItemInfo
        if not request then return end
        local toInventory = C_Container and C_Container.ContainerIDToInventoryID or ContainerIDToInventoryID
        local normalBags = NUM_BAG_SLOTS or 4
        local bagCount = NUM_TOTAL_EQUIPPED_BAG_SLOTS or normalBags + (NUM_REAGENTBAG_SLOTS or 0)
        local current = {}
        for bag = 1, bagCount do
            local slot = toInventory and nosecret(toInventory(bag))
            if not slot and bag <= normalBags and GetInventorySlotInfo then
                slot = nosecret(GetInventorySlotInfo("Bag" .. (bag - 1) .. "Slot"))
            end
            local itemID = slot and nosecret(GetInventoryItemID("player", slot))
            if itemID and itemID > 0 and not current[itemID] then
                current[itemID] = equippedBags[itemID] or pcall(request, itemID)
            end
        end
        equippedBags = current
    end

    EventDispatcher:attachEvent("PLAYER_LOGIN,PLAYER_ENTERING_WORLD,PLAYER_EQUIPMENT_CHANGED,BAG_UPDATE_DELAYED",
        requestEquippedBags)
end

-- Keep asynchronous rows consistent: EzWoW - UtilityBar starts a mouse-over before it fills the tooltip
-- (BeginUtilityBarItemHover). The rows of one hover stay as its first fill decided for every tooltip now
-- (Core/Providers.lua); this keeps the old memory per mouse-over for the addons that ask for it.
local utilityBarHover
local utilityBarHoverNumber = 0

function addon.BeginUtilityBarItemHover(owner)
    utilityBarHover = nil
    if not owner then return end
    utilityBarHoverNumber = utilityBarHoverNumber + 1
    utilityBarHover = { owner = owner, serial = utilityBarHoverNumber, items = {}, zones = {} }
end

local function currentUtilityBarHover(tip)
    local hover = utilityBarHover
    if hover and (tip == GameTooltip or tip == _G.ShoppingTooltip1 or tip == _G.ShoppingTooltip2)
        and nosecret(GameTooltip:GetOwner()) == hover.owner then
        return hover
    end
end

local function utilityBarHoverItem(hover, tip, itemID)
    if not hover or not itemID then return nil end
    local items = hover.items[tip]
    if not items then
        items = {}
        hover.items[tip] = items
    end
    local item = items[itemID]
    if not item then
        item = {}
        items[itemID] = item
    end
    return item
end
local lineTag = compat.LineTag
ItemQuestEnricher.currentUtilityBarHover, ItemQuestEnricher.utilityBarHoverItem = currentUtilityBarHover, utilityBarHoverItem
local ITEM_TAGS = {
    BAG_COUNT  = lineTag("000107"),
    SELL_PRICE = lineTag("000109"),
    ITEM_ILVL  = lineTag("00010a"),
    COLLECT    = lineTag("00010e"),
    SOURCE1    = lineTag("00010f"),
    SOURCE2    = lineTag("000110", true),
    QUEST_SRC  = lineTag("000111"),
    REC_SRC    = lineTag("000112", true),
    REAGENTS   = lineTag("000113", true),
    USED_IN    = lineTag("000114", true),
    ZONE_COL   = lineTag("000115"),
    TOKEN_RWD  = lineTag("000117", true),
    AH_PRICE   = lineTag("000118"),
    SEEN_SRC   = lineTag("000119"),
    GEAR_INFO  = lineTag("00011a"),
    REC_MORE   = lineTag("00011b", true),
    BUY_PRICE  = lineTag("00011c"),
    CRAFT_COST = lineTag("00011d"),
}
ItemQuestEnricher.ITEM_TAGS = ITEM_TAGS

local function row(text, r, g, b) return { text = text, r = r or 1, g = g or 0.82, b = b or 0 } end
local function labelled(tag, labelKey, body, muted)
    return format("%s|cff%s%s:|r %s", tag, muted and "8398A6" or "A7B9C5", EL(labelKey), body)
end
local function loadingRow(tag, labelKey, muted) return labelled(tag, labelKey, LOADING(), muted) end

-- the claims: these addons leave their own lines out and hand them to this block (they may load later)
do
    local function claim()
        local bgf = _G.EzWoW_BestGearFinder
        if type(bgf) == "table" then bgf.tooltipLinesBy = "EzWoW-Tooltip" end
        local pr = _G.EzWoW_ProfessionRecipes
        if type(pr) == "table" then pr.craftLinesBy = "EzWoW-Tooltip"; pr.craftSpellLinesBy = "EzWoW-Tooltip" end
        local share = _G.EzWoW_Share
        if type(share) == "table" then
            share.itemLinesBy = "EzWoW-Tooltip"
            -- the shared lines follow this addon's language setting
            if type(share.SetLanguageSource) == "function" then
                share.SetLanguageSource("EzWoW-Tooltip", addon.GetActiveLocale)
            end
        end
    end
    claim()
    Kit.On(ItemQuestEnricher, "PLAYER_LOGIN", claim)
end

-----------------------------------------------------------------------------
-- Money and age texts (also used by other files: FormatCopperAsCoinIcons, FormatRelativeAge)
-----------------------------------------------------------------------------
local COIN_GOLD_ICON   = "|TInterface\\MoneyFrame\\UI-GoldIcon:12:12:0:0|t"
local COIN_SILVER_ICON = "|TInterface\\MoneyFrame\\UI-SilverIcon:12:12:0:0|t"
local COIN_COPPER_ICON = "|TInterface\\MoneyFrame\\UI-CopperIcon:12:12:0:0|t"

function addon.FormatCopperAsCoinIcons(copper)
    copper = floor(tonumber(copper) or 0)
    if copper <= 0 then return nil end
    local gold = floor(copper / 10000)
    local silver = floor((copper % 10000) / 100)
    local cop = copper % 100
    local parts = {}
    if gold > 0 then
        local gStr = (BreakUpLargeNumbers and BreakUpLargeNumbers(gold)) or tostring(gold)
        parts[#parts + 1] = format("|cffFFD100%s|r %s", gStr, COIN_GOLD_ICON)
    end
    if silver > 0 or (gold > 0 and cop > 0) then
        parts[#parts + 1] = format("|cffE6E6E6%d|r %s", silver, COIN_SILVER_ICON)
    end
    if cop > 0 or #parts == 0 then
        parts[#parts + 1] = format("|cffEDA55F%d|r %s", cop, COIN_COPPER_ICON)
    end
    return concat(parts, " ")
end

-- "price of one (×stack: price of the stack)"
function ItemQuestEnricher.composeEachAndStack(unitPrice, stackQty)
    local unitMoney = addon.FormatCopperAsCoinIcons(unitPrice)
    if not unitMoney or unitMoney == "" then return nil end
    if stackQty and stackQty > 1 then
        local stackMoney = addon.FormatCopperAsCoinIcons(floor(unitPrice * stackQty + 0.5))
        if stackMoney and stackMoney ~= "" then
            return format("%s |cff8398A6(×%d: %s)|r", unitMoney, stackQty, stackMoney)
        end
    end
    return unitMoney
end

function ItemQuestEnricher.composeRelativeAge(ts)
    ts = tonumber(ts)
    if not ts or ts <= 0 then return "" end
    local current = time and time() or 0
    if current <= 0 or current < ts then return "" end
    local diff = current - ts
    if diff < 60 then
        return format(" |cff8398A6· %s|r", EL("ageNow"))
    elseif diff < 3600 then
        return format(" |cff8398A6· " .. EL("ageMin") .. "|r", floor(diff / 60))
    elseif diff < 86400 then
        return format(" |cff8398A6· " .. EL("ageHour") .. "|r", floor(diff / 3600))
    end
    return format(" |cff8398A6· " .. EL("ageDay") .. "|r", floor(diff / 86400))
end
addon.FormatRelativeAge = ItemQuestEnricher.composeRelativeAge

-----------------------------------------------------------------------------
-- What a fill of an item shows: the stack and the link kept in the variant (Core/Tip.lua ContextExtras)
-----------------------------------------------------------------------------
local function field(t, key)
    if type(t) ~= "table" or Kit.IsSecret(t) then return nil end
    local ok, v = pcall(function() return t[key] end)
    if ok and not Kit.IsSecret(v) then return v end
    return nil
end

local function frameOK(f)
    return type(f) == "table" and not Kit.IsSecret(f) and not (ns.Tip and ns.Tip.Forbidden(f))
end

local function containerStack(bag, slot)
    local c = _G.C_Container
    bag, slot = Kit.Num(bag), Kit.Num(slot)
    if not (c and type(c.GetContainerItemInfo) == "function" and bag and slot and slot > 0) then return nil end
    local ok, info = pcall(c.GetContainerItemInfo, bag, slot)
    return ok and Kit.Num(field(info, "stackCount")) or nil
end

-- the stack the tooltip shows, and whether it is known (not guessed)
function ItemQuestEnricher.tooltipStack(tip, data, owner)
    -- 1. the item's place (bag and equipped items carry their guid in the tooltip data)
    local guid = Kit.Str(field(data, "guid"))
    local itemAPI = _G.C_Item
    if guid and guid ~= "" and itemAPI and type(itemAPI.GetItemLocation) == "function" and type(itemAPI.GetStackCount) == "function" then
        local ok, loc = pcall(itemAPI.GetItemLocation, guid)
        if ok and loc and not Kit.IsSecret(loc) then
            local okN, n = pcall(itemAPI.GetStackCount, loc)
            n = okN and Kit.Num(n) or nil
            if n and n > 0 then return n, true end
        end
    end
    -- 2. what the tooltip was asked to show
    if type(tip) == "table" and type(tip.GetPrimaryTooltipInfo) == "function" then
        local ok, info = pcall(tip.GetPrimaryTooltipInfo, tip)
        local getter = ok and Kit.Str(field(info, "getterName")) or nil
        local args = ok and field(info, "getterArgs") or nil
        if getter and type(args) == "table" then
            local a1, a2 = field(args, 1), field(args, 2)
            local n
            if getter == "GetBagItem" then
                n = containerStack(a1, a2)
            elseif getter == "GetMerchantItem" then
                local merchant = _G.C_MerchantFrame
                if merchant and type(merchant.GetItemInfo) == "function" then
                    local okM, m = pcall(merchant.GetItemInfo, a1)
                    n = okM and Kit.Num(field(m, "stackCount")) or nil
                end
                if not n and type(_G.GetMerchantItemInfo) == "function" then
                    local okM, _, _, _, qty = pcall(_G.GetMerchantItemInfo, a1)
                    n = okM and Kit.Num(qty) or nil
                end
            elseif getter == "GetLootItem" and type(_G.GetLootSlotInfo) == "function" then
                local okL, _, _, qty = pcall(_G.GetLootSlotInfo, a1)
                n = okL and Kit.Num(qty) or nil
            elseif getter == "GetInventoryItem" and type(_G.GetInventoryItemCount) == "function" then
                local okI, qty = pcall(_G.GetInventoryItemCount, a1, a2)
                n = okI and Kit.Num(qty) or nil
            end
            if n and n > 0 then return n, true end
        end
    end
    -- 3. the tooltip's owner: an EzWoW - Bags button (the entry it shows), a bag slot button
    if frameOK(owner) then
        local entry = rawget(owner, "ezEntry") or rawget(owner, "entry")
        local n = type(entry) == "table" and Kit.Num(rawget(entry, "count")) or nil
        if n and n > 0 then return n, true end
        if type(owner.GetBagID) == "function" and type(owner.GetID) == "function" then
            local okB, bag = pcall(owner.GetBagID, owner)
            local okS, slot = pcall(owner.GetID, owner)
            n = (okB and okS) and containerStack(bag, slot) or nil
            if n and n > 0 then return n, true end
        end
        local count = rawget(owner, "count")
        n = Kit.Num(count)
        if n and n > 1 then return n, true end
    end
    return 1, false
end

-- a bare link (item:id) the game gives while the item's data is away keeps the variant shown before
local lastItemOf = setmetatable({}, { __mode = "k" })   -- tooltip -> { owner, id, itemString }

local function itemString(link, id)
    local s = type(link) == "string" and link:match("(item:[%-%d:]+)") or nil
    return s or ("item:" .. id)
end

ns.Tip.ContextExtras = ns.Tip.ContextExtras or {}
ns.Tip.ContextExtras.item = function(ctx)
    local id = ctx.id
    local str = itemString(ctx.link, id)
    local last = lastItemOf[ctx.tip]
    if str == "item:" .. id and last and last.id == id and last.owner == ctx.owner and last.itemString ~= str then
        str = last.itemString
        ctx.link = last.link or ctx.link
    else
        lastItemOf[ctx.tip] = { owner = ctx.owner, id = id, itemString = str, link = ctx.link }
    end
    local stack, known = ItemQuestEnricher.tooltipStack(ctx.tip, ctx.data, ctx.owner)
    ctx.itemString, ctx.stack, ctx.stackKnown = str, stack, known
    ctx.variant = str .. "#" .. stack
    -- The game's one-line "retrieving" answer is a hover of its own: the rows of the full answer that
    -- follows are decided with the full answer (an item never seen before shows "loading" rows on the
    -- one-line answer and its real rows with the game's, in the same frame, without empty places).
    local lines = field(ctx.data, "lines")
    local first = type(lines) == "table" and field(field(lines, 1), "leftText") or nil
    if RETRIEVING_ITEM_INFO and first == RETRIEVING_ITEM_INFO then ctx.variant = ctx.variant .. "#r" end
end

-----------------------------------------------------------------------------
-- The game's own rows of a fill (read once per fill): a level row, a sell price, "reagent for", a count.
-- The one-line "retrieving" answer tells nothing: the last full answer of the item is used then (nil when
-- there was none: the rows that need it wait).
-----------------------------------------------------------------------------
local lastScan = {}
local lastScanN = 0

local SELL_WORDS = { "상점가", "판매 가격", "Sell Price" }
local USED_WORDS = { "제조법 재료", "Reagent for" }
local COUNT_LEFT = { "수량:", "보유 수량" }
local COUNT_RIGHT = { "수량:", "가방:", "Bags:" }

local function hasWord(text, words)
    for _, w in ipairs(words) do
        if text:find(w, 1, true) then return true end
    end
    return false
end

local function scanText(res, index, left, right)
    if type(left) == "string" and left ~= "" then
        local plain = Data.cleanColors(left)
        if index > 1 and not res.levelRow and Data.hasForeignIlvlLabel(plain) == 1 then
            res.levelRow = true
            res.level = tonumber(plain:match("(%d+%.?%d*)%s*$")) or (type(right) == "string" and tonumber(Data.cleanColors(right)))
        end
        if hasWord(left, SELL_WORDS) then res.sell = true end
        if hasWord(left, USED_WORDS) then res.usedIn = true end
        if hasWord(left, COUNT_LEFT) then res.count = true end
    end
    if type(right) == "string" and right ~= "" and hasWord(right, COUNT_RIGHT) then res.count = true end
end

function ItemQuestEnricher.scanGameRows(ctx)
    if ctx._scan ~= nil then return ctx._scan or nil end
    local data = ctx.data
    local lines = field(data, "lines")
    local first = type(lines) == "table" and field(field(lines, 1), "leftText") or nil
    local stub = type(lines) ~= "table" or first == nil or (RETRIEVING_ITEM_INFO and first == RETRIEVING_ITEM_INFO)
    if stub then
        local seen = lastScan[ctx.id]
        ctx._scan = seen or false
        return seen
    end
    local res = { levelRow = false, sell = false, usedIn = false, count = false }
    for i, line in ipairs(lines) do
        if type(line) == "table" then
            scanText(res, i, Kit.Str(field(line, "leftText")), Kit.Str(field(line, "rightText")))
            if Kit.Num(field(line, "price")) then res.sell = true end
        end
    end
    -- rows other addons put on before ours, and the game's money line
    local tip = ctx.tip
    local money = Kit.Num(field(tip, "shownMoneyFrames"))
    if money and money > 0 then res.sell = true end
    local name = ns.Tip.NameOf(tip)
    local okN, count = pcall(tip.NumLines, tip)
    count = okN and Kit.Num(count) or 0
    if name then
        for i = 2, math.min(count, 40) do
            local l, r = _G[name .. "TextLeft" .. i], _G[name .. "TextRight" .. i]
            local lt = l and Kit.Str(l:GetText()) or nil
            local shownR = r and r:IsShown()
            local rt = (r and not Kit.IsSecret(shownR) and shownR) and Kit.Str(r:GetText()) or nil
            scanText(res, i, lt, rt)
        end
    end
    if lastScanN > 2000 then lastScan, lastScanN = {}, 0 end
    if not lastScan[ctx.id] then lastScanN = lastScanN + 1 end
    lastScan[ctx.id] = res
    ctx._scan = res
    return res
end

-- On the one-line answer of an item never seen in full, a row that turns out to be empty keeps its
-- "loading" place until the game's full answer (its own hover) decides the rows: no empty place in between.
local function holdOnStub(ctx, result)
    if result == nil and ItemQuestEnricher.scanGameRows(ctx) == nil then return PENDING end
    return result
end
ItemQuestEnricher.holdOnStub = holdOnStub

-----------------------------------------------------------------------------
-- Other addons
-----------------------------------------------------------------------------
-- an addon registered a row provider of its own (it then takes the place of its adapter here; asked from
-- rows and options: no list is copied)
local function nativeProvider(prefix, slot)
    local P = ns.Providers
    if not P or type(P.HasOn) ~= "function" then return false end
    return P.HasOn(prefix, slot)
end
ItemQuestEnricher.nativeProvider = nativeProvider

function ItemQuestEnricher.professionRecipesCovers(kind, tip, itemID)
    local pr = _G.EzWoW_ProfessionRecipes
    if type(pr) ~= "table" then return false end
    local fn = (kind == "usedIn" and pr.CoversReagentUsage) or (kind == "recipe" and pr.CoversRecipeStatus) or nil
    if type(fn) ~= "function" then
        -- older versions without the check: they always showed "used in" while loaded
        return kind == "usedIn" and _G.EzWoWProfessionRecipesFrame ~= nil
    end
    local ok, covers = pcall(fn, tip, itemID)
    return ok and covers and true or false
end

local function bagsPriceTrend(itemID)
    local bags = _G.EzWoW_Bags
    if type(bags) ~= "table" or type(bags.PriceTrendText) ~= "function" then return nil end
    local ok, text = pcall(bags.PriceTrendText, itemID)
    text = ok and Kit.Str(text) or nil
    return text ~= "" and text or nil
end

local function bucket(seconds) return floor(now() / seconds) end

-----------------------------------------------------------------------------
-- Sources: one working-out per fill and data version, shared by the source, recipe, reagent and dungeon rows
-----------------------------------------------------------------------------
local function dataVer()
    local v = Data.ver
    return v.names .. ":" .. v.items .. ":" .. v.share .. ":" .. v.index .. ":" .. v.collect .. ":" .. v.bags
        .. ":" .. (v.lines or 0)
end

-- (waitLines: the recipe scroll's shared lines are still worked out in the background: the recipe row waits)
function ItemQuestEnricher.sources(ctx)
    local ver = dataVer()
    local s = ctx._src
    if s and s.ver == ver then return s end
    local acc = {}
    local ok, list, recipeSrc, reagLine, locKey = pcall(Data.composeItemSources, ctx.id, ctx.link, ctx.shift, acc)
    if not ok then error(list, 0) end
    s = { ver = ver, list = list or {}, recipe = recipeSrc, reagents = reagLine, locKey = locKey, pending = acc.pending,
          waitLines = acc.waitLines }
    ctx._src = s
    return s
end

-----------------------------------------------------------------------------
-- The item rows
-----------------------------------------------------------------------------
local P = {}
ItemQuestEnricher.providers = P

-- every row provider of this addon: rows of another language are worked out again (the language is in the
-- version), and the data it names in listens bumps it
local function register(spec)
    spec.api = 1
    local own = spec.version
    spec.version = function()
        local v = own and own() or ""
        return addon.GetActiveLocale() .. ":" .. tostring(v)
    end
    local e = addon.RegisterProvider(spec)
    for _, what in ipairs(spec.listens or {}) do Data.Listen(what, spec.id) end
    P[spec.id] = spec
    return e
end
ItemQuestEnricher.register = register

-- item level: the variant's level, else the base level; only for gear or a level above 1; not when the
-- game shows its own level row
function ItemQuestEnricher.itemLevel(ctx)
    local level
    local itemAPI = _G.C_Item
    local fn = (itemAPI and itemAPI.GetDetailedItemLevelInfo) or _G.GetDetailedItemLevelInfo
    if type(fn) == "function" then
        local ok, v = pcall(fn, ctx.link or ctx.id)
        level = ok and Kit.Num(v) or nil
        if level and level <= 0 then level = nil end
    end
    local info, state = ctx:Item()
    if not level then
        if state == "loading" and not (info and info.itemLevel) then return "pending" end
        level = info and info.itemLevel
    end
    if not level or level <= 0 then return nil end
    local equipLoc, classID = info and info.equipLoc, info and info.classID
    local gear = (type(equipLoc) == "string" and equipLoc ~= "" and equipLoc ~= "INVTYPE_NON_EQUIP") or classID == 2 or classID == 4
    if gear or level > 1 then return floor(level + 0.5) end
    return nil
end

register({
    id = "EzWoW-Tooltip:ilvl", kinds = "item", slot = "ilvl", builtin = true,
    enabled = function() return itemCfg().showItemDetails ~= false end,
    has = function() return 1 end,
    placeholder = function() return loadingRow(ITEM_TAGS.ITEM_ILVL, "ilvl") end,
    rows = function(ctx)
        local scan = ItemQuestEnricher.scanGameRows(ctx)
        if not scan then return PENDING end
        if scan.levelRow then return nil end
        local level = ItemQuestEnricher.itemLevel(ctx)
        if level == "pending" then return PENDING end
        if not level then return holdOnStub(ctx, nil) end
        return { row(format("%s|cffA7B9C5%s:|r |cffFFD100%d|r", ITEM_TAGS.ITEM_ILVL, EL("ilvl"), level)) }
    end,
})

-- the collection badge of the item (nil when it has none, or Profession Recipes shows its recipe state)
function ItemQuestEnricher.collectionBadge(ctx)
    if itemCfg().showCollectionStatus == false then return nil end
    local _, badgeText = Data.verifyItemCollectionStatus(ctx.id, ctx.link, false)
    return badgeText
end

register({
    id = "EzWoW-Tooltip:collection", kinds = "item", slot = "collection", builtin = true,
    listens = { "collect", "bags" },
    version = function() return bucket(5) end,
    enabled = function() return itemCfg().showCollectionStatus ~= false end,
    has = function() return 1 end,
    placeholder = function() return loadingRow(ITEM_TAGS.COLLECT, "collection") end,
    rows = function(ctx)
        local badgeText = ItemQuestEnricher.collectionBadge(ctx)
        if not badgeText then return nil end
        local function none() return holdOnStub(ctx, nil) end
        -- a recipe item's learned state is already shown by EzWoW - Profession Recipes (its check needs the
        -- item's name: wait for it rather than show both)
        if addon.RecipeItemDB and addon.RecipeItemDB[ctx.id] and not nativeProvider("EzWoW-ProfessionRecipes:", "collection") then
            local pr = _G.EzWoW_ProfessionRecipes
            if type(pr) == "table" and type(pr.CoversRecipeStatus) == "function" then
                local _, state = ctx:Item()
                if state == "loading" then return PENDING end
            end
            if ItemQuestEnricher.professionRecipesCovers("recipe", ctx.tip, ctx.id) then return none() end
        end
        return { row(format("%s|cffA7B9C5%s:|r %s", ITEM_TAGS.COLLECT, EL("collection"), badgeText)) }
    end,
})

-- shops and drops EzWoW users saw in the game (Libs/EzWoWShare), drawn in this block
local function shareReady()
    local share = _G.EzWoW_Share
    if type(share) ~= "table" or type(share.ItemSourceLines) ~= "function" then return true end
    if type(share.Lookup) ~= "function" then return true end
    local okV, vendors = pcall(share.Lookup, "vendors")
    local okD, drops = pcall(share.Lookup, "drops")
    return (okV and vendors ~= nil) and (okD and drops ~= nil)
end

register({
    id = "EzWoW-Tooltip:seen", kinds = "item", slot = "seen", builtin = true,
    listens = { "share", "names", "lines" },
    ready = function() return shareReady() end,
    -- (the places kept while the first answer is worked out in the background)
    has = function(ctx) return Data.sharedLinesGuess(ctx.id, ctx.shift) end,
    rows = function(ctx)
        local lines, _, ready = Data.sharedItemLines(ctx.id, ctx.shift)
        if not ready then
            -- (the records know nothing for it: no place, rather than a blank one)
            if Data.sharedLinesGuess(ctx.id, ctx.shift) <= 0 then return nil end
            return PENDING
        end
        local out = {}
        for _, line in ipairs(lines) do
            if type(line) == "table" and type(line[1]) == "string" and type(line[2]) == "string" then
                out[#out + 1] = row(format("%s|cffA7B9C5%s:|r |cffEDF4F7%s|r", ITEM_TAGS.SEEN_SRC, line[1], line[2]))
                -- an opened list (Shift) goes on under it
                for _, more in ipairs(type(line[3]) == "table" and line[3] or {}) do
                    if type(more) == "string" then out[#out + 1] = row(ITEM_TAGS.REC_MORE .. "    |cffEDF4F7" .. more .. "|r") end
                end
            end
        end
        return out[1] and out or nil
    end,
})

-- EzWoW - Best Gear Finder through its old calls: best-in-slot marks and gear sources; where it lists the
-- sources, ours (and the shops / drops seen) are left out, and its craft details leave out our recipe and
-- reagent rows (decided once per hover, Core/Providers.lua)
local function bgfLegacy()
    local bgf = _G.EzWoW_BestGearFinder
    if type(bgf) ~= "table" or type(bgf.ItemTooltipLines) ~= "function" then return nil end
    if nativeProvider("EzWoW-BestGearFinder:") then return nil end
    return bgf
end

register({
    id = "EzWoW-Tooltip:bgf", kinds = "item", slot = "gear",
    enabled = function() return bgfLegacy() ~= nil end,
    version = function() return bucket(5) end,
    rows = function(ctx)
        local bgf = bgfLegacy()
        if not bgf then return nil end
        local ok, lines = pcall(bgf.ItemTooltipLines, bgf, ctx.tip, ctx.id)
        if not ok or type(lines) ~= "table" then return nil end
        local out = {}
        for _, line in ipairs(lines) do
            if type(line) == "table" and type(line[1]) == "string" then
                -- (already split by the addon: no wrap)
                out[#out + 1] = { text = ITEM_TAGS.GEAR_INFO .. line[1], r = tonumber(line[2]) or 1,
                                  g = tonumber(line[3]) or 1, b = tonumber(line[4]) or 1 }
            end
        end
        return out[1] and out or nil
    end,
    coversFor = function(ctx)
        local bgf = bgfLegacy()
        if not bgf or type(bgf.CoversItemSource) ~= "function" then return nil end
        local ok, covers, craft = pcall(bgf.CoversItemSource, bgf, ctx.tip, ctx.id)
        if not ok or not covers then return nil end
        local set = { "seen", "sources" }
        if craft then
            set[#set + 1] = "recipe"
            set[#set + 1] = "reagents"
        end
        return set
    end,
})

register({
    id = "EzWoW-Tooltip:sources", kinds = "item", slot = "sources", builtin = true,
    listens = { "names", "items", "share", "index", "collect", "lines" },
    enabled = function() return itemCfg().showSourceInfo ~= false end,
    rows = function(ctx)
        local s = ItemQuestEnricher.sources(ctx)
        local out = {}
        if s.list[1] then out[1] = row(format("%s|cffA7B9C5%s:|r %s", ITEM_TAGS.SOURCE1, EL("source"), s.list[1])) end
        if s.list[2] then out[#out + 1] = row(format("%s|cff8398A6%s:|r %s", ITEM_TAGS.SOURCE2, EL("source2"), s.list[2])) end
        return out[1] and out or nil
    end,
})

-- the recipe source: one row, or one row per source under each other (the first with the label)
local function recipeRows(recipeSrc)
    local out = {}
    if type(recipeSrc) == "string" then
        out[1] = row(format("%s|cff8398A6%s:|r %s", ITEM_TAGS.REC_SRC, EL("recipeSource"), recipeSrc))
    elseif type(recipeSrc) == "table" then
        for i, text in ipairs(recipeSrc) do
            if i == 1 then
                out[1] = row(format("%s|cff8398A6%s:|r %s", ITEM_TAGS.REC_SRC, EL("recipeSource"), text))
            else
                out[#out + 1] = row(ITEM_TAGS.REC_MORE .. "    " .. text)
            end
        end
    end
    return out[1] and out or nil
end
ItemQuestEnricher.recipeRows = recipeRows

register({
    id = "EzWoW-Tooltip:recipe", kinds = "item", slot = "recipe", builtin = true,
    listens = { "names", "items", "share", "index", "collect", "lines" },
    enabled = function() return itemCfg().showSourceInfo ~= false end,
    -- (while its scroll's shared lines are worked out: its rows and the lines the records will give)
    has = function(ctx)
        local s = ItemQuestEnricher.sources(ctx)
        local base = recipeRows(s.recipe)
        return (base and #base or 0) + (s.waitLines or 0)
    end,
    rows = function(ctx)
        local s = ItemQuestEnricher.sources(ctx)
        -- (its scroll's shared lines are still worked out: loading places, filled when they come)
        if (s.waitLines or 0) > 0 then return PENDING end
        return recipeRows(s.recipe)
    end,
})

register({
    id = "EzWoW-Tooltip:reagents", kinds = "item", slot = "reagents", builtin = true,
    listens = { "names", "items", "collect", "bags" },
    enabled = function() return itemCfg().showSourceInfo ~= false end,
    rows = function(ctx)
        local reag = ItemQuestEnricher.sources(ctx).reagents
        if not reag then return nil end
        return { row(format("%s|cff8398A6%s:|r %s", ITEM_TAGS.REAGENTS, EL("reagents"), reag)) }
    end,
})

register({
    id = "EzWoW-Tooltip:tokens", kinds = "item", slot = "tokens", builtin = true,
    listens = { "items", "collect", "bags" },
    enabled = function() return itemCfg().showSourceInfo ~= false end,
    rows = function(ctx)
        local raw = addon.TokenRewardDB and addon.TokenRewardDB[ctx.id]
        if type(raw) ~= "string" or raw == "" then return nil end
        local parts, total = {}, 0
        local most = ctx.shift and 8 or 4
        for rStr in raw:gmatch("([^,]+)") do
            local rid = tonumber(rStr)
            if rid and rid > 0 then
                total = total + 1
                local name = (#parts < most) and Data.itemFor(rid) or nil
                if name then
                    local has = Data.verifyItemCollectionStatus(rid, nil, true)
                    parts[#parts + 1] = format("|cffEDF4F7%s|r%s", name, has and (" " .. compat.CheckIcon()) or "")
                end
            end
        end
        if #parts == 0 then return nil end
        local more = (total > #parts) and format(" |cff8398A6(+%d)|r", total - #parts) or ""
        return { row(format("%s|cff8398A6%s:|r %s%s", ITEM_TAGS.TOKEN_RWD, EL("tokenReward"), concat(parts, " |cff8398A6·|r "), more)) }
    end,
})

-- the dungeon's collection row: "loading" until the first count of the place is done, then filled in place
local function dungeonKey(ctx)
    local key = ItemQuestEnricher.sources(ctx).locKey
    return (key and key < 0) and key or nil
end

register({
    id = "EzWoW-Tooltip:dungeon", kinds = "item", slot = "dungeon", builtin = true,
    listens = { "zone", "collect" },
    enabled = function() return itemCfg().showSourceInfo ~= false end,
    has = function() return 1 end,
    placeholder = function() return loadingRow(ITEM_TAGS.ZONE_COL, "instCollect") end,
    rows = function(ctx)
        local key = dungeonKey(ctx)
        if not key then return nil end
        local summary, _, pending = Data.resolveZoneCollectionSummary(key)
        if summary then return { row(format("%s|cffA7B9C5%s:|r %s", ITEM_TAGS.ZONE_COL, EL("instCollect"), summary)) } end
        if pending then return PENDING end
        return nil
    end,
})

register({
    id = "EzWoW-Tooltip:usedin", kinds = "item", slot = "usedin", builtin = true,
    enabled = function() return itemCfg().showSourceInfo ~= false end,
    -- (Profession Recipes' answer can change with its own setting: asked again after a few seconds)
    version = function() return bucket(5) end,
    has = function() return 1 end,
    placeholder = function() return loadingRow(ITEM_TAGS.USED_IN, "usedIn", true) end,
    rows = function(ctx)
        local raw = addon.ReagentUsageDB and addon.ReagentUsageDB[ctx.id]
        if type(raw) ~= "string" or raw == "" then return nil end
        local scan = ItemQuestEnricher.scanGameRows(ctx)
        if not scan then return PENDING end
        if scan.usedIn then return nil end
        if not nativeProvider("EzWoW-ProfessionRecipes:", "usedin")
            and ItemQuestEnricher.professionRecipesCovers("usedIn", ctx.tip, ctx.id) then return nil end
        local text = Data.composeReagentUsage(ctx.id)
        if not text then return nil end
        return { row(format("%s|cff8398A6%s:|r %s", ITEM_TAGS.USED_IN, EL("usedIn"), text)) }
    end,
})

register({
    id = "EzWoW-Tooltip:counts", kinds = "item", slot = "counts", builtin = true,
    listens = { "bags", "collect" },
    enabled = function() return itemCfg().showBagCount ~= false end,
    rows = function(ctx)
        local scan = ItemQuestEnricher.scanGameRows(ctx)
        if scan and scan.count then return nil end
        local badgeText = ItemQuestEnricher.collectionBadge(ctx)
        if badgeText and (badgeText:find("보유", 1, true) or badgeText:find("Owned", 1, true)) then return nil end
        local bag = Data.itemCount(ctx.id, false)
        local total = math.max(Data.itemCount(ctx.id, true), bag)
        if total <= 0 then return nil end
        local bank = math.max(0, total - bag)
        local countStr = (bank > 0) and format(EL("bagFmt"), total, bag, bank) or format(EL("bagOnlyFmt"), bag)
        return { row(format("%s|cffA7B9C5%s:|r |cffEDF4F7%s|r", ITEM_TAGS.BAG_COUNT, EL("bagCount"), countStr)) }
    end,
})

-- the game's own sell row shows only the stack's total: for a stack (or when that row is missing) the price
-- of one and of the stack shown (2026-11-16 user; a link, a loot slot or two rings in the bags are one each)
register({
    id = "EzWoW-Tooltip:sell", kinds = "item", slot = "sell", builtin = true,
    enabled = function() return itemCfg().showItemDetails ~= false end,
    has = function() return 1 end,
    placeholder = function() return loadingRow(ITEM_TAGS.SELL_PRICE, "sellPrice") end,
    rows = function(ctx)
        -- (on the one-line answer of an item never seen in full: decided with the game's full answer)
        local scan = ItemQuestEnricher.scanGameRows(ctx)
        if not scan then return PENDING end
        local info, state = ctx:Item()
        local price = info and info.sellPrice
        if not price then
            if state == "loading" then return PENDING end
            return nil
        end
        if price <= 0 then return nil end
        local qty = ((info.stackCount or 1) > 1) and (ctx.stack or 1) or 1
        -- one: only when the game's own sell row is missing
        if qty <= 1 and scan.sell then return nil end
        local money = ItemQuestEnricher.composeEachAndStack(price, qty)
        if not money then return nil end
        return { row(format("%s|cffA7B9C5%s:|r %s", ITEM_TAGS.SELL_PRICE, EL("sellPrice"), money)) }
    end,
})

-- what a vendor asks for it (items NPCs sell; the game gives addons no buy price)
register({
    id = "EzWoW-Tooltip:buy", kinds = "item", slot = "buy", builtin = true,
    enabled = function() return itemCfg().showItemDetails ~= false end,
    rows = function(ctx)
        local entry = addon.BuyPriceDB and addon.BuyPriceDB[ctx.id]
        if not entry then return nil end
        local price, count = entry, 1
        if type(entry) == "table" then price, count = entry[1], entry[2] or 1 end
        price, count = tonumber(price), tonumber(count) or 1
        if not price or price <= 0 or count <= 0 then return nil end
        local unit = price / count
        local text
        if unit >= 1 and unit == floor(unit) then
            text = ItemQuestEnricher.composeEachAndStack(unit, ctx.stack or 1)
        else
            -- less than a copper each (arrows, bullets): the price of one purchase
            local money = addon.FormatCopperAsCoinIcons(price)
            if money and money ~= "" then
                text = money .. " |cff8398A6" .. format(EL("buyCountFmt"), count) .. "|r"
            end
        end
        if not text then return nil end
        return { row(format("%s|cffA7B9C5%s:|r %s", ITEM_TAGS.BUY_PRICE, EL("buyPrice"), text)) }
    end,
})

-- The auction row is decided by the saved prices (EzWoW_TooltipDB.auctionPrices, written by the scan here
-- and by EzWoW - Bags), never by whether the game has the item's data this moment: a price saved -> the
-- price; none -> "no listings" / "not scanned" for items that can be sold there (the item's class and
-- binding, kept once seen).
function ItemQuestEnricher.auctionEntry(itemID)
    local store = _G.EzWoW_TooltipDB
    local prices = type(store) == "table" and store.auctionPrices
    if type(prices) ~= "table" then return nil end
    local raw = prices[itemID] or prices[tostring(itemID)]
    local unit = type(raw) == "table" and tonumber(raw.buyout or raw.p) or tonumber(raw)
    if not unit or unit <= 0 then return nil end
    local times = store.auctionTimes
    local seen = (type(raw) == "table" and tonumber(raw.seen or raw.t))
        or (type(times) == "table" and tonumber(times[itemID] or times[tostring(itemID)]))
        or tonumber(store.auctionLastScan)
    return unit, seen
end

register({
    id = "EzWoW-Tooltip:auction", kinds = "item", slot = "auction", builtin = true,
    listens = { "auction", "bags" },
    enabled = function() return itemCfg().showAuctionPrice ~= false end,
    version = function() return bucket(30) end,
    has = function() return 1 end,
    placeholder = function() return loadingRow(ITEM_TAGS.AH_PRICE, "auctionPrice") end,
    rows = function(ctx)
        local unit, seen = ItemQuestEnricher.auctionEntry(ctx.id)
        if unit then
            local unitMoney = addon.FormatCopperAsCoinIcons(unit)
            if not unitMoney or unitMoney == "" then return nil end
            -- the stack shown; for a link or a single slot the stack in the bags
            local qty = ctx.stackKnown and ctx.stack or 1
            if not ctx.stackKnown then
                local bag = Data.itemCount(ctx.id, false)
                if bag > 1 then qty = bag end
            end
            local text = unitMoney
            if qty and qty > 1 then
                local stackMoney = addon.FormatCopperAsCoinIcons(unit * qty)
                if stackMoney and stackMoney ~= "" then text = format("%s |cff8398A6(×%d: %s)|r", unitMoney, qty, stackMoney) end
            end
            local trend = bagsPriceTrend(ctx.id)
            if trend then text = text .. "  " .. trend end
            return { row(format("%s|cffA7B9C5%s:|r %s%s", ITEM_TAGS.AH_PRICE, EL("auctionPrice"), text, ItemQuestEnricher.composeRelativeAge(seen))) }
        end
        local info, state = ctx:Item()
        local classID, bind = info and info.classID, info and info.bindType
        if bind == nil and state == "loading" then return PENDING end
        if not classID or bind == 1 or bind == 4 or classID == 12 then return holdOnStub(ctx, nil) end
        local store = _G.EzWoW_TooltipDB
        local lastScan = type(store) == "table" and tonumber(store.auctionLastScan) or nil
        local lang = addon.GetActiveLocale()
        local extra = addon.EXTRA_LOCALE and addon.EXTRA_LOCALE[lang]
        if lastScan and lastScan > 0 then
            local noListing = (lang == "koKR") and "|cff8398A6등록된 매물 없음|r"
                or ("|cff8398A6" .. ((extra and extra.ahNoListing) or "No active listings") .. "|r")
            return { row(format("%s|cffA7B9C5%s:|r %s%s", ITEM_TAGS.AH_PRICE, EL("auctionPrice"), noListing, ItemQuestEnricher.composeRelativeAge(lastScan))) }
        end
        local needScan = (lang == "koKR") and "|cff8398A6미수집 (경매장 방문 시 자동 수집)|r"
            or ("|cff8398A6" .. ((extra and extra.ahNotScanned) or "Not scanned yet (open AH to collect)") .. "|r")
        return { row(format("%s|cffA7B9C5%s:|r %s", ITEM_TAGS.AH_PRICE, EL("auctionPrice"), needScan)) }
    end,
})

-- EzWoW - Profession Recipes: what it costs to make, right under the auction price (2026-11-26 user; its own
-- setting decides)
local function prCraftCost()
    local pr = _G.EzWoW_ProfessionRecipes
    if type(pr) ~= "table" or type(pr.CraftCostTooltipLine) ~= "function" then return nil end
    if nativeProvider("EzWoW-ProfessionRecipes:", "craftcost") then return nil end
    return pr
end

register({
    id = "EzWoW-Tooltip:craftcost", kinds = "item", slot = "craftcost",
    listens = { "auction" },
    enabled = function() return prCraftCost() ~= nil end,
    version = function() return bucket(10) end,
    rows = function(ctx)
        local pr = prCraftCost()
        if not pr then return nil end
        local ok, line = pcall(pr.CraftCostTooltipLine, ctx.tip, ctx.id)
        line = ok and Kit.Str(line) or nil
        if not line or line == "" then return nil end
        return { { text = ITEM_TAGS.CRAFT_COST .. line, r = 1, g = 1, b = 1 } }
    end,
})

-----------------------------------------------------------------------------
-- Recipe spells (the spell a profession recipe teaches)
-----------------------------------------------------------------------------
function ItemQuestEnricher.spellRecipe(ctx)
    local raw = addon.RecipeSpellDB and addon.RecipeSpellDB[ctx.id]
    if type(raw) ~= "string" or raw == "" then return nil end
    local ver = dataVer()
    local s = ctx._spell
    if s and s.ver == ver then return s end
    local acc = {}
    local profLine, recipeSrc, reagLine = Data.composeCraftedExtras(raw, nil, ctx.shift, acc)
    s = { ver = ver, prof = profLine, recipe = recipeSrc, reagents = reagLine, waitLines = acc.waitLines }
    ctx._spell = s
    return s
end

register({
    id = "EzWoW-Tooltip:spellrecipe", kinds = "spell", slot = "recipe", builtin = true,
    listens = { "names", "items", "share", "index", "collect", "lines" },
    enabled = function() return itemCfg().showSourceInfo ~= false end,
    has = function(ctx)
        local s = ItemQuestEnricher.spellRecipe(ctx)
        if not s then return 0 end
        local base = recipeRows(s.recipe)
        return (s.prof and 1 or 0) + (base and #base or 0) + (s.waitLines or 0)
    end,
    rows = function(ctx)
        local s = ItemQuestEnricher.spellRecipe(ctx)
        if not s then return nil end
        -- (the recipe scroll's shared lines are still worked out in the background)
        if (s.waitLines or 0) > 0 then return PENDING end
        local out = {}
        if s.prof then out[1] = row(format("%s|cffA7B9C5%s:|r %s", ITEM_TAGS.SOURCE1, EL("source"), s.prof)) end
        for _, r in ipairs(recipeRows(s.recipe) or {}) do out[#out + 1] = r end
        return out[1] and out or nil
    end,
})

-- EzWoW - Profession Recipes: what one craft of a recipe spell costs (an enchant has no item tooltip;
-- 2026-12-05 user: "마법부여 제작 비용이 안나오네")
register({
    id = "EzWoW-Tooltip:spellcraftcost", kinds = "spell", slot = "craftcost",
    listens = { "auction" },
    enabled = function()
        local pr = _G.EzWoW_ProfessionRecipes
        return type(pr) == "table" and type(pr.CraftCostSpellTooltipLine) == "function"
    end,
    version = function() return bucket(10) end,
    rows = function(ctx)
        local pr = _G.EzWoW_ProfessionRecipes
        if type(pr) ~= "table" or type(pr.CraftCostSpellTooltipLine) ~= "function" then return nil end
        local ok, line = pcall(pr.CraftCostSpellTooltipLine, ctx.tip, ctx.id)
        line = ok and Kit.Str(line) or nil
        if not line or line == "" then return nil end
        return { { text = ITEM_TAGS.CRAFT_COST .. line, r = 1, g = 1, b = 1 } }
    end,
})

register({
    id = "EzWoW-Tooltip:spellreagents", kinds = "spell", slot = "reagents", builtin = true,
    listens = { "names", "items", "bags" },
    enabled = function() return itemCfg().showSourceInfo ~= false end,
    rows = function(ctx)
        local s = ItemQuestEnricher.spellRecipe(ctx)
        if not s or not s.reagents then return nil end
        return { row(format("%s|cff8398A6%s:|r %s", ITEM_TAGS.REAGENTS, EL("reagents"), s.reagents)) }
    end,
})

-----------------------------------------------------------------------------
-- Quest links: where the quest is given and whether it is done
-----------------------------------------------------------------------------
-- (a quest log title's tooltip is a hover of its own: it gets its ID row only)
ns.Tip.ContextExtras.quest = function(ctx)
    if field(ctx.data, "ezQuestLog") then ctx.variant = "questlog" end
end

register({
    id = "EzWoW-Tooltip:questsource", kinds = "quest", slot = "source", builtin = true,
    listens = { "names", "collect" },
    enabled = function() return itemCfg().showSourceInfo ~= false end,
    rows = function(ctx)
        -- (a quest log title's tooltip gets its ID row only, as before)
        if field(ctx.data, "ezQuestLog") then return nil end
        local questID = ctx.id
        local done = Data.hasQuestCompleted(questID)
        local status = done and format("|cffAEE26A[%s]|r", EL("questDone")) or format("|cffF1BD57[%s]|r", EL("questMiss"))
        local raw = addon.QuestSourceDB and addon.QuestSourceDB[questID]
        if type(raw) == "string" and raw ~= "" then
            local locStr, giverStr, _, coordStr = strsplit(":", raw)
            local locName = Data.determineLocationName(tonumber(locStr))
            local giverID = tonumber(giverStr) or 0
            local giver = (giverID > 0) and Data.npcFor(giverID) or nil
            local coordTxt = (coordStr and coordStr ~= "") and format(" |cff8398A6(%s)|r", coordStr) or ""
            local parts = {}
            if locName then parts[#parts + 1] = format("|cffEDF4F7%s|r", locName) end
            if giver then parts[#parts + 1] = format("|cffF1BD57%s|r", giver) end
            local body = (#parts > 0) and (concat(parts, " |cff8398A6>|r ") .. coordTxt .. "  ") or ""
            return { row(format("%s|cffA7B9C5%s:|r %s%s", ITEM_TAGS.QUEST_SRC, EL("source"), body, status)) }
        end
        return { row(format("%s|cffA7B9C5%s:|r %s", ITEM_TAGS.QUEST_SRC, EL("collection"), status)) }
    end,
})

-- (the mount rows of Modules/LinksAndIDs.lua read "collected" when worked out: again after a new mount)
Data.Listen("collect", "EzWoW-Tooltip:mount")

-----------------------------------------------------------------------------
-- Compare with equipped gear without Shift
-----------------------------------------------------------------------------
-- The client's own "always compare items" setting drives the comparison tooltips of every item tooltip, so
-- no tooltip code is replaced. The setting is only turned back off if this addon was the one that turned it on.
local COMPARE_CVAR = "alwaysCompareItems"
local compareSyncPending = false

-- One time: this option used to live in EzWoW-BestGearFinder. Keep a choice made there.
function ItemQuestEnricher.migrateEquipCompare()
    local store = EzWoW_TooltipDB
    if type(store) ~= "table" or store.migratedEquipCompare then return end
    store.migratedEquipCompare = true
    local old = _G.EzWoW_BestGearFinderDB
    if type(old) == "table" and old.showEquipCompare == false then
        if type(store.item) == "table" then store.item.showEquipCompare = false end
        local iCfg = addon.db and addon.db.item
        if iCfg then iCfg.showEquipCompare = false end
    end
end

function ItemQuestEnricher.syncEquipCompare()
    -- saved variables of every addon are only loaded at login
    if IsLoggedIn and not IsLoggedIn() then return end
    if InCombatLockdown and InCombatLockdown() then compareSyncPending = true; return end
    compareSyncPending = false
    ItemQuestEnricher.migrateEquipCompare()
    local iCfg = addon.db and addon.db.item
    local store = EzWoW_TooltipDB
    if not iCfg or type(store) ~= "table" then return end
    local getCVar = (C_CVar and C_CVar.GetCVar) or _G.GetCVar
    local setCVar = (C_CVar and C_CVar.SetCVar) or _G.SetCVar
    if type(getCVar) ~= "function" or type(setCVar) ~= "function" then return end
    local ok, current = pcall(getCVar, COMPARE_CVAR)
    if not ok or current == nil or compat.issecret(current) then return end
    -- the first test build had this on by default: put it back to Shift once
    if not store.equipCompareDefaultOff then
        store.equipCompareDefaultOff = true
        iCfg.showEquipCompare = false
    end
    if iCfg.showEquipCompare == true then
        if current ~= "1" then
            pcall(setCVar, COMPARE_CVAR, "1")
            store.equipCompareCVarSet = true
        end
    elseif store.equipCompareCVarSet then
        if current ~= "0" then pcall(setCVar, COMPARE_CVAR, "0") end
        store.equipCompareCVarSet = nil
    end
end
addon.SyncEquipCompare = ItemQuestEnricher.syncEquipCompare

EventDispatcher:attachTrigger("EZWOW_TOOLTIP_GENERAL_INIT", ItemQuestEnricher.syncEquipCompare)
EventDispatcher:attachEvent("PLAYER_LOGIN", ItemQuestEnricher.syncEquipCompare)
EventDispatcher:attachEvent("PLAYER_ENTERING_WORLD", ItemQuestEnricher.syncEquipCompare)
EventDispatcher:attachEvent("PLAYER_REGEN_ENABLED", function()
    if compareSyncPending then ItemQuestEnricher.syncEquipCompare() end
end)

-- the settings were loaded again (per character on / off, reset): every row is worked out again
EventDispatcher:attachTrigger("EZWOW_TOOLTIP_GENERAL_INIT, tooltip:variables:loaded", function()
    for id in pairs(P) do addon.Provider.Bump(id) end
end)
