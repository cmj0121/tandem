local _, ns = ...

-- The incoming alert: a fixed row of five small buttons at the right edge of the screen, shown only in a battleground
-- (D1, D6), in combat too: they are plain buttons, so showing and hiding them is never blocked. [1] [2] [3] [more] send
-- "!! N attacker coming in XXX!!" and [safe] sends "!! XXX is safe!!" to the battleground's group chat, in the client's
-- language (D2, D4, D7). The place is read at the click: the subzone, else the minimap's zone text, else the zone (D3).
-- When the client has locked addon chat, the send raises or no place is known, nothing is sent and one local line says
-- so (D5). Every read goes through Store.Call, so a secret or raising one is read as absent.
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

local function inBattleground()
    local _, kind = call(_G.IsInInstance)
    return kind == "pvp"
end

local function chatAPI(name)
    return type(_G.C_ChatInfo) == "table" and _G.C_ChatInfo[name] or nil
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

local function fail(why)
    ns.Debug.Log("incoming: not sent, " .. why)
    print(ns.L["Tandem: the alert could not be sent"])
end

-- Sends the alert for count ("1", "2", "3", "4+" or "safe") and the player's place; does nothing outside a
-- battleground.
function Incoming.Send(count)
    if not inBattleground() then
        return
    end
    if call(chatAPI("InChatMessagingLockdown")) == true then
        fail("chat lockdown")
        return
    end
    local place = location()
    if not place then
        fail("no location")
        return
    end
    local L = ns.L
    local text = count == SAFE and L["!! %s is safe!!"]:format(place)
        or L["!! %s attacker coming in %s!!"]:format(count, place)
    local channel = call(_G.IsInGroup, _G.LE_PARTY_CATEGORY_INSTANCE or 2) == true and "INSTANCE_CHAT" or "RAID"
    local ok, err = pcall(chatAPI("SendChatMessage") or _G.SendChatMessage, text, channel)
    if not ok then
        fail(tostring(err))
    end
end

-- Returns a new button for info, and its width.
local function newButton(info)
    local b = CreateFrame("Button", nil, frame)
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
    b:SetScript("OnClick", function()
        Incoming.Send(info.count)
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
    end
    frame:SetSize(x - GAP, SIZE)
end

-- Shows the buttons in a battleground, making them the first time, and hides them elsewhere.
function Incoming.Update()
    if inBattleground() and ns.Check.Ready("Incoming alert") then
        if not frame then
            make()
        end
        frame:Show()
    elseif frame then
        frame:Hide()
    end
end
