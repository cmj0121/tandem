local _, ns = ...

-- The Shaman's icons in the centre column's hint row (HintRow, PLAN D4), each with a yellow glow 1.8 times its size,
-- fading in and hiding at once. The Maelstrom Weapon icon while Maelstrom Weapon makes Lightning Bolt instant.
-- Forever's overlay events are unusable, but C_Spell.GetSpellInfo(403).castTime reads plainly in combat and drops
-- 300 ms a stack, to 0 at five (Maelstrom probe, 2026-11-20), so it shows only while that cast time is a plain 0 and
-- the bolt is known; a missing, secret or raising read hides it. Stormstrike's icon, while Stormstrike is known and
-- ready. Its cooldown is read when plain (out of combat), and its length remembered; in combat the cooldown is secret,
-- so readiness comes from the last Stormstrike cast seen plus that length (else STRIKE_LENGTH). Both show in combat
-- only. The shield icon: while Lightning Shield (any rank, by name) or Water Shield is known and neither is on the
-- player, alive, in and out of combat, glowing in combat only. In the row, left to right: shield, Stormstrike,
-- Maelstrom. Forever's aura API raises in combat, so the buff is scanned only out of combat: at login, on the player's
-- UNIT_AURA and on combat end (retried once 0.5 s later if that read raises), remembering the shield's aura instance
-- id. In combat a shield cast marks it on with the id unknown; UNIT_AURA's addedAuras relearns the id and its removal
-- marks it off. Charges also count it down, id known or not: the scan sets them from the shield's applications (plain
-- read) and keeps the most seen as maxCharges (else 3), a cast sets maxCharges, and in combat each of the player's
-- UNIT_COMBAT WOUNDs takes one, physical (school 1) only for Lightning Shield, any school for Water Shield; at 0 it is
-- off. Combat end scans again. No aura API is called in combat or from the ticker.
-- The player's UNIT_AURA, UNIT_COMBAT and casts go on this module's own event frame so Tandem's other aura handlers
-- stay as they were; combat start and end come from Tandem's frame through Maelstrom.OnEvent; a ticker reads every
-- TICK seconds while in combat or an icon shows.
local Maelstrom = {}
ns.Maelstrom = Maelstrom

local BOLT = 403
local STORMSTRIKE = 17364
-- The Maelstrom Weapon buff (seen by the probe as 「氣漩武器」) and the other candidate id, whose icon the icon shows.
local MAELSTROM = 408505
local MAELSTROM_ALT = 408498
-- Stormstrike's cooldown when no plain read gave one, and the longest a global cooldown lasts.
local STRIKE_LENGTH = 20
local GCD = 1.5
local LIGHTNING_SHIELD = 324
local WATER_SHIELD = 408510
local MAX_AURAS = 40
local RETRY = 0.5
-- The glow's size at the hint row's 36 px (1.8 times).
local GLOW = 65
local FADE = 0.15
local TICK = 0.2
local GLOW_TEXTURE = "Interface\\Buttons\\UI-ActionButton-Border"
local EVENTS = { "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED" }
local UNIT_EVENTS = { "UNIT_AURA", "UNIT_SPELLCAST_SUCCEEDED", "UNIT_COMBAT" }
local PHYSICAL = 1

local call = ns.Store.Call
local registered = {}
-- Each icon: its frame name, place in the hint row and texture ids in order of preference; frame and visible once
-- made.
local maelstrom = { name = "TandemMaelstromIcon", order = 3, textures = { MAELSTROM, MAELSTROM_ALT, BOLT } }
local strike = { name = "TandemStormstrikeIcon", order = 2, textures = { STORMSTRIKE } }
local shield = { name = "TandemShieldIcon", order = 1, textures = { LIGHTNING_SHIELD, WATER_SHIELD },
    preferKnown = true }
-- The last Stormstrike cast's GetTime, and its cooldown length from the last plain read.
local lastStrike, strikeLength
-- Whether a shield is on the player (nil until first read, counted as on), the remembered shield's aura instance id,
-- whether that id came from addedAuras since the last removal or scan, and whether this combat's secret updateInfo
-- was logged.
local shielded, shieldInstance, shieldLearnt, secretLogged
-- Whether the shield on is Water Shield, its charges left, and the most applications seen on a shield.
local water, charges
local maxCharges = 3
local events, ticker

