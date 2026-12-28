local _, ns = ...

-- The Auction House panel (craft icons D1, D4): beside the AH frame, three icon tabs over one list of ROWS icon rows.
-- Disenchant: gear whose expected materials (Disenchant.Value) sell for more than its lowest buyout. Craft: the cached
-- recipes that pay off (CraftProfit.List). Vendor: listings bought out for less than a vendor pays for the stack.
-- Best profit first; rows resting on few listings are grey, those missing a price grey with a "?" and below the rest.
-- Gear and flips come from every list the client shows while the AH is open: the player's own browsing, a "Scan all"
-- when the server allows one, and "Find gear", which on C_AuctionHouse sends one browse request per click (a hardware
-- event) and holds the price scan meanwhile. Each browse result's lowest unit price is also added to the price
-- history. Item info and prices that arrive late re-value the rows, redrawn at most every REDRAW seconds. A click on a
-- vendor row buys it at its buyout from the legacy list after checking the row still holds the same listing; with
-- C_AuctionHouse nothing is bought from here. The header also carries Tandem's other AH controls (AddButton). Every
-- step goes to TandemDebug.auction as "flip: ...", the recorder on or off.
local VendorFlip = {}
ns.VendorFlip = VendorFlip

local ROWS, ROW_HEIGHT, WIDTH, LOG_MAX = 12, 24, 280, 400
-- The header: icon buttons of BUTTON px, GAP apart; the summary line and the rows start this far below the top.
local MARGIN, BUTTON, GAP, SUMMARY_TOP, ROWS_TOP = 10, 26, 4, 42, 60
-- Seconds between redraws, a browse request may stay unanswered, and the scan pauses for a click that came too early.
local REDRAW, FIND_LIMIT, BUSY_HOLD = 0.2, 10, 3
-- Gear whose info does not arrive is asked for again every RETRY seconds, RETRIES times, then counts as worthless.
local RETRY, RETRIES = 3, 5
local WEAPON, ARMOR = 2, 4
local GREEN, GREY, WHITE = { 0.1, 1, 0.1 }, { 0.62, 0.62, 0.62 }, { 1, 1, 1 }
local UNKNOWN_ICON = "Interface\\Icons\\INV_Misc_QuestionMark"
VendorFlip.ROWS, VendorFlip.REDRAW, VendorFlip.FIND_LIMIT = ROWS, REDRAW, FIND_LIMIT
VendorFlip.RETRY, VendorFlip.RETRIES = RETRY, RETRIES

VendorFlip.EVENTS = { "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED", "AUCTION_ITEM_LIST_UPDATE",
    "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", "AUCTION_HOUSE_BROWSE_RESULTS_ADDED", "AUCTION_HOUSE_BROWSE_FAILURE",
    "ITEM_KEY_ITEM_INFO_RECEIVED" }

local TABS = {
    { key = "disenchant", icon = "INV_Enchant_Disenchant", label = "Disenchant",
        note = "Gear whose materials sell for more than its buyout" },
    { key = "craft", icon = "Trade_BlackSmithing", label = "Craft",
        note = "Your recipes that sell for more than their reagents cost" },
    { key = "vendor", icon = "INV_Misc_Coin_02", label = "Vendor flip",
        note = "Listings a vendor pays more for than their buyout" },
}

local call, Safe = ns.Store.Call, ns.Store.Safe

local enabled, open = false, false
-- The tab shown, kept for the session.
local tab = "disenchant"
-- The flips found in the shown list, most profit first; panel and its widgets.
local flips = {}
local panel
-- The browse results shown, { item, low, listed, key }, and whether item info arrived that flips do not count yet.
local shown, flipsStale = {}, false
-- How many of GetBrowseResults were read, the first and last one's id, and per item { low, listed } over its keys.
local readCount, firstId, lastId, totals = 0, nil, nil, {}
-- The visit's gear by item key: { item, buyout, listed, key|nil, name|nil }.
local candidates = {}
-- Disenchant.Value per item, LOADING until its info arrives, false when it cannot be disenchanted.
local worth, LOADING = {}, {}
-- The visit's trusted price per material, { price, thin }; the retries per item still LOADING, seconds since the last.
local trusted, tries, sinceRetry = {}, {}, 0
-- Items whose info was requested this visit.
local asked = {}
-- The browse request waited for, { more, at }; whether the list shown is Find's own; until when to show "busy".
local pending, found, busyUntil
-- Whether a redraw is due, the seconds since the last check, and the CraftProfit list drawn.
local dirty, elapsed, craftList = false, 0, nil

