local _, ns = ...

-- Adds lines to item tooltips out of combat: one when the item beats what the player wears (from live item data); for
-- each profession, the most makeable learned recipes that use it as a reagent with the bag counts; and the saved
-- auction prices: for an item a cached recipe makes, its sale price, the cheapest recipe's craft cost per item and the
-- net after the auction house's 5% cut, or for any other priced item its unit price, each with listings and age; and
-- for gear that can be disenchanted, what its materials are expected to sell for.
local Tooltip = {}
ns.Tooltip = Tooltip

local L = ns.L
local View = ns.View
local Safe, call = ns.Store.Safe, ns.Store.Call

local GREEN = { 0.1, 1, 0.1 }
local GOLD = { 1, 0.82, 0 }
local GREY = { 0.6, 0.6, 0.6 }
local RED = { 1, 0.1, 0.1 }
local WHITE = { 1, 1, 1 }
local MAX_RECIPES = 5

local function itemName(id)
    local name = call(type(C_Item) == "table" and C_Item.GetItemNameByID, id)
    if type(name) ~= "string" or name == "" then
        name = call(type(C_Item) == "table" and C_Item.GetItemInfo or _G.GetItemInfo, id)
    end
    if type(name) ~= "string" or name == "" then
        return L["item %d"]:format(id)
    end
    return name
end

local function bagCount(id)
    local n = call(type(C_Item) == "table" and C_Item.GetItemCount, id)
    if type(n) ~= "number" then
        n = call(GetItemCount, id)
    end
    return type(n) == "number" and n or 0
end

