local _, ns = ...

-- The incoming alert: a fixed row of five small buttons at the right edge of the screen, shown only in a battleground
-- (D1, D6). [1] [2] [3] [more] send "!! N attacker coming in XXX!!" and [safe] sends "!! XXX is safe!!" to the raid
-- chat, in the client's language (D2, D4, D7). The client locks addon chat for the whole battleground, so each button
-- is a secure one that runs a "/raid ..." macro. In combat the client lets no addon change a macro, or show or hide the
-- row: the macros keep the place read last out of combat, which the line above the row names, in gold once the player
-- has left it. The place is the subzone, else the minimap's zone text, else the zone (D3). Every read goes through
-- Store.Call, so a secret or raising one is read as absent.
local Incoming = {}
ns.Incoming = Incoming

local SIZE, GAP = 28, 4
-- The least space on each side of a label; a longer label widens its button.
local PAD = 6
local RIGHT, DROP = -16, -100
local FALLBACK_FONT = "Fonts\\FRIZQT__.TTF"
local FONT_SIZE = 14
local RED = { 1, 0.45, 0.35 }
local GREEN = { 0.35, 1, 0.45 }
local WHITE = { 1, 1, 1 }
local GOLD = { 1, 0.82, 0 }
local SAFE = "safe"
-- Left to right: what each button sends, its label's locale key and colour.
local BUTTONS = {
    { count = "1", label = "1", colour = RED },
    { count = "2", label = "2", colour = RED },
    { count = "3", label = "3", colour = RED },
    { count = "4+", label = "more", colour = RED },
    { count = SAFE, label = "safe", colour = GREEN },
}
local PLACES = { "GetSubZoneText", "GetMinimapZoneText", "GetZoneText" }

local call = ns.Store.Call
local frame
local buttons = {}
-- The place the macros name, or nil when there is none.
local macroPlace

local function inBattleground()
    local _, kind = call(_G.IsInInstance)
    return kind == "pvp"
end

local function inCombat()
    return call(_G.InCombatLockdown) == true
end

-- Returns the most exact name the client has for where the player is, or nil.
local function location()
    for _, name in ipairs(PLACES) do
        local text = call(_G[name])
        if type(text) == "string" and text ~= "" then
            return text
        end
    end
end

-- Returns the macro that sends the alert for count ("1", "2", "3", "4+" or "safe") at place.
local function macro(count, place)
    local L = ns.L
    local text = count == SAFE and L["!! %s is safe!!"]:format(place)
        or L["!! %s attacker coming in %s!!"]:format(count, place)
    return (_G.SLASH_RAID1 or "/raid") .. " " .. text
end

-- Runs after the macro on each click: says so when there was no place to name, and so no macro.
local function clicked(count)
    if macroPlace then
        ns.Debug.Log(("incoming: clicked %s at %s"):format(count, macroPlace))
    else
        ns.Debug.Log("incoming: not sent, no location")
        print(ns.L["Tandem: the alert could not be sent"])
    end
end

-- Returns a new button for info, and its width.
local function newButton(info)
    local b = CreateFrame("Button", nil, frame, "SecureActionButtonTemplate")
    local bg = b:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints(b)
    bg:SetColorTexture(0, 0, 0, 0.7)
    b:SetHighlightTexture("Interface\\Buttons\\UI-Common-MouseHilight")
    b.label = b:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    call(b.label.SetFont, b.label, _G.STANDARD_TEXT_FONT or FALLBACK_FONT, FONT_SIZE, "OUTLINE")
    b.label:SetPoint("CENTER", b, "CENTER", 0, 0)
    b.label:SetTextColor(info.colour[1], info.colour[2], info.colour[3])
    b.label:SetText(ns.L[info.label])
    local width = math.max(SIZE, math.ceil(b.label:GetStringWidth()) + 2 * PAD)
    b:SetSize(width, SIZE)
    b:RegisterForClicks("LeftButtonUp")
    b:SetAttribute("useOnKeyDown", false)
    b:SetAttribute("type", "macro")
    b:SetScript("PostClick", function()
        clicked(info.count)
    end)
    return b, width
end

local function make()
    frame = CreateFrame("Frame", "TandemIncoming", UIParent)
    frame:SetPoint("RIGHT", UIParent, "RIGHT", RIGHT, DROP)
    local x = 0
    for _, info in ipairs(BUTTONS) do
        local b, width = newButton(info)
        b:SetPoint("LEFT", frame, "LEFT", x, 0)
        x = x + width + GAP
        buttons[#buttons + 1] = { button = b, count = info.count }
    end
    frame:SetSize(x - GAP, SIZE)
    frame.place = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    frame.place:SetPoint("BOTTOMRIGHT", frame, "TOPRIGHT", 0, GAP)
end

-- Names the macros' place above the row, in gold when the player is somewhere else.
local function showPlace(here)
    local colour = macroPlace == here and WHITE or GOLD
    frame.place:SetText(macroPlace or "?")
    frame.place:SetTextColor(colour[1], colour[2], colour[3])
end

-- Shows the buttons in a battleground, making them the first time, with macros for the player's place, and hides them
-- elsewhere. In combat it only refreshes the line above the row. Runs at login, on each zone or subzone change and when
-- combat ends.
function Incoming.Update()
    local active = inBattleground() and ns.Check.Ready("Incoming alert")
    if inCombat() then
        if frame and active then
            showPlace(location())
        end
        return
    end
    if active then
        if not frame then
            make()
        end
        macroPlace = location()
        for _, b in ipairs(buttons) do
            b.button:SetAttribute("macrotext", macroPlace and macro(b.count, macroPlace) or nil)
        end
        showPlace(macroPlace)
        frame:Show()
    elseif frame then
        frame:Hide()
    end
end
