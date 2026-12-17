local _, ns = ...

-- Weapon enchant procs (Shaman): an icon in the centre column's hint row (HintRow, place 4), while the Tandem layout is
-- on and the main hand carries Windfury, Flametongue or Frostbrand, shows how often that enchant procs: procs per
-- landed melee hit, saved per character and enchant, reset by a right-click. Windfury is counted apart by source: the
-- Windfury Weapon enchant (family windfury) and the Windfury Totem (family windfury_totem), which the main hand's
-- enchant id tells, else the player's own air totem when the main hand has no known enchant; a known weapon enchant
-- wins the family over the totem, though a Windfury burst's size can still give the totem its proc (below). Under
-- either source the icon's rate is the two sources' merged one, and the tooltip lists each source's procs over the
-- merged hits. Forever gives addons no combat log, so the counts come from UNIT_COMBAT on the target, which fires for
-- every attacker's swings and spells alike (school readable, amount secret). Procs does not read it itself: Swing
-- decides each target event by its timing (see Swing.lua's header) and hands it over through Swing.Listen, about a
-- second late, as cast, main, off, extra, foreign or spell. So that the state read then (the family, the Windfury
-- Totem, the off-hand, the trinket set, a fire totem, Lightning Shield) is the event's own, Procs takes a snapshot of
-- it on each target UNIT_COMBAT as it arrives (same GetTime as Swing's queued event) and decides the event by the
-- latest snapshot taken by its time. Procs counts only while auto attack is on:
-- - a hit is a main or off-hand WOUND; a cast (an event at one of the player's casts' instant) counts nowhere;
-- - a miss, dodge, parry or block is a main or off-hand MISS, DODGE, PARRY or BLOCK, each logged with its school;
-- - a Windfury proc is a burst of extra attacks (Swing's extra: a physical swing 0.25..0.48 s after the player's own
--   one), taken only under a Windfury family, else foreign. A burst counts one proc whatever its size, added when it
--   closes: at the next main or off-hand swing, when auto attack stops or when the family changes. With the Windfury
--   Weapon enchant on the main hand and the player's Windfury Totem up (the last readable totem read, kept through the
--   ones combat hides), the burst's size tells the source: two or more extra attacks are the weapon's, one is the
--   totem's. With one source only, or an off-hand weapon (whose swings would blur the size), the burst goes to the
--   main hand's family. Each burst is logged with its size and the seconds since the player's last cast;
-- - a Flametongue proc is a fire WOUND, a Frostbrand proc a frost WOUND (Swing's spell), each only with one of the
--   player's own hits (a main, off-hand or Windfury WOUND) within PROC seconds before or after it: one with none before
--   waits in a pending list until an own hit or a decided event more than PROC later (or leaving combat) settles it.
--   Fire within FLAME_SHOCK seconds after any of the last Flame Shock casts is its damage over time and not counted;
-- - foreign swings and spell damage with no own hit near count nowhere. Timing alone tells them apart, so another
--   attacker swinging in step with the player can still slip in.
-- Every decided event is traced into TandemDebug.procs: kind, action, school, Swing's due, k and anchor, the signed
-- seconds to the nearest own hit, the seconds since the player's last cast and what it was taken as.
-- Display only, no advice (PLAN decision 6).
--
-- Trinket procs: a second icon in the hint row (place 4.5) with how often the worn trinkets' damage procs: procs per
-- landed melee hit (Windfury attacks included), saved per character and worn trinket set (slots 13 and 14, by item
-- id), split by school, reset by a right-click. A trinket proc is a non-physical WOUND on the target within PROC of an
-- own hit (as above) that nothing else of the player's explains: not at a cast's instant, not the main hand enchant's
-- school (fire for Flametongue, frost for Frostbrand), not fire during Flame Shock's damage over time or while a fire
-- totem is up, not nature while Lightning Shield is on (its discharge lands on the attacker). It counts with or
-- without a weapon enchant, so the way to measure a fire trinket is to take Flametongue off. The icon shows once the
-- set has a proc, with the trinket's icon and its most frequent school's rate. Not yet seen in game.
local Procs = {}
ns.Procs = Procs

-- UNIT_COMBAT schools.
local PHYSICAL, FIRE, FROST = 1, 4, 16
-- Seconds: a spell WOUND is a proc only with one of the player's own hits this close to it, before or after; fire
-- this long after a Flame Shock cast is its damage over time.
local PROC, FLAME_SHOCK = 0.3, 12.5
local FLAME_SHOCK_SPELL = 8050
-- The trace channel TandemDebug.procs keeps this many lines; the player's casts kept for its cast gap.
local TRACE, CASTS = 2000, 8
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
-- The swing outcomes counted apart, each with its count's field.
local AVOID = { MISS = "misses", DODGE = "dodges", PARRY = "parries", BLOCK = "blocks" }
-- The tooltips' notes.
local NOTE = "Counted from your own melee swings on your target, told by their timing; another attacker swinging in"
    .. " step with you can still slip in"
local TRINKET_NOTE = "Spell damage on your target next to your own hit that no cast, enchant, totem or shield of yours"
    .. " explains; another attacker swinging in step with you can still slip in"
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
-- The player's last casts' GetTime, oldest first, and the last Flame Shock casts'; the last own hit's (a main,
-- off-hand or Windfury WOUND); the spell WOUNDs waiting for an own hit within PROC after them; the state snapshots
-- taken as target events arrive, oldest first, kept SNAPSHOTS seconds.
local casts, flameShocks, lastOwn, pending, snaps = {}, {}, -math.huge, {}, {}
local SNAPSHOTS = 10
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
    tip:AddLine(L[NOTE], 0.5, 0.5, 0.5, true)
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
    tip:AddLine(L[TRINKET_NOTE], 0.5, 0.5, 0.5, true)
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

-- Adds one to a trinket set's hits (field "hits") or to a school's procs (field a school number).
local function addTrinket(field, set)
    local k = key()
    if not (k and set) then
        return
    end
    local count = ns.Store.TrinketProcs(k, set) or { hits = 0, schools = {} }
    if field == "hits" then
        count.hits = count.hits + 1
        trinketFight.hits = trinketFight.hits + 1
    else
        count.schools[field] = (count.schools[field] or 0) + 1
        trinketFight.schools[field] = (trinketFight.schools[field] or 0) + 1
    end
    ns.Store.SetTrinketProcs(k, set, count)
    renderTrinket()
end

-- A non-physical WOUND next to an own hit that is not the weapon enchant's proc (shock: during Flame Shock's damage
-- over time; at: the state when it arrived): a trinket proc when nothing else of the player's explains it. Returns
-- what it was taken as: "trinket", or why not ("none" with no trinket, "fire", "frost", "shield").
local function trinketProc(school, shock, at)
    if not at.trinketSet then
        return "none"
    elseif school == FIRE and (at.family == "flametongue" or shock or at.fireTotemUp) then
        return "fire"
    elseif school == FROST and at.family == "frostbrand" then
        return "frost"
    elseif school == NATURE and at.shield then
        return "shield"
    end
    addTrinket(school, at.trinketSet)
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

-- Adds one to family f's saved count field (none for no family).
local function add(field, f)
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

-- The state that decides a target event, as it stands now: the family, the Windfury Totem, the off-hand, the trinket
-- set, a fire totem, and (with a trinket set) Lightning Shield.
local function snapshot(t)
    return { t = t, family = family, totemUp = totemUp, offhand = offhand, trinketSet = trinketSet,
        fireTotemUp = fireTotemUp, shield = trinketSet and ns.Maelstrom and ns.Maelstrom.LightningShieldUp() or nil }
end

-- The state when a target event at t arrived: the latest snapshot taken by t, else the state now.
local function stateAt(t)
    for i = #snaps, 1, -1 do
        if snaps[i].t <= t then
            return snaps[i]
        end
    end
    return snapshot(t)
end

-- Fire at t is Flame Shock's damage over time: a Flame Shock cast lies within FLAME_SHOCK seconds before it.
local function flameShock(t)
    for _, c in ipairs(flameShocks) do
        if c <= t and t - c < FLAME_SHOCK then
            return true
        end
    end
    return false
end

-- Seconds from the player's last cast before t (inf with none kept).
local function sinceCast(t)
    for i = #casts, 1, -1 do
        if casts[i] <= t then
            return t - casts[i]
        end
    end
    return math.huge
end

-- Traces one decided event into TandemDebug.procs: Swing's kind, the action and school, Swing's due, k and anchor,
-- the signed seconds from it to the player's nearest own hit (nil with none), the seconds since the player's last
-- cast, and what it was taken as.
local function trace(e, own, as)
    local info = e.info or {}
    local function num(v, fmt)
        return v and v > -math.huge and v < math.huge and (fmt or "%.2f"):format(v) or "nil"
    end
    ns.Debug.LogTo("procs", ("%s %s school=%s due=%s k=%s anchor=%s own=%s cast=%.2f -> %s"):format(e.kind,
        tostring(e.action), tostring(e.school), num(info.due), tostring(info.k), tostring(info.anchor),
        num(own, "%+.2f"), e.cast, as), TRACE)
end

-- A non-physical WOUND with an own hit within PROC of it: the main hand enchant's proc when it is the enchant's
-- school (fire within FLAME_SHOCK of a Flame Shock cast excepted), else a trinket's when nothing else explains it.
local function spellProc(e)
    local at, shock = e.at, flameShock(e.t)
    if (at.family == "flametongue" and e.school == FIRE and not shock)
        or (at.family == "frostbrand" and e.school == FROST) then
        add("procs", at.family)
        return "proc"
    end
    return trinketProc(e.school, shock, at)
end

-- Settles the pending spell WOUNDs: with own (an own WOUND's GetTime) every one still pending was within PROC
-- before it and counts; else (t a decided event's GetTime, nil to settle them all) each more than PROC before t had
-- no own hit near it and is foreign.
local function settle(t, own)
    while pending[1] and (own or not t or t - pending[1].t > PROC) do
        local p = table.remove(pending, 1)
        if own then
            trace(p, own - p.t, spellProc(p))
        else
            trace(p, p.before, "foreign")
        end
    end
end

-- An own swing outcome (main, off, or a Windfury extra attack under a Windfury family); returns what it was taken as.
local function ownSwing(e)
    local at = e.at
    if e.kind == "extra" then
        if e.action == "WOUND" then
            addTrinket("hits", at.trinketSet)
        end
        if burst then
            burst.extra = burst.extra + 1
        else
            burst = { extra = 1, family = at.family, totemUp = at.totemUp, since = e.cast,
                sized = at.family == "windfury" and at.totemUp and not at.offhand }
        end
        return "extra"
    end
    closeBurst()
    local avoid = AVOID[e.action]
    if avoid then
        ns.Debug.Log(("procs: avoid %s school %s"):format(e.action, tostring(e.school)))
        add(avoid, at.family)
        return avoid
    elseif e.action == "WOUND" then
        add("hits", at.family)
        addTrinket("hits", at.trinketSet)
        return "hit"
    end
    return "swing"
end

-- Swing.Listen's listener: counts one decided target event while auto attack is on, by the state when it arrived,
-- and traces it. A burst begun under another family than the event's closes first.
local function onSwing(t, kind, action, school, info)
    local at = stateAt(t)
    if not (button and attacking and (at.family or at.trinketSet)) then
        return
    end
    local e = { t = t, kind = kind, action = action, school = school, info = info, cast = sinceCast(t), at = at }
    settle(t)
    if burst and burst.family ~= at.family then
        closeBurst()
    end
    local own = lastOwn - t
    local as
    if kind == "main" or kind == "off" or (kind == "extra" and IS_WINDFURY[at.family]) then
        as = ownSwing(e)
        if action == "WOUND" then
            lastOwn = t
            settle(nil, t)
        end
    elseif kind == "spell" and action == "WOUND" and type(school) == "number" and school ~= PHYSICAL then
        if own >= -PROC then
            as = spellProc(e)
        else
            e.before = own
            pending[#pending + 1] = e
            return
        end
    elseif kind == "extra" then
        as = "foreign"
    else
        as = kind == "spell" and "none" or kind
    end
    trace(e, own, as)
end

-- UNIT_COMBAT, UNIT_SPELLCAST_SUCCEEDED, PLAYER_ENTER_COMBAT, PLAYER_LEAVE_COMBAT, UNIT_INVENTORY_CHANGED,
-- PLAYER_TOTEM_UPDATE and PLAYER_EQUIPMENT_CHANGED, forwarded by Tandem's frame for a Shaman; counts only while auto
-- attack is on. A target UNIT_COMBAT only snapshots the state that will decide it (no counting: Swing hands the event
-- over later). Leaving combat first has Swing decide its queued events, whichever frame got the event first.
function Procs.OnEvent(event, unit, _, a3)
    if not button then
        return
    end
    if event == "PLAYER_ENTER_COMBAT" then
        attacking = true
        fight, trinketFight = zero(), { hits = 0, schools = {} }
        lastOwn, pending = -math.huge, {}
        readEnchant()
        readTrinkets()
    elseif event == "PLAYER_LEAVE_COMBAT" then
        ns.Swing.Flush()
        settle()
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
            local t = now()
            casts[#casts + 1] = t
            if #casts > CASTS then
                table.remove(casts, 1)
            end
            local name = spellName(Safe(a3))
            if name and name == spellName(FLAME_SHOCK_SPELL) then
                flameShocks[#flameShocks + 1] = t
                if #flameShocks > CASTS then
                    table.remove(flameShocks, 1)
                end
            end
        end
    elseif event == "UNIT_COMBAT" then
        if Safe(unit) == "target" then
            local t = now()
            while snaps[1] and snaps[1].t < t - SNAPSHOTS do
                table.remove(snaps, 1)
            end
            snaps[#snaps + 1] = snapshot(t)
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

-- PLAYER_LOGIN: for a Shaman with the feature's client parts, makes the icon, registers Procs.EVENTS on frame
-- (Tandem's) and listens to Swing's decided target events; true when it did.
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
    ns.Swing.Listen(onSwing)
    readEnchant()
    readTrinkets()
    return true
end

ns.Layout.OnChange(function(isOn)
    layoutOn = isOn
    render()
    renderTrinket()
end)