-- A recipe's reagent parts as have/need text, with how makeable it is: enough of all, the share of the needed
-- reagents the bags hold, and how many reagent kinds fall short; its cached difficulty and required skill ride along.
-- counts memoises bag counts by item id.
local function rate(r, counts)
    local parts, held, needed, short = {}, 0, 0, 0
    for _, reagent in ipairs(r.reagents) do
        local have = counts[reagent.item]
        if have == nil then
            have = bagCount(reagent.item)
            counts[reagent.item] = have
        end
        if have < reagent.count then
            short = short + 1
        end
        held = held + math.min(have, reagent.count)
        needed = needed + reagent.count
        parts[#parts + 1] = L["%s %d/%d"]:format(itemName(reagent.item), have, reagent.count)
    end
    return { name = r.name, parts = parts, enough = short == 0, cover = needed > 0 and held / needed or 0,
        short = short, difficulty = r.difficulty, skill = r.skill }
end

local function skillUp(r)
    return r.difficulty ~= nil and r.difficulty < 3
end

-- Ranks a over b (nil after any number, so recipes cached before difficulty was read rank last in their tier):
-- makeable now first; then a skill-up (orange, yellow, green) before grey or unknown; then orange before yellow
-- before green before grey; then the higher required skill; then coverage, fewer short, name.
local function moreMakeable(a, b)
    if a.enough ~= b.enough then
        return a.enough
    end
    if skillUp(a) ~= skillUp(b) then
        return skillUp(a)
    end
    if a.difficulty ~= b.difficulty then
        return b.difficulty == nil or (a.difficulty ~= nil and a.difficulty < b.difficulty)
    end
    if a.skill ~= b.skill then
        return b.skill == nil or (a.skill ~= nil and a.skill > b.skill)
    end
    if a.cover ~= b.cover then
        return a.cover > b.cover
    end
    if a.short ~= b.short then
        return a.short < b.short
    end
    return a.name < b.name
end

-- The recipe lines: one block per profession, by profession name, each a header naming the profession, then one line
-- per recipe (the MAX_RECIPES best ranked by moreMakeable) listing its reagents as have/need, green when the bags
-- hold enough of every reagent, then how many more there are. Each reagent is counted in the bags once per call.
local function addRecipes(tooltip, id)
    local counts, byProfession, professions = {}, {}, {}
    for _, r in ipairs(ns.Crafts.RecipesUsing(id)) do
        if r.profession ~= nil then
            local rated = byProfession[r.profession]
            if rated == nil then
                rated = {}
                byProfession[r.profession] = rated
                professions[#professions + 1] = r.profession
            end
            rated[#rated + 1] = rate(r, counts)
        end
    end
    table.sort(professions)
    for _, profession in ipairs(professions) do
        local rated = byProfession[profession]
        table.sort(rated, moreMakeable)
        tooltip:AddLine(L["Tandem: %s recipes that use this"]:format(profession), GOLD[1], GOLD[2], GOLD[3], false)
        for i = 1, math.min(#rated, MAX_RECIPES) do
            local r = rated[i]
            local colour = r.enough and GREEN or GREY
            tooltip:AddLine(L["%s: %s"]:format(r.name, table.concat(r.parts, L[", "])), colour[1], colour[2],
                colour[3], false)
        end
        if #rated > MAX_RECIPES then
            tooltip:AddLine(L["... and %d more"]:format(#rated - MAX_RECIPES), GREY[1], GREY[2], GREY[3], false)
        end
    end
end

local money = ns.View.Money

-- Returns how long ago the time at was, in minutes, hours or days.
local function age(at)
    local secs = math.max(0, (tonumber((call(_G.time))) or at) - at)
    if secs < 3600 then
        return L["%d min"]:format(math.floor(secs / 60))
    elseif secs < 86400 then
        return L["%d h"]:format(math.floor(secs / 3600))
    end
    return L["%d d"]:format(math.floor(secs / 86400))
end

-- Returns a priced record's unit price as text with the listing count and age, and the second-lowest when known.
local function priceText(rec)
    if rec.second ~= nil then
        return L["%s each, next %s (%d listed, %s ago)"]:format(money(rec.price), money(rec.second), rec.count,
            age(rec.at))
    end
    return L["%s each (%d listed, %s ago)"]:format(money(rec.price), rec.count, age(rec.at))
end

-- Returns an item's saved lowest unit price, nil when it has none.
local function unitPrice(id, prices)
    if prices[id] == nil then
        local rec = ns.AuctionPrices.Price(id)
        prices[id] = type(rec) == "table" and type(rec.price) == "number" and rec.price or false
    end
    return prices[id] or nil
end

-- Returns a recipe's craft cost: { cost, complete, priced, perCraft, yieldUnknown } where cost is per item made (per
-- craft when its yield varies; a yield unknown counts as 1), each reagent slot priced at its first item, or an alt
-- when that is cheaper or the first is unpriced; complete is false when a slot has no price, cost then the known sum.
local function craftCost(r, prices)
    local sum, complete, priced = 0, true, 0
    for _, reagent in ipairs(r.reagents) do
        local best = unitPrice(reagent.item, prices)
        for _, alt in ipairs(reagent.alts or {}) do
            local p = unitPrice(alt, prices)
            if p ~= nil and (best == nil or p < best) then
                best = p
            end
        end
        if best == nil then
            complete = false
        else
            sum, priced = sum + best * reagent.count, priced + 1
        end
    end
    local y = r.yield
    local perCraft = y ~= nil and y.min ~= y.max
    local per = (y == nil or perCraft) and 1 or y.min
    return { cost = math.ceil(sum / per), complete = complete, priced = priced, perCraft = perCraft,
        yieldUnknown = y == nil }
end

-- Ranks a over b: a complete cost first, then per item before per craft, then the lower cost.
local function cheaper(a, b)
    if a.complete ~= b.complete then
        return a.complete
    end
    if a.perCraft ~= b.perCraft then
        return not a.perCraft
    end
    return a.cost < b.cost
end

-- The history lines: the median, low and high unit price of the last days' samples, and the current lowest price's
-- distance from that median, green below it and red above.
local function addHistory(tooltip, id, rec)
    local now = tonumber((call(_G.time)))
    local hist = now and ns.AuctionPrices.History(id, now)
    if not hist then
        return
    end
    tooltip:AddLine(L["%d-day median %s (%s - %s, %d samples)"]:format(ns.AuctionPrices.HISTORY_WINDOW,
        money(hist.median), money(hist.low), money(hist.high), hist.n), WHITE[1], WHITE[2], WHITE[3], false)
    if rec and rec.price ~= nil and hist.median > 0 then
        local pct = math.floor((rec.price - hist.median) / hist.median * 100 + 0.5)
        local colour = pct < 0 and GREEN or pct > 0 and RED or WHITE
        tooltip:AddLine(L["Now %+d%% against the median"]:format(pct), colour[1], colour[2], colour[3], false)
    end
end

-- The price lines. For an item a cached recipe makes: a header, its sale price (or that none is listed), the cheapest
-- recipe's craft cost when a reagent of it is priced (a lower bound marked (?) when one is not), and the net per item,
-- floor(sale * 0.95) - cost, green or red, when sale and cost are both known per item. For any other item: its unit
-- price when priced. Either way the price history lines follow the sale price when two samples are saved.
local function addPrices(tooltip, id)
    local prices = {}
    local rec = ns.AuctionPrices.Price(id)
    rec = type(rec) == "table" and rec or nil
    local recipes, best = ns.Crafts.RecipesMaking(id), nil
    for _, r in ipairs(recipes) do
        local c = craftCost(r, prices)
        if c.priced > 0 and (best == nil or cheaper(c, best)) then
            best = c
        end
    end
    if #recipes == 0 then
        if rec and rec.price ~= nil then
            tooltip:AddLine(L["Tandem: AH %s"]:format(priceText(rec)), GOLD[1], GOLD[2], GOLD[3], false)
        end
        addHistory(tooltip, id, rec)
        return
    end
    if rec == nil and best == nil then
        return
    end
    tooltip:AddLine(L["Tandem: auction prices"], GOLD[1], GOLD[2], GOLD[3], false)
    if rec then
        local text = rec.price ~= nil and priceText(rec) or L["none listed (%s ago)"]:format(age(rec.at))
        tooltip:AddLine(L["Sale: %s"]:format(text), WHITE[1], WHITE[2], WHITE[3], false)
    end
    addHistory(tooltip, id, rec)
    if best == nil then
        return
    end
    local amount = best.complete and money(best.cost) or L["≥ %s (?)"]:format(money(best.cost))
    local text = (best.perCraft and L["Craft cost: %s per craft"] or L["Craft cost: %s each"]):format(amount)
    if best.yieldUnknown then
        text = text .. L[" (yield ?)"]
    end
    tooltip:AddLine(text, WHITE[1], WHITE[2], WHITE[3], false)
    if rec and rec.price ~= nil and best.complete and not best.perCraft then
        local net = math.floor(rec.price * 0.95) - best.cost
        local colour = net >= 0 and GREEN or RED
        tooltip:AddLine(L["Net after the 5%% cut: %s each"]:format(money(net)), colour[1], colour[2], colour[3],
            false)
    end
end

-- The disenchant line: the expected value of the materials, a lower bound marked (?) while a main one has no price;
-- grey when incomplete or thin. Nothing while no material is priced.
local function addDisenchant(tooltip, id)
    local v = ns.Disenchant.Value(id)
    if not v or v.value <= 0 then
        return
    end
    local text = v.complete and L["Disenchant: ~%s"]:format(money(v.value))
        or L["Disenchant: %s"]:format(L["≥ %s (?)"]:format(money(v.value)))
    local colour = v.complete and not v.thin and WHITE or GREY
    tooltip:AddLine(text, colour[1], colour[2], colour[3], false)
end

-- The item tooltip post-call: adds the upgrade, recipe, price and disenchant lines for an item on GameTooltip or
-- ItemRefTooltip, the upgrade judged from the tooltip's hyperlink when it has one; anything else, or anything in
-- combat, is left alone without a word.
function Tooltip.OnItem(tooltip, data)
    if InCombatLockdown and InCombatLockdown() then
        return
    end
    if tooltip == nil or (tooltip ~= GameTooltip and tooltip ~= ItemRefTooltip) or tooltip:IsForbidden() then
        return
    end
    data = Safe(data)
    local id = type(data) == "table" and Safe(data.id) or nil
    if type(id) ~= "number" or id < 1 or id % 1 ~= 0 then
        return
    end
    local link = Safe(data.hyperlink)
    local src = type(link) == "string" and { link = link, id = id } or nil
    local okBetter, better, score, over = pcall(ns.Upgrade.Better, id, src)
    if okBetter and better == true then
        tooltip:AddLine(L["Tandem: upgrade over what you wear (score %s over %s)"]:format(View.ScoreText(score),
            View.ScoreText(over)), GREEN[1], GREEN[2], GREEN[3], false)
    end
    pcall(addRecipes, tooltip, id)
    pcall(addPrices, tooltip, id)
    pcall(addDisenchant, tooltip, id)
end

if TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall and Enum and Enum.TooltipDataType
    and Enum.TooltipDataType.Item ~= nil then
    TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, Tooltip.OnItem)
end
