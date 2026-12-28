local _, ns = ...

-- Disenchant value (craft icons D2): what the materials of a disenchanted item are expected to sell for, from the
-- classic yields in DisenchantData and AuctionPrices.Trusted, after the auction house's 5% cut. Whether the character
-- can disenchant the item is not judged.
local Disenchant = {}
ns.Disenchant = Disenchant

local call = ns.Store.Call

-- MAIN: a material with at least this chance must be priced for a complete value, and thin prices that carry at least
-- this share of the value make it thin.
local KEEP, MAIN = 0.95, 0.15

-- Disenchant.Materials() -> { itemID, ... }: every material gear can yield, distinct, lowest first.
function Disenchant.Materials()
    local seen, out = {}, {}
    for _, classes in pairs(ns.DisenchantData) do
        for _, brackets in pairs(classes) do
            for _, bracket in ipairs(brackets) do
                for i = 2, #bracket do
                    local item = bracket[i][1]
                    if not seen[item] then
                        seen[item] = true
                        out[#out + 1] = item
                    end
                end
            end
        end
    end
    table.sort(out)
    return out
end

-- Disenchant.Yield(quality, classID, itemLevel) -> { { item, chance, min, max }, ... } | nil: what such an item turns
-- into; nil when it cannot be disenchanted.
function Disenchant.Yield(quality, classID, itemLevel)
    local brackets = (ns.DisenchantData[quality] or {})[classID]
    if not brackets or type(itemLevel) ~= "number" then
        return nil
    end
    local found
    for _, bracket in ipairs(brackets) do
        if itemLevel >= bracket[1] then
            found = bracket
        end
    end
    if not found then
        return nil
    end
    local out = {}
    for i = 2, #found do
        local m = found[i]
        out[#out + 1] = { item = m[1], chance = m[2], min = m[3], max = m[4] }
    end
    return out
end

local function value(item, trusted)
    local c = type(_G.C_Item) == "table" and _G.C_Item or {}
    local info = { call(c.GetItemInfo or _G.GetItemInfo, item) }
    if info[1] == nil then
        call(c.RequestLoadItemDataByID, item)
        return nil, "loading"
    end
    local yield = Disenchant.Yield(info[3], info[12], info[4])
    if not yield then
        return nil
    end
    local sum, thinSum, complete, parts = 0, 0, true, {}
    for _, m in ipairs(yield) do
        local count = m.chance * (m.min + m.max) / 2
        local price, thin = trusted(m.item)
        if price then
            sum = sum + count * price
            thinSum = thinSum + (thin and count * price or 0)
        elseif m.chance >= MAIN then
            complete = false
        end
        parts[#parts + 1] = { item = m.item, count = count, price = price }
    end
    return { value = math.floor(KEEP * sum), complete = complete, thin = thinSum > 0 and thinSum >= MAIN * sum,
        parts = parts }
end

-- Disenchant.Value(item, trusted|nil) -> { value, complete, thin, parts = { { item, count, price|nil }, ... } } | nil,
-- "loading"|nil: value in copper after the cut, each part's count the average per disenchant (its chance included);
-- complete false when a main material has no price, value then a lower bound. nil when the item cannot be
-- disenchanted; nil, "loading" when the client has not loaded it yet (it is requested). trusted
-- stands in for AuctionPrices.Trusted, for a caller that keeps the prices. Never raises.
function Disenchant.Value(item, trusted)
    if type(item) ~= "number" and type(item) ~= "string" then
        return nil
    end
    local ok, result, why = pcall(value, item, trusted or ns.AuctionPrices.Trusted)
    if ok then
        return result, why
    end
    return nil
end
