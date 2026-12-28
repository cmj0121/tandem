local _, ns = ...

-- The swing timer: for every class, a silver bar between the hint row and the distance text, shown while the player
-- is in combat, auto attack is on, or a cast, channel or global cooldown runs, hidden otherwise. With auto attack on
-- (swing mode) it counts down: full at a main-hand swing, it drains to empty at the next one, turning gold just before
-- it, in Blizzard's tooltip border and casting bar art. With auto attack off (idle mode) it stays empty and blank.
-- Before the fight's first main-hand swing (none anchored yet) the countdown is provisional: it runs from the moment
-- auto attack started on the kept speed, its fill faded to PROVISIONAL_ALPHA and its seconds grey, never gold; at 0
-- it stays empty and blank, and the first swing seen (the live guess) replaces it at once.
-- The seconds left sit inside the bar, centred, in white (grey while provisional, gold while the fill is gold), one
-- decimal, blank at 0 or with no countdown; a cast's seconds use the same label. A faint gold band on the track at the
-- bar's left end, Swing.Warning(length) of the period wide, shows where the fill turns gold; it shows in swing and
-- shoot modes only, not while provisional, and lies under the fill, so it shows once the fill drains into it.
-- With a wand's Shoot auto-repeating (shoot mode) the bar counts down to the next wand shot instead, in WAND_VIOLET,
-- turning gold within Swing.Warning of the shot period; the bar shows while shooting. Shooting turns on and off with
-- START_AUTOREPEAT_SPELL and STOP_AUTOREPEAT_SPELL, and once either has arrived a shot with shooting off (one in
-- flight as Shoot stopped) is ignored. While neither has arrived this session (the client may reject them) a shot
-- turns it on, and it goes off once no shot came for LATEST of the shot period, or as combat ends. A shot is the
-- player's UNIT_SPELLCAST_SUCCEEDED for Shoot (SHOOT, or a spell of the same name), never a target event. The wand
-- speed (UnitRangedDamage) is read out of combat and kept like the weapon speed (DEFAULT_WAND before any plain
-- read); a gap between shots within SOONEST..LATEST of it is the shot period, else the kept wand speed. Before the
-- first shot after shooting starts the countdown is provisional from that start on the kept wand speed, as in swing
-- mode. Shoot is never a cast: a Shoot that Cast reports under way takes no fill and makes no cast mode. Shoot mode
-- has no off-hand lane and no cast-end marker.
-- A cast or channel with no live swing (cast mode) takes the fill over: the time left of the cast drains to empty in
-- the casting bar's gold, a channel in green, with its seconds in the centred label and the spell's icon left of the
-- bar; once the cast's end has passed unseen (a pushback whose new times are secret) it stays empty and blank until
-- the cast ends.
-- A swing is live when auto attack is on and a main-hand swing was seen this fight within LATEST of the period; the
-- choice is made as the cast starts and holds until it ends, save that auto attack going off hands the fill to the
-- cast. With a live swing the fill stays the swing's, and a thin blue marker stands where the cast ends: left of the
-- fill's edge, the cast ends before the next swing. With CAST_RESETS on, a cast-time cast (one that had a START, not
-- a channel) that finishes while auto attack is on restarts the main-hand swing at the cast's end: the bar fills
-- again there and the next gap is measured from it, the period and counts unchanged; instant casts and the off-hand
-- are left alone. With it off the fill drains on through the cast. Either way every swing whose gap from the last one
-- (or from the reset) held part of a cast-time cast is logged (`swing: straddle`) with the gap, the period it was
-- expected on and the cast's length; a cast is known there by its start and end events, so one whose times could not
-- be read counts too, with the length measured between them.
-- Parry haste: an incoming attack the player parries (UNIT_COMBAT on the player, action PARRY, seen on a second frame
-- of its own) while auto attack is on moves the main hand's last swing back by PARRY_CUT of the period, but never so
-- far that less than PARRY_FLOOR of the period is left, and not at all when that little is left already.
-- The bar is a time axis, and a thin white marker on it is the global cooldown (Cast works it and the cast out from
-- the player's cast events, which this module's frame receives and forwards): it travels right to left and reaches
-- the left end when the cooldown is ready, on the fill's own scale, so a marker left of the fill's edge means the
-- cooldown is ready before the next swing or the cast's end. The scale is the swing period in swing mode (the kept
-- speed before the fight's first swing), the shot period in shoot mode (the kept wand speed before the second shot),
-- the cast's length in cast mode and the cooldown's own length in idle mode, so the markers may jump when the mode or
-- the period changes.
-- Forever gives addons no combat log, so swings come from UNIT_COMBAT on the target (seen in game: every swing
-- arrives as a physical WOUND, MISS, DODGE or PARRY with a readable school, the amount secret), and every attacker's
-- hits on the target arrive there alike. While auto attack is on, Swing keeps each target UNIT_COMBAT in a queue and
-- decides what it was once HOLD (EARLY + LATE of the period, plus EXTRA_TO and 0.1 s) has passed after it, checked each
-- frame and on each new event; Swing.Flush() decides every queued one at once (auto attack going off calls it). Each
-- decided event goes, in arrival order, to every Swing.Listen listener as fn(t, kind, action, school, info), kind:
-- - "cast": within CAST of one of the player's casts (Stormstrike, Sinister Strike) or of an on-next-swing ability
--   (Heroic Strike, Cleave, Maul, Raptor Strike), whose cast itself is the main-hand swing; that cast's own hit
--   carries anchor "next";
-- - "spell": anything not a physical swing outcome, left to the listeners;
-- - "main": the main hand's swing. The main hand is anchored by the fight's first physical swing within ANCHOR after
--   auto attack starts ("start"), by an on-next-swing cast ("next"), or by a comb ("comb"); with no anchor every
--   physical swing is foreign. After it the next swing is due at the last one plus k periods (k 1..3), in a lopsided
--   window of EARLY before to LATE after the due time, and of the physical swings inside one window the one nearest
--   the due time is the main hand's (a Flurry onset, about 0.77 of the period, is still inside). No candidate is a
--   swing EXTRA_FROM..EXTRA_TO after the player's last own swing or after an earlier swing in the window (that one's
--   Windfury attack), nor, with two weapons, one nearer the off-hand's due time than the main hand's and nearer it
--   than any later swing; an on-next-swing cast in the window beats them all. Timing cannot tell a foreign swing
--   EXTRA_FROM..EXTRA_TO before the player's in the same window from a swing and its Windfury attack, so it takes
--   the main hand and the player's becomes "extra". A comb is COMB successive physical swings whose gaps
--   agree within AGREE and lie within COMB_MIN..COMB_MAX of the kept speed; it is tried while there is no anchor or
--   no main swing came for LOST periods, and anchors on its latest swing, its gap the new period;
-- - "off": with two weapons, the off-hand's swing by the same nearest-to-due gate on its own period once it has
--   swung; before that, the fight's second swing within OPENING of the first (same-speed weapons open together), or a
--   swing OFF_OPEN or more after the last main-hand one and too soon for the main hand's window;
-- - "extra": a Windfury extra attack, a physical swing EXTRA_FROM..EXTRA_TO after the player's last own swing (main,
--   off or extra) that neither hand took;
-- - "foreign": any other physical swing, another attacker's; it changes no swing time or period.
-- info is { due = t minus the nearest main-hand due time, k = its periods since the last main swing, anchor = the
-- anchor this main swing set }, due and k nil with no anchor.
-- The weapon speed (UnitAttackSpeed) is secret in combat, so it is read out of combat and kept; a main-hand gap within
-- SOONEST..LATEST of the kept speed becomes the period (Flurry and other haste show up there), else the kept speed.
-- The bar draws from the decided swings plus a live guess: the queued events run through the same rules as if they
-- were decided now, so a swing shows at once and is corrected when a later one in its window wins.
-- With two weapons (UnitAttackSpeed's second return, read out of combat and kept like the first, dropped when a
-- change of equipment reads none) the off-hand gets a lane of its own in swing mode: a 4 px dark groove across the
-- bar's bottom, over the fill, and in it, once the off-hand has swung this fight, a 3 px near-white line draining
-- left as its next swing nears, never gold. Timing alone tells the hands, Windfury and other attackers apart, so a
-- foreign swing nearer a due time than the player's own still takes it. The fight's line (`swing: fight`) counts the
-- main and off-hand swings, the ones neither hand took (skipped) and of those the foreign ones.
-- The trace: while debug is on, TandemDebug.swing keeps the last 400 lines, each the event's GetTime then:
-- - `ev <kind> act=<action> due=<seconds from the due time|-> k=<k|-> anchor=<anchor|->` for every decided target
--   event;
-- - `reset cast=<cast length>` when a finished cast restarts the swing;
-- - `parry cut=<seconds>` for every parry while auto attack is on, 0.00 when it moved nothing;
-- - `shot gap=<seconds from the last shot, or from shooting's start, 0.00 with neither> period=<shot period>` for
--   every wand shot;
-- - `jump from=<GetTime> to=<GetTime>` when a target event moves the drawn last swing by more than 0.05 s other than
--   by a plain step forward onto it (a later swing nearer the due time took the window, or the drawn one went to
--   another hand or attacker);
-- - the `swing: straddle` and `swing: fight` lines, as also logged to TandemDebug.log.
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
-- A main-hand gap counts as the weapon's current speed within these fractions of the kept speed.
local SOONEST, LATEST = 0.7, 1.5
-- Fractions of a hand's period: its due window runs from EARLY before the due time to LATE after it.
local EARLY, LATE = 0.30, 0.12
-- Seconds: a Windfury extra attack lands EXTRA_FROM..EXTRA_TO after the player's own swing before it.
local EXTRA_FROM, EXTRA_TO = 0.25, 0.48
-- Seconds after a main-hand swing, while the off-hand has not swung this fight: a fight's second swing within OPENING
-- of its first is the off-hand's, and so is one OFF_OPEN or more after it that the main hand may not take.
local OPENING, OFF_OPEN = 0.1, 0.4
-- Seconds after auto attack starts within which the fight's first physical swing anchors the main hand.
local ANCHOR = 0.4
-- A comb: COMB successive physical swings whose gaps agree within AGREE of the latest one and lie within
-- COMB_MIN..COMB_MAX of the kept speed; tried with no main swing for LOST periods.
local COMB, AGREE, COMB_MIN, COMB_MAX, LOST = 3, 0.05, 0.65, 1.1, 3
-- A finished cast-time cast restarts the main-hand swing at its end.
local CAST_RESETS = true
-- Fractions of the period: a parry moves the last swing back by PARRY_CUT, leaving at least PARRY_FLOOR of it.
local PARRY_CUT, PARRY_FLOOR = 0.4, 0.2
-- The trace channel's lines kept, and how far a target event may move the drawn last swing unlogged.
local TRACE_MAX, JUMP = 400, 0.05
-- The speed used before any plain read.
local DEFAULT_SPEED = 2.5
-- The wand's Shoot, by id (a spell of the same name counts too), and the wand speed used before any plain read.
local SHOOT, DEFAULT_WAND = 5019, 1.5
-- The theme, Blizzard's own art: the tooltip's silver rounded border round a casting-bar black track, the default
-- status bar texture in silver with the casting bar's spark at its edge; the fill turns WoW's gold before the next
-- swing, for SOON of the period kept within SOON_MIN..SOON_MAX seconds (a slow weapon gets more warning).
local SILVER, WARNING_GOLD = { 0.75, 0.75, 0.75 }, { 1, 0.82, 0 }
-- The fill of a cast, the casting bar's own gold, and of a channel.
local CAST_GOLD, CHANNEL_GREEN = { 1, 0.7, 0 }, { 0, 1, 0 }
-- The fill of the wand countdown.
local WAND_VIOLET = { 0.64, 0.42, 1 }
local SOON, SOON_MIN, SOON_MAX = 0.2, 0.45, 0.9
-- The provisional countdown's fill alpha; the seconds' colours: plain and provisional (gold is WARNING_GOLD).
local PROVISIONAL_ALPHA = 0.45
local TEXT_WHITE, TEXT_GREY = { 1, 1, 1 }, { 0.7, 0.7, 0.7 }
local TEXT_SIZE = 14
-- The warning band on the track.
local ZONE = { 1, 0.82, 0, 0.18 }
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
    "PLAYER_REGEN_ENABLED", "PLAYER_EQUIPMENT_CHANGED", "START_AUTOREPEAT_SPELL", "STOP_AUTOREPEAT_SPELL" }

