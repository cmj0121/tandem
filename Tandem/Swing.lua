local _, ns = ...

-- The swing timer: for every class, a silver bar between the hint row and the distance text, shown while the player
-- is in combat or auto attack is on, hidden otherwise. With auto attack on (swing mode) it counts down: full at a
-- main-hand swing, it drains to empty at the next one, with the seconds left, turning gold just before it, in
-- Blizzard's tooltip border and casting bar art. In combat with auto attack off (idle mode) it stays empty and blank.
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
-- The speed used before any plain read.
local DEFAULT_SPEED = 2.5
-- The on-next-swing abilities, by their first rank's id; matched by name so every rank counts.
local NEXT_SWING = { 78, 845, 6807, 2973 }
-- The theme, Blizzard's own art: the tooltip's silver rounded border round a casting-bar black track, the default
-- status bar texture in silver with the casting bar's spark at its edge; the fill turns WoW's gold before the next
-- swing, for SOON of the period kept within SOON_MIN..SOON_MAX seconds (a slow weapon gets more warning).
local SILVER, GOLD = { 0.75, 0.75, 0.75 }, { 1, 0.82, 0 }
local SOON, SOON_MIN, SOON_MAX = 0.2, 0.45, 0.9
local BORDER = { edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 12,
    insets = { left = 3, right = 3, top = 3, bottom = 3 } }
local INSET = 3
local BAR_TEXTURE = "Interface\\TargetingFrame\\UI-StatusBar"
local SPARK = "Interface\\CastingBar\\UI-CastingBar-Spark"
local FALLBACK_FONT = "Fonts\\FRIZQT__.TTF"
local UNIT_EVENTS = { UNIT_COMBAT = "target", UNIT_SPELLCAST_SUCCEEDED = "player" }
local EVENTS = { "PLAYER_ENTER_COMBAT", "PLAYER_LEAVE_COMBAT", "PLAYER_REGEN_DISABLED",
    "PLAYER_REGEN_ENABLED", "PLAYER_EQUIPMENT_CHANGED" }

local call, Safe = ns.Store.Call, ns.Store.Safe
local frame, bar, label, spark, events
-- Auto attack is on; the player is in combat.
local attacking, inCombat
-- The kept weapon speed, the speed the bar runs on, the last main-hand swing's GetTime and the last cast's.
local speed, period, lastSwing
-- The fight's main-hand swings and the ones left out as too soon, for the debug line at its end.
local swings, skipped = 0, 0
local colour

local function tint(c)
    if c ~= colour then
        colour = c
        call(bar.SetStatusBarColor, bar, c[1], c[2], c[3])
    end
end
local lastCast = -math.huge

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

local function nextSwing(id)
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

-- Keeps the main hand's speed when it reads plainly (out of combat); a secret or missing read keeps the last one.
local function readSpeed()
    local main = Safe(call(_G.UnitAttackSpeed, "player"))
    if type(main) == "number" and main > 0 then
        if main ~= speed then
            ns.Debug.Log(("swing: speed %s -> %.2f"):format(tostring(speed), main))
        end
        speed = main
    end
end

local function kept()
    return speed or DEFAULT_SPEED
end

-- Swing.Warning(length) -> seconds: how long before the next swing the bar turns yellow for a period of length.
function Swing.Warning(length)
    return math.max(SOON_MIN, math.min(SOON_MAX, SOON * length))
end

-- Swing.Mode() -> "swing" | "idle": what the bar shows: the swing countdown while auto attack is on, else nothing.
function Swing.Mode()
    return attacking and "swing" or "idle"
end

-- Shows the time left to the next swing against the period: the fill and the seconds; empty and blank in idle mode,
-- before the first swing of a fight and once the swing is due.
local function paint()
    if not bar then
        return
    end
    local length = period or kept()
    if Swing.Mode() == "idle" or not lastSwing then
        tint(SILVER)
        call(bar.SetValue, bar, 0)
        call(spark.Hide, spark)
        call(label.SetText, label, "")
        return
    end
    local left = length - (now() - lastSwing)
    local value = math.max(0, math.min(1, left / length))
    call(bar.SetValue, bar, value)
    if value > 0 and value < 1 then
        spark:SetPoint("CENTER", bar, "LEFT", (WIDTH - 2 * INSET) * value, 0)
        call(spark.Show, spark)
    else
        call(spark.Hide, spark)
    end
    tint(left > 0 and left <= Swing.Warning(length) and GOLD or SILVER)
    call(label.SetText, label, left > 0 and ("%.1f"):format(left) or "")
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
    label = frame:CreateFontString(nil, "OVERLAY")
    call(label.SetFont, label, _G.STANDARD_TEXT_FONT or FALLBACK_FONT, 13, "OUTLINE")
    call(label.SetTextColor, label, 1, 1, 1)
    label:SetPoint("LEFT", frame, "RIGHT", 4, 0)
    frame:SetScript("OnUpdate", paint)
    frame:Hide()
end

-- Records a main-hand swing at t, unless it comes too soon after the last one; the gap becomes the period when it is
-- a plausible speed.
local function swing(t)
    local base = kept()
    if lastSwing then
        local gap = t - lastSwing
        if gap < SOONEST * base then
            skipped = skipped + 1
            return
        end
        period = gap <= LATEST * base and gap or base
    else
        period = base
    end
    lastSwing, swings = t, swings + 1
    paint()
end

-- Shows the bar in combat or with auto attack on, and hides it otherwise.
local function refresh()
    if not frame then
        return
    end
    if inCombat or attacking then
        frame:Show()
        paint()
    else
        frame:Hide()
    end
end

local function start()
    attacking, lastSwing, period, swings, skipped = true, nil, nil, 0, 0
    readSpeed()
    refresh()
end

local function stop()
    if attacking then
        ns.Debug.Log(("swing: fight swings=%d skipped=%d period=%s speed=%s"):format(swings, skipped,
            period and ("%.2f"):format(period) or "nil", tostring(speed)))
    end
    attacking, lastSwing, period = nil, nil, nil
    refresh()
end

-- Swing.OnEvent(event, ...): auto attack on and off, combat entered and left, the target's UNIT_COMBAT, the player's
-- casts and the speed reads.
function Swing.OnEvent(event, a1, a2, a3, _, a5)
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
        readSpeed()
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
        if Safe(a1) ~= "player" then
            return
        end
        local id = Safe(a3)
        if attacking and nextSwing(id) then
            swing(now())
        else
            lastCast = now()
        end
    elseif event == "UNIT_COMBAT" then
        local action, school = Safe(a2), Safe(a5)
        if not attacking or Safe(a1) ~= "target" or school ~= PHYSICAL or not SWING[action] then
            return
        end
        local t = now()
        if t - lastCast < CAST then
            return
        end
        swing(t)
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
    events = CreateFrame("Frame", "TandemSwingEvents")
    for _, event in ipairs(EVENTS) do
        ns.Store.RegisterEvent(events, event)
    end
    for event, unit in pairs(UNIT_EVENTS) do
        ns.Store.RegisterUnitEvent(events, event, unit)
    end
    events:SetScript("OnEvent", onEvent)
    readSpeed()
    inCombat = Safe(call(_G.InCombatLockdown)) == true or Safe(call(_G.UnitAffectingCombat, "player")) == true
    refresh()
    return true
end
