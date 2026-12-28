local _, ns = ...

-- What a vendor charges for common crafting supplies sold with unlimited stock: VendorItems[itemID] = copper for one.
-- IDs, prices, stack sizes and stock come from the CMaNGOS 1.12.1 database (item_template, npc_vendor), checked
-- against the vendor prices outof.games lists for the Forever client; vials and Mild Spices are sold in fives there, so
-- their stack price is divided. A price seen at a merchant replaces the one here (CraftProfit.VendorPrice).
ns.VendorItems = {
    -- Thread
    [2320] = 10, -- Coarse Thread
    [2321] = 100, -- Fine Thread
    [4291] = 500, -- Silken Thread
    [8343] = 2000, -- Heavy Silken Thread
    [14341] = 5000, -- Rune Thread
    -- Dye
    [2324] = 25, -- Bleach
    [2325] = 1000, -- Black Dye
    [2604] = 50, -- Red Dye
    [2605] = 100, -- Green Dye
    [4340] = 350, -- Gray Dye
    [4341] = 500, -- Yellow Dye
    [4342] = 2500, -- Purple Dye
    [6260] = 50, -- Blue Dye
    [6261] = 1000, -- Orange Dye
    [10290] = 2500, -- Pink Dye
    -- Vials: 20c, 2s and 25s for five
    [3371] = 4, -- Empty Vial
    [3372] = 40, -- Leaded Vial
    [8925] = 500, -- Crystal Vial
    -- Smithing, mining and leatherworking
    [2880] = 100, -- Weak Flux
    [3466] = 2000, -- Strong Flux
    [3857] = 500, -- Coal
    [4289] = 50, -- Salt
    -- Cooking: Mild Spices are 10c for five
    [2678] = 2, -- Mild Spices
    [2692] = 40, -- Hot Spices
    [3713] = 160, -- Soothing Spices
    -- Engineering
    [4399] = 200, -- Wooden Stock
    [4400] = 2000, -- Heavy Stock
    [10647] = 2000, -- Engineer's Ink
    [10648] = 500, -- Blank Parchment
    -- Enchanting
    [4470] = 38, -- Simple Wood
    [6217] = 124, -- Copper Rod
    [11291] = 4500, -- Star Wood
}