local function api(t, key)
    return type(t) == "table" and t[key] or nil
end

-- Returns t[key] passed through Store.Safe, or nil when indexing raises.
local function field(t, key)
    local ok, v = pcall(function()
        return t[key]
    end)
    return ok and ns.Store.Safe(v) or nil
end

local function known(id)
    return call(_G.IsPlayerSpell, id) == true or call(_G.IsSpellKnown, id) == true
end

local function inCombat()
    return call(_G.InCombatLockdown) == true
end

-- Returns whether Lightning Bolt's cast time reads a plain 0.
local function instant()
    local info = call(api(_G.C_Spell, "GetSpellInfo"), BOLT)
    if type(info) ~= "table" then
        return false
    end
    local castTime = field(info, "castTime")
    return type(castTime) == "number" and castTime == 0
end

-- Returns whether Stormstrike is off cooldown: from a plain cooldown read, which also remembers its length, else from
-- the last cast seen plus that length. A global cooldown alone is read by the timer, since right after a cast the
-- read can show it before Stormstrike's own cooldown.
local function strikeReady()
    local cd = call(api(_G.C_Spell, "GetSpellCooldown"), STORMSTRIKE)
    if type(cd) == "table" then
        local start, duration = field(cd, "startTime"), field(cd, "duration")
        if type(start) == "number" and type(duration) == "number" then
            if start == 0 then
                return true
            end
            if duration > GCD then
                strikeLength = duration
                return false
            end
        end
    end
    if not lastStrike then
        return true
    end
    local now = call(_G.GetTime)
    return type(now) == "number" and now >= lastStrike + (strikeLength or STRIKE_LENGTH)
end

-- Returns the first of the icon's spell ids' textures the client gives; for an icon marking preferKnown, a known
-- spell's first.
local function texture(item)
    for pass = item.preferKnown and 1 or 2, 2 do
        for _, id in ipairs(item.textures) do
            local found = (pass == 2 or known(id))
                and (call(api(_G.C_Spell, "GetSpellTexture"), id) or call(_G.GetSpellTexture, id))
            if found then
                return found
            end
        end
    end
end

-- Makes the icon's hidden frame in the hint row, the first time it is to show.
local function make(item)
    local f = CreateFrame("Frame", item.name, _G.UIParent)
    f:SetFrameStrata("HIGH")
    call(f.EnableMouse, f, false)
    ns.HintRow.Add(f, item.order)
    local art = f:CreateTexture(nil, "ARTWORK")
    art:SetAllPoints(f)
    art:SetTexture(texture(item))
    local glow = f:CreateTexture(nil, "OVERLAY")
    item.glow = glow
    glow:SetTexture(GLOW_TEXTURE)
    call(glow.SetBlendMode, glow, "ADD")
    call(glow.SetVertexColor, glow, 1, 0.9, 0.2)
    glow:SetSize(GLOW, GLOW)
    glow:SetPoint("CENTER", f, "CENTER", 0, 0)
    local fade = call(f.CreateAnimationGroup, f)
    local alpha = fade and call(fade.CreateAnimation, fade, "Alpha")
    if alpha then
        call(alpha.SetFromAlpha, alpha, 0)
        call(alpha.SetToAlpha, alpha, 1)
        call(alpha.SetDuration, alpha, FADE)
        item.fade = fade
    end
    f:Hide()
    item.frame, item.visible = f, false
end

local function hide(item)
    if not item.visible then
        return
    end
    item.visible = false
    if item.fade then
        call(item.fade.Stop, item.fade)
    end
    call(item.frame.Hide, item.frame)
end

local function show(item)
    if not item.frame then
        make(item)
    end
    if item.visible then
        return
    end
    item.visible = true
    call(item.frame.Show, item.frame)
    if item.fade then
        call(item.fade.Play, item.fade)
    end
end

-- Shows or hides the icon; a shown icon's glow follows glowing.
local function set(item, shown, glowing)
    if shown then
        show(item)
        if glowing then
            call(item.glow.Show, item.glow)
        else
            call(item.glow.Hide, item.glow)
        end
    else
        hide(item)
    end
end

local function spellName(id)
    return field(call(api(_G.C_Spell, "GetSpellInfo"), id), "name")
end