local function log(what)
    ns.Debug.Record("auction", "flip: " .. what, LOG_MAX)
end

local function guarded(fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok then
        log("error " .. tostring(err))
    end
end

local function number(v)
    v = tonumber(Safe(v))
    return v
end

local function clock()
    return number((call(_G.GetTime))) or 0
end

local function client()
    return type(_G.C_AuctionHouse) == "table" and _G.C_AuctionHouse or {}
end

-- GetItemInfo's returns as a table, empty while the client lacks the item: it is then requested, once a visit.
local function itemInfo(item)
    local c = type(_G.C_Item) == "table" and _G.C_Item or {}
    local info = { call(c.GetItemInfo or _G.GetItemInfo, item) }
    if info[1] == nil and not asked[item] then
        asked[item] = true
        call(c.RequestLoadItemDataByID, item)
    end
    return info
end

-- The vendor's price for one of item, or nil while unknown.
local function sellPrice(item)
    return number(itemInfo(item)[11])
end

local function itemName(item, fallback)
    if type(fallback) == "string" and fallback ~= "" then
        return fallback
    end
    local name = itemInfo(item)[1]
    return type(name) == "string" and name ~= "" and name or ("#" .. tostring(item))
end

-- The name of a browse result, its random suffix ("of the Eagle") included where the client gives it.
local function keyName(item, key)
    local info = key and call(client().GetItemKeyInfo, key)
    return itemName(item, type(info) == "table" and Safe(info.itemName) or nil)
end

-- VendorFlip.Flip(item, count, buyout) -> profit | nil: what selling the stack to a vendor earns over its buyout;
-- nil for no buyout or no profit.
function VendorFlip.Flip(item, count, buyout)
    count, buyout = number(count), number(buyout)
    if not item or not count or count <= 0 or not buyout or buyout <= 0 then
        return nil
    end
    local each = sellPrice(item)
    if not each or each <= 0 then
        return nil
    end
    local profit = each * count - buyout
    return profit > 0 and profit or nil, each * count
end

local function byProfit(a, b)
    if a.profit ~= b.profit then
        return a.profit > b.profit
    end
    return (a.index or 0) < (b.index or 0)
end

-- Reads the legacy "list" rows into flips and candidates; returns how many.
local function readLegacy()
    local n = number((call(_G.GetNumAuctionItems, "list"))) or 0
    local out, gear = {}, {}
    for i = 1, n do
        local row = { call(_G.GetAuctionItemInfo, "list", i) }
        local item, buyout = number(row[17]), number(row[10])
        local profit, vendor = VendorFlip.Flip(item, row[3], buyout)
        if profit then
            out[#out + 1] = { index = i, item = item, name = itemName(item, row[1]), count = number(row[3]),
                buyout = buyout, vendor = vendor, profit = profit }
        end
        if item and buyout and buyout > 0 and number(row[3]) == 1 then
            local id = item .. ":" .. tostring(Safe(row[1]))
            local c = gear[id] or { item = item, name = Safe(row[1]), buyout = buyout, listed = 0 }
            c.buyout, c.listed = math.min(c.buyout, buyout), c.listed + 1
            gear[id] = c
        end
    end
    for id, c in pairs(gear) do
        candidates[id] = c
    end
    table.sort(out, byProfit)
    flips, flipsStale, shown = out, false, {}
    return n
end

-- A browse result's identity, "item:level:suffix", with its item and item key; nil for an unreadable one.
local function resultId(r)
    local key = type(r) == "table" and r.itemKey
    local item = type(key) == "table" and number(key.itemID)
    if item then
        return ("%d:%s:%s"):format(item, tostring(number(key.itemLevel)), tostring(number(key.itemSuffix))), item, key
    end
end

-- Adds browse results (C_AuctionHouse's, the lowest unit price per item key) from index first on to shown and
-- candidates, and each item's lowest price in the list to the price history, its keys' listings summed. Returns the
-- items recorded as a set.
local function addResults(results, first)
    local touched = {}
    for i = first, #results do
        local r = results[i]
        local id, item, key = resultId(r)
        if id then
            local low, listed = number(r.minPrice), number(r.totalQuantity)
            if low and low > 0 then
                local t = totals[item] or { low = low, listed = 0 }
                t.low, t.listed = math.min(t.low, low), t.listed + (listed or 0)
                totals[item], touched[item] = t, true
                shown[#shown + 1] = { item = item, low = low, listed = listed, key = key }
                candidates[id] = { item = item, buyout = low, listed = listed, key = key }
            else
                candidates[id] = nil
            end
        end
    end
    for item in pairs(touched) do
        ns.AuctionPrices.Record(item, totals[item].low, totals[item].listed)
    end
    return touched
end

-- Reads the flips off the shown browse results; these cannot be bought from here.
local function valueShown()
    local out = {}
    for _, r in ipairs(shown) do
        local profit, vendor = VendorFlip.Flip(r.item, 1, r.low)
        if profit then
            out[#out + 1] = { item = r.item, name = keyName(r.item, r.key), count = 1, buyout = r.low, vendor = vendor,
                profit = profit, listed = r.listed }
        end
    end
    table.sort(out, byProfit)
    flips, flipsStale = out, false
end

local refresh, show

-- Buys flip f at its buyout when list row f.index still holds it, else rereads the list.
local function buy(f)
    if not f or not f.index then
        return
    end
    local row = { call(_G.GetAuctionItemInfo, "list", f.index) }
    if number(row[17]) ~= f.item or number(row[3]) ~= f.count or number(row[10]) ~= f.buyout then
        log(("stale %d row %d"):format(f.item, f.index))
        readLegacy()
        refresh()
        return
    end
    log(("buy %d x%d row %d buyout %d profit %d"):format(f.item, f.count, f.index, f.buyout, f.profit))
    call(_G.PlaceAuctionBid, "list", f.index, f.buyout)
end

local function canScanAll()
    local _, all = call(_G.CanSendAuctionQuery)
    return all == true
end

local function scanAll()
    if not canScanAll() then
        log("scan all not ready")
        refresh()
        return
    end
    log("scan all")
    call(_G.QueryAuctionItems, "", nil, nil, 0, nil, nil, true, false)
end

local function trustedPrice(material)
    local t = trusted[material]
    if not t then
        local price, thin = ns.AuctionPrices.Trusted(material)
        t = { price = price, thin = thin }
        trusted[material] = t
    end
    return t.price, t.thin
end

-- Forgets the prices of items (a set) and the worth of the gear that yields one of them.
local function reprice(items)
    for item in pairs(items) do
        trusted[item] = nil
    end
    for gear, w in pairs(worth) do
        for _, part in ipairs(w and w.parts or {}) do
            if items[part.item] then
                worth[gear] = nil
                break
            end
        end
    end
end

-- Has the items still LOADING asked for again at the next redraw; one asked RETRIES times is given up. Returns whether
-- there was any.
local function retryLoading()
    local any = false
    for item, w in pairs(worth) do
        if w == LOADING then
            any = true
            tries[item] = (tries[item] or 0) + 1
            if tries[item] > RETRIES then
                worth[item] = false
            else
                worth[item] = nil
            end
        end
    end
    return any
end

local function worthOf(item)
    local w = worth[item]
    if w == nil then
        local value, why = ns.Disenchant.Value(item, trustedPrice)
        w = value or why == "loading" and LOADING or false
        worth[item] = w
    end
    return w
end

-- Complete rows first, then the higher profit, then the lower item id and buyout.
local function better(a, b)
    if a.complete ~= b.complete then
        return a.complete
    end
    if a.profit ~= b.profit then
        return a.profit > b.profit
    end
    if a.item ~= b.item then
        return a.item < b.item
    end
    return a.buyout < b.buyout
end

-- The summary of rows sorted best first, those with every price counted.
local function payOff(rows)
    local n = 0
    for _, row in ipairs(rows) do
        n = n + (row.complete and 1 or 0)
    end
    if n == 0 then
        return ns.L["%d with a price missing"]:format(#rows)
    end
    return ns.L["%d pay off, best +%s"]:format(n, ns.View.Money(rows[1].profit))
end

-- Each tab's rows { item, name|nil, key|nil, profit, complete, thin, ... }, best first, its summary line and, for no
-- rows, what to do.
local LIST = {}

function LIST.disenchant()
    local L = ns.L
    local rows, loading, seen = {}, 0, 0
    for _, c in pairs(candidates) do
        local w = worthOf(c.item)
        seen = seen + 1
        if w == LOADING then
            loading = loading + 1
        elseif w and (w.value > c.buyout or not w.complete) then
            rows[#rows + 1] = { item = c.item, name = c.name, key = c.key, buyout = c.buyout, listed = c.listed,
                value = w.value, parts = w.parts, profit = w.value - c.buyout, complete = w.complete, thin = w.thin }
        end
    end
    if #rows > 0 then
        table.sort(rows, better)
        return rows, payOff(rows)
    elseif loading > 0 then
        return rows, L["Reading %d items..."]:format(loading)
    elseif seen > 0 or found then
        return rows, L["None of the %d items seen pays off"]:format(seen)
    elseif type(client().SendBrowseQuery) == "function" then
        return rows, L["Press Find gear to look for weapons and armour"]
    end
    return rows, L["Search the Auction House for weapons and armour"]
end

function LIST.craft()
    local L = ns.L
    local rows = {}
    craftList = ns.CraftProfit.List()
    for i, r in ipairs(craftList) do
        rows[i] = { item = r.item, name = itemInfo(r.item)[1] or r.name, recipe = r.name, cost = r.cost, sale = r.sale,
            profit = r.profit, complete = r.complete, thin = r.thin, yieldUnknown = r.yieldUnknown }
    end
    if #rows > 0 then
        return rows, payOff(rows)
    elseif #ns.Crafts.PriceItems() == 0 then
        return rows, L["Open each profession window once to read your recipes"]
    end
    return rows, L["No recipe pays off at the prices known now"]
end

function LIST.vendor()
    if flipsStale then
        valueShown()
    end
    local rows, total = {}, 0
    for i, f in ipairs(flips) do
        total = total + f.profit
        rows[i] = { item = f.item, name = ("%s ×%d"):format(f.name, f.count), profit = f.profit, complete = true,
            flip = f }
    end
    if #rows > 0 then
        return rows, ns.L["%d to flip, +%s"]:format(#rows, ns.View.Money(total))
    end
    return rows, ns.L["No flips in this list"]
end

-- Each tab's tooltip lines under the row's name; add(text, colour|nil).
local TIP = {}

local function addProfit(entry, add)
    local L, money = ns.L, ns.View.Money
    if entry.complete then
        add(L["Profit %s"]:format(money(entry.profit)), GREEN)
    else
        add(L["A price is missing: the profit is not certain"], GREY)
    end
    if entry.thin then
        add(L["Few listings or an old price"], GREY)
    end
end

function TIP.disenchant(entry, add)
    local L, money = ns.L, ns.View.Money
    add(L["Buyout %s"]:format(money(entry.buyout)))
    add(L["Materials sell for %s after the cut"]:format((entry.complete and "" or "≥ ") .. money(entry.value)))
    addProfit(entry, add)
    if entry.listed then
        add(L["%d listed"]:format(entry.listed))
    end
    add(L["Expected materials:"], GREY)
    for _, part in ipairs(entry.parts) do
        add(("  %s ×%.2f  %s"):format(itemName(part.item), part.count, part.price and money(part.price) or "?"), GREY)
    end
    add(L["Buy it in the Auction House list"], GREY)
end

function TIP.craft(entry, add)
    local L, money = ns.L, ns.View.Money
    local record = ns.AuctionPrices.Price(entry.item)
    if entry.recipe and entry.recipe ~= entry.name then
        add(entry.recipe)
    end
    add(L["Reagents cost %s"]:format((entry.complete and "" or "≥ ") .. money(entry.cost)))
    add(L["Sells for %s after the cut"]:format(money(entry.sale)))
    addProfit(entry, add)
    if entry.yieldUnknown then
        add(L["How many it makes is unknown: counted as one. Open the profession window once"], GREY)
    end
    if record then
        add(L["%d listed"]:format(record.count))
    end
end

function TIP.vendor(entry, add)
    local L, money, f = ns.L, ns.View.Money, entry.flip
    add(L["Buyout %s, vendor pays %s"]:format(money(f.buyout), money(f.vendor)))
    addProfit(entry, add)
    if f.listed then
        add(L["%d listed"]:format(f.listed))
    end
    if not f.index then
        add(L["Buy it in the Auction House list"], GREY)
    end
end

local function showRowTooltip(row)
    local entry, tip = row.entry, GameTooltip
    if not entry or type(tip) ~= "table" then
        return
    end
    tip:SetOwner(row, "ANCHOR_RIGHT")
    tip:SetText(row.label:GetText())
    TIP[tab](entry, function(text, colour)
        colour = colour or WHITE
        tip:AddLine(text, colour[1], colour[2], colour[3], true)
    end)
    tip:Show()
end

-- Whether a browse of Find's own has further pages to ask for.
local function hasMore()
    local ah = client()
    return found and type(ah.RequestMoreBrowseResults) == "function" and call(ah.HasFullBrowseResults) ~= true
end

local function endFind()
    pending = nil
    ns.AuctionPrices.Release()
end

-- The first request: green, blue and epic weapons and armour.
local function gearQuery()
    local qualities, filters = type(_G.Enum) == "table" and _G.Enum.AuctionHouseFilter, {}
    for _, name in ipairs({ "UncommonQuality", "RareQuality", "EpicQuality" }) do
        local value = type(qualities) == "table" and qualities[name]
        if value then
            filters[#filters + 1] = value
        end
    end
    return { searchString = "", sorts = {}, filters = filters,
        itemClassFilters = { { classID = WEAPON }, { classID = ARMOR } } }
end

-- VendorFlip.Find() -> sent: sends one browse request, for the click that called it: the first page of gear, then
-- further pages until the client has them all, then the first again. The price scan is held until the answer or
-- FIND_LIMIT seconds. Nothing is sent while a request is unanswered or the client's throttle is not ready; the scan
-- then pauses for BUSY_HOLD seconds, so that the next click gets through. Never raises.
function VendorFlip.Find()
    local ah = client()
    if not open or pending or type(ah.SendBrowseQuery) ~= "function" then
        return false
    end
    local ready = ah.IsThrottledMessageSystemReady
    if type(ready) == "function" and call(ready) ~= true then
        log("find not ready")
        busyUntil = clock() + BUSY_HOLD
        ns.AuctionPrices.Hold(BUSY_HOLD)
        guarded(refresh)
        return false
    end
    local more = hasMore() or false
    log(more and "find more" or "find gear")
    busyUntil = nil
    pending = { more = more, at = clock() }
    ns.AuctionPrices.Hold(FIND_LIMIT)
    local ok, err
    if more then
        ok, err = pcall(ah.RequestMoreBrowseResults)
    else
        ok, err = pcall(ah.SendBrowseQuery, gearQuery())
    end
    if not ok then
        log("find error " .. tostring(err))
        found = false
        endFind()
    end
    guarded(refresh)
    return ok
end

-- Creates the panel on parent, hidden.
local function create(parent)
    local L = ns.L
    local frame = CreateFrame("Frame", "TandemVendorFlip", parent, "BackdropTemplate")
    frame:Hide()
    frame:SetSize(WIDTH, ROWS_TOP + ROWS * ROW_HEIGHT)
    frame:SetPoint("TOPLEFT", parent, "TOPRIGHT", 4, -12)
    if type(frame.SetClampedToScreen) == "function" then
        frame:SetClampedToScreen(true)
    end
    if type(frame.SetBackdrop) == "function" then
        frame:SetBackdrop({ bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 12,
            insets = { left = 3, right = 3, top = 3, bottom = 3 } })
        frame:SetBackdropColor(0, 0, 0, 0.85)
    end
    frame.tabs = {}
    for i, t in ipairs(TABS) do
        local button = ns.AuctionIcon.Button(frame, nil, { size = BUTTON, icon = t.icon, label = L[t.label],
            note = L[t.note], onClick = function()
                tab = t.key
                guarded(refresh)
            end })
        button:SetPoint("TOPLEFT", frame, "TOPLEFT", MARGIN + (i - 1) * (BUTTON + GAP), -8)
        frame.tabs[t.key] = button
    end
    frame.title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    frame.title:SetPoint("TOPLEFT", frame, "TOPLEFT", MARGIN, -SUMMARY_TOP)
    frame.summary = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    frame.summary:SetPoint("TOPLEFT", frame.title, "TOPRIGHT", 6, -1)
    frame.summary:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -MARGIN, -SUMMARY_TOP - 1)
    frame.summary:SetJustifyH("LEFT")
    frame.rows = {}
    for i = 1, ROWS do
        local row = CreateFrame("Button", nil, frame)
        row:SetSize(WIDTH - 16, ROW_HEIGHT)
        row:SetPoint("TOPLEFT", frame, "TOPLEFT", 8, -ROWS_TOP - (i - 1) * ROW_HEIGHT)
        row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
        row.icon = ns.AuctionIcon.Icon(row, 18)
        row.icon:SetPoint("LEFT", row, "LEFT", 3, 0)
        row.profit = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.profit:SetPoint("RIGHT", row, "RIGHT", -3, 0)
        row.profit:SetJustifyH("RIGHT")
        -- Between the icon and the profit, cut off where the profit starts.
        row.label = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.label:SetPoint("LEFT", row.icon, "RIGHT", 6, 0)
        row.label:SetPoint("RIGHT", row.profit, "LEFT", -6, 0)
        row.label:SetJustifyH("LEFT")
        row.label:SetWordWrap(false)
        row:SetScript("OnClick", function(self)
            guarded(buy, self.flip)
        end)
        row:SetScript("OnEnter", showRowTooltip)
        row:SetScript("OnLeave", ns.View.HideTooltip)
        frame.rows[i] = row
    end
    return frame
end

local function addButton(on, slot, name, opts)
    opts.size = BUTTON
    local button = ns.AuctionIcon.Button(on, name, opts)
    local offset = (slot - 1) * (BUTTON + GAP)
    if on == panel then
        button:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -MARGIN - offset, -8)
    else
        button:SetPoint("TOPLEFT", on, "TOPRIGHT", GAP + offset, -8)
    end
    return button
end

-- Returns the panel, made once an AH frame is there; nil without one or with the feature off.
local function getPanel()
    local parent = _G.AuctionFrame or _G.AuctionHouseFrame
    if panel or not enabled or type(parent) ~= "table" then
        return panel
    end
    panel = create(parent)
    panel.find = addButton(panel, 1, "TandemAuctionFind", { icon = "INV_Misc_Spyglass_03",
        label = function()
            return hasMore() and ns.L["Find more"] or ns.L["Find gear"]
        end,
        note = function()
            if type(client().SendBrowseQuery) ~= "function" then
                return ns.L["Not offered by this Auction House"]
            end
            return ns.L["Each click asks for one page of green or better weapons and armour"]
        end,
        onClick = function()
            guarded(VendorFlip.Find)
        end })
    panel.scan = addButton(panel, 1, "TandemVendorFlipScan", { icon = "INV_Misc_Spyglass_02",
        label = function()
            return canScanAll() and ns.L["Scan all"] or ns.L["Scan all (wait)"]
        end,
        note = function()
            if type(_G.QueryAuctionItems) ~= "function" then
                return ns.L["Not offered by this Auction House"]
            end
            return ns.L["Reads every listing at once; the server allows it about every 15 minutes"]
        end,
        onClick = function()
            guarded(scanAll)
        end })
    return panel
end

-- VendorFlip.AddButton(slot, name|nil, opts) -> button|nil: an AuctionIcon button with opts in the panel's header,
-- slot counted from its right end (1 is the tab's own action), or beside the AH frame when there is no panel; nil
-- without an AH frame.
function VendorFlip.AddButton(slot, name, opts)
    local on = getPanel() or _G.AuctionFrame or _G.AuctionHouseFrame
    if open and panel and not panel:IsShown() then
        guarded(show)
    end
    return type(on) == "table" and addButton(on, slot, name, opts) or nil
end

local function drawRow(row, entry)
    row.entry, row.flip = entry, entry and entry.flip
    if not entry then
        row:Hide()
        return
    end
    local info = itemInfo(entry.item)
    local r, g, b = ns.View.QualityColor(number(info[3]))
    local c = type(_G.C_Item) == "table" and _G.C_Item or {}
    row.icon:SetTexture(info[10] or call(c.GetItemIconByID, entry.item) or UNKNOWN_ICON)
    ns.AuctionIcon.Dress(row.icon, r, g, b)
    row.label:SetText(entry.name or keyName(entry.item, entry.key))
    local profit = entry.profit > 0 and "+" .. ns.View.Money(entry.profit) or ns.View.Money(entry.profit)
    if not entry.complete then
        profit = entry.value == 0 and "?" or profit .. " ?"
    elseif entry.yieldUnknown then
        profit = "~" .. profit
    end
    row.profit:SetText(profit)
    if entry.thin or not entry.complete then
        r, g, b = GREY[1], GREY[2], GREY[3]
    end
    row.label:SetTextColor(r, g, b)
    local tint = (entry.thin or entry.yieldUnknown or not entry.complete) and GREY or GREEN
    row.profit:SetTextColor(tint[1], tint[2], tint[3])
    row:Show()
end

-- Redraws the panel for its tab.
function refresh()
    dirty = false
    if not panel then
        return
    end
    local L = ns.L
    for _, t in ipairs(TABS) do
        panel.tabs[t.key]:SetSelected(t.key == tab)
        if t.key == tab then
            panel.title:SetText(L[t.label])
        end
    end
    panel.find:SetShown(tab == "disenchant")
    panel.find:SetIconEnabled(not pending and type(client().SendBrowseQuery) == "function")
    panel.scan:SetShown(tab == "vendor")
    panel.scan:SetIconEnabled(canScanAll())
    local rows, summary = LIST[tab]()
    if tab == "disenchant" and pending then
        summary = L["Searching..."]
    elseif tab == "disenchant" and busyUntil then
        summary = L["The Auction House is busy: click again"]
    end
    panel.summary:SetText(summary)
    -- Without rows below it the line may wrap.
    panel.summary:SetWordWrap(#rows == 0)
    for i, row in ipairs(panel.rows) do
        drawRow(row, rows[i])
    end
    panel:SetHeight(ROWS_TOP + math.max(math.min(#rows, ROWS), 1) * ROW_HEIGHT + 8)
end

-- The panel's OnUpdate while it shows: times out a browse request, asks again for item info that did not arrive,
-- notices a Scan all that became ready and a craft list rebuilt, and redraws when due.
local function onUpdate(_, seconds)
    elapsed = elapsed + (number(seconds) or 0)
    if elapsed < REDRAW then
        return
    end
    sinceRetry, elapsed = sinceRetry + elapsed, 0
    if sinceRetry >= RETRY then
        sinceRetry = 0
        dirty = retryLoading() or dirty
    end
    if pending and clock() - pending.at >= FIND_LIMIT then
        log("find timeout")
        found, dirty = false, true
        endFind()
    end
    if busyUntil and clock() >= busyUntil then
        busyUntil, dirty = nil, true
    end
    if tab == "vendor" then
        panel.scan:SetIconEnabled(canScanAll())
    elseif tab == "craft" and ns.CraftProfit.List() ~= craftList then
        dirty = true
    end
    if dirty then
        refresh()
    end
end

-- Shows the panel, once an AH frame is there.
function show()
    if not getPanel() then
        log("no AH frame")
        return
    end
    panel:SetScript("OnUpdate", function(...)
        guarded(onUpdate, ...)
    end)
    refresh()
    panel:Show()
end

local function forget()
    flips, shown, flipsStale = {}, {}, false
    readCount, firstId, lastId, totals = 0, nil, nil, {}
    candidates, worth, asked, trusted, tries, sinceRetry = {}, {}, {}, {}, {}, 0
    pending, found, busyUntil = nil, false, nil
end

-- Brings up a panel the AH frame came too late for, the Scan next icon with it.
local function showLate()
    if open and not (panel and panel:IsShown()) then
        show()
        ns.AuctionPrices.UpdateButton()
    end
end

local function onShow()
    open = true
    forget()
    show()
    if not panel then
        call(type(_G.C_Timer) == "table" and _G.C_Timer.After or nil, 0, function()
            guarded(showLate)
        end)
    end
end

local function onClose()
    open = false
    forget()
    ns.AuctionPrices.Release()
    if panel then
        panel:Hide()
    end
end

-- Logs the list read and redraws for it.
local function redraw(kind, n)
    local best = flips[1]
    log(("%s rows %d flips %d best %s"):format(kind, n, #flips, best and (best.item .. "+" .. best.profit) or "-"))
    showLate()
    refresh()
end

local function onList()
    redraw("list", readLegacy())
end

-- Whether results is the list read before, perhaps grown: the same first result, and the same one where it ended.
local function sameList(results)
    if readCount == 0 then
        return #results == 0
    end
    return #results >= readCount and resultId(results[1]) == firstId and resultId(results[readCount]) == lastId
end

-- A list (UPDATED) or a further page of it (ADDED, its results in added). It answers Find's request, or is the
-- player's own browsing, whose new list starts Find over. The same list again does not: a client may fire UPDATED twice
-- for one search, or for a further page, which then answers the request when the list grew.
local function onBrowse(fresh, added)
    if type(added) == "table" and #added > 0 and resultId(added[#added]) == lastId then
        -- UPDATED brought this page already.
        added = {}
    end
    local results = added
    if fresh or type(added) ~= "table" then
        results = call(client().GetBrowseResults)
        results = type(results) == "table" and results or {}
    end
    local same = not fresh or sameList(results)
    local answered = pending and (not pending.more and fresh or pending.more and same
        and (not fresh or #results > readCount))
    if answered then
        log("find answered")
        found = true
        endFind()
    elseif not same then
        found = false
        if pending then
            endFind()
        end
    end
    local first, last = 1, #results
    if fresh then
        -- Read whole: a repeated search may have new prices.
        shown, totals, firstId = {}, {}, nil
    elseif results == added then
        last = readCount + #added
    else
        first = readCount + 1
    end
    firstId = firstId or resultId(results[1])
    if #results > 0 then
        lastId = resultId(results[#results])
    end
    readCount = last
    reprice(addResults(results, first))
    valueShown()
    redraw("browse", #shown)
end

-- An item's info arrived, or failed to: its rows are valued again at the next redraw, given up or not.
local function onItemInfo(item, ok)
    item = number(item)
    if item and (worth[item] == LOADING or tries[item] and not worth[item]) then
        worth[item] = nil
        if ok == false then
            worth[item] = false
        end
    end
    flipsStale, dirty = #shown > 0, true
end

-- A price was saved: the gear that yields item is valued again at the next redraw.
local function onPrice(item)
    if open then
        reprice({ [item] = true })
        dirty = true
    end
end

-- VendorFlip.List() -> the flips found in the shown list, most profit first (the table itself).
function VendorFlip.List()
    return flips
end

-- Takes VendorFlip.EVENTS from Tandem's frame once OnLogin registered them, and GET_ITEM_INFO_RECEIVED; never raises.
function VendorFlip.OnEvent(event, ...)
    if not enabled then
        return
    end
    local arg, ok = ...
    guarded(function()
        if event == "AUCTION_HOUSE_SHOW" then
            onShow()
        elseif event == "AUCTION_HOUSE_CLOSED" then
            onClose()
        elseif not open then
            return
        elseif event == "AUCTION_ITEM_LIST_UPDATE" then
            onList()
        elseif event == "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED" then
            onBrowse(true)
        elseif event == "AUCTION_HOUSE_BROWSE_RESULTS_ADDED" then
            onBrowse(false, arg)
        elseif event == "AUCTION_HOUSE_BROWSE_FAILURE" and pending then
            log("find failed")
            found = false
            endFind()
            refresh()
        elseif event == "GET_ITEM_INFO_RECEIVED" or event == "ITEM_KEY_ITEM_INFO_RECEIVED" then
            onItemInfo(arg, ok)
        end
    end)
end

-- PLAYER_LOGIN: registers VendorFlip.EVENTS on frame (Tandem's) when the AH feature's client parts are there.
function VendorFlip.OnLogin(frame)
    if enabled or not ns.Check.Ready("Auction prices") then
        return enabled
    end
    enabled = true
    for _, event in ipairs(VendorFlip.EVENTS) do
        ns.Store.RegisterEvent(frame, event)
    end
    return true
end

ns.AuctionPrices.Listen(onPrice)
