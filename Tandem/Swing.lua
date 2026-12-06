local _, ns = ...

-- The swing timer: for every class, a silver bar between the hint row and the distance text, shown while the player
-- is in combat, auto attack is on, or a cast, channel or global cooldown runs, hidden otherwise. With auto attack on
-- (swing mode) it counts down: full at a main-hand swing, it drains to empty at the next one, with the seconds left,
-- turning gold just before it, in Blizzard's tooltip border and casting bar art. With auto attack off (idle mode) it
-- stays empty and blank.
-- A cast or channel with no live swing (cast mode) takes the fill over: the time left of the cast drains to empty in
-- the casting bar's gold, a channel in green, with the seconds left and the spell's icon left of the bar; once the
-- cast's end has passed unseen (a pushback whose new times are secret) it stays empty and blank until the cast ends.
-- A swing is live when auto attack is on and a main-hand swing was seen this fight within LATEST of the period; the
-- choice is made as the cast starts and holds until it ends, save that auto attack going off hands the fill to the
-- cast. With a live swing the fill stays the swing's, and a thin blue marker stands where the cast ends: left of the
-- fill's edge, the cast ends before the next swing. Whether a cast delays the swing on Forever is not known, so the
-- fill drains on regardless, and every swing whose gap from the last one held part of a cast-time cast is logged
-- (`swing: straddle`) with the gap, the period it was expected on and the cast's length; a cast is known there by
-- its start and end events, so one whose times could not be read counts too, with the length measured between them.
-- The bar is a time axis, and a thin white marker on it is the global cooldown (Cast works it and the cast out from
-- the player's cast events, which this module's frame receives and forwards): it travels right to left and reaches
-- the left end when the cooldown is ready, on the fill's own scale, so a marker left of the fill's edge means the
-- cooldown is ready before the next swing or the cast's end. The scale is the swing period in swing mode (the kept
-- speed before the fight's first swing), the cast's length in cast mode and the cooldown's own length in idle mode,
-- so the markers may jump when the mode or the period changes.
-- Forever gives addons no combat log, so swings come from UNIT_COMBAT on the target (seen in game: every swing
-- arrives as a physical WOUND, MISS, DODGE or PARRY with a readable school, the amount secret):
-- - a swing is a physical swing outcome on the target while auto attack is on, not at the instant of one of the
--   player's own casts (Stormstrike, Sinister Strike), which UNIT_SPELLCAST_SUCCEEDED marks; an on-next-swing ability
--   (Heroic Strike, Cleave, Maul, Raptor Strike) replaces a swing, so its cast counts as one;
-- - one that comes sooner than SOONEST of the weapon speed after the last swing is not the main hand's: a Windfury
--   extra attack (0.2-0.3 s later in game) or an off-hand swing; it leaves the bar as it is;
-- - the weapon speed (UnitAttackSpeed) is secret in combat, so it is read out of combat and kept; in combat the bar
--   runs on the gap measured between the last two swings when that gap is within SOONEST..LATEST of the kept speed
--   (Flurry and other haste show up there), else on the kept speed.
-- With two weapons (UnitAttackSpeed's second return, read out of combat and kept like the first, dropped when a
-- change of equipment reads none) the off-hand gets a lane of its own in swing mode: a 4 px dark groove across the
-- bar's bottom, over the fill, and in it, once the off-hand has swung this fight, a 3 px near-white line draining
-- left as its next swing nears, never gold. Nothing tells the hands apart, nor either from a Windfury extra attack,
-- so this is a guess from timing alone: each hand is due one period (measured from its own gaps, as above) after its
-- last swing, a hand may take a swing once SOONEST of its speed has passed since its last, and the swing goes to the
-- hand whose due time is nearest, the main hand on a tie; one neither hand may take is left out. A fight's first
-- swing is the main hand's, and until the off-hand has swung every swing the main hand may take is the main hand's;
-- the off-hand's first is the fight's second swing when it comes within OPENING of the first (same-speed weapons
-- open together), or a swing WINDFURY or more after the last main-hand one that is too soon to be the main hand's,
-- so a Windfury attack between those is left out. Once the off-hand has swung, a swing between OPENING and WINDFURY
-- after a main-hand one is the off-hand's only within DUE of its due time, else a Windfury attack. An on-next-swing
-- ability is always the main hand's, and with two weapons its own hit on the target is left out like any cast's.
-- Any physical damage on the target counts, so another player hitting it skews the bar: it is exact solo only.
-- Display only, no advice.
local Swing = {}
ns.Swing = Swing

