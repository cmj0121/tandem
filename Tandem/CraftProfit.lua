local _, ns = ...

-- Craft profit (craft icons D3, D5): what a cached recipe costs to make, its reagents bought at the lowest current
-- auction or vendor price, and the known recipes whose item sells for more than that after the auction house's 5% cut,
-- those of a profession the character does not have (Crafts.KnownProfessions) left out.
-- Vendor prices are read from every merchant the player opens, unlimited stock sold for money only, and saved; until
-- one is seen the seed in VendorItems counts. A price seen may carry a reputation discount: the last one seen is kept.
local CraftProfit = {}
ns.CraftProfit = CraftProfit

local call, Safe = ns.Store.Call, ns.Store.Safe

local KEEP = 0.95
-- List() is rebuilt after a price or the known professions change, or once it is MAX_AGE seconds old: recipes and price
-- medians change unheard.
local MAX_AGE = 10
CraftProfit.EVENTS = { "MERCHANT_SHOW", "MERCHANT_UPDATE" }

-- The last list, when it was built (GetTime), its known professions and whether they hid every recipe; the list is nil
-- once a price changed.
local cached, cachedAt, cachedKnown, cachedHidden

-- CraftProfit.VendorPrice(item) -> copper|nil: what a vendor charges for one, as last seen at a merchant, else the
-- seed's price.
function CraftProfit.VendorPrice(item)
    return ns.Store.VendorPrice(item) or ns.VendorItems[item]
end

-- Returns what one of item costs to buy now, the lower of the saved lowest auction price and the vendor's (nil when
-- neither is known), and whether the auction house has one priced; prices memoises both by item id.
local function buyPrice(item, prices)
    local p = prices[item]
    if p == nil then
        local rec = ns.AuctionPrices.Price(item)
        local auction = type(rec) == "table" and type(rec.price) == "number" and rec.price or nil
        local vendor = CraftProfit.VendorPrice(item)
        p = { price = auction and vendor and math.min(auction, vendor) or auction or vendor, auction = auction ~= nil }
        prices[item] = p
    end
    return p.price, p.auction
end

local function cost(recipe, prices)
    local sum, complete, priced = 0, true, 0
    for _, reagent in ipairs(recipe.reagents) do
        local best, auction = buyPrice(reagent.item, prices)
        for _, alt in ipairs(reagent.alts or {}) do
            local p, a = buyPrice(alt, prices)
            if p ~= nil and (best == nil or p < best) then
                best = p
            end
            auction = auction or a
        end
        if best == nil then
            complete = false
        else
            sum = sum + best * reagent.count
        end
        priced = priced + (auction and 1 or 0)
    end
    local y = recipe.yield
    local perCraft = y ~= nil and y.min ~= y.max
    local per = (y == nil or perCraft) and 1 or y.min
    return { cost = math.ceil(sum / per), complete = complete, priced = priced, perCraft = perCraft,
        yieldUnknown = y == nil }
end

-- CraftProfit.Cost(recipe) -> { cost, complete, priced, perCraft, yieldUnknown }: cost is per item made (per craft
-- when its yield varies; an unknown yield counts as 1), each reagent slot at the lowest price of its item and alts, at
-- the auction house now or at a vendor; complete is false when a slot has no price, cost then the known sum; priced
-- is the number of slots the auction house has a price for.
function CraftProfit.Cost(recipe)
    return cost(recipe, {})
end

-- CraftProfit.Cheaper(a, b) ranks cost a over b: a complete cost first, then per item before per craft, then the
-- lower cost.
function CraftProfit.Cheaper(a, b)
    if a.complete ~= b.complete then
        return a.complete
    end
    if a.perCraft ~= b.perCraft then
        return not a.perCraft
    end
    return a.cost < b.cost
end

-- Complete rows first, then the higher profit, then the lower item id.
local function better(a, b)
    if a.complete ~= b.complete then
        return a.complete
    end
    if a.profit ~= b.profit then
        return a.profit > b.profit
    end
    return a.item < b.item
end

