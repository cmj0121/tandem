local _, ns = ...

-- The quest tracker in a battleground: collapsed to its header on arrival, expanded again on leaving. It is collapsed
-- once per visit, so a player who expands it keeps it open, and one found collapsed is never touched. It goes through
-- the client's own collapse call and only out of combat, as the tracker holds secure quest item buttons.
local Tracker = {}
ns.Tracker = Tracker

local call = ns.Store.Call
-- Whether this battleground visit was handled, and whether Tandem collapsed the tracker in it.
local visited, collapsed = false, false

local function log(what)
    ns.Debug.LogTo("tracker", what, 20)
end

-- Collapses or expands the tracker; returns whether the client took it.
local function setCollapsed(on)
    local tracker = _G.ObjectiveTrackerFrame
    local ok, err
    if type(tracker) == "table" and type(tracker.SetCollapsed) == "function" then
        ok, err = pcall(tracker.SetCollapsed, tracker, on)
    else
        ok, err = pcall(on and _G.ObjectiveTracker_Collapse or _G.ObjectiveTracker_Expand)
    end
    log(("collapse %s: %s"):format(tostring(on), ok and "ok" or tostring(err)))
    return ok
end

local function isCollapsed()
    local tracker = _G.ObjectiveTrackerFrame
    if type(tracker) ~= "table" then
        return false
    end
    if type(tracker.IsCollapsed) == "function" then
        return call(tracker.IsCollapsed, tracker) == true
    end
    return tracker.collapsed == true
end

-- Runs on each loading screen, on a zone change and when combat ends; in combat it waits for that end. A call the
-- client refuses is tried again on the next run.
function Tracker.Update()
    if call(_G.InCombatLockdown) == true or not ns.Check.Ready("Battleground tracker") then
        return
    end
    if ns.Store.InBattleground() then
        if visited then
            return
        end
        if isCollapsed() then
            visited = true
        elseif setCollapsed(true) then
            visited, collapsed = true, true
        end
    else
        visited = false
        if collapsed and (not isCollapsed() or setCollapsed(false)) then
            collapsed = false
        end
    end
end
