local _, ns = ...

-- The debug recorder (stage 12, D13): off by default; `/tandem debug on` records the lines modules pass to
-- Debug.Log (time, combat state and what) into the TandemDebug saved variable, which the client writes to disk on
-- /reload or logout for a developer to read. Nothing is printed while it records. A snapshot (2 s after login, on
-- every layout change, or `/tandem debug snap`) lists every named, visible child of UIParent in the bottom band and
-- the known status (XP) bar frames, to find which Blizzard frame shows where; it also walks the minimap's frames and
-- lists the minimap and coordinate CVars, to find the client's own coordinates text (D11). It hooks only the client's
-- error handler, to keep Lua errors with their stack while it records.
local Debug = {}
ns.Debug = Debug

local MAX = 300
-- Frames whose state a snapshot always logs, shown or not: Blizzard's status (XP / reputation) bars.
local WATCHED = { "MainStatusTrackingBarContainer", "SecondaryStatusTrackingBarContainer", "StatusTrackingBarManager",
    "MainMenuExpBar", "MainMenuBarExpBar", "ReputationWatchBar", "MainMenuBarMaxLevelBar" }
-- A snapshot lists visible frames whose bottom edge sits this low on screen.
local BAND = 300
-- A snapshot reads at most this many UIParent children.
local MAX_CHILDREN = 400
-- The minimap probe walks this deep under MinimapCluster and Minimap, reads at most this many frames and regions, and
-- logs at most this many of them; it logs at most this many CVars.
local MM_DEPTH, MM_NODES, MM_LINES, MM_CVARS = 6, 600, 60, 30

local call = ns.Store.Call

local function db()
    if type(TandemDebug) ~= "table" then
        TandemDebug = {}
    end
    if type(TandemDebug.log) ~= "table" then
        TandemDebug.log = {}
    end
    return TandemDebug
end

function Debug.IsOn()
    return type(TandemDebug) == "table" and TandemDebug.on == true
end

local function text(v)
    if type(v) == "table" then
        return tostring(call(v.GetName, v) or "<frame>")
    end
    return tostring(v)
end

-- Appends one line (time, combat, what) while recording; the oldest lines go past MAX.
function Debug.Log(what)
    if not Debug.IsOn() then
        return
    end
    local log = db().log
    log[#log + 1] = ("%.2f combat=%s %s"):format(tonumber((call(GetTime))) or 0,
        tostring(call(InCombatLockdown) == true), what)
    while #log > MAX do
        table.remove(log, 1)
    end
end

local function append(channel, what, max)
    local d = db()
    if type(d[channel]) ~= "table" then
        d[channel] = {}
    end
    local log = d[channel]
    log[#log + 1] = ("%.2f combat=%s %s"):format(tonumber((call(GetTime))) or 0,
        tostring(call(InCombatLockdown) == true), what)
    while #log > (max or MAX) do
        table.remove(log, 1)
    end
end

-- Appends one line (time, combat, what) to TandemDebug[channel] while recording, keeping its last max lines (MAX by
-- default): a feature's in-game evidence there outlives the login lines that flush the shared log.
function Debug.LogTo(channel, what, max)
    if Debug.IsOn() then
        append(channel, what, max)
    end
end

-- Debug.Record(channel, what, max): as LogTo, but written whether the recorder is on or off, for a feature whose
-- in-game evidence must be there without the player turning debug on first.
function Debug.Record(channel, what, max)
    append(channel, what, max)
end

local function describe(f)
    local alpha = tonumber(call(f.GetEffectiveAlpha, f) or call(f.GetAlpha, f))
    return ("shown %s visible %s alpha %s at %s,%s size %sx%s parent %s"):format(text(call(f.IsShown, f)),
        text(call(f.IsVisible, f)), alpha and ("%.2f"):format(alpha) or "nil", text(call(f.GetLeft, f)),
        text(call(f.GetBottom, f)), text(call(f.GetWidth, f)), text(call(f.GetHeight, f)), text(call(f.GetParent, f)))
end

