--===========================================================================
-- EzWoW - Tooltip
-- Modules/AnchorPosition.lua : where the tooltips go and when they show
--===========================================================================
-- Placement (the planner below works with numbers only; the rest of this file measures, asks and applies):
-- * "Follow the mouse": everything that followed it before the 2026-12-03 rewrite still does (user's choice):
--   the game's world tooltips (units and objects under the mouse), the game's buttons and frames that use its
--   default anchor (action bars, unit frames), the EzWoW addons' own tooltips (their buttons, bag slots,
--   windows; EzWoW_Tooltip.FollowCursor) and the game's bag bar (12-01, user). After the screen edge pushed
--   it back a tooltip never covers the mouse (the cursor no longer flickers over a button's own tooltip).
-- * A fixed place (static), the game's own place (default), the old corner pins.
-- * Points are written only when they differ from what is there.
-- Visibility: the game's tooltip is never hidden or re-owned from here (its OnHide would run as this
-- addon's code, and the game's later code reading what it wrote there would be tainted). A tooltip that
-- must not be seen is made transparent until it hides or gets another owner:
--   hidden in combat (setting) - the mouse left the game window - fade-out off (gone at once, not faded).
--   The show delay at the end of this file waits the same way.
-- Nothing of ours on a tooltip takes the mouse; a transparent tooltip we place never sits under it.
local _, ns = ...
local type, pairs, ipairs, tonumber, tostring, select, pcall, next = type, pairs, ipairs, tonumber, tostring, select, pcall, next
local abs = math.abs
-- (the kit is there in the addon; loaded alone, e.g. by an older test, the few calls this file needs)
local Kit = ns.Kit or _G.EzWoWKit
if type(Kit) ~= "table" then
    local function secret(v) return type(issecretvalue) == "function" and issecretvalue(v) == true end
    Kit = {
        IsSecret = secret,
        Num = function(v)
            if secret(v) then return nil end
            v = tonumber(v)
            if v and v == v and v ~= math.huge and v ~= -math.huge then return v end
            return nil
        end,
        Str = function(v)
            if secret(v) then return nil end
            if type(v) == "string" then return v end
            if type(v) == "number" then return tostring(v) end
            return nil
        end,
        Bool = function(v)
            if secret(v) then return nil end
            if type(v) == "boolean" then return v end
            if type(v) == "number" then return v ~= 0 end
            return nil
        end,
        InCombat = function() return type(InCombatLockdown) == "function" and InCombatLockdown() and true or false end,
        Defer = function(_, fn) fn() end,
    }
end
local TooltipEngine = EzWoW_Tooltip
local PlatformBridge = ns.compat
local EventDispatcher = ns.events

-----------------------------------------------------------------------------
-- The planner: where a tooltip goes, from numbers alone (nothing here reads or moves a frame).
-- All numbers are in the tooltip's own units (screen pixels divided by its effective scale), origin at the
-- bottom left of the screen. The game pushes a tooltip back onto the screen at the edges; a plan is checked
-- after that push and never covers the mouse.
--   Place.Cursor(input)      a tooltip that follows the mouse
--   Place.Comparisons(input) the comparison tooltips next to the main one
-----------------------------------------------------------------------------
local max, min, huge = math.max, math.min, math.huge
local Place = {}
ns.Place = Place

-- the mouse's corner of the tooltip and its distance from the mouse
Place.PRESETS = {
    topLeft      = { cp = "BOTTOMRIGHT", cx = -14, cy = 14 },
    topCenter    = { cp = "BOTTOM",      cx = 0,   cy = 22 },
    topRight     = { cp = "BOTTOMLEFT",  cx = 18,  cy = 14 },
    bottomLeft   = { cp = "TOPRIGHT",    cx = -14, cy = -22 },
    bottomCenter = { cp = "TOP",         cx = 0,   cy = -26 },
    bottomRight  = { cp = "TOPLEFT",     cx = 22,  cy = -22 },
}
Place.FLIP_V = { topLeft = "bottomLeft", topCenter = "bottomCenter", topRight = "bottomRight",
                 bottomLeft = "topLeft", bottomCenter = "topCenter", bottomRight = "topRight" }
Place.FLIP_H = { topLeft = "topRight", topRight = "topLeft", bottomLeft = "bottomRight", bottomRight = "bottomLeft" }

-- A new tooltip is often drawn narrow and widens a moment later (rows arriving late); placed by its first
-- width it no longer fitted and jumped to the other side of the mouse (2026-11-23 dev check: 268 px). The
-- side for a new placement is picked for at least this width; a side already taken is kept by the real width.
Place.MIN_SIDE_ROOM = 340
Place.MOUSE_MARGIN = 2   -- the mouse closer than this to the tooltip counts as covered
Place.RESIZE_FOLLOW_PX = 32  -- keep a resize tied to nearby cursor movement
Place.REST_PX = 4        -- the mouse this close to where the side was picked still rests (hand tremor)
local COMPARE_HEADER_ROOM = 20  -- the game's equipped label sits above the comparison card
local COMPARE_CURSOR_GAP = 8

local FALLBACK = { "topRight", "topLeft", "bottomRight", "bottomLeft", "topCenter", "bottomCenter" }
local OFFSETS = {
    BOTTOMLEFT = { 0, 0 }, BOTTOM = { 0.5, 0 }, BOTTOMRIGHT = { 1, 0 },
    LEFT = { 0, 0.5 }, CENTER = { 0.5, 0.5 }, RIGHT = { 1, 0.5 },
    TOPLEFT = { 0, 1 }, TOP = { 0.5, 1 }, TOPRIGHT = { 1, 1 },
}

local function num(v)
    return type(v) == "number" and v == v and v > -huge and v < huge
end

-- the rect of a w x h box whose `point` sits at (x, y): left, bottom, right, top
function Place.RectAt(point, x, y, w, h)
    local o = OFFSETS[point] or OFFSETS.BOTTOMLEFT
    local l, b = x - o[1] * w, y - o[2] * h
    return l, b, l + w, b + h
end

-- pushed back onto a screen of sw x sh, as the game does with its tooltips
function Place.Clamp(l, b, r, t, sw, sh)
    local w, h = r - l, t - b
    if r > sw then l = sw - w end
    if l < 0 then l = 0 end
    if t > sh then b = sh - h end
    if b < 0 then b = 0 end
    return l, b, l + w, b + h
end

function Place.Contains(l, b, r, t, x, y, margin)
    margin = margin or 0
    return x >= l - margin and x <= r + margin and y >= b - margin and y <= t + margin
end

-- two rects { l, b, r, t } share more than `slack` units both ways
function Place.Overlaps(a, c, slack)
    slack = slack or 1
    return min(a[3], c[3]) - max(a[1], c[1]) > slack and min(a[4], c[4]) - max(a[2], c[2]) > slack
end

local function fitsV(d, y, h, sh)
    local yy = y + Place.PRESETS[d].cy
    if d:find("^top") then return yy + h <= sh end
    return yy - h >= 0
end

local function fitsH(d, x, width, sw)
    local xx = x + Place.PRESETS[d].cx
    if d:find("Right$") then return xx + width <= sw end
    if d:find("Left$") then return xx - width >= 0 end
    return xx - width / 2 >= 0 and xx + width / 2 <= sw
end

-- The side for the chosen direction that has room. `current` (the side taken while the mouse stands still)
-- stays while it fits; near an edge the tooltip goes above <-> below and right <-> left when that side has
-- room (2026-11-21: the game pushed it over the mouse at the top bag slots); a centred one moves inward.
function Place.FitDirection(dir, x, y, w, h, sw, sh, current, minRoom)
    local P = Place.PRESETS
    if not P[dir or ""] then return dir end
    local pickW = max(w, minRoom or Place.MIN_SIDE_ROOM)
    if current and P[current] and fitsV(current, y, h, sh) and fitsH(current, x, w, sw) then
        return current
    end
    if not fitsV(dir, y, h, sh) and Place.FLIP_V[dir] and fitsV(Place.FLIP_V[dir], y, h, sh) then
        dir = Place.FLIP_V[dir]
    end
    local opposite = Place.FLIP_H[dir]
    if opposite then
        if (not fitsH(dir, x, pickW, sw) and fitsH(opposite, x, pickW, sw))
            or (not fitsH(dir, x, w, sw) and fitsH(opposite, x, w, sw)) then
            return opposite
        end
    elseif not fitsH(dir, x, w, sw) then
        local side = (dir:find("^top") and "top" or "bottom") .. (x < sw / 2 and "Right" or "Left")
        if P[side] and fitsH(side, x, w, sw) then return side end
    end
    return dir
end

local function cursorPlan(d, x, y, w, h, sw, sh)
    local p = Place.PRESETS[d]
    local px, py = x + p.cx, y + p.cy
    local l, b, r, t = Place.RectAt(p.cp, px, py, w, h)
    local cl, cb, cr, ct = Place.Clamp(l, b, r, t, sw, sh)
    return { dir = d, point = p.cp, x = px + cl - l, y = py + cb - b, l = cl, b = cb, r = cr, t = ct }
end

-- how deep the mouse is inside a rect (0 or less: outside)
local function depth(plan, x, y)
    return min(x - plan.l, plan.r - x, y - plan.b, plan.t - y)
end

