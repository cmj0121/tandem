local _, ns = ...

-- Weapon enchant procs (Shaman): an icon in the centre column's hint row (HintRow, place 4), while the Tandem layout is
-- on and the main hand carries Windfury, Flametongue or Frostbrand, shows how often that enchant procs: procs per
-- landed melee hit, saved per character and enchant, reset by a right-click. Windfury is counted apart by source: the
-- Windfury Weapon enchant (family windfury) and the Windfury Totem (family windfury_totem), which the main hand's
-- enchant id tells, else the player's own air totem when the main hand has no known enchant; a known weapon enchant
-- wins the family over the totem, though a Windfury burst's size can still give the totem its proc (below). Under
-- either source the icon's rate is the two sources' merged one, and the tooltip lists each source's procs over the
-- merged hits. Forever gives addons no combat log, so the counts come from UNIT_COMBAT on the target (verified in
-- game 2026-11-16: it fires for every swing with its school, the amount kept secret):
-- - a hit is a physical WOUND on the target while auto attack is on, not at the instant of one of the player's own
--   casts (Stormstrike, a shock), which UNIT_SPELLCAST_SUCCEEDED marks;
-- - a Flametongue proc is a fire WOUND, a Frostbrand proc a frost WOUND, neither at a cast's instant; fire within
--   FLAME_SHOCK seconds of a Flame Shock cast is its damage over time and not counted;
-- - a Windfury proc is a burst of extra attacks: physical swings each within WINDFURY seconds of the previous one,
--   neither hits nor avoids. A burst counts one proc whatever its size, added when it closes: at the next swing that
--   is no extra attack, when auto attack stops or when the family changes. With the Windfury Weapon enchant on the
--   main hand and the player's Windfury Totem up (the last readable totem read, kept through the ones combat hides),
--   the burst's size tells the source: two or more extra attacks are the weapon's, one is the totem's. With one source
--   only, or an off-hand weapon (whose swings would blur the size), the burst goes to the main hand's family. Each
--   burst is logged with its size and the seconds since the player's last cast. Not yet seen in game;
-- - a miss, dodge, parry or block is a swing's MISS, DODGE, PARRY or BLOCK on the target, whatever its school (not
--   yet verified in game, so each is logged with its school), not at a cast's instant nor a Windfury extra attack.
-- Any damage on the target counts, so another player hitting it skews the rate: the numbers are exact solo only.
-- Display only, no advice (PLAN decision 6).
--
-- Trinket procs: a second icon in the hint row (place 4.5) with how often the worn trinkets' damage procs: procs per
-- landed melee hit (Windfury attacks included), saved per character and worn trinket set (slots 13 and 14, by item
-- id), split by school, reset by a right-click. A trinket proc is a non-physical WOUND on the target that nothing else
-- of the player's explains: not at a cast's instant, not the main hand enchant's school (fire for Flametongue, frost
-- for Frostbrand), not fire during Flame Shock's damage over time or while a fire totem is up, not nature while
-- Lightning Shield is on (its discharge lands on the attacker). It counts with or without a weapon enchant, so the
-- way to measure a fire trinket is to take Flametongue off. The icon shows once the set has a proc, with the trinket's
-- icon and its most frequent school's rate. Each one is traced into TandemDebug.procs. Not yet seen in game.
local Procs = {}
ns.Procs = Procs

-- UNIT_COMBAT schools.
local PHYSICAL, FIRE, FROST = 1, 4, 16
-- Seconds: a target event this close after one of the player's casts is that cast's; a physical swing this close
-- after the previous one is a Windfury attack (seen in game 2026-12-09 0.28 to 0.43 s after it, so 0.3 lost most of
-- them); fire this long after a Flame Shock cast is its damage over time.
local CAST, WINDFURY, FLAME_SHOCK = 0.1, 0.5, 12.5
local FLAME_SHOCK_SPELL = 8050
-- The trace channel TandemDebug.procs keeps this many lines.
local TRACE = 600
-- The enchant ids of each family's ranks, as GetWeaponEnchantInfo returns them (3 = Flametongue seen in game; the
-- Windfury Totem's are the classic ids, not yet seen in game).
local FAMILY = {}
for family, ids in pairs({
    windfury = { 283, 284, 525, 1669 },
    windfury_totem = { 1783, 563, 564, 2638, 2639 },
    flametongue = { 5, 4, 3, 523, 1665, 1666 },
    frostbrand = { 2, 12, 524, 1667, 1668 },
}) do
    for _, id in ipairs(ids) do
        FAMILY[id] = family
    end