-- The snapshot line for one UIParent child, or nil when it is unnamed, hidden or above the band.
local function childLine(f)
    local name = type(f) == "table" and call(f.GetName, f)
    local bottom = type(f) == "table" and tonumber(call(f.GetBottom, f))
    if type(name) == "string" and bottom and bottom < BAND and call(f.IsVisible, f) then
        return "  frame " .. name .. ": " .. describe(f)
    end
end

-- Reads one probed node: logs it when it is named or a FontString with text, and queues its children and regions
-- while above MM_DEPTH. Returns the lines logged (0 or 1).
local function visit(node, queue, seen)
    local f, chain, depth = node[1], node[2], node[3]
    local name, kind, label = call(f.GetName, f), call(f.GetObjectType, f), call(f.GetText, f)
    label = type(label) == "string" and label or ""
    local logged = 0
    if type(name) == "string" or (kind == "FontString" and label ~= "") then
        Debug.Log(("  mmtree %s %s shown %s text %s"):format(chain, text(kind), text(call(f.IsShown, f)),
            (label:gsub("|", "||"))))
        logged = 1
    end
    if depth < MM_DEPTH then
        for _, list in ipairs({ { "c", f.GetChildren }, { "r", f.GetRegions } }) do
            for i, kid in ipairs({ call(list[2], f) }) do
                if #queue >= MM_NODES then
                    return logged
                end
                if type(kid) == "table" and not seen[kid] then
                    seen[kid] = true
                    local kidName = call(kid.GetName, kid)
                    queue[#queue + 1] = { kid, chain .. "." .. (type(kidName) == "string" and kidName or list[1] .. i),
                        depth + 1 }
                end
            end
        end
    end
    return logged
end