local call, Safe = ns.Store.Call, ns.Store.Safe
local Cast = ns.Cast
local frame, bar, label, spark, marker, castMarker, groove, offLine, icon, zone, events
-- Auto attack is on; the player is in combat.
local attacking, inCombat
-- The kept weapon speed; what the bar draws: the main hand's period and last swing's GetTime, the off-hand's (its
-- kept speed nil with none).
local speed, period, lastSwing
local offSpeed, offPeriod, lastOff
-- The decided state (see fresh), the queued target events not yet decided, and the listeners.
local decided
local queue, listeners = {}, {}
-- The running cast took the fill when it started (no swing was live then).
local castFill
-- The last cast-time cast: GetTime of its start and of its end (nil while it runs), and its length (nil while it
-- runs with unreadable times).
local castFrom, castTo, castLength
-- The cast that started last is Shoot.
local shootCast
-- Shoot is auto-repeating; an auto-repeat event arrived this session; the kept wand speed; GetTime of shooting's start
-- (nil when a shot turned it on) and of the last shot; the shot period (nil before the second shot).
local shooting, repeatSeen, wand, shootFrom, lastShot, shotPeriod
local colour, alpha, textColour, iconTexture

-- Colours the fill, at alpha (1 with none).
local function tint(c, a)
    a = a or 1
    if c ~= colour or a ~= alpha then
        colour, alpha = c, a
        call(bar.SetStatusBarColor, bar, c[1], c[2], c[3], a)
    end