-- Returns whether a plain spell id or name is a shield's: by id, or by the shields' names, so every rank matches.
local function isShield(id, name)
    if id == LIGHTNING_SHIELD or id == WATER_SHIELD then
        return true
    end
    if type(name) ~= "string" then
        name = type(id) == "number" and spellName(id) or nil
    end
    return type(name) == "string" and (name == spellName(LIGHTNING_SHIELD) or name == spellName(WATER_SHIELD))
end

local function isWater(id, name)
    if type(name) ~= "string" then
        name = type(id) == "number" and spellName(id) or nil
    end
    return id == WATER_SHIELD or (type(name) == "string" and name == spellName(WATER_SHIELD))
end

-- Remembers the shield on and its charges: a plain applications count, else maxCharges.
local function charge(id, name, applications)
    water = isWater(id, name)
    if type(applications) == "number" and applications > 0 then
        maxCharges = math.max(maxCharges, applications)
        charges = applications
    else
        charges = maxCharges
    end
end

local function setShield(on, via)
    if shielded ~= on and ns.Debug.IsOn() then
        ns.Debug.Log("shield: " .. (on and "on" or "off") .. " via " .. via)
    end
    shielded = on
end

local function knowsShield()
    return known(LIGHTNING_SHIELD) or known(WATER_SHIELD)
end

-- Scans the player's buffs for a shield, out of combat and while one is known, remembering its aura instance id;
-- returns false when not read (in combat, the client raised or a present buff reads secret).
local function scanShield(via)
    if inCombat() then
        return false
    end
    if not knowsShield() then
        return true
    end
    local byIndex = field(_G.C_UnitAuras, "GetAuraDataByIndex")
    for i = 1, MAX_AURAS do
        local ok, present, id, name, instance, applications
        if type(byIndex) == "function" then
            local aura
            ok, aura = pcall(byIndex, "player", i, "HELPFUL")
            present = ok and type(aura) ~= "nil"
            aura = ok and ns.Store.Safe(aura) or nil
            id, name, instance = field(aura, "spellId"), field(aura, "name"), field(aura, "auraInstanceID")
            applications = field(aura, "applications")
        else
            local spellId
            ok, name, _, applications, _, _, _, _, _, _, spellId = pcall(_G.UnitBuff, "player", i)
            present = ok and type(name) ~= "nil"
            name, id = ok and ns.Store.Safe(name) or nil, ok and ns.Store.Safe(spellId) or nil
            applications = ok and ns.Store.Safe(applications) or nil
        end
        if not ok or (present and name == nil and id == nil) then
            return false
        end
        if not present then
            break
        end
        if isShield(id, name) then
            shieldInstance, shieldLearnt = instance, false
            charge(id, name, applications)
            setShield(true, via)
            return true
        end
    end
    shieldInstance, shieldLearnt = nil, false
    setShield(false, via)
    return true
end

local function secretInfo()
    if not secretLogged and ns.Debug.IsOn() then
        ns.Debug.Log("shield: updateInfo secret")
    end
    secretLogged = true
end

-- In combat, from the player's UNIT_AURA updateInfo: an added shield relearns its instance id, the remembered id's
-- removal marks the shield off. No aura API is called.
local function auraUpdate(raw)
    local info = ns.Store.Safe(raw)
    if type(info) ~= "table" then
        if type(raw) ~= "nil" and info == nil then
            secretInfo()
        end
        return
    end
    local added = field(info, "addedAuras")
    for i = 1, type(added) == "table" and MAX_AURAS or 0 do
        local aura = field(added, i)
        if aura == nil then
            break
        end
        local id, name = field(aura, "spellId"), field(aura, "name")
        if id == nil and name == nil then
            secretInfo()
        elseif isShield(id, name) then
            shieldInstance, shieldLearnt = field(aura, "auraInstanceID"), true
            setShield(true, "added")
        end
    end
    local removed = field(info, "removedAuraInstanceIDs")
    for i = 1, type(removed) == "table" and MAX_AURAS or 0 do
        local instance = field(removed, i)
        if instance == nil then
            break
        end
        if shieldInstance ~= nil and instance == shieldInstance then
            shieldInstance, shieldLearnt = nil, false
            setShield(false, "removed")
        end
    end
end

