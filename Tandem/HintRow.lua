local _, ns = ...

-- The hint row (PLAN D4): one row of the centre column's hint icons (the Shaman's shield, Stormstrike and Maelstrom
-- icons, the weapon proc icon and the five-second icon), each SIZE px, above the swing bar and the distance text. Only
-- the shown icons take a place: they are packed left to right by their order, GAP px apart, and the group is centred
-- on the screen's centre line at Y. Each icon's own Show and Hide lay the row out again; the icons are not secure, so
-- that is fine in combat.
local HintRow = {}
ns.HintRow = HintRow

HintRow.SIZE = 36
HintRow.GAP = 4
-- The row's centre below the screen's centre (spanning -66..-102); the swing bar (Swing: centre -116) is 4 px under it.
HintRow.Y = -84

local call = ns.Store.Call
-- The registered icons, kept sorted by order: { frame, order }.
local entries = {}

-- Places the shown icons, by order, centred on the screen's centre line at Y.
function HintRow.Layout()
    local shown = {}
    for _, e in ipairs(entries) do
        if call(e.frame.IsShown, e.frame) then
            shown[#shown + 1] = e.frame
        end
    end
    local step = HintRow.SIZE + HintRow.GAP
    local x = math.floor((1 - #shown) * step / 2)
    for _, f in ipairs(shown) do
        f:ClearAllPoints()
        f:SetPoint("CENTER", _G.UIParent, "CENTER", x, HintRow.Y)
        x = x + step
    end
end

-- Adds the icon frame to the row at the given order (lower is further left), sized SIZE, laid out again whenever it
-- shows or hides.
function HintRow.Add(frame, order)
    frame:SetSize(HintRow.SIZE, HintRow.SIZE)
    local at = #entries + 1
    for i, e in ipairs(entries) do
        if order < e.order then
            at = i
            break
        end
    end
    table.insert(entries, at, { frame = frame, order = order })
    call(frame.HookScript, frame, "OnShow", HintRow.Layout)
    call(frame.HookScript, frame, "OnHide", HintRow.Layout)
    HintRow.Layout()
end