-- input: { dir, kept = side taken while the mouse stood still, x, y = mouse, w, h = tooltip size
--          (nil when unknown), sw, sh = screen, minRoom }
-- -> { dir, point, x, y [, l, b, r, t = where it ends up] }, or nil for unusable numbers
function Place.Cursor(input)
    if type(input) ~= "table" then return nil end
    local x, y, w, h, sw, sh = input.x, input.y, input.w, input.h, input.sw, input.sh
    if not (num(x) and num(y) and num(sw) and num(sh)) or sw <= 0 or sh <= 0 then return nil end
    local dir = Place.PRESETS[input.dir or ""] and input.dir or "topRight"
    if not (num(w) and num(h)) or w <= 0 or h <= 0 then
        -- (size not readable: the chosen side as it is)
        local p = Place.PRESETS[dir]
        return { dir = dir, point = p.cp, x = x + p.cx, y = y + p.cy }
    end
    -- A refill can add enough rows to cross the top or bottom. Keep the side of a resting cursor if the
    -- whole width still fits and sliding along the edge keeps the card clear of the cursor.
    local margin = Place.MOUSE_MARGIN
    local keptDir = input.kept
    if Place.PRESETS[keptDir or ""] and input.keepUnitSide and not fitsV(keptDir, y, h, sh) then
        local opposite = Place.FLIP_V[keptDir]
        if opposite and fitsV(opposite, y, h, sh) then keptDir = opposite end
    end
    if Place.PRESETS[keptDir or ""] and fitsH(keptDir, x, w, sw) then
        local kept = cursorPlan(keptDir, x, y, w, h, sw, sh)
        if not Place.Contains(kept.l, kept.b, kept.r, kept.t, x, y, margin) then return kept end
    end
    local d = Place.FitDirection(dir, x, y, w, h, sw, sh, nil, input.minRoom)
    local plan = cursorPlan(d, x, y, w, h, sw, sh)
    if not Place.Contains(plan.l, plan.b, plan.r, plan.t, x, y, margin) then return plan end
    -- the screen edge pushed it over the mouse: the first other side that stays off it
    local tried, best, bestDepth = { [d] = true }, plan, depth(plan, x, y)
    local order = {}
    local flipV = Place.FLIP_V[d]
    if flipV then order[#order + 1] = flipV end
    if Place.FLIP_H[d] then order[#order + 1] = Place.FLIP_H[d] end
    if flipV and Place.FLIP_H[flipV] then order[#order + 1] = Place.FLIP_H[flipV] end
    for _, c in ipairs(FALLBACK) do order[#order + 1] = c end
    for _, c in ipairs(order) do
        if not tried[c] then
            tried[c] = true
            local other = cursorPlan(c, x, y, w, h, sw, sh)
            if not Place.Contains(other.l, other.b, other.r, other.t, x, y, margin) then return other end
            local dd = depth(other, x, y)
            if dd < bestDepth then best, bestDepth = other, dd end
        end
    end
    -- (as large as the screen: the side that covers the mouse least)
    return best
end

-- Preserve the visible top and left through a resize. Slide just far enough to fit the screen,
-- leaving the tooltip on its current side of the mouse whenever that side still has room.
local function restingPlan(previous, x, y, w, h, sw, sh, dx, dy, stableEdges)
    if not previous or not previous.l or w > sw or h > sh then return nil end
    local margin = Place.MOUSE_MARGIN + 1
    local minimum, maximum = 0, sw - w
    local t = min(sh, max(h, previous.t + dy))
    local b = t - h
    -- A pinned tooltip above or below the mouse can grow across its X coordinate without covering it.
    local preferredLeft = previous.l + dx
    local fitsAcross = stableEdges and (y < b - margin or y > t + margin)
    if not fitsAcross then
        if previous.dir:find("Right$") then
            minimum = max(minimum, x + margin)
        elseif previous.dir:find("Left$") then
            maximum = min(maximum, x - margin - w)
        end
    end
    if minimum > maximum then return nil end
    local l = min(maximum, max(minimum, preferredLeft))
    local r = l + w
    if Place.Contains(l, b, r, t, x, y, Place.MOUSE_MARGIN) then return nil end
    local offset = OFFSETS[previous.point]
    return { dir = previous.dir, point = previous.point, x = l + offset[1] * w, y = b + offset[2] * h,
        l = l, b = b, r = r, t = t }
end

-- input: { main, p, s = { l, b, r, t } (s may be nil), sw, sh, x, y = cursor when following,
--          stable = keep placing the cards ourselves, preferred = layout from the same hover }
-- A taller comparison can need a different top to stay in view. The equipped header needs its own room.
function Place.Comparisons(input)
    if type(input) ~= "table" then return nil end
    local main, p, s, sw = input.main, input.p, input.s, input.sw
    if type(main) ~= "table" or not num(sw) then return nil end
    local pName, sName = "p", "s"
    if type(p) ~= "table" then p, s, pName, sName = s, nil, "s", nil end
    if type(p) ~= "table" then return nil end
    local maxTop = num(input.sh) and max(0, input.sh - COMPARE_HEADER_ROOM) or nil
    local function topFor(rect)
        if not maxTop then return main[4] end
        return min(maxTop, max(rect[4] - rect[2], main[4]))
    end
    local x, y = input.x, input.y
    local pixel = input.pixel or 0
    local function coversMouse(l, b, r, t)
        return x ~= nil and y ~= nil and Place.Contains(l, b, r, t, x, y, Place.MOUSE_MARGIN)
    end
    local function needsRepair(rect)
        return Place.Overlaps(main, rect) or rect[1] < -1 or rect[3] > sw + 1
            or (maxTop and abs(rect[4] - topFor(rect)) > 1)
            or (input.compact and abs(rect[1] - main[3]) > 1 and abs(rect[3] - main[1]) > 1)
            or coversMouse(rect[1], rect[2], rect[3], rect[4])
    end
    if not input.stable and not needsRepair(p) and not (s and (needsRepair(s) or Place.Overlaps(p, s))) then return nil end
    local left, rightRoom = main[1], sw - main[3]
    local pw, sw2 = p[3] - p[1], s and (s[3] - s[1]) or 0
    local rects = { [pName] = p, main = main }
    if s then rects[sName] = s end
    local function attach(who, rel, onLeft, edge, gap, previous)
        local rect = rects[who]
        local w, h = rect[3] - rect[1], rect[4] - rect[2]
        local top = topFor(rect)
        local adjacent = onLeft and edge - gap or edge + gap
        local l = onLeft and adjacent - w or adjacent
        local offset = 0
        if coversMouse(l, top - h, l + w, top) then
            -- Leave a gap for the cursor when the whole card fits just beyond it.
            local clearEdge = onLeft and (x - COMPARE_CURSOR_GAP) or (x + COMPARE_CURSOR_GAP)
            local shift = clearEdge - adjacent
            if (onLeft and shift >= 0) or (not onLeft and shift <= 0) then return nil end
            offset = clearEdge - edge
            l = l + shift
        end
        if l < 0 or l + w > sw then return nil end
        if pixel > 0 then
            -- Adjacent cards can change width by a pixel on a native refill. Hold each
            -- card's visible corner relative to the main tooltip while it still fits.
            local old = previous and previous[who]
            if old then
                local oldLeft, oldTop = main[1] + old.x, main[4] + old.y
                local inside = oldLeft >= 0 and oldLeft + w <= sw and oldTop >= h
                    and (not maxTop or oldTop <= maxTop)
                local separate = onLeft and oldLeft + w <= edge or not onLeft and oldLeft >= edge
                if inside and separate and abs(oldLeft - l) <= pixel + 0.001 and abs(oldTop - top) <= pixel + 0.001
                    and not coversMouse(oldLeft, oldTop - h, oldLeft + w, oldTop) then
                    l, top = oldLeft, oldTop
                end
            end
            return { who = who, rel = "main", point = "TOPLEFT", relPoint = "TOPLEFT",
                     x = l - main[1], y = top - main[4] }, onLeft and l or l + w
        end
        local relTop = rel == "main" and main[4] or topFor(rects[rel])
        return { who = who, rel = rel, point = onLeft and "TOPRIGHT" or "TOPLEFT",
                 relPoint = onLeft and "TOPLEFT" or "TOPRIGHT", x = offset, y = top - relTop }, onLeft and l or l + w
    end
    local function sameSide(onLeft, previous)
        local room = onLeft and left or rightRoom
        if pw + sw2 > room then return nil end
        local gap = min(pixel, (room - pw - sw2) / (s and 2 or 1))
        local near, far = pName, s and sName or nil
        if not onLeft and far then near, far = far, near end
        local first, edge = attach(near, "main", onLeft, onLeft and main[1] or main[3], gap, previous)
        if not first or not far then return first and { first } end
        local farRoom = onLeft and edge or sw - edge
        local farWidth = far == pName and pw or sw2
        local second = attach(far, near, onLeft, edge, min(gap, max(0, farRoom - farWidth)), previous)
        if second then return { first, second } end
    end
    local function split(leftTip, leftWidth, rightTip, rightWidth, previous)
        if leftWidth > left or rightWidth > rightRoom then return nil end
        local a = attach(leftTip, "main", true, main[1], min(pixel, left - leftWidth), previous)
        local b = attach(rightTip, "main", false, main[3], min(pixel, rightRoom - rightWidth), previous)
        if a and b then return { a, b } end
    end
    local function layoutFor(layout)
        local previous = layout == input.preferred and input.previous or nil
        if layout == "left" then return sameSide(true, previous) end
        if layout == "right" then return sameSide(false, previous) end
        if s and layout == "primaryLeft" then return split(pName, pw, sName, sw2, previous) end
        if s and layout == "secondaryLeft" then return split(sName, sw2, pName, pw, previous) end
    end
    if input.preferred then
        local plan = layoutFor(input.preferred)
        if plan then return plan, input.preferred end
    end
    local first, second = "left", "right"
    if left < rightRoom then first, second = second, first end
    for _, layout in ipairs({ first, second, "primaryLeft", "secondaryLeft" }) do
        local plan = layoutFor(layout)
        if plan then return plan, layout end
    end
end
-- (end of the planner)

local AnchorPlacementEngine = ns.AnchorPlacementEngine or {}
ns.AnchorPlacementEngine = AnchorPlacementEngine

local weak = { __mode = "k" }

TooltipEngine.CURSOR_DIRS = Place.PRESETS

local LEGACY_ANCHOR_MAP = {
    BOTTOMRIGHT = "topLeft", BOTTOM = "topCenter", BOTTOMLEFT = "topRight",
    TOPRIGHT = "bottomLeft", TOP = "bottomCenter", TOPLEFT = "bottomRight",
}

-- the mouse's corner of the tooltip for the setting: point, x offset, y offset, direction
function TooltipEngine.ResolveCursorParams(anchorCfg)
    local dirKey = anchorCfg and anchorCfg.cursorDir
    if not Place.PRESETS[dirKey or ""] then
        if anchorCfg and anchorCfg.position == "cursorRight" then
            dirKey = "bottomRight"
        else
            dirKey = LEGACY_ANCHOR_MAP[anchorCfg and anchorCfg.cp or ""] or "topRight"
        end
    end
    local preset = Place.PRESETS[dirKey]
    return preset.cp, preset.cx, preset.cy, dirKey
end

local CORNER_ANCHOR_MAP = {
    defaultTopLeft = "TOPLEFT", defaultBottomLeft = "BOTTOMLEFT",
    defaultTopRight = "TOPRIGHT", defaultBottomRight = "BOTTOMRIGHT",
}
local CURSOR_MODES = { cursor = true, cursorRight = true }

-- Forbidden frames (nameplate aura buttons) also pass through the default anchor; nothing can be anchored
-- to them. IsForbidden is the only method that is safe to call on a forbidden frame.
function AnchorPlacementEngine.isFrameForbidden(frameObj)
    if frameObj == nil then return false end
    if Kit.IsSecret(frameObj) or type(frameObj) ~= "table" then return true end
    local f = frameObj.IsForbidden
    if type(f) ~= "function" then return false end
    local ok, forbidden = pcall(f, frameObj)
    return not ok or Kit.IsSecret(forbidden) or forbidden == true
end
local isForbidden = AnchorPlacementEngine.isFrameForbidden

local function generalCfg()
    local db = TooltipEngine.db
    return type(db) == "table" and type(db.general) == "table" and db.general or nil
end

local function shownTip(frame)
    local ok, v = pcall(frame.IsShown, frame)
    return ok and Kit.Bool(v) == true
end

local function ownerOf(tipFrame)
    if type(tipFrame.GetOwner) ~= "function" then return nil end
    local ok, owner = pcall(tipFrame.GetOwner, tipFrame)
    if not ok or Kit.IsSecret(owner) then return nil end
    return owner
end

local function isWorldOwner(owner)
    return owner == nil or owner == UIParent or owner == _G.WorldFrame
end

local function itemOwnerName(owner)
    if type(owner) ~= "table" or isForbidden(owner) or type(owner.GetName) ~= "function" then return nil end
    local ok, name = pcall(owner.GetName, owner)
    return ok and Kit.Str(name) or nil
end

local function isEzWoWBagSlot(owner)
    local name = itemOwnerName(owner)
    return name ~= nil and name:find("^EzWoWBagsSlot%d+$") ~= nil
end

function AnchorPlacementEngine.isInventoryItemSlot(owner)
    local name = itemOwnerName(owner)
    return name and (name:match("^EzWoWBagsSlot%d+$") or name:match("^Character%a+Slot$")) ~= nil
end

-----------------------------------------------------------------------------
-- Measuring (everything in the tooltip's own units; a size that reads back secret: the last one known)
-----------------------------------------------------------------------------
local lastSize = setmetatable({}, weak)

local function scaleOf(frame)
    local ok, s = pcall(frame.GetEffectiveScale, frame)
    s = ok and Kit.Num(s) or nil
    if not s or s <= 0 then return 1 end
    return s
end

local function screenFor(tipFrame)
    local okW, w = pcall(UIParent.GetWidth, UIParent)
    local okH, h = pcall(UIParent.GetHeight, UIParent)
    w, h = okW and Kit.Num(w) or nil, okH and Kit.Num(h) or nil
    if not w or not h then return nil end
    local k = scaleOf(UIParent) / scaleOf(tipFrame)
    return w * k, h * k
end

local function cursorFor(tipFrame)
    if type(GetCursorPosition) ~= "function" then return nil end
    local x, y = GetCursorPosition()
    x, y = Kit.Num(x), Kit.Num(y)
    if not x or not y then return nil end
    local s = scaleOf(tipFrame)
    return x / s, y / s
end

local function sizeOf(tipFrame)
    local okW, w = pcall(tipFrame.GetWidth, tipFrame)
    local okH, h = pcall(tipFrame.GetHeight, tipFrame)
    w, h = okW and Kit.Num(w) or nil, okH and Kit.Num(h) or nil
    if w and h and w > 0 and h > 0 then
        lastSize[tipFrame] = { w, h }
        return w, h
    end
    local last = lastSize[tipFrame]
    if last then return last[1], last[2] end
    return nil, nil
end

-- a frame's rect in another frame's units: { left, bottom, right, top }
local function rectIn(frame, ref)
    if type(frame) ~= "table" or type(frame.GetRect) ~= "function" then return nil end
    local ok, l, b, w, h = pcall(frame.GetRect, frame)
    l, b, w, h = ok and Kit.Num(l), ok and Kit.Num(b), ok and Kit.Num(w), ok and Kit.Num(h)
    if not (l and b and w and h) or w <= 0 or h <= 0 then return nil end
    local k = scaleOf(frame) / scaleOf(ref)
    return { l * k, b * k, (l + w) * k, (b + h) * k }
end
AnchorPlacementEngine.rectIn = rectIn

-----------------------------------------------------------------------------
-- Writing points: only when they differ from what is there
-----------------------------------------------------------------------------
local applied = setmetatable({}, weak)    -- tooltip -> { point, rel, relPoint, x, y } we wrote

local function pointIntact(tipFrame, a)
    local okN, n = pcall(tipFrame.GetNumPoints, tipFrame)
    if not okN or Kit.Num(n) ~= 1 then return false end
    local ok, p, rel, rp, x, y = pcall(tipFrame.GetPoint, tipFrame, 1)
    if not ok or Kit.IsSecret(p) or Kit.IsSecret(rel) or Kit.IsSecret(rp) then return false end
    x, y = Kit.Num(x), Kit.Num(y)
    return p == a.point and rel == a.rel and rp == a.relPoint and x ~= nil and y ~= nil
        and abs(x - a.x) <= 0.5 and abs(y - a.y) <= 0.5
end

function AnchorPlacementEngine.setPoint(tipFrame, point, rel, relPoint, x, y)
    local a = applied[tipFrame]
    if a and a.point == point and a.rel == rel and a.relPoint == relPoint and abs(a.x - x) <= 0.5
        and abs(a.y - y) <= 0.5 and pointIntact(tipFrame, a) then
        return false
    end
    tipFrame:ClearAllPoints()
    tipFrame:SetPoint(point, rel, relPoint, x, y)
    applied[tipFrame] = { point = point, rel = rel, relPoint = relPoint, x = x, y = y }
    return true
end

-----------------------------------------------------------------------------
-- Kept transparent: in combat (setting), the mouse left the window, fade-out off
-----------------------------------------------------------------------------
local gates = setmetatable({}, weak)       -- tooltip -> { combat = true, left = owner, fade = true }
local gateHooked = setmetatable({}, weak)

local function gated(tipFrame)
    local g = gates[tipFrame]
    return g ~= nil and next(g) ~= nil
end

-- 0 while a tooltip is kept transparent for one of these reasons (the show delay asks too)
function TooltipEngine.GateAlpha(tipFrame)
    if gated(tipFrame) then return 0 end
    return 1
end

local function setAlphaIfNeeded(tipFrame, want)
    local ok, cur = pcall(tipFrame.GetAlpha, tipFrame)
    if not ok or Kit.IsSecret(cur) or cur ~= want then pcall(tipFrame.SetAlpha, tipFrame, want) end
end

-- The game's own fade (a world unit or object the mouse left) sets the tooltip's alpha again every frame after
-- the scripts ran, so an alpha of 0 from here did not hold (2026-12-04 user video: it still faded for about half
-- a second). While a tooltip is kept transparent and its alpha was set again by someone else, what it shows (its
-- textures, lines and child frames) goes to alpha 0; each gets its own alpha back when the reasons end.
local emptied = setmetatable({}, weak)     -- tooltip -> { [region or child frame] = its alpha before }

local function emptyContent(tipFrame)
    local saved = emptied[tipFrame]
    if not saved then
        saved = setmetatable({}, weak)
        emptied[tipFrame] = saved
    end
    local function zero(...)
        for i = 1, select("#", ...) do
            local obj = select(i, ...)
            if type(obj) == "table" and type(obj.SetAlpha) == "function" then
                local ok, a = pcall(obj.GetAlpha, obj)
                if ok and not Kit.IsSecret(a) and a ~= 0 then
                    if saved[obj] == nil then saved[obj] = a end
                    pcall(obj.SetAlpha, obj, 0)
                end
            end
        end
    end
    if type(tipFrame.GetRegions) == "function" then zero(tipFrame:GetRegions()) end
    if type(tipFrame.GetChildren) == "function" then zero(tipFrame:GetChildren()) end
    -- (our card's gloss is a gradient: alpha 0 leaves it drawn, so it is hidden)
    local cards = ns.CardThemeRenderer
    if cards and cards.holdGloss then cards.holdGloss(tipFrame, true) end
end

local function restoreContent(tipFrame)
    local saved = emptied[tipFrame]
    if not saved then return end
    emptied[tipFrame] = nil
    local cards = ns.CardThemeRenderer
    if cards and cards.holdGloss then cards.holdGloss(tipFrame, false) end
    for obj, a in pairs(saved) do
        -- (one set again by its own code meanwhile keeps that)
        local ok, cur = pcall(obj.GetAlpha, obj)
        if ok and not Kit.IsSecret(cur) and cur == 0 then pcall(obj.SetAlpha, obj, a) end
    end
end

local function applyGateAlpha(tipFrame)
    local want = gated(tipFrame) and 0 or 1
    if want == 1 then restoreContent(tipFrame) end
    if want == 1 and TooltipEngine.IsTooltipWaiting and TooltipEngine.IsTooltipWaiting(tipFrame) then want = 0 end
    setAlphaIfNeeded(tipFrame, want)
end

local function keepTransparent(self)
    if gated(self) then
        setAlphaIfNeeded(self, 0)
    elseif emptied[self] then
        restoreContent(self)
    end
end

-- each frame: an alpha that is not 0 again was set by someone else since the last frame (the game's fade)
local function keepTransparentEachFrame(self)
    if not gated(self) then return end
    local ok, cur = pcall(self.GetAlpha, self)
    if ok and not Kit.IsSecret(cur) and cur == 0 then return end
    pcall(self.SetAlpha, self, 0)
    emptyContent(self)
end

local function hookGate(tipFrame)
    if gateHooked[tipFrame] then return end
    gateHooked[tipFrame] = true
    -- the game shows a tooltip at full alpha, and its fade sets the alpha every frame: ours goes after
    for _, method in ipairs({ "Show", "SetShown" }) do
        if type(tipFrame[method]) == "function" then pcall(hooksecurefunc, tipFrame, method, keepTransparent) end
    end
    if type(tipFrame.HookScript) == "function" then
        pcall(tipFrame.HookScript, tipFrame, "OnShow", keepTransparent)
        pcall(tipFrame.HookScript, tipFrame, "OnUpdate", keepTransparentEachFrame)
        pcall(tipFrame.HookScript, tipFrame, "OnHide", function(self)
            if gates[self] or emptied[self] then
                gates[self] = nil
                applyGateAlpha(self)
            end
        end)
    end
end

function AnchorPlacementEngine.setGate(tipFrame, name, value)
    if type(tipFrame) ~= "table" or isForbidden(tipFrame) then return end
    local g = gates[tipFrame]
    if value ~= nil and value ~= false then
        hookGate(tipFrame)
        if not g then
            g = {}
            gates[tipFrame] = g
        end
        g[name] = value
    elseif g then
        g[name] = nil
        if next(g) == nil then gates[tipFrame] = nil end
    else
        return
    end
    applyGateAlpha(tipFrame)
end

-- a new owner (a new thing is shown): the reasons of the last one end; a button that only redraws its own
-- tooltip (same owner) stays transparent after the mouse left the window
function AnchorPlacementEngine.onNewOwner(tipFrame, owner)
    local g = gates[tipFrame]
    if not g then return end
    g.fade, g.combat = nil, nil
    if g.left ~= nil and (isWorldOwner(owner) or g.left ~= owner) then g.left = nil end
    if next(g) == nil then gates[tipFrame] = nil end
    applyGateAlpha(tipFrame)
end

function AnchorPlacementEngine.gateReasons(tipFrame)
    local out = {}
    for k in pairs(gates[tipFrame] or {}) do out[#out + 1] = k end
    table.sort(out)
    return out
end

-----------------------------------------------------------------------------
-- Following the mouse
-----------------------------------------------------------------------------
local cursorDriver = CreateFrame("Frame")
cursorDriver:Hide()
local activeCursorTarget, lastCursorTarget = nil, nil
local worldUnitGUID, worldSubject
local CURSOR_REFILL_GAP = 0.25     -- a target given up less than this ago (a refill) is taken again: same side

function AnchorPlacementEngine.refreshCursorTooltipPosition(repick)
    local target = activeCursorTarget
    if not target then return end
    local tipFrame = target.tip
    -- an extra anchor of the game's stretches the tooltip (~1340 px, 2026-12-01): gone before measuring
    local x, y = cursorFor(tipFrame)
    local sw, sh = screenFor(tipFrame)
    if not x or not sw then return end
    local okN, n = pcall(tipFrame.GetNumPoints, tipFrame)
    n = okN and Kit.Num(n) or nil
    local w, h
    if n and n > 1 then
        -- Clearing a native pair of anchors need not publish the new size synchronously.
        -- Measure again next frame and use this hover's last good dimensions for the repair.
        w, h = target.lastW, target.lastH
        tipFrame:ClearAllPoints()
        applied[tipFrame] = nil
    else
        w, h = sizeOf(tipFrame)
    end
    local comparisonHeight, comparisonMoved = AnchorPlacementEngine.comparisonHeight(tipFrame, target.compareLayout ~= nil)
    local world = tipFrame == GameTooltip and isWorldOwner(target.owner)
    local unitGUID = world and worldUnitGUID or nil
    local subject = world and worldSubject or nil
    local subjectChanged = subject ~= nil and target.subject ~= subject
    local still = target.lastX == x and target.lastY == y
    local pinTopLeft = target.stableEdges == true and w ~= nil and h ~= nil
    if not repick and not subjectChanged and still and target.lastW == w and target.lastH == h and target.sw == sw and target.sh == sh
        and target.comparisonHeight == comparisonHeight and target.pinnedTopLeft == pinTopLeft
        and applied[tipFrame] and pointIntact(tipFrame, applied[tipFrame]) then
        if comparisonMoved then AnchorPlacementEngine.repairComparisons(tipFrame) end
        return
    end
    -- the mouse rests: the side taken stays while it fits (rows arriving made it jump, 11-23). A few pixels from
    -- where the side was picked still count as resting (2026-12-05 dev check: a Bags slot tooltip jumped 278 px to
    -- the other side when the resting mouse moved a pixel - the side was picked again from the chosen direction).
    local dx, dy = x - (target.pickX or x), y - (target.pickY or y)
    local movement = max(abs(dx), abs(dy))
    local steadyItem = target.bagSlot or (target.content and target.content:match("^item:"))
    local rests = (steadyItem or not target.stableEdges) and target.pickX ~= nil and movement <= Place.REST_PX
    local sameHover = not repick and not subjectChanged
    local keepSide = sameHover and (target.stableEdges or unitGUID ~= nil or target.compareLayout ~= nil or rests)
    local plan
    local nearbyResize = (w ~= target.lastW or h ~= target.lastH) and movement <= Place.RESIZE_FOLLOW_PX
    -- Keep the last visible rectangle tied to the cursor for this hover. Pick a different
    -- corner only when it cannot fit on-screen without covering the mouse.
    local opposite = target.plan and Place.FLIP_V[target.plan.dir]
    local verticalFlip = opposite and w and h and movement > Place.RESIZE_FOLLOW_PX
        and not fitsV(target.plan.dir, y, h, sh) and fitsV(opposite, y, h, sh) and fitsH(opposite, x, w, sw)
    if sameHover and not verticalFlip and (rests or nearbyResize or target.stableEdges) and w and h then
        plan = restingPlan(target.plan, x, y, w, h, sw, sh, rests and 0 or dx, rests and 0 or dy, target.stableEdges)
    end
    plan = plan or Place.Cursor({ dir = target.dir, kept = keepSide and target.curDir or nil,
        keepUnitSide = unitGUID ~= nil or verticalFlip, x = x, y = y, w = w, h = h, sw = sw, sh = sh })
    if not plan then return end
    -- Comparisons fit their own height in repairComparisons; a late comparison must not lift the main card.
    if repick or subjectChanged or not rests then target.pickX, target.pickY = x, y end
    target.lastX, target.lastY, target.lastW, target.lastH = x, y, w, h
    if not rests then target.placedCursorX, target.placedCursorY = x, y end
    target.sw, target.sh = sw, sh
    target.comparisonHeight = comparisonHeight
    if subject then target.subject = subject end
    target.curDir, target.plan, target.pinnedTopLeft = plan.dir, plan, pinTopLeft
    -- Native rows can resize between updates or while their size is secret. Pin the visible edges
    -- so a bottom/right anchor cannot move them before there is another reliable measurement.
    if pinTopLeft then
        AnchorPlacementEngine.setPoint(tipFrame, "TOPLEFT", UIParent, "BOTTOMLEFT", plan.l, plan.t)
    else
        AnchorPlacementEngine.setPoint(tipFrame, plan.point, UIParent, "BOTTOMLEFT", plan.x, plan.y)
    end
    AnchorPlacementEngine.repairComparisons(tipFrame)
end

cursorDriver:SetScript("OnUpdate", function()
    local target = activeCursorTarget
    if not target or not shownTip(target.tip) then
        AnchorPlacementEngine.releaseCursorTracking()
        return
    end
    AnchorPlacementEngine.refreshCursorTooltipPosition()
end)

function AnchorPlacementEngine.releaseCursorTracking(tipFrame)
    if activeCursorTarget and (not tipFrame or activeCursorTarget.tip == tipFrame) then
        activeCursorTarget.releasedAt = GetTime()
        lastCursorTarget = activeCursorTarget
        activeCursorTarget = nil
        cursorDriver:Hide()
    end
end

-- The cursor sample that actually placed the card. Observer and placement
-- callbacks may run in different orders from frame to frame.
function TooltipEngine.CursorPlacementSample(tipFrame)
    local target = activeCursorTarget
    if not target or target.tip ~= tipFrame then return end
    local point = applied[tipFrame]
    if target.pinnedTopLeft and point and point.point == "TOPLEFT" then
        return target.placedCursorX, target.placedCursorY, point.x, point.y, target.curDir
    end
    return target.placedCursorX, target.placedCursorY
end

-- true while this tooltip follows the mouse (developer check)
function AnchorPlacementEngine.isFollowing(tipFrame)
    return activeCursorTarget ~= nil and activeCursorTarget.tip == tipFrame
end

local function trackCursorTooltip(tipFrame, ownerFrame, anchorCfg)
    local _, _, _, dir = TooltipEngine.ResolveCursorParams(anchorCfg)
    local target = activeCursorTarget or lastCursorTarget
    if not target or target.tip ~= tipFrame or target.owner ~= ownerFrame or target.dir ~= dir
        or (target.releasedAt and GetTime() - target.releasedAt > CURSOR_REFILL_GAP) then
        target = { tip = tipFrame, owner = ownerFrame, dir = dir,
            bagSlot = isEzWoWBagSlot(ownerFrame), stableEdges = tipFrame == GameTooltip }
    end
    target.releasedAt = nil
    activeCursorTarget, lastCursorTarget = target, nil
    AnchorPlacementEngine.refreshCursorTooltipPosition()
    cursorDriver:Show()
end

-- A native refresh can write a second point after the comparison and Show hooks.
-- Fix it before any later layout pass measures the stretched frame.
if type(GameTooltip.SetPoint) == "function" then
    hooksecurefunc(GameTooltip, "SetPoint", function(tip)
        local target = activeCursorTarget
        if not target or target.tip ~= tip or not target.pinnedTopLeft
            or not target.plan or isForbidden(tip) or ownerOf(tip) ~= target.owner then return end
        local ok, points = Kit.SafeCall(tip.GetNumPoints, tip)
        points = ok and Kit.Num(points)
        if points and points > 1 then
            AnchorPlacementEngine.setPoint(tip, "TOPLEFT", UIParent, "BOTTOMLEFT", target.plan.l, target.plan.t)
        end
    end)
end

local internalOwnerLock = false

-- how: "none" (already ANCHOR_NONE: the game's default anchor), "type" (inside the SetOwner hook: only the
-- anchor type, so the game does not put it back beside the owner), "owner" (an addon's own tooltip frame)
function AnchorPlacementEngine.bindTooltipToCursor(tipFrame, ownerFrame, anchorCfg, how)
    if how == "owner" then
        internalOwnerLock = true
        local ok = pcall(tipFrame.SetOwner, tipFrame, ownerFrame or UIParent, "ANCHOR_NONE")
        internalOwnerLock = false
        if not ok then return false end
    elseif how == "type" and type(tipFrame.SetAnchorType) == "function" then
        pcall(tipFrame.SetAnchorType, tipFrame, "ANCHOR_NONE")
    end
    trackCursorTooltip(tipFrame, ownerFrame, anchorCfg)
    return true
end

-- the follow setting when it applies to this tooltip now (nil otherwise); anyTip: an addon's own tooltip
-- frame (EzWoW_Tooltip.FollowCursor), else only the game's GameTooltip
local function cursorSettingFor(tipFrame, ownerFrame, anyTip)
    if (tipFrame ~= GameTooltip and not anyTip) or type(tipFrame) ~= "table" then return nil end
    local g = generalCfg()
    local cfg = g and g.anchor
    if type(cfg) ~= "table" or not CURSOR_MODES[cfg.position] then return nil end
    if cfg.returnInCombat and Kit.InCombat() then return nil end
    if type(IsUsingGamepad) == "function" and IsUsingGamepad() then return nil end
    if isForbidden(tipFrame) or isForbidden(ownerFrame) then return nil end
    return cfg
end

-- The EzWoW addons' own buttons, bag slots, map marks and windows put their tooltip next to the icon
-- (SetOwner(self, "ANCHOR_RIGHT") and the like); with "follow the mouse" they follow it too (2026-11-21).
-- Which addon owns a frame does not change: asked once per owner frame (the call stack is costly).
local ezwowOwner = setmetatable({}, weak)
local function calledByEzWoW()
    if type(debugstack) ~= "function" then return false end
    local ok, stack = pcall(debugstack, 2, 10, 0)
    if not ok or type(stack) ~= "string" then return false end
    for line in stack:gmatch("[^\n]+") do
        -- (this file's own frames are on the stack too)
        if line:find("AddOns[\\/]EzWoW%-") and not line:find("AnchorPosition%.lua") then return true end
    end
    return false
end

local function isEzWoWOwner(ownerFrame)
    if isWorldOwner(ownerFrame) or type(ownerFrame) ~= "table" then return calledByEzWoW() end
    local known = ezwowOwner[ownerFrame]
    if known == nil then
        known = calledByEzWoW()
        ezwowOwner[ownerFrame] = known
    end
    return known
end

function AnchorPlacementEngine.followCursorForEzWoW(tipFrame, ownerFrame, anchorType)
    -- ANCHOR_NONE: the caller places the tooltip itself (or it is a hidden scanning tooltip); the game's own
    -- cursor anchors (ANCHOR_CURSOR...) are taken over too
    if anchorType == nil or Kit.IsSecret(anchorType) or anchorType == "ANCHOR_NONE" then return false end
    local cfg = cursorSettingFor(tipFrame, ownerFrame)
    if not cfg or not isEzWoWOwner(ownerFrame) then return false end
    return AnchorPlacementEngine.bindTooltipToCursor(tipFrame, ownerFrame, cfg, "type")
end

-- For the EzWoW addons' own tooltip frames (not GameTooltip): owns the tooltip with ANCHOR_NONE and keeps
-- it at the mouse when the setting follows the mouse; false otherwise (the caller anchors it itself).
function TooltipEngine.FollowCursor(tipFrame, ownerFrame)
    local cfg = cursorSettingFor(tipFrame, ownerFrame, true)
    if not cfg then return false end
    return AnchorPlacementEngine.bindTooltipToCursor(tipFrame, ownerFrame, cfg, "owner")
end

-- SetOwner starts the follow before an item tooltip has its size; the bar calls this after filling it (the
-- comparison tooltips it just got are placed beside it too)
function TooltipEngine.RefreshCursorPlacement(tipFrame, ownerFrame)
    local target = activeCursorTarget
    if target and target.tip == tipFrame and target.owner == ownerFrame then
        AnchorPlacementEngine.refreshCursorTooltipPosition()
    end
    AnchorPlacementEngine.repairComparisons(tipFrame)
end

-- EzWoW - Bags' item slots use the game's bag button template: the game places their tooltip beside the
-- slot (ContainerFrameItemButton_CalculateItemTooltipAnchors, also on every refresh) from its own code. Those
-- slots follow the mouse too; the tooltip is filled already, so only the anchor type and points change.
function AnchorPlacementEngine.followCursorKeepContent(tipFrame, ownerFrame)
    local cfg = cursorSettingFor(tipFrame, ownerFrame)
    if not cfg then return false end
    return AnchorPlacementEngine.bindTooltipToCursor(tipFrame, ownerFrame, cfg, "type")
end
if type(ContainerFrameItemButton_CalculateItemTooltipAnchors) == "function" then
    hooksecurefunc("ContainerFrameItemButton_CalculateItemTooltipAnchors", function(button, tipFrame)
        if tipFrame ~= GameTooltip or not isEzWoWBagSlot(button) then return end
        AnchorPlacementEngine.followCursorKeepContent(tipFrame, button)
    end)
end

-----------------------------------------------------------------------------
-- Comparison cards follow the main card's final position and reserve room for the equipped header.
-----------------------------------------------------------------------------
local function ownedBy(c, mainTip)
    return c and not isForbidden(c) and shownTip(c) and ownerOf(c) == mainTip
end

local function comparisonFrames(mainTip)
    local okList, list = pcall(function() return mainTip.shoppingTooltips end)
    if okList and type(list) == "table" and not Kit.IsSecret(list) then return list[1], list[2] end
end

local function itemGUID(tipFrame)
    local ok, data = pcall(tipFrame.GetTooltipData, tipFrame)
    if not ok or type(data) ~= "table" or Kit.IsSecret(data) then return nil end
    local guid = Kit.Str(data.guid)
    return guid ~= "" and guid or nil, Kit.Num(data.id)
end

local function comparisonItemKey(tipFrame)
    if not tipFrame then return nil end
    local guid, id = itemGUID(tipFrame)
    return guid or id
end

function AnchorPlacementEngine.bagComparisonContext(tipFrame)
    if tipFrame ~= _G.ShoppingTooltip1 and tipFrame ~= _G.ShoppingTooltip2 then return end
    if ownerOf(tipFrame) ~= GameTooltip then return end
    local owner, item = ownerOf(GameTooltip), comparisonItemKey(GameTooltip)
    if item and isEzWoWBagSlot(owner) then return owner, item end
end

local function visibleComparison(tipFrame, mainTip)
    return ownedBy(tipFrame, mainTip) and not (gates[tipFrame] and gates[tipFrame].sameItem)
end

function AnchorPlacementEngine.comparisonHeight(mainTip, checkAnchors)
    local p, s = comparisonFrames(mainTip)
    local height, moved = 0, false
    for _, tipFrame in pairs({ p, s }) do
        if visibleComparison(tipFrame, mainTip) then
            local ok, h = pcall(tipFrame.GetHeight, tipFrame)
            h = ok and Kit.Num(h) or nil
            if h then height = max(height, h * scaleOf(tipFrame) / scaleOf(mainTip)) end
            if checkAnchors and applied[tipFrame] and not pointIntact(tipFrame, applied[tipFrame]) then moved = true end
        end
    end
    return height, moved
end

local function updateSelfComparison(mainTip, tipFrame, mainGUID)
    if not ownedBy(tipFrame, mainTip) then return end
    -- Compare instance GUIDs so two copies of one item can still be compared.
    local duplicate = mainGUID ~= nil and itemGUID(tipFrame) == mainGUID
    local wasDuplicate = gates[tipFrame] ~= nil and gates[tipFrame].sameItem == true
    if duplicate ~= wasDuplicate then
        AnchorPlacementEngine.setGate(tipFrame, "sameItem", duplicate)
        if duplicate then emptyContent(tipFrame) end
    end
end

function AnchorPlacementEngine.repairComparisons(mainTip)
    if type(mainTip) ~= "table" or isForbidden(mainTip) then return end
    local p, s = comparisonFrames(mainTip)
    if not ownedBy(p, mainTip) then p = nil end
    if not ownedBy(s, mainTip) then s = nil end
    local omitP = p and gates[p] and gates[p].sameItem
    local omitS = s and gates[s] and gates[s].sameItem
    if omitP then p = nil end
    if omitS then s = nil end
    if not p and not s then return end
    local main = rectIn(mainTip, UIParent)
    local pr, sr = p and rectIn(p, UIParent), s and rectIn(s, UIParent)
    local sw, sh = screenFor(UIParent)
    if not main or not sw or (p and not pr) or (s and not sr) then return end
    local x, y, target
    if AnchorPlacementEngine.isFollowing(mainTip) then
        x, y = cursorFor(UIParent)
        if activeCursorTarget.bagSlot then target = activeCursorTarget end
    end
    local mainKey, pKey, sKey, previous
    if target then
        mainKey, pKey, sKey = comparisonItemKey(mainTip), comparisonItemKey(p), comparisonItemKey(s)
        local saved = target.comparePositions
        if saved and mainKey and mainKey == saved.mainKey and pKey == saved.pKey and sKey == saved.sKey then
            previous = saved.cards
        end
    end
    -- The native refresh reanchors the same cards periodically. Reapply the hover's layout after it runs.
    local plan, layout = Place.Comparisons({ main = main, p = pr, s = sr, sw = sw, sh = sh, x = x, y = y,
        compact = omitP or omitS, stable = target ~= nil, preferred = target and target.compareLayout,
        pixel = target and 1 / scaleOf(UIParent), previous = previous })
    if not plan then return end
    if target then
        local cards = {}
        for _, step in ipairs(plan) do cards[step.who] = step end
        target.compareLayout = layout
        target.comparePositions = { mainKey = mainKey, pKey = pKey, sKey = sKey, cards = cards }
    end
    local frames = { main = mainTip, p = p, s = s }
    for _, step in ipairs(plan) do
        local f, rel = frames[step.who], frames[step.rel]
        local scale = scaleOf(UIParent) / scaleOf(f)
        AnchorPlacementEngine.setPoint(f, step.point, rel, step.relPoint, step.x * scale, step.y * scale)
    end
end

-- the game's comparison manager says when it anchored them (and once more next frame, after their layout)
local repairNext = setmetatable({}, weak)
function AnchorPlacementEngine.flushComparisons()
    local list = repairNext
    repairNext = setmetatable({}, weak)
    for tipFrame in pairs(list) do
        if AnchorPlacementEngine.isFollowing(tipFrame) then AnchorPlacementEngine.refreshCursorTooltipPosition() end
        AnchorPlacementEngine.repairComparisons(tipFrame)
    end
end
local function queueComparisonRepair(mainTip)
    repairNext[mainTip] = true
    Kit.Defer("EzWoW-Tooltip:compare", AnchorPlacementEngine.flushComparisons)
end
do
    local manager = _G.TooltipComparisonManager
    if type(manager) == "table" and type(manager.AnchorShoppingTooltips) == "function" then
        hooksecurefunc(manager, "AnchorShoppingTooltips", function(self)
            local ok, mainTip = pcall(function() return self.tooltip end)
            if not ok or type(mainTip) ~= "table" or Kit.IsSecret(mainTip) then mainTip = GameTooltip end
            if isForbidden(mainTip) then return end
            local p, s = comparisonFrames(mainTip)
            local guid = itemGUID(mainTip)
            updateSelfComparison(mainTip, p, guid)
            updateSelfComparison(mainTip, s, guid)
            if AnchorPlacementEngine.isFollowing(mainTip) then AnchorPlacementEngine.refreshCursorTooltipPosition() end
            AnchorPlacementEngine.repairComparisons(mainTip)
            queueComparisonRepair(mainTip)
        end)
    end
    for _, tipFrame in pairs({ _G.ShoppingTooltip1, _G.ShoppingTooltip2, _G.ItemRefShoppingTooltip1, _G.ItemRefShoppingTooltip2 }) do
        if tipFrame.HookScript then
            tipFrame:HookScript("OnSizeChanged", function(self)
                if isForbidden(self) or not shownTip(self) then return end
                local mainTip = ownerOf(self)
                if mainTip and not isForbidden(mainTip) then queueComparisonRepair(mainTip) end
            end)
        end
    end
end

-----------------------------------------------------------------------------
-- The game's default anchor (world units and objects, the game's buttons and frames)
-----------------------------------------------------------------------------
function AnchorPlacementEngine.commitStaticPlacement(tipFrame, anchorCfg)
    local point = anchorCfg.p or "BOTTOMRIGHT"
    local x = tonumber(anchorCfg.x) or -((_G.CONTAINER_OFFSET_X or 0) + 13)
    local y = tonumber(anchorCfg.y) or (_G.CONTAINER_OFFSET_Y or 0)
    AnchorPlacementEngine.setPoint(tipFrame, point, UIParent, point, x, y)
end

function AnchorPlacementEngine.commitCornerPin(tipFrame, corner)
    local ok, _, relFrame = pcall(tipFrame.GetPoint, tipFrame, 1)
    if not ok or Kit.IsSecret(relFrame) then return end
    relFrame = relFrame or _G.GameTooltipDefaultContainer or UIParent
    AnchorPlacementEngine.setPoint(tipFrame, corner, relFrame, corner, 0, 0)
end

function AnchorPlacementEngine.determineHoveredUnitContext()
    local focus = PlatformBridge.GetMouseFocus()
    local unitToken, hasUnitFrame
    if type(focus) == "table" and not isForbidden(focus) then
        local okUnit, u = pcall(function() return focus.unit end)
        if okUnit and u ~= nil then
            unitToken, hasUnitFrame = u, true
        elseif type(focus.GetAttribute) == "function" then
            local okAttr, a = pcall(focus.GetAttribute, focus, "unit")
            unitToken = okAttr and a or nil
        end
    end
    if Kit.IsSecret(unitToken) or type(unitToken) ~= "string" then unitToken = "mouseover" end
    return unitToken, hasUnitFrame
end

-- -> true while the tooltip follows the mouse
function AnchorPlacementEngine.commitAnchorRule(tipFrame, ownerFrame, anchorCfg, hasUnitFrame, isFallbackPass)
    if type(anchorCfg) ~= "table" then return false end
    local combat = Kit.InCombat()
    if anchorCfg.hiddenInCombat and combat then
        AnchorPlacementEngine.setGate(tipFrame, "combat", true)
        return false
    end
    if (anchorCfg.returnInCombat and combat) or (anchorCfg.returnOnUnitFrame and hasUnitFrame) then return false end
    local mode = anchorCfg.position
    if mode == "inherit" then
        if not isFallbackPass then
            local g = generalCfg()
            return AnchorPlacementEngine.commitAnchorRule(tipFrame, ownerFrame, g and g.anchor, hasUnitFrame, true)
        end
    elseif CURSOR_MODES[mode] then
        -- (world units and objects, and the game's buttons and frames: 2026-12-03, user)
        return AnchorPlacementEngine.bindTooltipToCursor(tipFrame, ownerFrame, anchorCfg, "none")
    elseif mode == "static" then
        AnchorPlacementEngine.commitStaticPlacement(tipFrame, anchorCfg)
    elseif CORNER_ANCHOR_MAP[mode] then
        AnchorPlacementEngine.commitCornerPin(tipFrame, CORNER_ANCHOR_MAP[mode])
    end
    return false
end

function TooltipEngine:PositionTooltip(tipFrame, ownerFrame)
    if tipFrame ~= GameTooltip or type(self.db) ~= "table" then return end
    local unitToken, hasUnitFrame = AnchorPlacementEngine.determineHoveredUnitContext()
    local unitCfg = self.db.unit or {}
    local cfg, fallback = self.db.general.anchor, true
    local okPlayer, isPlayer = pcall(UnitIsPlayer, unitToken)
    local okExists, exists = pcall(UnitExists, unitToken)
    if okPlayer and Kit.Bool(isPlayer) and unitCfg.player then
        cfg, fallback = unitCfg.player.anchor, false
    elseif okExists and Kit.Bool(exists) and unitCfg.npc then
        cfg, fallback = unitCfg.npc.anchor, false
    end
    if not AnchorPlacementEngine.commitAnchorRule(tipFrame, ownerFrame, cfg, hasUnitFrame, fallback) then
        AnchorPlacementEngine.releaseCursorTracking(tipFrame)
    end
end

-- the game's bag bar buttons set their own side anchor and bypass the default anchor (12-01)
local function isBagBarButton(ownerFrame)
    if not ownerFrame or isForbidden(ownerFrame) then return false end
    if ownerFrame == _G.MainMenuBarBackpackButton then return true end
    if type(ownerFrame.GetName) ~= "function" then return false end
    local ok, name = pcall(ownerFrame.GetName, ownerFrame)
    name = ok and Kit.Str(name) or nil
    return name ~= nil and (name:match("^CharacterBag%d+Slot$") ~= nil or name:match("^CharacterReagentBag%d+Slot$") ~= nil)
end

local function placeBagBarTooltip(tipFrame, ownerFrame)
    local g = generalCfg()
    local cfg = g and g.anchor
    if type(cfg) ~= "table" or isForbidden(tipFrame) then return false end
    local combat = Kit.InCombat()
    if combat and cfg.hiddenInCombat then
        AnchorPlacementEngine.setGate(tipFrame, "combat", true)
    elseif CURSOR_MODES[cfg.position] then
        -- (the bag bar follows the mouse like the bag slots: 2026-12-01, user)
        return AnchorPlacementEngine.followCursorKeepContent(tipFrame, ownerFrame)
    elseif cfg.position == "static" and (not combat or not cfg.returnInCombat)
        and type(tipFrame.SetAnchorType) == "function" then
        if pcall(tipFrame.SetAnchorType, tipFrame, "ANCHOR_NONE") then
            AnchorPlacementEngine.commitStaticPlacement(tipFrame, cfg)
        end
    end
    return false
end

-- the comparison tooltips go with a main tooltip that fades (the game hides them only when the main one is
-- gone, at the end of its fade); a new owner of either brings them back
local COMPARE_TIPS = {}
for _, c in pairs({ _G.ShoppingTooltip1, _G.ShoppingTooltip2 }) do COMPARE_TIPS[#COMPARE_TIPS + 1] = c end
local function compareFade(mainTip, on)
    for _, c in ipairs(COMPARE_TIPS) do
        if on then
            if shownTip(c) and not isForbidden(c) and ownerOf(c) == mainTip then AnchorPlacementEngine.setGate(c, "fade", true) end
        elseif gates[c] and gates[c].fade then
            AnchorPlacementEngine.setGate(c, "fade", nil)
        end
    end
end
for _, c in ipairs(COMPARE_TIPS) do
    if type(c.SetOwner) == "function" then
        hooksecurefunc(c, "SetOwner", function(self)
            if gates[self] and gates[self].fade then AnchorPlacementEngine.setGate(self, "fade", nil) end
        end)
    end
end

hooksecurefunc(GameTooltip, "SetOwner", function(tipFrame, ownerFrame, anchorType)
    if internalOwnerLock then return end
    AnchorPlacementEngine.onNewOwner(tipFrame, ownerFrame)
    compareFade(tipFrame, false)
    local target = activeCursorTarget
    -- Native refreshes can reset the anchor while keeping the same owner. The fill and Show hooks
    -- will place that tooltip again using its current hover.
    if not Kit.IsSecret(anchorType) and anchorType == "ANCHOR_NONE" and target and target.stableEdges
        and target.tip == tipFrame and target.owner == ownerFrame then return end
    local following
    if anchorType and not Kit.IsSecret(anchorType) and anchorType ~= "ANCHOR_NONE" and isBagBarButton(ownerFrame) then
        following = placeBagBarTooltip(tipFrame, ownerFrame)
    else
        following = AnchorPlacementEngine.followCursorForEzWoW(tipFrame, ownerFrame, anchorType)
    end
    if not following then AnchorPlacementEngine.releaseCursorTracking(tipFrame) end
end)

hooksecurefunc("GameTooltip_SetDefaultAnchor", function(tipFrame, ownerFrame)
    if isForbidden(tipFrame) or isForbidden(ownerFrame) then return end
    TooltipEngine:PositionTooltip(tipFrame, ownerFrame)
    EventDispatcher:trigger("tooltip:anchor", tipFrame, ownerFrame)
end)

EventDispatcher:attachTrigger("tooltip:hide", function(_, tipFrame)
    AnchorPlacementEngine.releaseCursorTracking(tipFrame)
    applied[tipFrame] = nil
end)

-- fade-out off (the default; 2026-12-03 user: "대상에서 떼면 바로 없어지게"): a tooltip the game fades (a world
-- unit or object, a unit frame the mouse left) is gone at once, with its comparison tooltips. It is hidden then:
-- while the game fades it, the unit it shows stays the mouseover unit and stays outlined in the world (2026-12-04
-- user: "외곽선도 바로 없어지게"). Made transparent first (the fade sets the alpha already in this frame).
if type(GameTooltip.FadeOut) == "function" then
    hooksecurefunc(GameTooltip, "FadeOut", function(self)
        local g = generalCfg()
        -- (a tooltip already hidden gets no OnHide to lift the gate: left alone)
        if g and not g.fadeOut and self:IsShown() then
            AnchorPlacementEngine.setGate(self, "fade", true)
            emptyContent(self)
            compareFade(self, true)
            pcall(self.Hide, self)
        end
    end)
end

-----------------------------------------------------------------------------
-- Mouse moved out of the game window: the game keeps the cursor's last place, so the frame under it never
-- gets OnLeave and its tooltip stays. Require fast movement toward a screen edge before treating
-- unchanged coordinates as a window exit. A quick move between bag slots can stop just as abruptly.
-- The watch runs only while the GameTooltip is shown.
-----------------------------------------------------------------------------
do
    local LEAVE_SPEED = 1000    -- cursor pixels per second
    local STILL_TIME = 0.3      -- seconds without a move
    local EDGE_ROOM = 32        -- UI units; the final sample can be short of the actual edge
    local lastX, lastY, dx, dy
    local speed, sinceMove, done = 0, 0, false
    local leftSet = false
    local LEAVE_TIPS = {}
    for _, tipFrame in pairs({ GameTooltip, _G.ShoppingTooltip1, _G.ShoppingTooltip2 }) do
        LEAVE_TIPS[#LEAVE_TIPS + 1] = tipFrame
    end

    function AnchorPlacementEngine.leftWindow()
        local g = generalCfg()
        if g and g.closeOnWindowLeave == false then return end
        if type(IsMouselooking) == "function" and IsMouselooking() then return end
        if type(IsUsingGamepad) == "function" and IsUsingGamepad() then return end
        for _, tipFrame in ipairs(LEAVE_TIPS) do
            if shownTip(tipFrame) and not isForbidden(tipFrame) then
                AnchorPlacementEngine.setGate(tipFrame, "left", ownerOf(tipFrame) or true)
            end
        end
    end

    local watcher = CreateFrame("Frame")
    watcher:Hide()
    watcher:SetScript("OnUpdate", function(_, elapsed)
        if type(GetCursorPosition) ~= "function" then return end
        local x, y = GetCursorPosition()
        x, y = Kit.Num(x), Kit.Num(y)
        if not x or not y then return end
        sinceMove = sinceMove + (Kit.Num(elapsed) or 0)
        if x ~= lastX or y ~= lastY then
            if lastX then
                dx, dy = x - lastX, y - lastY
                speed = math.sqrt(dx * dx + dy * dy) / math.max(sinceMove, 0.001)
            end
            lastX, lastY, sinceMove, done = x, y, 0, false
            -- Movement after a leave restores the tooltip if it still belongs to the current hover.
            if leftSet then
                leftSet = false
                for _, tipFrame in ipairs(LEAVE_TIPS) do AnchorPlacementEngine.setGate(tipFrame, "left", nil) end
            end
            return
        end
        if done or sinceMove < STILL_TIME then return end
        done = true
        if speed < LEAVE_SPEED then return end
        local ux, uy = cursorFor(UIParent)
        local sw, sh = screenFor(UIParent)
        if not ux or not sw then return end
        if (dx < 0 and ux <= EDGE_ROOM) or (dx > 0 and ux >= sw - EDGE_ROOM)
            or (dy < 0 and uy <= EDGE_ROOM) or (dy > 0 and uy >= sh - EDGE_ROOM) then
            leftSet = true
            pcall(AnchorPlacementEngine.leftWindow)
        end
    end)
    if type(GameTooltip.HookScript) == "function" then
        GameTooltip:HookScript("OnShow", function()
            lastX, lastY, speed, sinceMove, done, leftSet = nil, nil, 0, 0, false, false
            watcher:Show()
        end)
        GameTooltip:HookScript("OnHide", function() watcher:Hide() end)
    end
end

-----------------------------------------------------------------------------
-- Show delay: a tooltip comes up only after the mouse has rested on a thing
-- for general.hoverDelay seconds (2026-11-24, user: 0.25 s, every tooltip in the
-- game). The game fills its tooltip the moment the mouse arrives; it stays
-- invisible (alpha 0) until the delay is over, with its comparison tooltips,
-- and this addon's lines go on only then (EventDispatcher.holdSignal). Those
-- lines are the costly part: a piece of gear took 13 ms without them and
-- 65-75 ms with them on the tooltip and its comparisons, so a mouse sweeping
-- over a bag or a bar of icons dropped frame after frame.
-- The same thing filled again (bag slots and action buttons redraw their
-- tooltip while the mouse is on them) keeps its wait, or stays shown.
-- Such a tooltip comes up with its lines where its next fill puts them
-- (2026-11-26, user video: held lines went below the comparison's stat
-- changes and the Bags lines, then the game's next fill 0.2 s later put them
-- back above those; the rows swapped every time a tooltip came up): the fill
-- nearest to the end of the wait adds them, and the tooltip comes up after it.
-----------------------------------------------------------------------------
do
    local REFILL_GAP = 0.25        -- hidden and filled again for the same owner within this: a refill
    local OPEN_BEFORE = 0.1        -- a refill this close to the end of the wait takes this addon's lines
    local LATE_FILL = 0.25         -- longest extra wait for that refill (the game refills every 0.2 s)
    local ITEM_LOAD_WAIT = 1.0     -- bounded wait for the game's first real item rows
    local SET_LOAD_WAIT = 0.42     -- two opportunities for a set tooltip to refill with complete data
    local LAYOUT_QUIET = 0.045
    local LAYOUT_WAIT = 0.16
    local ITEM_PROVIDER_WAIT = 0.19
    local SPELL_REFILL_WAIT = 0.12
    local merchantRows, merchantOrder, merchantCursor = {}, {}, 0

    -- A repeated visit can initially omit a native use line even when the
    -- spell is already cached. Remember counts only, never copy native text.
    local function watchMerchant(current, owner, data)
        if type(data) ~= "table" or Kit.IsSecret(data) or type(owner) ~= "table" then return end
        local ok, name = Kit.SafeCall(owner.GetName, owner)
        name = ok and Kit.Str(name)
        if not name or not name:match("^MerchantItem%d+ItemButton$") then return end
        local id = Kit.Num(data.id)
        if not id or id <= 0 or Kit.IsSecret(data.lines) or type(data.lines) ~= "table" then return end
        local n, expected = #data.lines, merchantRows[id]
        if not expected then
            merchantCursor = merchantCursor % 128 + 1
            local old = merchantOrder[merchantCursor]
            if old then merchantRows[old] = nil end
            merchantOrder[merchantCursor] = id
        end
        merchantRows[id] = math.max(n, expected or 0)
        if current then current.shortMerchant = expected and n < expected end
    end
    local wait = nil               -- { owner, since, refills, open } while the tooltip waits
    local shownOwner, hiddenAt = nil, 0
    local expiredItemOwner, expiredItemKey
    local skipOwner, skipItem
    local held = {}                -- tooltip -> { { signal, count, args... }, ... } (latest per signal)
    local driver = CreateFrame("Frame")
    driver:Hide()

    -- (a list without holes: a missing comparison tooltip must not end the loops early)
    local DELAY_TIPS = {}
    for _, tipFrame in pairs({ GameTooltip, _G.ShoppingTooltip1, _G.ShoppingTooltip2 }) do
        DELAY_TIPS[#DELAY_TIPS + 1] = tipFrame
    end
    local function isDelayTip(tipFrame)
        if tipFrame == nil then return false end
        for _, t in ipairs(DELAY_TIPS) do
            if t == tipFrame then return true end
        end
        return false
    end

    -- seconds (0: tooltips show at once)
    function TooltipEngine.ShowDelay()
        local g = TooltipEngine.db and TooltipEngine.db.general
        local d = g and tonumber(g.hoverDelay)
        if not d or d <= 0 then return 0 end
        return math.min(d, 2)
    end
    -- Utility Bar has already waited for the mouse to rest. Its item layout can still
    -- settle before display, without a second hover delay.
    function TooltipEngine.ShowNextWithoutDelay(ownerFrame, measureItem)
        skipOwner, skipItem = ownerFrame, measureItem == true
    end
    -- true while the tooltip is filled but not shown yet (the dev check counts from the moment it shows)
    function TooltipEngine.IsTooltipWaiting(tipFrame)
        return wait ~= nil and isDelayTip(tipFrame or GameTooltip)
    end

    local function setAlpha(alpha)
        for _, tipFrame in ipairs(DELAY_TIPS) do
            if not AnchorPlacementEngine.isFrameForbidden(tipFrame) then
                -- (coming up: unless it is kept invisible for another reason, e.g. hidden in combat)
                local want = alpha
                if want == 1 and TooltipEngine.GateAlpha then want = TooltipEngine.GateAlpha(tipFrame) end
                local okA, cur = pcall(tipFrame.GetAlpha, tipFrame)
                if not okA or PlatformBridge.issecret(cur) or cur ~= want then pcall(tipFrame.SetAlpha, tipFrame, want) end
            end
        end
    end

    local function release()
        wait = nil
        driver:Hide()
        setAlpha(1)
    end

    -- the game fills this owner's tooltip again while it is shown (owner:UpdateTooltip, every 0.2 s)
    local function ownerRefills(ownerFrame)
        if type(ownerFrame) ~= "table" then return false end
        local ok, fn = pcall(function() return ownerFrame.UpdateTooltip end)
        return ok and type(fn) == "function"
    end

    local function beginWait(owner, now, delay, skipItemDelay)
        wait = { owner = owner, since = now, refills = ownerRefills(owner),
            measureItem = skipItemDelay or isEzWoWBagSlot(owner), skipDelay = skipItemDelay }
        if wait.refills and delay <= OPEN_BEFORE and not wait.measureItem then wait.open = true end
        shownOwner = nil
        setAlpha(0)
        driver:Show()
    end

    EventDispatcher:attachTrigger("tooltip:fill", function(_, tipFrame, kind, data)
        if tipFrame ~= GameTooltip then return end
        local owner = ownerOf(tipFrame)
        local target = activeCursorTarget
        if target and target.tip == tipFrame and target.owner == owner
            and (kind == "item" or kind == "spell") and type(data) == "table" and not Kit.IsSecret(data) then
            local id = Kit.Num(data.id)
            if id and id > 0 then
                local subject = kind .. ":" .. id
                if target.content and target.content ~= subject then
                    target.plan, target.curDir, target.lastX, target.lastY = nil, nil, nil, nil
                    target.pickX, target.pickY = nil, nil
                end
                target.content = subject
            end
        end
        local previous = worldSubject
        local world = isWorldOwner(owner) and not isForbidden(tipFrame) and not isForbidden(owner)
        if world and kind == "unit" then
            local guid = type(data) == "table" and not Kit.IsSecret(data) and Kit.Str(data.guid) or nil
            if guid and guid ~= "" then
                worldUnitGUID, worldSubject = guid, "unit:" .. guid
            elseif not worldUnitGUID then
                worldSubject = nil
            end
        elseif world and kind == "object" then
            local id = type(data) == "table" and not Kit.IsSecret(data) and Kit.Num(data.id) or nil
            local line = _G.GameTooltipTextLeft1
            local ok, text = Kit.SafeCall(line and line.GetText, line)
            local title = ok and Kit.Str(text)
            worldUnitGUID = nil
            worldSubject = title and title ~= "" and ("object:" .. title) or id and id > 0 and ("object:" .. id) or nil
        else
            worldUnitGUID, worldSubject = nil, nil
        end
        -- World tooltips share UIParent even when the pointer crosses to another unit or object.
        local delay = TooltipEngine.ShowDelay()
        if worldSubject and worldSubject ~= previous and delay > 0 then
            if not wait or wait.owner ~= owner or (wait.subject and wait.subject ~= worldSubject) then
                wipe(held)
                beginWait(owner, GetTime(), delay)
            end
        end
        if kind == "item" then watchMerchant(wait and wait.owner == owner and wait, owner, data) end
        if wait and wait.owner == owner then
            wait.fill = (wait.fill or 0) + 1
            if kind ~= "item" then wait.shortMerchant, wait.spellFill = nil, nil end
            wait.unit, wait.item = kind == "unit", kind == "item"
            wait.settling = wait.unit or wait.item or kind == "object" or kind == "spell"
            wait.subject = worldSubject
        end
    end)

    -- lines still held from a fill that was not refilled since the hold ended
    local function heldLeft()
        for _, tipFrame in ipairs(DELAY_TIPS) do
            if held[tipFrame] and tipFrame:IsShown() then return true end
        end
        return false
    end

    local function applyHeldSignals()
        wait.open = true
        local list = {}
        for _, tipFrame in ipairs(DELAY_TIPS) do
            if held[tipFrame] and tipFrame:IsShown() then list[#list + 1] = { tipFrame, held[tipFrame] } end
        end
        wipe(held)
        local block = ns.Block
        for _, entry in ipairs(list) do
            local before = block and block.Get(entry[1])
            local oldWidth = before and before.ourMin
            for _, rec in ipairs(entry[2]) do
                pcall(EventDispatcher.trigger, EventDispatcher, rec[1], unpack(rec, 3, rec[2] + 2))
            end
            local after = block and block.Get(entry[1])
            if after and after.active and after.ourMin ~= oldWidth then block.Relayout(after, true) end
        end
    end

    local function noteWaitLayout(current, now)
        current.sizes = current.sizes or {}
        for _, tipFrame in ipairs(DELAY_TIPS) do
            if tipFrame == GameTooltip or current.measureItem then
                local w, h
                if tipFrame:IsShown() then w, h = sizeOf(tipFrame) end
                local old = current.sizes[tipFrame]
                if not old or w ~= old.width or h ~= old.height then
                    current.sizes[tipFrame] = { width = w, height = h }
                    current.layoutStable = now
                end
            end
        end
    end

    local function prepareRows(current, block, measureItem)
        if not current.prepared then
            if measureItem then
                for _, rec in ipairs(held[GameTooltip] or {}) do
                    if rec[1] == "tooltip:block" and rec[4] == "item" then
                        block.SeedItemWidth(GameTooltip, rec[5])
                        break
                    end
                end
            end
            applyHeldSignals()
            if wait ~= current then return end
            current.prepared = true
        end
    end

    function AnchorPlacementEngine.revealWaitingTooltip(now)
        local current = wait
        if not current then return end
        local block = ns.Block
        local measureItem = current.measureItem and current.item and block
        prepareRows(current, block, measureItem)
        if wait ~= current then return end
        if current.settling or current.loading then
            current.layoutStarted = current.layoutStarted or now
            -- Held rows can change the measured size as they are added.
            noteWaitLayout(current, now)
            local waited = now - current.layoutStarted
            -- (an item waits for any loading place; a unit, object or spell for the background answers being
            -- worked out for it - not for what waits on the server, as a player's talents: 2026-12-12 dev check,
            -- a creature's row came 39 ms after its tooltip showed)
            local providers = ns.Providers
            if block and waited < ITEM_PROVIDER_WAIT then
                for _, tipFrame in ipairs(DELAY_TIPS) do
                    if tipFrame == GameTooltip or measureItem then
                        local state = block.Get(tipFrame)
                        if state and state.waiting and tipFrame:IsShown() and (current.item
                            or (providers and providers.Busy and state.ctx and providers.Busy(state.ctx.subject))) then
                            return
                        end
                    end
                end
            end
            if now - current.layoutStable < LAYOUT_QUIET and waited < LAYOUT_WAIT then return end
        end
        if measureItem and not current.finalLayout then
            current.finalLayout = true
            AnchorPlacementEngine.repairComparisons(GameTooltip)
            for _, tipFrame in ipairs(DELAY_TIPS) do
                local state = block.Get(tipFrame)
                if state and tipFrame:IsShown() then
                    block.NoteSeen(state, true)
                    block.Relayout(state, true)
                end
            end
            -- The client may apply the resulting minimum width on the next draw.
            -- Give that frame to the hidden tooltip, before capturing a visible layout.
            return
        end
        -- (a width our rows asked for while it was invisible: laid out before it shows)
        if block and block.FlushRelayout then
            for _, tipFrame in ipairs(DELAY_TIPS) do
                if tipFrame:IsShown() then block.FlushRelayout(tipFrame) end
            end
        end
        local follows, refresh = AnchorPlacementEngine.isFollowing, AnchorPlacementEngine.refreshCursorTooltipPosition
        if follows and refresh and follows(GameTooltip) then
            pcall(refresh, true)
        else
            AnchorPlacementEngine.repairComparisons(GameTooltip)
        end
        shownOwner = current.owner
        release()
        if block then
            for _, tipFrame in ipairs(DELAY_TIPS) do
                local st = block.Get(tipFrame)
                if st and shownTip(tipFrame) then block.NoteSeen(st) end
            end
        end
        local model = current.unit and ns.UnitModelPreviewer
        if model and model.syncModelAlpha then model.syncModelAlpha() end
    end

    -- EventDispatcher:trigger asks here for the info signals (tooltip:item / spell / unit)
    EventDispatcher.holdSignal = function(signalName, tipFrame, ...)
        if not wait or not isDelayTip(tipFrame) then return false end
        if wait.open then
            -- the lines go on with this fill: what an earlier fill held is not added again
            held[tipFrame] = nil
            return false
        end
        local list = held[tipFrame]
        if not list then
            list = {}
            held[tipFrame] = list
        end
        local rec = { signalName, select("#", ...) + 1, tipFrame, ... }
        for index, old in ipairs(list) do
            if old[1] == signalName then
                list[index] = rec
                return true
            end
        end
        list[#list + 1] = rec
        return true
    end

    hooksecurefunc(GameTooltip, "SetOwner", function(tipFrame, ownerFrame)
        if internalOwnerLock then return end
        local delay = TooltipEngine.ShowDelay()
        if AnchorPlacementEngine.isFrameForbidden(tipFrame) or AnchorPlacementEngine.isFrameForbidden(ownerFrame) then
            if wait then release() end
            return
        end
        if ownerFrame ~= nil and ownerFrame == skipOwner then
            local measureItem = skipItem and delay > 0
            skipOwner, skipItem = nil, nil
            if measureItem then
                beginWait(ownerFrame, GetTime(), 0, true)
                return
            elseif delay > 0 then
                if wait then release() end
                shownOwner = ownerFrame
                return
            end
        end
        if delay <= 0 then
            if wait and (wait.owner ~= ownerFrame or not (wait.loading or wait.loadingSet)) then release() end
            if shownOwner ~= ownerFrame or GetTime() - hiddenAt >= REFILL_GAP and not tipFrame:IsShown() then
                shownOwner = nil
            end
            return
        end
        local now = GetTime()
        local refill = ownerFrame ~= nil and (tipFrame:IsShown() or now - hiddenAt < REFILL_GAP)
        if refill and wait and wait.owner == ownerFrame then                 -- still waiting: same wait
            wait.refills = true
            -- this fill is near the end of the wait: it adds the lines in their place
            if not wait.measureItem and now - wait.since >= delay - OPEN_BEFORE then wait.open = true end
            return
        end
        if refill and not wait and shownOwner == ownerFrame then return end  -- already shown: stays
        beginWait(ownerFrame, now, delay)
    end)

    -- Several links can share a chat frame. Identify a cold item independently of its owner, and
    -- remember its timeout so native refills of an unavailable item do not start the wait again.
    local function loadingItemKey(tipFrame)
        local ok, info = Kit.SafeCall(tipFrame.GetPrimaryTooltipInfo, tipFrame)
        if ok and not Kit.IsSecret(info) and type(info) == "table" and Kit.Str(info.getterName) == "GetHyperlink" then
            local args = info.getterArgs
            if not Kit.IsSecret(args) and type(args) == "table" then
                local link = Kit.Str(args[1])
                if link then return link end
            end
        end
        local guid, id = itemGUID(tipFrame)
        return guid or id
    end

    -- while the tooltip waits, every way the game shows a tooltip or gives it an owner keeps it at alpha 0
    -- (2026-11-26, user video: the comparison tooltips are given an owner and shown with SetShown at each
    -- fill, so the equipped item's tooltip came up alone before the wait was over, went away and came back
    -- before the item's own tooltip)
    local function keepHidden(self)
        if wait then pcall(self.SetAlpha, self, 0) end
    end
    local function beforeDisplay(self)
        if self == GameTooltip and shownTip(self) then
            local owner = ownerOf(self)
            local target = activeCursorTarget
            -- A native refill can write the default anchor again before Show. Correct it in this
            -- call, before drawing, and keep the existing per-frame check for later native writes.
            if target and target.tip == self and target.owner == owner and target.stableEdges and not isForbidden(self) then
                local ok, anchor = Kit.SafeCall(self.GetAnchorType, self)
                if ok and Kit.Str(anchor) and anchor ~= "ANCHOR_NONE" then
                    pcall(self.SetAnchorType, self, "ANCHOR_NONE")
                end
                AnchorPlacementEngine.refreshCursorTooltipPosition()
            end
            local loading, reason
            if TooltipEngine.IsItemLoading then loading, reason = TooltipEngine.IsItemLoading(self) end
            local loadingSet = TooltipEngine.IsSetLoading and TooltipEngine.IsSetLoading(self)
            if loading or loadingSet then
                local key = loading and loadingItemKey(self) or nil
                local expired = loading and owner == expiredItemOwner and key == expiredItemKey
                local differentItem = wait and wait.owner == owner and wait.loading and key ~= nil
                    and wait.loadingKey ~= nil and key ~= wait.loadingKey
                if owner and (differentItem or (not wait and (loading and not expired or loadingSet and shownOwner ~= owner))) then
                    beginWait(owner, GetTime(), 0)
                end
                if wait then
                    if reason == "spell" then
                        wait.spellFill, wait.spellReadyAt = wait.fill or 0, nil
                    end
                    wait.loading = wait.loading or loading
                    wait.loadingKey = key or wait.loadingKey
                    wait.loadingSet = wait.loadingSet or loadingSet
                end
            else
                expiredItemOwner, expiredItemKey = nil, nil
                if not wait then shownOwner = owner end
            end
        end
        keepHidden(self)
    end
    for _, tipFrame in ipairs(DELAY_TIPS) do
        if tipFrame then
            -- a fill of the tooltip from the game's code may show it with full alpha
            for _, method in ipairs({ "Show", "SetShown", "SetOwner" }) do
                if type(tipFrame[method]) == "function" then
                    hooksecurefunc(tipFrame, method, method == "SetOwner" and keepHidden or beforeDisplay)
                end
            end
            if tipFrame.HasScript and tipFrame.HookScript and tipFrame:HasScript("OnShow") then
                tipFrame:HookScript("OnShow", keepHidden)
            end
            if tipFrame.HasScript and tipFrame.HookScript and tipFrame:HasScript("OnTooltipCleared") then
                tipFrame:HookScript("OnTooltipCleared", function(self) held[self] = nil end)
            end
        end
    end
    if GameTooltip.HookScript then
        GameTooltip:HookScript("OnHide", function()
            hiddenAt = GetTime()
        end)
    end

    driver:SetScript("OnUpdate", function()
        if not wait then
            driver:Hide()
            return
        end
        if not GameTooltip:IsShown() then
            -- gone (not a refill of the same owner): the wait ends
            if GetTime() - hiddenAt >= REFILL_GAP then
                release()
                wipe(held)
            end
            return
        end
        setAlpha(0)
        local now = GetTime()
        -- Count a stable native layout during the configured hover delay too.
        if wait.settling or wait.loading then noteWaitLayout(wait, now) end
        local waited, delay = now - wait.since, wait.skipDelay and 0 or TooltipEngine.ShowDelay()
        if waited < delay and wait.item and not wait.prepared and not wait.loading and not wait.loadingSet
            and not wait.refills and held[GameTooltip] and delay - waited <= OPEN_BEFORE then
            prepareRows(wait, ns.Block, wait.measureItem and ns.Block)
            return
        end
        if waited >= delay then
            local loading = TooltipEngine.IsItemLoading
            if wait.loading and loading and loading(GameTooltip) then
                if waited < ITEM_LOAD_WAIT then return end
                expiredItemOwner, expiredItemKey = wait.owner, wait.loadingKey
            end
            -- A cache notification may precede the native tooltip refill.
            -- Wait for that fill only after observing an unresolved spell.
            if wait.spellFill and wait.spellFill == (wait.fill or 0) and waited < ITEM_LOAD_WAIT then
                wait.spellReadyAt = wait.spellReadyAt or now
                if now - wait.spellReadyAt < SPELL_REFILL_WAIT then return end
            end
            if wait.shortMerchant and waited < math.max(delay, 0.18) then return end
            local loadingSet = TooltipEngine.IsSetLoading
            if wait.loadingSet and loadingSet and loadingSet(GameTooltip) and waited < SET_LOAD_WAIT then return end
            -- a tooltip the game fills again waits for that fill (held lines would go below the rows
            -- the game and other addons add after them, and move back up at its next fill)
            if wait.refills and not wait.measureItem and heldLeft() and waited < delay + LATE_FILL then return end
            AnchorPlacementEngine.revealWaitingTooltip(now)
        end
    end)
end
