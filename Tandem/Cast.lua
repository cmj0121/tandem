local _, ns = ...

-- The player's global cooldown and the cast or channel under way, as state only (no frames): Swing owns the event
-- frame and feeds this module the player's cast events, then asks Cast.Gcd and Cast.Casting for the seconds left.
-- Forever keeps spell cooldowns secret in combat, so the GCD is worked out from the cast events:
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
-- The cast (Cast.Casting) is the same record, with its times:
-- - UNIT_SPELLCAST_START reads the cast's start and end from UnitCastingInfo("player"); when those are secret or
--   missing it runs for C_Spell.GetSpellInfo's castTime from now; with neither, or a length of 0, no cast is shown;
-- - UNIT_SPELLCAST_CHANNEL_START reads UnitChannelInfo("player"), and with that unreadable no channel is shown;
-- - which of the three was used (`cast: source=info`, `=spellinfo`, `=none`) is logged once each per session;
-- - UNIT_SPELLCAST_DELAYED and _CHANNEL_UPDATE (pushback) read the times again; a secret read keeps the old end,
--   and past it the cast stays, with nothing left, until it ends;
-- - a cast ends at its UNIT_SPELLCAST_STOP, _SUCCEEDED, _FAILED or _INTERRUPTED (the last two by the GCD's rule
--   above), a channel at UNIT_SPELLCAST_CHANNEL_STOP, _FAILED or _INTERRUPTED: its SUCCEEDED comes as it starts;
-- - an end event may never come (a loading screen, a dropped event), so the record is dropped HELD seconds past its
--   end, or UNREAD seconds after its start when its times could not be read; a cast whose STOP came only waits for
--   the SUCCEEDED, FAILED or INTERRUPTED that comes with it and is dropped STOPPED seconds later, so the record of a
--   cancelled cast cannot swallow a later instant's GCD;
-- - the icon is C_Spell.GetSpellTexture's, else the casting info's.
-- Every event reaches Cast.OnEvent as (event, unit, castGUID, spellID). The client sends UNIT_SPELLCAST_SENT as
-- (unit, target, castGUID, spellID) instead: Swing.OnEvent, the one caller, drops the target before forwarding.
local Cast = {}
ns.Cast = Cast

-- Seconds: the GCD of a spell whose base cooldown never read plainly.
local DEFAULT = 1.5
-- Seconds: a START or SUCCEEDED this long after its SENT is still that press.
local PRESSED = 1
-- Seconds: a cast or channel with no end event is dropped this long past its end, or, with unreadable times, this long
-- after its start; a cast whose STOP came, this long after the STOP.
local HELD, UNREAD, STOPPED = 5, 15, 1
-- The on-next-swing abilities, by their first rank's id; matched by name so every rank counts.
local NEXT_SWING = { 78, 845, 6807, 2973 }

local call, Safe = ns.Store.Call, ns.Store.Safe
-- GetTime of the last SENT per spell id and of the last SENT with a secret id; whether any SENT was seen.
local sent, sentUnknown, anySent = {}, nil, false
-- The GCD length in seconds per spell id, from plain reads.
local lengths = {}
-- The cast or channel under way: { id, guid, channel, at = GetTime of its start event, start, finish = GetTime of
-- its start and end when it is shown, icon, over = GetTime of a cast's STOP: no longer shown, kept for the
-- SUCCEEDED that follows }.
local casting
-- The running GCD: { start, length, cast = the casting entry that started it, nil for an instant }.
local gcd
local loggedNoSent, loggedSecretSent, loggedDefault
local loggedSource = {}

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

local function source(name)
    if not loggedSource[name] then
        loggedSource[name] = true
        ns.Debug.Log("cast: source=" .. name)
    end
end

-- The start and end, in GetTime seconds, and the texture that UnitCastingInfo or UnitChannelInfo gives for the
-- player; no times when they are secret, missing or leave no length.
local function info(read)
    local _, _, texture, from, to = call(read, "player")
    if type(from) == "number" and type(to) == "number" and to > from then
        return from / 1000, to / 1000, texture
    end
    return nil, nil, texture