local WIDTH, HEIGHT = 200, 20
-- The bar's centre below the screen's centre: under the hint row (HintRow: centre -84, 36 px), above the distance text
-- (RangeText: centre -140, 20 px font); 4 px gaps.
local Y = -116
local PHYSICAL = 1
-- The physical outcomes that are a swing.
local SWING = { WOUND = true, MISS = true, DODGE = true, PARRY = true, BLOCK = true, ABSORB = true, IMMUNE = true,
    EVADE = true, DEFLECT = true, RESIST = true }
-- Seconds: a target event this close after one of the player's casts is that cast's.
local CAST = 0.1
-- A swing gap counts as the weapon's current speed within these fractions of the kept speed; a physical swing sooner
-- than SOONEST of it after the last swing is not a main-hand swing.
local SOONEST, LATEST = 0.7, 1.5
-- Seconds after a main-hand swing, while the off-hand has not swung this fight: a fight's second swing within OPENING
-- of its first is the off-hand's, any other swing sooner than WINDFURY is a Windfury extra attack.
local OPENING, WINDFURY = 0.1, 0.4
-- Seconds: inside that Windfury window, a swing this close to the off-hand's due time is still the off-hand's.
local DUE = 0.2
-- The speed used before any plain read.
local DEFAULT_SPEED = 2.5
-- The theme, Blizzard's own art: the tooltip's silver rounded border round a casting-bar black track, the default
-- status bar texture in silver with the casting bar's spark at its edge; the fill turns WoW's gold before the next
-- swing, for SOON of the period kept within SOON_MIN..SOON_MAX seconds (a slow weapon gets more warning).
local SILVER, WARNING_GOLD = { 0.75, 0.75, 0.75 }, { 1, 0.82, 0 }
-- The fill of a cast, the casting bar's own gold, and of a channel.
local CAST_GOLD, CHANNEL_GREEN = { 1, 0.7, 0 }, { 0, 1, 0 }
local SOON, SOON_MIN, SOON_MAX = 0.2, 0.45, 0.9
local BORDER = { edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 12,
    insets = { left = 3, right = 3, top = 3, bottom = 3 } }
local INSET = 3
local BAR_TEXTURE = "Interface\\TargetingFrame\\UI-StatusBar"
local SPARK = "Interface\\CastingBar\\UI-CastingBar-Spark"
local FALLBACK_FONT = "Fonts\\FRIZQT__.TTF"
-- The markers' width; the global cooldown's colour and the cast end's.
local MARKER, WHITE, BLUE = 2, { 1, 1, 1, 0.9 }, { 0.3, 0.7, 1, 0.9 }
-- The off-hand's lane: the groove's height and colour, the line's height and colour.
local GROOVE_HEIGHT, GROOVE = 4, { 0, 0, 0, 0.8 }
local OFF_HEIGHT, OFF_LIGHT = 3, { 0.9, 0.9, 0.9 }
-- The spell icon's gap from the frame's left edge; it is as tall as the frame.
local ICON_GAP = 2
-- The player's cast events, all forwarded to Cast.
local CAST_EVENTS = { UNIT_SPELLCAST_SENT = true, UNIT_SPELLCAST_START = true, UNIT_SPELLCAST_SUCCEEDED = true,
    UNIT_SPELLCAST_FAILED = true, UNIT_SPELLCAST_INTERRUPTED = true, UNIT_SPELLCAST_STOP = true,
    UNIT_SPELLCAST_DELAYED = true, UNIT_SPELLCAST_CHANNEL_START = true, UNIT_SPELLCAST_CHANNEL_UPDATE = true,
    UNIT_SPELLCAST_CHANNEL_STOP = true }
local EVENTS = { "PLAYER_ENTER_COMBAT", "PLAYER_LEAVE_COMBAT", "PLAYER_REGEN_DISABLED",
    "PLAYER_REGEN_ENABLED", "PLAYER_EQUIPMENT_CHANGED" }