-- In combat, a WOUND on the player takes one charge of the shield on: Lightning Shield's from a physical hit only.
local function wound(action, school)
    if shielded ~= true or type(charges) ~= "number" or not inCombat() or action ~= "WOUND" then
        return
    end
    if not water and school ~= PHYSICAL then
        return
    end
    charges = math.max(charges - 1, 0)
    if ns.Debug.IsOn() then
        ns.Debug.Log("shield: charge " .. charges .. " left via school " .. tostring(school or "?"))
    end
    if charges == 0 then
        shieldInstance, shieldLearnt = nil, false
        setShield(false, "charges")
    end
end

local function update()
    local combat = inCombat()
    set(maelstrom, combat and known(BOLT) and instant(), true)
    -- Read out of combat too, where the cooldown is plain and its length is learnt; shown in combat only.
    local ready = known(STORMSTRIKE) and strikeReady()
    set(strike, combat and ready, true)
    set(shield, shielded == false and knowsShield() and call(_G.UnitIsDeadOrGhost, "player") ~= true, combat)
end

local function safely()
    local ok, err = pcall(update)
    if not ok and ns.Debug.IsOn() then
        local okText, text = pcall(tostring, err)
        ns.Debug.Log("maelstrom: update error " .. (okText and type(text) == "string" and text or "?"))
    end
end

local function tick()
    if maelstrom.visible or strike.visible or shielded == false or inCombat() then
        safely()
    end
end

-- The player's UNIT_AURA, UNIT_COMBAT and casts, on this module's own frame; a Stormstrike cast starts its own
-- cooldown timer, a shield cast in combat marks the shield on with maxCharges, its instance id unknown unless
-- addedAuras gave it just before; UNIT_AURA scans the buffs out of combat and reads its updateInfo in combat;
-- UNIT_COMBAT takes charges.
local function onUnitEvent(_, event, unit, arg, spellId, _, school)
    if ns.Store.Safe(unit) ~= "player" then
        return
    end
    if event == "UNIT_SPELLCAST_SUCCEEDED" then
        spellId = ns.Store.Safe(spellId)
        if spellId == STORMSTRIKE then
            local now = call(_G.GetTime)
            lastStrike = type(now) == "number" and now or lastStrike
        elseif spellId ~= nil and inCombat() and isShield(spellId) then
            if not shieldLearnt then
                shieldInstance = nil
            end
            shieldLearnt = false
            charge(spellId)
            setShield(true, "cast")
        end
    elseif event == "UNIT_AURA" then
        if inCombat() then
            pcall(auraUpdate, arg)
        else
            pcall(scanShield, "aura")
        end
    elseif event == "UNIT_COMBAT" then
        pcall(wound, ns.Store.Safe(arg), ns.Store.Safe(school))
    end
    safely()
end

-- Combat end: scans the buffs again, retrying once RETRY seconds later if that read fails.
local function regen()
    secretLogged = nil
    local ok, read = pcall(scanShield, "regen")
    if ok and read then
        return
    end
    local after = field(_G.C_Timer, "After")
    if type(after) == "function" then
        pcall(after, RETRY, function()
            pcall(scanShield, "regen")
            safely()
        end)
    end
end

-- Reads the icons again on combat start and end, which Tandem's frame forwards; other events are ignored.
function Maelstrom.OnEvent(event)
    if registered[event] then
        if event == "PLAYER_REGEN_ENABLED" then
            regen()
        end
        safely()
    end
end

-- PLAYER_LOGIN: for a Shaman, registers combat start and end on frame (Tandem's), the player's UNIT_AURA, UNIT_COMBAT
-- and casts on this module's own frame, and starts the ticker, once; other classes get nothing.
function Maelstrom.OnLogin(frame)
    local _, classFile = call(_G.UnitClass, "player")
    if ticker or events or classFile ~= "SHAMAN" then
        return
    end
    for _, event in ipairs(EVENTS) do
        registered[event] = ns.Store.RegisterEvent(frame, event) or nil
    end
    events = CreateFrame("Frame", "TandemMaelstromEvents")
    for _, event in ipairs(UNIT_EVENTS) do
        ns.Store.RegisterUnitEvent(events, event, "player")
    end
    events:SetScript("OnEvent", onUnitEvent)
    local newTicker = api(_G.C_Timer, "NewTicker")
    if type(newTicker) == "function" then
        local ok, t = pcall(newTicker, TICK, tick)
        ticker = ok and t or nil
    end
    pcall(scanShield, "login")
    safely()
end