end

local function tintText(c)
    if c ~= textColour then
        textColour = c
        call(label.SetTextColor, label, c[1], c[2], c[3])
    end
end
local lastCast = -math.huge
-- The last on-next-swing cast's GetTime: with two weapons its hit on the target is not a swing of either hand.
local lastNext = -math.huge

local function now()
    local t = call(_G.GetTime)
    return type(t) == "number" and t or 0
end

-- Writes a line for t to the trace channel.
local function trace(t, what)
    ns.Debug.LogTo("swing", ("%.2f "):format(t) .. what, TRACE_MAX)
end

-- Keeps each hand's speed and the wand's when they read plainly (out of combat); a secret or missing read keeps the
-- last one, save that with changed set (the equipment changed) a plain main-hand read with no off-hand speed drops the
-- off-hand.
local function readSpeed(changed)
    local ranged = call(_G.UnitRangedDamage, "player")
    if type(ranged) == "number" and ranged > 0 then
        wand = ranged
    end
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

local function keptWand()
    return wand or DEFAULT_WAND
end

local function spellName(id)
    local spell = _G.C_Spell
    local name = call(type(spell) == "table" and spell.GetSpellName or nil, id)
    if name == nil then
        name = call(_G.GetSpellInfo, id)
    end
    return type(name) == "string" and name or nil