local call, Safe = ns.Store.Call, ns.Store.Safe
local Cast = ns.Cast
local frame, bar, label, spark, marker, castMarker, groove, offLine, icon, events
-- Auto attack is on; the player is in combat.
local attacking, inCombat
-- The kept weapon speed, the speed the bar runs on, the last main-hand swing's GetTime and the last cast's.
local speed, period, lastSwing
-- The fight's main-hand swings and the ones left out as too soon, for the debug line at its end.
local swings, skipped = 0, 0
-- The off-hand: its kept speed (nil with none), the speed its line runs on, its last swing's GetTime and its swings
-- this fight.
local offSpeed, offPeriod, lastOff
local offSwings = 0
-- The running cast took the fill when it started (no swing was live then).
local castFill
-- The last cast-time cast: GetTime of its start and of its end (nil while it runs), and its length (nil while it
-- runs with unreadable times).
local castFrom, castTo, castLength
local colour, iconTexture

local function tint(c)
    if c ~= colour then
        colour = c
        call(bar.SetStatusBarColor, bar, c[1], c[2], c[3])
    end
end
local lastCast = -math.huge
-- The last on-next-swing cast's GetTime: with two weapons its hit on the target is not a swing of either hand.
local lastNext = -math.huge

local function now()
    local t = call(_G.GetTime)
    return type(t) == "number" and t or 0
end

-- Keeps each hand's speed when it reads plainly (out of combat); a secret or missing read keeps the last one, save
-- that with changed set (the equipment changed) a plain main-hand read with no off-hand speed drops the off-hand.
local function readSpeed(changed)
    local main, off = call(_G.UnitAttackSpeed, "player")
    if type(main) ~= "number" or main <= 0 then
        return
    end
    if main ~= speed then
        ns.Debug.Log(("swing: speed %s -> %.2f"):format(tostring(speed), main))
    end
    speed = main
    if type(off) == "number" and off > 0 then
        offSpeed = off
    elseif changed and off == nil then
        offSpeed = nil
    end
end

local function kept()
    return speed or DEFAULT_SPEED
end

-- Swing.Warning(length) -> seconds: how long before the next swing the bar turns yellow for a period of length.
function Swing.Warning(length)
    return math.max(SOON_MIN, math.min(SOON_MAX, SOON * length))
end

-- A main-hand swing was seen this fight within LATEST of the period before t.
local function live(t)
    return attacking and lastSwing ~= nil and t - lastSwing <= LATEST * (period or kept())
end

-- Swing.Mode() -> "swing" | "cast" | "idle": what the fill shows: the cast or channel under way when no swing was
-- live as it started or auto attack is off, else the swing countdown while auto attack is on, else nothing.
function Swing.Mode()
    if Cast.Casting(now()) and (castFill or not attacking) then
        return "cast"
    end
    return attacking and "swing" or "idle"
end

-- Puts a marker where left seconds fall on a bar that is scale seconds long, and hides it when left is nil.
local function mark(texture, left, scale)
    if not left then
        call(texture.Hide, texture)
        return
    end
    texture:SetPoint("CENTER", bar, "LEFT", (WIDTH - 2 * INSET) * math.max(0, math.min(1, left / scale)), 0)
    call(texture.Show, texture)
end

-- Shows the spell's icon left of the bar, or hides it for nil.
local function showIcon(texture)
    if not texture then
        call(icon.Hide, icon)
        return
    end
    if texture ~= iconTexture then
        iconTexture = texture
        icon:SetTexture(texture)
    end
    call(icon.Show, icon)
end

-- Fills the bar with left seconds of length in the colour, with the spark on the fill's edge and the seconds; empty
-- and blank when left is nil or none is left.
local function fill(left, length, c)
    tint(c)
    local value = left and math.max(0, math.min(1, left / length)) or 0
    call(bar.SetValue, bar, value)
    if value > 0 and value < 1 then
        spark:SetPoint("CENTER", bar, "LEFT", (WIDTH - 2 * INSET) * value, 0)
        call(spark.Show, spark)
    else
        call(spark.Hide, spark)
    end
    call(label.SetText, label, left and left > 0 and ("%.1f"):format(left) or "")
