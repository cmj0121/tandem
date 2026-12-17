local _, ns = ...

-- Vendor flip: while the Auction House is open, every list the client shows (the player's browsing, Tandem's price
-- scan, or a full "Scan all" when the server allows one) is read for listings whose buyout is below what a vendor pays
-- for the whole stack (GetItemInfo's sell price × count). A panel beside the AH frame lists the best ROWS of them,
-- most profit first; a click on a row buys it at its buyout (a hardware click, as PlaceAuctionBid needs) after checking
-- the row still holds the same listing. With only C_AuctionHouse the browse results' lowest unit price is compared
-- and listed, without buying, and each browse result's lowest unit price is added to the price history. Every step
-- goes to TandemDebug.auction as "flip: ...", the recorder on or off.
local VendorFlip = {}
ns.VendorFlip = VendorFlip

local ROWS, ROW_HEIGHT, WIDTH, LOG_MAX = 12, 20, 280, 400
VendorFlip.ROWS = ROWS

VendorFlip.EVENTS = { "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED", "AUCTION_ITEM_LIST_UPDATE",
    "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED" }

local call, Safe = ns.Store.Call, ns.Store.Safe

local enabled, open = false, false
-- The flips found in the shown list, most profit first; panel and its widgets.
local flips = {}
local panel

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

-- The vendor's price for one of item, or nil while unknown (the item request is sent so a later list reads it).
local function sellPrice(item)
    local price = number(select(11, call(_G.GetItemInfo, item)))
    if not price then
        call(type(_G.C_Item) == "table" and _G.C_Item.RequestLoadItemDataByID or nil, item)
    end
    return price
end

local function itemName(item, fallback)
    if type(fallback) == "string" and fallback ~= "" then
        return fallback
    end
    local name = call(_G.GetItemInfo, item)
    return type(name) == "string" and name ~= "" and name or ("#" .. tostring(item))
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

-- Reads the legacy "list" rows into flips.
local function readLegacy()
    local n = number((call(_G.GetNumAuctionItems, "list"))) or 0
    local out = {}
    for i = 1, n do
        local row = { call(_G.GetAuctionItemInfo, "list", i) }
        local item = number(row[17])
        local profit, vendor = VendorFlip.Flip(item, row[3], row[10])
        if profit then
            out[#out + 1] = { index = i, item = item, name = itemName(item, row[1]), count = number(row[3]),
                buyout = number(row[10]), vendor = vendor, profit = profit, icon = row[2] }
        end
    end
    table.sort(out, byProfit)
    return out, n
end

-- Reads C_AuctionHouse's browse results (lowest unit price per item) into flips; these cannot be bought from here.
local function readModern()
    local ah = type(_G.C_AuctionHouse) == "table" and _G.C_AuctionHouse or {}
    local results = call(ah.GetBrowseResults)
    local out, n = {}, 0
    if type(results) ~= "table" then
        return out, n
    end
    for _, r in ipairs(results) do
        n = n + 1
        local key = type(r) == "table" and r.itemKey
        local item = type(key) == "table" and number(key.itemID)
        local low = type(r) == "table" and number(r.minPrice)
        if item and low and low > 0 then
            ns.AuctionPrices.Record(item, low, number(r.totalQuantity) or 0)
        end
        local profit, vendor = VendorFlip.Flip(item, 1, type(r) == "table" and r.minPrice)
        if profit then
            out[#out + 1] = { item = item, name = itemName(item), count = 1, buyout = number(r.minPrice),
                vendor = vendor, profit = profit, listed = number(r.totalQuantity) }
        end
    end
    table.sort(out, byProfit)
    return out, n
end

local refresh

-- Buys flip f at its buyout when list row f.index still holds it, else rereads the list.
local function buy(f)
    if not f or not f.index then
        return
    end
    local row = { call(_G.GetAuctionItemInfo, "list", f.index) }
    if number(row[17]) ~= f.item or number(row[3]) ~= f.count or number(row[10]) ~= f.buyout then
        log(("stale %d row %d"):format(f.item, f.index))
        flips = readLegacy()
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

local function showRowTooltip(row)
    local f, tip = row.flip, GameTooltip
    if not f or type(tip) ~= "table" then
        return
    end
    local L, money = ns.L, ns.View.Money
    tip:SetOwner(row, "ANCHOR_RIGHT")
    tip:SetText(("%s ×%d"):format(f.name, f.count))
    tip:AddLine(L["Buyout %s, vendor pays %s"]:format(money(f.buyout), money(f.vendor)), 1, 1, 1)
    tip:AddLine(L["Profit %s"]:format(money(f.profit)), 0.1, 1, 0.1)
    if not f.index then
        tip:AddLine(L["Buy it in the Auction House list"], 0.7, 0.7, 0.7)
    end
    tip:Show()
end

local function create(parent)
    local L = ns.L
    panel = CreateFrame("Frame", "TandemVendorFlip", parent, "BackdropTemplate")
    panel:SetSize(WIDTH, 60 + ROWS * ROW_HEIGHT)
    panel:SetPoint("TOPLEFT", parent, "TOPRIGHT", 4, -12)
    if type(panel.SetBackdrop) == "function" then
        panel:SetBackdrop({ bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 12,
            insets = { left = 3, right = 3, top = 3, bottom = 3 } })
        panel:SetBackdropColor(0, 0, 0, 0.85)
    end
    panel.title = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    panel.title:SetPoint("TOPLEFT", panel, "TOPLEFT", 10, -10)
    panel.title:SetText(L["Vendor flip"])
    panel.scan = CreateFrame("Button", "TandemVendorFlipScan", panel, "UIPanelButtonTemplate")
    panel.scan:SetSize(100, 20)
    panel.scan:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -8, -6)
    panel.scan:SetScript("OnClick", function()
        guarded(scanAll)
    end)
    panel.summary = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    panel.summary:SetPoint("TOPLEFT", panel, "TOPLEFT", 10, -32)
    panel.rows = {}
    for i = 1, ROWS do
        local row = CreateFrame("Button", nil, panel)
        row:SetSize(WIDTH - 16, ROW_HEIGHT)
        row:SetPoint("TOPLEFT", panel, "TOPLEFT", 8, -48 - (i - 1) * ROW_HEIGHT)
        row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
        row.label = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.label:SetPoint("LEFT", row, "LEFT", 2, 0)
        row.profit = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.profit:SetPoint("RIGHT", row, "RIGHT", -2, 0)
        row:SetScript("OnClick", function(self)
            guarded(buy, self.flip)
        end)
        row:SetScript("OnEnter", showRowTooltip)
        row:SetScript("OnLeave", ns.View.HideTooltip)
        panel.rows[i] = row
    end