end

local function texture(id, fallback)
    local spell = _G.C_Spell
    local icon = call(type(spell) == "table" and spell.GetSpellTexture or nil, id)
    if icon == nil then
        icon = fallback
    end
    return (type(icon) == "number" or type(icon) == "string") and icon or nil
end

-- The cast-time spell's length in seconds from C_Spell.GetSpellInfo, or nil.
local function castTime(id)
    local spell = _G.C_Spell
    local data = call(type(spell) == "table" and spell.GetSpellInfo or nil, id)
    local ms = type(data) == "table" and Safe(data.castTime) or nil
    return type(ms) == "number" and ms > 0 and ms / 1000 or nil
end

-- The record of a cast or channel of the spell that starts at t, with its times when they can be read.
local function begin(id, guid, t, channel)
    local from, to, fallback = info(channel and _G.UnitChannelInfo or _G.UnitCastingInfo)
    local seconds = not from and not channel and castTime(id) or nil
    if seconds then
        from, to = t, t + seconds
    end
    source(from and (seconds and "spellinfo" or "info") or "none")
    return { id = id, guid = guid, channel = channel or nil, at = t, start = from, finish = to,
        icon = texture(id, fallback) }
end

-- Drops the record whose end event never came.
local function expire(t)
    if not casting then
        return
    end
    local due = casting.finish and casting.finish + HELD or casting.at + UNREAD
    if t > (casting.over and casting.over + STOPPED or due) then
        casting = nil
    end
end

-- Pushback: takes the running cast's or channel's times again when they read plainly.
local function reread(channel)
    if not casting or casting.over or (casting.channel or false) ~= channel then
        return
    end
    local from, to = info(channel and _G.UnitChannelInfo or _G.UnitCastingInfo)
    if from then
        casting.start, casting.finish = from, to
    end
end

-- Cast.OnEvent(event, unit, castGUID, spellID): the player's UNIT_SPELLCAST_SENT, _START, _DELAYED, _STOP,
-- _SUCCEEDED, _FAILED, _INTERRUPTED, _CHANNEL_START, _CHANNEL_UPDATE and _CHANNEL_STOP; other units and events are
-- ignored.
function Cast.OnEvent(event, unit, castGUID, spellID)
    if Safe(unit) ~= "player" then
        return
    end
    local id, guid = Safe(spellID), Safe(castGUID)
    local t = now()
    expire(t)
    if event == "UNIT_SPELLCAST_DELAYED" or event == "UNIT_SPELLCAST_CHANNEL_UPDATE" then
        reread(event == "UNIT_SPELLCAST_CHANNEL_UPDATE")
        return
    elseif event == "UNIT_SPELLCAST_CHANNEL_STOP" then
        if casting and casting.channel then
            casting = nil
        end
        return
    elseif event == "UNIT_SPELLCAST_STOP" then
        if not casting then
            return
        end
        local same = (id == nil or id == casting.id) and (guid == nil or casting.guid == nil or guid == casting.guid)
        if not casting.channel and same then
            casting.over = t
        end
        return
    end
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
        casting = begin(id, guid, t)
        start(id, t, casting)
    elseif event == "UNIT_SPELLCAST_CHANNEL_START" then
        casting = begin(id, guid, t, true)
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
        if casting and not casting.channel and casting.id == id then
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

-- Cast.Casting(now) -> left, duration, icon, channel: the seconds left of the cast or channel under way (0 once its
-- end has passed with no end event), its length, its spell's icon (nil when unreadable) and whether it is a channel;
-- nil when none runs or its times could not be read.
function Cast.Casting(t)
    expire(t)
    if not casting or casting.over or not casting.start then
        return nil
    end
    return math.max(0, casting.finish - t), casting.finish - casting.start, casting.icon, casting.channel == true
end

-- Cast.CastTime(now) -> boolean: a cast-time cast (one that had a START, not a channel) is under way, whether or not
-- its times could be read.
function Cast.CastTime(t)
    expire(t)
    return casting ~= nil and not casting.over and not casting.channel
end