end

-- Shows the off-hand's lane in swing mode: the groove with an off-hand, and in it the line as long as its time left
-- to the next swing against its period, hidden before its first swing of a fight and once that swing is due.
local function showOff(t, mode)
    if mode ~= "swing" or not offSpeed then
        call(groove.Hide, groove)
        call(offLine.Hide, offLine)
        return
    end
    call(groove.Show, groove)
    local length = lastOff and (offPeriod or offSpeed)
    local share = length and math.min(1, (length - (t - lastOff)) / length) or 0
    if share <= 0 then
        call(offLine.Hide, offLine)
        return
    end
    offLine:SetWidth((WIDTH - 2 * INSET) * share)
    call(offLine.Show, offLine)
end

-- Shows the mode's fill and the markers on its scale: the cast's time left with its icon in cast mode; in swing mode
-- the time left to the next swing against the period (empty before the first swing of a fight and once the swing is
-- due) and the cast's end; nothing but the global cooldown in idle mode.
local function paint()
    if not bar then
        return
    end
    local t = now()
    local mode = Swing.Mode()
    local castLeft, duration, texture, channel = Cast.Casting(t)
    local gcdLeft, gcdLength = Cast.Gcd(t)
    showOff(t, mode)
    if mode == "cast" then
        mark(marker, gcdLeft, duration)
        mark(castMarker)
        showIcon(texture)
        fill(castLeft, duration, channel and CHANNEL_GREEN or CAST_GOLD)
        return
    end
    local length = period or kept()
    mark(marker, gcdLeft, mode == "swing" and length or gcdLength)
    mark(castMarker, mode == "swing" and castLeft or nil, length)
    showIcon(nil)
    local left = mode == "swing" and lastSwing and length - (t - lastSwing) or nil
    fill(left, length, left and left > 0 and left <= Swing.Warning(length) and WARNING_GOLD or SILVER)
end

local function create()
    local ok, made = pcall(CreateFrame, "Frame", "TandemSwingTimer", _G.UIParent, "BackdropTemplate")
    frame = ok and made or CreateFrame("Frame", "TandemSwingTimer", _G.UIParent)
    frame:SetFrameStrata("HIGH")
    call(frame.EnableMouse, frame, false)
    frame:SetSize(WIDTH, HEIGHT)
    frame:SetPoint("CENTER", _G.UIParent, "CENTER", 0, Y)
    call(frame.SetBackdrop, frame, BORDER)
    call(frame.SetBackdropBorderColor, frame, 0.8, 0.8, 0.8, 1)
    local back = frame:CreateTexture(nil, "BACKGROUND")
    back:SetPoint("TOPLEFT", frame, "TOPLEFT", INSET, -INSET)
    back:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -INSET, INSET)
    call(back.SetColorTexture, back, 0, 0, 0, 0.6)
    bar = CreateFrame("StatusBar", nil, frame)
    bar:SetPoint("TOPLEFT", frame, "TOPLEFT", INSET, -INSET)
    bar:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -INSET, INSET)
    call(bar.SetStatusBarTexture, bar, BAR_TEXTURE)
    tint(SILVER)
    bar:SetMinMaxValues(0, 1)
    spark = bar:CreateTexture(nil, "OVERLAY")
    spark:SetTexture(SPARK)
    call(spark.SetBlendMode, spark, "ADD")
    spark:SetSize(16, HEIGHT * 2)
    spark:Hide()
    groove = bar:CreateTexture(nil, "ARTWORK", nil, 1)
    call(groove.SetColorTexture, groove, GROOVE[1], GROOVE[2], GROOVE[3], GROOVE[4])
    groove:SetPoint("BOTTOMLEFT", bar, "BOTTOMLEFT", 0, 0)
    groove:SetPoint("BOTTOMRIGHT", bar, "BOTTOMRIGHT", 0, 0)
    groove:SetHeight(GROOVE_HEIGHT)
    groove:Hide()
    offLine = bar:CreateTexture(nil, "ARTWORK", nil, 2)
    call(offLine.SetColorTexture, offLine, OFF_LIGHT[1], OFF_LIGHT[2], OFF_LIGHT[3], 1)
    offLine:SetPoint("BOTTOMLEFT", bar, "BOTTOMLEFT", 0, 0)
    offLine:SetHeight(OFF_HEIGHT)
    offLine:Hide()
    castMarker = bar:CreateTexture(nil, "OVERLAY")
    call(castMarker.SetColorTexture, castMarker, BLUE[1], BLUE[2], BLUE[3], BLUE[4])
    castMarker:SetSize(MARKER, HEIGHT - 2 * INSET)
    castMarker:Hide()
    marker = bar:CreateTexture(nil, "OVERLAY")
    call(marker.SetColorTexture, marker, WHITE[1], WHITE[2], WHITE[3], WHITE[4])
    marker:SetSize(MARKER, HEIGHT - 2 * INSET)
    marker:Hide()
    label = frame:CreateFontString(nil, "OVERLAY")
    call(label.SetFont, label, _G.STANDARD_TEXT_FONT or FALLBACK_FONT, 13, "OUTLINE")
    call(label.SetTextColor, label, 1, 1, 1)
    label:SetPoint("LEFT", frame, "RIGHT", 4, 0)
    icon = frame:CreateTexture(nil, "ARTWORK")
    icon:SetSize(HEIGHT, HEIGHT)
    icon:SetPoint("RIGHT", frame, "LEFT", -ICON_GAP, 0)
    icon:Hide()
    frame:Hide()
