local _, ns = ...

-- Auction prices (auction D1, D2, D4): opening the Auction House queues every item of the cached craft recipes
-- (outputs, reagents and their alts) and every disenchant material whose saved price is missing or FRESH seconds old,
-- oldest first, and asks the AH for one item at a time as its throttle allows, from a TICK ticker. The API is chosen
-- at each open: the legacy QueryAuctionItems list, or C_AuctionHouse's item search; with neither nothing is scanned. A
-- result saves, per realm (GetRealmName, "?" when unreadable), the lowest and second-lowest buyout per unit among at
-- most PER_ITEM_ROWS rows, the listings seen and the time. A timer query with no result within TIMEOUT marks the timer
-- path dead for the visit and shows a "Scan next" icon, the items left on it, each click sending the next query. Hold
-- pauses all sending for the panel's own browse, and a query it overlapped never kills the timer path. Closing the AH
-- stops the scan; the next open resumes from the saved ages. Reads and queries only: nothing is bid on, bought or
-- posted. Every step (api, path, sends, results, timeouts, done, blocked actions naming Tandem) is recorded
-- to TandemDebug.auction (the last LOG_MAX lines) whether the debug recorder is on or off.
local AuctionPrices = {}
ns.AuctionPrices = AuctionPrices

local FRESH, TICK, TIMEOUT, PER_ITEM_ROWS, LOG_MAX, NAME_WAIT = 3600, 0.5, 5, 50, 400, 10
-- The days of history the tooltip's median covers.
local HISTORY_WINDOW = 7
-- A trusted price is thin with fewer listings than this, or read longer ago than this many seconds.
local THIN_LISTINGS, THIN_AGE = 3, 86400
AuctionPrices.HISTORY_WINDOW = HISTORY_WINDOW
AuctionPrices.FRESH, AuctionPrices.TICK, AuctionPrices.TIMEOUT = FRESH, TICK, TIMEOUT
AuctionPrices.PER_ITEM_ROWS, AuctionPrices.LOG_MAX, AuctionPrices.NAME_WAIT = PER_ITEM_ROWS, LOG_MAX, NAME_WAIT

AuctionPrices.EVENTS = { "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED", "AUCTION_ITEM_LIST_UPDATE",
    "ITEM_SEARCH_RESULTS_UPDATED", "COMMODITY_SEARCH_RESULTS_UPDATED", "ADDON_ACTION_BLOCKED",
    "ADDON_ACTION_FORBIDDEN" }

local call, Safe = ns.Store.Call, ns.Store.Safe
local floor = math.floor

local enabled = false
local noneLogged = false
-- This visit's backend, queue of item ids, waited query { item, sentAt, path }, ticker and results.
local backend, queue, waiting, ticker, timerDead, scanned
-- When each nameless item was first passed over this visit.
local nameless = {}
-- While held: since when, and until when at the latest.
local heldAt, heldUntil
local button
local listeners = {}

local function log(what)
    ns.Debug.Record("auction", "auction: " .. what, LOG_MAX)
end

