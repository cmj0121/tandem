local _, ns = ...

-- Display helpers shared by the slash command and the judges: the player, slot labels, item links and scores.
local View = {}
ns.View = View

local L = ns.L
local Safe = ns.Store.Safe

View.SLOT_LABELS = {
    head = "Head", neck = "Neck", shoulder = "Shoulder", back = "Back", chest = "Chest", wrist = "Wrist",
    hands = "Hands", waist = "Waist", legs = "Legs", feet = "Feet", finger = "Finger", trinket = "Trinket",
    mainhand = "Main hand", offhand = "Off hand", twohand = "Two-hand", ranged = "Ranged",
}

local QUALITY_HEX = {
    [0] = "9d9d9d", "ffffff", "1eff00", "0070dd", "a335ee", "ff8000", "e6cc80", "00ccff",
}

local requested = {}

-- Hides GameTooltip where the client has one; the OnLeave script of Tandem's frames.
function View.HideTooltip()
    if type(GameTooltip) == "table" then
        GameTooltip:Hide()
    end
end

-- Prints the refusal and returns true while in combat (decision 9).
function View.InCombat()
    if InCombatLockdown and InCombatLockdown() then
        print(L["Tandem: not available in combat"])
        return true
    end
    return false
end

-- Returns the player's localised class name, class file and level, or nil when the client hides any of them; says
-- so unless quiet.
function View.Player(quiet)
    local name, classFile, level
    if UnitClass then
        name, classFile = UnitClass("player")
        name, classFile = Safe(name), Safe(classFile)
    end
    if UnitLevel then
        level = Safe(UnitLevel("player"))
    end
    if type(classFile) ~= "string" or type(level) ~= "number" or level < 1 then
        if not quiet then
            print(L["Tandem: your class or level is not known yet; try again in a moment"])
        end
        return nil
    end
    return type(name) == "string" and name or classFile, classFile, level
end

-- Asks the client to load an item, once per session.
function View.RequestItem(id)
    if not requested[id] and C_Item and C_Item.RequestLoadItemDataByID then
        requested[id] = true
        C_Item.RequestLoadItemDataByID(id)
    end
end

-- Returns the client's link for an item when cached; else builds one from the id in its quality colour and asks
-- the client to load the item for next time.
function View.ItemLink(id, quality)
    if C_Item and C_Item.GetItemInfo then
        local name, link = C_Item.GetItemInfo(id)
        link = Safe(link)
        if type(link) == "string" then
            return link
        end
        if Safe(name) == nil then
            View.RequestItem(id)
        end
    end
    return ("|cff%s|Hitem:%d::::::::::::::|h[%s]|h|r"):format(QUALITY_HEX[quality] or QUALITY_HEX[1], id,
        L["item #%d"]:format(id))
end

function View.SlotLabel(slot)
    return L[View.SLOT_LABELS[slot]]
end

-- Returns a stat score as shown beside an item, one decimal; "" for an item without stats (nil).
function View.ScoreText(score)
    return score and ("%.1f"):format(score) or ""
end

-- The player frame's mana bar, first found: each candidate's name and how to reach it from PlayerFrame.
local MANA_BARS = {
    { "PlayerFrameManaBar", function() return _G.PlayerFrameManaBar end },
    { "PlayerFrame_GetManaBar", function() return ns.Store.Call(_G.PlayerFrame_GetManaBar) end },
    { "PlayerFrame.manabar", function(p) return p.manabar end },
    { "ManaBarArea.ManaBar", function(p)
        for _, k in ipairs({ "PlayerFrameContent", "PlayerFrameContentMain", "ManaBarArea", "ManaBar" }) do
            if type(p) ~= "table" then
                return nil
            end
            p = p[k]
        end
        return p
    end },
}

-- The anchor each tag last logged.
local logged = {}

-- Returns f:method()'s two results when the first is a plain number, else nil.
local function read(f, method)
    local fn = type(f) == "table" and f[method]
    if type(fn) ~= "function" then
        return nil
    end
    local ok, a, b = pcall(fn, f)
    a = ok and Safe(a) or nil
    if type(a) ~= "number" then
        return nil
    end
    return a, Safe(b)
end

-- Whether a candidate bar is a frame whose bottom, centre and scale read as plain numbers.
local function usable(bar)
    return type(bar) == "table" and read(bar, "GetBottom") ~= nil and read(bar, "GetCenter") ~= nil
        and read(bar, "GetEffectiveScale") ~= nil
end

-- Places frame's top centre below px under the player frame's mana bar and x px right of the player frame's centre,
-- else below px under the player frame's bottom edge (whose box reaches below the bars), x px right of its centre;
-- false without a player frame. Anchored to the bar, the x offset is the centres' screen distance in frame's own
-- scale, so a scaled player frame (Edit Mode's Frame Size) keeps the icon where it was; when any centre or scale is
-- unreadable, the player frame anchor is used. Logs the anchor and both bottoms under tag while debug is on, once per
-- anchor.
function View.UnderPlayer(frame, x, below, tag)
    local player = _G.PlayerFrame
    if type(player) ~= "table" then
        return false
    end
    local name, bar = "PlayerFrame", nil
    for _, c in ipairs(MANA_BARS) do
        local ok, found = pcall(c[2], player)
        if ok and usable(found) then
            name, bar = c[1], found
            break
        end
    end
    local xoff
    if bar then
        local px, bx = read(player, "GetCenter"), read(bar, "GetCenter")
        local ps, bs, fs = read(player, "GetEffectiveScale"), read(bar, "GetEffectiveScale"),
            read(frame, "GetEffectiveScale")
        if px and ps and fs and fs > 0 then
            xoff = (px * ps - bx * bs) / fs + x
        end
    end
    frame:ClearAllPoints()
    if xoff then
        frame:SetPoint("TOP", bar, "BOTTOM", xoff, -below)
    else
        name = "PlayerFrame"
        frame:SetPoint("TOP", player, "BOTTOM", x, -below)
    end
    if logged[tag] ~= name and ns.Debug.IsOn() then
        logged[tag] = name
        ns.Debug.Log(("%s: anchor=%s frameBottom=%s barBottom=%s"):format(tag, name,
            tostring((read(player, "GetBottom"))), tostring(bar and (read(bar, "GetBottom")))))
    end
    return true
end