end

-- Closes the kept cast once Cast has none under way: at its end event, or when Cast dropped one that never got one.
-- A length that could not be read is the time measured from its start.
local function settle(t)
    if castFrom and not castTo and not Cast.CastTime(t) then
        castTo = t
        castLength = castLength or t - castFrom
    end
end

-- Records a main-hand swing at t, unless it comes too soon after the last one; the gap becomes the period when it is
-- a plausible speed. A gap that held any part of a cast-time cast is logged with the period it was expected on.
local function swing(t)
    local base = kept()
    if lastSwing then
        local gap = t - lastSwing
        if gap < SOONEST * base then
            skipped = skipped + 1
            return
        end
        settle(t)
        if castFrom and (not castTo or castTo >= lastSwing) then
            ns.Debug.Log(("swing: straddle gap=%.2f period=%.2f cast=%.2f"):format(gap, period or base,
                castLength or t - castFrom))
        end
        period = gap <= LATEST * base and gap or base
    else
        period = base
    end
    lastSwing, swings = t, swings + 1
    paint()
end

-- Records an off-hand swing at t; its gap from the last one becomes its period when it is a plausible speed.
local function offSwing(t)
    local gap = lastOff and t - lastOff
    offPeriod = gap and gap <= LATEST * offSpeed and gap or offSpeed
    lastOff, offSwings = t, offSwings + 1
    paint()
end

-- A physical swing at t on the target: the main hand's with one weapon. With two it goes to the hand whose due time
-- is nearest among those that may take it (see the header), the main hand on a tie, and is left out with none; an
-- off-hand that has not swung this fight takes only what the main hand may not.
local function strike(t)
    if not offSpeed or not lastSwing then
        swing(t)
        return
    end
    local since = t - lastSwing
    local main = since >= SOONEST * kept() and math.abs(lastSwing + (period or kept()) - t)
    local off
    if lastOff then
        off = t - lastOff >= SOONEST * offSpeed and math.abs(lastOff + (offPeriod or offSpeed) - t)
        if off and since > OPENING and since < WINDFURY and off > DUE then
            off = nil
        end
    elseif not main and (since >= WINDFURY or (swings + skipped == 1 and since <= OPENING)) then
        off = 0
    end
    if off and (not main or off < main) then
        offSwing(t)
    elseif main then
        swing(t)
    else
        skipped = skipped + 1
    end
end

-- Shows the bar in combat, with auto attack on or while a cast, channel or global cooldown runs, and hides it
-- otherwise; every frame while shown, so it hides itself when a cooldown ends out of combat.
local function refresh()
    if not frame then
        return
    end
    local t = now()
    settle(t)
    if inCombat or attacking or Cast.Gcd(t) or Cast.Casting(t) then
        frame:Show()
        paint()
    else
        frame:Hide()
    end