end

-- The spell is the wand's Shoot: its id, or a spell of the same name.
local function isShoot(id)
    if type(id) ~= "number" then
        return false
    end
    if id == SHOOT then
        return true
    end
    local name = spellName(id)
    return name ~= nil and name == spellName(SHOOT)
end

-- Cast.Casting(t), save that a Shoot under way is no cast.
local function casting(t)
    if shootCast then
        return nil
    end
    return Cast.Casting(t)
end

-- Swing.Warning(length) -> seconds: how long before the next swing the bar turns yellow for a period of length.
function Swing.Warning(length)
    return math.max(SOON_MIN, math.min(SOON_MAX, SOON * length))
end

-- A main-hand swing was seen this fight within LATEST of the period before t.
local function live(t)
    return attacking and lastSwing ~= nil and t - lastSwing <= LATEST * (period or kept())
end

-- Swing.Mode() -> "cast" | "shoot" | "swing" | "idle": what the fill shows: the cast or channel under way when no
-- swing was live as it started or neither auto attack nor Shoot is on, else the wand countdown while Shoot
-- auto-repeats, else the swing countdown while auto attack is on, else nothing.
function Swing.Mode()
    if casting(now()) and (castFill or not (attacking or shooting)) then
        return "cast"
    end
    return shooting and "shoot" or attacking and "swing" or "idle"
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

-- Fills the bar with left seconds of length in the colour at alpha, with the spark on the fill's edge and the seconds
-- in the text colour; empty and blank when left is nil or none is left.
local function fill(left, length, c, a, text)
    tint(c, a)
    tintText(text or TEXT_WHITE)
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

-- Shows the warning band for a countdown of length in the modes that have one, else hides it.
local function showZone(mode, provisional, length)
    if (mode ~= "swing" and mode ~= "shoot") or provisional then
        call(zone.Hide, zone)
        return
    end
    zone:SetWidth((WIDTH - 2 * INSET) * math.min(1, Swing.Warning(length) / length))
    call(zone.Show, zone)
end

-- Fills a countdown of length in colour: provisional from start before its first anchor (faded, grey seconds, never
-- gold), else from the anchor last, gold within the warning; empty with neither.
local function countdown(t, last, start, length, c)
    if not last and start then
        fill(length - (t - start), length, c, PROVISIONAL_ALPHA, TEXT_GREY)
        return
    end
    local left = last and length - (t - last) or nil
    local gold = left and left > 0 and left <= Swing.Warning(length)
    fill(left, length, gold and WARNING_GOLD or c, 1, gold and WARNING_GOLD or TEXT_WHITE)
end

