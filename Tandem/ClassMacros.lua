local _, ns = ...

-- The class macros: per class, the macros one flyout button offers (first the Shaman's cure and Stormstrike), each
-- shown while the player knows its spells, and the entry each character last picked.
local ClassMacros = {}
ns.ClassMacros = ClassMacros

local Cure = ns.Cure
local call = ns.Store.Call

-- Attacking is started again after the cast: with too little mana the cast fails and the first start does not hold.
local STORMSTRIKE = "#showtooltip %s\n/targetenemy [noharm][dead]\n/startattack [harm]\n/cast %s\n/startattack [harm]"
-- The same with a second strike on a right click or with Shift, the tooltip following the clause that would cast.
local STORMSTRIKE_PAIR = "#showtooltip\n/targetenemy [noharm][dead]\n/startattack [harm]\n"
    .. "/cast [btn:2][mod:shift] %s; %s\n/startattack [harm]"
-- Nature's Swiftness, then Healing Wave on the friendly living target, else the player; Lightning Bolt instead on a
-- right click or with Shift.
local SWIFT = "#showtooltip\n/cast %s\n/cast [btn:2][mod:shift] %s; [@target,help,nodead][@player] %s"
-- One spell on the friendly living target, else the player.
local FRIENDLY = "#showtooltip\n/cast [@target,help,nodead][@player] %s"
-- The second spell on a right click or with Shift, else the first; the single form while only the first is known.
local PAIR = "#showtooltip\n/cast [btn:2][mod:shift] %s; %s"
local SINGLE = "#showtooltip\n/cast %s"
-- The first spell on a left click or a key press without Shift, the second on a right click or with Shift, each on
-- the friendly living target, else the player; never the mouseover, unlike Cure.lua.
local HEAL = "#showtooltip\n/cast [nobtn:2,nomod:shift,@target,help,nodead][nobtn:2,nomod:shift,@player] %s; "
    .. "[@target,help,nodead][@player] %s"

local ASTRAL_RECALL, HEARTHSTONE = 556, 6948
-- A cooldown this short or shorter is the global cooldown, so the spell counts as ready.
local GCD = 1.5
-- The recall bodies per RecallState: Astral Recall ready, on cooldown, or unreadable (the cast line fails while it
-- is on cooldown and the use line runs), and none for no Hearthstone in the bags. Right click always uses the
-- Hearthstone; in combat, where the macro cannot change, both clicks show and use it, casting Astral Recall only
-- when the Hearthstone cannot be used.
local RECALL = {
    spell = "#showtooltip [combat] item:6948; %s\n/use [combat][btn:2] item:6948\n/cast [combat] %s\n"
        .. "/cast [nocombat,nobtn:2] %s",
    item = "#showtooltip item:6948\n/use item:6948",
    unknown = "#showtooltip [combat] item:6948; %s\n/use [combat][btn:2] item:6948\n/cast [nobtn:2] %s\n"
        .. "/use [nocombat,nobtn:2] item:6948",
    none = "#showtooltip %s\n/use [btn:2] item:6948; %s",
}
local function pair(names)
    if names[2] == nil then
        return SINGLE:format(names[1])
    end
    return PAIR:format(names[2], names[1])
end

-- The spell's localized name at the rank its ID is, "Earth Shock(Rank 1)" with the client's own rank text, so the
-- macro casts that rank, not the highest known; the plain name when the client gives no rank text.
local function ranked(id, name)
    local text = call(C_Spell and C_Spell.GetSpellSubtext, id)
    if type(text) ~= "string" then
        text = call(_G.GetSpellSubtext, id)
    end
    if type(text) == "string" and text ~= "" then
        return ("%s(%s)"):format(name, text)
    end
    return name
end

-- A lead entry's body: names[2] plain and names[1] (first) on a right click or with Shift; names[1] alone while
-- names[2] is unknown.
local function leadPair(first, second)
    if second == nil then
        return SINGLE:format(first)
    end
    return PAIR:format(first, second)
end

-- The totems body for the known calls: Call of the Elements plain, Call of the Ancestors on a right click or with
-- Shift, Call of the Spirits with Alt and Totemic Recall with Ctrl, each clause only while its spell is known.
local function totems(names)
    local clauses = {}
    for _, c in ipairs({ { 4, "[mod:ctrl] " }, { 3, "[mod:alt] " }, { 2, "[btn:2][mod:shift] " } }) do
        if names[c[1]] then
            clauses[#clauses + 1] = c[2] .. names[c[1]]
        end
    end
    clauses[#clauses + 1] = names[1]
    return "#showtooltip\n/cast " .. table.concat(clauses, "; ")
end

-- The first spell on a left click or the key, the second on a right click or with Shift, both on the friendly living
-- target, else the player; the single form while only the first is known.
local function friendlyPair(names)
    if names[2] == nil then
        return FRIENDLY:format(names[1])
    end
    return HEAL:format(names[1], names[2])
end

local function hearthCount()
    local n = call(C_Item and C_Item.GetItemCount, HEARTHSTONE)
    if n == nil then
        n = call(GetItemCount, HEARTHSTONE)
    end
    return n
end

local function hearthIcon()
    return call(C_Item and C_Item.GetItemIconByID, HEARTHSTONE) or call(_G.GetItemIcon, HEARTHSTONE)
end

local function log(text)
    if ns.Debug ~= nil and ns.Debug.IsOn() then
        ns.Debug.Log(text)
    end
end

-- A bag item of this class and subclass is a mount (miscellaneous / mount); only these, as a mount item's spell
-- check would also take the Hearthstone.
local MOUNT_CLASS, MOUNT_SUBCLASS = 15, 5
-- The wolf bodies: Ghost Wolf on a plain click, the mount on a right click or with Shift (out of Ghost Wolf first, as
-- a shapeshifted player cannot mount), and dismounting while mounted; Ghost Wolf alone without a mount.
-- The dismount line comes last, so no [nomounted] line runs on the press that dismounts.
local WOLF = "#showtooltip\n/cast [nomounted,nobtn:2,nomod:shift] %s\n"
    .. "/cancelform [form,btn:2][form,mod:shift]\n%s\n/dismount [mounted]"
local WOLF_ONLY = "#showtooltip\n/cast [nomounted] %s\n/dismount [mounted]"
local MOUNT_LINE = {
    spell = "/cast [nomounted,btn:2][nomounted,mod:shift] %s",
    item = "/use [nomounted,btn:2][nomounted,mod:shift] item:%d",
}
-- The level a player can ride from; below it a missing mount is no news.
local RIDING_LEVEL = 40
local loggedMount, loggedBagItems = nil, {}
-- The mount resolved in this List pass, { kind, value }; List clears it, so the body and the note share one lookup.
local passMount

-- The localized spell name of the first collected journal mount not hidden on this character, or nil; collected, not
-- usable, as usability changes indoors and in combat while the body is rebuilt only on events.
local function journalMount()
    local journal = type(C_MountJournal) == "table" and C_MountJournal or {}
    local ids = call(journal.GetMountIDs)
    if type(ids) ~= "table" then
        return nil
    end
    for _, mountID in ipairs(ids) do
        local _, spellID, _, _, _, _, _, _, _, hidden, isCollected = call(journal.GetMountInfoByID, mountID)
        if isCollected == true and hidden ~= true and type(spellID) == "number" then
            local name = Cure.SpellInfo(spellID)
            if name then
                return name
            end
        end
    end
    return nil
end

-- The ID of the first mount item in bags 0..4, or nil; debug-logs each class 15 bag item once per login.
local function bagMount()
    local c = type(C_Container) == "table" and C_Container or {}
    local numSlots = c.GetContainerNumSlots or _G.GetContainerNumSlots
    local itemID = c.GetContainerItemID or _G.GetContainerItemID
    for bag = 0, 4 do
        local n = call(numSlots, bag)
        for slot = 1, type(n) == "number" and n or 0 do
            local id = call(itemID, bag, slot)
            if type(id) == "number" then
                local classID, subclassID = select(6, call(C_Item and C_Item.GetItemInfoInstant, id))
                if classID == MOUNT_CLASS then
                    if not loggedBagItems[id] then
                        loggedBagItems[id] = true
                        log(("class macros: bag item %d class=%s subclass=%s"):format(id, tostring(classID),
                            tostring(subclassID)))
                    end
                    if subclassID == MOUNT_SUBCLASS then
                        return id
                    end
                end
            end
        end
    end
    return nil
end

-- mount() -> "spell", name | "item", id | nil: the mount the wolf macro summons, a collected journal mount first,
-- else a mount item in the bags, looked up once per List pass. Debug-logs the source once per change.
local function mount()
    if passMount then
        return passMount[1], passMount[2]
    end
    local kind, value = "spell", journalMount()
    if value == nil then
        kind, value = "item", bagMount()
    end
    if value == nil then
        kind = nil
    end
    local line = ("class macros: mount source=%s value=%s"):format(tostring(kind), tostring(value))
    if line ~= loggedMount then
        loggedMount = line
        log(line)
    end
    passMount = { kind, value }
    return kind, value
end

-- The upper trinket on a left click or the key, the lower one on a right click or with Shift.
local TRINKET = "#showtooltip\n/use [btn:2][mod:shift] 14; 13"
local UPPER_TRINKET, LOWER_TRINKET = 13, 14
local NO_ICON = "Interface\\Icons\\INV_Misc_QuestionMark"

local function trinketWorn()
    return call(_G.GetInventoryItemID, "player", UPPER_TRINKET) ~= nil
        or call(_G.GetInventoryItemID, "player", LOWER_TRINKET) ~= nil
end

local function trinketIcon()
    return call(_G.GetInventoryItemTexture, "player", UPPER_TRINKET)
        or call(_G.GetInventoryItemTexture, "player", LOWER_TRINKET) or NO_ICON
end

-- Bear Form from any other form or none; in it (always form 1, the first on the shapeshift bar), attacking and Maul.
-- The ! keeps a repeated press from taking a queued Maul back, and attacking is started again after it as for
-- Stormstrike: with too little rage the cast fails and the first start may not hold.
local BEAR = "#showtooltip [form:1] %s; %s\n/targetenemy [noharm][dead]\n/startattack [harm]\n"
    .. "/cancelform [form,noform:1]\n/cast [noform:1] %s\n/cast [form:1] !%s\n/startattack [harm]"
local BEAR_FORM, DIRE_BEAR_FORM = 5487, 9634

-- The hyperlink of the item the recall macro shows in combat, for the flyout row's combat tooltip.
ClassMacros.COMBAT_LINK = "item:" .. HEARTHSTONE

-- Per class, its entries in display order, bottom-up: the id, the spells it needs known (the first gives the icon),
-- its character macro's name, the debuff types it cures, its description (an enUS locale key) and its macro body
-- for the spells' localized names and the recall state (RecallState); optional = n lets the spells from index n on
-- be unknown, the entry then showing with the known ones before the first unknown (names[n] and on nil); logKnown
-- sparse = n lets each spell from index n on be unknown on its own, names[i] then nil and the others kept; logKnown
-- debug-logs whether each of its spells is known, once per login; noPick keeps its row from becoming the pick;
-- note(names) returns an enUS locale key the tooltip adds, or nil; combat returns whether its body has a combat
-- clause, and combatIcon the icon the row then shows, or nil; lead = n, once names[n] resolves, gives the row
-- spells[n]'s icon and lists names[n] first in its title, the others after in index order; description may also be a
-- function(names) returning the enUS locale key and, for a key with %s, the text put in it. An entry may need no
-- spell (spells = {}): shown() then tells whether it is listed (left out on false or nil), title is the enUS locale
-- key of its row title, used instead of the spell names, and icon() returns its row icon, or nil for the spells'.
ClassMacros.ENTRIES = {
    SHAMAN = {
        {
            id = "cure", spells = { 526, 2870 }, macro = "Tandem Cure", kinds = { "Poison", "Disease" },
            description = "Left-click or your key cures poison, right-click or Shift with your key cures "
                .. "disease",
            body = function(names)
                return Cure.CombinedBody(names[1], names[2])
            end,
        },
        {
            id = "totems", spells = { 66842, 66843, 66844, 36936 }, sparse = 2, macro = "Tandem Totems", kinds = {},
            logKnown = true,
            description = "Left-click casts Call of the Elements, right-click or Shift casts Call of the Ancestors, "
                .. "Alt casts Call of the Spirits, Ctrl casts Totemic Recall",
            body = totems,
        },
        {
            id = "heal", spells = { 8004, 331 }, macro = "Tandem Heal", kinds = {}, logKnown = true,
            description = "Left-click or your key casts Lesser Healing Wave, right-click or Shift with your key casts "
                .. "Healing Wave",
            body = function(names)
                return HEAL:format(names[1], names[2])
            end,
        },
        {
            id = "swift", spells = { 16188, 331, 403 }, macro = "Tandem Swift", kinds = {}, logKnown = true,
            description = "Casts Nature's Swiftness, then Healing Wave on a left click or your key (on your friendly "
                .. "target, else yourself), Lightning Bolt on a right click or Shift with your key",
            body = function(names)
                return SWIFT:format(names[1], names[3], names[2])
            end,
        },
        {
            id = "bolt", spells = { 403, 421 }, optional = 2, macro = "Tandem Bolt", kinds = {}, logKnown = true,
            description = "Left-click or your key casts Lightning Bolt on your target, right-click or Shift with your "
                .. "key casts Chain Lightning",
            body = pair,
            note = function(names)
                return names[2] == nil and "Chain Lightning not learned yet" or nil
            end,
        },
        {
            id = "shocks", spells = { 8042, 8050 }, optional = 2, macro = "Tandem Shocks", kinds = {}, logKnown = true,
            description = "Left-click or your key casts Earth Shock on your target, right-click or Shift with your key "
                .. "casts Flame Shock",
            body = pair,
            note = function(names)
                return names[2] == nil and "Flame Shock not learned yet" or nil
            end,
        },
        {
            id = "rank1", spells = { 8042, 8056 }, optional = 2, macro = "Tandem Rank1", kinds = {}, logKnown = true,
            description = "Left-click or your key casts rank 1 Earth Shock on your target, right-click or Shift with "
                .. "your key casts rank 1 Frost Shock",
            body = function(names)
                return pair({ ranked(8042, names[1]), names[2] and ranked(8056, names[2]) })
            end,
            note = function(names)
                return names[2] == nil and "Frost Shock not learned yet" or nil
            end,
        },
        {
            id = "stormstrike", spells = { 17364, 425336 }, optional = 2, macro = "Tandem Stormstrike", kinds = {},
            logKnown = true,
            description = function(names)
                if names[2] then
                    return "Switches to the nearest enemy when your target is missing, dead or friendly (it may be "
                        .. "one not yet fighting), starts attacking and casts Stormstrike, or %s on a right click or "
                        .. "Shift with your key", names[2]
                end
                return "Switches to the nearest enemy when your target is missing, dead or friendly (it may be one "
                    .. "not yet fighting), starts attacking and casts Stormstrike"
            end,
            body = function(names)
                if names[2] then
                    return STORMSTRIKE_PAIR:format(names[2], names[1])
                end
                return STORMSTRIKE:format(names[1], names[1])
            end,
        },
        {
            id = "shield", spells = { 324, 408510 }, optional = 2, lead = 2, macro = "Tandem Shield", kinds = {},
            logKnown = true,
            description = function(names)
                if names[2] then
                    return "Left-click or your key casts Water Shield, right-click or Shift with your key casts "
                        .. "Lightning Shield"
                end
                return "Left-click or your key casts Lightning Shield, right-click or Shift with your key casts "
                    .. "Water Shield"
            end,
            body = function(names)
                return leadPair(names[1], names[2])
            end,
            note = function(names)
                return names[2] == nil and "Water Shield not learned yet" or nil
            end,
        },
        {
            id = "ground", spells = { 8143, 8177 }, optional = 2, lead = 2, macro = "Tandem Ground", kinds = {},
            logKnown = true,
            description = function(names)
                if names[2] then
                    return "Left-click or your key casts Grounding Totem, right-click or Shift with your key casts "
                        .. "Tremor Totem"
                end
                return "Left-click or your key casts Tremor Totem, right-click or Shift with your key casts "
                    .. "Grounding Totem"
            end,
            body = function(names)
                return leadPair(names[1], names[2])
            end,
            note = function(names)
                return names[2] == nil and "Grounding Totem not learned yet" or nil
            end,
        },
        {
            id = "trinket", spells = {}, macro = "Tandem Trinket", kinds = {}, title = "Trinket",
            shown = trinketWorn, icon = trinketIcon,
            description = "Left-click or your key uses your upper trinket, right-click or Shift with your key uses "
                .. "your lower trinket",
            body = function()
                return TRINKET
            end,
        },
        {
            id = "water", spells = { 131, 546 }, optional = 2, macro = "Tandem Water", kinds = {}, logKnown = true,
            description = "Left-click or your key casts Water Breathing, right-click or Shift with your key casts "
                .. "Water Walking, on your friendly target, else yourself",
            body = friendlyPair,
            note = function(names)
                return names[2] == nil and "Water Walking not learned yet" or nil
            end,
        },
        {
            id = "wolf", spells = { 2645 }, macro = "Tandem Wolf", kinds = {}, logKnown = true,
            description = "Left-click or your key casts Ghost Wolf; right-click summons your mount, leaving Ghost Wolf "
                .. "first (Shift with your key too); while mounted it dismounts",
            body = function(names)
                local kind, value = mount()
                if kind == nil then
                    return WOLF_ONLY:format(names[1])
                end
                return WOLF:format(names[1], MOUNT_LINE[kind]:format(value))
            end,
            note = function()
                if mount() ~= nil then
                    return nil
                end
                local level = tonumber((call(_G.UnitLevel, "player")))
                return level ~= nil and level >= RIDING_LEVEL and "No mount found" or nil
            end,
        },
        {
            id = "recall", spells = { ASTRAL_RECALL }, macro = "Tandem Recall", kinds = {}, noPick = true,
            description = "Left-click casts Astral Recall, or uses your Hearthstone while it is on cooldown; "
                .. "right-click uses your Hearthstone; in combat both use your Hearthstone",
            body = function(names, state)
                if hearthCount() == 0 then
                    state = "none"
                end
                return RECALL[state]:format(names[1], names[1], names[1])
            end,
            note = function()
                return hearthCount() == 0 and "No Hearthstone in your bags" or nil
            end,
            combat = function()
                return hearthCount() ~= 0
            end,
            combatIcon = hearthIcon,
        },
    },
    DRUID = {
        {
            id = "bear", spells = { 6807, BEAR_FORM, DIRE_BEAR_FORM }, sparse = 2, macro = "Tandem Bear", kinds = {},
            logKnown = true,
            shown = function()
                return Cure.Known(BEAR_FORM) or Cure.Known(DIRE_BEAR_FORM)
            end,
            description = "Casts Bear Form (Dire Bear Form once known), leaving another form first, and starts "
                .. "attacking; in bear form attacks and casts Maul, switching to the nearest enemy when your target "
                .. "is missing, dead or friendly (it may be one not yet fighting)",
            body = function(names)
                local form = names[3] or names[2]
                return BEAR:format(names[1], form, form, names[1])
            end,
        },
    },
}

local loggedKnown, loggedRecall = {}, nil

-- Debug-logs, once per login, whether each of the logKnown entry's spells is known.
local function logKnown(e)
    if not e.logKnown or loggedKnown[e.id] then
        return
    end
    loggedKnown[e.id] = true
    for _, id in ipairs(e.spells) do
        local known = tostring(Cure.Known(id))
        if #e.spells == 1 then
            log(("class macros: %s known=%s"):format(e.id, known))
        else
            log(("class macros: %s %d known=%s"):format(e.id, id, known))
        end
    end
end

-- The localized names of the entry's spells and its first spell's icon, or nil when one is unknown or unnamed; for
-- an optional entry the names before its first unknown or unnamed optional spell, for a sparse one every known and
-- named spell's at its index.
local function resolve(e)
    logKnown(e)
    local names, icon = {}, nil
    for i, id in ipairs(e.spells) do
        local known = Cure.Known(id)
        local name, spellIcon = Cure.SpellInfo(id)
        if not (known and name) then
            if e.optional and i >= e.optional then
                break
            end
            if not (e.sparse and i >= e.sparse) then
                return nil
            end
            name = nil
        end
        names[i] = name
        icon = icon or (name and spellIcon)
    end
    return names, icon
end

-- The names in index order up to n, skipping a sparse entry's unknown ones.
local function present(names, n)
    local out = {}
    for i = 1, n do
        out[#out + 1] = names[i]
    end
    return out
end

-- The row's title and icon: for a lead entry whose lead spell resolved, that spell's name first and its own icon.
local function lead(e, names, icon)
    local n = e.lead
    if not (n and names[n]) then
        return table.concat(present(names, #e.spells), " / "), icon
    end
    local order = { names[n] }
    for i = 1, #e.spells do
        if i ~= n then
            order[#order + 1] = names[i]
        end
    end
    local _, leadIcon = Cure.SpellInfo(e.spells[n])
    return table.concat(order, " / "), leadIcon or icon
end

local function copy(list)
    local out = {}
    for i, v in ipairs(list) do
        out[i] = v
    end
    return out
end

-- The value's type for the debug line, "secret" for a secret one.
local function kind(v)
    if issecretvalue and issecretvalue(v) then
        return "secret"
    end
    return type(v)
end

local function plain(v)
    return not (issecretvalue and issecretvalue(v)) and type(v) == "number"
end

-- ClassMacros.RecallState() -> "spell"|"item"|"unknown", readyAt|nil: whether Astral Recall's cooldown reads 0 (or
-- only the global cooldown), reads more (readyAt is the GetTime it ends at) or cannot be read (a part missing or
-- secret). Debug-logs the raw start and duration types once per state change.
function ClassMacros.RecallState()
    local start, duration
    local cd = call(C_Spell and C_Spell.GetSpellCooldown, ASTRAL_RECALL)
    if type(cd) == "table" then
        start, duration = cd.startTime, cd.duration
    elseif type(GetSpellCooldown) == "function" then
        -- Raw, not through call (which turns a secret into nil), so the debug line tells a secret from a nil.
        local ok, s, d = pcall(GetSpellCooldown, ASTRAL_RECALL)
        if ok then
            start, duration = s, d
        end
    end
    local state, readyAt = "unknown", nil
    if plain(start) and plain(duration) then
        if start == 0 or duration <= GCD then
            state = "spell"
        else
            state, readyAt = "item", start + duration
        end
    end
    if state ~= loggedRecall then
        loggedRecall = state
        log(("class macros: recall state=%s start=%s duration=%s"):format(state, kind(start), kind(duration)))
    end
    return state, readyAt
end

-- ClassMacros.List(classFile, state) -> { entry... }: the class's shown entries in display order, each { id, title
-- (the localized spell names, or the entry's own title), icon, body (the macro's), cast (the body without its
-- #showtooltip line), macro, description (localized), kinds, noPick, note (localized or nil), combat (true or nil),
-- combatIcon (or nil) }, the bodies for the recall state (read now when nil); empty for a class without entries.
function ClassMacros.List(classFile, state)
    local shown = {}
    passMount = nil
    for _, e in ipairs(ClassMacros.ENTRIES[classFile] or {}) do
        local names, icon = resolve(e)
        if names and (e.shown == nil or e.shown()) then
            state = state or ClassMacros.RecallState()
            local note = e.note and e.note(names)
            local body = e.body(names, state)
            local combat = e.combat and e.combat() or nil
            local title, rowIcon = lead(e, names, icon)
            if e.title then
                title = ns.L[e.title]
            end
            rowIcon = e.icon and e.icon() or rowIcon
            local description, descriptionArg = e.description, nil
            if type(description) == "function" then
                description, descriptionArg = description(names)
            end
            shown[#shown + 1] = {
                id = e.id,
                title = title,
                icon = rowIcon,
                body = body,
                cast = (body:gsub("^#showtooltip[^\n]*\n", "")),
                macro = e.macro,
                description = descriptionArg and ns.L[description]:format(descriptionArg)
                    or ns.L[description],
                kinds = copy(e.kinds),
                noPick = e.noPick,
                note = note and ns.L[note] or nil,
                combat = combat,
                combatIcon = combat and e.combatIcon() or nil,
            }
        end
    end
    return shown
end

local function playerClass()
    local _, classFile = call(UnitClass, "player")
    return classFile
end

-- ClassMacros.Pick(state) -> entry|nil: the player's picked shown entry, else the first shown one, never a noPick
-- one; nil when none is shown. state goes to List.
function ClassMacros.Pick(state)
    local list = {}
    for _, e in ipairs(ClassMacros.List(playerClass(), state)) do
        if not e.noPick then
            list[#list + 1] = e
        end
    end
    local key = ns.Weights.CharacterKey()
    local saved = key and ns.Store.Pick(key)
    for _, e in ipairs(list) do
        if e.id == saved then
            return e
        end
    end
    return list[1]
end

-- ClassMacros.SetPick(id) -> saved: saves id, one of the player's class entries, as the character's pick; false
-- when it is no such entry, a noPick one, the character is unknown or the db is read-only.
function ClassMacros.SetPick(id)
    local key = ns.Weights.CharacterKey()
    for _, e in ipairs(ClassMacros.ENTRIES[playerClass()] or {}) do
        if e.id == id and not e.noPick then
            return key ~= nil and ns.Store.SetPick(key, id)
        end
    end
    return false
end
