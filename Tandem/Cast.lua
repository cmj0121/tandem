local _, ns = ...

-- The player's global cooldown, as state only (no frames): Swing owns the event frame and feeds this module the
-- player's cast events, then asks Cast.Gcd for the seconds left. Forever keeps spell cooldowns secret in combat, so
-- the GCD is worked out from the cast events:
-- - only a cast the player pressed counts: UNIT_SPELLCAST_SENT marks one, and a START or SUCCEEDED starts a GCD only
--   when a SENT for the same spell id came within PRESSED seconds before it; procs, trinket and potion effects, Auto
--   Shot and wand repeats get no SENT. A SENT whose spell id is secret is a press of an unknown spell: any START or
--   SUCCEEDED within PRESSED seconds of it counts (`gcd: secret SENT` logged once). While no SENT at all has been
--   seen this session (the event may be missing) every START or SUCCEEDED counts, and `gcd: no SENT` is logged once;
-- - a cast-time spell starts its GCD at UNIT_SPELLCAST_START, an instant at UNIT_SPELLCAST_SUCCEEDED; the SUCCEEDED
--   that ends a started cast starts none;
-- - the length is GetSpellBaseCooldown's second return (ms), remembered per spell id on every plain read; a secret or
--   missing read uses that memory, and a spell never read plainly gets DEFAULT seconds (logged once); 0 means the
--   spell is off the GCD and starts none;
-- - an on-next-swing ability (Heroic Strike, Cleave, Maul, Raptor Strike) starts none;
-- - UNIT_SPELLCAST_FAILED or _INTERRUPTED with the started cast's castGUID ends the GCD that cast started. When
--   either GUID is secret only an INTERRUPTED for the same spell id does: a FAILED may be a second press of the same
--   spell during the cast, which leaves the cast running.
-- Every event reaches Cast.OnEvent as (event, unit, castGUID, spellID). The client sends UNIT_SPELLCAST_SENT as
-- (unit, target, castGUID, spellID) instead: Swing.OnEvent, the one caller, drops the target before forwarding.
local Cast = {}
ns.Cast = Cast

-- Seconds: the GCD of a spell whose base cooldown never read plainly.
local DEFAULT = 1.5
-- Seconds: a START or SUCCEEDED this long after its SENT is still that press.
local PRESSED = 1
-- The on-next-swing abilities, by their first rank's id; matched by name so every rank counts.
local NEXT_SWING = { 78, 845, 6807, 2973 }

local call, Safe = ns.Store.Call, ns.Store.Safe
-- GetTime of the last SENT per spell id and of the last SENT with a secret id; whether any SENT was seen.
local sent, sentUnknown, anySent = {}, nil, false
-- The GCD length in seconds per spell id, from plain reads.
local lengths = {}
-- The cast-time cast under way: { id, guid }.
local casting
-- The running GCD: { start, length, cast = the casting entry that started it, nil for an instant }.
local gcd
local loggedNoSent, loggedSecretSent, loggedDefault

local function now()
    local t = call(_G.GetTime)
    return type(t) == "number" and t or 0
end

local function spellName(id)
    if type(id) ~= "number" then
        return nil
    end
    local spell = _G.C_Spell
    local name = call(type(spell) == "table" and spell.GetSpellName or nil, id)
    if name == nil then
        name = call(_G.GetSpellInfo, id)
    end
    return type(name) == "string" and name or nil
end

-- Cast.NextSwing(spellID) -> boolean: the spell is an on-next-swing ability, at any rank.
function Cast.NextSwing(id)
    local name = spellName(id)
    if not name then
        return false
    end
    for _, first in ipairs(NEXT_SWING) do
        if id == first or name == spellName(first) then
            return true
        end
    end
    return false
end

-- Whether the player pressed the spell: a SENT for it, or one with a secret id, within PRESSED seconds; anything while
-- no SENT was ever seen.
local function pressed(id, t)
    if not anySent then
        if not loggedNoSent then
            loggedNoSent = true
            ns.Debug.Log("gcd: no SENT")
        end
        return true
    end
    local at = sent[id]
    if at and t - at <= PRESSED then
        return true
    end
    return sentUnknown ~= nil and t - sentUnknown <= PRESSED
end

-- The spell's GCD in seconds; 0 when it is off the GCD.
local function length(id)
    local _, ms = call(_G.GetSpellBaseCooldown, id)
    if type(ms) == "number" then
        lengths[id] = ms / 1000
    elseif not lengths[id] then
        if not loggedDefault then
            loggedDefault = true
            ns.Debug.Log(("gcd: base cooldown unreadable, %.1f s"):format(DEFAULT))
        end
        return DEFAULT
    end
    return lengths[id]
end

local function start(id, t, cast)
    if Cast.NextSwing(id) or not pressed(id, t) then
        return
    end
    local seconds = length(id)
    if seconds > 0 then
        gcd = { start = t, length = seconds, cast = cast }
    end
end

-- Cast.OnEvent(event, unit, castGUID, spellID): the player's UNIT_SPELLCAST_SENT, _START, _SUCCEEDED, _FAILED and
-- _INTERRUPTED; other units and events are ignored.
function Cast.OnEvent(event, unit, castGUID, spellID)
    if Safe(unit) ~= "player" then
        return
    end
    local id, guid = Safe(spellID), Safe(castGUID)
    local t = now()
    if event == "UNIT_SPELLCAST_SENT" then
        anySent = true
        if type(id) == "number" then
            sent[id] = t
        else
            sentUnknown = t
            if not loggedSecretSent then
                loggedSecretSent = true
                ns.Debug.Log("gcd: secret SENT")
            end
        end
    elseif type(id) ~= "number" then
        return
    elseif event == "UNIT_SPELLCAST_START" then
        casting = { id = id, guid = guid }
        start(id, t, casting)
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
        if casting and casting.id == id then
            casting = nil
        else
            start(id, t)
        end
    elseif event == "UNIT_SPELLCAST_FAILED" or event == "UNIT_SPELLCAST_INTERRUPTED" then
        if not casting or casting.id ~= id then
            return
        end
        if guid ~= nil and casting.guid ~= nil then
            if guid ~= casting.guid then
                return
            end
        elseif event == "UNIT_SPELLCAST_FAILED" then
            return
        end
        if gcd and gcd.cast == casting then
            gcd = nil
        end
        casting = nil
    end
end

-- Cast.Gcd(now) -> left, length: the seconds left of the running GCD and its length, or nil when none runs.
function Cast.Gcd(t)
    if not gcd then
        return nil
    end
    local left = gcd.length - (t - gcd.start)
    if left <= 0 then
        return nil
    end
    return left, gcd.length
end
