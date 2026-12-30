local _, ns = ...

-- The quest tracker in a battleground: its quest lists fade out and let clicks through, leaving its header, and come
-- back on leaving. The client's own collapse call is never used: called by an addon it taints the tracker, and the next
-- Edit Mode update then raises on the auras the tracker reads. Alpha and mouse taint nothing. The scenario and widget
-- lists stay, as they can show the battleground's own goals. Only out of combat, as the lists hold secure quest item
-- buttons.
local Tracker = {}
ns.Tracker = Tracker

local LISTS = { "QuestObjectiveTracker", "CampaignQuestObjectiveTracker", "AchievementObjectiveTracker",
    "AdventureObjectiveTracker", "MonthlyActivitiesObjectiveTracker", "InitiativeTasksObjectiveTracker",
    "ProfessionsRecipeTracker", "BonusObjectiveTracker", "WorldQuestObjectiveTracker" }

local call = ns.Store.Call
-- The faded lists: { frame, alpha, mouse, kids } by name, as they were before.
local faded = {}

local function fade(name)
    local f = _G[name]
    if type(f) ~= "table" or type(f.SetAlpha) ~= "function" then
        return
    end
    local was = faded[name]
    if not was then
        was = { frame = f, alpha = call(f.GetAlpha, f) or 1, mouse = call(f.IsMouseEnabled, f) == true, kids = {} }
        faded[name] = was
    end
    pcall(f.SetAlpha, f, 0)
    pcall(f.EnableMouse, f, false)
    ns.Layout.MuteChildren(f, was.kids)
end

local function restore(name)
    local was = faded[name]
    pcall(was.frame.SetAlpha, was.frame, was.alpha)
    pcall(was.frame.EnableMouse, was.frame, was.mouse)
    for child, mouse in pairs(was.kids) do
        pcall(child.EnableMouse, child, mouse)
    end
    faded[name] = nil
end

-- Runs on each loading screen, on a zone change and when combat ends; in combat it waits for that end. In a
-- battleground each run fades again, for the lines the client added since.
function Tracker.Update()
    if call(_G.InCombatLockdown) == true then
        return
    end
    if ns.Store.InBattleground() and ns.Check.Ready("Battleground tracker") then
        for _, name in ipairs(LISTS) do
            fade(name)
        end
    else
        for name in pairs(faded) do
            restore(name)
        end
    end
end