-- Calls fn(...) under pcall, logging "error <err>" when it raises: the ticker, the button and events never raise.
local function guarded(fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok then
        log("error " .. tostring(err))
    end
end

local function realm()
    local name = call(_G.GetRealmName)
    return type(name) == "string" and name ~= "" and name or "?"
end

local function clock()
    return tonumber((call(_G.GetTime))) or 0
end

local function itemName(item)
    local name = call(type(_G.C_Item) == "table" and _G.C_Item.GetItemNameByID or nil, item)
    if type(name) ~= "string" or name == "" then
        name = call(_G.GetItemInfo, item)
    end
    return type(name) == "string" and name ~= "" and name or nil
end

-- Adds floor(buyout / count) to units when the row is a real listing.
local function addUnit(units, buyout, count)
    buyout, count = tonumber(Safe(buyout)), tonumber(Safe(count))
    if buyout and count and buyout > 0 and count > 0 then
        units[#units + 1] = floor(buyout / count)
    end
end

local legacy = { name = "legacy", needsName = true }

function legacy.ready()
    return call(_G.CanSendAuctionQuery) == true
end

function legacy.send(_, name)
    call(_G.SortAuctionClearSort, "list")
    call(_G.SortAuctionItems, "list", "buyout")
    call(_G.QueryAuctionItems, name, nil, nil, 0, nil, nil, false, true)
end

-- The units of the waited item's rows on AUCTION_ITEM_LIST_UPDATE and the rows read; nil for another event or a list
-- of other items only (the player's own browsing). An empty list is "none listed".
function legacy.result(event, item)
    if event ~= "AUCTION_ITEM_LIST_UPDATE" then
        return nil
    end
    local n = math.min(tonumber((call(_G.GetNumAuctionItems, "list"))) or 0, PER_ITEM_ROWS)
    local units, mine = {}, false
    for i = 1, n do
        local row = { call(_G.GetAuctionItemInfo, "list", i) }
        if row[17] == item then
            mine = true
            addUnit(units, row[10], row[3])
        end
    end
    if n > 0 and not mine then
        return nil
    end
    return units, n
end

local modern = { name = "modern" }

local function ah()
    return type(_G.C_AuctionHouse) == "table" and _G.C_AuctionHouse or {}
end

function modern.ready()
    local ready = ah().IsThrottledMessageSystemReady
    return type(ready) ~= "function" or call(ready) == true
end

function modern.send(item)
    local key = call(ah().MakeItemKey, item)
    call(ah().SendSearchQuery, key, { { sortOrder = 0, reverseSort = false } }, true)
end

-- The units of the waited item's commodity or item search results and the rows read, or nil for another event or item.
function modern.result(event, item, arg)
    local units = {}
    if event == "COMMODITY_SEARCH_RESULTS_UPDATED" and Safe(arg) == item then
        local n = math.min(tonumber((call(ah().GetNumCommoditySearchResults, item))) or 0, PER_ITEM_ROWS)
        for i = 1, n do
            local r = call(ah().GetCommoditySearchResultInfo, item, i)
            local quantity = type(r) == "table" and tonumber(Safe(r.quantity))
            if quantity and quantity > 0 then
                addUnit(units, r.unitPrice, 1)
            end
        end
        return units, n
    elseif event == "ITEM_SEARCH_RESULTS_UPDATED" and type(arg) == "table" and Safe(arg.itemID) == item then
        local n = math.min(tonumber((call(ah().GetNumItemSearchResults, arg))) or 0, PER_ITEM_ROWS)
        for i = 1, n do
            local r = call(ah().GetItemSearchResultInfo, arg, i)
            if type(r) == "table" then
                addUnit(units, r.buyoutAmount, r.quantity)
            end
        end
        return units, n
    end
    return nil
end

local function detect()
    if type(_G.QueryAuctionItems) == "function" then
        return legacy
    elseif type(ah().SendSearchQuery) == "function" then
        return modern
    end
end

-- AuctionPrices.Price(item) -> { price|nil, second|nil, count, at } | nil: the current realm's saved record (a copy);
-- price nil with count 0 means scanned with none listed. Never raises.
function AuctionPrices.Price(item)
    local ok, record = pcall(ns.Store.Price, realm(), Safe(item))
    return ok and record or nil
end

-- AuctionPrices.Record(item, price, count): adds a history sample (lowest unit price, listings seen) at time() for
-- the current realm; false when it was not saved. Never raises.
function AuctionPrices.Record(item, price, count)
    local at = tonumber((call(_G.time)))
    local ok, saved = pcall(ns.Store.AddSample, realm(), Safe(item), { at = at and floor(at), price = Safe(price),
        count = Safe(count) or 0 })
    return ok and saved == true
end

-- AuctionPrices.History(item, now) -> { median, low, high, n } | nil: the current realm's samples of the last
-- HISTORY_WINDOW days before now (a time()), nil with fewer than two. Never raises.
function AuctionPrices.History(item, now)
    local ok, list = pcall(ns.Store.History, realm(), Safe(item))
    if not ok or type(now) ~= "number" then
        return nil
    end
    local prices = {}
    for _, sample in ipairs(list) do
        if now - sample.at <= HISTORY_WINDOW * 86400 then
            prices[#prices + 1] = sample.price
        end
    end
    if #prices < 2 then
        return nil
    end
    table.sort(prices)
    local n, mid = #prices, floor((#prices + 1) / 2)
    local median = n % 2 == 1 and prices[mid] or floor((prices[mid] + prices[mid + 1]) / 2)
    return { median = median, low = prices[1], high = prices[n], n = n }
end

-- AuctionPrices.Trusted(item) -> price|nil, thin: the unit price to expect when selling item, the lower of its saved
-- lowest price and its median of the last HISTORY_WINDOW days, or the one that is known; thin when it rests on fewer
-- than THIN_LISTINGS listings or was read over THIN_AGE seconds ago. Never raises.
function AuctionPrices.Trusted(item)
    local now = tonumber((call(_G.time)))
    local record = AuctionPrices.Price(item) or { count = 0 }
    local history = AuctionPrices.History(item, now)
    local price = record.price
    if history and (not price or history.median < price) then
        price = history.median
    end
    return price, record.count < THIN_LISTINGS or not now or now - record.at > THIN_AGE
end

-- AuctionPrices.Listen(fn): calls fn(item) after each price a scan result saves; an error in fn is logged.
function AuctionPrices.Listen(fn)
    listeners[#listeners + 1] = fn
end

-- AuctionPrices.Items() -> { itemID, ... }: the craft recipes' items and the disenchant materials, distinct, lowest
-- first.
function AuctionPrices.Items()
    local seen, out = {}, {}
    for _, list in ipairs({ ns.Crafts.PriceItems(), ns.Disenchant.Materials() }) do
        for _, item in ipairs(list) do
            if not seen[item] then
                seen[item] = true
                out[#out + 1] = item
            end
        end
    end
    table.sort(out)
    return out
end

-- AuctionPrices.Queue(now) -> { itemID, ... }: the items with no record or one FRESH seconds old at now (a time()),
-- unpriced first, then oldest, then lowest id.
function AuctionPrices.Queue(now)
    local here, ages, out = realm(), {}, {}
    for _, item in ipairs(AuctionPrices.Items()) do
        local record = ns.Store.Price(here, item)
        if not record or now - record.at >= FRESH then
            ages[item] = record and record.at or -1
            out[#out + 1] = item
        end
    end
    table.sort(out, function(a, b)
        if ages[a] ~= ages[b] then
            return ages[a] < ages[b]
        end
        return a < b
    end)
    return out
end

-- The queries left this visit: the queue and the waited one.
local function left()
    return #(queue or {}) + (waiting and 1 or 0)
end

local function stopTicker()
    if ticker then
        call(ticker.Cancel, ticker)
        ticker = nil
    end
end

-- Ends the hold as of at: the waited query's timeout gets the held time back, and the query is marked, as the browse
-- may have cost it its answer.
local function unhold(at)
    if waiting then
        waiting.sentAt = waiting.sentAt + math.max(0, at - math.max(heldAt, waiting.sentAt))
        waiting.held = true
    end
    heldAt, heldUntil = nil, nil
end

local function held()
    if heldUntil and clock() >= heldUntil then
        unhold(heldUntil)
    end
    return heldUntil ~= nil
end

-- AuctionPrices.Hold(seconds): the scan sends nothing, from its timer or a click, and the waited query's timeout does
-- not run, until AuctionPrices.Release or for seconds at most. Holding again moves the end.
function AuctionPrices.Hold(seconds)
    if not held() then
        heldAt = clock()
    end
    heldUntil = clock() + seconds
end

-- AuctionPrices.Release(): ends a hold; nothing without one.
function AuctionPrices.Release()
    if held() then
        unhold(clock())
    end
end

local sendNext

local function onClick()
    if not backend or held() then
        return
    end
    if waiting and clock() - waiting.sentAt >= TIMEOUT then
        log("timeout " .. waiting.item)
        table.insert(queue, 1, waiting.item)
        waiting = nil
    end
    if not waiting and backend.ready() then
        sendNext("click")
    end
end

local function updateButton()
    local show = backend and timerDead and left() > 0 or false
    if show and not button then
        local parent = _G.AuctionFrame or _G.AuctionHouseFrame
        if type(parent) ~= "table" then
            return
        end
        button = ns.VendorFlip.AddButton(2, "TandemAuctionScanButton", {
            icon = "INV_Misc_PocketWatch_01",
            label = function()
                return ns.L["Scan next (%d)"]:format(left())
            end,
            note = ns.L["Each click reads the price of the next recipe item or disenchant material"],
            onClick = function()
                guarded(onClick)
            end,
        })
    end
    if button then
        button:SetCountText(tostring(left()))
        button:SetShown(show)
    end
end

-- AuctionPrices.UpdateButton(): shows the Scan next icon when it is due, for an AH frame that appeared late. Never
-- raises.
function AuctionPrices.UpdateButton()
    guarded(updateButton)
end

local function finish()
    log(("done %d items"):format(scanned))
    stopTicker()
    queue = {}
    updateButton()
end

local function requestItem(item)
    call(type(_G.C_Item) == "table" and _G.C_Item.RequestLoadItemDataByID or nil, item)
end

-- Sends the first queued item whose name is loaded over path ("timer" or "click"): on Forever's C_AuctionHouse a
-- search for an item the client has not cached never answers, so every API waits for the name. A nameless item stays
-- queued, requested again, until NAME_WAIT seconds after it was first passed over, then is dropped this visit.
function sendNext(path)
    for i, item in ipairs(queue) do
        local name = itemName(item)
        if name then
            table.remove(queue, i)
            waiting = { item = item, sentAt = clock(), path = path }
            log(("send %d %s %s"):format(item, name, path))
            backend.send(item, name)
            updateButton()
            return
        end
    end
    local now, kept = clock(), {}
    for _, item in ipairs(queue) do
        nameless[item] = nameless[item] or now
        if now - nameless[item] >= NAME_WAIT then
            log("no name " .. item)
        else
            requestItem(item)
            kept[#kept + 1] = item
        end
    end
    queue = kept
    if #queue == 0 then
        finish()
    else
        updateButton()
    end
end

local function killTimer()
    stopTicker()
    if not timerDead then
        timerDead = true
        log("path click")
    end
    updateButton()
end

local function tick()
    if held() then
        return
    end
    if waiting then
        if clock() - waiting.sentAt >= TIMEOUT then
            local overlapped = waiting.held
            log("timeout " .. waiting.item .. (overlapped and " held" or ""))
            table.insert(queue, 1, waiting.item)
            waiting = nil
            if not overlapped then
                killTimer()
            end
        end
    elseif backend.ready() then
        sendNext("timer")
    end
end

local function onShow()
    stopTicker()
    heldAt, heldUntil = nil, nil
    backend, waiting, timerDead, scanned = detect(), nil, false, 0
    queue = {}
    if not backend then
        if not noneLogged then
            noneLogged = true
            log("api none")
        end
        updateButton()
        return
    end
    log("api " .. backend.name)
    queue, nameless = AuctionPrices.Queue(tonumber((call(_G.time))) or 0), {}
    -- Ask for every queued item now, so its name has loaded by its turn.
    for _, item in ipairs(queue) do
        if not itemName(item) then
            requestItem(item)
        end
    end
    if #queue == 0 then
        finish()
        return
    end
    local ok, t = pcall(_G.C_Timer.NewTicker, TICK, function()
        guarded(tick)
    end)
    if ok and t then
        ticker = t
        log("path timer")
        updateButton()
    else
        killTimer()
    end
end

local function onClose()
    stopTicker()
    backend, queue, waiting, heldAt, heldUntil = nil, nil, nil, nil, nil
    if button then
        button:Hide()
    end
end

local function onResult(event, arg)
    local units, n = backend.result(event, waiting.item, arg)
    if not units then
        return
    end
    local item = waiting.item
    waiting = nil
    table.sort(units)
    local at = tonumber((call(_G.time)))
    if ns.Store.SetPrice(realm(), item, { price = units[1], second = units[2], count = #units,
        at = at and floor(at) }) then
        scanned = scanned + 1
        if units[1] then
            AuctionPrices.Record(item, units[1], #units)
        end
        log(("result %d rows %d price %s"):format(item, n, tostring(units[1])))
        for _, fn in ipairs(listeners) do
            guarded(fn, item)
        end
    else
        log(("save failed %d rows %d price %s"):format(item, n, tostring(units[1])))
    end
    if #queue == 0 then
        finish()
    else
        updateButton()
    end
end

-- Takes AuctionPrices.EVENTS from Tandem's frame once OnLogin registered them; never raises.
function AuctionPrices.OnEvent(event, ...)
    if not enabled then
        return
    end
    local args = { ... }
    guarded(function()
        if event == "AUCTION_HOUSE_SHOW" then
            onShow()
        elseif event == "AUCTION_HOUSE_CLOSED" then
            onClose()
        elseif event == "ADDON_ACTION_BLOCKED" or event == "ADDON_ACTION_FORBIDDEN" then
            if args[1] == ns.name then
                log(("blocked %s %s %s"):format(event, tostring(args[1]), tostring(args[2])))
            end
        elseif backend and waiting then
            onResult(event, args[1])
        end
    end)
end

-- PLAYER_LOGIN: registers AuctionPrices.EVENTS on frame (Tandem's) when the feature's client parts are there; true
-- when it did.
function AuctionPrices.OnLogin(frame)
    if enabled or not ns.Check.Ready("Auction prices") then
        return enabled
    end
    enabled = true
    for _, event in ipairs(AuctionPrices.EVENTS) do
        ns.Store.RegisterEvent(frame, event)
    end
    return true
end