-- Shows the mode's fill and the markers on its scale: the cast's time left with its icon in cast mode; in shoot mode
-- the time left to the next shot against the shot period (provisional from shooting's start before the first shot);
-- in swing mode the time left to the next swing against the period (provisional from auto attack's start before the
-- fight's first swing, empty once the swing is due) and the cast's end; nothing but the global cooldown in idle mode.
local function paint()
    if not bar then
        return
    end
    local t = now()
    local mode = Swing.Mode()
    local castLeft, duration, texture, channel = casting(t)
    local gcdLeft, gcdLength = Cast.Gcd(t)
    showOff(t, mode)
    if mode == "cast" then
        showZone(mode)
        mark(marker, gcdLeft, duration)
        mark(castMarker)
        showIcon(texture)
        fill(castLeft, duration, channel and CHANNEL_GREEN or CAST_GOLD)
        return
    end
    showIcon(nil)
    mark(castMarker, mode == "swing" and castLeft or nil, period or kept())
    if mode == "shoot" then
        local length = shotPeriod or keptWand()
        mark(marker, gcdLeft, length)
        showZone(mode, not lastShot and shootFrom ~= nil, length)
        countdown(t, lastShot, shootFrom, length, WAND_VIOLET)
        return
    end
    local length = period or kept()
    mark(marker, gcdLeft, mode == "swing" and length or gcdLength)
    local swinging = mode == "swing"
    showZone(mode, swinging and not lastSwing and decided ~= nil, length)
    countdown(t, swinging and lastSwing or nil, swinging and decided and decided.enter or nil, length, SILVER)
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
    zone = frame:CreateTexture(nil, "BACKGROUND", nil, 1)
    call(zone.SetColorTexture, zone, ZONE[1], ZONE[2], ZONE[3], ZONE[4])
    zone:SetPoint("TOPLEFT", frame, "TOPLEFT", INSET, -INSET)
    zone:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", INSET, INSET)
    zone:Hide()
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
    label = bar:CreateFontString(nil, "OVERLAY")
    call(label.SetDrawLayer, label, "OVERLAY", 7)
    call(label.SetFont, label, _G.STANDARD_TEXT_FONT or FALLBACK_FONT, TEXT_SIZE, "OUTLINE")
    tintText(TEXT_WHITE)
    label:SetPoint("CENTER", bar, "CENTER", 0, 0)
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

-- A fight's decided state: the main hand's last swing and period (nil before an anchor), the off-hand's, the
-- player's last own swing, the latest physical swings (for the comb), the physical swings seen and the counts.
local function fresh(enter)
    return { enter = enter, recent = {}, seen = 0, swings = 0, offs = 0, skipped = 0, foreign = 0 }
end

local function copy(s)
    local c = {}
    for k, v in pairs(s) do
        c[k] = v
    end
    c.recent = {}
    for i, t in ipairs(s.recent) do
        c.recent[i] = t
    end
    return c
end

-- Seconds an event is held before it is decided, from the main hand's period.
local function hold(s)
    return (EARLY + LATE) * (s.period or kept()) + EXTRA_TO + 0.1
end

-- The due time of a hand (its last swing and period) nearest t: k (1..3), the due time, and whether t is in its
-- window.
local function due(last, length, t)
    local k = math.max(1, math.min(3, math.floor((t - last) / length + 0.5)))
    local at = last + k * length
    return k, at, t >= at - EARLY * length and t <= at + LATE * length
end

-- The queued list[i] lies in a due window of the hand and no later physical swing in it is nearer the due time; a
-- swing skip(j) holds (list[i] included) is no candidate. For the main hand an on-next-swing cast in the window beats
-- list[i] too.
local function nearest(list, i, last, length, main, skip)
    if not last then
        return false
    end
    local t = list[i].t
    local _, at, inside = due(last, length, t)
    if not inside or (skip and skip(i, at)) then
        return false
    end
    for j = i + 1, #list do
        local f = list[j]
        if f.t > at + LATE * length then
            break
        end
        if (main and f.next) or (f.swing and math.abs(f.t - at) < math.abs(t - at) and not (skip and skip(j, at))) then
            return false
        end
    end
    return true
end

-- The main hand's gate. A swing EXTRA_FROM..EXTRA_TO after the player's last own swing, or after an earlier queued
-- swing in the window, is that one's Windfury extra attack: no candidate. With two weapons a swing in the off-hand's
-- window nearer its due time than the main hand's, and nearer it than any later one, is the off-hand's: no candidate.
local function mainTakes(s, list, i)
    return nearest(list, i, s.last, s.period, true, function(j, at)
        local t = list[j].t
        if s.own and t - s.own >= EXTRA_FROM and t - s.own <= EXTRA_TO then
            return true
        end
        for n = i, j - 1 do
            local gap = t - list[n].t
            if list[n].swing and gap >= EXTRA_FROM and gap <= EXTRA_TO then
                return true
            end
        end
        if not (s.off and offSpeed) then
            return false
        end
        local _, offAt, inside = due(s.off, s.offPeriod, t)
        if not inside or math.abs(t - offAt) >= math.abs(t - at) then
            return false
        end
        for n = j + 1, #list do
            local f = list[n]
            if f.swing and math.abs(f.t - offAt) < math.abs(t - offAt) then
                return false
            end
        end
        return true
    end)
end

-- With two weapons: the off-hand's gate once it has swung (a swing the main hand takes is no rival), else its
-- first-swing rules.
local function offTakes(s, list, i)
    if not offSpeed then
        return false
    end
    if s.off then
        return nearest(list, i, s.off, s.offPeriod, false, function(j)
            return j ~= i and mainTakes(s, list, j)
        end)
    end
    local since = s.last and list[i].t - s.last
    return since ~= nil and ((s.seen == 1 and since <= OPENING)
        or (since >= OFF_OPEN and since < (1 - EARLY) * s.period))
end

-- The gap of a comb ending on a physical swing at t, or nil.
local function comb(s, t)
    local recent, base = s.recent, kept()
    if #recent < COMB - 1 then
        return nil
    end
    local gap, later = t - recent[#recent], t
    for i = #recent, #recent - COMB + 2, -1 do
        local g = later - recent[i]
        if g < COMB_MIN * base or g > COMB_MAX * base or math.abs(g - gap) > AGREE * gap then
            return nil
        end
        later = recent[i]
    end
    return gap
end

-- Logs a main-hand swing at t whose gap from the last one held any part of a cast-time cast, with the period it was
-- expected on.
local function straddle(t, last, expected)
    settle(now())
    if castFrom and castFrom < t and (not castTo or castTo >= last) then
        local line = ("swing: straddle gap=%.2f period=%.2f cast=%.2f"):format(t - last, expected,
            castLength or t - castFrom)
        ns.Debug.Log(line)
        trace(t, line)
    end
end

-- A main-hand swing at t: a comb's gap becomes the period, else the gap from the last swing when it is a plausible
-- speed, else the kept speed.
local function takeMain(s, t, quiet, gap)
    local base = kept()
    if gap then
        s.period = gap
    elseif s.last then
        local g = t - s.last
        if not quiet then
            straddle(t, s.last, s.period)
        end
        s.period = g >= SOONEST * base and g <= LATEST * base and g or base
    else
        s.period = base
    end
    s.last, s.own, s.swings = t, t, s.swings + 1
end

-- An off-hand swing at t; its gap from the last one becomes its period when it is a plausible speed.
local function takeOff(s, t)
    local gap = s.off and t - s.off
    s.offPeriod = gap and gap <= LATEST * offSpeed and gap or offSpeed
    s.off, s.own, s.offs = t, t, s.offs + 1
end

-- A parry at t moves the main hand's last swing back (see the header); returns the seconds moved.
local function parry(s, t)
    local left = s.last + s.period - t
    if left <= PARRY_FLOOR * s.period then
        return 0
    end
    local cut = math.min(PARRY_CUT * s.period, left - PARRY_FLOOR * s.period)
    s.last = s.last - cut
    return cut
end

-- Decides the queued list[i] on the state s and moves s on; returns its kind and info, no kind for an on-next-swing
-- cast, a cast's reset or a parry. quiet: the bar's live guess, nothing logged.
local function classify(s, list, i, quiet)
    local e = list[i]
    if e.reset then
        if s.last then
            s.last = e.t
        end
        if not quiet then
            trace(e.t, ("reset cast=%.2f"):format(e.length))
        end
        return nil
    elseif e.parry then
        local cut = s.last and parry(s, e.t) or 0
        if not quiet then
            trace(e.t, ("parry cut=%.2f"):format(cut))
        end
        return nil
    elseif e.next then
        takeMain(s, e.t, quiet)
        s.seen = s.seen + 1
        return nil
    end
    local info = {}
    if s.last then
        local k, at = due(s.last, s.period, e.t)
        info.k, info.due = k, e.t - at
    end
    if e.cast then
        info.anchor = e.nextHit and "next" or nil
        return "cast", info
    elseif not e.swing then
        return "spell", info
    end
    local kind
    if mainTakes(s, list, i) then
        kind = "main"
        takeMain(s, e.t, quiet)
    elseif not s.last and s.seen == 0 and e.t - s.enter <= ANCHOR then
        kind, info.anchor = "main", "start"
        takeMain(s, e.t, quiet)
    else
        local gap = (not s.last or e.t - s.last > LOST * s.period) and comb(s, e.t)
        if gap then
            kind, info.anchor = "main", "comb"
            takeMain(s, e.t, quiet, gap)
        elseif offTakes(s, list, i) then
            kind = "off"
            takeOff(s, e.t)
        elseif s.own and e.t - s.own >= EXTRA_FROM and e.t - s.own <= EXTRA_TO then
            kind, s.own, s.skipped = "extra", e.t, s.skipped + 1
        else
            kind, s.skipped, s.foreign = "foreign", s.skipped + 1, s.foreign + 1
        end
    end
    s.seen = s.seen + 1
    s.recent[#s.recent + 1] = e.t
    if #s.recent >= COMB then
        table.remove(s.recent, 1)
    end
    return kind, info
end

-- The bar's swings: the decided state with the queued events run through as if decided now.
local function guess()
    if not decided then
        lastSwing, period, lastOff, offPeriod = nil, nil, nil, nil
        return
    end
    local s = copy(decided)
    for i = 1, #queue do
        classify(s, queue, i, true)
    end
    lastSwing, period, lastOff, offPeriod = s.last, s.period, s.off, s.offPeriod
end

-- Decides every queued event held HOLD by t (all of them with no t), traces each target event and hands it to the
-- listeners; true when any was decided.
local function decide(t)
    local any
    while decided and queue[1] and (not t or queue[1].t + hold(decided) <= t) do
        local kind, info = classify(decided, queue, 1)
        local e = table.remove(queue, 1)
        any = true
        if kind then
            trace(e.t, ("ev %s act=%s due=%s k=%s anchor=%s"):format(kind, tostring(e.action or "-"),
                info.due and ("%+.2f"):format(info.due) or "-", tostring(info.k or "-"), info.anchor or "-"))
            for _, fn in ipairs(listeners) do
                fn(e.t, kind, e.action, e.school, info)
            end
        end
    end
    if any then
        guess()
    end
    return any
end

-- Swing.Listen(fn): fn(t, kind, action, school, info) gets every decided target event (see the header).
function Swing.Listen(fn)
    listeners[#listeners + 1] = fn
end

-- Swing.Flush(): decides every queued event now.
function Swing.Flush()
    if decide() and bar then
        paint()
    end
end

-- Queues an event at t, decides what is due and redraws the guess. A target event that moves the drawn last swing by
-- more than JUMP is traced as a jump, save a step forward onto it from a swing SOONEST of the period or more before.
local function arrive(entry)
    local shown, length = lastSwing, period or kept()
    queue[#queue + 1] = entry
    if not decide(entry.t) then
        guess()
    end
    if shown and lastSwing and not (entry.reset or entry.parry) and math.abs(lastSwing - shown) > JUMP
        and not (lastSwing == entry.t and entry.t - shown >= SOONEST * length) then
        trace(entry.t, ("jump from=%.2f to=%.2f"):format(shown, lastSwing))
    end
    if bar then
        paint()
    end
end

-- Shooting stops: no wand countdown.
local function stopShooting()
    shooting, shootFrom, lastShot, shotPeriod = nil, nil, nil, nil
end

-- Shows the bar in combat, with auto attack or Shoot on or while a cast, channel or global cooldown runs, and hides it
-- otherwise; every frame while shown, so it hides itself when a cooldown ends out of combat. Decides the queued
-- events whose hold has passed; with no auto-repeat events, ends shooting once no shot came for LATEST of its period.
local function refresh()
    if not frame then
        return
    end
    local t = now()
    settle(t)
    if attacking then
        decide(t)
    end
    if shooting and not repeatSeen and lastShot and t - lastShot > LATEST * (shotPeriod or keptWand()) then
        stopShooting()
    end
    if inCombat or attacking or shooting or Cast.Gcd(t) or casting(t) then
        frame:Show()
        paint()
    else
        frame:Hide()
    end
end

local function start()
    decide()
    attacking, decided = true, fresh(now())
    guess()
    readSpeed()
    refresh()
end

local function stop()
    decide()
    if attacking then
        local s = decided
        local line = ("swing: fight swings=%d skipped=%d off=%d period=%s speed=%s foreign=%d"):format(s.swings,
            s.skipped, s.offs, s.period and ("%.2f"):format(s.period) or "nil", tostring(speed), s.foreign)
        ns.Debug.Log(line)
        trace(now(), line)
    end
    attacking, decided = nil, nil
    guess()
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
    if event == "UNIT_SPELLCAST_START" or event == "UNIT_SPELLCAST_CHANNEL_START" then
        shootCast = isShoot(Safe(spellID))
    end
    local left, duration, _, channel = casting(t)
    if left and (event == "UNIT_SPELLCAST_START" or event == "UNIT_SPELLCAST_CHANNEL_START") then
        castFill = not live(t)
    end
    if Cast.CastTime(t) and not shootCast then
        if event == "UNIT_SPELLCAST_START" then
            castFrom, castTo, castLength = t, nil, nil
        end
        if left and not channel then
            castLength = duration
        end
    end
    settle(t)
end

-- A wand shot at t: turns shooting on while no auto-repeat event has arrived this session, takes the shot period and
-- traces the shot; once one has, a shot with shooting off (one in flight as Shoot stopped) is ignored.
local function shot(t)
    if repeatSeen and not shooting then
        return
    end
    shooting = true
    local gap = t - (lastShot or shootFrom or t)
    local base = keptWand()
    shotPeriod = lastShot and gap >= SOONEST * base and gap <= LATEST * base and gap or base
    lastShot = t
    trace(t, ("shot gap=%.2f period=%.2f"):format(gap, shotPeriod))
end

-- Swing.OnEvent(event, ...): auto attack on and off, Shoot's auto-repeat on and off and its shots, combat entered and
-- left, the target's UNIT_COMBAT, the player's (its parries only), the player's casts and the speed reads. Cast gets
-- every cast event as (unit, castGUID, spellID): UNIT_SPELLCAST_SENT alone arrives as (unit, target, castGUID,
-- spellID), so its target is dropped here.
function Swing.OnEvent(event, a1, a2, a3, a4, a5)
    if CAST_EVENTS[event] then
        if event == "UNIT_SPELLCAST_SENT" then
            forward(event, a1, a3, a4)
        else
            forward(event, a1, a2, a3)
        end
        refresh()
    end
    if event == "START_AUTOREPEAT_SPELL" then
        repeatSeen = true
        stopShooting()
        shooting, shootFrom = true, now()
        refresh()
    elseif event == "STOP_AUTOREPEAT_SPELL" then
        repeatSeen = true
        stopShooting()
        refresh()
    elseif event == "PLAYER_ENTER_COMBAT" then
        start()
    elseif event == "PLAYER_LEAVE_COMBAT" then
        stop()
    elseif event == "PLAYER_REGEN_DISABLED" then
        inCombat = true
        refresh()
    elseif event == "PLAYER_REGEN_ENABLED" then
        inCombat = false
        if not repeatSeen then
            stopShooting()
        end
        readSpeed()
        refresh()
    elseif event == "PLAYER_EQUIPMENT_CHANGED" then
        readSpeed(true)
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
        if Safe(a1) ~= "player" then
            return
        end
        local id = Safe(a3)
        if isShoot(id) then
            shot(now())
            refresh()
        elseif attacking and Cast.NextSwing(id) then
            lastNext = now()
            arrive({ t = lastNext, next = true })
        else
            lastCast = now()
            if CAST_RESETS and attacking and castFrom and castTo == lastCast then
                arrive({ t = lastCast, reset = true, length = castLength })
            end
        end
    elseif event == "UNIT_COMBAT" then
        local unit = Safe(a1)
        if attacking and unit == "player" and Safe(a2) == "PARRY" then
            arrive({ t = now(), parry = true })
        end
        if not attacking or unit ~= "target" then
            return
        end
        local action, school = Safe(a2), Safe(a5)
        local t = now()
        local nextHit = t - lastNext < CAST
        arrive({ t = t, action = action, school = school, swing = school == PHYSICAL and SWING[action] == true,
            cast = nextHit or t - lastCast < CAST, nextHit = nextHit })
    end
end

local function onEvent(_, event, ...)
    Swing.OnEvent(event, ...)
end

-- PLAYER_LOGIN: makes the bar, its own event frame and the parry frame (UNIT_COMBAT takes one unit per frame) and
-- reads the speed, once; the bar is hidden unless the player is already in combat.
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
    local parryEvents = CreateFrame("Frame", "TandemSwingParry")
    ns.Store.RegisterUnitEvent(parryEvents, "UNIT_COMBAT", "player")
    parryEvents:SetScript("OnEvent", onEvent)
    readSpeed()
    inCombat = Safe(call(_G.InCombatLockdown)) == true or Safe(call(_G.UnitAffectingCombat, "player")) == true
    refresh()
    return true
end