end

-- Redraws the panel from flips.
function refresh()
    if not panel then
        return
    end
    local L, money = ns.L, ns.View.Money
    panel.scan:SetText(canScanAll() and L["Scan all"] or L["Scan all (wait)"])
    local total = 0
    for _, f in ipairs(flips) do
        total = total + f.profit
    end
    panel.summary:SetText(#flips > 0 and L["%d to flip, +%s"]:format(#flips, money(total))
        or L["No flips in this list"])
    for i, row in ipairs(panel.rows) do
        local f = flips[i]
        row.flip = f
        if f then
            row.label:SetText(("%s ×%d"):format(f.name, f.count))
            row.profit:SetText("+" .. money(f.profit))
            row:Show()
        else
            row:Hide()
        end
    end
end

local function onShow()
    open = true
    flips = {}
    local parent = _G.AuctionFrame or _G.AuctionHouseFrame
    if type(parent) ~= "table" then
        log("no AH frame")
        return
    end
    if not panel then
        create(parent)
    end
    refresh()
    panel:Show()
end

local function onClose()
    open = false
    flips = {}
    if panel then
        panel:Hide()
    end
end

local function onList(read, kind)
    local n
    flips, n = read()
    local best = flips[1]
    log(("%s rows %d flips %d best %s"):format(kind, n, #flips, best and (best.item .. "+" .. best.profit) or "-"))
    refresh()
end

-- VendorFlip.List() -> the flips found in the shown list, most profit first (the table itself).
function VendorFlip.List()
    return flips
end

-- Takes VendorFlip.EVENTS from Tandem's frame once OnLogin registered them; never raises.
function VendorFlip.OnEvent(event)
    if not enabled then
        return
    end
    guarded(function()
        if event == "AUCTION_HOUSE_SHOW" then
            onShow()
        elseif event == "AUCTION_HOUSE_CLOSED" then
            onClose()
        elseif open and event == "AUCTION_ITEM_LIST_UPDATE" then
            onList(readLegacy, "list")
        elseif open and event == "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED" then
            onList(readModern, "browse")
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