end
-- Rockbiter's enchant ids (a best guess): a main hand carrying one never takes the totem's Windfury.
local ROCKBITER = { [29] = true, [6] = true, [1] = true, [503] = true, [683] = true, [1663] = true, [1664] = true }
-- The two Windfury sources, weapon enchant first: both count an extra attack the same way and share a tooltip.
local WINDFURY_SOURCES = { "windfury", "windfury_totem" }
local IS_WINDFURY = { windfury = true, windfury_totem = true }
local SOURCE_LINE = {
    windfury = "Weapon enchant: procs %d / hits %d (%s)",
    windfury_totem = "Totem: procs %d / hits %d (%s)",
}
local AIR_TOTEM, FIRE_TOTEM, WINDFURY_TOTEM_SPELL = 4, 1, 8512
-- The trinket slots, and the schools by UNIT_COMBAT's bit, as the tooltip names them.
local TRINKET_SLOTS = { 13, 14 }
local NATURE = 8
local SCHOOL_NAME = { [2] = "Holy", [4] = "Fire", [8] = "Nature", [16] = "Frost", [32] = "Shadow", [64] = "Arcane" }
-- Each family's spell, whose name and icon the icon shows, and a fallback icon.
local SPELL = { windfury = 8232, windfury_totem = WINDFURY_TOTEM_SPELL, flametongue = 8024, frostbrand = 8033 }
local ICON = {
    windfury = "Interface\\Icons\\Spell_Nature_Cyclone",
    windfury_totem = "Interface\\Icons\\Spell_Nature_Windfury",
    flametongue = "Interface\\Icons\\Spell_Fire_FlameTounge",
    frostbrand = "Interface\\Icons\\Spell_Frost_FrostBrand",
}
-- The physical outcomes that are a swing (a Windfury attack's timing counts from any of them).
local SWING = { WOUND = true, MISS = true, DODGE = true, PARRY = true, BLOCK = true, ABSORB = true, IMMUNE = true,
    EVADE = true, DEFLECT = true, RESIST = true }
-- The swing outcomes counted apart, each with its count's field.
local AVOID = { MISS = "misses", DODGE = "dodges", PARRY = "parries", BLOCK = "blocks" }
-- A count's fields.
local FIELDS = { "hits", "procs", "misses", "dodges", "parries", "blocks" }

local function zero()
    local count = {}
    for _, f in ipairs(FIELDS) do
        count[f] = 0
    end
    return count
end

local button, layoutOn, family, enchantID, attacking, totemText, totemUp, offhand
-- The trinket icon; the worn trinket set ("id" or "id+id", lowest first, nil for none) and its slots' item ids; whether
-- a fire totem is up (the last readable read); this fight's trinket counts.
local trinketButton, trinketSet, trinketIDs, fireTotemUp
local trinketFight = { hits = 0, schools = {} }
-- The open Windfury burst: { extra = n, family = f, sized = bool, totemUp = bool, since = seconds }, or nil.
local burst
local lastCast, lastSwing, flameShockUntil = -math.huge, -math.huge, -math.huge
local fight = zero()

local call, Safe = ns.Store.Call, ns.Store.Safe

local function now()
    return tonumber((call(_G.GetTime))) or 0
end

local function key()
    return ns.Weights.CharacterKey()
end

local function spellName(id)
    local name = type(C_Spell) == "table" and call(C_Spell.GetSpellName, id) or call(_G.GetSpellInfo, id)
    return type(name) == "string" and name or nil
end

local function spellIcon(id)
    local icon = type(C_Spell) == "table" and call(C_Spell.GetSpellTexture, id) or call(_G.GetSpellTexture, id)
    return icon
end

-- Returns the family's saved counts, zero when none.
function Procs.Count(f)
    local k = key()
    return (k and f and ns.Store.Procs(k, f)) or zero()
end

-- Returns the rate text for counts: "23%", or "-" before the first hit.
function Procs.Rate(count)
    if count.hits == 0 then
        return "-"
    end
    return ("%d%%"):format(math.floor(100 * count.procs / count.hits + 0.5))
end

-- Returns the active family's counts as shown: the two Windfury sources' sum under either of them, since the player
-- sees one Windfury whatever gave it; else the family's own.
local function shownCount()
    if not IS_WINDFURY[family] then
        return Procs.Count(family)
    end
    local sum = zero()
    for _, source in ipairs(WINDFURY_SOURCES) do
        local c = Procs.Count(source)
        for _, f in ipairs(FIELDS) do
            sum[f] = sum[f] + c[f]
        end
    end
    return sum
end

local function showTooltip(self)
    local tip, L = GameTooltip, ns.L
    if type(tip) ~= "table" or not family then
        return
    end
    local count = shownCount()
    tip:SetOwner(self, "ANCHOR_BOTTOMRIGHT")
    tip:SetText(spellName(SPELL[family]) or family)
    if IS_WINDFURY[family] then
        -- Each source's procs over both sources' hits: a burst's size, not the main hand, tells whose a proc is.
        for _, source in ipairs(WINDFURY_SOURCES) do
            local c = { procs = Procs.Count(source).procs, hits = count.hits }
            local shade = source == family and 1 or 0.5
            tip:AddLine(L[SOURCE_LINE[source]]:format(c.procs, c.hits, Procs.Rate(c)), shade, shade, shade)
        end
    else
        tip:AddLine(L["Procs %d / hits %d (%s)"]:format(count.procs, count.hits, Procs.Rate(count)), 1, 1, 1)
    end
    tip:AddLine(L["Miss %d / dodge %d / parry %d / block %d"]:format(count.misses, count.dodges, count.parries,
        count.blocks), 1, 1, 1)
    tip:AddLine(L["Counted from your melee hits on your target; exact when solo"], 0.5, 0.5, 0.5, true)
    tip:AddLine(L["Right-click to start counting again"], 0.5, 0.5, 0.5)
    tip:Show()
end

local function render()
    if not button then
        return
    end
    if not (layoutOn and family) then
        button:Hide()
        return
    end
    button.icon:SetTexture(spellIcon(SPELL[family]) or ICON[family])
    button.rate:SetText(Procs.Rate(shownCount()))
    button:Show()
end

-- Right-click: forgets the shown family's counts, both sources' for Windfury.
local function onClick(_, mouse)
    if mouse ~= "RightButton" or not family then
        return
    end
    local k = key()
    if k then
        for _, f in ipairs(IS_WINDFURY[family] and WINDFURY_SOURCES or { family }) do
            ns.Store.SetProcs(k, f, nil)
        end
    end
    ns.Debug.Log("procs: reset " .. family)
    render()
    if GameTooltip and GameTooltip.GetOwner and call(GameTooltip.GetOwner, GameTooltip) == button then
        showTooltip(button)
    end
end

-- Returns the worn trinket set's saved counts, zero when none.
function Procs.TrinketCount()
    local k = key()
    return (k and trinketSet and ns.Store.TrinketProcs(k, trinketSet)) or { hits = 0, schools = {} }
end

-- Returns the count's schools as { school, procs }, most procs first (then lowest school).
local function bySchool(count)
    local list = {}
    for school, n in pairs(count.schools) do
        if n > 0 then
            list[#list + 1] = { school = school, procs = n }
        end
    end
    table.sort(list, function(a, b)
        if a.procs ~= b.procs then
            return a.procs > b.procs
        end
        return a.school < b.school
    end)
    return list
end

local function schoolName(school)
    local name = SCHOOL_NAME[school]
    return name and ns.L[name] or ns.L["School %d"]:format(school)
end

local function itemName(id)
    local item = type(_G.C_Item) == "table" and _G.C_Item.GetItemNameByID
    local name = item and call(item, id) or call(_G.GetItemInfo, id)
    return type(name) == "string" and name ~= "" and name or ("item " .. id)
end

local function showTrinketTooltip(self)
    local tip, L = GameTooltip, ns.L
    if type(tip) ~= "table" or not trinketSet then
        return
    end
    local count = Procs.TrinketCount()
    local names = {}
    for _, id in ipairs(trinketIDs) do
        names[#names + 1] = itemName(id)
    end
    tip:SetOwner(self, "ANCHOR_BOTTOMRIGHT")
    tip:SetText(table.concat(names, " / "))
    for _, s in ipairs(bySchool(count)) do
        tip:AddLine(L["%s: procs %d / hits %d (%s)"]:format(schoolName(s.school), s.procs, count.hits,
            Procs.Rate({ procs = s.procs, hits = count.hits })), 1, 1, 1)
    end
    local note = "Spell damage on your target that no cast, enchant, totem or shield of yours explains; exact when solo"
    tip:AddLine(L[note], 0.5, 0.5, 0.5, true)
    tip:AddLine(L["Right-click to start counting again"], 0.5, 0.5, 0.5)
    tip:Show()
end

local function renderTrinket()
    if not trinketButton then
        return
    end
    local top = trinketSet and bySchool(Procs.TrinketCount())[1]
    if not (layoutOn and top) then
        trinketButton:Hide()
        return
    end
    local count = Procs.TrinketCount()
    local icon
    for _, slot in ipairs(TRINKET_SLOTS) do
        icon = icon or call(_G.GetInventoryItemTexture, "player", slot)
    end
    trinketButton.icon:SetTexture(icon or "Interface\\Icons\\INV_Misc_QuestionMark")
    trinketButton.rate:SetText(Procs.Rate({ procs = top.procs, hits = count.hits }))
    trinketButton:Show()
end

-- Right-click: forgets the worn trinket set's counts.
local function onTrinketClick(_, mouse)
    if mouse ~= "RightButton" or not trinketSet then
        return
    end
    local k = key()
    if k then
        ns.Store.SetTrinketProcs(k, trinketSet, nil)
    end
    ns.Debug.Log("procs: reset trinkets " .. trinketSet)
    renderTrinket()
end

local function iconButton(order, onClickFn, onEnter)
    local b = CreateFrame("Button", nil, UIParent)
    b:SetFrameStrata("MEDIUM")
    b:RegisterForClicks("RightButtonUp")
    b.icon = b:CreateTexture(nil, "ARTWORK")
    b.icon:SetAllPoints(b)
    b.rate = b:CreateFontString(nil, "OVERLAY", "NumberFontNormalSmall")
    b.rate:SetPoint("BOTTOM", b, "BOTTOM", 0, 1)
    b:SetScript("OnClick", onClickFn)
    b:SetScript("OnEnter", onEnter)
    b:SetScript("OnLeave", ns.View.HideTooltip)
    b:Hide()
    ns.HintRow.Add(b, order)
    return b
end

local function create()
    if button or type(CreateFrame) ~= "function" then
        return
    end
    button = iconButton(4, onClick, showTooltip)
    trinketButton = iconButton(4.5, onTrinketClick, showTrinketTooltip)
end

-- Reads the worn trinkets into trinketSet and trinketIDs (an unreadable slot counts as empty), and whether a fire
-- totem is up (an unreadable totem keeps the last read).
local function readTrinkets()
    local ids = {}
    for _, slot in ipairs(TRINKET_SLOTS) do
        local id = Safe((call(_G.GetInventoryItemID, "player", slot)))
        if type(id) == "number" then
            ids[#ids + 1] = id
        end
    end
    table.sort(ids)
    local set = #ids > 0 and table.concat(ids, "+") or nil
    if set ~= trinketSet then
        ns.Debug.Log("procs: trinkets " .. tostring(set))
    end
    trinketSet, trinketIDs = set, ids
    local up, name = call(_G.GetTotemInfo, FIRE_TOTEM)
    if up ~= nil and not (up and type(name) ~= "string") then
        fireTotemUp = up and name ~= "" or false
    end
    renderTrinket()
end

-- Adds one to the worn trinket set's hits (field "hits") or to a school's procs (field a school number).
local function addTrinket(field)
    local k = key()
    if not (k and trinketSet) then
        return
    end
    local count = Procs.TrinketCount()
    if field == "hits" then
        count.hits = count.hits + 1
        trinketFight.hits = trinketFight.hits + 1
    else
        count.schools[field] = (count.schools[field] or 0) + 1
        trinketFight.schools[field] = (trinketFight.schools[field] or 0) + 1
    end
    ns.Store.SetTrinketProcs(k, trinketSet, count)
    renderTrinket()
end

-- A non-physical WOUND on the target that is not the weapon enchant's proc: a trinket proc when nothing else of the
-- player's explains it. Returns what it was taken as.
local function trinketProc(t, school)
    local why
    if not trinketSet then
        return "none"
    elseif school == FIRE and (family == "flametongue" or t < flameShockUntil or fireTotemUp) then
        why = "fire"
    elseif school == FROST and family == "frostbrand" then
        why = "frost"
    elseif school == NATURE and ns.Maelstrom and ns.Maelstrom.LightningShieldUp() then
        why = "shield"
    end
    local line = ("trinket school=%s -> %s"):format(tostring(school), why or "proc")
    ns.Debug.LogTo("procs", line, TRACE)
    if why then
        return "spell"
    end
    addTrinket(school)
    return "trinket"
end

-- Reads the player's air totem: its debug text ("up=true name=..." or "up=false"; "nil" when the client keeps it
-- from us or has no GetTotemInfo) and whether it is a Windfury Totem, told by its name starting with the totem
-- spell's (the client may add the rank: "Windfury Totem II").
local function readTotem()
    local up, name = call(_G.GetTotemInfo, AIR_TOTEM)
    if up == nil or (up and type(name) ~= "string") then
        return "nil", false
    end
    if not up or name == "" then
        return "up=false", false
    end
    local spell = spellName(WINDFURY_TOTEM_SPELL)
    return "up=true name=" .. name, spell ~= nil and name:find(spell, 1, true) == 1
end

-- Adds one to a family's saved count field, the active family's when f is nil.
local function add(field, f)
    f = f or family
    local k = key()
    if not (k and f) then
        return
    end
    local count = Procs.Count(f)
    count[field] = count[field] + 1
    ns.Store.SetProcs(k, f, count)
    fight[field] = fight[field] + 1
    render()
end

-- Closes the open Windfury burst, if any: one proc to the weapon enchant for two or more extra attacks while both
-- sources were up, to the totem for one, else to the family it began under; logged with its size.
local function closeBurst()
    if not burst then
        return
    end
    local b = burst
    burst = nil
    local to = b.family
    if b.sized then
        to = b.extra >= 2 and "windfury" or "windfury_totem"
    end
    local line = ("windfury burst extra=%d -> %s (totem up %s, since cast %.2f)"):format(b.extra, to,
        tostring(b.totemUp), b.since)
    ns.Debug.Log("procs: " .. line)
    ns.Debug.LogTo("procs", line, TRACE)
    add("procs", to)
end

-- Reads the main hand's enchant into family (nil for none or one without procs), falling back to the air totem's
-- Windfury when the main hand has no known enchant and no Rockbiter; read when auto attack starts and when the
-- weapons or totems change. A read the client keeps from us (it raises or is secret, as combat can make it) is not
-- "no enchant": the family already known stays. So does whether the Windfury Totem is up through a totem read kept
-- from us. Also reads whether an off-hand weapon is held (nil or a raise: none). A family change closes the open burst.
local function readEnchant()
    local has, _, _, id = call(_G.GetWeaponEnchantInfo)
    id = has and Safe(id) or nil
    if has == nil or (has and type(id) ~= "number") then
        render()
        return
    end
    local found = FAMILY[id]
    local totem, windfuryTotem = readTotem()
    if totem == "nil" then
        windfuryTotem = totemUp == true
    end
    local fallback = not found and not ROCKBITER[id] and windfuryTotem
    if fallback then
        found = "windfury_totem"
    end
    local hand = Safe((call(_G.OffhandHasWeapon)))
    local held = hand ~= nil and hand ~= false
    if id ~= enchantID or found ~= family or totem ~= totemText or held ~= offhand then
        ns.Debug.Log(("procs: main hand enchant %s -> %s (totem fallback %s, air totem %s, attacking %s, off-hand %s)")
            :format(tostring(id), tostring(found), tostring(fallback), totem, tostring(attacking == true),
            tostring(hand)))
    end
    if found ~= family then
        closeBurst()
    end
    enchantID, family, totemText, totemUp, offhand = id, found, totem, windfuryTotem, held
    render()
end

-- Counts one UNIT_COMBAT event on the target; returns what it was taken as, for the trace.
local function count(t, action, school)
    if t - lastCast < CAST then
        return "cast"
    end
    local avoid = AVOID[action]
    if avoid then
        ns.Debug.Log(("procs: avoid %s school %s"):format(action, tostring(school)))
    end
    if avoid or (school == PHYSICAL and SWING[action]) then
        local extra = IS_WINDFURY[family] and t - lastSwing < WINDFURY
        lastSwing = t
        if extra then
            if action == "WOUND" then
                addTrinket("hits")
            end
            if burst then
                burst.extra = burst.extra + 1
            else
                burst = { extra = 1, family = family, totemUp = totemUp, since = t - lastCast,
                    sized = family == "windfury" and totemUp and not offhand }
            end
            return "extra"
        end
        closeBurst()
        if avoid then
            add(avoid)
            return avoid
        elseif action == "WOUND" then
            add("hits")
            addTrinket("hits")
            return "hit"
        end
        return "swing"
    elseif action == "WOUND" and type(school) == "number" and school ~= PHYSICAL then
        if (family == "flametongue" and school == FIRE and t >= flameShockUntil)
            or (family == "frostbrand" and school == FROST) then
            add("procs")
            return "proc"
        end
        return trinketProc(t, school)
    end
    return "none"
end

-- Counts one UNIT_COMBAT event on the target and traces it into TandemDebug.procs (Windfury only): its action,
-- school, indicator, the seconds since the previous swing and since the player's last cast, and what it was taken as.
local function onCombat(action, indicator, school)
    local t = now()
    local gap, since = t - lastSwing, t - lastCast
    local as = count(t, action, school)
    if IS_WINDFURY[family] then
        ns.Debug.LogTo("procs", ("swing %s school=%s ind=%s gap=%.2f cast=%.2f -> %s"):format(tostring(action),
            tostring(school), tostring(indicator), gap, since, as), TRACE)
    end
end

-- UNIT_COMBAT, UNIT_SPELLCAST_SUCCEEDED, PLAYER_ENTER_COMBAT, PLAYER_LEAVE_COMBAT, UNIT_INVENTORY_CHANGED,
-- PLAYER_TOTEM_UPDATE and PLAYER_EQUIPMENT_CHANGED, forwarded by Tandem's frame for a Shaman; counts only while auto
-- attack is on.
function Procs.OnEvent(event, unit, a2, a3, _, a5)
    if not button then
        return
    end
    if event == "PLAYER_ENTER_COMBAT" then
        attacking = true
        fight, trinketFight = zero(), { hits = 0, schools = {} }
        readEnchant()
        readTrinkets()
    elseif event == "PLAYER_LEAVE_COMBAT" then
        attacking = nil
        closeBurst()
        local line = ("fight %s hits %d procs %d misses %d dodges %d parries %d blocks %d"):format(
            tostring(family), fight.hits, fight.procs, fight.misses, fight.dodges, fight.parries, fight.blocks)
        ns.Debug.Log("procs: " .. line)
        ns.Debug.LogTo("procs", line, TRACE)
        if trinketSet then
            local schools = {}
            for _, s in ipairs(bySchool(trinketFight)) do
                schools[#schools + 1] = s.school .. "=" .. s.procs
            end
            line = ("fight trinkets %s hits %d procs %s"):format(trinketSet, trinketFight.hits,
                #schools > 0 and table.concat(schools, " ") or "none")
            ns.Debug.Log("procs: " .. line)
            ns.Debug.LogTo("procs", line, TRACE)
        end
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
        if Safe(unit) == "player" then
            lastCast = now()
            local name = spellName(Safe(a3))
            if name and name == spellName(FLAME_SHOCK_SPELL) then
                flameShockUntil = lastCast + FLAME_SHOCK
            end
        end
    elseif event == "UNIT_COMBAT" then
        if attacking and (family or trinketSet) and Safe(unit) == "target" then
            onCombat(Safe(a2), Safe(a3), Safe(a5))
        end
    elseif (event == "UNIT_INVENTORY_CHANGED" and Safe(unit) == "player") or event == "PLAYER_EQUIPMENT_CHANGED"
        or event == "PLAYER_TOTEM_UPDATE" then
        readEnchant()
        readTrinkets()
    end
end

-- The events Procs.OnEvent takes.
Procs.EVENTS = { "UNIT_COMBAT", "UNIT_SPELLCAST_SUCCEEDED", "PLAYER_ENTER_COMBAT", "PLAYER_LEAVE_COMBAT",
    "UNIT_INVENTORY_CHANGED", "PLAYER_TOTEM_UPDATE" }

-- PLAYER_LOGIN: for a Shaman with the feature's client parts, makes the icon and registers Procs.EVENTS on frame
-- (Tandem's); true when it did.
function Procs.OnLogin(frame)
    local _, classFile = call(_G.UnitClass, "player")
    if button or classFile ~= "SHAMAN" or not ns.Check.Ready("Weapon procs") then
        return false
    end
    create()
    if not button then
        return false
    end
    for _, event in ipairs(Procs.EVENTS) do
        ns.Store.RegisterEvent(frame, event)
    end
    readEnchant()
    readTrinkets()
    return true
end

ns.Layout.OnChange(function(isOn)
    layoutOn = isOn
    render()
    renderTrinket()
end)