-- Walks MinimapCluster and Minimap breadth first, so each node is seen at its shallowest depth, logging every named
-- node and every FontString with text as "mmtree <chain> <type> shown <shown> text <text>". A node that raises is
-- skipped.
local function probeMinimap()
    local queue, seen, lines = {}, {}, 0
    for _, name in ipairs({ "MinimapCluster", "Minimap" }) do
        local f = _G[name]
        if type(f) == "table" and not seen[f] then
            seen[f] = true
            queue[#queue + 1] = { f, name, 0 }
        end
    end
    local i = 1
    while queue[i] and lines < MM_LINES do
        local ok, logged = pcall(visit, queue[i], queue, seen)
        lines = lines + (ok and logged or 0)
        i = i + 1
    end
end

-- Logs "mmcvar <name>=<value>" for each console CVar whose name holds "coord" or "minimap", any case.
local function probeCVars()
    local console = _G.C_Console
    local all = type(console) == "table" and console.GetAllCommands
    if type(all) ~= "function" then
        all = _G.ConsoleGetAllCommands
    end
    all = call(all)
    if type(all) ~= "table" then
        return
    end
    local lines = 0
    for _, command in ipairs(all) do
        local name = type(command) == "table" and command.command or command
        local low = type(name) == "string" and name:lower() or ""
        if low:find("coord", 1, true) or low:find("minimap", 1, true) then
            Debug.Log(("  mmcvar %s=%s"):format(name, text(ns.Store.GetCVar(name))))
            lines = lines + 1
            if lines >= MM_CVARS then
                return
            end
        end
    end
end

-- Logs the watched status bar frames, the minimap probe and its CVars, then every named, visible UIParent child in
-- the bottom band.
function Debug.Snapshot(why)
    if not Debug.IsOn() then
        return
    end
    Debug.Log("snapshot " .. tostring(why))
    for _, name in ipairs(WATCHED) do
        local f = _G[name]
        local ok, state = pcall(describe, f)
        Debug.Log("  watch " .. name .. ": " .. (type(f) ~= "table" and "missing" or ok and state or "unreadable"))
    end
    probeMinimap()
    pcall(probeCVars)
    local parent = _G.UIParent
    local children = type(parent) == "table" and { pcall(parent.GetChildren, parent) } or { false }
    if not children[1] then
        return
    end
    -- Each child is read under pcall, at most MAX_CHILDREN of them: a forbidden or odd frame is skipped, never an
    -- error, and a crowded UIParent cannot make the snapshot run too long.
    for i = 2, math.min(#children, MAX_CHILDREN + 1) do
        local ok, line = pcall(childLine, children[i])
        if ok and line then
            Debug.Log(line)
        end
    end
end

local function checkLines()
    for _, feature in ipairs(ns.Check.Status()) do
        local apis = {}
        for i, api in ipairs(feature.apis) do
            apis[i] = api.path .. " " .. (api.ok and "ok" or "missing")
        end
        Debug.Log(("check %s: %s (%s)"):format(feature.name, feature.ok and "ok" or "missing",
            table.concat(apis, ", ")))
    end
    for _, probe in ipairs(ns.Check.Probes()) do
        Debug.Log(("probe %s: %s"):format(probe.path, probe.ok and "ok" or "missing"))
    end
end

-- Logs what /tandem check prints, in English: "check <feature>: ok|missing (<path> ok|missing, ...)" per feature,
-- then "probe <path>: ok|missing" per probe.
function Debug.Check()
    if Debug.IsOn() then
        pcall(checkLines)
    end
end

-- The client's taint log CVar: 1 writes Logs/taint.log, naming the addon code that tainted a blocked action.
local TAINT_CVAR = "taintLog"
-- TandemDebug.blocked keeps the last this many blocked actions, apart from the busy log.
local MAX_BLOCKED = 50
-- A blocked line carries at most this many characters of the call stack.
local MAX_STACK = 600

-- TandemDebug.errors keeps the last this many Lua errors; each carries at most MAX_STACK characters of stack and of
-- locals.
local MAX_ERRORS = 20
local errorsHooked = false
-- Out of combat a blocked action is logged once per key in this many seconds; in combat once per fight (D2).
local BLOCKED_WINDOW = 60
-- The blocked actions seen in the current window, by key (event, func and site): { at, n, site, event, combat }.
local seen = {}
-- Stack files that only dispatch, never the cause of a blocked action (D1).
local DISPATCH = { Debug = true, Store = true, Tandem = true }

-- While recording, keeps "<time> <message> stack=<stack> locals=<locals>" for a Lua error in TandemDebug.errors,
-- then hands it to the client's own handler as before.
local function recordError(msg)
    local d = db()
    if type(d.errors) ~= "table" then
        d.errors = {}
    end
    local entry = ("%.2f %s"):format(tonumber((call(GetTime))) or 0, tostring(msg))
    local stack = call(debugstack, 3, 12, 0)
    if type(stack) == "string" and stack ~= "" then
        entry = entry .. " stack=" .. stack:sub(1, MAX_STACK):gsub("\n", " | ")
    end
    local locals = call(debuglocals, 4)
    if type(locals) == "string" and locals ~= "" then
        entry = entry .. " locals=" .. locals:sub(1, MAX_STACK):gsub("\n", " | ")
    end
    d.errors[#d.errors + 1] = entry
    while #d.errors > MAX_ERRORS do
        table.remove(d.errors, 1)
    end
end

-- Wraps the client's error handler once, so a Lua error is recorded (while debug is on) and still shown as before.
local function hookErrors()
    if errorsHooked or type(geterrorhandler) ~= "function" or type(seterrorhandler) ~= "function" then
        return
    end
    local previous = geterrorhandler()
    errorsHooked = pcall(seterrorhandler, function(msg, ...)
        if Debug.IsOn() then
            pcall(recordError, msg)
        end
        if type(previous) == "function" then
            return previous(msg, ...)
        end
    end)
end

-- Turns recording on or off (on starts a fresh log and blocked list); returns the number of lines kept. On also
-- turns the client's taint log on, off turns it off again. On drops Upgrade's kept answers, so a verdict made before
-- debug was on is reassessed, and logged, on its next Better call (D3).
function Debug.Set(on)
    local d = db()
    d.on = on == true
    if d.on then
        d.log = {}
        d.blocked = {}
        d.errors = {}
        seen = {}
        Debug.Log("debug on")
        hookErrors()
        if ns.Upgrade and ns.Upgrade.Invalidate then
            ns.Upgrade.Invalidate()
        end
    end
    ns.Store.SetCVar(TAINT_CVAR, d.on and "1" or "0")
    return #d.log
end

-- The first Tandem "<file>.lua:<line>" in the stack outside the dispatch files, or "unknown".
local function siteOf(stack)
    if type(stack) == "string" then
        for file, line in stack:gmatch('Interface/AddOns/Tandem/([%w_/]+)%.lua"?%]?:(%d+)') do
            if not DISPATCH[file] then
                return file .. ".lua:" .. line
            end
        end
    end
    return "unknown"
end

local function keep(entry)
    local d = db()
    if type(d.blocked) ~= "table" then
        d.blocked = {}
    end
    d.blocked[#d.blocked + 1] = entry
    while #d.blocked > MAX_BLOCKED do
        table.remove(d.blocked, 1)
    end
end

-- Logs "blocked x<n> at <site> (<event>)" to the log and to TandemDebug.blocked when a key was seen more than once.
local function summarize(hit)
    if hit.n > 1 then
        local line = ("blocked x%d at %s (%s)"):format(hit.n, hit.site, hit.event)
        Debug.Log(line)
        keep(("%.2f %s"):format(tonumber((call(GetTime))) or 0, line))
    end
end

-- ADDON_ACTION_BLOCKED, ADDON_ACTION_FORBIDDEN: while recording, logs "blocked <event> addon=<name> func=<func>"
-- with the call stack, to the log and to TandemDebug.blocked (the last MAX_BLOCKED), which the busy log cannot push
-- out. Only the first of a key (event, func and site) in its window is logged; repeats are counted for the summary.
function Debug.OnBlocked(event, addon, func)
    if not Debug.IsOn() then
        return
    end
    local stack = call(debugstack, 2, 12, 0)
    local site = siteOf(stack)
    local key = tostring(event) .. "\0" .. tostring(func) .. "\0" .. site
    local now = tonumber((call(GetTime))) or 0
    local inCombat = call(InCombatLockdown) == true
    local hit = seen[key]
    if hit and (now - hit.at < BLOCKED_WINDOW or (hit.combat and inCombat)) then
        hit.n = hit.n + 1
        return
    end
    if hit then
        summarize(hit)
    end
    seen[key] = { at = now, n = 1, site = site, event = tostring(event), combat = inCombat }
    local line = ("blocked %s addon=%s func=%s"):format(tostring(event), tostring(addon), tostring(func))
    Debug.Log(line)
    local entry = ("%.2f %s"):format(now, line)
    if type(stack) == "string" and stack ~= "" then
        entry = entry .. " stack=" .. stack:sub(1, MAX_STACK):gsub("\n", " | ")
    end
    keep(entry)
end

-- PLAYER_REGEN_ENABLED: summarizes the blocked actions seen more than once, then starts a fresh window.
function Debug.OnCombatEnd()
    if Debug.IsOn() then
        for _, hit in pairs(seen) do
            summarize(hit)
        end
    end
    seen = {}
end

-- At login: keeps recording across /reload while it is on, logs the library books' map ids and turned-in flags, with
-- a snapshot once the UI has settled.
function Debug.OnLogin()
    if Debug.IsOn() then
        ns.Store.SetCVar(TAINT_CVAR, "1")
        Debug.Log("login")
        hookErrors()
        Debug.Log(("taint log: %s=%s"):format(TAINT_CVAR, tostring(ns.Store.GetCVar(TAINT_CVAR))))
        Debug.Check()
        pcall(ns.Books.LogMaps)
        pcall(ns.Books.LogTurnedIn)
        if type(C_Timer) == "table" and type(C_Timer.After) == "function" then
            C_Timer.After(2, function()
                Debug.Snapshot("login")
            end)
        end
    end
end

ns.Layout.OnChange(function(on)
    Debug.Snapshot(on and "layout on" or "layout off")
end)