-- Returns the rows, and whether every recipe was hidden as of a profession not in known (nil hides nothing).
local function build(known)
    local rows, prices = {}, {}
    local shown, hidden = false, false
    for _, item in ipairs(ns.Crafts.PriceItems()) do
        local best, made
        for _, r in ipairs(ns.Crafts.RecipesMaking(item)) do
            if known and r.profession and not known[r.profession] then
                hidden = true
            else
                shown = true
                local c = cost(r, prices)
                if not c.perCraft and (c.complete or c.cost > 0) and (not best or CraftProfit.Cheaper(c, best)) then
                    best, made = c, r
                end
            end
        end
        local price, thin
        if best then
            price, thin = ns.AuctionPrices.Trusted(item)
        end
        if price then
            local sale = math.floor(KEEP * price)
            if sale > best.cost then
                rows[#rows + 1] = { item = item, recipe = made.recipe, name = made.name, profession = made.profession,
                    cost = best.cost, sale = sale, profit = sale - best.cost, thin = thin, complete = best.complete,
                    yieldUnknown = best.yieldUnknown }
            end
        end
    end
    table.sort(rows, better)
    return rows, hidden and not shown
end

-- CraftProfit.List() -> { { item, recipe, name, profession, cost, sale, profit, thin, complete, yieldUnknown }, ... },
-- hidden: one row per item a cached recipe makes, by its cheapest recipe, that sells for more than it costs; sale is
-- AuctionPrices.Trusted after the cut, thin as it says, yieldUnknown as Cost says. Best profit first; below them the
-- incomplete rows, a reagent of theirs unpriced, so their cost is a lower bound and their profit an upper one. Recipes
-- with a varying yield or no priced reagent, items without a sale price and the recipes of a profession the character
-- does not have are left out; hidden is true when that last rule left out every recipe. The same table is returned
-- until it is rebuilt: do not change it. Never raises.
function CraftProfit.List()
    local now = tonumber((call(_G.GetTime)))
    local known = ns.Crafts.KnownProfessions()
    if cached and now and now - cachedAt < MAX_AGE and known == cachedKnown then
        return cached, cachedHidden
    end
    local ok, rows, hidden = pcall(build, known)
    if not ok then
        return {}
    end
    cached, cachedAt, cachedKnown, cachedHidden = now and rows or nil, now, known, hidden
    return rows, hidden
end

local function forget()
    cached = nil
end

-- Returns the extended cost flag, true when the client marks it secret: the slot may then cost more than money.
local function extendedCost(flag)
    if type(_G.issecretvalue) == "function" and _G.issecretvalue(flag) then
        return true
    end
    return flag
end

-- The merchant's slot as price, stack quantity, stock (-1 unlimited) and extended cost, through C_MerchantFrame or the
-- old global.
local function merchantSlot(index)
    local c = type(_G.C_MerchantFrame) == "table" and _G.C_MerchantFrame or {}
    if type(c.GetItemInfo) == "function" then
        local info = call(c.GetItemInfo, index)
        if type(info) == "table" then
            return Safe(info.price), Safe(info.stackCount), Safe(info.numAvailable),
                extendedCost(info.hasExtendedCost)
        end
        return
    end
    -- Not through call, which would turn a secret flag into nil.
    local ok, _, _, price, quantity, stock, _, _, extended = pcall(_G.GetMerchantItemInfo, index)
    if ok then
        return Safe(price), Safe(quantity), Safe(stock), extendedCost(extended)
    end
end

local function merchantItem(index)
    local item = call(_G.GetMerchantItemID, index)
    if type(item) == "number" then
        return item
    end
    local link = call(_G.GetMerchantItemLink, index)
    return type(link) == "string" and tonumber(link:match("item:(%d+)")) or nil
end

local function readMerchant()
    for index = 1, tonumber((call(_G.GetMerchantNumItems))) or 0 do
        local price, quantity, stock, extended = merchantSlot(index)
        if type(price) == "number" and price > 0 and type(quantity) == "number" and quantity > 0 and stock == -1
            and not extended and ns.Store.SetVendorPrice(merchantItem(index), math.ceil(price / quantity)) then
            forget()
        end
    end
end

-- Takes CraftProfit.EVENTS from Tandem's frame: a merchant opened or changed its list. Never raises.
function CraftProfit.OnEvent(event)
    if event == "MERCHANT_SHOW" or event == "MERCHANT_UPDATE" then
        pcall(readMerchant)
    end
end

-- PLAYER_LOGIN: registers CraftProfit.EVENTS on frame (Tandem's), skipping any the client rejects.
function CraftProfit.OnLogin(frame)
    for _, event in ipairs(CraftProfit.EVENTS) do
        ns.Store.RegisterEvent(frame, event)
    end
end

ns.AuctionPrices.Listen(forget)