end

local function start()
    attacking, lastSwing, period, swings, skipped = true, nil, nil, 0, 0
    lastOff, offPeriod, offSwings = nil, nil, 0
    readSpeed()
    refresh()
end

local function stop()
    if attacking then
        ns.Debug.Log(("swing: fight swings=%d skipped=%d off=%d period=%s speed=%s"):format(swings, skipped,
            offSwings, period and ("%.2f"):format(period) or "nil", tostring(speed)))
    end
    attacking, lastSwing, period, lastOff, offPeriod = nil, nil, nil, nil, nil
    refresh()
end

-- Hands a cast event to Cast and notes what it changed: a cast or channel that starts takes the fill unless a swing
-- is live, and a cast-time cast's start, end and length are kept for the straddle line, shown or not.
local function forward(event, unit, castGUID, spellID)
    Cast.OnEvent(event, unit, castGUID, spellID)
    if Safe(unit) ~= "player" then
        return
    end
    local t = now()
    local left, duration, _, channel = Cast.Casting(t)
    if left and (event == "UNIT_SPELLCAST_START" or event == "UNIT_SPELLCAST_CHANNEL_START") then
        castFill = not live(t)
    end
    if Cast.CastTime(t) then
        if event == "UNIT_SPELLCAST_START" then
            castFrom, castTo, castLength = t, nil, nil
        end
        if left and not channel then
            castLength = duration
        end
    end
    settle(t)
end

-- Swing.OnEvent(event, ...): auto attack on and off, combat entered and left, the target's UNIT_COMBAT, the player's
-- casts and the speed reads. Cast gets every cast event as (unit, castGUID, spellID): UNIT_SPELLCAST_SENT alone
-- arrives as (unit, target, castGUID, spellID), so its target is dropped here.
function Swing.OnEvent(event, a1, a2, a3, a4, a5)
    if CAST_EVENTS[event] then
        if event == "UNIT_SPELLCAST_SENT" then
            forward(event, a1, a3, a4)
        else
            forward(event, a1, a2, a3)
        end
        refresh()
    end
    if event == "PLAYER_ENTER_COMBAT" then
        start()
    elseif event == "PLAYER_LEAVE_COMBAT" then
        stop()
    elseif event == "PLAYER_REGEN_DISABLED" then
        inCombat = true
        refresh()
    elseif event == "PLAYER_REGEN_ENABLED" then
        inCombat = false
        readSpeed()
        refresh()
    elseif event == "PLAYER_EQUIPMENT_CHANGED" then
        readSpeed(true)
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
        if Safe(a1) ~= "player" then
            return
        end
        local id = Safe(a3)
        if attacking and Cast.NextSwing(id) then
            lastNext = now()
            swing(lastNext)
        else
            lastCast = now()
        end
    elseif event == "UNIT_COMBAT" then
        local action, school = Safe(a2), Safe(a5)
        if not attacking or Safe(a1) ~= "target" or school ~= PHYSICAL or not SWING[action] then
            return
        end
        local t = now()
        if t - lastCast < CAST or (offSpeed and t - lastNext < CAST) then
            return
        end
        strike(t)
    end
end

local function onEvent(_, event, ...)
    Swing.OnEvent(event, ...)
end

-- PLAYER_LOGIN: makes the bar and its own event frame and reads the speed, once; the bar is hidden unless the player
-- is already in combat.
function Swing.OnLogin()
    if events or type(CreateFrame) ~= "function" then
        return false
    end
    create()
    frame:SetScript("OnUpdate", refresh)
    events = CreateFrame("Frame", "TandemSwingEvents")
    for _, event in ipairs(EVENTS) do
        ns.Store.RegisterEvent(events, event)
    end
    ns.Store.RegisterUnitEvent(events, "UNIT_COMBAT", "target")
    for event in pairs(CAST_EVENTS) do
        ns.Store.RegisterUnitEvent(events, event, "player")
    end
    events:SetScript("OnEvent", onEvent)
    readSpeed()
    inCombat = Safe(call(_G.InCombatLockdown)) == true or Safe(call(_G.UnitAffectingCombat, "player")) == true
    refresh()
    return true
end
