local _, ns = ...

-- The XP bar (stage 12, D5, D12, D14): a StatusBar centred at the top of the screen, 30% of its width, while the
-- Tandem layout is on, purple (blue while rested) with the percent on it; value/max and rested percent show on hover.
-- Blizzard's status (XP / reputation) bars are faded through Layout.Conceal, never hidden. A thin reputation bar for
-- the watched faction sits just under it (at the XP bar's place once XP is hidden), coloured by standing, with the
-- faction, standing and value on hover.
local XPBar = {}
ns.XPBar = XPBar

-- Height, gap under the screen's top edge, and share of the screen's width.
local HEIGHT, GAP, SHARE = 12, 4, 0.3
-- The bar is split into this many cells by thin dark lines, like Blizzard's classic XP bar.
local CELLS = 10
local REST_COLOR, XP_COLOR = { 0, 0.39, 0.88 }, { 0.58, 0, 0.55 }
-- The reputation bar's height and gap under the XP bar.
local REP_HEIGHT, REP_GAP = 5, 1
-- Standing colours (1 hated .. 8 exalted) when the client has no FACTION_BAR_COLORS.
local STANDING_COLORS = {
    { 0.8, 0.3, 0.22 }, { 0.8, 0.3, 0.22 }, { 0.75, 0.27, 0 }, { 0.9, 0.7, 0 },
    { 0, 0.6, 0.1 }, { 0, 0.6, 0.1 }, { 0, 0.6, 0.1 }, { 0, 0.6, 0.1 },
}

local bar, rep, on

local call = ns.Store.Call

local function number(v)
    return type(v) == "number" and v or nil
end

local function maxLevel()
    return number(call(_G.GetMaxPlayerLevel)) or number(_G.MAX_PLAYER_LEVEL)
end

local function percent(n, max)
    return math.floor(n / max * 100)
end

local function showTooltip(owner)
    local tip = GameTooltip
    if type(tip) ~= "table" or not owner.max then
        return
    end
    local L = ns.L
    tip:SetOwner(owner, "ANCHOR_BOTTOM")
    tip:SetText(("%d / %d (%d%%)"):format(owner.xp, owner.max, percent(owner.xp, owner.max)))
    if owner.rested > 0 then
        tip:AddLine(L["Rested +%d%%"]:format(percent(owner.rested, owner.max)), REST_COLOR[1], REST_COLOR[2],
            REST_COLOR[3])
    end
    tip:Show()
end

local hideTooltip = ns.View.HideTooltip

local function showRepTooltip(owner)
    local tip = GameTooltip
    if type(tip) ~= "table" or not owner.name then
        return
    end
    tip:SetOwner(owner, "ANCHOR_BOTTOM")
    tip:SetText(owner.name)
    local label = owner.standing and _G["FACTION_STANDING_LABEL" .. owner.standing]
    local value = owner.span > 0 and ("%d / %d (%d%%)"):format(owner.value, owner.span,
        percent(owner.value, owner.span)) or ""
    local line = type(label) == "string" and (label .. " " .. value) or value
    if line ~= "" then
        local c = owner.color
        tip:AddLine(line, c[1], c[2], c[3])
    end
    tip:Show()
end

-- The watched faction as name, standing (1..8), and the value within the standing and its span; nil without one.
local function watched()
    local data = type(_G.C_Reputation) == "table" and call(_G.C_Reputation.GetWatchedFactionData)
    if type(data) == "table" and type(data.name) == "string" and data.name ~= "" then
        local low, high = number(data.currentReactionThreshold), number(data.nextReactionThreshold)
        local now = number(data.currentStanding)
        if low and high and now then
            return data.name, number(data.reaction), now - low, high - low
        end
    end
    local name, standing, low, high, now = call(_G.GetWatchedFactionInfo)
    low, high, now = number(low), number(high), number(now)
    if type(name) == "string" and name ~= "" and low and high and now then
        return name, number(standing), now - low, high - low
    end
end

local function standingColor(standing)
    local colors = type(_G.FACTION_BAR_COLORS) == "table" and _G.FACTION_BAR_COLORS[standing]
    if type(colors) == "table" and number(colors.r) then
        return { colors.r, colors.g, colors.b }
    end
    return STANDING_COLORS[standing] or STANDING_COLORS[4]
end

local function createRep()
    rep = CreateFrame("StatusBar", nil, UIParent)
    rep:SetHeight(REP_HEIGHT)
    rep:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
    local bg = rep:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints(rep)
    bg:SetColorTexture(0, 0, 0, 0.5)
    rep:EnableMouse(true)
    rep:SetScript("OnEnter", showRepTooltip)
    rep:SetScript("OnLeave", hideTooltip)
    rep:Hide()
end

local function create()
    bar = CreateFrame("StatusBar", nil, UIParent)
    bar:SetHeight(HEIGHT)
    bar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
    local bg = bar:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints(bar)
    bg:SetColorTexture(0, 0, 0, 0.5)
    -- Cell dividers over the fill (ARTWORK sublevel 7), under the percent text (OVERLAY).
    bar.dividers = {}
    for i = 1, CELLS - 1 do
        local d = bar:CreateTexture(nil, "ARTWORK", nil, 7)
        d:SetColorTexture(0, 0, 0, 0.8)
        d:SetWidth(1)
        bar.dividers[i] = d
    end
    bar.text = bar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    bar.text:SetPoint("CENTER", bar, "CENTER", 0, 0)
    bar:EnableMouse(true)
    bar:SetScript("OnEnter", showTooltip)
    bar:SetScript("OnLeave", hideTooltip)
    bar:Hide()
end

local function place()
    local parent = UIParent
    local width = type(parent) == "table" and call(parent.GetWidth, parent)
    bar:ClearAllPoints()
    bar:SetPoint("TOP", UIParent, "TOP", 0, -GAP)
    width = math.floor((type(width) == "number" and width > 0 and width or 1024) * SHARE)
    bar:SetWidth(width)
    for i, d in ipairs(bar.dividers) do
        d:ClearAllPoints()
        d:SetPoint("TOPLEFT", bar, "TOPLEFT", math.floor(width * i / CELLS), 0)
        d:SetPoint("BOTTOMLEFT", bar, "BOTTOMLEFT", math.floor(width * i / CELLS), 0)
    end
    rep:SetWidth(width)
end

-- Refreshes the reputation bar: under the XP bar while that shows, else in its place at the top.
local function updateRep()
    local name, standing, value, span = watched()
    if not on or not name then
        rep:Hide()
        return
    end
    local color = standingColor(standing)
    rep.name, rep.standing, rep.value, rep.span, rep.color = name, standing, math.max(value, 0), span, color
    rep:SetMinMaxValues(0, span > 0 and span or 1)
    rep:SetValue(span > 0 and rep.value or 1)
    rep:SetStatusBarColor(color[1], color[2], color[3])
    rep:ClearAllPoints()
    if call(bar.IsShown, bar) then
        rep:SetPoint("TOP", bar, "BOTTOM", 0, -REP_GAP)
    else
        rep:SetPoint("TOP", UIParent, "TOP", 0, -GAP)
    end
    rep:Show()
end

-- Refreshes the bar's value and text; hides it while the layout is off, the client lacks the XP API or the player
-- is at the maximum level. newLevel is PLAYER_LEVEL_UP's level, which UnitLevel may not report yet.
function XPBar.Update(newLevel)
    if not bar then
        return
    end
    if on then
        ns.Layout.Refade()
    end
    local xp, max = number(call(UnitXP, "player")), number(call(UnitXPMax, "player"))
    local level, cap = number(newLevel) or number(call(UnitLevel, "player")), maxLevel()
    if not on or not xp or not max or max <= 0 or (level and cap and level >= cap) then
        bar:Hide()
        updateRep()
        return
    end
    local rested = number(call(GetXPExhaustion)) or 0
    bar.xp, bar.max, bar.rested = xp, max, rested
    bar:SetMinMaxValues(0, max)
    bar:SetValue(xp)
    local color = rested > 0 and REST_COLOR or XP_COLOR
    bar:SetStatusBarColor(color[1], color[2], color[3])
    bar.text:SetText(("%d%%"):format(percent(xp, max)))
    bar:Show()
    updateRep()
end

-- Returns the lowest of the XP and reputation bars that shows, else nil.
function XPBar.Frame()
    for _, b in ipairs({ rep, bar }) do
        if b and call(b.IsShown, b) then
            return b
        end
    end
end

local function onChange(layoutOn)
    on = layoutOn and ns.Check.Ready("XP bar")
    if on then
        -- The manager too: entering a battleground swaps its bars (honor) and fades the containers back in.
        for _, name in ipairs({ "StatusTrackingBarManager", "MainStatusTrackingBarContainer",
            "SecondaryStatusTrackingBarContainer", "MainMenuExpBar" }) do
            if type(_G[name]) == "table" then
                ns.Layout.Conceal(name)
            end
        end
        if not bar then
            create()
            createRep()
        end
        place()
    end
    XPBar.Update()
end

ns.Layout.OnChange(onChange)
