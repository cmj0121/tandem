local _, ns = ...

-- Auction icons (craft icons D1): the one look of every control and item Tandem shows at the Auction House, a cropped
-- icon in a 1 px border. A button's words live in its tooltip.
local AuctionIcon = {}
ns.AuctionIcon = AuctionIcon

local ICONS = "Interface\\Icons\\"
local CROP_LOW, CROP_HIGH = 0.07, 0.93
local DIM = 0.55
local GOLD, EDGE = { 1, 0.82, 0 }, { 0.35, 0.35, 0.35 }

-- AuctionIcon.Dress(texture, r, g, b): crops the icon's built-in frame off and colours its border, for a texture made
-- by AuctionIcon.Icon.
function AuctionIcon.Dress(texture, r, g, b)
    texture:SetTexCoord(CROP_LOW, CROP_HIGH, CROP_LOW, CROP_HIGH)
    texture.border:SetColorTexture(r, g, b, 1)
end

-- AuctionIcon.Icon(parent, size) -> texture: a square icon with its border behind it (texture.border), not yet placed.
function AuctionIcon.Icon(parent, size)
    local icon = parent:CreateTexture(nil, "ARTWORK")
    icon:SetSize(size, size)
    icon.border = parent:CreateTexture(nil, "BORDER")
    icon.border:SetPoint("TOPLEFT", icon, "TOPLEFT", -1, 1)
    icon.border:SetPoint("BOTTOMRIGHT", icon, "BOTTOMRIGHT", 1, -1)
    AuctionIcon.Dress(icon, EDGE[1], EDGE[2], EDGE[3])
    return icon
end

local function read(text)
    if type(text) == "function" then
        text = ns.Store.Call(text)
    end
    return type(text) == "string" and text or nil
end

local function showTooltip(button)
    local tip = GameTooltip
    if type(tip) ~= "table" then
        return
    end
    tip:SetOwner(button, "ANCHOR_RIGHT")
    tip:SetText(read(button.label) or "")
    local note = read(button.note)
    if note then
        tip:AddLine(note, 0.8, 0.8, 0.8, true)
    end
    tip:Show()
end

-- Desaturates and disables the button, or restores it; its tooltip shows either way.
local function setIconEnabled(button, enabled)
    enabled = enabled and true or false
    button.icon:SetDesaturated(not enabled)
    button:SetEnabled(enabled)
end

-- Shows text at the icon's bottom right, nothing for nil.
local function setCountText(button, text)
    button.count:SetText(text or "")
end

-- A gold border at full strength, or a dim icon: for icons used as tabs.
local function setSelected(button, selected)
    local c = selected and GOLD or EDGE
    AuctionIcon.Dress(button.icon, c[1], c[2], c[3])
    button:SetAlpha(selected and 1 or DIM)
end

-- AuctionIcon.Button(parent, name|nil, { size, icon, label, note|nil, onClick }) -> button: an icon button whose
-- tooltip is label, then note, either one a text or a function returning it at each hover; icon is a file name in
-- Interface\Icons. It has the methods SetIconEnabled(bool), SetCountText(text|nil) and SetSelected(bool).
function AuctionIcon.Button(parent, name, opts)
    local button = CreateFrame("Button", name, parent)
    button:SetSize(opts.size, opts.size)
    button.label, button.note = opts.label, opts.note
    button.icon = AuctionIcon.Icon(button, opts.size - 2)
    button.icon:SetPoint("CENTER", button, "CENTER", 0, 0)
    button.icon:SetTexture(ICONS .. opts.icon)
    button:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
    button.count = button:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    button.count:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT", -1, 2)
    -- The same font with an outline, to read over a busy icon.
    local font, size = button.count:GetFont()
    if font then
        button.count:SetFont(font, size, "OUTLINE")
    end
    -- A disabled button still says what it is.
    if button.SetMotionScriptsWhileDisabled then
        button:SetMotionScriptsWhileDisabled(true)
    end
    button.SetIconEnabled, button.SetCountText, button.SetSelected = setIconEnabled, setCountText, setSelected
    button:SetScript("OnClick", opts.onClick)
    button:SetScript("OnEnter", showTooltip)
    button:SetScript("OnLeave", ns.View.HideTooltip)
    return button
end
