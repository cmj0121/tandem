-- Loads the addon's .toc files in order under a stubbed WoW API and checks its locale handling.
local addonDir = arg[0]:gsub("[^/]*$", "") .. "../Tandem/"

local function tocFiles()
    local files = {}
    for raw in io.lines(addonDir .. "Tandem.toc") do
        local line = raw:match("^%s*(.-)%s*$")
        if line ~= "" and line:sub(1, 1) ~= "#" then
            files[#files + 1] = line:gsub("\\", "/")
        end
    end
    return files
end

local function exists(path)
    local f = io.open(path)
    if f then
        f:close()
    end
    return f ~= nil
end

-- Loads the addon as a client with the given locale would; returns its namespace,
-- the printed lines, a function that fires ADDON_LOADED, the global environment, a function that fires any event
-- and the event frame. opts.env sets globals before any file runs. opts.rejectEvents, a set of names, makes
-- registering any of them raise as a client that does not know the event would.
-- opts.toc replaces the toc's file list; its missing files are skipped, as WoW does. A missing file the real toc
-- lists fails the load. opts.widgets, a function(kind, name, parent, template), makes every other CreateFrame call
-- than the event frame's; without it a named frame, or one of another kind than "Frame", is an inert stub whose every
-- method does nothing.
local function inert()
    return setmetatable({}, { __index = function()
        return function()
            return inert()
        end
    end })
end
local function loadAddon(locale, opts)
    opts = opts or {}
    local printed = {}
    local handler
    local frame = { registered = {}, unregistered = {} }
    function frame.RegisterEvent(self, ev)
        if opts.rejectEvents and opts.rejectEvents[ev] then
            error(('Attempt to register unknown event "%s"'):format(ev))
        end
        self.registered[ev] = true
    end
    function frame.UnregisterEvent(self, ev)
        self.registered[ev] = nil
        self.unregistered[ev] = true
    end
    function frame.SetScript(_, _, fn)
        handler = fn
    end
    local env = setmetatable({
        CreateFrame = function(kind, name, parent, template)
            if opts.widgets and (kind ~= "Frame" or name or parent or template) then
                return opts.widgets(kind, name, parent, template)
            end
            if name or kind ~= "Frame" then
                return inert()
            end
            return frame
        end,
        GetLocale = function()
            return locale
        end,
        print = function(msg)
            printed[#printed + 1] = msg
        end,
        SlashCmdList = {},
    }, { __index = _G })
    env._G = env
    for k, v in pairs(opts.env or {}) do
        env[k] = v
    end

    local ns = {}
    for _, file in ipairs(opts.toc or tocFiles()) do
        if not opts.toc or exists(addonDir .. file) then
            local chunk = assert(loadfile(addonDir .. file, "t", env))
            if setfenv then
                setfenv(chunk, env)
            end
            chunk("Tandem", ns)
        end
    end

    local function fire(event, ...)
        handler(frame, event, ...)
    end
    local function fireLoaded()
        fire("ADDON_LOADED", "Tandem")
    end
    return ns, printed, fireLoaded, env, fire, frame
end

local failures = 0
local function check(name, got, want)
    if got == want then
        print("ok   " .. name)
    else
        failures = failures + 1
        print(("FAIL %s: got %q, want %q"):format(name, tostring(got), tostring(want)))
    end
end

for _, case in ipairs({
    { locale = "enUS", line = "Tandem loaded" },
    { locale = "zhTW", line = "Tandem 已載入" },
    { locale = "deDE", line = "Tandem loaded" },
}) do
    local _, printed, fireLoaded = loadAddon(case.locale)
    fireLoaded()
    check(case.locale .. " load line", printed[1], case.line)
end

local ns = loadAddon("zhTW")
check("zhTW falls back to English for a missing key", ns.L["Not translated yet"], "Not translated yet")

-- Every class macro description, and every note with and without a Hearthstone and with only the first spell
-- named, has its own zhTW line.
do
    local hearths = 0
    local function count()
        return hearths
    end
    local addon = loadAddon("zhTW", { env = { GetItemCount = count, C_Item = { GetItemCount = count } } })
    local missing, notes = {}, 0
    local function need(key)
        local zh = rawget(addon.L, key)
        if zh == nil or zh == key then
            missing[#missing + 1] = key
        end
    end
    for _, entries in pairs(addon.ClassMacros.ENTRIES) do
        for _, e in ipairs(entries) do
            if type(e.description) == "function" then
                need(e.description({ "first" }))
                need(e.description({ "first", "second" }))
            else
                need(e.description)
            end
            if e.note then
                for _, n in ipairs({ 0, 1 }) do
                    hearths = n
                    local note = e.note({ "first" })
                    if note then
                        notes = notes + 1
                        need(note)
                    end
                end
            end
        end
    end
    check("zhTW translates every class macro text", table.concat(missing, " | "), "")
    check("zhTW class macro check saw a note", notes > 0, true)
end

do
    local toc = tocFiles()
    table.insert(toc, 1, "Data/Missing.lua")
    local _, printed, fireLoaded = loadAddon("enUS", { toc = toc })
    fireLoaded()
    check("a missing toc file does not break the load", printed[1], "Tandem loaded")
end

-- Store: TandemDB validation and migration.

-- Loads the addon with TandemDB set to db, fires ADDON_LOADED; returns ns, printed lines, env, fire, frame.
local function loadWithDB(db, locale, opts)
    local addon, printed, fireLoaded, env, fire, frame = loadAddon(locale or "enUS", opts)
    env.TandemDB = db
    fireLoaded()
    return addon, printed, env, fire, frame
end

-- Returns v as text with table keys sorted, to compare saved data before and after.
local function dump(v)
    if type(v) ~= "table" then
        return type(v) == "string" and ("%q"):format(v) or tostring(v)
    end
    local keys = {}
    for k in pairs(v) do
        keys[#keys + 1] = k
    end
    table.sort(keys, function(a, b)
        return tostring(a) < tostring(b)
    end)
    local out = {}
    for _, k in ipairs(keys) do
        out[#out + 1] = dump(k) .. "=" .. dump(v[k])
    end
    return "{" .. table.concat(out, ",") .. "}"
end

-- Returns true for a fresh schema-11 db: no keys but schemaVersion and empty weights, trainers and layout.
local function isCurrent(db)
    if type(db) ~= "table" or db.schemaVersion ~= 11 or type(db.weights) ~= "table" or next(db.weights) ~= nil
        or type(db.trainers) ~= "table" or next(db.trainers) ~= nil or type(db.layout) ~= "table"
        or next(db.layout) ~= nil then
        return false
    end
    local keys = 0
    for _ in pairs(db) do
        keys = keys + 1
    end
    return keys == 4
end

do
    local addon, printed, env = loadWithDB(nil)
    check("nil db becomes a fresh v11 table", isCurrent(env.TandemDB), true)
    check("nil db prints only the load line", #printed, 1)
    check("Store.db is TandemDB", addon.Store.db, env.TandemDB)
    check("Store.SCHEMA is 11", addon.Store.SCHEMA, 11)
end

do
    local _, printed, env = loadWithDB("garbage")
    check("garbage db becomes a fresh v11 table", isCurrent(env.TandemDB), true)
    check("garbage db prints a reset line", printed[2], "Tandem: saved data was unreadable and has been reset")
end

do
    local _, printed = loadWithDB("garbage", "zhTW")
    check("zhTW reset line", printed[2], "Tandem：存檔資料無法讀取，已重設")
end

-- Schema 6 (stage 11, D4), now 8: a v5 db keeps its weights and trainers; every other key is dropped and counted.
do
    local weights = { ["Thrall-Realm"] = { spec = 2, overrides = { [2] = { str = 2.5 } } } }
    local rekeyed = { Thrall = weights["Thrall-Realm"] }
    local trainers = { MAGE = { [116] = { level = 4, rank = 1 }, [1459] = { level = 1 } } }
    local item = { 10, 5, 2, "INVTYPE_HEAD", 4, 1 }
    local addon, printed, env = loadWithDB({
        schemaVersion = 5,
        items = { [25] = item },
        stats = { [25] = { str = 5 } },
        statsVersion = 2,
        scan = { cursor = 500, nonEquippable = 7, blocks = { [0] = 3 }, lastRun = { hits = 3 } },
        npcs = { [100] = "Hogger" },
        quests = { [176] = "Wanted: Hogger" },
        loot = { ["25:c:100:1429"] = { item = 25, kind = "c", id = 100, map = 1429, count = 4, coords = {} } },
        kills = { [100] = 9 },
        corpses = { [100] = 5 },
        ui = { window = { point = "TOP", relativePoint = "TOP", x = 1, y = 2 }, minimap = 45, minimapHidden = true },
        weights = weights,
        trainers = trainers,
    })
    local db = env.TandemDB
    check("v5 db migrates to v11", db.schemaVersion, 11)
    check("v5 db keeps its weights under the bare name", dump(db.weights), dump(rekeyed))
    check("v5 db keeps its trainers", dump(db.trainers), dump(trainers))
    check("v5 db keeps nothing else", dump(db), dump({ schemaVersion = 11, weights = rekeyed, trainers = trainers,
        layout = {} }))
    check("v5 db trainers are read back", addon.Store.TrainerSpells("MAGE")[116].level, 4)
    check("v5 db is writable", addon.Store.readOnly, false)
    check("v5 db prints the upgrade line", printed[2], "Tandem: saved data upgraded from schema 5 to 11")
    -- items, stats, statsVersion, scan, npcs, quests, loot, kills, corpses, ui
    check("v5 db counts each dropped key", printed[3], "Tandem: dropped 10 invalid or unused saved entries")
    check("v5 db prints nothing else", #printed, 3)
end

do
    local _, printed = loadWithDB({ schemaVersion = 5, items = {}, weights = {} }, "zhTW")
    check("zhTW upgrade line", printed[2], "Tandem：存檔資料已從結構版本 5 升級到 11")
    check("zhTW dropped line", printed[3], "Tandem：已捨棄 1 筆無效或不再使用的存檔資料")
end

do
    local _, printed, env = loadWithDB({ unknownTop = true, weights = { ["Tom-Realm"] = { spec = 1 } } })
    check("old db without a version is migrated to v11", env.TandemDB.schemaVersion, 11)
    check("old db without a version keeps its weights under the bare name", env.TandemDB.weights.Tom.spec, 1)
    check("old db drops unknown top-level keys", env.TandemDB.unknownTop, nil)
    check("old db without a version prints no upgrade line", printed[2],
        "Tandem: dropped 1 invalid or unused saved entries")
end

for _, bad in ipairs({ 1.5, 0 / 0, -1, -math.huge }) do
    local _, printed, env = loadWithDB({ schemaVersion = bad })
    check("damaged version " .. tostring(bad) .. " is migrated", env.TandemDB.schemaVersion, 11)
    check("damaged version " .. tostring(bad) .. " prints no upgrade line", #printed, 1)
end

do
    local _, printed, env = loadWithDB({ schemaVersion = 11, weights = { ["Tom"] = { spec = 3 } },
                                         trainers = { WARRIOR = { [100] = { level = 4 } } } })
    check("v11 db keeps weights", env.TandemDB.weights["Tom"].spec, 3)
    check("v11 db keeps trainers", env.TandemDB.trainers.WARRIOR[100].level, 4)
    check("valid v11 db prints only the load line", #printed, 1)
end

-- Schema 8: each per-character table is rekeyed from "<name>-<realm>" to the bare name; enemy names stay.
local function realmKeyed(version)
    local me = "五行缺-CAMWOW TW4 Realm 2 PvP"
    return {
        schemaVersion = version,
        weights = { [me] = { spec = 2, overrides = {} } },
        modes = { [me] = "heal" },
        picks = { [me] = "stormstrike" },
        procs = { [me] = { flametongue = { hits = 10, procs = 3 } } },
        killers = { [me] = { ["Gank-Far"] = { name = "Gank", realm = "Far", count = 2, last = 100 } } },
    }
end
for _, version in ipairs({ 7, 5, false, 0 / 0, "8" }) do
    local raw = realmKeyed(version or nil)
    local what = version and "a version " .. tostring(version) or "an unversioned"
    local _, printed, env = loadWithDB(raw)
    local db = env.TandemDB
    check("schema 8: " .. what .. " db loads as the current schema", db.schemaVersion, 11)
    check("schema 8: " .. what .. " db rekeys every per-character table to the bare name (schema 11 drops procs)",
        dump({ db.weights, db.modes, db.picks, db.procs, db.killers }),
        dump({ { ["五行缺"] = { spec = 2, overrides = {} } }, { ["五行缺"] = "heal" }, { ["五行缺"] = "stormstrike" },
            nil, { ["五行缺"] = { ["Gank-Far"] = { name = "Gank", realm = "Far", count = 2, last = 100 } } } }))
    check("schema 8: " .. what .. " db rekey drops nothing", printed[3] or printed[2] or "", version == 5
        and "Tandem: saved data upgraded from schema 5 to 11" or "")
end

do
    local _, printed, env = loadWithDB(realmKeyed(8))
    local db = env.TandemDB
    check("schema 8: a schema-8 db is never rekeyed", dump({ db.picks, db.killers }),
        dump({ { ["五行缺-CAMWOW TW4 Realm 2 PvP"] = "stormstrike" },
            { ["五行缺-CAMWOW TW4 Realm 2 PvP"] = { ["Gank-Far"] = { name = "Gank", realm = "Far", count = 2,
                last = 100 } } } }))
    check("schema 8: a schema-8 db prints only the load line", #printed, 1)
end

do
    local _, printed, env = loadWithDB({ schemaVersion = 7,
        picks = { ["Tom-B"] = "b", ["Tom-A"] = "a", Tom = "bare", ["Ann-X"] = "x" },
        modes = { ["Ann-Y"] = "heal", ["Ann-X"] = "bad" } })
    check("schema 8: on a collision the sorted-first old key wins", dump(env.TandemDB.picks),
        dump({ Tom = "bare", Ann = "x" }))
    check("schema 8: the winner is kept even when invalid", tostring(env.TandemDB.modes and env.TandemDB.modes.Ann),
        "nil")
    -- picks Tom-A, Tom-B; modes Ann-Y (lost to Ann-X), Ann-X (invalid)
    check("schema 8: each collision loser counts as dropped", printed[3],
        "Tandem: dropped 4 invalid or unused saved entries")
end


-- Store: weights (stage 7, decisions 6-8).
do
    local _, printed, env = loadWithDB({
        schemaVersion = 11,
        weights = {
            ["Thrall"] = { spec = 2, overrides = { [2] = { str = 2.5, sta = 0 }, [1] = { int = 1 } } },
            ["Jaina"] = { spec = 4, overrides = { [1] = { int = 1, fire = 2, sp = "x" }, [5] = { str = 1 },
                                                        [2] = "bad" } },
            ["Arthas"] = { overrides = "bad" },
            ["Uther"] = "bad",
            [""] = { spec = 1 },
            [7] = { spec = 1 },
        },
    })
    local db = env.TandemDB
    local w = db.weights["Thrall"]
    check("weights: a valid entry keeps its spec", w and w.spec, 2)
    check("weights: a valid entry keeps its overrides", w and w.overrides[2].str .. " " .. w.overrides[2].sta
        .. " " .. w.overrides[1].int, "2.5 0 1")
    local j = db.weights["Jaina"]
    check("weights: spec 4 is dropped, the entry kept", j and tostring(j.spec), "nil")
    check("weights: a valid override key survives", j and j.overrides[1].int, 1)
    check("weights: bad override keys are dropped", j and tostring(j.overrides[1].fire) .. tostring(j.overrides[1].sp),
        "nilnil")
    check("weights: an override for spec 5 is dropped", j and j.overrides[5], nil)
    check("weights: a non-table override is dropped", j and j.overrides[2], nil)
    local a = db.weights["Arthas"]
    check("weights: bad overrides become empty", a and type(a.overrides) == "table" and next(a.overrides) == nil,
        true)
    check("weights: a non-table entry is dropped", db.weights["Uther"], nil)
    check("weights: an empty name is dropped", db.weights[""], nil)
    check("weights: a number name is dropped", db.weights[7], nil)
    -- Jaina spec, fire, sp, [5], [2]; Arthas overrides; Uther, "", 7
    check("weights: invalid entries are counted", printed[2], "Tandem: dropped 9 invalid or unused saved entries")
end

do
    local addon, printed, env = loadWithDB({ schemaVersion = 11, weights = "bad" })
    check("weights: a non-table weights becomes empty", type(env.TandemDB.weights), "table")
    check("weights: a bad weights counts as dropped", printed[2], "Tandem: dropped 1 invalid or unused saved entries")
    check("STAT_KEYS lists 21 keys", #addon.Store.STAT_KEYS, 21)
end

-- Store: class trainer spells (stage 8, decision 4).
do
    local addon, printed, env = loadWithDB({
        schemaVersion = 11,
        trainers = {
            MAGE = { [116] = { level = 4, rank = 1 }, [205] = { level = 8, rank = 2, extra = true },
                     [1459] = { level = 1 }, [0] = { level = 1 }, [10] = { level = 0 }, [11] = { level = 2.5 },
                     [12] = { level = 2, rank = 0 }, [13] = { level = 2, rank = "1" }, [14] = "bad",
                     ["15"] = { level = 2 } },
            WARRIOR = {},
            mage = { [116] = { level = 4 } },
            [""] = { [116] = { level = 4 } },
            [7] = { [116] = { level = 4 } },
            PRIEST = "bad",
        },
    })
    local db, Store = env.TandemDB, addon.Store
    local mage = db.trainers.MAGE
    check("trainers: a valid entry is kept", mage[116].level .. " " .. mage[116].rank, "4 1")
    check("trainers: extra entry fields are stripped", mage[205].level .. " " .. mage[205].rank .. " "
        .. tostring(mage[205].extra), "8 2 nil")
    check("trainers: a rankless entry is kept", mage[1459].level .. " " .. tostring(mage[1459].rank), "1 nil")
    check("trainers: bad spellIDs and entries are dropped alone",
        tostring(mage[0]) .. tostring(mage[10]) .. tostring(mage[11]) .. tostring(mage[12]) .. tostring(mage[13])
        .. tostring(mage[14]) .. tostring(mage["15"]), "nilnilnilnilnilnilnil")
    check("trainers: an empty class is kept", type(db.trainers.WARRIOR) == "table", true)
    check("trainers: bad class keys are dropped", tostring(db.trainers.mage) .. tostring(db.trainers[""])
        .. tostring(db.trainers[7]) .. tostring(db.trainers.PRIEST), "nilnilnilnil")
    -- MAGE 0, 10, 11, 12, 13, 14, "15"; mage, "", 7, PRIEST
    check("trainers: invalid entries are counted", printed[2], "Tandem: dropped 11 invalid or unused saved entries")

    check("TrainerSpells reads a class", Store.TrainerSpells("MAGE")[116].level, 4)
    check("TrainerSpells is nil for an unseen class", Store.TrainerSpells("ROGUE"), nil)
    check("SetTrainerSpell records a spell", Store.SetTrainerSpell("ROGUE", 1752, 1, 1), true)
    check("SetTrainerSpell writes TandemDB", db.trainers.ROGUE[1752].level .. " " .. db.trainers.ROGUE[1752].rank,
        "1 1")
    check("SetTrainerSpell skips an unchanged spell", Store.SetTrainerSpell("ROGUE", 1752, 1, 1), false)
    check("SetTrainerSpell records a rankless spell", Store.SetTrainerSpell("ROGUE", 2983, 8), true)
    check("SetTrainerSpell rankless has no rank", db.trainers.ROGUE[2983].rank, nil)
    check("SetTrainerSpell keeps the lower level on a higher one", Store.SetTrainerSpell("MAGE", 116, 6, 1), false)
    check("SetTrainerSpell lower level unchanged", mage[116].level, 4)
    check("SetTrainerSpell takes a lower level", Store.SetTrainerSpell("MAGE", 116, 3, 1), true)
    check("SetTrainerSpell lower level written", mage[116].level, 3)
    check("SetTrainerSpell keeps the rank when given none", Store.SetTrainerSpell("MAGE", 116, 3), false)
    check("SetTrainerSpell adds a rank to a rankless spell", Store.SetTrainerSpell("MAGE", 1459, 1, 1), true)
    check("SetTrainerSpell rank added", mage[1459].rank, 1)
    for name, args in pairs({
        ["a lowercase class"] = { "mage", 1, 1 }, ["an empty class"] = { "", 1, 1 }, ["a number class"] = { 7, 1, 1 },
        ["spell 0"] = { "MAGE", 0, 1 }, ["a fractional spell"] = { "MAGE", 1.5, 1 },
        ["a string spell"] = { "MAGE", "1", 1 }, ["level 0"] = { "MAGE", 1, 0 }, ["nil level"] = { "MAGE", 1 },
        ["a NaN level"] = { "MAGE", 1, 0 / 0 }, ["rank 0"] = { "MAGE", 1, 1, 0 },
        ["a fractional rank"] = { "MAGE", 1, 1, 1.5 }, ["a string rank"] = { "MAGE", 1, 1, "1" },
    }) do
        check("SetTrainerSpell rejects " .. name, Store.SetTrainerSpell(args[1], args[2], args[3], args[4]), false)
    end
    check("SetTrainerSpell rejections write nothing", mage[1], nil)

    local newer = loadWithDB({ schemaVersion = 12, trainers = { MAGE = { [116] = { level = 4 } } } }).Store
    check("newer db blocks SetTrainerSpell", newer.SetTrainerSpell("MAGE", 1, 1, 1), false)
    check("newer db reads no trainer spells", newer.TrainerSpells("MAGE"), nil)
end

do
    local newer = { schemaVersion = 12, items = "new format", weights = "new format" }
    local addon, printed, env = loadWithDB(newer)
    check("newer db is left untouched", env.TandemDB, newer)
    check("newer db keeps its fields", env.TandemDB.items .. " " .. env.TandemDB.weights, "new format new format")
    check("newer db prints a warning", printed[2],
        "Tandem: saved data uses newer schema 12; recording is off until the addon is updated")
    check("newer db prints nothing else", #printed, 2)
    check("newer db is read-only", addon.Store.readOnly, true)
end

do
    local addon, _, env = loadWithDB(nil)
    check("Safe passes values without issecretvalue", addon.Store.Safe(5), 5)
    env.issecretvalue = function(v)
        return v == "secret"
    end
    check("Safe hides a secret value", addon.Store.Safe("secret"), nil)
    check("Safe passes a plain value", addon.Store.Safe("plain"), "plain")
end

-- Store: enemy players who killed each character (D3).
do
    local function killer(name, realm, extra)
        local v = { name = name, realm = realm, count = 1, last = 100 }
        for k, x in pairs(extra or {}) do
            v[k] = x
        end
        return v
    end
    local addon, printed, env = loadWithDB({
        schemaVersion = 11,
        killers = {
            ["Thrall"] = {
                ["Gank-Realm"] = killer("Gank", "Realm", { class = "ROGUE", level = 60, count = 3, last = 500,
                    zone = "Duskwood", extra = true }),
                ["Old-Other"] = killer("Old", "Other"),
                ["Bad-Realm"] = killer("Bad", "Realm", { class = "rogue" }),
                ["Lvl-Realm"] = killer("Lvl", "Realm", { level = 0 }),
                ["Cnt-Realm"] = killer("Cnt", "Realm", { count = 0 }),
                ["Last-Realm"] = killer("Last", "Realm", { last = 1.5 }),
                ["Zone-Realm"] = killer("Zone", "Realm", { zone = 7 }),
                ["Mismatch-Realm"] = killer("Other", "Realm"),
                ["NoRealm-"] = killer("NoRealm", ""),
                ["Str-Realm"] = "bad",
            },
            [""] = {},
            ["Jaina"] = "bad",
        },
    })
    local Store = addon.Store
    local mine = env.TandemDB.killers["Thrall"]
    check("killers: a valid entry is kept, extra fields stripped", dump(mine["Gank-Realm"]), dump({ name = "Gank",
        realm = "Realm", class = "ROGUE", level = 60, count = 3, last = 500, zone = "Duskwood" }))
    check("killers: a minimal entry is kept", mine["Old-Other"] ~= nil, true)
    -- Bad, Lvl, Cnt, Last, Zone, Mismatch, NoRealm, Str; "", Jaina
    check("killers: invalid entries are dropped and counted", printed[2],
        "Tandem: dropped 10 invalid or unused saved entries")
    check("killers: bad character keys are dropped", tostring(env.TandemDB.killers[""])
        .. tostring(env.TandemDB.killers["Jaina"]), "nilnil")

    local list = Store.Killers("Thrall")
    check("Killers lists copies, latest first, with fullName", #list .. " " .. list[1].fullName .. " "
        .. list[2].fullName .. " " .. tostring(list[1] ~= mine["Gank-Realm"]), "2 Gank-Realm Old-Other true")
    check("Killers is empty for an unknown character", #Store.Killers("Nobody"), 0)

    check("AddKiller counts a known killer up", Store.AddKiller("Thrall", { name = "Gank", realm = "Realm",
        level = 61, when = 600 }), true)
    check("AddKiller updates last and level, keeps class and zone", dump(mine["Gank-Realm"]), dump({ name = "Gank",
        realm = "Realm", class = "ROGUE", level = 61, count = 4, last = 600, zone = "Duskwood" }))
    env.GetNormalizedRealmName = function() return "MyRealm" end
    check("AddKiller records a new killer", Store.AddKiller("Thrall", { name = "Near", class = "MAGE",
        zone = "Elwynn", when = 700 }), true)
    check("AddKiller uses the player's realm when none given", dump(mine["Near-MyRealm"]), dump({ name = "Near",
        realm = "MyRealm", class = "MAGE", count = 1, last = 700, zone = "Elwynn" }))
    env.GetNormalizedRealmName = nil
    env.GetRealmName = function() return "Plain" end
    check("AddKiller falls back to GetRealmName for an empty realm",
        Store.AddKiller("Thrall", { name = "Far", realm = "", when = 50 }) and mine["Far-Plain"].realm, "Plain")
    env.GetRealmName = nil
    check("AddKiller fails without a realm", Store.AddKiller("Thrall", { name = "Lost", when = 1 }), false)
    for what, k in pairs({
        ["no name"] = { realm = "R", when = 1 }, ["an empty name"] = { name = "", realm = "R", when = 1 },
        ["no time"] = { name = "A", realm = "R" }, ["a fractional time"] = { name = "A", realm = "R", when = 1.5 },
        ["a lowercase class"] = { name = "A", realm = "R", class = "mage", when = 1 },
        ["level 0"] = { name = "A", realm = "R", level = 0, when = 1 },
        ["an empty zone"] = { name = "A", realm = "R", zone = "", when = 1 },
        ["a number realm"] = { name = "A", realm = 5, when = 1 },
    }) do
        check("AddKiller rejects " .. what, Store.AddKiller("Thrall", k), false)
    end
    check("AddKiller rejects an empty character", Store.AddKiller("", { name = "A", realm = "R", when = 1 }), false)
    check("AddKiller rejections write nothing", mine["A-R"], nil)

    check("ForgetKiller removes one", Store.ForgetKiller("Thrall", "Far-Plain"), true)
    check("ForgetKiller removed it", mine["Far-Plain"], nil)
    check("ForgetKiller fails for an unknown one", Store.ForgetKiller("Thrall", "Far-Plain"), false)
    check("ClearKillers empties the character", Store.ClearKillers("Thrall")
        and #Store.Killers("Thrall"), 0)

    for i = 1, Store.MAX_KILLERS do
        Store.AddKiller("Uther", { name = "K" .. i, realm = "R", when = 1000 - i })
    end
    check("MAX_KILLERS is 50", Store.MAX_KILLERS, 50)
    check("AddKiller re-counting at the cap drops none", Store.AddKiller("Uther", { name = "K50", realm = "R",
        when = 2000 }) and #Store.Killers("Uther"), 50)
    Store.AddKiller("Uther", { name = "New", realm = "R", when = 3000 })
    local capped = Store.Killers("Uther")
    check("AddKiller's 51st drops the least recently seen", #capped .. " " .. capped[1].fullName .. " "
        .. tostring(env.TandemDB.killers["Uther"]["K49-R"]) .. " " .. capped[#capped].fullName,
        "50 New-R nil K48-R")

    local _, again = loadWithDB(env.TandemDB)
    check("killers: a saved db reloads without drops", #again, 1)

    local newer = loadWithDB({ schemaVersion = 12, killers = { ["Thrall"] = {} } }).Store
    check("newer db lists no killers", #newer.Killers("Thrall"), 0)
    check("newer db blocks AddKiller", newer.AddKiller("Thrall", { name = "A", realm = "R", when = 1 }), false)
    check("newer db blocks ForgetKiller", newer.ForgetKiller("Thrall", "A-R"), false)
    check("newer db blocks ClearKillers", newer.ClearKillers("Thrall"), false)
end

-- Store: each character's item cooldown readyAt (schema 9, D3).
do
    local raw = realmKeyed(8)
    raw.procs["五行缺-CAMWOW TW4 Realm 2 PvP"].flametongue = { hits = 10, procs = 3, misses = 1, dodges = 0, parries = 0,
        blocks = 0 }
    raw.crafts = { ["五行缺-CAMWOW TW4 Realm 2 PvP"] = { pairs = { [3] = 4 }, recipes = {}, made = {} } }
    raw.trainers = { MAGE = { [116] = { level = 4 } } }
    raw.layout = { on = true }
    local procs = raw.procs
    raw.procs = nil
    local before = dump(raw)
    raw.procs = procs
    local addon, printed, env = loadWithDB(raw)
    local db = env.TandemDB
    check("schema 9: a schema-8 db loads as 11", addon.Store.db.schemaVersion .. " " .. #printed, "11 1")
    db.schemaVersion = 8
    check("schema 9: a schema-8 db keeps all its data but its procs (schema 11)", dump(db), before)
end

-- Schema 11 (own swing procs, D5): a db older than 11 loses every character's weapon proc counts (procs, all
-- families) and trinket proc counts (trinketProcs), silently, once; a schema-11 db keeps them all.
do
    local function counts(hits, procs)
        return { hits = hits, procs = procs, misses = 0, dodges = 0, parries = 0, blocks = 0 }
    end
    local function procsDB(version)
        return { schemaVersion = version, weights = {}, trainers = {}, layout = {}, procs = {
            Thrall = { windfury = counts(10, 3), windfury_totem = counts(4, 1), flametongue = counts(8, 2) },
            Jaina = { frostbrand = counts(1, 1) },
        }, trinketProcs = { Thrall = { ["1111"] = { hits = 9, schools = { [4] = 2 } } } } }
    end
    local _, printed, env = loadWithDB(procsDB(10))
    check("schema 11: a schema-10 db loses every proc and trinket proc count and drops nothing aloud",
        tostring(env.TandemDB.procs) .. " " .. tostring(env.TandemDB.trinketProcs) .. " "
        .. env.TandemDB.schemaVersion .. " " .. #printed, "nil nil 11 1")
    local addon = loadWithDB(procsDB(9))
    check("schema 11: so does a schema-9 db", tostring(addon.Store.db.procs) .. " "
        .. tostring(addon.Store.db.trinketProcs), "nil nil")
    env.TandemDB.procs = procsDB(11).procs
    env.TandemDB.trinketProcs = procsDB(11).trinketProcs
    _, printed, env = loadWithDB(env.TandemDB)
    check("schema 11: counts saved after the upgrade survive the next load (dropped once)",
        dump({ env.TandemDB.procs, env.TandemDB.trinketProcs }) .. " " .. #printed,
        dump({ procsDB(11).procs, procsDB(11).trinketProcs }) .. " 1")
end

do
    local addon, printed, env = loadWithDB({
        schemaVersion = 11,
        itemCooldowns = {
            Thrall = { [15846] = 1000, [0] = 5, [1.5] = 5, ["7"] = 5, [8] = -1, [9] = 2.5, [10] = "x" },
            [""] = { [1] = 1 },
            Jaina = "bad",
        },
    })
    local Store = addon.Store
    check("itemCooldowns: a valid entry is kept", dump(env.TandemDB.itemCooldowns),
        dump({ Thrall = { [15846] = 1000 } }))
    -- Thrall 0, 1.5, "7", 8, 9, 10; "", Jaina
    check("itemCooldowns: invalid entries are dropped and counted", printed[2],
        "Tandem: dropped 8 invalid or unused saved entries")

    check("ItemCooldowns reads a character", dump(Store.ItemCooldowns("Thrall")), dump({ [15846] = 1000 }))
    check("ItemCooldowns returns a copy", Store.ItemCooldowns("Thrall") ~= env.TandemDB.itemCooldowns.Thrall, true)
    check("ItemCooldowns is empty for an unknown character", next(Store.ItemCooldowns("Nobody")), nil)
    check("ItemCooldowns is empty for a nil key", next(Store.ItemCooldowns(nil)), nil)

    check("SetItemCooldown saves a readyAt", Store.SetItemCooldown("Uther", 15846, 2000), true)
    check("SetItemCooldown is read back", Store.ItemCooldowns("Uther")[15846], 2000)
    check("SetItemCooldown skips an unchanged readyAt", Store.SetItemCooldown("Uther", 15846, 2000), false)
    check("SetItemCooldown nil removes it", Store.SetItemCooldown("Uther", 15846, nil), true)
    check("SetItemCooldown removed it", Store.ItemCooldowns("Uther")[15846], nil)
    check("SetItemCooldown removing a missing one is no change", Store.SetItemCooldown("Uther", 15846, nil), false)
    for what, args in pairs({
        ["a nil key"] = { nil, 1, 1 }, ["an empty key"] = { "", 1, 1 }, ["item 0"] = { "Uther", 0, 1 },
        ["a fractional item"] = { "Uther", 1.5, 1 }, ["a string item"] = { "Uther", "1", 1 },
        ["a negative readyAt"] = { "Uther", 1, -1 }, ["a fractional readyAt"] = { "Uther", 1, 1.5 },
        ["a string readyAt"] = { "Uther", 1, "1" }, ["a NaN readyAt"] = { "Uther", 1, 0 / 0 },
    }) do
        check("SetItemCooldown rejects " .. what, Store.SetItemCooldown(args[1], args[2], args[3]), false)
    end
    check("SetItemCooldown rejections write nothing", next(Store.ItemCooldowns("Uther")), nil)

    Store.SetItemCooldown("Uther", 6948, 3000)
    local _, again = loadWithDB(env.TandemDB)
    check("itemCooldowns: a saved db reloads without drops", #again, 1)

    local newer = loadWithDB({ schemaVersion = 12, itemCooldowns = { Thrall = { [1] = 1 } } }).Store
    check("newer db reads no item cooldowns", next(newer.ItemCooldowns("Thrall")), nil)
    check("newer db blocks SetItemCooldown", newer.SetItemCooldown("Thrall", 1, 1), false)
end

-- Commands: /tandem parsing and output.

-- Returns the lines printed after the first from.
local function linesSince(printed, from)
    local out = {}
    for i = from + 1, #printed do
        out[#out + 1] = printed[i]
    end
    return out
end

-- Runs msg through /tandem; returns the lines it printed.
local function run(addon, printed, msg)
    local from = #printed
    addon.Commands.Run(msg)
    return linesSince(printed, from)
end

do
    local addon, printed, env = loadWithDB(nil)
    check("SLASH_TANDEM1 is /tandem", env.SLASH_TANDEM1, "/tandem")
    check("SlashCmdList.TANDEM is Run", env.SlashCmdList.TANDEM, addon.Commands.Run)

    local help = run(addon, printed, "")
    check("empty input prints usage", help[1], "Tandem commands:")
    check("help prints usage", run(addon, printed, "help")[1], "Tandem commands:")
    check("unknown subcommand prints usage", run(addon, printed, "dance")[1], "Tandem commands:")
    check("usage lists check", help[2], "  /tandem check - list the client APIs each feature needs")
    check("usage lists weights", help[3], "  /tandem weights - show the stat weights of your talent tree")
    check("usage lists weights spec", help[4],
        "  /tandem weights spec <1|2|3|auto> - pick the talent tree, or follow your talents")
    check("usage lists weights set", help[5],
        "  /tandem weights set <stat> <number> - set your own weight for a stat (0 ignores it)")
    check("usage lists weights reset", help[6], "  /tandem weights reset - drop your own weights for the active tree")
    check("usage lists layout", help[7],
        "  /tandem layout [on|off] - arrange bars, unit frames and chat for Tandem, or restore your layout")
    check("usage lists minimap", help[8], "  /tandem minimap [on|off] - show or hide the minimap button")
    check("usage lists books", help[9],
        "  /tandem books [on|off|near] - show library book pins on the world map, or name the nearest book")
    check("usage lists killers", help[10],
        "  /tandem killers - list the enemy players seen targeting you at your death")
    check("usage lists killers forget and clear", help[11],
        "  /tandem killers forget <name> | clear - drop one name from that list, or all of them")
    check("usage lists debug", help[12],
        "  /tandem debug [on|off|snap] - record layout traces for the developer; /reload saves them")
    check("usage line count", #help, 12)
    for _, sub in ipairs({ "scan", "count", "gear", "rank", "browse", "export", "map clear", "forget 1 2" }) do
        check(("removed %q prints usage"):format(sub), run(addon, printed, sub)[1], "Tandem commands:")
    end
end

-- Commands: /tandem killers lists, forgets and clears the character's killers (killers D5).
do
    local env = {
        UnitName = function() return "Thrall" end,
        GetRealmName = function() return "Realm" end,
        LOCALIZED_CLASS_NAMES_MALE = { ROGUE = "Rogue" },
        date = function(fmt, t) return fmt == "%Y-%m-%d %H:%M" and "D" .. t or nil end,
    }
    local function fresh(locale)
        local addon, printed = loadWithDB(nil, locale, { env = env })
        local Store = addon.Store
        Store.AddKiller("Thrall", { name = "Gank", realm = "Far", class = "ROGUE", level = 60, zone = "Duskwood",
            when = 100 })
        Store.AddKiller("Thrall", { name = "Gank", realm = "Far", when = 300 })
        Store.AddKiller("Thrall", { name = "Stab", realm = "Realm", class = "MAGE", when = 200 })
        Store.AddKiller("Thrall", { name = "Stab", realm = "Far", when = 150 })
        Store.AddKiller("Thrall", { name = "Twin", realm = "A", when = 50 })
        Store.AddKiller("Thrall", { name = "Twin", realm = "B", when = 40 })
        return addon, printed
    end
    local addon, printed = fresh()
    check("killers: lists each newest first, missing fields left out", table.concat(run(addon, printed, "killers"),
        " / "), "Seen targeting you at your death: / Gank-Far  Rogue 60  x2  D300  Duskwood"
        .. " / Stab-Realm  MAGE  x1  D200 / Stab-Far  x1  D150 / Twin-A  x1  D50 / Twin-B  x1  D40")
    check("killers forget: a bare name on your realm wins", run(addon, printed, "killers forget Stab")[1],
        "Stab-Realm removed from the list.")
    check("killers forget: then the unique entry with that name", run(addon, printed, "killers forget stab")[1],
        "Stab-Far removed from the list.")
    check("killers forget: a bare name on several realms is ambiguous", run(addon, printed, "killers forget Twin")[1],
        "Twin matches several; use Name-Realm.")
    check("killers forget: a Name-Realm, ignoring case", run(addon, printed, "killers forget twin-b")[1],
        "Twin-B removed from the list.")
    check("killers forget: an unknown name", run(addon, printed, "killers forget Nobody")[1],
        "Nobody is not on the list.")
    check("killers forget: an unknown Name-Realm", run(addon, printed, "killers forget Gank-Realm")[1],
        "Gank-Realm is not on the list.")
    check("killers forget: removed ones are gone", #addon.Store.Killers("Thrall"), 2)
    check("killers clear empties the list", run(addon, printed, "killers clear")[1] .. " "
        .. #addon.Store.Killers("Thrall"), "Killer list cleared. 0")
    check("killers: an empty list", table.concat(run(addon, printed, "killers"), " / "), "No one recorded yet.")
    for _, bad in ipairs({ "killers forget", "killers forget a b", "killers clear all", "killers list" }) do
        check(("%q prints usage"):format(bad), run(addon, printed, bad)[1], "Tandem commands:")
    end

    for _, msg in ipairs({ "killers", "killers forget Gank", "killers clear" }) do
        local newer, newerPrinted = loadWithDB({ schemaVersion = 12 }, nil, { env = env })
        check(("killers: read-only saved data, %q"):format(msg), table.concat(run(newer, newerPrinted, msg), " / "),
            "Killer list unavailable.")
        local unknown, unknownPrinted = loadWithDB(nil, nil, { env = { UnitName = function() return nil end } })
        check(("killers: an unknown character, %q"):format(msg),
            table.concat(run(unknown, unknownPrinted, msg), " / "), "Killer list unavailable.")
    end
    addon, printed = fresh()
    addon.Store.ClearKillers = function() return false end
    check("killers clear: a failed clear says so", run(addon, printed, "killers clear")[1], "Killer list unavailable.")

    addon, printed = fresh("zhTW")
    check("zhTW killers unavailable", addon.L["Killer list unavailable."], "無法使用擊殺者名單。")
    check("zhTW killers: header", run(addon, printed, "killers")[1], "你死亡時以你為目標的玩家：")
    check("zhTW killers forget", run(addon, printed, "killers forget Gank")[1], "已從名單刪除 Gank-Far。")
    check("zhTW killers forget ambiguous", run(addon, printed, "killers forget Twin")[1],
        "Twin 符合多筆；請用 名字-伺服器。")
    check("zhTW killers forget unknown", run(addon, printed, "killers forget Nobody")[1], "Nobody 不在名單上。")
    check("zhTW killers clear", run(addon, printed, "killers clear")[1], "已清空擊殺者名單。")
    check("zhTW killers empty", run(addon, printed, "killers")[1], "尚無任何紀錄。")
end


-- Weights.CharacterKey: the player's name alone, since Forever blanks the realm APIs.
do
    local opts = { UnitName = function() return "五行缺", "命" end, GetRealmName = function() return "" end,
        GetNormalizedRealmName = function() return "" end, UNKNOWNOBJECT = "Unknown",
        date = function(_, t) return "D" .. t end }
    local addon, printed, env = loadWithDB(nil, nil, { env = opts })
    check("CharacterKey is the bare name with a blank realm", addon.Weights.CharacterKey(), "五行缺")
    local Store = addon.Store
    Store.AddKiller("五行缺", { name = "Gank", realm = "Far", when = 100 })
    Store.SetPick("五行缺", "stormstrike")
    Store.SetProcs("五行缺", "windfury", { hits = 4, procs = 1 })
    Store.SetMode("五行缺", "heal")
    check("killers resolve under the bare name with a blank realm", table.concat(run(addon, printed, "killers"),
        " / "), "Seen targeting you at your death: / Gank-Far  x1  D100")
    check("picks, procs and modes resolve under the bare name", Store.Pick(addon.Weights.CharacterKey()) .. " "
        .. Store.Procs(addon.Weights.CharacterKey(), "windfury").procs .. " " .. addon.Layout.Mode(),
        "stormstrike 1 heal")
    env.UnitName = function() return "Unknown" end
    check("CharacterKey is nil for the UNKNOWNOBJECT placeholder", addon.Weights.CharacterKey(), nil)
    env.UnitName = function() return "" end
    check("CharacterKey is nil for an empty name", addon.Weights.CharacterKey(), nil)
end
do
    local _, printed, _, fire = loadWithDB(nil)
    local before = #printed
    fire("ADDON_LOADED", "OtherAddon")
    check("another addon's ADDON_LOADED is ignored", #printed, before)
end

-- StatSearch.ReadStats (stage 7, unit 2): tooltip lines parsed into stat keys.

-- Returns { addon, env } for a fresh load in locale.
local function loadStats(locale)
    local addon, _, env = loadWithDB(nil, locale)
    return { addon = addon, env = env }
end

-- Gives a loadStats ctx the tooltip API over tips ({[id] = {left texts}}; an id without lines is not loaded).
local function withTips(ctx, tips)
    ctx.env.C_TooltipInfo = { GetItemByID = function(id)
        if not tips[id] then
            return nil
        end
        local lines = {}
        for i, text in ipairs(tips[id]) do
            lines[i] = { leftText = text }
        end
        return { lines = lines }
    end }
    return ctx
end

-- Returns stats as "key=n,..." sorted by key, or "nil".
local function statsText(stats)
    if not stats then
        return "nil"
    end
    local parts = {}
    for key, n in pairs(stats) do
        parts[#parts + 1] = key .. "=" .. n
    end
    table.sort(parts)
    return table.concat(parts, ",")
end

do
    local ctx = withTips(loadStats(), {
        [1] = { "Robe of Tests", "Binds when equipped", "Chest", "Cloth", "|cffffffff65 Armor|r", "+10 Stamina",
            "+12 Intellect", "+8 Spirit", "+3 Fire Resistance",
            "Equip: Increases damage and healing done by magical spells and effects by up to 23.",
            "Equip: Increases healing done by spells and effects by up to 44.",
            "Equip: Improves your chance to hit with spells by 1%.",
            "Equip: Improves your chance to get a critical strike with spells by 2%.",
            "Equip: Restores 6 mana per 5 sec.", "Equip: Increases damage done by Fire spells and effects by up to 9.",
            "(2) Set: Restores 4 mana per 5 sec." },
        [2] = { "Blade of Tests", "Main Hand", "Sword", "41 - 77 Damage", "Speed 2.50", "(23.6 damage per second)",
            "+5 Strength", "+7 Agility", "Equip: +20 Attack Power.", "Equip: +12 ranged Attack Power.",
            "Equip: Improves your chance to hit by 1%.", "Equip: Improves your chance to get a critical strike by 1%.",
            "Equip: +10 Attack Power when fighting Undead." },
        [3] = { "Shield of Tests", "Off Hand", "Shield", "1500 Armor", "26 Block", "Equip: Increased Defense +7.",
            "Equip: Increases your chance to dodge an attack by 1%.",
            "Equip: Increases your chance to parry an attack by 2%.",
            "Equip: Increases your chance to block attacks with a shield by 3%.",
            "Equip: Increases the block value of your shield by 14." },
        [4] = { "Plain Ring", "Finger" },
    })
    local Read = ctx.addon.StatSearch.ReadStats
    check("stats enUS: caster lines", statsText(Read(1)),
        "armor=65,heal=44,int=12,mp5=6,sp=23,spellcrit=2,spellhit=1,spi=8,sta=10")
    check("stats enUS: weapon lines", statsText(Read(2)), "agi=7,ap=20,crit=1,dps=23.6,hit=1,rap=12,str=5")
    check("stats enUS: tank lines", statsText(Read(3)), "armor=1500,block=3,blockvalue=40,def=7,dodge=1,parry=2")
    check("stats enUS: no stat lines is an empty table", statsText(Read(4)), "")
    check("stats enUS: an unloaded tooltip is nil", Read(5), nil)
end

do
    local ctx = withTips(loadStats("zhTW"), {
        [1] = { "測試長袍", "胸部", "布甲", "65點護甲", "+10 耐力", "+12 智力", "+8 精神",
            "裝備：使所有法術和魔法效果所造成的傷害和治療效果提高最多23點。",
            "裝備：使法術和魔法效果的治療效果提高最多44點。",
            "裝備：使你的法術擊中敵人的機率提高1%。",
            "裝備：使你的法術造成致命一擊的機率提高1%。",
            "裝備：每5秒恢復6點法力值。" },
        [2] = { "測試之刃", "主手", "劍", "(每秒傷害23.6)", "+5 力量", "+7 敏捷", "裝備：+20 攻擊強度。",
            "裝備：+12遠程攻擊強度。", "裝備：使你擊中目標的機率提高1%。", "裝備：使你造成致命一擊的機率提高2%。" },
        [3] = { "測試之盾", "副手", "盾牌", "1500點護甲", "26點格擋", "裝備：防禦技能提高7點。",
            "裝備：使你躲閃攻擊的機率提高1%。", "裝備：使你招架攻擊的機率提高2%。",
            "裝備：使你用盾牌格擋攻擊的機率提高3%。", "裝備：使你的盾牌格擋值提高14點。" },
    })
    local Read = ctx.addon.StatSearch.ReadStats
    check("stats zhTW: caster lines", statsText(Read(1)),
        "armor=65,heal=44,int=12,mp5=6,sp=23,spellcrit=1,spellhit=1,spi=8,sta=10")
    check("stats zhTW: weapon lines", statsText(Read(2)), "agi=7,ap=20,crit=2,dps=23.6,hit=1,rap=12,str=5")
    check("stats zhTW: tank lines", statsText(Read(3)), "armor=1500,block=3,blockvalue=40,def=7,dodge=1,parry=2")
end

do
    local ctx = withTips(loadStats("enGB"), { [1] = { "Helm", "+4 Stamina" } })
    check("enGB: English patterns", statsText(ctx.addon.StatSearch.ReadStats(1)), "sta=4")
end

-- Trainer: class trainer services recorded with stubbed trainer and tooltip APIs (stage 8, unit 2).

-- Loads the addon with a trainer window of ctx.services ({ name, rank, kind, level, id }); the player is a mage out of
-- combat at a class trainer. ctx.tradeskill makes it a tradeskill trainer.
local function loadTrainer()
    local addon, printed, env, fire, frame = loadWithDB({ schemaVersion = 6 })
    local ctx = { addon = addon, printed = printed, env = env, fire = fire, frame = frame, combat = false,
                  tradeskill = false, services = {
                      { "Frost", nil, "header" },
                      { "Frostbolt", "Rank 2", "available", 8, 205 },
                      { "Ice Armor", "", "unavailable", 30, 7302 },
                  } }
    env.InCombatLockdown = function()
        return ctx.combat
    end
    env.UnitClass = function(unit)
        if unit == "player" then
            return "Mage", "MAGE", 8
        end
    end
    env.IsTradeskillTrainer = function()
        return ctx.tradeskill
    end
    env.GetNumTrainerServices = function()
        return #ctx.services
    end
    env.GetTrainerServiceInfo = function(i)
        local s = ctx.services[i]
        return s[1], s[2], s[3]
    end
    env.GetTrainerServiceLevelReq = function(i)
        return ctx.services[i][4]
    end
    env.C_TooltipInfo = {
        GetTrainerService = function(i)
            local s = ctx.services[i]
            if s[3] ~= "header" then
                return { id = s[5], lines = {} }
            end
        end,
    }
    function ctx.spells()
        local out = {}
        for id, e in pairs(env.TandemDB.trainers.MAGE or {}) do
            out[#out + 1] = ("%s=%d/%s"):format(tostring(id), e.level, tostring(e.rank))
        end
        table.sort(out)
        return table.concat(out, " ")
    end
    return ctx
end

do
    local ctx = loadTrainer()
    for _, ev in ipairs({ "TRAINER_SHOW", "TRAINER_UPDATE" }) do
        check("trainer: registers " .. ev, ctx.frame.registered[ev], true)
    end
    ctx.fire("TRAINER_SHOW")
    check("trainer: records ranked and rankless services, skips the header", ctx.spells(), "205=8/2 7302=30/nil")
    ctx.fire("TRAINER_UPDATE")
    check("trainer: TRAINER_UPDATE records nothing twice", ctx.spells(), "205=8/2 7302=30/nil")
    ctx.services[4] = { "Fire Ward", "Rank 1", "used", 20, "543" }
    ctx.services[5] = { "Frostbolt", "Rank 3", "unavailable", 14, 837 }
    ctx.services[6] = { "Blink", nil, "available", 20 }
    ctx.fire("TRAINER_UPDATE")
    check("trainer: TRAINER_UPDATE records a new service, skips missing and non-numeric ids", ctx.spells(),
        "205=8/2 7302=30/nil 837=14/3")
end

for name, setup in pairs({
    ["in combat"] = function(ctx)
        ctx.combat = true
    end,
    ["while read-only"] = function(ctx)
        ctx.addon.Store.readOnly = true
    end,
    ["at a tradeskill trainer"] = function(ctx)
        ctx.tradeskill = true
    end,
    ["without GetNumTrainerServices"] = function(ctx)
        ctx.env.GetNumTrainerServices = nil
    end,
    ["without GetTrainerServiceInfo"] = function(ctx)
        ctx.env.GetTrainerServiceInfo = nil
    end,
    ["without GetTrainerServiceLevelReq"] = function(ctx)
        ctx.env.GetTrainerServiceLevelReq = nil
    end,
    ["without C_TooltipInfo.GetTrainerService"] = function(ctx)
        ctx.env.C_TooltipInfo = {}
    end,
    ["without UnitClass"] = function(ctx)
        ctx.env.UnitClass = nil
    end,
}) do
    local ctx = loadTrainer()
    setup(ctx)
    ctx.fire("TRAINER_SHOW")
    ctx.fire("TRAINER_UPDATE")
    check("trainer: nothing recorded " .. name, ctx.env.TandemDB.trainers.MAGE, nil)
end

do
    local ctx = loadTrainer()
    ctx.env.IsTradeskillTrainer = nil
    ctx.env.issecretvalue = function(v)
        return v == 205
    end
    ctx.fire("TRAINER_SHOW")
    check("trainer: a secret spell id is skipped", ctx.spells(), "7302=30/nil")
end

-- Items: where an item goes and whether a class can use it (stage 11, D1).

-- { ilvl, reqLevel, quality, equipLoc, classID, subclassID }
local GEAR = {
    [1] = { 45, 40, 3, "INVTYPE_CHEST", 4, 4 },        -- plate chest
    [2] = { 30, 25, 2, "INVTYPE_ROBE", 4, 3 },         -- mail robe
    [3] = { 30, 25, 3, "INVTYPE_CHEST", 4, 2 },        -- leather chest
    [4] = { 30, 25, 3, "INVTYPE_ROBE", 4, 1 },         -- cloth robe
    [5] = { 20, 15, 2, "INVTYPE_SHIELD", 4, 6 },
    [6] = { 20, 15, 2, "INVTYPE_RELIC", 4, 7 },        -- libram
    [7] = { 25, 20, 2, "INVTYPE_WEAPON", 2, 7 },       -- one-hand sword
    [8] = { 22, 18, 2, "INVTYPE_RANGEDRIGHT", 2, 19 }, -- wand
    [9] = { 1, 1, 1, "INVTYPE_BODY", 4, 0 },           -- shirt
    [10] = { 5, 1, 1, "INVTYPE_2HWEAPON", 2, 20 },     -- fishing pole
    [11] = { 99, 1, 5, "INVTYPE_CHEST", 4, 1 },        -- GM robe, no source
    [12] = { 20, 10, 2, "INVTYPE_CHEST", 4, 3 },       -- mail chest
    [13] = { 50, 38, 3, "INVTYPE_LEGS", 4, 4 },        -- plate legs, low reqLevel
    [14] = { 24, 15, 2, "INVTYPE_WEAPONOFFHAND", 2, 7 }, -- off-hand sword
    [15] = { 30, 20, 2, "INVTYPE_2HWEAPON", 2, 1 },    -- two-hand axe, no source
}

do
    local Items = loadWithDB(nil).Items
    local function place(equipLoc, class, level)
        local p = Items.Place({ 10, 1, 1, equipLoc, 4, 1 }, class, level)
        return tostring(p.slot) .. " " .. tostring(p.offhand)
    end
    check("items: ROBE goes in chest", place("INVTYPE_ROBE", "MAGE", 1), "chest nil")
    check("items: CLOAK goes in back", place("INVTYPE_CLOAK", "MAGE", 1), "back nil")
    check("items: rogue dual-wields one-hand weapons at 10", place("INVTYPE_WEAPON", "ROGUE", 10), "mainhand true")
    check("items: rogue below 10 does not dual-wield", place("INVTYPE_WEAPON", "ROGUE", 9), "mainhand nil")
    check("items: warrior dual-wields at 20", place("INVTYPE_WEAPON", "WARRIOR", 20), "mainhand true")
    check("items: warrior below 20 does not dual-wield", place("INVTYPE_WEAPON", "WARRIOR", 19), "mainhand nil")
    check("items: mage never dual-wields", place("INVTYPE_WEAPON", "MAGE", 60), "mainhand nil")
    check("items: main-hand weapon", place("INVTYPE_WEAPONMAINHAND", "ROGUE", 60), "mainhand nil")
    check("items: shield is off hand", place("INVTYPE_SHIELD", "WARRIOR", 60), "offhand nil")
    check("items: holdable is off hand", place("INVTYPE_HOLDABLE", "MAGE", 60), "offhand nil")
    check("items: two-hander", place("INVTYPE_2HWEAPON", "WARRIOR", 60), "twohand nil")
    check("items: relic is ranged", place("INVTYPE_RELIC", "PALADIN", 60), "ranged nil")
    check("items: thrown is ranged", place("INVTYPE_THROWN", "ROGUE", 60), "ranged nil")
    check("items: shirt has no slot", place("INVTYPE_BODY", "MAGE", 60), "nil nil")
    check("items: tabard has no slot", place("INVTYPE_TABARD", "MAGE", 60), "nil nil")
    check("items: unknown equipLoc has no slot", place("INVTYPE_WHATEVER", "MAGE", 60), "nil nil")
    local p = Items.Place(GEAR[1], "WARRIOR", 30)
    check("items: Place of an item", p.slot .. " " .. tostring(p.usable) .. " " .. p.reason .. " " .. p.needLevel,
        "chest false level 40")
    check("items: Place without an id has no score", p.score, nil)

    local function usable(id, class, level)
        local ok, reason, need = Items.Usable(GEAR[id], class, level)
        return tostring(ok) .. " " .. tostring(reason) .. " " .. tostring(need)
    end
    check("items: warrior wears plate at 40", usable(1, "WARRIOR", 40), "true nil nil")
    check("items: warrior needs 40 for plate", usable(1, "WARRIOR", 39), "false level 40")
    check("items: plate needLevel is the proficiency level", usable(13, "WARRIOR", 30), "false level 40")
    check("items: paladin wears plate at 40", usable(1, "PALADIN", 40), "true nil nil")
    check("items: hunter needs 40 for mail", usable(12, "HUNTER", 39), "false level 40")
    check("items: hunter wears mail at 40", usable(12, "HUNTER", 40), "true nil nil")
    check("items: shaman needs 40 for mail", usable(12, "SHAMAN", 39), "false level 40")
    check("items: shaman wears mail at 40", usable(12, "SHAMAN", 40), "true nil nil")
    check("items: warrior wears mail before 40", usable(12, "WARRIOR", 10), "true nil nil")
    check("items: mage cannot wear plate", usable(1, "MAGE", 60), "false proficiency nil")
    check("items: rogue cannot wear mail", usable(12, "ROGUE", 60), "false proficiency nil")
    check("items: reqLevel blocks a usable type", usable(3, "ROGUE", 24), "false level 25")
    check("items: paladin uses a shield", usable(5, "PALADIN", 20), "true nil nil")
    check("items: mage cannot use a shield", usable(5, "MAGE", 60), "false proficiency nil")
    check("items: mage cannot use an off-hand weapon", usable(14, "MAGE", 60), "false proficiency nil")
    check("items: off-hand weapon needs dual wield", usable(14, "WARRIOR", 19), "false level 20")
    check("items: warrior uses an off-hand weapon at 20", usable(14, "WARRIOR", 20), "true nil nil")
    check("items: shaman cannot use a two-hand axe", usable(15, "SHAMAN", 60), "false proficiency nil")
    check("items: shaman cannot use a two-hand mace",
        select(2, Items.Usable({ 30, 20, 2, "INVTYPE_2HWEAPON", 2, 5 }, "SHAMAN", 60)), "proficiency")
    check("items: warrior uses a two-hand axe", usable(15, "WARRIOR", 60), "true nil nil")
    check("items: paladin uses a libram", usable(6, "PALADIN", 20), "true nil nil")
    check("items: druid cannot use a libram", usable(6, "DRUID", 60), "false proficiency nil")
    check("items: priest uses a wand", usable(8, "PRIEST", 20), "true nil nil")
    check("items: warrior cannot use a wand", usable(8, "WARRIOR", 60), "false proficiency nil")
    check("items: fishing pole is never usable", usable(10, "WARRIOR", 60), "false proficiency nil")
    check("items: shirt has no slot to use", usable(9, "WARRIOR", 60), "false slot nil")
    check("items: unknown class wears cloth", usable(4, "MONK", 60), "true nil nil")
    check("items: unknown class cannot wear leather", usable(3, "MONK", 60), "false proficiency nil")
end

-- Commands: combat refusal and an unknown player.

-- A secret value as the client hands it out: comparing, concatenating or indexing it raises. Lua never calls __eq
-- against nil, so `secret == nil` cannot be trapped here; code must ask issecretvalue first.
local SECRET_MT = {}
for _, event in ipairs({ "__eq", "__lt", "__le", "__concat", "__index", "__len", "__call" }) do
    SECRET_MT[event] = function()
        error("secret value used")
    end
end
local function secret()
    return setmetatable({}, SECRET_MT)
end

-- Builds the link Commands makes for an uncached item.
local function built(id, hex, name)
    return ("|cff%s|Hitem:%d::::::::::::::|h[%s]|h|r"):format(hex, id, name or ("item #" .. id))
end

-- Loads the addon with a fresh TandemDB and a stubbed player: ctx.class/className/level for
-- UnitClass/UnitLevel, ctx.equipped[invSlot] = link, ctx.cache[id] = { name, link, quality, ilvl, reqLevel } for
-- C_Item.GetItemInfo, ctx.combat, ctx.secret values hidden by issecretvalue. C_Item.IsItemDataCachedByID is true for
-- ids in ctx.cache. opts.env adds globals, opts.widgets goes to loadAddon. Returns ctx with addon, printed, env, fire,
-- frame, run(msg).
local function loadGear(locale, opts)
    local ctx = { class = "WARRIOR", className = "Warrior", level = 40, equipped = {}, cache = {}, combat = false,
                  requested = {} }
    local env = {
        UnitClass = function(unit)
            assert(unit == "player")
            return ctx.className, ctx.class
        end,
        UnitLevel = function()
            return ctx.level
        end,
        InCombatLockdown = function()
            return ctx.combat
        end,
        GetInventoryItemLink = function(unit, slot)
            assert(unit == "player")
            return ctx.equipped[slot]
        end,
        C_Item = {
            IsItemDataCachedByID = function(id)
                return ctx.cache[id] ~= nil
            end,
            GetItemInfo = function(id)
                local c = ctx.cache[id]
                if c then
                    return c[1], c[2], c[3], c[4], c[5]
                end
            end,
            RequestLoadItemDataByID = function(id)
                ctx.requested[id] = true
            end,
            GetItemInfoInstant = function(id)
                return id
            end,
        },
        issecretvalue = function(v)
            return getmetatable(v) == SECRET_MT
        end,
    }
    for k, v in pairs(opts and opts.env or {}) do
        env[k] = v
    end
    local loadOpts = { env = env, widgets = opts and opts.widgets }
    ctx.addon, ctx.printed, ctx.env, ctx.fire, ctx.frame = loadWithDB(nil, locale or "enUS", loadOpts)
    function ctx.run(msg)
        return run(ctx.addon, ctx.printed, msg)
    end
    function ctx.since(from)
        return linesSince(ctx.printed, from)
    end
    return ctx
end

local BLUE, GREEN = "0070dd", "1eff00"

do
    local ctx = loadGear()
    ctx.combat = true
    for _, msg in ipairs({ "check", "weights", "WEIGHTS reset" }) do
        local out = ctx.run(msg)
        check(("%q refuses in combat"):format(msg), out[1], "Tandem: not available in combat")
        check(("%q prints only the refusal"):format(msg), #out, 1)
    end
    check("help still works in combat", ctx.run("help")[1], "Tandem commands:")
end

for name, setup in pairs({
    ["missing UnitClass"] = function(ctx)
        ctx.env.UnitClass = nil
    end,
    ["missing UnitLevel"] = function(ctx)
        ctx.env.UnitLevel = nil
    end,
    ["nil class"] = function(ctx)
        ctx.class = nil
    end,
    ["nil level"] = function(ctx)
        ctx.level = nil
    end,
    ["secret class"] = function(ctx)
        ctx.class = secret()
    end,
    ["secret level"] = function(ctx)
        ctx.level = secret()
    end,
}) do
    local ctx = loadGear()
    setup(ctx)
    local out = ctx.run("weights")
    check(("%s: weights explains"):format(name), out[1],
        "Tandem: your class or level is not known yet; try again in a moment")
    check(("%s: weights prints one line"):format(name), #out, 1)
end

do
    local ctx = loadGear("zhTW")
    check("zhTW usage lists check", ctx.run("help")[2], "  /tandem check - 列出各功能需要的用戶端 API")
    ctx.class = nil
    check("zhTW unknown class", ctx.run("weights")[1], "Tandem：尚未取得你的職業或等級，請稍後再試")
    ctx.combat = true
    check("zhTW combat refusal", ctx.run("check")[1], "Tandem：戰鬥中無法使用")
end

-- Fake widgets for the frame tests.

-- A fake region or frame. Methods (capitalised keys) that are not stubbed are no-ops; lower-case fields stay nil,
-- so the addon's own fields on a widget behave as on a real frame.
local function noop() end
local WIDGET = {}
WIDGET.__index = function(_, key)
    if WIDGET[key] then
        return WIDGET[key]
    end
    if type(key) == "string" and key:match("^%u") then
        return noop
    end
end
-- Show and Hide run OnShow / OnHide when the state changes, as a real frame does.
function WIDGET.Show(w)
    local was = w.shown
    w.shown = true
    if not was and w.scripts.OnShow then
        w.scripts.OnShow(w)
    end
end
function WIDGET.Hide(w)
    local was = w.shown
    w.shown = false
    if was and w.scripts.OnHide then
        w.scripts.OnHide(w)
    end
end
function WIDGET.SetFocus(w) w.focused = true end
function WIDGET.ClearFocus(w) w.focused = false end
function WIDGET.IsShown(w) return w.shown end
function WIDGET.SetShown(w, shown)
    if shown then
        w:Show()
    else
        w:Hide()
    end
end
function WIDGET.SetScript(w, name, fn) w.scripts[name] = fn end
function WIDGET.GetScript(w, name) return w.scripts[name] end
function WIDGET.SetText(w, text) w.text = text end
function WIDGET.GetText(w) return w.text end
function WIDGET.SetTexture(w, texture) w.texture = texture end
function WIDGET.SetDesaturated(w, v) w.desaturated = v end
function WIDGET.SetChecked(w, checked) w.checked = checked end
function WIDGET.GetChecked(w) return w.checked end
function WIDGET.SetAlpha(w, alpha) w.alpha = alpha end
function WIDGET.SetCooldown(w, start, duration) w.cooldownStart, w.cooldownDuration = start, duration end
function WIDGET.SetTitle(w, title) w.title = title end
function WIDGET.ClearAllPoints(w) w.points = {} end
function WIDGET.SetPoint(w, ...) w.points[#w.points + 1] = { ... } end
function WIDGET.GetPoint(w)
    local p = w.points[1] or {}
    return p[1], p[2], p[3], p[4], p[5]
end
function WIDGET.SetupMenu(w, generator) w.generator = generator end
function WIDGET.SetDontSavePosition(w, v) w.dontSave = v end
function WIDGET.SetUserPlaced(w, v) w.userPlaced = v end
function WIDGET.StopMovingOrSizing(w) w.userPlaced, w.sizing = true, nil end
function WIDGET.SetSize(w, width, height) w.width, w.height = width, height end
function WIDGET.GetSize(w) return w.width, w.height end
function WIDGET.SetResizable(w, v) w.resizable = v end
function WIDGET.SetResizeBounds(w, ...) w.bounds = { ... } end
function WIDGET.SetMinResize(w, ...) w.minResize = { ... } end
function WIDGET.SetMaxResize(w, ...) w.maxResize = { ... } end
function WIDGET.StartSizing(w, corner) w.sizing = corner end
function WIDGET.SetNormalTexture(w, t) w.normal = t end
function WIDGET.SetPushedTexture(w, t) w.pushed = t end
function WIDGET.SetHighlightTexture(w, t) w.highlight = t end
function WIDGET.SetEnabled(w, enabled) w.enabled = enabled end
function WIDGET.IsEnabled(w) return w.enabled end
function WIDGET.SetMaxLetters(w, n) w.maxLetters = n end
function WIDGET.SetParent(w, parent) w.parent = parent end
function WIDGET.SetFrameLevel(w, level) w.level = level end
function WIDGET.GetFrameLevel(w) return w.level or 1 end
function WIDGET.SetFrameStrata(w, strata) w.strata = strata end
function WIDGET.GetFrameStrata(w) return w.strata end
function WIDGET.SetHitRectInsets(w, ...) w.hitInsets = { ... } end
function WIDGET.SetMinMaxValues(w, lo, hi) w.min, w.max = lo, hi end
function WIDGET.SetValue(w, v) w.value = v end
function WIDGET.EnableMouse(w, v) w.mouse = v end
function WIDGET.SetTextColor(w, r, g, b) w.textColor = { r, g, b } end
function WIDGET.SetStatusBarColor(w, r, g, b, a) w.barColor, w.barAlpha = { r, g, b }, a end
function WIDGET.SetHeight(w, h) w.height = h end
function WIDGET.SetWidth(w, v) w.width = v end
function WIDGET.SetJustifyH(w, v) w.justifyH = v end
function WIDGET.RegisterForClicks(w, ...) w.clicks = { ... } end
function WIDGET.RegisterForDrag(w, ...) w.drag = { ... } end
function WIDGET.SetAttribute(w, key, value)
    w.attrs = w.attrs or {}
    w.attrs[key] = value
end
function WIDGET.SetFont(w, ...) w.font = { ... } end
-- Six pixels a character stands in for the font's measure.
function WIDGET.GetStringWidth(w) return 6 * #(w.text or "") end

local function newWidget(ui, kind, name, parent, template)
    local w = setmetatable({ ui = ui, kind = kind, name = name, parent = parent, template = template, shown = true,
                             scripts = {}, points = {}, buttons = {} }, WIDGET)
    ui.widgets[#ui.widgets + 1] = w
    return w
end

function WIDGET.CreateFontString(w) return newWidget(w.ui, "FontString", nil, w) end
function WIDGET.GetEffectiveScale(w) return w.effectiveScale or 1 end
function WIDGET.CreateTexture(w, _, layer, _, sublevel)
    local t = newWidget(w.ui, "Texture", nil, w)
    t.layer, t.sublevel = layer, sublevel
    return t
end
function WIDGET.SetColorTexture(w, ...) w.colorTexture = { ... } end
function WIDGET.SetDataProvider(w, provider)
    w.provider = provider
    for i, row in ipairs(provider.rows) do
        local b = w.buttons[i] or newWidget(w.ui, "Button", nil, w)
        w.buttons[i] = b
        w.view.initializer(b, row)
    end
end
function WIDGET.ForEachFrame(w, fn)
    for i, row in ipairs(w.provider.rows) do
        fn(w.buttons[i], row)
    end
end

-- Weights.Score with a passed weights table (stage 7, decision 3).

do
    local W = loadWithDB(nil, "enUS", { env = {
        UnitName = function() return "Tank" end, GetRealmName = function() return "Realm" end,
    } }).Weights
    W.SetOverride("str", 2, "WARRIOR", 40)
    local stats = { str = 10, int = 3, sta = 4 }
    check("score: a passed weights table scores as Score builds it",
        W.Score(stats, "WARRIOR", 1, W.Effective("WARRIOR", 1)), W.Score(stats, "WARRIOR", 1))
    check("score: the passed weights table is used", W.Score(stats, "WARRIOR", 1, { int = 1 }), 3)
end

-- Fake tooltips for the tooltip tests.

-- A fake tooltip: AddLine records { text, r, g, b, wrap }; forbidden makes IsForbidden true.
local function fakeTooltip()
    local t = { lines = {}, forbidden = false }
    function t.AddLine(self, text, r, g, b, wrap)
        self.lines[#self.lines + 1] = { text = text, r = r, g = g, b = b, wrap = wrap }
    end
    function t.IsForbidden(self)
        return self.forbidden
    end
    return t
end

local function texts(tooltip)
    local out = {}
    for _, l in ipairs(tooltip.lines) do
        out[#out + 1] = l.text
    end
    return table.concat(out, " / ")
end

local function colour(line)
    return line and (line.r .. "," .. line.g .. "," .. line.b) or "nil"
end

-- Check: /tandem check lists each feature's client APIs (stage 6, unit 1).

-- Every API Check looks for, first alternative only for the either-or ones.
local function checkAPIs()
    local fn = function() end
    return {
        TooltipDataProcessor = { AddTooltipPostCall = fn },
        Enum = { TooltipDataType = { Item = 0 } },
        GetQuestItemLink = fn, GetNumQuestChoices = fn,
        QuestInfoRewardsFrame = { RewardButtons = {} },
        C_Container = { GetContainerNumSlots = fn, GetContainerItemID = fn, GetContainerNumFreeSlots = fn,
            GetItemCooldown = fn },
        GetInventoryItemLink = fn,
        C_Item = { GetItemStats = fn },
        C_TooltipInfo = { GetItemByID = fn, GetTrainerService = fn },
        C_SpecializationInfo = { GetSpecialization = fn },
        GetNumTrainerServices = fn, GetTrainerServiceInfo = fn, GetTrainerServiceLevelReq = fn,
        GetActionInfo = fn, C_Spell = { GetSpellInfo = fn }, IsSpellKnown = fn, ActionButton1 = {},
        ContainerFrame1Item1 = {},
        C_EditMode = { GetLayouts = fn, SaveLayouts = fn, SetActiveLayout = fn }, EditModeManagerFrame = {},
        EditModePresetLayoutManager = { GetCopyOfPresetLayouts = fn },
        MainActionBar = {}, UnitXP = fn, UnitXPMax = fn, MainMenuBarBackpackButton = {},
        GetWeaponEnchantInfo = fn, UnitPower = fn, PlayerFrame = {}, GetTime = fn,
        GetInventoryItemID = fn, InCombatLockdown = fn, SecureActionButtonMixin = {},
        SecureCmdList = { EQUIP_TO_SLOT = fn }, EquipItemByName = fn,
        CreateMacro = fn, EditMacro = fn, GetMacroIndexByName = fn, GetMacroInfo = fn, PickupMacro = fn,
        GetNumMacros = fn, GetItemSubClassInfo = fn,
        C_Map = { GetBestMapForUnit = fn, GetPlayerMapPosition = fn, GetMapInfo = fn }, RequestTimePlayed = fn,
        C_UnitAuras = { GetAuraDataByIndex = fn }, UnitExists = fn, UnitName = fn,
        SecureHandlerWrapScript = fn, SecureHandlerSetFrameRef = fn, SecureHandler_OnClick = fn,
        GetCVar = fn, SetCVar = fn, UnitHealth = fn, UnitHealthMax = fn, UnitPowerType = fn, UnitPowerMax = fn,
        WorldMapFrame = { GetCanvas = fn, GetMapID = fn, OnMapChanged = fn }, hooksecurefunc = fn,
        C_Timer = { NewTicker = fn, After = fn },
        IsInInstance = fn, GetSubZoneText = fn, QuestObjectiveTracker = { SetAlpha = fn },
    }
end

-- Returns the check output as { [feature] = line } after the header, plus the raw lines.
local function runCheck(addon, printed)
    local out = run(addon, printed, "check")
    local byName = {}
    for i = 2, #out do
        byName[out[i]:match("^(.-):")] = out[i]
    end
    return byName, out
end

-- Returns the check output line of the named feature, matched by its (localized) name before an enUS or zhTW colon;
-- "" when none matches.
local function lineFor(out, name)
    for _, line in ipairs(out) do
        if line:sub(1, #name + 1) == name .. ":" or line:sub(1, #name + 3) == name .. "：" then
            return line
        end
    end
    return ""
end

do
    local addon, printed = loadWithDB(nil)
    local byName, out = runCheck(addon, printed)
    check("check: header", out[1], "Tandem API check:")
    check("check: one line per feature and probe", #out, 1 + #addon.Check.FEATURES + #addon.Check.PROBES)
    check("check: twenty-nine features", #addon.Check.FEATURES, 29)
    check("check: twenty probes", #addon.Check.PROBES, 20)
    check("check: tooltip missing without the API", byName["Item tooltip"],
        "Item tooltip: missing (TooltipDataProcessor.AddTooltipPostCall missing, Enum.TooltipDataType.Item missing)")
    check("check: quest reward pick lists each button lookup", byName["Quest reward pick"],
        "Quest reward pick: missing (GetNumQuestChoices missing, GetQuestItemLink missing, "
            .. "QuestInfoRewardsFrame.RewardButtons missing, QuestInfoRewardsFrameQuestInfoItem1 missing, "
            .. "QuestRewardItem1 missing)")
    for _, name in ipairs({ "Item tooltip", "Quest reward pick", "Upgrade alert", "Item stats", "Stat search",
        "Talent spec", "Trainer record", "Action bar borders", "Upgrade borders", "Layout", "XP bar", "Bag button",
        "Fishing rod", "Fishing macro", "Class macro button", "Class macros", "Craft button", "Mute button",
        "Role button", "Map info", "Weapon procs", "Eat button", "Book pins", "Book alert", "Item ready alert",
        "Auction prices", "Incoming alert", "Battleground tracker" }) do
        check(("check: %s line present"):format(name), byName[name] ~= nil, true)
        check(("check: %s missing under bare stubs"):format(name),
            byName[name] and byName[name]:match("^[^:]*: (%a+)"), "missing")
    end
    check("check: extra words print usage", run(addon, printed, "check now")[1], "Tandem commands:")
end

do
    local addon, printed = loadWithDB(nil, "enUS", { env = checkAPIs() })
    local byName, out = runCheck(addon, printed)
    for i = 2, 1 + #addon.Check.FEATURES do
        check(("check: %s ok with every API"):format(out[i]:match("^(.-):")), out[i]:match("^[^:]*: (%a+)"), "ok")
    end
    check("check: an ok line lists the APIs", byName["Item tooltip"],
        "Item tooltip: ok (TooltipDataProcessor.AddTooltipPostCall ok, Enum.TooltipDataType.Item ok)")
    check("check: the other alternative shows missing", byName["Item stats"],
        "Item stats: ok (C_Item.GetItemStats ok, GetItemStats missing)")
end

do
    local env = checkAPIs()
    env.QuestRewardItem1 = {}
    env.C_Container = nil
    env.GetContainerNumSlots = function() end
    env.QuestInfoRewardsFrame = 5
    env.Enum = { TooltipDataType = {} }
    local addon, printed = loadWithDB(nil, "enUS", { env = env })
    local byName = runCheck(addon, printed)
    check("check: a named reward button is enough", byName["Quest reward pick"],
        "Quest reward pick: ok (GetNumQuestChoices ok, GetQuestItemLink ok, "
            .. "QuestInfoRewardsFrame.RewardButtons missing, QuestInfoRewardsFrameQuestInfoItem1 missing, "
            .. "QuestRewardItem1 ok)")
    check("check: one need with no alternative fails the feature", byName["Upgrade alert"],
        "Upgrade alert: missing (C_Container.GetContainerNumSlots missing, GetContainerNumSlots ok, "
            .. "C_Container.GetContainerItemID missing, GetContainerItemID missing, GetInventoryItemLink ok)")
    check("check: a non-table step is missing, not an error",
        byName["Quest reward pick"]:match("QuestInfoRewardsFrame.RewardButtons (%a+)"), "missing")
    check("check: a missing field is missing", byName["Item tooltip"]:match("TooltipDataType.Item (%a+)"), "missing")
    check("check: Has on a nil step", addon.Check.Has("NoSuchTable.Field"), false)
    check("check: Has on a present value", addon.Check.Has("GetQuestItemLink"), true)
end

-- Every feature name kept code gates on is a known feature, ready when every path is present: an unknown name is
-- never ready, so a typo would keep a feature dark.
do
    local names = {}
    for _, file in ipairs(tocFiles()) do
        local f = io.open(addonDir .. file, "r")
        if f then
            for name in f:read("*a"):gmatch('Check%.Ready%("([^"]+)"%)') do
                names[name] = true
            end
            f:close()
        end
    end
    local addon = loadWithDB(nil, "enUS", { env = checkAPIs() })
    local count = 0
    for name in pairs(names) do
        count = count + 1
        check(("check: Ready(%q) with every API"):format(name), addon.Check.Ready(name), true)
    end
    check("check: kept code gates on twenty-seven features", count, 27)
    check("check: an unknown feature is never ready", addon.Check.Ready("Map pins"), false)
end

do
    local addon, printed, env = loadWithDB(nil)
    env.InCombatLockdown = function()
        return true
    end
    local out = run(addon, printed, "check")
    check("check: refused in combat", out[1], "Tandem: not available in combat")
    check("check: prints only the refusal in combat", #out, 1)
end

do
    local addon, printed = loadWithDB(nil, "zhTW", { env = checkAPIs() })
    local out = run(addon, printed, "check")
    check("zhTW check: header", out[1], "Tandem API 檢查：")
    check("zhTW check: feature line", lineFor(out, "物品屬性"),
        "物品屬性：可用（C_Item.GetItemStats 可用, GetItemStats 缺少）")
    check("zhTW check: map info line", lineFor(out, "地圖資訊"):sub(1, #"地圖資訊：可用"), "地圖資訊：可用")
end

-- Live item data (stage 11, D1): the client as the judges read it, with an empty TandemDB.

local RED, WHITE = { r = 1, g = 0.125, b = 0.125 }, { r = 1, g = 1, b = 1 }
local STRENGTH = { enUS = "+%d Strength", zhTW = "+%d 力量" }

-- Loads loadGear with a fresh TandemDB; the client knows GEAR live. ctx.items[id] = { equipLoc,
-- classID, subclassID } is C_Item.GetItemInfoInstant; ctx.cache[id] = { name, link, quality, ilvl, reqLevel } is
-- C_Item.GetItemInfo; ctx.tips[id], a list of left texts or { left, right, leftColor, rightColor } (colours
-- { r, g, b }), is C_TooltipInfo.GetItemByID, left out by opts.noTips. Every GEAR item's tooltip reads its item level
-- as Strength (ctx.strength(n) makes that line), so it scores its item level for a level 40 warrior. Item 900 is a
-- plate chest of item level 60 (Strength 60) the client has not loaded until ctx.cache[900] is set. opts.env adds
-- globals, opts.widgets goes to loadAddon.
local function loadLive(locale, opts)
    opts = opts or {}
    locale = locale or "enUS"
    local tips = {}
    local env = {}
    if not opts.noTips then
        env.C_TooltipInfo = { GetItemByID = function(id)
            if not tips[id] then
                return nil
            end
            local lines = {}
            for i, l in ipairs(tips[id]) do
                lines[i] = type(l) == "table"
                    and { leftText = l[1], rightText = l[2], leftColor = l[3], rightColor = l[4] }
                    or { leftText = l, leftColor = WHITE }
            end
            return { lines = lines }
        end }
    end
    for k, v in pairs(opts.env or {}) do
        env[k] = v
    end
    local ctx = loadGear(locale, { env = env, widgets = opts.widgets })
    function ctx.strength(n)
        return STRENGTH[locale]:format(n)
    end
    ctx.tips, ctx.items = tips, {}
    for id, r in pairs(GEAR) do
        ctx.items[id] = { r[4], r[5], r[6] }
        ctx.cache[id] = { "Item " .. id, nil, r[3], r[1], r[2] }
        tips[id] = { "Item " .. id, ctx.strength(r[1]) }
    end
    ctx.items[900] = { "INVTYPE_CHEST", 4, 4 }
    tips[900] = { "Late Plate", ctx.strength(60) }
    local instant = ctx.env.C_Item.GetItemInfoInstant
    ctx.env.C_Item.GetItemInfoInstant = function(id)
        local it = ctx.items[id]
        if it then
            return id, nil, nil, it[1], nil, it[2], it[3]
        end
        return instant(id)
    end
    return ctx
end

-- Quest reward pick (stage 6, unit 4): an icon on the best choice's button at turn-in.

-- Loads loadLive() with a reward window offering choices (item ids) through the API the client has: opts.style is
-- "list" (QuestInfoRewardsFrame.RewardButtons, choices typed and numbered), "named"
-- (QuestInfoRewardsFrameQuestInfoItem<i>), "old" (QuestRewardItem<i>) or "none". Every quest selection API is a
-- stub that counts its calls in ctx.selected. ctx.quest.choices can change before firing again. opts.noTips goes to
-- loadLive.
local function loadQuest(choices, opts)
    opts = opts or {}
    local q = { choices = choices, buttons = {} }
    local ui = { widgets = {} }
    local style = opts.style or "list"
    local env = {
        GetNumQuestChoices = function()
            return #q.choices
        end,
        GetQuestItemLink = function(list, i)
            local id = list == "choice" and q.choices[i]
            return id and built(id, "ffffff")
        end,
    }
    local list = {}
    for i = 1, 6 do
        local b = newWidget(ui, "Button", style == "named" and ("QuestInfoRewardsFrameQuestInfoItem" .. i)
            or ("QuestRewardItem" .. i))
        q.buttons[i] = b
        if style == "list" then
            b.type = "choice"
            function b.GetID()
                return i
            end
            list[#list + 1] = b
        elseif style == "named" then
            env["QuestInfoRewardsFrameQuestInfoItem" .. i] = b
        elseif style == "old" then
            env["QuestRewardItem" .. i] = b
        end
    end
    if style == "list" then
        local reward = newWidget(ui, "Button")
        reward.type = "reward"
        function reward.GetID()
            return 1
        end
        table.insert(list, 1, reward)
        q.reward = reward
        env.QuestInfoRewardsFrame = { RewardButtons = list }
    end
    local selected = {}
    for _, name in ipairs({ "GetQuestReward", "SelectQuestReward", "QuestInfoItem_OnClick", "CompleteQuest" }) do
        env[name] = function()
            selected[#selected + 1] = name
        end
    end
    local ctx = loadLive("enUS", { env = env, noTips = opts.noTips })
    ctx.quest, ctx.selected = q, selected
    -- Returns the indexes of the buttons with a shown Tandem mark, as "1,3".
    function ctx.marked()
        local out = {}
        for i, b in ipairs(q.buttons) do
            for _, w in ipairs(ui.widgets) do
                if w.parent == b and w.kind == "Texture" and w:IsShown() then
                    out[#out + 1] = tostring(i)
                end
            end
        end
        return table.concat(out, ",")
    end
    -- Returns the mark texture on button i, shown or not.
    function ctx.mark(i)
        for _, w in ipairs(ui.widgets) do
            if w.parent == q.buttons[i] and w.kind == "Texture" then
                return w
            end
        end
    end
    function ctx.complete()
        ctx.fire("QUEST_COMPLETE")
    end
    return ctx
end

do
    local ctx = loadQuest({ 3, 1, 12 })
    local from = #ctx.printed
    ctx.complete()
    check("quest pick: marks the highest item level", ctx.marked(), "2")
    check("quest pick: nothing on the fixed reward", ctx.quest.reward.texture, nil)
    check("quest pick: the mark is the Tandem icon", ctx.mark(2).texture, "Interface\\AddOns\\Tandem\\Media\\icon")
    check("quest pick: the mark sits on the button's top right", ctx.mark(2).points[1][1], "TOPRIGHT")
    check("quest pick: never selects", #ctx.selected, 0)
    check("quest pick: prints nothing", #ctx.since(from), 0)
    ctx.fire("QUEST_FINISHED")
    check("quest pick: QUEST_FINISHED hides the mark", ctx.marked(), "")
    ctx.quest.choices = { 2, 3 }
    ctx.complete()
    check("quest pick: an equal score marks none, whatever the quality", ctx.marked(), "")
    ctx.quest.choices = { 1, 2 }
    ctx.complete()
    check("quest pick: a new window moves the mark", ctx.marked(), "1")
    check("quest pick: still never selects", #ctx.selected, 0)
end

do
    local ctx = loadQuest({ 3, 4 })
    ctx.complete()
    check("quest pick: a tie on item level and quality marks none", ctx.marked(), "")
    ctx.quest.choices = { 3, 4, 1 }
    ctx.complete()
    check("quest pick: a tie below the best still marks the best", ctx.marked(), "3")
    ctx.quest.choices = { 1 }
    ctx.complete()
    check("quest pick: one choice marks none", ctx.marked(), "")
    ctx.quest.choices = { 8, 12 }
    ctx.complete()
    check("quest pick: an unusable choice never wins", ctx.marked(), "2")
end

do
    local ctx = loadQuest({ 1, 3, 12 })
    ctx.tips[1], ctx.tips[3] = { "A", ctx.strength(2) }, { "B", ctx.strength(1) }
    ctx.tips[12] = { "C", ctx.strength(9) }
    ctx.complete()
    check("quest pick score: every choice scored picks the highest score", ctx.marked(), "3")
    ctx.quest.choices = { 12, 8 }
    ctx.tips[8] = nil
    ctx.complete()
    check("quest pick score: an unusable stat-less choice does not stop the score pick", ctx.marked(), "1")
end

do
    local ctx = loadQuest({ 1, 3, 12 })
    ctx.tips[1], ctx.tips[3] = { "A", ctx.strength(2) }, { "B", ctx.strength(9) }
    ctx.tips[12] = { "C", ctx.strength(9) }
    ctx.complete()
    check("quest pick score: a tie on score marks none, whatever the item level", ctx.marked(), "")
    ctx.quest.choices = { 2, 4 }
    ctx.tips[2], ctx.tips[4] = { "D", ctx.strength(5) }, { "E", ctx.strength(5) }
    ctx.complete()
    check("quest pick score: a tie on score and armor marks none", ctx.marked(), "")
    ctx.quest.choices = { 3, 2 }
    ctx.tips[2] = nil
    ctx.complete()
    check("quest pick score: a choice whose tooltip is loading waits", ctx.marked(), "")
end

do
    local ctx = loadQuest({ 1, 3, 12 })
    ctx.tips[1], ctx.tips[3] = { "A", ctx.strength(2) }, { "B", ctx.strength(9) }
    ctx.tips[12] = { "C", ctx.strength(9), "20 Armor" }
    ctx.complete()
    check("quest pick score: a tie on score goes to more armor", ctx.marked(), "3")
end

do
    local ctx = loadQuest({ 12, 1, 3 }, { noTips = true })
    ctx.complete()
    check("quest pick score: without tooltip stats, nothing is marked", ctx.marked(), "")
end

do
    local ctx = loadQuest({ 1, 3 })
    ctx.tips[1] = { "A", ctx.strength(45), { "Requires Level 50", nil, RED } }
    ctx.complete()
    check("quest pick: a red tooltip line is not usable", ctx.marked(), "2")
end

do
    local ctx = loadQuest({ 1, 13 })
    ctx.level = 10
    ctx.complete()
    check("quest pick: no usable choice marks none", ctx.marked(), "")
    ctx.quest.choices = { 9, 99 }
    ctx.level = 40
    ctx.complete()
    check("quest pick: non-equippable choices mark none", ctx.marked(), "")
    check("quest pick: non-equippable choices are not asked for", next(ctx.requested), nil)
end

do
    local ctx = loadQuest({ 3, 1 })
    ctx.combat = true
    local from = #ctx.printed
    ctx.complete()
    check("quest pick: nothing in combat", ctx.marked(), "")
    check("quest pick: nothing printed in combat", #ctx.since(from), 0)
end

for _, style in ipairs({ "named", "old" }) do
    local ctx = loadQuest({ 3, 1 }, { style = style })
    ctx.complete()
    check("quest pick: the " .. style .. " buttons", ctx.marked(), "2")
end

do
    local ctx = loadQuest({ 3, 1 }, { style = "none" })
    local ok = pcall(ctx.complete)
    check("quest pick: no button found is no error", ok, true)
    check("quest pick: no button found marks none", ctx.marked(), "")
end

do
    local ctx = loadQuest({ 3, 1 })
    ctx.env.GetNumQuestChoices = nil
    local ok = pcall(ctx.complete)
    check("quest pick: a missing quest API is no error", ok, true)
    check("quest pick: a missing quest API marks none", ctx.marked(), "")
end

do
    -- Item 900 is a plate chest of item level 60 the client has not loaded yet.
    local ctx = loadQuest({ 1, 900 })
    ctx.complete()
    check("quest pick: an uncached choice is asked for", ctx.requested[900], true)
    check("quest pick: nothing marked while a choice is loading", ctx.marked(), "")
    ctx.cache[900] = { "Late Plate", nil, 3, 60 }
    ctx.fire("GET_ITEM_INFO_RECEIVED", 77, true)
    check("quest pick: another item's info changes nothing", ctx.marked(), "")
    ctx.fire("GET_ITEM_INFO_RECEIVED", 900, true)
    check("quest pick: judged again once it arrives", ctx.marked(), "2")
    ctx.fire("QUEST_FINISHED")
    ctx.cache[900] = nil
    ctx.complete()
    ctx.fire("QUEST_FINISHED")
    ctx.cache[900] = { "Late Plate", nil, 3, 60 }
    ctx.fire("GET_ITEM_INFO_RECEIVED", 900, true)
    check("quest pick: a closed window is not judged again", ctx.marked(), "")
end

-- Upgrade alert (stage 6, unit 5): a chat line when a new bag item beats what is worn.

-- Loads loadLive() with bags read through opts.api: "container" (C_Container, default), "global" (the old global bag
-- functions) or "none". ctx.bags[bag] lists the item ids in a bag (0..5); ctx.bagUpdate() changes nothing but fires
-- BAG_UPDATE_DELAYED. ctx.slotCalls[bag] counts the slot lookups per bag. The player wears item 3 (score 30) on the
-- chest. opts.env adds globals; opts.widgets goes to loadAddon.
local function loadUpgrade(opts)
    opts = opts or {}
    local bags, slotCalls = { [0] = {} }, {}
    local function numSlots(bag)
        return bags[bag] and #bags[bag] or 0
    end
    local function itemID(bag, slot)
        slotCalls[bag] = (slotCalls[bag] or 0) + 1
        return bags[bag] and bags[bag][slot]
    end
    local env = {}
    if (opts.api or "container") == "container" then
        env.C_Container = { GetContainerNumSlots = numSlots, GetContainerItemID = itemID }
    elseif opts.api == "global" then
        env.GetContainerNumSlots, env.GetContainerItemID = numSlots, itemID
    end
    for k, v in pairs(opts.env or {}) do
        env[k] = v
    end
    local ctx = loadLive(opts.locale, { env = env, widgets = opts.widgets })
    ctx.bags, ctx.slotCalls = bags, slotCalls
    function ctx.bagUpdate()
        ctx.fire("BAG_UPDATE_DELAYED")
    end
    -- Puts ids in the bags and fires BAG_UPDATE_DELAYED; returns the lines printed.
    function ctx.loot(...)
        for _, id in ipairs({ ... }) do
            table.insert(bags[0], id)
        end
        local from = #ctx.printed
        ctx.bagUpdate()
        return ctx.since(from)
    end
    ctx.equipped[5] = "|cff0070dd|Hitem:3::::::::::::::|h[Leather Vest]|h|r"
    return ctx
end

local function upgradeLine(slot, id, hex, score, over)
    return ("Tandem: upgrade for %s: %s (score %.1f over %.1f)"):format(slot, built(id, hex), score, over)
end

do
    local ctx = loadUpgrade()
    check("upgrade: BAG_UPDATE_DELAYED registered", ctx.frame.registered.BAG_UPDATE_DELAYED, true)
    check("upgrade: PLAYER_REGEN_ENABLED registered", ctx.frame.registered.PLAYER_REGEN_ENABLED, true)
    ctx.bags[0] = { 1, 13 }
    local from = #ctx.printed
    ctx.bagUpdate()
    check("upgrade: the login snapshot prints nothing", #ctx.since(from), 0)
    check("upgrade: the login snapshot's items are not judged later", #ctx.loot(), 0)
    ctx.bags[0] = {}
    ctx.bagUpdate()
    local out = ctx.loot(1)
    check("upgrade: one line for a new upgrade", #out, 1)
    check("upgrade: the line names the slot, link and scores", out[1], upgradeLine("Chest", 1, BLUE, 45, 30))
    ctx.bags[0] = {}
    ctx.bagUpdate()
    check("upgrade: the same item again prints nothing", #ctx.loot(1), 0)
    check("upgrade: an item no better than the worn one prints nothing", #ctx.loot(4), 0)
    check("upgrade: an item the class cannot use prints nothing", #ctx.loot(8), 0)
    check("upgrade: an item with no ranked slot prints nothing", #ctx.loot(9), 0)
    check("upgrade: the worn item itself prints nothing", #ctx.loot(3), 0)
    out = ctx.loot(13, 2)
    check("upgrade: an empty slot counts as score 0", out[1], upgradeLine("Legs", 13, BLUE, 50, 0))
    check("upgrade: only the upgrades of a batch print", #out, 1)
    check("upgrade: an unchanged bag prints nothing", #ctx.loot(), 0)
    check("upgrade: reads bags 0 to 4 only", ctx.slotCalls[5], nil)
end

do
    local ctx = loadUpgrade()
    ctx.equipped[11] = "|cff1eff00|Hitem:16::::::::::::::|h[Ring]|h|r"
    ctx.cache[16] = { "Ring", nil, 2, 20 }
    ctx.cache[17] = { "Band", nil, 2, 10 }
    local loop = "|cff1eff00|Hitem:18::::|h[Loop]|h|r"
    ctx.cache[18] = { "Loop", loop, 2, 15 }
    ctx.equipped[12] = "|cff1eff00|Hitem:17::::::::::::::|h[Band]|h|r"
    for id, n in pairs({ [16] = 20, [17] = 10, [18] = 15 }) do
        ctx.items[id] = { "INVTYPE_FINGER", 4, 0 }
        ctx.tips[id] = { "Ring", ctx.strength(n) }
    end
    ctx.bagUpdate()
    local out = ctx.loot(18)
    check("upgrade: a ring is judged against the weaker worn ring", out[1],
        ("Tandem: upgrade for Finger: %s (score 15.0 over 10.0)"):format(loop))
end

do
    local ctx = loadUpgrade()
    ctx.equipped[16] = "|cff1eff00|Hitem:15::::::::::::::|h[Axe]|h|r"
    ctx.bagUpdate()
    check("upgrade: no off-hand line while wielding a two-hander", #ctx.loot(5, 14), 0)
end

-- Two-hander against both hands (D3): a bag two-hander (item 50) beats the main hand and the off hand together.
do
    local ctx = loadUpgrade()
    local Upgrade, Items = ctx.addon.Upgrade, ctx.addon.Items
    local function twoHander(id, str)
        ctx.items[id] = { "INVTYPE_2HWEAPON", 2, 1 }
        ctx.cache[id] = { "Axe " .. id, nil, 2, 30, 20 }
        ctx.tips[id] = { "Axe " .. id, ctx.strength(str) }
    end
    twoHander(50, 30)
    ctx.tips[7] = { "Sword", ctx.strength(20) }
    ctx.tips[5] = { "Shield", ctx.strength(15) }
    ctx.equipped[16] = "|cff1eff00|Hitem:7::::::::::::::|h[Sword]|h|r"
    ctx.equipped[17] = "|cff1eff00|Hitem:5::::::::::::::|h[Shield]|h|r"
    check("two-hand: 30 does not beat main 20 + shield 15", Upgrade.Better(50), false)
    local worn = Items.Equipped("twohand")
    check("two-hand: both hands make one entry", #worn.list, 1)
    check("two-hand: the entry sums both hands", worn.score, 35)
    check("two-hand: the entry is at the lower item level", worn.ilvl, 20)
    check("two-hand: both hands are worn ids", worn.ids[7] and worn.ids[5], true)
    ctx.equipped[17] = nil
    ctx.fire("PLAYER_EQUIPMENT_CHANGED")
    check("two-hand: 30 beats main 20 with an empty off hand", Upgrade.Better(50), true)
    check("two-hand: an empty off hand adds 0", Items.Equipped("twohand").score, 20)

    ctx.tips[14] = { "Off Sword", "(10.0 damage per second)" }
    ctx.equipped[17] = "|cff1eff00|Hitem:14::::::::::::::|h[Off Sword]|h|r"
    local full = Items.Score(14, "WARRIOR", 40)
    check("two-hand: the off-hand weapon has a dps score", full > 0, true)
    check("two-hand: an off-hand weapon's dps counts half", Items.Equipped("twohand").score, 20 + full / 2)

    ctx.equipped[17] = secret()
    check("two-hand: an unknown off hand answers nil", Items.Beats(99, 99, Items.Equipped("twohand")), nil)
    ctx.equipped[17] = nil
    ctx.equipped[16] = secret()
    check("two-hand: an unknown main hand answers nil", Items.Beats(99, 99, Items.Equipped("twohand")), nil)
end

do
    local ctx = loadUpgrade()
    local Upgrade, Items = ctx.addon.Upgrade, ctx.addon.Items
    for id, str in pairs({ [50] = 35, [51] = 25 }) do
        ctx.items[id] = { "INVTYPE_2HWEAPON", 2, 1 }
        ctx.cache[id] = { "Axe " .. id, nil, 2, 30, 20 }
        ctx.tips[id] = { "Axe " .. id, ctx.strength(str) }
    end
    ctx.equipped[16] = "|cff1eff00|Hitem:15::::::::::::::|h[Axe]|h|r"
    local worn = Items.Equipped("twohand")
    check("two-hand: a worn two-hander alone is its own entry", worn.list[1].id, 15)
    check("two-hand: a worn two-hander scores alone", worn.score, 30)
    check("two-hand: a better two-hander beats a worn one", Upgrade.Better(50), true)
    check("two-hand: a worse two-hander does not", Upgrade.Better(51), false)
end

do
    local ctx = loadUpgrade()
    ctx.bagUpdate()
    local out = ctx.loot(900)
    check("upgrade: an uncached item prints nothing yet", #out, 0)
    check("upgrade: an uncached item is asked for", ctx.requested[900], true)
    ctx.cache[900] = { "Late Plate", "|cffa335ee|Hitem:900::::|h[Late Plate]|h|r", 4, 60 }
    local from = #ctx.printed
    ctx.fire("GET_ITEM_INFO_RECEIVED", 77, true)
    check("upgrade: another item's info prints nothing", #ctx.since(from), 0)
    ctx.fire("GET_ITEM_INFO_RECEIVED", 900, true)
    out = ctx.since(from)
    check("upgrade: a late item prints once it arrives", out[1],
        "Tandem: upgrade for Chest: |cffa335ee|Hitem:900::::|h[Late Plate]|h|r (score 60.0 over 30.0)")
    check("upgrade: a late item prints one line", #out, 1)
    ctx.fire("GET_ITEM_INFO_RECEIVED", 900, true)
    check("upgrade: its info again prints nothing", #ctx.since(from), 1)
end

do
    local ctx = loadUpgrade()
    ctx.bagUpdate()
    ctx.loot(900)
    ctx.bags[0] = {}
    ctx.bagUpdate()
    ctx.cache[900] = { "Late Plate", nil, 4, 60 }
    local from = #ctx.printed
    ctx.fire("GET_ITEM_INFO_RECEIVED", 900, true)
    check("upgrade: a late item gone from the bags prints nothing", #ctx.since(from), 0)
end

do
    local ctx = loadUpgrade()
    ctx.bagUpdate()
    ctx.combat = true
    check("upgrade: nothing printed in combat", #ctx.loot(1, 900), 0)
    ctx.cache[900] = { "Late Plate", nil, 4, 60 }
    local from = #ctx.printed
    ctx.fire("GET_ITEM_INFO_RECEIVED", 900, true)
    check("upgrade: a late item in combat prints nothing", #ctx.since(from), 0)
    ctx.combat = false
    ctx.fire("PLAYER_REGEN_ENABLED")
    local out = ctx.since(from)
    check("upgrade: combat lines print after combat", #out, 2)
    check("upgrade: combat lines keep their order", out[1], upgradeLine("Chest", 1, BLUE, 45, 30))
    ctx.fire("PLAYER_REGEN_ENABLED")
    check("upgrade: queued lines print once", #ctx.since(from), 2)
end

for _, api in ipairs({ "global", "none" }) do
    local ctx = loadUpgrade({ api = api })
    local ok = pcall(ctx.bagUpdate)
    ctx.loot(1)
    local out = ctx.loot(13)
    check("upgrade: the " .. api .. " bag API is no error", ok, true)
    check("upgrade: the " .. api .. " bag API", #out, api == "global" and 1 or 0)
end

do
    local ctx = loadUpgrade()
    for id, n in pairs({ [3] = 10, [1] = 5, [12] = 12, [13] = 1 }) do
        ctx.tips[id] = { "Item", ctx.strength(n) }
    end
    ctx.bagUpdate()
    check("upgrade score: a lower score is no upgrade at a higher item level", #ctx.loot(1), 0)
    check("upgrade score: a higher score is an upgrade at a lower item level", ctx.loot(12)[1],
        ("Tandem: upgrade for Chest: %s (score 12.0 over 10.0)"):format(built(12, GREEN)))
    check("upgrade score: an empty slot counts as score 0", ctx.loot(13)[1],
        upgradeLine("Legs", 13, BLUE, 1, 0))
    ctx.tips[11] = nil
    ctx.equipped[5] = "|Hitem:11:|h"
    ctx.addon.Upgrade.Invalidate()
    check("upgrade score: a stat-less worn item gives no line", ctx.loot(4, 2)[1], nil)
end

do
    local ctx = loadUpgrade({ locale = "zhTW" })
    ctx.tips[3], ctx.tips[12] = { "Item", ctx.strength(1) }, { "Item", ctx.strength(2) }
    ctx.bagUpdate()
    check("zhTW upgrade alert score line", ctx.loot(12)[1],
        ("Tandem：胸部的升級：%s（分數 2.0，高於 1.0）"):format(built(12, GREEN, "物品 #12")))
end

do
    local ctx = loadUpgrade({ locale = "zhTW" })
    ctx.bagUpdate()
    check("zhTW upgrade alert line", ctx.loot(1)[1],
        ("Tandem：胸部的升級：%s（分數 45.0，高於 30.0）"):format(built(1, BLUE, "物品 #1")))
end

do
    local ctx = loadUpgrade()
    local Upgrade = ctx.addon.Upgrade
    local from = #ctx.printed
    check("upgrade better: an upgrade is true", Upgrade.Better(1), true)
    check("upgrade better: no better than worn is false", Upgrade.Better(4), false)
    check("upgrade better: not usable is false", Upgrade.Better(8), false)
    check("upgrade better: no ranked slot is false", Upgrade.Better(9), false)
    check("upgrade better: the worn item is false", Upgrade.Better(3), false)
    check("upgrade better: a loading item is nil", Upgrade.Better(900), nil)
    check("upgrade better: a loading item is asked for", ctx.requested[900], true)
    check("upgrade better: Better prints nothing", #ctx.since(from), 0)
    check("upgrade better: another item's info is not judged", Upgrade.OnItemInfo(77), false)
    ctx.cache[900] = { "Late Plate", nil, 4, 60 }
    check("upgrade better: a waiting item's info is judged", Upgrade.OnItemInfo(900), true)
    check("upgrade better: its info again is not judged", Upgrade.OnItemInfo(900), false)
    check("upgrade better: the loaded item is true", Upgrade.Better(900), true)
    check("upgrade better: an item Better asked for prints nothing", #ctx.since(from), 0)
end

do
    local ctx = loadUpgrade()
    local Upgrade = ctx.addon.Upgrade
    ctx.equipped[5] = "|Hitem:900:|h"
    ctx.tips[900] = { "Late Plate", ctx.strength(20) }
    check("upgrade better: a loading worn item gives nil", Upgrade.Better(1), nil)
    ctx.cache[900] = { "Late Plate", nil, 4, 20 }
    check("upgrade better: an answer on incomplete worn data is not kept", Upgrade.Better(1), true)
end

do
    local ctx = loadUpgrade()
    local Upgrade = ctx.addon.Upgrade
    check("upgrade better: first answer", Upgrade.Better(1), true)
    ctx.cache[900] = { "Late Plate", nil, 4, 60 }
    ctx.equipped[5] = "|Hitem:900:|h"
    check("upgrade better: a kept answer is reused", Upgrade.Better(1), true)
    Upgrade.Invalidate()
    check("upgrade better: Invalidate recomputes", Upgrade.Better(1), false)
    ctx.equipped[5] = "|Hitem:3:|h"
    check("upgrade better: kept false until the key changes", Upgrade.Better(1), false)
    ctx.level = 41
    check("upgrade better: a level change recomputes", Upgrade.Better(1), true)
    ctx.equipped[5] = "|Hitem:900:|h"
    check("upgrade better: kept true at the new level", Upgrade.Better(1), true)
    ctx.addon.Weights.revision = ctx.addon.Weights.revision + 1
    check("upgrade better: a Weights revision change recomputes", Upgrade.Better(1), false)
    ctx.equipped[5] = "|Hitem:3:|h"
    ctx.fire("PLAYER_EQUIPMENT_CHANGED")
    check("upgrade better: an equipment change recomputes", Upgrade.Better(1), true)
end

-- D3: an answer kept before debug was on is reassessed, and logged, on the first Better call after debug on.
do
    local ctx = loadUpgrade()
    local Upgrade = ctx.addon.Upgrade
    check("upgrade debug: first answer while off", Upgrade.Better(1), true)
    ctx.addon.Debug.Set(true)
    check("upgrade debug: the answer after debug on", Upgrade.Better(1), true)
    local log = table.concat(ctx.env.TandemDebug.log, "\n")
    check("upgrade debug: the kept answer is reassessed and logged", log:match("upgrade %S+ slot") ~= nil, true)
end

do
    local ctx = loadUpgrade()
    ctx.bags[0] = { 900 }
    ctx.bagUpdate()
    local from = #ctx.printed
    check("upgrade better: a snapshot item Better asks for is nil", ctx.addon.Upgrade.Better(900), nil)
    ctx.cache[900] = { "Late Plate", nil, 4, 60 }
    check("upgrade better: the snapshot item's info is judged", ctx.addon.Upgrade.OnItemInfo(900), true)
    check("upgrade better: a snapshot item Better asked for prints nothing", #ctx.since(from), 0)
    check("upgrade better: the snapshot item is then true", ctx.addon.Upgrade.Better(900), true)
end

-- Score-only hints (stage 10, unit 5): loadUpgrade, whose ctx.tips are the tooltips.
local loadTipUpgrade = loadUpgrade

do
    local ctx = loadUpgrade()
    ctx.tips[1] = { "Plate Chest", ctx.strength(10) }
    ctx.bagUpdate()
    check("upgrade d6: a higher ilvl with a lower score is no upgrade", ctx.addon.Upgrade.Better(1), false)
    check("upgrade d6: a higher ilvl with a lower score prints nothing", #ctx.loot(1), 0)
end

do
    local ctx = loadTipUpgrade()
    local before = dump(ctx.env.TandemDB)
    ctx.tips[1] = { "Plate Chest", "+40 Strength" }
    check("upgrade d6: an unscanned item is judged by its tooltip's stats", ctx.addon.Upgrade.Better(1), true)
    check("upgrade d6: the read stats are not saved", dump(ctx.env.TandemDB), before)
end

do
    local ctx = loadTipUpgrade()
    local before = dump(ctx.env.TandemDB)
    ctx.tips[3] = { "Leather Vest", "+50 Strength" }
    ctx.tips[4] = { "Robe", "+5 Strength" }
    ctx.tips[1] = { "Plate Chest", "+45 Strength" }
    check("upgrade d6: the worn item's stats are read before judging", ctx.addon.Upgrade.Better(1), false)
    check("upgrade d6: the worn item's read stats are not saved", dump(ctx.env.TandemDB), before)
end

do
    local ctx = loadTipUpgrade()
    local before = dump(ctx.env.TandemDB)
    ctx.tips[1] = nil
    ctx.bagUpdate()
    check("upgrade d6: unreadable stats are nil", ctx.addon.Upgrade.Better(1), nil)
    check("upgrade d6: unreadable stats print nothing", #ctx.loot(1), 0)
    check("upgrade d6: unreadable stats are not saved", dump(ctx.env.TandemDB), before)
    ctx.tips[1] = { "Plate Chest", "+40 Strength" }
    local from = #ctx.printed
    check("upgrade d6: the item's info is judged", ctx.addon.Upgrade.OnItemInfo(1), true)
    check("upgrade d6: readable stats then give the line", ctx.since(from)[1], upgradeLine("Chest", 1, BLUE, 40, 30))
    check("upgrade d6: readable stats then give true", ctx.addon.Upgrade.Better(1), true)
end

do
    local ctx = loadTipUpgrade()
    ctx.tips[1] = { "Plate Chest", "+45 Strength", { "Classes: Rogue", nil, RED } }
    ctx.bagUpdate()
    check("upgrade d7: a red requirement line is no upgrade", ctx.addon.Upgrade.Better(1), false)
    check("upgrade d7: a red requirement line prints nothing", #ctx.loot(1), 0)
    ctx.tips[4] = { "Robe", "+90 Strength", { "Chest", "Cloth", WHITE, WHITE } }
    check("upgrade d7: white lines are no block", ctx.addon.Upgrade.Better(4), true)
end

do
    local ctx = loadTipUpgrade()
    ctx.tips[1] = { "Plate Chest", "+45 Strength", { "Chest", "Plate", WHITE, RED } }
    check("upgrade d7: a red right text (untrained armor) is no upgrade", ctx.addon.Upgrade.Better(1), false)
    ctx.tips[1] = { "Plate Chest", "+45 Strength", { "Chest", "Plate", WHITE, WHITE } }
    check("upgrade d7: the answer is kept until skills change", ctx.addon.Upgrade.Better(1), false)
    ctx.fire("SKILL_LINES_CHANGED")
    check("upgrade d7: SKILL_LINES_CHANGED judges again once the line is white", ctx.addon.Upgrade.Better(1), true)
    ctx.tips[1] = { "Plate Chest", { "Requires Level 50", nil, RED } }
    ctx.fire("PLAYER_LEVEL_UP", 41)
    check("upgrade d7: PLAYER_LEVEL_UP judges again", ctx.addon.Upgrade.Better(1), false)
    check("upgrade d7: SKILL_LINES_CHANGED registered", ctx.frame.registered.SKILL_LINES_CHANGED, true)
end

do
    local ctx = loadTipUpgrade()
    ctx.cache[1] = nil
    ctx.tips[1] = { "Plate Chest" }
    check("upgrade d7: an unloaded tooltip is nil", ctx.addon.StatSearch.Blocked(1), nil)
    check("upgrade d7: an unloaded tooltip is asked for", ctx.requested[1], true)
    ctx.env.C_TooltipInfo = nil
    check("upgrade d7: no tooltip API blocks nothing", ctx.addon.StatSearch.Blocked(1), false)
end

do
    local ctx = loadTipUpgrade()
    local before = dump(ctx.env.TandemDB)
    ctx.cache[950], ctx.items[950] = { "Potion", nil, 1, 5 }, { "", 0, 1 }
    ctx.tips[8], ctx.tips[9], ctx.tips[950] = { "Cloth", "+9 Strength" }, { "Thing", "+9 Strength" }, { "Potion" }
    check("upgrade d6: a potion is no upgrade", ctx.addon.Upgrade.Better(950), false)
    check("upgrade d6: an unusable item is no upgrade", ctx.addon.Upgrade.Better(8), false)
    check("upgrade d6: an item without a slot is no upgrade", ctx.addon.Upgrade.Better(9), false)
    check("upgrade d6: TandemDB is unchanged", dump(ctx.env.TandemDB), before)
end

do
    local ctx = loadTipUpgrade()
    ctx.cache[3] = nil
    ctx.bagUpdate()
    check("upgrade d6: a worn item still loading prints nothing", #ctx.loot(1), 0)
    check("upgrade d6: the loading worn item is asked for", ctx.requested[3], true)
    check("upgrade d6: an unrelated item's info is not judged", ctx.addon.Upgrade.OnItemInfo(77), false)
    ctx.cache[3] = { "Leather Vest", nil, 3, 30 }
    local from = #ctx.printed
    check("upgrade d6: the worn item's info is judged", ctx.addon.Upgrade.OnItemInfo(3), true)
    check("upgrade d6: the waiting bag item then gets its line", ctx.since(from)[1],
        upgradeLine("Chest", 1, BLUE, 45, 30))
    check("upgrade d6: one line", #ctx.since(from), 1)
end

do
    local skills = { { "Swords", 50 }, { "Defense", 100 } }
    local ctx = loadTipUpgrade()
    ctx.env.GetNumSkillLines = function()
        return #skills
    end
    ctx.env.GetSkillLineInfo = function(i)
        return skills[i][1], false, nil, skills[i][2]
    end
    local Upgrade = ctx.addon.Upgrade
    ctx.tips[1] = { "Plate Chest", "+45 Strength", { "Chest", "Plate", WHITE, RED } }
    check("upgrade d7: blocked before the skill change", Upgrade.Better(1), false)
    ctx.fire("SKILL_LINES_CHANGED")
    check("upgrade d7: still blocked after the first skill read", Upgrade.Better(1), false)
    ctx.tips[1] = { "Plate Chest", "+45 Strength", { "Chest", "Plate", WHITE, WHITE } }
    skills[1][2] = 51
    check("upgrade d7: a skill point only does not judge again", Upgrade.OnSkillLines(), false)
    check("upgrade d7: so the kept answer stays", Upgrade.Better(1), false)
    table.insert(skills, { "Plate Mail", 1 })
    check("upgrade d7: a newly learned skill judges again", Upgrade.OnSkillLines(), true)
    check("upgrade d7: so the item is now an upgrade", Upgrade.Better(1), true)
    ctx.env.GetNumSkillLines = nil
    check("upgrade d7: without the skill API every change judges again", Upgrade.OnSkillLines(), true)
end

-- Weights (stage 7, unit 4): built-in weights per class and tree, spec detection, per-character overrides, Score.

-- Loads the addon for "Tom" (ctx.name renames) with opts.talents as the talent API: "old" (name, icon,
-- points), "new" (id, name, description, icon, points) over ctx.points, "spec" (C_SpecializationInfo over ctx.spec),
-- "traits" (a Forever-like C_Traits tree: three posX columns of four nodes, ctx.points on each column's first node,
-- plus a hidden and a position-less node; ctx.walks counts GetConfigInfo calls, ctx.raise makes GetNodeInfo raise)
-- or nil for none. opts.numSpecs adds GetNumSpecializations returning it. opts.db is TandemDB.
-- Returns addon, ctx, env, fire.
local function weightsData(opts)
    opts = opts or {}
    local ctx = { points = { 0, 0, 0 } }
    local env = {
        UnitName = function()
            return ctx.name or "Tom"
        end,
        GetRealmName = function()
            return "Realm"
        end,
        UnitLevel = function()
            return 60
        end,
    }
    if opts.talents == "old" or opts.talents == "new" then
        env.GetNumTalentTabs = function()
            return 3
        end
        env.GetTalentTabInfo = function(i)
            if opts.talents == "old" then
                return "Tree" .. i, "icon", ctx.points[i], "bg"
            end
            return 100 + i, "Tree" .. i, "desc", "icon", ctx.points[i], "bg", 0, true
        end
    elseif opts.talents == "spec" then
        env.C_SpecializationInfo = { GetSpecialization = function()
            return ctx.spec
        end }
    elseif opts.talents == "traits" then
        ctx.walks = 0
        local columns = { { 1020, 1620, 2220, 2820 }, { 5020, 5620, 6220, 6820 }, { 9080, 9680, 10280, 10880 } }
        local nodes = { [900] = { posX = 20000, ranksPurchased = 5, isVisible = false },
            [901] = { ranksPurchased = 5, isVisible = true } }
        local ids = { 900, 901 }
        for tab, xs in ipairs(columns) do
            for i, x in ipairs(xs) do
                local id = tab * 100 + i
                ids[#ids + 1] = id
                nodes[id] = { posX = x, posY = 100 * i, tab = tab, first = i == 1, isVisible = true }
            end
        end
        env.C_ClassTalents = { GetActiveConfigID = function()
            return 19568
        end }
        env.C_Traits = {
            GetConfigInfo = function(config)
                ctx.walks = ctx.walks + 1
                return config == 19568 and { ID = config, type = 4, treeIDs = { 1082 } } or nil
            end,
            GetTreeNodes = function(tree)
                return tree == 1082 and ids or {}
            end,
            GetNodeInfo = function(_, id)
                if ctx.raise then
                    error("secret")
                end
                local n = nodes[id]
                local ranks = n.ranksPurchased or (n.first and ctx.points[n.tab]) or 0
                return { posX = n.posX, posY = n.posY, isVisible = n.isVisible, ranksPurchased = ranks,
                    currentRank = ranks, maxRanks = 5 }
            end,
        }
    end
    if opts.numSpecs then
        env.GetNumSpecializations = function()
            return opts.numSpecs
        end
    end
    local addon, _, e, fire = loadWithDB(opts.db, "enUS", { env = env })
    return addon, ctx, e, fire
end

do
    local W = weightsData().Weights
    local classes, trees, badKeys, badDefault = 0, 0, 0, 0
    local isKey = {}
    for _, key in ipairs(W.KEYS) do
        isKey[key] = true
    end
    for class, specs in pairs(W.DEFAULTS) do
        classes = classes + 1
        trees = trees + #specs
        for _, weights in ipairs(specs) do
            for key, w in pairs(weights) do
                if not isKey[key] or type(w) ~= "number" then
                    badKeys = badKeys + 1
                end
            end
        end
        local d = W.DEFAULT_SPEC[class]
        if not (d and specs[d] and #W.SPECS[class] == 3) then
            badDefault = badDefault + 1
        end
    end
    check("weights: nine classes", classes, 9)
    check("weights: three trees each", trees, 27)
    check("weights: built-ins use only the stored stat keys", badKeys, 0)
    check("weights: each class has a default tree", badDefault, 0)
    check("weights: twenty-one stat keys", #W.KEYS, 21)
end

do
    local W = weightsData().Weights
    check("weights: Score of nil stats is nil", W.Score(nil, "WARRIOR", 1), nil)
    check("weights: Score is the weighted sum", W.Score({ str = 10, sta = 5 }, "WARRIOR", 1), 12.5)
    check("weights: Score ignores unweighted stats", W.Score({ str = 10, sp = 30 }, "WARRIOR", 1), 10)
    check("weights: Score of no stats is 0", W.Score({}, "WARRIOR", 1), 0)
    check("weights: Score for an unknown class is 0", W.Score({ str = 10 }, "MONK", 1), 0)
    check("weights: Score without a spec uses the active one", W.Score({ str = 10, sta = 5 }, "WARRIOR"), 12.5)
    check("weights: a caster item scores below a strength item for a warrior",
        W.Score({ sp = 20, int = 10 }, "WARRIOR", 1) < W.Score({ str = 10 }, "WARRIOR", 1), true)
    check("weights: a caster item scores above a strength item for a mage",
        W.Score({ sp = 20, int = 10 }, "MAGE", 3) > W.Score({ str = 10 }, "MAGE", 3), true)
    check("weights: healing counts for a holy priest", W.Score({ heal = 10 }, "PRIEST", 2), 10)
    check("weights: healing does not count for a shadow priest", W.Score({ heal = 10 }, "PRIEST", 3), 0)
    local e = W.Effective("WARRIOR", 1)
    e.str = 99
    check("weights: Effective returns a copy", W.DEFAULTS.WARRIOR[1].str, 1)
    check("weights: Effective of an unknown spec is empty", next(W.Effective("WARRIOR", 4)), nil)
end

do
    local addon = weightsData()
    local W = addon.Weights
    check("weights: no talent API is not ready", addon.Check.Ready("Talent spec"), false)
    check("weights: no talent API detects nothing", W.DetectSpec(60), nil)
    local spec, auto = W.Active("PRIEST", 60)
    check("weights: no talent API falls back to the class default", spec, 3)
    check("weights: the fallback is auto", auto, true)
    check("weights: a class without built-ins has no active spec", (W.Active("MONK", 60)), nil)
end

for _, style in ipairs({ "old", "new" }) do
    local addon, ctx = weightsData({ talents = style })
    local W = addon.Weights
    check(("weights %s: talent tabs are ready"):format(style), addon.Check.Ready("Talent spec"), true)
    check(("weights %s: nothing spent detects nothing"):format(style), W.DetectSpec(60), nil)
    check(("weights %s: nothing spent falls back to the default"):format(style), (W.Active("WARRIOR", 60)), 1)
    ctx.points = { 5, 0, 31 }
    check(("weights %s: the tree with most points"):format(style), W.DetectSpec(60), 3)
    check(("weights %s: Active follows the talents"):format(style), (W.Active("WARRIOR", 60)), 3)
    check(("weights %s: below level 10 uses the default"):format(style), (W.Active("WARRIOR", 9)), 1)
    ctx.points = { 10, 10, 0 }
    check(("weights %s: a tie picks the first tree"):format(style), W.DetectSpec(60), 1)
end

do
    local addon, ctx = weightsData({ talents = "spec" })
    local W = addon.Weights
    check("weights spec: the specialization API is ready", addon.Check.Ready("Talent spec"), true)
    ctx.spec = 2
    check("weights spec: reads the specialization", W.DetectSpec(60), 2)
    ctx.spec = 5
    check("weights spec: an out-of-range spec falls back", (W.Active("DRUID", 60)), 2)
    ctx.spec = nil
    check("weights spec: no specialization falls back", (W.Active("MAGE", 60)), 3)
end

do
    local addon, ctx = weightsData({ talents = "spec", numSpecs = 1 })
    local W = addon.Weights
    ctx.spec = 1
    check("weights spec d2: a one-spec client detects nothing", W.DetectSpec(60), nil)
    check("weights spec d2: a one-spec client falls back to the default", (W.Active("MAGE", 60)), 3)
end

do
    local addon, ctx = weightsData({ talents = "spec", numSpecs = 3 })
    ctx.spec = 3
    check("weights spec d2: a client with more specs reads the specialization", addon.Weights.DetectSpec(60), 3)
end

do
    local addon, ctx, env, fire = weightsData({ talents = "traits", numSpecs = 1 })
    local W = addon.Weights
    check("weights traits: C_ClassTalents makes the spec ready", addon.Check.Ready("Talent spec"), true)
    env.TandemDebug = { on = true, log = {} }
    check("weights traits: nothing spent detects nothing", W.DetectSpec(60), nil)
    check("weights traits: nothing spent falls back to the default", (W.Active("WARRIOR", 60)), 1)
    check("weights traits: the walk logs its columns", env.TandemDebug.log[1]:match("spec traits .*"),
        "spec traits columns 1020-2820 5020-6820 9080-10880 points 0/0/0 -> false")
    local walks = ctx.walks
    ctx.points = { 0, 28, 0 }
    check("weights traits: a cached walk is not repeated", (W.DetectSpec(60)) == nil and ctx.walks, walks)
    W.OnTalents()
    check("weights traits: points in the middle column detect tree 2", W.DetectSpec(60), 2)
    check("weights traits: Active follows the tree", (W.Active("WARRIOR", 60)), 2)
    check("weights traits: hidden and position-less nodes are skipped", env.TandemDebug.log[2]:match("points .*"),
        "points 0/28/0 -> 2")
    ctx.points = { 10, 10, 0 }
    fire("TRAIT_CONFIG_UPDATED")
    check("weights traits: a talent event logs its name", env.TandemDebug.log[3]:match("spec event .*"),
        "spec event TRAIT_CONFIG_UPDATED")
    check("weights traits: a tie picks the first tree", W.DetectSpec(60), 1)
    ctx.points = { 0, 0, 31 }
    ctx.raise = true
    fire("PLAYER_TALENT_UPDATE")
    walks = ctx.walks
    check("weights traits: a failed walk keeps the last tab", W.DetectSpec(60), 1)
    check("weights traits: the failure is logged", env.TandemDebug.log[#env.TandemDebug.log]:match("spec traits .*"),
        "spec traits failed: no node info")
    check("weights traits: a failed walk is not retried", W.DetectSpec(60) == 1 and ctx.walks, walks + 1)
    ctx.raise = false
    fire("PLAYER_REGEN_ENABLED")
    check("weights traits: combat end walks again", W.DetectSpec(60), 3)
    ctx.points = { 31, 0, 0 }
    fire("CHARACTER_POINTS_CHANGED")
    check("weights traits: CHARACTER_POINTS_CHANGED walks again", W.DetectSpec(60), 1)
    ctx.points = { 0, 31, 0 }
    fire("PLAYER_LEVEL_UP", 61)
    check("weights traits: a level up walks again", W.DetectSpec(60), 2)
end

do
    local addon, ctx = weightsData({ talents = "traits" })
    ctx.raise = true
    check("weights traits: a failed walk with nothing cached detects nothing", addon.Weights.DetectSpec(60), nil)
end

do
    local addon, _, env = weightsData({ talents = "old" })
    local W = addon.Weights
    check("weights: a db without weights reads the built-ins", W.Effective("WARRIOR", 1).str, 1)
    check("weights: set an override", W.SetOverride("str", 2, "WARRIOR", 60), true)
    check("weights: the weights table is created lazily", type(env.TandemDB.weights), "table")
    check("weights: the override is saved per character and spec",
        env.TandemDB.weights["Tom"].overrides[1].str, 2)
    check("weights: Effective applies the override", W.Effective("WARRIOR", 1).str, 2)
    check("weights: Score uses the override", W.Score({ str = 10 }, "WARRIOR", 1), 20)
    check("weights: an override does not touch the built-ins", W.DEFAULTS.WARRIOR[1].str, 1)
    check("weights: 0 is a valid override", W.SetOverride("sta", 0, "WARRIOR", 60), true)
    check("weights: a 0 override ignores the stat", W.Score({ sta = 10 }, "WARRIOR", 1), 0)
    check("weights: an override may add a stat",
        W.SetOverride("sp", 0.5, "WARRIOR", 60) and W.Score({ sp = 10 }, "WARRIOR", 1), 5)
    check("weights: an unknown stat is refused", W.SetOverride("fire", 1, "WARRIOR", 60), false)
    check("weights: a non-number is refused", W.SetOverride("str", "2", "WARRIOR", 60), false)
    check("weights: NaN is refused", W.SetOverride("str", 0 / 0, "WARRIOR", 60), false)
    check("weights: a class without built-ins is refused", W.SetOverride("str", 1, "MONK", 60), false)

    check("weights: set spec 2", W.SetSpec(2), true)
    local spec, auto = W.Active("WARRIOR", 60)
    check("weights: a chosen spec is active", spec, 2)
    check("weights: a chosen spec is not auto", auto, false)
    check("weights: the other spec's overrides do not apply", W.Effective("WARRIOR", 2).str, 1)
    check("weights: set an override on spec 2", W.SetOverride("agi", 3, "WARRIOR", 60), true)
    check("weights: reset drops the active spec's overrides", W.Reset("WARRIOR", 60), true)
    check("weights: reset spec 2 restores its built-ins", W.Effective("WARRIOR", 2).agi, 0.7)
    check("weights: reset keeps the other spec's overrides", W.Effective("WARRIOR", 1).str, 2)
    check("weights: spec 4 is refused", W.SetSpec(4), false)
    check("weights: spec 1.5 is refused", W.SetSpec(1.5), false)
    check("weights: a refused spec keeps the choice", (W.Active("WARRIOR", 60)), 2)
    check("weights: set spec auto", W.SetSpec("auto"), true)
    spec, auto = W.Active("WARRIOR", 60)
    check("weights: auto returns to the detected or default spec", spec, 1)
    check("weights: auto is auto", auto, true)
    check("weights: auto clears the saved spec", env.TandemDB.weights["Tom"].spec, nil)
end

do
    local addon, ctx, env = weightsData()
    local W = addon.Weights
    env.TandemDB.weights = { ["Tom"] = "bad", ["Ann"] = { spec = 7, overrides = {
        [1] = { str = "x", fire = 3, agi = 2 }, [3] = "bad" } } }
    check("weights: a garbled entry reads as none", W.Effective("WARRIOR", 1).str, 1)
    check("weights: a garbled entry is replaced on write",
        W.SetSpec(3) and env.TandemDB.weights["Tom"].spec, 3)
    ctx.name = "Ann"
    check("weights: an invalid saved spec is auto", select(2, W.Active("WARRIOR", 60)), true)
    local e = W.Effective("WARRIOR", 1)
    check("weights: a non-number override is skipped", e.str, 1)
    check("weights: an unknown key override is skipped", e.fire, nil)
    check("weights: a valid override beside bad ones applies", e.agi, 2)
    check("weights: a non-table spec override is skipped", W.Effective("WARRIOR", 3).sta, 1)
    check("weights: an override replaces a non-table spec entry",
        W.SetSpec(3) and W.SetOverride("sta", 2, "WARRIOR", 60) and W.Effective("WARRIOR", 3).sta, 2)
    ctx.name = ""
    check("weights: an unknown character cannot save", W.SetSpec(1), false)
    check("weights: an unknown character reads the built-ins", W.Effective("WARRIOR", 3).sta, 1)
end

do
    local addon, _, env = weightsData({ db = { schemaVersion = 99, items = {} } })
    local W = addon.Weights
    check("weights: a newer db is read-only", addon.Store.readOnly, true)
    check("weights: read-only refuses a spec", W.SetSpec(2), false)
    check("weights: read-only refuses an override", W.SetOverride("str", 2, "WARRIOR", 60), false)
    check("weights: read-only refuses a reset", W.Reset("WARRIOR", 60), false)
    check("weights: read-only leaves the db alone", env.TandemDB.weights, nil)
end

do
    local addon, printed = loadWithDB(nil, "enUS", { env = checkAPIs() })
    local byName = runCheck(addon, printed)
    check("check: talent spec lists its alternatives", byName["Talent spec"],
        "Talent spec: ok (GetTalentTabInfo missing, C_ClassTalents.GetActiveConfigID missing, "
            .. "C_SpecializationInfo.GetSpecialization ok, GetSpecialization missing)")
    local zh, zhPrinted = loadWithDB(nil, "zhTW")
    local out = run(zh, zhPrinted, "check")
    check("zhTW check: talent spec line", lineFor(out, "天賦專精"):match("^天賦專精："), "天賦專精：")
    check("zhTW check: trainer record line", lineFor(out, "訓練師紀錄"), "訓練師紀錄：缺少（GetNumTrainerServices 缺少, "
        .. "GetTrainerServiceInfo 缺少, GetTrainerServiceLevelReq 缺少, C_TooltipInfo.GetTrainerService 缺少）")
    check("zhTW check: action bar borders line", lineFor(out, "快捷列邊框"), "快捷列邊框：缺少（GetActionInfo 缺少, GetSpellInfo 缺少, "
        .. "C_Spell.GetSpellInfo 缺少, IsSpellKnown 缺少, IsPlayerSpell 缺少, ActionButton1 缺少）")
end

-- Upgrade borders and the loot/bag probes in /tandem check (stage 10, unit 4).

local PROBES = {
    "LootButton1", "LootFrame.ScrollBox", "LootFrame_Update", "ContainerFrame1Item1.IconBorder",
    "ContainerFrame1Item1.NewItemTexture", "ContainerFrame1Item1.UpgradeIcon", "Enum.EditModeSystem.ChatFrame",
    "MainStatusTrackingBarContainer", "BagsBar", "Enum.EditModeSystem.MicroMenu", "Enum.EditModeSystem.Minimap",
    "Enum.EditModeSystem.AuraFrame", "Enum.EditModeActionBarSetting.HideBarArt", "MainActionBar.EndCaps",
    "MainMenuBar.EndCaps", "MainMenuBarArtFrame.LeftEndCap", "MainMenuBarLeftEndCap",
    "Enum.EditModeSystem.ObjectiveTracker", "Enum.EditModeUnitFrameSystemIndices.Party",
    "Enum.EditModeUnitFrameSystemIndices.Raid",
}

do
    local addon = loadWithDB(nil, "enUS", { env = checkAPIs() })
    check("upgrade borders: ready with the classic bag button", addon.Check.Ready("Upgrade borders"), true)
    local env = checkAPIs()
    env.ContainerFrame1Item1 = nil
    env.ContainerFrameCombinedBags = {}
    addon = loadWithDB(nil, "enUS", { env = env })
    check("upgrade borders: ready with only the combined bags", addon.Check.Ready("Upgrade borders"), true)
    env = checkAPIs()
    env.ContainerFrame1Item1 = nil
    addon = loadWithDB(nil, "enUS", { env = env })
    check("upgrade borders: not ready without a bag button", addon.Check.Ready("Upgrade borders"), false)
    check("upgrade borders: the alert alone stays ready", addon.Check.Ready("Upgrade alert"), true)
end

do
    local addon, printed = loadWithDB(nil)
    local out = run(addon, printed, "check")
    local n = 1 + #addon.Check.FEATURES
    check("check: upgrade borders line", lineFor(out, "Upgrade borders"),
        "Upgrade borders: missing (C_Container.GetContainerNumSlots missing, "
        .. "GetContainerNumSlots missing, C_Container.GetContainerItemID missing, GetContainerItemID missing, "
        .. "GetInventoryItemLink missing, ContainerFrame1Item1 missing, ContainerFrameCombinedBags missing)")
    for i, path in ipairs(PROBES) do
        check(("probe: %s missing"):format(path), out[n + i], ("Probe: %s missing"):format(path))
    end
    check("probe: nothing after the probes", out[n + #PROBES + 1], nil)

    local fn = function() end
    local explode = setmetatable({}, { __index = function() error("no such key") end })
    addon, printed = loadWithDB(nil, "enUS", { env = {
        LootButton1 = {}, LootFrame = { ScrollBox = {} }, LootFrame_Update = fn,
        ContainerFrame1Item1 = { IconBorder = {}, NewItemTexture = {}, UpgradeIcon = {} },
        Enum = { EditModeSystem = { ChatFrame = 2, MicroMenu = 10, Minimap = 11, AuraFrame = 12,
            ObjectiveTracker = 13 },
            EditModeActionBarSetting = { HideBarArt = 6 }, EditModeUnitFrameSystemIndices = { Party = 4, Raid = 5 } },
        MainStatusTrackingBarContainer = {}, BagsBar = {},
        MainActionBar = { EndCaps = {} }, MainMenuBar = { EndCaps = {} },
        MainMenuBarArtFrame = { LeftEndCap = {} }, MainMenuBarLeftEndCap = {},
    } })
    out = run(addon, printed, "check")
    for i, path in ipairs(PROBES) do
        check(("probe: %s present"):format(path), out[n + i], ("Probe: %s present"):format(path))
    end
    check("probe: a present button does not ready the feature", addon.Check.Ready("Upgrade borders"), false)

    addon, printed = loadWithDB(nil, "enUS", { env = { ContainerFrame1Item1 = explode } })
    out = run(addon, printed, "check")
    check("probe: a raising lookup is missing", out[n + 4], "Probe: ContainerFrame1Item1.IconBorder missing")
    check("check: Has never raises", addon.Check.Has("ContainerFrame1Item1.UpgradeIcon"), false)

    local zh, zhPrinted = loadWithDB(nil, "zhTW")
    out = run(zh, zhPrinted, "check")
    check("zhTW check: upgrade borders line", lineFor(out, "升級邊框"):match("^(升級邊框)："), "升級邊框")
    check("zhTW check: probe line", out[n + 1], "探測：LootButton1 缺少")
    zh, zhPrinted = loadWithDB(nil, "zhTW", { env = { LootButton1 = {} } })
    check("zhTW check: present probe", run(zh, zhPrinted, "check")[n + 1], "探測：LootButton1 存在")
end

-- Layout, XP bar and bag button gates in /tandem check (stage 12, unit 1).

do
    local addon, printed = loadWithDB(nil, "enUS", { env = checkAPIs() })
    local byName = runCheck(addon, printed)
    check("check: layout line", byName["Layout"], "Layout: ok (C_EditMode.GetLayouts ok, C_EditMode.SaveLayouts ok, "
        .. "C_EditMode.SetActiveLayout ok, EditModeManagerFrame ok, "
        .. "EditModePresetLayoutManager.GetCopyOfPresetLayouts ok, "
        .. "MainActionBar ok, MainMenuBar missing)")
    check("check: xp bar line", byName["XP bar"], "XP bar: ok (UnitXP ok, UnitXPMax ok)")
    check("check: bag button line", byName["Bag button"],
        "Bag button: ok (C_Container.GetContainerNumFreeSlots ok, GetContainerNumFreeSlots missing, "
        .. "MainMenuBarBackpackButton ok, InCombatLockdown ok, SecureActionButton_OnClick missing, "
        .. "SecureActionButtonMixin ok)")

    local fn = function() end
    local env = checkAPIs()
    env.MainActionBar, env.MainMenuBar = nil, {}
    env.C_Container = { GetContainerNumSlots = fn, GetContainerItemID = fn }
    env.GetContainerNumFreeSlots = fn
    addon = loadWithDB(nil, "enUS", { env = env })
    check("layout: ready with the classic MainMenuBar", addon.Check.Ready("Layout"), true)
    check("bag button: ready with the global free-slot API", addon.Check.Ready("Bag button"), true)

    for _, case in ipairs({
        { "Layout", "C_EditMode" }, { "Layout", "EditModeManagerFrame" }, { "Layout", "MainActionBar" },
        { "Layout", "EditModePresetLayoutManager" },
        { "XP bar", "UnitXPMax" }, { "Bag button", "MainMenuBarBackpackButton" },
        { "Bag button", "SecureActionButtonMixin" },
    }) do
        env = checkAPIs()
        env[case[2]] = nil
        addon = loadWithDB(nil, "enUS", { env = env })
        check(("%s: not ready without %s"):format(case[1], case[2]), addon.Check.Ready(case[1]), false)
    end

    local zh, zhPrinted = loadWithDB(nil, "zhTW", { env = checkAPIs() })
    local out = run(zh, zhPrinted, "check")
    check("zhTW check: layout line", lineFor(out, "介面配置"):match("^(.-)：可用"), "介面配置")
    check("zhTW check: xp bar line", lineFor(out, "經驗條"), "經驗條：可用（UnitXP 可用, UnitXPMax 可用）")
    check("zhTW check: bag button line", lineFor(out, "背包按鈕"):match("^(.-)：可用"), "背包按鈕")
end

-- /tandem weights (stage 7, unit 6): show, spec, set and reset.

-- Loads the addon as a level 60 Tom warrior with no talent API; ctx.class, ctx.className, ctx.level,
-- ctx.combat and ctx.name change the player. Returns ctx with ctx.run(msg) -> printed lines.
local function loadWeights(locale, db)
    local ctx = { class = "WARRIOR", className = "Warrior", level = 60, name = "Tom" }
    local addon, printed, env = loadWithDB(db, locale or "enUS", { env = {
        UnitClass = function()
            return ctx.className, ctx.class
        end,
        UnitLevel = function()
            return ctx.level
        end,
        UnitName = function()
            return ctx.name
        end,
        GetRealmName = function()
            return "Realm"
        end,
        InCombatLockdown = function()
            return ctx.combat == true
        end,
    } })
    ctx.addon, ctx.env = addon, env
    function ctx.run(msg)
        return run(addon, printed, msg)
    end
    return ctx
end

local ARMS = "str 1, agi 0.6, sta 0.5, armor 0.01, dps 3, ap 0.5, hit 10, crit 10"

do
    local ctx = loadWeights()
    local out = ctx.run("weights")
    check("weights: shows the active tree", out[1], "Tandem: Arms Warrior weights, tree 1 (auto)")
    check("weights: lists the weights in stat key order", out[2], ARMS)
    check("weights: no own weight, no legend", #out, 2)
    check("weights: the command writes nothing", ctx.env.TandemDB.weights["Tom"], nil)

    out = ctx.run("weights spec 2")
    check("weights spec 2: confirms", out[1], "Tandem: weights use tree 2")
    check("weights spec 2: shows the chosen tree", out[2], "Tandem: Fury Warrior weights, tree 2 (manual)")
    check("weights spec 2: saves the spec", ctx.env.TandemDB.weights["Tom"].spec, 2)

    out = ctx.run("weights set hit 20")
    check("weights set: confirms", out[1], "Tandem: hit weight set to 20")
    check("weights set: marks the own weight", out[3],
        "str 1, agi 0.7, sta 0.5, armor 0.01, dps 3, ap 0.5, hit 20*, crit 11")
    check("weights set: prints the legend", out[4], "  * your own weight; /tandem weights reset drops them")
    check("weights set: saves on the active tree", ctx.env.TandemDB.weights["Tom"].overrides[2].hit, 20)
    out = ctx.run("weights set sta 0")
    check("weights set 0: shows the ignored stat", out[3]:match("sta [^,]*"), "sta 0*")
    out = ctx.run("weights set sp 0.25")
    check("weights set: a stat without a built-in is added", out[3]:match("sp [^,]*"), "sp 0.25*")
    check("weights set: a negative number", ctx.run("weights set spi -1")[1], "Tandem: spi weight set to -1")
    check("weights set: a leading point", ctx.run("weights set int .5")[1], "Tandem: int weight set to 0.5")

    out = ctx.run("weights reset")
    check("weights reset: confirms", out[1], "Tandem: own weights for tree 2 dropped")
    check("weights reset: shows the built-ins", out[3],
        "str 1, agi 0.7, sta 0.5, armor 0.01, dps 3, ap 0.5, hit 12, crit 11")
    check("weights reset: no legend", #out, 3)

    out = ctx.run("weights spec auto")
    check("weights spec auto: confirms", out[1], "Tandem: weights follow your talents")
    check("weights spec auto: back to the default tree", out[2], "Tandem: Arms Warrior weights, tree 1 (auto)")
    check("weights spec auto: clears the saved spec", ctx.env.TandemDB.weights["Tom"].spec, nil)
    check("weights: SPECS names the trees", ctx.addon.Weights.SPECS.WARRIOR[1], "Arms")

    local before = ctx.run("weights")
    for _, msg in ipairs({ "weights spec", "weights spec 0", "weights spec 4", "weights spec x", "weights spec 1 2",
                           "weights set", "weights set str", "weights set str x", "weights set str 1 2",
                           "weights set str 1e3", "weights set str 0x10", "weights reset now", "weights dance" }) do
        out = ctx.run(msg)
        check(("%q prints the weights usage"):format(msg), out[1] .. "|" .. #out,
            "Tandem: usage /tandem weights [spec <1|2|3|auto> | set <stat> <number> | reset]|1")
    end
    out = ctx.run("weights set fire 2")
    check("weights set: an unknown stat is named", out[1], "Tandem: unknown stat fire; use one of: "
        .. table.concat(ctx.addon.Store.STAT_KEYS, " "))
    check("weights set: an unknown stat prints one line", #out, 1)
    check("weights: refusals change nothing", table.concat(ctx.run("weights"), "|"), table.concat(before, "|"))

    ctx.combat = true
    for _, msg in ipairs({ "weights", "weights spec 2", "weights set str 2", "weights reset", "weights x" }) do
        out = ctx.run(msg)
        check(("%q refuses in combat"):format(msg), out[1] .. "|" .. #out, "Tandem: not available in combat|1")
    end
    check("weights in combat: nothing saved", ctx.env.TandemDB.weights["Tom"].spec, nil)
    ctx.combat = false

    ctx.class, ctx.className = "MONK", "Monk"
    check("weights: a class without built-ins", ctx.run("weights")[1], "Tandem: no built-in weights for Monk")
    ctx.class = nil
    check("weights: an unknown class", ctx.run("weights spec 2")[1],
        "Tandem: your class or level is not known yet; try again in a moment")
    ctx.class, ctx.className, ctx.name = "MAGE", "Mage", ""
    out = ctx.run("weights spec 1")
    check("weights: an unknown character cannot save", out[1] .. "|" .. #out,
        "Tandem: weights cannot be saved: recording is off or your character is not known yet|1")
    check("weights: an unknown character still sees the built-ins", ctx.run("weights")[1],
        "Tandem: Frost Mage weights, tree 3 (auto)")
end

do
    local ctx = loadWeights("enUS", { schemaVersion = 99 })
    check("weights on a newer db: set is refused", ctx.run("weights set str 2")[1],
        "Tandem: weights cannot be saved: recording is off or your character is not known yet")
    check("weights on a newer db: the db is untouched", ctx.env.TandemDB.weights, nil)
end

do
    local ctx = loadWeights("zhTW")
    local out = ctx.run("weights set str 2")
    check("zhTW weights set line", out[1], "Tandem：str 的權重設為 2")
    check("zhTW weights header", out[2], "Tandem：武器Warrior的屬性權重，第 1 系（自動）")
    check("zhTW weights legend", out[4], "  * 你自訂的權重；/tandem weights reset 可刪除")
    check("zhTW weights usage", ctx.run("weights x")[1],
        "Tandem：用法 /tandem weights [spec <1|2|3|auto> | set <屬性> <數字> | reset]")
end

-- SpellRanks: red/yellow state per action slot from spellbook ranks and trainer data.

local RANKED = {
    [116] = { "Frostbolt", 1 }, [205] = { "Frostbolt", 2 }, [837] = { "Frostbolt", 3 },
    [133] = { "Fireball", 1 }, [143] = { "Fireball", 2 },
    [1459] = { "Arcane Intellect" }, [2139] = { "Counterspell" },
}

-- Loads the addon as a mage with ctx.known[spellID] learned (all in the spellbook), ctx.bar[slot] = { kind, id }
-- for GetActionInfo and ctx.level. opts.book: "modern" (C_SpellBook, default), "legacy" (GetNumSpellTabs) or "none";
-- opts.legacySpell uses GetSpellInfo/GetSpellSubtext instead of C_Spell; opts.widgets goes to loadAddon,
-- opts.env adds globals. ctx.env and ctx.fire are loadAddon's.
local function loadSpellRanks(opts)
    opts = opts or {}
    local ctx = { known = {}, bar = {}, level = 60 }
    local function book()
        local ranked = {}
        for id in pairs(RANKED) do
            ranked[#ranked + 1] = id
        end
        table.sort(ranked)
        local learned = {}
        for _, id in ipairs(ranked) do
            if ctx.known[id] then
                learned[#learned + 1] = id
            end
        end
        return learned
    end
    local function subtext(id)
        local s = RANKED[id]
        return s and (s[2] and ("Rank " .. s[2]) or "") or nil
    end
    local env = {
        UnitClass = function()
            return "Mage", "MAGE"
        end,
        UnitLevel = function()
            return ctx.level
        end,
        GetActionInfo = function(slot)
            local a = ctx.bar[slot]
            if a then
                return a[1], a[2]
            end
        end,
        IsSpellKnown = function(id)
            return ctx.known[id] == true
        end,
    }
    if opts.legacySpell then
        env.GetSpellInfo = function(id)
            return RANKED[id] and RANKED[id][1]
        end
        env.GetSpellSubtext = subtext
    else
        env.C_Spell = {
            GetSpellInfo = function(id)
                return RANKED[id] and { name = RANKED[id][1] }
            end,
            GetSpellSubtext = subtext,
        }
    end
    if (opts.book or "modern") == "modern" then
        env.Enum = { SpellBookSpellBank = { Player = 0 }, SpellBookItemType = { Spell = 1, FutureSpell = 2 } }
        env.C_SpellBook = {
            GetNumSpellBookSkillLines = function()
                return 2
            end,
            GetSpellBookSkillLineInfo = function(line)
                return line == 1 and { itemIndexOffset = 0, numSpellBookItems = 0 }
                    or { itemIndexOffset = 0, numSpellBookItems = #book() + 1 }
            end,
            GetSpellBookItemInfo = function(index)
                local id = book()[index]
                if id then
                    return { itemType = 1, spellID = id }
                end
                return { itemType = 2, spellID = 837 }
            end,
        }
    elseif opts.book == "legacy" then
        env.BOOKTYPE_SPELL = "spell"
        env.GetNumSpellTabs = function()
            return 1
        end
        env.GetSpellTabInfo = function()
            return "General", "icon", 0, #book() + 1
        end
        env.GetSpellBookItemInfo = function(index, bank)
            local id = book()[index]
            if bank ~= "spell" then
                return nil
            end
            if id then
                return "SPELL", id
            end
            return "FUTURESPELL", 837
        end
    end
    for k, v in pairs(opts.env or {}) do
        env[k] = v
    end
    local addon, _, fullEnv, fire = loadWithDB(nil, "enUS",
        { env = env, widgets = opts.widgets })
    ctx.addon, ctx.Store, ctx.env, ctx.fire = addon, addon.Store, fullEnv, fire
    function ctx.state(slot)
        addon.SpellRanks.Invalidate()
        return tostring(addon.SpellRanks.State(slot))
    end
    return ctx
end

do
    local ctx = loadSpellRanks()
    ctx.known[116], ctx.known[205] = true, true
    ctx.bar[1], ctx.bar[2] = { "spell", 116 }, { "spell", 205 }
    check("spell ranks: a lower rank with a higher one known is red", ctx.state(1), "red")
    check("spell ranks: the highest known rank without trainer data is none", ctx.state(2), "nil")
    ctx.Store.SetTrainerSpell("MAGE", 837, 14, 3)
    ctx.level = 14
    check("spell ranks: the next rank trainable at the player's level is yellow", ctx.state(2), "yellow")
    ctx.level = 13
    check("spell ranks: the next rank above the player's level is none", ctx.state(2), "nil")
    ctx.level = 14
    check("spell ranks: red wins over yellow", ctx.state(1), "red")
    ctx.known[837] = true
    check("spell ranks: a learned next rank is not yellow", ctx.state(2), "red")
    ctx.bar[3] = { "spell", 837 }
    check("spell ranks: the highest rank learned is none", ctx.state(3), "nil")
    ctx.bar[4], ctx.bar[5], ctx.bar[6] = { "macro", 1 }, { "item", 2589 }, nil
    check("spell ranks: a macro is none", ctx.state(4), "nil")
    check("spell ranks: an item is none", ctx.state(5), "nil")
    check("spell ranks: an empty slot is none", ctx.state(6), "nil")
    ctx.bar[7] = { "spell", "21CB4" }
    check("spell ranks: a non-numeric id is none", ctx.state(7), "nil")
    ctx.bar[8] = { "spell", secret() }
    check("spell ranks: a secret id is none", ctx.state(8), "nil")
    ctx.known[1459] = true
    ctx.bar[9] = { "spell", 1459 }
    check("spell ranks: a rankless spell without a trainer next rank is none", ctx.state(9), "nil")
    ctx.known[133] = true
    ctx.Store.SetTrainerSpell("MAGE", 143, 6)
    ctx.bar[10] = { "spell", 133 }
    check("spell ranks: a trainer spell without a recorded rank uses its subtext", ctx.state(10), "yellow")
end

do
    local ctx = loadSpellRanks()
    ctx.known[116] = true
    ctx.bar[1] = { "spell", 116 }
    ctx.addon.SpellRanks.Invalidate()
    check("spell ranks: state is cached until invalidated", tostring(ctx.addon.SpellRanks.State(1)), "nil")
    ctx.known[205] = true
    check("spell ranks: the cache keeps the old ranks", tostring(ctx.addon.SpellRanks.State(1)), "nil")
    ctx.addon.SpellRanks.Invalidate()
    check("spell ranks: invalidating reads the new ranks", tostring(ctx.addon.SpellRanks.State(1)), "red")
end

do
    local ctx = loadSpellRanks()
    ctx.Store.SetTrainerSpell("WARRIOR", 205, 8, 2)
    ctx.known[116] = true
    ctx.bar[1] = { "spell", 116 }
    check("spell ranks: another class's trainer data is none", ctx.state(1), "nil")
end

do
    local ctx = loadSpellRanks({ book = "legacy", legacySpell = true })
    ctx.known[116], ctx.known[205] = true, true
    ctx.bar[1] = { "spell", 116 }
    check("spell ranks: the legacy spellbook and spell API make red", ctx.state(1), "red")
    ctx.Store.SetTrainerSpell("MAGE", 837, 14, 3)
    ctx.bar[2] = { "spell", 205 }
    check("spell ranks: the legacy spellbook makes yellow", ctx.state(2), "yellow")
end

do
    local ctx = loadSpellRanks({ book = "none" })
    ctx.known[116], ctx.known[205] = true, true
    ctx.Store.SetTrainerSpell("MAGE", 837, 14, 3)
    ctx.bar[1], ctx.bar[2] = { "spell", 116 }, { "spell", 205 }
    local ok, got = pcall(ctx.state, 1)
    check("spell ranks: no spellbook API is none without errors", tostring(ok) .. " " .. got, "true nil")
    ok, got = pcall(ctx.state, 2)
    check("spell ranks: no spellbook API is never yellow", tostring(ok) .. " " .. got, "true nil")
end

do
    local ctx = loadSpellRanks({ env = { UnitClass = function()
            return "Mage", secret()
        end, issecretvalue = function(v)
            return getmetatable(v) == SECRET_MT
        end } })
    ctx.Store.SetTrainerSpell("MAGE", 205, 8, 2)
    ctx.known[116] = true
    ctx.bar[1] = { "spell", 116 }
    local ok, got = pcall(ctx.state, 1)
    check("spell ranks: a secret class token is none without errors", tostring(ok) .. " " .. tostring(got), "true nil")
end

-- ActionBorders: red/yellow borders on fake default action buttons from SpellRanks state (stage 8, unit 5).

function WIDGET.SetVertexColor(w, r, g, b) w.color = { r, g, b } end
function WIDGET.SetBlendMode(w, mode) w.blend = mode end

-- Loads loadSpellRanks with fake buttons: ActionButton1-12 (button.action = i), MultiBarBottomLeftButton1-12 (slot
-- from ActionButton_GetPagedID, 60 + i) and MultiBarRightButton1-12 (slot from button:GetPagedID(), 24 + i).
-- opts.multi5 adds MultiBar5Button1-12 (slot 72 + i); opts.noAPI drops GetActionInfo; opts.timer adds a C_Timer
-- whose After calls wait in ctx.timers until ctx.nextFrame() runs them; ctx.combat drives InCombatLockdown.
-- ctx.border(name) returns "red", "yellow", "hidden" or "none" for a button; ctx.refreshes counts Refresh runs.
local function loadBorders(opts)
    opts = opts or {}
    local ui = { widgets = {} }
    local ctx
    local buttons = {}
    local env = {
        InCombatLockdown = function()
            return ctx.combat
        end,
        ActionButton_GetPagedID = function(button)
            return button.paged
        end,
    }
    local function add(name, fill)
        for i = 1, 12 do
            local b = newWidget(ui, "CheckButton", name .. i)
            fill(b, i)
            buttons[name .. i] = b
            env[name .. i] = b
        end
    end
    add("ActionButton", function(b, i) b.action = i end)
    add("MultiBarBottomLeftButton", function(b, i) b.paged = 60 + i end)
    add("MultiBarRightButton", function(b, i)
        b.GetPagedID = function()
            return 24 + i
        end
    end)
    if opts.multi5 then
        add("MultiBar5Button", function(b, i) b.action = 72 + i end)
    end
    local timers = {}
    if opts.timer then
        env.C_Timer = { After = function(_, fn)
            timers[#timers + 1] = fn
        end }
    end
    local spellOpts = { env = env, widgets = function(kind, name, parent, template)
        return newWidget(ui, kind, name, parent, template)
    end }
    ctx = loadSpellRanks(spellOpts)
    if opts.noAPI then
        ctx.env.GetActionInfo = nil
    end
    ctx.buttons, ctx.ui, ctx.timers, ctx.refreshes = buttons, ui, timers, 0
    local refresh = ctx.addon.ActionBorders.Refresh
    ctx.addon.ActionBorders.Refresh = function()
        ctx.refreshes = ctx.refreshes + 1
        refresh()
    end
    function ctx.nextFrame()
        local due = {}
        for i = #timers, 1, -1 do
            due[i], timers[i] = timers[i], nil
        end
        for _, fn in ipairs(due) do
            fn()
        end
    end
    function ctx.border(name)
        local border = buttons[name].tandemBorder
        if not border then
            return "none"
        elseif not border.shown then
            return "hidden"
        end
        local c = border.texture.color
        return (c[1] == 1 and c[2] == 0.15 and c[3] == 0.15 and "red")
            or (c[1] == 1 and c[2] == 0.82 and c[3] == 0 and "yellow") or "other"
    end
    return ctx
end

do
    local ctx = loadBorders()
    ctx.known[116], ctx.known[205] = true, true
    ctx.Store.SetTrainerSpell("MAGE", 837, 14, 3)
    ctx.level = 14
    ctx.bar[1], ctx.bar[2], ctx.bar[3] = { "spell", 116 }, { "spell", 205 }, { "macro", 1 }
    ctx.bar[61], ctx.bar[25] = { "spell", 116 }, { "spell", 205 }
    ctx.fire("PLAYER_LOGIN")
    check("borders: a red slot gets a red border", ctx.border("ActionButton1"), "red")
    check("borders: a yellow slot gets a yellow border", ctx.border("ActionButton2"), "yellow")
    check("borders: a macro slot gets no border frame", ctx.border("ActionButton3"), "none")
    check("borders: ActionButton_GetPagedID gives the slot", ctx.border("MultiBarBottomLeftButton1"), "red")
    check("borders: button:GetPagedID gives the slot", ctx.border("MultiBarRightButton1"), "yellow")
    local border = ctx.buttons.ActionButton1.tandemBorder
    check("borders: the border is a child of the button", border.parent, ctx.buttons.ActionButton1)
    check("borders: the border uses the action button glow", border.texture.texture,
        "Interface\\Buttons\\UI-ActionButton-Border")
    check("borders: the glow is additive", border.texture.blend, "ADD")
    check("borders: the button's action is unchanged", ctx.buttons.ActionButton1.action, 1)

    ctx.bar[1] = { "spell", 837 }
    ctx.known[837] = true
    ctx.fire("ACTIONBAR_SLOT_CHANGED", 1)
    check("borders: a slot change to the top rank hides the border", ctx.border("ActionButton1"), "hidden")
    check("borders: a slot change refreshes the others", ctx.border("ActionButton2"), "red")
    local frames = #ctx.ui.widgets
    ctx.fire("SPELLS_CHANGED")
    check("borders: a refresh reuses the border frames", #ctx.ui.widgets, frames)

    ctx.combat = true
    ctx.bar[3] = { "spell", 116 }
    ctx.fire("ACTIONBAR_SLOT_CHANGED", 3)
    check("borders: in combat a new red slot stays bare", ctx.border("ActionButton3"), "none")
    check("borders: in combat a border stays as it is", ctx.border("ActionButton2"), "red")
    ctx.combat = false
    ctx.fire("PLAYER_REGEN_ENABLED")
    check("borders: combat end refreshes the borders", ctx.border("ActionButton3"), "red")

    ctx.known[837] = nil
    ctx.level = 20
    ctx.fire("PLAYER_LEVEL_UP", 20)
    check("borders: a level up refreshes the borders", ctx.border("ActionButton2"), "yellow")
end

do
    local ctx = loadBorders({ noAPI = true })
    ctx.known[116], ctx.known[205] = true, true
    ctx.bar[1] = { "spell", 116 }
    local ok = pcall(ctx.fire, "PLAYER_LOGIN")
    check("borders: missing API raises nothing", ok, true)
    check("borders: missing API leaves buttons untouched", ctx.border("ActionButton1"), "none")
    check("borders: missing API makes no frames", #ctx.ui.widgets, 53)
end

do
    local ctx = loadBorders()
    ctx.env.ActionButton1 = nil
    ctx.known[116], ctx.known[205] = true, true
    ctx.bar[2] = { "spell", 116 }
    ctx.fire("PLAYER_ENTERING_WORLD")
    check("borders: no ActionButton1 leaves the bars untouched", ctx.border("ActionButton2"), "none")
end

do
    local ctx = loadBorders({ multi5 = true })
    ctx.known[116], ctx.known[205] = true, true
    ctx.bar[73] = { "spell", 116 }
    ctx.fire("ACTIONBAR_PAGE_CHANGED")
    check("borders: MultiBar5 buttons get borders when present", ctx.border("MultiBar5Button1"), "red")
    local bare = loadBorders()
    bare.known[116], bare.known[205] = true, true
    bare.bar[1] = { "spell", 116 }
    local ok = pcall(bare.fire, "UPDATE_BONUS_ACTIONBAR")
    check("borders: absent MultiBar5-7 raise nothing", ok, true)
    check("borders: absent MultiBar5-7 still draw the others", bare.border("ActionButton1"), "red")
end

do
    local ctx = loadBorders()
    ctx.known[116] = true
    ctx.bar[1] = { "spell", 116 }
    ctx.fire("PLAYER_LOGIN")
    check("borders: no next rank known, no border", ctx.border("ActionButton1"), "none")
    ctx.Store.SetTrainerSpell("MAGE", 205, 4, 2)
    ctx.fire("TRAINER_UPDATE")
    check("borders: trainer data refreshes to yellow", ctx.border("ActionButton1"), "yellow")
    ctx.known[205] = true
    ctx.fire("LEARNED_SPELL_IN_TAB")
    check("borders: learning the rank turns it red", ctx.border("ActionButton1"), "red")
    ctx.buttons.ActionButton4.action = nil
    ctx.fire("SPELLS_CHANGED")
    check("borders: a button without a slot is skipped", ctx.border("ActionButton4"), "none")
end

do
    local ctx = loadBorders({ timer = true })
    ctx.known[116], ctx.known[205] = true, true
    ctx.bar[1] = { "spell", 116 }
    for slot = 1, 20 do
        ctx.fire("ACTIONBAR_SLOT_CHANGED", slot)
    end
    check("borders: slot changes wait for the next frame", ctx.refreshes, 0)
    check("borders: twenty slot changes queue one timer", #ctx.timers, 1)
    check("borders: nothing is drawn before the next frame", ctx.border("ActionButton1"), "none")
    ctx.nextFrame()
    check("borders: twenty slot changes in one frame refresh once", ctx.refreshes, 1)
    check("borders: the deferred refresh draws", ctx.border("ActionButton1"), "red")

    ctx.fire("ACTIONBAR_PAGE_CHANGED")
    for i = 1, 12 do
        ctx.buttons["ActionButton" .. i].action = 12 + i
    end
    ctx.bar[13], ctx.bar[1] = nil, nil
    ctx.bar[14] = { "spell", 116 }
    ctx.nextFrame()
    check("borders: a page change paints the new page's slots", ctx.border("ActionButton2"), "red")
    check("borders: a page change clears the old page's border", ctx.border("ActionButton1"), "hidden")

    ctx.fire("SPELLS_CHANGED")
    ctx.combat = true
    ctx.bar[15] = { "spell", 116 }
    ctx.nextFrame()
    check("borders: a refresh that lands in combat leaves borders untouched", ctx.border("ActionButton3"), "none")
    ctx.combat = false
    ctx.fire("PLAYER_REGEN_ENABLED")
    ctx.nextFrame()
    check("borders: combat end picks up the missed refresh", ctx.border("ActionButton3"), "red")
    ctx.fire("ACTIONBAR_SLOT_CHANGED", 1)
    check("borders: a new event after the run schedules again", #ctx.timers, 1)
end

do
    local ctx = loadBorders()
    ctx.known[116], ctx.known[205] = true, true
    ctx.bar[1] = { "spell", 116 }
    ctx.fire("ACTIONBAR_SLOT_CHANGED", 1)
    check("borders: no C_Timer refreshes at once", ctx.refreshes, 1)
    check("borders: no C_Timer draws at once", ctx.border("ActionButton1"), "red")
end


-- Event registration: a client that rejects an unknown event name must not stop the load.
local EVENTS = {
    "ADDON_LOADED", "GET_ITEM_INFO_RECEIVED", "LOOT_READY", "LOOT_OPENED", "QUEST_COMPLETE", "QUEST_FINISHED",
    "TRAINER_SHOW", "TRAINER_UPDATE", "PLAYER_LOGIN", "PLAYER_EQUIPMENT_CHANGED", "BAG_UPDATE_DELAYED",
    "PLAYER_REGEN_ENABLED", "PLAYER_REGEN_DISABLED", "PLAYER_ENTERING_WORLD", "ACTIONBAR_SLOT_CHANGED",
    "ACTIONBAR_PAGE_CHANGED",
    "UPDATE_BONUS_ACTIONBAR", "SPELLS_CHANGED", "LEARNED_SPELL_IN_SKILL_LINE", "PLAYER_LEVEL_UP", "SKILL_LINES_CHANGED",
}

-- Events only the removed loot, source, kill and browse recorders listened to.
local GONE_EVENTS = {
    "LOOT_CLOSED", "QUEST_DETAIL", "MERCHANT_SHOW", "MERCHANT_UPDATE", "PLAYER_LOGOUT",
    "COMBAT_LOG_EVENT_UNFILTERED",
}

do
    local ok, addon, _, fireLoaded, env, _, frame = pcall(loadAddon, "enUS",
        { rejectEvents = { LEARNED_SPELL_IN_TAB = true } })
    check("events: an unknown event does not abort the load", ok, true)
    if ok then
        check("events: the rejected event is not registered", frame.registered.LEARNED_SPELL_IN_TAB, nil)
        fireLoaded()
        for _, ev in ipairs(EVENTS) do
            local want = true
            if ev == "ADDON_LOADED" then
                want = nil
            end
            check("events: still registers " .. ev, frame.registered[ev], want)
        end
        for _, ev in ipairs(GONE_EVENTS) do
            check("events: no longer registers " .. ev, frame.registered[ev], nil)
        end
        check("events: ADDON_LOADED was registered before it fired", frame.unregistered.ADDON_LOADED, true)
        check("events: ADDON_LOADED initialises TandemDB", isCurrent(env.TandemDB), true)
        check("events: Store.db set", addon.Store.db, env.TandemDB)
    end
end

do
    local _, _, _, _, _, frame = loadAddon("enUS", { rejectEvents = { LEARNED_SPELL_IN_SKILL_LINE = true } })
    check("events: an older client registers LEARNED_SPELL_IN_TAB", frame.registered.LEARNED_SPELL_IN_TAB, true)
end

do
    local ctx = loadBorders({ rejectEvents = { LEARNED_SPELL_IN_TAB = true } })
    ctx.known[116] = true
    ctx.bar[1] = { "spell", 116 }
    ctx.Store.SetTrainerSpell("MAGE", 205, 4, 2)
    ctx.fire("PLAYER_LOGIN")
    check("events: before learning the rank the border is yellow", ctx.border("ActionButton1"), "yellow")
    ctx.known[205] = true
    ctx.fire("LEARNED_SPELL_IN_SKILL_LINE")
    check("events: LEARNED_SPELL_IN_SKILL_LINE refreshes like LEARNED_SPELL_IN_TAB", ctx.border("ActionButton1"), "red")
end


-- ItemBorders: red border on default bag buttons whose item beats what is worn (stage 10, unit 2).

-- HookScript chains after the frame's script, as on a real frame; w.hooks counts the hooks per script.
function WIDGET.HookScript(w, name, fn)
    local prev = w.scripts[name]
    w.hooks = w.hooks or {}
    w.hooks[name] = (w.hooks[name] or 0) + 1
    w.scripts[name] = function(...)
        if prev then
            prev(...)
        end
        fn(...)
    end
end

-- Loads loadUpgrade with fake widgets. ctx.classic(f, bag, items, n) builds ContainerFrame<f> with the classic
-- ContainerFrame<f>Item<i> globals for slots 1..n (default #items; a nil id is an empty slot), reading bag;
-- ctx.modern(name, list) builds a frame whose EnumerateValidItems yields one button per { bag, id } with GetBagID.
-- Both are shown and fill ctx.bags.
-- opts.env adds globals; opts.timer adds a C_Timer whose After calls wait in ctx.timers until ctx.nextFrame();
-- ctx.refreshes counts ItemBorders.Bags runs. ctx.border(button) returns "red", "hidden", "none" or "other".
local function loadItemBorders(opts)
    opts = opts or {}
    local ui = { widgets = {} }
    local timers = {}
    local env = {}
    for k, v in pairs(opts.env or {}) do
        env[k] = v
    end
    if opts.timer then
        env.C_Timer = { After = function(_, fn)
            timers[#timers + 1] = fn
        end }
    end
    local ctx = loadUpgrade({ env = env, widgets = function(kind, name, parent, template)
        return newWidget(ui, kind, name, parent, template)
    end })
    ctx.ui, ctx.timers, ctx.refreshes = ui, timers, 0
    local bags = ctx.addon.ItemBorders.Bags
    ctx.addon.ItemBorders.Bags = function()
        ctx.refreshes = ctx.refreshes + 1
        bags()
    end
    local function button(slot, bag)
        local b = newWidget(ui, "Button")
        b.level = 5
        b.GetID = function()
            return slot
        end
        if bag then
            b.GetBagID = function()
                return bag
            end
        end
        return b
    end
    function ctx.classic(f, bag, items, n)
        local frame = newWidget(ui, "Frame", "ContainerFrame" .. f)
        frame.GetID = function()
            return bag
        end
        ctx.env["ContainerFrame" .. f] = frame
        ctx.bags[bag] = {}
        local buttons = {}
        for i = 1, n or #items do
            ctx.bags[bag][i] = items[i]
            buttons[i] = button(i)
            ctx.env["ContainerFrame" .. f .. "Item" .. i] = buttons[i]
        end
        return frame, buttons
    end
    function ctx.modern(name, list)
        local frame = newWidget(ui, "Frame", name)
        local buttons = {}
        for i, e in ipairs(list) do
            ctx.bags[e[1]] = ctx.bags[e[1]] or {}
            local slot = #ctx.bags[e[1]] + 1
            ctx.bags[e[1]][slot] = e[2]
            buttons[i] = button(slot, e[1])
        end
        frame.EnumerateValidItems = function()
            return ipairs(buttons)
        end
        ctx.env[name] = frame
        return frame, buttons
    end
    function ctx.nextFrame()
        local due = {}
        for i = #timers, 1, -1 do
            due[i], timers[i] = timers[i], nil
        end
        for _, fn in ipairs(due) do
            fn()
        end
    end
    function ctx.border(b)
        local border = b.tandemUpgrade
        if not border then
            return "none"
        elseif not border.shown then
            return "hidden"
        end
        local c = border.texture.color
        return (c[1] == 1 and c[2] == 0.15 and c[3] == 0.15) and "red" or "other"
    end
    return ctx
end

do
    local ctx = loadItemBorders()
    ctx.tips[1] = { "Plate Chest", ctx.strength(10) }
    local _, b = ctx.classic(1, 0, { 1 }, 1)
    ctx.bagUpdate()
    check("item borders: a higher ilvl with a lower score gets none", ctx.border(b[1]), "none")
end

do
    local ctx = loadItemBorders()
    local _, b = ctx.classic(1, 0, { 1, 4, nil, 900 }, 4)
    ctx.bagUpdate()
    check("item borders: an upgrade in a shown bag gets a red border", ctx.border(b[1]), "red")
    check("item borders: a non-upgrade gets none", ctx.border(b[2]), "none")
    check("item borders: an empty slot gets none", ctx.border(b[3]), "none")
    check("item borders: a loading item gets none", ctx.border(b[4]), "none")
    local border = b[1].tandemUpgrade
    check("item borders: the border is a child of the button", border.parent, b[1])
    check("item borders: the border sits two levels over the button", border.level, 7)
    check("item borders: the border uses the action button glow", border.texture.texture,
        "Interface\\Buttons\\UI-ActionButton-Border")
    check("item borders: the glow is additive", border.texture.blend, "ADD")
    check("item borders: the button's scripts are untouched", next(b[1].scripts), nil)
    check("item borders: the arrow falls back to the pet battle badge", border.arrow.texture,
        "Interface\\PetBattles\\BattleBar-AbilityBadge-Strong")
    check("item borders: the arrow sits in the button's top-left corner", border.arrow.points[1][1], "TOPLEFT")
    check("item borders: the arrow is anchored to the button", border.arrow.points[1][2], b[1])

    ctx.cache[900] = { "Late Plate", nil, 4, 60 }
    ctx.fire("GET_ITEM_INFO_RECEIVED", 77, true)
    check("item borders: another item's info leaves it bare", ctx.border(b[4]), "none")
    ctx.fire("GET_ITEM_INFO_RECEIVED", 900, true)
    check("item borders: info arriving later shows the border", ctx.border(b[4]), "red")

    local frames = #ctx.ui.widgets
    ctx.bagUpdate()
    check("item borders: a refresh reuses the border frames", #ctx.ui.widgets, frames)

    ctx.equipped[5] = "|Hitem:900:|h"
    ctx.fire("PLAYER_EQUIPMENT_CHANGED")
    check("item borders: an equip change that beats the item clears it", ctx.border(b[1]), "hidden")

    ctx.bags[0][4] = nil
    ctx.bagUpdate()
    check("item borders: an emptied slot hides its border", ctx.border(b[4]), "hidden")
end

do
    local ctx = loadItemBorders()
    local frame, b = ctx.classic(1, 0, { 1 })
    local _, m = ctx.modern("ContainerFrame2", { { 3, 1 }, { 3, 4 } })
    local _, hidden = ctx.classic(3, 2, { 1 })
    ctx.env.ContainerFrame3:Hide()
    local _, c = ctx.modern("ContainerFrameCombinedBags", { { 4, 1 }, { 4, 9 } })
    ctx.bagUpdate()
    check("item borders: EnumerateValidItems and GetBagID give the upgrade", ctx.border(m[1]), "red")
    check("item borders: EnumerateValidItems non-upgrade gets none", ctx.border(m[2]), "none")
    check("item borders: a hidden bag frame is skipped", ctx.border(hidden[1]), "none")
    check("item borders: the combined bags get the border", ctx.border(c[1]), "red")
    check("item borders: the combined bags non-upgrade gets none", ctx.border(c[2]), "none")
    check("item borders: the classic frame still painted", ctx.border(b[1]), "red")
    frame:Hide()
    ctx.equipped[5] = "|Hitem:900:|h"
    ctx.cache[900] = { "Late Plate", nil, 4, 60 }
    ctx.fire("PLAYER_EQUIPMENT_CHANGED")
    check("item borders: a hidden frame keeps its border until shown", ctx.border(b[1]), "red")
end

do
    local ctx = loadItemBorders()
    local _, m = ctx.modern("ContainerFrame1", { { 0, 1 } })
    ctx.bagUpdate()
    check("item borders: no bag button path is not ready", ctx.addon.Check.Ready("Upgrade borders"), false)
    check("item borders: not ready paints nothing", ctx.border(m[1]), "none")
    ctx.env.ContainerFrameCombinedBags = newWidget(ctx.ui, "Frame")
    ctx.env.ContainerFrameCombinedBags:Hide()
    ctx.bagUpdate()
    check("item borders: ready again paints", ctx.border(m[1]), "red")
    ctx.env.ContainerFrameCombinedBags = nil
    ctx.bagUpdate()
    check("item borders: not ready hides the borders it made", ctx.border(m[1]), "hidden")
end

do
    local ctx = loadItemBorders({ timer = true })
    local frame, b = ctx.classic(1, 0, { 1 })
    ctx.bagUpdate()
    ctx.fire("PLAYER_EQUIPMENT_CHANGED")
    ctx.bagUpdate()
    check("item borders: nothing painted before the next frame", ctx.border(b[1]), "none")
    check("item borders: Schedule coalesces into one timer", #ctx.timers, 1)
    ctx.nextFrame()
    check("item borders: one refresh on the next frame", ctx.refreshes, 1)
    check("item borders: the next frame paints", ctx.border(b[1]), "red")
    ctx.bagUpdate()
    check("item borders: a later event schedules again", #ctx.timers, 1)
    ctx.nextFrame()

    local combined = ctx.modern("ContainerFrameCombinedBags", {})
    ctx.fire("PLAYER_LOGIN")
    ctx.nextFrame()
    ctx.fire("PLAYER_LOGIN")
    ctx.nextFrame()
    check("item borders: OnShow hooked once per bag frame", (frame.hooks or {}).OnShow, 1)
    check("item borders: OnShow hooked once on the combined bags", (combined.hooks or {}).OnShow, 1)
    local before = ctx.refreshes
    frame:Hide()
    frame:Show()
    check("item borders: showing a bag frame schedules a refresh", #ctx.timers, 1)
    ctx.nextFrame()
    check("item borders: the shown frame is refreshed once", ctx.refreshes, before + 1)
end


do
    local ctx = loadItemBorders()
    local _, b = ctx.classic(1, 0, { 1 })
    ctx.bagUpdate()
    check("item borders: painted with C_Item", ctx.border(b[1]), "red")
    ctx.env.C_Item = nil
    ctx.addon.Upgrade.Invalidate()
    local ok = pcall(ctx.addon.ItemBorders.Bags)
    check("item borders: no C_Item raises nothing", ok, true)
    check("item borders: no C_Item hides the border", ctx.border(b[1]), "hidden")
    local _, m = ctx.modern("ContainerFrame2", { { 3, 1 } })
    ok = pcall(ctx.addon.ItemBorders.Bags)
    check("item borders: no C_Item paints nothing new", tostring(ok) .. " " .. ctx.border(m[1]), "true none")
end

do
    local ctx = loadItemBorders()
    ctx.classic(1, 0, {}, 1)
    local raising = function()
        error("boom")
    end
    local _, m = ctx.modern("ContainerFrame2", { { 3, 1 } })
    ctx.addon.Upgrade.Better = raising
    local ok = pcall(ctx.addon.ItemBorders.Bags)
    check("item borders: a raising Better raises nothing", ok, true)
    check("item borders: a raising Better counts as not better", ctx.border(m[1]), "none")
end

do
    local ctx = loadItemBorders()
    ctx.classic(1, 0, {}, 1)
    local combined, c = ctx.modern("ContainerFrameCombinedBags", { { 0, 1 } })
    combined.GetID = function()
        return 0
    end
    c[1].GetBagID = nil
    ctx.bagUpdate()
    check("item borders: a combined-bags button without GetBagID is skipped", ctx.border(c[1]), "none")
end


-- SetAtlas records the atlas name, as SetTexture records its file.
function WIDGET.SetAtlas(w, atlas) w.atlas = atlas end

do
    local ctx = loadItemBorders({ env = { C_Texture = { GetAtlasInfo = function(name)
        return name == "bags-greenarrow" and {} or nil
    end } } })
    local _, b = ctx.classic(1, 0, { 1 }, 1)
    ctx.bagUpdate()
    check("item borders: the arrow uses the bag upgrade atlas when the client has it", b[1].tandemUpgrade.arrow.atlas,
        "bags-greenarrow")
end

do
    local ctx = loadItemBorders()
    ctx.env.GameTooltip = fakeTooltip()
    local tip = ctx.env.GameTooltip
    ctx.addon.Tooltip.OnItem(tip, { id = 1 })
    local line
    for _, l in ipairs(tip.lines) do
        if l.text:find("upgrade over what you wear", 1, true) then
            line = l
        end
    end
    check("item tooltip: an upgrade gets the score line", line and line.text:match("%(score .+%)") ~= nil, true)
    check("item tooltip: the upgrade line is green", colour(line), "0.1,1,0.1")
    tip.lines = {}
    ctx.addon.Tooltip.OnItem(tip, { id = 4 })
    check("item tooltip: a non-upgrade gets no upgrade line", texts(tip):find("upgrade over", 1, true), nil)
end

-- Tooltip (stage 11, D3): only the upgrade line, on GameTooltip and ItemRefTooltip, never in combat.

-- Loads loadUpgrade with the tooltip API; ctx.text(data [, tooltip]) runs the captured post-call on a cleared
-- tooltip and returns its lines.
local function loadTooltip(locale, opts)
    opts = opts or {}
    local hooks = {}
    local env = { GameTooltip = fakeTooltip(), ItemRefTooltip = fakeTooltip(),
                  Enum = { TooltipDataType = { Item = 0 } } }
    if not opts.noAPI then
        env.TooltipDataProcessor = { AddTooltipPostCall = function(kind, fn)
            hooks[#hooks + 1] = { kind = kind, fn = fn }
        end }
    end
    local ctx = loadUpgrade({ locale = locale, env = env })
    ctx.hooks = hooks
    function ctx.text(data, tooltip)
        tooltip = tooltip or ctx.env.GameTooltip
        tooltip.lines = {}
        hooks[1].fn(tooltip, data)
        return texts(tooltip)
    end
    return ctx
end

do
    local ctx = loadTooltip()
    check("tooltip: one post-call registered", #ctx.hooks, 1)
    check("tooltip: registered for item tooltips", ctx.hooks[1].kind, 0)
    check("tooltip: the post-call is Tooltip.OnItem", ctx.hooks[1].fn, ctx.addon.Tooltip.OnItem)
    local before = #ctx.printed
    check("tooltip: an upgrade gets only the upgrade line", ctx.text({ id = 1 }),
        "Tandem: upgrade over what you wear (score 45.0 over 30.0)")
    check("tooltip: ItemRefTooltip gets it too", ctx.text({ id = 1 }, ctx.env.ItemRefTooltip),
        "Tandem: upgrade over what you wear (score 45.0 over 30.0)")
    check("tooltip: the line does not wrap", ctx.env.ItemRefTooltip.lines[1].wrap, false)
    check("tooltip: an item the class cannot use gets nothing", ctx.text({ id = 8 }), "")
    check("tooltip: a non-upgrade gets nothing", ctx.text({ id = 4 }), "")
    check("tooltip: an item not loaded yet gets nothing", ctx.text({ id = 900 }), "")
    ctx.combat = true
    check("tooltip: nothing in combat", ctx.text({ id = 1 }), "")
    ctx.combat = false
    ctx.env.GameTooltip.forbidden = true
    check("tooltip: nothing on a forbidden tooltip", ctx.text({ id = 1 }), "")
    ctx.env.GameTooltip.forbidden = false
    check("tooltip: nothing on a shopping tooltip", ctx.text({ id = 1 }, fakeTooltip()), "")
    check("tooltip: nothing for a secret id", ctx.text({ id = secret() }), "")
    check("tooltip: nothing for secret data", ctx.text(secret()), "")
    check("tooltip: nothing without data", ctx.text(nil), "")
    for _, bad in ipairs({ 0, -1, 1.5, "1" }) do
        check("tooltip: nothing for id " .. tostring(bad), ctx.text({ id = bad }), "")
    end
    ctx.class = nil
    check("tooltip: nothing while the class is unknown", ctx.text({ id = 1 }), "")
    check("tooltip: hovering never prints", #ctx.printed, before)
end

do
    local ctx = loadTooltip("zhTW")
    check("zhTW tooltip upgrade line", ctx.text({ id = 1 }), "Tandem：比身上裝備更好（分數 45.0，高於 30.0）")
    ctx = loadTooltip(nil, { noAPI = true })
    check("tooltip: no post-call without the API", #ctx.hooks, 0)
    check("tooltip: the module still loads", type(ctx.addon.Tooltip.OnItem), "function")
    local addon = loadWithDB(nil, "enUS", { env = { Enum = {}, TooltipDataProcessor = {} } })
    check("tooltip: an API without AddTooltipPostCall is ignored", type(addon.Tooltip), "table")
end

-- Tooltip recipe lines (U2, U3, D3, D4): per profession, the most makeable learned recipes using the hovered item,
-- with bag counts.

-- Stubs Crafts.RecipesUsing with recipes and the item name/count APIs with names and counts.
local function withRecipes(ctx, recipes, names, counts)
    ctx.addon.Crafts.RecipesUsing = function(id)
        return recipes[id] or {}
    end
    ctx.env.C_Item.GetItemNameByID = function(id)
        return names[id]
    end
    ctx.env.C_Item.GetItemCount = function(id)
        return counts[id]
    end
    return ctx
end

local function reagentRecipe(name, ...)
    local r = { recipe = 1, name = name, profession = "Cooking", reagents = {} }
    for i = 1, select("#", ...), 2 do
        r.reagents[#r.reagents + 1] = { item = select(i, ...), count = select(i + 1, ...) }
    end
    return r
end

do
    local ctx = withRecipes(loadTooltip(), {
        [2840] = { reagentRecipe("Copper Rod", 2840, 1), reagentRecipe("Rough Bolt", 2840, 2, 2880, 1) },
        [1] = { reagentRecipe("Odd Thing", 1, 1) },
    }, { [2840] = "Copper Bar", [2880] = "Weak Flux" }, { [2840] = 1, [2880] = 3, [1] = 1 })
    check("tooltip recipes: header and one line per recipe", ctx.text({ id = 2840 }),
        "Tandem: Cooking recipes that use this / Copper Rod: Copper Bar 1/1"
            .. " / Rough Bolt: Copper Bar 1/2, Weak Flux 3/1")
    local lines = ctx.env.GameTooltip.lines
    check("tooltip recipes: the header is gold", colour(lines[1]), "1,0.82,0")
    check("tooltip recipes: enough of every reagent is green", colour(lines[2]), "0.1,1,0.1")
    check("tooltip recipes: short of a reagent is grey", colour(lines[3]), "0.6,0.6,0.6")
    check("tooltip recipes: lines do not wrap", tostring(lines[1].wrap) .. tostring(lines[3].wrap), "falsefalse")
    check("tooltip recipes: the upgrade line still comes first", ctx.text({ id = 1 }),
        "Tandem: upgrade over what you wear (score 45.0 over 30.0) / Tandem: Cooking recipes that use this"
            .. " / Odd Thing: Item 1 1/1")
    check("tooltip recipes: no recipe adds nothing", ctx.text({ id = 2880 }), "")
    ctx.combat = true
    check("tooltip recipes: nothing in combat", ctx.text({ id = 2840 }), "")
    ctx.combat = false
    check("tooltip recipes: nothing on a shopping tooltip", ctx.text({ id = 2840 }, fakeTooltip()), "")
    ctx.env.C_Item.GetItemCount = function()
        return secret()
    end
    check("tooltip recipes: a secret count counts as none", ctx.text({ id = 2840 }),
        "Tandem: Cooking recipes that use this / Copper Rod: Copper Bar 0/1"
            .. " / Rough Bolt: Copper Bar 0/2, Weak Flux 0/1")
    check("tooltip recipes: none in the bags is grey", colour(ctx.env.GameTooltip.lines[2]), "0.6,0.6,0.6")
    ctx.env.C_Item.GetItemCount = nil
    ctx.env.GetItemCount = function(id)
        return id == 2840 and 5 or "x"
    end
    check("tooltip recipes: the global count is the fallback", ctx.text({ id = 2840 }),
        "Tandem: Cooking recipes that use this / Copper Rod: Copper Bar 5/1"
            .. " / Rough Bolt: Copper Bar 5/2, Weak Flux 0/1")
    ctx.env.C_Item.GetItemNameByID = function()
        return secret()
    end
    check("tooltip recipes: a missing name falls back to the item info, then the id", ctx.text({ id = 1 }),
        "Tandem: upgrade over what you wear (score 45.0 over 30.0) / Tandem: Cooking recipes that use this"
            .. " / Odd Thing: Item 1 0/1")
    check("tooltip recipes: an unknown item shows its id", ctx.text({ id = 2840 }),
        "Tandem: Cooking recipes that use this / Copper Rod: item 2840 5/1 / Rough Bolt: item 2840 5/2, item 2880 0/1")
end

do
    local many = {}
    for i = 1, 11 do
        many[i] = reagentRecipe("R" .. i, 2840, 1)
    end
    local ctx = withRecipes(loadTooltip(), { [2840] = many }, { [2840] = "Copper Bar" }, { [2840] = 1 })
    local reads = 0
    ctx.env.C_Item.GetItemCount = function()
        reads = reads + 1
        return 1
    end
    ctx.text({ id = 2840 })
    check("tooltip recipes: a reagent shared by many recipes is read from the bags once per hover", reads, 1)
    ctx.text({ id = 2840 })
    check("tooltip recipes: each hover reads the bags afresh", reads, 2)
    local lines = ctx.env.GameTooltip.lines
    check("tooltip recipes: at most 5 recipe lines and a more line", #lines, 7)
    check("tooltip recipes: ties go by name", lines[2].text .. " | " .. lines[3].text .. " | " .. lines[6].text,
        "R1: Copper Bar 1/1 | R10: Copper Bar 1/1 | R3: Copper Bar 1/1")
    check("tooltip recipes: the more line counts the rest", lines[7].text, "... and 6 more")
    ctx = withRecipes(loadTooltip(), { [2840] = { reagentRecipe("R", 2840, 1), { name = "Broken",
        profession = "Cooking" } } }, {}, {})
    check("tooltip recipes: a raising build adds nothing", ctx.text({ id = 2840 }), "")
    ctx.addon.Crafts.RecipesUsing = function()
        error("boom")
    end
    check("tooltip recipes: a raising RecipesUsing adds nothing", ctx.text({ id = 2840 }), "")
end

do
    local function profession(r, name)
        r.profession = name
        return r
    end
    local ctx = withRecipes(loadTooltip(), {
        [2840] = {
            reagentRecipe("A Half", 2840, 2, 2880, 2),
            profession(reagentRecipe("Copper Rod", 2840, 1), "Blacksmithing"),
            reagentRecipe("B Quarter", 2840, 4, 2880, 4),
            reagentRecipe("C Ready", 2840, 1, 2880, 1),
            reagentRecipe("D Three Short", 2840, 2, 2880, 2, 2589, 2),
            reagentRecipe("E One Short", 2840, 2, 2880, 1, 2589, 3),
            reagentRecipe("F None", 2840, 9, 2589, 9),
            reagentRecipe("G Cut", 2840, 9, 2589, 9),
            reagentRecipe("B2 Ready", 2840, 1),
            profession(reagentRecipe("No Trade", 2840, 1), nil),
        },
        [2880] = { profession(reagentRecipe("Weak Flux Use", 2880, 1), "Mining") },
    }, { [2840] = "Meat", [2880] = "Salt", [2589] = "Spice" }, { [2840] = 1, [2880] = 1, [2589] = 0 })
    local text = ctx.text({ id = 2840 })
    local lines = ctx.env.GameTooltip.lines
    check("tooltip recipes: all-enough first, then coverage, then fewer short; no profession is skipped", text,
        "Tandem: Blacksmithing recipes that use this / Copper Rod: Meat 1/1"
            .. " / Tandem: Cooking recipes that use this / B2 Ready: Meat 1/1 / C Ready: Meat 1/1, Salt 1/1"
            .. " / A Half: Meat 1/2, Salt 1/2 / E One Short: Meat 1/2, Salt 1/1, Spice 0/3"
            .. " / D Three Short: Meat 1/2, Salt 1/2, Spice 0/2 / ... and 3 more")
    check("tooltip recipes: a ready recipe ranks above one short", colour(lines[4]) .. " " .. colour(lines[6]),
        "0.1,1,0.1 0.6,0.6,0.6")
    check("tooltip recipes: each header is gold", colour(lines[1]) .. " " .. colour(lines[3]), "1,0.82,0 1,0.82,0")
    check("tooltip recipes: other professions get their own block", ctx.text({ id = 2880 }),
        "Tandem: Mining recipes that use this / Weak Flux Use: Salt 1/1")
    ctx = withRecipes(loadTooltip(), { [2840] = { profession(reagentRecipe("Lost", 2840, 1), nil) } },
        { [2840] = "Meat" }, { [2840] = 1 })
    check("tooltip recipes: a recipe with no profession adds nothing", ctx.text({ id = 2840 }), "")
end

do
    local list = {}
    for i = 1, 7 do
        local t = reagentRecipe("T" .. i, 2840, 1)
        t.profession = "Tailoring"
        list[#list + 1] = t
        list[#list + 1] = reagentRecipe("C" .. i, 2840, 1)
    end
    local ctx = withRecipes(loadTooltip(), { [2840] = list }, { [2840] = "Cloth" }, { [2840] = 1 })
    check("tooltip recipes: two professions give two blocks by name, each capped with its own more line",
        ctx.text({ id = 2840 }),
        "Tandem: Cooking recipes that use this / C1: Cloth 1/1 / C2: Cloth 1/1 / C3: Cloth 1/1 / C4: Cloth 1/1"
            .. " / C5: Cloth 1/1 / ... and 2 more"
            .. " / Tandem: Tailoring recipes that use this / T1: Cloth 1/1 / T2: Cloth 1/1 / T3: Cloth 1/1"
            .. " / T4: Cloth 1/1 / T5: Cloth 1/1 / ... and 2 more")
end

do
    local function ranked(name, difficulty, skill, ...)
        local r = reagentRecipe(name, ...)
        r.difficulty, r.skill = difficulty, skill
        return r
    end
    local ctx = withRecipes(loadTooltip(), {
        [2840] = {
            ranked("Grey Full", 3, 300, 2840, 1, 2880, 1),
            ranked("Ready", 3, 1, 2840, 1),
            ranked("Old Cache", nil, nil, 2840, 2),
            ranked("Green", 2, 50, 2840, 2),
            ranked("Yellow Low", 1, 10, 2840, 2),
            ranked("Yellow High", 1, 90, 2840, 2),
            ranked("Orange", 0, nil, 2840, 9),
        },
    }, { [2840] = "Meat", [2880] = "Salt" }, { [2840] = 1, [2880] = 0 })
    check("tooltip recipes: makeable first, then skill-ups orange to green by higher skill, then grey, then unknown",
        ctx.text({ id = 2840 }),
        "Tandem: Cooking recipes that use this / Ready: Meat 1/1 / Orange: Meat 1/9 / Yellow High: Meat 1/2"
            .. " / Yellow Low: Meat 1/2 / Green: Meat 1/2 / ... and 2 more")
    ctx = withRecipes(loadTooltip(), {
        [2840] = {
            ranked("Old Cache", nil, nil, 2840, 1, 2880, 1),
            ranked("Grey Full", 3, 300, 2840, 1, 2880, 1),
            ranked("Grey Low", 3, 5, 2840, 1, 2880, 1),
            ranked("Grey Unknown Skill", 3, nil, 2840, 1, 2880, 1),
            ranked("Orange Short", 0, nil, 2840, 1, 2880, 9),
        },
    }, { [2840] = "Meat", [2880] = "Salt" }, { [2840] = 1, [2880] = 0 })
    check("tooltip recipes: a skill-up beats grey; grey by higher skill, unknown skill last; no difficulty ranks last",
        ctx.text({ id = 2840 }),
        "Tandem: Cooking recipes that use this / Orange Short: Meat 1/1, Salt 0/9 / Grey Full: Meat 1/1, Salt 0/1"
            .. " / Grey Low: Meat 1/1, Salt 0/1 / Grey Unknown Skill: Meat 1/1, Salt 0/1"
            .. " / Old Cache: Meat 1/1, Salt 0/1")
end

do
    local ctx = withRecipes(loadTooltip("zhTW"), { [2840] = { reagentRecipe("Rough Bolt", 2840, 2, 2880, 1) } },
        { [2840] = "銅條" }, { [2840] = 2, [2880] = 1 })
    ctx.addon.Crafts.RecipesUsing(2840)[1].profession = "烹飪"
    check("zhTW tooltip recipe lines", ctx.text({ id = 2840 }), "Tandem：使用此材料的烹飪配方 / Rough Bolt：銅條 2/2、物品 2880 1/1")
end

-- Tooltip price lines (auction U2, D3, D5, D7): sale, craft cost and net for an item a recipe makes; the unit price
-- of any other priced item; nothing without prices.

-- Stubs Crafts.RecipesMaking with making[id], AuctionPrices.Price with prices[id], time() at 100000 and the item APIs.
local function withPrices(ctx, making, prices)
    ctx.addon.Crafts.RecipesMaking = function(id)
        return making[id] or {}
    end
    ctx.addon.Crafts.RecipesUsing = function()
        return {}
    end
    ctx.addon.AuctionPrices.Price = function(id)
        return prices[id]
    end
    ctx.env.time = function()
        return 100000
    end
    return ctx
end

local function madeBy(name, yield, ...)
    local r = reagentRecipe(name, ...)
    r.yield = yield
    return r
end

do
    local Y1 = { min = 1, max = 1 }
    local ctx = withPrices(loadTooltip(), {
        [2841] = { madeBy("Bronze Bar", Y1, 2840, 1, 3576, 1) },
    }, {
        [2841] = { price = 10000, second = 12050, count = 3, at = 100000 - 120 },
        [2840] = { price = 2000, count = 9, at = 100000 - 7200 },
        [3576] = { price = 3050, count = 1, at = 100000 - 3 * 86400 },
    })
    check("tooltip prices: an output gets sale, cost per item and net",
        ctx.text({ id = 2841 }),
        "Tandem: auction prices / Sale: 1g 0s 0c each, next 1g 20s 50c (3 listed, 2 min ago)"
            .. " / Craft cost: 50s 50c each / Net after the 5% cut: 44s 50c each")
    local lines = ctx.env.GameTooltip.lines
    check("tooltip prices: header gold, net green, none wrap", colour(lines[1]) .. " " .. colour(lines[4]) .. " "
        .. tostring(lines[2].wrap), "1,0.82,0 0.1,1,0.1 false")
    check("tooltip prices: a priced reagent gets its unit price", ctx.text({ id = 2840 }),
        "Tandem: AH 20s 0c each (9 listed, 2 h ago)")
    check("tooltip prices: age in days", ctx.text({ id = 3576 }), "Tandem: AH 30s 50c each (1 listed, 3 d ago)")
    check("tooltip prices: no record adds nothing", ctx.text({ id = 9999 }), "")
    ctx.combat = true
    check("tooltip prices: nothing in combat", ctx.text({ id = 2841 }), "")
    ctx.combat = false
    ctx.env.GetMoneyString = function(n)
        return "<" .. n .. ">"
    end
    check("tooltip prices: the client's money text is used", ctx.text({ id = 2840 }),
        "Tandem: AH <2000> each (9 listed, 2 h ago)")
    ctx.env.GetMoneyString = nil
    ctx.env.GetCoinTextureString = function(n)
        return "[" .. n .. "]"
    end
    check("tooltip prices: else the coin texture text", ctx.text({ id = 2840 }),
        "Tandem: AH [2000] each (9 listed, 2 h ago)")
    ctx.env.GetCoinTextureString = nil
    ctx.addon.AuctionPrices.Price = function()
        error("boom")
    end
    check("tooltip prices: a raising Price adds nothing", ctx.text({ id = 2841 }), "")
end

do
    local ctx = withPrices(loadTooltip(), {
        [30010] = { madeBy("Dear", { min = 1, max = 1 }, 30001, 2), madeBy("Cheap", { min = 2, max = 2 }, 30001, 2),
            madeBy("Gap", { min = 1, max = 1 }, 30003, 1) },
        [30011] = { madeBy("Loss", nil, 30001, 1) },
        [30012] = { madeBy("Varies", { min = 1, max = 3 }, 30001, 1) },
        [30013] = { madeBy("Half", { min = 1, max = 1 }, 30001, 1, 30003, 1) },
        [30014] = { madeBy("Alt", { min = 1, max = 1 }, 30004, 1) },
        [30015] = { madeBy("Unpriced", { min = 1, max = 1 }, 30003, 1) },
    }, {
        [30001] = { price = 50, count = 1, at = 100000 },
        [30005] = { price = 20, count = 1, at = 100000 },
        [30010] = { count = 0, at = 100000 - 600 },
        [30011] = { price = 40, count = 1, at = 100000 },
        [30012] = { price = 500, count = 1, at = 100000 },
        [30013] = { price = 500, count = 1, at = 100000 },
        [30014] = { price = 500, count = 1, at = 100000 },
    })
    ctx.addon.Crafts.RecipesMaking(30014)[1].reagents[1].alts = { 30005, 30003 }
    check("tooltip prices: none listed is said; the cheapest complete recipe per item counts", ctx.text({ id = 30010 }),
        "Tandem: auction prices / Sale: none listed (10 min ago) / Craft cost: 50c each")
    check("tooltip prices: unknown yield counts as 1, marked; a loss is red", ctx.text({ id = 30011 }),
        "Tandem: auction prices / Sale: 40c each (1 listed, 0 min ago) / Craft cost: 50c each (yield ?)"
            .. " / Net after the 5% cut: -12c each")
    check("tooltip prices: the loss line is red", colour(ctx.env.GameTooltip.lines[4]), "1,0.1,0.1")
    check("tooltip prices: a varying yield shows per craft and no net", ctx.text({ id = 30012 }),
        "Tandem: auction prices / Sale: 5s 0c each (1 listed, 0 min ago) / Craft cost: 50c per craft")
    check("tooltip prices: an unpriced reagent makes a lower bound and no net", ctx.text({ id = 30013 }),
        "Tandem: auction prices / Sale: 5s 0c each (1 listed, 0 min ago) / Craft cost: ≥ 50c (?) each")
    check("tooltip prices: a cheaper priced alt is used", ctx.text({ id = 30014 }),
        "Tandem: auction prices / Sale: 5s 0c each (1 listed, 0 min ago) / Craft cost: 20c each"
            .. " / Net after the 5% cut: 4s 55c each")
    check("tooltip prices: no reagent priced and no sale record adds nothing", ctx.text({ id = 30015 }), "")
end

do
    local ctx = withPrices(loadTooltip("zhTW"), { [30002] = { madeBy("X", nil, 30001, 1) } }, {
        [30001] = { price = 12345, count = 2, at = 100000 - 7200 },
        [30002] = { price = 20000, second = 30000, count = 1, at = 100000 - 60 },
    })
    check("zhTW tooltip price lines", ctx.text({ id = 30002 }),
        "Tandem：拍賣場價格 / 售價：每個 2金 0銀 0銅，次低 3金 0銀 0銅（1 件上架，1 分鐘前）"
            .. " / 製作成本：每個 1金 23銀 45銅（產量 ?） / 扣 5% 手續費後淨利：每個 66銀 55銅")
    check("zhTW tooltip reagent price", ctx.text({ id = 30001 }), "Tandem：拍賣場 每個 1金 23銀 45銅（2 件上架，2 小時前）")
end

-- Live judge (stage 11, U1): items judged from live client data only, with an empty TandemDB.

do
    local ctx = loadUpgrade()
    local db = ctx.env.TandemDB
    check("live: TandemDB has no items", db.items, nil)
    check("live: TandemDB has no stats", db.stats, nil)
    local before = dump(db)
    ctx.bagUpdate()
    check("live: an unscanned bag item is judged by live info and tooltip stats", ctx.loot(1)[1],
        upgradeLine("Chest", 1, BLUE, 45, 30))
    check("live: Better reads live data", ctx.addon.Upgrade.Better(13), true)
    check("live: QuestPick reads live data", ctx.addon.QuestPick.Pick({ 3, 1 }, "WARRIOR", 40), 2)
    check("live: TandemDB is unchanged after judging", dump(db), before)
end

do
    local ctx = loadUpgrade()
    local Items = ctx.addon.Items
    ctx.env.TandemDB.items = { [99] = { 50, 1, 4, "INVTYPE_CHEST", 4, 1 } }
    check("items: Info from the client", dump(Items.Info(1)), dump({ 45, 40, 3, "INVTYPE_CHEST", 4, 4 }))
    check("items: Info of an item not loaded is nil", Items.Info(900), nil)
    check("items: Info asks for an item not loaded", ctx.requested[900], true)
    ctx.cache[900] = { "Late Plate", nil, nil, 60 }
    check("items: Info of a loaded item without level or quality", dump(Items.Info(900)),
        dump({ 60, 1, 1, "INVTYPE_CHEST", 4, 4 }))
    check("items: Info never reads TandemDB", Items.Info(99), false)
    ctx.cache[950], ctx.items[950] = { "Potion", nil, 1, 5 }, { "INVTYPE_NON_EQUIP_IGNORE", 0, 1 }
    check("items: Info of a non-equippable item is false", Items.Info(950), false)
    check("items: Stats from the tooltip", Items.Stats(1).str, 45)
    ctx.tips[1] = { "Plate Chest", ctx.strength(5) }
    check("items: Stats are kept for the session", Items.Stats(1).str, 45)
    ctx.tips[13] = nil
    check("items: unreadable Stats are nil", Items.Stats(13), nil)
    ctx.tips[13] = { "Legs", ctx.strength(7) }
    check("items: unreadable Stats are read again", Items.Stats(13).str, 7)
    check("items: Score weighs the stats", Items.Score(13, "WARRIOR", 40), 7)
    check("items: nothing is saved", ctx.env.TandemDB.stats, nil)
end

do
    local Items = loadUpgrade().addon.Items
    local worn = { ids = { [3] = true }, ilvl = 30, list = { { id = 3, ilvl = 30, score = 30, armor = 20 } } }
    local better, over = Items.Beats(31, 0, worn)
    check("beats: a higher score wins with less armor", tostring(better) .. " " .. tostring(over), "true 30")
    check("beats: an equal score wins with more armor", Items.Beats(30, 21, worn), true)
    check("beats: an equal score and armor loses", Items.Beats(30, 20, worn), false)
    check("beats: an equal score with less armor loses", Items.Beats(30, 5, worn), false)
    check("beats: a lower score loses with more armor", Items.Beats(29, 99, worn), false)
    check("beats: an unscored item is unknown", Items.Beats(nil, 30, worn), nil)
    check("beats: an unknown worn item is unknown", Items.Beats(99, 99, { list = { { unknown = true } } }), nil)
    check("beats: an unscored worn item is unknown", Items.Beats(99, 99, { ilvl = 1, list = { { id = 3, ilvl = 1 } } }),
        nil)
    check("beats: an off hand behind a two-hander has nothing to beat",
        Items.Beats(99, 99, { list = { { ilvl = 0, score = 0 } } }), false)
    local pair = { ilvl = 10, list = { { id = 1, ilvl = 10, score = 10, armor = 30 },
                                       { id = 2, ilvl = 20, score = 10, armor = 15 } } }
    check("beats: the weakest of equal scores has less armor", Items.Beats(10, 20, pair), true)
    check("beats: ... and must still be beaten", Items.Beats(10, 15, pair), false)
    check("beats: item level never decides", Items.Beats(10, 15, { ilvl = 1, list = { { id = 1, ilvl = 1,
        score = 10, armor = 15 } } }), false)
    check("beats: an empty slot scores 0 with 0 armor", Items.Beats(0, 1, { ilvl = 0, list = { { ilvl = 0,
        score = 0, armor = 0 } } }), true)
    check("beats: nothing does not beat an empty slot", Items.Beats(0, 0, { ilvl = 0, list = { { ilvl = 0,
        score = 0, armor = 0 } } }), false)
end

do
    local ctx = loadItemBorders()
    local function add(id, cache, tip)
        ctx.items[id], ctx.cache[id], ctx.tips[id] = { "INVTYPE_CHEST", 4, 2 }, cache, tip
    end
    add(20, { "Vest", nil, 3, 35, 30 }, { "Vest", ctx.strength(30), "50 Armor" })
    add(21, { "Vest", nil, 3, 45, 20 }, { "Vest", ctx.strength(30) })
    add(22, { "Vest", nil, 3, 60, 45 }, { "Vest", ctx.strength(60) })
    add(23, { "Vest", nil, 3, 50, 1 }, { "Vest", ctx.strength(60), { "Requires Level 50", nil, RED } })
    local before = dump(ctx.env.TandemDB)
    local _, b = ctx.classic(1, 0, { 20, 4, 21, 22, 23 })
    ctx.bagUpdate()
    check("live borders: an equal score with more armor gets the border", ctx.border(b[1]), "red")
    check("live borders: an equal score and armor gets none", ctx.border(b[2]), "none")
    check("live borders: an equal score at a higher item level gets none", ctx.border(b[3]), "none")
    check("live borders: a required level not met gets none", ctx.border(b[4]), "none")
    check("live borders: a red tooltip line gets none", ctx.border(b[5]), "none")
    check("live borders: TandemDB is unchanged after painting", dump(ctx.env.TandemDB), before)
end

do
    local ctx = loadUpgrade()
    ctx.items[22], ctx.cache[22] = { "INVTYPE_CHEST", 4, 2 }, { "Vest", nil, 3, 60, 45 }
    ctx.tips[22] = { "Vest", ctx.strength(60) }
    ctx.bagUpdate()
    check("live: a required level not met prints nothing", #ctx.loot(22), 0)
    ctx.level = 45
    ctx.fire("PLAYER_LEVEL_UP", 45)
    check("live: reaching the level makes it an upgrade", ctx.addon.Upgrade.Better(22), true)
end

do
    local ctx = loadQuest({ 12, 3, 4 })
    local before = dump(ctx.env.TandemDB)
    ctx.tips[12], ctx.tips[3] = { "A", ctx.strength(9) }, { "B", ctx.strength(9) }
    ctx.tips[4] = { "C", ctx.strength(1) }
    ctx.complete()
    check("live quest pick: a tie on score marks none, whatever the item level", ctx.marked(), "")
    check("live quest pick: TandemDB is unchanged", dump(ctx.env.TandemDB), before)
end

-- ItemBorders.Loot: red border on loot window buttons (stage 10, unit 3).

local function itemLink(id)
    return "|cffffffff|Hitem:" .. id .. "::::::::60:::::|h[Item " .. id .. "]|h|r"
end

-- Loads loadItemBorders with a classic bag frame (for the gate), a shown LootFrame and GetLootSlotLink over
-- ctx.links[slot]. opts.buttons adds LootButton1-4 (button.slot = i) and a LootFrame_Update that sets each button's
-- slot to ctx.page * 4 + i; opts.box adds LootFrame.ScrollBox over ctx.frames (ctx.lootFrame(index) adds one whose
-- GetSlotIndex returns frame.index) with ScrollUtil.AddInitializedFrameCallback, or with box:RegisterCallback when
-- opts.box is "callback". ctx.hooks counts
-- hooksecurefunc / AddInitializedFrameCallback / RegisterCallback calls; ctx.init and ctx.rangeChanged hold the hooks.
local function loadLootBorders(opts)
    opts = opts or {}
    local ctx = loadItemBorders()
    ctx.classic(1, 0, {}, 1)
    ctx.links, ctx.hooks, ctx.page, ctx.frames = {}, { secure = 0, init = 0, callback = 0 }, 0, {}
    local env = ctx.env
    env.GetLootSlotLink = function(slot)
        return ctx.links[slot]
    end
    env.hooksecurefunc = function(name, fn)
        ctx.hooks.secure = ctx.hooks.secure + 1
        local orig = env[name]
        env[name] = function(...)
            orig(...)
            fn(...)
        end
    end
    env.LootFrame = newWidget(ctx.ui, "Frame", "LootFrame")
    ctx.buttons = {}
    if opts.buttons then
        for i = 1, 4 do
            local b = newWidget(ctx.ui, "Button", "LootButton" .. i)
            b.slot = i
            ctx.buttons[i] = b
            env["LootButton" .. i] = b
        end
        env.LootFrame_Update = function()
            for i, b in ipairs(ctx.buttons) do
                b.slot = ctx.page * 4 + i
            end
        end
    end
    if opts.box then
        local box = { ForEachFrame = function(_, fn)
            for _, f in ipairs(ctx.frames) do
                fn(f)
            end
        end }
        if opts.box == "callback" then
            box.RegisterCallback = function(_, event, fn, owner)
                ctx.hooks.callback = ctx.hooks.callback + 1
                ctx.rangeChanged = event == "OnDataRangeChanged" and function()
                    fn(owner)
                end
            end
        else
            env.ScrollUtil = { AddInitializedFrameCallback = function(_, fn, owner)
                ctx.hooks.init = ctx.hooks.init + 1
                ctx.init = function(frame)
                    fn(owner, frame, {})
                end
            end }
        end
        env.LootFrame.ScrollBox = box
    end
    function ctx.lootFrame(index)
        local f = newWidget(ctx.ui, "Button")
        f.index = index
        f.GetSlotIndex = function(w)
            return w.index
        end
        ctx.frames[#ctx.frames + 1] = f
        return f
    end
    return ctx
end

do
    local ctx = loadLootBorders({ buttons = true })
    local b = ctx.buttons
    ctx.links[1], ctx.links[3], ctx.links[4] = itemLink(1), itemLink(4), itemLink(1)
    ctx.links[2] = nil
    b[4]:Hide()
    ctx.fire("PLAYER_LOGIN")
    ctx.fire("LOOT_OPENED")
    check("loot borders: LOOT_OPENED registered", ctx.frame.registered.LOOT_OPENED, true)
    check("loot borders: an upgrade's loot button gets a red border", ctx.border(b[1]), "red")
    check("loot borders: a coin slot gets none", ctx.border(b[2]), "none")
    check("loot borders: a non-upgrade gets none", ctx.border(b[3]), "none")
    check("loot borders: a hidden button is skipped", ctx.border(b[4]), "none")
    check("loot borders: the border sits two levels over the button", b[1].tandemUpgrade.level, 3)
    ctx.links[5], ctx.links[7] = itemLink(4), itemLink(1)
    ctx.page = 1
    ctx.env.LootFrame_Update()
    check("loot borders: paging hides the border of the button's new non-upgrade", ctx.border(b[1]), "hidden")
    check("loot borders: paging shows the border on the button's new upgrade", ctx.border(b[3]), "red")
    ctx.fire("PLAYER_LOGIN")
    check("loot borders: LootFrame_Update hooked once", ctx.hooks.secure, 1)
    check("loot borders: LootFrame OnShow hooked once", (ctx.env.LootFrame.hooks or {}).OnShow, 1)
    ctx.page = 0
    ctx.env.LootFrame:Hide()
    ctx.env.LootFrame_Update()
    check("loot borders: a hidden loot window is not painted", ctx.border(b[1]), "hidden")
    ctx.env.LootFrame:Show()
    check("loot borders: showing the loot window repaints", ctx.border(b[1]), "red")
    ctx.links[1] = itemLink(900)
    ctx.fire("LOOT_READY")
    check("loot borders: LOOT_READY repaints; a loading item gets none", ctx.border(b[1]), "hidden")
    ctx.cache[900] = { "Late Plate", nil, 4, 60 }
    ctx.fire("GET_ITEM_INFO_RECEIVED", 900, true)
    check("loot borders: info arriving later shows it", ctx.border(b[1]), "red")
end

do
    local ctx = loadLootBorders({ box = true, buttons = true })
    local f1, f2 = ctx.lootFrame(1), ctx.lootFrame(2)
    ctx.links[1], ctx.links[2], ctx.links[3] = itemLink(1), itemLink(4), itemLink(1)
    ctx.fire("PLAYER_LOGIN")
    ctx.fire("LOOT_OPENED")
    check("loot borders: a ScrollBox upgrade frame gets a border", ctx.border(f1), "red")
    check("loot borders: a ScrollBox non-upgrade frame gets none", ctx.border(f2), "none")
    check("loot borders: the ScrollBox wins over LootButtons", ctx.border(ctx.buttons[1]), "none")
    f1.index = 2
    ctx.init(f1)
    check("loot borders: a reused frame drops the old item's border", ctx.border(f1), "hidden")
    f2.index = 3
    ctx.init(f2)
    check("loot borders: a reused frame shows the new item's border", ctx.border(f2), "red")
    f2.GetSlotIndex, f2.slot = nil, 2
    ctx.init(f2)
    check("loot borders: .slot stands in for GetSlotIndex", ctx.border(f2), "hidden")
    ctx.fire("PLAYER_LOGIN")
    check("loot borders: the element init hooked once", ctx.hooks.init, 1)
end

do
    local ctx = loadLootBorders({ box = "callback" })
    local f1 = ctx.lootFrame(1)
    ctx.links[1], ctx.links[2] = itemLink(1), itemLink(4)
    ctx.fire("PLAYER_LOGIN")
    ctx.fire("PLAYER_LOGIN")
    check("loot borders: OnDataRangeChanged hooked once", ctx.hooks.callback, 1)
    ctx.rangeChanged()
    check("loot borders: a data range change paints", ctx.border(f1), "red")
    f1.index = 2
    ctx.rangeChanged()
    check("loot borders: a data range change follows the item", ctx.border(f1), "hidden")
end

do
    local ctx = loadLootBorders({ buttons = true, box = true })
    local f1 = ctx.lootFrame(1)
    ctx.links[1] = itemLink(1)
    ctx.fire("PLAYER_LOGIN")
    ctx.env.LootFrame_Update()
    check("loot borders: painted while ready", ctx.border(ctx.buttons[1]), "none")
    check("loot borders: frame painted while ready", ctx.border(f1), "red")
    ctx.env.C_Item = nil
    local ok = pcall(ctx.env.LootFrame_Update)
    check("loot borders: no C_Item raises nothing", ok, true)
    check("loot borders: no C_Item hides the border", ctx.border(f1), "hidden")
    local f2 = ctx.lootFrame(1)
    ok = pcall(ctx.init, f2)
    check("loot borders: no C_Item paints no reused frame", tostring(ok) .. " " .. ctx.border(f2), "true none")
end

do
    local ctx = loadLootBorders({ buttons = true })
    ctx.env.ContainerFrame1Item1 = nil
    ctx.links[1] = itemLink(1)
    ctx.fire("PLAYER_LOGIN")
    local ok = pcall(ctx.env.LootFrame_Update)
    check("loot borders: gate false raises nothing", ok, true)
    check("loot borders: gate false paints nothing", ctx.border(ctx.buttons[1]), "none")
end

-- Source-aware stats (D2): worn, bag and linked items score from their own tooltip, not the bare item id's.

-- Adds the source tooltip APIs to a loadUpgrade ctx: C_TooltipInfo.GetInventoryItem over ctx.invTips[inv],
-- GetBagItem over ctx.bagTips["bag:slot"] and GetHyperlink over ctx.linkTips[link] (lists of left texts; a missing
-- entry gives no lines), and C_Container.GetContainerItemLink over ctx.bagLinks["bag:slot"]. ctx.calls counts the
-- reads per API ("inv", "bag", "link").
local function withSources(ctx)
    ctx.invTips, ctx.bagTips, ctx.linkTips, ctx.bagLinks, ctx.calls = {}, {}, {}, {}, {}
    local function data(api, list)
        ctx.calls[api] = (ctx.calls[api] or 0) + 1
        local lines = {}
        for i, text in ipairs(list or {}) do
            lines[i] = { leftText = text, leftColor = WHITE }
        end
        return { lines = lines }
    end
    local tips = ctx.env.C_TooltipInfo
    tips.GetInventoryItem = function(unit, inv)
        assert(unit == "player")
        return data("inv", ctx.invTips[inv])
    end
    tips.GetBagItem = function(bag, slot)
        return data("bag", ctx.bagTips[bag .. ":" .. slot])
    end
    tips.GetHyperlink = function(link)
        return data("link", ctx.linkTips[link])
    end
    ctx.env.C_Container.GetContainerItemLink = function(bag, slot)
        return ctx.bagLinks[bag .. ":" .. slot]
    end
    return ctx
end

local MONKEY = "|cff0070dd|Hitem:3::::::::40:::::|h[Leather Vest of the Monkey]|h|r"
local BEAR = "|cff0070dd|Hitem:3::::::::40:::::|h[Leather Vest of the Bear]|h|r"

do
    local ctx = withSources(loadUpgrade())
    local Upgrade = ctx.addon.Upgrade
    ctx.equipped[5] = MONKEY
    ctx.tips[3] = { "Leather Vest" }
    ctx.invTips[5] = { "Leather Vest of the Monkey", ctx.strength(50) }
    check("sources: a worn suffix item scores from its inventory tooltip", Upgrade.Better(1), false)
    ctx.bagLinks["0:1"] = "|cff0070dd|Hitem:1::::::::40:::::|h[Plate Chest of Strength]|h|r"
    ctx.bagTips["0:1"] = { "Plate Chest of Strength", ctx.strength(60) }
    check("sources: a bag item scores from its bag tooltip", Upgrade.Better(1, { bag = 0, slot = 1, id = 1 }), true)
    check("sources: the bare id keeps its own answer", Upgrade.Better(1), false)
end

do
    local ctx = withSources(loadUpgrade())
    ctx.equipped[5] = MONKEY
    check("sources: an inventory tooltip without lines falls back to the id's", ctx.addon.Upgrade.Better(1), true)
    check("sources: the inventory tooltip was asked first", ctx.calls.inv ~= nil, true)
end

do
    local ctx = withSources(loadUpgrade())
    local Items = ctx.addon.Items
    ctx.equipped[5] = MONKEY
    ctx.cache[3] = nil
    ctx.invTips[5] = { "Leather Vest" }
    check("sources: a worn item not loaded has no stats", Items.Stats({ inv = 5, id = 3 }), nil)
    check("sources: its slot tooltip is not read before it loads", ctx.calls.inv, nil)
    ctx.cache[3] = { "Leather Vest", nil, 3, 30 }
    ctx.invTips[5] = { "Leather Vest of the Monkey", ctx.strength(50) }
    check("sources: the loaded worn item reads its slot tooltip", statsText(Items.Stats({ inv = 5, id = 3 })), "str=50")
    ctx.equipped[5] = BEAR
    ctx.invTips[5] = { "Leather Vest of the Bear", ctx.strength(5) }
    check("sources: another item in the slot is read anew", statsText(Items.Stats({ inv = 5, id = 3 })), "str=5")
end

-- Returns the scores in upgrade lines, sorted, as "50.0,60.0".
local function lineScores(lines)
    local scores = {}
    for _, line in ipairs(lines) do
        scores[#scores + 1] = line:match("%(score ([%d.]+) over")
    end
    table.sort(scores)
    return table.concat(scores, ",")
end

do
    local ctx = withSources(loadUpgrade())
    ctx.bagUpdate()
    ctx.bagLinks["0:1"] = "|Hitem:1::::::::40:::1::|h"
    ctx.bagLinks["0:2"] = "|Hitem:1::::::::40:::2::|h"
    ctx.bagTips["0:1"] = { "Plate Chest of the Monkey", ctx.strength(20) }
    ctx.bagTips["0:2"] = { "Plate Chest of the Bear", ctx.strength(40) }
    local out = ctx.loot(1, 1)
    check("sources: two suffix variants of one id are judged apart", lineScores(out), "40.0")
    check("sources: the line names the bag item's own link", out[1],
        "Tandem: upgrade for Chest: |Hitem:1::::::::40:::2::|h (score 40.0 over 30.0)")
end

do
    local ctx = withSources(loadUpgrade())
    ctx.bagUpdate()
    ctx.equipped[5] = secret()
    check("sources: a bag item behind an unknown worn item prints nothing yet", #ctx.loot(1), 0)
    check("sources: another item is waited on", ctx.addon.Upgrade.Better(900), nil)
    ctx.equipped[5] = "|cff0070dd|Hitem:3::::::::::::::|h[Leather Vest]|h|r"
    ctx.cache[900] = { "Late Plate", nil, 4, 60 }
    local from = #ctx.printed
    ctx.fire("GET_ITEM_INFO_RECEIVED", 900, true)
    check("sources: any waiting item's info judges an untied pending item again", ctx.since(from)[1],
        upgradeLine("Chest", 1, BLUE, 45, 30))
    ctx.fire("GET_ITEM_INFO_RECEIVED", 900, true)
    check("sources: the untied item is judged once", #ctx.since(from), 1)
end

do
    local ctx = withSources(loadUpgrade())
    ctx.bagUpdate()
    ctx.bagLinks["0:1"] = "|Hitem:900::::::::40:::1::|h"
    ctx.bagLinks["0:2"] = "|Hitem:900::::::::40:::2::|h"
    ctx.bagTips["0:1"] = { "Late Plate of the Bear", ctx.strength(60) }
    ctx.bagTips["0:2"] = { "Late Plate of the Monkey", ctx.strength(50) }
    check("sources: two loading variants print nothing yet", #ctx.loot(900, 900), 0)
    ctx.cache[900] = { "Late Plate", nil, 4, 60 }
    local from = #ctx.printed
    ctx.fire("GET_ITEM_INFO_RECEIVED", 900, true)
    check("sources: one item info judges both waiting variants once", lineScores(ctx.since(from)), "50.0,60.0")
    ctx.fire("GET_ITEM_INFO_RECEIVED", 900, true)
    check("sources: the item info again prints nothing", #ctx.since(from), 2)
end

do
    local ctx = withSources(loadTooltip())
    local link = itemLink(1)
    ctx.linkTips[link] = { "Plate Chest of the Monkey", ctx.strength(20) }
    check("sources: the tooltip judges its hyperlink", ctx.text({ id = 1, hyperlink = link }), "")
    check("sources: the tooltip without a hyperlink judges the id", ctx.text({ id = 1 }),
        "Tandem: upgrade over what you wear (score 45.0 over 30.0)")
end

do
    local ctx = withSources(loadItemBorders())
    ctx.bagLinks["0:1"] = itemLink(1)
    ctx.bagTips["0:1"] = { "Plate Chest of the Monkey", ctx.strength(10) }
    local _, b = ctx.classic(1, 0, { 1, 1 }, 2)
    ctx.bagUpdate()
    check("sources: a bag border judges the slot's item", ctx.border(b[1]), "none")
    check("sources: a slot without a link falls back to the id", ctx.border(b[2]), "red")
end

do
    local ctx = withSources(loadLootBorders({ buttons = true }))
    ctx.links[1], ctx.links[2] = itemLink(1), "|cffffffff|Hitem:1::::::::60:::2::|h[Item 1]|h|r"
    ctx.linkTips[itemLink(1)] = { "Plate Chest of the Monkey", ctx.strength(10) }
    ctx.fire("PLAYER_LOGIN")
    ctx.fire("LOOT_OPENED")
    check("sources: a loot border judges the slot's link", ctx.border(ctx.buttons[1]), "none")
    check("sources: a link without lines falls back to the id", ctx.border(ctx.buttons[2]), "red")
end

-- Layout: the Tandem Edit Mode layout and /tandem layout (stage 12, U2, D2, D4).
local LAYOUT_ENUM = {
    EditModeSystem = { ActionBar = 0, UnitFrame = 3, ChatFrame = 9, StatusTrackingBar = 14 },
    EditModeStatusTrackingBarSystemIndices = { StatusTrackingBar1 = 1, StatusTrackingBar2 = 2 },
    EditModeActionBarSystemIndices = { MainBar = 1, Bar2 = 2, Bar3 = 3, RightBar1 = 4, RightBar2 = 5, ExtraBar1 = 6,
        ExtraBar2 = 7, ExtraBar3 = 8 },
    EditModeActionBarSetting = { Orientation = 0, NumRows = 1, NumIcons = 2, IconSize = 3, VisibleSetting = 5,
        HideBarArt = 6 },
    ActionBarVisibleSetting = { Always = 0, Hidden = 3 },
    EditModeUnitFrameSystemIndices = { Player = 1, Target = 2, Focus = 3, Party = 4, Raid = 5 },
    EditModeLayoutType = { Preset = 0, Account = 1, Character = 2 },
    EditModeChatFrameSetting = { WidthHundreds = 0, WidthTensAndOnes = 1, HeightHundreds = 2, HeightTensAndOnes = 3 },
}

local function copyTable(v)
    if type(v) ~= "table" then
        return v
    end
    local out = {}
    for k, x in pairs(v) do
        out[k] = copyTable(x)
    end
    return out
end

-- LAYOUT_ENUM plus the micro menu, minimap and aura frame systems some clients add (D12).
local function cornerEnum()
    local e = copyTable(LAYOUT_ENUM)
    e.EditModeSystem.MicroMenu, e.EditModeSystem.Minimap, e.EditModeSystem.AuraFrame = 10, 11, 12
    e.EditModeSystem.ObjectiveTracker = 13
    e.EditModeSystem.DamageMeter = 15
    e.EditModeAuraFrameSystemIndices = { BuffFrame = 1, DebuffFrame = 2 }
    return e
end

-- A saved layout with eight action bars, five unit frames (player, target, focus, party, raid) and the chat frame, all
-- moved by the player.
local function editLayout(name, layoutType)
    local systems = {}
    local function at(x)
        return { point = "CENTER", relativeTo = "UIParent", relativePoint = "CENTER", offsetX = x, offsetY = 0 }
    end
    for i = 1, 8 do
        systems[#systems + 1] = { system = 0, systemIndex = i, isInDefaultPosition = false, anchorInfo = at(i),
            anchorInfo2 = at(0), settings = { { setting = 1, value = 2 }, { setting = 3, value = 5 } } }
    end
    for i = 1, 5 do
        systems[#systems + 1] = { system = 3, systemIndex = i, isInDefaultPosition = true, anchorInfo = at(10 * i),
            settings = {} }
    end
    systems[#systems + 1] = { system = 9, systemIndex = 1, anchorInfo = at(99), settings = {} }
    for _, s in ipairs({ { 10, 1 }, { 11, 1 }, { 12, 1 }, { 12, 2 }, { 13, 1 }, { 14, 1 }, { 14, 2 }, { 15, 1 } }) do
        systems[#systems + 1] = { system = s[1], systemIndex = s[2], anchorInfo = at(99), settings = {} }
    end
    return { layoutName = name or "view", layoutType = layoutType or 1, systems = systems }
end

-- Loads the addon with a stubbed Edit Mode: state.layouts is what GetLayouts returns (copied), state.active the active
-- index (the two presets first). Frames record alpha, mouse, and every Hide/Show/SetPoint call in state.touched.
-- opts.db is TandemDB, opts.env adds globals, opts.locale the locale, opts.frames more fake Blizzard frame names,
-- opts.widgets goes to loadAddon, opts.sizes = { name = { width, height } } gives frames a size, opts.coords the
-- minimapShowPlayerCoords CVar (state.coords; absent when nil), opts.name the character's name (on realm "Realm";
-- unknown when nil). Returns ctx with
-- addon, printed, fire, state, env, run(msg).
local function loadLayout(opts)
    opts = opts or {}
    local state = { layouts = opts.layouts or { editLayout() }, active = opts.active or 3, saved = 0, activated = {},
        combat = false, touched = {}, cvar = opts.tot or "0", coords = opts.coords, frames = {} }
    local presetList = { editLayout("Modern", 0), editLayout("Classic", 0) }
    for i = 3, opts.presets or 2 do
        presetList[i] = editLayout("Preset" .. i, 0)
    end
    local function frame(name)
        local f = { alpha = 1, mouse = true }
        function f.GetAlpha(self) return self.alpha end
        function f.SetAlpha(self, a) self.alpha = a end
        function f.IsMouseEnabled(self) return self.mouse end
        function f.EnableMouse(self, m) self.mouse = m end
        for _, method in ipairs({ "Hide", "Show", "SetPoint", "ClearAllPoints", "SetParent" }) do
            f[method] = function() state.touched[#state.touched + 1] = name .. ":" .. method end
        end
        state.frames[name] = f
        return f
    end
    local env = {
        Enum = copyTable(LAYOUT_ENUM),
        InCombatLockdown = function() return state.combat end,
        hooksecurefunc = function() state.hooked = true end,
        GetCVar = function(name)
            if name == "showTargetOfTarget" then
                return state.cvar
            end
            return name == "minimapShowPlayerCoords" and state.coords or nil
        end,
        SetCVar = function(name, v)
            if name == "showTargetOfTarget" then
                state.cvar = v
            elseif name == "minimapShowPlayerCoords" then
                state.coords = v
            end
        end,
        C_EditMode = {
            GetLayouts = function()
                return { activeLayout = state.active, layouts = copyTable(state.layouts) }
            end,
            SaveLayouts = function(info)
                state.saved = state.saved + 1
                state.savedActive = info.activeLayout
                state.layouts = copyTable(info.layouts)
            end,
            SetActiveLayout = function(i)
                state.activated[#state.activated + 1] = i
                state.active = i
            end,
        },
        EditModeManagerFrame = {
            GetActiveLayoutInfo = function()
                if state.unknown then
                    return nil
                end
                if state.active <= #presetList then
                    return copyTable(presetList[state.active])
                end
                return copyTable(state.layouts[state.active - #presetList])
            end,
        },
        EditModePresetLayoutManager = { GetCopyOfPresetLayouts = function() return copyTable(presetList) end },
    }
    if opts.name then
        env.UnitName = function() return opts.name end
        env.GetRealmName = function() return "Realm" end
    end
    for _, name in ipairs({ "MainActionBar", "MultiBarBottomLeft", "MultiBarBottomRight", "MultiBarRight",
        "MultiBarLeft", "MultiBar5", "MultiBar6", "MultiBar7", "PlayerFrame", "TargetFrame", "ChatFrame1" }) do
        env[name] = frame(name)
    end
    for _, name in ipairs(opts.frames or {}) do
        env[name] = frame(name)
    end
    for name, size in pairs(opts.sizes or {}) do
        env[name] = env[name] or frame(name)
        env[name].GetWidth = function() return size[1] end
        env[name].GetHeight = function() return size[2] end
    end
    for k, v in pairs(opts.env or {}) do
        env[k] = v
    end
    local addon, printed, realEnv, fire, frameObj = loadWithDB(opts.db, opts.locale or "enUS",
        { env = env, rejectEvents = opts.rejectEvents, widgets = opts.widgets })
    local ctx = { addon = addon, printed = printed, fire = fire, state = state, env = realEnv, frame = frameObj }
    function ctx.run(msg)
        return table.concat(run(addon, printed, msg), "|")
    end
    return ctx
end

local function systemOf(info, system, index)
    for _, s in ipairs(info.systems) do
        if s.system == system and s.systemIndex == index then
            return s
        end
    end
end

local function anchorText(s)
    local a = s.anchorInfo
    return ("%s %s %s %s %s"):format(a.point, a.relativeTo, a.relativePoint, a.offsetX, a.offsetY)
end

local function settingOf(s, id)
    for _, row in ipairs(s.settings) do
        if row.setting == id then
            return row.value
        end
    end
end

local function savedTandem(state)
    for _, l in ipairs(state.layouts) do
        if l.layoutName == "Tandem" and l.layoutType == 1 then
            return l
        end
    end
end

-- Schema 7 (D4), now 8: a v6 db gains the layout key silently, keeping its weights (under the bare name) and trainers.
do
    local weights = { ["Thrall-Realm"] = { spec = 2, overrides = { [2] = { str = 2.5 } } } }
    local trainers = { MAGE = { [116] = { level = 4, rank = 1 } } }
    local _, printed, env = loadWithDB({ schemaVersion = 6, weights = copyTable(weights),
        trainers = copyTable(trainers) })
    check("schema 7: v6 db migrates", env.TandemDB.schemaVersion, 11)
    check("schema 7: v6 db keeps weights, trainers, gains layout", dump(env.TandemDB),
        dump({ schemaVersion = 11, weights = { Thrall = weights["Thrall-Realm"] }, trainers = trainers, layout = {} }))
    check("schema 7: v6 migration prints only the load line", table.concat(printed, "|"), "Tandem loaded")
end

do
    local layout = { on = true, previous = { name = "view", type = 1 }, tot = "0" }
    local addon, printed, env = loadWithDB({ schemaVersion = 11, layout = copyTable(layout) })
    check("schema 7: a valid layout is kept", dump(env.TandemDB.layout), dump(layout))
    check("schema 7: a valid layout prints only the load line", #printed, 1)
    check("schema 7: Store.Layout reads it", addon.Store.Layout().previous.name, "view")

    printed, env = select(2, loadWithDB({ schemaVersion = 11, layout = { on = "yes", previous = { name = "", type = 1 },
        tot = 1, extra = true } }))
    check("schema 7: bad layout fields are dropped", dump(env.TandemDB.layout), "{}")
    check("schema 7: bad layout fields are counted", printed[2], "Tandem: dropped 4 invalid or unused saved entries")
    addon, printed, env = loadWithDB({ schemaVersion = 11, layout = "bad" })
    check("schema 7: a non-table layout becomes empty", dump(env.TandemDB.layout), "{}")
    check("schema 7: a non-table layout is counted", printed[2], "Tandem: dropped 1 invalid or unused saved entries")

    local Store = addon.Store
    check("SetLayout: on", Store.SetLayout("on", true) and Store.Layout().on, true)
    check("SetLayout: rejects a non-boolean on", Store.SetLayout("on", 1), false)
    check("SetLayout: rejects an unknown field", Store.SetLayout("rows", 3), false)
    check("SetLayout: rejects a 65-character name", Store.SetLayout("previous", { name = ("x"):rep(65), type = 1 }),
        false)
    check("SetLayout: rejects a fractional type", Store.SetLayout("previous", { name = "a", type = 1.5 }), false)
    local prev = { name = "a", type = 2, extra = 1 }
    Store.SetLayout("previous", prev)
    check("SetLayout: previous is copied clean", dump(Store.Layout().previous), dump({ name = "a", type = 2 }))
    check("SetLayout: nil clears", Store.SetLayout("previous", nil) and Store.Layout().previous, nil)

    local newer = loadWithDB({ schemaVersion = 12, layout = { on = true } }).Store
    check("SetLayout: a newer db is not written", newer.SetLayout("on", false), false)
    check("SetLayout: a newer db reads as off", newer.Layout().on, nil)
end

-- On and off: the Tandem layout per D2, previous by name and type, ToT CVar.
do
    local ctx = loadLayout({ layouts = { editLayout("view"), editLayout("view", 2) }, active = 4,
        frames = { "MainMenuBarLeftEndCap" } })
    local changes = {}
    ctx.addon.Layout.OnChange(function(on) changes[#changes + 1] = tostring(on) end)
    local before = #ctx.printed
    check("layout state: off at first", ctx.run("layout"), "Tandem: layout off")
    check("layout on: reply", ctx.run("layout on"), "Tandem: layout on")
    check("layout on: prints only the replies", #ctx.printed - before, 2)
    local state, Store = ctx.state, ctx.addon.Store
    check("layout on: saved once, activates presets + index", state.saved .. " " .. table.concat(state.activated, ","),
        "1 4")
    check("layout on: inserted after the account layout, before the character one",
        state.layouts[2].layoutName .. " " .. state.layouts[3].layoutType, "Tandem 2")
    check("layout on: previous by name and type", dump(Store.Layout().previous), dump({ name = "view", type = 2 }))
    check("layout on: stored on", Store.Layout().on, true)
    check("layout on: IsOn and IsActive", tostring(ctx.addon.Layout.IsOn()) .. " "
        .. tostring(ctx.addon.Layout.IsActive()), "true true")
    check("layout on: ToT CVar set", state.cvar, "1")
    check("layout on: old ToT CVar saved", Store.Layout().tot, "0")
    check("layout on: listeners told", table.concat(changes, ","), "true")
    local t = savedTandem(state)
    local main = systemOf(t, 0, 1)
    check("layout on: main bar on top of the stack", anchorText(main), "BOTTOM MultiBarBottomLeft TOP 0 2")
    check("layout on: main bar not default, one anchor", tostring(main.isInDefaultPosition) .. " "
        .. tostring(main.anchorInfo2), "false nil")
    check("layout on: main bar one row of 12", settingOf(main, 0) .. " " .. settingOf(main, 1) .. " "
        .. settingOf(main, 2), "0 1 12")
    check("layout on: other bar settings kept", settingOf(main, 3), 5)
    check("layout on: main bar art (gryphons) hidden by Edit Mode", settingOf(main, 6), 1)
    check("layout on: classic end caps faded too", ctx.state.frames.MainMenuBarLeftEndCap.alpha, 0)
    check("layout on: bar 2 on bar 3", anchorText(systemOf(t, 0, 2)), "BOTTOM MultiBarBottomRight TOP 0 2")
    check("layout on: bar 2 always shown", settingOf(systemOf(t, 0, 2), 5), 0)
    check("layout on: bar 3 at the bottom centre with XP room", anchorText(systemOf(t, 0, 3)),
        "BOTTOM UIParent BOTTOM 0 8")
    check("layout on: Blizzard's XP and reputation bars along the bottom edge", anchorText(systemOf(t, 14, 1))
        .. " | " .. anchorText(systemOf(t, 14, 2)), "BOTTOM UIParent BOTTOM 0 0 | BOTTOM UIParent BOTTOM 0 17")
    for i = 4, 8 do
        check("layout on: bar index " .. i .. " hidden by Edit Mode", settingOf(systemOf(t, 0, i), 5), 3)
    end
    check("layout on: player frame in the unit row, left of centre", anchorText(systemOf(t, 3, 1)),
        "BOTTOMRIGHT UIParent BOTTOM -120 192")
    check("layout on: target frame in the unit row, right of centre", anchorText(systemOf(t, 3, 2)),
        "BOTTOMLEFT UIParent BOTTOM 120 192")
    check("layout on: focus untouched", systemOf(t, 3, 3).isInDefaultPosition, true)
    check("layout on: party and raid untouched in dps", tostring(systemOf(t, 3, 4).isInDefaultPosition) .. " "
        .. tostring(systemOf(t, 3, 5).isInDefaultPosition), "true true")
    check("layout on: TargetFrame not faded in dps", ctx.state.frames.TargetFrame.alpha, 1)
    check("layout on: chat bottom-left", anchorText(systemOf(t, 9, 1)), "BOTTOMLEFT UIParent BOTTOMLEFT 16 8")
    check("layout on: chat 380x120 by its size settings", settingOf(systemOf(t, 9, 1), 0) .. " "
        .. settingOf(systemOf(t, 9, 1), 1) .. " " .. settingOf(systemOf(t, 9, 1), 2) .. " "
        .. settingOf(systemOf(t, 9, 1), 3), "3 80 1 20")
    for _, sys in ipairs({ 10, 11, 12 }) do
        check("layout on: corner system " .. sys .. " untouched", systemOf(t, sys, 1).anchorInfo.offsetX, 99)
    end
    check("layout on: copied from the character view", state.layouts[1].systems[1].anchorInfo.offsetX, 1)
    check("layout: UnitRow is the XP room, three 40px bars, two gaps and the lift; spread 120",
        table.concat({ ctx.addon.Layout.UnitRow() }, " "), "192 120")
    check("layout state: on", ctx.run("layout"), "Tandem: layout on")

    check("layout reapply: ok", ctx.run("layout on"), "Tandem: layout on")
    check("layout reapply: replaces, keeps previous", #state.layouts .. " " .. Store.Layout().previous.type, "3 2")
    check("layout reapply: keeps the first ToT value", Store.Layout().tot, "0")

    check("layout off: reply", ctx.run("layout off"), "Tandem: layout off; your previous layout is back")
    check("layout off: the character view by name and type", state.active, 5)
    check("layout off: ToT CVar restored", state.cvar, "0")
    check("layout off: state cleared", dump(Store.Layout()), "{}")
    check("layout off: listeners told", table.concat(changes, ","), "true,true,false")
    check("layout off: Tandem kept saved", savedTandem(state) ~= nil, true)
    local n = #state.activated
    check("layout off again: nothing to restore", ctx.run("layout off") .. " " .. #state.activated - n,
        "Tandem: layout off; your previous layout is back 0")
    check("layout: no frame hidden, shown, moved or hooked", #state.touched .. " " .. tostring(state.hooked), "0 nil")
    for _, msg in ipairs({ "layout maybe", "layout on off" }) do
        check("layout: usage for " .. msg, run(ctx.addon, ctx.printed, msg)[1], "Tandem commands:")
    end
end

-- Corners (D12): micro menu, minimap and buffs move only when the client's Edit Mode has their systems; chat keeps its
-- size without the size settings.
do
    local ctx = loadLayout({ env = { Enum = cornerEnum() }, frames = { "MinimapCluster" } })
    ctx.run("layout on")
    local t = savedTandem(ctx.state)
    check("layout corners: micro menu bottom-right", anchorText(systemOf(t, 10, 1)),
        "BOTTOMRIGHT UIParent BOTTOMRIGHT -12 4")
    check("layout corners: quest tracker left where the player has it", systemOf(t, 13, 1).anchorInfo.offsetX, 99)
    check("layout corners: damage meter left where the player has it", systemOf(t, 15, 1).anchorInfo.offsetX, 99)
    check("layout: MicroRoom is the micro menu's 40px, its 4px gap and 8px clear", ctx.addon.Layout.MicroRoom(), 52)
    check("layout corners: minimap top-right", anchorText(systemOf(t, 11, 1)), "TOPRIGHT UIParent TOPRIGHT -16 -16")
    check("layout corners: buffs left of the minimap", anchorText(systemOf(t, 12, 1)),
        "TOPRIGHT MinimapCluster TOPLEFT -8 0")
    check("layout corners: debuffs untouched", systemOf(t, 12, 2).anchorInfo.offsetX, 99)
    check("layout corners: no frame moved directly", #ctx.state.touched, 0)

    ctx = loadLayout({ env = { Enum = cornerEnum() } })
    ctx.run("layout on")
    t = savedTandem(ctx.state)
    check("layout corners: buffs untouched without the minimap frame", systemOf(t, 12, 1).anchorInfo.offsetX, 99)
    check("layout corners: minimap still moved", anchorText(systemOf(t, 11, 1)), "TOPRIGHT UIParent TOPRIGHT -16 -16")

    local noMinimap = cornerEnum()
    noMinimap.EditModeSystem.Minimap = nil
    ctx = loadLayout({ env = { Enum = noMinimap }, frames = { "MinimapCluster" } })
    ctx.run("layout on")
    t = savedTandem(ctx.state)
    check("layout corners: no minimap system leaves the minimap and buffs",
        systemOf(t, 11, 1).anchorInfo.offsetX .. " " .. systemOf(t, 12, 1).anchorInfo.offsetX, "99 99")
    check("layout corners: micro menu still moved", anchorText(systemOf(t, 10, 1)),
        "BOTTOMRIGHT UIParent BOTTOMRIGHT -12 4")

    local noMicro = cornerEnum()
    noMicro.EditModeSystem.MicroMenu = nil
    ctx = loadLayout({ env = { Enum = noMicro }, sizes = { MicroMenuContainer = { 250, 30 } } })
    ctx.run("layout on")
    t = savedTandem(ctx.state)
    check("layout: no micro menu system keeps no room under the bag row", ctx.addon.Layout.MicroRoom(), 0)
    check("layout corners: no micro menu system leaves the micro menu, quest tracker and damage meter",
        systemOf(t, 10, 1).anchorInfo.offsetX .. " " .. systemOf(t, 13, 1).anchorInfo.offsetX .. " "
        .. systemOf(t, 15, 1).anchorInfo.offsetX, "99 99 99")

    local noSize = copyTable(LAYOUT_ENUM)
    noSize.EditModeChatFrameSetting = nil
    noSize.EditModeSystem.ChatFrame = nil
    ctx = loadLayout({ env = { Enum = noSize } })
    check("layout corners: no chat system still turns on", ctx.run("layout on"), "Tandem: layout on")
    check("layout corners: chat left alone", systemOf(savedTandem(ctx.state), 9, 1).anchorInfo.offsetX, 99)

    noSize = copyTable(LAYOUT_ENUM)
    noSize.EditModeChatFrameSetting = nil
    ctx = loadLayout({ env = { Enum = noSize } })
    ctx.run("layout on")
    local chat = systemOf(savedTandem(ctx.state), 9, 1)
    check("layout corners: chat moved without size settings", anchorText(chat) .. " " .. #chat.settings,
        "BOTTOMLEFT UIParent BOTTOMLEFT 16 8 0")
end

-- Narrow screens (D12, D13 fit): the chat stays beside the bars, narrows to the room left, else goes above the band
-- and the unit frames over it; the micro menu is bottom-right whatever the width.
do
    local function corners(uiWidth, measured, barWidth)
        local sizes = { UIParent = { uiWidth, 768 }, MultiBarBottomRight = barWidth and { barWidth, 40 } or nil }
        if measured then
            sizes.MultiBarBottomRight, sizes.MultiBarBottomLeft = { 500, 45 }, { 500, 45 }
            sizes.MainActionBar, sizes.PlayerFrame, sizes.TargetFrame = { 500, 45 }, { 230, 90 }, { 230, 90 }
            sizes.TargetFrameToT, sizes.MicroMenuContainer = { 90, 40 }, { 250, 40 }
        end
        local ctx = loadLayout({ env = { Enum = cornerEnum() }, sizes = sizes })
        ctx.run("layout on")
        local t = savedTandem(ctx.state)
        local chat = systemOf(t, 9, 1)
        return anchorText(chat) .. " " .. (settingOf(chat, 0) * 100 + settingOf(chat, 1)),
            anchorText(systemOf(t, 10, 1))
    end
    local chat, micro = corners(1920)
    check("layout fit 1920: chat bottom-left at full width", chat, "BOTTOMLEFT UIParent BOTTOMLEFT 16 8 380")
    check("layout fit 1920: micro menu bottom-right", micro, "BOTTOMRIGHT UIParent BOTTOMRIGHT -12 4")
    chat = corners(1366)
    check("layout fit 1366: chat keeps its full width beside the bars", chat,
        "BOTTOMLEFT UIParent BOTTOMLEFT 16 8 380")
    chat = corners(1200)
    check("layout fit 1200: chat narrowed to the room left", chat, "BOTTOMLEFT UIParent BOTTOMLEFT 16 8 327")
    chat, micro = corners(1024)
    check("layout fit 1024: chat above the band and the unit frames", chat,
        "BOTTOMLEFT UIParent BOTTOMLEFT 16 300 380")
    check("layout fit 1024: micro menu still bottom-right", micro, "BOTTOMRIGHT UIParent BOTTOMRIGHT -12 4")
    chat = corners(1366, true)
    check("layout fit measured 1366: chat beside the measured bars", chat, "BOTTOMLEFT UIParent BOTTOMLEFT 16 8 380")
    chat = corners(1200, false, 45)
    check("layout fit 1200: a narrow measured bar 3 counts as one row of 12", chat,
        "BOTTOMLEFT UIParent BOTTOMLEFT 16 8 327")
    chat = corners(1024, true)
    check("layout fit measured 1024: chat above the measured band and unit frames", chat,
        "BOTTOMLEFT UIParent BOTTOMLEFT 16 305 380")
end

do
    local ctx = loadLayout({ active = 2, tot = "1" })
    ctx.run("layout on")
    check("layout preset: previous is the preset", dump(ctx.addon.Store.Layout().previous),
        dump({ name = "Classic", type = 0 }))
    check("layout preset: ToT already on is saved as it was", ctx.addon.Store.Layout().tot, "1")
    ctx.run("layout off")
    check("layout preset: off picks the preset index", ctx.state.active, 2)
    check("layout preset: ToT left on", ctx.state.cvar, "1")
end

-- Healer mode (U1, D2, D3): per character; party and raid frames above the unit row, the target frame faded, the
-- target of target hidden; dps keeps today's layout.
local function withoutGroups(t)
    local out = copyTable(t)
    for i = #out.systems, 1, -1 do
        local s = out.systems[i]
        if s.system == 3 and (s.systemIndex == 4 or s.systemIndex == 5) then
            table.remove(out.systems, i)
        end
    end
    return dump(out)
end

do
    local dps = loadLayout({ name = "Tank", tot = "1" })
    dps.run("layout on")
    local dpsLayout = savedTandem(dps.state)

    local ctx = loadLayout({ name = "Healer", tot = "1" })
    local Layout, Store, state = ctx.addon.Layout, ctx.addon.Store, ctx.state
    local changes = {}
    Layout.OnChange(function(on) changes[#changes + 1] = tostring(on) end)
    check("heal: dps by default", Layout.Mode(), "dps")
    check("heal: SetMode while off only saves", tostring(Layout.SetMode("heal")) .. " " .. state.saved .. " "
        .. #state.activated .. " " .. #changes, "true 0 0 0")
    check("heal: the mode is saved per character", dump(ctx.env.TandemDB.modes), dump({ ["Healer"] = "heal" }))
    check("heal: Mode reads it", Layout.Mode(), "heal")
    check("heal: on", ctx.run("layout on"), "Tandem: layout on")
    local t = savedTandem(state)
    check("heal: party frames above the unit row", anchorText(systemOf(t, 3, 4)), "BOTTOM UIParent BOTTOM 0 292")
    check("heal: raid frames share the anchor", anchorText(systemOf(t, 3, 5)), "BOTTOM UIParent BOTTOM 0 292")
    check("heal: player frame keeps its place", anchorText(systemOf(t, 3, 1)), "BOTTOMRIGHT UIParent BOTTOM -120 192")
    check("heal: target frame keeps its place", anchorText(systemOf(t, 3, 2)), "BOTTOMLEFT UIParent BOTTOM 120 192")
    check("heal: every other system as in dps", withoutGroups(t), withoutGroups(dpsLayout))
    local target = state.frames.TargetFrame
    check("heal: target frame faded, mouse off", target.alpha .. " " .. tostring(target.mouse), "0 false")
    check("heal: target of target hidden", state.cvar, "0")
    check("heal: built heal", Store.Layout().built, "heal")
    check("heal: the first ToT value saved", Store.Layout().tot, "1")

    check("heal to dps: SetMode while on applies", tostring(Layout.SetMode("dps")), "true")
    t = savedTandem(state)
    check("heal to dps: today's layout again", dump(t), dump(dpsLayout))
    check("heal to dps: target frame back", target.alpha .. " " .. tostring(target.mouse), "1 true")
    check("heal to dps: target of target shown", state.cvar, "1")
    check("heal to dps: built cleared, ToT kept", tostring(Store.Layout().built) .. " " .. Store.Layout().tot,
        "nil 1")
    check("heal to dps: the mode cleared", ctx.env.TandemDB.modes["Healer"], nil)
    check("heal to dps: listeners told", table.concat(changes, ","), "true,true")
    Layout.SetMode("heal")
    check("heal again: re-applied", Store.Layout().built .. " " .. state.cvar .. " " .. target.alpha, "heal 0 0")
    ctx.run("layout off")
    check("heal first then off: ToT back to its pre-Tandem value", state.cvar, "1")
    check("heal off: target frame back", target.alpha .. " " .. tostring(target.mouse), "1 true")
    check("heal off: state cleared", dump(Store.Layout()), "{}")

    ctx = loadLayout({ name = "Healer", tot = "1" })
    ctx.addon.Layout.SetMode("heal")
    ctx.run("layout on")
    ctx.run("layout off")
    check("heal turned on first: ToT restored on off", ctx.state.cvar, "1")

    ctx = loadLayout()
    check("heal: unknown character reads dps", ctx.addon.Layout.Mode(), "dps")
    check("heal: unknown character cannot save", table.concat({ tostring(ctx.addon.Layout.SetMode("heal")),
        select(2, ctx.addon.Layout.SetMode("heal")) }, " "), "false unknown")
end

-- Healer mode in combat waits for combat end; a failed apply leaves built as it was.
do
    local ctx = loadLayout({ name = "Healer" })
    local Layout, Store, state = ctx.addon.Layout, ctx.addon.Store, ctx.state
    ctx.run("layout on")
    state.combat = true
    local saved = state.saved
    check("heal combat: deferred", table.concat({ tostring(Layout.SetMode("heal")),
        select(2, Layout.SetMode("heal")) }, " "), "false combat")
    check("heal combat: nothing changed yet", (state.saved - saved) .. " " .. tostring(Store.Layout().built) .. " "
        .. state.cvar, "0 nil 1")
    state.combat = false
    ctx.fire("PLAYER_REGEN_ENABLED")
    check("heal combat: applied after combat", Store.Layout().built .. " " .. state.cvar .. " "
        .. anchorText(systemOf(savedTandem(state), 3, 4)), "heal 0 BOTTOM UIParent BOTTOM 0 292")

    ctx = loadLayout({ name = "Healer" })
    ctx.run("layout on")
    ctx.env.C_EditMode.SetActiveLayout = function() error("blocked") end
    check("heal failed: SetMode reports the error", select(2, ctx.addon.Layout.SetMode("heal")), "error")
    check("heal failed: built unchanged", ctx.addon.Store.Layout().built, nil)
end

-- An index enum the client lacks skips that system and never moves the player frame.
do
    for _, missing in ipairs({ { "Party" }, { "Raid" }, { "Party", "Raid" } }) do
        local e = copyTable(LAYOUT_ENUM)
        for _, name in ipairs(missing) do
            e.EditModeUnitFrameSystemIndices[name] = nil
        end
        local ctx = loadLayout({ name = "Healer", env = { Enum = e } })
        ctx.addon.Layout.SetMode("heal")
        ctx.run("layout on")
        local t = savedTandem(ctx.state)
        local what = table.concat(missing, "+")
        check("heal no " .. what .. ": player frame keeps its place", anchorText(systemOf(t, 3, 1)),
            "BOTTOMRIGHT UIParent BOTTOM -120 192")
        for i, name in ipairs({ "Party", "Raid" }) do
            local s = systemOf(t, 3, 3 + i)
            local want = e.EditModeUnitFrameSystemIndices[name] and "BOTTOM UIParent BOTTOM 0 292"
                or "CENTER UIParent CENTER " .. 10 * (3 + i) .. " 0"
            check(("heal no %s: %s"):format(what, name), anchorText(s), want)
        end
    end
end

-- Saved modes: only "heal" under a character key is kept; anything else is dropped and counted.
do
    local _, printed, env = loadWithDB({ schemaVersion = 11, weights = {}, trainers = {}, layout = { built = "dps" },
        modes = { ["A"] = "heal", ["B"] = "tank", ["C"] = "dps", [""] = "heal", [3] = "heal" } })
    check("heal db: valid modes kept", dump(env.TandemDB.modes), dump({ ["A"] = "heal" }))
    check("heal db: an invalid built dropped", env.TandemDB.layout.built, nil)
    check("heal db: invalid entries counted", printed[2], "Tandem: dropped 5 invalid or unused saved entries")
    printed, env = select(2, loadWithDB({ schemaVersion = 11, modes = "bad" }))
    check("heal db: a non-table modes dropped", tostring(env.TandemDB.modes) .. " " .. printed[2],
        "nil Tandem: dropped 1 invalid or unused saved entries")
    env = select(3, loadWithDB({ schemaVersion = 11, layout = { built = "heal" } }))
    check("heal db: built heal kept", env.TandemDB.layout.built, "heal")
end

-- Two characters on one account with different modes logging in alternately each get their own layout; a login that
-- finds built matching saves nothing; a failed rebuild at login leaves built as it was.
do
    local ctx = loadLayout({ name = "Healer", tot = "1" })
    ctx.addon.Layout.SetMode("heal")
    ctx.run("layout on")
    local function relog(name, prev, opts)
        opts = opts or {}
        local next = loadLayout({ name = name, db = prev.env.TandemDB, layouts = prev.state.layouts,
            active = prev.state.active, tot = prev.state.cvar, env = opts.env })
        if opts.prepare then
            opts.prepare(next)
        end
        next.fire("PLAYER_LOGIN")
        return next
    end
    local tank = relog("Tank", ctx)
    local t = savedTandem(tank.state)
    check("alternate tank: rebuilt for dps", tank.state.saved .. " " .. tostring(tank.addon.Store.Layout().built)
        .. " " .. tostring(systemOf(t, 3, 4).isInDefaultPosition), "1 nil true")
    check("alternate tank: ToT shown, target frame kept", tank.state.cvar .. " " .. tank.state.frames.TargetFrame.alpha,
        "1 1")
    local healer = relog("Healer", tank)
    t = savedTandem(healer.state)
    check("alternate healer: rebuilt for heal", healer.state.saved .. " " .. healer.addon.Store.Layout().built .. " "
        .. anchorText(systemOf(t, 3, 4)), "1 heal BOTTOM UIParent BOTTOM 0 292")
    check("alternate healer: ToT hidden, target frame faded", healer.state.cvar .. " "
        .. healer.state.frames.TargetFrame.alpha, "0 0")
    check("alternate healer: the pre-Tandem ToT kept", healer.addon.Store.Layout().tot, "1")
    local again = relog("Healer", healer)
    check("alternate healer again: built matches, nothing saved", again.state.saved .. " "
        .. again.state.frames.TargetFrame.alpha, "0 0")
    local failed = relog("Tank", again, { prepare = function(c)
        c.env.C_EditMode.SaveLayouts = function() error("blocked") end
    end })
    check("alternate failed: built unchanged", failed.addon.Store.Layout().built, "heal")
    check("alternate failed: still on, attached as built", tostring(failed.addon.Layout.IsOn()) .. " "
        .. failed.state.frames.TargetFrame.alpha, "true 0")
    failed.run("layout off")
    check("alternate failed: off restores the pre-Tandem ToT", failed.state.cvar, "1")
end

-- A rebuild at login that fails after saving is tried once per mismatch, not on every layout event.
do
    local ctx = loadLayout({ name = "Healer", layouts = { editLayout(), editLayout("Tandem") }, active = 4,
        db = { schemaVersion = 11, modes = { ["Healer"] = "heal" },
        layout = { on = true, previous = { name = "view", type = 1 }, tot = "0" } } })
    local tries = 0
    ctx.env.C_EditMode.SetActiveLayout = function()
        tries = tries + 1
        error("blocked")
    end
    ctx.fire("PLAYER_LOGIN")
    for _ = 1, 3 do
        ctx.fire("EDIT_MODE_LAYOUTS_UPDATED")
    end
    check("heal retry: a failing rebuild is tried once", tries .. " " .. ctx.state.saved, "1 1")
    check("heal retry: built unchanged, still on", tostring(ctx.addon.Store.Layout().built) .. " "
        .. tostring(ctx.addon.Layout.IsOn()), "nil true")
end

-- A layout an older build turned on from ToT "1" saved no value; off after heal still shows the target of target.
do
    local ctx = loadLayout({ name = "Healer", layouts = { editLayout(), editLayout("Tandem") }, active = 4, tot = "1",
        db = { schemaVersion = 11, layout = { on = true, previous = { name = "view", type = 1 } } } })
    ctx.fire("PLAYER_LOGIN")
    ctx.addon.Layout.SetMode("heal")
    check("heal old build: ToT hidden, \"1\" saved", ctx.state.cvar .. " " .. ctx.addon.Store.Layout().tot, "0 1")
    ctx.run("layout off")
    check("heal old build: off shows the target of target", ctx.state.cvar, "1")
end

-- Off after the player deleted or renamed a layout in Edit Mode.
do
    local ctx = loadLayout()
    ctx.run("layout on")
    ctx.state.layouts[1].layoutName = "renamed"
    ctx.run("layout off")
    check("layout fallback: a renamed previous picks the first preset", ctx.state.active, 1)
    check("layout fallback: renamed previous still restores ToT", ctx.state.cvar, "0")

    ctx = loadLayout()
    ctx.run("layout on")
    table.remove(ctx.state.layouts, 2)
    ctx.state.active = 1
    check("layout fallback: Tandem deleted, off still replies", ctx.run("layout off"),
        "Tandem: layout off; your previous layout is back")
    check("layout fallback: Tandem deleted restores the previous", ctx.state.active, 3)
    check("layout fallback: Tandem deleted restores ToT", ctx.state.cvar, "0")

    ctx = loadLayout()
    ctx.run("layout on")
    table.remove(ctx.state.layouts, 2)
    table.remove(ctx.state.layouts, 1)
    ctx.run("layout off")
    check("layout fallback: both gone pick the first preset", ctx.state.active, 1)
end

-- The per-type layout limit.
do
    local layouts = {}
    for i = 1, 5 do
        layouts[i] = editLayout("L" .. i)
    end
    local ctx = loadLayout({ layouts = layouts })
    check("layout full: reply", ctx.run("layout on"), "Tandem: no free account layout slot; delete one in Edit Mode")
    check("layout full: nothing saved, activated or stored", ctx.state.saved .. " " .. #ctx.state.activated .. " "
        .. tostring(ctx.addon.Store.Layout().on) .. " " .. ctx.state.cvar, "0 0 nil 0")
    layouts[5] = editLayout("Tandem")
    ctx = loadLayout({ layouts = copyTable(layouts) })
    check("layout full: an existing Tandem is reused", ctx.run("layout on"), "Tandem: layout on")
    check("layout full: activates the reused index", table.concat(ctx.state.activated, ",") .. " "
        .. #ctx.state.layouts, "7 5")
    ctx = loadLayout({ layouts = copyTable(layouts), env = { Constants = { EditModeConsts = {
        EditModeMaxLayoutsPerType = 4 } } } })
    check("layout full: the client's maximum is used", ctx.run("layout on"), "Tandem: layout on")
end

-- Combat: on and off wait for PLAYER_REGEN_ENABLED, with one line.
do
    local ctx = loadLayout()
    ctx.state.combat = true
    local before = #ctx.printed
    check("layout combat: on deferred", ctx.run("layout on"), "Tandem: the layout will change after combat")
    check("layout combat: nothing changed", ctx.state.saved .. " " .. #ctx.state.activated .. " "
        .. tostring(ctx.addon.Store.Layout().on), "0 0 nil")
    ctx.state.combat = false
    ctx.fire("PLAYER_REGEN_ENABLED")
    check("layout combat: applies after combat", table.concat(ctx.state.activated, ",") .. " "
        .. tostring(ctx.addon.Store.Layout().on), "4 true")
    check("layout combat: one line in all", #ctx.printed - before, 1)
    ctx.fire("PLAYER_REGEN_ENABLED")
    check("layout combat: runs once", #ctx.state.activated, 1)
    ctx.state.combat = true
    check("layout combat: off deferred", ctx.run("layout off"), "Tandem: the layout will change after combat")
    check("layout combat: still Tandem", ctx.state.active, 4)
    ctx.state.combat = false
    ctx.fire("PLAYER_REGEN_ENABLED")
    check("layout combat: restores after combat", ctx.state.active .. " " .. ctx.state.cvar, "3 0")
    ctx.state.combat = true
    ctx.run("layout on")
    ctx.run("layout off")
    ctx.state.combat = false
    ctx.fire("PLAYER_REGEN_ENABLED")
    check("layout combat: off cancels a deferred on", #ctx.state.activated, 2)
end

-- Without Edit Mode's hide-art setting, the main bar's gryphon end caps still fade and come back on off.
do
    local enumNoArt = copyTable(LAYOUT_ENUM)
    enumNoArt.EditModeActionBarSetting.HideBarArt = nil
    local ctx = loadLayout({ env = { Enum = enumNoArt } })
    local caps = { alpha = 1, mouse = true }
    function caps.GetAlpha(self) return self.alpha end
    function caps.SetAlpha(self, a) self.alpha = a end
    function caps.IsMouseEnabled(self) return self.mouse end
    function caps.EnableMouse(self, m) self.mouse = m end
    ctx.state.frames.MainActionBar.EndCaps = caps
    ctx.run("layout on")
    check("layout art: end caps faded without HideBarArt", caps.alpha, 0)
    ctx.run("layout off")
    check("layout art: end caps back on off", caps.alpha, 1)
end

-- The totem bar room (D13): a Shaman's top bar keeps Edit Mode's totem bar spot free; the rail and unit frames go above
-- it; other classes keep no room.
do
    local totem = { GetHeight = function() return 38 end }
    local ctx = loadLayout({ env = { MultiCastActionBarFrame = totem, UnitClass = function()
        return "Shaman", "SHAMAN"
    end }, sizes = { MainActionBar = { 498, 40 } } })
    check("totem room: Shaman keeps the totem bar spot above the main bar", ctx.addon.Layout.TotemRoom(), 68)
    ctx.run("layout on")
    local t = savedTandem(ctx.state)
    check("totem room: unit row above the totem bar", anchorText(systemOf(t, 3, 1)) .. " | "
        .. anchorText(systemOf(t, 3, 2)), "BOTTOMRIGHT UIParent BOTTOM -120 260 | BOTTOMLEFT UIParent BOTTOM 120 260")
    ctx = loadLayout({ env = { MultiCastActionBarFrame = totem, UnitClass = function()
        return "Mage", "MAGE"
    end } })
    check("totem room: other classes keep none", ctx.addon.Layout.TotemRoom(), 0)
    ctx = loadLayout({ env = { UnitClass = function() return "Shaman", "SHAMAN" end } })
    check("totem room: none without the totem bar", ctx.addon.Layout.TotemRoom(), 0)
end

-- The debug recorder (D13): off by default; on logs what modules pass to Debug.Log into TandemDebug; off stops
-- recording and keeps the log.
do
    local ctx = loadLayout({ env = { UIParent = {}, GetTime = function() return 12.5 end } })
    local env = ctx.env
    local Debug = ctx.addon.Debug
    check("debug: off by default", Debug.IsOn(), false)
    Debug.Log("ignored")
    check("debug: nothing logged while off", env.TandemDebug, nil)
    check("debug: on replies", ctx.run("debug on"), "Tandem: debug recording on; /reload saves it to disk")
    check("debug: on is saved", env.TandemDebug.on, true)
    Debug.Log("bags: opened")
    local log = env.TandemDebug.log
    check("debug: a line is time, combat and what", log[#log], "12.50 combat=false bags: opened")
    for _ = 1, 400 do
        Debug.Log("x")
    end
    check("debug: the log keeps the last 300 lines", #env.TandemDebug.log, 300)
    check("debug: off replies with the lines kept", ctx.run("debug off"),
        "Tandem: debug recording off (300 lines kept)")
    Debug.Log("x")
    check("debug: nothing logged after off", #env.TandemDebug.log, 300)
    check("debug: on again starts a fresh log", (ctx.run("debug on") and #env.TandemDebug.log), 1)
    for i = 1, 5 do
        Debug.LogTo("trace", "t" .. i, 3)
    end
    check("debug: a channel keeps its own last max lines", table.concat(env.TandemDebug.trace, " "),
        "12.50 combat=false t3 12.50 combat=false t4 12.50 combat=false t5")
    ctx.run("debug off")
    Debug.LogTo("trace", "t6", 3)
    check("debug: nothing goes to a channel while off", #env.TandemDebug.trace, 3)
    ctx.run("debug on")
    check("debug: bad argument prints usage", ctx.run("debug maybe"):match("^Tandem commands:") ~= nil, true)
    ctx.env.MainStatusTrackingBarContainer = { IsShown = function() return true end,
        IsVisible = function() return true end, GetAlpha = function() return 1 end }
    local xp = { GetName = function() return "MainMenuExpBar" end, GetBottom = function() return 30 end,
        IsVisible = function() return true end }
    local high = { GetName = function() return "Minimap" end, GetBottom = function() return 700 end,
        IsVisible = function() return true end }
    ctx.env.UIParent.GetChildren = function() return xp, high end
    ctx.run("debug snap")
    local text = table.concat(env.TandemDebug.log, "\n")
    check("debug snap: watched status bar logged",
        text:match("watch MainStatusTrackingBarContainer: shown true") ~= nil, true)
    check("debug snap: a missing watched frame says so", text:match("watch ReputationWatchBar: missing") ~= nil, true)
    check("debug snap: a visible frame in the bottom band is listed", text:match("frame MainMenuExpBar: ") ~= nil, true)
    check("debug snap: a frame high on screen is not", text:match("frame Minimap") == nil, true)
    ctx.run("layout on")
    check("debug snap: a layout change takes one",
        table.concat(env.TandemDebug.log, "\n"):match("snapshot layout on.*frame MainMenuExpBar") ~= nil, true)
end

-- Blocked actions: while recording, ADDON_ACTION_BLOCKED and ADDON_ACTION_FORBIDDEN go to the log and to
-- TandemDebug.blocked with the stack; debug on and off turn the client's taint log on and off.
do
    local cvars = {}
    local ctx = loadLayout({ env = { UIParent = {}, GetTime = function() return 3 end,
        debugstack = function() return "Interface/AddOns/Tandem/Rod.lua:1\nInterface/FrameXML/x.lua:2" end } })
    local env = ctx.env
    local setCVar = env.SetCVar
    env.SetCVar = function(name, v)
        cvars[name] = v
        setCVar(name, v)
    end
    check("blocked: both events registered",
        ctx.frame.registered.ADDON_ACTION_BLOCKED == true and ctx.frame.registered.ADDON_ACTION_FORBIDDEN == true, true)
    ctx.fire("ADDON_ACTION_BLOCKED", "Tandem", "UseAction()")
    check("blocked: nothing kept while off", env.TandemDebug, nil)
    ctx.run("debug on")
    check("blocked: debug on turns the taint log on", cvars.taintLog, "1")
    ctx.fire("ADDON_ACTION_FORBIDDEN", "Tandem", "PickupContainerItem()")
    local log = env.TandemDebug.log
    check("blocked: logged with addon and func", log[#log],
        "3.00 combat=false blocked ADDON_ACTION_FORBIDDEN addon=Tandem func=PickupContainerItem()")
    check("blocked: kept apart with the stack", env.TandemDebug.blocked[1],
        "3.00 blocked ADDON_ACTION_FORBIDDEN addon=Tandem func=PickupContainerItem() stack="
            .. "Interface/AddOns/Tandem/Rod.lua:1 | Interface/FrameXML/x.lua:2")
    for i = 1, 60 do
        ctx.fire("ADDON_ACTION_BLOCKED", "Tandem", "x" .. i)
    end
    check("blocked: the last 50 are kept", #env.TandemDebug.blocked, 50)
    ctx.run("debug off")
    check("blocked: debug off turns the taint log off", cvars.taintLog, "0")
end

-- Blocked dedupe (D1-D3): one line per key (event, func, first Tandem site outside the dispatch files) per window,
-- in combat until combat ends, out of combat 60 s; at combat end a "blocked x<n>" summary for keys seen again.
do
    local now, stack = 10, nil
    local function site(file, line)
        return '[string "@Interface/AddOns/Tandem/Tandem.lua"]:267: in function\n'
            .. '[string "@Interface/AddOns/Tandem/' .. file .. '.lua"]:' .. line .. ': in function'
    end
    local ctx = loadLayout({ env = { UIParent = {}, GetTime = function() return now end,
        debugstack = function() return stack end } })
    local env = ctx.env
    local function count(list, pattern)
        local n = 0
        for _, l in ipairs(list) do
            n = n + (l:match(pattern) and 1 or 0)
        end
        return n
    end
    stack = site("RangeText", 53)
    ctx.state.combat = true
    ctx.fire("ADDON_ACTION_BLOCKED", "Tandem", "UseAction()")
    check("blocked dedupe: recorder off logs nothing", env.TandemDebug, nil)
    ctx.run("debug on")
    for _ = 1, 30 do
        ctx.fire("ADDON_ACTION_BLOCKED", "Tandem", "IsItemInRange()")
    end
    local d = env.TandemDebug
    check("blocked dedupe: one full line in a fight", count(d.log, "blocked ADDON_ACTION_BLOCKED addon="), 1)
    check("blocked dedupe: one kept entry in a fight", #d.blocked, 1)
    stack = site("Rod", 9)
    ctx.fire("ADDON_ACTION_BLOCKED", "Tandem", "IsItemInRange()")
    check("blocked dedupe: another site gets its own line", count(d.log, "blocked ADDON_ACTION_BLOCKED addon="), 2)
    ctx.state.combat = false
    ctx.fire("PLAYER_REGEN_ENABLED")
    check("blocked dedupe: summary at combat end", count(d.log, "^.* blocked x30 at RangeText%.lua:53 %(ADDON_"), 1)
    check("blocked dedupe: summary kept apart",
        d.blocked[#d.blocked]:match("blocked x30 at RangeText%.lua:53 %(ADDON_ACTION_BLOCKED%)$") ~= nil, true)
    check("blocked dedupe: no summary for a key seen once", count(d.log, "blocked x1 "), 0)
    ctx.fire("ADDON_ACTION_BLOCKED", "Tandem", "IsItemInRange()")
    check("blocked dedupe: a new window logs again", count(d.log, "blocked ADDON_ACTION_BLOCKED addon="), 3)
    now = 50
    ctx.fire("ADDON_ACTION_BLOCKED", "Tandem", "IsItemInRange()")
    check("blocked dedupe: out of combat a repeat within 60 s is counted",
        count(d.log, "blocked ADDON_ACTION_BLOCKED addon="), 3)
    now = 71
    ctx.fire("ADDON_ACTION_BLOCKED", "Tandem", "IsItemInRange()")
    check("blocked dedupe: out of combat after 60 s logged again",
        count(d.log, "blocked ADDON_ACTION_BLOCKED addon="), 4)
    stack = "Interface/FrameXML/x.lua:2"
    ctx.fire("ADDON_ACTION_BLOCKED", "Tandem", "IsItemInRange()")
    ctx.fire("ADDON_ACTION_BLOCKED", "Tandem", "IsItemInRange()")
    ctx.state.combat = true
    ctx.run("debug on")
    ctx.fire("PLAYER_REGEN_ENABLED")
    check("blocked dedupe: debug on resets the counts", count(env.TandemDebug.log, "blocked x"), 0)
    ctx.state.combat = false
    ctx.fire("PLAYER_REGEN_ENABLED")
    stack = "[Interface/AddOns/Tandem/Store.lua]:563: in function <x>\n"
        .. "[Interface/AddOns/Tandem/RangeText.lua]:55: in function <y>"
    ctx.fire("ADDON_ACTION_BLOCKED", "Tandem", "IsItemInRange()")
    d = env.TandemDebug
    check("blocked dedupe: the bracket stack form gives the site",
        d.blocked[#d.blocked]:match("stack=%[Interface/AddOns/Tandem/Store") ~= nil, true)
    now = 200
    ctx.state.combat = true
    ctx.fire("ADDON_ACTION_BLOCKED", "Tandem", "IsItemInRange()")
    ctx.fire("ADDON_ACTION_BLOCKED", "Tandem", "IsItemInRange()")
    check("blocked dedupe: an expired out-of-combat window is not carried into combat",
        count(d.log, "blocked ADDON_ACTION_BLOCKED addon="), 2)
    ctx.state.combat = false
    ctx.fire("PLAYER_REGEN_ENABLED")
    check("blocked dedupe: the bracket form site in the summary", count(d.log, "blocked x2 at RangeText%.lua:55 "), 1)
end

-- The snapshot's minimap probe (D11): MinimapCluster and Minimap walked breadth first to depth 6, named nodes and
-- FontStrings with text logged as mmtree lines, minimap and coordinate CVars as mmcvar lines.
local unpack = rawget(table, "unpack") or rawget(_G, "unpack")
local function probeNode(spec)
    spec.children, spec.regions = spec.children or {}, spec.regions or {}
    local n = { spec = spec }
    function n.GetName() return spec.name end
    function n.GetObjectType() return spec.kind or "Frame" end
    function n.IsShown() return spec.shown ~= false end
    function n.GetText() return spec.text end
    if spec.raises then
        n.GetChildren = function() error("forbidden") end
    else
        n.GetChildren = function() return unpack(spec.children) end
    end
    n.GetRegions = function() return unpack(spec.regions) end
    return n
end

local function probeLog(env, snap)
    env.TandemDebug = { on = true, log = {} }
    snap("debug snap")
    local out = {}
    for _, l in ipairs(env.TandemDebug.log) do
        local m = l:match("^[%d.]+ combat=%a+   (mm%a+ .*)$")
        if m then
            out[#out + 1] = m
        end
    end
    return out
end

do
    local ctx = loadLayout({ env = { UIParent = {}, GetTime = function() return 1 end } })
    local env = ctx.env
    local coords = probeNode({ kind = "FontString", text = "37.0, 43.8" })
    local deep = probeNode({ regions = { coords } })
    local minimap = probeNode({ name = "Minimap", children = { probeNode({ children = { deep } }) } })
    local container = probeNode({ name = "MinimapContainer", children = { minimap } })
    local zone = probeNode({ kind = "FontString", text = "Elwynn |cffffffffForest|r" })
    local empty = probeNode({ kind = "FontString", text = "" })
    local odd = probeNode({ name = "OddFrame", raises = true, shown = false })
    env.MinimapCluster = probeNode({ name = "MinimapCluster", children = { container, odd },
        regions = { zone, empty } })
    env.Minimap = minimap
    local log = probeLog(env, ctx.run)
    check("mm probe: the named roots, children and regions",
        table.concat(log, "\n"), table.concat({
            "mmtree MinimapCluster Frame shown true text ",
            "mmtree Minimap Frame shown true text ",
            "mmtree MinimapCluster.MinimapContainer Frame shown true text ",
            "mmtree MinimapCluster.OddFrame Frame shown false text ",
            "mmtree MinimapCluster.r1 FontString shown true text Elwynn ||cffffffffForest||r",
            "mmtree Minimap.c1.c1.r1 FontString shown true text 37.0, 43.8",
        }, "\n"))

    -- Seven levels down is past the depth cap.
    local tip = probeNode({ kind = "FontString", text = "too deep" })
    local chain = tip
    for _ = 1, 6 do
        chain = probeNode({ children = { chain } })
    end
    env.MinimapCluster, env.Minimap = probeNode({ name = "MinimapCluster", children = { chain } }), nil
    log = probeLog(env, ctx.run)
    check("mm probe: nothing past depth 6", table.concat(log, "\n"), "mmtree MinimapCluster Frame shown true text ")

    local many = {}
    for i = 1, 100 do
        many[i] = probeNode({ name = "Named" .. i })
    end
    env.MinimapCluster = probeNode({ name = "MinimapCluster", children = many })
    log = probeLog(env, ctx.run)
    check("mm probe: at most 60 lines", #log .. " " .. log[60],
        "60 mmtree MinimapCluster.Named59 Frame shown true text ")

    local wide = {}
    for i = 1, 700 do
        wide[i] = probeNode({})
    end
    wide[700] = probeNode({ kind = "FontString", text = "past the cap" })
    env.MinimapCluster = probeNode({ children = wide })
    log = probeLog(env, ctx.run)
    check("mm probe: at most 600 nodes read", #log, 0)

    env.MinimapCluster = nil
    local cvars = { minimapShowCoords = "1", rotateMinimap = "0", showCoordinates = "1", nameplateShowAll = "1" }
    env.C_CVar = { GetCVar = function(n) return cvars[n] end }
    env.C_Console = { GetAllCommands = function()
        return { { command = "minimapShowCoords" }, { command = "nameplateShowAll" }, { command = "rotateMinimap" },
            { command = "showCoordinates" } }
    end }
    log = probeLog(env, ctx.run)
    check("mm probe: C_Console CVars with coord or minimap", table.concat(log, " "),
        "mmcvar minimapShowCoords=1 mmcvar rotateMinimap=0 mmcvar showCoordinates=1")
    env.C_Console, env.C_CVar = nil, nil
    env.ConsoleGetAllCommands = function() return { "MINIMAPZoom", "fooBar" } end
    env.GetCVar = function(n) return n == "MINIMAPZoom" and "2" or nil end
    log = probeLog(env, ctx.run)
    check("mm probe: ConsoleGetAllCommands and GetCVar", table.concat(log, " "), "mmcvar MINIMAPZoom=2")
    local lots = {}
    for i = 1, 40 do
        lots[i] = { command = "coord" .. i }
    end
    env.ConsoleGetAllCommands = function() return lots end
    log = probeLog(env, ctx.run)
    check("mm probe: at most 30 CVars", #log .. " " .. log[30], "30 mmcvar coord30=nil")

    env.ConsoleGetAllCommands, env.GetCVar = nil, nil
    env.C_Console = {}
    log = probeLog(env, ctx.run)
    local tail = env.TandemDebug.log[#env.TandemDebug.log]
    check("mm probe: no minimap, no console API: no lines, the snapshot still runs",
        #log .. " " .. tostring(tail:match("watch ") ~= nil), "0 true")
end

-- While debug is on, Lua errors reach TandemDebug.errors with their stack and locals, then the client's own handler.
do
    local shown = {}
    local handler = function(msg) shown[#shown + 1] = msg end
    local ctx = loadLayout({ env = { UIParent = {}, GetTime = function() return 3 end,
        geterrorhandler = function() return handler end,
        seterrorhandler = function(fn) handler = fn end,
        debugstack = function() return "Blizzard_TalentUI.lua:10\nnext" end,
        debuglocals = function() return "(*temporary)=1" end } })
    local env = ctx.env
    handler("before debug")
    check("errors: nothing recorded before debug on", env.TandemDebug, nil)
    ctx.run("debug on")
    handler("bad format")
    check("errors: recorded with stack and locals", env.TandemDebug.errors[1],
        "3.00 bad format stack=Blizzard_TalentUI.lua:10 | next locals=(*temporary)=1")
    check("errors: the client's handler still shows them", table.concat(shown, ","), "before debug,bad format")
    ctx.run("debug off")
    handler("after")
    check("errors: nothing recorded while off", #env.TandemDebug.errors, 1)
    for i = 1, 25 do
        env.TandemDebug.on = true
        handler("e" .. i)
    end
    check("errors: the last 20 are kept", #env.TandemDebug.errors .. " " .. env.TandemDebug.errors[20]:match("e%d+"),
        "20 e25")
end

-- Bars Edit Mode cannot hide fade instead, again after Edit Mode re-applies, and come back on off.
do
    local enumNoVisible = copyTable(LAYOUT_ENUM)
    enumNoVisible.ActionBarVisibleSetting = nil
    local ctx = loadLayout({ env = { Enum = enumNoVisible } })
    check("layout fade: EDIT_MODE_LAYOUTS_UPDATED registered", ctx.frame.registered.EDIT_MODE_LAYOUTS_UPDATED, true)
    local bar = ctx.state.frames.MultiBarRight
    ctx.fire("EDIT_MODE_LAYOUTS_UPDATED")
    check("layout fade: nothing while off", bar.alpha, 1)
    ctx.run("layout on")
    check("layout fade: faded and mouse off", bar.alpha .. " " .. tostring(bar.mouse), "0 false")
    check("layout fade: every other bar faded", ctx.state.frames.MultiBar7.alpha, 0)
    check("layout fade: the shown bars stay", ctx.state.frames.MultiBarBottomRight.alpha, 1)
    bar.alpha, bar.mouse = 1, true
    ctx.fire("EDIT_MODE_LAYOUTS_UPDATED")
    check("layout fade: re-faded on EDIT_MODE_LAYOUTS_UPDATED", bar.alpha .. " " .. tostring(bar.mouse), "0 false")
    bar.alpha = 1
    ctx.state.combat = true
    ctx.fire("EDIT_MODE_LAYOUTS_UPDATED")
    check("layout fade: not in combat", bar.alpha, 1)
    ctx.state.combat = false
    ctx.fire("PLAYER_REGEN_ENABLED")
    check("layout fade: after combat", bar.alpha, 0)
    ctx.state.frames.MultiBarLeft.alpha = 0.5
    ctx.run("layout off")
    check("layout fade: off restores alpha and mouse", bar.alpha .. " " .. tostring(bar.mouse), "1 true")
    check("layout fade: no frame hidden or hooked", #ctx.state.touched .. " " .. tostring(ctx.state.hooked), "0 nil")

    local exit
    ctx = loadLayout({ env = { Enum = copyTable(enumNoVisible), EventRegistry = {
        RegisterCallback = function(_, name, fn, owner) exit = name == "EditMode.Exit" and function() fn(owner) end end,
    } } })
    ctx.run("layout on")
    bar = ctx.state.frames.MultiBarRight
    bar.alpha = 1
    exit()
    check("layout fade: re-faded when Edit Mode closes", bar.alpha, 0)
    ctx.addon.Layout.Conceal("BagsBar")
    check("layout conceal: an unknown frame is skipped", bar.alpha, 0)

    ctx = loadLayout({ rejectEvents = { EDIT_MODE_LAYOUTS_UPDATED = true } })
    check("layout fade: an unknown event leaves the load working", ctx.run("layout on"), "Tandem: layout on")
end

-- D12: the client's minimap coordinates are hidden while the layout is on and restored when it goes off.
do
    local ctx = loadLayout({ coords = "1" })
    ctx.run("layout on")
    check("layout coords: on hides the client's coordinates", ctx.state.coords, "0")
    check("layout coords: on saves the old value", ctx.addon.Store.Layout().coords, "1")
    ctx.state.coords = "2"
    ctx.run("layout on")
    check("layout coords: reapply keeps the first value", ctx.addon.Store.Layout().coords, "1")
    ctx.run("layout off")
    check("layout coords: off restores the old value", ctx.state.coords, "1")
    check("layout coords: off clears the field", ctx.addon.Store.Layout().coords, nil)

    ctx = loadLayout({ coords = "0", layouts = { editLayout(), editLayout("Tandem") }, active = 4,
        db = { schemaVersion = 11, layout = { on = true, previous = { name = "view", type = 1 }, coords = "1" } } })
    ctx.fire("PLAYER_LOGIN")
    ctx.state.coords = "2"
    ctx.run("layout on")
    check("layout coords: a saved value survives a reload", ctx.addon.Store.Layout().coords, "1")
    ctx.run("layout off")
    check("layout coords: off after a reload restores the saved value", ctx.state.coords, "1")

    ctx = loadLayout({ coords = "1", layouts = { editLayout(), editLayout("Tandem") }, active = 4,
        db = { schemaVersion = 11, layout = { on = true, previous = { name = "view", type = 1 } } } })
    ctx.fire("PLAYER_LOGIN")
    check("layout coords: on at login hides the client's coordinates", ctx.state.coords, "0")
    check("layout coords: on at login saves the old value", ctx.addon.Store.Layout().coords, "1")
    ctx.run("layout off")
    check("layout coords: off after an on login restores the old value", ctx.state.coords, "1")

    ctx = loadLayout({ coords = "0" })
    ctx.run("layout on")
    check("layout coords: already off saves nothing", ctx.addon.Store.Layout().coords, nil)
    ctx.run("layout off")
    check("layout coords: already off stays off", ctx.state.coords, "0")

    ctx = loadLayout()
    local set = {}
    local setCVar = ctx.env.SetCVar
    ctx.env.SetCVar = function(name, v)
        set[#set + 1] = name
        setCVar(name, v)
    end
    ctx.run("layout on")
    ctx.run("layout off")
    check("layout coords: a client without the CVar is never touched", table.concat(set, ","),
        "showTargetOfTarget,showTargetOfTarget")
    check("layout coords: nothing saved without the CVar", ctx.state.coords, nil)
end

-- Relogin with the layout on re-attaches without saving again.
do
    local enumNoVisible = copyTable(LAYOUT_ENUM)
    enumNoVisible.ActionBarVisibleSetting = nil
    local ctx = loadLayout({ env = { Enum = enumNoVisible }, layouts = { editLayout(), editLayout("Tandem") },
        active = 4, db = { schemaVersion = 11, layout = { on = true, previous = { name = "view", type = 1 },
        tot = "0" } } })
    local changes = {}
    ctx.addon.Layout.OnChange(function(on) changes[#changes + 1] = tostring(on) end)
    ctx.fire("PLAYER_LOGIN")
    check("layout relogin: nothing saved or activated", ctx.state.saved .. " " .. #ctx.state.activated, "0 0")
    check("layout relogin: listeners told", table.concat(changes, ","), "true")
    check("layout relogin: bars faded again", ctx.state.frames.MultiBarRight.alpha, 0)
    check("layout relogin: previous kept", ctx.addon.Store.Layout().previous.name, "view")
    ctx.run("layout off")
    check("layout relogin: off restores the saved previous", ctx.state.active .. " " .. ctx.state.cvar, "3 0")

    ctx = loadLayout()
    local told = 0
    ctx.addon.Layout.OnChange(function() told = told + 1 end)
    ctx.fire("PLAYER_LOGIN")
    check("layout relogin: off tells nobody", told, 0)
end

-- Gate: without Edit Mode the layout stays dark.
do
    local ctx = loadLayout({ env = { MainActionBar = false, C_EditMode = false },
        db = { schemaVersion = 11, layout = { on = true } } })
    local changes = 0
    ctx.addon.Layout.OnChange(function() changes = changes + 1 end)
    ctx.fire("PLAYER_LOGIN")
    ctx.fire("EDIT_MODE_LAYOUTS_UPDATED")
    check("layout gate: login stays dark", changes, 0)
    check("layout gate: on refused", ctx.run("layout on"),
        "Tandem: the layout needs Edit Mode, which this client lacks")
    check("layout gate: nothing changed", ctx.state.cvar .. " " .. #ctx.state.activated, "0 0")
    local newer = loadLayout({ db = { schemaVersion = 12 } })
    check("layout: a newer db refuses", newer.run("layout on"),
        "Tandem: the layout cannot be saved: saved data uses a newer schema")
    local broken = loadLayout()
    broken.env.C_EditMode.SaveLayouts = function() error("bad layout") end
    check("layout error: a failing save", broken.run("layout on"), "Tandem: the layout could not be changed")
    check("layout error: nothing activated", #broken.state.activated, 0)
end

do
    local ctx = loadLayout({ locale = "zhTW" })
    check("zhTW layout on", ctx.run("layout on"), "Tandem：介面配置已開啟")
    check("zhTW layout off", ctx.run("layout off"), "Tandem：介面配置已關閉；已還原你先前的版面")
    ctx.state.combat = true
    check("zhTW layout combat", ctx.run("layout on"), "Tandem：介面配置將在戰鬥結束後變更")
end

-- Review fixes: the layout follows Edit Mode, real preset count, deferred failures, saved active index.
do
    local enumNoVisible = copyTable(LAYOUT_ENUM)
    enumNoVisible.ActionBarVisibleSetting = nil
    local ctx = loadLayout({ env = { Enum = enumNoVisible } })
    local changes = {}
    ctx.addon.Layout.OnChange(function(on) changes[#changes + 1] = tostring(on) end)
    ctx.run("layout on")
    local bar = ctx.state.frames.MultiBarRight
    local before = #ctx.printed
    ctx.state.active = 3
    ctx.fire("EDIT_MODE_LAYOUTS_UPDATED")
    check("layout sync: another active layout turns it off", tostring(ctx.addon.Layout.IsOn()), "false")
    check("layout sync: ToT and faded frames restored", ctx.state.cvar .. " " .. bar.alpha .. " "
        .. tostring(bar.mouse), "0 1 true")
    check("layout sync: listeners told off", table.concat(changes, ","), "true,false")
    check("layout sync: prints nothing, activates nothing", (#ctx.printed - before) .. " " .. #ctx.state.activated,
        "0 1")

    local exit
    ctx = loadLayout({ env = { Enum = copyTable(enumNoVisible), EventRegistry = {
        RegisterCallback = function(_, name, fn, owner) exit = name == "EditMode.Exit" and function() fn(owner) end end,
    } } })
    ctx.run("layout on")
    table.remove(ctx.state.layouts, 2)
    ctx.state.active = 1
    exit()
    check("layout sync: Tandem deleted in Edit Mode turns it off", tostring(ctx.addon.Layout.IsOn()) .. " "
        .. ctx.state.cvar .. " " .. ctx.state.frames.MultiBar5.alpha, "false 0 1")

    ctx = loadLayout({ layouts = { editLayout(), editLayout("Tandem") }, active = 3,
        db = { schemaVersion = 11, layout = { on = true, previous = { name = "view", type = 1 }, tot = "0" } } })
    ctx.state.cvar = "1"
    changes = {}
    ctx.addon.Layout.OnChange(function(on) changes[#changes + 1] = tostring(on) end)
    before = #ctx.printed
    ctx.fire("PLAYER_LOGIN")
    check("layout relogin: another layout active turns it off", tostring(ctx.addon.Layout.IsOn()) .. " "
        .. ctx.state.cvar .. " " .. table.concat(changes, ","), "false 0 false")
    check("layout relogin: off silently, nothing activated", (#ctx.printed - before) .. " " .. #ctx.state.activated,
        "0 0")

    ctx = loadLayout({ layouts = { editLayout(), editLayout("Tandem") }, active = 4,
        db = { schemaVersion = 11, layout = { on = true } } })
    changes = {}
    ctx.addon.Layout.OnChange(function(on) changes[#changes + 1] = tostring(on) end)
    ctx.state.unknown = true
    ctx.fire("PLAYER_LOGIN")
    check("layout relogin: an unknown active layout waits", tostring(ctx.addon.Layout.IsOn()) .. " "
        .. #changes, "true 0")
    ctx.state.unknown = nil
    ctx.fire("EDIT_MODE_LAYOUTS_UPDATED")
    ctx.fire("EDIT_MODE_LAYOUTS_UPDATED")
    check("layout relogin: attaches once Edit Mode knows", table.concat(changes, ","), "true")
end

do
    local tandemChar = editLayout("Tandem", 2)
    local ctx = loadLayout({ layouts = { editLayout(), tandemChar }, active = 4 })
    check("layout IsActive: a character layout named Tandem is not it", ctx.addon.Layout.IsActive(), false)
    ctx.run("layout on")
    check("layout IsActive: the account Tandem is", ctx.addon.Layout.IsActive(), true)
    check("layout insert: saved with the new Tandem active", ctx.state.savedActive .. " "
        .. table.concat(ctx.state.activated, ","), "4 4")
    ctx.run("layout on")
    check("layout replace: saved with Tandem active", ctx.state.savedActive, 4)

    ctx = loadLayout({ presets = 3, active = 4 })
    ctx.run("layout on")
    check("layout presets: three presets put the first saved layout at 4, Tandem at 5",
        table.concat(ctx.state.activated, ",") .. " " .. ctx.state.savedActive, "5 5")
    ctx.run("layout off")
    check("layout presets: off counts three presets", ctx.state.active, 4)

    ctx = loadLayout({ env = { EditModePresetLayoutManager = { GetCopyOfPresetLayouts = function() end } } })
    check("layout presets: an unknown preset list is an error", ctx.run("layout on"),
        "Tandem: the layout could not be changed")
    check("layout presets: nothing saved or activated", ctx.state.saved .. " " .. #ctx.state.activated, "0 0")
end

do
    local layouts = {}
    for i = 1, 5 do
        layouts[i] = editLayout("L" .. i)
    end
    local ctx = loadLayout({ layouts = layouts })
    ctx.state.combat = true
    ctx.run("layout on")
    ctx.state.combat = false
    local before = #ctx.printed
    ctx.fire("PLAYER_REGEN_ENABLED")
    check("layout combat: a deferred on that fails says why", table.concat(linesSince(ctx.printed, before), "|"),
        "Tandem: no free account layout slot; delete one in Edit Mode")

    ctx = loadLayout()
    ctx.state.combat = true
    ctx.run("layout on")
    ctx.state.combat = false
    ctx.env.C_EditMode = nil
    before = #ctx.printed
    ctx.fire("PLAYER_REGEN_ENABLED")
    check("layout combat: a deferred on without Edit Mode says so", table.concat(linesSince(ctx.printed, before), "|"),
        "Tandem: the layout needs Edit Mode, which this client lacks")

    ctx = loadLayout()
    ctx.run("layout on")
    ctx.state.combat = true
    ctx.run("layout off")
    ctx.state.combat = false
    before = #ctx.printed
    ctx.fire("PLAYER_REGEN_ENABLED")
    check("layout combat: a deferred off that works prints nothing", #ctx.printed - before, 0)
end

do
    local enumNoVisible = copyTable(LAYOUT_ENUM)
    enumNoVisible.ActionBarVisibleSetting = nil
    local ctx = loadLayout({ env = { Enum = enumNoVisible } })
    ctx.run("layout on")
    ctx.env.MultiBarRight = nil
    local ok = pcall(ctx.run, "layout off")
    check("layout unfade: a missing frame is skipped", tostring(ok) .. " " .. ctx.state.frames.MultiBar7.alpha .. " "
        .. ctx.state.cvar, "true 1 0")
end

do
    local _, printed = loadWithDB({ schemaVersion = 6, weights = "bad" })
    check("schema 7: a v6 db with drops still reports the upgrade", printed[2],
        "Tandem: saved data upgraded from schema 6 to 11")
end

-- Shared helpers for the frame tests below (stage 12).

-- A fake GameTooltip for the frame tests: SetText records title, AddLine records lines, Show/Hide set shown.
local function barTooltip()
    local tip = fakeTooltip()
    function tip.SetOwner(self, owner, anchor) self.owner, self.anchor, self.lines = owner, anchor, {} end
    function tip.SetText(self, text) self.title = text end
    function tip.SetHyperlink(self, link) self.title, self.lines = link, {} end
    function tip.Show(self) self.shown = true end
    function tip.Hide(self) self.shown = false end
    return tip
end

-- Returns "r,g,b" of a widget colour field rounded to two places, or "nil".
local function rgb(c)
    if not c then
        return "nil"
    end
    return ("%.2f,%.2f,%.2f"):format(c[1], c[2], c[3])
end

local function loadXP(opts)
    opts = opts or {}
    local ui = { widgets = {} }
    local xp = { xp = 1200, max = 4000, rested = 0, level = 20, cap = 60 }
    local env = {
        UnitXP = function() return xp.xp end,
        UnitXPMax = function() return xp.max end,
        GetXPExhaustion = function() return xp.rested end,
        UnitLevel = function() return xp.level end,
        GetMaxPlayerLevel = function() return xp.cap end,
        GameTooltip = barTooltip(),
        UIParent = { name = "UIParent", GetWidth = function() return 1600 end },
    }
    for k, v in pairs(opts.env or {}) do
        env[k] = v
    end
    local ctx = loadLayout({ env = env, locale = opts.locale, db = opts.db, layouts = opts.layouts,
        active = opts.active, sizes = opts.sizes,
        frames = opts.frames or { "MainStatusTrackingBarContainer", "SecondaryStatusTrackingBarContainer" },
        widgets = function(kind, name, parent, template)
            return newWidget(ui, kind, name, parent, template)
        end })
    ctx.ui, ctx.xp, ctx.tip = ui, xp, env.GameTooltip
    function ctx.bar()
        for _, w in ipairs(ui.widgets) do
            if w.kind == "StatusBar" then
                return w
            end
        end
    end
    function ctx.text()
        local b = ctx.bar()
        return b and b.text and b.text.text
    end
    return ctx
end

do
    local ctx = loadXP()
    check("xp bar: nothing made while the layout is off", (ctx.bar()), nil)
    ctx.fire("PLAYER_XP_UPDATE")
    check("xp bar: events while off are harmless", (ctx.bar()), nil)
    ctx.run("layout on")
    local bar = ctx.bar()
    check("xp bar: shown at the top centre", tostring(bar.shown) .. " " .. tostring(bar.parent == ctx.env.UIParent)
        .. " " .. #bar.points .. " " .. tostring(bar.points[1][2] == ctx.env.UIParent) .. " "
        .. bar.points[1][1] .. " " .. bar.points[1][3] .. " " .. bar.points[1][4] .. " " .. bar.points[1][5],
        "true true 1 true TOP TOP 0 -4")
    check("xp bar: 12px, 30% of the 1600 wide screen", bar.height .. " " .. bar.width, "12 480")
    local cuts = {}
    for _, w in ipairs(ctx.ui.widgets) do
        if w.kind == "Texture" and w.parent == bar and w.width == 1 then
            cuts[#cuts + 1] = w.points[1][4] .. "/" .. w.points[2][1]
        end
    end
    check("xp bar: nine 1px dividers make ten cells", table.concat(cuts, " "),
        "48/BOTTOMLEFT 96/BOTTOMLEFT 144/BOTTOMLEFT 192/BOTTOMLEFT 240/BOTTOMLEFT 288/BOTTOMLEFT 336/BOTTOMLEFT "
        .. "384/BOTTOMLEFT 432/BOTTOMLEFT")
    check("xp bar: value and max", bar.value .. " " .. bar.min .. " " .. bar.max, "1200 0 4000")
    check("xp bar: only the percent on the bar", ctx.text(), "30%")
    check("xp bar: purple without rested", rgb(bar.barColor), "0.58,0.00,0.55")
    check("xp bar: takes the mouse for its tooltip", bar.mouse, true)
    bar.scripts.OnEnter(bar)
    check("xp bar: tooltip without rested",
        ctx.tip.title .. " / " .. texts(ctx.tip) .. " / " .. tostring(ctx.tip.shown),
        "1200 / 4000 (30%) /  / true")
    bar.scripts.OnLeave(bar)
    check("xp bar: tooltip hidden on leave", ctx.tip.shown, false)
    ctx.xp.xp, ctx.xp.rested = 2480, 1000
    ctx.fire("PLAYER_XP_UPDATE")
    check("xp bar: PLAYER_XP_UPDATE updates", ctx.text(), "62%")
    check("xp bar: blue while rested", rgb(bar.barColor), "0.00,0.39,0.88")
    bar.scripts.OnEnter(bar)
    check("xp bar: tooltip with rested", ctx.tip.title .. " / " .. texts(ctx.tip), "2480 / 4000 (62%) / Rested +25%")
    ctx.xp.rested = 2000
    ctx.fire("UPDATE_EXHAUSTION")
    bar.scripts.OnEnter(bar)
    check("xp bar: UPDATE_EXHAUSTION updates the tooltip", texts(ctx.tip), "Rested +50%")
    ctx.xp.xp, ctx.xp.max, ctx.xp.rested, ctx.xp.level = 10, 5000, nil, 21
    ctx.fire("PLAYER_LEVEL_UP")
    check("xp bar: PLAYER_LEVEL_UP updates", ctx.text() .. "|" .. bar.value .. "|" .. rgb(bar.barColor),
        "0%|10|0.58,0.00,0.55")
    check("xp bar: default status bar faded", ctx.state.frames.MainStatusTrackingBarContainer.alpha .. " "
        .. tostring(ctx.state.frames.MainStatusTrackingBarContainer.mouse), "0 false")
    check("xp bar: the second (reputation) status bar faded too",
        ctx.state.frames.SecondaryStatusTrackingBarContainer.alpha, 0)
    ctx.state.frames.MainStatusTrackingBarContainer.alpha = 1
    ctx.fire("PLAYER_ENTERING_WORLD")
    check("xp bar: a status bar Blizzard shows again is faded on entering the world",
        ctx.state.frames.MainStatusTrackingBarContainer.alpha, 0)
    ctx.state.frames.MainStatusTrackingBarContainer.alpha = 1
    ctx.fire("PLAYER_XP_UPDATE")
    check("xp bar: and on an XP update", ctx.state.frames.MainStatusTrackingBarContainer.alpha, 0)
    ctx.xp.level = 59
    ctx.fire("PLAYER_LEVEL_UP", 60)
    check("xp bar: PLAYER_LEVEL_UP's level wins over a stale UnitLevel", bar.shown, false)
    ctx.xp.level = 60
    ctx.fire("PLAYER_XP_UPDATE")
    check("xp bar: hidden at the maximum level", bar.shown, false)
    ctx.xp.level = 59
    ctx.fire("PLAYER_XP_UPDATE")
    check("xp bar: back below the maximum", bar.shown, true)
    ctx.xp.max = 0
    ctx.fire("PLAYER_XP_UPDATE")
    check("xp bar: hidden when max XP is 0", bar.shown, false)
    ctx.xp.max = 5000
    ctx.run("layout off")
    check("xp bar: hidden when the layout is off", bar.shown, false)
    check("xp bar: default status bar restored", ctx.state.frames.MainStatusTrackingBarContainer.alpha .. " "
        .. tostring(ctx.state.frames.MainStatusTrackingBarContainer.mouse), "1 true")
    ctx.fire("PLAYER_XP_UPDATE")
    check("xp bar: events while off keep it hidden", bar.shown, false)
    check("xp bar: no Blizzard frame hidden or hooked", #ctx.state.touched .. " " .. tostring(ctx.state.hooked),
        "0 nil")
    ctx.run("layout on")
    check("xp bar: shown again, one bar", tostring(bar.shown) .. " " .. tostring(ctx.bar() == bar), "true true")
end

-- Entering a battleground swaps Blizzard's status bars in and fades their containers back: the manager is faded too,
-- and the bars are faded again 3 s after entering the world and on an honor update.
do
    local after = {}
    local ctx = loadXP({ frames = { "StatusTrackingBarManager", "MainStatusTrackingBarContainer",
        "SecondaryStatusTrackingBarContainer" },
        env = { C_Timer = { After = function(delay, fn) after[#after + 1] = { delay = delay, fn = fn } end,
            NewTicker = function() return { Cancel = function() end } end } } })
    ctx.run("layout on")
    local frames = ctx.state.frames
    check("bg status bar: the manager is faded", frames.StatusTrackingBarManager.alpha, 0)
    after = {}
    frames.StatusTrackingBarManager.alpha, frames.SecondaryStatusTrackingBarContainer.alpha = 1, 1
    ctx.fire("PLAYER_ENTERING_WORLD")
    local delays = {}
    for _, a in ipairs(after) do
        delays[#delays + 1] = a.delay
    end
    check("bg status bar: entering the world schedules a refade", table.concat(delays, " "):match("3") ~= nil, true)
    frames.SecondaryStatusTrackingBarContainer.alpha = 1
    for _, a in ipairs(after) do
        if a.delay == 3 then a.fn() end
    end
    check("bg status bar: the delayed refade fades the bars shown after loading",
        frames.SecondaryStatusTrackingBarContainer.alpha, 0)
    frames.MainStatusTrackingBarContainer.alpha = 1
    ctx.fire("HONOR_XP_UPDATE")
    check("bg status bar: an honor update fades them again", frames.MainStatusTrackingBarContainer.alpha, 0)
    ctx.run("layout off")
    check("bg status bar: the manager is restored", frames.StatusTrackingBarManager.alpha, 1)
end

do
    local faction = { name = "Darnassus", standing = 6, low = 9000, high = 21000, now = 12000 }
    local ctx = loadXP({ env = {
        GetWatchedFactionInfo = function()
            if faction.name then
                return faction.name, faction.standing, faction.low, faction.high, faction.now, 69
            end
        end,
        FACTION_STANDING_LABEL6 = "Honored", FACTION_STANDING_LABEL8 = "Exalted",
        FACTION_BAR_COLORS = { [6] = { r = 0, g = 0.6, b = 0.1 } },
    } })
    local function repBar()
        local n = 0
        for _, w in ipairs(ctx.ui.widgets) do
            if w.kind == "StatusBar" then
                n = n + 1
                if n == 2 then
                    return w
                end
            end
        end
    end
    ctx.run("layout on")
    local bar, rep = ctx.bar(), repBar()
    check("rep bar: shown 5px under the XP bar, as wide", tostring(rep.shown) .. " " .. rep.height .. " "
        .. rep.width .. " " .. tostring(rep.points[1][2] == bar) .. " " .. rep.points[1][1] .. " "
        .. rep.points[1][3] .. " " .. rep.points[1][5], "true 5 480 true TOP BOTTOM -1")
    check("rep bar: value within the standing", rep.value .. " " .. rep.min .. " " .. rep.max, "3000 0 12000")
    check("rep bar: coloured by standing", rgb(rep.barColor), "0.00,0.60,0.10")
    check("rep bar: map info goes under the lowest bar", ctx.addon.XPBar.Frame() == rep, true)
    rep.scripts.OnEnter(rep)
    check("rep bar: tooltip", ctx.tip.title .. " / " .. texts(ctx.tip), "Darnassus / Honored 3000 / 12000 (25%)")
    rep.scripts.OnLeave(rep)
    faction.now = 15000
    ctx.fire("UPDATE_FACTION")
    check("rep bar: UPDATE_FACTION updates", rep.value, 6000)
    ctx.xp.level = 60
    ctx.fire("PLAYER_XP_UPDATE")
    check("rep bar: takes the XP bar's place at the maximum level", tostring(bar.shown) .. " "
        .. tostring(rep.shown) .. " " .. tostring(rep.points[1][2] == ctx.env.UIParent) .. " " .. rep.points[1][5],
        "false true true -4")
    faction.standing, faction.low, faction.high, faction.now = 8, 42000, 42000, 42999
    ctx.fire("UPDATE_FACTION")
    check("rep bar: exalted with no span is full", rep.value .. " " .. rep.max .. " " .. rgb(rep.barColor),
        "1 1 0.00,0.60,0.10")
    faction.name = nil
    ctx.fire("UPDATE_FACTION")
    check("rep bar: hidden with no watched faction", rep.shown, false)
    check("rep bar: no frame for map info when both hide", ctx.addon.XPBar.Frame(), nil)
    faction.name = "Darnassus"
    ctx.run("layout off")
    check("rep bar: hidden when the layout is off", rep.shown, false)
end

do
    local ctx = loadXP({ env = { C_Reputation = { GetWatchedFactionData = function()
        return { name = "Stormwind", reaction = 5, currentReactionThreshold = 3000, nextReactionThreshold = 9000,
            currentStanding = 4500 }
    end } } })
    ctx.run("layout on")
    local rep
    for _, w in ipairs(ctx.ui.widgets) do
        if w.kind == "StatusBar" and w ~= ctx.bar() then
            rep = w
        end
    end
    check("rep bar: C_Reputation watched faction", tostring(rep.shown) .. " " .. rep.value .. " " .. rep.max,
        "true 1500 6000")
end

do
    local ctx = loadXP({ env = { GetMaxPlayerLevel = false, MAX_PLAYER_LEVEL = 20 } })
    ctx.run("layout on")
    check("xp bar: MAX_PLAYER_LEVEL when GetMaxPlayerLevel is missing", ctx.bar().shown, false)

    ctx = loadXP({ env = { GetMaxPlayerLevel = false } })
    ctx.run("layout on")
    check("xp bar: no level cap known still shows", ctx.bar().shown, true)

    ctx = loadXP()
    ctx.env.UnitXPMax = nil
    ctx.run("layout on")
    check("xp bar: not ready stays dark", tostring((ctx.bar())) .. " "
        .. ctx.state.frames.MainStatusTrackingBarContainer.alpha, "nil 1")

    ctx = loadXP({ frames = { "MainMenuExpBar" } })
    ctx.run("layout on")
    check("xp bar: classic MainMenuExpBar faded", ctx.state.frames.MainMenuExpBar.alpha, 0)
    ctx.run("layout off")
    check("xp bar: classic MainMenuExpBar restored", ctx.state.frames.MainMenuExpBar.alpha, 1)

    ctx = loadXP({ locale = "zhTW" })
    ctx.xp.rested = 400
    ctx.run("layout on")
    ctx.bar().scripts.OnEnter(ctx.bar())
    check("zhTW xp bar text and tooltip", ctx.text() .. " / " .. ctx.tip.title .. " / " .. texts(ctx.tip),
        "30% / 1200 / 4000 (30%) / 休息 +10%")

    ctx = loadXP({ env = { GameTooltip = false } })
    ctx.run("layout on")
    ctx.bar().scripts.OnEnter(ctx.bar())
    ctx.bar().scripts.OnLeave(ctx.bar())
    check("xp bar: no GameTooltip is harmless", ctx.bar().shown, true)

    ctx = loadXP({ layouts = { editLayout(), editLayout("Tandem") }, active = 4,
        db = { schemaVersion = 11, layout = { on = true, previous = { name = "view", type = 1 } } } })
    ctx.fire("PLAYER_LOGIN")
    check("xp bar: relogin with the layout on shows it", tostring(ctx.bar().shown) .. " " .. ctx.text(),
        "true 30%")
end

-- Map info inside the XP bar while the layout is on (stage 13, U1, U4, D3, D9).

-- Loads the layout with a fake C_Map: ctx.pos = { x, y } is the player's position on map ctx.map (nil for none);
-- ctx.tickers lists C_Timer.NewTicker calls; ctx.t is GetTime, ctx.requests counts RequestTimePlayed calls,
-- ctx.zone and ctx.subzone are the zone texts and ctx.tip is GameTooltip. ctx.xp is the XP API's state, as in
-- loadXP; ctx.bar() is the XP bar. opts.frames are the named frames the client has.
local function loadMapInfo(opts)
    opts = opts or {}
    local ui = { widgets = {} }
    local ctx
    local env = {
        UIParent = { name = "UIParent", GetWidth = function() return 1600 end },
        UnitXP = function() return ctx.xp.xp end,
        UnitXPMax = function() return ctx.xp.max end,
        GetXPExhaustion = function() return 0 end,
        UnitLevel = function() return ctx.xp.level end,
        GetMaxPlayerLevel = function() return 60 end,
        RequestTimePlayed = function() ctx.requests = ctx.requests + 1 end,
        GetTime = function() return ctx.t end,
        GetZoneText = function() return ctx.zone end,
        GetSubZoneText = function() return ctx.subzone end,
        GameTooltip = barTooltip(),
        C_Map = {
            GetBestMapForUnit = function(unit) return unit == "player" and ctx.map or nil end,
            GetPlayerMapPosition = function(map, unit)
                if map ~= ctx.map or unit ~= "player" or not ctx.pos then
                    return nil
                end
                return { GetXY = function() return ctx.pos[1], ctx.pos[2] end }
            end,
        },
        C_Timer = { NewTicker = function(interval, fn)
            local t = { interval = interval, fn = fn }
            function t.Cancel(self) self.cancelled = true end
            ctx.tickers[#ctx.tickers + 1] = t
            return t
        end },
    }
    for k, v in pairs(opts.env or {}) do
        env[k] = v
    end
    ctx = loadLayout({ env = env, locale = opts.locale, frames = opts.frames or { "MinimapCluster", "Minimap" },
        widgets = function(kind, name, parent, template)
            return newWidget(ui, kind, name, parent, template)
        end })
    ctx.ui, ctx.map, ctx.pos, ctx.tickers = ui, 1429, { 0.4231, 0.678 }, {}
    ctx.xp = { xp = 1200, max = 4000, level = 20 }
    ctx.requests, ctx.t, ctx.zone, ctx.subzone, ctx.tip = 0, 1000, "Elwynn Forest", "Goldshire", ctx.env.GameTooltip
    function ctx.line()
        for _, w in ipairs(ui.widgets) do
            if w.kind == "Frame" and w.text then
                return w
            end
        end
    end
    function ctx.text()
        local l = ctx.line()
        return l and l.text.text
    end
    function ctx.bar()
        for _, w in ipairs(ui.widgets) do
            if w.kind == "StatusBar" then
                return w
            end
        end
    end
    -- The line's parent and first point as "parent point relative relativePoint x y".
    function ctx.where()
        local l = ctx.line()
        local p = l.points[1]
        local function name(f)
            return f == ctx.bar() and "bar" or f == ctx.env.UIParent and "UIParent" or tostring(f)
        end
        return name(l.parent) .. " " .. #l.points .. " " .. p[1] .. " " .. name(p[2]) .. " " .. p[3] .. " " .. p[4]
            .. " " .. p[5]
    end
    return ctx
end

do
    local ctx = loadMapInfo()
    check("map info: nothing made while the layout is off", (ctx.line()), nil)
    ctx.fire("ZONE_CHANGED")
    check("map info: zone events while off are harmless", (ctx.line()), nil)
    ctx.run("layout on")
    local line = ctx.line()
    check("map info: shown centred just below the XP bar", tostring(line.shown) .. " " .. ctx.where(),
        "true UIParent 1 TOP bar BOTTOM 0 -2")
    check("map info: coordinates in percent, two decimals", ctx.text(), "(42.31, 67.80)")
    check("map info: one 0.5 s ticker while shown", #ctx.tickers .. " " .. ctx.tickers[1].interval, "1 0.5")
    ctx.pos = { 0.5, 0.25 }
    ctx.tickers[1].fn()
    check("map info: the ticker refreshes", ctx.text(), "(50.00, 25.00)")
    ctx.pos = nil
    ctx.fire("ZONE_CHANGED_NEW_AREA")
    check("map info: no position shows dashes", ctx.text(), "(--, --)")
    ctx.pos = { 0.1, 0.2 }
    ctx.fire("ZONE_CHANGED_INDOORS")
    check("map info: ZONE_CHANGED_INDOORS refreshes", ctx.text(), "(10.00, 20.00)")
    ctx.pos = { 0, 0 }
    ctx.fire("ZONE_CHANGED")
    check("map info: a 0,0 position shows dashes", ctx.text(), "(--, --)")
    ctx.pos, ctx.map = { 0.3, 0.3 }, nil
    ctx.fire("ZONE_CHANGED")
    check("map info: no map shows dashes", ctx.text(), "(--, --)")
    ctx.map = 1429
    ctx.run("layout off")
    check("map info: hidden when the layout is off", line.shown, false)
    check("map info: ticker stopped while hidden", tostring(ctx.tickers[1].cancelled) .. " " .. #ctx.tickers,
        "true 1")
    ctx.tickers[1].fn()
    ctx.fire("ZONE_CHANGED")
    check("map info: updates while off keep it hidden", line.shown, false)
    check("map info: no Blizzard frame touched or hooked", #ctx.state.touched .. " " .. tostring(ctx.state.hooked),
        "0 nil")
    ctx.run("layout on")
    check("map info: shown again, one line, a new ticker", tostring(line.shown) .. " "
        .. tostring(ctx.line() == line) .. " " .. #ctx.tickers .. " " .. tostring(ctx.tickers[2].cancelled),
        "true true 2 nil")
end

do
    local ctx = loadMapInfo()
    ctx.run("layout on")
    local line, bar = ctx.line(), ctx.bar()
    check("map info: above the XP bar's frame level", line.level .. " " .. bar:GetFrameLevel(), "2 1")
    check("map info: a UIParent child, not the bar's", tostring(line.parent == ctx.env.UIParent), "true")
    check("map info: the XP percent stays centred", bar.text.text .. " " .. bar.text.points[1][1] .. " "
        .. bar.text.points[1][3], "30% CENTER CENTER")
    check("map info: its own mouse area, sized to the text", tostring(line.mouse) .. " " .. line.width .. " "
        .. line.height, "true 84 12")
    ctx.fire("TIME_PLAYED_MSG", 1054800, 4800)
    check("map info: the line with /played below the bar", ctx.text() .. " | " .. ctx.where(),
        "(42.31, 67.80) · 1H20m | UIParent 1 TOP bar BOTTOM 0 -2")
    line.scripts.OnEnter(line)
    check("map info: hover on the line shows the map tooltip", tostring(ctx.tip.owner == line) .. " "
        .. ctx.tip.title, "true Elwynn Forest")
    line.scripts.OnLeave(line)
    bar.scripts.OnEnter(bar)
    check("map info: the XP tooltip still works on the bar", tostring(ctx.tip.owner == bar) .. " " .. ctx.tip.title
        .. " " .. tostring(ctx.tip.shown), "true 1200 / 4000 (30%) true")
    bar.scripts.OnLeave(bar)
    local points = 0
    local clear = line.ClearAllPoints
    line.ClearAllPoints = function(w)
        points = points + 1
        clear(w)
    end
    ctx.tickers[1].fn()
    ctx.fire("ZONE_CHANGED")
    check("map info: not re-placed while the bar's state holds", points, 0)
    ctx.xp.level = 60
    ctx.fire("PLAYER_LEVEL_UP", 60)
    check("map info: at the maximum level, at the screen's top", tostring(bar.shown) .. " " .. ctx.where()
        .. " " .. tostring(line.shown) .. " " .. points, "false UIParent 1 TOP UIParent TOP 0 -4 true 1")
    ctx.xp.level = 59
    ctx.fire("PLAYER_XP_UPDATE")
    ctx.tickers[1].fn()
    check("map info: back below the bar once it shows again", ctx.where() .. " " .. points,
        "UIParent 1 TOP bar BOTTOM 0 -2 2")
    ctx.xp.max = 0
    ctx.fire("PLAYER_XP_UPDATE")
    check("map info: an XP update that hides the bar moves the line to the screen's top", tostring(bar.shown) .. " "
        .. ctx.where() .. " " .. points, "false UIParent 1 TOP UIParent TOP 0 -4 3")
    ctx.xp.max = 4000
    ctx.fire("UPDATE_EXHAUSTION")
    check("map info: an XP update that shows the bar moves the line back", ctx.where() .. " " .. points,
        "UIParent 1 TOP bar BOTTOM 0 -2 4")
    bar:Hide()
    check("map info: the bar hiding alone leaves the line shown", tostring(line.shown), "true")
    ctx.fire("PLAYER_XP_UPDATE")
    ctx.run("layout off")
    check("map info: hidden with the layout off, the bar too", tostring(line.shown) .. " " .. tostring(bar.shown),
        "false false")
    ctx.run("layout on")
    check("map info: placed again on layout on", tostring(line.shown) .. " " .. ctx.where() .. " " .. points,
        "true UIParent 1 TOP bar BOTTOM 0 -2 5")

    ctx = loadMapInfo()
    ctx.run("layout on")
    ctx.bar().strata = "MEDIUM"
    ctx.bar().level = 5
    ctx.xp.level = 60
    ctx.fire("PLAYER_LEVEL_UP", 60)
    ctx.xp.level = 20
    ctx.fire("PLAYER_XP_UPDATE")
    check("map info: the bar's strata, a level above it", ctx.line().strata .. " " .. ctx.line().level, "MEDIUM 6")

    ctx = loadMapInfo()
    ctx.xp.level = 60
    ctx.run("layout on")
    check("map info: at the screen's top at the maximum level", ctx.where(), "UIParent 1 TOP UIParent TOP 0 -4")

    ctx = loadMapInfo()
    ctx.env.UnitXP = nil
    ctx.run("layout on")
    check("map info: at the screen's top without the XP API", tostring((ctx.bar())) .. " " .. ctx.where() .. " "
        .. ctx.text(), "nil UIParent 1 TOP UIParent TOP 0 -4 (42.31, 67.80)")

    for _, missing in ipairs({ "GetPlayerMapPosition", "RequestTimePlayed" }) do
        ctx = loadMapInfo()
        if missing == "RequestTimePlayed" then
            ctx.env.RequestTimePlayed = nil
        else
            ctx.env.C_Map[missing] = nil
        end
        ctx.run("layout on")
        check("map info: dark without " .. missing, tostring((ctx.line())) .. " " .. #ctx.tickers, "nil 0")
    end

    ctx = loadMapInfo({ env = { C_Timer = false } })
    ctx.run("layout on")
    check("map info: no C_Timer still shows", tostring(ctx.line().shown) .. " " .. ctx.text(),
        "true (42.31, 67.80)")

    ctx = loadMapInfo()
    ctx.pos = { "x", 0.5 }
    ctx.run("layout on")
    check("map info: a non-number position shows dashes", ctx.text(), "(--, --)")
end

do
    local ctx = loadMapInfo()
    ctx.env.C_Map.GetPlayerMapPosition = function() error("no map") end
    ctx.run("layout on")
    check("map info: a raising map API shows dashes", ctx.text(), "(--, --)")
    local events = {}
    for _, ev in ipairs({ "ZONE_CHANGED", "ZONE_CHANGED_INDOORS", "ZONE_CHANGED_NEW_AREA" }) do
        events[#events + 1] = tostring(ctx.frame.registered[ev])
    end
    check("map info: zone events registered", table.concat(events, " "), "true true true")
end

do
    local ctx = loadLayout({ rejectEvents = { ZONE_CHANGED_INDOORS = true } })
    check("map info: an unknown zone event is skipped", tostring(ctx.frame.registered.ZONE_CHANGED_INDOORS) .. " "
        .. tostring(ctx.frame.registered.ZONE_CHANGED_NEW_AREA), "nil true")
end

-- /played in the map info line and its tooltip (stage 13, U2, D1, D4, D5).
do
    local S = loadMapInfo().addon.MapInfo
    local short, long = {}, {}
    for _, s in ipairs({ 0, 59, 1200, 3600, 4800, 86399, 86400, 104400, 1054800, -5 }) do
        short[#short + 1] = S.Short(s)
        long[#long + 1] = S.Played(s)
    end
    check("played: short text", table.concat(short, " "), "0m 0m 20m 1H0m 1H20m 23H59m 1d0H 1d5H 12d5H 0m")
    check("played: tooltip text", table.concat(long, ", "),
        "0m, 0m, 20m, 1h 0m, 1h 20m, 23h 59m, 1d 0h, 1d 5h, 12d 5h, 0m")
    local Z = loadMapInfo({ locale = "zhTW" }).addon.MapInfo
    check("zhTW played: tooltip text", Z.Played(1054800) .. ", " .. Z.Played(4800) .. ", " .. Z.Played(1200),
        "12天 5時, 1時 20分, 20分")
end

do
    local ctx = loadMapInfo()
    ctx.run("layout on")
    ctx.fire("PLAYER_LOGIN")
    check("played: RequestTimePlayed once at login", ctx.requests, 1)
    check("played: only coordinates before /played arrives", ctx.text(), "(42.31, 67.80)")
    local line = ctx.line()
    line.scripts.OnEnter(line)
    check("played: tooltip before /played lists zone and session", ctx.tip.anchor .. " / " .. ctx.tip.title
        .. " / " .. texts(ctx.tip), "ANCHOR_BOTTOM / Elwynn Forest / Goldshire / This session: 0m")
    ctx.t = 1600
    ctx.fire("TIME_PLAYED_MSG", 1054800, 4800)
    check("played: the line ends with this level", ctx.text(), "(42.31, 67.80) · 1H20m")
    ctx.t = 1600 + 3600
    ctx.tickers[1].fn()
    check("played: this level counts up with GetTime", ctx.text(), "(42.31, 67.80) · 2H20m")
    line.scripts.OnEnter(line)
    check("played: tooltip lists zone, played, this level and session", ctx.tip.title .. " / " .. texts(ctx.tip)
        .. " / " .. tostring(ctx.tip.shown),
        "Elwynn Forest / Goldshire / Played: 12d 6h / This level: 2h 20m / This session: 1h 10m / true")
    line.scripts.OnLeave(line)
    check("played: tooltip hidden on leave", ctx.tip.shown, false)
    ctx.fire("PLAYER_LEVEL_UP", 21)
    check("played: a level up resets this level", ctx.text(), "(42.31, 67.80) · 0m")
    ctx.t = ctx.t + 1200
    ctx.subzone = ""
    line.scripts.OnEnter(line)
    check("played: after a level up the total keeps counting, no empty subzone", texts(ctx.tip),
        "Played: 12d 6h / This level: 20m / This session: 1h 30m")
    check("played: no new RequestTimePlayed on level up", ctx.requests, 1)
    ctx.fire("PLAYER_LOGIN")
    check("played: RequestTimePlayed only once", ctx.requests, 1)
    ctx.fire("TIME_PLAYED_MSG", nil, "x")
    ctx.tickers[1].fn()
    check("played: a malformed message is ignored", ctx.text(), "(42.31, 67.80) · 20m")
    check("played: TIME_PLAYED_MSG registered, nothing hooked", tostring(ctx.frame.registered.TIME_PLAYED_MSG)
        .. " " .. tostring(ctx.state.hooked), "true nil")
end

do
    local ctx = loadMapInfo()
    ctx.env.C_Map.GetPlayerMapPosition = nil
    ctx.fire("PLAYER_LOGIN")
    check("played: no RequestTimePlayed while the gate is dark", ctx.requests, 0)

    ctx = loadMapInfo()
    ctx.env.RequestTimePlayed = function() error("throttled") end
    check("played: a raising RequestTimePlayed is harmless", (pcall(ctx.fire, "PLAYER_LOGIN")), true)

    ctx = loadMapInfo({ locale = "zhTW" })
    ctx.run("layout on")
    ctx.fire("PLAYER_LOGIN")
    ctx.fire("TIME_PLAYED_MSG", 1054800, 4800)
    local line = ctx.line()
    line.scripts.OnEnter(line)
    check("zhTW played: tooltip", texts(ctx.tip), "Goldshire / 遊玩時間：12天 5時 / 本等級：1時 20分 / 本次上線：0分")
    check("zhTW played: the line is not localized", ctx.text(), "(42.31, 67.80) · 1H20m")

    ctx = loadMapInfo({ env = { GameTooltip = false } })
    ctx.run("layout on")
    line = ctx.line()
    line.scripts.OnEnter(line)
    line.scripts.OnLeave(line)
    check("played: no GameTooltip is harmless", line.shown, true)
end

do
    local ctx = loadLayout({ rejectEvents = { TIME_PLAYED_MSG = true } })
    check("played: an unknown TIME_PLAYED_MSG is skipped", tostring(ctx.frame.registered.TIME_PLAYED_MSG) .. " "
        .. tostring(ctx.frame.registered.ZONE_CHANGED), "nil true")
end

-- Combined bags at login (B opens one window with every bag).
do
    local cvars = { combinedBags = "0" }
    local env = {
        GetCVar = function(name) return cvars[name] end,
        SetCVar = function(name, v) cvars[name] = v end,
    }
    local ctx = loadLayout({ env = env })
    ctx.fire("PLAYER_LOGIN")
    check("combined bags: turned on at login", cvars.combinedBags, "1")
    cvars.combinedBags = nil
    ctx.fire("PLAYER_LOGIN")
    check("combined bags: a client without the CVar gets none", cvars.combinedBags, nil)
    local c = { combinedBags = "0" }
    ctx = loadLayout({ env = { C_CVar = { GetCVar = function(n) return c[n] end,
        SetCVar = function(n, v) c[n] = v end } } })
    ctx.fire("PLAYER_LOGIN")
    check("combined bags: C_CVar preferred", c.combinedBags, "1")
end

-- Bag row at the bottom right while the layout is on (stage 12, U4, D5, D12).

-- Loads the layout with fake bags: ctx.bags[bag] = { total, free, family }; bag b sits in inventory slot 30 + b whose
-- texture is "icon<slot>" and is named "Bag<b>". ctx.tip is GameTooltip, ctx.reloads counts C_UI.Reload calls.
-- Blizzard's bag functions raise: Tandem must never open the bag windows from its own code (that taints them), only
-- through the default bag buttons' clicks.
local function loadBags(opts)
    opts = opts or {}
    local ui = { widgets = {} }
    local bags = {
        [0] = { 16, 5, 0 }, [1] = { 10, 2, 0 }, [2] = { 12, 12, 0 },
    }
    local ctx
    local env = {
        C_Container = {
            GetContainerNumSlots = function(bag) return bags[bag] and bags[bag][1] or 0 end,
            GetContainerNumFreeSlots = function(bag)
                if bags[bag] then
                    return bags[bag][2], bags[bag][3]
                end
                return 0, 0
            end,
            ContainerIDToInventoryID = function(bag) return 30 + bag end,
            GetBagName = function(bag) return "Bag" .. bag end,
        },
        GetInventoryItemTexture = function(unit, slot)
            return unit == "player" and ("icon" .. slot) or nil
        end,
        ToggleAllBags = function() error("ToggleAllBags called") end,
        OpenBag = function() error("OpenBag called") end,
        CloseBag = function() error("CloseBag called") end,
        MainMenuBarBackpackButton = {}, SecureActionButtonMixin = {},
        C_UI = { Reload = function() ctx.reloads = ctx.reloads + 1 end },
        GameTooltip = barTooltip(),
        UIParent = { name = "UIParent" },
    }
    for k, v in pairs(opts.env or {}) do
        env[k] = v
    end
    ctx = loadLayout({ env = env, locale = opts.locale, db = opts.db, layouts = opts.layouts, active = opts.active,
        frames = opts.frames or { "BagsBar" },
        widgets = function(kind, name, parent, template)
            return newWidget(ui, kind, name, parent, template)
        end })
    ctx.ui, ctx.bags, ctx.tip, ctx.reloads = ui, bags, env.GameTooltip, 0
    -- The reload icon, or nil.
    function ctx.reload()
        for _, w in ipairs(ui.widgets) do
            if w.kind == "Button" and w.icon and w.icon.texture == "Interface\\Buttons\\UI-RefreshButton" then
                return w
            end
        end
    end
    -- Every icon button made so far, in creation order.
    function ctx.icons()
        local out = {}
        for _, w in ipairs(ui.widgets) do
            if w.kind == "Button" and w.count then
                out[#out + 1] = w
            end
        end
        return out
    end
    function ctx.row()
        local first = ctx.icons()[1]
        return first and first.parent
    end
    -- The shown icons as "texture free/total", right to left, joined by " | ".
    function ctx.text()
        local out = {}
        for _, w in ipairs(ctx.icons()) do
            if w.shown then
                out[#out + 1] = tostring(w.icon.texture) .. " " .. tostring(w.count.text)
            end
        end
        return table.concat(out, " | ")
    end
    return ctx
end

local GENERAL_ICON = "Interface\\Icons\\INV_Misc_Bag_08"

do
    local ctx = loadBags()
    check("bag row: nothing made while the layout is off", #ctx.icons(), 0)
    ctx.fire("BAG_UPDATE_DELAYED")
    check("bag row: events while off are harmless", #ctx.icons(), 0)
    ctx.run("layout on")
    local row = ctx.row()
    check("bag row: shown at the bottom right", tostring(row.shown) .. " " .. tostring(row.parent == ctx.env.UIParent)
        .. " " .. #row.points .. " " .. table.concat({ row.points[1][1], tostring(row.points[1][2] == ctx.env.UIParent),
        row.points[1][3], row.points[1][4], row.points[1][5] }, " "), "true true 1 BOTTOMRIGHT true BOTTOMRIGHT -12 8")
    local micro = loadBags({ env = { Enum = cornerEnum() } })
    micro.run("layout on")
    check("bag row: above the micro menu in the bottom-right corner", micro.row().points[1][5], 60)
    micro.run("layout off")
    micro.run("layout on")
    check("bag row: placed again, one anchor", #micro.row().points, 1)
    check("bag row: one bag icon, backpack icon, free/total across bags", ctx.text(), GENERAL_ICON .. " 19/38")
    local reload, bag = ctx.reload(), ctx.icons()[1]
    check("bag row: the reload icon is rightmost, 28px", reload.width .. "x" .. reload.height .. " "
        .. reload.points[1][1] .. " " .. reload.points[1][4] .. " " .. tostring(reload.shown),
        "28x28 BOTTOMRIGHT 0 true")
    check("bag row: the bag icon sits left of it", bag.width .. "x" .. bag.height .. " " .. bag.points[1][1] .. " "
        .. bag.points[1][4] .. " " .. #bag.points, "28x28 BOTTOMRIGHT -32 1")
    check("bag row: row sized to its two icons", ctx.row().width .. "x" .. ctx.row().height, "60x28")
    check("bag row: count on the icon's lower edge", bag.count.points[1][1] .. " " .. bag.count.points[1][3],
        "BOTTOM BOTTOM")
    check("bag row: white with 10 or more free", rgb(bag.count.textColor), "1.00,1.00,1.00")
    ctx.bags[3] = { 20, 7, 8 }
    ctx.bags[1][2] = 0
    ctx.fire("BAG_UPDATE_DELAYED")
    check("bag row: a profession bag joins the one icon's sum", #ctx.icons() .. " " .. ctx.text(),
        "1 " .. GENERAL_ICON .. " 24/58")
    bag.scripts.OnEnter(bag)
    check("bag row: tooltip lists each part with its bags", ctx.tip.title .. " / " .. texts(ctx.tip) .. " / "
        .. tostring(ctx.tip.shown), "Bags / General bags: 17/38 free / Bag0, Bag1, Bag2 / Profession bag: 7/20 free / "
        .. "Bag3 / Click to open your bags / true")
    bag.scripts.OnLeave(bag)
    check("bag row: tooltip hidden on leave", ctx.tip.shown, false)
    ctx.bags[0][2], ctx.bags[2][2], ctx.bags[3][2] = 1, 2, 3
    ctx.fire("BAG_UPDATE_DELAYED")
    check("bag row: yellow under 10 free in all", rgb(bag.count.textColor), "1.00,0.82,0.00")
    ctx.bags[0][2], ctx.bags[2][2], ctx.bags[3][2] = 0, 0, 0
    ctx.fire("BAG_UPDATE_DELAYED")
    check("bag row: red when every bag is full", rgb(bag.count.textColor), "1.00,0.10,0.10")
    check("bag row: the bag icon is a secure button clicking the default backpack button on mouse up",
        bag.template .. " " .. bag.attrs.type .. " " .. bag.attrs.macrotext .. " " .. tostring(bag.attrs.useOnKeyDown)
        .. " " .. bag.clicks[1] .. " " .. tostring(bag.scripts.OnClick), "SecureActionButtonTemplate macro "
        .. "/click MainMenuBarBackpackButton false AnyUp nil")
    check("bag row: the reload icon is a plain button", tostring(reload.template), "nil")
    reload.scripts.OnClick(reload, "LeftButton")
    check("bag row: clicking the reload icon reloads", ctx.reloads, 1)
    reload.scripts.OnEnter(reload)
    check("bag row: reload tooltip", ctx.tip.title .. " / " .. texts(ctx.tip),
        "Reload UI / Click to reload the interface")
    reload.scripts.OnLeave(reload)
    check("bag row: BagsBar faded", ctx.state.frames.BagsBar.alpha .. " "
        .. tostring(ctx.state.frames.BagsBar.mouse), "0 false")
    ctx.run("layout off")
    check("bag row: hidden when the layout is off", ctx.row().shown, false)
    check("bag row: BagsBar restored", ctx.state.frames.BagsBar.alpha .. " "
        .. tostring(ctx.state.frames.BagsBar.mouse), "1 true")

    -- The faded bag bar's buttons keep their own mouse, so they must go off too, or the invisible backpack button
    -- catches clicks meant for the micro menu under it.
    local function button(mouse, ...)
        local kids = { ... }
        local b = { mouse = mouse }
        function b.IsMouseEnabled(self) return self.mouse end
        function b.EnableMouse(self, m) self.mouse = m end
        function b.GetChildren() return unpack(kids) end
        return b
    end
    local icon = button(true)
    local backpack, slot, odd = button(true, icon), button(false), button(true)
    odd.GetChildren = function() error("forbidden") end
    ctx.state.frames.BagsBar.GetChildren = function() return backpack, slot, "text", odd end
    ctx.run("layout on")
    check("bag row: BagsBar's buttons take no clicks", tostring(backpack.mouse) .. " " .. tostring(icon.mouse) .. " "
        .. tostring(slot.mouse) .. " " .. tostring(odd.mouse), "false false false false")
    ctx.run("layout off")
    check("bag row: BagsBar's buttons get their mouse back", tostring(backpack.mouse) .. " " .. tostring(icon.mouse)
        .. " " .. tostring(slot.mouse) .. " " .. tostring(odd.mouse), "true true false true")
    ctx.state.frames.BagsBar.GetChildren = nil
    ctx.fire("BAG_UPDATE_DELAYED")
    check("bag row: events while off keep it hidden", ctx.row().shown, false)
    check("bag row: no Blizzard frame hidden or hooked", #ctx.state.touched .. " " .. tostring(ctx.state.hooked),
        "0 nil")
    ctx.bags[0][2] = 1
    local rowBefore = ctx.row()
    ctx.run("layout on")
    check("bag row: shown again and updated, same frames", tostring(ctx.row().shown) .. " "
        .. tostring(ctx.row() == rowBefore) .. " " .. #ctx.icons() .. " " .. ctx.text(),
        "true true 1 " .. GENERAL_ICON .. " 1/58")
end

do
    local ctx = loadBags()
    ctx.env.MainMenuBarBackpackButton = nil
    ctx.run("layout on")
    check("bag row: not ready stays dark, BagsBar kept", #ctx.icons() .. " " .. ctx.state.frames.BagsBar.alpha, "0 1")

    ctx = loadBags({ frames = {} })
    ctx.run("layout on")
    check("bag row: no BagsBar still shows", ctx.row().shown, true)

    local reloads = 0
    ctx = loadBags({ env = { C_UI = {}, ReloadUI = function() reloads = reloads + 1 end } })
    ctx.run("layout on")
    ctx.reload().scripts.OnClick(ctx.reload(), "LeftButton")
    check("bag row: the global ReloadUI without C_UI.Reload", reloads, 1)

    ctx = loadBags({ env = { C_UI = false } })
    ctx.run("layout on")
    check("bag row: no reload function, no reload icon; the bag icon is rightmost", tostring((ctx.reload())) .. " "
        .. ctx.icons()[1].points[1][4] .. " " .. ctx.row().width, "nil 0 28")

    ctx = loadBags({ env = { GetInventoryItemTexture = false } })
    ctx.bags[1] = { 20, 3, 8 }
    ctx.run("layout on")
    check("bag row: the bag icon keeps the backpack icon without the icon API", ctx.text(), GENERAL_ICON .. " 20/48")
    local b = ctx.icons()[1]
    ctx.env.GameTooltip = nil
    b.scripts.OnEnter(b)
    b.scripts.OnLeave(b)
    ctx.reload().scripts.OnEnter(ctx.reload())
    check("bag row: no GameTooltip is harmless", b.shown, true)

    ctx = loadBags({ locale = "zhTW" })
    ctx.bags[1] = { 20, 3, 8 }
    ctx.env.C_Container.GetBagName = nil
    ctx.run("layout on")
    local zb = ctx.icons()[1]
    zb.scripts.OnEnter(zb)
    check("zhTW bag row tooltip, no bag names", ctx.tip.title .. " / " .. texts(ctx.tip),
        "背包 / 一般背包：剩餘 17/28 / 專業背包：剩餘 3/20 / 點擊開啟背包")
    ctx.reload().scripts.OnEnter(ctx.reload())
    check("zhTW reload tooltip", ctx.tip.title .. " / " .. texts(ctx.tip), "重新載入介面 / 點擊重新載入介面")

    ctx = loadBags({ layouts = { editLayout(), editLayout("Tandem") }, active = 4,
        db = { schemaVersion = 11, layout = { on = true, previous = { name = "view", type = 1 } } } })
    ctx.fire("PLAYER_LOGIN")
    check("bag row: relogin with the layout on shows it", tostring(ctx.row().shown) .. " " .. ctx.text(),
        "true " .. GENERAL_ICON .. " 19/38")
end

-- The reagent bag: summed into the bag icon, opened and closed with the other bags through the default reagent bag
-- slot's click, and B pointed at the same secure opener.
do
    local binds, cleared = {}, 0
    local enum = copyTable(LAYOUT_ENUM)
    enum.BagIndex = { ReagentBag = 5 }
    local ctx = loadBags({ env = {
        Enum = enum,
        CharacterReagentBag0Slot = {},
        GetBindingKey = function(action)
            if action == "OPENALLBAGS" then
                return "SHIFT-B"
            elseif action == "TOGGLEBACKPACK" then
                return "B"
            end
        end,
        SetOverrideBindingClick = function(owner, priority, key, button)
            binds[#binds + 1] = key .. ">" .. button .. ">" .. tostring(owner.name) .. ">" .. tostring(priority)
        end,
        ClearOverrideBindings = function() cleared = cleared + 1 end,
    } })
    ctx.bags[5] = { 20, 7, 0 }
    ctx.run("layout on")
    check("reagent bag: summed into the bag icon", ctx.text(), GENERAL_ICON .. " 26/58")
    local r = ctx.icons()[1]
    r.scripts.OnEnter(r)
    check("reagent bag: its own tooltip line, last", ctx.tip.title .. " / " .. texts(ctx.tip),
        "Bags / General bags: 19/38 free / Bag0, Bag1, Bag2 / Reagent bag: 7/20 free / Bag5 / Click to open your bags")
    local BOTH = "/click MainMenuBarBackpackButton\n/click CharacterReagentBag0Slot"
    check("reagent bag: the bag icon clicks the backpack button, then the reagent bag slot", r.attrs.macrotext, BOTH)
    ctx.fire("PLAYER_LOGIN")
    check("reagent bag: every open-all-bags and open-backpack key clicks Tandem's opener",
        table.concat(binds, " ") .. " " .. cleared,
        "SHIFT-B>TandemOpenAllBags>TandemOpenAllBags>false B>TandemOpenAllBags>TandemOpenAllBags>false 1")
    local opener
    for _, w in ipairs(ctx.ui.widgets) do
        if w.name == "TandemOpenAllBags" then
            opener = w
        end
    end
    check("reagent bag: the opener is a secure button running the same macro on key up",
        opener.template .. " " .. opener.attrs.type .. " " .. tostring(opener.attrs.useOnKeyDown) .. " "
        .. opener.attrs.macrotext, "SecureActionButtonTemplate macro false " .. BOTH)
    ctx.bags[5] = nil
    ctx.fire("BAG_UPDATE_DELAYED")
    check("reagent bag: none equipped clicks only the backpack button",
        opener.attrs.macrotext .. " | " .. ctx.icons()[1].attrs.macrotext,
        "/click MainMenuBarBackpackButton | /click MainMenuBarBackpackButton")

    binds = {}
    ctx.state.combat = true
    ctx.fire("PLAYER_LOGIN")
    check("reagent bag: no binding change in combat", #binds, 0)
    ctx.state.combat = false
    ctx.fire("PLAYER_REGEN_ENABLED")
    check("reagent bag: bound when combat ends", #binds, 2)

    -- No reagent bag slot button on the client: only the backpack button is clicked.
    ctx = loadBags({ env = { Enum = enum } })
    ctx.bags[5] = { 20, 7, 0 }
    ctx.run("layout on")
    check("reagent bag: no slot button clicks only the backpack button", ctx.icons()[1].attrs.macrotext,
        "/click MainMenuBarBackpackButton")
end

-- Shift with a number key: every Shift key still bound to an action bar page presses its plain key's action button.
do
    local binds, cleared = {}, 0
    local pages = { ACTIONPAGE1 = { "SHIFT-1" }, ACTIONPAGE3 = { "SHIFT-3", "CTRL-3" }, ACTIONPAGE4 = { "SHIFT-F" },
        ACTIONPAGE5 = { "F5" }, ACTIONPAGE6 = { "SHIFT-6" } }
    local actions = { ["1"] = "ACTIONBUTTON1", ["3"] = "ACTIONBUTTON3", F = "JUMP", ["6"] = "" }
    local env = {
        GetBindingKey = function(action) return unpack(pages[action] or {}) end,
        GetBindingAction = function(key) return actions[key] end,
        SetOverrideBinding = function(owner, priority, key, action)
            binds[#binds + 1] = type(owner) .. " " .. tostring(priority) .. " " .. key .. ">" .. action
        end,
        ClearOverrideBindings = function() cleared = cleared + 1 end,
    }
    local ctx = loadBags({ env = env })
    ctx.fire("PLAYER_LOGIN")
    check("shift keys: only a Shift page key whose plain key is an action button is overridden",
        table.concat(binds, " | ") .. " " .. cleared,
        "table false SHIFT-1>ACTIONBUTTON1 | table false SHIFT-3>ACTIONBUTTON3 1")
    ctx.fire("PLAYER_REGEN_ENABLED")
    check("shift keys: nothing pending, combat end binds nothing again", #binds, 2)

    binds = {}
    ctx.state.combat = true
    ctx.fire("PLAYER_LOGIN")
    check("shift keys: no binding change in combat", #binds, 0)
    ctx.state.combat = false
    ctx.fire("PLAYER_REGEN_ENABLED")
    check("shift keys: bound when combat ends", #binds, 2)

    binds = {}
    pages = {}
    ctx.fire("PLAYER_LOGIN")
    check("shift keys: no page key bound changes nothing", #binds, 0)
end

-- The bag row in combat: the bag icon is secure, so only its count changes; the row is laid out again and the
-- macro set once combat ends.
do
    local enum = copyTable(LAYOUT_ENUM)
    enum.BagIndex = { ReagentBag = 5 }
    local ctx = loadBags({ env = { Enum = enum, CharacterReagentBag0Slot = {} } })
    ctx.run("layout on")
    local bag = ctx.icons()[1]
    local points = #bag.points
    ctx.state.combat = true
    ctx.bags[0][2] = 1
    ctx.bags[5] = { 20, 7, 0 }
    ctx.fire("BAG_UPDATE_DELAYED")
    check("bag row combat: the count changes, nothing moves, the macro waits", ctx.text() .. " " .. #bag.points
        .. " " .. bag.attrs.macrotext, GENERAL_ICON .. " 22/58 " .. points .. " /click MainMenuBarBackpackButton")
    ctx.state.combat = false
    ctx.fire("PLAYER_REGEN_ENABLED")
    check("bag row combat: the macro is set when combat ends", bag.attrs.macrotext,
        "/click MainMenuBarBackpackButton\n/click CharacterReagentBag0Slot")
end

-- Loads the layout as a Shaman: ctx.t is GetTime; ctx.weapon is GetWeaponEnchantInfo's returns (n of them);
-- ctx.auras[name] = aura data for C_UnitAuras.GetAuraDataBySpellName and ctx.buffs the UnitBuff list
-- { name, icon, count, expiration }; ctx.mana = { cur, max }; ctx.tickers lists C_Timer.NewTicker calls; ctx.calls
-- counts weapon, weapon icon, aura and power API calls; ctx.tip is GameTooltip. opts.class is the class file.
local function loadShaman(opts)
    opts = opts or {}
    local ui = { widgets = {} }
    local ctx
    local spells = { [324] = "Lightning Shield", [24398] = "Water Shield" }
    local env = {
        UIParent = { name = "UIParent" },
        GameTooltip = barTooltip(),
        UnitClass = function() return "Class", opts.class or "SHAMAN" end,
        GetTime = function() return ctx.t end,
        GetWeaponEnchantInfo = function()
            ctx.calls = ctx.calls + 1
            local w = ctx.weapon
            if w.n == 6 then
                return w[1], w[2], w[3], w[4], w[5], w[6]
            end
            return w[1], w[2], w[3], w[4], w[5], w[6], w[7], w[8]
        end,
        GetInventoryItemTexture = function(unit, slot)
            ctx.calls = ctx.calls + 1
            return unit == "player" and ({ [16] = "mhIcon", [17] = "ohIcon" })[slot] or nil
        end,
        C_Spell = { GetSpellName = function(id) return spells[id] end },
        UnitPower = function(unit, kind)
            ctx.calls = ctx.calls + 1
            return unit == "player" and kind == 0 and ctx.mana[1] or nil end,
        UnitPowerMax = function(unit, kind) return unit == "player" and kind == 0 and ctx.mana[2] or nil end,
        C_Timer = { NewTicker = function(interval, fn)
            local t = { interval = interval, fn = fn }
            function t.Cancel(self) self.cancelled = true end
            ctx.tickers[#ctx.tickers + 1] = t
            return t
        end },
    }
    env.UnitBuff = function(unit, i)
        ctx.calls = ctx.calls + 1
        local b = unit == "player" and ctx.buffs[i]
        if b then
            return b[1], b[2], b[3], nil, nil, b[4]
        end
    end
    env.C_UnitAuras = { GetAuraDataBySpellName = function(unit, name, filter)
        ctx.calls = ctx.calls + 1
        return unit == "player" and filter == "HELPFUL" and ctx.auras[name] or nil
    end }
    for k, v in pairs(opts.env or {}) do
        env[k] = v
    end
    ctx = loadLayout({ env = env, locale = opts.locale, db = opts.db, layouts = opts.layouts, active = opts.active,
        widgets = function(kind, name, parent, template)
            return newWidget(ui, kind, name, parent, template)
        end })
    ctx.ui, ctx.t, ctx.weapon, ctx.auras, ctx.buffs = ui, 100, { n = 8 }, {}, {}
    ctx.mana, ctx.tickers, ctx.calls, ctx.tip = { 800, 1000 }, {}, 0, env.GameTooltip
    function ctx.live()
        local n = 0
        for _, t in ipairs(ctx.tickers) do
            n = n + (t.cancelled and 0 or 1)
        end
        return n
    end
    return ctx
end

-- The swing timer: for every class, a bar under the hint row while in combat or while auto attack is on, hidden
-- otherwise; empty with auto attack off, else counting down from the last main-hand swing seen on the target's
-- UNIT_COMBAT; casts, Windfury and off-hand swings do not reset it, an on-next-swing cast does; the speed is read out
-- of combat and the measured gap used in combat. A white marker on it is the global cooldown; a cast or channel with
-- no live swing takes the fill, with the spell's icon, and with a live swing gets a blue marker at its end.
do
    local SECRET = setmetatable({}, { __index = function() error("secret") end })
    local sw = { speed = 3.0 }
    local names = { [78] = "Heroic Strike", [285] = "Heroic Strike", [17364] = "Stormstrike", [845] = "Cleave",
        [6807] = "Maul", [2973] = "Raptor Strike" }
    local swingEnv = {
        issecretvalue = function(v) return rawequal(v, SECRET) end,
        UnitAttackSpeed = function(unit)
            if unit == "player" then
                return sw.speed, sw.off
            end
        end,
        UnitRangedDamage = function(unit)
            if unit == "player" then
                return sw.wand, 1, 2
            end
        end,
        C_Spell = { GetSpellName = function(id) return names[id] end },
    }
    local function named(ctx, name)
        for _, w in ipairs(ctx.ui.widgets) do
            if w.name == name then
                return w
            end
        end
        return nil
    end
    local function find(ctx, kind)
        for _, w in ipairs(ctx.ui.widgets) do
            if w.kind == kind then
                return w
            end
        end
    end
    local function fire(ctx, event, ...)
        local w = named(ctx, "TandemSwingEvents")
        w.scripts.OnEvent(w, event, ...)
    end
    local function hit(ctx, t, action, school)
        ctx.t = t
        fire(ctx, "UNIT_COMBAT", "target", action or "WOUND", 0, 0, school or 1)
    end
    local function state(ctx, t)
        ctx.t = t
        local timer = named(ctx, "TandemSwingTimer")
        timer.scripts.OnUpdate(timer)
        local bar, label = find(ctx, "StatusBar"), nil
        for _, w in ipairs(ctx.ui.widgets) do
            if w.kind == "FontString" and w.parent == bar then
                label = w
            end
        end
        return ("%.2f %s"):format(find(ctx, "StatusBar").value, label.text)
    end

    local ctx = loadShaman({ class = "MAGE", env = swingEnv })
    local register, registered = WIDGET.RegisterEvent, {}
    WIDGET.RegisterEvent = function(w, ev)
        if w.name == "TandemSwingEvents" then
            registered[ev] = true
        end
    end
    ctx.fire("PLAYER_LOGIN")
    WIDGET.RegisterEvent = register
    check("swing: its event frame registers combat entered and left", tostring(registered.PLAYER_REGEN_DISABLED) .. " "
        .. tostring(registered.PLAYER_REGEN_ENABLED), "true true")
    local mage = named(ctx, "TandemSwingTimer")
    local Mode = ctx.addon.Swing.Mode
    check("swing: a caster class gets the hidden bar and its events, idle", tostring(mage.shown) .. " "
        .. tostring(named(ctx, "TandemSwingEvents") ~= nil) .. " " .. Mode(), "false true idle")
    ctx.t = 50
    fire(ctx, "PLAYER_REGEN_DISABLED")
    check("swing: entering combat shows it empty, blank and silver", tostring(mage.shown) .. " " .. state(ctx, 50)
        .. " " .. table.concat(find(ctx, "StatusBar").barColor, ",") .. " " .. Mode(), "true 0.00  0.75,0.75,0.75 idle")
    hit(ctx, 51)
    check("swing: a hit with auto attack off leaves it empty", state(ctx, 51), "0.00 ")
    ctx.t = 51.8
    fire(ctx, "PLAYER_ENTER_COMBAT")
    hit(ctx, 52)
    check("swing: a caster's auto attack counts down in swing mode", state(ctx, 52) .. " " .. Mode(), "1.00 3.0 swing")
    fire(ctx, "PLAYER_LEAVE_COMBAT")
    check("swing: auto attack off in combat keeps it shown, empty and blank", tostring(mage.shown) .. " "
        .. state(ctx, 52.5) .. " " .. Mode(), "true 0.00  idle")
    fire(ctx, "PLAYER_REGEN_ENABLED")
    check("swing: leaving combat with auto attack off hides it", tostring(mage.shown), "false")
    fire(ctx, "PLAYER_ENTER_COMBAT")
    fire(ctx, "PLAYER_REGEN_DISABLED")
    fire(ctx, "PLAYER_REGEN_ENABLED")
    check("swing: leaving combat with auto attack on keeps it shown", tostring(mage.shown), "true")
    fire(ctx, "PLAYER_LEAVE_COMBAT")
    check("swing: then auto attack off hides it", tostring(mage.shown), "false")

    swingEnv.InCombatLockdown = function() return true end
    ctx = loadShaman({ class = "MAGE", env = swingEnv })
    ctx.fire("PLAYER_LOGIN")
    check("swing: a login in combat shows it at once", tostring(named(ctx, "TandemSwingTimer").shown), "true")
    swingEnv.InCombatLockdown = function() return SECRET end
    swingEnv.UnitAffectingCombat = function(unit) return unit == "player" end
    ctx = loadShaman({ class = "PRIEST", env = swingEnv })
    ctx.fire("PLAYER_LOGIN")
    check("swing: a login in combat by UnitAffectingCombat shows it too",
        tostring(named(ctx, "TandemSwingTimer").shown), "true")
    swingEnv.UnitAffectingCombat = function() return SECRET end
    ctx = loadShaman({ class = "PRIEST", env = swingEnv })
    ctx.fire("PLAYER_LOGIN")
    check("swing: secret combat reads at login leave it hidden", tostring(named(ctx, "TandemSwingTimer").shown),
        "false")
    swingEnv.InCombatLockdown, swingEnv.UnitAffectingCombat = nil, nil

    ctx = loadShaman({ class = "WARRIOR", env = swingEnv })
    ctx.fire("PLAYER_LOGIN")
    local timer = named(ctx, "TandemSwingTimer")
    local p = timer.points[1]
    check("swing: a hidden 200x20 bar under the hint row", table.concat({ tostring(timer.shown), timer.width,
        timer.height, p[1], p[3], p[4], p[5], tostring(timer.mouse) }, " "), "false 200 20 CENTER CENTER 0 -116 false")
    check("swing: its own event frame", tostring(named(ctx, "TandemSwingEvents") ~= nil), "true")
    hit(ctx, 100)
    check("swing: nothing before auto attack", tostring(timer.shown), "false")
    ctx.t = 100.8
    fire(ctx, "PLAYER_ENTER_COMBAT")
    check("swing: auto attack shows the provisional countdown from its start on the kept speed",
        tostring(timer.shown) .. " " .. state(ctx, 100.8), "true 1.00 3.0")
    local zone
    for _, w in ipairs(ctx.ui.widgets) do
        if w.kind == "Texture" and w.parent == timer and w.layer == "BACKGROUND" and w.sublevel == 1 then
            zone = w
        end
    end
    local function provisional(t)
        local bar = find(ctx, "StatusBar")
        local label
        for _, w in ipairs(ctx.ui.widgets) do
            if w.kind == "FontString" and w.parent == bar then
                label = w
            end
        end
        return ("%s %s %s %s"):format(state(ctx, t), tostring(bar.barAlpha), table.concat(label.textColor, ","),
            tostring(zone.shown))
    end
    check("swing: provisional: faded fill, grey seconds, no warning band", provisional(100.9),
        "0.97 2.9 0.45 0.7,0.7,0.7 false")
    check("swing: provisional: never gold near its end", provisional(103.5) .. " "
        .. table.concat(find(ctx, "StatusBar").barColor, ","), "0.10 0.3 0.45 0.7,0.7,0.7 false 0.75,0.75,0.75")
    check("swing: provisional: at 0 it stays empty and blank", provisional(103.8) .. " | " .. provisional(104.5),
        "0.00  0.45 0.7,0.7,0.7 false | 0.00  0.45 0.7,0.7,0.7 false")
    ctx.t = 100.8
    fire(ctx, "PLAYER_LEAVE_COMBAT")
    fire(ctx, "PLAYER_ENTER_COMBAT")
    sw.speed = SECRET
    hit(ctx, 101)
    check("swing: a swing starts the countdown on the kept speed", state(ctx, 101) .. " | " .. state(ctx, 102.5),
        "1.00 3.0 | 0.50 1.5")
    check("swing: the first swing replaces the provisional countdown: full fill, white seconds, the band shown",
        provisional(101), "1.00 3.0 1 1,1,1 true")
    hit(ctx, 101.3)
    hit(ctx, 102, "WOUND", 4)
    check("swing: a Windfury attack 0.3 s later and a fire hit leave it", state(ctx, 102), "0.67 2.0")
    hit(ctx, 103.4, "DODGE")
    check("swing: a dodge is a swing; a 2.4 s gap is the new period (haste)", state(ctx, 104.6), "0.50 1.2")
    ctx.t = 105
    fire(ctx, "UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 17364)
    hit(ctx, 105.05)
    hit(ctx, 105.08, "PARRY")
    check("swing: an instant strike's hits leave it", state(ctx, 105.2), "0.25 0.6")
    hit(ctx, 110.2, "MISS")
    check("swing: a miss after unseen swings falls back to the kept speed", state(ctx, 110.2), "1.00 3.0")
    ctx.t = 113
    fire(ctx, "UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 285)
    check("swing: Heroic Strike (any rank) is a swing", state(ctx, 113), "1.00 2.8")
    local fill = find(ctx, "StatusBar")
    local function tinted()
        return table.concat(fill.barColor, ",")
    end
    local function look(t)
        return (state(ctx, t) .. " " .. tinted()):gsub("0%.75,0%.75,0%.75", "silver")
    end
    local Warning = ctx.addon.Swing.Warning
    check("swing: the warning is 0.2 of the period within 0.45..0.9 s", ("%.2f %.2f %.2f %.2f"):format(Warning(1.5),
        Warning(2.8), Warning(3.6), Warning(5)), "0.45 0.56 0.72 0.90")
    check("swing: gold with 0.5 s left of a 2.8 s period", look(115.3), "0.18 0.5 1,0.82,0")
    check("swing: the seconds turn gold with the fill", provisional(115.3), "0.18 0.5 1 1,0.82,0 true")
    check("swing: the warning band: faint gold on the track at the bar's left end, Warning(2.8) / 2.8 of it wide",
        ("%s %s %s %s %s %s %.1f"):format(table.concat(zone.colorTexture, ","), zone.layer, tostring(zone.sublevel),
            zone.points[1][1], zone.points[1][4], zone.points[2][1], zone.width),
        "1,0.82,0,0.18 BACKGROUND 1 TOPLEFT 3 BOTTOMLEFT 38.8")
    local label
    for _, w in ipairs(ctx.ui.widgets) do
        if w.kind == "FontString" and w.parent == fill then
            label = w
        end
    end
    check("swing: the seconds sit centred inside the bar, 14 OUTLINE", ("%s %s %s %s"):format(label.points[1][1],
        label.points[1][3], label.font[2], label.font[3]), "CENTER CENTER 14 OUTLINE")
    local spark
    for _, w in ipairs(ctx.ui.widgets) do
        if w.kind == "Texture" and w.texture == "Interface\\CastingBar\\UI-CastingBar-Spark" then
            spark = w
        end
    end
    check("swing: the casting bar spark rides the fill's edge", ("%s %s %.0f"):format(tostring(spark.shown),
        spark.points[#spark.points][3], spark.points[#spark.points][4]), "true LEFT 35")
    check("swing: silver with 0.6 s left", look(115.2), "0.21 0.6 silver")
    check("swing: due: empty, silver and blank", look(115.9), "0.00  silver")
    check("swing: no spark on an empty bar", tostring(spark.shown), "false")
    check("swing: long overdue it stays empty and silver", look(117), "0.00  silver")
    hit(ctx, 116.1)
    check("swing: the next swing brings back the silver countdown", look(116.1), "1.00 3.1 silver")
    fire(ctx, "PLAYER_LEAVE_COMBAT")
    check("swing: auto attack off hides it", tostring(timer.shown), "false")
    ctx.t = 117
    fire(ctx, "PLAYER_ENTER_COMBAT")
    check("swing: a new fight starts a provisional countdown", state(ctx, 117), "1.00 3.0")
    check("swing: before the first swing it counts down in silver", look(117.3), "0.90 2.7 silver")
    sw.speed = 2.0
    fire(ctx, "PLAYER_REGEN_ENABLED")
    hit(ctx, 117.35)
    hit(ctx, 118.85)
    check("swing: a plain speed read out of combat is kept; a 1.5 s gap is a swing on a 2.0 speed",
        state(ctx, 118.85), "1.00 1.5")
    hit(ctx, 119.65)
    check("swing: an off-hand swing sooner than 0.7 of the speed leaves it", state(ctx, 119.65), "0.47 0.7")
    fire(ctx, "UNIT_COMBAT", "player", "WOUND", 0, 0, 1)
    fire(ctx, "UNIT_SPELLCAST_SUCCEEDED", "party1", "guid", 78)
    check("swing: other units' events leave it", state(ctx, 119.65), "0.47 0.7")

    -- The global cooldown: Cast works it out from the player's cast events, and a white marker on the bar shows it.
    local SENT, START, DONE = "UNIT_SPELLCAST_SENT", "UNIT_SPELLCAST_START", "UNIT_SPELLCAST_SUCCEEDED"
    local base, painted = {}, nil
    swingEnv.GetSpellBaseCooldown = function(id)
        local ms = base[id]
        return ms and 0 or nil, ms
    end
    -- Loads a class, logged in with the recorder on; returns the bar and its marker.
    local function gcdLoad(class)
        ctx = loadShaman({ class = class, env = swingEnv })
        ctx.run("debug on")
        local paintWith = WIDGET.SetColorTexture
        WIDGET.SetColorTexture = function(w, ...) w.painted = table.concat({ ... }, ",") end
        ctx.fire("PLAYER_LOGIN")
        WIDGET.SetColorTexture = paintWith
        local bar = named(ctx, "TandemSwingTimer")
        for _, w in ipairs(ctx.ui.widgets) do
            if w.kind == "Texture" and w.width == 2 and w.parent == find(ctx, "StatusBar") then
                painted = w
            end
        end
        return bar, painted
    end
    local function logged(what)
        local n = 0
        for _, line in ipairs(ctx.env.TandemDebug.log) do
            n = n + (line:find(what, 1, true) and 1 or 0)
        end
        return n
    end
    -- A pressed cast at t: its SENT (with the target before the GUID), then the event.
    local function press(t, id, event)
        ctx.t = t
        fire(ctx, SENT, "player", "Target", "guid" .. id, id)
        fire(ctx, event or DONE, "player", "guid" .. id, id)
    end
    local gbar, mark
    -- The marker at t: hidden (itself or with the bar), or its x from the bar's left.
    local function at(t)
        state(ctx, t)
        local pt = mark.points[#mark.points]
        return gbar.shown and mark.shown and ("%s %.1f"):format(pt[3], pt[4]) or "hidden"
    end
    local function mode()
        return ctx.addon.Swing.Mode()
    end
    local Gcd = function(t)
        local left, length = ctx.addon.Cast.Gcd(t)
        return left and ("%.2f/%.2f"):format(left, length) or "none"
    end

    base[100], base[200], base[300], base[17364] = 1500, 0, 1000, 1500
    gbar, mark = gcdLoad("MAGE")
    check("gcd: a 2 px white marker over the bar's inner height, hidden", ("%s %s %s %s"):format(tostring(mark.shown),
        mark.width, mark.height, mark.painted), "false 2 14 1,1,1,0.9")
    press(10, 100)
    check("gcd: an instant cast out of combat shows the bar, the marker at the right end", tostring(gbar.shown) .. " "
        .. at(10) .. " " .. mode(), "true LEFT 194.0 idle")
    check("gcd: half way 0.75 s later; the fill stays empty and blank", at(10.75) .. " | " .. state(ctx, 10.75),
        "LEFT 97.0 | 0.00 ")
    check("gcd: at 1.5 s the marker is hidden and the bar hides again", at(11.5) .. " " .. tostring(gbar.shown),
        "hidden false")
    check("gcd: a pressed cast logs no missing SENT", logged("gcd: no SENT"), 0)
    press(20, 200)
    check("gcd: an off-GCD spell (base cooldown 0) starts none", Gcd(20) .. " " .. tostring(gbar.shown), "none false")
    ctx.t = 30
    fire(ctx, DONE, "player", "proc", 100)
    check("gcd: a SUCCEEDED with no SENT (a proc) starts none", Gcd(30) .. " " .. at(30), "none hidden")
    ctx.t = 31.5
    fire(ctx, DONE, "player", "guid100", 100)
    check("gcd: a SENT more than 1 s old no longer counts", Gcd(31.5), "none")
    press(40, 300)
    check("gcd: the length is the spell's base cooldown", Gcd(40.25), "0.75/1.00")
    press(50, 78)
    check("gcd: an on-next-swing ability starts none", Gcd(50), "none")
    ctx.t = 60
    fire(ctx, SENT, "party1", "Target", "guid100", 100)
    fire(ctx, DONE, "party1", "guid100", 100)
    check("gcd: another unit's cast starts none", Gcd(60), "none")

    press(70, 100, START)
    check("gcd: a cast-time spell starts it at the cast's start", Gcd(70.5), "1.00/1.50")
    ctx.t = 72.5
    fire(ctx, DONE, "player", "guid100", 100)
    check("gcd: that cast's SUCCEEDED starts no second one", Gcd(72.5), "none")
    press(80, 100, START)
    ctx.t = 80.4
    fire(ctx, "UNIT_SPELLCAST_FAILED", "player", "other", 100)
    check("gcd: another cast's failure leaves it", Gcd(80.4), "1.10/1.50")
    fire(ctx, "UNIT_SPELLCAST_INTERRUPTED", "player", "guid100", 100)
    check("gcd: an interrupt of the started cast ends it and hides the bar", Gcd(80.4) .. " " .. at(80.4) .. " "
        .. tostring(gbar.shown), "none hidden false")
    press(90, 100, START)
    ctx.t = 90.2
    fire(ctx, SENT, "player", "Target", SECRET, 100)
    fire(ctx, "UNIT_SPELLCAST_FAILED", "player", SECRET, 100)
    check("gcd: a failure with a secret GUID (the same spell pressed again mid-cast) leaves it", Gcd(90.2),
        "1.30/1.50")
    ctx.t = 91.9
    fire(ctx, SENT, "player", "Target", SECRET, 100)
    fire(ctx, "UNIT_SPELLCAST_FAILED", "player", SECRET, 100)
    ctx.t = 92
    fire(ctx, DONE, "player", "guid100", 100)
    check("gcd: and the cast's own SUCCEEDED after such a press starts no second one", Gcd(92), "none")
    press(93, 100, START)
    ctx.t = 93.2
    fire(ctx, "UNIT_SPELLCAST_INTERRUPTED", "player", SECRET, 100)
    check("gcd: an interrupt with a secret GUID is matched by spell id", Gcd(93.2), "none")
    press(95, 100)
    ctx.t = 95.2
    fire(ctx, "UNIT_SPELLCAST_FAILED", "player", "guid100", 100)
    check("gcd: a failed press does not end an instant's GCD", Gcd(95.2), "1.30/1.50")

    base[100] = SECRET
    press(100, 100)
    check("gcd: a secret base cooldown uses the length read before", Gcd(100), "1.50/1.50")
    base[300] = 1000
    press(110, 400)
    press(113, 500)
    check("gcd: an unreadable, never read base cooldown is 1.5 s, logged once", Gcd(113.5) .. " "
        .. logged("gcd: base cooldown unreadable"), "1.00/1.50 1")

    -- The idle -> swing switch: the marker moves from the GCD's own scale to the swing's.
    sw.speed, base[100] = 3.0, 1500
    gbar, mark = gcdLoad("WARRIOR")
    press(200, 100)
    check("gcd: idle, 0.75 s left of 1.5 s: half way", at(200.75), "LEFT 97.0")
    fire(ctx, "PLAYER_ENTER_COMBAT")
    check("gcd: auto attack on, before the first swing: 0.75 s on the kept 3.0 s speed", at(200.75) .. " " .. mode(),
        "LEFT 48.5 swing")
    hit(ctx, 201)
    hit(ctx, 203.4)
    press(203.9, 17364)
    check("gcd: in swing mode its x is the GCD left over the 2.4 s period", at(204.4) .. " | " .. state(ctx, 204.4),
        "LEFT 80.8 | 0.58 1.4")
    check("gcd: the cast did not reset the swing; the marker is left of the fill's edge, ready before the swing",
        at(205.3) .. " | " .. state(ctx, 205.3), "LEFT 8.1 | 0.21 0.5")
    fire(ctx, "PLAYER_LEAVE_COMBAT")
    check("gcd: auto attack off out of combat keeps the bar until the GCD ends", tostring(gbar.shown) .. " "
        .. at(205.3) .. " / " .. at(205.5) .. " " .. tostring(gbar.shown), "true LEFT 12.9 / hidden false")

    -- No SENT ever seen (the event missing): every START and SUCCEEDED counts.
    gbar, mark = gcdLoad("MAGE")
    ctx.t = 300
    fire(ctx, DONE, "player", "guid100", 100)
    check("gcd: with no SENT this session a SUCCEEDED starts one", Gcd(300) .. " " .. at(300),
        "1.50/1.50 LEFT 194.0")
    ctx.t = 302
    fire(ctx, START, "player", "guid100", 100)
    check("gcd: and so does a START; logged once", Gcd(302) .. " " .. logged("gcd: no SENT"), "1.50/1.50 1")
    ctx.t = 304
    fire(ctx, DONE, "player", "guid100", 100)
    press(310, 300)
    ctx.t = 312
    fire(ctx, DONE, "player", "proc", 100)
    check("gcd: once a SENT is seen the rule is gated again", Gcd(310.5) .. " " .. Gcd(312), "0.50/1.00 none")
    -- A SENT whose spell id is secret (in combat) is a press of an unknown spell.
    for _, t in ipairs({ 320, 325 }) do
        ctx.t = t
        fire(ctx, SENT, "player", "Target", "guid100", SECRET)
        fire(ctx, DONE, "player", "guid100", 100)
    end
    check("gcd: a SENT with a secret id lets the next SUCCEEDED start one; logged once", Gcd(325) .. " " .. at(325)
        .. " " .. logged("gcd: secret SENT"), "1.50/1.50 LEFT 194.0 1")
    ctx.t = 327
    fire(ctx, DONE, "player", "proc", 100)
    check("gcd: a secret SENT more than 1 s old no longer counts", Gcd(327), "none")

    -- Casts and channels: Cast keeps the one under way, and with no live swing its time left is the bar's fill.
    local STOP, CUT, DELAYED = "UNIT_SPELLCAST_STOP", "UNIT_SPELLCAST_INTERRUPTED", "UNIT_SPELLCAST_DELAYED"
    local CHANNEL, CHANNEL_UPDATE = "UNIT_SPELLCAST_CHANNEL_START", "UNIT_SPELLCAST_CHANNEL_UPDATE"
    local CHANNEL_STOP = "UNIT_SPELLCAST_CHANNEL_STOP"
    -- What UnitCastingInfo and UnitChannelInfo give: { start ms, end ms, texture }; the spell data by id.
    local casts, spellInfo, textures = {}, {}, {}
    local HIDDEN = { SECRET, SECRET, SECRET }
    local function casting(key)
        return function(unit)
            local c = unit == "player" and casts[key]
            if c then
                return "Name", "Text", c[3], c[1], c[2]
            end
        end
    end
    swingEnv.UnitCastingInfo, swingEnv.UnitChannelInfo = casting("cast"), casting("channel")
    swingEnv.C_Spell.GetSpellInfo = function(id) return spellInfo[id] end
    swingEnv.C_Spell.GetSpellTexture = function(id) return textures[id] end
    local icon, blue
    -- Loads a class as gcdLoad does, and finds the spell icon and the cast-end marker too.
    local function castLoad(class)
        gbar, mark = gcdLoad(class)
        icon, blue = nil, nil
        for _, w in ipairs(ctx.ui.widgets) do
            if w.kind == "Texture" and w.parent == gbar and w.width == 20 then
                icon = w
            elseif w.kind == "Texture" and w.painted == "0.3,0.7,1,0.9" then
                blue = w
            end
        end
    end
    -- The fill, the seconds, the fill's colour and the mode at t.
    local function show(t)
        return ("%s %s %s"):format(state(ctx, t), table.concat(find(ctx, "StatusBar").barColor, ","), mode())
    end
    local function iconAt(t)
        state(ctx, t)
        return gbar.shown and icon.shown and tostring(icon.texture) or "hidden"
    end
    local function blueAt(t)
        state(ctx, t)
        local pt = blue.points[#blue.points]
        return blue.shown and ("%s %.1f"):format(pt[3], pt[4]) or "hidden"
    end
    local Casting = function(t)
        local left, duration, texture, channel = ctx.addon.Cast.Casting(t)
        return left and ("%.2f/%.2f %s %s"):format(left, duration, tostring(texture), tostring(channel)) or "none"
    end
    local function event(t, name, id, guid)
        ctx.t = t
        fire(ctx, name, "player", guid or ("guid" .. id), id)
    end

    local registerUnit, units = WIDGET.RegisterUnitEvent, {}
    WIDGET.RegisterUnitEvent = function(w, ev, unit)
        if w.name == "TandemSwingEvents" then
            units[#units + 1] = ev:gsub("UNIT_SPELLCAST_", "") .. "=" .. unit
        end
    end
    base[133], base[5143] = 1500, 1500
    castLoad("MAGE")
    WIDGET.RegisterUnitEvent = registerUnit
    table.sort(units)
    check("cast: the event frame takes the player's cast, pushback and channel events", table.concat(units, " "),
        "CHANNEL_START=player CHANNEL_STOP=player CHANNEL_UPDATE=player DELAYED=player FAILED=player"
        .. " INTERRUPTED=player SENT=player START=player STOP=player SUCCEEDED=player UNIT_COMBAT=target")
    local at2 = icon.points[#icon.points]
    check("cast: a hidden 20x20 icon 2 px left of the frame, a hidden 2 px blue marker under the white one",
        ("%s %s %s %s %s %g %g / %s %s %s"):format(tostring(icon.shown), icon.width, icon.height, at2[1], at2[3],
        at2[4], at2[5], tostring(blue.shown), blue.width, blue.height), "false 20 20 RIGHT LEFT -2 0 / false 2 14")
    check("cast: none runs", Casting(399), "none")

    casts.cast = { 400000, 402500, "infoIcon" }
    press(400, 133, START)
    check("cast: a 2.5 s cast out of combat shows the bar, full in the casting bar's gold, in cast mode",
        tostring(gbar.shown) .. " " .. show(400), "true 1.00 2.5 1,0.7,0 cast")
    check("cast: its times come from UnitCastingInfo, its icon from there when the spell's is unreadable",
        Casting(400.5) .. " / " .. iconAt(400.5), "2.00/2.50 infoIcon false / infoIcon")
    check("cast: the GCD marker runs on the cast's length", at(400.75), "LEFT 58.2")
    check("cast: it drains with the seconds left", show(401.5), "0.40 1.0 1,0.7,0 cast")
    local castLabel, band
    for _, w in ipairs(ctx.ui.widgets) do
        if w.kind == "FontString" and w.parent == find(ctx, "StatusBar") then
            castLabel = w
        elseif w.kind == "Texture" and w.parent == gbar and w.layer == "BACKGROUND" and w.sublevel == 1 then
            band = w
        end
    end
    check("cast: its seconds in the same centred white label, full fill, no warning band",
        ("%s %s %s %s"):format(castLabel.points[1][1], table.concat(castLabel.textColor, ","),
        tostring(find(ctx, "StatusBar").barAlpha), tostring(band.shown)), "CENTER 1,1,1 1 false")
    local edge
    for _, w in ipairs(ctx.ui.widgets) do
        if w.kind == "Texture" and w.texture == "Interface\\CastingBar\\UI-CastingBar-Spark" then
            edge = w
        end
    end
    check("cast: the spark rides the fill's edge; no cast-end marker in cast mode", ("%s %.1f %s"):format(
        tostring(edge.shown), edge.points[#edge.points][4], blueAt(401.5)), "true 77.6 hidden")
    casts.cast = { 400000, 403000, "infoIcon" }
    event(401.5, DELAYED, 133)
    check("cast: a pushback takes the new times", show(401.5) .. " / " .. Casting(401.5),
        "0.50 1.5 1,0.7,0 cast / 1.50/3.00 infoIcon false")
    casts.cast = HIDDEN
    event(402, DELAYED, 133)
    check("cast: a pushback with secret times keeps the old end", show(402.5), "0.17 0.5 1,0.7,0 cast")
    check("cast: past that end it stays, empty and blank, with its icon", show(403.5) .. " " .. iconAt(403.5) .. " "
        .. tostring(gbar.shown) .. " " .. tostring(edge.shown), "0.00  1,0.7,0 cast infoIcon true false")
    event(403.6, STOP, 133)
    check("cast: its STOP ends it and hides the bar and the icon", Casting(403.6) .. " " .. mode() .. " "
        .. tostring(gbar.shown) .. " " .. iconAt(403.6), "none idle false hidden")

    casts.cast, textures[133] = { 410000, 412500, "infoIcon" }, "fireball"
    fire(ctx, "PLAYER_REGEN_DISABLED")
    press(410, 133, START)
    check("cast: the spell's own icon comes first", iconAt(411), "fireball")
    event(411, "UNIT_SPELLCAST_FAILED", 133, "other")
    check("cast: another cast's failure leaves it", show(411), "0.60 1.5 1,0.7,0 cast")
    event(411, STOP, 133, "other")
    event(411, STOP, 116)
    check("cast: so does another cast's STOP", show(411), "0.60 1.5 1,0.7,0 cast")
    event(411, CUT, 133)
    check("cast: an interrupt empties it", Casting(411) .. " | " .. show(411) .. " " .. iconAt(411),
        "none | 0.00  0.75,0.75,0.75 idle hidden")
    fire(ctx, "PLAYER_REGEN_ENABLED")
    press(413, 133, START)
    event(415.5, DONE, 133)
    check("cast: its SUCCEEDED ends it", Casting(415.5) .. " " .. mode(), "none idle")
    check("cast: UnitCastingInfo as the source is logged once", logged("cast: source=info"), 1)

    casts.cast, spellInfo[133] = HIDDEN, { castTime = 2500 }
    press(420, 133, START)
    check("cast: secret casting info falls back to the spell's cast time from now; logged", show(421) .. " / "
        .. Casting(421) .. " " .. logged("cast: source=spellinfo"),
        "0.60 1.5 1,0.7,0 cast / 1.50/2.50 fireball false 1")
    event(421, STOP, 133, SECRET)
    check("cast: a STOP with a secret GUID ends it by spell id", Casting(421), "none")
    casts.cast = nil
    press(425, 133, START)
    check("cast: missing casting info falls back the same way", Casting(426), "1.50/2.50 fireball false")
    event(426, STOP, SECRET, SECRET)
    check("cast: a STOP with a secret spell id ends it too", Casting(426), "none")
    spellInfo[133] = { castTime = SECRET }
    press(430, 133, START)
    check("cast: with a secret cast time too none is shown; logged; the GCD still runs", Casting(430.5) .. " "
        .. mode() .. " " .. logged("cast: source=none") .. " " .. Gcd(430.5), "none idle 1 1.00/1.50")
    event(431, CUT, 133)
    spellInfo[133] = { castTime = 0 }
    press(435, 133, START)
    check("cast: a cast time of 0 shows none", Casting(435), "none")
    event(435, CUT, 133)
    spellInfo[133] = SECRET
    press(437, 133, START)
    check("cast: secret spell data shows none; each source logged once", Casting(437) .. " "
        .. logged("cast: source="), "none 3")
    event(437, CUT, 133)

    casts.channel = { 440000, 443000, "channelIcon" }
    ctx.t = 440
    fire(ctx, SENT, "player", "Target", "guid5143", 5143)
    fire(ctx, CHANNEL, "player", "guid5143", 5143)
    fire(ctx, DONE, "player", "guid5143", 5143)
    check("cast: a channel is green and outlasts its SUCCEEDED, which starts its GCD", show(441.5) .. " / "
        .. Casting(441.5) .. " / " .. Gcd(440.5), "0.50 1.5 0,1,0 cast / 1.50/3.00 channelIcon true / 1.00/1.50")
    event(441.5, STOP, 5143)
    event(441.5, DELAYED, 5143)
    check("cast: a cast's STOP and pushback leave a channel", Casting(441.5), "1.50/3.00 channelIcon true")
    casts.channel = { 440000, 442500, "channelIcon" }
    event(441.5, CHANNEL_UPDATE, 5143)
    check("cast: a channel's pushback takes the new times", show(441.5), "0.40 1.0 0,1,0 cast")
    casts.channel = HIDDEN
    event(441.6, CHANNEL_UPDATE, 5143)
    check("cast: one with secret times keeps the old end", Casting(442), "0.50/2.50 channelIcon true")
    event(442, CHANNEL_STOP, 5143)
    check("cast: CHANNEL_STOP ends it", Casting(442) .. " " .. mode(), "none idle")
    event(445, CHANNEL, 5143)
    check("cast: a channel with secret times shows none", Casting(445) .. " " .. logged("cast: source=none"),
        "none 1")
    casts.channel = { 450000, 453000, "channelIcon" }
    event(450, CHANNEL, 5143)
    event(451, CUT, 5143)
    check("cast: an interrupt ends a channel", Casting(451), "none")
    casts.cast, spellInfo[133] = { 460000, 462500, "infoIcon" }, nil
    press(460, 133, START)
    ctx.t = 461
    fire(ctx, START, "party1", "guid133", 133)
    fire(ctx, STOP, "party1", "guid133", 133)
    check("cast: another unit's events leave it", Casting(461) .. " " .. mode(), "1.50/2.50 fireball false cast")
    event(462.5, STOP, 133)

    -- With a live swing the fill stays the swing's and a blue marker stands at the cast's end.
    sw.speed = 3.0
    castLoad("WARRIOR")
    ctx.t = 500.8
    fire(ctx, "PLAYER_ENTER_COMBAT")
    hit(ctx, 501)
    hit(ctx, 503.4)
    casts.cast = { 504000, 505500, "infoIcon" }
    press(504, 133, START)
    check("cast: with a live swing the fill stays the swing's, silver, with no icon", show(504.4) .. " "
        .. iconAt(504.4), "0.58 1.4 0.75,0.75,0.75 swing hidden")
    check("cast: the blue marker is at the cast's time left over the 2.4 s period", blueAt(504.4), "LEFT 88.9")
    check("cast: left of the fill's edge: the cast ends before the swing", blueAt(505.3) .. " | " .. state(ctx, 505.3),
        "LEFT 16.2 | 0.21 0.5")
    event(505.5, STOP, 133)
    event(505.5, DONE, 133)
    check("cast: the marker goes with the cast; no swing straddled one yet", blueAt(505.5) .. " "
        .. logged("swing: straddle"), "hidden 0")
    check("cast: the finished cast restarts the swing at its end", state(ctx, 505.5), "1.00 2.4")
    hit(ctx, 507.9)
    ctx.addon.Swing.Flush()
    check("cast: a swing whose gap from the reset held a cast is logged with the gap, the period and the cast's length",
        logged("swing: straddle gap=2.40 period=2.40 cast=1.50"), 1)
    hit(ctx, 510.3)
    ctx.addon.Swing.Flush()
    check("cast: a gap with no cast in it is not", logged("swing: straddle"), 1)
    casts.cast = { 511000, 517000, "infoIcon" }
    press(511, 133, START)
    hit(ctx, 512.7)
    ctx.addon.Swing.Flush()
    check("cast: a swing during a cast is logged too", logged("swing: straddle gap=2.40 period=2.40 cast=6.00"), 1)
    check("cast: a cast longer than the period puts the marker at the right end", blueAt(513), "LEFT 194.0")
    check("cast: the mode holds while the cast runs, the swing long overdue", show(516.5) .. " " .. blueAt(516.5),
        "0.00  0.75,0.75,0.75 swing LEFT 40.4")
    fire(ctx, "PLAYER_LEAVE_COMBAT")
    check("cast: auto attack off hands the fill to the cast", show(516.5) .. " " .. iconAt(516.5) .. " "
        .. blueAt(516.5), "0.08 0.5 1,0.7,0 cast fireball hidden")
    event(517, DONE, 133)
    ctx.t = 520.8
    fire(ctx, "PLAYER_ENTER_COMBAT")
    hit(ctx, 521)
    casts.cast = { 526000, 528500, "infoIcon" }
    press(526, 133, START)
    check("cast: a swing seen more than 1.5 periods ago is not live: cast mode", show(526), "1.00 2.5 1,0.7,0 cast")
    fire(ctx, "PLAYER_LEAVE_COMBAT")

    -- A caster who right-clicked a mob: auto attack on, no swing seen.
    castLoad("MAGE")
    ctx.t = 600
    fire(ctx, "PLAYER_ENTER_COMBAT")
    casts.cast = { 600000, 602500, "infoIcon" }
    press(600, 133, START)
    check("cast: auto attack on with no swing seen is cast mode", show(600.5) .. " " .. iconAt(600.5),
        "0.80 2.0 1,0.7,0 cast fireball")
    hit(ctx, 600.3)
    check("cast: a swing during the cast does not flip the mode", show(601.5), "0.40 1.0 1,0.7,0 cast")
    event(602.5, STOP, 133)
    check("cast: the swing has the fill once the cast ends", show(602.5), "0.27 0.8 0.75,0.75,0.75 swing")
    casts.cast = { 603000, 605500, "infoIcon" }
    press(603, 133, START)
    check("cast: the next cast, the swing live, is in swing mode", mode() .. " " .. blueAt(603), "swing LEFT 161.7")
    event(603.5, CUT, 133)

    -- No SENT this session: the SUCCEEDED after a cast's STOP is still that cast's.
    castLoad("MAGE")
    casts.cast = { 700000, 702500, "infoIcon" }
    event(700, START, 133)
    event(702.5, STOP, 133)
    event(702.5, DONE, 133)
    check("cast: the SUCCEEDED after a cast's STOP starts no second GCD", Gcd(702.5) .. " " .. Casting(702.5),
        "none none")

    -- An end event that never comes (a loading screen): the record is dropped 5 s past the cast's end.
    casts.cast = { 800000, 802500, "infoIcon" }
    press(800, 133, START)
    check("cast: with no end event it holds empty for 5 s past its end", show(807.4) .. " " .. tostring(gbar.shown),
        "0.00  1,0.7,0 cast true")
    check("cast: then it is dropped and the bar hides out of combat", Casting(807.6) .. " " .. iconAt(807.6) .. " "
        .. tostring(gbar.shown) .. " " .. mode(), "none hidden false idle")
    ctx.t = 810.8
    fire(ctx, "PLAYER_ENTER_COMBAT")
    hit(ctx, 811)
    hit(ctx, 813.4)
    check("cast: and no later swing straddles it", logged("swing: straddle"), 0)
    fire(ctx, "PLAYER_LEAVE_COMBAT")
    -- A cancel whose INTERRUPTED id is secret leaves a stale record; it must not swallow a later instant's GCD.
    casts.cast = { 820000, 821500, "infoIcon" }
    press(820, 133, START)
    event(820.5, STOP, 133)
    event(820.5, CUT, SECRET, SECRET)
    press(822, 133)
    check("cast: 1.5 s after a cancelled cast's STOP the same spell cast instantly starts its GCD", Gcd(822),
        "1.50/1.50")
    casts.cast = nil
    press(840, 133, START)
    event(840.5, STOP, 133)
    press(842, 133)
    check("cast: and so it does when the cancelled cast's times were unreadable", Gcd(842), "1.50/1.50")
    -- The other side of the expiry: a long cast or channel is not dropped while it runs.
    casts.cast = { 850000, 862000, "infoIcon" }
    press(850, 133, START)
    check("cast: a 12 s cast is still shown 11.9 s in", Casting(861.9), "0.10/12.00 fireball false")
    event(862, DONE, 133)
    casts.channel = { 870000, 882000, "channelIcon" }
    event(870, CHANNEL, 5143)
    check("cast: and so is a 12 s channel", Casting(881.9), "0.10/12.00 channelIcon true")
    event(882, CHANNEL_STOP, 5143)
    casts.cast, casts.channel = nil, nil
    press(890, 133, START)
    local CastTime = ctx.addon.Cast.CastTime
    check("cast: one with unreadable times is under way 10.5 s after its START, dropped after 15 s",
        tostring(CastTime(900.5)) .. " " .. tostring(CastTime(905.1)), "true false")

    -- A cast whose times cannot be read still counts for the straddle line, by its START and end events.
    castLoad("WARRIOR")
    ctx.t = 900.8
    fire(ctx, "PLAYER_ENTER_COMBAT")
    hit(ctx, 901)
    hit(ctx, 903.4)
    press(904, 133, START)
    check("cast: an unreadable cast shows nothing on the bar", Casting(904) .. " " .. blueAt(904) .. " "
        .. logged("cast: source=none"), "none hidden 1")
    event(905.5, DONE, 133)
    hit(ctx, 907.9)
    ctx.addon.Swing.Flush()
    check("cast: but a swing whose gap held it is logged, with the length measured from START to its end",
        logged("swing: straddle gap=2.40 period=2.40 cast=1.50"), 1)
    press(909, 133, START)
    hit(ctx, 910.3)
    ctx.addon.Swing.Flush()
    check("cast: one still running is logged with the time since its START", logged("swing: straddle gap=2.40 "
        .. "period=2.40 cast=1.30"), 1)
    for t = 912.7, 923, 2.4 do
        hit(ctx, t)
    end
    state(ctx, 924.5)
    hit(ctx, 924.7)
    hit(ctx, 927.1)
    ctx.addon.Swing.Flush()
    check("cast: with no end event it straddles until it is dropped, 15 s after its START",
        logged("swing: straddle"), 8)
    fire(ctx, "PLAYER_LEAVE_COMBAT")

    -- Melee timing (U2): a finished cast-time cast restarts the swing (D3), a parry hastes it (D4), and the trace
    -- channel TandemDebug.swing records the decided events (D6).
    local function traced(what)
        local n = 0
        for _, l in ipairs(ctx.env.TandemDebug.swing or {}) do
            n = n + (l:find(what, 1, true) and 1 or 0)
        end
        return n
    end
    local function parried(t, action)
        ctx.t = t
        local f = named(ctx, "TandemSwingParry")
        f.scripts.OnEvent(f, "UNIT_COMBAT", "player", action or "PARRY", 0, 0, 1)
    end
    sw.speed, sw.off = 3.0, nil
    castLoad("WARRIOR")
    check("timing: a parry frame of its own", tostring(named(ctx, "TandemSwingParry") ~= nil), "true")
    ctx.t = 1000.8
    fire(ctx, "PLAYER_ENTER_COMBAT")
    hit(ctx, 1001)
    hit(ctx, 1003.4)
    casts.cast = { 1004000, 1005500, "infoIcon" }
    press(1004, 133, START)
    event(1005.5, STOP, 133)
    event(1005.5, DONE, 133)
    check("timing: a finished cast restarts the swing at its end", state(ctx, 1005.5) .. " | " .. state(ctx, 1006.5),
        "1.00 2.4 | 0.58 1.4")
    press(1006, 17364)
    check("timing: an instant cast does not", state(ctx, 1006.5), "0.58 1.4")
    hit(ctx, 1008.0)
    check("timing: the next swing is due a period after the cast's end; its gap is the period", state(ctx, 1008.0),
        "1.00 2.5")
    parried(1008.5)
    check("timing: a parry moves the swing 0.4 of the period sooner", state(ctx, 1008.5), "0.40 1.0")
    parried(1009.1)
    check("timing: none with 0.2 of the period or less left", state(ctx, 1009.1), "0.16 0.4")
    hit(ctx, 1009.5)
    parried(1011.2)
    check("timing: never leaving less than 0.2 of the period", state(ctx, 1011.2), "0.20 0.5")
    hit(ctx, 1011.7)
    check("timing: the hasted swing lands on its due time; its gap still reads as the period", state(ctx, 1011.7),
        "1.00 2.5")
    parried(1012, "WOUND")
    check("timing: a hit on the player is no parry", state(ctx, 1012), "0.88 2.2")
    fire(ctx, "PLAYER_LEAVE_COMBAT")
    parried(1013)
    check("timing: trace: reset, parries and decided events with due, k and anchor", table.concat({
        traced("1005.50 reset cast=1.50"), traced("1008.50 parry cut=1.00"), traced("1009.10 parry cut=0.00"),
        traced("1011.20 parry cut=0.30"), traced("parry"), traced("reset"),
        traced("1001.00 ev main act=WOUND due=- k=- anchor=start"),
        traced("1008.00 ev main act=WOUND due=+0.10 k=1 anchor=-") }, " "), "1 1 1 1 3 1 1 1")
    check("timing: trace: the straddle and fight lines go there too", traced("1008.00 swing: straddle gap=2.50 "
        .. "period=2.40 cast=1.50") .. " " .. traced("swing: fight swings=5 "), "1 1")
    event(1014, START, 133)
    event(1015.5, DONE, 133)
    check("timing: a cast finished with auto attack off resets nothing", traced("reset"), 1)

    -- A jump: a later swing nearer the due time takes the window from the one the bar is drawing.
    ctx.t = 1100.8
    fire(ctx, "PLAYER_ENTER_COMBAT")
    hit(ctx, 1101)
    hit(ctx, 1103.4)
    hit(ctx, 1105.6)
    check("timing: trace: a normal next swing is no jump", traced("jump"), 0)
    check("timing: the bar draws the early swing", state(ctx, 1105.6), "1.00 2.2")
    hit(ctx, 1105.8)
    check("timing: a later swing nearer the due time takes the window", state(ctx, 1105.8), "1.00 2.4")
    check("timing: trace: and is a jump", traced("1105.80 jump from=1105.60 to=1105.80") .. " " .. traced("jump"),
        "1 1")
    fire(ctx, "PLAYER_LEAVE_COMBAT")

    -- The off-hand: with two weapon speeds read out of combat, a thin line in a dark groove along the bar's bottom
    -- counts its swings down; a swing goes to the hand whose due time is nearest, and one neither hand may take is
    -- left out.
    local line, groove
    local function dualLoad(main, off)
        sw.speed, sw.off = main, off
        gbar = gcdLoad("WARRIOR")
        line, groove = nil, nil
        for _, w in ipairs(ctx.ui.widgets) do
            if w.kind == "Texture" and w.parent == find(ctx, "StatusBar") then
                if w.height == 3 then
                    line = w
                elseif w.height == 4 then
                    groove = w
                end
            end
        end
    end
    -- The line at t: hidden, or its width.
    local function lineAt(t)
        state(ctx, t)
        return line.shown and ("%.1f"):format(line.width) or "hidden"
    end
    dualLoad(2.6, 1.8)
    local lp = line.points[1]
    check("off-hand: a 3 px near-white line at the bar's inner bottom left, hidden", ("%s %s %s %s %s %s"):format(
        tostring(line.shown), line.painted, lp[1], lp[3], lp[4], lp[5]),
        "false 0.9,0.9,0.9,1 BOTTOMLEFT BOTTOMLEFT 0 0")
    check("off-hand: under it a 4 px black groove across the inner bottom, hidden", ("%s %s %s %s %s"):format(
        tostring(groove.shown), groove.painted, groove.points[1][1], groove.points[2][1], #groove.points),
        "false 0,0,0,0.8 BOTTOMLEFT BOTTOMRIGHT 2")
    ctx.t = 1000
    fire(ctx, "PLAYER_REGEN_DISABLED")
    check("off-hand: no groove with auto attack off", tostring(gbar.shown) .. " " .. tostring(groove.shown),
        "true false")
    fire(ctx, "PLAYER_ENTER_COMBAT")
    check("off-hand: auto attack shows the groove, empty", tostring(groove.shown) .. " " .. lineAt(1000),
        "true hidden")
    sw.speed, sw.off = SECRET, SECRET
    fire(ctx, "PLAYER_EQUIPMENT_CHANGED")
    hit(ctx, 1000)
    check("off-hand: a fight's first swing is the main hand's", state(ctx, 1000) .. " " .. lineAt(1000),
        "1.00 2.6 hidden")
    hit(ctx, 1000.3)
    check("off-hand: a hit 0.3 s after it is Windfury's, not the off-hand's first", state(ctx, 1000.3) .. " "
        .. lineAt(1000.3), "0.88 2.3 hidden")
    hit(ctx, 1000.9)
    check("off-hand: a swing 0.9 s after the main hand's starts the line and leaves the bar", lineAt(1000.9) .. " "
        .. state(ctx, 1000.9), "194.0 0.65 1.7")
    hit(ctx, 1001.2)
    check("off-hand: a hit 0.3 s later is neither hand's", lineAt(1001.2) .. " " .. state(ctx, 1001.2),
        "161.7 0.54 1.4")
    hit(ctx, 1002.6)
    check("off-hand: with both hands near due, the swing is the hand's whose due time is nearest: the main",
        state(ctx, 1002.6) .. " " .. lineAt(1002.6), "1.00 2.6 10.8")
    hit(ctx, 1002.7)
    check("off-hand: then the off-hand's, which leaves the bar", lineAt(1002.7) .. " " .. state(ctx, 1002.7),
        "194.0 0.96 2.5")
    hit(ctx, 1002.9)
    check("off-hand: a hit 0.3 s after a main swing with neither hand due is left out", state(ctx, 1002.9) .. " "
        .. lineAt(1002.9), "0.88 2.3 172.4")
    hit(ctx, 1004.4)
    check("off-hand: its 1.7 s gap is its own period; the main hand's stays", lineAt(1004.4) .. " "
        .. lineAt(1005.25) .. " " .. state(ctx, 1004.4), "194.0 97.0 0.31 0.8")
    hit(ctx, 1005.2)
    check("off-hand: the main hand swings on, the line drains on", state(ctx, 1005.2) .. " " .. lineAt(1005.2),
        "1.00 2.6 102.7")
    check("off-hand: due, the line is hidden and the bar runs on", lineAt(1006.2) .. " " .. state(ctx, 1006.2),
        "hidden 0.62 1.6")
    fire(ctx, "PLAYER_LEAVE_COMBAT")
    check("off-hand: auto attack off hides the line and the groove on the shown bar", tostring(gbar.shown) .. " "
        .. tostring(line.shown) .. " " .. tostring(groove.shown), "true false false")
    check("off-hand: the fight's line counts its swings", logged("swing: fight swings=3 skipped=3 off=3 period=2.60"),
        1)
    fire(ctx, "PLAYER_REGEN_ENABLED")
    sw.speed, sw.off = 2.6, nil
    fire(ctx, "PLAYER_REGEN_ENABLED")
    ctx.t = 1100
    fire(ctx, "PLAYER_ENTER_COMBAT")
    hit(ctx, 1100)
    hit(ctx, 1100.9)
    check("off-hand: a missing off-hand speed keeps the last one until the equipment changes", lineAt(1100.9), "194.0")
    fire(ctx, "PLAYER_LEAVE_COMBAT")
    fire(ctx, "PLAYER_EQUIPMENT_CHANGED")
    ctx.t = 1200
    fire(ctx, "PLAYER_ENTER_COMBAT")
    hit(ctx, 1200)
    hit(ctx, 1200.9)
    check("off-hand: with the off-hand gone there is no lane and the swing is left out as before", lineAt(1200.9)
        .. " " .. tostring(groove.shown) .. " " .. state(ctx, 1200.9), "hidden false 0.65 1.7")
    fire(ctx, "PLAYER_LEAVE_COMBAT")
    check("off-hand: and none is counted", logged("swing: fight swings=1 skipped=1 off=0 period=2.60"), 1)

    -- An off-hand that never swings takes none of the main hand's swings, early or late.
    dualLoad(2.6, 1.8)
    ctx.t = 1500
    fire(ctx, "PLAYER_ENTER_COMBAT")
    hit(ctx, 1500)
    hit(ctx, 1502.5)
    check("off-hand: before its first swing, a swing 2.5 s after the main hand's is the main hand's",
        state(ctx, 1502.5) .. " " .. lineAt(1502.5), "1.00 2.5 hidden")
    hit(ctx, 1505.2)
    check("off-hand: and so is one 2.7 s later", state(ctx, 1505.2) .. " " .. lineAt(1505.2), "1.00 2.7 hidden")
    fire(ctx, "PLAYER_LEAVE_COMBAT")
    check("off-hand: none is counted for it", logged("swing: fight swings=3 skipped=0 off=0 period=2.70"), 1)

    -- Windfury once the off-hand has swung: inside its window after a main swing, only a swing near the off-hand's
    -- due time is the off-hand's. In the main hand's window a swing 0.3 s after another is that one's Windfury
    -- attack and a swing nearer the off-hand's due time is the off-hand's: neither is a rival.
    dualLoad(2.6, 1.8)
    ctx.t = 1600
    fire(ctx, "PLAYER_ENTER_COMBAT")
    hit(ctx, 1600)
    hit(ctx, 1600.9)
    hit(ctx, 1602.04)
    hit(ctx, 1602.34)
    check("off-hand: Windfury 0.3 s after a main swing leaves the bar; in the off-hand's window, the live guess "
        .. "gives it the line until the off-hand's own swing comes", lineAt(1602.34) .. " " .. state(ctx, 1602.34),
        "194.0 0.85 1.7")
    hit(ctx, 1602.7)
    check("off-hand: the off-hand's own swing after it is counted", lineAt(1602.7), "194.0")
    hit(ctx, 1604.2)
    hit(ctx, 1604.5)
    check("off-hand: one due 0.3 s after a main swing is the off-hand's", state(ctx, 1604.5) .. " "
        .. lineAt(1604.5), "0.86 1.9 194.0")
    fire(ctx, "PLAYER_LEAVE_COMBAT")
    check("off-hand: the Windfury fight's count",
        logged("swing: fight swings=3 skipped=1 off=3 period=2.16 speed=2.6 foreign=0"), 1)

    -- An on-next-swing ability is the main hand's swing, and its own hit is neither hand's.
    dualLoad(2.6, 1.8)
    ctx.t = 1700
    fire(ctx, "PLAYER_ENTER_COMBAT")
    fire(ctx, DONE, "player", "guid", 285)
    hit(ctx, 1700.05)
    check("off-hand: Heroic Strike as a fight's first swing, then its hit: the off-hand has not swung",
        state(ctx, 1700.05) .. " " .. lineAt(1700.05), "0.98 2.6 hidden")
    hit(ctx, 1700.9)
    ctx.t = 1702.34
    fire(ctx, DONE, "player", "guid", 285)
    hit(ctx, 1702.38)
    check("off-hand: Heroic Strike's hit with the off-hand 80% through its period leaves the line",
        state(ctx, 1702.38) .. " " .. lineAt(1702.38), "0.98 2.3 34.5")
    fire(ctx, "PLAYER_LEAVE_COMBAT")
    check("off-hand: the Heroic Strike fight's count", logged("swing: fight swings=2 skipped=0 off=1 period=2.34"), 1)

    -- A cast with auto attack on and no live swing takes the fill, and the off-hand's lane goes.
    dualLoad(2.6, 1.8)
    ctx.t = 1800
    fire(ctx, "PLAYER_ENTER_COMBAT")
    hit(ctx, 1800)
    hit(ctx, 1800.9)
    check("off-hand: the lane before the cast", tostring(groove.shown) .. " " .. lineAt(1801), "true 183.2")
    casts.cast = { 1804000, 1806500, "infoIcon" }
    press(1804, 133, START)
    check("off-hand: in cast mode with auto attack on the groove and the line are hidden", lineAt(1804.5) .. " "
        .. tostring(groove.shown) .. " " .. mode(), "hidden false cast")
    casts.cast = nil
    event(1806.5, STOP, 133)
    fire(ctx, "PLAYER_LEAVE_COMBAT")

    -- Both hands due at the same instant: the swing is the main hand's.
    dualLoad(2.5, 2.5)
    ctx.t = 3000
    fire(ctx, "PLAYER_ENTER_COMBAT")
    hit(ctx, 3000)
    hit(ctx, 3000)
    hit(ctx, 3002.5)
    check("off-hand: a tie of the two due times goes to the main hand", state(ctx, 3002.5) .. " "
        .. lineAt(3002.5), "1.00 2.5 hidden")
    hit(ctx, 3002.5)
    check("off-hand: and the next swing to the off-hand", lineAt(3002.5), "194.0")
    fire(ctx, "PLAYER_LEAVE_COMBAT")

    -- Two weapons of one speed open together and swing together.
    dualLoad(2.6, 2.6)
    ctx.t = 2000
    fire(ctx, "PLAYER_ENTER_COMBAT")
    hit(ctx, 2000)
    hit(ctx, 2000.05)
    check("off-hand: a fight's second swing within 0.1 s of the first is the off-hand's", state(ctx, 2000.05) .. " "
        .. lineAt(2000.05), "0.98 2.6 194.0")
    hit(ctx, 2000.3)
    check("off-hand: Windfury after the opening pair is left out", state(ctx, 2000.3) .. " " .. lineAt(2000.3),
        "0.88 2.3 175.3")
    hit(ctx, 2002.6)
    check("off-hand: of a synced pair the first swing is the main hand's", state(ctx, 2002.6) .. " "
        .. lineAt(2002.6), "1.00 2.6 3.7")
    hit(ctx, 2002.65)
    check("off-hand: and the second the off-hand's; both keep running", lineAt(2002.65) .. " " .. lineAt(2003.9)
        .. " " .. state(ctx, 2003.9), "194.0 100.7 0.50 1.3")
    hit(ctx, 2005.2)
    hit(ctx, 2005.2)
    check("off-hand: two swings in one instant are one for each hand", state(ctx, 2005.2) .. " " .. lineAt(2005.2),
        "1.00 2.6 194.0")
    fire(ctx, "PLAYER_LEAVE_COMBAT")
    check("off-hand: the synced fight's count", logged("swing: fight swings=3 skipped=1 off=3 period=2.60"), 1)

    -- The decided stream (Swing.Listen): each target event once its hold has passed (or at Swing.Flush), in arrival
    -- order, as main (with its anchor), off, extra, foreign, cast or spell, with the nearest main-hand due time.
    local heard
    local function listenLoad(main, off)
        sw.speed, sw.off = main, off
        gbar = gcdLoad("WARRIOR")
        heard = {}
        ctx.addon.Swing.Listen(function(t, kind, _, _, info)
            heard[#heard + 1] = ("%.2f %s"):format(t, kind) .. (info.anchor and (":" .. info.anchor) or "")
                .. (info.k and (" k=%d due=%.2f"):format(info.k, math.floor(info.due * 100 + 0.5) / 100) or "")
        end)
    end
    local function stream(from)
        ctx.addon.Swing.Flush()
        return table.concat(heard, " | ", from or 1)
    end

    listenLoad(2.6)
    ctx.t = 4000
    fire(ctx, "PLAYER_ENTER_COMBAT")
    hit(ctx, 4000)
    check("stream: nothing is decided before its hold", #heard, 0)
    hit(ctx, 4001.2)
    check("stream: a foreign swing off the due window leaves the bar", state(ctx, 4001.2), "0.54 1.4")
    check("stream: the fight's first swing anchors; the foreign one is foreign", stream(),
        "4000.00 main:start | 4001.20 foreign k=1 due=-1.40")
    hit(ctx, 4002.6)
    hit(ctx, 4003, "WOUND", 4)
    check("stream: and moved no due time: the next swing is due 2.6 s after the first", stream(3),
        "4002.60 main k=1 due=0.00 | 4003.00 spell k=1 due=-2.20")
    hit(ctx, 4004.8)
    check("stream: a foreign swing early in the window shows at once", state(ctx, 4004.8), "1.00 2.2")
    hit(ctx, 4005.3)
    check("stream: the player's swing nearer the due time takes the window back", state(ctx, 4005.3), "1.00 2.7")
    check("stream: it is the main swing, the farther one foreign", stream(5),
        "4004.80 foreign k=1 due=-0.40 | 4005.30 main k=1 due=0.10")
    ctx.t = 4005.4
    fire(ctx, "UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 17364)
    hit(ctx, 4005.45)
    check("stream: a hit at a cast is the cast's", stream(7), "4005.45 cast k=1 due=-2.55")
    fire(ctx, "PLAYER_LEAVE_COMBAT")
    check("stream: the fight's line counts the foreign swings",
        logged("swing: fight swings=3 skipped=2 off=0 period=2.70 speed=2.6 foreign=2"), 1)

    heard = {}
    ctx.t = 4100
    fire(ctx, "PLAYER_ENTER_COMBAT")
    hit(ctx, 4100)
    hit(ctx, 4102)
    check("stream: a Flurry onset, 0.77 of the period, is the main hand's at once", state(ctx, 4102) .. " | "
        .. stream(2), "1.00 2.0 | 4102.00 main k=1 due=-0.60")
    hit(ctx, 4104)
    hit(ctx, 4104.1)
    hit(ctx, 4104.35)
    check("stream: a swing 0.1 s after the player's is foreign, one 0.35 s after it Windfury's", stream(3),
        "4104.00 main k=1 due=0.00 | 4104.10 foreign k=1 due=-1.90 | 4104.35 extra k=1 due=-1.65")
    fire(ctx, "PLAYER_LEAVE_COMBAT")

    heard = {}
    ctx.t = 4150
    fire(ctx, "PLAYER_ENTER_COMBAT")
    hit(ctx, 4150)
    hit(ctx, 4152)
    hit(ctx, 4152.3)
    check("stream: a Flurry onset and its Windfury attack 0.3 s later, both in the window: main, then extra", stream(2),
        "4152.00 main k=1 due=-0.60 | 4152.30 extra k=1 due=-1.70")
    ctx.t = 4154
    fire(ctx, "UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 285)
    hit(ctx, 4154.05)
    check("stream: with one weapon an on-next-swing cast's own hit is the cast's", stream(4),
        "4154.05 cast:next k=1 due=-1.95")
    fire(ctx, "PLAYER_LEAVE_COMBAT")

    -- Timing alone: a foreign swing 0.3 s before the player's in one window takes it, though farther from the due
    -- time; the player's, in the Windfury band after it, is the extra.
    heard = {}
    ctx.t = 4160
    fire(ctx, "PLAYER_ENTER_COMBAT")
    hit(ctx, 4160)
    hit(ctx, 4162.3)
    hit(ctx, 4162.6)
    check("stream: a foreign swing 0.3 s before the player's on-time one is main, the player's extra", stream(2),
        "4162.30 main k=1 due=-0.30 | 4162.60 extra k=1 due=-2.00")
    fire(ctx, "PLAYER_LEAVE_COMBAT")

    -- A fight already under way: the first swing comes late, the player's swings mixed with another attacker's.
    heard = {}
    ctx.t = 4200
    fire(ctx, "PLAYER_ENTER_COMBAT")
    for _, t in ipairs({ 4201, 4202.1, 4203.6, 4204.9, 4206.2, 4207, 4207.9, 4208.8 }) do
        hit(ctx, t)
    end
    check("stream: with no anchor, foreign swings mixed in never anchor", state(ctx, 4209) .. "| "
        .. stream():gsub("%d+%.%d+ foreign", "f"), "0.00 | f | f | f | f | f | f | f | f")
    fire(ctx, "PLAYER_LEAVE_COMBAT")

    heard = {}
    ctx.t = 4300
    fire(ctx, "PLAYER_ENTER_COMBAT")
    hit(ctx, 4300)
    for _, t in ipairs({ 4310, 4311, 4312.4, 4313.4, 4314.8, 4315.8, 4317.2, 4318.2 }) do
        hit(ctx, t)
    end
    check("stream: two foreign attackers interleaved, each 2.4 s apart, never form a comb", state(ctx, 4319) .. "| "
        .. stream(2):gsub("%d+%.%d+ foreign k=%d due=%-?%d+%.%d+", "f"), "0.00 | f | f | f | f | f | f | f | f")
    fire(ctx, "PLAYER_LEAVE_COMBAT")

    heard = {}
    ctx.t = 4400
    fire(ctx, "PLAYER_ENTER_COMBAT")
    hit(ctx, 4401)
    hit(ctx, 4403.4)
    hit(ctx, 4405.8)
    check("stream: alone, three swings 2.4 s apart comb the main hand back, the gap its period",
        state(ctx, 4405.8) .. " | " .. stream(), "1.00 2.4 | 4401.00 foreign | 4403.40 foreign | 4405.80 main:comb")
    hit(ctx, 4408.2)
    check("stream: and the gate runs on from it", stream(4), "4408.20 main k=1 due=0.00")
    fire(ctx, "PLAYER_LEAVE_COMBAT")

    -- A slow weapon holds longer: a foreign swing 1.1 s early is still held when a 2.5 s weapon's hold would end.
    listenLoad(3.8)
    ctx.t = 4500
    fire(ctx, "PLAYER_ENTER_COMBAT")
    hit(ctx, 4500)
    hit(ctx, 4502.7)
    hit(ctx, 4504.25)
    state(ctx, 4504.6)
    check("stream: a 3.8 s weapon holds 2.18 s: 1.9 s on, past a 2.5 s weapon's 1.63 s, both swings are held",
        table.concat(heard, " | "), "4500.00 main:start")
    state(ctx, 4507)
    check("stream: then the player's swing at the window's late edge, nearer the due time, is the main hand's",
        table.concat(heard, " | "), "4500.00 main:start | 4502.70 foreign k=1 due=-1.10 | 4504.25 main k=1 due=0.45")
    fire(ctx, "PLAYER_LEAVE_COMBAT")

    listenLoad(2.6, 1.8)
    line = nil
    for _, w in ipairs(ctx.ui.widgets) do
        if w.kind == "Texture" and w.parent == find(ctx, "StatusBar") and w.height == 3 then
            line = w
        end
    end
    ctx.t = 4600
    fire(ctx, "PLAYER_ENTER_COMBAT")
    hit(ctx, 4600)
    hit(ctx, 4600.45)
    check("stream: with two weapons a first off-hand swing 0.45 s after the main hand's is the off-hand's, not extra",
        lineAt(4600.45) .. " | " .. stream(), "194.0 | 4600.00 main:start | 4600.45 off k=1 due=-2.15")
    fire(ctx, "PLAYER_LEAVE_COMBAT")

    -- Wand Shoot (U4, D2): while Shoot auto-repeats the bar counts down to the next wand shot, in violet.
    sw.off, sw.wand = nil, 1.8
    names[5019], names[99501] = "Shoot", "Shoot"
    local AUTO_ON, AUTO_OFF = "START_AUTOREPEAT_SPELL", "STOP_AUTOREPEAT_SPELL"
    register = WIDGET.RegisterEvent
    registered = {}
    WIDGET.RegisterEvent = function(w, ev)
        if w.name == "TandemSwingEvents" then
            registered[ev] = true
        end
    end
    castLoad("PRIEST")
    WIDGET.RegisterEvent = register
    check("wand: the event frame registers Shoot's auto-repeat on and off", tostring(registered[AUTO_ON]) .. " "
        .. tostring(registered[AUTO_OFF]), "true true")
    local wzone
    for _, w in ipairs(ctx.ui.widgets) do
        if w.kind == "Texture" and w.parent == gbar and w.layer == "BACKGROUND" and w.sublevel == 1 then
            wzone = w
        end
    end
    -- The fill, seconds, colour and mode at t, then the fill's alpha, the seconds' colour and the band.
    local function wand(t)
        local bar, wlabel = find(ctx, "StatusBar"), nil
        local shown = show(t)
        for _, w in ipairs(ctx.ui.widgets) do
            if w.kind == "FontString" and w.parent == bar then
                wlabel = w
            end
        end
        return ("%s %s %s %s"):format(shown, tostring(bar.barAlpha), table.concat(wlabel.textColor, ","),
            wzone.shown and ("%.1f"):format(wzone.width) or "off")
    end
    ctx.t = 5000
    fire(ctx, AUTO_ON)
    check("wand: Shoot on shows the bar in shoot mode", tostring(gbar.shown) .. " " .. mode(), "true shoot")
    check("wand: before the first shot a provisional countdown from the start on the kept wand speed",
        wand(5000.5), "0.72 1.3 0.64,0.42,1 shoot 0.45 0.7,0.7,0.7 off")
    press(5001, 5019)
    check("wand: a shot fills it in violet on the wand speed, white seconds, the band Warning(1.8) / 1.8 wide",
        wand(5001), "1.00 1.8 0.64,0.42,1 shoot 1 1,1,1 48.5")
    check("wand: the shot is traced with its gap from the start", traced("shot gap=1.00 period=1.80"), 1)
    sw.wand = SECRET
    fire(ctx, "PLAYER_EQUIPMENT_CHANGED")
    ctx.t = 5002.6
    fire(ctx, DONE, "player", "repeat", 5019)
    check("wand: a secret wand read keeps the kept speed; a 1.6 s gap is the shot period", wand(5002.6),
        "1.00 1.6 0.64,0.42,1 shoot 1 1,1,1 54.6")
    check("wand: traced with the gap", traced("shot gap=1.60 period=1.60"), 1)
    check("wand: gold within the warning of the shot period", wand(5003.8),
        "0.25 0.4 1,0.82,0 shoot 1 1,0.82,0 54.6")
    check("wand: a target hit leaves it", (function() hit(ctx, 5003.9) return show(5003.9) end)(),
        "0.19 0.3 1,0.82,0 shoot")
    press(5004, 300)
    check("wand: the GCD marker is on the shot period's scale", at(5004.2), "LEFT 97.0")
    check("wand: no off-hand lane and no cast-end marker", tostring(blue.shown), "false")
    spellInfo[5019] = { castTime = 1000 }
    event(5004.5, START, 5019)
    check("wand: a Shoot Cast reports under way is no cast: no cast mode, no icon", Casting(5004.6) .. " | "
        .. mode() .. " " .. iconAt(5004.6), "0.90/1.00 nil false | shoot hidden")
    event(5005, DONE, 5019)
    check("wand: its SUCCEEDED is a shot; a 2.4 s gap within LATEST of the wand speed is the period", show(5005),
        "1.00 2.4 0.64,0.42,1 shoot")
    ctx.t = 5005.2
    fire(ctx, AUTO_OFF)
    state(ctx, 5005.3)
    check("wand: Shoot off out of combat with no GCD: idle and hidden", mode() .. " " .. tostring(gbar.shown),
        "idle false")
    ctx.t = 5005.4
    fire(ctx, DONE, "player", "repeat", 5019)
    check("wand: a shot in flight after Shoot off leaves it off, untraced", mode() .. " " .. tostring(gbar.shown) .. " "
        .. traced("shot gap=0.40"), "idle false 0")
    ctx.t = 5010
    fire(ctx, AUTO_ON)
    spellInfo[133] = { castTime = 2500 }
    event(5010.5, START, 133)
    check("wand: a cast takes the fill over shooting", mode(), "cast")
    event(5013, DONE, 133)
    check("wand: after the cast shooting shows again", mode(), "shoot")
    fire(ctx, "PLAYER_REGEN_ENABLED")
    check("wand: with the auto-repeat events seen, combat's end leaves shooting on", mode(), "shoot")
    fire(ctx, AUTO_OFF)

    -- No auto-repeat events (the client rejected them): shots alone turn shooting on and off.
    sw.wand = nil
    castLoad("PRIEST")
    hit(ctx, 6000)
    check("wand: no shot: idle", mode(), "idle")
    press(6000.5, 5019)
    check("wand: a shot turns shooting on, on the default 1.5 s wand speed, no provisional", show(6000.5) .. " "
        .. tostring(find(ctx, "StatusBar").barAlpha), "1.00 1.5 0.64,0.42,1 shoot 1")
    ctx.t = 6002
    fire(ctx, DONE, "player", "repeat", 5019)
    check("wand: no shot for 1.5 x the period: still shooting at 2.2 s, idle past 2.25 s",
        (function() state(ctx, 6004.2) return mode() end)() .. " " .. (function() state(ctx, 6004.3) return mode()
        end)(), "shoot idle")
    ctx.t = 6010
    fire(ctx, DONE, "player", "repeat", 99501)
    check("wand: a Forever-only spell named Shoot is a shot", mode(), "shoot")
    fire(ctx, "PLAYER_REGEN_ENABLED")
    check("wand: combat's end stops it", mode(), "idle")
    sw.wand = nil
    names[5019], names[99501] = nil, nil
    spellInfo[5019] = nil
    sw.off = nil
    swingEnv.UnitCastingInfo, swingEnv.UnitChannelInfo = nil, nil
    swingEnv.C_Spell.GetSpellInfo, swingEnv.C_Spell.GetSpellTexture = nil, nil
    swingEnv.GetSpellBaseCooldown = nil
end

-- The weapon enchant proc probe: for a Shaman with the recorder on, logs which candidate events register and each
-- firing for the player or target; other classes register none.
do
    local ctx = loadShaman({ class = "WARRIOR" })
    ctx.run("debug on")
    ctx.fire("PLAYER_LOGIN")
    check("proc probe: another class registers nothing", tostring(ctx.frame.registered.UNIT_SPELLCAST_SUCCEEDED) .. " "
        .. tostring(ctx.frame.registered.CHAT_MSG_COMBAT_SELF_HITS), "nil nil")

    ctx = loadShaman({ env = { issecretvalue = function(v) return v == "S" end } })
    ctx.run("debug on")
    ctx.fire("PLAYER_LOGIN")
    local function probed()
        local out = {}
        for _, line in ipairs(ctx.env.TandemDebug.log) do
            local what = line:match("proc probe: (.*)$")
            if what then
                out[#out + 1] = what
            end
        end
        return out
    end
    local lines = probed()
    check("proc probe: every candidate is registered and logged", #lines .. " " .. lines[1] .. " / " .. lines[9],
        "9 UNIT_COMBAT registered=true / PLAYER_REGEN_ENABLED registered=true")
    check("proc probe: registered on Tandem's frame", tostring(ctx.frame.registered.UNIT_COMBAT) .. " "
        .. tostring(ctx.frame.registered.CHAT_MSG_COMBAT_SELF_HITS), "true true")
    ctx.fire("UNIT_COMBAT", "target", "WOUND", "", 25, 1)
    ctx.fire("UNIT_COMBAT", "party1", "WOUND", "", 25, 1)
    ctx.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "Cast-1", 25504)
    ctx.fire("CHAT_MSG_COMBAT_SELF_HITS", "S")
    ctx.weapon = { true, 1800000, 0, 283, false, 0, 0, 0, n = 8 }
    ctx.fire("PLAYER_ENTER_COMBAT")
    lines = probed()
    check("proc probe: player and target firings with their arguments, secrets masked, enchants on auto attack",
        table.concat(lines, " / ", 10), "UNIT_COMBAT target | WOUND |  | 25 | 1 / UNIT_SPELLCAST_SUCCEEDED player | "
        .. "Cast-1 | 25504 / CHAT_MSG_COMBAT_SELF_HITS secret / PLAYER_ENTER_COMBAT  / enchants true 1800000 0 283 "
        .. "false 0 0 0")
    ctx.run("debug off")
    ctx.fire("UNIT_COMBAT", "target", "WOUND", "", 25, 1)
    check("proc probe: nothing logged while the recorder is off", #probed(), 14)
    ctx.run("debug on")
    for _ = 1, 250 do
        ctx.fire("UNIT_COMBAT", "player", "MISS", "", 0, 1)
    end
    check("proc probe: at most 200 lines a session", #probed(), 186)

    -- After combat, the built-in damage meter: none on this client, then a fake one.
    ctx = loadShaman()
    ctx.run("debug on")
    ctx.fire("PLAYER_LOGIN")
    ctx.fire("PLAYER_REGEN_ENABLED")
    lines = probed()
    check("proc probe: no damage meter says so", lines[#lines], "meter: no C_DamageMeter")
    local asked
    ctx.env.UnitGUID = function() return "Player-1" end
    ctx.env.Enum.DamageMeterSessionType = { Current = 1 }
    ctx.env.Enum.DamageMeterType = { DamageDone = 0 }
    ctx.env.C_DamageMeter = { GetCombatSessionSourceFromType = function(session, kind, guid)
        asked = session .. " " .. kind .. " " .. guid
        return { totalAmount = 900, combatSpells = { { spellID = 324, totalAmount = 600, count = 12,
            combatSpellDetails = { { hits = 3, amount = 600 } } } } }
    end }
    ctx.fire("PLAYER_REGEN_ENABLED")
    lines = probed()
    local traced = {}
    for i, line in ipairs(ctx.env.TandemDebug.procs) do
        traced[i] = line:match("combat=%a+ (.*)")
    end
    check("proc probe: the damage meter's functions in the log, the player's source, each spell's fields and "
        .. "details in TandemDebug.procs",
        asked .. " / " .. table.concat(lines, " / ", #lines - 1) .. " / " .. table.concat(traced, " / "),
        "1 0 Player-1 / meter: functions "
        .. "GetCombatSessionSourceFromType / meter: session types Current=1 | meter types DamageDone=0 / "
        .. "meter: player source combatSpells={1} totalAmount=900 / meter: spell 1 Lightning Shield "
        .. "combatSpellDetails={1} count=12 "
        .. "spellID=324 totalAmount=600 / meter: spell 1 detail 1 amount=600 hits=3")
    ctx.env.C_DamageMeter.GetCombatSessionSourceFromType = function() error("secret") end
    ctx.fire("PLAYER_REGEN_ENABLED")
    lines = probed()
    check("proc probe: a failing damage meter call is logged, not raised",
        lines[#lines]:match("^meter: player source false"), "meter: player source false")
end

-- The killers probe: with the recorder on, logs into TandemDebug.killers which probed events register and first fire,
-- and per unit whether each identity API returns plain, secret or nil values (a player's identity in plain, a mob's
-- not), throttled, and every unit at PLAYER_DEAD; nothing with the recorder off, and it never raises.
do
    local units = {
        target = { name = "Gank", realm = "Far", player = true, attack = true, class = "ROGUE", level = 60 },
        nameplate3 = { name = "Boar", player = false, attack = true, class = "WARRIOR", level = 12 },
    }
    local env = {
        UnitExists = function(u) return units[u] ~= nil end,
        UnitName = function(u) return units[u] and units[u].name, units[u] and units[u].realm end,
        UnitFullName = function(u) return units[u] and units[u].name, units[u] and (units[u].realm or "Home") end,
        UnitIsPlayer = function(u) return units[u] and units[u].player end,
        UnitCanAttack = function(_, u) return units[u] and units[u].attack end,
        UnitIsUnit = function(a, b) return a == "targettarget" and b == "player" end,
        UnitGUID = function(u) return units[u] and "GUID-" .. u end,
        UnitClass = function(u)
            if u == "player" then return "Warrior", "WARRIOR" end
            return units[u] and "Class", units[u] and units[u].class
        end,
        UnitLevel = function(u) return units[u] and units[u].level end,
        InCombatLockdown = function() return false end,
    }
    local ctx = loadShaman({ class = "WARRIOR", env = env })
    ctx.fire("PLAYER_LOGIN")
    ctx.fire("PLAYER_TARGET_CHANGED")
    ctx.fire("PLAYER_DEAD")
    check("killer probe: events registered on Tandem's frame, nothing logged with the recorder off",
        tostring(ctx.frame.registered.NAME_PLATE_UNIT_ADDED) .. " " .. tostring(ctx.frame.registered.UNIT_TARGET)
        .. " " .. tostring(ctx.env.TandemDebug and ctx.env.TandemDebug.killers), "true true nil")

    ctx = loadShaman({ class = "WARRIOR", env = env })
    ctx.run("debug on")
    local register = ctx.frame.RegisterEvent
    ctx.frame.RegisterEvent = function(self, ev)
        if ev == "UPDATE_MOUSEOVER_UNIT" then
            error("unknown event")
        end
        return register(self, ev)
    end
    ctx.fire("PLAYER_LOGIN")
    local function lines(from)
        local out = {}
        for i, line in ipairs(ctx.env.TandemDebug.killers or {}) do
            if i >= (from or 1) then
                out[#out + 1] = line:match("^[%d.]+ (.*)$")
            end
        end
        return out
    end
    check("killer probe: each event's registration logged once", table.concat(lines(), " / "),
        "combat=false NAME_PLATE_UNIT_ADDED registered=true / combat=false PLAYER_TARGET_CHANGED registered=true / "
        .. "combat=false UPDATE_MOUSEOVER_UNIT registered=false / combat=false PLAYER_FOCUS_CHANGED registered=true / "
        .. "combat=false UNIT_TARGET registered=true / "
        .. "combat=false PLAYER_DEAD registered=true")
    ctx.fire("PLAYER_TARGET_CHANGED")
    ctx.fire("PLAYER_TARGET_CHANGED")
    ctx.fire("NAME_PLATE_UNIT_ADDED", "nameplate3")
    ctx.fire("UNIT_TARGET", "party1")
    ctx.fire("UPDATE_MOUSEOVER_UNIT")
    check("killer probe: first firings and throttled snapshots, a player's identity in plain, a mob's flags only",
        table.concat(lines(7), " / "), "combat=false first PLAYER_TARGET_CHANGED  / combat=false snap "
        .. "PLAYER_TARGET_CHANGED target exists=true name=plain,plain full=plain,plain player=true attack=true "
        .. "targetsMe=true guid=plain class=plain,plain level=plain | Gank-Far ROGUE 60 / combat=false first "
        .. "NAME_PLATE_UNIT_ADDED nameplate3 / combat=false snap NAME_PLATE_UNIT_ADDED nameplate3 exists=true "
        .. "name=plain,nil full=plain,plain player=false attack=true targetsMe=false guid=plain class=plain,plain "
        .. "level=plain / combat=false first UNIT_TARGET party1")
    ctx.fire("PLAYER_DEAD")
    check("killer probe: PLAYER_DEAD snapshots every existing unit, unthrottled",
        table.concat(lines(12), " / "):gsub(" exists.-ROGUE 60", ""):gsub(" exists.*$", ""),
        "combat=false first PLAYER_DEAD  / combat=false snap dead target / combat=false snap dead nameplate3")
    units.focus = { name = "Healer", player = true, attack = true, class = "PRIEST", level = 58 }
    units.nameplate4 = { name = "Wolf", player = false, attack = true, class = "WARRIOR", level = 11 }
    ctx.t = ctx.t + 10
    local from = #lines() + 1
    ctx.fire("PLAYER_FOCUS_CHANGED")
    ctx.fire("PLAYER_FOCUS_CHANGED")
    ctx.fire("NAME_PLATE_UNIT_ADDED", "nameplate3")
    ctx.fire("NAME_PLATE_UNIT_ADDED", "nameplate4")
    ctx.fire("NAME_PLATE_UNIT_ADDED", "nameplate4")
    check("killer probe: focus snapshots on PLAYER_FOCUS_CHANGED; each nameplate throttled on its own",
        table.concat(lines(from), " / "):gsub(" exists.-PRIEST 58", ""):gsub(" exists[^/]-level=plain", ""),
        "combat=false first PLAYER_FOCUS_CHANGED  / combat=false snap PLAYER_FOCUS_CHANGED focus / combat=false snap "
        .. "NAME_PLATE_UNIT_ADDED nameplate3 / combat=false snap NAME_PLATE_UNIT_ADDED nameplate4")

    -- Secret values, raising and missing APIs, in combat.
    local SECRET = setmetatable({}, { __eq = function() error("secret") end, __concat = function() error("secret") end,
        __index = function() error("secret") end })
    ctx = loadShaman({ class = "WARRIOR", env = {
        issecretvalue = function(v) return v == SECRET end,
        UnitExists = function() return SECRET end,
        UnitName = function() return SECRET, nil end,
        UnitIsPlayer = function() return SECRET end,
        UnitCanAttack = function() error("blocked") end,
        UnitIsUnit = function() return SECRET end,
        UnitClass = function(u)
            if u == "player" then return "Warrior", "WARRIOR" end
            return SECRET, SECRET
        end,
        UnitLevel = function() return SECRET end,
        InCombatLockdown = function() return true end,
    } })
    ctx.run("debug on")
    ctx.fire("PLAYER_LOGIN")
    local ok = pcall(function()
        ctx.fire("UNIT_TARGET", SECRET)
        ctx.fire("NAME_PLATE_UNIT_ADDED", "nameplate1")
        ctx.fire("PLAYER_DEAD")
    end)
    local got = lines()
    check("killer probe: secret, raising and missing APIs are logged as such, never raised", tostring(ok) .. " "
        .. got[8] .. " / " .. got[9], "true combat=true first NAME_PLATE_UNIT_ADDED nameplate1 / combat=true snap "
        .. "NAME_PLATE_UNIT_ADDED nameplate1 exists=secret name=secret,nil full=err player=secret attack=err "
        .. "targetsMe=secret guid=err class=secret,secret level=secret")
    check("killer probe: a secret unit argument logs only the first firing", got[7],
        "combat=true first UNIT_TARGET secret")

    for _ = 1, 30 do
        ctx.fire("PLAYER_DEAD")
    end
    check("killer probe: at most 200 lines kept", #lines(), 200)
end

-- The melee range probe: with the recorder on, logs each range reading on a hostile target and the nameplate CVars
-- and target plate as "range probe: <name>=<value> combat=<bool>", once per change of value or combat state; secret,
-- raising and missing reads log as such and never raise; nothing while the recorder is off; at most 200 lines.
do
    local SECRET = setmetatable({}, { __eq = function() error("secret") end, __concat = function() error("secret") end,
        __index = function() error("secret") end })
    local s = { target = true, attack = true, inCombat = false, spell = { [6603] = true, [8042] = false },
        stormstrike = false, distance = { true, false, true }, plate = true, width = 120, item = true, requested = {} }
    local plate = {
        GetScale = function() return 1 end,
        GetEffectiveScale = function() return 0.8 end,
        GetWidth = function() return s.width end,
        GetHeight = function() return 30 end,
        GetCenter = function() return 512, 300 end,
    }
    local env = {
        issecretvalue = function(v) return rawequal(v, SECRET) end,
        UnitExists = function(u) return u == "target" and s.target end,
        UnitCanAttack = function() return s.attack end,
        InCombatLockdown = function() return s.inCombat end,
        C_Spell = {
            GetSpellName = function(id) return ({ [6603] = "Attack", [8042] = "Earth Shock" })[id] end,
            IsSpellInRange = function(id) return s.spell[id] end,
        },
        IsSpellInRange = function(name) return name == "Attack" and 1 or 0 end,
        IsPlayerSpell = function(id) return id == 17364 and s.stormstrike end,
        GetActionInfo = function(slot)
            if slot == 13 then return "spell", 6603 end
        end,
        IsActionInRange = function() return SECRET end,
        CheckInteractDistance = function(_, i)
            if i == 4 then error("blocked") end
            return s.distance[i]
        end,
        C_CVar = {
            GetCVarInfo = function(name) return name == "nameplateOtherAtBase" and "2" or "1", "0" end,
            GetCVar = function(name) return name == "nameplateOtherAtBase" and "2" or "1" end,
        },
        C_NamePlate = { GetNamePlateForUnit = function() return s.plate and plate or nil end },
        C_Item = {
            IsItemInRange = function(id, unit)
                if id == 13289 then error("blocked") end
                return unit == "target" and ({ [8149] = true, [10645] = false, [835] = SECRET, [18904] = s.item })[id]
            end,
            RequestLoadItemDataByID = function(id) s.requested[#s.requested + 1] = id end,
            IsItemDataCachedByID = function(id) return id == 8149 or (id == 10645 and SECRET) end,
        },
        IsItemInRange = function(id) return id == 8149 and 1 or nil end,
    }
    local function probed(ctx, from)
        local out = {}
        for _, line in ipairs(ctx.env.TandemDebug and ctx.env.TandemDebug.log or {}) do
            local what = line:match("range probe: (.*)$")
            if what then
                out[#out + 1] = what
            end
        end
        return table.concat(out, " / ", from or 1), #out
    end
    local function ticker(ctx)
        for _, t in ipairs(ctx.tickers) do
            if t.interval == 0.5 then
                return t
            end
        end
    end

    local ctx = loadShaman({ class = "WARRIOR", env = env })
    ctx.fire("PLAYER_LOGIN")
    ctx.fire("PLAYER_TARGET_CHANGED")
    ctx.fire("PLAYER_REGEN_DISABLED")
    ticker(ctx).fn()
    check("range probe: events registered, nothing logged with the recorder off",
        tostring(ctx.frame.registered.PLAYER_ENTER_COMBAT) .. " "
        .. tostring(ctx.frame.registered.PLAYER_REGEN_DISABLED) .. " " .. select(2, probed(ctx)), "true true 0")

    s.requested = {}
    ctx = loadShaman({ class = "WARRIOR", env = env })
    ctx.run("debug on")
    local register = ctx.frame.RegisterEvent
    ctx.frame.RegisterEvent = function(self, ev)
        if ev == "PLAYER_ENTER_COMBAT" then
            error("unknown event")
        end
        return register(self, ev)
    end
    ctx.fire("PLAYER_LOGIN")
    local got, n = probed(ctx)
    check("range probe: registrations and the nameplate CVars at login", n .. " " .. got:gsub(" / GetCVar.*", ""),
        "22 registered:PLAYER_TARGET_CHANGED=true combat=false / registered:PLAYER_REGEN_DISABLED=true combat=false / "
        .. "registered:PLAYER_REGEN_ENABLED=true combat=false / registered:PLAYER_ENTER_COMBAT=false combat=false")
    check("range probe: a CVar through GetCVarInfo and GetCVar", got:match("GetCVarInfo:nameplateOtherAtBase.-/ [^/]*"),
        "GetCVarInfo:nameplateOtherAtBase=2 0 combat=false / GetCVar:nameplateOtherAtBase=2 combat=false ")
    check("range probe: each item's data requested and its cache state logged at login; a secret one is uncached",
        table.concat(s.requested, " ", 1, 6) .. " " .. got:match("item:.*$"), "8149 10645 13289 835 7734 18904 "
        .. "item:8149=cached combat=false / item:10645=uncached combat=false / item:13289=uncached combat=false / "
        .. "item:835=uncached combat=false / item:7734=uncached combat=false / item:18904=uncached combat=false")

    ctx.fire("PLAYER_TARGET_CHANGED")
    check("range probe: on target change the plate and every range reading; secret, raising and missing reads",
        probed(ctx, 23), "plate.found=true combat=false / plate.GetScale=1 combat=false / plate.GetEffectiveScale=0.8 "
        .. "combat=false / plate.GetWidth=120 combat=false / plate.GetHeight=30 combat=false / plate.GetCenter=512 300 "
        .. "combat=false / C_Spell.IsSpellInRange:6603=true combat=false / IsSpellInRange:Attack=1 combat=false / "
        .. "C_Spell.IsSpellInRange:8042=false combat=false / IsSpellInRange:Earth Shock=0 combat=false / "
        .. "C_Item.IsItemInRange:8149=true combat=false / IsItemInRange:8149=1 combat=false / "
        .. "C_Item.IsItemInRange:10645=false combat=false / IsItemInRange:10645=nil combat=false / "
        .. "C_Item.IsItemInRange:13289=error combat=false / IsItemInRange:13289=nil combat=false / "
        .. "C_Item.IsItemInRange:835=secret combat=false / IsItemInRange:835=nil combat=false / "
        .. "C_Item.IsItemInRange:7734=nil combat=false / IsItemInRange:7734=nil combat=false / "
        .. "C_Item.IsItemInRange:18904=true combat=false / IsItemInRange:18904=nil combat=false / "
        .. "attack.slot=13 combat=false / IsActionInRange=secret combat=false / "
        .. "CheckInteractDistance:1=true combat=false / CheckInteractDistance:2=false combat=false / "
        .. "CheckInteractDistance:3=true combat=false / "
        .. "CheckInteractDistance:4=error combat=false / UnitInRange=nil-fn combat=false")
    n = select(2, probed(ctx))
    ctx.fire("PLAYER_TARGET_CHANGED")
    ticker(ctx).fn()
    ctx.fire("PLAYER_ENTER_COMBAT")
    check("range probe: unchanged readings are not logged again; an unregistered event is ignored",
        select(2, probed(ctx)), n)

    s.stormstrike, s.spell[6603], s.width, s.item = true, nil, 130, false
    ticker(ctx).fn()
    check("range probe: the ticker logs only changes; Stormstrike once known", probed(ctx, n + 1),
        "C_Spell.IsSpellInRange:6603=nil combat=false / C_Spell.IsSpellInRange:17364=nil combat=false / "
        .. "IsSpellInRange:Stormstrike=0 combat=false / C_Item.IsItemInRange:18904=false combat=false")
    n = select(2, probed(ctx))
    s.inCombat = true
    ctx.fire("PLAYER_REGEN_DISABLED")
    got = probed(ctx, n + 1)
    check("range probe: entering combat logs each range reading again with combat=true",
        select(2, probed(ctx)) - n .. " " .. got:match("^[^/]*") .. got:match("/ [^/]*$"),
        "25 C_Spell.IsSpellInRange:6603=nil combat=true / UnitInRange=nil-fn combat=true")

    n = select(2, probed(ctx))
    s.attack = false
    ticker(ctx).fn()
    s.attack, s.target, s.plate = true, false, false
    ctx.fire("PLAYER_TARGET_CHANGED")
    check("range probe: no range readings on a friendly or missing target; a missing plate", probed(ctx, n + 1),
        "plate.found=false combat=true")

    s.target = true
    local ok = pcall(function()
        for i = 1, 300 do
            s.distance[1] = i % 2 == 0
            ticker(ctx).fn()
        end
    end)
    check("range probe: never raises; at most 200 lines a session", tostring(ok) .. " " .. select(2, probed(ctx)),
        "true 200")
    ctx.run("debug off")
    s.distance[1] = "x"
    ticker(ctx).fn()
    check("range probe: the ticker logs nothing with the recorder off", select(2, probed(ctx)), 200)

    -- Secret action info, combat state and spell knowledge: read as absent, never compared, never raised.
    local secretEnv = {}
    for k, v in pairs(env) do
        secretEnv[k] = v
    end
    secretEnv.GetActionInfo = function() return SECRET, SECRET end
    secretEnv.InCombatLockdown = function() return SECRET end
    secretEnv.IsPlayerSpell = function() return SECRET end
    s.distance[1], s.plate = true, true
    ctx = loadShaman({ class = "WARRIOR", env = secretEnv })
    ctx.run("debug on")
    ok = pcall(function()
        ctx.fire("PLAYER_LOGIN")
        ctx.fire("PLAYER_TARGET_CHANGED")
        ticker(ctx).fn()
    end)
    got = probed(ctx)
    check("range probe: a secret GetActionInfo is no slot and the later readings still log; a secret combat state "
        .. "and spell knowledge do not raise", tostring(ok) .. " " .. got:match("attack%.slot.*$"),
        "true attack.slot=noslot combat=false / CheckInteractDistance:1=true combat=false / CheckInteractDistance:2="
        .. "false combat=false / CheckInteractDistance:3=true combat=false / CheckInteractDistance:4=error combat=false"
        .. " / UnitInRange=nil-fn combat=false")
    check("range probe: Stormstrike is skipped while its knowledge is secret", got:find("17364", 1, true), nil)

    -- No C_Item range or cache API: the item cache state comes from GetItemInfo, a missing read logs nil-fn.
    local itemEnv = {}
    for k, v in pairs(env) do
        itemEnv[k] = v
    end
    itemEnv.C_Item = {}
    itemEnv.GetItemInfo = function(id) return id == 835 and "Dense Sharpening Stone" or nil end
    itemEnv.IsItemInRange = function() error("blocked") end
    s.inCombat = false
    ctx = loadShaman({ class = "WARRIOR", env = itemEnv })
    ctx.run("debug on")
    ctx.fire("PLAYER_LOGIN")
    ctx.fire("PLAYER_TARGET_CHANGED")
    got = probed(ctx)
    check("range probe: without C_Item the cache state comes from GetItemInfo; missing and raising item reads",
        got:match("item:8149=.-/ [^/]*/ [^/]*/ [^/]*/ ") .. got:match("C_Item%.IsItemInRange:8149=.-/ [^/]*/ "),
        "item:8149=uncached combat=false / item:10645=uncached combat=false / item:13289=uncached combat=false / "
        .. "item:835=cached combat=false / C_Item.IsItemInRange:8149=nil-fn combat=false / "
        .. "IsItemInRange:8149=error combat=false / ")
end

-- The Maelstrom Weapon probe (PLAN D1-D3): for a Shaman with the recorder on, logs the bolt cast times, overlay
-- state and events, player UNIT_AURA shapes, cast spell ids, an out-of-combat Maelstrom buff scan and the rune API
-- at login as "maelstrom probe: <name>=<value> combat=<bool>", once per change; never raises; at most 250 lines.
do
    local MSECRET = setmetatable({}, { __eq = function() error("secret") end,
        __concat = function() error("secret") end, __index = function() error("secret") end })
    local m = { combat = false, cast = { [403] = 2500, [421] = 2000 }, overlay = false, auras = {}, scans = 0 }
    local menv = {
        issecretvalue = function(v) return rawequal(v, MSECRET) end,
        InCombatLockdown = function() return m.combat end,
        C_Spell = { GetSpellInfo = function(id)
            if id == 421 and m.cast[421] == "raise" then error("blocked") end
            return { castTime = m.cast[id] }
        end },
        GetSpellInfo = function(id) return "Bolt", nil, "icon", id == 403 and MSECRET or 1500 end,
        C_SpellActivationOverlay = { IsSpellOverlayed = function() return m.overlay end },
        C_UnitAuras = { GetAuraDataByIndex = function(unit, i, filter)
            if m.combat then error("aura API in combat") end
            m.scans = m.scans + 1
            return unit == "player" and filter == "HELPFUL" and m.auras[i] or nil
        end },
        C_Engraving = { IsRuneEquipped = function() return true end },
        IsPlayerSpell = function(id) return id == 408498 or MSECRET end,
    }
    local function mload(class, on)
        local ctx = loadShaman({ class = class, env = menv })
        ctx.out = {}
        local log = ctx.addon.Debug.Log
        ctx.addon.Debug.Log = function(what)
            local line = what:match("^maelstrom probe: (.*)$")
            if line then
                ctx.out[#ctx.out + 1] = line
            end
            return log(what)
        end
        if on then
            ctx.run("debug on")
        end
        return ctx
    end
    local function since(ctx, from)
        return table.concat(ctx.out, " / ", from)
    end
    local function mticker(ctx)
        local found, count = nil, 0
        for _, t in ipairs(ctx.tickers) do
            if t.interval == 0.2 then
                found, count = found or t, count + 1
            end
        end
        return found, count
    end

    local ctx = mload("WARRIOR", true)
    ctx.fire("PLAYER_LOGIN")
    ctx.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 403)
    check("maelstrom probe: another class registers nothing, logs nothing, starts no ticker",
        #ctx.out .. " " .. tostring(ctx.frame.registered.SPELL_ACTIVATION_OVERLAY_SHOW) .. " "
        .. select(2, mticker(ctx)), "0 nil 0")

    ctx = mload("SHAMAN")
    ctx.fire("PLAYER_LOGIN")
    ctx.fire("PLAYER_REGEN_ENABLED")
    ctx.fire("SPELL_ACTIVATION_OVERLAY_GLOW_SHOW", 403)
    m.combat = true
    mticker(ctx).fn()
    m.combat = false
    check("maelstrom probe: the recorder off logs nothing and leaves UNIT_AURA unregistered; its ticker and the bolt "
        .. "icon's", #ctx.out .. " " .. tostring(ctx.frame.registered.UNIT_AURA) .. " " .. select(2, mticker(ctx)),
        "0 nil 2")

    ctx = mload("SHAMAN", true)
    local register = ctx.frame.RegisterEvent
    ctx.frame.RegisterEvent = function(self, ev)
        if ev == "SPELL_ACTIVATION_OVERLAY_SHOW" then
            error("unknown event")
        end
        return register(self, ev)
    end
    local ok = pcall(ctx.fire, "PLAYER_LOGIN")
    ctx.addon.MaelstromProbe.OnLogin(ctx.frame)
    check("maelstrom probe: registrations, rune API and candidate spells at login; an unknown event never raises",
        tostring(ok) .. " " .. since(ctx, 1), "true registered:SPELL_ACTIVATION_OVERLAY_GLOW_SHOW=true combat=false / "
        .. "registered:SPELL_ACTIVATION_OVERLAY_GLOW_HIDE=true combat=false / "
        .. "registered:SPELL_ACTIVATION_OVERLAY_SHOW=false combat=false / "
        .. "registered:SPELL_ACTIVATION_OVERLAY_HIDE=true combat=false / registered:UNIT_AURA=true combat=false / "
        .. "registered:UNIT_SPELLCAST_SUCCEEDED=true combat=false / registered:PLAYER_REGEN_DISABLED=true combat=false"
        .. " / registered:PLAYER_REGEN_ENABLED=true combat=false / C_Engraving=true combat=false / "
        .. "C_Engraving.IsRuneEquipped=true combat=false / C_Engraving.GetRuneForEquipmentSlot=false combat=false / "
        .. "IsPlayerSpell:408498=true combat=false / IsPlayerSpell:408505=secret combat=false")
    check("maelstrom probe: one ticker however often login runs (and the bolt icon's)", select(2, mticker(ctx)), 2)

    local n = #ctx.out
    mticker(ctx).fn()
    check("maelstrom probe: the ticker is idle out of combat without a Maelstrom buff", #ctx.out, n)

    ctx.fire("SPELL_ACTIVATION_OVERLAY_GLOW_SHOW", 403)
    ctx.fire("SPELL_ACTIVATION_OVERLAY_SHOW")
    check("maelstrom probe: an overlay firing logs its args and the spell readings; an unregistered event is ignored",
        since(ctx, n + 1), "SPELL_ACTIVATION_OVERLAY_GLOW_SHOW=403 combat=false / castTime:403=2500 combat=false / "
        .. "GetSpellInfo.castTime:403=secret combat=false / castTime:421=2000 combat=false / "
        .. "GetSpellInfo.castTime:421=1500 combat=false / C_SpellActivationOverlay.IsSpellOverlayed:403=false "
        .. "combat=false")

    n = #ctx.out
    ctx.fire("SPELL_ACTIVATION_OVERLAY_GLOW_SHOW", 403)
    check("maelstrom probe: every overlay firing logs, unchanged readings do not", since(ctx, n + 1),
        "SPELL_ACTIVATION_OVERLAY_GLOW_SHOW=403 combat=false")

    n = #ctx.out
    m.auras = { { name = "Lightning Shield", applications = 3, spellId = 324 },
        { name = "Maelstrom Weapon", applications = 2, spellId = 408505 } }
    ctx.fire("UNIT_AURA", "target", { isFullUpdate = true })
    ctx.fire("UNIT_AURA", "player", { isFullUpdate = false, addedAuras = {} })
    check("maelstrom probe: a player UNIT_AURA logs its arg shapes and the Maelstrom buff; another unit is ignored",
        since(ctx, n + 1), "UNIT_AURA#1=string table{addedAuras,isFullUpdate} combat=false / "
        .. "buff:408505=Maelstrom Weapon x2 combat=false")

    n = #ctx.out
    m.cast[403], m.overlay = 1250, true
    mticker(ctx).fn()
    check("maelstrom probe: with a Maelstrom buff seen the ticker logs changed readings", since(ctx, n + 1),
        "castTime:403=1250 combat=false / C_SpellActivationOverlay.IsSpellOverlayed:403=true combat=false")

    n = #ctx.out
    local scans = m.scans
    m.combat = true
    ok = pcall(function()
        ctx.fire("PLAYER_REGEN_DISABLED")
        ctx.fire("UNIT_AURA", "player", MSECRET)
        ctx.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 421)
        ctx.fire("UNIT_SPELLCAST_SUCCEEDED", "party1", "guid", 403)
    end)
    check("maelstrom probe: in combat no buff scan, every reading again with combat=true, cast ids for the player",
        tostring(ok) .. " " .. (m.scans - scans) .. " " .. since(ctx, n + 1), "true 0 castTime:403=1250 combat=true"
        .. " / GetSpellInfo.castTime:403=secret combat=true / castTime:421=2000 combat=true / "
        .. "GetSpellInfo.castTime:421=1500 combat=true / C_SpellActivationOverlay.IsSpellOverlayed:403=true "
        .. "combat=true / UNIT_AURA#2=string secret combat=true / UNIT_SPELLCAST_SUCCEEDED=421 combat=true")

    n = #ctx.out
    m.cast[421], m.auras = "raise", { { name = "氣漩武器", applications = 5, spellId = 408505 } }
    mticker(ctx).fn()
    m.combat = false
    ctx.fire("PLAYER_REGEN_ENABLED")
    check("maelstrom probe: a raising read logs error; out of combat the scan finds the zhTW buff",
        since(ctx, n + 1), "castTime:421=error combat=true / buff:408505=氣漩武器 x5 combat=false / "
        .. "castTime:403=1250 combat=false / GetSpellInfo.castTime:403=secret combat=false / castTime:421=error "
        .. "combat=false / GetSpellInfo.castTime:421=1500 combat=false / "
        .. "C_SpellActivationOverlay.IsSpellOverlayed:403=true combat=false")

    n = #ctx.out
    m.auras = {}
    ctx.fire("UNIT_AURA", "player")
    ctx.fire("UNIT_AURA", "player")
    m.cast[403] = 2500
    mticker(ctx).fn()
    check("maelstrom probe: a buff gone logs once and the ticker idles again", since(ctx, n + 1),
        "UNIT_AURA#3=string combat=false / buff:408505=gone combat=false / UNIT_AURA#4=string combat=false")

    for _ = 5, 50 do
        ctx.fire("UNIT_AURA", "player")
    end
    n = #ctx.out
    for _ = 51, 100 do
        ctx.fire("UNIT_AURA", "player")
    end
    check("maelstrom probe: past 50 UNIT_AURA firings one line per 25", since(ctx, n + 1),
        "UNIT_AURA#75=string combat=false / UNIT_AURA#100=string combat=false")

    ok = pcall(function()
        for i = 1, 400 do
            ctx.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "guid", i)
        end
    end)
    check("maelstrom probe: never raises; at most 250 lines a session", tostring(ok) .. " " .. #ctx.out, "true 250")

    local bare = {}
    for k in pairs(menv) do
        bare[k] = false
    end
    bare.issecretvalue, bare.InCombatLockdown = menv.issecretvalue, menv.InCombatLockdown
    ctx = loadShaman({ env = bare })
    ctx.run("debug on")
    ok = pcall(function()
        ctx.fire("PLAYER_LOGIN")
        ctx.fire("UNIT_AURA", "player")
        ctx.fire("PLAYER_REGEN_ENABLED")
    end)
    local got = table.concat(ctx.env.TandemDebug.log, " / ")
    check("maelstrom probe: missing functions log nil-fn and never raise", tostring(ok) .. " "
        .. tostring(got:find("maelstrom probe: castTime:403=nil-fn", 1, true) ~= nil) .. " "
        .. tostring(got:find("C_Engraving=false", 1, true) ~= nil) .. " "
        .. tostring(got:find("IsPlayerSpell:408498=nil-fn", 1, true) ~= nil), "true true true true")
end

-- The mana probe (five-second rule U0): with the recorder on, logs to TandemDebug.mana each player cast with its id,
-- name, power costs and texture, each player power event with its token and the seconds since the last one and the
-- last cast, never the amount, and once at login the cooldown frame check and the power type; capped at 500 lines.
do
    local NSECRET = setmetatable({}, { __eq = function() error("secret") end,
        __concat = function() error("secret") end, __index = function() error("secret") end })
    local p = { combat = false, costs = { [403] = { { type = 0, cost = 30, costPercent = 0 } } } }
    local penv = {
        issecretvalue = function(v) return rawequal(v, NSECRET) end,
        InCombatLockdown = function() return p.combat end,
        UnitPowerType = function(unit) if unit == "player" then return 0, "MANA" end end,
        C_Spell = {
            GetSpellName = function(id) return ({ [403] = "Lightning Bolt", [8042] = "Earth Shock" })[id] end,
            GetSpellTexture = function(id) return id == 403 and 136048 or nil end,
            GetSpellPowerCost = function(id)
                if p.costs[id] == "raise" then error("blocked") end
                return p.costs[id]
            end,
        },
    }
    local function pload(on, env)
        local ctx = loadShaman({ env = env or penv })
        if on then
            ctx.run("debug on")
        end
        return ctx
    end
    local function events(ctx)
        for _, w in ipairs(ctx.ui.widgets) do
            if w.name == "TandemManaProbeEvents" then
                return w
            end
        end
    end
    local function unitEvent(ctx, event, ...)
        local w = events(ctx)
        w.scripts.OnEvent(w, event, ...)
    end
    local function mana(ctx, from)
        return table.concat(ctx.env.TandemDebug and ctx.env.TandemDebug.mana or {}, " / ", from or 1)
    end

    local ctx = pload(false)
    ctx.fire("PLAYER_LOGIN")
    unitEvent(ctx, "UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 403)
    unitEvent(ctx, "UNIT_POWER_UPDATE", "player", "MANA")
    check("mana probe: the recorder off logs nothing, not even the login line", mana(ctx), "")
    ctx.run("debug on")
    unitEvent(ctx, "UNIT_POWER_FREQUENT", "player", "MANA")
    check("mana probe: its events stay registered; turned on later it logs", mana(ctx),
        "100.00 combat=false UNIT_POWER_FREQUENT token=MANA gap=none sinceCast=none")

    ctx = pload(true)
    ctx.fire("PLAYER_LOGIN")
    ctx.addon.ManaProbe.OnLogin()
    local w = events(ctx)
    local cooldown
    for _, x in ipairs(ctx.ui.widgets) do
        if x.kind == "Cooldown" then
            cooldown = x
        end
    end
    check("mana probe: one login line with the cooldown frame check and the power type, however often login runs",
        mana(ctx) .. " | " .. cooldown.template .. " " .. tostring(cooldown.parent == ctx.env.UIParent),
        "100.00 combat=false login cooldown=frame powerType=0 MANA | CooldownFrameTemplate true")
    check("mana probe: its own frame takes the events", tostring(w ~= nil and w.scripts.OnEvent ~= nil), "true")

    local n = #ctx.env.TandemDebug.mana
    unitEvent(ctx, "UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 403)
    unitEvent(ctx, "UNIT_SPELLCAST_SUCCEEDED", "party1", "guid", 403)
    ctx.t = 101
    unitEvent(ctx, "UNIT_POWER_UPDATE", "player", "MANA")
    unitEvent(ctx, "UNIT_POWER_UPDATE", "target", "MANA")
    ctx.t = 103
    unitEvent(ctx, "UNIT_POWER_UPDATE", "player", "MANA")
    unitEvent(ctx, "UNIT_POWER_FREQUENT", "player", NSECRET)
    check("mana probe: a player cast with its costs and texture, then power events with gap and delay since the cast;"
        .. " other units ignored, a secret token masked", mana(ctx, n + 1),
        "100.00 combat=false cast id=403 name=Lightning Bolt cost=0:30:0 texture=136048 / "
        .. "101.00 combat=false UNIT_POWER_UPDATE token=MANA gap=none sinceCast=1.00 / "
        .. "103.00 combat=false UNIT_POWER_UPDATE token=MANA gap=2.00 sinceCast=3.00 / "
        .. "103.00 combat=false UNIT_POWER_FREQUENT token=secret gap=none sinceCast=3.00")

    n = #ctx.env.TandemDebug.mana
    p.combat = true
    p.costs[8042] = { { type = 0, cost = NSECRET, costPercent = 5 }, NSECRET, { type = 3, cost = 20 } }
    p.costs[421], p.costs[17364], p.costs[1] = {}, "raise", NSECRET
    ctx.t = 104
    for _, id in ipairs({ 8042, 421, 17364, 1, NSECRET }) do
        unitEvent(ctx, "UNIT_SPELLCAST_SUCCEEDED", "player", "guid", id)
    end
    ctx.t = 105.5
    unitEvent(ctx, "UNIT_POWER_UPDATE", "player", "MANA")
    check("mana probe: in combat; several, secret, empty, raising and secret-table costs; a secret id logs secret",
        mana(ctx, n + 1),
        "104.00 combat=true cast id=8042 name=Earth Shock cost=0:secret:5,secret,3:20:nil texture=nil / "
        .. "104.00 combat=true cast id=421 name=nil cost=none texture=nil / "
        .. "104.00 combat=true cast id=17364 name=nil cost=error texture=nil / "
        .. "104.00 combat=true cast id=1 name=nil cost=secret texture=nil / "
        .. "104.00 combat=true cast id=secret name=nil cost=nil texture=nil / "
        .. "105.50 combat=true UNIT_POWER_UPDATE token=MANA gap=2.50 sinceCast=1.50")
    p.combat = false

    local ok = pcall(function()
        for i = 1, 600 do
            unitEvent(ctx, "UNIT_POWER_FREQUENT", "player", "MANA")
            ctx.addon.ManaProbe.OnEvent("UNIT_SPELLCAST_SUCCEEDED", "player", "guid", i)
        end
    end)
    check("mana probe: never raises; at most 500 lines a session", tostring(ok) .. " " .. #ctx.env.TandemDebug.mana,
        "true 500")

    ctx = pload(true, { issecretvalue = penv.issecretvalue, C_Spell = false, UnitPowerType = false })
    ok = pcall(function()
        ctx.fire("PLAYER_LOGIN")
        unitEvent(ctx, "UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 403)
    end)
    check("mana probe: missing functions log nil-fn and never raise", tostring(ok) .. " " .. mana(ctx),
        "true 100.00 combat=false login cooldown=frame powerType=nil-fn / "
        .. "100.00 combat=false cast id=403 name=nil-fn cost=nil-fn texture=nil-fn")
end

-- The craft probe (craft flyout U0): with the recorder on, logs to TandemDebug.craft once at login the profession
-- globals, on each tradeskill window event the profession's recipes when the list changed, each player cast and
-- channel, and each bag item whose count rose within 3 s after a cast success or channel stop, marked with the open
-- loot, mail and trade windows; rejected event names never raise.
do
    local c = {
        bags = { [0] = {}, [1] = {} },
        recipes = { { "Copper Bar", "optimal", 2840 }, { "Smelting", "header" } },
    }
    local cenv = {
        GetNumTradeSkills = function() return #c.recipes end,
        GetTradeSkillLine = function() return "Mining", 50, 75 end,
        GetTradeSkillInfo = function(i) local r = c.recipes[i] return r[1], r[2], 0 end,
        GetTradeSkillItemLink = function(i)
            local id = c.recipes[i][3]
            return id and ("|cffffffff|Hitem:%d::::|h[%s]|h|r"):format(id, c.recipes[i][1]) or nil
        end,
        DoTradeSkill = function() end,
        CastSpellByName = function() end,
        C_TradeSkillUI = { OpenTradeSkill = function() end, GetRecipeInfo = function() end, Version = 1 },
        C_Spell = { GetSpellName = function(id) return ({ [2657] = "Smelt Copper", [7620] = "Fishing" })[id] end },
        C_Item = { GetItemNameByID = function(id) return ({ [2840] = "Copper Bar", [6291] = "Raw Fish" })[id] end },
        C_Container = {
            GetContainerNumSlots = function(bag) return c.bags[bag] and 4 or 0 end,
            GetContainerItemID = function(bag, slot) local s = c.bags[bag][slot] return s and s[1] end,
            GetContainerItemInfo = function(bag, slot)
                local s = c.bags[bag][slot]
                return s and { itemID = s[1], stackCount = s[2] }
            end,
        },
    }
    local function cload(on)
        local ctx = loadShaman({ env = cenv })
        if on then
            ctx.run("debug on")
        end
        return ctx
    end
    local function probeEvent(ctx, event, ...)
        for _, w in ipairs(ctx.ui.widgets) do
            if w.name == "TandemCraftProbeEvents" then
                return w.scripts.OnEvent(w, event, ...)
            end
        end
    end
    local function craft(ctx, from)
        return table.concat(ctx.env.TandemDebug and ctx.env.TandemDebug.craft or {}, " / ", from or 1)
    end

    local ctx = cload(false)
    ctx.fire("PLAYER_LOGIN")
    probeEvent(ctx, "TRADE_SKILL_SHOW")
    probeEvent(ctx, "UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 2657)
    check("craft probe: the recorder off logs nothing", craft(ctx), "")

    ctx = cload(true)
    ctx.fire("PLAYER_LOGIN")
    ctx.addon.CraftProbe.OnLogin()
    check("craft probe: one login line with the globals and C_TradeSkillUI's functions", craft(ctx),
        "100.00 combat=false login GetNumTradeSkills=function GetTradeSkillInfo=function "
        .. "GetTradeSkillItemLink=function GetTradeSkillRecipeLink=nil GetTradeSkillLine=function "
        .. "DoTradeSkill=function GetNumCrafts=nil GetCraftInfo=nil DoCraft=nil CastSpellByName=function "
        .. "C_TradeSkillUI=table fns=GetRecipeInfo,OpenTradeSkill rejected=none")

    local n = #ctx.env.TandemDebug.craft
    probeEvent(ctx, "TRADE_SKILL_SHOW")
    probeEvent(ctx, "TRADE_SKILL_UPDATE")
    check("craft probe: a tradeskill window logs its profession and recipes once while the list is unchanged",
        craft(ctx, n + 1), "100.00 combat=false tradeskill Mining recipes=2 / "
        .. "100.00 combat=false recipe Mining #1 name=Copper Bar type=optimal item=2840 "
        .. "link=|cffffffff|Hitem:2840::::|h[Copper Bar]|h|r recipe=nil-fn / "
        .. "100.00 combat=false recipe Mining #2 name=Smelting type=header item=nil link=nil recipe=nil-fn")
    n = #ctx.env.TandemDebug.craft
    c.recipes[2] = { "Bronze Bar", "medium", 2841 }
    probeEvent(ctx, "TRADE_SKILL_UPDATE")
    check("craft probe: a changed list logs again", #ctx.env.TandemDebug.craft - n, 3)

    c.bags[0][1] = { 2840, 3 }
    n = #ctx.env.TandemDebug.craft
    probeEvent(ctx, "UNIT_SPELLCAST_SUCCEEDED", "party1", "guid", 2657)
    probeEvent(ctx, "UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 2657)
    ctx.t = 101.5
    c.bags[0][1] = { 2840, 4 }
    probeEvent(ctx, "BAG_UPDATE", 0)
    probeEvent(ctx, "BAG_UPDATE_DELAYED")
    check("craft probe: a cast then a stack count rise of an item already in bags logs one pair line",
        craft(ctx, n + 1), "100.00 combat=false cast id=2657 name=Smelt Copper loot=0 mail=0 trade=0 / "
        .. "101.50 combat=false gain spell=2657 Smelt Copper item=2840 Copper Bar delta=+1 after=1.50 "
        .. "loot=0 mail=0 trade=0")

    n = #ctx.env.TandemDebug.craft
    ctx.t = 110
    probeEvent(ctx, "UNIT_SPELLCAST_CHANNEL_START", "player", "guid", 7620)
    ctx.t = 120
    probeEvent(ctx, "LOOT_OPENED")
    probeEvent(ctx, "UNIT_SPELLCAST_CHANNEL_STOP", "player", "guid", 7620)
    ctx.t = 120.5
    c.bags[1][2] = { 6291, 1 }
    probeEvent(ctx, "BAG_UPDATE_DELAYED")
    probeEvent(ctx, "LOOT_CLOSED")
    ctx.t = 124
    c.bags[1][3] = { 6291, 1 }
    probeEvent(ctx, "BAG_UPDATE_DELAYED")
    check("craft probe: a fishing channel's catch through a loot window logs marked loot=1; none after 3 s",
        craft(ctx, n + 1), "110.00 combat=false channel start id=7620 name=Fishing loot=0 mail=0 trade=0 / "
        .. "120.00 combat=false channel stop id=7620 name=Fishing loot=1 mail=0 trade=0 / "
        .. "120.50 combat=false gain spell=7620 Fishing item=6291 Raw Fish delta=+1 after=0.50 loot=1 mail=0 trade=0")

    local register = WIDGET.RegisterEvent
    local registerUnit = WIDGET.RegisterUnitEvent
    WIDGET.RegisterEvent = function(_, ev)
        if ev:find("CRAFT") then error(('Attempt to register unknown event "%s"'):format(ev)) end
    end
    WIDGET.RegisterUnitEvent = function(_, ev)
        if ev:find("CHANNEL") then error(('Attempt to register unknown event "%s"'):format(ev)) end
    end
    ctx = cload(true)
    local ok = pcall(ctx.fire, "PLAYER_LOGIN")
    WIDGET.RegisterEvent, WIDGET.RegisterUnitEvent = register, registerUnit
    check("craft probe: unknown event names never raise and are logged as rejected",
        tostring(ok) .. " " .. tostring(craft(ctx):match("rejected=(%S+)")), "true CRAFT_SHOW,CRAFT_UPDATE")

    ok = pcall(function()
        for i = 1, 600 do
            probeEvent(ctx, "UNIT_SPELLCAST_SUCCEEDED", "player", "guid", i)
        end
    end)
    check("craft probe: never raises; at most 500 lines a session", tostring(ok) .. " " .. #ctx.env.TandemDebug.craft,
        "true 500")
end

-- Cached recipes and the profession lookup (auction panel D6): in a client whose spell lookup by name finds no
-- profession, though it finds the spellbook's first spell, login and SPELLS_CHANGED keep every cached recipe; the open
-- profession window still removes the unlearned ones of its own profession.
do
    local prof, ids = "Tailoring", { 3915, 2387 }
    local learned = { [3915] = true, [2387] = true, [7418] = true }
    local food = false
    local env = {
        UnitName = function() return "Jaina" end,
        IsPlayerSpell = function(id) return id == 587 and food end,
        C_SpellBook = { GetSpellBookItemInfo = function(i) if i == 1 then return { name = "Frostbolt" } end end },
        C_Spell = { GetSpellInfo = function(v) if v == "Frostbolt" then return { name = v } end end },
        C_TradeSkillUI = {
            GetAllRecipeIDs = function() return ids end,
            GetRecipeInfo = function(id) return { learned = learned[id], name = "Recipe " .. id, icon = 1 } end,
            GetRecipeSchematic = function(id) return { outputItemID = id + 100000 } end,
            GetBaseProfessionInfo = function() return { professionName = prof } end,
            GetTradeSkillLineForRecipe = function() return 1, prof end,
        },
    }
    local function login(db)
        local ctx = loadShaman({ class = "MAGE", env = env, db = db })
        ctx.fire("PLAYER_LOGIN")
        return ctx
    end
    local function window(ctx, name, list)
        prof, ids = name, list
        for _, w in ipairs(ctx.ui.widgets) do
            if w.name == "TandemCraftsEvents" then
                w.scripts.OnEvent(w, "TRADE_SKILL_SHOW")
            end
        end
    end
    local function cached(ctx)
        local out = {}
        for id in pairs(ctx.env.TandemDB.crafts.Jaina.recipes) do
            out[#out + 1] = id
        end
        table.sort(out)
        return table.concat(out, ",")
    end

    local ctx = login()
    window(ctx, "Tailoring", { 3915, 2387 })
    window(ctx, "Enchanting", { 7418 })
    check("crafts keep: the recipes of two professions are cached", cached(ctx), "2387,3915,7418")
    local changes = 0
    ctx.addon.Crafts.OnChange(function() changes = changes + 1 end)
    food = true
    ctx.fire("SPELLS_CHANGED")
    check("crafts keep: SPELLS_CHANGED keeps every recipe when the profession lookup fails", cached(ctx),
        "2387,3915,7418")
    check("crafts keep: SPELLS_CHANGED still tells the listeners of a learned spell", changes, 1)
    ctx = login(ctx.env.TandemDB)
    check("crafts keep: login keeps every recipe when the profession lookup fails", cached(ctx), "2387,3915,7418")
    learned[3915] = false
    window(ctx, "Tailoring", { 3915, 2387 })
    check("crafts keep: the open window removes its unlearned recipe only", cached(ctx), "2387,7418")
end

-- The craftable list (craft flyout U1, D1, D3): known item-making spells at their highest known rank, spells whose
-- item was learned from a single stack rise after a cast, and learned recipes cached from C_TradeSkillUI, usable items
-- only; pairs, recipes, made times and the pick survive a reload; rejected event names never raise; TryCraft crafts
-- only in the recipe's open, ready profession window out of combat.
local CRAFT_SECRET = setmetatable({}, { __eq = function() error("secret") end })
do
    local cr
    local function crenv()
        return {
            UnitName = function() return cr.name end,
            IsPlayerSpell = function(id) return cr.known[id] == true end,
            time = function() return cr.now end,
            issecretvalue = function(v) return rawequal(v, CRAFT_SECRET) end,
            C_Spell = {
                GetSpellName = function(id) return cr.names[id] end,
                GetSpellTexture = function(id) return "icon" .. id end,
            },
            C_Item = {
                GetItemInfo = function(id) if cr.loaded[id] ~= false then return "Item" .. id end end,
                GetItemSpell = function(id) return cr.itemSpell[id] end,
                GetItemInfoInstant = function(id) return id, "t", "s", "", 1, cr.class[id] or 7, cr.subclass[id] end,
                RequestLoadItemDataByID = function(id) cr.requested[#cr.requested + 1] = id end,
            },
            C_Container = {
                GetContainerNumSlots = function(bag) return cr.bags[bag] and 4 or 0 end,
                GetContainerItemID = function(bag, slot) local s = cr.bags[bag][slot] return s and s[1] end,
                GetContainerItemInfo = function(bag, slot)
                    local s = cr.bags[bag][slot]
                    return s and { itemID = s[1], stackCount = s[2] }
                end,
            },
            C_TradeSkillUI = {
                GetAllRecipeIDs = function() return cr.recipeIDs end,
                GetRecipeInfo = function(id) return cr.recipes[id] end,
                GetRecipeSchematic = function(id)
                    cr.schematics = cr.schematics + 1
                    if cr.schematicError then error(cr.schematicError, 0) end
                    local y = cr.yields[id]
                    return { outputItemID = cr.outputs[id], reagentSlotSchematics = cr.slots[id],
                        quantityMin = y and y[1], quantityMax = y and y[2] }
                end,
                GetRecipeOutputItemData = function(id) return { itemID = cr.data[id] } end,
                GetBaseProfessionInfo = function() return { professionName = cr.prof } end,
                GetTradeSkillLineForRecipe = function()
                    if cr.line == nil then return 185, cr.prof end
                    return 185, cr.line
                end,
                IsTradeSkillReady = function() return cr.ready end,
                GetCraftableCount = function() return cr.craftable end,
                CraftRecipe = function(id, n)
                    if cr.craftError then error(cr.craftError, 0) end
                    cr.crafted[#cr.crafted + 1] = id .. "x" .. n
                end,
            },
        }
    end
    local function reset()
        cr = {
            name = "Jaina", now = 5000, prof = "Cooking", ready = false, crafted = {}, requested = {},
            known = { [5504] = true, [5505] = true, [587] = true },
            names = { [5504] = "Conjure Water", [5505] = "Conjure Water", [587] = "Conjure Food", [7620] = "Fishing" },
            loaded = {}, itemSpell = { [5349] = 433 }, class = { [2288] = 0, [2679] = 0, [19807] = 0 }, subclass = {},
            bags = { [0] = { { 19807, 1 } }, [1] = {} },
            recipeIDs = { 2538, 3370, 2540, 2541 },
            recipes = {
                [2538] = { learned = true, name = "Charred Wolf Meat", icon = 133974 },
                [3370] = { learned = false, name = "Crocolisk Steak", icon = 1 },
                [2540] = { learned = true, name = "Smelt Copper", icon = 2 },
                [2541] = { learned = true, name = "Roasted Boar Meat", icon = 3 },
            },
            outputs = { [2538] = 2679, [2540] = 2840 },
            data = { [2541] = 2681 },
            slots = {}, schematics = 0, yields = {},
        }
        cr.class[2681] = 0
    end
    -- The test recipes count as camp recipes (Crafts lists camp recipes only), unless camp is false.
    local function cload(db, camp)
        local ctx = loadShaman({ class = "MAGE", env = crenv(), db = db })
        if camp ~= false then
            for _, recipe in ipairs({ 2538, 2540, 2541, 9000 }) do
                ctx.addon.Crafts.CAMP_RECIPES[recipe] = true
            end
            ctx.addon.Crafts.CAMP_ITEMS[19807] = true
        end
        ctx.fire("PLAYER_LOGIN")
        return ctx
    end
    local function craftsEvent(ctx, event, ...)
        for _, w in ipairs(ctx.ui.widgets) do
            if w.name == "TandemCraftsEvents" then
                return w.scripts.OnEvent(w, event, ...)
            end
        end
    end
    local function list(ctx)
        local out = {}
        for _, e in ipairs(ctx.addon.Crafts.List()) do
            out[#out + 1] = e.id .. "=" .. tostring(e.item)
        end
        return table.concat(out, " ")
    end

    reset()
    local ctx = cload()
    check("crafts: the highest known rank of each seed family, with its seed item", list(ctx),
        "spell:587=5349 spell:5505=2288")

    do
        reset()
        -- Only camp recipes are listed: by recipe ID (the tent's 1229432, the campfire's 818) or by the item made.
        cr.recipeIDs = { 2538, 1229432, 818, 3780 }
        cr.recipes[1229432] = { learned = true, name = "Camp Tent", icon = 4 }
        cr.recipes[818] = { learned = true, name = "Basic Campfire", icon = 5 }
        cr.recipes[3780] = { learned = true, name = "Heavy Armor Kit", icon = 6 }
        cr.outputs[1229432], cr.outputs[3780], cr.class[279978], cr.itemSpell[4265] = 279978, 4265, 0, 1
        cr.ready = true
        local cctx = cload(nil, false)
        craftsEvent(cctx, "TRADE_SKILL_SHOW")
        check("crafts: a profession lists its camp recipes only", list(cctx),
            "recipe:818=nil recipe:1229432=279978 spell:587=5349 spell:5505=2288")
        cctx.run("debug on")
        cctx.addon.Crafts.CAMP_ITEMS[4265] = true
        cr.class[4265], cr.subclass[4265] = 0, 6
        check("crafts: an item enhancement is never listed, even as a camp item", list(cctx),
            "recipe:818=nil recipe:1229432=279978 spell:587=5349 spell:5505=2288")
        list(cctx)
        local drops = 0
        for _, line in ipairs(cctx.env.TandemDebug.crafts) do
            drops = drops + (line:find("crafts: enhancement dropped item=4265 class=0/6", 1, true) and 1 or 0)
        end
        check("crafts: a dropped enhancement is logged once", drops, 1)

        -- An item in Forever's camp item block counts as camp, logged once as a candidate; one outside it does not.
        cr.recipeIDs = { 1229432, 818, 7001, 7002 }
        cr.recipes[7001] = { learned = true, name = "Camp Stove", icon = 7 }
        cr.recipes[7002] = { learned = true, name = "Linen Bandage", icon = 8 }
        cr.outputs[7001], cr.outputs[7002], cr.class[279950], cr.class[1251] = 279950, 1251, 0, 0
        craftsEvent(cctx, "TRADE_SKILL_LIST_UPDATE")
        list(cctx)
        local found = 0
        for _, line in ipairs(cctx.env.TandemDebug.crafts) do
            found = found + (line:find("crafts: camp candidate recipe=7001 item=279950", 1, true) and 1 or 0)
        end
        check("crafts: an item in the camp item block is listed, an item outside it is not", list(cctx),
            "recipe:818=nil recipe:7001=279950 recipe:1229432=279978 spell:587=5349 spell:5505=2288")
        check("crafts: a camp candidate is logged once", found, 1)
    end
    reset()
    local water = ctx.addon.Crafts.List()[2]
    check("crafts: a spell entry carries its make data", ("%s %s %s %s %s"):format(water.kind, water.name,
        tostring(water.icon), water.spell, tostring(water.made)), "spell Conjure Water icon5505 5505 nil")

    local changes = 0
    ctx.addon.Crafts.OnChange(function() changes = changes + 1 end)
    craftsEvent(ctx, "TRADE_SKILL_SHOW")
    check("crafts: learned usable recipes are cached from the open window, output from schematic or output data",
        list(ctx), "recipe:2538=2679 spell:587=5349 spell:5505=2288 recipe:2541=2681")
    local meat = ctx.addon.Crafts.List()[1]
    check("crafts: a recipe entry carries its make data", ("%s %s %s %d %s"):format(meat.kind, meat.name,
        tostring(meat.icon), meat.recipe, meat.profession), "recipe Charred Wolf Meat 133974 2538 Cooking")
    check("crafts: a changed list calls OnChange once", changes, 1)
    craftsEvent(ctx, "TRADE_SKILL_LIST_UPDATE")
    check("crafts: an unchanged recipe list calls no OnChange", changes, 1)
    check("crafts: the recipe cache is saved per character", dump(ctx.env.TandemDB.crafts.Jaina.recipes[2538]),
        dump({ name = "Charred Wolf Meat", icon = 133974, item = 2679, profession = "Cooking" }))

    cr.known[7620] = true
    craftsEvent(ctx, "UNIT_SPELLCAST_SUCCEEDED", "party1", "guid", 7620)
    craftsEvent(ctx, "UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 7620)
    ctx.t = 101.5
    cr.bags[0][1] = { 19807, 2 }
    cr.now = 6000
    ctx.fire("BAG_UPDATE_DELAYED")
    check("crafts: a cast then exactly one stack count rise learns the pair, made now, listed first", list(ctx),
        "spell:7620=19807 recipe:2538=2679 spell:587=5349 spell:5505=2288 recipe:2541=2681")
    check("crafts: the pair and made time are saved", ctx.env.TandemDB.crafts.Jaina.pairs[7620] .. " "
        .. ctx.env.TandemDB.crafts.Jaina.made["spell:7620"], "19807 6000")

    local function tryPair(spell, setup, after)
        ctx.t = 200
        if setup then setup() end
        craftsEvent(ctx, "UNIT_SPELLCAST_SUCCEEDED", "player", "guid", spell)
        ctx.t = after or 201
        cr.bags[1][1] = { 2288, (cr.bags[1][1] and cr.bags[1][1][2] or 0) + 1 }
        ctx.addon.Crafts.OnBagUpdate()
        ctx.state.combat = false
        for _, e in ipairs({ "LOOT_CLOSED", "MAIL_CLOSED", "TRADE_CLOSED", "MERCHANT_CLOSED" }) do
            craftsEvent(ctx, e)
        end
        return ctx.env.TandemDB.crafts.Jaina.pairs[spell]
    end
    cr.known[1] = true
    check("crafts: no pair in combat", tryPair(1, function() ctx.state.combat = true end), nil)
    check("crafts: no pair with a merchant open", tryPair(1, function() craftsEvent(ctx, "MERCHANT_SHOW") end), nil)
    check("crafts: the same cast with no window open learns", tryPair(1), 2288)
    ctx.t = 200
    craftsEvent(ctx, "UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 2)
    craftsEvent(ctx, "LOOT_OPENED")
    craftsEvent(ctx, "LOOT_CLOSED")
    cr.bags[1][2] = { 4, 1 }
    ctx.addon.Crafts.OnBagUpdate()
    check("crafts: no pair with a loot window opened after the cast", ctx.env.TandemDB.crafts.Jaina.pairs[2], nil)
    check("crafts: no pair after 3 s", tryPair(3, nil, 203.5), nil)
    ctx.t = 300
    craftsEvent(ctx, "UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 4)
    cr.bags[1][3], cr.bags[1][4] = { 5, 1 }, { 6, 1 }
    ctx.addon.Crafts.OnBagUpdate()
    check("crafts: no pair when two items rose", ctx.env.TandemDB.crafts.Jaina.pairs[4], nil)

    check("crafts: SetPick of a listed entry saves it and lists it first", tostring(ctx.addon.Crafts.SetPick(
        "recipe:2541")) .. " " .. ctx.addon.Crafts.Pick().id .. " " .. ctx.env.TandemDB.crafts.Jaina.pick,
        "true recipe:2541 recipe:2541")
    check("crafts: SetPick of an unlisted entry fails", ctx.addon.Crafts.SetPick("spell:5504"), false)

    local saved = ctx.env.TandemDB
    reset()
    cr.known[7620] = true
    local again = cload(saved)
    check("crafts: pairs, recipes, made and pick survive a reload", list(again),
        "recipe:2541=2681 spell:7620=19807 recipe:2538=2679 spell:587=5349 spell:5505=2288")
    check("crafts: a saved db reloads without drops", #again.printed, 1)
    cr.known[7620] = nil
    again.fire("SPELLS_CHANGED")
    check("crafts: a learned spell no longer known is not listed", list(again):find("spell:7620") == nil, true)

    reset()
    cr.loaded[2288] = false
    ctx = cload()
    changes = 0
    ctx.addon.Crafts.OnChange(function() changes = changes + 1 end)
    cr.requested = {}
    check("crafts: an item with no info yet is kept and asked for", list(ctx) .. " "
        .. table.concat(cr.requested, ","), "spell:587=5349 spell:5505=2288 2288")
    ctx.fire("GET_ITEM_INFO_RECEIVED", 9999)
    check("crafts: info for an item not waited on changes nothing", changes, 0)
    cr.loaded[2288], cr.class[2288] = nil, 15
    ctx.fire("GET_ITEM_INFO_RECEIVED", 2288)
    check("crafts: once its info arrives it is checked again", list(ctx) .. " " .. changes, "spell:587=5349 1")

    reset()
    cr.name = nil
    ctx = cload()
    craftsEvent(ctx, "UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 5505)
    cr.bags[0][2], cr.class[8077] = { 8077, 20 }, 0
    ctx.addon.Crafts.OnBagUpdate()
    check("crafts: an unknown character keeps a learned pair for the session only", list(ctx) .. " "
        .. tostring(ctx.env.TandemDB.crafts), "spell:5505=8077 spell:587=5349 nil")
    cr.name = "Jaina"
    check("crafts: the session's pair is saved once the character is known", list(ctx) and
        ctx.env.TandemDB.crafts.Jaina.pairs[5505], 8077)

    reset()
    ctx = cload()
    craftsEvent(ctx, "TRADE_SKILL_SHOW")
    local entry = ctx.addon.Crafts.List()[1]
    check("crafts: TryCraft waits for a ready window", tostring(ctx.addon.Crafts.TryCraft(entry)) .. " "
        .. #cr.crafted, "false 0")
    cr.ready, cr.prof = true, "Mining"
    check("crafts: TryCraft waits for the recipe's profession", tostring(ctx.addon.Crafts.TryCraft(entry)) .. " "
        .. #cr.crafted, "false 0")
    cr.prof = "Cooking"
    ctx.state.combat = true
    check("crafts: TryCraft does nothing in combat", tostring(ctx.addon.Crafts.TryCraft(entry)) .. " "
        .. #cr.crafted, "false 0")
    ctx.state.combat = false
    check("crafts: TryCraft crafts one in the ready window", tostring(ctx.addon.Crafts.TryCraft(entry)) .. " "
        .. table.concat(cr.crafted, ","), "true 2538x1")
    check("crafts: TryCraft never crafts a spell entry", ctx.addon.Crafts.TryCraft(ctx.addon.Crafts.List()[2]), false)
    ctx.run("debug on")
    cr.craftable, cr.craftError = 0, "no reagents"
    check("crafts: TryCraft reports a raising CraftRecipe as not crafted", ctx.addon.Crafts.TryCraft(entry), false)
    local tried = ctx.env.TandemDebug.crafts[#ctx.env.TandemDebug.crafts]
    check("crafts: TryCraft logs the craftable count and a CraftRecipe error",
        tried:match("craft recipe:2538: .*$"), "craft recipe:2538: CraftRecipe craftable=0 ok=false err=no reagents")
    cr.craftError = nil

    -- While a profession window switches, the base info names the new profession over the old list: each recipe
    -- keeps the profession its own line names.
    reset()
    ctx = cload()
    craftsEvent(ctx, "TRADE_SKILL_SHOW")
    cr.prof, cr.line = "First Aid", "Cooking"
    craftsEvent(ctx, "TRADE_SKILL_DATA_SOURCE_CHANGED")
    check("crafts: a stale list during a window switch keeps each recipe's own profession",
        ctx.env.TandemDB.crafts.Jaina.recipes[2538].profession, "Cooking")
    cr.line = "Cooking"
    cr.recipeIDs = { 2538 }
    craftsEvent(ctx, "TRADE_SKILL_LIST_UPDATE")
    check("crafts: a stale list during a window switch sweeps nothing",
        tostring(ctx.env.TandemDB.crafts.Jaina.recipes[2541] ~= nil), "true")
    cr.line = nil

    -- A learned pair is listed only when its item is a camp item.
    reset()
    ctx = cload()
    ctx.addon.Crafts.CAMP_ITEMS[19807] = nil
    cr.known[7620] = true
    ctx.env.TandemDB.crafts = { Jaina = { pairs = { [7620] = 19807 }, recipes = {}, made = {} } }
    check("crafts: a learned pair of a non-camp item is not listed", tostring(list(ctx):find("spell:7620", 1, true)),
        "nil")

    local register, registerUnit = WIDGET.RegisterEvent, WIDGET.RegisterUnitEvent
    WIDGET.RegisterEvent = function(_, ev)
        if ev:find("TRADE_SKILL") or ev:find("MERCHANT") then
            error(('Attempt to register unknown event "%s"'):format(ev))
        end
    end
    WIDGET.RegisterUnitEvent = function(_, ev)
        error(('Attempt to register unknown event "%s"'):format(ev))
    end
    reset()
    local ok, rctx = pcall(cload)
    WIDGET.RegisterEvent, WIDGET.RegisterUnitEvent = register, registerUnit
    check("crafts: rejected event names never raise", tostring(ok) .. " " .. (ok and list(rctx) or ""),
        "true spell:587=5349 spell:5505=2288")

    local function recipes(c)
        local ids = {}
        for id in pairs(c.env.TandemDB.crafts.Jaina.recipes) do
            ids[#ids + 1] = id
        end
        table.sort(ids)
        return table.concat(ids, ",")
    end
    reset()
    ctx = cload()
    craftsEvent(ctx, "TRADE_SKILL_SHOW")
    cr.prof = "Mining"
    cr.recipeIDs, cr.recipes[9000] = { 9000 }, { learned = true, name = "Bar", icon = 4 }
    craftsEvent(ctx, "TRADE_SKILL_SHOW")
    cr.prof = "Cooking"
    cr.recipeIDs = { 2538, 2540, 2541 }
    cr.recipes[2541] = { learned = false, name = "Roasted Boar Meat", icon = 3 }
    craftsEvent(ctx, "TRADE_SKILL_LIST_UPDATE")
    check("crafts: a recipe read back unlearned leaves the cache and the list", recipes(ctx) .. " " .. list(ctx),
        "2538,2540,9000 recipe:9000=nil recipe:2538=2679 spell:587=5349 spell:5505=2288")
    cr.recipeIDs = { 2540, 3370 }
    craftsEvent(ctx, "TRADE_SKILL_LIST_UPDATE")
    check("crafts: a cached recipe missing from its open profession's learned list leaves; others stay",
        recipes(ctx), "2540,9000")
    cr.recipeIDs = {}
    craftsEvent(ctx, "TRADE_SKILL_LIST_UPDATE")
    check("crafts: an empty list read drops nothing", recipes(ctx), "2540,9000")

    reset()
    ctx = cload()
    craftsEvent(ctx, "TRADE_SKILL_SHOW")
    cr.line = "Other"
    cr.recipes[2538].learned, cr.recipes[2541].learned = nil, CRAFT_SECRET
    craftsEvent(ctx, "TRADE_SKILL_LIST_UPDATE")
    check("crafts: a nil or secret learned flag drops no cached recipe", recipes(ctx), "2538,2540,2541")
    cr.recipeIDs = { 2540 }
    craftsEvent(ctx, "TRADE_SKILL_LIST_UPDATE")
    check("crafts: no listed recipe's line matching the profession skips the not-seen sweep", recipes(ctx),
        "2538,2540,2541")
    cr.line = nil
    craftsEvent(ctx, "TRADE_SKILL_LIST_UPDATE")
    check("crafts: a matching line runs the sweep", recipes(ctx), "2540")

    local registerWin = WIDGET.RegisterEvent
    WIDGET.RegisterEvent = function(_, ev)
        if ev == "MERCHANT_CLOSED" then error(('Attempt to register unknown event "%s"'):format(ev)) end
    end
    reset()
    ctx = cload()
    WIDGET.RegisterEvent = registerWin
    craftsEvent(ctx, "MERCHANT_SHOW")
    craftsEvent(ctx, "UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 7620)
    cr.bags[0][1] = { 19807, 2 }
    ctx.addon.Crafts.OnBagUpdate()
    check("crafts: a window whose close event was rejected is not tracked as open", ctx.env.TandemDB.crafts
        and ctx.env.TandemDB.crafts.Jaina.pairs[7620], 19807)

    reset()
    ctx = cload()
    cr.recipes[2538].learned = CRAFT_SECRET
    cr.prof, cr.line = nil, CRAFT_SECRET
    craftsEvent(ctx, "TRADE_SKILL_SHOW")
    local boar = ctx.env.TandemDB.crafts.Jaina.recipes[2541]
    check("crafts: a secret learned flag caches nothing; a secret profession line name is left out",
        tostring(ctx.env.TandemDB.crafts.Jaina.recipes[2538]) .. " " .. tostring(boar.profession), "nil nil")

    reset()
    ctx = cload()
    cr.class[2681] = 0
    craftsEvent(ctx, "UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 2541)
    cr.bags[1][1] = { 2681, 1 }
    ctx.addon.Crafts.OnBagUpdate()
    craftsEvent(ctx, "TRADE_SKILL_SHOW")
    local made = ctx.env.TandemDB.crafts.Jaina.made
    check("crafts: a recipe cast before its recipe was cached keeps its made time under the recipe",
        tostring(made["spell:2541"]) .. " " .. tostring(made["recipe:2541"]) .. " " .. ctx.addon.Crafts.Pick().id,
        "nil 5000 recipe:2541")

    for _, case in ipairs({ { "QUEST_TURNED_IN" }, { "QUEST_COMPLETE", "QUEST_FINISHED" },
        { "BANKFRAME_OPENED", "BANKFRAME_CLOSED" }, { "GUILDBANKFRAME_OPENED", "GUILDBANKFRAME_CLOSED" },
        { "LOOT_READY" } }) do
        reset()
        ctx = cload()
        craftsEvent(ctx, "UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 7620)
        for _, e in ipairs(case) do
            craftsEvent(ctx, e)
        end
        cr.bags[0][1] = { 19807, 2 }
        ctx.addon.Crafts.OnBagUpdate()
        check("crafts: no pair after " .. case[1], ctx.env.TandemDB.crafts and
            ctx.env.TandemDB.crafts.Jaina.pairs[7620], nil)
    end

    reset()
    ctx = cload()
    check("crafts: MAX_PAIRS is 40", ctx.addon.Crafts.MAX_PAIRS, 40)
    for i = 1, 41 do
        cr.now = 1000 + (i == 1 and 100 or i)
        craftsEvent(ctx, "UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 30000 + i)
        cr.bags[1][1] = { 2288, i }
        ctx.addon.Crafts.OnBagUpdate()
    end
    local pairs41 = ctx.env.TandemDB.crafts.Jaina.pairs
    local n = 0
    for _ in pairs(pairs41) do
        n = n + 1
    end
    check("crafts: the 41st pair drops the least recently made", n .. " " .. tostring(pairs41[30002]) .. " "
        .. tostring(pairs41[30001]) .. " " .. tostring(pairs41[30041]), "40 nil 2288 2288")

    local function joined(lines)
        return table.concat(lines or {}, "\n")
    end
    local function riseAfter(c, spell)
        c.t = (c.t or 0) + 10
        craftsEvent(c, "UNIT_SPELLCAST_SUCCEEDED", "player", "guid", spell)
        cr.bags[1][1] = { 2288, (cr.bags[1][1] and cr.bags[1][1][2] or 0) + 1 }
        c.addon.Crafts.OnBagUpdate()
        local got = c.env.TandemDB.crafts and c.env.TandemDB.crafts.Jaina
        return got and got.pairs[spell]
    end
    reset()
    ctx = cload()
    ctx.run("debug on")
    cr.known[10768], cr.known[9] = true, true
    check("crafts: a skip-listed spell then one usable item rise learns no pair", riseAfter(ctx, 10768), nil)
    check("crafts: a spell off the skip list learns", riseAfter(ctx, 9), 2288)
    check("crafts: Fishing is not skip-listed", ctx.addon.Crafts.SKIP_SPELLS[7620], nil)
    check("crafts: a skipped learn is logged", joined(ctx.env.TandemDebug.crafts):find(
        "crafts: pair skipped spell=10768 reason=skip", 1, true) ~= nil, true)
    check("crafts: crafts lines go to TandemDebug.crafts, not TandemDebug.log", tostring(
        joined(ctx.env.TandemDebug.crafts):match("^%d+%.%d+ combat=false crafts: ") ~= nil) .. " "
        .. tostring(joined(ctx.env.TandemDebug.log):find("crafts:", 1, true) ~= nil), "true false")
    local before = #ctx.env.TandemDebug.crafts
    ctx.run("debug off")
    ctx.addon.Crafts.Log("crafts: off")
    check("crafts: nothing logged while debug is off", #ctx.env.TandemDebug.crafts, before)
    ctx.run("debug on")
    for i = 1, 400 do
        ctx.addon.Crafts.Log("line " .. i)
    end
    check("crafts: the crafts channel keeps at most 300 lines, 300 a session", #ctx.env.TandemDebug.crafts .. " "
        .. tostring(joined(ctx.env.TandemDebug.crafts):find("line 400", 1, true) ~= nil), "300 false")

    -- Recipe reagents (recipe tooltip U1, D1, D2): read from the schematic's basic slots, saved, and looked up by item.
    local function slot(count, ids, kind)
        local reagents = {}
        for i, id in ipairs(ids) do
            reagents[i] = { itemID = id }
        end
        return { quantityRequired = count, reagents = reagents, reagentType = kind }
    end
    local function using(c, item)
        local out = {}
        for _, e in ipairs(c.addon.Crafts.RecipesUsing(item)) do
            out[#out + 1] = e.recipe .. ":" .. tostring(e.profession)
        end
        return table.concat(out, " ")
    end
    reset()
    cr.slots[2538] = { slot(2, { 2672, 9001 }, 1), slot(1, { 4470 }, 0), slot(1, { 2678 }) }
    cr.slots[2541] = { slot(1, { 2678 }, 1), slot(CRAFT_SECRET, { 3173 }, 1), slot(1, { CRAFT_SECRET, 3174 }, 1) }
    ctx = cload()
    ctx.env.Enum = ctx.env.Enum or {}
    ctx.env.Enum.CraftingReagentType = { Basic = 1 }
    ctx.run("debug on")
    craftsEvent(ctx, "TRADE_SKILL_SHOW")
    local wolf = ctx.addon.Crafts.RecipesUsing(2672)
    check("crafts reagents: RecipesUsing returns the recipe with its full basic reagent list",
        #wolf .. " " .. wolf[1].recipe .. " " .. wolf[1].name .. " " .. tostring(wolf[1].profession) .. " "
        .. dump(wolf[1].reagents),
        "1 2538 Charred Wolf Meat Cooking " .. dump({ { item = 2672, count = 2, alts = { 9001 } },
            { item = 2678, count = 1 } }))
    check("crafts reagents: an alternate quality item matches; an optional slot's item does not",
        using(ctx, 9001) .. "|" .. using(ctx, 4470), "2538:Cooking|")
    check("crafts reagents: recipes sharing a reagent come by profession then name; secret counts and ids are skipped",
        using(ctx, 2678) .. "|" .. using(ctx, 3173) .. "|" .. dump(ctx.addon.Crafts.RecipesUsing(3174)[1].reagents),
        "2538:Cooking 2541:Cooking||" .. dump({ { item = 2678, count = 1 }, { item = 3174, count = 1 } }))
    check("crafts reagents: the reagents are saved with the recipe",
        dump(ctx.env.TandemDB.crafts.Jaina.recipes[2538].reagents), dump(wolf[1].reagents))
    local crlog = table.concat(ctx.env.TandemDebug.crafts, "\n")
    check("crafts reagents: the first schematic's shape and the slot and reagent totals are logged",
        tostring(crlog:find("recipes schematic 2538: keys=outputItemID,reagentSlotSchematics slots=3 "
            .. "slot1=quantityRequired,reagentType,reagents", 1, true) ~= nil) .. " "
        .. tostring(crlog:find("3 learned, 3 changed, 6 slots, 4 reagents", 1, true) ~= nil), "true true")
    cr.schematics = 0
    for _ = 1, 3 do
        ctx.addon.Crafts.RecipesUsing(2672)
    end
    check("crafts reagents: the index is not rebuilt on every lookup", cr.schematics, 0)
    cr.slots[2538][1] = slot(3, { 2673 }, 1)
    craftsEvent(ctx, "TRADE_SKILL_LIST_UPDATE")
    check("crafts reagents: changed reagents refresh the cache and the index",
        using(ctx, 2672) .. "|" .. using(ctx, 2673) .. " "
        .. ctx.env.TandemDB.crafts.Jaina.recipes[2538].reagents[1].count, "|2538:Cooking 3")

    local held = ctx.addon.Crafts.RecipesUsing(2673)[1]
    held.reagents[1].count, held.reagents[1].item = 99, 1
    check("crafts reagents: an entry's reagents are a copy; changing them leaves the cache alone",
        using(ctx, 2673) .. " " .. ctx.addon.Crafts.RecipesUsing(2673)[1].reagents[1].count .. " "
        .. ctx.env.TandemDB.crafts.Jaina.recipes[2538].reagents[1].count, "2538:Cooking 3 3")
    cr.slots[2538] = { slot(CRAFT_SECRET, { 2673 }, 1) }
    cr.recipes[2538].icon = 133975
    craftsEvent(ctx, "TRADE_SKILL_LIST_UPDATE")
    local kept = ctx.env.TandemDB.crafts.Jaina.recipes[2538]
    check("crafts reagents: a read listing no reagent keeps the cached ones", kept.icon .. " "
        .. dump(kept.reagents), "133975 " .. dump({ { item = 2673, count = 3 }, { item = 2678, count = 1 } }))
    cr.schematicError = "boom"
    cr.recipes[2538].icon = 133976
    craftsEvent(ctx, "TRADE_SKILL_LIST_UPDATE")
    cr.schematicError = nil
    kept = ctx.env.TandemDB.crafts.Jaina.recipes[2538]
    check("crafts reagents: a raising schematic read keeps the cached reagents", kept.icon .. " "
        .. #kept.reagents .. " " .. using(ctx, 2673), "133976 2 2538:Cooking")
    cr.slots[2538] = { slot(3, { 2673 }, 1), slot(1, { 2678 }) }
    cr.recipes[2538].icon = 133974
    craftsEvent(ctx, "TRADE_SKILL_LIST_UPDATE")

    -- Recipe order (D7): the relative difficulty and required skill are cached, and a change re-caches.
    reset()
    cr.slots[2538], cr.slots[2541] = { slot(1, { 2678 }) }, { slot(1, { 2678 }) }
    cr.recipes[2538].relativeDifficulty, cr.recipes[2538].maxTrivialLevel = 1, 40
    cr.recipes[2541].relativeDifficulty, cr.recipes[2541].maxTrivialLevel = CRAFT_SECRET, 1.5
    local ranks = cload()
    ranks.run("debug on")
    craftsEvent(ranks, "TRADE_SKILL_SHOW")
    local function rankOf(c, recipe)
        local r = c.env.TandemDB.crafts.Jaina.recipes[recipe]
        return tostring(r.difficulty) .. "/" .. tostring(r.skill)
    end
    local function entryRank(c, recipe)
        for _, e in ipairs(c.addon.Crafts.RecipesUsing(2678)) do
            if e.recipe == recipe then
                return tostring(e.difficulty) .. "/" .. tostring(e.skill)
            end
        end
    end
    check("crafts ranks: difficulty and skill are cached and passed through; secret or fractional ones are nil",
        rankOf(ranks, 2538) .. " " .. rankOf(ranks, 2541) .. " " .. entryRank(ranks, 2538) .. " "
        .. entryRank(ranks, 2541), "1/40 nil/nil 1/40 nil/nil")
    check("crafts ranks: the first learned recipe's info keys are logged sorted",
        table.concat(ranks.env.TandemDebug.crafts, "\n"):find(
            "recipes info 2538: keys=icon,learned,maxTrivialLevel,name,relativeDifficulty", 1, true) ~= nil, true)
    cr.recipes[2538].relativeDifficulty = 2
    cr.recipes[2541].relativeDifficulty, cr.recipes[2541].maxTrivialLevel = 3, 75
    craftsEvent(ranks, "TRADE_SKILL_LIST_UPDATE")
    check("crafts ranks: a changed difficulty or skill re-caches and refreshes the index",
        rankOf(ranks, 2538) .. " " .. rankOf(ranks, 2541) .. " " .. entryRank(ranks, 2538) .. " "
        .. entryRank(ranks, 2541), "2/40 3/75 2/40 3/75")
    local ranksDB = ranks.env.TandemDB
    reset()
    check("crafts ranks: they survive a reload", entryRank(cload(ranksDB), 2541), "3/75")

    reset()
    cr.slots[2538] = { setmetatable({}, { __index = function() error("secret slot") end }) }
    cr.slots[2541] = { slot(1, { 2678 }) }
    local raising = cload()
    craftsEvent(raising, "TRADE_SKILL_SHOW")
    check("crafts reagents: a schematic raising for an uncached recipe caches it without reagents; others still match",
        tostring(raising.env.TandemDB.crafts.Jaina.recipes[2538].reagents) .. " " .. using(raising, 2678),
        "nil 2541:Cooking")

    -- Recipe yield (D7): read from the schematic's quantityMin / quantityMax, saved, and passed through.
    reset()
    cr.slots[2538], cr.slots[2541] = { slot(1, { 2678 }) }, { slot(1, { 2678 }) }
    cr.yields[2538], cr.yields[2541] = { 1, 3 }, { 0, 2 }
    cr.outputs[2538] = 7000
    local yctx = cload()
    craftsEvent(yctx, "TRADE_SKILL_SHOW")
    local function yieldOf(c, recipe)
        local cached = c.env.TandemDB.crafts.Jaina.recipes[recipe]
        local found
        for _, e in ipairs(c.addon.Crafts.RecipesUsing(2678)) do
            if e.recipe == recipe then
                found = e
            end
        end
        return dump(cached and cached.yield) .. "/" .. dump(found and found.yield)
    end
    check("crafts yield: quantityMin/Max are saved and passed through; a bad one leaves the recipe without it",
        yieldOf(yctx, 2538) .. " " .. yieldOf(yctx, 2541) .. " "
        .. tostring(yctx.env.TandemDB.crafts.Jaina.recipes[2541] ~= nil),
        dump({ min = 1, max = 3 }) .. "/" .. dump({ min = 1, max = 3 }) .. " " .. dump(nil) .. "/" .. dump(nil)
        .. " true")
    yctx.addon.Crafts.RecipesUsing(2678)[1].yield.min = 99
    check("crafts yield: an entry's yield is a copy", yieldOf(yctx, 2538),
        dump({ min = 1, max = 3 }) .. "/" .. dump({ min = 1, max = 3 }))
    local makes = yctx.addon.Crafts.RecipesMaking(7000)
    check("crafts making: RecipesMaking returns the recipe whose output is the item, with its item and yield",
        #makes .. " " .. makes[1].recipe .. " " .. makes[1].item .. " " .. dump(makes[1].yield) .. " "
        .. dump(makes[1].reagents),
        "1 2538 7000 " .. dump({ min = 1, max = 3 }) .. " " .. dump({ { item = 2678, count = 1 } }))
    check("crafts making: a reagent, an unknown or a bad item finds none; RecipesUsing entries carry no item",
        #yctx.addon.Crafts.RecipesMaking(2678) .. " " .. #yctx.addon.Crafts.RecipesMaking(1) .. " "
        .. #yctx.addon.Crafts.RecipesMaking("x") .. " " .. tostring(yctx.addon.Crafts.RecipesUsing(2678)[1].item),
        "0 0 0 nil")
    cr.yields[2541] = { 2, 2 }
    craftsEvent(yctx, "TRADE_SKILL_LIST_UPDATE")
    check("crafts yield: a cached recipe gains a yield once it reads", yieldOf(yctx, 2541),
        dump({ min = 2, max = 2 }) .. "/" .. dump({ min = 2, max = 2 }))
    cr.yields[2541] = { CRAFT_SECRET, CRAFT_SECRET }
    craftsEvent(yctx, "TRADE_SKILL_LIST_UPDATE")
    local secretYield = yieldOf(yctx, 2541)
    cr.schematicError = "boom"
    craftsEvent(yctx, "TRADE_SKILL_LIST_UPDATE")
    cr.schematicError = nil
    check("crafts yield: a secret or raising yield read keeps the cached yield",
        secretYield .. " " .. yieldOf(yctx, 2541),
        dump({ min = 2, max = 2 }) .. "/" .. dump({ min = 2, max = 2 }) .. " "
        .. dump({ min = 2, max = 2 }) .. "/" .. dump({ min = 2, max = 2 }))
    local yieldDB = yctx.env.TandemDB
    reset()
    check("crafts yield: the yield survives a reload", yieldOf(cload(yieldDB), 2538),
        dump({ min = 1, max = 3 }) .. "/" .. dump({ min = 1, max = 3 }))

    local reagentsDB = ctx.env.TandemDB
    reset()
    local back = cload(reagentsDB)
    check("crafts reagents: the reagents survive a reload; only the recipe saved without any is read live",
        using(back, 2673) .. " " .. cr.schematics .. " " .. #back.printed, "2538:Cooking 1 1")

    reset()
    local livectx = cload({ schemaVersion = 11, crafts = { Jaina = { recipes = {
        [2538] = { name = "Charred Wolf Meat", profession = "Cooking" },
        [2540] = { name = "Smelt Copper", profession = "Mining" },
        [2541] = { name = "Roasted Boar Meat", profession = "Cooking" },
        [3370] = { name = "Bandage", profession = "First Aid" },
    } } } })
    cr.slots[2538], cr.slots[2540], cr.slots[2541] = { slot(1, { 2678 }) }, { slot(2, { 2678 }) }, { slot(1, { 2678 }) }
    check("crafts reagents: cached recipes saved without reagents read them live, by profession then name",
        using(livectx, 2678) .. " " .. cr.schematics,
        "2538:Cooking 2541:Cooking 2540:Mining 4")
    check("crafts reagents: the live read is memoised, its failure too, and not saved",
        using(livectx, 2678) .. " " .. cr.schematics .. " "
        .. tostring(livectx.env.TandemDB.crafts.Jaina.recipes[2538].reagents),
        "2538:Cooking 2541:Cooking 2540:Mining 4 nil")
    reset()
    cr.schematicError = "boom"
    livectx = cload({ schemaVersion = 11, crafts = { Jaina = { recipes = {
        [2538] = { name = "Charred Wolf Meat", profession = "Cooking" } } } } })
    local ok2, got = pcall(livectx.addon.Crafts.RecipesUsing, 2678)
    check("crafts reagents: a raising schematic read leaves the recipe out and never raises",
        tostring(ok2) .. " " .. #got, "true 0")
    local bad = {}
    for _, v in ipairs({ "x", 0, 1.5, -2, CRAFT_SECRET, false }) do
        bad[#bad + 1] = #livectx.addon.Crafts.RecipesUsing(v)
    end
    check("crafts reagents: bad input returns an empty list",
        table.concat(bad, ",") .. " " .. #livectx.addon.Crafts.RecipesUsing(nil), "0,0,0,0,0,0 0")

    WIDGET.RegisterEvent = function(frame, ev)
        if ev == "LOOT_READY" then
            error(('Attempt to register unknown event "%s"'):format(ev))
        end
        return register(frame, ev)
    end
    reset()
    ok, rctx = pcall(cload)
    WIDGET.RegisterEvent = register
    cr.known[9] = true
    check("crafts: a rejected LOOT_READY never raises and pairs are still learned",
        tostring(ok) .. " " .. tostring(ok and riseAfter(rctx, 9)), "true 2288")
end

-- Store: the crafts data is validated on load.
do
    local addon, printed, env = loadWithDB({
        schemaVersion = 11,
        crafts = {
            Jaina = {
                pairs = { [7620] = 19807, [0] = 1, [5] = "x" },
                recipes = { [2538] = { name = "Meat", icon = 1, item = 2679, profession = "Cooking", extra = 1 },
                    [2] = { icon = 1 }, [3] = { name = "N", item = 1.5 },
                    [4] = { name = "R", reagents = { { item = 1, count = 2, alts = { 3, "x", 0 }, extra = 1 },
                        { item = 0, count = 1 }, { item = 5, count = 1.5 }, "bad",
                        { item = 6, count = 1, alts = 7 } } },
                    [5] = { name = "S", reagents = "bad" }, [6] = { name = "T", reagents = { { item = "x" } } },
                    [7] = { name = "Y", yield = { min = 2, max = 4 } }, [8] = { name = "U", yield = { min = 2 } } },
                made = { ["spell:7620"] = 10, ["bad:1"] = 1, ["recipe:2538"] = -1 },
                pick = "spell:7620",
            },
            Thrall = { pick = "nope", pairs = "x" },
            [""] = {},
            Uther = "bad",
        },
    })
    check("crafts store: valid entries are kept, extra fields stripped", dump(env.TandemDB.crafts.Jaina),
        dump({ pairs = { [7620] = 19807 }, recipes = { [2538] = { name = "Meat", icon = 1, item = 2679,
            profession = "Cooking" }, [4] = { name = "R", reagents = { { item = 1, count = 2, alts = { 3 } },
            { item = 6, count = 1 } } }, [5] = { name = "S" }, [6] = { name = "T" },
            [7] = { name = "Y", yield = { min = 2, max = 4 } }, [8] = { name = "U" } }, made = { ["spell:7620"] = 10 },
            pick = "spell:7620" }))
    -- pairs 0, 5; recipes 2, 3; made bad, -1; Thrall pick, pairs; "", Uther
    check("crafts store: invalid entries are dropped and counted", printed[2],
        "Tandem: dropped 10 invalid or unused saved entries")
    local Store = addon.Store
    check("crafts store: Crafts returns a copy", Store.Crafts("Jaina") ~= env.TandemDB.crafts.Jaina
        and Store.Crafts("Jaina").pairs[7620], 19807)
    check("crafts store: setters reject invalid data", tostring(Store.SetCraftPair("Jaina", 1.5, 2)) .. " "
        .. tostring(Store.SetCraftRecipe("Jaina", 9, { icon = 1 })) .. " "
        .. tostring(Store.SetCraftMade("Jaina", "x", 1)) .. " " .. tostring(Store.SetCraftPick("Jaina", "y")) .. " "
        .. tostring(Store.SetCraftPair("", 1, 2)), "false false false false false")
    check("crafts store: SetCraftRecipe keeps a recipe whose reagents are invalid, without them",
        tostring(Store.SetCraftRecipe("Jaina", 9, { name = "N", reagents = { { item = 1 } } })) .. " "
        .. dump(env.TandemDB.crafts.Jaina.recipes[9]), "true " .. dump({ name = "N" }))
    check("crafts store: SetCraftRecipe keeps a whole difficulty and skill, drops invalid ones, never the recipe",
        tostring(Store.SetCraftRecipe("Jaina", 10, { name = "D", difficulty = 0, skill = 125 })) .. " "
        .. dump(env.TandemDB.crafts.Jaina.recipes[10]) .. " "
        .. tostring(Store.SetCraftRecipe("Jaina", 11, { name = "E", difficulty = -1, skill = 1.5 })) .. " "
        .. dump(env.TandemDB.crafts.Jaina.recipes[11]), "true " .. dump({ name = "D", difficulty = 0, skill = 125 })
        .. " true " .. dump({ name = "E" }))
    check("crafts store: SetCraftRecipe keeps a whole yield >= 1, drops a bad one alone, never the recipe",
        tostring(Store.SetCraftRecipe("Jaina", 12, { name = "Y", yield = { min = 1, max = 3, extra = 1 } })) .. " "
        .. dump(env.TandemDB.crafts.Jaina.recipes[12]) .. " "
        .. tostring(Store.SetCraftRecipe("Jaina", 13, { name = "Z", skill = 5, yield = { min = 0, max = 2 } })) .. " "
        .. dump(env.TandemDB.crafts.Jaina.recipes[13]) .. " "
        .. tostring(Store.SetCraftRecipe("Jaina", 14, { name = "W", yield = { min = 1.5, max = 2 } })) .. " "
        .. tostring(Store.SetCraftRecipe("Jaina", 15, { name = "V", yield = "x" })) .. " "
        .. dump(env.TandemDB.crafts.Jaina.recipes[14]) .. dump(env.TandemDB.crafts.Jaina.recipes[15]),
        "true " .. dump({ name = "Y", yield = { min = 1, max = 3 } }) .. " true " .. dump({ name = "Z", skill = 5 })
        .. " true true " .. dump({ name = "W" }) .. dump({ name = "V" }))
    check("crafts store: SetCraftRecipe(nil) clears", Store.SetCraftRecipe("Jaina", 2538, nil)
        and env.TandemDB.crafts.Jaina.recipes[2538], nil)
    local newer = loadWithDB({ schemaVersion = 12, crafts = { Jaina = { pairs = { [1] = 2 } } } }).Store
    check("crafts store: a newer db reads empty and blocks writes", tostring(newer.Crafts("Jaina").pairs[1]) .. " "
        .. tostring(newer.SetCraftPair("Jaina", 1, 2)), "nil false")
end

-- The instant Lightning Bolt icon (PLAN D4, D5): for a Shaman knowing Lightning Bolt, its icon with a yellow ADD glow
-- shows 40 px square just above the distance text exactly while C_Spell.GetSpellInfo(403).castTime reads a plain 0;
-- read on the player's UNIT_AURA and casts (on its own frame), combat start and end, and a 0.2 s ticker while in
-- combat or shown; never an aura API.
do
    local BOLT_SECRET = setmetatable({}, { __eq = function() error("secret") end,
        __concat = function() error("secret") end, __index = function() error("secret") end })
    local b = { info = { castTime = 1500 }, known = true, combat = false, auraCalls = 0,
        textures = { [408505] = "maelstromIcon", [408498] = "altIcon", [403] = "boltIcon" } }
    local function auraCall()
        b.auraCalls = b.auraCalls + 1
    end
    local boltEnv = {
        issecretvalue = function(v) return rawequal(v, BOLT_SECRET) end,
        InCombatLockdown = function() return b.combat end,
        IsPlayerSpell = function(id) return id == 403 and b.known end,
        C_Spell = {
            GetSpellInfo = function(id)
                if b.info == "raise" then error("blocked") end
                return id == 403 and b.info or nil
            end,
            GetSpellTexture = function(id) return b.textures[id] end,
        },
        C_UnitAuras = { GetAuraDataByIndex = auraCall, GetAuraDataBySpellName = auraCall,
            GetPlayerAuraBySpellID = auraCall },
        UnitBuff = auraCall,
        UnitAura = auraCall,
    }
    local function named(ctx, name)
        for _, w in ipairs(ctx.ui.widgets) do
            if w.name == name then
                return w
            end
        end
        return nil
    end
    local function boltShown(ctx)
        local w = named(ctx, "TandemMaelstromIcon")
        return w and w.shown or false
    end
    local function unitEvent(ctx, event, unit, ...)
        local w = named(ctx, "TandemMaelstromEvents")
        w.scripts.OnEvent(w, event, unit, ...)
    end
    local function boltTicker(ctx)
        local found
        for _, t in ipairs(ctx.tickers) do
            if t.interval == 0.2 then
                found = t
            end
        end
        return found
    end

    local ctx = loadShaman({ class = "WARRIOR", env = boltEnv })
    b.info = { castTime = 0 }
    ctx.fire("PLAYER_LOGIN")
    ctx.fire("PLAYER_REGEN_DISABLED")
    check("bolt icon: another class creates no icon, no event frame, no ticker",
        tostring(named(ctx, "TandemMaelstromIcon")) .. " " .. tostring(named(ctx, "TandemMaelstromEvents")) .. " "
        .. tostring((boltTicker(ctx))), "nil nil nil")

    b.info = { castTime = 1500 }
    ctx = loadShaman({ env = boltEnv })
    ctx.fire("PLAYER_LOGIN")
    local tickers = #ctx.tickers
    ctx.addon.Maelstrom.OnLogin(ctx.frame)
    check("bolt icon: a slow bolt makes no icon; UNIT_AURA stays off Tandem's frame; one ticker however often login "
        .. "runs", tostring(named(ctx, "TandemMaelstromIcon")) .. " " .. tostring(ctx.frame.registered.UNIT_AURA) .. " "
        .. (#ctx.tickers - tickers) .. " " .. tostring(boltTicker(ctx) ~= nil), "nil nil 0 true")

    b.info = { castTime = 0 }
    unitEvent(ctx, "UNIT_AURA", "player")
    check("bolt icon: a 0 cast time out of combat shows nothing", boltShown(ctx), false)
    b.combat = true
    ctx.fire("PLAYER_REGEN_DISABLED")
    check("bolt icon: entering combat with a 0 cast time shows it", boltShown(ctx), true)
    b.combat = false
    ctx.fire("PLAYER_REGEN_ENABLED")
    check("bolt icon: leaving combat hides it at once", boltShown(ctx), false)
    b.combat = true
    unitEvent(ctx, "UNIT_AURA", "player")
    local icon = named(ctx, "TandemMaelstromIcon")
    local p = icon.points[1]
    check("bolt icon: in combat a 0 cast time on the player's UNIT_AURA shows it, 36 px alone in the hint row (0, -84)",
        ("%s %s %s %s %s %s %d %d"):format(tostring(icon.shown), p[1], p[2].name, p[3], p[4], p[5], icon.width,
            icon.height), "true CENTER UIParent CENTER 0 -84 36 36")
    local art, glow
    for _, w in ipairs(ctx.ui.widgets) do
        if w.parent == icon and w.kind == "Texture" then
            if w.blend then
                glow = w
            else
                art = w
            end
        end
    end
    check("bolt icon: the Maelstrom Weapon texture under a yellow ADD glow 1.8 times the size",
        ("%s %s %s %d %d"):format(art.texture, glow.texture, glow.blend, glow.width, glow.height),
        "maelstromIcon Interface\\Buttons\\UI-ActionButton-Border ADD 65 65")

    b.info = { castTime = 900 }
    unitEvent(ctx, "UNIT_AURA", "target")
    check("bolt icon: another unit's UNIT_AURA is ignored", boltShown(ctx), true)
    boltTicker(ctx).fn()
    check("bolt icon: the ticker hides it while shown once the cast time is above 0", boltShown(ctx), false)

    b.info, b.combat = { castTime = 0 }, false
    boltTicker(ctx).fn()
    check("bolt icon: the ticker idles out of combat while hidden", boltShown(ctx), false)
    b.combat = true
    boltTicker(ctx).fn()
    check("bolt icon: in combat the ticker shows it", boltShown(ctx), true)

    local hidden = {}
    for _, info in ipairs({ { castTime = BOLT_SECRET }, BOLT_SECRET, "raise", false, {}, { castTime = "0" } }) do
        b.info = { castTime = 0 }
        unitEvent(ctx, "UNIT_SPELLCAST_SUCCEEDED", "player")
        b.info = info
        local ok = pcall(unitEvent, ctx, "UNIT_SPELLCAST_SUCCEEDED", "player")
        hidden[#hidden + 1] = tostring(ok and not boltShown(ctx))
    end
    check("bolt icon: a secret cast time or info, a raising read, no info, no or a string cast time hide it",
        table.concat(hidden, " "), "true true true true true true")

    b.info, b.known = { castTime = 0 }, false
    ctx.fire("PLAYER_REGEN_ENABLED")
    check("bolt icon: an unknown Lightning Bolt hides it on combat end", boltShown(ctx), false)
    b.known = true
    ctx.fire("PLAYER_REGEN_DISABLED")
    check("bolt icon: combat start reads it again", boltShown(ctx), true)
    check("bolt icon: never calls an aura API", b.auraCalls, 0)
    b.combat = false

    -- The texture falls back from 408505 to 408498, then to Lightning Bolt's; the global GetSpellTexture per id.
    local function shownTexture(textures, global)
        local texEnv = {}
        for k, v in pairs(boltEnv) do
            texEnv[k] = v
        end
        texEnv.GetSpellTexture = global
        b.textures = textures
        local texCtx = loadShaman({ env = texEnv })
        texCtx.fire("PLAYER_LOGIN")
        b.combat = true
        unitEvent(texCtx, "UNIT_AURA", "player")
        b.combat = false
        local mwIcon = named(texCtx, "TandemMaelstromIcon")
        for _, w in ipairs(texCtx.ui.widgets) do
            if w.parent == mwIcon and w.kind == "Texture" and not w.blend then
                return tostring(w.texture)
            end
        end
    end
    check("bolt icon: the texture falls back to 408498, then the global GetSpellTexture, then Lightning Bolt's",
        shownTexture({ [408498] = "altIcon", [403] = "boltIcon" }) .. " "
        .. shownTexture({ [403] = "boltIcon" }, function(id) return id == 408505 and "globalIcon" or nil end) .. " "
        .. shownTexture({ [403] = "boltIcon" }), "altIcon globalIcon boltIcon")

    -- The Stormstrike ready icon (PLAN D6, D7): in combat only, while Stormstrike is known and ready, at the left slot.
    local st = { known = true, cd = { startTime = 0, duration = 0 } }
    local strikeEnv = {}
    for k, v in pairs(boltEnv) do
        strikeEnv[k] = v
    end
    strikeEnv.IsPlayerSpell = function(id) return id == 17364 and st.known end
    strikeEnv.C_Spell = {
        GetSpellInfo = boltEnv.C_Spell.GetSpellInfo,
        GetSpellTexture = function(id) return id == 17364 and "strikeIcon" or nil end,
        GetSpellCooldown = function(id) return id == 17364 and st.cd or nil end,
    }
    b.info, b.combat = { castTime = 1500 }, false
    local function strikeShown(sctx)
        local w = named(sctx, "TandemStormstrikeIcon")
        return w and w.shown or false
    end
    ctx = loadShaman({ env = strikeEnv })
    ctx.fire("PLAYER_LOGIN")
    boltTicker(ctx).fn()
    check("strike icon: never made out of combat, even when ready", tostring(named(ctx, "TandemStormstrikeIcon")),
        "nil")

    b.combat = true
    ctx.fire("PLAYER_REGEN_DISABLED")
    local strikeIcon = named(ctx, "TandemStormstrikeIcon")
    p = strikeIcon.points[1]
    local strikeArt, strikeGlow
    for _, w in ipairs(ctx.ui.widgets) do
        if w.parent == strikeIcon and w.kind == "Texture" then
            if w.blend then
                strikeGlow = w
            else
                strikeArt = w
            end
        end
    end
    check("strike icon: in combat and off cooldown it shows, 36 px in the hint row (0, -84), the Maelstrom look",
        ("%s %s %s %s %s %s %d %s %s %d"):format(tostring(strikeIcon.shown), p[1], p[2].name, p[3], p[4], p[5],
            strikeIcon.width, strikeArt.texture, strikeGlow.blend, strikeGlow.width),
        "true CENTER UIParent CENTER 0 -84 36 strikeIcon ADD 65")

    st.cd = { startTime = 100, duration = 1.5 }
    boltTicker(ctx).fn()
    local gcd = strikeShown(ctx)
    st.cd = { startTime = 100, duration = 10 }
    boltTicker(ctx).fn()
    check("strike icon: a global cooldown counts as ready, a plain cooldown hides it",
        tostring(gcd) .. " " .. tostring(strikeShown(ctx)), "true false")

    st.cd, ctx.t = BOLT_SECRET, 200
    boltTicker(ctx).fn()
    local before = strikeShown(ctx)
    unitEvent(ctx, "UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 17364)
    local after = strikeShown(ctx)
    ctx.t = 209.9
    boltTicker(ctx).fn()
    local early = strikeShown(ctx)
    ctx.t = 210
    boltTicker(ctx).fn()
    check("strike icon: with a secret cooldown, ready until a cast, then hidden for the remembered 10 s",
        ("%s %s %s %s"):format(tostring(before), tostring(after), tostring(early), tostring(strikeShown(ctx))),
        "true false false true")

    b.combat = false
    ctx.fire("PLAYER_REGEN_ENABLED")
    local outside = strikeShown(ctx)
    b.combat, st.known = true, false
    ctx.fire("PLAYER_REGEN_DISABLED")
    check("strike icon: hidden on combat end and without Stormstrike known", tostring(outside) .. " "
        .. tostring(strikeShown(ctx)), "false false")

    st.known, st.cd = true, { startTime = BOLT_SECRET, duration = BOLT_SECRET }
    ctx = loadShaman({ env = strikeEnv })
    ctx.fire("PLAYER_LOGIN")
    ctx.t = 100
    unitEvent(ctx, "UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 17364)
    ctx.t = 119.9
    boltTicker(ctx).fn()
    local waiting = strikeShown(ctx)
    ctx.t = 120
    unitEvent(ctx, "UNIT_SPELLCAST_SUCCEEDED", "player", "guid", BOLT_SECRET)
    unitEvent(ctx, "UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 403)
    unitEvent(ctx, "UNIT_SPELLCAST_SUCCEEDED", "party1", "guid", 17364)
    check("strike icon: secret cooldown fields use 20 s; secret, other and another unit's casts keep the timer",
        tostring(waiting) .. " " .. tostring(strikeShown(ctx)) .. " " .. b.auraCalls, "false true 0")
    b.combat = false

    -- The length is learnt from a plain read out of combat, then times a cast in combat; a global cooldown read
    -- right after a cast waits for that length.
    b.combat, st.cd = false, { startTime = 50, duration = 8 }
    ctx = loadShaman({ env = strikeEnv })
    ctx.fire("PLAYER_LOGIN")
    st.cd = { startTime = 0, duration = 0 }
    ctx.fire("PLAYER_REGEN_ENABLED")
    local learnt = strikeShown(ctx)
    b.combat, st.cd, ctx.t = true, BOLT_SECRET, 100
    ctx.fire("PLAYER_REGEN_DISABLED")
    local ready = strikeShown(ctx)
    unitEvent(ctx, "UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 17364)
    ctx.t = 107.9
    boltTicker(ctx).fn()
    local timing = strikeShown(ctx)
    ctx.t = 108
    boltTicker(ctx).fn()
    check("strike icon: a length read out of combat (never shown there) times a cast in combat with a secret "
        .. "cooldown", ("%s %s %s %s"):format(tostring(learnt), tostring(ready), tostring(timing),
        tostring(strikeShown(ctx))), "false true false true")

    ctx.t = 200
    unitEvent(ctx, "UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 17364)
    st.cd, ctx.t = { startTime = 200, duration = 1.5 }, 201
    boltTicker(ctx).fn()
    local gcdOnly = strikeShown(ctx)
    ctx.t = 208
    boltTicker(ctx).fn()
    check("strike icon: a global cooldown read right after a cast stays hidden until the length has passed",
        tostring(gcdOnly) .. " " .. tostring(strikeShown(ctx)), "false true")
    b.combat = false
end

-- The shield-missing icon (PLAN D1-D3): for a Shaman knowing Lightning Shield or Water Shield, at the far-left slot
-- while neither buff is on the player and alive, in and out of combat, glowing in combat only. Buffs are scanned only
-- out of combat (login, player UNIT_AURA, combat end with one retry); in combat a shield cast (by name, any rank)
-- marks it on, UNIT_AURA's addedAuras relearns the instance id and its removal marks it off.
do
    local sh = { known = { [324] = true }, combat = false, dead = false, buffs = {}, auraCalls = 0, combatCalls = 0 }
    local names = { [324] = "Lightning Shield", [325] = "Lightning Shield", [408510] = "Water Shield",
        [403] = "Lightning Bolt", [8042] = "Earth Shock" }
    local SECRET = setmetatable({}, { __eq = function() error("secret") end,
        __concat = function() error("secret") end, __index = function() error("secret") end })
    local function auraCall()
        sh.auraCalls = sh.auraCalls + 1
        if sh.combat then
            sh.combatCalls = sh.combatCalls + 1
            error("blocked")
        end
    end
    local shieldEnv = {
        issecretvalue = function(v) return rawequal(v, SECRET) end,
        InCombatLockdown = function() return sh.combat end,
        IsPlayerSpell = function(id) return sh.known[id] == true end,
        UnitIsDeadOrGhost = function() return sh.dead end,
        C_Spell = {
            GetSpellInfo = function(id)
                if id == 403 then return { castTime = 1500, name = names[id] } end
                return names[id] and { name = names[id] } or nil
            end,
            GetSpellTexture = function(id) return ({ [324] = "lsIcon", [408510] = "wsIcon" })[id] end,
        },
        C_UnitAuras = {
            GetAuraDataByIndex = function(unit, i, filter)
                auraCall()
                if sh.raise then error("raise") end
                return unit == "player" and filter == "HELPFUL" and sh.buffs[i] or nil
            end,
            GetAuraDataBySpellName = auraCall, GetPlayerAuraBySpellID = auraCall,
        },
        UnitBuff = auraCall,
        UnitAura = auraCall,
    }
    local function named(ctx, name)
        for _, w in ipairs(ctx.ui.widgets) do
            if w.name == name then
                return w
            end
        end
        return nil
    end
    local function shown(ctx)
        local w = named(ctx, "TandemShieldIcon")
        return w and w.shown or false
    end
    local function glowing(ctx)
        local icon = named(ctx, "TandemShieldIcon")
        for _, w in ipairs(ctx.ui.widgets) do
            if w.parent == icon and w.kind == "Texture" and w.blend then
                return w.shown
            end
        end
    end
    local function unitEvent(ctx, event, unit, ...)
        local w = named(ctx, "TandemMaelstromEvents")
        w.scripts.OnEvent(w, event, unit, ...)
    end
    local function tick(ctx)
        for _, t in ipairs(ctx.tickers) do
            if t.interval == 0.2 then
                t.fn()
            end
        end
    end
    local function start(env)
        local ctx = loadShaman({ env = env or shieldEnv, class = sh.class })
        ctx.env.TandemDebug = { on = true, log = {} }
        ctx.env.C_Timer.After = function(delay, fn) sh.after = { delay, fn } end
        ctx.fire("PLAYER_LOGIN")
        return ctx
    end
    local function shieldLog(ctx)
        local lines = {}
        for _, line in ipairs(ctx.env.TandemDebug.log) do
            lines[#lines + 1] = line:match("(shield: .*)$")
        end
        return table.concat(lines, " / ")
    end

    sh.class = "WARRIOR"
    local ctx = start()
    sh.combat = true
    ctx.fire("PLAYER_REGEN_DISABLED")
    check("shield icon: another class gets no icon and no aura read",
        tostring(named(ctx, "TandemShieldIcon")) .. " " .. sh.auraCalls, "nil 0")
    sh.class, sh.combat = nil, false

    sh.known = {}
    ctx = start()
    unitEvent(ctx, "UNIT_AURA", "player")
    check("shield icon: no shield known, no icon and no aura read", tostring(named(ctx, "TandemShieldIcon")) .. " "
        .. sh.auraCalls, "nil 0")

    sh.known = { [324] = true }
    ctx = start()
    local icon = named(ctx, "TandemShieldIcon")
    local p = icon.points[1]
    local art, glow
    for _, w in ipairs(ctx.ui.widgets) do
        if w.parent == icon and w.kind == "Texture" then
            if w.blend then
                glow = w
            else
                art = w
            end
        end
    end
    check("shield icon: no shield at login shows it out of combat without glow, 36 px in the hint row at (0, -84)",
        ("%s %s %s %s %s %s %d %d %s"):format(tostring(icon.shown), tostring(glowing(ctx)), p[1], p[2].name, p[4],
            p[5], icon.width, icon.height, art.texture), "true false CENTER UIParent 0 -84 36 36 lsIcon")
    check("shield icon: its glow keeps the 1.8 ratio at 36 px", ("%d %d"):format(glow.width, glow.height), "65 65")
    check("shield icon: the login read is logged", shieldLog(ctx), "shield: off via login")

    sh.buffs = { { name = "Lightning Shield", spellId = 325, auraInstanceID = 7 } }
    unitEvent(ctx, "UNIT_AURA", "player")
    check("shield icon: a shield buff of another rank, by name, hides it out of combat", shown(ctx), false)
    local calls = sh.auraCalls
    for _ = 1, 5 do
        tick(ctx)
    end
    sh.buffs = {}
    tick(ctx)
    check("shield icon: the ticker never reads auras", sh.auraCalls .. " " .. tostring(shown(ctx)), calls .. " false")

    sh.combat = true
    ctx.fire("PLAYER_REGEN_DISABLED")
    unitEvent(ctx, "UNIT_AURA", "player", { removedAuraInstanceIDs = { 3 } })
    local other = shown(ctx)
    unitEvent(ctx, "UNIT_AURA", "player", { removedAuraInstanceIDs = { 7 } })
    check("shield icon: in combat another removal keeps it hidden; the remembered id's removal shows it with glow",
        tostring(other) .. " " .. tostring(shown(ctx)) .. " " .. tostring(glowing(ctx)), "false true true")

    unitEvent(ctx, "UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 408510)
    local water = shown(ctx)
    unitEvent(ctx, "UNIT_AURA", "player", { removedAuraInstanceIDs = { 7 } })
    tick(ctx)
    check("shield icon: a shield cast in combat hides it; with no id learnt it stays hidden",
        tostring(water) .. " " .. tostring(shown(ctx)), "false false")

    unitEvent(ctx, "UNIT_AURA", "player", { addedAuras = { { name = "Lightning Shield", spellId = 325,
        auraInstanceID = 9 } } })
    unitEvent(ctx, "UNIT_AURA", "player", { removedAuraInstanceIDs = { 9 } })
    check("shield icon: an addedAuras shield relearns the id; its removal shows it", shown(ctx), true)

    unitEvent(ctx, "UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 325)
    local byName = shown(ctx)
    unitEvent(ctx, "UNIT_SPELLCAST_SUCCEEDED", "player", "guid", SECRET)
    unitEvent(ctx, "UNIT_AURA", "player", { addedAuras = { { name = SECRET, spellId = SECRET,
        auraInstanceID = SECRET } }, removedAuraInstanceIDs = { SECRET } })
    unitEvent(ctx, "UNIT_AURA", "player", SECRET)
    check("shield icon: a cast of another rank hides it by name; secret casts and updateInfo keep it hidden",
        tostring(byName) .. " " .. tostring(shown(ctx)), "false false")

    sh.combat = false
    ctx = start()
    sh.combat = true
    ctx.fire("PLAYER_REGEN_DISABLED")
    unitEvent(ctx, "UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 8042)
    unitEvent(ctx, "UNIT_SPELLCAST_SUCCEEDED", "target", "guid", 324)
    local kept = shown(ctx) and glowing(ctx)
    unitEvent(ctx, "UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 324)
    tick(ctx)
    local cast = shown(ctx)
    sh.combat = false
    ctx.fire("PLAYER_REGEN_ENABLED")
    check("shield icon: another spell or unit keeps it shown and glowing; a cast hides it; combat end reads again",
        tostring(kept) .. " " .. tostring(cast) .. " " .. tostring(shown(ctx)) .. " " .. tostring(glowing(ctx)),
        "true false true false")
    check("shield icon: in combat no aura API is called", sh.combatCalls, 0)
    check("shield icon: each change is logged once with its source",
        shieldLog(ctx), "shield: off via login / shield: on via cast / shield: off via regen")

    sh.combat = true
    ctx.fire("PLAYER_REGEN_DISABLED")
    local glowOn = glowing(ctx)
    sh.combat = false
    ctx.fire("PLAYER_REGEN_ENABLED")
    check("shield icon: the glow toggles with combat while shown", tostring(glowOn) .. " " .. tostring(glowing(ctx))
        .. " " .. tostring(shown(ctx)), "true false true")

    sh.dead = true
    tick(ctx)
    local dead = shown(ctx)
    sh.dead = false
    tick(ctx)
    check("shield icon: hidden while dead, back when alive", tostring(dead) .. " " .. tostring(shown(ctx)),
        "false true")

    ctx = start()
    sh.combat = true
    ctx.fire("PLAYER_REGEN_DISABLED")
    unitEvent(ctx, "UNIT_AURA", "player", SECRET)
    unitEvent(ctx, "UNIT_AURA", "player", SECRET)
    sh.buffs = { { name = "Water Shield", spellId = 408510, auraInstanceID = 4 } }
    sh.combat, sh.raise = false, true
    ctx.fire("PLAYER_REGEN_ENABLED")
    local raised = shown(ctx)
    sh.raise = false
    local delay = sh.after and sh.after[1]
    sh.after[2]()
    check("shield icon: a raising combat-end read retries once 0.5 s later, which hides it",
        tostring(raised) .. " " .. tostring(delay) .. " " .. tostring(shown(ctx)), "true 0.5 false")
    check("shield icon: a secret updateInfo is logged once per combat",
        select(2, shieldLog(ctx):gsub("updateInfo secret", "")), 1)

    sh.buffs, sh.after = {}, nil
    ctx = start()
    sh.combat = true
    ctx.fire("PLAYER_REGEN_DISABLED")
    unitEvent(ctx, "UNIT_AURA", "player", nil)
    unitEvent(ctx, "UNIT_AURA", "player", { addedAuras = { { name = "Lightning Shield", spellId = 325,
        auraInstanceID = 11 } } })
    unitEvent(ctx, "UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 325)
    local early = shown(ctx)
    unitEvent(ctx, "UNIT_AURA", "player", { removedAuraInstanceIDs = { 11 } })
    check("shield icon: a cast after its addedAuras keeps the learnt id; its removal shows it",
        tostring(early) .. " " .. tostring(shown(ctx)), "false true")
    check("shield icon: a nil updateInfo is not logged as secret", shieldLog(ctx):find("secret", 1, true), nil)
    unitEvent(ctx, "UNIT_AURA", "player", { addedAuras = { { name = "Lightning Shield", spellId = 325,
        auraInstanceID = 12 } } })
    unitEvent(ctx, "UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 325)
    unitEvent(ctx, "UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 325)
    unitEvent(ctx, "UNIT_AURA", "player", { removedAuraInstanceIDs = { 12 } })
    check("shield icon: the learnt id covers only its own cast; a later cast before its add clears the old id",
        shown(ctx), false)

    sh.combat = false
    sh.buffs = { { name = "Lightning Shield", spellId = 324, auraInstanceID = 5 } }
    ctx.fire("PLAYER_REGEN_ENABLED")
    sh.buffs = { { name = SECRET, spellId = SECRET, auraInstanceID = SECRET } }
    unitEvent(ctx, "UNIT_AURA", "player")
    local unreadable = shown(ctx)
    sh.combat = true
    ctx.fire("PLAYER_REGEN_DISABLED")
    sh.combat = false
    ctx.fire("PLAYER_REGEN_ENABLED")
    check("shield icon: a present but unreadable buff is no missing shield; at combat end it is retried",
        tostring(unreadable) .. " " .. tostring(shown(ctx)) .. " " .. tostring(sh.after and sh.after[1]),
        "false false 0.5")

    sh.buffs, sh.known = {}, { [408510] = true }
    ctx = start()
    local wsArt
    for _, w in ipairs(ctx.ui.widgets) do
        if w.parent == named(ctx, "TandemShieldIcon") and w.kind == "Texture" and not w.blend then
            wsArt = w
        end
    end
    check("shield icon: knowing only Water Shield shows its texture", wsArt and wsArt.texture, "wsIcon")

    local function shieldArt(c)
        for _, w in ipairs(c.ui.widgets) do
            if w.parent == named(c, "TandemShieldIcon") and w.kind == "Texture" and not w.blend then
                return w
            end
        end
    end
    sh.known = { [324] = true, [408510] = true }
    ctx = start()
    check("shield icon: knowing both shields shows Water Shield's texture", shieldArt(ctx).texture, "wsIcon")

    sh.known = { [324] = true }
    ctx = start()
    local before = shieldArt(ctx).texture
    sh.known[408510] = true
    unitEvent(ctx, "UNIT_AURA", "player")
    local stillShown = shieldArt(ctx).texture
    sh.buffs = { { name = "Lightning Shield", spellId = 324, auraInstanceID = 3 } }
    unitEvent(ctx, "UNIT_AURA", "player")
    sh.buffs = {}
    unitEvent(ctx, "UNIT_AURA", "player")
    check("shield icon: learning Water Shield while shown switches the texture on its next show",
        ("%s %s %s %s"):format(before, stillShown, tostring(shown(ctx)), shieldArt(ctx).texture),
        "lsIcon lsIcon true wsIcon")
    sh.known = { [324] = true }

    -- Charges (PLAN D5): with the id unknown, a Lightning Shield charge goes on each enemy's nature WOUND (the
    -- discharge, seen in game 0.2-1 s before the player's own WOUND); Water Shield's on each player WOUND.
    names[421] = "Chain Lightning"
    names[10391] = "Lightning Bolt"
    local function hits(c, n, action, school)
        for _ = 1, n do
            unitEvent(c, "UNIT_COMBAT", "player", action or "WOUND", "", SECRET, school or 1)
        end
    end
    local function nature(c, unit)
        unitEvent(c, "UNIT_COMBAT", unit or "target", "WOUND", "", SECRET, 8)
    end
    -- n discharges 1 s apart: the attacker's nature hit, then the player's hit 0.3 s later.
    local function discharges(c, n, unit)
        for _ = 1, n do
            c.t = c.t + 1
            nature(c, unit)
            c.t = c.t + 0.3
            hits(c, 1)
        end
    end
    local function castSpell(c, id)
        unitEvent(c, "UNIT_SPELLCAST_SUCCEEDED", "player", "guid", id)
    end
    ctx = start()
    sh.combat = true
    ctx.fire("PLAYER_REGEN_DISABLED")
    castSpell(ctx, 324)
    unitEvent(ctx, "UNIT_AURA", "player", SECRET)
    discharges(ctx, 1)
    ctx.t = ctx.t + 1
    nature(ctx, "nameplate3")
    local two = shown(ctx)
    ctx.t = ctx.t + 1
    hits(ctx, 3)
    hits(ctx, 1, "MISS")
    hits(ctx, 1, "WOUND", 4)
    unitEvent(ctx, "UNIT_COMBAT", "target", "WOUND", "", SECRET, 4)
    unitEvent(ctx, "UNIT_COMBAT", "target", "MISS", "", SECRET, 8)
    nature(ctx, "party1")
    nature(ctx, "player")
    local ignored = shown(ctx)
    discharges(ctx, 1)
    check("shield icon: in combat with the id unknown, 3 enemy nature hits show it; player hits, misses, other schools "
        .. "and units do not count", tostring(two) .. " " .. tostring(ignored) .. " " .. tostring(shown(ctx)),
        "false false true")
    check("shield icon: each charge is logged with its source", shieldLog(ctx):match("secret / (.*)$"),
        "shield: charge 2 left via discharge / shield: charge 1 left via discharge"
            .. " / shield: charge 0 left via discharge"
            .. " / shield: off via charges")
    local channel = ctx.env.TandemDebug.shield
    check("shield icon: the evidence goes to its own channel",
        tostring(channel and channel[3]:match("combat=true (.*)$")) .. " " .. tostring(channel and #channel > 5),
        "cast 324 charges 3 true")

    castSpell(ctx, 324)
    local recast = shown(ctx)
    discharges(ctx, 2)
    local partial = shown(ctx)
    discharges(ctx, 1)
    check("shield icon: a recast hides it and resets the count", tostring(recast) .. " " .. tostring(partial) .. " "
        .. tostring(shown(ctx)), "false false true")

    castSpell(ctx, 324)
    ctx.t = ctx.t + 1
    castSpell(ctx, 8042)
    nature(ctx)
    ctx.t = ctx.t + 1
    nature(ctx)
    castSpell(ctx, 8042)
    ctx.t = ctx.t + 1
    nature(ctx)
    castSpell(ctx, 17364)
    discharges(ctx, 1)
    local spells = shown(ctx)
    discharges(ctx, 1)
    check("shield icon: a nature hit at a nature spell cast, before or after its event, is no discharge; another "
        .. "cast refunds nothing", tostring(spells) .. " " .. tostring(shown(ctx)), "false true")

    castSpell(ctx, 324)
    discharges(ctx, 2)
    ctx.t = ctx.t + 1
    nature(ctx)
    castSpell(ctx, 8042)
    check("shield icon: the last charge refunded by a shock cast just after hides it again", shown(ctx), false)

    castSpell(ctx, 324)
    ctx.t = ctx.t + 1
    castSpell(ctx, 10391)
    ctx.t = ctx.t + 0.8
    nature(ctx)
    nature(ctx, "nameplate2")
    ctx.t = ctx.t + 0.7
    hits(ctx, 1)
    local flight = shown(ctx)
    castSpell(ctx, 421)
    ctx.t = ctx.t + 0.5
    nature(ctx)
    ctx.t = ctx.t + 0.3
    hits(ctx, 1)
    ctx.t = ctx.t + 2
    ctx.env.UnitIsUnit = function(a, b) return a == "nameplate2" and b == "target" end
    nature(ctx, "nameplate2")
    local targetPlate = shown(ctx)
    ctx.env.UnitIsUnit = nil
    discharges(ctx, 2)
    check("shield icon: in a bolt's flight a nature hit counts only with a player hit 0.6 s after; the target's "
        .. "nameplate is left to the target's event",
        tostring(flight) .. " " .. tostring(targetPlate) .. " " .. tostring(shown(ctx)), "false false true")

    castSpell(ctx, 408510)
    hits(ctx, 1, "WOUND", 8)
    ctx.t = ctx.t + 3
    hits(ctx, 1, "WOUND", 8)
    local wsTwo = shown(ctx)
    ctx.t = ctx.t + 5
    nature(ctx)
    local wsEnemy = shown(ctx)
    hits(ctx, 1, "WOUND", 4)
    check("shield icon: Water Shield counts any school, enemies' hits not",
        tostring(wsTwo) .. " " .. tostring(wsEnemy) .. " " .. tostring(shown(ctx)), "false false true")

    -- Water Shield takes a charge at most once in 3 s (in game hits 2 s apart cost one charge, 4 s apart two).
    ctx.t = ctx.t + 10
    castSpell(ctx, 408510)
    hits(ctx, 1)
    ctx.t = ctx.t + 2
    hits(ctx, 1)
    ctx.t = ctx.t + 2
    hits(ctx, 1)
    local wsGap = shown(ctx)
    ctx.t = ctx.t + 2
    hits(ctx, 1)
    ctx.t = ctx.t + 1
    hits(ctx, 1)
    check("shield icon: Water Shield hits within 3 s of its last charge keep the charge",
        tostring(wsGap) .. " " .. tostring(shown(ctx)), "false true")

    sh.combat = false
    sh.buffs = { { name = "Lightning Shield", spellId = 324, auraInstanceID = 5, applications = 2 } }
    ctx = start()
    sh.combat = true
    ctx.fire("PLAYER_REGEN_DISABLED")
    discharges(ctx, 1)
    local one = shown(ctx)
    discharges(ctx, 1)
    check("shield icon: the scan's applications 2 make 2 discharges suffice",
        tostring(one) .. " " .. tostring(shown(ctx)), "false true")

    sh.combat = false
    sh.buffs = { { name = "Lightning Shield", spellId = 324, auraInstanceID = 5, applications = 4 } }
    ctx = start()
    sh.combat = true
    ctx.fire("PLAYER_REGEN_DISABLED")
    discharges(ctx, 4)
    unitEvent(ctx, "UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 324)
    discharges(ctx, 3)
    local three = shown(ctx)
    discharges(ctx, 1)
    check("shield icon: maxCharges is learnt from a larger applications; a cast then takes 4 discharges",
        tostring(three) .. " " .. tostring(shown(ctx)), "false true")
    sh.combat, sh.buffs = false, {}
end

-- The range text (PLAN D1-D3): one coloured line at a fixed place under the player's character by band, nearest
-- first, from C_Item.IsItemInRange: 8149 "0 - 5" red, 10645 "5 - 20" green, 835 "20 - 30" blue, 835 false "30+" gray,
-- else hidden; no spell or nameplate read, so any class. One 0.1 s ticker, idle and hidden without a target; a target
-- change hides it until the next tick.
do
    local SECRET = setmetatable({}, { __eq = function() error("secret") end, __concat = function() error("secret") end,
        __index = function() error("secret") end })
    local s = { target = true, reads = 0, spells = 0, combat = false, requested = {}, canAttack = true, enemy = true,
        range = { [8149] = true, [10645] = true, [835] = true } }
    local function spell()
        s.spells = s.spells + 1
        return true
    end
    local env = {
        issecretvalue = function(v) return rawequal(v, SECRET) end,
        UnitExists = function(u) return u == "target" and s.target end,
        InCombatLockdown = function() return s.combat end,
        UnitCanAttack = function(a, b)
            if a == "player" and b == "target" then return s.canAttack end
        end,
        UnitIsEnemy = function(a, b)
            if a == "player" and b == "target" then return s.enemy end
        end,
        IsPlayerSpell = spell,
        IsSpellKnown = spell,
        CheckInteractDistance = spell,
        C_Spell = { IsSpellInRange = spell },
        C_NamePlate = { GetNamePlateForUnit = spell },
        C_Item = {
            IsItemInRange = function(id, unit)
                s.reads = s.reads + 1
                if unit == "target" then
                    return s.range[id]
                end
            end,
            RequestLoadItemDataByID = function(id) s.requested[#s.requested + 1] = id end,
        },
    }
    local function load(extra)
        local loadEnv = {}
        for k, v in pairs(env) do
            loadEnv[k] = v
        end
        for k, v in pairs(extra or {}) do
            loadEnv[k] = v
        end
        local ctx = loadShaman({ class = "WARRIOR", env = loadEnv })
        ctx.fire("PLAYER_LOGIN")
        ctx.widget = function()
            for _, w in ipairs(ctx.ui.widgets) do
                if w.name == "TandemRangeText" then
                    return w
                end
            end
        end
        ctx.textTickers = function()
            local out = {}
            for _, t in ipairs(ctx.tickers) do
                if t.interval == 0.1 then
                    out[#out + 1] = t
                end
            end
            return out
        end
        ctx.tickText = function()
            ctx.textTickers()[1].fn()
        end
        ctx.logged = function()
            local lines = {}
            for _, line in ipairs(ctx.env.TandemDebug and ctx.env.TandemDebug.log or {}) do
                lines[#lines + 1] = line:match("range text: (.*)$")
            end
            return table.concat(lines, " / ")
        end
        return ctx
    end
    -- "text r,g,b" of the range text, "hidden" when not shown.
    local function state(f)
        if not f or not f.shown then
            return "hidden"
        end
        local c = f.label.textColor
        return ("%s %s,%s,%s"):format(f.label.text, c[1], c[2], c[3])
    end
    local TEXT_RED, TEXT_GREEN = "0.88,0.19,0.19", "0.25,0.88,0.25"
    local TEXT_BLUE, TEXT_GRAY = "0.25,0.66,1", "0.62,0.62,0.62"

    s.target = false
    local ctx = load()
    ctx.tickText()
    check("range text: event registered, the items' data requested, one 0.1 s ticker, no frame until it first shows",
        tostring((ctx.widget())) .. " " .. tostring(ctx.frame.registered.PLAYER_TARGET_CHANGED) .. " "
        .. table.concat(s.requested, ",", #s.requested - 2) .. " " .. #ctx.textTickers(), "nil true 8149,10645,835 1")
    s.target = true
    ctx.tickText()
    local f = ctx.widget()
    local p = f.points[1]
    check("range text: 20 pt thick outline, anchored once 140 below the screen's centre",
        ("%s %s %s %s %s,%s %d"):format(f.label.font and table.concat(f.label.font, " ") or "nofont", p[1], p[3],
            tostring(p[2] == ctx.env.UIParent), p[4], p[5], #f.points),
        "Fonts\\FRIZQT__.TTF 20 THICKOUTLINE CENTER CENTER true 0,-140 1")
    ctx.fire("PLAYER_LOGIN")
    check("range text: a second login starts no second ticker", #ctx.textTickers(), 1)
    -- Login's spell reads are the craft list's (Crafts.List); the ticks below must read none.
    s.spells = 0

    for _, case in ipairs({
        { "8149 in range: red 0 - 5", { true, true, true }, "0 - 5 " .. TEXT_RED },
        { "10645 in range: green 5 - 20", { false, true, true }, "5 - 20 " .. TEXT_GREEN },
        { "10645 in range with a nil 8149 reading", { nil, true, true }, "5 - 20 " .. TEXT_GREEN },
        { "835 in range: blue 20 - 30", { false, false, true }, "20 - 30 " .. TEXT_BLUE },
        { "835 in range with nil nearer readings", { nil, nil, true }, "20 - 30 " .. TEXT_BLUE },
        { "835 out of range: gray 30+", { false, false, false }, "30+ " .. TEXT_GRAY },
        { "835 out of range with nil nearer readings", { nil, nil, false }, "30+ " .. TEXT_GRAY },
        { "nearer readings false, 835 nil: hidden", { false, false, nil }, "hidden" },
        { "only nil readings: hidden", { nil, nil, nil }, "hidden" },
        { "secret readings are nil: hidden", { SECRET, SECRET, SECRET }, "hidden" },
        { "shown again once a reading answers", { true, true, true }, "0 - 5 " .. TEXT_RED },
    }) do
        s.range[8149], s.range[10645], s.range[835] = case[2][1], case[2][2], case[2][3]
        ctx.tickText()
        check("range text: " .. case[1], state(f), case[3])
    end
    check("range text: no spell, interact distance or nameplate is read; never anchored again",
        s.spells .. " " .. #f.points, "0 1")

    s.target = false
    local reads = s.reads
    ctx.tickText()
    local hidden = state(f)
    ctx.tickText()
    check("range text: no target hides it; the ticker then reads no range", hidden .. " " .. (s.reads - reads),
        "hidden 0")
    s.target = true
    ctx.tickText()
    ctx.fire("PLAYER_TARGET_CHANGED")
    hidden = state(f)
    ctx.tickText()
    check("range text: a target change hides it at once, until the next tick reads a band",
        hidden .. " / " .. state(f), "hidden / 0 - 5 " .. TEXT_RED)

    ctx = load({ C_NamePlate = false })
    ctx.tickText()
    check("range text: shows with no nameplate API at all", state(ctx.widget()), "0 - 5 " .. TEXT_RED)

    ctx = load()
    ctx.run("debug on")
    ctx.tickText()
    s.combat = true
    s.range[8149] = false
    ctx.tickText()
    s.range[8149] = true
    ctx.tickText()
    s.combat = false
    check("range text: the first band shown in combat logged once", ctx.logged(), "first combat band=5 - 20")

    ctx = load()
    s.target = false
    local ok = pcall(function()
        ctx.fire("PLAYER_TARGET_CHANGED")
        ctx.tickText()
    end)
    check("range text: a target change without a target is quiet", tostring(ok) .. " " .. tostring((ctx.widget())),
        "true nil")
    s.target = true

    -- Hostile only (hostile-only plan D1, D2).
    ctx = load()
    ctx.run("debug on")
    ctx.tickText()
    f = ctx.widget()
    s.canAttack, s.enemy = false, false
    reads = s.reads
    ctx.tickText()
    check("range text: a friendly target hides it and reads no item range", state(f) .. " " .. (s.reads - reads),
        "hidden 0")
    s.canAttack, s.enemy = false, true
    ctx.tickText()
    check("range text: a plain false UnitCanAttack is the answer, UnitIsEnemy not asked", state(f), "hidden")
    s.canAttack, s.enemy = SECRET, true
    ctx.tickText()
    local fallback = state(f)
    s.canAttack, s.enemy = nil, false
    ctx.tickText()
    check("range text: an unreadable UnitCanAttack falls back to UnitIsEnemy", fallback .. " / " .. state(f),
        "0 - 5 " .. TEXT_RED .. " / hidden")
    s.canAttack, s.enemy = SECRET, SECRET
    s.combat = true
    reads = s.reads
    ctx.tickText()
    check("range text: both unreadable uses this target's last answer (not hostile)", state(f) .. " "
        .. (s.reads - reads), "hidden 0")
    s.canAttack, s.enemy = true, true
    ctx.tickText()
    s.canAttack, s.enemy = SECRET, SECRET
    ctx.tickText()
    check("range text: both unreadable uses this target's last answer (hostile)", state(f), "0 - 5 " .. TEXT_RED)
    s.canAttack, s.enemy = false, false
    ctx.tickText()
    ctx.fire("PLAYER_TARGET_CHANGED")
    s.canAttack, s.enemy = SECRET, SECRET
    ctx.tickText()
    s.combat = false
    check("range text: a target change forgets the answer; never read shows it", state(f), "0 - 5 " .. TEXT_RED)
    check("range text: unknown hostility in combat logged once", select(2, ctx.logged():gsub("hostile unknown", "")), 1)
    s.canAttack, s.enemy = true, true

    ctx = load({ UnitCanAttack = false })
    s.enemy = false
    ctx.tickText()
    hidden = state(ctx.widget())
    s.enemy = true
    ctx.tickText()
    check("range text: without UnitCanAttack, UnitIsEnemy decides", hidden .. " / " .. state(ctx.widget()),
        "hidden / 0 - 5 " .. TEXT_RED)
end

-- Killers (D1, D2): at PLAYER_DEAD each hostile player seen targeting the player within the last 10 s is saved once
-- with time and zone; mobs, friendly players and older sightings are not; secrets and unknown events never raise.
do
    local units, targets
    local env = {
        UnitExists = function(u) return units[u] ~= nil end,
        UnitName = function(u)
            if u == "player" then return "Thrall" end
            return units[u] and units[u].name, units[u] and units[u].realm
        end,
        UnitFullName = function(u) return units[u] and units[u].name, units[u] and units[u].full end,
        GetRealmName = function() return "Realm" end,
        UnitIsPlayer = function(u) return units[u] and units[u].player end,
        UnitCanAttack = function(_, u) return units[u] and units[u].attack end,
        UnitIsUnit = function(a, b) return b == "player" and targets[a] == true end,
        UnitClass = function(u)
            if u == "player" then return "Warrior", "WARRIOR" end
            return units[u] and "Class", units[u] and units[u].class
        end,
        UnitLevel = function(u) return units[u] and units[u].level end,
        InCombatLockdown = function() return true end,
        GetRealZoneText = function() return "Hillsbrad Foothills" end,
        time = function() return 5000 end,
    }
    local function fresh()
        units, targets = {}, {}
        local ctx = loadShaman({ class = "WARRIOR", env = env })
        ctx.run("debug on")
        ctx.fire("PLAYER_LOGIN")
        return ctx
    end
    local function saved(ctx)
        local all = ctx.env.TandemDB.killers
        local mine = all and all["Thrall"] or {}
        local out = {}
        for fullName, k in pairs(mine) do
            out[#out + 1] = ("%s %s %s %s %d %s"):format(fullName, tostring(k.class), tostring(k.level),
                tostring(k.zone), k.count, tostring(k.last))
        end
        table.sort(out)
        return table.concat(out, " | ")
    end
    local function logged(ctx)
        local out = {}
        for _, line in ipairs(ctx.env.TandemDebug.log or {}) do
            out[#out + 1] = line:match("(killers: .*)$")
        end
        table.sort(out)
        return table.concat(out, " / ")
    end

    local ctx = fresh()
    ctx.fire("PLAYER_DEAD")
    check("killers: a first death with nobody seen records nothing", tostring(ctx.env.TandemDB.killers
        and ctx.env.TandemDB.killers["Thrall"]) .. " " .. logged(ctx), "nil ")
    units.target = { name = "Gank", realm = "Far", player = true, attack = true, class = "ROGUE", level = 60 }
    units.nameplate2 = { name = "Stab", full = "Near", player = true, attack = true, class = "MAGE", level = -1 }
    units.nameplate5 = { name = "Boar", player = false, attack = true, class = "WARRIOR", level = 12 }
    units.focus = { name = "Pal", player = true, attack = false, class = "PALADIN", level = 50 }
    units.mouseover = { name = "Home", player = true, attack = true, class = "HUNTER", level = 40 }
    targets = { targettarget = true, nameplate2target = true, nameplate5target = true, focustarget = true,
        mouseovertarget = true }
    ctx.fire("PLAYER_TARGET_CHANGED")
    ctx.fire("NAME_PLATE_UNIT_ADDED", "nameplate2")
    ctx.fire("NAME_PLATE_UNIT_ADDED", "nameplate5")
    ctx.fire("PLAYER_FOCUS_CHANGED")
    ctx.fire("UPDATE_MOUSEOVER_UNIT")
    check("killers: nothing saved before death", saved(ctx), "")
    ctx.t = ctx.t + 9
    ctx.fire("PLAYER_DEAD")
    check("killers: hostile players seen targeting you at death saved once, with time and zone; not a mob nor a "
        .. "friendly player", saved(ctx), "Gank-Far ROGUE 60 Hillsbrad Foothills 1 5000 | "
        .. "Home-Realm HUNTER 40 Hillsbrad Foothills 1 5000 | Stab-Near MAGE nil Hillsbrad Foothills 1 5000")
    check("killers: each recorded name logged", logged(ctx), "killers: recorded Gank-Far / killers: recorded "
        .. "Home-Realm / killers: recorded Stab-Near")
    units = {}
    ctx.fire("PLAYER_DEAD")
    check("killers: seen is emptied at death; a death with nobody seen records nothing",
        saved(ctx):match("1 5000 | Home") ~= nil and not saved(ctx):match(" 2 "), true)

    ctx = fresh()
    units.target = { name = "Gank", realm = "Far", player = true, attack = true, class = "ROGUE", level = 60 }
    targets.targettarget = true
    ctx.fire("PLAYER_TARGET_CHANGED")
    units.target, targets.targettarget = nil, nil
    ctx.t = ctx.t + 11
    ctx.fire("PLAYER_DEAD")
    check("killers: an attacker seen over 10 s before death is not saved", saved(ctx), "")

    ctx = fresh()
    units.nameplate7 = { name = "Lurk", realm = "Far", player = true, attack = true, class = "ROGUE", level = 30 }
    units.target = { name = "Idle", realm = "Far", player = true, attack = true, class = "MAGE", level = 30 }
    targets.nameplate7target = true
    ctx.fire("UNIT_COMBAT", "target", "WOUND", "", 1, 1)
    units.nameplate8 = units.nameplate7
    units.nameplate7, targets.nameplate8target = nil, true
    ctx.fire("UNIT_COMBAT", "player", "WOUND", "", 1, 1)
    units.nameplate8 = nil
    ctx.t = ctx.t + 5
    ctx.fire("UNIT_TARGET", "party1")
    ctx.fire("PLAYER_DEAD")
    check("killers: UNIT_COMBAT on the player scans every unit; one not targeting you is not saved", saved(ctx),
        "Lurk-Far ROGUE 30 Hillsbrad Foothills 1 5000")

    ctx = fresh()
    units.nameplate1 = { name = "Late", realm = "Far", player = true, attack = true, class = "ROGUE", level = 30 }
    targets.nameplate1target = true
    ctx.fire("PLAYER_DEAD")
    check("killers: the last scan at death finds an attacker no event showed", saved(ctx),
        "Late-Far ROGUE 30 Hillsbrad Foothills 1 5000")

    ctx = fresh()
    ctx.env.GetRealmName = function() return "" end
    units.mouseover = { name = "Home", player = true, attack = true, class = "HUNTER", level = 40 }
    targets = { mouseovertarget = true }
    ctx.fire("UPDATE_MOUSEOVER_UNIT")
    ctx.fire("UPDATE_MOUSEOVER_UNIT")
    ctx.fire("PLAYER_DEAD")
    check("killers: an enemy with no readable realm is not saved and logged once per name", saved(ctx) .. " / "
        .. logged(ctx), " / killers: no realm for Home")

    local SECRET = setmetatable({}, { __eq = function() error("secret") end, __concat = function() error("secret") end,
        __index = function() error("secret") end, __lt = function() error("secret") end,
        __le = function() error("secret") end })
    units, targets = {}, {}
    local reads = {}
    ctx = loadShaman({ class = "WARRIOR", env = {
        issecretvalue = function(v) return v == SECRET end,
        UnitExists = function(u) return u == "nameplate9" and SECRET or true end,
        UnitName = function(u)
            if u == "player" then return "Thrall" end
            reads[u] = true
            return SECRET, nil
        end,
        GetRealmName = function() return "Realm" end,
        UnitFullName = function() error("blocked") end,
        UnitIsPlayer = function() return true end,
        UnitCanAttack = function() return true end,
        UnitIsUnit = function() return SECRET end,
        UnitClass = function(u)
            if u == "player" then return "Warrior", "WARRIOR" end
            return SECRET, SECRET
        end,
        UnitLevel = function() return SECRET end,
        GetRealZoneText = function() return SECRET end,
        time = function() return 5000 end,
    } })
    ctx.fire("PLAYER_LOGIN")
    local ok, err = pcall(function()
        ctx.fire("UNIT_TARGET", SECRET)
        ctx.fire("NAME_PLATE_UNIT_ADDED", "nameplate1")
        ctx.fire("UNIT_COMBAT", SECRET, "WOUND")
        ctx.fire("UNIT_COMBAT", "player", SECRET)
        ctx.fire("PLAYER_DEAD")
    end)
    check("killers: secret and raising unit reads never raise and record nothing", tostring(ok) .. tostring(err)
        .. saved(ctx), "truenil")
    check("killers: the secret test reaches the unit reads; a secret UnitExists skips the unit",
        tostring(reads.nameplate1) .. " " .. tostring(reads.nameplate9), "true nil")

    units, targets = {}, {}
    ctx = loadShaman({ class = "WARRIOR", env = env })
    ctx.frame.RegisterEvent = function() error("unknown event") end
    units.target = { name = "Gank", realm = "Far", player = true, attack = true, class = "ROGUE", level = 60 }
    targets.targettarget = true
    ok = pcall(function()
        ctx.fire("PLAYER_LOGIN")
        ctx.fire("PLAYER_TARGET_CHANGED")
        ctx.fire("PLAYER_DEAD")
    end)
    check("killers: unknown events are skipped without raising", tostring(ok) .. saved(ctx), "true")
end

-- Killers nearby alert (D4): a saved killer seen on a nameplate, target, mouseover or focus is announced on Tandem's
-- own frame, in chat and with the raid warning sound, in combat too, at most once a minute per name; unknown players,
-- mobs and friendly players never are, and Blizzard's raid warning is never used.
do
    local units, sounds, raid
    local env = {
        UnitExists = function(u) return units[u] ~= nil end,
        UnitName = function(u)
            if u == "player" then return "Thrall" end
            return units[u] and units[u].name, units[u] and units[u].realm
        end,
        GetRealmName = function() return "Realm" end,
        UnitIsPlayer = function(u) return units[u] and units[u].player end,
        UnitCanAttack = function(_, u) return units[u] and units[u].attack end,
        UnitIsUnit = function() return false end,
        UnitClass = function(u)
            if u == "player" then return "Warrior", "WARRIOR" end
            return "Class", "ROGUE"
        end,
        UnitLevel = function() return 60 end,
        InCombatLockdown = function() return true end,
        PlaySound = function(id) sounds[#sounds + 1] = id end,
        SOUNDKIT = { RAID_WARNING = 8959 },
        RaidNotice_AddMessage = function() raid = true end,
        RaidWarningFrame = { AddMessage = function() raid = true end },
        time = function() return 5000 end,
    }
    local function fresh(extra)
        units, sounds, raid = {}, {}, false
        local e = {}
        for k, v in pairs(env) do e[k] = v end
        for k, v in pairs(extra or {}) do e[k] = v end
        local ctx = loadShaman({ class = "WARRIOR", env = e })
        ctx.fire("PLAYER_LOGIN")
        local Store = ctx.addon.Store
        Store.AddKiller("Thrall", { name = "Gank", realm = "Far", when = 1 })
        Store.AddKiller("Thrall", { name = "Gank", realm = "Far", when = 2 })
        Store.AddKiller("Thrall", { name = "Boar", realm = "Far", when = 3 })
        Store.AddKiller("Thrall", { name = "Pal", realm = "Far", when = 4 })
        function ctx.banner()
            for _, w in ipairs(ctx.ui.widgets) do
                if w.name == "TandemKillerAlert" then return w end
            end
        end
        return ctx
    end
    local GANK = { name = "Gank", realm = "Far", player = true, attack = true }
    local LINE = "Gank-Far is nearby (seen at your death 2 times)"

    local ctx = fresh()
    units.nameplate3 = GANK
    local from = #ctx.printed
    ctx.fire("NAME_PLATE_UNIT_ADDED", "nameplate3")
    local b = ctx.banner()
    local p = b and b.points[1] or {}
    check("killer alert: a saved killer on a nameplate shows Tandem's frame at the top centre, in combat",
        tostring(b and b.shown) .. " " .. tostring(p[1]) .. " " .. tostring(b and b.parent == ctx.env.UIParent)
        .. " " .. tostring(b and b.text.text), "true TOP true " .. LINE)
    check("killer alert: red text", table.concat(b and b.text.textColor or {}, ","), "1,0.1,0.1")
    check("killer alert: one chat line and the raid warning sound, never Blizzard's raid warning",
        table.concat(linesSince(ctx.printed, from), " / ") .. " " .. table.concat(sounds, ",") .. " " .. tostring(raid),
        LINE .. " 8959 false")
    ctx.t = ctx.t + 4.9
    b.scripts.OnUpdate(b)
    local still = b.shown
    ctx.t = ctx.t + 0.1
    b.scripts.OnUpdate(b)
    check("killer alert: the frame hides after 5 s", tostring(still) .. " " .. tostring(b.shown), "true false")

    units.target, units.mouseover, units.focus = GANK, GANK, GANK
    ctx.fire("PLAYER_TARGET_CHANGED")
    ctx.fire("UPDATE_MOUSEOVER_UNIT")
    ctx.fire("NAME_PLATE_UNIT_ADDED", "nameplate3")
    ctx.t = ctx.t + 54.9
    ctx.fire("PLAYER_FOCUS_CHANGED")
    check("killer alert: at most once per 60 s per name", #sounds .. " " .. tostring(b.shown), "1 false")
    ctx.t = ctx.t + 0.1
    ctx.fire("UPDATE_MOUSEOVER_UNIT")
    check("killer alert: again after the cooldown", #sounds .. " " .. tostring(b.shown), "2 true")

    for _, event in ipairs({ "PLAYER_TARGET_CHANGED", "UPDATE_MOUSEOVER_UNIT", "PLAYER_FOCUS_CHANGED" }) do
        ctx = fresh()
        units.target, units.mouseover, units.focus = GANK, GANK, GANK
        ctx.fire(event)
        check("killer alert: " .. event .. " alerts", #sounds, 1)
    end

    ctx = fresh()
    units.target = GANK
    ctx.fire("UNIT_TARGET", "target")
    ctx.fire("NAME_PLATE_UNIT_ADDED", "target")
    units.nameplate1 = { name = "Who", realm = "Far", player = true, attack = true }
    units.nameplate2 = { name = "Boar", realm = "Far", player = false, attack = true }
    units.nameplate4 = { name = "Pal", realm = "Far", player = true, attack = false }
    units.nameplate5 = { name = "Gank", realm = "Near", player = true, attack = true }
    from = #ctx.printed
    for i = 1, 5 do
        ctx.fire("NAME_PLATE_UNIT_ADDED", "nameplate" .. i)
    end
    check("killer alert: unknown players, mobs, friendly players and other events never alert",
        #sounds .. " " .. #linesSince(ctx.printed, from) .. " " .. tostring((ctx.banner())), "0 0 nil")

    local SECRET = setmetatable({}, { __eq = function() error("secret") end, __concat = function() error("secret") end,
        __index = function() error("secret") end, __lt = function() error("secret") end,
        __le = function() error("secret") end })
    ctx = fresh({
        issecretvalue = function(v) return v == SECRET end,
        UnitFullName = function() error("blocked") end,
        UnitIsUnit = function() return SECRET end,
        UnitClass = function(u)
            if u == "player" then return "Warrior", "WARRIOR" end
            return SECRET, SECRET
        end,
        UnitLevel = function() return SECRET end,
    })
    units.target = { name = "Gank", player = true, attack = true }
    units.nameplate6 = GANK
    local ok, err = pcall(function()
        ctx.fire("PLAYER_TARGET_CHANGED")
        ctx.fire("NAME_PLATE_UNIT_ADDED", "nameplate6")
    end)
    check("killer alert: secret reads never raise; the readable name still alerts", tostring(ok) .. tostring(err)
        .. " " .. #sounds, "truenil 1")
    ctx = fresh({ UnitName = function(u)
        if u == "player" then return "Thrall" end
        return SECRET, "Far"
    end, issecretvalue = function(v) return v == SECRET end })
    units.nameplate6 = GANK
    ok, err = pcall(ctx.fire, "NAME_PLATE_UNIT_ADDED", "nameplate6")
    check("killer alert: a secret name never raises nor alerts", tostring(ok) .. tostring(err) .. " " .. #sounds,
        "truenil 0")
end

-- The five-second rule icon (five-second rule D1-D5): after a mana-costing player cast, a 28 px icon right of the proc
-- icon under the player frame shows the spell's texture, a 5 s swipe and the whole seconds left, restarts on a recast
-- and hides after 5 s. Costs come from C_Spell.GetSpellPowerCost, remembered per id from plain reads and learnt out
-- of combat from the action bars; a free, unread or secret-only spell or a non-mana class shows nothing.
do
    local FSECRET = setmetatable({}, { __eq = function() error("secret") end,
        __concat = function() error("secret") end, __index = function() error("secret") end,
        __len = function() error("secret") end, __lt = function() error("secret") end })
    local MANA_COST = { { type = 0, cost = 30, costPercent = 0 } }
    local f = { combat = false, powerType = 0, reads = 0,
        bar = { [1] = { "spell", 403 }, [2] = { "spell", 2 }, [3] = { "macro", 403 }, [180] = { "spell", 8042 } },
        costs = { [403] = MANA_COST, [2] = {}, [8042] = { { type = 0, cost = 0, costPercent = 4 } },
            [6] = { { type = 1, cost = 10 } } },
        textures = { [403] = "boltIcon", [8042] = "shockIcon", [2] = "freeIcon" } }
    local fsEnv = {
        PlayerFrame = { name = "PlayerFrame" },
        issecretvalue = function(v) return rawequal(v, FSECRET) end,
        InCombatLockdown = function() return f.combat end,
        UnitPowerType = function(unit) if unit == "player" then return f.powerType, "MANA" end end,
        GetActionInfo = function(slot)
            f.reads = f.reads + 1
            local a = f.bar[slot]
            if a then return a[1], a[2] end
        end,
        C_Spell = {
            GetSpellPowerCost = function(id)
                if f.costs[id] == "raise" then error("blocked") end
                return f.costs[id]
            end,
            GetSpellTexture = function(id) return f.textures[id] end,
        },
    }
    local function named(ctx, name)
        for _, w in ipairs(ctx.ui.widgets) do
            if w.name == name then
                return w
            end
        end
        return nil
    end
    local function cast(ctx, id, unit)
        local w = named(ctx, "TandemFiveSecondEvents")
        w.scripts.OnEvent(w, "UNIT_SPELLCAST_SUCCEEDED", unit or "player", "guid", id)
    end
    local function own(ctx, event, slot)
        local w = named(ctx, "TandemFiveSecondEvents")
        w.scripts.OnEvent(w, event, slot)
    end
    local function envWith(extra)
        local env = {}
        for k, v in pairs(fsEnv) do
            env[k] = v
        end
        for k, v in pairs(extra) do
            env[k] = v
        end
        return env
    end
    local function shown(ctx)
        local w = named(ctx, "TandemFiveSecondIcon")
        return w ~= nil and w.shown
    end
    local function cooldownOf(icon)
        for _, w in ipairs(icon.ui.widgets) do
            if w.kind == "Cooldown" and w.parent == icon then
                return w
            end
        end
    end
    local function state(ctx)
        local icon = named(ctx, "TandemFiveSecondIcon")
        local cd = cooldownOf(icon)
        return tostring(icon.shown) .. " " .. tostring(icon.art.texture) .. " " .. tostring(cd.cooldownStart) .. "/"
            .. tostring(cd.cooldownDuration) .. " " .. tostring(icon.count.text)
    end

    local ctx = loadShaman({ class = "PRIEST", env = fsEnv })
    ctx.fire("PLAYER_LOGIN")
    check("five second: login makes its event frame and no icon",
        tostring(named(ctx, "TandemFiveSecondEvents") ~= nil) .. " " .. tostring(named(ctx, "TandemFiveSecondIcon")),
        "true nil")
    local tickers = #ctx.tickers
    cast(ctx, 403)
    local icon = named(ctx, "TandemFiveSecondIcon")
    local p = icon.points[#icon.points]
    check("five second: placed once in the hint row, alone at UIParent's centre (0, -84), MEDIUM, not clickable",
        #icon.points .. " " .. p[1] .. " " .. tostring(p[2] == ctx.env.UIParent) .. " " .. p[3] .. " " .. p[4] .. " "
        .. p[5] .. " " .. icon.width .. "x" .. icon.height .. " " .. icon.strata .. " " .. tostring(icon.mouse) .. " "
        .. tostring(icon.parent == ctx.env.UIParent), "1 CENTER true CENTER 0 -84 36x36 MEDIUM false true")
    local cd = cooldownOf(icon)
    check("five second: a mana cast shows its texture, a 5 s swipe from now and 5 seconds left", state(ctx)
        .. " " .. cd.template .. " " .. (#ctx.tickers - tickers) .. " " .. ctx.tickers[#ctx.tickers].interval,
        "true boltIcon 100/5 5 CooldownFrameTemplate 1 0.1")
    local ticker = ctx.tickers[#ctx.tickers]
    ctx.t = 101.5
    ticker.fn()
    check("five second: the ticker counts the whole seconds left", icon.count.text, "4")

    ctx.t = 103
    cast(ctx, 8042)
    check("five second: a recast restarts it with the new spell's texture, on the same ticker",
        state(ctx) .. " " .. (#ctx.tickers - tickers) .. " " .. tostring(ticker.cancelled),
        "true shockIcon 103/5 5 1 nil")
    ctx.t = 107.9
    ticker.fn()
    check("five second: one second left near the end", icon.count.text, "1")
    ctx.t = 108
    ticker.fn()
    check("five second: hidden after 5 s and the ticker stopped",
        tostring(icon.shown) .. " " .. tostring(ticker.cancelled), "false true")

    cast(ctx, 2)
    f.costs[7] = { { type = 1, cost = 10 } }
    cast(ctx, 7)
    check("five second: a free spell and a non-mana cost show nothing", shown(ctx), false)
    cast(ctx, 999)
    f.costs[998] = "raise"
    cast(ctx, 998)
    check("five second: an uncached spell, raising or missing, shows nothing", shown(ctx), false)
    cast(ctx, 403, "party1")
    cast(ctx, FSECRET)
    check("five second: another unit's cast or a secret id shows nothing", shown(ctx), false)

    f.combat = true
    f.costs[403] = FSECRET
    cast(ctx, 403)
    check("five second: a secret cost falls back to the cache", shown(ctx), true)
    ctx.t = 113
    ctx.tickers[#ctx.tickers].fn()
    f.costs[403] = { { type = 0, cost = FSECRET, costPercent = 0 } }
    f.costs[2] = FSECRET
    cast(ctx, 2)
    check("five second: a secret cost for a spell cached free shows nothing", shown(ctx), false)
    cast(ctx, 403)
    check("five second: a secret field also falls back to the cache, never raising", shown(ctx), true)
    ctx.t = 118
    ctx.tickers[#ctx.tickers].fn()

    f.powerType = 1
    f.costs[403] = MANA_COST
    cast(ctx, 403)
    check("five second: a non-mana power type at the cast shows nothing", shown(ctx), false)
    f.powerType = 0

    f.bar[4] = { "spell", 5000 }
    f.costs[5000] = MANA_COST
    f.textures[5000] = "newIcon"
    own(ctx, "ACTIONBAR_SLOT_CHANGED")
    f.costs[5000], f.textures[5000] = FSECRET, nil
    cast(ctx, 5000)
    check("five second: no warm-up in combat", shown(ctx), false)
    f.combat = false
    f.costs[5000], f.textures[5000] = MANA_COST, "newIcon"
    own(ctx, "PLAYER_REGEN_ENABLED")
    f.combat = true
    f.costs[5000], f.textures[5000] = FSECRET, nil
    cast(ctx, 5000)
    check("five second: combat end learns the bars; a secret read then uses the cached cost and texture",
        tostring(shown(ctx)) .. " " .. icon.art.texture, "true newIcon")
    f.combat = false

    ctx = loadShaman({ class = "PRIEST", env = fsEnv })
    f.costs[5001], f.textures[5001] = {}, nil
    f.bar[5] = { "spell", 5001 }
    ctx.fire("PLAYER_LOGIN")
    f.costs[5001] = MANA_COST
    own(ctx, "SPELLS_CHANGED")
    f.costs[5001] = nil
    cast(ctx, 5001)
    check("five second: a later plain read corrects the first; no texture falls back to the question mark",
        tostring(shown(ctx)) .. " " .. named(ctx, "TandemFiveSecondIcon").art.texture,
        "true Interface\\Icons\\INV_Misc_QuestionMark")

    f.bar[6], f.costs[5002], f.textures[5002] = { "spell", 5002 }, MANA_COST, "slotIcon"
    f.reads = 0
    own(ctx, "ACTIONBAR_SLOT_CHANGED", 6)
    local slotReads = f.reads
    f.costs[5002], f.textures[5002] = nil, nil
    cast(ctx, 5002)
    f.reads = 0
    own(ctx, "ACTIONBAR_SLOT_CHANGED")
    local noSlotReads = f.reads
    f.reads = 0
    own(ctx, "ACTIONBAR_SLOT_CHANGED", 0)
    check("five second: a slot change learns that slot only; without a slot or with slot 0 it scans every slot",
        slotReads .. " " .. tostring(shown(ctx)) .. " " .. named(ctx, "TandemFiveSecondIcon").art.texture .. " "
        .. noSlotReads .. " " .. f.reads, "1 true slotIcon 180 180")

    for _, timer in ipairs({ false, { NewTicker = function() error("blocked") end } }) do
        ctx = loadShaman({ class = "PRIEST", env = envWith({ C_Timer = timer }) })
        ctx.fire("PLAYER_LOGIN")
        cast(ctx, 403)
        check("five second: without a ticker the icon never shows (" .. type(timer) .. ")", shown(ctx), false)
    end

    local ok = pcall(function()
        ctx = loadShaman({ class = "PRIEST", env = { C_Spell = false, GetActionInfo = false, UnitPowerType = false } })
        ctx.fire("PLAYER_LOGIN")
        cast(ctx, 403)
    end)
    check("five second: missing functions never raise and show nothing", tostring(ok) .. " " .. tostring(shown(ctx)),
        "true false")

    local env = {}
    for k, v in pairs(fsEnv) do
        env[k] = v
    end
    env.PlayerFrame = nil
    ctx = loadShaman({ class = "PRIEST", env = env })
    ctx.fire("PLAYER_LOGIN")
    cast(ctx, 403)
    icon = named(ctx, "TandemFiveSecondIcon")
    p = icon.points[#icon.points]
    check("five second: without a player frame the icon still shows in the hint row (0, -84)",
        ("%s %s %s %s %g %g"):format(tostring(icon.shown), p[1], p[2].name, p[3], p[4], p[5]),
        "true CENTER UIParent CENTER 0 -84")
end

-- Weapon enchant procs: an icon in the centre column with the main-hand enchant's procs per hit, counted from
-- Swing's decided target events while auto attack is on, saved per character, reset by a right-click.
-- ctx.totem is GetTotemInfo(4)'s returns { haveTotem, name } (nil: it returns nothing; "raise": it raises);
-- opts.env adds to the client, opts.db is the saved TandemDB. The weapon speed is 3.0 s. ctx.fire hands each event to
-- Tandem's frame and then to Swing.OnEvent (Swing's own frame); ctx.tandem fires Tandem's frame alone. ctx.flush()
-- has Swing decide its queued events (ctx.saved() does it first); ctx.anchor() restarts Swing's fight alone, so the
-- next swing anchors the main hand again.
local function loadProcs(opts)
    opts = opts or {}
    local ctx
    local env = {
        PlayerFrame = { name = "PlayerFrame" },
        UnitName = function() return "Thrall" end,
        GetRealmName = function() return "Realm" end,
        C_Spell = { GetSpellName = function(id)
            return ({ [8024] = "Flametongue Weapon", [8232] = "Windfury Weapon", [8050] = "Flame Shock",
                [17364] = "Stormstrike", [8512] = "Windfury Totem" })[id]
        end },
        UnitAttackSpeed = function(unit)
            if unit == "player" then
                return 3.0
            end
        end,
        GetTotemInfo = function(slot)
            local t = ctx.totem
            if t == "raise" then
                error("blocked")
            end
            if t and slot == 4 then
                return t[1], t[2], 0, 120, "totemIcon"
            end
        end,
    }
    for k, v in pairs(opts.env or {}) do
        env[k] = v or nil
    end
    ctx = loadShaman({ class = opts.class, locale = opts.locale, db = opts.db, env = env })
    ctx.weapon = { true, 1800000, 0, 3, false, 0, 0, 0, n = 8 }
    ctx.tandem = ctx.fire
    function ctx.fire(event, ...)
        ctx.tandem(event, ...)
        ctx.addon.Swing.OnEvent(event, ...)
    end
    function ctx.flush()
        ctx.addon.Swing.Flush()
    end
    function ctx.anchor()
        ctx.addon.Swing.OnEvent("PLAYER_LEAVE_COMBAT")
        ctx.addon.Swing.OnEvent("PLAYER_ENTER_COMBAT")
    end
    function ctx.icon()
        for _, w in ipairs(ctx.ui.widgets) do
            if w.kind == "Button" and w.rate then
                return w
            end
        end
    end
    function ctx.hit(unit, action, school)
        ctx.fire("UNIT_COMBAT", unit or "target", action or "WOUND", "", 25, school or 1)
    end
    function ctx.saved()
        ctx.flush()
        local procs = ctx.env.TandemDB.procs
        local c = procs and procs["Thrall"]
        local out = {}
        for _, f in ipairs({ "windfury", "windfury_totem", "flametongue", "frostbrand" }) do
            if c and c[f] then
                out[#out + 1] = f .. "=" .. c[f].procs .. "/" .. c[f].hits
            end
        end
        return table.concat(out, " ")
    end
    return ctx
end

do
    local ctx = loadProcs({ class = "WARRIOR" })
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    check("procs: another class gets no icon", tostring((ctx.icon())), "nil")

    ctx = loadProcs()
    ctx.fire("PLAYER_LOGIN")
    local icon = ctx.icon()
    check("procs: hidden while the layout is off", icon.shown, false)
    ctx.run("layout on")
    local p = icon.points[#icon.points]
    check("procs: shown alone in the hint row at (0, -84), 36 px, with the enchant's icon, no rate yet",
        tostring(icon.shown) .. " " .. p[1] .. " " .. p[2].name .. " " .. p[3] .. " "
        .. p[4] .. " " .. p[5] .. " " .. icon.icon.texture .. " " .. icon.rate.text .. " " .. icon.width,
        "true CENTER UIParent CENTER 0 -84 Interface\\Icons\\Spell_Fire_FlameTounge - 36")
    ctx.hit()
    ctx.hit(nil, "WOUND", 4)
    check("procs: nothing counted before auto attack starts", ctx.saved(), "")
    ctx.fire("PLAYER_ENTER_COMBAT")
    ctx.hit()
    ctx.t = 100.1
    ctx.hit(nil, "WOUND", 4)
    ctx.hit("party1")
    ctx.hit("player")
    ctx.t = 103
    ctx.hit(nil, "MISS")
    ctx.hit(nil, "WOUND", 16)
    check("procs: a physical hit and a fire hit on the target; misses, frost and other units not counted",
        ctx.saved() .. " " .. icon.rate.text, "flametongue=1/1 100%")
    ctx.t = 105
    ctx.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "Cast-1", 17364)
    ctx.hit()
    ctx.hit(nil, "WOUND", 4)
    check("procs: a cast's own damage is not counted", ctx.saved(), "flametongue=1/1")
    ctx.t = 106
    ctx.hit()
    ctx.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "Cast-2", 8050)
    ctx.t = 109
    ctx.hit()
    ctx.t = 109.1
    ctx.hit(nil, "WOUND", 4)
    check("procs: Flame Shock's damage over time is not counted", ctx.saved() .. " " .. icon.rate.text,
        "flametongue=1/3 33%")
    ctx.fire("PLAYER_LEAVE_COMBAT")
    ctx.t = 119
    ctx.fire("PLAYER_ENTER_COMBAT")
    ctx.hit()
    ctx.t = 119.1
    ctx.hit(nil, "WOUND", 4)
    check("procs: fire after Flame Shock ends counts again", ctx.saved(), "flametongue=2/4")
    icon.scripts.OnEnter(icon)
    check("procs: tooltip names the enchant and its counts", ctx.tip.title .. " / " .. texts(ctx.tip),
        "Flametongue Weapon / Procs 2 / hits 4 (50%) / Miss 1 / dodge 0 / parry 0 / block 0"
        .. " / Counted from your own melee swings on your target, told by their timing; another attacker swinging"
        .. " in step with you can still slip in / Right-click to start counting again")
    check("procs: the outcome line is white", colour(ctx.tip.lines[2]), "1,1,1")
    icon.scripts.OnLeave(icon)
    ctx.fire("PLAYER_LEAVE_COMBAT")
    ctx.hit()
    check("procs: nothing counted after auto attack stops", ctx.saved(), "flametongue=2/4")

    -- Saved across a reload: a fresh load reads the counts back.
    local db = ctx.env.TandemDB
    local again = loadShaman({ db = db, env = { PlayerFrame = {}, UnitName = function() return "Thrall" end,
        GetRealmName = function() return "Realm" end } })
    check("procs: saved per character and enchant", again.addon.Procs.Count("flametongue").procs .. "/"
        .. again.addon.Procs.Count("flametongue").hits, "2/4")

    icon.scripts.OnClick(icon, "LeftButton")
    check("procs: a left-click keeps the counts", ctx.saved(), "flametongue=2/4")
    icon.scripts.OnClick(icon, "RightButton")
    check("procs: a right-click starts counting again", ctx.saved() .. "|" .. icon.rate.text, "|-")

    -- Windfury: a physical swing 0.25 to 0.48 s after the player's own is its extra attack, a proc and not a hit.
    ctx.weapon = { true, 1800000, 0, 283, false, 0, 0, 0, n = 8 }
    ctx.fire("UNIT_INVENTORY_CHANGED", "player")
    check("procs: the icon follows the main hand's enchant", icon.icon.texture,
        "Interface\\Icons\\Spell_Nature_Cyclone")
    ctx.t = 200
    ctx.fire("PLAYER_ENTER_COMBAT")
    ctx.hit()
    ctx.t = 200.35
    ctx.hit()
    ctx.t = 203
    ctx.hit(nil, "DODGE")
    ctx.t = 206
    ctx.hit()
    check("procs: windfury counts the extra attack", ctx.saved() .. " " .. icon.rate.text, "windfury=1/2 50%")

    ctx.weapon = { false, 0, 0, 0, false, 0, 0, 0, n = 8 }
    ctx.fire("PLAYER_EQUIPMENT_CHANGED", 16, false)
    check("procs: hidden without a proc enchant", icon.shown, false)
    ctx.run("layout off")
    ctx.weapon = { true, 1800000, 0, 3, false, 0, 0, 0, n = 8 }
    ctx.fire("UNIT_INVENTORY_CHANGED", "player")
    check("procs: hidden while the layout is off, even with an enchant", icon.shown, false)

    ctx = loadProcs({ locale = "zhTW" })
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    ctx.icon().scripts.OnEnter(ctx.icon())
    check("zhTW procs tooltip", texts(ctx.tip),
        "觸發 0 / 命中 0（-） / 未命中 0 / 閃躲 0 / 招架 0 / 格擋 0 / 依揮擊時機辨認你自己對目標的近戰揮擊來計算；與你同步揮擊的"
        .. "其他攻擊者仍可能混入 / 右鍵重新計算")
end

-- Trinket procs: a second icon with the worn trinkets' unexplained spell damage per landed melee hit, by school, saved
-- per character and trinket set; shown once the set has a proc.
do
    local trinkets = { [13] = 2222, [14] = 1111 }
    local ctx = loadProcs({ env = {
        GetInventoryItemID = function(unit, slot) return unit == "player" and trinkets[slot] or nil end,
        C_Item = { GetItemNameByID = function(id) return ({ [1111] = "Ember Charm", [2222] = "Storm Idol" })[id] end },
    } })
    ctx.weapon = { false, 0, 0, 0, false, 0, 0, 0, n = 8 }
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    local weapon, trinket
    for _, w in ipairs(ctx.ui.widgets) do
        if w.kind == "Button" and w.rate then
            if weapon then
                trinket = trinket or w
            else
                weapon = w
            end
        end
    end
    local function saved()
        ctx.flush()
        local all = ctx.env.TandemDB.trinketProcs
        local c = all and all["Thrall"] and all["Thrall"]["1111+2222"]
        if not c then
            return ""
        end
        local schools = {}
        for school, n in pairs(c.schools) do
            schools[#schools + 1] = school .. "=" .. n
        end
        table.sort(schools)
        return c.hits .. " " .. table.concat(schools, ",")
    end
    check("trinket procs: hidden before the set has a proc", tostring(trinket.shown) .. " " .. tostring(weapon.shown),
        "false false")
    ctx.fire("PLAYER_ENTER_COMBAT")
    ctx.hit()
    ctx.t = 103
    ctx.hit()
    ctx.t = 106
    ctx.hit(nil, "MISS")
    ctx.t = 109
    ctx.hit()
    ctx.t = 109.2
    ctx.hit(nil, "WOUND", 4)
    check("trinket procs: counted without a weapon enchant, misses are no hits", saved(), "3 4=1")
    check("trinket procs: shown at place 4.5 with the first trinket's icon and its rate",
        tostring(trinket.shown) .. " " .. trinket.rate.text .. " " .. trinket.icon.texture,
        "true 33% Interface\\Icons\\INV_Misc_QuestionMark")
    ctx.t = 112
    ctx.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "Cast-1", 17364)
    ctx.hit()
    ctx.hit(nil, "WOUND", 8)
    check("trinket procs: a cast's own damage is not counted", saved(), "3 4=1")
    ctx.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "Cast-2", 8050)
    ctx.t = 115
    ctx.hit()
    ctx.t = 115.1
    ctx.hit(nil, "WOUND", 4)
    check("trinket procs: Flame Shock's fire is not counted", saved(), "4 4=1")
    ctx.addon.Maelstrom.LightningShieldUp = function() return true end
    ctx.t = 118
    ctx.hit()
    ctx.t = 118.1
    ctx.hit(nil, "WOUND", 8)
    check("trinket procs: nature while Lightning Shield is on is not counted", saved(), "5 4=1")
    ctx.addon.Maelstrom.LightningShieldUp = function() return false end
    ctx.t = 121
    ctx.hit()
    ctx.t = 121.1
    ctx.hit(nil, "WOUND", 8)
    ctx.hit(nil, "WOUND", 1)
    ctx.hit("party1", "WOUND", 8)
    check("trinket procs: other nature counts by school; physical and other units do not", saved(), "6 4=1,8=1")
    ctx.weapon = { true, 1800000, 0, 3, false, 0, 0, 0, n = 8 }
    ctx.fire("UNIT_INVENTORY_CHANGED", "player")
    ctx.t = 124
    ctx.hit()
    ctx.t = 127
    ctx.hit()
    ctx.t = 127.1
    ctx.hit(nil, "WOUND", 4)
    check("trinket procs: Flametongue's fire is the enchant's, not a trinket's", saved() .. " " .. ctx.saved(),
        "8 4=1,8=1 flametongue=1/2")
    trinket.scripts.OnEnter(trinket)
    check("trinket procs: tooltip names the trinkets and each school's rate", ctx.tip.title .. " / " .. texts(ctx.tip),
        "Ember Charm / Storm Idol / Fire: procs 1 / hits 8 (13%) / Nature: procs 1 / hits 8 (13%)"
        .. " / Spell damage on your target next to your own hit that no cast, enchant, totem or shield of yours"
        .. " explains; another attacker swinging in step with you can still slip in"
        .. " / Right-click to start counting again")
    trinket.scripts.OnLeave(trinket)

    trinkets[14] = nil
    ctx.fire("PLAYER_EQUIPMENT_CHANGED", 14, true)
    check("trinket procs: another set has its own counts", tostring(trinket.shown), "false")
    trinkets[14] = 1111
    ctx.fire("PLAYER_EQUIPMENT_CHANGED", 14, false)
    check("trinket procs: the set's counts come back with it", tostring(trinket.shown), "true")
    trinket.scripts.OnClick(trinket, "RightButton")
    check("trinket procs: a right-click starts counting again", saved() .. "|" .. tostring(trinket.shown), "|false")
    ctx.run("layout off")
    check("trinket procs: hidden while the layout is off", tostring(trinket.shown), "false")
end

-- The db keeps valid trinket counts and drops broken ones.
do
    local _, _, env = loadWithDB({ schemaVersion = 11, weights = {}, trainers = {}, layout = {}, trinketProcs = {
        Thrall = { ["1111"] = { hits = 9, schools = { [4] = 2 } }, ["2222"] = { hits = -1, schools = {} },
            ["3333"] = { hits = 1, schools = { fire = 1 } } },
    } })
    check("trinket procs db: valid counts kept, broken ones dropped", dump(env.TandemDB.trinketProcs),
        dump({ Thrall = { ["1111"] = { hits = 9, schools = { [4] = 2 } } } }))
end

-- The hint row: the shown icons, by order, 36 px, packed 4 px apart and centred on the screen's centre line at -84.
local function loadHintRow()
    local addon, _, _, env = loadAddon("enUS", { toc = { "Locales/enUS.lua", "Store.lua", "HintRow.lua" },
        env = { UIParent = { name = "UIParent" } } })
    local ui = { widgets = {} }
    local row = { HintRow = addon.HintRow, env = env, frames = {} }
    -- Adds a hidden icon at order, as the modules do.
    function row.add(name, order)
        local f = newWidget(ui, "Frame", name, env.UIParent)
        f:Hide()
        addon.HintRow.Add(f, order)
        row.frames[name] = f
        return f
    end
    -- The shown icons' "name:x" left to right, each checked to sit at UIParent's CENTER at y -84.
    function row.placed()
        local shown = {}
        for name, f in pairs(row.frames) do
            if f.shown then
                local p = f.points[#f.points]
                local at = #f.points == 1 and p[1] == "CENTER" and p[2] == env.UIParent and p[3] == "CENTER"
                    and p[5] == -84
                shown[#shown + 1] = { x = p[4], text = name .. ":" .. (at and ("%g"):format(p[4]) or "off") }
            end
        end
        table.sort(shown, function(a, b) return a.x < b.x end)
        local out = {}
        for i, e in ipairs(shown) do
            out[i] = e.text
        end
        return table.concat(out, " ")
    end
    return row
end

do
    local row = loadHintRow()
    check("hint row: 36 px icons 4 px apart, centred at -84", ("%d %d %d"):format(row.HintRow.SIZE, row.HintRow.GAP,
        row.HintRow.Y), "36 4 -84")
    -- Added out of order, so the row sorts them.
    local five = row.add("five", 5)
    local strike = row.add("strike", 2)
    local procs = row.add("procs", 4)
    local shield = row.add("shield", 1)
    local bolt = row.add("bolt", 3)
    check("hint row: each icon is sized 36x36", ("%dx%d %dx%d"):format(five.width, five.height, shield.width,
        shield.height), "36x36 36x36")
    check("hint row: each icon hooks OnShow and OnHide once", ("%d %d"):format(bolt.hooks.OnShow, bolt.hooks.OnHide),
        "1 1")
    check("hint row: nothing shown places nothing", row.placed(), "")
    for _, f in ipairs({ five, strike, procs, shield, bolt }) do
        f:Show()
    end
    check("hint row: all five shown, in order, at -80, -40, 0, 40, 80", row.placed(),
        "shield:-80 strike:-40 bolt:0 procs:40 five:80")
    shield:Hide()
    strike:Hide()
    bolt:Hide()
    check("hint row: proc and five-second icons alone pack to -20 and 20", row.placed(), "procs:-20 five:20")
    five:Hide()
    check("hint row: a single icon sits at 0", row.placed(), "procs:0")
    strike:Show()
    check("hint row: showing an icon lays the row out again, in order", row.placed(), "strike:-20 procs:20")
    shield:Show()
    check("hint row: an icon further left takes its place first", row.placed(), "shield:-40 strike:0 procs:40")
    strike:Hide()
    check("hint row: hiding an icon closes the gap", row.placed(), "shield:-20 procs:20")
end

-- The screen's centre column, top to bottom: the hint row (centre -84, 36 px icons, with all five shown at x -80 to
-- 80), the swing bar (centre -116, 200x20) with the cast's spell icon (20x20) off its left edge and the distance text
-- (centre -140, 20 px font, a 300 px wide box), no two boxes overlapping. The proc and five-second icons shown alone
-- sit at -20 and 20 in the hint row.
do
    local ctx = loadProcs()
    ctx.env.UnitPowerType = function() return 0, "MANA" end
    ctx.env.InCombatLockdown = function() return false end
    ctx.env.C_Spell.GetSpellPowerCost = function() return { { type = 0, cost = 30, costPercent = 0 } } end
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    local icon, timer, five, spell = ctx.icon(), nil, nil, nil
    for _, w in ipairs(ctx.ui.widgets) do
        if w.name == "TandemSwingTimer" then
            timer = w
        elseif w.name == "TandemFiveSecondEvents" then
            w.scripts.OnEvent(w, "UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 403)
        end
    end
    for _, w in ipairs(ctx.ui.widgets) do
        if w.name == "TandemFiveSecondIcon" then
            five = w
        end
    end
    local p, q, r = icon.points[#icon.points], timer.points[#timer.points], five.points[#five.points]
    check("centre column: the proc icon at (-20, -84) and the five-second icon at (20, -84) in the hint row, the swing"
        .. " bar's centre at (0, -116)", ("%s %s %s %g %g / %s %s %s %g %g / %s %s %s %g %g"):format(p[1], p[2].name,
        p[3], p[4], p[5], r[1], r[2].name, r[3], r[4], r[5], q[1], q[2].name, q[3], q[4], q[5]),
        "CENTER UIParent CENTER -20 -84 / CENTER UIParent CENTER 20 -84 / CENTER UIParent CENTER 0 -116")
    for _, w in ipairs(ctx.ui.widgets) do
        if w.kind == "Texture" and w.parent == timer and w.width == 20 then
            spell = w
        end
    end
    local s = spell.points[#spell.points]
    check("centre column: the cast's spell icon, 20x20, hangs 2 px off the swing bar's left edge",
        ("%s %s %s %g %g %s %s"):format(s[1], s[2].name, s[3], s[4], s[5], spell.width, spell.height),
        "RIGHT TandemSwingTimer LEFT -2 0 20 20")
    -- Name, centre x, centre y, width, height.
    local boxes = { { "swing", q[4], q[5], timer.width, timer.height }, { "RangeText", 0, -140, 300, 20 },
        { "swing icon", q[4] - timer.width / 2 + s[4] - spell.width / 2, q[5] + s[5], spell.width, spell.height } }
    local row = loadHintRow()
    for order = 1, 5 do
        row.add("hint" .. order, order):Show()
    end
    for order = 1, 5 do
        local f = row.frames["hint" .. order]
        local at = f.points[#f.points]
        boxes[#boxes + 1] = { f.name, at[4], at[5], f.width, f.height }
    end
    local function apart(a, aw, b, bw)
        return a + aw / 2 <= b - bw / 2 or b + bw / 2 <= a - aw / 2
    end
    local overlaps = {}
    for i = 1, #boxes do
        for j = i + 1, #boxes do
            local a, b = boxes[i], boxes[j]
            if not (apart(a[2], a[4], b[2], b[4]) or apart(a[3], a[5], b[3], b[5])) then
                overlaps[#overlaps + 1] = a[1] .. "/" .. b[1]
            end
        end
    end
    check("centre column: no two boxes overlap", table.concat(overlaps, " "), "")
end

-- Swing outcomes: a main or off-hand miss, dodge, parry or block on the target is counted apart and logged; a
-- non-physical one is no swing and not counted; a Windfury extra attack stays a proc whatever its outcome.
do
    local ctx = loadProcs()
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    ctx.addon.Debug.Set(true)
    local icon = ctx.icon()
    ctx.t = 300
    ctx.fire("PLAYER_ENTER_COMBAT")
    ctx.hit(nil, "MISS")
    ctx.t = 303
    ctx.hit(nil, "DODGE")
    ctx.t = 306
    ctx.hit(nil, "PARRY")
    ctx.fire("UNIT_COMBAT", "target", "PARRY", "", 25, nil)
    ctx.t = 309
    ctx.hit(nil, "BLOCK")
    ctx.hit(nil, "BLOCK", 0)
    ctx.t = 312
    ctx.hit()
    ctx.t = 315
    ctx.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "Cast-1", 17364)
    ctx.hit(nil, "MISS")
    ctx.flush()
    icon.scripts.OnEnter(icon)
    check("procs outcomes: each outcome counted once, hits and rate unchanged", texts(ctx.tip),
        "Procs 0 / hits 1 (0%) / Miss 1 / dodge 1 / parry 1 / block 1"
        .. " / Counted from your own melee swings on your target, told by their timing; another attacker swinging"
        .. " in step with you can still slip in / Right-click to start counting again")
    check("procs outcomes: the rate text is unchanged", icon.rate.text, "0%")
    ctx.fire("PLAYER_LEAVE_COMBAT")
    local log = table.concat(ctx.env.TandemDebug.log, "\n")
    check("procs outcomes: each avoid logged with its raw action and school; non-physical ones not",
        tostring(log:find("procs: avoid MISS school 1", 1, true) ~= nil) .. " "
        .. tostring(log:find("procs: avoid PARRY school 1", 1, true) ~= nil) .. " "
        .. tostring(log:find("procs: avoid PARRY school nil", 1, true) ~= nil) .. " "
        .. tostring(log:find("procs: avoid BLOCK school 0", 1, true) ~= nil), "true true false false")
    check("procs outcomes: the fight line prints the four",
        log:match("procs: fight flametongue [^\n]*"),
        "procs: fight flametongue hits 1 procs 0 misses 1 dodges 1 parries 1 blocks 1")

    local again = loadShaman({ db = ctx.env.TandemDB, env = { PlayerFrame = {},
        UnitName = function() return "Thrall" end, GetRealmName = function() return "Realm" end } })
    local c = again.addon.Procs.Count("flametongue")
    check("procs outcomes: saved across a reload", c.misses .. c.dodges .. c.parries .. c.blocks, "1111")
    icon.scripts.OnClick(icon, "RightButton")
    c = ctx.addon.Procs.Count("flametongue")
    check("procs outcomes: a right-click resets them", c.misses .. c.dodges .. c.parries .. c.blocks, "0000")

    -- Windfury: a miss 0.35 s after a swing is its extra attack, a proc and not a miss; so is a hit after a main
    -- hand miss, whose burst leaving combat closes.
    ctx.weapon = { true, 1800000, 0, 283, false, 0, 0, 0, n = 8 }
    ctx.fire("UNIT_INVENTORY_CHANGED", "player")
    ctx.t = 400
    ctx.fire("PLAYER_ENTER_COMBAT")
    ctx.hit()
    ctx.t = 400.35
    ctx.hit(nil, "MISS")
    ctx.t = 403
    ctx.hit(nil, "MISS")
    ctx.t = 403.35
    ctx.hit()
    ctx.fire("PLAYER_LEAVE_COMBAT")
    c = ctx.addon.Procs.Count("windfury")
    check("procs outcomes: windfury extra attacks are procs, not misses", c.hits .. "/" .. c.procs .. "/" .. c.misses,
        "1/2/1")
end

-- Windfury by source: the Windfury Totem's enchant id on the main hand, or no known enchant there and the player's
-- own Windfury Totem in the air slot, counts into windfury_totem; Windfury Weapon counts into windfury and always
-- wins; the icon shows the two sources' merged rate, the tooltip lists both sources and a right-click clears both.
do
    local function weapon(id)
        return { id ~= nil, id and 1800000 or 0, 0, id or 0, false, 0, 0, 0, n = 8 }
    end
    -- Swing anchored anew, one swing and its extra attack 0.35 s later, then a lone swing: 1 proc / 2 hits.
    local function swings(ctx, t)
        ctx.t = t
        ctx.anchor()
        ctx.hit()
        ctx.t = t + 0.35
        ctx.hit()
        ctx.t = t + 3
        ctx.hit()
    end
    local WINDFURY, TOTEM = "Interface\\Icons\\Spell_Nature_Cyclone", "Interface\\Icons\\Spell_Nature_Windfury"

    -- Saved windfury counts from before the split load unchanged.
    local ctx = loadProcs({ db = { schemaVersion = 11, weights = {}, trainers = {}, layout = {}, procs = {
        Thrall = { windfury = { hits = 10, procs = 3, misses = 1, dodges = 2, parries = 0, blocks = 0 } },
    } } })
    ctx.weapon = weapon(563)
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    ctx.addon.Debug.Set(true)
    local icon = ctx.icon()
    check("windfury source: saved weapon enchant counts load unchanged", dump(ctx.addon.Procs.Count("windfury")),
        dump({ hits = 10, procs = 3, misses = 1, dodges = 2, parries = 0, blocks = 0 }))
    check("windfury source: a totem enchant id shows the totem's icon and the two sources' merged rate",
        tostring(icon.shown) .. " " .. icon.icon.texture .. " " .. icon.rate.text, "true " .. TOTEM .. " 30%")
    ctx.fire("PLAYER_ENTER_COMBAT")
    swings(ctx, 200)
    ctx.t = 206
    ctx.hit(nil, "MISS")
    check("windfury source: a totem enchant id counts into windfury_totem, never into windfury",
        ctx.saved() .. " " .. icon.rate.text, "windfury=3/10 windfury_totem=1/2 33%")
    icon.scripts.OnEnter(icon)
    check("windfury source: the tooltip names the totem and lists both sources over the merged hits, the outcomes"
        .. " summed", ctx.tip.title .. " / " .. texts(ctx.tip),
        "Windfury Totem / Weapon enchant: procs 3 / hits 12 (25%) / Totem: procs 1 / hits 12 (8%)"
        .. " / Miss 2 / dodge 2 / parry 0 / block 0"
        .. " / Counted from your own melee swings on your target, told by their timing; another attacker swinging"
        .. " in step with you can still slip in / Right-click to start counting again")
    check("windfury source: the active totem line is white, the weapon line grey",
        colour(ctx.tip.lines[1]) .. " " .. colour(ctx.tip.lines[2]), "0.5,0.5,0.5 1,1,1")

    -- Windfury Weapon on the main hand wins the family, even with the totem up, and a change mid-fight is logged;
    -- with both sources up a burst of one extra attack is the totem's proc.
    ctx.totem = { true, "Windfury Totem" }
    ctx.weapon = weapon(283)
    ctx.fire("UNIT_INVENTORY_CHANGED", "player")
    swings(ctx, 220)
    check("windfury source: Windfury Weapon takes the hits with the totem up, a one-extra burst goes to the totem",
        ctx.saved() .. " " .. icon.icon.texture, "windfury=3/12 windfury_totem=2/2 " .. WINDFURY)
    icon.scripts.OnEnter(icon)
    check("windfury source: the tooltip names the weapon enchant, its line white and the totem's grey",
        ctx.tip.title .. " / " .. ctx.tip.lines[1].text .. " / " .. ctx.tip.lines[2].text .. " "
        .. colour(ctx.tip.lines[1]) .. " " .. colour(ctx.tip.lines[2]),
        "Windfury Weapon / Weapon enchant: procs 3 / hits 14 (21%) / Totem: procs 2 / hits 14 (14%) 1,1,1 0.5,0.5,0.5")
    local log = table.concat(ctx.env.TandemDebug.log, "\n")
    check("windfury source: a family change while attacking is logged with the id, family, fallback and totem read",
        log:match("procs: main hand enchant 283 [^\n]*"),
        "procs: main hand enchant 283 -> windfury (totem fallback false, air totem up=true name=Windfury Totem,"
        .. " attacking true, off-hand nil)")

    -- A read the client keeps from us keeps the known family and never falls back to the totem.
    ctx.env.GetWeaponEnchantInfo = function() error("blocked") end
    ctx.fire("UNIT_INVENTORY_CHANGED", "player")
    swings(ctx, 230)
    check("windfury source: a raising enchant read keeps the weapon family", ctx.saved(),
        "windfury=3/14 windfury_totem=3/2")
    ctx.env.GetWeaponEnchantInfo = function() return true, 1800000, 0, "S" end
    ctx.fire("PLAYER_TOTEM_UPDATE", 4)
    swings(ctx, 240)
    check("windfury source: a secret enchant id keeps the weapon family", ctx.saved(),
        "windfury=3/16 windfury_totem=4/2")
    ctx.fire("PLAYER_LEAVE_COMBAT")

    icon.scripts.OnClick(icon, "RightButton")
    check("windfury source: a right-click clears both sources", ctx.saved() .. "|" .. icon.rate.text, "|-")

    -- The air totem fallback: no known enchant on the main hand and the player's Windfury Totem up.
    ctx = loadProcs({ env = { issecretvalue = function(v) return v == "S" end } })
    ctx.weapon = weapon(nil)
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    ctx.addon.Debug.Set(true)
    icon = ctx.icon()
    check("windfury source: hidden with no enchant and no totem", icon.shown, false)
    ctx.totem = { true, "Windfury Totem" }
    ctx.fire("PLAYER_TOTEM_UPDATE", 4)
    check("windfury source: no enchant and a Windfury Totem up shows the totem's icon",
        tostring(icon.shown) .. " " .. icon.icon.texture, "true " .. TOTEM)
    log = table.concat(ctx.env.TandemDebug.log, "\n")
    check("windfury source: the fallback is logged as such",
        tostring(log:find("procs: main hand enchant nil -> windfury_totem (totem fallback true, air totem up=true"
            .. " name=Windfury Totem, attacking false, off-hand nil)", 1, true) ~= nil), "true")
    ctx.fire("PLAYER_ENTER_COMBAT")
    swings(ctx, 300)
    check("windfury source: the fallback counts into windfury_totem", ctx.saved(), "windfury_totem=1/2")
    -- A totem read the client keeps from us mid-fight keeps the totem family the fallback chose, and is logged.
    ctx.totem = "raise"
    ctx.fire("PLAYER_TOTEM_UPDATE", 4)
    swings(ctx, 310)
    ctx.totem = { "S", "Windfury Totem" }
    ctx.fire("PLAYER_TOTEM_UPDATE", 4)
    ctx.totem = { true, "S" }
    ctx.fire("PLAYER_TOTEM_UPDATE", 4)
    swings(ctx, 320)
    log = table.concat(ctx.env.TandemDebug.log, "\n")
    check("windfury source: an unreadable totem read keeps the totem family the fallback chose, and is logged",
        ctx.saved() .. " " .. tostring(icon.shown) .. " " .. tostring(log:find("procs: main hand enchant nil ->"
            .. " windfury_totem (totem fallback true, air totem nil, attacking true, off-hand nil)", 1, true) ~= nil),
        "windfury_totem=3/6 true true")
    ctx.totem = { false, "" }
    ctx.fire("PLAYER_TOTEM_UPDATE", 4)
    swings(ctx, 330)
    check("windfury source: a readable totem down ends the kept family", ctx.saved() .. " " .. tostring(icon.shown),
        "windfury_totem=3/6 false")
    ctx.totem = "raise"
    ctx.fire("PLAYER_TOTEM_UPDATE", 4)
    check("windfury source: an unreadable totem read brings no family back", icon.shown, false)
    ctx.totem = { true, "Windfury Totem II" }
    ctx.fire("PLAYER_TOTEM_UPDATE", 4)
    swings(ctx, 340)
    check("windfury source: a ranked totem name is a Windfury Totem too", ctx.saved() .. " " .. icon.icon.texture,
        "windfury_totem=4/8 " .. TOTEM)
    ctx.totem = { true, "Windfury Totem" }
    ctx.fire("PLAYER_TOTEM_UPDATE", 4)
    ctx.fire("PLAYER_LEAVE_COMBAT")
    log = table.concat(ctx.env.TandemDebug.log, "\n")
    check("windfury source: the fight line names the totem family", log:match("procs: fight [^\n]*"),
        "procs: fight windfury_totem hits 8 procs 4 misses 0 dodges 0 parries 0 blocks 0")
    ctx.weapon = weapon(9999)
    ctx.fire("UNIT_INVENTORY_CHANGED", "player")
    check("windfury source: an unknown enchant id falls back to the totem too", icon.icon.texture, TOTEM)
    ctx.weapon = weapon(29)
    ctx.fire("UNIT_INVENTORY_CHANGED", "player")
    check("windfury source: Rockbiter on the main hand never takes the totem", icon.shown, false)
    ctx.weapon = weapon(3)
    ctx.fire("UNIT_INVENTORY_CHANGED", "player")
    check("windfury source: a known weapon family wins over the totem", icon.icon.texture,
        "Interface\\Icons\\Spell_Fire_FlameTounge")
    ctx.weapon = weapon(nil)
    ctx.totem = { true, "Grace of Air Totem" }
    ctx.fire("PLAYER_TOTEM_UPDATE", 4)
    log = table.concat(ctx.env.TandemDebug.log, "\n")
    check("windfury source: another air totem is no source, and its name is logged",
        tostring(icon.shown) .. " " .. tostring(log:find("-> nil (totem fallback false, air totem up=true"
            .. " name=Grace of Air Totem, attacking false, off-hand nil)", 1, true) ~= nil), "false true")
    ctx.totem = { false, "" }
    ctx.fire("PLAYER_TOTEM_UPDATE", 4)
    ctx.totem = { true, "S" }
    ctx.fire("PLAYER_TOTEM_UPDATE", 4)
    log = table.concat(ctx.env.TandemDebug.log, "\n")
    check("windfury source: a totem down and a secret totem name are logged and are no source",
        tostring(icon.shown) .. " " .. tostring(log:find("air totem up=false,", 1, true) ~= nil) .. " "
        .. tostring(log:find("air totem nil,", 1, true) ~= nil), "false true true")
    ctx.totem = "raise"
    ctx.fire("PLAYER_TOTEM_UPDATE", 4)
    check("windfury source: a raising totem read with no totem family known is no source", icon.shown, false)
    ctx.totem = { true, "Windfury Totem" }
    ctx.weapon = { true, 1800000, 0, "S", false, 0, 0, 0, n = 8 }
    ctx.fire("PLAYER_TOTEM_UPDATE", 4)
    check("windfury source: an unreadable enchant with no family known does not fall back to the totem",
        icon.shown, false)
    ctx.fire("PLAYER_ENTER_COMBAT")
    swings(ctx, 400)
    check("windfury source: nothing counted then", ctx.saved(), "windfury_totem=4/8")

    -- Without GetTotemInfo the fallback is off and the enchant ids still work.
    ctx = loadProcs({ env = { GetTotemInfo = false } })
    ctx.weapon = weapon(nil)
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    icon = ctx.icon()
    ctx.fire("PLAYER_TOTEM_UPDATE", 4)
    check("windfury source: no GetTotemInfo, no fallback", icon.shown, false)
    ctx.weapon = weapon(1783)
    ctx.fire("UNIT_INVENTORY_CHANGED", "player")
    check("windfury source: no GetTotemInfo, the totem enchant id still shows", icon.icon.texture, TOTEM)

    -- The icon's only text is the two sources' merged rate, whichever is active; other families keep their own.
    ctx = loadProcs({ db = { schemaVersion = 11, weights = {}, trainers = {}, layout = {}, procs = { Thrall = {
        windfury = { hits = 4, procs = 1, misses = 0, dodges = 0, parries = 0, blocks = 0 },
        windfury_totem = { hits = 4, procs = 3, misses = 0, dodges = 0, parries = 0, blocks = 0 },
        flametongue = { hits = 10, procs = 1, misses = 0, dodges = 0, parries = 0, blocks = 0 },
    } } } })
    ctx.weapon = weapon(283)
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    icon = ctx.icon()
    check("windfury merged: under the weapon enchant the icon shows both sources' rate, 4 procs / 8 hits",
        icon.icon.texture .. " " .. icon.rate.text, WINDFURY .. " 50%")
    icon.scripts.OnEnter(icon)
    check("windfury merged: the tooltip lists each source's procs over the merged hits",
        ctx.tip.lines[1].text .. " / " .. ctx.tip.lines[2].text,
        "Weapon enchant: procs 1 / hits 8 (13%) / Totem: procs 3 / hits 8 (38%)")
    ctx.weapon = weapon(563)
    ctx.fire("UNIT_INVENTORY_CHANGED", "player")
    check("windfury merged: under the totem the icon shows the same merged rate",
        icon.icon.texture .. " " .. icon.rate.text, TOTEM .. " 50%")
    ctx.t = 500
    ctx.fire("PLAYER_ENTER_COMBAT")
    ctx.hit()
    ctx.t = 503
    ctx.hit()
    check("windfury merged: a hit on one source moves the merged rate, 4 procs / 10 hits",
        ctx.saved() .. " " .. icon.rate.text, "windfury=1/4 windfury_totem=3/6 flametongue=1/10 40%")
    ctx.fire("PLAYER_LEAVE_COMBAT")
    ctx.weapon = weapon(3)
    ctx.fire("UNIT_INVENTORY_CHANGED", "player")
    check("windfury merged: Flametongue keeps its own rate", icon.rate.text, "10%")
    ctx.weapon = weapon(283)
    ctx.fire("UNIT_INVENTORY_CHANGED", "player")
    icon.scripts.OnClick(icon, "RightButton")
    check("windfury merged: no hits in either source shows -", ctx.saved() .. " " .. icon.rate.text,
        "flametongue=1/10 -")
    ctx.weapon = weapon(563)
    ctx.fire("UNIT_INVENTORY_CHANGED", "player")
    check("windfury merged: no hits under the totem shows - too", icon.rate.text, "-")

    ctx = loadProcs({ locale = "zhTW" })
    ctx.weapon = weapon(564)
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    ctx.icon().scripts.OnEnter(ctx.icon())
    check("zhTW windfury source tooltip", ctx.tip.lines[1].text .. " / " .. ctx.tip.lines[2].text,
        "武器附魔：觸發 0 / 命中 0（-） / 圖騰：觸發 0 / 命中 0（-）")
end

-- Windfury by burst size (U1, D1-D4): extra attacks (Swing's extra: 0.25 to 0.48 s after the player's own swing) make
-- one burst, counted as one proc when it closes (the next main or off-hand swing, auto attack stopping, a family
-- change). With the
-- Windfury Weapon enchant and the player's Windfury Totem both up, two or more extra attacks are the weapon's proc and
-- one is the totem's; with one source, or an off-hand weapon, the burst goes to the main hand's family.
do
    local function weapon(id)
        return { id ~= nil, id and 1800000 or 0, 0, id or 0, false, 0, 0, 0, n = 8 }
    end
    local function load(id, totem)
        local ctx
        ctx = loadProcs({ env = { OffhandHasWeapon = function()
            if ctx.offhand == "raise" then
                error("blocked")
            end
            return ctx.offhand
        end } })
        ctx.weapon = weapon(id)
        ctx.totem = totem and { true, "Windfury Totem" } or nil
        ctx.fire("PLAYER_LOGIN")
        ctx.run("layout on")
        ctx.addon.Debug.Set(true)
        ctx.fire("PLAYER_ENTER_COMBAT")
        return ctx
    end
    -- Swing anchored anew, a swing at t, then n extra attacks 0.3 s apart, then a lone swing at t + 3 closing the
    -- burst.
    local function burst(ctx, t, n)
        ctx.t = t
        ctx.anchor()
        ctx.hit()
        for i = 1, n do
            ctx.t = t + 0.3 * i
            ctx.hit()
        end
        ctx.t = t + 3
        ctx.hit()
    end
    local function log(ctx)
        return table.concat(ctx.env.TandemDebug.log, "\n")
    end
    local function bursts(ctx)
        local out = {}
        for line in log(ctx):gmatch("procs: windfury burst [^\n]*") do
            out[#out + 1] = line
        end
        return table.concat(out, " | ")
    end

    local ctx = load(283, true)
    ctx.t = 99.5
    ctx.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "Cast-1", 17364)
    burst(ctx, 100, 2)
    check("windfury burst: weapon and totem up, two extra attacks are one weapon proc", ctx.saved(), "windfury=1/2")
    burst(ctx, 110, 1)
    check("windfury burst: weapon and totem up, one extra attack is one totem proc", ctx.saved(),
        "windfury=1/4 windfury_totem=1/0")
    check("windfury burst: each burst logged with its size, source, totem and seconds since the last cast", bursts(ctx),
        "procs: windfury burst extra=2 -> windfury (totem up true, since cast 0.80)"
        .. " | procs: windfury burst extra=1 -> windfury_totem (totem up true, since cast 10.80)")
    local trace = ctx.env.TandemDebug.procs
    check("windfury trace: each target event in TandemDebug.procs with kind, action, school, due, k, anchor, gaps and"
        .. " verdict", trace[1]:match("combat=%a+ (.*)") .. " | " .. trace[2]:match("combat=%a+ (.*)"),
        "main WOUND school=1 due=nil k=nil anchor=start own=nil cast=0.50 -> hit"
        .. " | extra WOUND school=1 due=-2.70 k=1 anchor=nil own=-0.30 cast=0.80 -> extra")
    check("windfury trace: the burst is traced beside its swings",
        trace[4]:match("combat=%a+ (.*)"), "windfury burst extra=2 -> windfury (totem up true, since cast 0.80)")
    -- Seen in game: the extra attacks land 0.28 to 0.43 s after the swing before.
    local late = load(283, true)
    for _, t in ipairs({ 100, 100.43, 101.0 }) do
        late.t = t
        late.hit()
    end
    check("windfury burst: an extra attack 0.43 s after the swing counts, 0.57 s after it is foreign", late.saved(),
        "windfury=0/1")
    late.t = 103
    late.hit()
    check("windfury burst: the next main-hand swing closes it", late.saved(), "windfury=0/2 windfury_totem=1/0")
    burst(ctx, 120, 3)
    check("windfury burst: a burst of three extra attacks is still one proc", ctx.saved(),
        "windfury=2/6 windfury_totem=1/0")
    -- The totem read combat hides keeps the totem up.
    ctx.totem = "raise"
    ctx.fire("PLAYER_TOTEM_UPDATE", 4)
    burst(ctx, 130, 1)
    check("windfury burst: a hidden totem read keeps the totem up", ctx.saved(), "windfury=2/8 windfury_totem=2/0")
    -- Leaving combat closes the open burst, counted in that fight.
    ctx.t = 140
    ctx.anchor()
    ctx.hit()
    ctx.t = 140.3
    ctx.hit()
    check("windfury burst: an open burst is not counted yet", ctx.saved(), "windfury=2/9 windfury_totem=2/0")
    ctx.fire("PLAYER_LEAVE_COMBAT")
    check("windfury burst: leaving combat closes the burst into the fight line", ctx.saved() .. " / "
        .. log(ctx):match("procs: fight [^\n]*"), "windfury=2/9 windfury_totem=3/0 / procs: fight windfury hits 9"
        .. " procs 5 misses 0 dodges 0 parries 0 blocks 0")
    -- A family change closes the open burst under the family it began in.
    ctx.t = 150
    ctx.fire("PLAYER_ENTER_COMBAT")
    ctx.hit()
    ctx.t = 150.3
    ctx.hit()
    ctx.t = 150.6
    ctx.hit()
    ctx.flush()
    ctx.weapon = weapon(3)
    ctx.fire("UNIT_INVENTORY_CHANGED", "player")
    check("windfury burst: a family change closes the open burst", ctx.saved(), "windfury=3/10 windfury_totem=3/0")

    ctx = load(283, false)
    burst(ctx, 100, 1)
    check("windfury burst: weapon only, one extra attack is the weapon's", ctx.saved() .. " / " .. bursts(ctx),
        "windfury=1/2 / procs: windfury burst extra=1 -> windfury (totem up false, since cast inf)")

    ctx = load(nil, true)
    burst(ctx, 100, 2)
    burst(ctx, 110, 1)
    check("windfury burst: totem only, every burst is the totem's", ctx.saved(), "windfury_totem=2/4")

    ctx = load(283, true)
    ctx.offhand = true
    ctx.fire("PLAYER_EQUIPMENT_CHANGED", 17, false)
    burst(ctx, 100, 1)
    check("windfury burst: an off-hand weapon turns sizing off, the burst goes to the main hand's family",
        ctx.saved() .. " / " .. tostring(log(ctx):find("procs: main hand enchant 283 -> windfury (totem fallback false,"
            .. " air totem up=true name=Windfury Totem, attacking true, off-hand true)", 1, true) ~= nil),
        "windfury=1/2 / true")
    ctx.offhand = "raise"
    ctx.fire("PLAYER_EQUIPMENT_CHANGED", 17, false)
    burst(ctx, 110, 1)
    check("windfury burst: a raising off-hand read is no off-hand", ctx.saved(), "windfury=1/4 windfury_totem=1/0")
end

-- Own swings only (U2, D4): Procs counts from Swing's decided stream. A foreign swing off the main hand's timing is no
-- hit; a spell WOUND is a proc only with an own hit within 0.3 s before or after it; an extra attack under a family
-- other than Windfury is foreign; events still queued when auto attack stops count before the fight line, whichever
-- frame gets PLAYER_LEAVE_COMBAT first.
do
    local trinkets = { [13] = 1111 }
    local function load()
        local ctx = loadProcs({ env = {
            GetInventoryItemID = function(unit, slot) return unit == "player" and trinkets[slot] or nil end,
        } })
        ctx.fire("PLAYER_LOGIN")
        ctx.run("layout on")
        ctx.addon.Debug.Set(true)
        ctx.fire("PLAYER_ENTER_COMBAT")
        return ctx
    end
    local function trinket(ctx)
        ctx.flush()
        local c = ctx.env.TandemDB.trinketProcs
        c = c and c.Thrall and c.Thrall["1111"]
        if not c then
            return ""
        end
        local schools = {}
        for school, n in pairs(c.schools) do
            schools[#schools + 1] = school .. "=" .. n
        end
        table.sort(schools)
        return c.hits .. " " .. table.concat(schools, ",")
    end
    local function traced(ctx, n)
        local trace = ctx.env.TandemDebug.procs
        return trace[#trace - (n or 0)]:match("combat=%a+ (.*)")
    end

    local ctx = load()
    ctx.hit()
    ctx.t = 101.2
    ctx.hit()
    check("own procs: a foreign swing off the main hand's timing adds no hit", ctx.saved(), "flametongue=0/1")
    ctx.t = 102
    ctx.hit(nil, "WOUND", 4)
    ctx.t = 103
    ctx.hit()
    check("own procs: a foreign fire WOUND with no own hit within 0.3 s either side adds no Flametongue proc",
        ctx.saved() .. " / " .. traced(ctx, 1), "flametongue=0/2 / spell WOUND school=4 due=-1.00 k=1 anchor=nil"
        .. " own=-2.00 cast=inf -> foreign")
    ctx.t = 105.8
    ctx.hit(nil, "WOUND", 4)
    ctx.t = 106
    ctx.hit()
    check("own procs: a proc WOUND just before its own hit still counts, traced with the gap to it", ctx.saved()
        .. " / " .. traced(ctx, 1), "flametongue=1/3 / spell WOUND school=4 due=-0.20 k=1 anchor=nil own=+0.20 cast=inf"
        .. " -> proc")
    ctx.t = 109
    ctx.hit()
    ctx.t = 109.35
    ctx.hit()
    ctx.t = 109.4
    ctx.hit(nil, "WOUND", 4)
    ctx.t = 112
    ctx.hit()
    check("own procs: an extra attack under Flametongue adds no hit and gives a fire WOUND no own hit",
        ctx.saved() .. " / " .. traced(ctx, 2) .. " / " .. traced(ctx, 1), "flametongue=1/5"
        .. " / extra WOUND school=1 due=-2.65 k=1 anchor=nil own=-0.35 cast=inf -> foreign"
        .. " / spell WOUND school=4 due=-2.60 k=1 anchor=nil own=-0.40 cast=inf -> foreign")

    ctx = load()
    ctx.weapon = { false, 0, 0, 0, false, 0, 0, 0, n = 8 }
    ctx.fire("UNIT_INVENTORY_CHANGED", "player")
    ctx.hit()
    ctx.t = 101.5
    ctx.hit(nil, "WOUND", 4)
    ctx.t = 103
    ctx.hit()
    ctx.t = 103.1
    ctx.hit(nil, "WOUND", 8)
    ctx.t = 104.5
    ctx.hit(nil, "WOUND", 16)
    ctx.fire("PLAYER_LEAVE_COMBAT")
    check("own procs: a foreign fire WOUND adds no trinket proc, one next to an own hit does, a late one is settled"
        .. " foreign when combat ends", trinket(ctx) .. " / " .. traced(ctx, 2), "2 8=1 / spell WOUND school=16"
        .. " due=-1.50 k=1 anchor=nil own=-1.50 cast=inf -> foreign")

    -- Leaving combat with events still queued: Tandem's frame first (Procs flushes Swing), or Swing's frame first; the
    -- fire WOUND 0.1 s after the own hit, or 0.1 s before it (pending until the hit, settled through the flush).
    for _, swingFirst in ipairs({ false, true }) do
        for _, fire in ipairs({ 103.1, 102.9 }) do
            ctx = load()
            ctx.hit()
            ctx.t = math.min(103, fire)
            ctx.hit(nil, fire < 103 and "WOUND" or nil, fire < 103 and 4 or nil)
            ctx.t = math.max(103, fire)
            ctx.hit(nil, fire > 103 and "WOUND" or nil, fire > 103 and 4 or nil)
            ctx.t = 103.3
            if swingFirst then
                ctx.addon.Swing.OnEvent("PLAYER_LEAVE_COMBAT")
                ctx.tandem("PLAYER_LEAVE_COMBAT")
            else
                ctx.fire("PLAYER_LEAVE_COMBAT")
            end
            check(("own procs: events queued at leave combat are counted before the fight line, %s, fire %s the"
                .. " hit"):format(swingFirst and "Swing's frame first" or "Tandem's frame first",
                fire < 103 and "before" or "after"),
                table.concat(ctx.env.TandemDebug.log, "\n"):match("procs: fight [^\n]*"),
                "procs: fight flametongue hits 2 procs 1 misses 0 dodges 0 parries 0 blocks 0")
        end
    end

    -- Flame Shock cast again while an old tick of its damage over time is still queued: the tick is still its.
    ctx = load()
    ctx.t = 99.5
    ctx.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "Cast-1", 8050)
    ctx.t = 100
    ctx.hit()
    ctx.t = 103
    ctx.hit()
    ctx.t = 103.1
    ctx.hit(nil, "WOUND", 4)
    ctx.t = 103.5
    ctx.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "Cast-2", 8050)
    check("own procs: a Flame Shock recast inside the hold leaves the old tick Flame Shock's", ctx.saved() .. " / "
        .. traced(ctx), "flametongue=0/2 / spell WOUND school=4 due=-2.90 k=1 anchor=nil own=-0.10 cast=3.60 -> fire")

    -- State is read as the event arrived, not as Swing hands it over about a second later.
    ctx = load()
    ctx.weapon = { false, 0, 0, 0, false, 0, 0, 0, n = 8 }
    ctx.fire("UNIT_INVENTORY_CHANGED", "player")
    ctx.addon.Maelstrom.LightningShieldUp = function() return true end
    ctx.hit()
    ctx.t = 100.1
    ctx.hit(nil, "WOUND", 8)
    ctx.addon.Maelstrom.LightningShieldUp = function() return false end
    check("own procs: Lightning Shield's last-charge discharge inside the hold is still the shield's",
        trinket(ctx) .. " / " .. traced(ctx), "1  / spell WOUND school=8 due=-2.90 k=1 anchor=nil own=-0.10 cast=inf"
        .. " -> shield")
    ctx = load()
    ctx.hit()
    ctx.t = 103
    ctx.hit()
    ctx.t = 103.1
    ctx.hit(nil, "WOUND", 4)
    ctx.weapon = { true, 1800000, 0, 2, false, 0, 0, 0, n = 8 }
    ctx.fire("UNIT_INVENTORY_CHANGED", "player")
    ctx.t = 106
    ctx.hit()
    check("own procs: a family change inside the hold credits the queued events to the family they arrived under",
        ctx.saved(), "flametongue=1/2 frostbrand=0/1")
end

-- Store.Procs / SetProcs and the procs table on load: whole counts for the four families only.
do
    local addon = loadWithDB({ schemaVersion = 11, weights = {}, trainers = {}, layout = {}, procs = {
        ["A-R"] = { windfury = { hits = 10, procs = 2 }, rockbiter = { hits = 1, procs = 0 },
            flametongue = { hits = -1, procs = 0 }, windfury_totem = { hits = 4, procs = 1 } },
        ["C-R"] = { windfury = { hits = 1, procs = 0, misses = 1, dodges = 2, parries = 3, blocks = 4 },
            flametongue = { hits = 1, procs = 0, misses = -1 }, frostbrand = { hits = 1, procs = 0, blocks = 1.5 } },
        [""] = {}, ["B-R"] = "x",
    } })
    check("store procs: valid counts kept", addon.Store.Procs("A-R", "windfury").procs, 2)
    check("store procs: the totem's Windfury is a family of its own", addon.Store.Procs("A-R", "windfury_totem").hits
        .. " " .. tostring(addon.Store.SetProcs("A-R", "windfury_totem", { hits = 5, procs = 2 })) .. " "
        .. addon.Store.Procs("A-R", "windfury_totem").procs .. " " .. addon.Store.Procs("A-R", "windfury").hits,
        "4 true 2 10")
    check("store procs: unknown families, bad counts and bad keys dropped", tostring(addon.Store.Procs("A-R",
        "flametongue")) .. " " .. tostring(addon.Store.Procs("A-R", "rockbiter")) .. " "
        .. tostring(addon.Store.Procs("B-R", "windfury")), "nil nil nil")
    check("store procs: SetProcs refuses bad input", tostring(addon.Store.SetProcs("A-R", "rockbiter",
        { hits = 1, procs = 0 })) .. " " .. tostring(addon.Store.SetProcs("A-R", "windfury", { hits = 1.5, procs = 0 }))
        .. " " .. tostring(addon.Store.SetProcs("", "windfury", nil)), "false false false")
    local c = addon.Store.Procs("A-R", "windfury")
    c.hits = 99
    check("store procs: Procs returns a copy", addon.Store.Procs("A-R", "windfury").hits, 10)
    check("store procs: an old count without outcomes loads them as 0", dump(addon.Store.Procs("A-R", "windfury")),
        dump({ hits = 10, procs = 2, misses = 0, dodges = 0, parries = 0, blocks = 0 }))
    check("store procs: saved outcomes kept", dump(addon.Store.Procs("C-R", "windfury")),
        dump({ hits = 1, procs = 0, misses = 1, dodges = 2, parries = 3, blocks = 4 }))
    check("store procs: a bad outcome drops the entry", tostring(addon.Store.Procs("C-R", "flametongue")) .. " "
        .. tostring(addon.Store.Procs("C-R", "frostbrand")), "nil nil")
    check("store procs: SetProcs refuses a bad outcome", addon.Store.SetProcs("C-R", "windfury",
        { hits = 1, procs = 0, parries = "x" }), false)
end

-- Store.RegisterUnitEvent: the player only where the client has RegisterUnitEvent, else every unit (U5 review).
do
    local Store = loadWithDB(nil).Store
    local got = {}
    local f = { RegisterUnitEvent = function(_, ev, unit) got[#got + 1] = ev .. ":" .. unit end,
        RegisterEvent = function(_, ev) got[#got + 1] = ev end }
    check("unit event: RegisterUnitEvent used for the unit", tostring(Store.RegisterUnitEvent(f, "UNIT_AURA", "player"))
        .. " " .. table.concat(got, ","), "true UNIT_AURA:player")
    got = {}
    f.RegisterUnitEvent = function() error("unknown event") end
    check("unit event: a raising RegisterUnitEvent falls back", tostring(Store.RegisterUnitEvent(f, "UNIT_AURA",
        "player")) .. " " .. table.concat(got, ","), "true UNIT_AURA")
    f.RegisterUnitEvent = nil
    f.RegisterEvent = function() error("unknown event") end
    check("unit event: an unknown event registers nothing", Store.RegisterUnitEvent(f, "UNIT_NOPE", "player"), false)
end

-- Minimap button and addon compartment: a click turns the layout on or off (stage 12, U6).

local function fakeMinimap(ui)
    local m = newWidget(ui, "Minimap", "Minimap")
    m.GetWidth = function() return 140 end
    m.GetCenter = function() return 500, 400 end
    m.GetEffectiveScale = function() return 2 end
    return m
end

local function near(a, b)
    return math.abs(a - b) < 1e-6
end

-- Loads the layout with a fake minimap and GameTooltip; ctx.cursor is GetCursorPosition, ctx.button() the minimap
-- button after PLAYER_LOGIN, ctx.tip the tooltip. opts.noMinimap leaves Minimap out.
local function loadMinimap(opts)
    opts = opts or {}
    local ui = { widgets = {} }
    local tip = fakeTooltip()
    function tip.SetOwner(self, owner) self.owner, self.lines = owner, {} end
    function tip.SetText(self, text) self.title = text end
    function tip.Show(self) self.shown = true end
    function tip.Hide(self) self.shown = false end
    local ctx
    local env = { GameTooltip = tip, GetCursorPosition = function() return ctx.cursor[1], ctx.cursor[2] end }
    for k, v in pairs(opts.env or {}) do
        env[k] = v
    end
    if not opts.noMinimap then
        env.Minimap = fakeMinimap(ui)
    end
    ctx = loadLayout({ env = env, locale = opts.locale, db = opts.db, layouts = opts.layouts, active = opts.active,
        name = opts.name,
        widgets = function(kind, name, parent, template)
            return newWidget(ui, kind, name, parent, template)
        end })
    ctx.ui, ctx.tip, ctx.cursor = ui, tip, { 1000, 1000 }
    function ctx.button()
        for _, w in ipairs(ui.widgets) do
            if w.name == "TandemMinimapButton" then
                return w
            end
        end
    end
    function ctx.click(b)
        local from = #ctx.printed
        b.scripts.OnClick(b, "LeftButton")
        return table.concat(linesSince(ctx.printed, from), "|")
    end
    return ctx
end

do
    local want = {
        AddonCompartmentFunc = "Tandem_OnCompartmentClick",
        AddonCompartmentFuncOnEnter = "Tandem_OnCompartmentEnter",
        AddonCompartmentFuncOnLeave = "Tandem_OnCompartmentLeave",
    }
    local got = {}
    for raw in io.lines(addonDir .. "Tandem.toc") do
        local key, value = raw:match("^## (%S+): (%S+)$")
        if key and want[key] then
            got[key] = value
        end
    end
    local ctx = loadMinimap()
    for key, fn in pairs(want) do
        check("toc " .. key, got[key], fn)
        check("launcher: global " .. fn, type(ctx.env[fn]), "function")
    end

    ctx.fire("PLAYER_LOGIN")
    local b = ctx.button()
    check("minimap button: shown by default on the minimap", tostring(b.shown) .. " " .. tostring(b.parent
        == ctx.env.Minimap) .. " " .. b.icon.texture, "true true Interface\\AddOns\\Tandem\\Media\\icon")
    local p = b.points[1]
    check("minimap button: default angle 225", p[1] .. " " .. p[3] .. " " .. tostring(near(p[4], -80 * math.sqrt(0.5))
        and near(p[5], -80 * math.sqrt(0.5))), "CENTER CENTER true")
    check("minimap button: no state saved by default", ctx.env.TandemDB.layout.minimap, nil)
    ctx.fire("PLAYER_LOGIN")
    local n = 0
    for _, w in ipairs(ctx.ui.widgets) do
        n = n + (w.name == "TandemMinimapButton" and 1 or 0)
    end
    check("minimap button: built once", n, 1)

    check("minimap button: takes left and right clicks", table.concat(b.clicks, " "), "LeftButtonUp RightButtonUp")
    local from = #ctx.printed
    b.scripts.OnClick(b, "RightButton")
    check("minimap button: a right click leaves the layout alone", #ctx.printed .. " "
        .. tostring(ctx.addon.Layout.IsOn()), from .. " false")
    check("minimap button: click turns the layout on", ctx.click(b) .. " " .. tostring(ctx.addon.Layout.IsOn()),
        "Tandem: layout on true")
    b.scripts.OnEnter(b)
    check("minimap button: tooltip with the state and hints", ctx.tip.title .. " / " .. texts(ctx.tip) .. " / "
        .. tostring(ctx.tip.owner == b) .. " " .. tostring(ctx.tip.shown),
        "Tandem / Layout: on / Click to turn the layout on/off / Right-click to show the killer list"
        .. " / Drag to move this button / true true")
    b.scripts.OnLeave(b)
    check("minimap button: tooltip hidden", ctx.tip.shown, false)
    check("minimap button: click turns the layout off", ctx.click(b) .. " " .. tostring(ctx.addon.Layout.IsOn()),
        "Tandem: layout off; your previous layout is back false")
    b.scripts.OnEnter(b)
    check("minimap button: tooltip shows off", ctx.tip.lines[1].text, "Layout: off")

    from = #ctx.printed
    ctx.env.Tandem_OnCompartmentClick("Tandem", "LeftButton")
    check("compartment click turns the layout on", table.concat(linesSince(ctx.printed, from), "|") .. " "
        .. tostring(ctx.addon.Layout.IsOn()), "Tandem: layout on true")
    from = #ctx.printed
    ctx.env.Tandem_OnCompartmentClick("Tandem", "LeftButton")
    check("compartment click turns the layout off", table.concat(linesSince(ctx.printed, from), "|") .. " "
        .. tostring(ctx.addon.Layout.IsOn()), "Tandem: layout off; your previous layout is back false")
    local menuButton = {}
    ctx.env.Tandem_OnCompartmentEnter("Tandem", menuButton)
    check("compartment tooltip: no drag hint", tostring(ctx.tip.owner == menuButton) .. " " .. texts(ctx.tip),
        "true Layout: off / Click to turn the layout on/off / Right-click to show the killer list")
    ctx.env.Tandem_OnCompartmentLeave("Tandem", menuButton)
    check("compartment tooltip hidden", ctx.tip.shown, false)

    ctx.state.combat = true
    check("minimap button: click in combat waits", ctx.click(b), "Tandem: the layout will change after combat")
    ctx.state.combat = false
    ctx.fire("PLAYER_REGEN_ENABLED")
    check("minimap button: the deferred click turns it on after combat", ctx.addon.Layout.IsOn(), true)

    b.scripts.OnDragStart(b)
    check("minimap button: follows the cursor while dragged", type(b.scripts.OnUpdate), "function")
    ctx.cursor = { 1200, 800 }
    b.scripts.OnUpdate(b)
    check("minimap button: drag moves it east", near(b.points[1][4], 80) and near(b.points[1][5], 0), true)
    ctx.cursor = { 1200, 1000 }
    b.scripts.OnUpdate(b)
    b.scripts.OnDragStop(b)
    check("minimap button: stops following", b.scripts.OnUpdate, nil)
    check("minimap button: drag saves the angle", near(ctx.env.TandemDB.layout.minimap.angle, 45), true)

    check("minimap command: no argument hides", ctx.run("minimap") .. " " .. tostring(b.shown),
        "Tandem: minimap button hidden false")
    check("minimap command: hidden is saved with the angle", tostring(ctx.env.TandemDB.layout.minimap.hidden) .. " "
        .. tostring(near(ctx.env.TandemDB.layout.minimap.angle, 45)), "true true")
    check("minimap command: no argument shows again", ctx.run("minimap") .. " " .. tostring(b.shown),
        "Tandem: minimap button shown true")
    check("minimap command: shown drops the hidden flag", ctx.env.TandemDB.layout.minimap.hidden, nil)
    check("minimap command: off", ctx.run("minimap off") .. " " .. tostring(b.shown),
        "Tandem: minimap button hidden false")
    check("minimap command: off again stays hidden", ctx.run("minimap off") .. " " .. tostring(b.shown),
        "Tandem: minimap button hidden false")
    ctx.state.combat = true
    check("minimap command: works in combat", ctx.run("minimap on") .. " " .. tostring(b.shown),
        "Tandem: minimap button shown true")
    ctx.state.combat = false
    for _, msg in ipairs({ "minimap yes", "minimap on off" }) do
        check("minimap command: usage for " .. msg, ctx.run(msg):match("^[^|]*"), "Tandem commands:")
    end
    ctx.run("minimap off")

    local again = loadMinimap({ db = ctx.env.TandemDB })
    again.fire("PLAYER_LOGIN")
    local q = again.button()
    check("minimap button: hidden state restored at login", q.shown, false)
    check("minimap button: angle restored at login", near(q.points[1][4], 80 * math.sqrt(0.5))
        and near(q.points[1][5], 80 * math.sqrt(0.5)), true)
end

do
    local ctx = loadMinimap({ noMinimap = true })
    ctx.fire("PLAYER_LOGIN")
    check("minimap button: no minimap builds nothing", ctx.button(), nil)
    ctx.run("minimap on")
    check("minimap command: nothing saved when shown without an angle", ctx.env.TandemDB.layout.minimap, nil)
    check("minimap command: still saved without a minimap", ctx.run("minimap off") .. " "
        .. tostring(ctx.env.TandemDB.layout.minimap.hidden), "Tandem: minimap button hidden true")
    ctx.env.Tandem_OnCompartmentEnter("Tandem", nil)
    check("compartment tooltip without a frame is skipped", ctx.tip.title, nil)
end

do
    local ctx = loadMinimap({ locale = "zhTW" })
    ctx.fire("PLAYER_LOGIN")
    local b = ctx.button()
    b.scripts.OnEnter(b)
    check("zhTW minimap tooltip", texts(ctx.tip),
        "介面配置：關閉 / 點擊以開啟或關閉介面配置 / 右鍵點擊以顯示擊殺者名單 / 拖曳以移動此按鈕")
    check("zhTW minimap command", ctx.run("minimap"), "Tandem：已隱藏小地圖按鈕")
    local help = run(ctx.addon, ctx.printed, "help")
    check("zhTW usage lists minimap", help[#help - 4], "  /tandem minimap [on|off] - 顯示或隱藏小地圖按鈕")
    check("zhTW usage lists books", help[#help - 3],
        "  /tandem books [on|off|near] - 在世界地圖上標記圖書館書籍，或列出最近的一本")
    check("zhTW usage lists killers", help[#help - 2], "  /tandem killers - 列出你死亡時以你為目標的敵方玩家")
    check("zhTW usage lists killers forget and clear", help[#help - 1],
        "  /tandem killers forget <name> | clear - 從名單刪除一個名字，或全部清空")
    check("zhTW usage lists debug", help[#help], "  /tandem debug [on|off|snap] - 為開發者記錄版面追蹤資料；/reload 後寫入存檔")
end

-- The killers window (killers D7): a right-click on the minimap button or the compartment entry toggles it.
local function loadKillersView(opts)
    opts = opts or {}
    local ctx
    ctx = loadMinimap({ locale = opts.locale, db = opts.db, name = opts.name == nil and "Thrall" or opts.name or nil,
        env = {
            LOCALIZED_CLASS_NAMES_MALE = { ROGUE = "Rogue" },
            RAID_CLASS_COLORS = { ROGUE = { r = 1, g = 0.96, b = 0.41 } },
            UISpecialFrames = {},
            date = function(fmt, t) return fmt == "%Y-%m-%d %H:%M" and "D" .. t or nil end,
            GetTime = function() return ctx.t end,
        } })
    ctx.t = 100
    ctx.fire("PLAYER_LOGIN")
    function ctx.window()
        for _, w in ipairs(ctx.ui.widgets) do
            if w.name == "TandemKillersFrame" then
                return w
            end
        end
    end
    function ctx.rows()
        local out = {}
        for _, row in ipairs(ctx.window().rows) do
            if row.shown then
                local cells = { row.name.text }
                for _, col in ipairs(ctx.addon.KillersView.COLUMNS) do
                    cells[#cells + 1] = row.cells[col.key].text
                end
                out[#out + 1] = table.concat(cells, "|")
            end
        end
        return table.concat(out, " / ")
    end
    return ctx
end

do
    local ctx = loadKillersView()
    local Store, b = ctx.addon.Store, ctx.button()
    Store.AddKiller("Thrall", { name = "Gank", realm = "Far", class = "ROGUE", level = 60, zone = "Duskwood",
        when = 300 })
    Store.AddKiller("Thrall", { name = "Stab", realm = "Realm", class = "MAGE", when = 200 })
    check("killers window: built on first use", ctx.window(), nil)
    ctx.addon.KillersView.Refresh()
    check("killers window: Refresh before the window does nothing", ctx.window(), nil)
    b.scripts.OnClick(b, "RightButton")
    local w = ctx.window()
    check("killers window: a right-click shows it", tostring(w.shown) .. " " .. w.title.text .. " "
        .. tostring(ctx.addon.Layout.IsOn()), "true Killers false")
    check("killers window: ESC closes it", ctx.env.UISpecialFrames[1], "TandemKillersFrame")
    check("killers window: lists newest first, a missing value left blank", ctx.rows(),
        "Gank-Far|Rogue|60|1|D300|Duskwood / Stab-Realm|MAGE||1|D200|")
    local header = {}
    for _, col in ipairs(ctx.addon.KillersView.COLUMNS) do
        header[#header + 1] = w.header.cells[col.key].text
    end
    check("killers window: a header names the columns", w.header.name.text .. "|" .. table.concat(header, "|"),
        "Name|Class|Level|Kills|Last killed|Zone")
    local aligned, right, total = true, {}, w.header.name.width
    for _, col in ipairs(ctx.addon.KillersView.COLUMNS) do
        local x = w.header.cells[col.key].points[1][4]
        for _, row in ipairs(w.rows) do
            local cell = row.cells[col.key]
            aligned = aligned and cell.points[1][4] == x and cell.width == col.width
        end
        right[#right + 1] = col.key .. "=" .. tostring(w.rows[1].cells[col.key].justifyH)
        total = x + col.width
    end
    check("killers window: every row's columns start where the header's do", aligned, true)
    check("killers window: numbers right-aligned", table.concat(right, " "),
        "class=LEFT level=RIGHT count=RIGHT last=LEFT zone=LEFT")
    check("killers window: the columns fit left of the forget button", total + 18 <= w.rows[1].width, true)
    check("killers window: class colour", table.concat(w.rows[1].name.textColor, ","), "1,0.96,0.41")
    check("killers window: no class colour is white", table.concat(w.rows[2].name.textColor, ","), "1,1,1")
    check("killers window: no status with a list", w.status.text .. "|" .. w.range.text .. "|"
        .. tostring(w.clear.shown), "||true")
    b.scripts.OnClick(b, "RightButton")
    check("killers window: a second right-click hides it", w.shown, false)
    ctx.env.Tandem_OnCompartmentClick("Tandem", "RightButton")
    check("killers window: the compartment's right-click shows it", tostring(w.shown) .. " "
        .. tostring(ctx.addon.Layout.IsOn()), "true false")
    ctx.env.Tandem_OnCompartmentClick("RightButton")
    check("killers window: a right-click as the first argument hides it", w.shown, false)
    ctx.env.Tandem_OnCompartmentClick("Tandem", "RightButton")
    w.close.scripts.OnClick(w.close)
    check("killers window: the close button hides it", w.shown, false)
    b.scripts.OnClick(b, "RightButton")
    check("killers window: movable by dragging", table.concat(w.drag, " ") .. " "
        .. tostring(w.scripts.OnDragStart ~= nil and w.scripts.OnDragStop ~= nil), "LeftButton true")

    Store.AddKiller("Thrall", { name = "Gank", realm = "Far", when = 400 })
    ctx.run("killers forget Stab")
    check("killers window: refreshes after a forget command", ctx.rows(), "Gank-Far|Rogue|60|2|D400|Duskwood")
    w.rows[1].forget.scripts.OnClick(w.rows[1].forget)
    check("killers window: a row's forget button drops it", #Store.Killers("Thrall") .. " " .. ctx.rows()
        .. "|" .. w.status.text .. "|" .. tostring(w.clear.shown), "0 |No one recorded yet.|false")

    local refreshed = 0
    local real = ctx.addon.KillersView.Refresh
    ctx.addon.KillersView.Refresh = function() refreshed = refreshed + 1 end
    ctx.fire("PLAYER_DEAD")
    check("killers window: refreshed when a death is recorded", refreshed, 1)
    ctx.addon.KillersView.Refresh = real

    for i = 1, 30 do
        Store.AddKiller("Thrall", { name = "K" .. i, realm = "R", when = 1000 + i })
    end
    ctx.run("killers clear")
    check("killers window: refreshes after a clear command", w.status.text, "No one recorded yet.")
    for i = 1, 30 do
        Store.AddKiller("Thrall", { name = "K" .. i, realm = "R", when = 1000 + i })
    end
    ctx.addon.KillersView.Refresh()
    check("killers window: shows twelve rows and the range", select(2, ctx.rows():gsub(" / ", "")) + 1 .. " "
        .. w.rows[1].name.text .. " " .. w.range.text, "12 K30-R 1-12 / 30")
    w.scripts.OnMouseWheel(w, -1)
    check("killers window: the wheel scrolls down", w.rows[1].name.text .. " " .. w.range.text, "K29-R 2-13 / 30")
    for _ = 1, 40 do
        w.scripts.OnMouseWheel(w, -1)
    end
    check("killers window: scrolling stops at the last row", w.rows[12].name.text .. " " .. w.range.text,
        "K1-R 19-30 / 30")
    for _ = 1, 40 do
        w.scripts.OnMouseWheel(w, 1)
    end
    check("killers window: scrolling stops at the first row", w.rows[1].name.text, "K30-R")

    w.clear.scripts.OnClick(w.clear)
    check("killers window: Clear asks to confirm", w.clear.label.text .. " " .. #Store.Killers("Thrall"),
        "Click again to clear 30")
    ctx.t = 104
    w.clear.scripts.OnUpdate(w.clear)
    check("killers window: the confirm lapses after 3 s", w.clear.label.text .. " "
        .. tostring(w.clear.scripts.OnUpdate), "Clear nil")
    w.clear.scripts.OnClick(w.clear)
    ctx.t = 107.5
    w.clear.scripts.OnClick(w.clear)
    check("killers window: a late second click only asks again", w.clear.label.text .. " "
        .. #Store.Killers("Thrall"), "Click again to clear 30")
    ctx.t = 109
    ctx.state.combat = true
    w.clear.scripts.OnClick(w.clear)
    check("killers window: a second click within 3 s clears, in combat too", #Store.Killers("Thrall") .. " "
        .. w.status.text .. " " .. tostring(w.clear.shown) .. " " .. w.clear.label.text,
        "0 No one recorded yet. false Clear")
    b.scripts.OnClick(b, "RightButton")
    b.scripts.OnClick(b, "RightButton")
    check("killers window: toggles in combat", w.shown, true)
end

do
    local ctx = loadKillersView({ name = false })
    ctx.button().scripts.OnClick(ctx.button(), "RightButton")
    check("killers window: no character", ctx.window().status.text .. " " .. tostring(ctx.window().clear.shown),
        "Killer list unavailable. false")
    ctx = loadKillersView({ db = { schemaVersion = 12 } })
    ctx.button().scripts.OnClick(ctx.button(), "RightButton")
    check("killers window: read-only saved data", ctx.window().status.text, "Killer list unavailable.")
    ctx = loadKillersView({ locale = "zhTW" })
    ctx.addon.Store.AddKiller("Thrall", { name = "Gank", realm = "Far", when = 300 })
    ctx.env.Tandem_OnCompartmentClick("Tandem", "RightButton")
    local w = ctx.window()
    w.clear.scripts.OnClick(w.clear)
    check("zhTW killers window", w.title.text .. " " .. w.clear.label.text, "擊殺者 再點一次以清空")
    local header = { w.header.name.text }
    for _, col in ipairs(ctx.addon.KillersView.COLUMNS) do
        header[#header + 1] = w.header.cells[col.key].text
    end
    check("zhTW killers window header", table.concat(header, "|"), "名稱|職業|等級|次數|最後擊殺|地區")
    w.rows[1].forget.scripts.OnClick(w.rows[1].forget)
    check("zhTW killers window empty", w.status.text .. " " .. w.clear.label.text, "尚無任何紀錄。 清空")
end

do
    local Launcher = loadWithDB(nil).Launcher
    check("angle: north is 90", near(Launcher.Angle(0, 10, 0, 0), 90), true)
    check("angle: a tiny negative angle wraps to 0", Launcher.Angle(1, -1e-300, 0, 0), 0)
end

-- Store: the optional minimap state in TandemDB.layout (U6), schema 7 unchanged.
do
    local addon, printed, env = loadWithDB({ schemaVersion = 11, layout = { on = true,
        minimap = { angle = 90.5, hidden = true } } })
    check("minimap store: a valid state is kept", dump(env.TandemDB.layout.minimap), dump({ angle = 90.5,
        hidden = true }))
    check("minimap store: a valid state prints only the load line", #printed, 1)
    local Store = addon.Store
    check("minimap store: SetLayout copies clean", Store.SetLayout("minimap", { angle = 0, extra = 1 })
        and dump(Store.Layout().minimap), dump({ angle = 0 }))
    for name, v in pairs({ ["360"] = { angle = 360 }, ["a string angle"] = { angle = "90" },
        ["NaN"] = { angle = 0 / 0 }, ["a non-boolean hidden"] = { hidden = 1 }, ["a number"] = 5 }) do
        check("minimap store: SetLayout rejects " .. name, Store.SetLayout("minimap", v), false)
        local _, out, e = loadWithDB({ schemaVersion = 11, layout = { on = true, minimap = v } })
        check("minimap store: load drops " .. name, tostring(e.TandemDB.layout.minimap) .. " "
            .. tostring(e.TandemDB.layout.on) .. " " .. tostring(out[2]),
            "nil true Tandem: dropped 1 invalid or unused saved entries")
    end
    check("minimap store: a newer db is not written",
        loadWithDB({ schemaVersion = 12 }).Store.SetLayout("minimap", { angle = 1 }), false)
end


-- Fishing rod swap (U1, D2, D3): Rod.lua's pure logic over a fake client.

-- Loads loadLive() as a level 40 warrior with ctx.worn[inv] = id for GetInventoryItemID, ctx.bags[bag] listing item
-- ids (bags 0..4), ctx.bound["bag:slot"] for C_Item.IsBound over ItemLocation:CreateFromBagAndSlot, item 70 a second
-- fishing pole, items 901 (a fishing pole) and 902 (a sword) the client has no cached item info for, and
-- C_Timer.After queueing its callbacks in ctx.timers (ctx.expire() runs them). Every item's icon is "icon<id>".
local function loadRod()
    local ctx
    local bags = { [0] = {} }
    local env = {
        GetInventoryItemID = function(unit, inv)
            assert(unit == "player")
            return ctx.worn[inv]
        end,
        C_Container = {
            GetContainerNumSlots = function(bag)
                return bags[bag] and #bags[bag] or 0
            end,
            GetContainerItemID = function(bag, slot)
                return bags[bag] and bags[bag][slot]
            end,
        },
        ItemLocation = { CreateFromBagAndSlot = function(_, bag, slot)
            return { key = bag .. ":" .. slot }
        end },
        C_Timer = { After = function(_, fn)
            ctx.timers[#ctx.timers + 1] = fn
        end },
    }
    ctx = loadLive("enUS", { env = env })
    ctx.worn, ctx.bags, ctx.bound, ctx.timers = {}, bags, {}, {}
    function ctx.expire()
        local due = ctx.timers
        ctx.timers = {}
        for _, fn in ipairs(due) do
            fn()
        end
    end
    ctx.env.C_Item.IsBound = function(loc)
        return ctx.bound[loc.key] == true
    end
    ctx.items[70] = { "INVTYPE_2HWEAPON", 2, 20 }
    ctx.cache[70] = { "Strong Pole", nil, 2, 30, 1 }
    ctx.tips[70] = { "Strong Pole", ctx.strength(99) }
    ctx.items[901] = { "INVTYPE_2HWEAPON", 2, 20 }
    ctx.items[902] = { "INVTYPE_WEAPON", 2, 7 }
    local instant = ctx.env.C_Item.GetItemInfoInstant
    ctx.env.C_Item.GetItemInfoInstant = function(id)
        local got, a, b, equipLoc, _, classID, subclassID = instant(id)
        return got, a, b, equipLoc, "icon" .. tostring(id), classID, subclassID
    end
    ctx.Rod = ctx.addon.Rod
    return ctx
end

-- Returns Rod.Macro()'s text and icon as one string.
local function rodMacro(Rod)
    local text, icon = Rod.Macro()
    return tostring(text) .. " | " .. tostring(icon)
end

do
    local ctx = loadRod()
    local Rod = ctx.Rod
    check("rod: a fishing pole is a rod", Rod.IsRod(10), true)
    check("rod: a sword is not a rod", Rod.IsRod(7), false)
    check("rod: a fishing pole not loaded yet is a rod", Rod.IsRod(901), true)
    check("rod: an item not loaded yet is not a rod", Rod.IsRod(900), false)
    check("rod: an unknown item is not a rod", Rod.IsRod(999), false)
    check("rod: no rod finds nothing", tostring(Rod.Find()), "nil")
    check("rod: no rod has no macro", rodMacro(Rod), "nil | nil")
    check("rod: no rod is not fishing", Rod.Fishing(), false)
end

do
    local ctx = loadRod()
    local Rod = ctx.Rod
    ctx.worn[16], ctx.worn[17] = 7, 14
    ctx.bags[0] = { 9, 10 }
    Rod.Remember()
    local id, worn = Rod.Find()
    check("rod: a bag rod is found, not worn", tostring(id) .. " " .. tostring(worn), "10 false")
    check("rod: a bag rod with a sword worn equips the rod", rodMacro(Rod), "/equipslot 16 item:10 | icon10")
    check("rod: nothing to put back while not fishing", tostring(Rod.Back()), "nil")
    ctx.worn[16], ctx.worn[17] = 10, nil
    ctx.bags[0] = { 9, 7, 14 }
    Rod.Remember()
    id, worn = Rod.Find()
    check("rod: a worn rod is found worn", tostring(id) .. " " .. tostring(worn), "10 true")
    check("rod: the worn rod is fishing", Rod.Fishing(), true)
    check("rod: a worn rod puts the sword and off hand back", rodMacro(Rod),
        "/equipslot 16 item:7\n/equipslot 17 item:14 | icon7")
    ctx.worn[16] = nil
    ctx.bags[0] = { 9, 7, 14, 10 }
    Rod.Remember()
    ctx.worn[16] = 10
    check("rod: an empty main hand never overwrites", rodMacro(Rod),
        "/equipslot 16 item:7\n/equipslot 17 item:14 | icon7")
end

do
    local ctx = loadRod()
    local Rod = ctx.Rod
    ctx.worn[16], ctx.worn[17] = 7, 14
    Rod.Remember()
    ctx.worn[16], ctx.worn[17] = 10, nil
    ctx.bags[0] = { 7, 14 }
    Rod.Restoring()
    ctx.worn[16] = 7
    ctx.bags[0] = { 14, 10 }
    Rod.Remember()
    ctx.worn[16] = 10
    ctx.bags[0] = { 7, 14 }
    check("rod: an empty off hand seen mid-restore keeps the off hand", rodMacro(Rod),
        "/equipslot 16 item:7\n/equipslot 17 item:14 | icon7")
end

do
    local ctx = loadRod()
    local Rod = ctx.Rod
    ctx.worn[16], ctx.worn[17] = 7, 14
    Rod.Remember()
    ctx.worn[17] = nil
    ctx.bags[0] = { 14, 10 }
    Rod.Remember()
    ctx.worn[16] = 10
    ctx.bags[0] = { 14, 7 }
    check("rod: an off hand taken off is not put back", rodMacro(Rod), "/equipslot 16 item:7 | icon7")
end

do
    local ctx = loadRod()
    local Rod = ctx.Rod
    ctx.worn[16], ctx.worn[17] = 7, 14
    Rod.Remember()
    Rod.Restoring()
    ctx.expire()
    ctx.worn[17] = nil
    Rod.Remember()
    ctx.worn[16] = 10
    ctx.bags[0] = { 14, 7 }
    check("rod: an off hand taken off after the restore window is forgotten", rodMacro(Rod),
        "/equipslot 16 item:7 | icon7")
end

do
    local ctx = loadRod()
    local Rod = ctx.Rod
    ctx.worn[16], ctx.worn[17] = 7, 14
    Rod.Remember()
    Rod.Restoring()
    ctx.worn[16], ctx.worn[17] = 15, nil
    Rod.Remember()
    ctx.worn[16] = 10
    ctx.bags[0] = { 14, 7, 15 }
    check("rod: a two-hander forgets the off hand even mid-restore", rodMacro(Rod), "/equipslot 16 item:15 | icon15")
end

do
    local ctx = loadRod()
    local Rod = ctx.Rod
    ctx.worn[16] = 10
    ctx.bags[0] = { 7, 15, 70 }
    check("rod: no soulbound weapon, nothing to put back", rodMacro(Rod), "nil | nil")
    ctx.bound["0:1"], ctx.bound["0:3"] = true, true
    check("rod: the fallback is a soulbound usable weapon, never a fishing pole", rodMacro(Rod),
        "/equipslot 16 item:7 | icon7")
    ctx.bound["0:2"] = true
    check("rod: the fallback is the highest-scored weapon", rodMacro(Rod), "/equipslot 16 item:15 | icon15")
    ctx.items[71] = { "INVTYPE_WEAPON", 2, 7 }
    ctx.cache[71] = { "Plated Sword", nil, 2, 20, 1 }
    ctx.tips[71] = { "Plated Sword", ctx.strength(29), "100 Armor" }
    ctx.bags[0] = { 15, 71 }
    ctx.bound["0:1"], ctx.bound["0:2"] = true, true
    check("rod: a score tie goes to more armor", rodMacro(Rod), "/equipslot 16 item:71 | icon71")
    ctx.bags[0] = { 71, 15 }
    check("rod: the armor tie-break does not depend on bag order", rodMacro(Rod), "/equipslot 16 item:71 | icon71")
    ctx.env.C_Item.IsBound = nil
    check("rod: no C_Item.IsBound, no fallback", rodMacro(Rod), "nil | nil")
end

do
    local ctx = loadRod()
    local Rod = ctx.Rod
    ctx.worn[16] = 10
    ctx.bags[0] = { 7 }
    ctx.bound["0:1"] = true
    ctx.env.ItemLocation = nil
    check("rod: no ItemLocation, no fallback", rodMacro(Rod), "nil | nil")
end

do
    local ctx = loadRod()
    local Rod = ctx.Rod
    ctx.worn[16] = 10
    ctx.bags[0] = { 7 }
    ctx.bound["0:1"] = true
    ctx.tips[7] = nil
    check("rod: a weapon with no score yet is no fallback", rodMacro(Rod), "nil | nil")
end

do
    local ctx = loadRod()
    local Rod = ctx.Rod
    ctx.worn[16], ctx.worn[17] = 7, 14
    Rod.Remember()
    ctx.worn[16], ctx.worn[17] = 10, nil
    ctx.bags[0] = { 15, 14 }
    ctx.bound["0:1"] = true
    check("rod: a remembered sword no longer in the bags falls back", rodMacro(Rod), "/equipslot 16 item:15 | icon15")
end

do
    local ctx = loadRod()
    local Rod = ctx.Rod
    ctx.worn[16] = 902
    Rod.Remember()
    ctx.worn[16] = 901
    ctx.bags[0] = { 902 }
    check("rod: an uncached worn sword is remembered", rodMacro(Rod), "/equipslot 16 item:902 | icon902")
    local C_Item = ctx.env.C_Item
    ctx.env.C_Item = nil
    check("rod: no C_Item, no rod", Rod.IsRod(10), false)
    ctx.env.C_Item = C_Item
end

-- Fishing rod button (U2, D1, D3, D4): one secure button left of the bag row while the layout is on and a rod is owned.

-- Loads loadBags() with the Fishing rod APIs: ctx.worn[inv] = id for GetInventoryItemID, ctx.content[bag] listing
-- item ids, item 10 a fishing pole, 7 a sword, 14 an off-hand sword (icons "icon<id>", names "Item <id>").
-- ctx.button() is TandemRodButton; ctx.calls logs its SetAttribute/SetPoint/Show/Hide calls once ctx.watch() ran.
local ROD_ITEMS = {
    [7] = { "INVTYPE_WEAPON", 2, 7 }, [10] = { "INVTYPE_2HWEAPON", 2, 20 }, [14] = { "INVTYPE_WEAPONOFFHAND", 2, 7 },
}
local function loadRodButton(opts)
    opts = opts or {}
    local fn = function() end
    local ctx
    local env = {
        GetInventoryItemID = function(_, inv) return ctx.worn[inv] end,
        SecureActionButtonMixin = {}, SecureCmdList = { EQUIP_TO_SLOT = fn }, EquipItemByName = fn,
        C_Item = {
            GetItemInfoInstant = function(id)
                local it = ROD_ITEMS[id]
                if it then
                    return id, nil, nil, it[1], "icon" .. id, it[2], it[3]
                end
            end,
            GetItemInfo = function(id)
                if ROD_ITEMS[id] then
                    return "Item " .. id, nil, 2, 10, 1
                end
            end,
        },
    }
    for k, v in pairs(opts.env or {}) do
        env[k] = v
    end
    ctx = loadBags({ env = env, locale = opts.locale })
    ctx.worn, ctx.content, ctx.calls = {}, { [0] = {} }, {}
    ctx.env.C_Container.GetContainerItemID = function(bag, slot)
        return ctx.content[bag] and ctx.content[bag][slot]
    end
    local slots = ctx.env.C_Container.GetContainerNumSlots
    ctx.env.C_Container.GetContainerNumSlots = function(bag)
        return math.max(slots(bag), ctx.content[bag] and #ctx.content[bag] or 0)
    end
    function ctx.button()
        for _, w in ipairs(ctx.ui.widgets) do
            if w.name == "TandemRodButton" then
                return w
            end
        end
    end
    function ctx.watch()
        local b = ctx.button()
        for _, method in ipairs({ "SetAttribute", "SetPoint", "Show", "Hide" }) do
            local orig = WIDGET[method]
            b[method] = function(self, ...)
                ctx.calls[#ctx.calls + 1] = method
                return orig(self, ...)
            end
        end
    end
    return ctx
end

local function rodState(b)
    return table.concat({ tostring(b.shown), tostring(b.attrs and b.attrs.type),
        tostring(b.attrs and b.attrs.macrotext), tostring(b.icon.texture) }, " | ")
end

do
    local ctx = loadRodButton()
    ctx.worn[16], ctx.worn[17] = 7, 14
    ctx.content[0] = { 10 }
    ctx.fire("PLAYER_LOGIN")
    local b = ctx.button()
    check("rod button: made at login as a secure button on UIParent", tostring(b ~= nil) .. " " .. b.kind .. " "
        .. tostring(b.template) .. " " .. tostring(b.parent == ctx.env.UIParent) .. " " .. b.width .. "x" .. b.height,
        "true Button SecureActionButtonTemplate true 28x28")
    check("rod button: clicks registered on up only", table.concat(b.clicks, " "), "AnyUp")
    check("rod button: hidden while the layout is off", b.shown, false)
    ctx.run("layout on")
    check("rod button: shown with the equip macro", rodState(b),
        "true | macro | /equipslot 16 item:10 | icon10")
    check("rod button: fires on mouse-up whatever ActionButtonUseKeyDown says", b.attrs.useOnKeyDown, false)
    local p = b.points[1]
    check("rod button: anchored to UIParent left of the bag row", #b.points .. " " .. table.concat({ p[1],
        tostring(p[2] == ctx.env.UIParent), p[3], p[4], p[5] }, " "), "1 BOTTOMRIGHT true BOTTOMRIGHT -76 8")
    check("rod button: never parented or anchored to the bag row",
        tostring(b.parent == ctx.row()) .. " " .. tostring(p[2] == ctx.row()), "false false")
    ctx.bags[3] = { 20, 7, 8 }
    ctx.fire("BAG_UPDATE_DELAYED")
    check("rod button: moves left as the bag row grows", b.points[1][4], -76)

    b.scripts.OnEnter(b)
    check("rod button: tooltip to equip the rod", ctx.tip.title .. " / " .. texts(ctx.tip),
        "Fishing rod / Equip Item 10 / Click to equip your fishing rod")
    ctx.bags[0][2], ctx.bags[1][2], ctx.bags[2][2] = 0, 0, 0
    b.scripts.OnEnter(b)
    check("rod button: bags full with an off hand worn", texts(ctx.tip),
        "Equip Item 10 / Bags full: no room for your off hand / Click to equip your fishing rod")
    check("rod button: the bags-full line is red", colour(ctx.tip.lines[2]), "1,0.1,0.1")
    ctx.worn[17] = nil
    b.scripts.OnEnter(b)
    check("rod button: no off hand, no bags-full line", texts(ctx.tip),
        "Equip Item 10 / Click to equip your fishing rod")
    ctx.worn[17] = 14
    ctx.bags[2][2] = 3
    b.scripts.OnEnter(b)
    check("rod button: a free general slot, no bags-full line", texts(ctx.tip),
        "Equip Item 10 / Click to equip your fishing rod")
    ctx.bags[2][2] = 0
    b.scripts.OnEnter(b)
    check("rod button: a profession bag's free slots do not count", texts(ctx.tip):match("Bags full") ~= nil, true)

    ctx.worn[16], ctx.worn[17] = 10, nil
    ctx.content[0] = { 7, 14 }
    ctx.fire("PLAYER_EQUIPMENT_CHANGED")
    check("rod button: rod worn puts the weapons back", rodState(b),
        "true | macro | /equipslot 16 item:7\n/equipslot 17 item:14 | icon7")
    b.scripts.OnEnter(b)
    check("rod button: tooltip to put the weapons back", texts(ctx.tip),
        "Put back Item 7 + Item 14 / Click to put your weapons back")

    ctx.watch()
    ctx.state.combat = true
    ctx.worn[16], ctx.worn[17] = 7, 14
    ctx.content[0] = { 10 }
    ctx.fire("PLAYER_EQUIPMENT_CHANGED")
    ctx.fire("BAG_UPDATE_DELAYED")
    ctx.content[0] = {}
    ctx.fire("BAG_UPDATE_DELAYED")
    check("rod button: nothing changed in combat", #ctx.calls .. " " .. rodState(b),
        "0 true | macro | /equipslot 16 item:7\n/equipslot 17 item:14 | icon7")
    b.scripts.OnEnter(b)
    check("rod button: in-combat tooltip note", ctx.tip.lines[#ctx.tip.lines].text,
        "In combat the button runs the swap it showed before combat")
    ctx.state.combat = false
    ctx.fire("PLAYER_REGEN_ENABLED")
    check("rod button: the rod gone hides it when combat ends", b.shown, false)
    ctx.calls = {}
    ctx.fire("PLAYER_REGEN_ENABLED")
    check("rod button: nothing pending, nothing applied", #ctx.calls, 0)

    ctx.content[0] = { 10 }
    ctx.fire("BAG_UPDATE_DELAYED")
    check("rod button: shown again with a rod back in the bags", b.shown, true)
    ctx.run("layout off")
    check("rod button: hidden when the layout is off", b.shown, false)
    ctx.state.combat = true
    ctx.calls = {}
    ctx.run("layout on")
    ctx.state.combat = false
    ctx.fire("PLAYER_REGEN_ENABLED")
    check("rod button: the layout turned on in combat shows it after", b.shown, true)
end

do
    local ctx = loadRodButton()
    ctx.worn[16] = 10
    ctx.content[0] = {}
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    local b = ctx.button()
    check("rod button: worn rod with nothing to put back still shows", rodState(b), "true | macro | nil | icon10")
    b.scripts.OnEnter(b)
    check("rod button: asks to equip a weapon", texts(ctx.tip), "Equip your weapon")
end

do
    local ctx = loadRodButton()
    local full = ctx.env.C_Item.GetItemInfo
    ctx.env.C_Item.GetItemInfo = function(id)
        if id ~= 10 then
            return full(id)
        end
    end
    ctx.worn[16] = 7
    ctx.content[0] = { 10 }
    ctx.run("layout on")
    ctx.fire("PLAYER_LOGIN")
    local b = ctx.button()
    check("rod button: an uncached bag rod shows at login", rodState(b),
        "true | macro | /equipslot 16 item:10 | icon10")
    ctx.watch()
    ctx.env.C_Item.GetItemInfo = full
    ctx.fire("GET_ITEM_INFO_RECEIVED", 10, true)
    check("rod button: item info arriving refreshes it", table.concat(ctx.calls, " "):match("Show") ~= nil, true)
end

do
    local timers = {}
    local ctx = loadRodButton({ env = { C_Timer = { After = function(_, fn)
        timers[#timers + 1] = fn
    end } } })
    ctx.content[0] = { 10 }
    ctx.run("layout on")
    ctx.fire("PLAYER_LOGIN")
    ctx.watch()
    local updates = 0
    local b = ctx.button()
    local show = b.Show
    b.Show = function(self, ...)
        updates = updates + 1
        return show(self, ...)
    end
    for i = 1, 50 do
        ctx.fire("GET_ITEM_INFO_RECEIVED", i, true)
    end
    check("rod button: item info events wait for the next frame", updates, 0)
    local due = timers
    timers = {}
    for _, fn in ipairs(due) do
        fn()
    end
    check("rod button: many item info events run one update", updates, 1)
    ctx.fire("GET_ITEM_INFO_RECEIVED", 10, true)
    check("rod button: a later item info event schedules again", #timers, 1)
end

do
    local ctx = loadRodButton()
    local restoring = 0
    ctx.worn[16] = 10
    ctx.content[0] = { 7 }
    ctx.fire("PLAYER_LOGIN")
    ctx.addon.Rod.Restoring = function() restoring = restoring + 1 end
    local b = ctx.button()
    b.scripts.PreClick(b, "LeftButton", true)
    ctx.worn[16] = 7
    b.scripts.PreClick(b, "LeftButton", true)
    check("rod button: PreClick marks only a restore click", restoring, 1)
end

do
    local ctx = loadRodButton()
    ctx.env.EquipItemByName = nil
    ctx.content[0] = { 10 }
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    check("rod button: not ready makes no button", ctx.button(), nil)
    for _, need in ipairs({ "GetInventoryItemID", "InCombatLockdown", "SecureActionButtonMixin", "SecureCmdList" }) do
        local env = checkAPIs()
        env[need] = nil
        check(("fishing rod: not ready without %s"):format(need),
            loadWithDB(nil, "enUS", { env = env }).Check.Ready("Fishing rod"), false)
    end
    local env = checkAPIs()
    env.SecureCmdList, env.SLASH_EQUIP_TO_SLOT1 = nil, "/equipslot"
    env.SecureActionButtonMixin, env.SecureActionButton_OnClick = nil, function() end
    check("fishing rod: ready with the other alternatives",
        loadWithDB(nil, "enUS", { env = env }).Check.Ready("Fishing rod"), true)
    env = checkAPIs()
    env.EquipItemByName, env.C_Item.EquipItemByName = nil, function() end
    check("fishing rod: ready with only C_Item.EquipItemByName",
        loadWithDB(nil, "enUS", { env = env }).Check.Ready("Fishing rod"), true)
    env = checkAPIs()
    check("fishing rod: ready with only the global EquipItemByName",
        env.C_Item.EquipItemByName == nil and loadWithDB(nil, "enUS", { env = env }).Check.Ready("Fishing rod"), true)
    env = checkAPIs()
    env.EquipItemByName = nil
    check("fishing rod: not ready without either EquipItemByName",
        loadWithDB(nil, "enUS", { env = env }).Check.Ready("Fishing rod"), false)
    local addon, printed = loadWithDB(nil, "enUS", { env = checkAPIs() })
    check("check: fishing rod line", runCheck(addon, printed)["Fishing rod"],
        "Fishing rod: ok (GetInventoryItemID ok, C_Container.GetContainerItemID ok, GetContainerItemID missing, "
            .. "C_Container.GetContainerNumFreeSlots ok, GetContainerNumFreeSlots missing, InCombatLockdown ok, "
            .. "SecureActionButton_OnClick missing, SecureActionButtonMixin ok, SecureCmdList.EQUIP_TO_SLOT ok, "
            .. "SlashCmdList.EQUIP_TO_SLOT missing, SLASH_EQUIP_TO_SLOT1 missing, C_Item.EquipItemByName missing, "
            .. "EquipItemByName ok)")
end

do
    local ctx = loadRodButton({ locale = "zhTW" })
    ctx.worn[16], ctx.worn[17] = 7, 14
    ctx.content[0] = { 10 }
    ctx.bags[0][2], ctx.bags[1][2], ctx.bags[2][2] = 0, 0, 0
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    local b = ctx.button()
    b.scripts.OnEnter(b)
    check("zhTW rod button tooltip", ctx.tip.title .. " / " .. texts(ctx.tip),
        "魚竿 / 裝備 Item 10 / 背包已滿：沒有空間放副手 / 點擊裝備魚竿")
end

-- The rod button's debug lines: the check lines at login and on /tandem check, then rod login, layout and update
-- lines while recording, an update logged only when it changed; nothing while off.
local function debugText(env)
    return table.concat(env.TandemDebug and env.TandemDebug.log or {}, "\n")
end

do
    local ctx = loadRodButton()
    ctx.env.TandemDebug = { on = true, log = {} }
    ctx.worn[16], ctx.worn[17] = 7, 14
    ctx.content[0] = { 10 }
    ctx.fire("PLAYER_LOGIN")
    local text = debugText(ctx.env)
    check("rod debug: the fishing rod check line at login",
        text:match("check Fishing rod: ok %(GetInventoryItemID ok, ") ~= nil, true)
    check("rod debug: a probe line at login", text:match("probe LootButton1: missing") ~= nil, true)
    check("rod debug: the login line", text:match("rod login: ready=true button=made CreateFrame=function") ~= nil,
        true)
    ctx.run("layout on")
    local log = ctx.env.TandemDebug.log
    check("rod debug: the layout line", debugText(ctx.env):match("rod layout: on=true") ~= nil, true)
    local last
    for _, line in ipairs(log) do
        last = line:match("rod update: .*$") or last
    end
    check("rod debug: the update line", last,
        "rod update: combat=false on=true rod=10 worn=false macro=/equipslot 16 item:10 shown=true point=-76,8")
    local n = #log
    ctx.fire("BAG_UPDATE_DELAYED")
    check("rod debug: an unchanged update is not logged again", #log, n)
    ctx.worn[16], ctx.worn[17] = 10, nil
    ctx.content[0] = { 7, 14 }
    ctx.fire("PLAYER_EQUIPMENT_CHANGED")
    check("rod debug: the macro's line breaks show as |", log[#log]:match("macro=(.-) shown"),
        "/equipslot 16 item:7|/equipslot 17 item:14")
    n = #log
    ctx.run("check")
    check("rod debug: /tandem check logs the check lines",
        table.concat(log, "\n", n + 1):match("check Fishing rod: ok") ~= nil, true)
end

do
    local ctx = loadRodButton()
    ctx.env.TandemDebug = { on = true, log = {} }
    local create = ctx.env.CreateFrame
    ctx.env.CreateFrame = function(kind, name, parent, template)
        if template == "SecureActionButtonTemplate" then
            error("blocked")
        end
        return create(kind, name, parent, template)
    end
    ctx.fire("PLAYER_LOGIN")
    local text = debugText(ctx.env)
    check("rod debug: a failing CreateFrame logs its error",
        text:match("rod login: CreateFrame failed: .*blocked") ~= nil, true)
    check("rod debug: and no button", text:match("rod login: ready=true button=none") ~= nil, true)
end

do
    local ctx = loadRodButton()
    ctx.content[0] = { 10 }
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    ctx.run("check")
    check("rod debug: nothing logged while off", ctx.env.TandemDebug == nil or #ctx.env.TandemDebug.log == 0, true)
end

-- Fishing macro (U4, D5): the rod button keeps a "Tandem Fishing" character macro the player drags onto a bar.

-- Adds the Fishing macro APIs to a loadRodButton() ctx: ctx.macros lists the character macros { name, icon, body,
-- perCharacter } at indexes 121.. (after the 120 account slots), ctx.account the account macros at 1..; ctx.creates /
-- ctx.edits count CreateMacro / EditMacro calls, ctx.charMacros is GetNumMacros' character count (#macros when nil),
-- ctx.picked the index PickupMacro got. Fishing poles are "Fishing Poles", spell 7620 "Fishing".
local CHAR = 120
local function withMacros(ctx)
    ctx.macros, ctx.account, ctx.creates, ctx.edits = {}, {}, 0, 0
    local env = ctx.env
    local function macro(index)
        if index > CHAR then
            return ctx.macros[index - CHAR]
        end
        return ctx.account[index]
    end
    env.CreateMacro = function(name, icon, body, perCharacter)
        ctx.creates = ctx.creates + 1
        local list = perCharacter and ctx.macros or ctx.account
        list[#list + 1] = { name = name, icon = icon, body = body, perCharacter = perCharacter }
        return #list + (perCharacter and CHAR or 0)
    end
    env.EditMacro = function(index, name, icon, body)
        ctx.edits = ctx.edits + 1
        local m = macro(index)
        m.name, m.icon, m.body = name, icon, body
        return index
    end
    env.GetMacroIndexByName = function(name)
        for i, m in ipairs(ctx.account) do
            if m.name == name then
                return i
            end
        end
        for i, m in ipairs(ctx.macros) do
            if m.name == name then
                return CHAR + i
            end
        end
        return 0
    end
    env.GetMacroInfo = function(index)
        local m = macro(index)
        if m then
            return m.name, m.icon, m.body
        end
    end
    env.GetNumMacros = function()
        return #ctx.account, ctx.charMacros or #ctx.macros
    end
    env.PickupMacro = function(index)
        ctx.picked = index
    end
    env.GetSpellInfo = function(id)
        if id == 7620 then
            return "Fishing", nil, "icon7620"
        end
    end
    env.C_Item.GetItemSubClassInfo = function(class, subclass)
        if class == 2 and subclass == 20 then
            return "Fishing Poles", false
        end
    end
    return ctx
end

local function fishingBody(rod)
    return ("#showtooltip [equipped:Fishing Poles] Fishing; item:%d\n/equip [noequipped:Fishing Poles] item:%d\n"
        .. "/cast [equipped:Fishing Poles] Fishing"):format(rod, rod)
end

ROD_ITEMS[12] = { "INVTYPE_2HWEAPON", 2, 20 }

do
    local ctx = withMacros(loadRodButton())
    ctx.env.TandemDebug = { on = true, log = {} }
    ctx.worn[16] = 7
    ctx.content[0] = { 10 }
    ctx.fire("PLAYER_LOGIN")
    local m = ctx.macros[1]
    check("rod macro: made at login with a rod owned", ctx.creates .. " " .. tostring(m and m.name), "1 Tandem Fishing")
    check("rod macro: a character macro with the question-mark icon",
        tostring(m.perCharacter) .. " " .. m.icon, "true INV_Misc_QuestionMark")
    check("rod macro: the body equips the rod and casts Fishing", m.body, fishingBody(10))
    check("rod macro: the made line is logged",
        debugText(ctx.env):match("rod macro: created index=121 body=#showtooltip") ~= nil, true)
    ctx.fire("BAG_UPDATE_DELAYED")
    ctx.fire("PLAYER_EQUIPMENT_CHANGED")
    check("rod macro: an unchanged body is never edited", ctx.creates .. " " .. ctx.edits, "1 0")
    ctx.content[0] = {}
    ctx.fire("BAG_UPDATE_DELAYED")
    check("rod macro: no rod now keeps the last rod seen", ctx.edits .. " " .. ctx.macros[1].body,
        "0 " .. fishingBody(10))
    ctx.content[0] = { 12 }
    ctx.fire("BAG_UPDATE_DELAYED")
    check("rod macro: another rod edits the body", ctx.edits .. " " .. ctx.macros[1].body, "1 " .. fishingBody(12))
    check("rod macro: the edit line is logged",
        debugText(ctx.env):match("rod macro: edited index=121 body=") ~= nil, true)

    ctx.state.combat = true
    ctx.content[0] = { 10 }
    ctx.fire("BAG_UPDATE_DELAYED")
    check("rod macro: never edited in combat", ctx.edits .. " " .. ctx.macros[1].body, "1 " .. fishingBody(12))
    ctx.state.combat = false
    ctx.fire("PLAYER_REGEN_ENABLED")
    check("rod macro: the edit lands when combat ends", ctx.edits .. " " .. ctx.macros[1].body, "2 " .. fishingBody(10))
    check("rod macro: one macro only", #ctx.macros, 1)

    local b = ctx.button()
    check("rod macro: the button drags with the left button", table.concat(b.drag or {}, " "), "LeftButton")
    check("rod macro: the button still clicks on mouse-up", table.concat(b.clicks, " "), "AnyUp")
    local preClicks = 0
    local preClick = b.scripts.PreClick
    b.scripts.PreClick = function(...)
        preClicks = preClicks + 1
        return preClick(...)
    end
    ctx.state.combat = true
    b.scripts.OnDragStart(b, "LeftButton")
    check("rod macro: no drag in combat", ctx.picked, nil)
    ctx.state.combat = false
    b.scripts.OnDragStart(b, "LeftButton")
    check("rod macro: drag picks the macro up", ctx.picked, 121)
    ctx.macros, ctx.picked = {}, nil
    b.scripts.OnDragStart(b, "LeftButton")
    check("rod macro: a deleted macro is made again on drag", ctx.creates .. " " .. tostring(ctx.picked), "2 121")
    check("rod macro: a drag never runs the swap", preClicks .. " " .. tostring(b.attrs.useOnKeyDown) .. " "
        .. table.concat(b.clicks, " "), "0 false AnyUp")

    ctx.run("layout on")
    check("rod macro: the swap stays the button's click", b.attrs.macrotext, "/equipslot 16 item:10")
    b.scripts.OnEnter(b)
    check("rod macro: the tooltip says to drag", texts(ctx.tip),
        "Equip Item 10 / Click to equip your fishing rod / Drag to place the fishing macro on your action bar")
    ctx.state.combat = true
    b.scripts.OnEnter(b)
    check("rod macro: no drag line in combat", texts(ctx.tip),
        "Equip Item 10 / Click to equip your fishing rod / In combat the button runs the swap it showed before combat")
    ctx.state.combat = false
end

do
    local ctx = loadRodButton()
    ctx.content[0] = { 10 }
    ctx.state.combat = true
    ctx.fire("PLAYER_LOGIN")
    local b = ctx.button()
    check("rod button: made in combat, no attribute yet", tostring(b.attrs and b.attrs.useOnKeyDown), "nil")
    ctx.state.combat = false
    ctx.fire("PLAYER_REGEN_ENABLED")
    check("rod button: made in combat fires on mouse-up after combat", b.attrs and b.attrs.useOnKeyDown, false)
end

do
    local ctx = withMacros(loadRodButton())
    ctx.account[1] = { name = "Tandem Fishing", icon = "INV_Misc_QuestionMark", body = "account", perCharacter = false }
    ctx.content[0] = { 10 }
    ctx.fire("PLAYER_LOGIN")
    check("rod macro: an account macro of that name is not used", ctx.creates .. " " .. ctx.edits .. " "
        .. ctx.account[1].body, "1 0 account")
    check("rod macro: the character macro is made beside it", ctx.macros[1] and ctx.macros[1].body, fishingBody(10))
    ctx.content[0] = { 12 }
    ctx.fire("BAG_UPDATE_DELAYED")
    check("rod macro: the character macro is found behind the account one", ctx.creates .. " " .. ctx.edits .. " "
        .. ctx.macros[1].body .. " " .. ctx.account[1].body, "1 1 " .. fishingBody(12) .. " account")
    local b = ctx.button()
    b.scripts.OnDragStart(b, "LeftButton")
    check("rod macro: drag picks the character macro", ctx.picked, 121)
end

do
    local ctx = withMacros(loadRodButton())
    ctx.env.TandemDebug = { on = true, log = {} }
    ctx.charMacros = 18
    ctx.content[0] = { 10 }
    ctx.fire("PLAYER_LOGIN")
    check("rod macro: full character slots make no macro", ctx.creates .. " " .. #ctx.macros, "0 0")
    check("rod macro: full slots are logged",
        debugText(ctx.env):match("rod macro: skipped: character macros full %(18/18%)") ~= nil, true)
    local b = ctx.button()
    b.scripts.OnDragStart(b, "LeftButton")
    check("rod macro: full slots, nothing to drag", ctx.picked, nil)
    ctx.run("layout on")
    b.scripts.OnEnter(b)
    check("rod macro: the tooltip says the slots are full", texts(ctx.tip),
        "Equip Item 10 / Click to equip your fishing rod / Character macros full: no room for the fishing macro")
    check("rod macro: the full line is red", colour(ctx.tip.lines[3]), "1,0.1,0.1")
    ctx.charMacros = 17
    ctx.fire("BAG_UPDATE_DELAYED")
    check("rod macro: a slot freed makes it", ctx.creates, 1)
end

do
    local ctx = withMacros(loadRodButton())
    ctx.env.TandemDebug = { on = true, log = {} }
    ctx.fire("PLAYER_LOGIN")
    check("rod macro: no rod seen, no macro made", ctx.creates, 0)
    check("rod macro: no rod seen is logged", debugText(ctx.env):match("rod macro: skipped: no rod seen") ~= nil, true)

    ctx = withMacros(loadRodButton())
    ctx.macros[1] = { name = "Tandem Fishing", icon = "INV_Misc_QuestionMark", body = "old", perCharacter = true }
    ctx.fire("PLAYER_LOGIN")
    check("rod macro: no rod ever seen uses the Fishing Pole", ctx.edits .. " " .. ctx.macros[1].body,
        "1 " .. fishingBody(6256))
end

do
    local ctx = withMacros(loadRodButton())
    ctx.env.TandemDebug = { on = true, log = {} }
    ctx.env.C_Item.GetItemSubClassInfo = nil
    ctx.env.GetItemSubClassInfo = function() return nil end
    ctx.content[0] = { 10 }
    ctx.fire("PLAYER_LOGIN")
    check("rod macro: no localized pole name, no macro", ctx.creates, 0)
    check("rod macro: the missing names are logged",
        debugText(ctx.env):match("rod macro: skipped: no localized names %(pole=nil fishing=Fishing%)") ~= nil, true)
end

do
    local ctx = withMacros(loadRodButton())
    ctx.env.GetSpellInfo = nil
    ctx.env.C_Spell = { GetSpellInfo = function(id)
        return id == 7620 and { name = "Fishing", spellID = 7620 } or nil
    end }
    ctx.content[0] = { 10 }
    ctx.fire("PLAYER_LOGIN")
    check("rod macro: C_Spell.GetSpellInfo's name is used", ctx.macros[1] and ctx.macros[1].body, fishingBody(10))
end

do
    local ctx = withMacros(loadRodButton())
    ctx.env.CreateMacro = nil
    ctx.content[0] = { 10 }
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    local b = ctx.button()
    check("rod macro: no macro API keeps the swap button", rodState(b), "true | macro | /equipslot 16 item:10 | icon10")
    check("rod macro: no macro API, no drag", tostring(b.drag) .. " " .. tostring(b.scripts.OnDragStart), "nil nil")
    b.scripts.OnEnter(b)
    check("rod macro: no macro API, no drag line", texts(ctx.tip), "Equip Item 10 / Click to equip your fishing rod")
end

do
    for _, need in ipairs({ "CreateMacro", "EditMacro", "GetMacroIndexByName", "GetMacroInfo", "PickupMacro",
        "GetNumMacros" }) do
        local env = checkAPIs()
        env[need] = nil
        check(("fishing macro: not ready without %s"):format(need),
            loadWithDB(nil, "enUS", { env = env }).Check.Ready("Fishing macro"), false)
    end
    local env = checkAPIs()
    env.GetItemSubClassInfo, env.C_Item.GetItemSubClassInfo = nil, function() end
    env.C_Spell, env.GetSpellInfo = nil, function() end
    check("fishing macro: ready with the other alternatives",
        loadWithDB(nil, "enUS", { env = env }).Check.Ready("Fishing macro"), true)
    env = checkAPIs()
    env.GetItemSubClassInfo = nil
    check("fishing macro: not ready without a subclass name",
        loadWithDB(nil, "enUS", { env = env }).Check.Ready("Fishing macro"), false)
    env = checkAPIs()
    env.CreateMacro = nil
    check("fishing macro: the rod button stays ready without it",
        loadWithDB(nil, "enUS", { env = env }).Check.Ready("Fishing rod"), true)
end

do
    local ctx = withMacros(loadRodButton({ locale = "zhTW" }))
    ctx.content[0] = { 10 }
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    local b = ctx.button()
    b.scripts.OnEnter(b)
    check("zhTW rod macro drag line", ctx.tip.lines[#ctx.tip.lines].text, "拖曳即可把釣魚巨集放到快捷列")
    ctx = withMacros(loadRodButton({ locale = "zhTW" }))
    ctx.charMacros = 18
    ctx.content[0] = { 10 }
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    b = ctx.button()
    b.scripts.OnEnter(b)
    check("zhTW rod macro full line", ctx.tip.lines[#ctx.tip.lines].text, "角色巨集已滿：沒有空間放釣魚巨集")
end

-- Class macro flyout (U2, D1, D2, D4): one secure button left of the rod button casting the picked class macro, an
-- arrow opening an upward list of the shown entries, each row casting its entry and making it the pick, lit while
-- the player or a party member carries a debuff its entry cures, dragged out as its "Tandem <name>" macro.

-- The main button's OnAttributeChanged runs on every attribute set, as on a real frame.
function WIDGET.SetAttribute(w, key, value)
    w.attrs = w.attrs or {}
    w.attrs[key] = value
    if w.scripts.OnAttributeChanged then
        w.scripts.OnAttributeChanged(w, key, value)
    end
end
function WIDGET.GetAttribute(w, key) return w.attrs and w.attrs[key] end

-- A restricted frame handle on widget w: the methods a secure snippet may call, frame refs from w.refs.
local function handle(w)
    return {
        Show = function() w:Show() end,
        Hide = function() w:Hide() end,
        IsShown = function() return w.shown end,
        SetAttribute = function(_, k, v) w:SetAttribute(k, v) end,
        GetAttribute = function(_, k) return w:GetAttribute(k) end,
        GetFrameRef = function(_, label) return w.refs and w.refs[label] and handle(w.refs[label]) end,
    }
end

-- Runs a restricted snippet with self and owner as handles on the given widgets (loadstring + setfenv on Lua 5.1).
local function runSnippet(code, self, owner)
    local env = { self = handle(self), owner = handle(owner) }
    local chunk
    if setfenv then
        chunk = assert(loadstring(code))
        setfenv(chunk, env)
    else
        chunk = assert(load(code, "snippet", "t", env))
    end
    chunk()
end

-- Loads withMacros(loadRodButton()) as the Shaman "Me": ctx.known[id] for IsPlayerSpell, ctx.party[unit] = name
-- for UnitExists/UnitName, ctx.auras[unit] = { { name, dispelName }, ... } for C_UnitAuras.GetAuraDataByIndex
-- (counted in ctx.auraCalls), ctx.wraps the SecureHandlerWrapScript calls. opts.insecure leaves out the secure
-- handler APIs. ctx.main(), ctx.arrow(), ctx.list() and ctx.row(i) are the flyout's frames; ctx.click(b, button)
-- clicks b as the client would (snippets, PreClick, OnClick, then the macro cast into ctx.cast).
local FLYOUT_SPELLS = { [526] = { "Cure Poison", "icon526" }, [2870] = { "Cure Disease", "icon2870" },
    [17364] = { "Stormstrike", "icon17364" }, [556] = { "Astral Recall", "icon556" },
    [66842] = { "Call of the Elements", "icon66842" }, [66843] = { "Call of the Ancestors", "icon66843" } }
local function loadFlyout(opts)
    opts = opts or {}
    local ctx
    local env = {
        UnitClass = function() return "Shaman", opts.class or "SHAMAN" end,
        IsPlayerSpell = function(id) return ctx.known[id] == true end,
        UnitExists = function(unit) return ctx.party[unit] ~= nil end,
        UnitName = function(unit) return unit == "player" and "Me" or ctx.party[unit] end,
        GetRealmName = function() return "Realm" end,
        C_UnitAuras = { GetAuraDataByIndex = function(unit, i, filter)
            ctx.auraCalls = ctx.auraCalls + 1
            if ctx.auraRaises then
                error("secret")
            end
            local a = filter == "HARMFUL" and ctx.auras[unit] and ctx.auras[unit][i]
            return a and { name = a[1], dispelName = a[2] } or nil
        end },
    }
    if not opts.insecure then
        env.SecureHandler_OnClick = function() end
        env.SecureHandlerSetFrameRef = function(frame, label, ref)
            frame.refs = frame.refs or {}
            frame.refs[label] = ref
        end
        env.SecureHandlerWrapScript = function(frame, script, header, pre)
            local into = tostring(frame.name):match("^TandemCraft") and ctx.craftWraps or ctx.wraps
            into[#into + 1] = { frame = frame, script = script, header = header, pre = pre }
        end
    end
    for k, v in pairs(opts.env or {}) do
        env[k] = v
    end
    ctx = withMacros(loadRodButton({ env = env, locale = opts.locale }))
    local spellInfo = ctx.env.GetSpellInfo
    ctx.env.GetSpellInfo = function(id)
        local s = FLYOUT_SPELLS[id]
        if s then
            return s[1], nil, s[2]
        end
        return spellInfo(id)
    end
    ctx.known, ctx.party, ctx.auras, ctx.auraCalls, ctx.wraps, ctx.craftWraps = {}, {}, {}, 0, {}, {}
    local function named(name)
        for _, w in ipairs(ctx.ui.widgets) do
            if w.name == name then
                return w
            end
        end
    end
    function ctx.main() return named("TandemClassMacroButton") end
    function ctx.arrow() return named("TandemClassMacroArrow") end
    function ctx.list() return named("TandemClassMacroList") end
    function ctx.row(i) return named("TandemClassMacroRow" .. i) end
    function ctx.click(b, button)
        if b.attrs and b.attrs._onclick then
            runSnippet(b.attrs._onclick, b, b)
        end
        for _, wraps in ipairs({ ctx.wraps, ctx.craftWraps }) do
            for _, w in ipairs(wraps) do
                if w.frame == b and w.script == "OnClick" then
                    runSnippet(w.pre, b, w.header)
                end
            end
        end
        if b.scripts.PreClick then
            b.scripts.PreClick(b, button or "LeftButton")
        end
        if b.scripts.OnClick then
            b.scripts.OnClick(b, button or "LeftButton")
        end
        if b.attrs and b.attrs.type == "macro" then
            ctx.cast = b.attrs.macrotext
        end
    end
    -- The character macro named name, and its index.
    function ctx.macro(name)
        for i, m in ipairs(ctx.macros) do
            if m.name == name then
                return m, CHAR + i
            end
        end
        return nil
    end
    return ctx
end

local CURE_COMBINED = "/cast [btn:2,@mouseover,help,nodead][mod:shift,@mouseover,help,nodead]"
    .. "[btn:2,@target,help][mod:shift,@target,help][btn:2,@player][mod:shift,@player] Cure Disease; "
    .. "[@mouseover,help,nodead][@target,help,nodead][@player] Cure Poison"
local CURE_DESCRIPTION = "Left-click or your key cures poison, right-click or Shift with your key cures disease"
local STORMSTRIKE_CAST = "/targetenemy [noharm][dead]\n/startattack [harm]\n/cast Stormstrike\n/startattack [harm]"

-- The shown rows' entry ids bottom-up, joined by ",".
local function rowIds(ctx)
    local ids = {}
    for i = 1, 5 do
        local r = ctx.row(i)
        if r and r.shown then
            ids[#ids + 1] = tostring(r.attrs.entry)
        end
    end
    return table.concat(ids, ",")
end

local function lit(b)
    return tostring(b.glow.shown) .. " '" .. tostring(b.count.text) .. "'"
end

do
    local ctx = loadFlyout()
    ctx.env.TandemDebug = { on = true, log = {} }
    ctx.known[526], ctx.known[2870] = true, true
    ctx.content[0] = { 10 }
    ctx.fire("PLAYER_LOGIN")
    local main, arrow, list = ctx.main(), ctx.arrow(), ctx.list()
    check("flyout: one secure main button on UIParent", tostring(main ~= nil) .. " " .. main.template .. " "
        .. tostring(main.parent == ctx.env.UIParent) .. " " .. main.width .. "x" .. main.height,
        "true SecureActionButtonTemplate true 28x28")
    local cureButtons = 0
    for _, w in ipairs(ctx.ui.widgets) do
        if w.name and w.name:match("^TandemCureButton") then
            cureButtons = cureButtons + 1
        end
    end
    check("flyout: the old cure buttons are gone", cureButtons, 0)
    check("flyout: the arrow and the list are secure handlers", arrow.template .. " " .. list.template .. " "
        .. tostring(arrow.parent == main) .. " " .. tostring(list.parent == main),
        "SecureHandlerClickTemplate SecureHandlerBaseTemplate true true")
    check("flyout: one secure row per Shaman entry in the list", tostring(ctx.row(14) ~= nil) .. " "
        .. tostring(ctx.row(15) == nil) .. " " .. ctx.row(1).template .. " " .. tostring(ctx.row(1).parent == list),
        "true true SecureActionButtonTemplate true")
    check("flyout: aura events registered once it exists",
        tostring(ctx.frame.registered.UNIT_AURA) .. " " .. tostring(ctx.frame.registered.GROUP_ROSTER_UPDATE),
        "true true")
    check("flyout: hidden while the layout is off", tostring(main.shown) .. " " .. tostring(list.shown),
        "false false")
    ctx.run("layout on")
    check("flyout: shows the picked entry", tostring(main.shown) .. " | " .. main.attrs.type .. " | "
        .. main.attrs.macrotext .. " | " .. main.attrs.entry .. " | " .. main.icon.texture,
        "true | macro | " .. CURE_COMBINED .. " | cure | icon526")
    local p = main.points[1]
    check("flyout: anchored to UIParent where the cure buttons were", #main.points .. " " .. table.concat({ p[1],
        tostring(p[2] == ctx.env.UIParent), p[3], p[4], p[5] }, " "), "1 BOTTOMRIGHT true BOTTOMRIGHT -108 8")
    local keys = { tostring(main.attrs.useOnKeyDown) .. " " .. table.concat(main.clicks, " ") }
    for i = 1, 4 do
        keys[#keys + 1] = tostring(ctx.row(i).attrs.useOnKeyDown) .. " " .. table.concat(ctx.row(i).clicks, " ")
    end
    check("flyout: main and every row click on mouse-up only", table.concat(keys, ", "),
        "false AnyUp, false AnyUp, false AnyUp, false AnyUp, false AnyUp")
    check("flyout: only the known entry has a row", rowIds(ctx), "cure")
    check("flyout: Cure.NextX is left of the main button", ctx.addon.Cure.NextX(), -140)
    ctx.content[0] = {}
    ctx.fire("BAG_UPDATE_DELAYED")
    check("flyout: takes the rod button's place when it hides", main.points[1][4], -76)
    ctx.content[0] = { 10 }
    ctx.fire("BAG_UPDATE_DELAYED")

    ctx.known[17364] = true
    ctx.fire("SPELLS_CHANGED")
    check("flyout: a learned spell adds its row in order", rowIds(ctx), "cure,stormstrike")
    local ys = {}
    for i = 1, 4 do
        local rp = ctx.row(i).points[1]
        ys[i] = rp[1] .. ">" .. tostring(rp[2] == list) .. ":" .. rp[5]
    end
    check("flyout: rows grow upward from the list's bottom", table.concat(ys, " "),
        "BOTTOM>true:0 BOTTOM>true:32 BOTTOM>true:64 BOTTOM>true:96")
    check("flyout: the arrow above the main button, the list above the arrow",
        arrow.points[1][1] .. " " .. tostring(arrow.points[1][2] == main) .. " " .. arrow.points[1][3] .. " "
            .. list.points[1][1] .. " " .. tostring(list.points[1][2] == arrow) .. " " .. list.points[1][3],
        "BOTTOM true TOP BOTTOM true TOP")
    check("flyout: row bodies", ctx.row(1).attrs.macrotext .. " | " .. ctx.row(2).attrs.macrotext,
        CURE_COMBINED .. " | " .. STORMSTRIKE_CAST)
    check("flyout: the secure snippets are wired",
        tostring(arrow.attrs._onclick == ctx.addon.Flyout.SNIPPETS.arrow) .. " "
            .. tostring(arrow.refs.list == list) .. " " .. tostring(list.refs.main == main) .. " " .. #ctx.wraps,
        "true true true 15")
    local wrapped = {}
    for _, w in ipairs(ctx.wraps) do
        wrapped[#wrapped + 1] = (w.frame == main and "main" or tostring(w.frame.name):match("%d+$")) .. ":"
            .. w.script .. ":" .. tostring(w.header == list) .. ":"
            .. tostring(w.pre == ctx.addon.Flyout.SNIPPETS[w.frame == main and "main" or "row"])
    end
    check("flyout: each row and the main button wrapped by the list", table.concat(wrapped, " "),
        "1:OnClick:true:true 2:OnClick:true:true 3:OnClick:true:true 4:OnClick:true:true 5:OnClick:true:true "
            .. "6:OnClick:true:true 7:OnClick:true:true 8:OnClick:true:true 9:OnClick:true:true "
            .. "10:OnClick:true:true 11:OnClick:true:true 12:OnClick:true:true 13:OnClick:true:true "
            .. "14:OnClick:true:true "
            .. "main:OnClick:true:true")

    check("flyout: the list starts closed", list.shown, false)
    ctx.click(arrow)
    check("flyout: the arrow opens the list", list.shown, true)
    ctx.click(arrow)
    check("flyout: and closes it", list.shown, false)
    ctx.click(arrow)
    ctx.click(ctx.row(2))
    check("flyout: a row casts its entry", ctx.cast, STORMSTRIKE_CAST)
    check("flyout: and becomes the pick, closing the list", main.attrs.macrotext .. " | " .. main.attrs.entry
        .. " | " .. main.icon.texture .. " | " .. tostring(list.shown),
        STORMSTRIKE_CAST .. " | stormstrike | icon17364 | false")
    check("flyout: an out-of-combat pick is saved at once", ctx.env.TandemDB.picks["Me"], "stormstrike")
    check("flyout: the pick is logged", debugText(ctx.env):match("flyout pick: stormstrike combat=false") ~= nil,
        true)
    ctx.click(arrow)
    ctx.cast = nil
    ctx.click(main)
    check("flyout: a main click casts the pick and closes the list", ctx.cast .. " | " .. tostring(list.shown),
        STORMSTRIKE_CAST .. " | false")
    ctx.fire("SPELLS_CHANGED")
    check("flyout: an update keeps the saved pick", main.attrs.entry, "stormstrike")

    ctx.state.combat = true
    ctx.fire("PLAYER_REGEN_DISABLED")
    ctx.click(arrow)
    check("flyout: the secure arrow opens the list in combat", list.shown, true)
    ctx.click(ctx.row(1))
    check("flyout: a row picks in combat too", ctx.cast .. " | " .. main.attrs.entry .. " | " .. tostring(list.shown),
        CURE_COMBINED .. " | cure | false")
    check("flyout: an in-combat pick waits for combat's end", ctx.env.TandemDB.picks["Me"], "stormstrike")
    check("flyout: the in-combat pick is logged", debugText(ctx.env):match("flyout pick: cure combat=true") ~= nil,
        true)
    ctx.known[17364] = nil
    ctx.fire("SPELLS_CHANGED")
    check("flyout: rows wait in combat", rowIds(ctx), "cure,stormstrike")
    ctx.state.combat = false
    ctx.fire("PLAYER_REGEN_ENABLED")
    check("flyout: combat's end saves the pick and applies the rows", ctx.env.TandemDB.picks["Me"] .. " | "
        .. rowIds(ctx) .. " | " .. main.attrs.entry, "cure | cure | cure")
    check("flyout: the hidden row's entry is cleared", tostring(ctx.row(2).attrs.entry), "nil")
    ctx.known[17364] = true
    ctx.fire("SPELLS_CHANGED")

    check("flyout: not lit with no debuff", lit(main) .. " " .. lit(ctx.row(1)), "false '' false ''")
    ctx.party.party1 = "Bob"
    ctx.auras.party1 = { { "Weakness", nil }, { "Venom", "Poison" } }
    ctx.fire("UNIT_AURA", "party1")
    check("flyout: the cure row lit by a poison with the count", lit(ctx.row(1)) .. " | " .. lit(ctx.row(2)),
        "true '1' | false ''")
    check("flyout: the main button lit too", lit(main), "true '1'")
    ctx.auras.player = { { "Plague", "Disease" } }
    ctx.fire("UNIT_AURA", "player")
    check("flyout: counts every kind", lit(ctx.row(1)) .. " | " .. lit(main), "true '2' | true '2'")
    ctx.row(1).scripts.OnEnter(ctx.row(1))
    check("flyout: a row's tooltip", ctx.tip.title .. " / " .. texts(ctx.tip), "Cure Poison / Cure Disease / "
        .. CURE_DESCRIPTION .. " / Bob: Venom / Me: Plague / Drag to place this macro on your action bar")
    check("flyout: the description in gold, wrapped",
        colour(ctx.tip.lines[1]) .. " " .. tostring(ctx.tip.lines[1].wrap), "1,0.82,0 true")
    ctx.auras.player = nil
    ctx.fire("UNIT_AURA", "player")
    ctx.row(1).scripts.OnEnter(ctx.row(1))
    check("flyout: the combined entry names both kinds", texts(ctx.tip), CURE_DESCRIPTION .. " / Bob: Venom / No "
        .. "one in your party has a Disease effect / Drag to place this macro on your action bar")
    ctx.row(2).scripts.OnEnter(ctx.row(2))
    check("flyout: an entry without cures has no debuff lines", ctx.tip.title .. " / " .. texts(ctx.tip),
        "Stormstrike / Switches to the nearest enemy when your target is missing, dead or friendly (it may be one "
            .. "not yet fighting), starts attacking and casts Stormstrike / Drag to place this macro on your action "
            .. "bar")
    main.scripts.OnEnter(main)
    check("flyout: the main button's tooltip follows the pick", ctx.tip.title, "Cure Poison / Cure Disease")
    local calls = ctx.auraCalls
    ctx.fire("UNIT_AURA", "target")
    check("flyout: other units' auras read nothing", ctx.auraCalls, calls)

    ctx.state.combat = true
    ctx.fire("UNIT_AURA", "player")
    check("flyout: in combat no aura is read and the hint goes dark",
        tostring(ctx.auraCalls == calls) .. " " .. lit(main) .. " " .. lit(ctx.row(1)), "true false '' false ''")
    ctx.row(1).scripts.OnEnter(ctx.row(1))
    check("flyout: the combat tooltip", texts(ctx.tip), CURE_DESCRIPTION .. " / "
        .. "Party debuffs show again after combat / Drag out of combat to place this macro")
    ctx.row(2).scripts.OnDragStart(ctx.row(2))
    check("flyout: no macro dragged in combat",
        tostring(ctx.picked) .. " " .. tostring(ctx.macro("Tandem Stormstrike")), "nil nil")
    ctx.state.combat = false
    ctx.fire("PLAYER_REGEN_ENABLED")
    check("flyout: combat's end reads the debuffs again", lit(ctx.row(1)), "true '1'")

    ctx.row(2).scripts.OnDragStart(ctx.row(2))
    local m, index = ctx.macro("Tandem Stormstrike")
    check("flyout: dragging a row makes and picks up its macro", tostring(m ~= nil) .. " "
        .. tostring(ctx.picked == index) .. " " .. tostring(m and m.perCharacter), "true true true")
    check("flyout: the dragged macro's body", m.body, "#showtooltip Stormstrike\n" .. STORMSTRIKE_CAST)
    main.scripts.OnDragStart(main)
    local c, ci = ctx.macro("Tandem Cure")
    check("flyout: dragging the main button places the pick's macro", tostring(c and c.body) .. " "
        .. tostring(ctx.picked == ci), "#showtooltip\n" .. CURE_COMBINED .. " true")
    local creates, edits = ctx.creates, ctx.edits
    main.scripts.OnDragStart(main)
    check("flyout: a second drag reuses it", (ctx.creates - creates) .. " " .. (ctx.edits - edits), "0 0")
    m.body = "old"
    ctx.fire("SPELLS_CHANGED")
    check("flyout: an existing macro is refreshed out of combat", m.body .. " " .. (ctx.edits - edits),
        "#showtooltip Stormstrike\n" .. STORMSTRIKE_CAST .. " 1")

    ctx.auras.party1 = { { "Venom", "Poison" } }
    ctx.fire("UNIT_AURA", "party1")
    ctx.auraRaises = true
    ctx.fire("UNIT_AURA", "party1")
    check("flyout: aura data the client keeps from addons lights nothing", lit(main), "false ''")

    ctx.run("layout off")
    check("flyout: hidden with the layout off", main.shown, false)
end

-- A pick saved earlier shows at login; a full macro list says so in the tooltip.
do
    local ctx = loadFlyout()
    ctx.env.TandemDB.picks = { ["Me"] = "stormstrike" }
    ctx.known[526], ctx.known[2870], ctx.known[17364] = true, true, true
    ctx.charMacros = 18
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    local main = ctx.main()
    check("flyout: the saved pick at login", main.attrs.entry .. " | " .. main.attrs.macrotext, "stormstrike | "
        .. STORMSTRIKE_CAST)
    main.scripts.OnDragStart(main)
    main.scripts.OnEnter(main)
    check("flyout: character macros full, none made, tooltip says so", tostring(ctx.macro("Tandem Stormstrike")) .. " "
        .. tostring(ctx.picked) .. " /" .. texts(ctx.tip):match("[^/]*$"),
        "nil nil / Character macros full: no room for this macro")
    ctx.known[66842], ctx.known[66843] = true, true
    ctx.fire("SPELLS_CHANGED")
    local row = ctx.row(2)
    check("flyout: the totems row", tostring(row.attrs.entry), "totems")
    row.scripts.OnDragStart(row)
    row.scripts.OnEnter(row)
    check("flyout: dragging totems with character macros full", tostring(ctx.macro("Tandem Totems")) .. " "
        .. tostring(ctx.picked) .. " /" .. texts(ctx.tip):match("[^/]*$"),
        "nil nil / Character macros full: no room for this macro")
end

-- Without the secure handler APIs the flyout works out of combat only.
do
    local ctx = loadFlyout({ insecure = true })
    ctx.env.TandemDebug = { on = true, log = {} }
    ctx.known[526], ctx.known[2870], ctx.known[17364] = true, true, true
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    local main, arrow, list = ctx.main(), ctx.arrow(), ctx.list()
    check("flyout insecure: plain arrow and list, still a secure main button and rows", tostring(arrow.template)
        .. " " .. tostring(list.template) .. " " .. main.template .. " " .. ctx.row(1).template .. " " .. #ctx.wraps,
        "nil nil SecureActionButtonTemplate SecureActionButtonTemplate 0")
    check("flyout insecure: logged at login", debugText(ctx.env):match("flyout login: class=SHAMAN ready=true "
        .. "secure=false rows=14") ~= nil, true)
    ctx.click(arrow)
    check("flyout insecure: the arrow opens the list out of combat", list.shown, true)
    ctx.click(ctx.row(2))
    check("flyout insecure: a row casts, picks and closes out of combat", ctx.cast .. " | " .. main.attrs.entry
        .. " | " .. tostring(list.shown) .. " | " .. ctx.env.TandemDB.picks["Me"],
        STORMSTRIKE_CAST .. " | stormstrike | false | stormstrike")
    ctx.click(arrow)
    ctx.fire("PLAYER_REGEN_DISABLED")
    check("flyout insecure: entering combat closes the list", list.shown, false)
    ctx.state.combat = true
    ctx.click(arrow)
    check("flyout insecure: the arrow does nothing in combat", list.shown, false)
    arrow.scripts.OnEnter(arrow)
    check("flyout insecure: the arrow's combat tooltip", ctx.tip.title .. " / " .. texts(ctx.tip),
        "Class macros / Choosing waits until combat ends")
    list:Show()
    ctx.click(ctx.row(1))
    check("flyout insecure: a row clicked in combat casts but does not pick", ctx.cast .. " | " .. main.attrs.entry,
        CURE_COMBINED .. " | stormstrike")
    check("flyout insecure: the skipped pick is logged",
        debugText(ctx.env):match("flyout pick: cure combat=true skipped") ~= nil, true)
    ctx.state.combat = false
    ctx.fire("PLAYER_REGEN_ENABLED")
    check("flyout insecure: the pick stays after combat", ctx.env.TandemDB.picks["Me"], "stormstrike")
end

-- The recall row (D2, D3): casts but never picks; its body follows Astral Recall's cooldown, switched by
-- Flyout.Update only when the state changes, only out of combat, and back when the cooldown ends. In combat every
-- body with a Hearthstone in the bags shows and uses it; with none, the body has no combat clause.
local RECALL_SPELL_CAST = "/use [combat][btn:2] item:6948\n/cast [combat] Astral Recall\n"
    .. "/cast [nocombat,nobtn:2] Astral Recall"
local RECALL_SPELL = "#showtooltip [combat] item:6948; Astral Recall\n" .. RECALL_SPELL_CAST
local RECALL_ITEM = "#showtooltip item:6948\n/use item:6948"
local RECALL_UNKNOWN_CAST = "/use [combat][btn:2] item:6948\n/cast [nobtn:2] Astral Recall\n"
    .. "/use [nocombat,nobtn:2] item:6948"
local RECALL_UNKNOWN = "#showtooltip [combat] item:6948; Astral Recall\n" .. RECALL_UNKNOWN_CAST
local RECALL_NONE = "#showtooltip Astral Recall\n/use [btn:2] item:6948; Astral Recall"
local function loadRecallFlyout(opts)
    opts = opts or {}
    local ctx
    local env = {
        GetTime = function() return ctx.now end,
        GetSpellCooldown = function(id)
            if id == 556 then
                return ctx.cd[1], ctx.cd[2], 1
            end
        end,
        GetItemCount = function(id) return id == 6948 and 1 or 0 end,
        GetItemIcon = function(id) return id == 6948 and "icon6948" or nil end,
        issecretvalue = function(v) return v == "S" end,
        C_Timer = { After = function(delay, fn)
            ctx.timers[#ctx.timers + 1] = { delay, fn }
        end },
    }
    ctx = loadFlyout({ env = env, insecure = opts.insecure })
    ctx.now, ctx.cd, ctx.timers, ctx.updates = 100, { 0, 0 }, {}, 0
    local update = ctx.addon.Flyout.Update
    ctx.addon.Flyout.Update = function(...)
        ctx.updates = ctx.updates + 1
        return update(...)
    end
    -- Runs the timers queued so far with a delay up to max (every one when nil); later ones wait.
    function ctx.drain(max)
        local now, later = ctx.timers, {}
        ctx.timers = later
        for _, t in ipairs(now) do
            if max == nil or t[1] <= max then
                t[2]()
            else
                later[#later + 1] = t
            end
        end
    end
    return ctx
end

do
    local ctx = loadRecallFlyout()
    ctx.env.TandemDebug = { on = true, log = {} }
    ctx.known[526], ctx.known[2870], ctx.known[556] = true, true, true
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    ctx.drain()
    local main, arrow, list, row = ctx.main(), ctx.arrow(), ctx.list(), ctx.row(2)
    check("recall flyout: the cooldown event is registered", ctx.frame.registered.SPELL_UPDATE_COOLDOWN, true)
    check("recall flyout: a recall row, not the pick", rowIds(ctx) .. " | " .. main.attrs.entry .. " | "
        .. tostring(row.attrs.nopick) .. " | " .. tostring(ctx.row(1).attrs.nopick),
        "cure,recall | cure | true | nil")
    check("recall flyout: ready, left casts Astral Recall, right uses the Hearthstone", row.attrs.type .. " | "
        .. row.attrs.macrotext, "macro | " .. RECALL_SPELL_CAST)
    ctx.click(arrow)
    ctx.click(row, "RightButton")
    check("recall flyout: a row click casts and closes, the pick stays", ctx.cast .. " | " .. tostring(list.shown)
        .. " | " .. main.attrs.entry .. " | " .. main.attrs.macrotext .. " | " .. tostring(ctx.env.TandemDB.picks
        and ctx.env.TandemDB.picks["Me"]), RECALL_SPELL_CAST .. " | false | cure | " .. CURE_COMBINED .. " | nil")

    local before = ctx.updates
    ctx.cd = { 100, 1.5 }
    ctx.fire("SPELL_UPDATE_COOLDOWN")
    ctx.fire("SPELL_UPDATE_COOLDOWN")
    ctx.drain()
    check("recall flyout: a global cooldown updates nothing", ctx.updates - before, 0)
    ctx.cd = { 100, 900 }
    ctx.fire("SPELL_UPDATE_COOLDOWN")
    ctx.fire("SPELL_UPDATE_COOLDOWN")
    ctx.fire("SPELL_UPDATE_COOLDOWN")
    check("recall flyout: coalesced to one check per frame", #ctx.timers, 1)
    ctx.drain(0)
    check("recall flyout: on cooldown, one update and the Hearthstone body", (ctx.updates - before) .. " | "
        .. row.attrs.macrotext, "1 | /use item:6948")
    check("recall flyout: a timer waits for the cooldown's end", #ctx.timers .. " " .. tostring(ctx.timers[1]
        and ctx.timers[1][1]), "1 900")
    ctx.fire("SPELL_UPDATE_COOLDOWN")
    ctx.drain(0)
    check("recall flyout: the same state updates nothing and adds no timer", (ctx.updates - before) .. " "
        .. #ctx.timers, "1 1")
    ctx.cd, ctx.now = { 0, 0 }, 1000
    ctx.drain()
    check("recall flyout: the timer switches back", (ctx.updates - before) .. " | " .. row.attrs.macrotext,
        "2 | " .. RECALL_SPELL_CAST)

    -- Right after the teleport the client reads Astral Recall ready for a moment, then on cooldown again.
    ctx.cd, ctx.now = { 1000, 900 }, 1000
    ctx.fire("SPELL_UPDATE_COOLDOWN")
    ctx.drain(0)
    before = ctx.updates
    ctx.cd, ctx.now = { 0, 0 }, 1004
    ctx.fire("SPELL_UPDATE_COOLDOWN")
    ctx.drain(0)
    check("recall flyout: an early ready read waits for a second look", (ctx.updates - before) .. " | "
        .. row.attrs.macrotext, "0 | /use item:6948")
    ctx.cd, ctx.now = { 1000, 900 }, 1004.05
    ctx.fire("SPELL_UPDATE_COOLDOWN")
    ctx.drain(0)
    ctx.now = 1004.5
    ctx.drain(0.5)
    check("recall flyout: the teleport's blip never reaches the body", (ctx.updates - before) .. " | "
        .. row.attrs.macrotext, "0 | /use item:6948")
    ctx.cd, ctx.now = { 0, 0 }, 1010
    ctx.fire("SPELL_UPDATE_COOLDOWN")
    ctx.drain(0)
    ctx.now = 1010.5
    ctx.drain(0.5)
    check("recall flyout: a ready read that holds is a real reset", (ctx.updates - before) .. " | "
        .. row.attrs.macrotext, "1 | " .. RECALL_SPELL_CAST)
    ctx.drain()

    row.scripts.OnDragStart(row)
    local m = ctx.macro("Tandem Recall")
    check("recall flyout: dragging makes the character macro", m and m.body, RECALL_SPELL)
    check("recall flyout: out of combat the row shows Astral Recall", row.icon.texture, "icon556")
    local sets, setAttribute = 0, WIDGET.SetAttribute
    WIDGET.SetAttribute = function(...)
        sets = sets + 1
        return setAttribute(...)
    end
    ctx.state.combat = true
    ctx.fire("PLAYER_REGEN_DISABLED")
    row.scripts.OnEnter(row)
    check("recall flyout: in combat the row shows the Hearthstone's icon and tooltip", row.icon.texture .. " | "
        .. ctx.tip.title .. " | " .. #ctx.tip.lines .. " | " .. tostring(ctx.tip.shown),
        "icon6948 | item:6948 | 0 | true")
    ctx.row(1).scripts.OnEnter(ctx.row(1))
    check("recall flyout: in combat a row without a combat icon keeps its own", ctx.row(1).icon.texture .. " | "
        .. ctx.tip.title, "icon526 | Cure Poison / Cure Disease")
    check("recall flyout: the swap sets no attribute", sets, 0)
    WIDGET.SetAttribute = setAttribute
    local updates = ctx.updates
    ctx.state.combat = false
    ctx.fire("PLAYER_REGEN_ENABLED")
    ctx.drain(0)
    row.scripts.OnEnter(row)
    check("recall flyout: leaving combat restores Astral Recall's icon and tooltip", (ctx.updates - updates) .. " | "
        .. row.icon.texture .. " | " .. ctx.tip.title, "0 | icon556 | Astral Recall")
    ctx.state.combat = true
    ctx.fire("PLAYER_REGEN_DISABLED")
    ctx.cd = { 1000, 900 }
    ctx.fire("SPELL_UPDATE_COOLDOWN")
    ctx.drain(0)
    check("recall flyout: nothing changes in combat", row.attrs.macrotext .. " | " .. m.body,
        RECALL_SPELL_CAST .. " | " .. RECALL_SPELL)
    ctx.cd, ctx.now = { 0, 0 }, 2000
    ctx.drain()
    ctx.cd = { 1900, 900 }
    ctx.state.combat = false
    ctx.fire("PLAYER_REGEN_ENABLED")
    ctx.drain(0)
    check("recall flyout: combat's end applies the state", row.attrs.macrotext .. " | " .. m.body,
        "/use item:6948 | " .. RECALL_ITEM)
    ctx.cd = { "S", "S" }
    ctx.fire("SPELL_UPDATE_COOLDOWN")
    ctx.drain(0)
    check("recall flyout: unreadable, cast then use", row.attrs.macrotext, RECALL_UNKNOWN_CAST)
    check("recall flyout: the raw types logged", debugText(ctx.env):match("recall state=unknown start=secret "
        .. "duration=secret") ~= nil, true)
end

-- No item icon: in combat the recall row keeps Astral Recall's icon but its tooltip is still the Hearthstone.
do
    local ctx = loadRecallFlyout()
    ctx.env.GetItemIcon = nil
    ctx.known[526], ctx.known[2870], ctx.known[556] = true, true, true
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    ctx.drain()
    local row = ctx.row(2)
    ctx.state.combat = true
    ctx.fire("PLAYER_REGEN_DISABLED")
    row.scripts.OnEnter(row)
    check("recall flyout: no item icon, the row keeps its icon, the tooltip is the Hearthstone", row.icon.texture
        .. " | " .. ctx.tip.title, "icon556 | item:6948")
end

do
    local ctx = loadRecallFlyout({ insecure = true })
    ctx.known[526], ctx.known[2870], ctx.known[556] = true, true, true
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    local main, list = ctx.main(), ctx.list()
    ctx.click(ctx.arrow())
    ctx.click(ctx.row(2))
    check("recall flyout insecure: the row casts and closes, the pick stays", ctx.cast .. " | "
        .. tostring(list.shown) .. " | " .. main.attrs.entry, RECALL_SPELL_CAST .. " | false | cure")
end

-- Secure wiring that raises falls back to the out-of-combat flyout.
do
    local ctx = loadFlyout({ env = { SecureHandlerWrapScript = function() error("blocked") end } })
    ctx.env.TandemDebug = { on = true, log = {} }
    ctx.known[526], ctx.known[2870], ctx.known[17364] = true, true, true
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    local main, arrow, list = ctx.main(), ctx.arrow(), ctx.list()
    check("flyout wire failure: logged", debugText(ctx.env):match("flyout wire failed, out of combat only: .*blocked")
        ~= nil, true)
    arrow.attrs._onclick = nil
    ctx.click(arrow)
    check("flyout wire failure: the arrow still opens the list out of combat", list.shown, true)
    ctx.click(ctx.row(2))
    check("flyout wire failure: a row casts, picks and closes out of combat", ctx.cast .. " | " .. main.attrs.entry
        .. " | " .. tostring(list.shown) .. " | " .. ctx.env.TandemDB.picks["Me"],
        STORMSTRIKE_CAST .. " | stormstrike | false | stormstrike")
    ctx.click(arrow)
    ctx.fire("PLAYER_REGEN_DISABLED")
    check("flyout wire failure: entering combat closes the list", list.shown, false)
end

-- The snippets in the fake restricted env alone.
do
    local ctx = loadFlyout()
    local S = ctx.addon.Flyout.SNIPPETS
    local main = newWidget(ctx.ui, "Button")
    local list = newWidget(ctx.ui, "Frame")
    local row = newWidget(ctx.ui, "Button")
    list.refs = { main = main }
    row:SetAttribute("macrotext", "/cast X")
    row:SetAttribute("entry", "x")
    runSnippet(S.row, row, list)
    check("snippets: a row's pre-click copies its macro and entry to the main button and hides the list",
        main.attrs.macrotext .. " " .. main.attrs.entry .. " " .. tostring(list.shown), "/cast X x false")
    list:Show()
    runSnippet(S.main, main, list)
    check("snippets: the main button's pre-click hides the list", list.shown, false)
    local recall = newWidget(ctx.ui, "Button")
    recall:SetAttribute("macrotext", "/use item:6948")
    recall:SetAttribute("entry", "recall")
    recall:SetAttribute("nopick", true)
    list:Show()
    runSnippet(S.row, recall, list)
    check("snippets: a nopick row leaves the main button and hides the list",
        main.attrs.macrotext .. " " .. main.attrs.entry .. " " .. tostring(list.shown), "/cast X x false")
    local arrow = newWidget(ctx.ui, "Button")
    arrow.refs = { list = list }
    runSnippet(S.arrow, arrow, arrow)
    check("snippets: the arrow shows a hidden list", list.shown, true)
    runSnippet(S.arrow, arrow, arrow)
    check("snippets: and hides a shown one", list.shown, false)
end

do
    local ctx = loadFlyout({ locale = "zhTW" })
    ctx.known[17364] = true
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    local main = ctx.main()
    main.scripts.OnEnter(main)
    check("zhTW flyout: the drag hint", texts(ctx.tip):match("[^/]*$"), " 拖曳即可把這個巨集放到快捷列")
    ctx.arrow().scripts.OnEnter(ctx.arrow())
    check("zhTW flyout: the arrow tooltip", ctx.tip.title .. " / " .. texts(ctx.tip), "職業巨集 / 點擊選擇按鈕要用的巨集")
end

do
    local ctx = loadFlyout({ class = "WARRIOR" })
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    check("flyout: a class without entries gets no flyout and no aura events",
        tostring(ctx.main() == nil) .. " " .. tostring(ctx.frame.registered.UNIT_AURA), "true nil")
end

do
    local ctx = loadFlyout()
    ctx.env.UnitExists = nil
    ctx.known[526], ctx.known[2870] = true, true
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    check("flyout: no flyout while the check is not ready", tostring(ctx.main() == nil) .. " "
        .. ctx.addon.Cure.NextX(), "true -76")
end

do
    local ctx = loadFlyout()
    ctx.known[526], ctx.known[2870] = true, true
    ctx.state.combat = true
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    local main = ctx.main()
    check("flyout: a login in combat leaves the button bare", tostring(main.attrs and main.attrs.macrotext), "nil")
    ctx.state.combat = false
    ctx.fire("PLAYER_REGEN_ENABLED")
    check("flyout: set up at combat's end", tostring(main.shown) .. " " .. main.attrs.entry .. " " .. #ctx.wraps,
        "true cure 15")
end

-- Mute button: left of the class macro button (or the rod button, or the bag row) while the layout is on, flipping
-- Sound_EnableAllSound between 1 and 0. Loads loadFlyout(opts) with ctx.cvars as the CVars GetCVar/SetCVar read and
-- write (ctx.sets counts the writes); ctx.mute() is TandemMuteButton.
local function loadMute(opts)
    local ctx = loadFlyout(opts)
    ctx.cvars, ctx.sets = { Sound_EnableAllSound = "1" }, 0
    local getCVar, setCVar = ctx.env.GetCVar, ctx.env.SetCVar
    ctx.env.GetCVar = function(name)
        if name == "Sound_EnableAllSound" then
            return ctx.cvars[name]
        end
        return getCVar(name)
    end
    ctx.env.SetCVar = function(name, v)
        if name == "Sound_EnableAllSound" then
            ctx.sets = ctx.sets + 1
            ctx.cvars[name] = v
            return
        end
        setCVar(name, v)
    end
    function ctx.mute()
        for _, w in ipairs(ctx.ui.widgets) do
            if w.name == "TandemMuteButton" then
                return w
            end
        end
    end
    return ctx
end

local HORN = "Interface\\Icons\\INV_Misc_Horn_01"
local HORN_ON, HORN_OFF = HORN .. " colour", HORN .. " grey"

-- The mute icon's texture, then "grey" when desaturated, else "colour".
local function muteIcon(m)
    return tostring(m.icon.texture) .. (m.icon.desaturated and " grey" or " colour")
end

local function muteState(m)
    local p = m.points[#m.points]
    return table.concat({ tostring(m.shown), tostring(muteIcon(m)), tostring(p and p[4]), tostring(p and p[5]) },
        " | ")
end

do
    local ctx = loadMute()
    ctx.env.TandemDebug = { on = true, log = {} }
    ctx.known[526], ctx.known[2870] = true, true
    ctx.content[0] = { 10 }
    ctx.fire("PLAYER_LOGIN")
    local m = ctx.mute()
    check("mute: a plain button on UIParent", tostring(m ~= nil) .. " " .. m.kind .. " " .. tostring(m.template)
        .. " " .. tostring(m.parent == ctx.env.UIParent) .. " " .. m.width .. "x" .. m.height,
        "true Button nil true 28x28")
    check("mute: hidden while the layout is off", m.shown, false)
    ctx.run("layout on")
    local p = m.points[#m.points]
    check("mute: anchored to UIParent left of the craft button", tostring(p[1]) .. " "
        .. tostring(p[2] == ctx.env.UIParent) .. " " .. tostring(p[3]), "BOTTOMRIGHT true BOTTOMRIGHT")
    check("mute: shown with the horn in colour left of the craft button", muteState(m),
        "true | " .. HORN_ON .. " | -172 | 8")

    m.scripts.OnClick(m, "LeftButton")
    check("mute: a click turns all sound off", ctx.cvars.Sound_EnableAllSound .. " " .. ctx.sets, "0 1")
    check("mute: the horn turns grey while muted", muteIcon(m), HORN_OFF)
    check("mute: the click is logged with the value read back",
        debugText(ctx.env):match("mute toggle: 1 %-> 0") ~= nil, true)
    m.scripts.OnEnter(m)
    check("mute: tooltip while muted", ctx.tip.title .. " / " .. texts(ctx.tip),
        "Sound / Sound off / Click to unmute")
    check("mute: the state line is white, the hint grey", colour(ctx.tip.lines[1]) .. " " .. colour(ctx.tip.lines[2]),
        "1,1,1 0.5,0.5,0.5")
    m.scripts.OnClick(m, "LeftButton")
    check("mute: a second click turns it back on", ctx.cvars.Sound_EnableAllSound .. " " .. muteIcon(m),
        "1 " .. HORN_ON)
    m.scripts.OnEnter(m)
    check("mute: tooltip while on", ctx.tip.title .. " / " .. texts(ctx.tip), "Sound / Sound on / Click to mute")
    check("mute: IsMuted reads the CVar", tostring(ctx.addon.Mute.IsMuted()), "false")

    ctx.cvars.Sound_EnableAllSound = "0"
    m.scripts.OnEnter(m)
    check("mute: the tooltip reads the CVar live", texts(ctx.tip) .. " " .. muteIcon(m),
        "Sound off / Click to unmute " .. HORN_OFF)
    ctx.cvars.Sound_EnableAllSound = "1"
    ctx.fire("CVAR_UPDATE", "Sound_EnableAllSound", "1")
    check("mute: CVAR_UPDATE refreshes the icon", muteIcon(m), HORN_ON)
    check("mute: CVAR_UPDATE registered", ctx.frame.registered.CVAR_UPDATE, true)

    ctx.content[0] = {}
    ctx.fire("BAG_UPDATE_DELAYED")
    check("mute: follows the craft button when the rod button hides", muteState(m),
        "true | " .. HORN_ON .. " | -140 | 8")

    ctx.state.combat = true
    ctx.content[0] = { 10 }
    ctx.fire("BAG_UPDATE_DELAYED")
    m.scripts.OnClick(m, "LeftButton")
    check("mute: a click works in combat", ctx.cvars.Sound_EnableAllSound .. " " .. muteIcon(m), "0 " .. HORN_OFF)
    check("mute: its place waits in combat", m.points[#m.points][4], -140)
    ctx.state.combat = false
    ctx.fire("PLAYER_REGEN_ENABLED")
    check("mute: placed after combat left of the craft button", muteState(m),
        "true | " .. HORN_OFF .. " | -172 | 8")

    ctx.run("layout off")
    check("mute: hidden with the layout off", m.shown, false)
end

do
    local ctx = loadMute({ class = "WARRIOR" })
    ctx.content[0] = { 10 }
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    local m = ctx.mute()
    check("mute: no class macros, left of the craft button", muteState(m), "true | " .. HORN_ON .. " | -140 | 8")
    ctx.content[0] = {}
    ctx.fire("BAG_UPDATE_DELAYED")
    check("mute: no class macros, moves right when the rod button hides", m.points[#m.points][4], -108)
    ctx.content[0] = { 10 }
    ctx.fire("BAG_UPDATE_DELAYED")
    check("mute: no class macros, moves back when the rod button shows", m.points[#m.points][4], -140)
end

do
    local ctx = loadMute({ class = "WARRIOR" })
    ctx.env.EquipItemByName = nil
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    local m = ctx.mute()
    check("mute: no rod button, still placed left of the craft button",
        tostring(ctx.button() == nil) .. " " .. muteState(m), "true true | " .. HORN_ON .. " | -108 | 8")
end

do
    local ctx = loadMute()
    ctx.env.TandemDebug = { on = true, log = {} }
    ctx.cvars.Sound_EnableAllSound = nil
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    local m = ctx.mute()
    check("mute: hidden while the CVar is nil", m.shown, false)
    check("mute: a nil CVar shows the question mark in colour", muteIcon(m),
        "Interface\\Icons\\INV_Misc_QuestionMark colour")
    check("mute: the nil CVar is logged", debugText(ctx.env):match("mute update: on=true cvar=nil shown=false") ~= nil,
        true)
    m.scripts.OnClick(m, "LeftButton")
    check("mute: a click with no CVar sets nothing", ctx.sets, 0)
end

do
    local ctx = loadMute()
    ctx.env.GetCVar, ctx.env.C_CVar = nil, nil
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    check("mute: not ready without GetCVar makes no button", ctx.mute(), nil)
    for _, need in ipairs({ "GetCVar", "SetCVar" }) do
        local env = checkAPIs()
        env[need] = nil
        check(("mute button: not ready without %s"):format(need),
            loadWithDB(nil, "enUS", { env = env }).Check.Ready("Mute button"), false)
    end
    local env = checkAPIs()
    env.GetCVar, env.SetCVar = nil, nil
    env.C_CVar = { GetCVar = function() end, SetCVar = function() end }
    check("mute button: ready with C_CVar", loadWithDB(nil, "enUS", { env = env }).Check.Ready("Mute button"), true)
    local addon, printed = loadWithDB(nil, "enUS", { env = checkAPIs() })
    check("check: mute button line", runCheck(addon, printed)["Mute button"],
        "Mute button: ok (C_CVar.GetCVar missing, GetCVar ok, C_CVar.SetCVar missing, SetCVar ok)")
    env = checkAPIs()
    env.GetCVar = nil
    check("mute button: the rod button stays ready without it",
        loadWithDB(nil, "enUS", { env = env }).Check.Ready("Fishing rod"), true)
end

do
    local ctx = loadMute({ locale = "zhTW" })
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    local m = ctx.mute()
    m.scripts.OnEnter(m)
    check("zhTW mute tooltip on", ctx.tip.title .. " / " .. texts(ctx.tip), "聲音 / 聲音開啟 / 點擊靜音")
    m.scripts.OnClick(m, "LeftButton")
    m.scripts.OnEnter(m)
    check("zhTW mute tooltip off", texts(ctx.tip), "聲音關閉 / 點擊取消靜音")
    local addon, printed = loadWithDB(nil, "zhTW", { env = checkAPIs() })
    check("zhTW check: mute button line", lineFor(run(addon, printed, "check"), "靜音按鈕"):sub(1, #"靜音按鈕：可用"),
        "靜音按鈕：可用")
end

-- Layout mode button: left of the mute button (or of whatever is left when it is hidden) while the layout is on,
-- switching this character's layout between damage and healer. Loads loadMute(opts) for a known character;
-- ctx.role() is TandemRoleButton and ctx.last() the last line printed.
local function loadRole(opts)
    local ctx = loadMute(opts)
    ctx.env.GetRealmName = function() return "Realm" end
    function ctx.role()
        for _, w in ipairs(ctx.ui.widgets) do
            if w.name == "TandemRoleButton" then
                return w
            end
        end
    end
    function ctx.last()
        return ctx.printed[#ctx.printed]
    end
    return ctx
end

local SWORD, FLASH = "Interface\\Icons\\INV_Sword_04", "Interface\\Icons\\Spell_Holy_FlashHeal"

local function roleState(r)
    local p = r.points[#r.points]
    return table.concat({ tostring(r.shown), tostring(r.icon.texture), tostring(p and p[4]), tostring(p and p[5]) },
        " | ")
end

do
    local ctx = loadRole()
    ctx.known[526], ctx.known[2870] = true, true
    ctx.content[0] = { 10 }
    ctx.fire("PLAYER_LOGIN")
    local r = ctx.role()
    check("role: a plain button on UIParent", tostring(r ~= nil) .. " " .. r.kind .. " " .. tostring(r.template)
        .. " " .. tostring(r.parent == ctx.env.UIParent) .. " " .. r.width .. "x" .. r.height,
        "true Button nil true 28x28")
    check("role: hidden while the layout is off", r.shown, false)
    ctx.run("layout on")
    local p = r.points[#r.points]
    check("role: anchored to UIParent", tostring(p[1]) .. " " .. tostring(p[2] == ctx.env.UIParent) .. " "
        .. tostring(p[3]), "BOTTOMRIGHT true BOTTOMRIGHT")
    check("role: shown with the sword left of the mute button", roleState(r), "true | " .. SWORD .. " | -204 | 8")
    r.scripts.OnEnter(r)
    check("role: tooltip in dps", ctx.tip.title .. " / " .. texts(ctx.tip),
        "Layout mode / Damage / Click for the healer layout")
    check("role: the state line is white, the hint grey", colour(ctx.tip.lines[1]) .. " " .. colour(ctx.tip.lines[2]),
        "1,1,1 0.5,0.5,0.5")

    r.scripts.OnClick(r, "LeftButton")
    check("role: a click switches to the healer layout", ctx.last() .. " " .. ctx.addon.Layout.Mode() .. " "
        .. tostring(ctx.addon.Store.Layout().built), "Tandem: healer layout heal heal")
    check("role: the heal icon in heal", roleState(r), "true | " .. FLASH .. " | -204 | 8")
    r.scripts.OnEnter(r)
    check("role: tooltip in heal", texts(ctx.tip), "Healer / Click for the damage layout")
    r.scripts.OnClick(r, "LeftButton")
    check("role: a second click switches back", ctx.last() .. " " .. ctx.addon.Layout.Mode() .. " "
        .. tostring(ctx.addon.Store.Layout().built) .. " " .. tostring(r.icon.texture),
        "Tandem: damage layout dps nil " .. SWORD)

    ctx.state.combat = true
    r.scripts.OnClick(r, "LeftButton")
    check("role: in combat the click prints the wait line", ctx.last(), "Tandem: the layout will change after combat")
    check("role: in combat nothing is built yet", tostring(ctx.addon.Store.Layout().built), "nil")
    ctx.state.combat = false
    ctx.fire("PLAYER_REGEN_ENABLED")
    check("role: the switch happens at combat end", ctx.addon.Store.Layout().built .. " " .. tostring(r.icon.texture),
        "heal " .. FLASH)

    ctx.state.combat = true
    ctx.addon.Layout.SetMode("dps")
    ctx.state.combat = false
    ctx.fire("PLAYER_REGEN_ENABLED")
    check("role: a mode applied at combat end refreshes the icon",
        tostring(ctx.addon.Store.Layout().built) .. " " .. tostring(r.icon.texture), "nil " .. SWORD)

    ctx.content[0] = {}
    ctx.fire("BAG_UPDATE_DELAYED")
    check("role: follows the mute button when the rod button hides", r.points[#r.points][4], -172)
    ctx.state.combat = true
    ctx.content[0] = { 10 }
    ctx.fire("BAG_UPDATE_DELAYED")
    check("role: its place waits in combat", r.points[#r.points][4], -172)
    ctx.state.combat = false
    ctx.fire("PLAYER_REGEN_ENABLED")
    check("role: placed after combat left of the mute button", r.points[#r.points][4], -204)

    ctx.run("layout off")
    check("role: hidden with the layout off", r.shown, false)
end

do
    local ctx = loadRole()
    ctx.cvars.Sound_EnableAllSound = nil
    ctx.known[526], ctx.known[2870] = true, true
    ctx.content[0] = { 10 }
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    check("role: takes the mute button's place when it is hidden", roleState(ctx.role()),
        "true | " .. SWORD .. " | -172 | 8")
end

do
    local ctx = loadRole()
    ctx.env.UnitName = function() end
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    local r = ctx.role()
    r.scripts.OnClick(r, "LeftButton")
    check("role: an unknown character prints the error line", ctx.last(), "Tandem: the layout could not be changed")
end

do
    for _, need in ipairs({ "GetLayouts", "SaveLayouts", "SetActiveLayout" }) do
        local env = checkAPIs()
        env.C_EditMode[need] = nil
        check(("role button: not ready without C_EditMode.%s"):format(need),
            loadWithDB(nil, "enUS", { env = env }).Check.Ready("Role button"), false)
    end
    check("role button: ready with every API",
        loadWithDB(nil, "enUS", { env = checkAPIs() }).Check.Ready("Role button"), true)

    local ctx = loadRole()
    local addon = ctx.addon
    local ready = addon.Check.Ready
    addon.Check.Ready = function(name)
        return name ~= "Role button" and ready(name)
    end
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    check("role: not ready makes no button", ctx.role(), nil)
end

do
    local ctx = loadRole({ locale = "zhTW" })
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    local r = ctx.role()
    r.scripts.OnEnter(r)
    check("zhTW role tooltip dps", ctx.tip.title .. " / " .. texts(ctx.tip), "版面模式 / 輸出 / 點擊切換為治療版面")
    r.scripts.OnClick(r, "LeftButton")
    check("zhTW role reply heal", ctx.last(), "Tandem：治療版面")
    r.scripts.OnEnter(r)
    check("zhTW role tooltip heal", texts(ctx.tip), "治療 / 點擊切換為輸出版面")
    r.scripts.OnClick(r, "LeftButton")
    check("zhTW role reply dps", ctx.last(), "Tandem：輸出版面")
    local addon, printed = loadWithDB(nil, "zhTW", { env = checkAPIs() })
    check("zhTW check: role button line", lineFor(run(addon, printed, "check"), "切換按鈕"):sub(1, #"切換按鈕：可用"),
        "切換按鈕：可用")
end

-- Upgrade judge while fishing (U3): with the rod in the main hand no weapon-slot item is an upgrade, and those items
-- are judged again once the weapons are worn again. GetInventoryItemID reads the id from ctx.equipped's link.
do
    local ctx
    ctx = loadItemBorders({ env = { GetInventoryItemID = function(_, inv)
        local link = ctx.equipped[inv]
        return link and tonumber(link:match("item:(%d+)"))
    end } })
    local function wear(main, off)
        ctx.equipped[16] = main and ("|Hitem:" .. main .. ":|h") or nil
        ctx.equipped[17] = off and ("|Hitem:" .. off .. ":|h") or nil
        ctx.fire("PLAYER_EQUIPMENT_CHANGED")
    end
    local function show(items)
        local from = #ctx.printed
        local _, b = ctx.classic(1, 0, items)
        ctx.bagUpdate()
        return ctx.since(from), b
    end
    ctx.items[60] = { "INVTYPE_WEAPON", 2, 7 }
    ctx.cache[60] = { "Big Sword", nil, 3, 40, 30 }
    ctx.tips[60] = { "Big Sword", ctx.strength(40) }
    ctx.items[61] = { "INVTYPE_HEAD", 4, 4 }
    ctx.cache[61] = { "Helm", nil, 3, 40, 30 }
    ctx.tips[61] = { "Helm", ctx.strength(10) }
    wear(7, 5)
    show({ 9 })
    wear(10, nil)
    check("fishing: the rod worn is fishing", ctx.addon.Rod.Fishing(), true)
    local out = show({ 9, 7, 5 })
    check("fishing: the weapons taken off print nothing", #out, 0)
    local b
    out, b = show({ 9, 7, 5, 60, 61 })
    check("fishing: only the helm prints while fishing", #out, 1)
    check("fishing: the helm line", out[1], upgradeLine("Head", 61, BLUE, 10, 0))
    check("fishing: a better weapon gets no border", ctx.border(b[4]), "none")
    check("fishing: the sword gets no border", ctx.border(b[2]), "none")
    check("fishing: the off hand gets no border", ctx.border(b[3]), "none")
    check("fishing: the helm still gets a border", ctx.border(b[5]), "red")
    check("fishing: a better weapon is not an upgrade", ctx.addon.Upgrade.Better(60), false)
    wear(7, 5)
    out, b = show({ 9, 10, 60, 61 })
    check("fishing: after the swap back the better weapon prints once", #out, 1)
    check("fishing: the weapon line", out[1], upgradeLine("Main hand", 60, BLUE, 40, 20))
    check("fishing: after the swap back the better weapon gets a border", ctx.border(b[3]), "red")
    check("fishing: the next bag update prints nothing", #show({ 9, 10, 60, 61 }), 0)
    wear(10, nil)
    ctx.addon.Rod = nil
    check("fishing: no Rod module judges weapons as before", ctx.addon.Upgrade.Better(60), true)
end

-- U3: an item still loading when looted while fishing is deferred when its info arrives, and alerts after the swap.
do
    local ctx
    ctx = loadUpgrade({ env = { GetInventoryItemID = function(_, inv)
        local link = ctx.equipped[inv]
        return link and tonumber(link:match("item:(%d+)"))
    end } })
    local function wear(main, off)
        ctx.equipped[16] = main and ("|Hitem:" .. main .. ":|h") or nil
        ctx.equipped[17] = off and ("|Hitem:" .. off .. ":|h") or nil
        ctx.fire("PLAYER_EQUIPMENT_CHANGED")
    end
    ctx.items[62] = { "INVTYPE_WEAPON", 2, 7 }
    ctx.tips[62] = { "Late Sword", ctx.strength(40) }
    wear(7, 5)
    ctx.bagUpdate()
    wear(10, nil)
    ctx.bags[0] = { 7, 5 }
    ctx.bagUpdate()
    check("fishing info: a loading weapon prints nothing", #ctx.loot(62), 0)
    ctx.cache[62] = { "Late Sword", nil, 3, 40, 30 }
    local from = #ctx.printed
    ctx.fire("GET_ITEM_INFO_RECEIVED", 62, true)
    check("fishing info: its info arriving while fishing prints nothing", #ctx.since(from), 0)
    wear(7, 5)
    ctx.bags[0] = { 10, 62 }
    from = #ctx.printed
    ctx.bagUpdate()
    local out = ctx.since(from)
    check("fishing info: after the swap back it prints once", #out, 1)
    check("fishing info: the weapon line", out[1], upgradeLine("Main hand", 62, BLUE, 40, 20))
end

-- Class macros (U1, D3, D5): a class's macro entries shown while the player knows their spells, and the pick each
-- character saves.

-- Loads the addon as a Shaman "Me" with TandemDB set to db: ctx.known[id] for IsPlayerSpell, ctx.spellKnown[id]
-- for IsSpellKnown, ctx.names[id] for GetSpellInfo (icon "icon<id>"), ctx.cd = { start, duration } for
-- GetSpellCooldown(556), ctx.hearths for GetItemCount(6948); ctx.level for UnitLevel; ctx.mounts, a list of
-- { spellID, isCollected, isUsable, shouldHideOnChar }, for C_MountJournal (nil: no journal); ctx.bag, a list of
-- item IDs, for bag 0; ctx.items[id] = { classID, subclassID } for C_Item.GetItemInfoInstant; ctx.list() is
-- ClassMacros.List("SHAMAN").
local MACRO_NAMES = {
    enUS = { [526] = "Cure Poison", [2870] = "Cure Disease", [17364] = "Stormstrike", [556] = "Astral Recall",
        [66842] = "Call of the Elements", [66843] = "Call of the Ancestors", [8004] = "Lesser Healing Wave",
        [331] = "Healing Wave", [403] = "Lightning Bolt", [421] = "Chain Lightning", [8042] = "Earth Shock",
        [8050] = "Flame Shock", [66844] = "Call of the Spirits", [36936] = "Totemic Recall",
        [16188] = "Nature's Swiftness", [324] = "Lightning Shield", [408510] = "Water Shield",
        [131] = "Water Breathing", [546] = "Water Walking", [2645] = "Ghost Wolf", [580] = "Timber Wolf",
        [8056] = "Frost Shock", [8143] = "Tremor Totem", [8177] = "Grounding Totem", [425336] = "Prophet's Wrath",
        [6807] = "Maul", [5487] = "Bear Form", [9634] = "Dire Bear Form" },
    zhTW = { [526] = "解毒術", [2870] = "祛病術", [17364] = "風暴打擊", [556] = "星界傳送", [66842] = "元素召喚",
        [66843] = "先祖召喚", [8004] = "次級治療波", [331] = "治療波", [403] = "閃電箭", [421] = "閃電鏈",
        [8042] = "地震術", [8050] = "烈焰震擊", [66844] = "靈魂召喚", [36936] = "圖騰召回", [16188] = "自然迅捷",
        [324] = "閃電之盾", [408510] = "水之盾", [131] = "水下呼吸", [546] = "水上行走", [2645] = "幽魂之狼",
        [580] = "森林狼", [8056] = "冰霜震擊", [8143] = "戰慄圖騰", [8177] = "根基圖騰", [425336] = "先知之怒",
        [6807] = "槌擊", [5487] = "熊形態", [9634] = "巨熊形態" },
}
local function loadClassMacros(opts)
    opts = opts or {}
    local ctx = { known = {}, spellKnown = {}, class = opts.class or "SHAMAN", name = "Me", cd = { 0, 0 },
        hearths = 1, level = 60, bag = {}, items = {} }
    ctx.names = MACRO_NAMES[opts.locale or "enUS"]
    local env = {
        issecretvalue = function(v) return v == "S" end,
        UnitClass = function() return "Class", ctx.class end,
        UnitName = function() return ctx.name end,
        GetRealmName = function() return "Realm" end,
        IsPlayerSpell = function(id) return ctx.known[id] == true end,
        IsSpellKnown = function(id) return ctx.spellKnown[id] == true end,
        GetSpellCooldown = function(id)
            if id == 556 then
                return ctx.cd[1], ctx.cd[2], 1
            end
        end,
        GetItemCount = function(id) return id == 6948 and ctx.hearths or 0 end,
        GetSpellInfo = function(id)
            if ctx.names[id] then
                return ctx.names[id], nil, "icon" .. id
            end
        end,
        UnitLevel = function() return ctx.level end,
        GetSpellSubtext = function(id) return ctx.subtext and ctx.subtext[id] end,
        C_MountJournal = {
            GetMountIDs = function()
                if ctx.mounts == nil then
                    return nil
                end
                local ids = {}
                for i = 1, #ctx.mounts do
                    ids[i] = i
                end
                return ids
            end,
            GetMountInfoByID = function(id)
                local m = ctx.mounts[id]
                return "Mount" .. id, m[1], "icon", false, m[3], 0, false, false, nil, m[4] == true, m[2], id
            end,
        },
        C_Container = {
            GetContainerNumSlots = function(bag) return bag == 0 and #ctx.bag or 0 end,
            GetContainerItemID = function(bag, slot) return bag == 0 and ctx.bag[slot] or nil end,
        },
        C_Item = {
            GetItemInfoInstant = function(id)
                local info = ctx.items[id]
                if info then
                    return id, "Type", "Sub", "INVTYPE_NON_EQUIP_IGNORE", "icon", info[1], info[2]
                end
            end,
        },
    }
    ctx.addon, ctx.printed, ctx.env = loadWithDB(opts.db, opts.locale, { env = env })
    ctx.CM = ctx.addon.ClassMacros
    function ctx.list()
        return ctx.CM.List("SHAMAN")
    end
    function ctx.ids()
        local ids = {}
        for _, e in ipairs(ctx.list()) do
            ids[#ids + 1] = e.id
        end
        return table.concat(ids, ",")
    end
    return ctx
end

local MACRO_TARGETS = "[@mouseover,help,nodead][@target,help,nodead][@player]"
local MACRO_RIGHT = "[btn:2,@mouseover,help,nodead][mod:shift,@mouseover,help,nodead][btn:2,@target,help]"
    .. "[mod:shift,@target,help][btn:2,@player][mod:shift,@player]"

do
    local ctx = loadClassMacros()
    check("class macros: nothing shown with no spell known", ctx.ids(), "")
    check("class macros: a class without entries lists none", #ctx.CM.List("MAGE"), 0)
    ctx.known[526] = true
    check("class macros: no cure with Cure Poison alone", ctx.ids(), "")
    ctx.known[17364] = true
    check("class macros: stormstrike alone", ctx.ids(), "stormstrike")
    ctx.spellKnown[2870] = true
    check("class macros: the cure in order once both cures are known (IsSpellKnown counts)", ctx.ids(),
        "cure,stormstrike")
    ctx.known[526] = nil
    check("class macros: no cure with Cure Disease alone", ctx.ids(), "stormstrike")
    ctx.known[526] = true
    ctx.names = { [526] = "Cure Poison", [2870] = "Cure Disease" }
    check("class macros: a spell the client cannot name is not shown", ctx.ids(), "cure")
end

do
    local ctx = loadClassMacros()
    ctx.known[526], ctx.known[2870], ctx.known[17364] = true, true, true
    local l = ctx.list()
    local function fields(e)
        return table.concat({ e.id, e.title, e.icon, e.macro, table.concat(e.kinds, "+") }, " | ")
    end
    check("class macros: no standalone poison or disease entry", #l .. " " .. ctx.ids(), "2 cure,stormstrike")
    check("class macros: cure fields, icon of 526", fields(l[1]),
        "cure | Cure Poison / Cure Disease | icon526 | Tandem Cure | Poison+Disease")
    check("class macros: stormstrike fields", fields(l[2]),
        "stormstrike | Stormstrike | icon17364 | Tandem Stormstrike | ")
    l[1].kinds[1] = "Curse"
    check("class macros: kinds are a copy", ctx.list()[1].kinds[1], "Poison")
    check("class macros: cure body", l[1].body, "#showtooltip\n/cast " .. MACRO_RIGHT .. " Cure Disease; "
        .. MACRO_TARGETS .. " Cure Poison")
    check("class macros: stormstrike body", l[2].body, "#showtooltip Stormstrike\n/targetenemy [noharm][dead]\n"
        .. "/startattack [harm]\n/cast Stormstrike\n/startattack [harm]")
    check("class macros: cast drops the #showtooltip line", l[1].cast, "/cast " .. MACRO_RIGHT .. " Cure Disease; "
        .. MACRO_TARGETS .. " Cure Poison")
    check("class macros: stormstrike cast", l[2].cast, "/targetenemy [noharm][dead]\n/startattack [harm]\n"
        .. "/cast Stormstrike\n/startattack [harm]")
    check("class macros: enUS cure body fits the 255-byte macro limit", #l[1].body <= 255, true)
    check("class macros: enUS cure description", l[1].description,
        CURE_DESCRIPTION)
    check("class macros: stormstrike description", l[2].description, "Switches to the nearest enemy when your "
        .. "target is missing, dead or friendly (it may be one not yet fighting), starts attacking and casts "
        .. "Stormstrike")
end

do
    local ctx = loadClassMacros({ locale = "zhTW" })
    ctx.known[526], ctx.known[2870], ctx.known[17364] = true, true, true
    local l = ctx.list()
    check("zhTW class macros: titles", l[1].title .. " | " .. l[2].title, "解毒術 / 祛病術 | 風暴打擊")
    check("zhTW class macros: stormstrike body", l[2].body,
        "#showtooltip 風暴打擊\n/targetenemy [noharm][dead]\n/startattack [harm]\n/cast 風暴打擊\n/startattack [harm]")
    check("zhTW class macros: cure body", l[1].body, "#showtooltip\n/cast " .. MACRO_RIGHT .. " 祛病術; "
        .. MACRO_TARGETS .. " 解毒術")
    check("zhTW class macros: cure body fits the 255-byte macro limit", #l[1].body <= 255, true)
    check("zhTW class macros: descriptions", l[1].description .. " | " .. l[2].description,
        "左鍵或按鍵解除中毒，右鍵或 Shift 加按鍵解除疾病 | 目標不存在、已死亡或為友方時自動切換到最近的敵人（可能是還沒開打的怪），"
        .. "開始攻擊並施放風暴打擊")
end

do
    local ctx = loadClassMacros()
    ctx.env.TandemDebug = { on = true, log = {} }
    ctx.list()
    ctx.known[17364] = true
    ctx.list()
    local text = debugText(ctx.env)
    check("class macros debug: the stormstrike known lines", tostring(text:match("class macros: stormstrike 17364 "
        .. "known=false") ~= nil) .. " " .. tostring(text:match("class macros: stormstrike 425336 known=false") ~= nil),
        "true true")
    check("class macros debug: logged once per login", select(2, text:gsub("stormstrike %d+ known", "")), 2)
    check("class macros debug: each totems spell logged, 66843 even with 66842 unknown",
        tostring(text:match("class macros: totems 66842 known=false") ~= nil) .. " "
            .. tostring(text:match("class macros: totems 66843 known=false") ~= nil), "true true")
    check("class macros debug: totems logged once per login", select(2, text:gsub("totems %d+ known", "")), 4)
end

-- The heal entry's targeting clauses, also the water entry's: the first spell plain, the second on a right click or
-- with Shift, each on the friendly living target, else the player.
local HEAL_LEFT = "[nobtn:2,nomod:shift,@target,help,nodead][nobtn:2,nomod:shift,@player]"
local HEAL_RIGHT = "[@target,help,nodead][@player]"

-- The totems entry: Call of the Elements plain, Call of the Ancestors on a right click or with Shift, Call of the
-- Spirits with Alt, Totemic Recall with Ctrl; shown once Call of the Elements is known, each other clause only while
-- its spell is known.
do
    local ctx = loadClassMacros()
    ctx.known[526], ctx.known[2870], ctx.known[17364] = true, true, true
    ctx.known[66843], ctx.known[66844], ctx.known[36936] = true, true, true
    check("totems: not shown without Call of the Elements", ctx.ids(), "cure,stormstrike")
    ctx.known[66842], ctx.known[66843], ctx.known[66844], ctx.known[36936] = true, nil, nil, nil
    check("totems: after cure with only Call of the Elements", ctx.ids(), "cure,totems,stormstrike")
    local e = ctx.list()[2]
    check("totems: one-call fields and body", table.concat({ e.title, e.icon, e.macro, #e.kinds, e.body }, " | "),
        "Call of the Elements | icon66842 | Tandem Totems | 0 | #showtooltip\n/cast Call of the Elements")
    ctx.known[36936] = true
    e = ctx.list()[2]
    check("totems: Totemic Recall joins before Call of the Ancestors", e.title .. " | " .. e.body,
        "Call of the Elements / Totemic Recall | #showtooltip\n/cast [mod:ctrl] Totemic Recall; Call of the Elements")
    ctx.known[66843] = true
    e = ctx.list()[2]
    check("totems: body without Call of the Spirits", e.body, "#showtooltip\n/cast [mod:ctrl] Totemic Recall; "
        .. "[btn:2][mod:shift] Call of the Ancestors; Call of the Elements")
    ctx.known[66844] = true
    e = ctx.list()[2]
    check("totems: all four", e.title .. " | " .. e.body, "Call of the Elements / Call of the Ancestors / Call of the "
        .. "Spirits / Totemic Recall | #showtooltip\n/cast [mod:ctrl] Totemic Recall; [mod:alt] Call of the Spirits; "
        .. "[btn:2][mod:shift] Call of the Ancestors; Call of the Elements")
    check("totems: body fits the 255-byte macro limit", #e.body <= 255, true)
    check("totems: description", e.description, "Left-click casts Call of the Elements, right-click or Shift casts "
        .. "Call of the Ancestors, Alt casts Call of the Spirits, Ctrl casts Totemic Recall")
end

do
    local ctx = loadClassMacros({ locale = "zhTW" })
    ctx.known[66842], ctx.known[66843], ctx.known[66844], ctx.known[36936] = true, true, true, true
    local e = ctx.list()[1]
    check("zhTW totems: body and description", e.body .. " | " .. e.description, "#showtooltip\n/cast [mod:ctrl] "
        .. "圖騰召回; [mod:alt] 靈魂召喚; [btn:2][mod:shift] 先祖召喚; 元素召喚 | 左鍵施放元素召喚，右鍵或 Shift 施放"
        .. "先祖召喚，Alt 施放靈魂召喚，Ctrl 施放圖騰召回")
    check("zhTW totems: body fits the 255-byte macro limit", #e.body <= 255, true)
end

-- The swift entry: Nature's Swiftness, then Healing Wave on the friendly living target, else the player, or Lightning
-- Bolt on a right click or with Shift; shown once all three are known.
do
    local ctx = loadClassMacros()
    ctx.known[331], ctx.known[403] = true, true
    check("swift: not shown without Nature's Swiftness", ctx.ids(), "bolt")
    ctx.known[16188], ctx.known[403] = true, nil
    check("swift: not shown without Lightning Bolt", ctx.ids(), "")
    ctx.known[403] = true
    check("swift: after heal, before bolt", ctx.ids(), "swift,bolt")
    local e = ctx.list()[1]
    check("swift: fields", table.concat({ e.title, e.icon, e.macro, #e.kinds }, " | "),
        "Nature's Swiftness / Healing Wave / Lightning Bolt | icon16188 | Tandem Swift | 0")
    check("swift: body", e.body, "#showtooltip\n/cast Nature's Swiftness\n/cast [btn:2][mod:shift] Lightning Bolt; "
        .. "[@target,help,nodead][@player] Healing Wave")
    check("swift: description", e.description, "Casts Nature's Swiftness, then Healing Wave on a left click or your "
        .. "key (on your friendly target, else yourself), Lightning Bolt on a right click or Shift with your key")
end

-- The shield and water entries: shown once the first spell is known, the one-spell body until the second is known;
-- water casts on the friendly living target, else the player.
do
    local ctx = loadClassMacros()
    ctx.known[408510], ctx.known[546] = true, true
    check("shield/water: not shown with only the second spell", ctx.ids(), "")
    ctx.known[408510], ctx.known[546] = nil, nil
    ctx.known[324], ctx.known[131], ctx.known[556] = true, true, true
    check("shield/water: in order before recall", ctx.ids(), "shield,water,recall")
    local l = ctx.list()
    local function fields(e)
        return table.concat({ e.title, e.icon, e.macro, #e.kinds, tostring(e.note), e.body }, " | ")
    end
    check("shield: one-spell fields", fields(l[1]), "Lightning Shield | icon324 | Tandem Shield | 0 | Water Shield "
        .. "not learned yet | #showtooltip\n/cast Lightning Shield")
    check("water: one-spell fields", fields(l[2]), "Water Breathing | icon131 | Tandem Water | 0 | Water Walking "
        .. "not learned yet | #showtooltip\n/cast [@target,help,nodead][@player] Water Breathing")
    ctx.known[408510], ctx.known[546] = true, true
    l = ctx.list()
    check("shield: pair fields lead with Water Shield and its own icon", fields(l[1]), "Water Shield / Lightning "
        .. "Shield | icon408510 | Tandem Shield | 0 | nil | #showtooltip\n/cast [btn:2][mod:shift] Lightning Shield; "
        .. "Water Shield")
    check("water: pair fields", fields(l[2]), "Water Breathing / Water Walking | icon131 | Tandem Water | 0 | nil | "
        .. "#showtooltip\n/cast " .. HEAL_LEFT .. " Water Breathing; " .. HEAL_RIGHT .. " Water Walking")
    check("shield/water: descriptions", l[1].description .. " | " .. l[2].description, "Left-click or your key casts "
        .. "Water Shield, right-click or Shift with your key casts Lightning Shield | Left-click or your key casts "
        .. "Water Breathing, right-click or Shift with your key casts Water Walking, on your friendly target, else "
        .. "yourself")
    ctx.known[408510] = nil
    check("shield: one-spell description unchanged", ctx.list()[1].description, "Left-click or your key casts "
        .. "Lightning Shield, right-click or Shift with your key casts Water Shield")
end

do
    local ctx = loadClassMacros({ locale = "zhTW" })
    ctx.known[16188], ctx.known[331], ctx.known[403], ctx.known[324], ctx.known[131] = true, true, true, true, true
    local l = ctx.list()
    check("zhTW swift/shield/water: notes and descriptions", table.concat({ l[1].description, l[3].note,
        l[3].description, l[4].note, l[4].description }, " | "), "先施放自然迅捷，再以左鍵或按鍵施放治療波（對友方目標，"
        .. "否則對自己），右鍵或 Shift 加按鍵施放閃電箭 | 尚未學會水之盾 | 左鍵或按鍵施放閃電之盾，右鍵或 Shift 加按鍵"
        .. "施放水之盾 | 尚未學會水上行走 | 左鍵或按鍵施放水下呼吸，右鍵或 Shift 加按鍵施放水上行走，對友方目標施放，"
        .. "否則對自己")
    ctx.known[546] = true
    check("zhTW water: pair body fits the 255-byte macro limit", #ctx.list()[4].body <= 255, true)
    ctx.known[408510] = true
    check("zhTW shield: the function description is localized", ctx.list()[3].description,
        "左鍵或按鍵施放水之盾，右鍵或 Shift 加按鍵施放閃電之盾")
end

-- The rank1 and ground entries: shown once the first spell is known, the one-spell body until the second is known;
-- rank1's shocks carry the client's rank text, the plain names when the client gives none.
do
    local ctx = loadClassMacros()
    ctx.known[8056], ctx.known[8177] = true, true
    check("rank1/ground: not shown with only the second spell", ctx.ids(), "")
    ctx.known[8056], ctx.known[8177] = nil, nil
    ctx.known[8042], ctx.known[8143], ctx.known[324] = true, true, true
    check("rank1/ground: rank1 after shocks, ground after shield", ctx.ids(), "shocks,rank1,shield,ground")
    local function fields(e)
        return table.concat({ e.title, e.icon, e.macro, tostring(e.note), e.body }, " | ")
    end
    local l = ctx.list()
    check("rank1: one-spell fields, no rank text", fields(l[2]), "Earth Shock | icon8042 | Tandem Rank1 | Frost Shock "
        .. "not learned yet | #showtooltip\n/cast Earth Shock")
    check("ground: one-spell fields", fields(l[4]), "Tremor Totem | icon8143 | Tandem Ground | Grounding Totem not "
        .. "learned yet | #showtooltip\n/cast Tremor Totem")
    ctx.subtext = { [8042] = "Rank 1" }
    check("rank1: one-spell body at rank 1", ctx.list()[2].body, "#showtooltip\n/cast Earth Shock(Rank 1)")
    ctx.subtext = { [8042] = "Rank 1", [8056] = "Rank 1" }
    ctx.known[8056], ctx.known[8177] = true, true
    l = ctx.list()
    check("rank1: pair fields, both shocks at rank 1", fields(l[2]), "Earth Shock / Frost Shock | icon8042 | Tandem "
        .. "Rank1 | nil | #showtooltip\n/cast [btn:2][mod:shift] Frost Shock(Rank 1); Earth Shock(Rank 1)")
    check("ground: pair fields lead with Grounding Totem", fields(l[4]), "Grounding Totem / Tremor Totem | icon8177 | "
        .. "Tandem Ground | nil | #showtooltip\n/cast [btn:2][mod:shift] Tremor Totem; Grounding Totem")
    check("shocks: Earth Shock keeps its highest rank", l[1].body, "#showtooltip\n/cast Earth Shock")
    check("rank1/ground: descriptions", l[2].description .. " | " .. l[4].description, "Left-click or your key casts "
        .. "rank 1 Earth Shock on your target, right-click or Shift with your key casts rank 1 Frost Shock | "
        .. "Left-click or your key casts Grounding Totem, right-click or Shift with your key casts Tremor Totem")
    ctx.subtext = { [8042] = "", [8056] = "" }
    check("rank1: empty rank text gives the plain names", ctx.list()[2].body, "#showtooltip\n/cast "
        .. "[btn:2][mod:shift] Frost Shock; Earth Shock")
end

do
    local ctx = loadClassMacros({ locale = "zhTW" })
    ctx.known[8042], ctx.known[8143] = true, true
    local l = ctx.list()
    check("zhTW rank1/ground: one-spell notes and descriptions", table.concat({ l[2].note, l[2].description,
        l[3].note, l[3].description }, " | "), "尚未學會冰霜震擊 | 左鍵或按鍵對目標施放等級 1 地震術，右鍵或 Shift 加"
        .. "按鍵施放等級 1 冰霜震擊 | 尚未學會根基圖騰 | 左鍵或按鍵施放戰慄圖騰，右鍵或 Shift 加按鍵施放根基圖騰")
    ctx.subtext = { [8042] = "等級 1", [8056] = "等級 1" }
    ctx.known[8056], ctx.known[8177] = true, true
    l = ctx.list()
    check("zhTW rank1: localized rank text", l[2].body, "#showtooltip\n/cast [btn:2][mod:shift] 冰霜震擊(等級 1); "
        .. "地震術(等級 1)")
    check("zhTW ground: pair description", l[3].description, "左鍵或按鍵施放根基圖騰，右鍵或 Shift 加按鍵施放戰慄圖騰")
end

-- The stormstrike entry with the talent 425336 known: that strike on a right click or with Shift, the tooltip
-- following the clause that would cast; Stormstrike alone keeps its old body.
do
    local ctx = loadClassMacros()
    ctx.known[425336] = true
    check("stormstrike: not shown with only the second strike", ctx.ids(), "")
    ctx.known[17364] = true
    local e = ctx.list()[1]
    check("stormstrike: pair fields", table.concat({ e.title, e.icon, e.macro, e.body }, " | "), "Stormstrike / "
        .. "Prophet's Wrath | icon17364 | Tandem Stormstrike | #showtooltip\n/targetenemy [noharm][dead]\n"
        .. "/startattack [harm]\n/cast [btn:2][mod:shift] Prophet's Wrath; Stormstrike\n/startattack [harm]")
    check("stormstrike: pair description names the strike", e.description, "Switches to the nearest enemy when "
        .. "your target is missing, dead or friendly (it may be one not yet fighting), starts attacking and casts "
        .. "Stormstrike, or Prophet's Wrath on a right click or Shift with your key")
end

do
    local ctx = loadClassMacros({ locale = "zhTW" })
    ctx.known[17364], ctx.known[425336] = true, true
    local e = ctx.list()[1]
    check("zhTW stormstrike: pair description", e.description, "目標不存在、已死亡或為友方時自動切換到最近的敵人（可能是"
        .. "還沒開打的怪），開始攻擊並施放風暴打擊；右鍵或 Shift 加按鍵改施放先知之怒")
    check("zhTW stormstrike: body fits the 255-byte macro limit", #e.body <= 255, true)
end

-- The Druid's bear entry: the known bear form (Dire Bear Form first) from any other form, then attacking and Maul.
do
    local ctx = loadClassMacros({ class = "DRUID" })
    local function bear()
        return ctx.CM.List("DRUID")[1]
    end
    local function body(form)
        return ("#showtooltip [form:1] Maul; %s\n/targetenemy [noharm][dead]\n/startattack [harm]\n"
            .. "/cancelform [form,noform:1]\n/cast [noform:1] %s\n/cast [form:1] !Maul\n/startattack [harm]")
            :format(form, form)
    end
    ctx.known[5487] = true
    check("bear: hidden while Maul is unknown", bear(), nil)
    ctx.known[5487], ctx.known[6807] = nil, true
    check("bear: hidden while no bear form is known", bear(), nil)
    ctx.known[5487] = true
    local e = bear()
    check("bear: fields", table.concat({ e.title, e.icon, e.macro, #e.kinds }, " | "),
        "Maul / Bear Form | icon6807 | Tandem Bear | 0")
    check("bear: Bear Form body", e.body, body("Bear Form"))
    check("bear: it is the Druid's pick", ctx.CM.Pick().id, "bear")
    ctx.known[9634] = true
    check("bear: Dire Bear Form once known", bear().body, body("Dire Bear Form"))
    check("bear: body fits the 255-byte macro limit", #bear().body <= 255, true)
    ctx.known[5487] = nil
    check("bear: Dire Bear Form alone is enough", bear().body, body("Dire Bear Form"))
end

do
    local ctx = loadClassMacros({ locale = "zhTW", class = "DRUID" })
    ctx.known[6807], ctx.known[9634] = true, true
    local e = ctx.CM.List("DRUID")[1]
    check("zhTW bear: body fits the 255-byte macro limit", #e.body <= 255, true)
    check("zhTW bear: the description is localized", e.description:find("熊形態", 1, true) ~= nil, true)
end

-- The wolf entry (wolf D1, D2): Ghost Wolf on a plain click, the mount on a right click or with Shift (out of Ghost
-- Wolf first), dismounting while mounted; the mount a collected journal mount, else a mount item in the bags.
local WOLF_HEAD = "#showtooltip\n/cast [nomounted,nobtn:2,nomod:shift] Ghost Wolf\n"
    .. "/cancelform [form,btn:2][form,mod:shift]\n"
local WOLF_ONLY = "#showtooltip\n/cast [nomounted] Ghost Wolf\n/dismount [mounted]"
local WOLF_DESCRIPTION = "Left-click or your key casts Ghost Wolf; right-click summons your mount, leaving Ghost Wolf "
    .. "first (Shift with your key too); while mounted it dismounts"

local function wolfEntry(ctx)
    for _, e in ipairs(ctx.list()) do
        if e.id == "wolf" then
            return e
        end
    end
end

do
    local ctx = loadClassMacros()
    ctx.known[556] = true
    check("wolf: hidden while Ghost Wolf is unknown", ctx.ids(), "recall")
    ctx.known[2645], ctx.known[131] = true, true
    check("wolf: after water, before recall", ctx.ids(), "water,wolf,recall")
    local e = wolfEntry(ctx)
    check("wolf: fields", table.concat({ e.title, e.icon, e.macro, #e.kinds }, " | "),
        "Ghost Wolf | icon2645 | Tandem Wolf | 0")
    check("wolf: no mount casts only Ghost Wolf, dismount last", e.body, WOLF_ONLY)
    check("wolf: no mount at level 60 notes it", e.note, "No mount found")
    check("wolf: description", e.description, WOLF_DESCRIPTION)
    ctx.level = 39
    check("wolf: no note below level 40", tostring(wolfEntry(ctx).note), "nil")
end

do
    local ctx = loadClassMacros()
    ctx.known[2645] = true
    ctx.mounts = { { 580, false, true }, { 2645, true, true, true }, { 580, true, false } }
    local e = wolfEntry(ctx)
    check("wolf: the first collected journal mount not hidden here, even unusable, on right-click or Shift, "
        .. "dismount last", e.body,
        WOLF_HEAD .. "/cast [nomounted,btn:2][nomounted,mod:shift] Timber Wolf\n/dismount [mounted]")
    check("wolf: no note with a mount", tostring(e.note), "nil")
    check("wolf: cancelform comes before the mount line",
        e.body:find("/cancelform", 1, true) < e.body:find("Timber Wolf", 1, true), true)
    ctx.mounts = { { 580, false, true } }
    ctx.bag = { 6948, 5656 }
    ctx.items[6948] = { 15, 0 }
    ctx.items[5656] = { 15, 5 }
    check("wolf: an uncollected journal mount is skipped for a bag mount item", wolfEntry(ctx).body,
        WOLF_HEAD .. "/use [nomounted,btn:2][nomounted,mod:shift] item:5656\n/dismount [mounted]")
    ctx.mounts = { { 580, true, true, true } }
    check("wolf: a collected journal mount hidden on this character is skipped", wolfEntry(ctx).body,
        WOLF_HEAD .. "/use [nomounted,btn:2][nomounted,mod:shift] item:5656\n/dismount [mounted]")
    local calls = 0
    local info = ctx.env.C_MountJournal.GetMountIDs
    ctx.env.C_MountJournal.GetMountIDs = function()
        calls = calls + 1
        return info()
    end
    ctx.list()
    check("wolf: one mount lookup per List pass", calls, 1)
end

do
    local ctx = loadClassMacros()
    ctx.env.TandemDebug = { on = true, log = {} }
    ctx.known[2645] = true
    ctx.bag = { 6948 }
    ctx.items[6948] = { 15, 0 }
    local e = wolfEntry(ctx)
    check("wolf: a Hearthstone in the bags is not a mount", e.body, WOLF_ONLY)
    local text = debugText(ctx.env)
    check("wolf debug: the class 15 bag item", text:match("class macros: bag item 6948 class=15 subclass=0") ~= nil,
        true)
    check("wolf debug: the mount source", text:match("class macros: mount source=nil value=nil") ~= nil, true)
end

do
    local ctx = loadClassMacros({ locale = "zhTW" })
    ctx.known[2645] = true
    ctx.mounts = { { 580, true, true } }
    local e = wolfEntry(ctx)
    check("zhTW wolf: body", e.body, "#showtooltip\n/cast [nomounted,nobtn:2,nomod:shift] 幽魂之狼\n"
        .. "/cancelform [form,btn:2][form,mod:shift]\n/cast [nomounted,btn:2][nomounted,mod:shift] 森林狼\n"
        .. "/dismount [mounted]")
    check("zhTW wolf: description", e.description, "左鍵或按鍵施放幽魂之狼；右鍵召喚坐騎，會先解除幽魂之狼（Shift "
        .. "加按鍵亦可）；騎乘中則下坐騎")
    ctx.mounts = nil
    check("zhTW wolf: note", wolfEntry(ctx).note, "找不到坐騎")
end

-- The heal entry (D1-D4): Lesser Healing Wave on a left click or the key, Healing Wave on a right click or with
-- Shift, on the friendly living target, else the player (no mouseover); shown once both are known.

do
    local ctx = loadClassMacros()
    ctx.known[66842], ctx.known[66843], ctx.known[17364] = true, true, true
    ctx.known[8004] = true
    check("heal: not shown with only Lesser Healing Wave", ctx.ids(), "totems,stormstrike")
    ctx.known[8004], ctx.known[331] = nil, true
    check("heal: not shown with only Healing Wave", ctx.ids(), "totems,stormstrike")
    ctx.known[8004] = true
    check("heal: after totems once both are known", ctx.ids(), "totems,heal,stormstrike")
    local e = ctx.list()[2]
    check("heal: fields, icon of 8004", table.concat({ e.title, e.icon, e.macro, #e.kinds }, " | "),
        "Lesser Healing Wave / Healing Wave | icon8004 | Tandem Heal | 0")
    check("heal: body", e.body, "#showtooltip\n/cast " .. HEAL_LEFT .. " Lesser Healing Wave; " .. HEAL_RIGHT
        .. " Healing Wave")
    check("heal: body never targets the mouseover", e.body:find("@mouseover", 1, true), nil)
    check("heal: body fits the 255-byte macro limit", #e.body <= 255, true)
    check("heal: description", e.description,
        "Left-click or your key casts Lesser Healing Wave, right-click or Shift with your key casts Healing Wave")
end

do
    local ctx = loadClassMacros()
    ctx.env.TandemDebug = { on = true, log = {} }
    ctx.known[331] = true
    ctx.list()
    ctx.list()
    local text = debugText(ctx.env)
    check("heal debug: each spell logged once per login",
        tostring(text:match("class macros: heal 8004 known=false") ~= nil) .. " "
            .. tostring(text:match("class macros: heal 331 known=true") ~= nil) .. " "
            .. select(2, text:gsub("heal %d+ known", "")), "true true 2")
end

do
    local ctx = loadClassMacros({ locale = "zhTW" })
    ctx.known[8004], ctx.known[331] = true, true
    local e = ctx.list()[1]
    check("zhTW heal: body and description", e.body .. " | " .. e.description, "#showtooltip\n/cast " .. HEAL_LEFT
        .. " 次級治療波; " .. HEAL_RIGHT .. " 治療波 | 左鍵或按鍵施放次級治療波，右鍵或 Shift+按鍵施放治療波")
    check("zhTW heal: body fits the 255-byte macro limit", #e.body <= 255, true)
end

-- The bolt and shocks entries (D1, D3, D4): shown once the first spell is known, with the one-spell body until the
-- second is known, then the second on a right click or with Shift; never the mouseover, no enemy targeting.
do
    local ctx = loadClassMacros()
    ctx.known[66842], ctx.known[66843], ctx.known[8004], ctx.known[331] = true, true, true, true
    ctx.known[526], ctx.known[2870], ctx.known[17364], ctx.known[556] = true, true, true, true
    ctx.known[421], ctx.known[8050] = true, true
    check("bolt/shocks: not shown with only the second spell", ctx.ids(), "cure,totems,heal,stormstrike,recall")
    ctx.known[421], ctx.known[8050] = nil, nil
    ctx.known[403], ctx.known[8042] = true, true
    check("bolt/shocks: in order once the first spell is known", ctx.ids(),
        "cure,totems,heal,bolt,shocks,rank1,stormstrike,recall")
    local l = ctx.list()
    local function fields(e)
        return table.concat({ e.title, e.icon, e.macro, #e.kinds, tostring(e.note) }, " | ")
    end
    check("bolt: one-spell fields and note", fields(l[4]),
        "Lightning Bolt | icon403 | Tandem Bolt | 0 | Chain Lightning not learned yet")
    check("bolt: one-spell body", l[4].body, "#showtooltip\n/cast Lightning Bolt")
    check("shocks: one-spell fields and note", fields(l[5]),
        "Earth Shock | icon8042 | Tandem Shocks | 0 | Flame Shock not learned yet")
    check("shocks: one-spell body", l[5].body, "#showtooltip\n/cast Earth Shock")
    ctx.known[421], ctx.known[8050] = true, true
    l = ctx.list()
    check("bolt: pair fields, no note", fields(l[4]),
        "Lightning Bolt / Chain Lightning | icon403 | Tandem Bolt | 0 | nil")
    check("bolt: pair body", l[4].body, "#showtooltip\n/cast [btn:2][mod:shift] Chain Lightning; Lightning Bolt")
    check("shocks: pair fields, no note", fields(l[5]),
        "Earth Shock / Flame Shock | icon8042 | Tandem Shocks | 0 | nil")
    check("shocks: pair body", l[5].body, "#showtooltip\n/cast [btn:2][mod:shift] Flame Shock; Earth Shock")
    check("bolt/shocks: cast drops the #showtooltip line", l[4].cast .. " | " .. l[5].cast,
        "/cast [btn:2][mod:shift] Chain Lightning; Lightning Bolt | /cast [btn:2][mod:shift] Flame Shock; Earth Shock")
    check("bolt/shocks: descriptions", l[4].description .. " | " .. l[5].description, "Left-click or your key casts "
        .. "Lightning Bolt on your target, right-click or Shift with your key casts Chain Lightning | Left-click or "
        .. "your key casts Earth Shock on your target, right-click or Shift with your key casts Flame Shock")
    ctx.names = { [403] = "Lightning Bolt", [8042] = "Earth Shock" }
    check("bolt/shocks: an unnamed second spell gives the one-spell body", ctx.list()[1].body .. " | "
        .. ctx.list()[2].body, "#showtooltip\n/cast Lightning Bolt | #showtooltip\n/cast Earth Shock")
end

do
    local ctx = loadClassMacros({ locale = "zhTW" })
    ctx.known[403], ctx.known[8042] = true, true
    local l = ctx.list()
    check("zhTW bolt/shocks: one-spell titles, bodies and notes", table.concat({ l[1].title, l[1].body, l[1].note,
        l[2].title, l[2].body, l[2].note }, " | "),
        "閃電箭 | #showtooltip\n/cast 閃電箭 | 尚未學會閃電鏈 | 地震術 | #showtooltip\n/cast 地震術 | 尚未學會烈焰震擊")
    ctx.known[421], ctx.known[8050] = true, true
    l = ctx.list()
    check("zhTW bolt/shocks: pair titles, bodies and descriptions", table.concat({ l[1].title, l[1].body,
        l[1].description, l[2].title, l[2].body, l[2].description }, " | "),
        "閃電箭 / 閃電鏈 | #showtooltip\n/cast [btn:2][mod:shift] 閃電鏈; 閃電箭 | "
        .. "左鍵或按鍵對目標施放閃電箭，右鍵或 Shift 加按鍵施放閃電鏈 | 地震術 / 烈焰震擊 | "
        .. "#showtooltip\n/cast [btn:2][mod:shift] 烈焰震擊; 地震術 | "
        .. "左鍵或按鍵對目標施放地震術，右鍵或 Shift 加按鍵施放烈焰震擊")
end

do
    local ctx = loadClassMacros()
    ctx.env.TandemDebug = { on = true, log = {} }
    ctx.known[403] = true
    ctx.list()
    ctx.list()
    local text = debugText(ctx.env)
    check("bolt/shocks debug: each spell logged once per login", table.concat({
        tostring(text:match("class macros: bolt 403 known=true") ~= nil),
        tostring(text:match("class macros: bolt 421 known=false") ~= nil),
        tostring(text:match("class macros: shocks 8042 known=false") ~= nil),
        tostring(text:match("class macros: shocks 8050 known=false") ~= nil),
        select(2, text:gsub("bolt %d+ known", "")), select(2, text:gsub("shocks %d+ known", "")) }, " "),
        "true true true true 2 2")
end

do
    local ctx = loadClassMacros()
    local CM, db = ctx.CM, ctx.env.TandemDB
    check("pick: nil with nothing shown", CM.Pick(), nil)
    ctx.known[526], ctx.known[2870], ctx.known[17364] = true, true, true
    check("pick: the first shown entry by default", CM.Pick().id, "cure")
    check("pick: SetPick saves a class entry", CM.SetPick("stormstrike"), true)
    check("pick: saved per character key", db.picks["Me"], "stormstrike")
    check("pick: Pick returns the saved entry", CM.Pick().id, "stormstrike")
    check("pick: SetPick rejects an id the class lacks", CM.SetPick("fireball"), false)
    check("pick: SetPick rejects a non-string", CM.SetPick(7), false)
    check("pick: SetPick rejects the removed poison and disease entries",
        tostring(CM.SetPick("poison")) .. " " .. tostring(CM.SetPick("disease")), "false false")
    check("pick: a rejected id writes nothing", db.picks["Me"], "stormstrike")
    ctx.known[17364] = nil
    check("pick: a saved entry no longer shown falls back to the first shown", CM.Pick().id, "cure")
    check("pick: the fallback keeps the saved id", db.picks["Me"], "stormstrike")
    ctx.name = "Alt"
    check("pick: another character has its own pick", CM.Pick().id, "cure")
    CM.SetPick("cure")
    check("pick: the other character's pick saved", db.picks["Alt"], "cure")
    ctx.name = "Me"
    ctx.known[17364] = true
    check("pick: the first character's pick is kept", CM.Pick().id, "stormstrike")
    ctx.name = nil
    check("pick: an unknown character cannot save", CM.SetPick("cure"), false)
    check("pick: an unknown character gets the first shown", CM.Pick().id, "cure")
end

-- The recall entry (D1, D2): Astral Recall while its cooldown reads 0, the Hearthstone while it reads more, both
-- when it cannot be read; right click always the Hearthstone; never the pick.
do
    local ctx = loadClassMacros()
    local CM = ctx.CM
    ctx.known[526], ctx.known[2870], ctx.known[556] = true, true, true
    check("recall: last after the cure", ctx.ids(), "cure,recall")
    local l = ctx.list()
    check("recall: fields", table.concat({ l[2].title, l[2].icon, l[2].macro, tostring(l[2].noPick),
        tostring(l[2].note), #l[2].kinds }, " | "), "Astral Recall | icon556 | Tandem Recall | true | nil | 0")
    check("recall: description", l[2].description, "Left-click casts Astral Recall, or uses your Hearthstone while "
        .. "it is on cooldown; right-click uses your Hearthstone; in combat both use your Hearthstone")
    check("recall: ready state", table.concat({ CM.RecallState() }, ","), "spell")
    check("recall: ready body", l[2].body, RECALL_SPELL)
    check("recall: ready cast", l[2].cast, RECALL_SPELL_CAST)
    check("recall: a combat clause without the item icon API has no combat icon", tostring(l[2].combat) .. " | "
        .. tostring(l[2].combatIcon), "true | nil")
    local cItem = ctx.env.C_Item
    ctx.env.GetItemIcon = function(id) return id == 6948 and "icon6948" or nil end
    ctx.env.C_Item = { GetItemIconByID = function(id) return id == 6948 and 134414 or nil end }
    check("recall: the combat icon is the Hearthstone's, read by GetItemIconByID first",
        ctx.list()[2].combatIcon .. " | " .. tostring(ctx.list()[1].combatIcon), "134414 | nil")
    ctx.env.C_Item = cItem
    check("recall: GetItemIcon is the combat icon's fallback", ctx.list()[2].combatIcon, "icon6948")
    local combat = {}
    for _, state in ipairs({ "spell", "item", "unknown" }) do
        local b = ctx.CM.List("SHAMAN", state)[2].body
        combat[#combat + 1] = state .. "=" .. tostring((b:find("#showtooltip [combat] item:6948;", 1, true) == 1
            and b:find("\n/use [combat][btn:2] item:6948\n", 1, true) ~= nil) or b == RECALL_ITEM)
    end
    check("recall: in combat every body with a Hearthstone shows and uses it", table.concat(combat, " "),
        "spell=true item=true unknown=true")
    ctx.cd = { 100, 1.5 }
    check("recall: the global cooldown counts as ready", CM.RecallState(), "spell")
    ctx.cd = { 100, 900 }
    check("recall: on cooldown, ready at its end", table.concat({ CM.RecallState() }, ","), "item,1000")
    check("recall: on cooldown body", ctx.list()[2].body, RECALL_ITEM)
    ctx.hearths = 0
    l = ctx.list()
    check("recall: no Hearthstone casts Astral Recall without a combat clause and notes it", l[2].body .. " | "
        .. l[2].note .. " | " .. tostring(l[2].body:find("combat", 1, true)),
        RECALL_NONE .. " | No Hearthstone in your bags | nil")
    check("recall: no Hearthstone and unreadable has no combat clause either",
        ctx.CM.List("SHAMAN", "unknown")[2].body, RECALL_NONE)
    check("recall: no Hearthstone, no combat clause or icon", tostring(l[2].combat) .. " | "
        .. tostring(l[2].combatIcon), "nil | nil")
    ctx.hearths = 1
    ctx.cd = { "S", 900 }
    check("recall: a secret start is unknown", table.concat({ CM.RecallState() }, ","), "unknown")
    check("recall: unknown body", ctx.list()[2].body, RECALL_UNKNOWN)
    ctx.cd = { 100, nil }
    check("recall: a missing duration is unknown", CM.RecallState(), "unknown")
    ctx.cd = { 100, 900 }
    check("recall: List takes the state given", ctx.CM.List("SHAMAN", "spell")[2].body, RECALL_SPELL)
    check("recall: Pick takes it too", ctx.CM.Pick("unknown").id, "cure")
    ctx.env.C_Spell = { GetSpellCooldown = function(id)
        return id == 556 and { startTime = 0, duration = 0, isEnabled = true } or nil
    end }
    check("recall: C_Spell.GetSpellCooldown's table is read first", CM.RecallState(), "spell")
    ctx.env.C_Spell = { GetSpellCooldown = function() return { startTime = "S", duration = "S" } end }
    check("recall: secret table fields are unknown", CM.RecallState(), "unknown")
end

do
    local ctx = loadClassMacros()
    local CM, db = ctx.CM, ctx.env.TandemDB
    ctx.known[556] = true
    check("recall pick: never the pick, even alone", tostring(CM.Pick()), "nil")
    check("recall pick: SetPick refuses it", CM.SetPick("recall"), false)
    ctx.known[17364] = true
    CM.SetPick("stormstrike")
    check("recall pick: the saved pick stays", tostring(CM.SetPick("recall")) .. " " .. db.picks["Me"] .. " "
        .. CM.Pick().id, "false stormstrike stormstrike")
end

do
    local ctx = loadClassMacros()
    ctx.env.TandemDebug = { on = true, log = {} }
    ctx.CM.RecallState()
    ctx.CM.RecallState()
    ctx.cd = { 100, 900 }
    ctx.CM.RecallState()
    ctx.cd = { "S", 900 }
    ctx.CM.RecallState()
    local text = debugText(ctx.env)
    check("recall debug: the raw types per state", table.concat({
        tostring(text:match("recall state=spell start=number duration=number") ~= nil),
        tostring(text:match("recall state=item start=number duration=number") ~= nil),
        tostring(text:match("recall state=unknown start=secret duration=number") ~= nil) }, " "), "true true true")
    check("recall debug: once per state change", select(2, text:gsub("recall state=", "")), 3)
end

do
    local ctx = loadClassMacros({ locale = "zhTW" })
    ctx.known[556] = true
    ctx.hearths = 0
    local e = ctx.list()[1]
    check("zhTW recall: body, description and note", e.body .. " | " .. e.description .. " | " .. e.note,
        "#showtooltip 星界傳送\n/use [btn:2] item:6948; 星界傳送 | 左鍵施放星界傳送，冷卻中則使用爐石；右鍵使用爐石；"
            .. "戰鬥中兩鍵都使用爐石 | 背包裡沒有爐石")
    ctx.hearths = 1
    local spell, unknown = ctx.CM.List("SHAMAN", "spell")[1].body, ctx.CM.List("SHAMAN", "unknown")[1].body
    check("zhTW recall: the combat bodies name the spell and fit a macro", tostring(spell:find("/cast [combat] 星界傳送\n"
        .. "/cast [nocombat,nobtn:2] 星界傳送", 1, true) ~= nil and #spell <= 255 and #unknown <= 255), "true")
end

-- The trinket entry (D1, D2, D3): no spell, shown while a trinket is worn, the upper one on a left click or the key
-- and the lower one on a right click or with Shift; its title is the locale's and its icon the worn trinket's.
do
    local ctx = loadClassMacros()
    local worn, textures = {}, {}
    ctx.known[131], ctx.known[2645] = true, true
    check("trinket: absent without the inventory API", ctx.ids(), "water,wolf")
    ctx.env.GetInventoryItemID = function(unit, slot) return unit == "player" and worn[slot] or nil end
    ctx.env.GetInventoryItemTexture = function(unit, slot) return unit == "player" and textures[slot] or nil end
    check("trinket: absent with both slots empty", ctx.ids(), "water,wolf")
    worn[14] = 18854
    check("trinket: shown before water with the lower slot worn", ctx.ids(), "trinket,water,wolf")
    local e = ctx.list()[1]
    check("trinket: the question mark while no slot has a texture", e.icon, "Interface\\Icons\\INV_Misc_QuestionMark")
    textures[14] = "lower"
    check("trinket: the lower trinket's icon while the upper slot is empty", ctx.list()[1].icon, "lower")
    worn[13], textures[13], worn[14] = 18834, "upper", nil
    e = ctx.list()[1]
    check("trinket: shown with the upper slot worn", ctx.ids(), "trinket,water,wolf")
    check("trinket: title, icon and macro", e.title .. " | " .. e.icon .. " | " .. e.macro,
        "Trinket | upper | Tandem Trinket")
    check("trinket: body", e.body, "#showtooltip\n/use [btn:2][mod:shift] 14; 13")
    check("trinket: cast drops the tooltip line", e.cast, "/use [btn:2][mod:shift] 14; 13")
    check("trinket: description", e.description, "Left-click or your key uses your upper trinket, right-click or "
        .. "Shift with your key uses your lower trinket")
    check("trinket: no kinds, note or combat clause, and it may be the pick",
        #e.kinds .. " " .. tostring(e.note) .. " " .. tostring(e.combat) .. " " .. tostring(e.noPick), "0 nil nil nil")
    local water = ctx.list()[2]
    check("trinket: the other rows keep their title and icon", water.title .. " | " .. water.icon,
        "Water Breathing | icon131")
    ctx.known[131], ctx.known[2645] = nil, nil
    check("trinket: the pick when it alone is shown", ctx.CM.Pick().id, "trinket")
end

do
    local ctx = loadClassMacros({ locale = "zhTW" })
    ctx.env.GetInventoryItemID = function(_, slot) return slot == 13 and 18834 or nil end
    ctx.env.GetInventoryItemTexture = function() return nil end
    local e = ctx.list()[1]
    check("zhTW trinket: title, body and description", e.title .. " | " .. e.body .. " | " .. e.description,
        "飾品 | #showtooltip\n/use [btn:2][mod:shift] 14; 13 | 左鍵或按鍵使用上方飾品，右鍵或 Shift 加按鍵使用下方飾品")
end

do
    local ctx = loadClassMacros({ db = { schemaVersion = 11, picks = { ["Me"] = "cure" } } })
    ctx.known[526], ctx.known[2870] = true, true
    check("pick: a saved pick survives the load", ctx.CM.Pick().id, "cure")
    check("pick: a valid picks key prints only the load line", #ctx.printed, 1)
end

do
    local ctx = loadClassMacros({ db = { schemaVersion = 11, picks = { ["Me"] = "poison" } } })
    ctx.known[526], ctx.known[2870], ctx.known[17364] = true, true, true
    check("pick: a saved pick of the removed poison entry falls back to the first shown", ctx.CM.Pick().id, "cure")
end

do
    local _, printed, env = loadWithDB({ schemaVersion = 11, picks = { ["Me"] = "cure", ["Alt"] = 3,
        ["Bad"] = "", [""] = "poison", [5] = "poison", ["Tab"] = { "poison" } } })
    check("picks: string ids are kept, the rest dropped", dump(env.TandemDB.picks), dump({ ["Me"] = "cure" }))
    check("picks: each invalid pick is counted", printed[2], "Tandem: dropped 5 invalid or unused saved entries")
    _, printed, env = loadWithDB({ schemaVersion = 11, picks = "bad" })
    check("picks: a non-table picks is dropped", tostring(env.TandemDB.picks) .. " " .. printed[2],
        "nil Tandem: dropped 1 invalid or unused saved entries")
    local newer = loadWithDB({ schemaVersion = 12, picks = { ["Me"] = "cure" } }).Store
    check("picks: a newer db reads no pick", newer.Pick("Me"), nil)
    check("picks: a newer db blocks SetPick", newer.SetPick("Me", "cure"), false)
end

-- Food (eat button U1): bag food and drink classified by tooltip, ranked (D2), and the click's macro text (D1).

-- Loads the addon in locale with bags of ctx.bags ({ {id, count}, ... } per bag 0..4) and tooltips of tips
-- ({[id] = {left texts}}; a text starting with "!" is shown red); returns ctx with addon, env.
local function loadFood(locale, tips, bags)
    local ctx = loadStats(locale)
    ctx.env.C_TooltipInfo = { GetItemByID = function(id)
        if not tips[id] then
            return nil
        end
        local lines = {}
        for i, text in ipairs(tips[id]) do
            local red = text:sub(1, 1) == "!"
            lines[i] = { leftText = red and text:sub(2) or text,
                leftColor = red and { r = 1, g = 0.1, b = 0.1 } or { r = 1, g = 1, b = 1 } }
        end
        return { lines = lines }
    end }
    ctx.env.C_Container = {
        GetContainerNumSlots = function(bag) return bags[bag + 1] and #bags[bag + 1] or 0 end,
        GetContainerItemID = function(bag, slot) return bags[bag + 1][slot][1] end,
        GetContainerItemInfo = function(bag, slot) return { stackCount = bags[bag + 1][slot][2] } end,
    }
    return ctx
end

-- Returns the food and drink Pick chooses from a fresh Scan, as "foodID/drinkID" ("-" for none).
local function picked(ctx, wellFed)
    local food, drink = ctx.addon.Food.Pick(ctx.addon.Food.Scan(), wellFed)
    return (food and food.id or "-") .. "/" .. (drink and drink.id or "-")
end

do
    local bread = "Use: Restores 61.2 health over 18 sec. Must remain seated while eating."
    local water = "Use: Restores 151.2 mana over 18 sec. Must remain seated while drinking."
    local tips = {
        [10] = { "Bread", bread },
        [11] = { "Big Bread", "Use: Restores 243.6 health over 21 sec. Must remain seated while eating." },
        [12] = { "Fish Soup", "Use: Restores 61.2 health over 18 sec. Must remain seated while eating. If you spend "
            .. "at least 10 seconds eating you will become well fed and restore 8 mana every 5 seconds for 10 min." },
        [13] = { "Water", water },
        [14] = { "Conjured Water", "Conjured Item", water },
        [15] = { "Biscuit", "Conjured Item",
            "Use: Restores 2148 health and 4410 mana over 30 sec. Must remain seated while eating." },
        [16] = { "Feast", "!Requires Level 55",
            "Use: Restores 2000 health over 30 sec. Must remain seated while eating." },
        [17] = { "Odd Snack", "Use: Heals you a lot. Must remain seated while eating." },
        [18] = { "Sword", "Main Hand" },
        [19] = { "Healthstone", "Use: Instantly restores 500 health." },
        [20] = { "Bread", bread },
    }
    local Food = loadFood("enUS", tips, {}).addon.Food
    local function scanOf(bags)
        local ctx = loadFood("enUS", tips, bags)
        return ctx, ctx.addon.Food.Scan()
    end

    local _, list = scanOf({ { { 10, 5 }, { 13, 2 }, { 18, 1 } }, { { 15, 3 } } })
    check("food: scan keeps only food and drink", #list, 3)
    check("food: decimal health", list[1].health, 61.2)
    check("food: decimal mana", list[2].mana, 151.2)
    check("food: a combined line gives health and mana", list[3].health .. "/" .. list[3].mana, "2148/4410")
    check("food: conjured read", tostring(list[3].conjured) .. tostring(list[1].conjured), "truefalse")
    check("food: stack count read", list[1].count, 5)
    check("food: slot kept", list[3].bag .. ":" .. list[3].slot, "1:1")
    local _, soup = scanOf({ { { 12, 1 } } })
    check("food: well-fed text in the use line is buff food", soup[1].buff, true)
    check("food: a well-fed mana bonus is not a drink", soup[1].mana, 0)
    local _, blocked = scanOf({ { { 16, 1 } } })
    check("food: a red requirement leaves the item out", #blocked, 0)
    local _, stone = scanOf({ { { 19, 1 } } })
    check("food: a healthstone is not food", #stone, 0)
    local _, unloaded = scanOf({ { { 99, 1 } } })
    check("food: an unloaded item is left out", #unloaded, 0)

    check("food: buff food beats a bigger restore",
        picked(loadFood("enUS", tips, { { { 11, 1 }, { 12, 1 } } })), "12/-")
    check("food: buff ignored when well fed",
        picked(loadFood("enUS", tips, { { { 11, 1 }, { 12, 1 } } }), true), "11/-")
    check("food: higher amount first", picked(loadFood("enUS", tips, { { { 10, 1 }, { 11, 1 } } })), "11/-")
    check("food: conjured first at equal amount", picked(loadFood("enUS", tips, { { { 13, 1 }, { 14, 9 } } })), "-/14")
    check("food: smaller stack first", picked(loadFood("enUS", tips, { { { 10, 4 } }, { { 20, 2 } } })), "20/-")
    check("food: lower id breaks a tie", picked(loadFood("enUS", tips, { { { 20, 2 }, { 10, 2 } } })), "10/-")
    check("food: a both item counts as food and drink",
        picked(loadFood("enUS", tips, { { { 10, 1 }, { 13, 1 }, { 15, 1 } } })), "15/15")

    local ctx = loadFood("enUS", tips, { { { 17, 1 } } })
    ctx.env.TandemDebug = { on = true, log = {} }
    check("food: an unmatched seated item is not a candidate", #ctx.addon.Food.Scan(), 0)
    check("food: an unmatched seated item is logged with its lines",
        (ctx.env.TandemDebug.log[1] or ""):match("food unmatched 17: Odd Snack | Use: Heals you a lot") ~= nil, true)
    ctx.addon.Food.Scan()
    local unmatched = 0
    for _, line in ipairs(ctx.env.TandemDebug.log) do
        unmatched = unmatched + (line:find("food unmatched", 1, true) and 1 or 0)
    end
    check("food: an unmatched item is logged once", unmatched, 1)

    check("macro: uses the item", Food.Macro({ id = 10 }), "/use item:10")
    check("macro: nothing without an item", Food.Macro(nil), nil)
end

do
    local tips = {
        [1] = { "麵包", "使用：在18秒內恢復61.2點生命力。進食時必須保持坐姿。" },
        [2] = { "魔法水", "魔法製造的物品", "使用：在18秒內恢復151.2點法力值。喝水時必須保持坐姿。" },
        [4] = { "治療藥水", "使用：恢復70到90點生命力。" },
        [3] = { "湯", "使用：在18秒內恢復61.2點生命力。進食時必須保持坐姿。如果你花費至少10秒鐘進食，你將會充分進食並每5秒恢復8點法力值。" },
    }
    local list = loadFood("zhTW", tips, { { { 1, 1 }, { 2, 1 }, { 3, 1 } } }).addon.Food.Scan()
    check("food zhTW: health", list[1].health, 61.2)
    check("food zhTW: mana and conjured", list[2].mana .. tostring(list[2].conjured), "151.2true")
    check("food zhTW: buff food, its mana bonus is not a drink", tostring(list[3].buff) .. list[3].mana, "true0")
    local potion = loadFood("zhTW", tips, { { { 4, 1 } } }).addon.Food.Scan()
    check("food zhTW: a potion range is not food", #potion, 0)
end

do
    local ctx = loadFood("enUS", {}, {})
    local auras = {}
    ctx.env.C_UnitAuras = { GetAuraDataByIndex = function(_, i)
        return auras[i] and { name = auras[i] } or nil
    end }
    local Auras = ctx.addon.Food.Auras
    auras = { "Food", "Well Fed", "Arcane Intellect" }
    check("auras: eating and well fed", table.concat({ tostring(Auras()) , tostring(select(2, Auras())),
        tostring(select(3, Auras())) }, ","), "true,false,true")
    auras = { "Drink" }
    check("auras: drinking", tostring(select(2, Auras())), "true")
    ctx.env.InCombatLockdown = function() return true end
    check("auras: not read in combat", tostring(select(2, Auras())), "false")
    ctx.env.InCombatLockdown = function() return false end
    ctx.env.C_UnitAuras.GetAuraDataByIndex = function() error("secret") end
    check("auras: a raise reads nothing", tostring(select(2, Auras())), "false")
    ctx.env.C_UnitAuras.GetAuraDataByIndex = function(_, i)
        return ({ "Arcane Intellect" })[i] and { name = "Arcane Intellect" } or nil
    end
    ctx.env.TandemDebug = { on = true, log = {} }
    Auras()
    Auras()
    check("auras: unmatched buffs logged once while debugging", #ctx.env.TandemDebug.log, 1)
    check("auras: the log names them",
        (ctx.env.TandemDebug.log[1] or ""):match("food auras unmatched: Arcane Intellect") ~= nil, true)
end

-- Craft flyout (craft flyout U2, D2, D3, D4): one secure button left of the class macro button while the layout is on,
-- left click making its picked entry, right click using its item, with an arrow opening up to ten rows. Loads
-- loadRole(opts); ctx.craft(), ctx.craftArrow(), ctx.craftList() and ctx.craftRow(i) are its frames; ctx.stubCrafts
-- (list) replaces Crafts.List with list (in order), SetPick with one that records the pick, moves it first and
-- updates as Crafts' change listener would, and TryCraft with one answering ctx.crafted (calls counted in ctx.tries).
-- ctx.craftClick(b, button) clicks b as the client would (PreClick, the wrap, the action into ctx.made, PostClick).
local PLACEHOLDER = "Interface\\Icons\\Trade_Engineering"
local function loadCraft(opts)
    local ctx = loadRole(opts)
    local function named(name)
        for _, w in ipairs(ctx.ui.widgets) do
            if w.name == name then
                return w
            end
        end
    end
    function ctx.craft() return named("TandemCraftButton") end
    function ctx.craftArrow() return named("TandemCraftArrow") end
    function ctx.craftList() return named("TandemCraftList") end
    function ctx.craftRow(i) return named("TandemCraftRow" .. i) end
    ctx.picks, ctx.tries = {}, 0
    function ctx.stubCrafts(list)
        local Crafts = ctx.addon.Crafts
        Crafts.List = function()
            local out = {}
            for i, e in ipairs(list) do
                out[i] = e
            end
            return out
        end
        Crafts.SetPick = function(id)
            ctx.picks[#ctx.picks + 1] = id
            for i, e in ipairs(list) do
                if e.id == id then
                    table.insert(list, 1, table.remove(list, i))
                end
            end
            ctx.addon.CraftFlyout.Update()
            return true
        end
        Crafts.TryCraft = function()
            ctx.tries = ctx.tries + 1
            return ctx.crafted == true
        end
        ctx.addon.CraftFlyout.Update()
    end
    function ctx.craftClick(b, button)
        button = button or "LeftButton"
        local n = button == "LeftButton" and "1" or "2"
        if b.attrs and b.attrs._onclick then
            runSnippet(b.attrs._onclick, b, b)
        end
        if b.scripts.PreClick then
            b.scripts.PreClick(b, button)
        end
        for _, w in ipairs(ctx.craftWraps) do
            if w.frame == b and w.script == "OnClick" then
                runSnippet(w.pre, b, w.header)
            end
        end
        if b.scripts.OnClick then
            b.scripts.OnClick(b, button)
        end
        local kind = b.attrs and b.attrs["type" .. n]
        ctx.made = kind and (kind .. " " .. tostring(b.attrs[(kind == "spell" and "spell" or "item") .. n])) or "none"
        if b.scripts.PostClick then
            b.scripts.PostClick(b, button)
        end
    end
    return ctx
end

local function craftAttrs(b)
    local a = b.attrs or {}
    return table.concat({ tostring(a.type1), tostring(a.spell1), tostring(a.type2), tostring(a.item2) }, " ")
end

local function craftEntries(n)
    local out = {}
    for i = 1, n do
        out[i] = { id = "spell:" .. (100 + i), kind = "spell", name = "Make " .. i, icon = "icon" .. i,
            spell = 100 + i, item = 200 + i }
    end
    return out
end

local function xOf(b)
    local p = b.points[#b.points]
    return tostring(p and p[4])
end

do
    local ctx = loadCraft()
    ctx.env.TandemDebug = { on = true, log = {} }
    ctx.known[526], ctx.known[2870], ctx.known[5504] = true, true, true
    ctx.content[0] = { 10 }
    ctx.fire("PLAYER_LOGIN")
    local main, arrow, list = ctx.craft(), ctx.craftArrow(), ctx.craftList()
    check("craft flyout: a secure main button on UIParent, an arrow and a list of ten rows", table.concat({
        main.template, tostring(main.parent == ctx.env.UIParent), main.width .. "x" .. main.height, arrow.template,
        list.template, tostring(ctx.craftRow(10) ~= nil), tostring(ctx.craftRow(11) == nil),
        ctx.craftRow(1).template }, " "),
        "SecureActionButtonTemplate true 28x28 SecureHandlerClickTemplate SecureHandlerBaseTemplate true true "
            .. "SecureActionButtonTemplate")
    check("craft flyout: hidden while the layout is off", tostring(main.shown) .. " " .. tostring(list.shown),
        "false false")
    ctx.run("layout on")
    check("craft flyout: the Rod, Flyout, Craft, Mute, Role order", table.concat({ xOf(ctx.button()),
        xOf(ctx.main()), xOf(main), xOf(ctx.mute()), xOf(ctx.role()) }, " "), "-76 -108 -140 -172 -204")
    local p = main.points[#main.points]
    check("craft flyout: anchored to UIParent at the rod button's height", table.concat({ p[1],
        tostring(p[2] == ctx.env.UIParent), p[3], p[5] }, " "), "BOTTOMRIGHT true BOTTOMRIGHT 8")
    check("craft flyout: NextX is left of the shown button", ctx.addon.CraftFlyout.NextX(), -172)
    check("craft flyout: a spell entry makes by spell ID and uses its item", craftAttrs(main) .. " "
        .. main.attrs.entry, "spell 5504 item item:5350 spell:5504")
    check("craft flyout: clicks on mouse-up only", table.concat(main.clicks, " ") .. " "
        .. tostring(main.attrs.useOnKeyDown) .. " " .. tostring(ctx.craftRow(1).attrs.useOnKeyDown),
        "AnyUp false false")
    check("craft flyout: the arrow shows with entries", arrow.shown, true)
    check("craft flyout: the secure snippets are wired", tostring(arrow.attrs._onclick
        == ctx.addon.CraftFlyout.SNIPPETS.arrow) .. " " .. tostring(arrow.refs.list == list) .. " "
        .. tostring(list.refs.main == main) .. " " .. #ctx.craftWraps, "true true true 11")
    local craftsLog = table.concat(ctx.env.TandemDebug.crafts or {}, "\n")
    check("craft flyout: the login and update go to TandemDebug.crafts", tostring(craftsLog:match(
        "craft flyout login: made=true secure=true rows=10") ~= nil) .. " " .. tostring(craftsLog:match(
        "craft flyout update: on=true shown=spell:5504 entries=1 pick=spell:5504 x=%-140") ~= nil) .. " "
        .. tostring(debugText(ctx.env):find("craft flyout", 1, true) ~= nil), "true true false")
    main.scripts.OnEnter(main)
    check("craft flyout: tooltip of a spell entry", ctx.tip.title .. " / " .. texts(ctx.tip),
        "spell:5504 / Left click: make / Right click: use")

    ctx.content[0] = {}
    ctx.fire("BAG_UPDATE_DELAYED")
    check("craft flyout: follows the class macro button when the rod button hides", xOf(main) .. " " .. xOf(ctx.mute()),
        "-108 -140")
    ctx.run("layout off")
    check("craft flyout: hidden with the layout off; NextX falls back to Cure.NextX", tostring(main.shown) .. " "
        .. tostring(ctx.addon.CraftFlyout.NextX() == ctx.addon.Cure.NextX()), "false true")
end

do
    local ctx = loadCraft()
    ctx.known[526], ctx.known[2870] = true, true
    ctx.content[0] = { 10 }
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    local main = ctx.craft()
    check("craft flyout: with no entries shown with a placeholder and no actions", table.concat({ tostring(main.shown),
        tostring(main.icon.texture), craftAttrs(main), tostring(ctx.craftArrow().shown),
        tostring(ctx.craftRow(1).shown),
        xOf(main), xOf(ctx.mute()) }, " "), "true " .. PLACEHOLDER .. " nil nil nil nil false false -140 -172")
    main.scripts.OnEnter(main)
    check("craft flyout: the empty tooltip says how to fill the list", ctx.tip.title .. " / " .. texts(ctx.tip),
        "Craft button / Cast an item-making spell or open a profession once to fill this list")
    ctx.craftClick(main)
    check("craft flyout: an empty button makes nothing", ctx.made, "none")
end

do
    local ctx = loadCraft()
    ctx.known[526], ctx.known[2870] = true, true
    ctx.content[0] = { 10 }
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    local list = craftEntries(11)
    list[2] = { id = "recipe:2538", kind = "recipe", name = "Charred Wolf Meat", icon = "meat", recipe = 2538,
        profession = "Cooking", item = 2679 }
    list[3].item = nil
    ctx.stubCrafts(list)
    local main = ctx.craft()
    local ids = {}
    for i = 1, 10 do
        ids[i] = ctx.craftRow(i).shown and ctx.craftRow(i).attrs.entry or "-"
    end
    check("craft flyout: ten rows in list order, the 11th entry dropped", table.concat(ids, ","),
        "spell:101,recipe:2538,spell:103,spell:104,spell:105,spell:106,spell:107,spell:108,spell:109,spell:110")
    check("craft flyout: the main button shows the first entry", craftAttrs(main) .. " " .. main.icon.texture,
        "spell 101 item item:201 icon1")
    check("craft flyout: a recipe row casts its profession and uses its item", craftAttrs(ctx.craftRow(2)),
        "spell Cooking item item:2679")
    check("craft flyout: a row without an item has no use action", craftAttrs(ctx.craftRow(3)), "spell 103 nil nil")

    local cl = ctx.craftList()
    ctx.craftClick(ctx.craftArrow())
    check("craft flyout: the arrow opens the list", cl.shown, true)
    ctx.craftClick(ctx.craftRow(4), "RightButton")
    check("craft flyout: a row's right click uses its item", ctx.made, "item item:204")
    check("craft flyout: and re-points the main button through the snippet, closing the list", craftAttrs(main) .. " "
        .. main.attrs.entry .. " " .. tostring(cl.shown) .. " " .. table.concat(ctx.picks, ","),
        "spell 104 item item:204 spell:104 false spell:104")
    check("craft flyout: the pick leads the rows", ctx.craftRow(1).attrs.entry, "spell:104")
    check("craft flyout: TryCraft is not asked for a spell or a right click", ctx.tries, 0)

    check("craft flyout: the recipe now in row 3", ctx.craftRow(3).attrs.entry, "recipe:2538")
    ctx.craftClick(ctx.craftRow(3))
    check("craft flyout: a recipe row whose window is not ready casts the profession", ctx.made .. " " .. ctx.tries
        .. " " .. main.attrs.entry, "spell Cooking 1 recipe:2538")
    main.scripts.OnEnter(main)
    check("craft flyout: the recipe's tooltip notes the first click", texts(ctx.tip),
        "The first click opens the profession; the next one makes it / Left click: make / Right click: use")
    ctx.crafted = true
    ctx.craftClick(main)
    check("craft flyout: a crafted recipe click clears type1 for that click only", ctx.made .. " " .. ctx.tries
        .. " " .. tostring(main.attrs.type1), "none 2 spell")
    ctx.craftClick(main, "RightButton")
    check("craft flyout: a recipe's right click uses its item without crafting", ctx.made .. " " .. ctx.tries,
        "item item:2679 2")

    ctx.state.combat = true
    ctx.craftClick(main)
    check("craft flyout: no TryCraft in combat", ctx.made .. " " .. ctx.tries, "spell Cooking 2")
    local before = #ctx.picks
    ctx.craftClick(ctx.craftRow(5))
    check("craft flyout: a row picks in combat through the snippet, saved later", craftAttrs(main) .. " "
        .. (#ctx.picks - before), "spell 105 item item:205 0")
    table.insert(list, 1, { id = "spell:999", kind = "spell", name = "New", icon = "new", spell = 999, item = 998 })
    ctx.addon.CraftFlyout.Update()
    ctx.run("layout off")
    check("craft flyout: nothing changes in combat", tostring(ctx.craftRow(1).attrs.entry) .. " "
        .. tostring(main.shown), "recipe:2538 true")
    ctx.state.combat = false
    ctx.fire("PLAYER_REGEN_ENABLED")
    check("craft flyout: combat's end saves the pick and applies the change", table.concat(ctx.picks, ",", before + 1)
        .. " " .. ctx.craftRow(1).attrs.entry .. " " .. tostring(main.shown), "spell:105 spell:105 false")
end

do
    local ctx = loadCraft({ insecure = true })
    ctx.known[526], ctx.known[2870] = true, true
    ctx.content[0] = { 10 }
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    ctx.stubCrafts(craftEntries(3))
    local main, cl = ctx.craft(), ctx.craftList()
    ctx.craftArrow().scripts.OnClick(ctx.craftArrow())
    check("craft flyout insecure: the arrow opens the list", cl.shown, true)
    ctx.craftClick(ctx.craftRow(3))
    check("craft flyout insecure: a row picks out of combat", craftAttrs(main) .. " " .. tostring(cl.shown) .. " "
        .. table.concat(ctx.picks, ","), "spell 103 item item:203 false spell:103")
    ctx.state.combat = true
    ctx.craftClick(ctx.craftRow(2))
    check("craft flyout insecure: a row does not pick in combat", main.attrs.entry, "spell:103")
end

do
    local ctx = loadCraft({ locale = "zhTW" })
    ctx.known[526], ctx.known[2870] = true, true
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    local main = ctx.craft()
    main.scripts.OnEnter(main)
    check("zhTW craft flyout: the empty tooltip", ctx.tip.title .. " / " .. texts(ctx.tip),
        "製造按鈕 / 施放一次製造物品的法術或打開一次專業技能，就會填入這個清單")
    ctx.stubCrafts(craftEntries(1))
    main.scripts.OnEnter(main)
    check("zhTW craft flyout: the click hints", texts(ctx.tip), "左鍵：製造 / 右鍵：使用")
end

-- Eat button (U2, D1, D3, D4): one secure button left of the layout mode button while the layout is on and a food or
-- drink is in the bags. Loads loadRole(opts) with item 50 bread and 51 water in the locale's text (icons "icon<id>",
-- names "Item <id>"):
-- UnitHealth and UnitPower answer a table, standing in for Forever's secret values; ctx.health and ctx.mana are
-- { cur, max } (only max is answered), ctx.powerType UnitPowerType's answer, ctx.buffs the player's buff names;
-- ctx.scans counts Food.Scan calls and ctx.eat() is TandemEatButton.
local EAT_TIPS = {
    [50] = { "Bread", "Use: Restores 61.2 health over 18 sec. Must remain seated while eating." },
    [51] = { "Water", "Use: Restores 151.2 mana over 18 sec. Must remain seated while drinking." },
}
local EAT_TIPS_ZHTW = {
    [50] = { "麵包", "使用：在18秒內恢復61.2點生命力。進食時必須保持坐姿。" },
    [51] = { "水", "使用：在18秒內恢復151.2點法力值。喝水時必須保持坐姿。" },
}
local function loadEat(opts)
    local ctx = loadRole(opts)
    local tips = opts and opts.locale == "zhTW" and EAT_TIPS_ZHTW or EAT_TIPS
    ctx.health, ctx.mana, ctx.powerType, ctx.buffs, ctx.scans = { 100, 100 }, { 100, 100 }, 0, {}, 0
    local env = ctx.env
    env.UnitHealth = function() return {} end
    env.UnitHealthMax = function(unit) return unit == "player" and ctx.health[2] or nil end
    env.UnitPowerType = function() return ctx.powerType end
    env.UnitPower = function() return {} end
    env.UnitPowerMax = function(_, kind) return kind == 0 and ctx.mana[2] or nil end
    env.C_TooltipInfo = { GetItemByID = function(id)
        local lines = {}
        for i, text in ipairs(tips[id] or { "Item " .. id }) do
            lines[i] = { leftText = text, leftColor = { r = 1, g = 1, b = 1 } }
        end
        return { lines = lines }
    end }
    env.C_Container.GetContainerItemInfo = function() return { stackCount = 1 } end
    local aura = env.C_UnitAuras.GetAuraDataByIndex
    env.C_UnitAuras.GetAuraDataByIndex = function(unit, i, filter)
        if filter == "HELPFUL" then
            return unit == "player" and ctx.buffs[i] and { name = ctx.buffs[i] } or nil
        end
        return aura(unit, i, filter)
    end
    local instant, info = env.C_Item.GetItemInfoInstant, env.C_Item.GetItemInfo
    env.C_Item.GetItemInfoInstant = function(id)
        if EAT_TIPS[id] then
            return id, nil, nil, "", "icon" .. id, 0, 5
        end
        return instant(id)
    end
    env.C_Item.GetItemInfo = function(id)
        if EAT_TIPS[id] then
            return "Item " .. id
        end
        return info(id)
    end
    local scan = ctx.addon.Food.Scan
    ctx.addon.Food.Scan = function()
        ctx.scans = ctx.scans + 1
        return scan()
    end
    function ctx.eat()
        for _, w in ipairs(ctx.ui.widgets) do
            if w.name == "TandemEatButton" then
                return w
            end
        end
    end
    return ctx
end

local function eatState(b)
    local p = b.points[#b.points]
    return table.concat({ tostring(b.shown), tostring(b.attrs and b.attrs.macrotext1),
        tostring(b.attrs and b.attrs.macrotext2), tostring(b.icon.texture),
        tostring(p and p[4]), tostring(p and p[5]) }, " | ")
end

do
    local ctx = loadEat()
    ctx.known[526], ctx.known[2870] = true, true
    ctx.content[0] = { 10, 50, 51 }
    ctx.fire("PLAYER_LOGIN")
    local b = ctx.eat()
    check("eat: a secure button on UIParent", tostring(b ~= nil) .. " " .. b.kind .. " " .. tostring(b.template)
        .. " " .. tostring(b.parent == ctx.env.UIParent) .. " " .. b.width .. "x" .. b.height,
        "true Button SecureActionButtonTemplate true 28x28")
    check("eat: clicks on mouse-up", table.concat(b.clicks, " ") .. " " .. tostring(b.attrs.useOnKeyDown),
        "AnyUp false")
    check("eat: hidden while the layout is off", b.shown, false)
    check("eat: no scan while the layout is off", ctx.scans, 0)
    ctx.run("layout on")
    local p = b.points[#b.points]
    check("eat: anchored to UIParent", tostring(p[1]) .. " " .. tostring(p[2] == ctx.env.UIParent) .. " "
        .. tostring(p[3]), "BOTTOMRIGHT true BOTTOMRIGHT")
    check("eat: shown left of the role button, left eats and right drinks", eatState(b),
        "true | /use item:50 | /use item:51 | icon50 | -236 | 8")
    check("eat: macro buttons per mouse button", b.attrs.type1 .. " " .. b.attrs.type2 .. " " .. tostring(b.attrs.type),
        "macro macro nil")
    b.scripts.OnEnter(b)
    check("eat: tooltip", ctx.tip.title .. " / " .. texts(ctx.tip),
        "Eat and drink / Left-click: eat Item 50 / Right-click: drink Item 51")
    check("eat: the lines white", colour(ctx.tip.lines[1]) .. " " .. colour(ctx.tip.lines[2]), "1,1,1 1,1,1")
    local scans = ctx.scans

    ctx.buffs = { "Food" }
    ctx.fire("UNIT_AURA", "player")
    check("eat: while eating only the right click drinks", tostring(b.attrs.macrotext1) .. " " .. b.attrs.macrotext2,
        "nil /use item:51")
    b.scripts.OnEnter(b)
    check("eat: tooltip while eating", texts(ctx.tip), "Eating… / Right-click: drink Item 51")
    ctx.buffs = { "Food", "Drink" }
    ctx.fire("UNIT_AURA", "player")
    check("eat: while eating and drinking uses nothing",
        tostring(b.attrs.macrotext1) .. " " .. tostring(b.attrs.macrotext2), "nil nil")
    b.scripts.OnEnter(b)
    check("eat: tooltip while eating and drinking", texts(ctx.tip), "Eating… / Drinking…")
    ctx.buffs = { "Drink" }
    ctx.fire("UNIT_AURA", "player")
    check("eat: while drinking only the left click eats", b.attrs.macrotext1 .. " " .. tostring(b.attrs.macrotext2),
        "/use item:50 nil")
    ctx.buffs = {}
    ctx.powerType = 1
    ctx.fire("UNIT_MAXPOWER", "player")
    check("eat: no drink without mana", b.attrs.macrotext1 .. " " .. tostring(b.attrs.macrotext2), "/use item:50 nil")
    b.scripts.OnEnter(b)
    check("eat: no right-click line without mana", texts(ctx.tip), "Left-click: eat Item 50")
    ctx.powerType = 0
    ctx.fire("UNIT_MAXPOWER", "player")
    check("eat: a mana user drinks again", b.attrs.macrotext2, "/use item:51")
    check("eat: health, power and aura events read no tooltips", ctx.scans, scans)

    ctx.state.combat = true
    ctx.content[0] = { 10, 51 }
    ctx.fire("BAG_UPDATE_DELAYED")
    ctx.fire("UNIT_AURA", "player")
    check("eat: in combat the macro waits", b.attrs.macrotext1, "/use item:50")
    check("eat: in combat no tooltips are read", ctx.scans, scans)
    ctx.state.combat = false
    ctx.fire("PLAYER_REGEN_ENABLED")
    check("eat: at combat end the bags are read again", ctx.scans > scans, true)
    check("eat: only the drink left after combat", eatState(b), "true | nil | /use item:51 | icon51 | -236 | 8")
    ctx.fire("GET_ITEM_INFO_RECEIVED", 51, true)
    check("eat: item info reads the bags again", ctx.scans > scans + 1, true)

    ctx.content[0] = { 10 }
    ctx.fire("BAG_UPDATE_DELAYED")
    check("eat: hidden with no food or drink", b.shown, false)
    ctx.state.combat = true
    ctx.content[0] = { 10, 50 }
    ctx.fire("BAG_UPDATE_DELAYED")
    check("eat: food looted in combat waits", b.shown, false)
    ctx.state.combat = false
    ctx.fire("PLAYER_REGEN_ENABLED")
    check("eat: food looted in combat shows at combat end", eatState(b),
        "true | /use item:50 | nil | icon50 | -236 | 8")
    ctx.run("layout off")
    check("eat: hidden with the layout off", b.shown, false)
end

do
    local ctx = loadEat()
    ctx.env.C_TooltipInfo.GetItemByID = function(id)
        if id == 52 then
            return { lines = { { leftText = "Feast" }, { leftText = "Use: Restores 2148 health and 4410 mana over 30 "
                .. "sec. Must remain seated while eating." } } }
        end
    end
    ctx.content[0] = { 52 }
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    local b = ctx.eat()
    check("eat: an item for both is used by either click", b.attrs.macrotext1 .. " " .. b.attrs.macrotext2,
        "/use item:52 /use item:52")
end

do
    local ctx = loadEat()
    ctx.powerType = 1
    ctx.content[0] = { 51 }
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    check("eat: only a drink without mana hides the button", ctx.eat().shown, false)
end

do
    local ctx = loadEat()
    local ready = ctx.addon.Check.Ready
    ctx.addon.Check.Ready = function(name)
        return name ~= "Role button" and ready(name)
    end
    ctx.known[526], ctx.known[2870] = true, true
    ctx.content[0] = { 10, 50 }
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    check("eat: takes the role button's place when there is none", ctx.eat().points[#ctx.eat().points][4], -204)
end

do
    local timers = {}
    local ctx = loadEat({ env = { C_Timer = { After = function(_, fn)
        timers[#timers + 1] = fn
    end } } })
    ctx.content[0] = { 50 }
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    local b = ctx.eat()
    while #timers > 0 do
        table.remove(timers, 1)()
    end
    ctx.buffs = { "Food" }
    ctx.fire("UNIT_POWER_UPDATE", "player", "MANA")
    ctx.fire("UNIT_POWER_UPDATE", "player", "MANA")
    ctx.fire("UNIT_AURA", "player")
    check("eat: power and aura events wait for the next frame", tostring(b.attrs.macrotext1) .. " " .. #timers,
        "/use item:50 1")
    table.remove(timers, 1)()
    check("eat: one update on the next frame", tostring(b.attrs.macrotext1), "nil")
    ctx.fire("UNIT_AURA", "player")
    check("eat: a later event schedules again", #timers, 1)
end

-- The icon (D3): the food while a left click eats, else the drink while a right click drinks, else the item,
-- desaturated while neither click uses anything.
do
    local ctx = loadEat()
    ctx.content[0] = { 50, 51 }
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    local b = ctx.eat()
    local function look()
        return tostring(b.icon.texture) .. " " .. tostring(b.icon.desaturated)
    end
    check("eat icon: the food, in colour", look(), "icon50 false")
    ctx.buffs = { "Food" }
    ctx.fire("UNIT_AURA", "player")
    check("eat icon: while eating the drink, in colour", look(), "icon51 false")
    ctx.buffs = { "Food", "Drink" }
    ctx.fire("UNIT_AURA", "player")
    check("eat icon: while eating and drinking greyed", look(), "icon50 true")
    ctx.buffs = { "Drink" }
    ctx.fire("UNIT_AURA", "player")
    check("eat icon: while drinking the food, in colour", look(), "icon50 false")
    ctx.buffs = {}
    ctx.fire("UNIT_AURA", "player")
    check("eat icon: restored when the auras end", look(), "icon50 false")

    ctx.content[0] = { 50 }
    ctx.fire("BAG_UPDATE_DELAYED")
    ctx.buffs = { "Food" }
    ctx.fire("UNIT_AURA", "player")
    check("eat icon: the only food eating greyed", look(), "icon50 true")
    ctx.buffs = {}
    ctx.fire("UNIT_AURA", "player")
    check("eat icon: the only food restored", look(), "icon50 false")

    ctx.content[0] = { 51 }
    ctx.fire("BAG_UPDATE_DELAYED")
    ctx.buffs = { "Drink" }
    ctx.fire("UNIT_AURA", "player")
    check("eat icon: the only drink drinking greyed", look(), "icon51 true")

    b.icon.SetDesaturated = false
    ctx.buffs = {}
    ctx.fire("UNIT_AURA", "player")
    check("eat icon: no desaturation API keeps the texture", look(), "icon51 true")
end

-- Loads loadEat with item 50 in the bags, whose tooltip ctx.tip50 gives ("full", "short" without its Use line,
-- "none", "potion" with a Use line that is no food, "blocked", the full food under a red requirement, or "redShort",
-- a red requirement and no Use line), and a
-- C_Timer.After queueing Eat.lua's calls as { delay, fn } in ctx.timers (other modules' are dropped); ctx.drain() runs
-- the queue until it is empty and returns the delays of the timed (non-zero) calls it ran, joined by " ";
-- ctx.timed() counts the timed calls queued.
local function loadBackoff(tip50)
    local timers = {}
    local ctx = loadEat({ env = { C_Timer = { After = function(delay, fn)
        if debug.traceback():find("Eat.lua", 1, true) then
            timers[#timers + 1] = { delay, fn }
        end
    end } } })
    ctx.timers, ctx.tip50 = timers, tip50
    local get = ctx.env.C_TooltipInfo.GetItemByID
    ctx.env.C_TooltipInfo.GetItemByID = function(id)
        if id == 50 and ctx.tip50 == "none" then
            return nil
        end
        if id == 50 and ctx.tip50 == "short" then
            return { lines = { { leftText = "Bread" } } }
        end
        if id == 50 and ctx.tip50 == "redShort" then
            return { lines = { { leftText = "Bread" },
                { leftText = "Requires Level 55", leftColor = { r = 1, g = 0.1, b = 0.1 } } } }
        end
        if id == 50 and ctx.tip50 == "potion" then
            return { lines = { { leftText = "Potion" }, { leftText = "Use: Instantly restores 500 health." } } }
        end
        if id == 50 and ctx.tip50 == "blocked" then
            local data = get(id)
            table.insert(data.lines, 2, { leftText = "Requires Level 55", leftColor = { r = 1, g = 0.1, b = 0.1 } })
            return data
        end
        return get(id)
    end
    function ctx.drain()
        local delays = {}
        while #ctx.timers > 0 do
            local t = table.remove(ctx.timers, 1)
            if t[1] > 0 then
                delays[#delays + 1] = t[1]
            end
            t[2]()
        end
        return table.concat(delays, " ")
    end
    function ctx.timed()
        local n = 0
        for _, t in ipairs(ctx.timers) do
            n = n + (t[1] > 0 and 1 or 0)
        end
        return n
    end
    ctx.content[0] = { 50 }
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    return ctx
end

do
    local ctx = loadBackoff("short")
    local b = ctx.eat()
    check("eat backoff: a food read without its restore line hides the button", b.shown, false)
    check("eat backoff: one timed rescan waits", ctx.timed() .. " " .. ctx.timers[#ctx.timers][1], "1 1")
    ctx.fire("GET_ITEM_INFO_RECEIVED", 50, true)
    ctx.fire("UNIT_AURA", "player")
    for i, t in ipairs(ctx.timers) do
        if t[1] == 0 then
            table.remove(ctx.timers, i)[2]()
            break
        end
    end
    check("eat backoff: no second timer while one waits", ctx.timed(), 1)
    ctx.tip50 = "full"
    ctx.drain()
    check("eat backoff: its tooltip read again on a timed rescan, it shows",
        tostring(b.shown) .. " " .. tostring(b.attrs.macrotext1), "true /use item:50")
    local scans = ctx.scans
    ctx.fire("UNIT_AURA", "player")
    ctx.drain()
    check("eat backoff: a complete scan stops the rescans", ctx.scans .. " " .. #ctx.timers, scans .. " 0")
end

for _, case in ipairs({ { "potion", "a potion with a Use line" }, { "blocked", "a food under a red requirement" },
    { "redShort", "a red requirement without a Use line" } }) do
    local ctx = loadBackoff(case[1])
    check(("eat backoff: %s is not unsure, no timed rescan"):format(case[2]),
        tostring(ctx.eat().shown) .. " " .. ctx.timed(), "false 0")
end

do
    local ctx = loadBackoff("none")
    check("eat backoff: an unready food hides the button", ctx.eat().shown, false)
    check("eat backoff: an unready food waits for a timed rescan", ctx.timed(), 1)
    ctx.tip50 = "full"
    ctx.drain()
    check("eat backoff: an unready food shows once read", ctx.eat().shown, true)
end

do
    local ctx = loadBackoff("short")
    check("eat backoff: 1, 2, 4, 8, 16 then 32 s, then stops", ctx.drain(), "1 2 4 8 16 32")
    local scans = ctx.scans
    ctx.fire("UNIT_POWER_UPDATE", "player", "MANA")
    ctx.drain()
    check("eat backoff: after the last rescan power updates read no tooltips", ctx.scans, scans)
    ctx.fire("BAG_UPDATE_DELAYED")
    check("eat backoff: an item still unsure after the last rescan is settled, no more rescans", ctx.drain(), "")
    ctx.tip50 = "full"
    ctx.fire("BAG_UPDATE_DELAYED")
    check("eat backoff: a settled item that reads as food later still shows", ctx.eat().shown, true)
end

do
    local ctx = loadBackoff("none")
    check("eat backoff: an unready item rescans 1 to 32 s", ctx.drain(), "1 2 4 8 16 32")
    ctx.fire("BAG_UPDATE_DELAYED")
    check("eat backoff: Rescan starts the steps again for an unready item", ctx.drain(), "1 2 4 8 16 32")
    ctx.tip50 = "short"
    ctx.fire("GET_ITEM_INFO_RECEIVED", 50, true)
    ctx.drain()
    ctx.fire("BAG_UPDATE_DELAYED")
    check("eat backoff: an item unsure only after the burst is not settled by an item info scan", ctx.drain(),
        "1 2 4 8 16 32")
end

do
    local ctx = loadBackoff("short")
    ctx.tip50 = "full"
    ctx.state.combat = true
    local scans = ctx.scans
    ctx.drain()
    check("eat backoff: a timer fired in combat reads nothing", ctx.scans .. " " .. tostring(ctx.eat().shown),
        scans .. " false")
    ctx.state.combat = false
    ctx.fire("PLAYER_REGEN_ENABLED")
    check("eat backoff: combat end reads the bags again", ctx.eat().shown, true)
end

do
    local ctx = loadBackoff("short")
    ctx.env.TandemDebug = { on = true, log = {} }
    ctx.fire("BAG_UPDATE_DELAYED")
    ctx.fire("BAG_UPDATE_DELAYED")
    local scan, unsure = 0, 0
    for _, line in ipairs(ctx.env.TandemDebug.log) do
        scan = scan + (line:find("food scan: slots=1 unready=0 unsure=1 cands=0 unsure_ids=50", 1, true) and 1 or 0)
        unsure = unsure + (line:find("food unsure 50: 1 lines: Bread", 1, true) and 1 or 0)
    end
    check("eat backoff: the scan counts and unsure ids logged once while unchanged", scan, 1)
    check("eat backoff: an unsure consumable logged once with its lines", unsure, 1)
end

do
    for _, need in ipairs({ "UnitPowerType", "InCombatLockdown" }) do
        local env = checkAPIs()
        env[need] = nil
        check(("eat button: not ready without %s"):format(need),
            loadWithDB(nil, "enUS", { env = env }).Check.Ready("Eat button"), false)
    end
    local env = checkAPIs()
    env.C_TooltipInfo = nil
    check("eat button: not ready without the tooltip API",
        loadWithDB(nil, "enUS", { env = env }).Check.Ready("Eat button"), false)
    env = checkAPIs()
    env.UnitHealth, env.UnitHealthMax, env.UnitPower, env.UnitPowerMax = nil, nil, nil, nil
    check("eat button: ready without health and power values",
        loadWithDB(nil, "enUS", { env = env }).Check.Ready("Eat button"), true)

    local ctx = loadEat()
    local ready = ctx.addon.Check.Ready
    ctx.addon.Check.Ready = function(name)
        return name ~= "Eat button" and ready(name)
    end
    ctx.content[0] = { 50 }
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    check("eat: not ready makes no button", ctx.eat(), nil)
end

do
    local ctx = loadEat()
    ctx.content[0] = { 50 }
    ctx.fire("PLAYER_LOGIN")
    check("eat: the button's aura event registered, no health event",
        tostring(ctx.frame.registered.UNIT_AURA) .. " " .. tostring(ctx.frame.registered.UNIT_HEALTH), "true nil")
end

do
    local ctx = loadEat({ locale = "zhTW" })
    ctx.content[0] = { 50, 51 }
    ctx.fire("PLAYER_LOGIN")
    ctx.run("layout on")
    local b = ctx.eat()
    b.scripts.OnEnter(b)
    check("zhTW eat tooltip", ctx.tip.title .. " / " .. texts(ctx.tip), "吃喝 / 左鍵：吃 Item 50 / 右鍵：喝 Item 51")
    ctx.buffs = { "進食", "喝水" }
    ctx.fire("UNIT_AURA", "player")
    b.scripts.OnEnter(b)
    check("zhTW eat tooltip while eating and drinking", texts(ctx.tip), "進食中… / 喝水中…")
    local addon, printed = loadWithDB(nil, "zhTW", { env = checkAPIs() })
    check("zhTW check: eat button line", lineFor(run(addon, printed, "check"), "飲食按鈕"):sub(1, #"飲食按鈕：可用"),
        "飲食按鈕：可用")
end

-- Library books data and logic (library books U1, D1-D3).

-- Loads the addon with a fake world position API unless opts.noWorld: each map in ctx.worlds = { continent,
-- left, top, size } places map percent at left + x/100 * size yards; a map not listed has no world position.
local function loadBooks(opts)
    opts = opts or {}
    local ctx = { worlds = {
        [1413] = { 1, 0, 0, 5000 },
        [9001] = { 1, 2600, 2700, 100 },
        [1429] = { 0, 0, 0, 4000 },
    }, infos = {} }
    local maps = {
        GetMapInfo = function(id)
            return ctx.infos[id]
        end,
    }
    if not opts.noWorld then
        function maps.GetWorldPosFromMapPos(id, v)
            local w = ctx.worlds[id]
            if not w then
                return nil
            end
            return w[1], { GetXY = function() return w[2] + v.x * w[4], w[3] + v.y * w[4] end }
        end
    end
    local env = { C_Map = maps, CreateVector2D = function(x, y) return { x = x, y = y } end }
    for k, v in pairs(opts.env or {}) do
        env[k] = v
    end
    local addon, printed, _, loadedEnv, fire = loadAddon(opts.locale or "enUS", { env = env })
    ctx.addon, ctx.printed, ctx.env, ctx.fire = addon, printed, loadedEnv, fire
    return ctx
end

local function keysOf(list)
    local keys = {}
    for i, book in ipairs(list) do
        keys[i] = book.key
    end
    return table.concat(keys, " ")
end

do
    local addon = loadBooks().addon
    local books = addon.BookData.books
    check("books: 36 books plus the Rumi duplicate make 37 spots", #books, 37)
    local titles, keys, dupKeys, badCoord, badLevel, counts = {}, {}, 0, 0, 0, { [1] = 0, [30] = 0, [40] = 0 }
    local function inRange(v)
        return type(v) == "number" and v >= 0 and v <= 100
    end
    for _, b in ipairs(books) do
        titles[b.title] = true
        if keys[b.key] then
            dupKeys = dupKeys + 1
        end
        keys[b.key] = true
        if not (inRange(b.x) and inRange(b.y)) or (b.entrance and not (inRange(b.entrance[1])
                and inRange(b.entrance[2]))) then
            badCoord = badCoord + 1
        end
        if counts[b.level] then
            counts[b.level] = counts[b.level] + 1
        else
            badLevel = badLevel + 1
        end
    end
    local distinct = 0
    for _ in pairs(titles) do
        distinct = distinct + 1
    end
    check("books: 36 distinct titles", distinct, 36)
    check("books: keys are unique", dupKeys, 0)
    check("books: every coordinate within 0..100", badCoord, 0)
    check("books: every level is 1, 30 or 40", badLevel, 0)
    check("books: 16 level 1, 7 level 30, 14 level 40", counts[1] .. " " .. counts[30] .. " " .. counts[40], "16 7 14")
    local cities = {}
    for _, b in ipairs(books) do
        if b.city then
            cities[#cities + 1] = b.key .. "=" .. b.city
        end
    end
    check("books: two capital books", table.concat(cities, " "), "antonidas=Alliance lessons-tazo=Horde")

    check("books: the three Barrens books at level 20", keysOf(addon.Books.ForMap(1413, 20)),
        "arcanic-systems baxtan secrets-dreamers")
    check("books: a level 30 book hides at level 29", keysOf(addon.Books.ForMap(1434, 29)), "")
    check("books: and shows at level 30", keysOf(addon.Books.ForMap(1434, 30)), "basilisks")
    check("books: a continent map has no books", #addon.Books.ForMap(1414, 60), 0)
    local eligible = addon.Books.Eligible(35)
    local by = { [1] = 0, [30] = 0, [40] = 0 }
    for _, b in ipairs(eligible) do
        by[b.level] = by[b.level] + 1
    end
    check("books: Eligible(35) holds every level 1 and 30 book, no level 40",
        by[1] .. " " .. by[30] .. " " .. by[40], "16 7 0")
    check("books: Eligible(60) holds all", #addon.Books.Eligible(60), 37)
    check("books: Eligible(nil) holds none", #addon.Books.Eligible(nil), 0)

    local ironforge, tazo = books[8], books[16]
    check("books: Ironforge's book is hostile to the Horde", addon.Books.Hostile(ironforge, "Horde"), true)
    check("books: but not to the Alliance", addon.Books.Hostile(ironforge, "Alliance"), false)
    check("books: Orgrimmar's book is hostile to the Alliance", addon.Books.Hostile(tazo, "Alliance"), true)
    check("books: a zone book is never hostile", addon.Books.Hostile(books[1], "Horde"), false)

    local function names(list)
        local out = {}
        for i, npc in ipairs(list) do
            out[i] = npc.name
        end
        return table.concat(out, " ")
    end
    check("books: the Alliance hand-in", names(addon.Books.HandIns("Alliance")), "Garion Wendell")
    check("books: the Horde hand-in on Undercity's map", names(addon.Books.HandIns("Horde", 1458)), "Owen Thadd")
    check("books: no Horde hand-in on Stormwind's map", names(addon.Books.HandIns("Horde", 1453)), "")
end

do
    local Books = loadBooks().addon.Books
    local yards, close = Books.Distance(1413, 52.83, 54.70, 1413, 53.3, 54.70)
    check("books distance: world yards on one map", ("%.1f %s"):format(yards, tostring(close)), "23.5 true")
    yards, close = Books.Distance(1413, 50, 50, 1413, 51, 50)
    check("books distance: 50 yd is not under 40", ("%.1f %s"):format(yards, tostring(close)), "50.0 false")
    yards, close = Books.Distance(9001, 50, 50, 1413, 53, 55)
    check("books distance: a sub-map compares in world yards", ("%.1f %s"):format(yards, tostring(close)),
        "0.0 false")
    yards, close = Books.Distance(1413, 50, 50, 1429, 50, 50)
    check("books distance: another continent has no yards", tostring(yards) .. " " .. tostring(close), "nil false")
    yards, close = Books.Distance(1413, 50, 50, 7777, 50, 50)
    check("books distance: a map without a world position has no yards", tostring(yards) .. " " .. tostring(close),
        "nil false")

    Books = loadBooks({ noWorld = true }).addon.Books
    yards, close = Books.Distance(1413, 52.83, 54.70, 1413, 53.3, 54.2)
    check("books distance: without the API, close in percent", tostring(yards) .. " " .. tostring(close), "nil true")
    yards, close = Books.Distance(1413, 50, 50, 1413, 50.5, 50.8)
    check("books distance: without the API, 0.8 percent is not close", tostring(yards) .. " " .. tostring(close),
        "nil false")
    yards, close = Books.Distance(9001, 50, 50, 1413, 50, 50)
    check("books distance: without the API, another map is never close", tostring(yards) .. " " .. tostring(close),
        "nil false")

    Books = loadBooks({ env = { CreateVector2D = false } }).addon.Books
    yards, close = Books.Distance(1413, 50, 50, 1413, 50.2, 50)
    check("books distance: no CreateVector2D falls back to percent", tostring(yards) .. " " .. tostring(close),
        "nil true")
    local ctx = loadBooks()
    ctx.env.C_Map.GetWorldPosFromMapPos = function() error("no world") end
    yards, close = ctx.addon.Books.Distance(1413, 50, 50, 1413, 50.2, 50)
    check("books distance: a raising API falls back to percent", tostring(yards) .. " " .. tostring(close),
        "nil true")
end

do
    local ctx = loadBooks()
    ctx.env.TandemDebug = { on = true, log = {} }
    ctx.infos[1413] = { name = "The Barrens", mapType = 3 }
    ctx.worlds[1429] = nil
    ctx.addon.Debug.OnLogin()
    local lines = {}
    for _, line in ipairs(ctx.env.TandemDebug.log) do
        local what = line:match("^[%d.]+ combat=%a+ (books .*)$")
        if what and (what:find("^books mapinfo ") or what:find("^books worldpos ")) then
            lines[#lines + 1] = what
        end
    end
    check("books debug: one line per distinct map plus the world position", #lines, 32)
    check("books debug: the first map's info", lines[1], "books mapinfo id=1413 name=The Barrens type=3")
    check("books debug: a map with no info", lines[2], "books mapinfo id=1416 missing")
    check("books debug: the world position line", lines[#lines], "books worldpos missing")
    ctx.worlds[1429] = { 0, 0, 0, 4000 }
    ctx.env.TandemDebug = { on = true, log = {} }
    ctx.addon.Books.LogMaps()
    local last = ctx.env.TandemDebug.log[#ctx.env.TandemDebug.log]
    check("books debug: the sample world position resolves", last:match("books worldpos %a+$"), "books worldpos ok")
    ctx.env.TandemDebug = { on = false, log = {} }
    ctx.addon.Books.LogMaps()
    check("books debug: nothing while debug is off", #ctx.env.TandemDebug.log, 0)
end

do
    local addon = loadBooks({ locale = "zhTW" }).addon
    local missing = {}
    for _, list in ipairs({ addon.BookData.books, addon.BookData.handIns }) do
        for _, entry in ipairs(list) do
            if addon.L[entry.note] == entry.note then
                missing[#missing + 1] = entry.note
            end
        end
    end
    check("zhTW books: every note translated", table.concat(missing, " | "), "")
    check("zhTW books: a note", addon.L["Everlook"], "永望鎮")
end

-- Library books turned in (library books U1 here, D5 in comments).

-- The "books ..." debug lines logged since the log was last reset.
local function bookLines(env)
    local lines = {}
    for _, line in ipairs(env.TandemDebug.log) do
        lines[#lines + 1] = line:match("^[%d.]+ combat=%a+ (books .*)$")
    end
    return lines
end

local function hasLine(lines, want)
    for _, line in ipairs(lines) do
        if line == want then
            return true
        end
    end
    return false
end

-- Loads the books with a fake quest log: ctx.done[quest] = true reads completed, ctx.titles[quest] is its title.
-- opts.api = "global" offers only the global IsQuestFlaggedCompleted, "none" neither.
local function loadTurnIns(opts)
    opts = opts or {}
    local done, titles = {}, {}
    local env = {}
    local function isDone(quest)
        return done[quest] == true
    end
    if opts.api == "global" then
        env.IsQuestFlaggedCompleted = isDone
        env.C_QuestLog = { GetTitleForQuestID = function(q) return titles[q] end }
    elseif opts.api == "none" then
        env.C_QuestLog = { GetTitleForQuestID = function(q) return titles[q] end }
    else
        env.C_QuestLog = { IsQuestFlaggedCompleted = isDone, GetTitleForQuestID = function(q) return titles[q] end }
    end
    local ctx = loadBooks({ env = env })
    ctx.done, ctx.titles = done, titles
    ctx.env.TandemDebug = { on = true, log = {} }
    return ctx
end

do
    local addon = loadBooks().addon
    local missing, rumi = {}, {}
    for _, b in ipairs(addon.BookData.books) do
        if type(b.quest) ~= "number" then
            missing[#missing + 1] = b.key
        end
        if b.key:find("^rumi%-") then
            rumi[#rumi + 1] = b.quest
        end
    end
    check("books quests: every row has a numeric quest", table.concat(missing, " "), "")
    check("books quests: both Rumi rows share one quest", rumi[1] == rumi[2] and rumi[1], 79093)
    local ms = {}
    for i, m in ipairs(addon.BookData.milestones) do
        ms[i] = m.books .. "=" .. m.quest
    end
    check("books quests: the milestones", table.concat(ms, " "), "10=78150 20=79536 25=82208 35=84394")
end

do
    local ctx = loadTurnIns()
    local Books = ctx.addon.Books
    local done, total, nextAt = Books.Progress()
    check("books progress: nothing turned in", ("%d %d %s"):format(done, total, tostring(nextAt)), "0 36 10")
    check("books turnedin: an unflagged book", Books.TurnedIn("baxtan"), false)
    ctx.done[79097] = true
    check("books turnedin: a flagged quest", Books.TurnedIn("baxtan"), true)
    check("books turnedin: an unknown key", Books.TurnedIn("nope"), false)
    ctx.done[79093] = true
    check("books turnedin: Rumi in Westfall", Books.TurnedIn("rumi-westfall"), true)
    check("books turnedin: and in Loch Modan", Books.TurnedIn("rumi-loch-modan"), true)
    done = Books.Progress()
    check("books progress: Rumi counts once", done, 2)

    local twelve = 0
    for _, b in ipairs(ctx.addon.BookData.books) do
        if twelve < 12 and not ctx.done[b.quest] then
            ctx.done[b.quest] = true
            twelve = twelve + 1
        end
    end
    ctx.done[79097], ctx.done[79093] = nil, nil
    local count = 0
    for _ in pairs(ctx.done) do
        count = count + 1
    end
    ctx.done[78150] = true
    done, total, nextAt = Books.Progress()
    check("books progress: 12 quests and the 10 book reward", ("%d/%d %s %d"):format(done, total, tostring(nextAt),
        count), "12/36 20 12")
    ctx.done[79536], ctx.done[82208], ctx.done[84394] = true, true, true
    nextAt = select(3, Books.Progress())
    check("books progress: every reward taken", tostring(nextAt), "nil")

    ctx.env.C_QuestLog.IsQuestFlaggedCompleted = function() error("no quest log") end
    check("books turnedin: a raising API reads false", Books.TurnedIn("crimes-anatomy"), false)
    ctx.env.C_QuestLog.IsQuestFlaggedCompleted = function() return 1 end
    check("books turnedin: a non-true answer reads false", Books.TurnedIn("crimes-anatomy"), false)
end

do
    local ctx = loadTurnIns()
    local Books = ctx.addon.Books
    ctx.done[78142], ctx.done[78150] = true, true
    Books.LogTurnedIn()
    local lines = bookLines(ctx.env)
    check("books turnin debug: the quest api", lines[1], "books questapi C_QuestLog")
    check("books turnin debug: the count and next reward", lines[2], "books turnedin 1/36 next=20")
    check("books turnin debug: a taken reward", lines[3], "books milestone 10=true")
    check("books turnin debug: an open reward", lines[4], "books milestone 20=false")
    check("books turnin debug: one flag line per row", #lines, 2 + 4 + 37)
    check("books turnin debug: a flagged row", hasLine(lines, "books flag key=bewitchments quest=78142 flagged=true"),
        true)
    check("books turnin debug: an open row", lines[7], "books flag key=theocritus-journal quest=79092 flagged=false")
    ctx.env.TandemDebug = { on = false, log = {} }
    Books.LogTurnedIn()
    check("books turnin debug: nothing while debug is off", #ctx.env.TandemDebug.log, 0)

    ctx.env.TandemDebug = { on = true, log = {} }
    ctx.addon.Debug.OnLogin()
    check("books turnin debug: logged at login", hasLine(bookLines(ctx.env), "books turnedin 1/36 next=20"), true)
end

do
    local ctx = loadTurnIns({ api = "global" })
    ctx.done[79092] = true
    ctx.addon.Books.LogTurnedIn()
    local lines = bookLines(ctx.env)
    check("books global api: named", lines[1], "books questapi global")
    check("books global api: books still count", lines[2], "books turnedin 1/36 next=10")
    check("books global api: TurnedIn", ctx.addon.Books.TurnedIn("theocritus-journal"), true)

    ctx = loadTurnIns({ api = "none" })
    ctx.addon.Books.LogTurnedIn()
    lines = bookLines(ctx.env)
    check("books no api: named", lines[1], "books questapi none")
    check("books no api: nothing turned in", lines[2], "books turnedin 0/36 next=10")
    check("books no api: TurnedIn", ctx.addon.Books.TurnedIn("theocritus-journal"), false)
end

do
    local ctx = loadTurnIns()
    local Books = ctx.addon.Books
    ctx.titles[78145] = "Arcanic Systems Manual"
    check("books turnin: by quest id", Books.OnQuestTurnedIn(78145), "arcanic-systems")
    check("books turnin: marks the book", Books.TurnedIn("arcanic-systems"), true)
    local lines = bookLines(ctx.env)
    check("books turnin: logs the match", lines[1],
        "books turnin quest=78145 title=Arcanic Systems Manual book=arcanic-systems")
    check("books turnin: no mismatch by id", #lines, 1)

    ctx.env.TandemDebug = { on = true, log = {} }
    ctx.titles[90001] = "Archmage Theocritus\226\128\153 Research Journal"
    check("books turnin: by title, curly apostrophe and no s", Books.OnQuestTurnedIn(90001), "theocritus-journal")
    check("books turnin: the title match marks the book", Books.TurnedIn("theocritus-journal"), true)
    lines = bookLines(ctx.env)
    check("books turnin: the mismatch line", lines[2],
        "books questid mismatch key=theocritus-journal table=79092 game=90001")

    ctx.env.TandemDebug = { on = true, log = {} }
    ctx.titles[90002] = "Rumi of Gnomeregan: The Collected Works"
    check("books turnin: Rumi by title", Books.OnQuestTurnedIn(90002), "rumi-westfall")
    check("books turnin: marks both Rumi spots", Books.TurnedIn("rumi-loch-modan"), true)
    check("books turnin: Rumi counts once", (Books.Progress()), 3)

    ctx.env.TandemDebug = { on = true, log = {} }
    ctx.titles[90003] = "Some Other Quest"
    check("books turnin: an unrelated quest", Books.OnQuestTurnedIn(90003), nil)
    check("books turnin: logs no book", bookLines(ctx.env)[1],
        "books turnin quest=90003 title=Some Other Quest book=none")
    check("books turnin: no mismatch line", #bookLines(ctx.env), 1)
end

do
    local ctx = loadTurnIns()
    local addon = ctx.addon
    check("books event: QUEST_TURNED_IN is registered", ctx.env.CreateFrame("Frame").registered.QUEST_TURNED_IN, true)
    local refreshed, updated = 0, 0
    addon.BookPins.Refresh = function() refreshed = refreshed + 1 end
    addon.BookAlert.Update = function() updated = updated + 1 end
    ctx.titles[90004] = "Ka-Boom!"
    ctx.fire("QUEST_TURNED_IN", 90004, 100, 0)
    check("books event: a book by title is marked", addon.Books.TurnedIn("ka-boom"), true)
    check("books event: and logs the mismatch", hasLine(bookLines(ctx.env),
        "books questid mismatch key=ka-boom table=84399 game=90004"), true)
    check("books event: pins and alert refresh", refreshed .. " " .. updated, "1 1")
    ctx.fire("QUEST_TURNED_IN", 12345, 0, 0)
    check("books event: another quest refreshes nothing", refreshed .. " " .. updated, "1 1")
end


-- Library book pins (library books U2, D2-D4): own frames on the world map canvas, the books switch and near probe.

-- Loads the addon with a stub world map showing ctx.mapID on a 1000 x 800 canvas, waypoint and super-track APIs, a
-- level 20 Horde player at 52.83, 55.70 on 1413 and a tooltip recording its lines; a fresh TandemDB is loaded and
-- BookPins.OnLogin run. opts.drop names globals to leave out, opts.noWorld leaves out GetWorldPosFromMapPos,
-- opts.debug turns the Debug log on, opts.locale picks the locale. Quests set true in ctx.done read completed.
local function loadPins(opts)
    opts = opts or {}
    local ui = { widgets = {} }
    local ctx = { ui = ui, mapID = 1413, level = 20, faction = "Horde", done = {}, infos = {
        [1413] = { name = "The Barrens", mapType = 3 }, [1414] = { name = "Kalimdor", mapType = 2 } },
        pos = { 0.5283, 0.5570 } }
    local canvas = newWidget(ui, "Frame", "Canvas")
    canvas.width, canvas.height = 1000, 800
    ctx.canvas = canvas
    local tip = { lines = {} }
    function tip.SetOwner(self) self.lines = {} end
    function tip.SetText(self, text, r, g, b) self.lines = { { text = text, r = r, g = g, b = b } } end
    function tip.AddLine(self, text, r, g, b) self.lines[#self.lines + 1] = { text = text, r = r, g = g, b = b } end
    function tip.Show(self) self.shown = true end
    function tip.Hide(self) self.shown = false end
    ctx.tip = tip
    local mapFrame = { OnMapChanged = function() end }
    function mapFrame.GetCanvas() return canvas end
    function mapFrame.GetMapID() return ctx.mapID end
    ctx.mapFrame = mapFrame
    local maps = {
        GetMapInfo = function(id) return ctx.infos[id] end,
        CanSetUserWaypointOnMap = function() return true end,
        SetUserWaypoint = function(point) ctx.waypoint = point end,
        GetBestMapForUnit = function() return 1413 end,
        GetPlayerMapPosition = function() return { GetXY = function() return ctx.pos[1], ctx.pos[2] end } end,
    }
    if not opts.noWorld then
        function maps.GetWorldPosFromMapPos(id, v)
            if id ~= 1413 then
                return nil
            end
            return 1, { GetXY = function() return v.x * 5000, v.y * 5000 end }
        end
    end
    local env = {
        WorldMapFrame = mapFrame,
        C_Map = maps,
        CreateVector2D = function(x, y) return { x = x, y = y } end,
        UiMapPoint = { CreateFromCoordinates = function(m, x, y) return { map = m, x = x, y = y } end },
        C_SuperTrack = { SetSuperTrackedUserWaypoint = function(v) ctx.tracked = v end },
        UnitLevel = function() return ctx.level end,
        UnitFactionGroup = function() return ctx.faction end,
        C_QuestLog = { IsQuestFlaggedCompleted = function(q) return ctx.done[q] == true end },
        GameTooltip = tip,
        hooksecurefunc = function(t, name, fn)
            local orig = t[name]
            t[name] = function(...)
                orig(...)
                fn(...)
            end
        end,
    }
    for _, name in ipairs(opts.drop or {}) do
        env[name] = nil
    end
    local addon, printed, fireLoaded, loadedEnv, fire = loadAddon(opts.locale or "enUS", { env = env,
        widgets = function(kind, name, parent, template)
            return newWidget(ui, kind, name, parent, template)
        end })
    if opts.debug then
        loadedEnv.TandemDebug = { on = true, log = {} }
    end
    fireLoaded()
    ctx.addon, ctx.printed, ctx.env, ctx.fire = addon, printed, loadedEnv, fire
    ctx.ready = addon.BookPins.OnLogin()
    function ctx.pins()
        local out = {}
        for _, w in ipairs(ui.widgets) do
            if w.kind == "Button" and w.parent == canvas and w.shown then
                out[#out + 1] = w
            end
        end
        return out
    end
    function ctx.place(pin)
        local p = pin.points[1]
        return ("%s %.1f %.1f"):format(p[3], p[4], p[5])
    end
    function ctx.changeMap(id)
        ctx.mapID = id
        mapFrame:OnMapChanged()
    end
    function ctx.hover(pin)
        pin.scripts.OnEnter(pin)
        return texts(tip)
    end
    function ctx.run(msg)
        return run(addon, printed, msg)
    end
    return ctx
end

do
    local ctx = loadPins()
    check("book pins: ready with every API", ctx.ready, true)
    local pins = ctx.pins()
    check("book pins: three books and one entrance on The Barrens at level 20", #pins, 4)
    local places = {}
    for i, pin in ipairs(pins) do
        places[i] = ctx.place(pin)
    end
    check("book pins: canvas offsets", table.concat(places, " | "),
        "TOPLEFT 563.0 -70.4 | TOPLEFT 627.0 -290.4 | TOPLEFT 528.3 -437.6 | TOPLEFT 460.0 -292.0")
    check("book pins: book icon", pins[1].icon.texture, "Interface\\Icons\\INV_Misc_Book_09")
    check("book pins: the entrance pin is dimmer", pins[4].alpha < pins[3].alpha, true)
    check("book pins: a book tooltip", ctx.hover(pins[3]), "Secrets of the Dreamers / Final room of the Cavern "
        .. "of Mists (outside the Wailing Caverns dungeon) / Level 1+ / Click to set a waypoint")
    check("book pins: the title is white", colour(ctx.tip.lines[1]), "1,1,1")
    check("book pins: the click hint is grey", colour(ctx.tip.lines[#ctx.tip.lines]), "0.5,0.5,0.5")
    check("book pins: an entrance tooltip says Entrance first", ctx.hover(pins[4]):match("^[^/]+/ [^/]+%a"),
        "Entrance / Secrets of the Dreamers")

    pins[3].scripts.OnClick(pins[3])
    check("book pins: a click sets the waypoint at the entrance",
        ("%d %.3f %.3f"):format(ctx.waypoint.map, ctx.waypoint.x, ctx.waypoint.y), "1413 0.460 0.365")
    check("book pins: and super-tracks it", ctx.tracked, true)
    check("book pins: and says so", ctx.printed[#ctx.printed], "Tandem: waypoint set to Secrets of the Dreamers")
    ctx.waypoint = nil
    pins[1].scripts.OnClick(pins[1])
    check("book pins: a book without entrance gets its own spot",
        ("%.3f %.3f"):format(ctx.waypoint.x, ctx.waypoint.y), "0.563 0.088")

    ctx.changeMap(1414)
    check("book pins: a continent map shows none", #ctx.pins(), 0)
    ctx.infos[1413].mapType = 2
    ctx.changeMap(1413)
    check("book pins: a map of continent type shows none", #ctx.pins(), 0)
    ctx.infos[1413].mapType = 3
    ctx.changeMap(1413)
    check("book pins: back on the zone map", #ctx.pins(), 4)

    ctx.canvas.width = 500
    for _, w in ipairs(ctx.ui.widgets) do
        if w.kind == "Frame" and w.parent == ctx.canvas and w.scripts.OnSizeChanged then
            w.scripts.OnSizeChanged(w)
        end
    end
    check("book pins: a canvas size change moves the pins", ctx.place(ctx.pins()[1]), "TOPLEFT 281.5 -70.4")

    ctx.level = 60
    ctx.changeMap(1428)
    pins = ctx.pins()
    check("book pins: the two Blackrock Mountain books share one pin", #pins, 1)
    check("book pins: whose tooltip lists both", ctx.hover(pins[1]), "Stonewrought Design / Blackrock Mountain, tomb "
        .. "by the summoning stone, next to Franclorn Forgewright / Level 40+ / Magma or Lava? / Blackrock Mountain, "
        .. "just past Lothos Riftwaker / Level 40+ / Click to set a waypoint")

    ctx.faction = "Alliance"
    ctx.changeMap(1454)
    pins = ctx.pins()
    check("book pins: a hostile city's book shows", #pins, 1)
    check("book pins: with a red Enemy city line", ctx.hover(pins[1]):match("Enemy city"), "Enemy city")
    check("book pins: Enemy city is red", colour(ctx.tip.lines[4]), "1,0.2,0.2")
    ctx.faction = "Horde"
    ctx.changeMap(1454)
    check("book pins: own city has no Enemy city line", ctx.hover(ctx.pins()[1]):match("Enemy city"), nil)

    ctx.changeMap(1458)
    pins = ctx.pins()
    check("book pins: the own faction's hand-in shows", #pins, 1)
    check("book pins: with the hand-in icon", pins[1].icon.texture, "Interface\\Icons\\INV_Misc_Book_11")
    check("book pins: hand-in tooltip", ctx.hover(pins[1]),
        "Owen Thadd / Undercity, Magic Quarter / Takes library books / Books turned in: 0/36 / Next reward at 10 "
        .. "books / Click to set a waypoint")
    ctx.faction = "Alliance"
    ctx.changeMap(1458)
    check("book pins: no hand-in of the other faction", #ctx.pins(), 0)

    ctx.faction, ctx.level = "Horde", 20
    ctx.changeMap(1413)
    check("books: the switch reads on", ctx.run("books")[1], "Tandem: library book hints on")
    check("books off: says so", ctx.run("books off")[1], "Tandem: library book hints off")
    check("books off: hides every pin", #ctx.pins(), 0)
    check("books off: is saved", ctx.env.TandemDB.layout.books, false)
    check("books off: BookPins.On reads it", ctx.addon.BookPins.On(), false)
    ctx.changeMap(1413)
    check("books off: a map change shows none", #ctx.pins(), 0)
    check("books on: says so", ctx.run("books on")[1], "Tandem: library book hints on")
    check("books on: brings the pins back", #ctx.pins(), 4)
    check("books: bad arguments print usage", ctx.run("books maybe")[1], "Tandem commands:")
    check("books: extra words print usage", ctx.run("books on now")[1], "Tandem commands:")

    ctx.level = 29
    ctx.changeMap(1434)
    check("book pins: a level 30 book hides at 29", #ctx.pins(), 0)
    ctx.fire("PLAYER_LEVEL_UP", 30)
    check("book pins: and shows after the level up", #ctx.pins(), 2)
end

do
    local layout = { books = false }
    local addon, printed, env = loadWithDB({ schemaVersion = 11, layout = copyTable(layout) })
    check("books layout: a saved off is kept", dump(env.TandemDB.layout), dump(layout))
    check("books layout: prints only the load line", #printed, 1)
    check("books layout: rejects a non-boolean", addon.Store.SetLayout("books", "off"), false)
    env = select(3, loadWithDB({ schemaVersion = 11, layout = { books = "no" } }))
    check("books layout: a bad value is dropped", dump(env.TandemDB.layout), "{}")
    check("books layout: an absent switch reads on", loadWithDB(nil).BookPins.On(), true)
    local newer
    newer, printed = loadWithDB({ schemaVersion = 12, layout = {} })
    check("books layout: a newer db cannot save", newer.BookPins.Set(false), false)
    check("books layout: and stays on", newer.BookPins.On(), true)
    local out = run(newer, printed, "books off")
    check("books layout: the command says it cannot save", out[1],
        "Tandem: the book hints switch cannot be saved: recording is off")
end

do
    local ctx = loadPins({ debug = true })
    ctx.changeMap(1413)
    local log = ctx.env.TandemDebug.log
    check("book pins debug: a map change logs the map and pin count", log[#log]:match("books map=.*$"),
        "books map=1413 pins=4")
end

do
    for _, drop in ipairs({ "WorldMapFrame", "hooksecurefunc", "C_Map" }) do
        local ctx = loadPins({ drop = { drop } })
        check(("book pins: no %s turns the feature off"):format(drop), ctx.ready, false)
        check(("book pins: no %s draws nothing"):format(drop), #ctx.pins(), 0)
        check(("book pins: no %s refresh is quiet"):format(drop), ctx.addon.BookPins.Refresh(), 0)
    end
    local ctx = loadPins()
    ctx.mapFrame.GetCanvas = function() error("no canvas") end
    check("book pins: OnLogin is idempotent once ready", ctx.addon.BookPins.OnLogin(), true)
    ctx = loadPins({ drop = { "UiMapPoint", "C_SuperTrack" } })
    local pin = ctx.pins()[1]
    pin.scripts.OnClick(pin)
    check("book pins: no waypoint API says so", ctx.printed[#ctx.printed], "Tandem: a waypoint cannot be set here")
    check("book pins: and sets nothing", ctx.waypoint, nil)
    ctx = loadPins()
    ctx.env.C_Map.CanSetUserWaypointOnMap = function() return false end
    pin = ctx.pins()[1]
    pin.scripts.OnClick(pin)
    check("book pins: a map refusing waypoints sets nothing", ctx.waypoint, nil)
end

do
    local ctx = loadPins({ debug = true })
    local out = ctx.run("books near")
    check("books near: map and position", out[1], "Tandem: map 1413 The Barrens at (52.83, 55.70)")
    check("books near: the nearest book in yards", out[2], "Tandem: nearest book Secrets of the Dreamers (Final "
        .. "room of the Cavern of Mists (outside the Wailing Caverns dungeon)), map 1413, 50 yd")
    local log = ctx.env.TandemDebug.log
    check("books near: logged too", log[#log]:match("Tandem: nearest book Secrets"), "Tandem: nearest book Secrets")
    ctx = loadPins({ noWorld = true })
    out = ctx.run("books near")
    check("books near: map percent without world positions", out[2], "Tandem: nearest book Secrets of the "
        .. "Dreamers (Final room of the Cavern of Mists (outside the Wailing Caverns dungeon)), 1.0 map percent away")
    ctx.env.C_Map.GetBestMapForUnit = function() return 1414 end
    out = ctx.run("books near")
    check("books near: none on another map without world positions", out[2],
        "Tandem: no eligible book on this continent")
    ctx.env.C_Map.GetPlayerMapPosition = function() return nil end
    check("books near: an unknown position says so", ctx.run("books near")[1],
        "Tandem: your map position is not known here")
end

do
    local ctx = loadPins({ locale = "zhTW" })
    check("zhTW books: switch line", ctx.run("books")[1], "Tandem：圖書館書籍提示已開啟")
    check("zhTW book pins: tooltip", ctx.hover(ctx.pins()[3]), "Secrets of the Dreamers / "
        .. "迷霧洞穴最深處的房間（在哀嚎洞穴副本外） / 1 級以上 / 點擊以設定路徑點")
    check("zhTW book pins: feature name", ctx.addon.L["Book pins"], "圖書館書籍地圖標記")
end

-- Turned-in books on the map (library books U2, D6).

-- Marks the quests of the first n distinct books in table order completed, The Barrens' books left out.
local function turnIn(ctx, n)
    for _, b in ipairs(ctx.addon.BookData.books) do
        if n > 0 and b.map ~= 1413 and not ctx.done[b.quest] then
            ctx.done[b.quest], n = true, n - 1
        end
    end
end

do
    local ctx = loadPins()
    local BookPins = ctx.addon.BookPins
    ctx.done[78143] = true
    local spots = BookPins.Spots(1413, 20, "Horde")
    check("book spots: a turned-in book is done and brings no entrance", #spots .. " " .. tostring(spots[3].done)
        .. " " .. spots[3].books[1].key, "3 true secrets-dreamers")
    check("book spots: an open book is not done", spots[1].done, false)
    ctx.done[81953] = true
    spots = BookPins.Spots(1428, 60, "Horde")
    check("book spots: a merged spot with one open book is not done", #spots .. " " .. tostring(spots[1].done),
        "1 false")
    ctx.done[84396] = true
    check("book spots: done once every merged book is", BookPins.Spots(1428, 60, "Horde")[1].done, true)
    ctx.done[78150] = true
    local h = BookPins.Spots(1453, 60, "Alliance")[1]
    check("book spots: the hand-in carries the progress", ("%s %d/%d %d"):format(h.kind, h.done, h.total,
        h.nextMilestone), "handin 3/36 20")
end

do
    local ctx = loadPins()
    turnIn(ctx, 12)
    ctx.done[78150] = true
    ctx.faction = "Alliance"
    ctx.changeMap(1453)
    local pins = ctx.pins()
    check("book pins turned in: one pin at Garion Wendell", #pins .. " " .. ctx.hover(pins[1]):match("^[^/]+"),
        "1 Garion Wendell ")
    check("book pins turned in: the hand-in label", pins[1].label.shown and pins[1].label.text, "12/36")
    check("book pins turned in: the label is white", table.concat(pins[1].label.textColor, ","), "1,1,1")
    check("book pins turned in: the hand-in tooltip", ctx.hover(pins[1]), "Garion Wendell / Stormwind Mage Tower / "
        .. "Takes library books / Books turned in: 12/36 / Next reward at 20 books / Click to set a waypoint")
    ctx.done[79536], ctx.done[82208], ctx.done[84394] = true, true, true
    ctx.changeMap(1453)
    check("book pins turned in: no next reward once all are taken", ctx.hover(ctx.pins()[1]):match("Next reward"),
        nil)

    ctx.faction = "Horde"
    ctx.changeMap(1458)
    check("book pins turned in: Owen Thadd's label for the Horde", ctx.pins()[1].label.text, "12/36")

    ctx.changeMap(1413)
    pins = ctx.pins()
    check("book pins turned in: no label on book pins", pins[1].label.shown, false)
    ctx.done[78143] = true
    ctx.changeMap(1413)
    pins = ctx.pins()
    check("book pins turned in: the entrance pin goes", #pins, 3)
    check("book pins turned in: the book pin is dimmed", pins[3].alpha, 0.35)
    check("book pins turned in: an open book keeps full alpha", pins[1].alpha, 1)
    check("book pins turned in: the tooltip says so", ctx.hover(pins[3]), "Secrets of the Dreamers / Turned in / "
        .. "Final room of the Cavern of Mists (outside the Wailing Caverns dungeon) / Level 1+ / Click to set a "
        .. "waypoint")
    check("book pins turned in: in green", colour(ctx.tip.lines[2]), "0.2,1,0.2")
    check("book pins turned in: an open book's tooltip does not", ctx.hover(pins[1]):match("Turned in"), nil)
end

do
    local ctx = loadPins({ locale = "zhTW" })
    turnIn(ctx, 12)
    ctx.done[78143] = true
    ctx.changeMap(1413)
    check("zhTW book pins: turned in", ctx.hover(ctx.pins()[3]):match("^[^/]+/ ([^/]+)"), "已繳交 ")
    ctx.changeMap(1458)
    check("zhTW book pins: hand-in progress", ctx.hover(ctx.pins()[1]), "Owen Thadd / 幽暗城，魔法區 / 收取圖書館書籍 / "
        .. "已繳交書籍：13/36 / 下一個獎勵：10 本 / 點擊以設定路徑點")
end

-- Library book alert (library books U3, D2, D4): a 1 s ticker out of combat prints one chat line per nearby book.

-- Loads the addon as a level ctx.level player on ctx.map at ctx.pos (map fractions), with Kalimdor (1414) holding
-- The Barrens (1413) and its cave 9001, the Eastern Kingdoms (1415) holding Elwynn (1429) and Stranglethorn (1434),
-- and a bookless continent 5000. World positions as in loadBooks unless opts.noWorld; ctx.tickers lists
-- C_Timer.NewTicker calls and ctx.tick() runs the live one; ctx.combat is InCombatLockdown; ctx.worldCalls counts
-- GetWorldPosFromMapPos calls. opts.drop names globals to leave out, opts.combat starts in combat lockdown;
-- BookAlert.OnLogin has run.
local function loadAlert(opts)
    opts = opts or {}
    local ctx = { map = 1413, pos = { 0.5283, 0.5570 }, level = 20, combat = opts.combat == true, tickers = {},
        done = {}, infos = {
        [1414] = { mapType = 2, parentMapID = 947 }, [947] = { mapType = 1 },
        [1413] = { mapType = 3, parentMapID = 1414 }, [9001] = { mapType = 4, parentMapID = 1413 },
        [1415] = { mapType = 2, parentMapID = 947 }, [1429] = { mapType = 3, parentMapID = 1415 },
        [1434] = { mapType = 3, parentMapID = 1415 }, [5000] = { mapType = 2 },
    }, worlds = {
        [1413] = { 1, 0, 0, 5000 }, [9001] = { 1, 2600, 2700, 100 }, [1429] = { 0, 0, 0, 4000 },
        [1434] = { 0, 0, 5000, 4000 },
    } }
    local maps = {
        GetMapInfo = function(id) return ctx.infos[id] end,
        GetBestMapForUnit = function(unit) return unit == "player" and ctx.map or nil end,
        GetPlayerMapPosition = function(map, unit)
            if map ~= ctx.map or unit ~= "player" or not ctx.pos then
                return nil
            end
            return { GetXY = function() return ctx.pos[1], ctx.pos[2] end }
        end,
    }
    if not opts.noWorld then
        function maps.GetWorldPosFromMapPos(id, v)
            ctx.worldCalls = ctx.worldCalls + 1
            local w = ctx.worlds[id]
            if not w then
                return nil
            end
            return w[1], { GetXY = function() return w[2] + v.x * w[4], w[3] + v.y * w[4] end }
        end
    end
    ctx.worldCalls = 0
    local env = {
        C_Map = maps,
        CreateVector2D = function(x, y) return { x = x, y = y } end,
        UnitLevel = function() return ctx.level end,
        InCombatLockdown = function() return ctx.combat end,
        C_QuestLog = { IsQuestFlaggedCompleted = function(q) return ctx.done[q] == true end },
        C_Timer = { NewTicker = function(interval, fn)
            local t = { interval = interval, fn = fn }
            function t.Cancel(self) self.cancelled = true end
            ctx.tickers[#ctx.tickers + 1] = t
            return t
        end },
    }
    for _, name in ipairs(opts.drop or {}) do
        env[name] = nil
    end
    local addon, printed, fireLoaded, loadedEnv, fire = loadAddon(opts.locale or "enUS", { env = env })
    fireLoaded()
    ctx.addon, ctx.printed, ctx.env, ctx.fire = addon, printed, loadedEnv, fire
    ctx.ready = addon.BookAlert.OnLogin()
    function ctx.live()
        local t = ctx.tickers[#ctx.tickers]
        return t ~= nil and not t.cancelled and t or nil
    end
    -- Runs the live ticker once; returns the lines it printed.
    function ctx.tick()
        local from = #printed
        local t = ctx.live()
        if t then
            t.fn()
        end
        return linesSince(printed, from)
    end
    function ctx.run(msg)
        return run(addon, printed, msg)
    end
    return ctx
end

local DREAMERS = "Tandem: Library book nearby: Secrets of the Dreamers — Final room of the Cavern of Mists (outside "
    .. "the Wailing Caverns dungeon)"

do
    local ctx = loadAlert()
    check("book alert: ready with every API", ctx.ready, true)
    check("book alert: a 1 s ticker runs on a continent with books", ctx.live() and ctx.live().interval, 1)
    check("book alert: 50 yd away prints nothing", #ctx.tick(), 0)
    ctx.pos = { 0.5283, 0.5530 }
    check("book alert: 30 yd away prints the line", table.concat(ctx.tick(), " | "), DREAMERS)
    check("book alert: only once per session", #ctx.tick(), 0)
    ctx.pos = { 0.5283, 0.5570 }
    ctx.tick()
    ctx.pos = { 0.5283, 0.5530 }
    check("book alert: not again after leaving and coming back", #ctx.tick(), 0)
    check("book alert: the ticker keeps running for the other books", ctx.live() ~= nil, true)
    ctx.worldCalls = 0
    ctx.tick()
    check("book alert: a later tick places only the player in the world", ctx.worldCalls, 1)
end

do
    local ctx = loadAlert()
    ctx.map, ctx.pos = 9001, { 0.415, 0.35 }
    check("book alert: a sub-map of the same continent compares in world yards", ctx.tick()[1], DREAMERS)
    ctx = loadAlert()
    ctx.pos = { 0.46, 0.367 }
    check("book alert: near the entrance prints the line", ctx.tick()[1], DREAMERS)
end

do
    local ctx = loadAlert()
    ctx.pos = { 0.5283, 0.5530 }
    ctx.fire("PLAYER_REGEN_DISABLED")
    check("book alert: combat stops the ticker", ctx.live(), nil)
    check("book alert: in combat prints nothing", #ctx.tick(), 0)
    ctx.fire("PLAYER_REGEN_ENABLED")
    check("book alert: combat end starts it again", ctx.live() ~= nil, true)
    check("book alert: and the line comes after combat", ctx.tick()[1], DREAMERS)

    ctx = loadAlert()
    ctx.pos = { 0.5283, 0.5530 }
    ctx.run("books off")
    check("book alert: books off stops the ticker", ctx.live(), nil)
    check("book alert: and prints nothing", #ctx.tick(), 0)
    ctx.fire("ZONE_CHANGED")
    check("book alert: a zone change while off starts nothing", ctx.live(), nil)
    ctx.run("books on")
    check("book alert: books on starts it again", ctx.live() ~= nil, true)
    check("book alert: and the line comes", ctx.tick()[1], DREAMERS)

    ctx = loadAlert({ combat = true })
    check("book alert: a login in combat lockdown starts no ticker", #ctx.tickers, 0)
end

do
    local ctx = loadAlert()
    ctx.map, ctx.pos = 1434, { 0.413, 0.509 }
    ctx.fire("ZONE_CHANGED_NEW_AREA")
    check("book alert: the Eastern Kingdoms keep a ticker for level 1 books", ctx.live() ~= nil, true)
    check("book alert: a level 30 book at level 20 prints nothing", #ctx.tick(), 0)
    ctx.level = 30
    ctx.fire("PLAYER_LEVEL_UP", 30)
    check("book alert: at level 30 it prints", ctx.tick()[1], "Tandem: Library book nearby: Basilisks: Should "
        .. "Petrification be Feared? — Large table outside the basilisk cave")

    ctx = loadAlert()
    ctx.map = 5000
    ctx.fire("ZONE_CHANGED_NEW_AREA")
    check("book alert: a continent without eligible books stops the ticker", ctx.live(), nil)
    ctx.map = 1413
    ctx.fire("ZONE_CHANGED_NEW_AREA")
    check("book alert: back on a continent with books it runs", ctx.live() ~= nil, true)
    ctx.level = 0
    ctx.fire("ZONE_CHANGED")
    check("book alert: no eligible book at all stops it", ctx.live(), nil)
    ctx.level, ctx.map = 20, nil
    ctx.fire("ZONE_CHANGED")
    check("book alert: no player map stops it", ctx.live(), nil)
end

do
    local ctx = loadAlert()
    ctx.done[78143] = true
    ctx.fire("ZONE_CHANGED")
    ctx.pos = { 0.5283, 0.5530 }
    check("book alert: a turned-in book prints nothing", #ctx.tick(), 0)
end

do
    local ctx = loadAlert({ noWorld = true })
    ctx.pos = { 0.5283, 0.5520 }
    check("book alert: without world positions, close in map percent prints", ctx.tick()[1], DREAMERS)
    ctx = loadAlert({ noWorld = true })
    ctx.map, ctx.pos = 9001, { 0.415, 0.35 }
    check("book alert: without world positions, another map prints nothing", #ctx.tick(), 0)
    ctx.map, ctx.pos = 1413, nil
    check("book alert: an unknown position prints nothing", #ctx.tick(), 0)
end

do
    for _, drop in ipairs({ "C_Timer", "C_Map" }) do
        local ctx = loadAlert({ drop = { drop } })
        check(("book alert: no %s turns the feature off"):format(drop), ctx.ready, false)
        check(("book alert: no %s starts no ticker"):format(drop), #ctx.tickers, 0)
        check(("book alert: no %s zone change is quiet"):format(drop),
            pcall(ctx.fire, "ZONE_CHANGED_NEW_AREA"), true)
    end
end

do
    local ctx = loadAlert({ locale = "zhTW" })
    ctx.pos = { 0.5283, 0.5530 }
    check("zhTW book alert: the line", ctx.tick()[1],
        "Tandem：附近有圖書館書籍：Secrets of the Dreamers — 迷霧洞穴最深處的房間（在哀嚎洞穴副本外）")
    check("zhTW book alert: feature name", ctx.addon.L["Book alert"], "圖書館書籍提醒")
end

-- The Auction House probe (auction plan U0): with the recorder on, opening the AH logs the candidate APIs, the
-- throttle and the browse categories and adds a probe button whose click queries at once and again from a timer;
-- result events log the first rows. Never bids, never raises, logs and shows nothing while the recorder is off.
do
    local ASECRET = setmetatable({}, { __concat = function() error("secret") end })
    local a = { queries = {}, bids = 0, after = {} }
    local aenv = {
        issecretvalue = function(v) return rawequal(v, ASECRET) end,
        InCombatLockdown = function() return false end,
        QueryAuctionItems = function(...) a.queries[#a.queries + 1] = { ... } end,
        CanSendAuctionQuery = function() return true, false end,
        GetNumAuctionItems = function(kind) return kind == "list" and 2 or 0, 37 end,
        GetAuctionItemInfo = function(kind, i)
            if kind ~= "list" then return nil end
            if i == 1 then return "Sword", "icon", 1, 2, true, 10, nil, 500, 0, 1200, 0, "Seller", nil, nil, nil,
                0, 1234 end
            return "Helm", "icon", 1, ASECRET
        end,
        GetAuctionItemLink = function(_, i) return i == 1 and "|Hitem:1234|h[Sword]|h" or nil end,
        C_TooltipInfo = { GetHyperlink = function() return { lines = { {}, {}, {} } } end },
        PlaceAuctionBid = function() a.bids = a.bids + 1 end,
        C_Timer = { After = function(delay, fn) a.after[#a.after + 1] = { delay = delay, fn = fn } end },
        AuctionCategories = { { name = "Weapons", filters = { { classID = 2, subClassID = 0 } }, subCategories = {} },
            { name = "Armor" } },
    }
    local function aload(on, extra)
        local env = {}
        for k, v in pairs(aenv) do env[k] = v end
        for k, v in pairs(extra or {}) do env[k] = v end
        local ctx = loadShaman({ env = env })
        ctx.out = {}
        local log = ctx.addon.Debug.Log
        ctx.addon.Debug.Log = function(what)
            local line = what:match("^auction probe: (.*)$")
            if line then ctx.out[#ctx.out + 1] = line end
            return log(what)
        end
        if on then ctx.run("debug on") end
        return ctx
    end
    local function has(ctx, want)
        for _, line in ipairs(ctx.out) do
            if line == want .. " combat=false" then return true end
        end
        return false
    end
    local function probeButton(ctx)
        for _, w in ipairs(ctx.ui.widgets) do
            if w.kind == "Button" and w.label == "Tandem probe" then return w end
        end
        return nil
    end

    local frameAH = { name = "AuctionFrame" }
    local ctx = aload(false, { AuctionFrame = frameAH })
    ctx.fire("PLAYER_LOGIN")
    ctx.fire("AUCTION_HOUSE_SHOW")
    ctx.fire("AUCTION_ITEM_LIST_UPDATE")
    check("auction probe: the recorder off logs nothing and adds no button",
        #ctx.out .. " " .. tostring(probeButton(ctx) ~= nil), "0 false")

    ctx = aload(true, { AuctionFrame = frameAH })
    ctx.fire("PLAYER_LOGIN")
    check("auction probe: the AH events register at login", has(ctx, "registered:AUCTION_ITEM_LIST_UPDATE=true"), true)
    ctx.fire("AUCTION_HOUSE_SHOW")
    check("auction probe: AH open logs the legacy API, a missing C_AuctionHouse, the throttle and the page size",
        tostring(has(ctx, "has:QueryAuctionItems=function")) .. " " .. tostring(has(ctx, "has:C_AuctionHouse=nil"))
        .. " " .. tostring(has(ctx, "CanSendAuctionQuery=true|false")) .. " "
        .. tostring(has(ctx, "has:NUM_AUCTION_ITEMS_PER_PAGE=nil")), "true true true true")
    check("auction probe: AH open logs the browse categories and their filters",
        tostring(has(ctx, "category:1=Weapons filters=1 first={classID=2 subClassID=0} subs=0")) .. " "
        .. tostring(has(ctx, "category:2=Armor filters=nil first=nil subs=nil")), "true true")
    local b = probeButton(ctx)
    check("auction probe: without Tandem's panel the probe icon sits right of AuctionFrame, clear of its close button",
        tostring(b and b.parent == frameAH) .. " " .. b.points[1][1] .. " " .. b.points[1][3], "true TOPLEFT TOPRIGHT")
    b.scripts.OnEnter(b)
    check("auction probe: its tooltip names it", ctx.tip.title .. " " .. #ctx.tip.lines, "Tandem probe 1")

    ctx.t = 200
    local before = #a.after
    b.scripts.OnClick(b)
    local timer = a.after[#a.after]
    check("auction probe: a click queries page 0 at once and schedules a timer query",
        #a.queries .. " " .. tostring(a.queries[1][4]) .. " " .. (#a.after - before) .. " " .. timer.delay, "1 0 1 3")
    ctx.t = 203
    timer.fn()
    check("auction probe: the timer sends the second query", #a.queries, 2)
    ctx.t = 203.5
    ctx.fire("AUCTION_ITEM_LIST_UPDATE")
    check("auction probe: a list update logs its latency, count and rows (every return, the link, tooltip lines)",
        tostring(has(ctx, "AUCTION_ITEM_LIST_UPDATE.after:timer=0.50")) .. " "
        .. tostring(has(ctx, "GetNumAuctionItems=2|37")) .. " "
        .. tostring(has(ctx, "row:1=Sword|icon|1|2|true|10|nil|500|0|1200|0|Seller|nil|nil|nil|0|1234")) .. " "
        .. tostring(has(ctx, "row:1.link=|Hitem:1234|h[Sword]|h")) .. " " .. tostring(has(ctx, "row:1.tooltipLines=3"))
        .. " " .. tostring(has(ctx, "row:2=Helm|icon|1|secret")) .. " " .. tostring(has(ctx, "row:2.link=nil")),
        "true true true true true true true")
    check("auction probe: nothing is bid on", a.bids, 0)

    local n = #ctx.out
    ctx.fire("AUCTION_ITEM_LIST_UPDATE")
    check("auction probe: unchanged readings log once", #ctx.out, n)

    ctx.fire("AUCTION_HOUSE_CLOSED")
    check("auction probe: AH close hides the button", b.shown, false)
    ctx.run("debug off")
    ctx.fire("AUCTION_HOUSE_SHOW")
    b:Show()
    ctx.fire("AUCTION_HOUSE_CLOSED")
    local queries = #a.queries
    b:Show()
    b.scripts.OnClick(b)
    check("auction probe: with the recorder off, close hides the button and a click hides it and sends nothing",
        tostring(b.shown) .. " " .. tostring(#a.queries == queries), "false true")
    ctx.run("debug on")
    ctx.fire("AUCTION_HOUSE_SHOW")
    check("auction probe: AH open again shows the same button",
        tostring(b.shown) .. " " .. tostring(probeButton(ctx) == b), "true true")

    -- A modern-only client: C_AuctionHouse browse query and results; an unknown event never raises.
    local browse, started = {}, 0
    local bar = { StartSearch = function() started = started + 1 end }
    ctx = aload(true, { QueryAuctionItems = false, AuctionHouseFrame = { name = "AuctionHouseFrame", SearchBar = bar },
        C_AuctionHouse = {
            SendBrowseQuery = function(q) browse[#browse + 1] = q end,
            GetNumBrowseResults = function() return 1 end,
            GetBrowseResults = function()
                return { { itemKey = { itemID = 99 }, minPrice = 700, totalQuantity = 2 } }
            end,
        } })
    local register = ctx.frame.RegisterEvent
    ctx.frame.RegisterEvent = function(self, ev)
        if ev == "AUCTION_ITEM_LIST_UPDATE" then error("unknown event") end
        return register(self, ev)
    end
    local ok = pcall(ctx.fire, "PLAYER_LOGIN")
    ctx.fire("AUCTION_HOUSE_SHOW")
    b = probeButton(ctx)
    b.scripts.OnClick(b)
    ctx.fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
    check("auction probe: an unknown event never raises and logs false", tostring(ok) .. " "
        .. tostring(has(ctx, "registered:AUCTION_ITEM_LIST_UPDATE=false")), "true true")
    check("auction probe: a modern client sends C_AuctionHouse's own browse query, never the search bar's",
        #browse .. " " .. tostring(type(browse[1]) == "table" and started == 0) .. " "
        .. tostring(has(ctx, "browse:1={itemKey=table{itemID} minPrice=700 totalQuantity=2}")) .. " "
        .. tostring(has(ctx, "browse:1.itemKey={itemID=99}")) .. " "
        .. tostring(has(ctx, "button.parent=AuctionHouseFrame")),
        "1 true true true true")

    -- The legacy browse tab's selector: the query carries its name, levels, page, usable, rarity, exact match and the
    -- selected sub-subcategory's filters.
    local function box(t) return { GetText = function() return t end } end
    local function tick(on) return { GetChecked = function() return on end } end
    local leaf = { { classID = 4, subClassID = 2, inventoryType = 5 } }
    local search = { name = "BrowseSearchButton", GetPoint = function() return "TOPRIGHT" end,
        GetSize = function() return 80, 22 end }
    a.queries = {}
    ctx = aload(true, { AuctionFrame = frameAH, AuctionFrameBrowse = { page = 2, selectedCategoryIndex = 1,
            selectedSubCategoryIndex = 1, selectedSubSubCategoryIndex = 1 },
        BrowseName = box("Leather"), BrowseMinLevel = box("20"), BrowseMaxLevel = box(""),
        IsUsableCheckButton = tick(true), ExactMatchCheckButton = tick(nil), BrowseDropDown = {},
        UIDropDownMenu_GetSelectedValue = function() return 2 end, BrowseSearchButton = search,
        AuctionCategories = { { name = "Armor", subCategories = { { name = "Leather",
            subCategories = { { name = "Chest", filters = leaf } } } } } } })
    ctx.fire("PLAYER_LOGIN")
    ctx.fire("AUCTION_HOUSE_SHOW")
    b = probeButton(ctx)
    b.scripts.OnClick(b)
    local q = a.queries[1]
    check("auction probe: the query carries the browse selector", ("%s %s %s %s %s %s %s %s %s"):format(q[1],
        tostring(q[2]), tostring(q[3]), q[4], tostring(q[5]), tostring(q[6]), tostring(q[7]), tostring(q[8]),
        tostring(q[9] == leaf)), "Leather 20 nil 2 true 2 false false true")
    check("auction probe: the selector is logged", has(ctx, "selector=name=Leather level=20-nil page=2 usable=true "
        .. "rarity=2 exact=false category=1/1/1 Chest filters=1 first={classID=4 inventoryType=5 subClassID=2}"), true)
    check("auction probe: the search button's anchor is logged",
        has(ctx, "frame:BrowseSearchButton=point=TOPRIGHT size=80|22"), true)

    -- Rarity "all" (-1) sends nil; no category selected sends no filters.
    a.queries = {}
    ctx = aload(true, { AuctionFrame = frameAH, UIDropDownMenu_GetSelectedValue = function() return -1 end })
    ctx.fire("PLAYER_LOGIN")
    ctx.fire("AUCTION_HOUSE_SHOW")
    b = probeButton(ctx)
    b.scripts.OnClick(b)
    q = a.queries[1]
    check("auction probe: rarity all and no category send nil rarity and no filters, page 0",
        ("%s %s %s"):format(tostring(q[6]), tostring(q[9]), q[4]), "nil nil 0")
end

-- Item ready alert (item ready D1-D4): a bag item on a cooldown over an hour gets a timer at its end, which shows the
-- green banner, prints the line and plays the raid warning sound, and forgets the saved ready time. Scans run out of
-- combat only; a ready time that passed offline alerts at login; a nil character key keeps the entry in memory until
-- the key appears; an insane live read keeps the saved ready time; the login scan and empty scans prune nothing; an
-- item gone from the bags when its timer fires is dropped silently.
do
    local SALT, HEARTH, OTHER = 15846, 6948, 20000
    local DAYS3 = 259200
    local EP0 = 1000000
    local names = { [SALT] = "篩鹽器", [HEARTH] = "Hearthstone", [OTHER] = "Other" }
    local bags, cds, sounds, timers, h, who, recall
    local function fresh(opts)
        opts = opts or {}
        bags, cds, sounds, timers, h, who, recall = { [0] = { SALT } }, {}, {}, {}, {}, "Thrall", 0
        local e = {
            UnitName = function(u) if u == "player" then return who end end,
            GetRealmName = function() return "Realm" end,
            time = function() return EP0 + math.floor(h.ctx.t - 100) end,
            C_Container = {
                GetContainerNumSlots = function(bag) return bags[bag] and #bags[bag] or 0 end,
                GetContainerItemID = function(bag, slot) return bags[bag] and bags[bag][slot] end,
                GetItemCooldown = function(id)
                    local c = cds[id] or { 0, 0 }
                    return c[1], c[2], 1
                end,
            },
            C_Item = { GetItemNameByID = function(id) return names[id] end },
            C_Timer = {
                After = function(delay, fn)
                    timers[#timers + 1] = { at = h.ctx.t + delay, fn = fn }
                end,
                NewTicker = function() return { Cancel = function() end } end,
            },
            PlaySound = function(id) sounds[#sounds + 1] = id end,
            SOUNDKIT = { RAID_WARNING = 8959 },
        }
        for k, v in pairs(opts.env or {}) do e[k] = v end
        local ctx = loadShaman({ class = opts.class or "WARRIOR", locale = opts.locale, env = e })
        h.ctx = ctx
        ctx.run("debug on")
        -- Moves the clock dt seconds on, running each due timer at its own time, earliest first.
        function ctx.advance(dt)
            local target = ctx.t + dt
            while true do
                local first
                for i, t in ipairs(timers) do
                    if t.at <= target and (not first or t.at < timers[first].at) then
                        first = i
                    end
                end
                if not first then
                    break
                end
                local t = table.remove(timers, first)
                ctx.t = math.max(ctx.t, t.at)
                t.fn()
            end
            ctx.t = target
        end
        function ctx.saved()
            return ctx.addon.Store.ItemCooldowns("Thrall")[SALT]
        end
        function ctx.banner()
            for _, w in ipairs(ctx.ui.widgets) do
                if w.name == "TandemItemReadyAlert" then return w end
            end
            return nil
        end
        function ctx.logged(what)
            for _, line in ipairs(ctx.env.TandemDebug.log or {}) do
                if line:find(what, 1, true) then return true end
            end
            return false
        end
        function ctx.epoch() return ctx.env.time() end
        return ctx
    end

    local ctx = fresh()
    cds[SALT] = { 50, DAYS3 }
    ctx.fire("PLAYER_LOGIN")
    check("item ready: registers both cooldown events", tostring(ctx.frame.registered.SPELL_UPDATE_COOLDOWN) .. " "
        .. tostring(ctx.frame.registered.BAG_UPDATE_COOLDOWN), "true true")
    check("item ready: no scan before the login delay", tostring(ctx.saved()), "nil")
    ctx.advance(3)
    local readyAt = ctx.epoch() + (50 + DAYS3 - ctx.t)
    check("item ready: a 3-day cooldown saves its ready epoch", ctx.saved(), readyAt)
    check("item ready: the tracked item is logged", ctx.logged("itemready: track 15846 in " .. (readyAt - ctx.epoch())
        .. "s"), true)
    local from = #ctx.printed
    ctx.advance(readyAt - ctx.epoch() - 1)
    check("item ready: nothing before the end", tostring(ctx.banner()) .. " " .. #sounds, "nil 0")
    cds[SALT] = nil
    ctx.env.InCombatLockdown = function() return true end
    ctx.advance(1)
    local b = ctx.banner()
    local p = b and b.points[1] or {}
    check("item ready: the timer fires in combat and shows the green banner at the top below the killer banner",
        tostring(b and b.shown) .. " " .. tostring(p[1]) .. " " .. tostring(p[5]) .. " " .. tostring(b and b.text.text)
        .. " " .. table.concat(b and b.text.textColor or {}, ","), "true TOP -190 篩鹽器 is ready to use! 0.2,1,0.2")
    check("item ready: one chat line and the raid warning sound", table.concat(linesSince(ctx.printed, from), " / ")
        .. " " .. table.concat(sounds, ","), "Tandem: 篩鹽器 is ready to use! 8959")
    check("item ready: the saved entry is cleared and the alert logged", tostring(ctx.saved()) .. " "
        .. tostring(ctx.logged("itemready: ready 15846")), "nil true")
    ctx.t = ctx.t + 7.9
    b.scripts.OnUpdate(b)
    local still = b.shown
    ctx.t = ctx.t + 0.1
    b.scripts.OnUpdate(b)
    check("item ready: the banner hides after 8 s", tostring(still) .. " " .. tostring(b.shown), "true false")

    ctx = fresh({ locale = "zhTW" })
    cds[SALT] = { 50, DAYS3 }
    ctx.fire("PLAYER_LOGIN")
    ctx.advance(3)
    cds[SALT] = nil
    from = #ctx.printed
    ctx.advance(DAYS3)
    check("item ready: zhTW banner and line", ctx.banner().text.text .. " / " .. linesSince(ctx.printed, from)[1],
        "篩鹽器 可以使用了！ / Tandem：篩鹽器 可以使用了！")

    ctx = fresh()
    bags[0] = { HEARTH }
    cds[HEARTH] = { 50, 3600 }
    ctx.fire("PLAYER_LOGIN")
    ctx.advance(3)
    check("item ready: a one-hour cooldown is not tracked", tostring(ctx.addon.Store.ItemCooldowns("Thrall")[HEARTH])
        .. " " .. #timers, "nil 0")

    ctx = fresh({ env = { InCombatLockdown = function() return h.combat end } })
    h.combat = true
    cds[SALT] = { 50, DAYS3 }
    ctx.fire("PLAYER_LOGIN")
    ctx.advance(3)
    ctx.fire("BAG_UPDATE_DELAYED")
    ctx.fire("SPELL_UPDATE_COOLDOWN")
    ctx.advance(0)
    check("item ready: no scan in combat", tostring(ctx.saved()), "nil")
    h.combat = false
    ctx.fire("PLAYER_REGEN_ENABLED")
    check("item ready: combat end scans", ctx.saved() ~= nil, true)

    ctx = fresh()
    ctx.addon.Store.SetItemCooldown("Thrall", SALT, EP0 - 10)
    ctx.fire("PLAYER_LOGIN")
    ctx.advance(3)
    check("item ready: a ready time passed offline alerts at login when the item is off cooldown",
        ctx.banner() and ctx.banner().text.text .. " " .. #sounds .. " " .. tostring(ctx.saved()),
        "篩鹽器 is ready to use! 1 nil")
    ctx.fire("BAG_UPDATE_DELAYED")
    ctx.advance(0)
    check("item ready: it alerts once", #sounds, 1)

    ctx = fresh()
    who = nil
    cds[SALT] = { 50, DAYS3 }
    ctx.fire("PLAYER_LOGIN")
    ctx.advance(3)
    check("item ready: with no character key nothing is saved", next(ctx.addon.Store.db.itemCooldowns or {}), nil)
    who = "Thrall"
    ctx.fire("BAG_UPDATE_DELAYED")
    ctx.advance(0)
    check("item ready: the in-memory entry is saved once the key appears", ctx.saved(), EP0 + 50 + DAYS3 - 100)

    ctx = fresh()
    who = nil
    cds[SALT] = { 50, DAYS3 }
    ctx.fire("PLAYER_LOGIN")
    ctx.advance(3)
    cds[SALT] = nil
    ctx.advance(DAYS3)
    check("item ready: with no character key it still alerts in session", #sounds, 1)

    ctx = fresh()
    ctx.addon.Store.SetItemCooldown("Thrall", SALT, EP0 + 5000)
    cds[SALT] = { 100 + 1000, DAYS3 }
    ctx.fire("PLAYER_LOGIN")
    ctx.advance(3)
    check("item ready: an insane live read keeps the saved ready time", ctx.saved(), EP0 + 5000)
    ctx.advance(4996)
    check("item ready: ... and its timer", #sounds, 0)
    ctx.advance(1)
    check("item ready: ... fires at the saved time", #sounds, 1)

    ctx = fresh()
    cds[SALT] = { 100 + 1000, DAYS3 }
    ctx.fire("PLAYER_LOGIN")
    ctx.advance(3)
    check("item ready: an insane first read is not tracked and is logged", tostring(ctx.saved()) .. " "
        .. tostring(ctx.logged("itemready: insane read 15846")), "nil true")

    ctx = fresh()
    ctx.addon.Store.SetItemCooldown("Thrall", SALT, EP0 + 5000)
    bags[0] = {}
    ctx.fire("PLAYER_LOGIN")
    ctx.advance(3)
    check("item ready: an empty login scan prunes nothing", ctx.saved(), EP0 + 5000)
    ctx.fire("BAG_UPDATE_DELAYED")
    ctx.advance(0)
    check("item ready: an empty later scan prunes nothing", ctx.saved(), EP0 + 5000)
    bags[0] = { HEARTH }
    ctx.fire("BAG_UPDATE_DELAYED")
    ctx.advance(0)
    check("item ready: a later scan with bag items prunes an item no longer there", tostring(ctx.saved()), "nil")

    ctx = fresh()
    ctx.addon.Store.SetItemCooldown("Thrall", SALT, EP0 + 5000)
    bags[0] = {}
    ctx.fire("PLAYER_LOGIN")
    ctx.advance(5000)
    check("item ready: a timer firing after the item left the bags does not alert, and drops it",
        tostring(ctx.banner()) .. " " .. #sounds .. " " .. tostring(ctx.saved()), "nil 0 nil")

    ctx = fresh()
    bags[0] = { OTHER, SALT }
    cds[SALT], cds[OTHER] = { 50, DAYS3 }, { 50, DAYS3 }
    ctx.fire("PLAYER_LOGIN")
    ctx.advance(3)
    from = #ctx.printed
    ctx.advance(DAYS3)
    check("item ready: items ready in the same second share one line", table.concat(linesSince(ctx.printed, from),
        " / ") .. " " .. #sounds, "Tandem: 篩鹽器, Other is ready to use! 1")

    ctx = fresh()
    cds[SALT] = { 10, DAYS3 }
    ctx.fire("PLAYER_LOGIN")
    ctx.advance(3)
    local scans = 0
    local numSlots = ctx.env.C_Container.GetContainerNumSlots
    ctx.env.C_Container.GetContainerNumSlots = function(bag)
        if bag == 0 then scans = scans + 1 end
        return numSlots(bag)
    end
    cds[SALT] = { 90, DAYS3 }
    for _ = 1, 5 do
        ctx.fire("SPELL_UPDATE_COOLDOWN")
        ctx.fire("BAG_UPDATE_COOLDOWN")
    end
    ctx.advance(0)
    check("item ready: cooldown events coalesce into one scan a frame, which moves the timer",
        scans .. " " .. ctx.saved(), "1 " .. (EP0 + 90 + DAYS3 - 100))
    cds[SALT] = nil
    ctx.advance(EP0 + 10 + DAYS3 - 100 - ctx.epoch())
    check("item ready: the old timer is replaced, not fired", #sounds, 0)
    ctx.advance(80)
    check("item ready: the moved timer fires", #sounds, 1)

    ctx = fresh()
    ctx.addon.ClassMacros.RecallState = function() recall = recall + 1 end
    ctx.fire("PLAYER_LOGIN")
    ctx.fire("SPELL_UPDATE_COOLDOWN")
    ctx.advance(0)
    check("item ready: SPELL_UPDATE_COOLDOWN does not check the recall without the flyout", recall, 0)
end

-- Auction prices (auction U1, D1, D2, D4): opening the AH queues the craft items with no or a stale price, unpriced
-- first, then oldest; a ticker sends one query at a time as the throttle allows and a result saves the lowest and
-- second-lowest buyout per unit, the units listed and the time per realm. A timer query with no result in TIMEOUT kills
-- the timer path and shows "Scan next (N)", whose click sends the next one. Closing stops the scan; the next open
-- resumes from the saved ages. Every step is recorded to TandemDebug.auction with the recorder off.
do
    local EPOCH = 2000000
    local a, epoch, realmName, names
    local function row(id, count, buyout)
        local r = { "Name", "icon" }
        r[3], r[10], r[17] = count, buyout, id
        return unpack(r, 1, 17)
    end
    local function legacyEnv()
        return {
            QueryAuctionItems = function(...) a.queries[#a.queries + 1] = { ... } end,
            CanSendAuctionQuery = function() return a.ready, false end,
            SortAuctionClearSort = function(kind) a.sorts[#a.sorts + 1] = "clear:" .. kind end,
            SortAuctionItems = function(kind, by) a.sorts[#a.sorts + 1] = kind .. ":" .. by end,
            GetNumAuctionItems = function(kind) return kind == "list" and #a.rows or 0, #a.rows end,
            GetAuctionItemInfo = function(kind, i)
                if kind == "list" and a.rows[i] then return row(unpack(a.rows[i])) end
            end,
        }
    end
    local function aload(extra, db)
        a = { queries = {}, sorts = {}, rows = {}, ready = true, loads = {}, searches = {} }
        epoch, realmName = EPOCH, "Realm"
        names = { [2] = "Copper Ore", [3] = "Tin Ore", [4] = "Bronze Bar", [5] = "Copper Bar" }
        local env = {
            UnitName = function(u) if u == "player" then return "Jaina" end end,
            GetRealmName = function() return realmName end,
            time = function() return epoch end,
            C_Item = { GetItemNameByID = function(id) return names[id] end,
                RequestLoadItemDataByID = function(id) a.loads[#a.loads + 1] = id end },
            AuctionFrame = { name = "AuctionFrame" },
        }
        for k, v in pairs(extra or {}) do env[k] = v end
        local ctx = loadShaman({ env = env, db = db })
        ctx.fire("PLAYER_LOGIN")
        -- Only the tickers made after login are the scan's.
        local base = #ctx.tickers
        function ctx.live()
            local n = 0
            for i = base + 1, #ctx.tickers do
                n = n + (ctx.tickers[i].cancelled and 0 or 1)
            end
            return n
        end
        function ctx.items(list)
            ctx.addon.Crafts.PriceItems = function() return list end
            ctx.addon.Disenchant.Materials = function() return {} end
        end
        function ctx.lines()
            return ctx.env.TandemDebug and ctx.env.TandemDebug.auction or {}
        end
        function ctx.logged(what)
            for _, line in ipairs(ctx.lines()) do
                if line:find("auction: " .. what, 1, true) then return true end
            end
            return false
        end
        function ctx.tick(dt)
            ctx.t = ctx.t + (dt or 0.5)
            for i = base + 1, #ctx.tickers do
                if not ctx.tickers[i].cancelled then ctx.tickers[i].fn() end
            end
        end
        function ctx.button()
            for _, w in ipairs(ctx.ui.widgets) do
                if w.name == "TandemAuctionScanButton" then return w end
            end
            return nil
        end
        function ctx.price(item)
            local p = ctx.addon.AuctionPrices.Price(item)
            if not p then return "nil" end
            return ("%s/%s/%d/%d"):format(tostring(p.price), tostring(p.second), p.count, p.at)
        end
        return ctx
    end

    local ctx = aload(legacyEnv())
    local AP, Store = ctx.addon.AuctionPrices, ctx.addon.Store
    check("auction prices: the AH events register at login", tostring(ctx.frame.registered.AUCTION_HOUSE_SHOW) .. " "
        .. tostring(ctx.frame.registered.COMMODITY_SEARCH_RESULTS_UPDATED), "true true")
    ctx.items({ 5, 3, 4, 2 })
    Store.SetPrice("Realm", 3, { price = 10, count = 1, at = EPOCH - 10 })
    Store.SetPrice("Realm", 4, { price = 10, count = 1, at = EPOCH - AP.FRESH })
    Store.SetPrice("Other", 2, { price = 10, count = 1, at = EPOCH })
    check("auction prices: the queue skips fresh prices, unpriced first by id, then oldest",
        table.concat(AP.Queue(EPOCH), " "), "2 5 4")
    check("auction prices: Items reads Crafts.PriceItems, lowest first", table.concat(AP.Items(), " "), "2 3 4 5")

    ctx.fire("AUCTION_HOUSE_SHOW")
    check("auction prices: AH open logs the API and the timer path and starts one ticker, sending nothing yet",
        tostring(ctx.logged("api legacy")) .. " " .. tostring(ctx.logged("path timer")) .. " " .. ctx.live() .. " "
        .. ctx.tickers[#ctx.tickers].interval .. " " .. #a.queries, "true true 1 0.5 0")
    a.rows = { { 2, 1, 50 } }
    ctx.fire("AUCTION_ITEM_LIST_UPDATE")
    check("auction prices: a result while nothing is waited is ignored", ctx.price(2), "nil")
    a.ready = false
    ctx.tick()
    check("auction prices: no query while the throttle is not ready", #a.queries, 0)
    a.ready = true
    ctx.tick()
    local q = a.queries[1]
    check("auction prices: a tick sends the oldest item by name, page 0, exact match, sorted by buyout",
        #a.queries .. " " .. q[1] .. " " .. q[4] .. " " .. tostring(q[8]) .. " " .. table.concat(a.sorts, ","),
        "1 Copper Ore 0 true clear:list,list:buyout")
    check("auction prices: the send is logged", ctx.logged("send 2 Copper Ore timer"), true)
    ctx.tick()
    check("auction prices: one query at a time", #a.queries, 1)
    a.rows = { { 2, 5, 600 }, { 9, 1, 10 }, { 2, 1, 130 }, { 2, 2, 0 }, { 2, 0, 50 } }
    ctx.fire("AUCTION_ITEM_LIST_UPDATE")
    check("auction prices: a result saves the lowest and second unit buyout, units and time; other items ignored",
        ctx.price(2), "120/130/6/" .. EPOCH)
    check("auction prices: the result is logged", ctx.logged("result 2 rows 5 price 120"), true)
    check("auction prices: the price is saved under the realm", Store.Price("Realm", 2).price, 120)
    check("history: a scan result adds a sample", Store.History("Realm", 2)[1].price .. " "
        .. Store.History("Realm", 2)[1].count, "120 " .. Store.Price("Realm", 2).count)
    check("auction prices: another realm's price is kept apart", Store.Price("Other", 2).price, 10)

    ctx.tick()
    check("auction prices: the next tick sends the next item", a.queries[2][1], "Copper Bar")
    ctx.tick(4)
    check("auction prices: no timeout before TIMEOUT", tostring(ctx.button()) .. " " .. ctx.live(), "nil 1")
    ctx.tick(1)
    local b = ctx.button()
    check("auction prices: a timer query with no result kills the timer path and shows Scan next in the panel's header",
        tostring(ctx.logged("timeout 5")) .. " " .. tostring(ctx.logged("path click")) .. " " .. ctx.live() .. " "
        .. tostring(b and b.shown) .. " " .. tostring(b and b.count.text) .. " " .. tostring(b and b.parent.name)
        .. " " .. tostring(b and b.points[1][1]), "true true 0 true 2 TandemVendorFlip TOPRIGHT")
    b.scripts.OnEnter(b)
    check("auction prices: its tooltip says what it does and counts what is left", ctx.tip.title, "Scan next (2)")
    a.ready = false
    b.scripts.OnClick(b)
    check("auction prices: a click while throttled sends nothing", #a.queries, 2)
    a.ready = true
    b.scripts.OnClick(b)
    check("auction prices: a click sends the timed-out item again", #a.queries .. " " .. a.queries[3][1],
        "3 Copper Bar")
    check("auction prices: the click send is logged", ctx.logged("send 5 Copper Bar click"), true)
    a.rows = {}
    ctx.fire("AUCTION_ITEM_LIST_UPDATE")
    check("auction prices: an item with none listed saves count 0 and no price", ctx.price(5), "nil/nil/0/" .. EPOCH)
    check("auction prices: the button counts what is left", b.count.text, "1")
    b.scripts.OnClick(b)
    a.rows = { { 4, 1, 77 } }
    ctx.fire("AUCTION_ITEM_LIST_UPDATE")
    check("auction prices: the queue done logs and hides the button",
        ctx.price(4) .. " " .. tostring(ctx.logged("done 3 items")) .. " " .. tostring(b.shown),
        "77/nil/1/" .. EPOCH .. " true false")
    ctx.fire("AUCTION_HOUSE_CLOSED")
    ctx.fire("AUCTION_HOUSE_SHOW")
    check("auction prices: reopening with every price fresh sends nothing and starts no ticker",
        #a.queries .. " " .. ctx.live() .. " " .. tostring(ctx.logged("done 0 items")), "4 0 true")
    check("auction prices: every line is recorded with the recorder off",
        tostring(ctx.addon.Debug.IsOn()) .. " " .. tostring(#ctx.lines() > 0), "false true")
    check("auction prices: the channel is capped", AP.LOG_MAX, 400)

    -- Closing stops the scan; the next open rebuilds the queue from the ages with a new ticker; stale prices return.
    ctx = aload(legacyEnv())
    AP = ctx.addon.AuctionPrices
    ctx.items({ 2, 3 })
    ctx.fire("AUCTION_HOUSE_SHOW")
    ctx.tick()
    ctx.fire("AUCTION_HOUSE_CLOSED")
    a.rows = { { 2, 1, 50 } }
    ctx.fire("AUCTION_ITEM_LIST_UPDATE")
    ctx.tick()
    check("auction prices: close cancels the ticker and forgets the waited item",
        ctx.live() .. " " .. #a.queries .. " " .. ctx.price(2), "0 1 nil")
    ctx.fire("AUCTION_HOUSE_SHOW")
    check("auction prices: reopening resumes with a new ticker", ctx.live(), 1)
    ctx.tick()
    ctx.fire("AUCTION_ITEM_LIST_UPDATE")
    check("auction prices: the resumed scan saves", ctx.price(2), "50/nil/1/" .. EPOCH)
    epoch = EPOCH + AP.FRESH
    check("auction prices: a price FRESH seconds old is queued again", table.concat(AP.Queue(epoch), " "), "3 2")

    -- An item without a loaded name is requested at open, passed over for a named one, and dropped this visit
    -- NAME_WAIT seconds after it was first passed over.
    ctx = aload(legacyEnv())
    ctx.items({ 1, 2 })
    ctx.fire("AUCTION_HOUSE_SHOW")
    local requested = false
    for _, id in ipairs(a.loads) do requested = requested or id == 1 end
    ctx.tick()
    check("auction prices: a nameless item is requested at open and a named one sent first",
        tostring(requested) .. " " .. a.queries[1][1], "true Copper Ore")
    a.rows = { { 2, 1, 30 } }
    ctx.fire("AUCTION_ITEM_LIST_UPDATE")
    ctx.tick()
    check("auction prices: the nameless item stays queued while it may still load",
        #a.queries .. " " .. tostring(ctx.logged("no name 1")) .. " " .. ctx.live(), "1 false 1")
    ctx.tick(AP.NAME_WAIT)
    check("auction prices: dropped NAME_WAIT seconds later and the scan ends",
        tostring(ctx.logged("no name 1")) .. " " .. tostring(ctx.logged("done 1 items")) .. " " .. ctx.live(),
        "true true 0")

    -- A list of only other items (the player browsing) is not the waited result; an empty list is "none listed".
    ctx = aload(legacyEnv())
    ctx.items({ 2 })
    ctx.fire("AUCTION_HOUSE_SHOW")
    ctx.tick()
    a.rows = { { 9, 1, 10 }, { 8, 2, 40 } }
    ctx.fire("AUCTION_ITEM_LIST_UPDATE")
    ctx.tick()
    check("auction prices: a list of other items is ignored and the item stays waited",
        ctx.price(2) .. " " .. #a.queries, "nil 1")
    a.rows = { { 9, 1, 10 }, { 2, 1, 30 } }
    ctx.fire("AUCTION_ITEM_LIST_UPDATE")
    check("auction prices: the waited item's list then saves", ctx.price(2), "30/nil/1/" .. EPOCH)

    -- A raise in the ticker or the button is logged, never escapes.
    ctx = aload(legacyEnv())
    ctx.items({ 2, 5 })
    ctx.fire("AUCTION_HOUSE_SHOW")
    ctx.tick()
    local createFrame = ctx.env.CreateFrame
    ctx.env.CreateFrame = function() error("no button") end
    local ok1 = pcall(ctx.tick, 5)
    check("auction prices: a raising tick is logged, not raised",
        tostring(ok1) .. " " .. tostring(ctx.logged("error ")) .. " " .. ctx.live(), "true true 0")
    ctx.env.CreateFrame = createFrame
    ctx.fire("AUCTION_HOUSE_CLOSED")
    ctx.fire("AUCTION_HOUSE_SHOW")
    ctx.tick()
    ctx.tick(5)
    local sb = ctx.button()
    local logged = #ctx.lines()
    sb.SetCountText = function() error("no text") end
    local ok2 = pcall(sb.scripts.OnClick, sb)
    local raised = false
    for i = logged + 1, #ctx.lines() do
        raised = raised or ctx.lines()[i]:find("auction: error ", 1, true) ~= nil
    end
    check("auction prices: a raising click is logged, not raised", tostring(ok2) .. " " .. tostring(raised),
        "true true")

    -- A save that fails (time() unreadable) is logged as failed, not as a result.
    ctx = aload(legacyEnv())
    ctx.env.time = function() return "x" end
    ctx.items({ 2 })
    ctx.fire("AUCTION_HOUSE_SHOW")
    ctx.tick()
    a.rows = { { 2, 1, 30 } }
    ctx.fire("AUCTION_ITEM_LIST_UPDATE")
    check("auction prices: a failed save is logged as failed and not counted",
        ctx.price(2) .. " " .. tostring(ctx.logged("save failed 2 rows 1 price 30")) .. " "
        .. tostring(ctx.logged("result 2")) .. " " .. tostring(ctx.logged("done 0 items")), "nil true false true")

    -- Blocked actions naming Tandem are logged; other addons' are not.
    ctx.fire("ADDON_ACTION_BLOCKED", "Tandem", "QueryAuctionItems()")
    ctx.fire("ADDON_ACTION_FORBIDDEN", "Other", "Foo()")
    check("auction prices: a blocked action naming Tandem is logged, another addon's is not",
        tostring(ctx.logged("blocked ADDON_ACTION_BLOCKED Tandem QueryAuctionItems()")) .. " "
        .. tostring(ctx.logged("blocked ADDON_ACTION_FORBIDDEN")), "true false")

    -- The modern API: an item key search, commodity and item results.
    local modern = { QueryAuctionItems = false, C_AuctionHouse = {
        IsThrottledMessageSystemReady = function() return a.ready end,
        MakeItemKey = function(id) return { itemID = id } end,
        SendSearchQuery = function(...) a.searches[#a.searches + 1] = { ... } end,
        GetNumCommoditySearchResults = function() return #a.rows end,
        GetCommoditySearchResultInfo = function(_, i) return a.rows[i] end,
        GetNumItemSearchResults = function() return #a.rows end,
        GetItemSearchResultInfo = function(_, i) return a.rows[i] end,
    } }
    ctx = aload(modern)
    ctx.items({ 2, 7 })
    ctx.fire("AUCTION_HOUSE_SHOW")
    ctx.tick()
    local s1 = a.searches[1]
    check("auction prices: the modern API sends an item key search sorted by price",
        tostring(ctx.logged("api modern")) .. " " .. #a.searches .. " " .. s1[1].itemID .. " " .. s1[2][1].sortOrder
        .. " " .. tostring(s1[2][1].reverseSort) .. " " .. tostring(s1[3]), "true 1 2 0 false true")
    a.rows = { { unitPrice = 300, quantity = 4 }, { unitPrice = 250, quantity = 1 }, { unitPrice = 100, quantity = 0 } }
    ctx.fire("COMMODITY_SEARCH_RESULTS_UPDATED", 9)
    check("auction prices: a commodity result for another item is ignored", ctx.price(2), "nil")
    ctx.fire("COMMODITY_SEARCH_RESULTS_UPDATED", 2)
    check("auction prices: a commodity result saves its unit prices and quantities summed", ctx.price(2),
        "250/300/5/" .. EPOCH)
    ctx.tick()
    check("auction prices: a nameless item waits for its name on the modern API (Forever never answers it)",
        #a.searches .. " " .. tostring(ctx.logged("send 7")), "1 false")
    local asked = 0
    for _, id in ipairs(a.loads) do asked = asked + (id == 7 and 1 or 0) end
    check("auction prices: it was requested at open and again while waiting", asked >= 2, true)
    names[7] = "Silk Cloth"
    ctx.tick()
    check("auction prices: once named it is sent", tostring(ctx.logged("send 7 Silk Cloth timer")) .. " "
        .. #a.searches, "true 2")
    a.rows = { { buyoutAmount = 1000, quantity = 4 }, { buyoutAmount = 900, quantity = 2 },
        { buyoutAmount = 700 }, { quantity = 5 } }
    ctx.fire("ITEM_SEARCH_RESULTS_UPDATED", { itemID = 7 })
    check("auction prices: an item search result saves buyout per unit and units, one for a row without a quantity",
        ctx.price(7), "250/450/7/" .. EPOCH)

    -- Neither API: logged once, no scan, no button.
    ctx = aload({ QueryAuctionItems = false })
    ctx.items({ 2 })
    ctx.fire("AUCTION_HOUSE_SHOW")
    ctx.fire("AUCTION_HOUSE_CLOSED")
    ctx.fire("AUCTION_HOUSE_SHOW")
    local nones = 0
    for _, line in ipairs(ctx.lines()) do
        if line:find("auction: api none", 1, true) then nones = nones + 1 end
    end
    check("auction prices: no API logs once, scans nothing and shows no button",
        nones .. " " .. ctx.live() .. " " .. tostring(ctx.button()), "1 0 nil")

    -- An unreadable realm keys "?"; Price never raises.
    ctx = aload(legacyEnv())
    realmName = ""
    ctx.items({ 2 })
    ctx.fire("AUCTION_HOUSE_SHOW")
    ctx.tick()
    a.rows = { { 2, 1, 40 } }
    ctx.fire("AUCTION_ITEM_LIST_UPDATE")
    check("auction prices: an empty realm name saves under ?", ctx.addon.Store.Price("?", 2).price, 40)
    local ok = pcall(ctx.addon.AuctionPrices.Price, {})
    check("auction prices: Price never raises", tostring(ok) .. " " .. ctx.price("x"), "true nil")

    -- Crafts.PriceItems: every cached recipe's output, reagents and alts, distinct, lowest first.
    ctx = aload(legacyEnv(), { schemaVersion = 11, crafts = { Jaina = { recipes = {
        [10] = { name = "Bronze", item = 100, reagents = { { item = 2, count = 1, alts = { 3 } },
            { item = 100, count = 1 } } },
        [11] = { name = "Other", reagents = { { item = 2, count = 2 } } },
    } } } })
    check("auction prices: PriceItems lists recipe outputs, reagents and alts once",
        table.concat(ctx.addon.Crafts.PriceItems(), " "), "2 3 100")
end

-- Store: auction prices are validated on load and through SetPrice.
do
    local _, _, env = loadWithDB({ schemaVersion = 11, prices = {
        Realm = { [2] = { price = 10, second = 12, count = 2, at = 5 }, [3] = { count = 0, at = 5 },
            [4] = { price = 10, count = 0, at = 5 }, [5] = { count = 1, at = 5 }, [0] = { count = 0, at = 1 },
            [6] = { price = 1.5, count = 1, at = 1 } },
        [""] = { [2] = { count = 0, at = 1 } },
        Bad = "x",
    } })
    check("store prices: migrate keeps valid records and drops the rest", dump(env.TandemDB.prices),
        dump({ Realm = { [2] = { price = 10, second = 12, count = 2, at = 5 }, [3] = { count = 0, at = 5 } } }))
    local addon = loadWithDB(nil)
    local S = addon.Store
    check("store prices: SetPrice rejects bad input",
        tostring(S.SetPrice("", 2, { count = 0, at = 1 })) .. " " .. tostring(S.SetPrice("R", 0, { count = 0, at = 1 }))
        .. " " .. tostring(S.SetPrice("R", 2, { price = 1, count = 0, at = 1 })), "false false false")
    check("store prices: SetPrice saves and Price returns a copy",
        tostring(S.SetPrice("R", 2, { price = 3, count = 1, at = 1 })) .. " " .. S.Price("R", 2).price, "true 3")
    S.Price("R", 2).price = 99
    check("store prices: the copy does not write through", S.Price("R", 2).price, 3)
    S.SetPrice("R", 2, nil)
    check("store prices: nil clears", tostring(S.Price("R", 2)), "nil")
    local ro = loadWithDB({ schemaVersion = 99, prices = { R = { [2] = { count = 0, at = 1 } } } }).Store
    check("store prices: a newer db reads nothing and writes nothing",
        tostring(ro.Price("R", 2)) .. " " .. tostring(ro.SetPrice("R", 3, { count = 0, at = 1 })), "nil false")
end

-- Vendor flip: with the AH open and the panel's vendor tab picked, a list update reads the rows whose buyout is below
-- the vendor's price for the stack, most profit first, into a panel beside the AH frame; a row click buys it when the
-- row still holds the listing, a moved one rereads the list; Scan all sends a getAll query only when the server allows
-- one. C_AuctionHouse browse results are listed without buying.
do
    local v
    local sells = { [10] = 50, [11] = 100, [12] = 0, [13] = 30 }
    local function row(r)
        local out = { r.name, "icon", r.count }
        out[10], out[17] = r.buyout, r.item
        return unpack(out, 1, 17)
    end
    local function vload(extra)
        v = { rows = {}, bids = {}, queries = {}, all = true }
        local env = {
            UnitName = function(u) if u == "player" then return "Jaina" end end,
            GetRealmName = function() return "Realm" end,
            AuctionFrame = { name = "AuctionFrame" },
            GetItemInfo = function(id)
                if sells[id] == nil then return nil end
                return "Item" .. id, nil, nil, nil, nil, nil, nil, nil, nil, nil, sells[id]
            end,
            C_Item = { RequestLoadItemDataByID = function() end },
            CanSendAuctionQuery = function() return true, v.all end,
            QueryAuctionItems = function(...) v.queries[#v.queries + 1] = { ... } end,
            GetNumAuctionItems = function(kind) return kind == "list" and #v.rows or 0 end,
            GetAuctionItemInfo = function(kind, i)
                if kind == "list" and v.rows[i] then return row(v.rows[i]) end
            end,
            PlaceAuctionBid = function(kind, i, amount) v.bids[#v.bids + 1] = kind .. ":" .. i .. ":" .. amount end,
        }
        for k, val in pairs(extra or {}) do env[k] = val end
        local ctx = loadShaman({ env = env })
        ctx.fire("PLAYER_LOGIN")
        function ctx.panel()
            for _, w in ipairs(ctx.ui.widgets) do
                if w.name == "TandemVendorFlip" then return w end
            end
        end
        function ctx.labels()
            local out = {}
            for _, r in ipairs(ctx.panel().rows) do
                if r.shown then out[#out + 1] = r.label.text .. " " .. r.profit.text end
            end
            return table.concat(out, " | ")
        end
        return ctx
    end

    local ctx = vload()
    local VF = ctx.addon.VendorFlip
    check("vendor flip: profit is the stack's vendor price over its buyout", tostring(VF.Flip(10, 3, 100)), "50")
    check("vendor flip: no profit, no buyout, no sell price, or unknown item is nil",
        tostring(VF.Flip(10, 1, 50)) .. " " .. tostring(VF.Flip(10, 1, 0)) .. " " .. tostring(VF.Flip(12, 1, 1))
        .. " " .. tostring(VF.Flip(99, 1, 1)), "nil nil nil nil")
    ctx.fire("AUCTION_ITEM_LIST_UPDATE")
    check("vendor flip: nothing made before the AH opens", tostring((ctx.panel())), "nil")
    ctx.fire("AUCTION_HOUSE_SHOW")
    local p = ctx.panel()
    check("vendor flip: the panel sits right of the AH frame", tostring(p.shown) .. " "
        .. tostring(p.points[1][2] == ctx.env.AuctionFrame) .. " " .. p.points[1][1] .. " " .. p.points[1][3],
        "true true TOPLEFT TOPRIGHT")
    p.tabs.vendor.scripts.OnClick(p.tabs.vendor)
    check("vendor flip: empty until a list shows", p.summary.text .. " / " .. ctx.labels(), "No flips in this list / ")
    v.rows = {
        { item = 10, name = "Linen", count = 3, buyout = 100 },
        { item = 11, name = "Wool", count = 1, buyout = 150 },
        { item = 11, name = "Wool", count = 2, buyout = 20 },
        { item = 13, name = "Junk", count = 1, buyout = 29 },
        { item = 12, name = "Quest", count = 1, buyout = 1 },
    }
    ctx.fire("AUCTION_ITEM_LIST_UPDATE")
    check("vendor flip: flips most profit first", ctx.labels(), "Wool ×2 +1s 80c | Linen ×3 +50c | Junk ×1 +1c")
    check("vendor flip: summary counts and totals", p.summary.text, "3 to flip, +2s 31c")
    local first = p.rows[1]
    first.scripts.OnClick(first)
    check("vendor flip: a click buys the row at its buyout", table.concat(v.bids, " "), "list:3:20")
    v.rows[1], v.rows[3] = v.rows[3], v.rows[1]
    p.rows[2].scripts.OnClick(p.rows[2])
    check("vendor flip: a moved listing is not bought and the list is reread",
        #v.bids .. " / " .. ctx.labels(), "1 / Wool ×2 +1s 80c | Linen ×3 +50c | Junk ×1 +1c")
    check("vendor flip: the reread row is the moved one", p.rows[1].flip.index, 1)
    p.scan.scripts.OnClick(p.scan)
    check("vendor flip: Scan all sends a getAll query", #v.queries .. " " .. tostring(v.queries[1][7]), "1 true")
    v.all = false
    ctx.fire("AUCTION_ITEM_LIST_UPDATE")
    p.scan.scripts.OnEnter(p.scan)
    check("vendor flip: Scan all greys out and its tooltip says wait while the server refuses",
        tostring(p.scan.enabled) .. " " .. tostring(p.scan.icon.desaturated) .. " " .. ctx.tip.title,
        "false true Scan all (wait)")
    v.all = true
    p.scripts.OnUpdate(p, VF.REDRAW)
    check("vendor flip: Scan all lights up again once the server allows it", tostring(p.scan.enabled) .. " "
        .. tostring(p.scan.icon.desaturated), "true false")
    v.all = false
    p.scan.scripts.OnClick(p.scan)
    check("vendor flip: no getAll while refused", #v.queries, 1)
    ctx.fire("AUCTION_HOUSE_CLOSED")
    check("vendor flip: closing hides the panel", p.shown, false)
    ctx.fire("AUCTION_ITEM_LIST_UPDATE")
    check("vendor flip: a list while closed is ignored", #VF.List(), 0)
    ctx.fire("AUCTION_HOUSE_SHOW")
    check("vendor flip: reopening reuses the panel, empty", tostring(ctx.panel() == p) .. " " .. ctx.labels(),
        "true ")

    ctx = vload({ AuctionFrame = false, AuctionHouseFrame = { name = "AuctionHouseFrame" },
        QueryAuctionItems = false, GetAuctionItemInfo = false, time = function() return 3000000 end,
        C_AuctionHouse = { GetBrowseResults = function()
            return { { itemKey = { itemID = 11 }, minPrice = 40, totalQuantity = 5 },
                { itemKey = { itemID = 10 }, minPrice = 60, totalQuantity = 1 } }
        end } })
    ctx.fire("AUCTION_HOUSE_SHOW")
    ctx.fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
    p = ctx.panel()
    p.tabs.vendor.scripts.OnClick(p.tabs.vendor)
    check("vendor flip: C_AuctionHouse browse results list the lowest unit price", ctx.labels(), "Item11 ×1 +60c")
    p.rows[1].scripts.OnClick(p.rows[1])
    check("vendor flip: browse flips are not bought from the panel", #v.bids, 0)
    local hist = ctx.addon.Store.History("Realm", 11)
    check("history: each browse result adds a sample of its lowest unit price and listings",
        #hist .. " " .. hist[1].price .. " " .. hist[1].count .. " " .. #ctx.addon.Store.History("Realm", 10),
        "1 40 5 1")

end

-- Price history (auction history): Store keeps per realm and item up to HISTORY_MAX samples, one per clock hour, none
-- HISTORY_DAYS days older than the newest; AuctionPrices.History summarises the last HISTORY_WINDOW days as median, low
-- and high; a price scan result and a browse result each add a sample; the tooltip shows the median and the current
-- price against it.
do
    local S = loadWithDB(nil).Store
    local H = 3600
    check("history: AddSample rejects bad input",
        tostring(S.AddSample("", 2, { at = 1, price = 1, count = 1 })) .. " "
        .. tostring(S.AddSample("R", 0, { at = 1, price = 1, count = 1 })) .. " "
        .. tostring(S.AddSample("R", 2, { at = 1, price = 0, count = 1 })), "false false false")
    S.AddSample("R", 2, { at = 10 * H, price = 100, count = 3 })
    S.AddSample("R", 2, { at = 10 * H + 600, price = 90, count = 2 })
    S.AddSample("R", 2, { at = 11 * H, price = 80, count = 5 })
    local function prices(list)
        local out = {}
        for _, x in ipairs(list) do out[#out + 1] = x.price .. "@" .. x.at end
        return table.concat(out, " ")
    end
    check("history: one sample per clock hour, the later one kept", prices(S.History("R", 2)),
        "90@" .. (10 * H + 600) .. " 80@" .. (11 * H))
    check("history: an older sample is refused",
        tostring(S.AddSample("R", 2, { at = 5, price = 1, count = 1 })), "false")
    check("history: other realms and items are apart", #S.History("Q", 2) .. " " .. #S.History("R", 3), "0 0")
    S.History("R", 2)[1].price = 1
    check("history: History returns a copy", S.History("R", 2)[1].price, 90)
    for i = 1, S.HISTORY_MAX + 5 do
        S.AddSample("R", 4, { at = i * H, price = i, count = 1 })
    end
    local l = S.History("R", 4)
    check("history: at most HISTORY_MAX samples, oldest dropped", #l .. " " .. l[1].price, S.HISTORY_MAX .. " 6")
    S.AddSample("R", 4, { at = (S.HISTORY_MAX + 5) * H + S.HISTORY_DAYS * 86400 + 1, price = 7, count = 1 })
    check("history: samples HISTORY_DAYS older than the newest are dropped", #S.History("R", 4), 1)

    local env = select(3, loadWithDB({ schemaVersion = S.SCHEMA, history = {
        Realm = { [2] = { { at = 1, price = 10, count = 1 }, { at = 5, price = 20, count = 2 },
            { at = 3, price = 9, count = 1 }, { at = 9, price = 0, count = 1 } }, [3] = {}, [0] = {} },
        [""] = {},
    } }))
    check("history: migrate keeps valid in-order samples and drops the rest", dump(env.TandemDB.history),
        dump({ Realm = { [2] = { { at = 1, price = 10, count = 1 }, { at = 5, price = 20, count = 2 } } } }))
end

do
    local epoch = 5000000
    local ctx = loadShaman({ env = { GetRealmName = function() return "Realm" end,
        time = function() return epoch end } })
    local AP, D = ctx.addon.AuctionPrices, 86400
    for i, p in ipairs({ 100, 300, 200, 50 }) do
        epoch = 5000000 + i * 7200
        AP.Record(9, p, i)
    end
    local now = epoch
    local h = AP.History(9, now)
    check("history: median, low, high and count", h.median .. " " .. h.low .. " " .. h.high .. " " .. h.n,
        "150 50 300 4")
    check("history: fewer than two samples is nil", tostring(AP.History(8, now)), "nil")
    check("history: samples older than HISTORY_WINDOW days are left out",
        tostring(AP.History(9, now + AP.HISTORY_WINDOW * D - 7200).n), "2")
end

do
    local ctx = withPrices(loadTooltip(), {}, { [3576] = { price = 80, count = 2, at = 100000 - 60 } })
    ctx.addon.AuctionPrices.History = function(id)
        if id == 3576 then return { median = 100, low = 60, high = 200, n = 5 } end
    end
    check("tooltip history: median line and the current price below it",
        ctx.text({ id = 3576 }), "Tandem: AH 80c each (2 listed, 1 min ago)"
            .. " / 7-day median 1s 0c (60c - 2s 0c, 5 samples)"
            .. " / Now -20% against the median")
    check("tooltip history: below the median is green", colour(ctx.env.GameTooltip.lines[3]), "0.1,1,0.1")
end

-- Disenchant (craft icons U2, D2, D3): classic yields by quality, class and item level; the expected value of the
-- materials at trusted prices; the tooltip line; the materials in the price scan.

-- Loads the addon with gear[id] = { quality, itemLevel, classID } as GetItemInfo's items; ctx.price(item, price,
-- count, age) saves a price read age seconds ago; ctx.loads are the item ids requested from the client.
local function loadDisenchant(gear, env)
    local loads, now = {}, 5000000
    local e = {
        GetRealmName = function() return "Realm" end,
        time = function() return now end,
        C_Item = {
            GetItemInfo = function(id)
                local g = gear[id]
                if g then
                    return "Item" .. id, nil, g[1], g[2], 1, "t", "s", 1, "INVTYPE_CHEST", 1, 1, g[3]
                end
            end,
            GetItemNameByID = function(id) return "Item" .. id end,
            RequestLoadItemDataByID = function(id) loads[#loads + 1] = id end,
        },
    }
    for k, v in pairs(env or {}) do e[k] = v end
    local ctx = loadShaman({ env = e })
    ctx.now, ctx.loads = now, loads
    function ctx.price(item, price, count, age)
        ctx.addon.Store.SetPrice("Realm", item, { price = price, count = count or 5, at = now - (age or 0) })
    end
    return ctx
end

do
    local D = loadDisenchant({}).addon.Disenchant
    local function yield(...)
        local out = {}
        for _, m in ipairs(D.Yield(...) or {}) do
            out[#out + 1] = ("%d:%g:%d-%d"):format(m.item, m.chance, m.min, m.max)
        end
        return table.concat(out, " ")
    end
    check("disenchant: green armour is mostly dust", yield(2, 4, 61), "16204:0.75:2-5 16203:0.2:2-3 14344:0.05:1-1")
    check("disenchant: a green weapon is mostly essence", yield(2, 2, 25),
        "10940:0.15:4-6 10998:0.75:1-2 10978:0.1:1-1")
    check("disenchant: a bracket ends where the next starts", yield(2, 4, 15) .. " / " .. yield(2, 4, 16),
        "10940:0.8:1-2 10938:0.2:1-2 / 10940:0.75:2-3 10939:0.2:1-2 10978:0.05:1-1")
    check("disenchant: a rare is a shard", yield(3, 4, 50) .. " / " .. yield(3, 2, 63),
        "11178:1:1-1 / 14344:0.995:1-1 20725:0.005:1-1")
    check("disenchant: an epic is shards, then nexus crystals", yield(4, 2, 55) .. " / " .. yield(4, 4, 60) .. " / "
        .. yield(4, 4, 88), "14343:1:2-4 / 20725:1:1-1 / 20725:1:1-2")
    check("disenchant: other qualities, classes and too low levels yield nothing",
        tostring(D.Yield(1, 4, 30)) .. " " .. tostring(D.Yield(5, 4, 80)) .. " " .. tostring(D.Yield(2, 7, 30)) .. " "
        .. tostring(D.Yield(2, 4, 4)) .. " " .. tostring(D.Yield(4, 4, 39)) .. " " .. tostring(D.Yield(2, 4, nil))
        .. " " .. tostring(D.Yield(nil, nil, nil)), "nil nil nil nil nil nil nil")
    local bad = {}
    for quality = 2, 4 do
        for _, class in ipairs({ 2, 4 }) do
            for level = 40, 90 do
                local sum = 0
                for _, m in ipairs(D.Yield(quality, class, level)) do sum = sum + m.chance end
                if math.abs(sum - 1) > 1e-9 then bad[#bad + 1] = quality .. ":" .. class .. ":" .. level end
            end
        end
    end
    for level = 5, 39 do
        for _, class in ipairs({ 2, 4 }) do
            local sum = 0
            for _, m in ipairs(D.Yield(2, class, level)) do sum = sum + m.chance end
            if math.abs(sum - 1) > 1e-9 then bad[#bad + 1] = "2:" .. class .. ":" .. level end
        end
    end
    check("disenchant: every bracket's chances add up to 1", table.concat(bad, " "), "")
    local list = D.Materials()
    local sorted = true
    for i = 2, #list do sorted = sorted and list[i - 1] < list[i] end
    check("disenchant: Materials are the 24 distinct materials, lowest first",
        #list .. " " .. tostring(sorted) .. " " .. list[1] .. " " .. list[#list], "24 true 10938 20725")
end

do
    local gear = { [1] = { 2, 60, 4 }, [2] = { 1, 60, 4 }, [3] = { 3, 63, 2 } }
    local ctx = loadDisenchant(gear)
    local D = ctx.addon.Disenchant
    ctx.price(16204, 1000)
    ctx.price(16203, 4000)
    ctx.price(14344, 20000)
    local v = D.Value(1)
    -- 0.95 * (0.75 * 1.5 * 1000 + 0.2 * 1.5 * 4000 + 0.05 * 20000) = 0.95 * 3325
    check("disenchant value: the chances times mean counts times prices, less the cut",
        v.value .. " " .. tostring(v.complete) .. " " .. tostring(v.thin), "3158 true false")
    check("disenchant value: parts name each material's mean count and price", #v.parts .. " " .. v.parts[1].item .. " "
        .. v.parts[1].count .. " " .. v.parts[1].price, "3 16204 1.125 1000")
    check("disenchant value: an item that cannot be disenchanted is nil without a reason",
        dump({ D.Value(2) }) .. dump({ D.Value(nil) }) .. dump({ D.Value({}) }), "{}{}{}")

    local none, why = D.Value(9)
    check("disenchant value: late item info is loading and requested", tostring(none) .. " " .. tostring(why) .. " "
        .. table.concat(ctx.loads, ","), "nil loading 9")
    gear[9] = { 2, 60, 4 }
    check("disenchant value: valued once the info arrives", D.Value(9).value, 3158)

    v = D.Value(3)
    check("disenchant value: a rare material without a price keeps the value complete",
        v.value .. " " .. tostring(v.complete) .. " " .. tostring(v.parts[2].price), "18905 true nil")
    ctx.price(20725, 1000, 1)
    check("disenchant value: a thin price that hardly counts does not make it thin", D.Value(3).thin, false)

    ctx.price(16204, 1000, 2)
    check("disenchant value: few listings of a main material make it thin", D.Value(1).thin, true)
    ctx.addon.Store.SetPrice("Realm", 16204, nil)
    v = D.Value(1)
    check("disenchant value: a main material without a price makes it incomplete, the rest a lower bound",
        v.value .. " " .. tostring(v.complete) .. " " .. tostring(v.parts[1].price), "2090 false nil")

    ctx.addon.AuctionPrices.Trusted = function() error("boom") end
    check("disenchant value: never raises", dump({ pcall(D.Value, 1) }), dump({ true }))
end

do
    local ctx = loadDisenchant({})
    local AP, S = ctx.addon.AuctionPrices, ctx.addon.Store
    local function trusted(item)
        local price, thin = AP.Trusted(item)
        return tostring(price) .. " " .. tostring(thin)
    end
    local function sample(item, price, hoursAgo)
        S.AddSample("Realm", item, { at = ctx.now - hoursAgo * 3600, price = price, count = 5 })
    end
    check("trusted price: an item never read has none", trusted(1), "nil true")
    ctx.price(2, 500)
    check("trusted price: the lowest price without a history", trusted(2), "500 false")
    sample(2, 300, 5)
    sample(2, 300, 3)
    check("trusted price: a median below the current price is used", trusted(2), "300 false")
    ctx.price(2, 225)
    check("trusted price: a current price at 75% of the median is not thin", trusted(2), "225 false")
    ctx.price(2, 224)
    check("trusted price: a current price under 75% of the median is used, thin", trusted(2), "224 true")
    ctx.price(2, 250, 2)
    check("trusted price: fewer than 3 units are thin", trusted(2), "250 true")
    ctx.price(2, 250, 3, 86400)
    check("trusted price: 3 units read 24 h ago are not", trusted(2), "250 false")
    ctx.price(2, 250, 3, 86401)
    check("trusted price: a price over 24 h old is thin", trusted(2), "250 true")
    S.SetPrice("Realm", 2, { count = 0, at = ctx.now })
    check("trusted price: none listed now leaves the median, thin", trusted(2), "300 true")

    local function current(item, price, second, count)
        S.SetPrice("Realm", item, { price = price, second = second, count = count or 5, at = ctx.now })
    end
    for _, hoursAgo in ipairs({ 48, 24, 0 }) do sample(3, 200, hoursAgo) end
    current(3, 100, 105)
    check("trusted price: a steady history follows a fall two offers share, thin", trusted(3), "105 true")
    current(3, 100, 210)
    check("trusted price: a steady history passes over one cheap offer, thin", trusted(3), "200 true")
    current(3, 180, 190)
    check("trusted price: the second price below the median is used", trusted(3), "190 false")
    current(3, 180)
    check("trusted price: a price alone stands for the second", trusted(3), "180 false")
    for _, hoursAgo in ipairs({ 24, 12, 0 }) do sample(4, 200, hoursAgo) end
    current(4, 180, 190)
    check("trusted price: samples 24 h apart are steady", trusted(4), "190 false")
    for _, hoursAgo in ipairs({ 23, 12, 0 }) do sample(5, 200, hoursAgo) end
    current(5, 180, 190)
    check("trusted price: samples under 24 h apart leave the lowest price", trusted(5), "180 false")
    for _, hoursAgo in ipairs({ 48, 0 }) do sample(6, 200, hoursAgo) end
    current(6, 180, 190)
    check("trusted price: two samples leave the lowest price", trusted(6), "180 false")
    for _, hoursAgo in ipairs({ 169, 24, 0 }) do sample(7, 200, hoursAgo) end
    current(7, 180, 190)
    check("trusted price: a sample over 7 days old does not count", trusted(7), "180 false")

    sample(8, 150, 1)
    check("trusted price: one sample and no record gives its price, thin", trusted(8), "150 true")
    S.SetPrice("Realm", 8, { count = 0, at = ctx.now })
    check("trusted price: one sample and none listed gives its price, thin", trusted(8), "150 true")
    current(8, 180)
    check("trusted price: one sample below the current price is used", trusted(8), "150 false")
    sample(9, 100, 240)
    sample(9, 130, 200)
    check("trusted price: with no sample in 7 days the newest stored one is used, thin", trusted(9), "130 true")

    local stack = 20
    ctx.env.C_Item.GetItemInfo = function() return "Dust", nil, 1, 1, 1, "t", "s", stack end
    current(10, 100, nil, 19)
    check("trusted price: fewer than 20 units of an item that stacks are thin", trusted(10), "100 true")
    current(10, 100, nil, 20)
    check("trusted price: 20 units are not", trusted(10), "100 false")
    stack = 1
    current(10, 100, nil, 3)
    check("trusted price: 3 units of an item that does not stack are not thin", trusted(10), "100 false")
    ctx.env.C_Item.GetItemInfo = function() error("boom") end
    check("trusted price: an unreadable stack size counts as one that does not stack", trusted(10), "100 false")
    ctx.env.time = function() error("boom") end
    check("trusted price: an unreadable time is thin", trusted(10), "100 true")
    check("trusted price: never raises", dump({ pcall(AP.Trusted, {}) }), dump({ true, nil, true }))
end

-- The scan prices the materials for a character without recipes, and tells the listeners of each saved price.
do
    local sent, rows = {}, {}
    local ctx = loadDisenchant({}, { QueryAuctionItems = false, C_AuctionHouse = {
        MakeItemKey = function(id) return { itemID = id } end,
        SendSearchQuery = function(key) sent[#sent + 1] = key.itemID end,
        GetNumCommoditySearchResults = function() return #rows end,
        GetCommoditySearchResultInfo = function(_, i) return rows[i] end,
    } })
    local AP, D = ctx.addon.AuctionPrices, ctx.addon.Disenchant
    ctx.fire("PLAYER_LOGIN")
    check("disenchant scan: without recipes the materials are the items to price", table.concat(AP.Items(), " "),
        table.concat(D.Materials(), " "))
    local heard = {}
    AP.Listen(function() error("bad listener") end)
    AP.Listen(function(item) heard[#heard + 1] = item .. ":" .. AP.Trusted(item) end)
    local base = #ctx.tickers
    ctx.fire("AUCTION_HOUSE_SHOW")
    ctx.tickers[base + 1].fn()
    check("disenchant scan: the first material is asked for", table.concat(sent, " "), "10938")
    rows = { { unitPrice = 70, quantity = 9 } }
    ctx.fire("COMMODITY_SEARCH_RESULTS_UPDATED", 10938)
    check("disenchant scan: a saved price reaches the listeners, past one that raises", table.concat(heard, " "),
        "10938:70")
    ctx.env.C_Item.GetItemInfo = function() return "Dust", nil, 1, 1, 1, "t", "s", 20 end
    ctx.tickers[base + 1].fn()
    rows = { { unitPrice = 80, quantity = 1481 } }
    ctx.fire("COMMODITY_SEARCH_RESULTS_UPDATED", sent[2])
    check("disenchant scan: one row of many units counts them all and is not thin",
        AP.Price(sent[2]).count .. " " .. ctx.addon.Store.History("Realm", sent[2])[1].count .. " "
        .. dump({ AP.Trusted(sent[2]) }), "1481 1481 " .. dump({ 80, false }))
    ctx.addon.Crafts.PriceItems = function() return { 5, 10940, 30000 } end
    local items = AP.Items()
    check("disenchant scan: recipe items and materials are listed once, lowest first",
        #items .. " " .. items[1] .. " " .. items[2] .. " " .. items[#items], "26 5 10938 30000")
end

do
    local function tip(locale)
        local ctx = withPrices(loadTooltip(locale), {}, {
            [16204] = { price = 1000, count = 5, at = 100000 },
            [16203] = { price = 4000, count = 5, at = 100000 },
            [14344] = { price = 20000, count = 5, at = 100000 },
        })
        ctx.gear = { [700] = { 2, 60, 4 }, [701] = { 1, 60, 4 }, [702] = { 2, 20, 4 } }
        ctx.env.C_Item.GetItemInfo = function(id)
            local g = ctx.gear[id]
            if g then
                return "Item" .. id, nil, g[1], g[2], 1, "t", "s", 1, "", 1, 1, g[3]
            end
        end
        return ctx
    end
    local ctx = tip()
    check("tooltip disenchant: the expected value", ctx.text({ id = 700 }), "Disenchant: ~31s 58c")
    check("tooltip disenchant: in white", colour(ctx.env.GameTooltip.lines[1]), "1,1,1")
    check("tooltip disenchant: nothing for other items, without prices or before the info arrives",
        ctx.text({ id = 701 }) .. ctx.text({ id = 702 }) .. ctx.text({ id = 703 }), "")
    ctx.gear[703] = ctx.gear[700]
    check("tooltip disenchant: shown once the info arrived", ctx.text({ id = 703 }), "Disenchant: ~31s 58c")
    ctx.addon.AuctionPrices.Price(16204).count = 1
    ctx.text({ id = 700 })
    check("tooltip disenchant: a thin value is grey", colour(ctx.env.GameTooltip.lines[1]), "0.6,0.6,0.6")
    ctx.addon.AuctionPrices.Price(16204).price = nil
    check("tooltip disenchant: a main material without a price makes a lower bound", ctx.text({ id = 700 }),
        "Disenchant: ≥ 20s 90c (?)")
    ctx = tip("zhTW")
    check("zhTW tooltip disenchant line", ctx.text({ id = 700 }), "拆解：約 31銀 58銅")
    ctx.addon.AuctionPrices.Price(16204).price = nil
    check("zhTW tooltip disenchant lower bound", ctx.text({ id = 700 }), "拆解：≥ 20銀 90銅（?）")
end

-- Craft profit (craft icons U3, D3, D5): reagents bought at the lowest current auction or vendor price, never the
-- median; vendor prices seen at merchants, else the seed; the known recipes that sell for more than they cost.

-- Loads the addon with recipes[item] = { { recipe, name, yield, reagents }, ... } as the cached ones, prices saved by
-- ctx.price(item, price, count) and ctx.t as GetTime(); ctx.merchant holds the open merchant's slots
-- { item, price, quantity, stock, extended }, read through C_MerchantFrame, or the old global with legacy set.
local function loadCraftProfit(recipes, opts)
    opts = opts or {}
    local ctx
    local env = {
        GetRealmName = function() return "Realm" end,
        time = function() return 5000000 end,
        GetMerchantNumItems = function() return #ctx.merchant end,
        GetMerchantItemID = function(i) return ctx.merchant[i][1] end,
    }
    if opts.legacy then
        env.GetMerchantItemInfo = function(i)
            local m = ctx.merchant[i]
            return "Name", 1, m[2], m[3], m[4], true, true, m[5]
        end
        env.GetMerchantItemID = false
        env.GetMerchantItemLink = function(i) return "|Hitem:" .. ctx.merchant[i][1] .. "::::|h[Name]|h" end
    else
        env.C_MerchantFrame = { GetItemInfo = function(i)
            local m = ctx.merchant[i]
            return { name = "Name", price = m[2], stackCount = m[3], numAvailable = m[4], hasExtendedCost = m[5] }
        end }
    end
    ctx = loadShaman({ env = env, db = opts.db })
    ctx.merchant, ctx.builds = {}, 0
    ctx.addon.Crafts.PriceItems = function()
        ctx.builds = ctx.builds + 1
        local out = {}
        for item in pairs(recipes) do out[#out + 1] = item end
        table.sort(out)
        return out
    end
    ctx.addon.Crafts.RecipesMaking = function(item) return recipes[item] or {} end
    function ctx.price(item, price, count)
        ctx.addon.Store.SetPrice("Realm", item, { price = price, count = count or 5, at = 5000000 })
    end
    function ctx.rows()
        ctx.t = ctx.t + 60
        local out = {}
        for _, r in ipairs(ctx.addon.CraftProfit.List()) do
            out[#out + 1] = ("%d:%s:%d-%d=%d%s%s"):format(r.item, r.name, r.sale, r.cost, r.profit,
                r.complete and "" or "?", r.thin and "~" or "")
        end
        return table.concat(out, " ")
    end
    return ctx
end

local function profitRecipe(name, yield, ...)
    local r = { recipe = #name, name = name, profession = "Alchemy", yield = yield and { min = yield, max = yield },
        reagents = {} }
    local list = { ... }
    for i = 1, #list, 2 do
        r.reagents[#r.reagents + 1] = { item = list[i], count = list[i + 1] }
    end
    return r
end

do
    local ctx = loadCraftProfit({})
    local CP, S = ctx.addon.CraftProfit, ctx.addon.Store
    for hoursAgo = 6, 2, -2 do
        S.AddSample("Realm", 30001, { at = 5000000 - hoursAgo * 3600, price = 100, count = 5 })
    end
    ctx.price(30001, 300)
    check("craft cost: a reagent dearer now than its median costs what it costs now",
        CP.Cost(profitRecipe("A", 1, 30001, 2)).cost, 600)
    ctx.price(3371, 90)
    check("craft cost: a vendor's lower price is used", CP.Cost(profitRecipe("A", 1, 3371, 1, 30001, 1)).cost, 304)
    ctx.price(3371, 3)
    check("craft cost: an auction price below the vendor's is used", CP.Cost(profitRecipe("A", 1, 3371, 1)).cost, 3)
    check("craft cost: a reagent not on the auction house costs the vendor's price",
        dump(CP.Cost(profitRecipe("A", 2, 2321, 3))),
        dump({ cost = 150, complete = true, priced = 0, perCraft = false, yieldUnknown = false }))
    check("craft cost: a reagent nobody sells leaves the known sum",
        dump(CP.Cost(profitRecipe("A", nil, 30001, 1, 30002, 1))),
        dump({ cost = 300, complete = false, priced = 1, perCraft = false, yieldUnknown = true }))
    local alts = profitRecipe("A", 1, 30001, 1)
    alts.reagents[1].alts = { 2320 }
    check("craft cost: an alt a vendor sells for less is used", CP.Cost(alts).cost, 10)
end

do
    for _, legacy in ipairs({ false, true }) do
        local name = "vendor prices (" .. (legacy and "legacy" or "C_MerchantFrame") .. "): "
        local ctx = loadCraftProfit({}, { legacy = legacy })
        local CP = ctx.addon.CraftProfit
        ctx.fire("PLAYER_LOGIN")
        check(name .. "the merchant events register at login", tostring(ctx.frame.registered.MERCHANT_SHOW) .. " "
            .. tostring(ctx.frame.registered.MERCHANT_UPDATE), "true true")
        check(name .. "the seed counts until a merchant is seen", CP.VendorPrice(3371), 4)
        check(name .. "an item no vendor is known to sell has none", CP.VendorPrice(30001), nil)
        ctx.merchant = { { 3371, 21, 5, -1 }, { 30001, 700, 1, -1 }, { 30002, 50, 1, 3 }, { 30003, 60, 1, -1, true },
            { 30004, 0, 1, -1 }, { 30005, 80, 0, -1 } }
        ctx.fire("MERCHANT_SHOW")
        check(name .. "a stack's price is divided, rounded up, and replaces the seed's", CP.VendorPrice(3371), 5)
        check(name .. "an item sold with unlimited stock is learned", CP.VendorPrice(30001), 700)
        check(name .. "limited stock, an extended cost, no price and no quantity are not",
            dump({ CP.VendorPrice(30002) or 0, CP.VendorPrice(30003) or 0, CP.VendorPrice(30004) or 0,
                CP.VendorPrice(30005) or 0 }), dump({ 0, 0, 0, 0 }))
        local hidden = {}
        ctx.env.issecretvalue = function(v) return rawequal(v, hidden) end
        ctx.merchant = { { 30006, 40, 1, -1, hidden }, { 30007, 45, 1, -1, false }, { 30008, 55, 1, -1 } }
        ctx.fire("MERCHANT_SHOW")
        check(name .. "a secret extended cost skips the slot, false or none does not", tostring(CP.VendorPrice(30006))
            .. " " .. tostring(CP.VendorPrice(30007)) .. " " .. tostring(CP.VendorPrice(30008)), "nil 45 55")
        ctx.merchant = { { 3371, 10, 5, -1 }, { 30001, 630, 1, -1 } }
        ctx.fire("MERCHANT_UPDATE")
        check(name .. "the last price seen is kept", CP.VendorPrice(3371) .. " " .. CP.VendorPrice(30001), "2 630")
        local again, printed = loadWithDB(ctx.env.TandemDB)
        check(name .. "they survive a reload without a dropped entry",
            again.CraftProfit.VendorPrice(3371) .. " " .. again.CraftProfit.VendorPrice(30001) .. " " .. #printed,
            "2 630 1")
    end
end

do
    local ctx = loadCraftProfit({})
    ctx.fire("PLAYER_LOGIN")
    ctx.env.GetMerchantNumItems = function() return 1 end
    ctx.env.C_MerchantFrame.GetItemInfo = function() error("boom") end
    check("vendor prices: a raising client API does not raise", (pcall(ctx.fire, "MERCHANT_SHOW")), true)
    ctx.env.C_MerchantFrame = nil
    check("vendor prices: nor does a client without one", (pcall(ctx.fire, "MERCHANT_SHOW")), true)
    local S = ctx.addon.Store
    check("store vendor prices: invalid ones are refused, an unchanged one is not saved again",
        dump({ S.SetVendorPrice(0, 5), S.SetVendorPrice(5, 0), S.SetVendorPrice(5, 1.5), S.SetVendorPrice(nil, 5),
            S.SetVendorPrice(5, 9), S.SetVendorPrice(5, 9) }), dump({ false, false, false, false, true, false }))
    local _, report = S.Load({ schemaVersion = S.SCHEMA, vendorPrices = { [5] = 9, [6] = 0, x = 3 } })
    check("store vendor prices: an invalid entry is dropped alone",
        S.VendorPrice(5) .. " " .. tostring(S.VendorPrice(6)) .. " " .. report.dropped, "9 nil 2")
    S.Load({ schemaVersion = S.SCHEMA + 1, vendorPrices = { [3371] = 9 } })
    check("store vendor prices: a newer db reads nothing and writes nothing", tostring(S.VendorPrice(3371)) .. " "
        .. tostring(S.SetVendorPrice(5, 9)) .. " " .. ctx.addon.CraftProfit.VendorPrice(3371), "nil false 4")
end

do
    local varies = profitRecipe("Varies", 1, 30001, 1)
    varies.yield = { min = 1, max = 3 }
    local recipes = {
        [40001] = { profitRecipe("Dear", 1, 30001, 3), profitRecipe("Cheap", 2, 30001, 2) },
        [40002] = { profitRecipe("Best", 1, 30001, 1, 2321, 1) },
        [40003] = { profitRecipe("Loss", 1, 30001, 9) },
        [40004] = { profitRecipe("Gap", 1, 30001, 1, 30002, 1) },
        [40005] = { profitRecipe("Unsold", 1, 30001, 1) },
        [40006] = { varies },
        [40007] = { profitRecipe("GapLoss", 1, 30001, 9, 30002, 1) },
        [40008] = { profitRecipe("Half", 1, 30002, 1), profitRecipe("Whole", 1, 30001, 1) },
    }
    local ctx = loadCraftProfit(recipes)
    local List = ctx.addon.CraftProfit.List
    check("craft profit: nothing without prices", ctx.rows(), "")
    ctx.price(30001, 100)
    for item = 40001, 40008 do
        if item ~= 40005 then ctx.price(item, item == 40004 and 9000 or 500) end
    end
    ctx.price(40002, 1001)
    ctx.price(40008, 200, 1)
    check("craft profit: best first by the cheapest recipe, losses out, an unpriced reagent below", ctx.rows(),
        "40002:Best:950-200=750 40001:Cheap:475-100=375 40008:Whole:190-100=90~ 40004:Gap:8550-100=8450?")
    local first = List()[1]
    check("craft profit: a row names its recipe and profession", first.recipe .. " " .. first.profession, "4 Alchemy")
    for hoursAgo = 4, 2, -2 do
        ctx.addon.Store.AddSample("Realm", 40002, { at = 5000000 - hoursAgo * 3600, price = 400, count = 5 })
    end
    check("craft profit: the sale price is no higher than the median", ctx.rows():match("40002%S+"),
        "40002:Best:380-200=180")

    local builds = ctx.builds
    local list = List()
    ctx.t = ctx.t + 5
    check("craft profit: redraws reuse the list", tostring(List() == list) .. " " .. ctx.builds - builds, "true 0")
    ctx.fire("PLAYER_LOGIN")
    ctx.merchant = { { 30002, 100, 1, -1 } }
    ctx.fire("MERCHANT_SHOW")
    check("craft profit: a vendor price seen counts at once", tostring(List()[1].name) .. " " .. List()[1].cost,
        "Gap 200")
    builds = ctx.builds
    ctx.fire("MERCHANT_UPDATE")
    List()
    check("craft profit: an unchanged one does not rebuild the list", ctx.builds - builds, 0)
    ctx.t = ctx.t + 10
    List()
    check("craft profit: an old list is rebuilt", ctx.builds - builds, 1)
    ctx.addon.Crafts.PriceItems = function() error("boom") end
    ctx.t = ctx.t + 60
    check("craft profit: never raises", dump({ pcall(List) }), dump({ true, {} }))
end

do
    local ctx = loadCraftProfit({
        [40001] = { profitRecipe("Unpriced", 1, 30002, 1) },
        [40002] = { profitRecipe("Partly", 1, 30001, 1, 30002, 1) },
        [40003] = { profitRecipe("Known", 1, 30001, 1) },
        [40004] = { profitRecipe("Yield", nil, 30001, 1) },
        [40005] = { profitRecipe("None", 1, 30002, 1), profitRecipe("Some", 1, 30001, 2, 30002, 1) },
    })
    ctx.price(30001, 100)
    ctx.price(40001, 9000)
    ctx.price(40002, 500)
    ctx.price(40003, 600)
    ctx.price(40004, 500)
    ctx.price(40005, 400)
    check("craft profit: a recipe with no priced reagent is left out, not the item's partly priced one", ctx.rows(),
        "40003:Known:570-100=470 40004:Yield:475-100=375 40002:Partly:475-100=375? 40005:Some:380-200=180?")
    local rows = ctx.addon.CraftProfit.List()
    check("craft profit: a row says whether its yield is unknown", tostring(rows[1].yieldUnknown) .. " "
        .. tostring(rows[2].yieldUnknown), "false true")
end

-- A price the scan saves rebuilds the list at once.
do
    local ctx = loadCraftProfit({ [40001] = { profitRecipe("A", 1, 2321, 1) } })
    local env, List = ctx.env, ctx.addon.CraftProfit.List
    env.QueryAuctionItems = nil
    env.C_Item = { GetItemNameByID = function(id) return "Item" .. id end }
    env.C_AuctionHouse = {
        MakeItemKey = function(id) return { itemID = id } end,
        SendSearchQuery = function() end,
        GetNumCommoditySearchResults = function() return 1 end,
        GetCommoditySearchResultInfo = function() return { unitPrice = 1000, quantity = 9 } end,
    }
    ctx.addon.Disenchant.Materials = function() return {} end
    ctx.fire("PLAYER_LOGIN")
    check("craft profit: no row before the scan", #List(), 0)
    local base = #ctx.tickers
    ctx.fire("AUCTION_HOUSE_SHOW")
    ctx.tickers[base + 1].fn()
    ctx.fire("COMMODITY_SEARCH_RESULTS_UPDATED", 40001)
    check("craft profit: a scanned price shows at once", #List() == 1 and List()[1].profit, 850)
end

do
    local ctx = withPrices(loadTooltip(), {
        [40001] = { madeBy("Potion", { min = 1, max = 1 }, 30001, 1, 3371, 1) },
        [40002] = { madeBy("Shirt", { min = 1, max = 1 }, 2321, 1) },
        [40003] = { madeBy("Robe", { min = 1, max = 1 }, 2321, 1, 30002, 1) },
    }, {
        [30001] = { price = 50, count = 1, at = 100000 },
        [3371] = { price = 70, count = 1, at = 100000 },
    })
    check("tooltip vendor reagent: the vendor's lower price counts", ctx.text({ id = 40001 }),
        "Tandem: auction prices / Craft cost: 54c each")
    check("tooltip vendor reagent: reagents vendors all sell give a cost", ctx.text({ id = 40002 }),
        "Tandem: auction prices / Craft cost: 1s 0c each")
    check("tooltip vendor reagent: a vendor price alone makes no lower bound", ctx.text({ id = 40003 }), "")
end

-- The Auction House panel (craft icons U5, D1, D4). Loads the addon with C_AuctionHouse only: h.browse is what
-- GetBrowseResults returns, h.gear[id] = { quality, itemLevel, classID, vendor price } the loaded item info, h.sent the
-- requests sent, h.ready the throttle, h.full HasFullBrowseResults; materials 16204, 16203 and 14344 are priced.
local function loadPanel(opts)
    opts = opts or {}
    local h = { browse = {}, gear = {}, sent = {}, loads = {}, ready = true, full = false, now = 5000000, prices = {} }
    local ah = {
        GetBrowseResults = function() return h.browse end,
        SendBrowseQuery = function(q) h.sent[#h.sent + 1], h.query = "gear", q end,
        RequestMoreBrowseResults = function() h.sent[#h.sent + 1] = "more" end,
        HasFullBrowseResults = function() return h.full end,
        IsThrottledMessageSystemReady = function() return h.ready end,
        MakeItemKey = function(id) return { itemID = id } end,
        SendSearchQuery = function(key) h.sent[#h.sent + 1] = "scan" .. key.itemID end,
        GetNumCommoditySearchResults = function() return 1 end,
        GetCommoditySearchResultInfo = function() return { unitPrice = h.unit, quantity = 9 } end,
    }
    for k, v in pairs(opts.ah or {}) do ah[k] = v or nil end
    local env = {
        GetRealmName = function() return "Realm" end,
        time = function() return h.now end,
        QueryAuctionItems = false,
        AuctionHouseFrame = { name = "AuctionHouseFrame" },
        Enum = { AuctionHouseFilter = { UncommonQuality = 8, RareQuality = 9, EpicQuality = 10 } },
        C_AuctionHouse = ah,
        C_Item = {
            GetItemInfo = function(id)
                local g = h.gear[id]
                if g then
                    return "Item" .. id, nil, g[1], g[2], 1, "t", "s", 1, "", "tex" .. id, g[4] or 1, g[3]
                end
            end,
            GetItemNameByID = function(id) return "Item" .. id end,
            RequestLoadItemDataByID = function(id) h.loads[#h.loads + 1] = id end,
        },
    }
    for k, v in pairs(opts.env or {}) do env[k] = v end
    local ctx = loadShaman({ env = env, locale = opts.locale })
    h.ctx = ctx
    function h.price(item, price, count)
        ctx.addon.Store.SetPrice("Realm", item, { price = price, count = count or 5, at = h.now })
    end
    h.price(16204, 1000)
    h.price(16203, 4000)
    h.price(14344, 20000)
    ctx.addon.Crafts.PriceItems = function() return h.recipes or {} end
    ctx.addon.Crafts.RecipesMaking = function(item) return h.making and h.making[item] or {} end
    ctx.addon.AuctionPrices.Queue = function() return h.queue or {} end
    ctx.fire("PLAYER_LOGIN")
    local base = #ctx.tickers
    function h.open()
        ctx.fire("AUCTION_HOUSE_SHOW")
        for _, w in ipairs(ctx.ui.widgets) do
            if w.name == "TandemVendorFlip" then h.panel = w end
        end
    end
    function h.tick(seconds)
        ctx.t = ctx.t + (seconds or 0.5)
        for i = base + 1, #ctx.tickers do
            if not ctx.tickers[i].cancelled then ctx.tickers[i].fn() end
        end
    end
    function h.update(seconds) h.panel.scripts.OnUpdate(h.panel, seconds or 0.2) end
    function h.click(b) b.scripts.OnClick(b) end
    function h.rows()
        local out = {}
        for _, r in ipairs(h.panel.rows) do
            if r.shown then out[#out + 1] = r.label.text .. " " .. r.profit.text end
        end
        return table.concat(out, " | ")
    end
    function h.log(what)
        for _, line in ipairs(ctx.env.TandemDebug and ctx.env.TandemDebug.auction or {}) do
            if line:find(what, 1, true) then return true end
        end
        return false
    end
    function h.named(name)
        for _, w in ipairs(ctx.ui.widgets) do
            if w.name == name then return w end
        end
    end
    return h
end

local function result(item, price, listed, suffix)
    return { itemKey = { itemID = item, itemLevel = 60, itemSuffix = suffix or 0 }, minPrice = price,
        totalQuantity = listed or 1 }
end

-- An icon button: cropped icon, border, tooltip, disabled and selected states, count.
do
    local h = loadPanel()
    local words, clicks = { "One" }, 0
    local I = h.ctx.addon.AuctionIcon
    local crop
    local createTexture = WIDGET.CreateTexture
    WIDGET.CreateTexture = function(...)
        local t = createTexture(...)
        t.SetTexCoord = function(_, ...) crop = { ... } end
        return t
    end
    local b = I.Button({}, "TestIcon", { size = 26, icon = "INV_Misc_Coin_02", label = function() return words[1] end,
        note = "Note", onClick = function() clicks = clicks + 1 end })
    WIDGET.CreateTexture = createTexture
    check("auction icon: a named square button, its icon from Interface\\Icons, cropped, in a border",
        b.name .. " " .. b.width .. " " .. b.icon.texture .. " " .. table.concat(crop, ",") .. " "
        .. tostring(b.icon.border.colorTexture ~= nil),
        "TestIcon 26 Interface\\Icons\\INV_Misc_Coin_02 0.07,0.93,0.07,0.93 true")
    b.scripts.OnEnter(b)
    local first = h.ctx.tip.title
    words[1] = "Two"
    b.scripts.OnEnter(b)
    check("auction icon: the tooltip reads its text at each hover, then the note", first .. " " .. h.ctx.tip.title
        .. " " .. h.ctx.tip.lines[1].text, "One Two Note")
    b:SetIconEnabled(false)
    local off = tostring(b.enabled) .. tostring(b.icon.desaturated)
    b:SetIconEnabled(true)
    check("auction icon: disabled is desaturated", off .. " " .. tostring(b.enabled) .. tostring(b.icon.desaturated),
        "falsetrue truefalse")
    b:SetSelected(true)
    local on = table.concat(b.icon.border.colorTexture, ",") .. " " .. b.alpha
    b:SetSelected(false)
    check("auction icon: selected is gold at full strength, else dim", on .. " " .. b.alpha, "1,0.82,0,1 1 0.55")
    b:SetCountText("7")
    local count = b.count.text
    b:SetCountText(nil)
    check("auction icon: the count shows and clears", count .. "/" .. b.count.text, "7/")
    h.click(b)
    check("auction icon: a click runs onClick", clicks, 1)
    words[1] = nil
    check("auction icon: a missing label does not raise", (pcall(b.scripts.OnEnter, b)), true)
end

-- The tabs, the rows and the empty lists.
do
    local h = loadPanel()
    h.open()
    local p = h.panel
    check("auction panel: Disenchant is selected first, right of the AH frame", p.tabs.disenchant.alpha .. " "
        .. p.tabs.craft.alpha .. " " .. p.tabs.vendor.alpha .. " " .. p.title.text .. " " .. p.points[1][3],
        "1 0.55 0.55 Disenchant TOPRIGHT")
    check("auction panel: no gear seen says to press Find gear", p.summary.text .. h.rows(),
        "Press Find gear to look for weapons and armour")
    h.gear = { [700] = { 2, 60, 4 }, [701] = { 2, 60, 4 }, [702] = { 1, 60, 4 }, [703] = { 3, 60, 4 },
        [704] = { 2, 20, 4 }, [16204] = { 1, 1, 7 } }
    -- 700 and 701 are worth 31s 58c, 703 1g 89s 05c, 704's materials have no price.
    h.browse = { result(700, 1000, 3), result(701, 4000), result(702, 1), result(703, 8905), result(704, 100) }
    h.ctx.fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
    check("auction panel: gear that pays off best first, one without prices below with a ?", h.rows(),
        "Item703 +1g 0s 0c | Item700 +21s 58c | Item704 ?")
    check("auction panel: the summary counts the sure ones", p.summary.text, "2 pay off, best +1g 0s 0c")
    local row = p.rows[2]
    check("auction panel: a row has the item's icon, a quality border and name, and a green profit",
        row.icon.texture .. " " .. rgb(row.icon.border.colorTexture) .. " " .. rgb(row.label.textColor) .. " "
        .. rgb(row.profit.textColor), "tex700 0.12,1.00,0.00 0.12,1.00,0.00 0.10,1.00,0.10")
    check("auction panel: an unsure row is grey", rgb(p.rows[3].label.textColor) .. " "
        .. rgb(p.rows[3].profit.textColor), "0.62,0.62,0.62 0.62,0.62,0.62")
    check("auction panel: the name ends where the profit starts", row.label.points[2][1] .. " "
        .. tostring(row.label.points[2][2] == row.profit) .. " " .. row.label.points[2][3], "RIGHT true LEFT")
    row.scripts.OnEnter(row)
    check("auction panel: the row's tooltip gives buyout, value, profit, listings and materials",
        h.ctx.tip.title .. " / " .. texts(h.ctx.tip):match("^.- / .- / .- / .- / .- / .-%f[/]"),
        "Item700 / Buyout 10s 0c / Materials sell for 31s 58c after the cut / Profit 21s 58c / 3 listed / "
        .. "Expected materials: /   Item16204 ×1.12  10s 0c ")
    h.price(16204, 1000, 1)
    h.ctx.fire("AUCTION_HOUSE_CLOSED")
    h.open()
    h.ctx.fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
    check("auction panel: a row resting on few listings is grey", rgb(p.rows[2].profit.textColor), "0.62,0.62,0.62")

    h.click(p.tabs.craft)
    check("auction panel: the craft tab without recipes says to open the professions", p.title.text .. " "
        .. p.summary.text .. " " .. tostring(p.find.shown) .. " " .. h.rows(),
        "Craft Open each profession window once to read your recipes false ")
    h.click(p.tabs.vendor)
    check("auction panel: the vendor tab as before, with Scan all greyed out here", p.summary.text .. " "
        .. tostring(p.scan.shown) .. " " .. tostring(p.scan.enabled), "No flips in this list true false")
    h.ctx.fire("AUCTION_HOUSE_CLOSED")
    h.open()
    check("auction panel: the tab picked holds at the next visit, the gear seen does not", p.title.text, "Vendor flip")
    h.click(p.tabs.disenchant)
    check("auction panel: a new visit starts without gear", h.rows(), "")
end

-- The craft tab.
do
    local h = loadPanel()
    local function recipe(name, reagent, yield)
        return { { recipe = 1, name = name, profession = "Tailoring", yield = yield and { min = yield, max = yield },
            reagents = { { item = reagent, count = 1 } } } }
    end
    h.making = { [40001] = recipe("Sure", 30001, 1), [40002] = recipe("Guess", 30001),
        [40003] = { { recipe = 2, name = "Gap", profession = "Tailoring", yield = { min = 1, max = 1 },
            reagents = { { item = 30001, count = 1 }, { item = 30002, count = 1 } } } } }
    h.recipes = { 40001, 40002, 40003 }
    h.gear = { [40001] = { 3, 1, 4 } }
    h.price(30001, 100)
    h.open()
    h.click(h.panel.tabs.craft)
    check("auction panel craft: recipes known but none pays off", h.panel.summary.text,
        "No recipe pays off at the prices known now")
    h.price(40001, 1000)
    h.price(40002, 800)
    h.price(40003, 500)
    h.ctx.t = h.ctx.t + 60
    h.update()
    check("auction panel craft: a rebuilt list shows by itself; an unknown yield is marked ~, a gap ?", h.rows(),
        "Item40001 +8s 50c | Guess ~+6s 60c | Gap +3s 75c ?")
    check("auction panel craft: an unknown yield is grey", rgb(h.panel.rows[2].profit.textColor), "0.62,0.62,0.62")
    local before = dump(h.ctx.addon.CraftProfit.List())
    h.panel.rows[1].scripts.OnEnter(h.panel.rows[1])
    check("auction panel craft: the row's tooltip", h.ctx.tip.title .. " / " .. texts(h.ctx.tip),
        "Item40001 / Sure / Reagents cost 1s 0c / Sells for 9s 50c after the cut / Profit 8s 50c / 5 listed")
    h.panel.rows[3].scripts.OnEnter(h.panel.rows[3])
    h.update()
    check("auction panel craft: CraftProfit's list is not changed", dump(h.ctx.addon.CraftProfit.List()), before)
    h.gear[40002] = { 2, 1, 4 }
    h.ctx.fire("GET_ITEM_INFO_RECEIVED", 40002, true)
    h.update()
    check("auction panel craft: a name that arrives late replaces the recipe's", h.panel.rows[2].label.text,
        "Item40002")
end

-- The Craft tab lists only the professions the character has (D5): two enchanting recipes (one makes no item), an
-- engineering one and one without a profession name, all cached, each item made of 30001. p.known[id] answers
-- IsPlayerSpell; p.cooking caches that many cooking recipes too, from 601 on; env overrides the lookups.
do
    local function saved(item, profession)
        return { name = "Recipe" .. item, item = item, profession = profession, yield = { min = 1, max = 1 },
            reagents = { { item = 30001, count = 1 } } }
    end
    local function load(p, env)
        local full = {
            GetRealmName = function() return "Realm" end,
            UnitName = function() return "Jaina" end,
            TandemDebug = { on = true },
            IsPlayerSpell = function(id) return p.known[id] == true end,
            C_TradeSkillUI = {
                GetAllRecipeIDs = function() return { 503 } end,
                GetRecipeInfo = function() return { learned = p.learned, name = "Recipe40003" } end,
                GetRecipeSchematic = function() return { outputItemID = 40003, quantityMin = 1, quantityMax = 1 } end,
                GetBaseProfessionInfo = function() return { professionName = "Engineering" } end,
                GetTradeSkillLineForRecipe = function() return 1, "Engineering" end,
            },
        }
        for k, v in pairs(env or {}) do full[k] = v end
        local ctx = loadShaman({ env = full })
        local S = ctx.addon.Store
        for item = 40001, 40004 do
            S.SetPrice("Realm", item, { price = 1000, count = 5, at = 1 })
        end
        S.SetPrice("Realm", 30001, { price = 100, count = 5, at = 1 })
        S.SetCraftRecipe("Jaina", 501, saved(40001, "Enchanting"))
        S.SetCraftRecipe("Jaina", 502, { name = "Enchant", profession = "Enchanting" })
        S.SetCraftRecipe("Jaina", 503, saved(40003, "Engineering"))
        if p.nameless then
            S.SetCraftRecipe("Jaina", 504, saved(40004))
        end
        for i = 1, p.cooking or 0 do
            S.SetCraftRecipe("Jaina", 600 + i, saved(40004, "Cooking"))
        end
        ctx.fire("PLAYER_LOGIN")
        return ctx
    end
    local function names(ctx)
        local out = {}
        for _, r in ipairs(ctx.addon.CraftProfit.List()) do out[#out + 1] = r.item end
        table.sort(out)
        return table.concat(out, " ")
    end
    local function cached(ctx)
        local out = {}
        for id in pairs(ctx.env.TandemDB.crafts.Jaina.recipes) do out[#out + 1] = id end
        table.sort(out)
        return table.concat(out, " ")
    end
    local function logs(ctx)
        local out = {}
        for _, line in ipairs(ctx.env.TandemDebug.crafts or {}) do
            out[#out + 1] = line:match("crafts: professions (.*)")
        end
        return table.concat(out, " / ")
    end
    local function window(ctx)
        for _, w in ipairs(ctx.ui.widgets) do
            if w.name == "TandemCraftsEvents" then w.scripts.OnEvent(w, "TRADE_SKILL_SHOW") end
        end
    end

    local p = { known = { [501] = true, [502] = true }, learned = true, nameless = true }
    local ctx = load(p)
    check("craft professions: one without a known recipe is not listed, a nameless recipe is", names(ctx),
        "40001 40004")
    check("craft professions: its recipes stay cached", cached(ctx), "501 502 503 504")
    check("craft professions: the price scan and the tooltips keep them", table.concat(ctx.addon.Crafts.PriceItems(),
        " ") .. " " .. #ctx.addon.Crafts.RecipesMaking(40003), "30001 40001 40003 40004 1")
    check("craft professions: the counts and the verdict are logged", logs(ctx),
        "Enchanting 2/2 listed, Engineering 0/1 hidden")
    local list, known = ctx.addon.CraftProfit.List(), ctx.addon.Crafts.KnownProfessions()
    ctx.fire("SPELLS_CHANGED")
    check("craft professions: no change keeps the table and the list and logs nothing",
        tostring(ctx.addon.Crafts.KnownProfessions() == known) .. " " .. tostring(ctx.addon.CraftProfit.List() == list)
        .. " " .. logs(ctx), "true true Enchanting 2/2 listed, Engineering 0/1 hidden")
    window(ctx)
    check("craft professions: opening the profession's window lists it at once", names(ctx), "40001 40003 40004")
    check("craft professions: the window is logged as the reason", logs(ctx),
        "Enchanting 2/2 listed, Engineering 0/1 hidden / Enchanting 2/2 listed, Engineering 0/1 listed (window)")

    p = { known = { [501] = true, [502] = true, [503] = true }, nameless = true }
    ctx = load(p)
    check("craft professions: every known one is listed", names(ctx), "40001 40003 40004")
    p.known[503] = nil
    ctx.fire("SPELLS_CHANGED")
    check("craft professions: one dropped leaves the list at SPELLS_CHANGED", names(ctx), "40001 40004")
    p.known = {}
    ctx.fire("SPELLS_CHANGED")
    check("craft professions: no recipe known as a spell hides nothing", names(ctx) .. " "
        .. tostring(ctx.addon.Crafts.KnownProfessions()), "40001 40003 40004 nil")

    local function boom() error("boom") end
    for what, env in pairs({
        missing = { IsPlayerSpell = false, IsSpellKnown = false },
        raising = { IsPlayerSpell = boom, IsSpellKnown = boom },
    }) do
        check("craft professions: " .. what .. " lookups hide nothing", names(load({ known = {}, nameless = true },
            env)), "40001 40003 40004")
    end
    ctx = load({ known = {} }, { IsPlayerSpell = false, IsSpellKnown = function(id) return id < 503 end })
    check("craft professions: IsSpellKnown counts too", names(ctx), "40001")

    -- Four cooking recipes cached besides: one known may be an ordinary spell (Basic Campfire), two are proof.
    p = { known = { [601] = true }, cooking = 4 }
    ctx = load(p)
    check("craft professions: 1 of 4 known is no proof and hides nothing", names(ctx) .. " " .. logs(ctx),
        "40001 40003 40004 Cooking 1/4 untold, Enchanting 0/2 untold, Engineering 0/1 untold")
    p.known[602] = true
    ctx.fire("SPELLS_CHANGED")
    check("craft professions: 2 of 4 known is proof and hides the others", names(ctx), "40004")
    ctx = load({ known = p.known, cooking = 5 })
    check("craft professions: 2 of 5 known, under half, is no proof", names(ctx), "40001 40003 40004")
    ctx = load({ known = { [501] = true, [502] = true } })
    ctx.addon.Store.Crafts = boom
    check("craft professions: KnownProfessions never raises", (pcall(ctx.addon.Crafts.KnownProfessions)), true)
end

-- The Craft tab's empty line when every recipe that makes an item is hidden.
do
    local h = loadPanel()
    h.making = { [40001] = { { recipe = 1, name = "Bomb", profession = "Engineering", yield = { min = 1, max = 1 },
        reagents = { { item = 30001, count = 1 } } } } }
    h.recipes = { 40001 }
    h.price(30001, 100)
    h.price(40001, 1000)
    local known = { Enchanting = true }
    h.ctx.addon.Crafts.KnownProfessions = function() return known end
    h.open()
    h.click(h.panel.tabs.craft)
    check("craft professions: all hidden asks for the profession windows", h.rows() .. h.panel.summary.text,
        "Open each profession window once to read your recipes")
    known = { Engineering = true }
    h.update()
    check("craft professions: the open tab follows a change", h.rows(), "Bomb +8s 50c")
end

-- Item info, prices and further pages that arrive late.
do
    local h = loadPanel()
    h.open()
    h.browse = { result(700, 1000), result(701, 2000) }
    h.ctx.fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
    check("auction panel late: items without info are counted as being read", h.panel.summary.text,
        "Reading 2 items...")
    local draws, setText = 0, h.panel.summary.SetText
    h.panel.summary.SetText = function(w, text) draws = draws + 1; setText(w, text) end
    h.gear = { [700] = { 2, 60, 4 }, [701] = { 2, 60, 4 } }
    h.ctx.fire("GET_ITEM_INFO_RECEIVED", 700, true)
    h.ctx.fire("GET_ITEM_INFO_RECEIVED", 701, true)
    h.ctx.fire("GET_ITEM_INFO_RECEIVED")
    h.update(0.1)
    local early = draws
    h.update(0.1)
    check("auction panel late: many infos make one redraw", early .. " " .. draws .. " " .. h.rows(),
        "0 1 Item700 +21s 58c | Item701 +11s 58c")
    h.update()
    check("auction panel late: nothing new draws nothing", draws, 1)

    h.browse[3] = result(703, 100, 1)
    local loads = #h.loads
    h.ctx.fire("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", { h.browse[3] })
    h.gear[703] = { 3, 60, 4 }
    h.ctx.fire("GET_ITEM_INFO_RECEIVED", 703, true)
    h.update()
    check("auction panel late: an ADDED page joins the rows", h.rows():match("^[^|]+"), "Item703 +1g 88s 5c ")
    check("auction panel late: its item was requested", #h.loads > loads, true)
    local S, sampled = h.ctx.addon.Store, 0
    local record = h.ctx.addon.AuctionPrices.Record
    h.ctx.addon.AuctionPrices.Record = function(...) sampled = sampled + 1; return record(...) end
    check("auction panel late: an ADDED page feeds the price history", S.History("Realm", 703)[1].price, 100)
    h.browse[4] = result(705, 100, 1)
    h.ctx.fire("AUCTION_HOUSE_BROWSE_RESULTS_ADDED")
    check("auction panel late: ADDED without its list reads only the new results", sampled .. " "
        .. S.History("Realm", 705)[1].price, "1 100")
    h.ctx.fire("GET_ITEM_INFO_RECEIVED", 705, false)
    loads = #h.loads
    h.update()
    check("auction panel late: an item that fails to load is not asked again", #h.loads, loads)
    check("auction panel late: the same item with another suffix is its own row", (function()
        h.browse = { result(700, 1000, 1, 1), result(700, 1500, 1, 2) }
        h.ctx.fire("AUCTION_HOUSE_CLOSED")
        h.open()
        h.ctx.fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
        return h.rows()
    end)(), "Item700 +21s 58c | Item700 +16s 58c")

    -- A price the scan saves re-values the gear that yields it.
    h.ctx.fire("AUCTION_HOUSE_CLOSED")
    h.queue = { 16204 }
    h.open()
    h.ctx.fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
    h.tick()
    h.unit = 2000
    h.ctx.fire("COMMODITY_SEARCH_RESULTS_UPDATED", 16204)
    local stale = h.rows()
    h.update()
    check("auction panel late: a scanned material price re-values the rows at the next redraw", stale .. " > "
        .. h.rows(), "Item700 +21s 58c | Item700 +16s 58c > Item700 +32s 27c | Item700 +27s 27c")

    -- A vendor price that arrives late.
    h.click(h.panel.tabs.vendor)
    h.browse = { result(710, 40, 2) }
    h.ctx.fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
    local none = h.rows()
    h.gear[710] = { 1, 5, 4, 100 }
    h.ctx.fire("GET_ITEM_INFO_RECEIVED", 710, true)
    h.update()
    check("auction panel late: a flip shows once the vendor price is known", none .. ">" .. h.rows(),
        ">Item710 ×1 +60c")
end

-- Find gear: one request per click, held scan, limit, failure, throttle, the player's own search.
do
    local h = loadPanel()
    local function title(b)
        b.scripts.OnEnter(b)
        return h.ctx.tip.title
    end
    local VF = h.ctx.addon.VendorFlip
    check("find gear: nothing is sent while the AH is closed", tostring(VF.Find()) .. " " .. #h.sent, "false 0")
    h.open()
    local find = h.panel.find
    h.click(find)
    check("find gear: a click sends one query for green to epic weapons and armour", table.concat(h.sent, " ") .. " "
        .. dump(h.query), "gear " .. dump({ searchString = "", sorts = {}, filters = { 8, 9, 10 },
        itemClassFilters = { { classID = 2 }, { classID = 4 } } }))
    check("find gear: the button waits with it", tostring(find.enabled) .. " " .. h.panel.summary.text,
        "false Searching...")
    h.click(find)
    check("find gear: a second click while it is unanswered sends nothing", #h.sent, 1)
    h.gear = { [700] = { 2, 60, 4 } }
    h.browse = { result(700, 1000) }
    h.ctx.fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
    check("find gear: then the button finds more", tostring(find.enabled) .. " " .. title(find) .. " " .. h.rows(),
        "true Find more Item700 +21s 58c")
    h.click(find)
    h.ctx.fire("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", {})
    h.click(find)
    check("find gear: each further click asks for one page", table.concat(h.sent, " "), "gear more more")
    h.full = true
    h.ctx.fire("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", {})
    check("find gear: all pages read, it starts over", title(find), "Find gear")
    h.click(find)
    check("find gear: with a new query", h.sent[4], "gear")
    h.full = false
    h.ctx.fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
    h.browse = { result(701, 1000) }
    h.ctx.fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
    check("find gear: the player's own search starts it over", title(find), "Find gear")
    h.click(find)
    h.ctx.fire("AUCTION_HOUSE_BROWSE_FAILURE")
    check("find gear: a failed browse frees the button", tostring(find.enabled) .. " " .. title(find) .. " "
        .. tostring(h.log("flip: find failed")), "true Find gear true")
    h.click(find)
    h.ctx.t = h.ctx.t + VF.FIND_LIMIT
    h.update()
    check("find gear: so does the time limit", tostring(find.enabled) .. " " .. tostring(h.log("flip: find timeout")),
        "true true")
    h.ready = false
    local n = #h.sent
    h.click(find)
    check("find gear: a click while the throttle is not ready is ignored and says so", (#h.sent - n) .. " "
        .. h.panel.summary.text .. " " .. tostring(h.log("flip: find not ready")),
        "0 The Auction House is busy: click again true")
    h.ctx.t = h.ctx.t + 3
    h.update()
    check("find gear: the notice goes away", h.panel.summary.text, "Reading 1 items...")
    h.ready = true
    h.ctx.env.C_AuctionHouse.SendBrowseQuery = function() error("boom") end
    check("find gear: a raising client is logged, not raised", dump({ pcall(VF.Find) }) .. " "
        .. tostring(h.log("flip: find error")) .. " " .. tostring(find.enabled), dump({ true, false }) .. " true true")
end

-- Find gear follows the AH window's search controls. win.text, low, high, ticked, classes and implicit are what the
-- window's own methods return.
local function filterWindow(win)
    local list = { GetCategoryFilterData = function() return win.classes, win.implicit end }
    return { name = "AuctionHouseFrame", SearchBar = {
        SearchBox = { GetSearchString = function() return win.text end },
        GetLevelFilterRange = function() return win.low, win.high end,
        FilterButton = { CalculateFiltersArray = function() return win.ticked end },
    }, GetCategoriesList = function() return list end }
end

local FILTERS = { AuctionHouseFilter = { UncollectedOnly = 1, UsableOnly = 2, PoorQuality = 6, CommonQuality = 7,
    UncommonQuality = 8, RareQuality = 9, EpicQuality = 10, LegendaryQuality = 11, LegendaryCraftedItemOnly = 13 } }

do
    local cloth = { { classID = 4, subClassID = 1, inventoryType = 5 }, { classID = 4, subClassID = 1 } }
    local win = { text = "robe", low = 20, high = 30, ticked = { 9 }, classes = cloth }
    local h = loadPanel({ env = { AuctionHouseFrame = filterWindow(win), Enum = FILTERS } })
    local tip = h.ctx.tip
    h.open()
    local find = h.panel.find
    local owned = false
    tip.IsOwned = function(_, w) return owned and w == find end
    local function updated(...)
        h.browse = { ... }
        h.ctx.fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
    end
    local function title()
        find.scripts.OnEnter(find)
        return tip.title
    end
    h.click(find)
    check("find filters: the window's text, levels, quality and category are sent", dump(h.query),
        dump({ searchString = "robe", minLevel = 20, maxLevel = 30, sorts = {}, filters = { 9 },
            itemClassFilters = cloth }))
    check("find filters: the client's own category tables are not handed on", tostring(h.query.itemClassFilters
        ~= cloth and h.query.itemClassFilters[1] ~= cloth[1]), "true")
    check("find filters: the log names each part and its source", h.log("flip: find gear text=robe (box) "
        .. "level=20-30 (bar) filters=9 (button) classes=4.1.-,4.1.5 (list)"), true)
    updated(result(700, 1000))
    win.classes = { cloth[2], cloth[1] }
    h.click(find)
    h.ctx.fire("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", {})
    check("find filters: unchanged, though in another order, a click asks for more", table.concat(h.sent, " "),
        "gear more")

    win.text = "vest"
    updated(result(700, 1000))
    win.text = "robe"
    check("find filters: the player's own search with other filters ends Find more, though its list looks the same",
        title(), "Find gear")
    h.click(find)
    updated(result(700, 1000))

    -- Each control starts Find over; the tooltip under the mouse follows by itself.
    for _, change in ipairs({ { "text", "vest" }, { "low", 21 }, { "high", 31 }, { "ticked", { 9, 10 } },
        { "classes", { { classID = 2 } } }, { "implicit", 13 } }) do
        local before = title()
        owned = true
        win[change[1]] = change[2]
        h.update()
        local after = tip.title
        owned = false
        local n = #h.sent
        h.click(find)
        check("find filters: a change of " .. change[1] .. " starts over at page one", before .. " > " .. after .. " "
            .. h.sent[n + 1], "Find more > Find gear gear")
        updated(result(700, 1000))
    end
    check("find filters: the category's implicit filter is sent too", table.concat(h.query.filters, ","), "9,10,13")

    local function sentFilters(ticked)
        win.ticked, win.implicit = ticked, nil
        h.click(find)
        updated(result(700, 1000))
        return table.concat(h.query.filters, ",")
    end
    check("find filters: qualities that cannot be disenchanted are dropped, other filters kept",
        sentFilters({ 13, 11, 8, 7, 6, 2 }), "2,8,13")
    check("find filters: no quality ticked asks for all three", sentFilters({ 2 }), "2,8,9,10")
    win.classes = { { classID = 7 }, { classID = 4, subClassID = 2 }, { classID = 2 } }
    h.click(find)
    check("find filters: of a mixed category only weapons and armour are sent", dump(h.query.itemClassFilters),
        dump({ { classID = 4, subClassID = 2 }, { classID = 2 } }))
    updated(result(700, 1000))

    -- Filters without gear that can be disenchanted.
    local NOTHING = "Your filters leave out gear that can be disenchanted"
    local n = #h.sent
    win.ticked = { 7, 2 }
    h.click(find)
    check("find filters: only other qualities ticked sends nothing and says so", (#h.sent - n) .. " "
        .. h.panel.summary.text .. " " .. tostring(find.enabled) .. " " .. tostring(h.log("flip: find nothing text=")),
        "0 " .. NOTHING .. " true true")
    title()
    check("find filters: so does the icon's tooltip", tip.lines[1].text, NOTHING)
    win.ticked = {}
    h.update()
    check("find filters: the notice goes once the filters change", h.panel.summary.text ~= NOTHING, true)
    win.classes = { { classID = 7 } }
    h.click(find)
    check("find filters: a category without gear sends nothing either", (#h.sent - n) .. " " .. h.panel.summary.text,
        "0 " .. NOTHING)
    win.classes = nil
    h.click(find)
    check("find filters: no category asks for all weapons and armour", dump(h.query.itemClassFilters),
        dump({ { classID = 2 }, { classID = 4 } }))
end

-- The window's controls missing or raising: the global filters, the frame's list, then the defaults.
do
    local function raise() error("boom") end
    local h = loadPanel({ env = { Enum = FILTERS, g_auctionHouseFilters = { minLevel = 10, maxLevel = 0,
        filters = { [7] = true, [9] = true, [10] = false } }, AuctionHouseFrame = { name = "AuctionHouseFrame",
        GetCategoriesList = raise, CategoriesList = { GetCategoryFilterData = function()
            return { { classID = 2, subClassID = 7 } }
        end } } } })
    h.open()
    h.click(h.panel.find)
    check("find filters: the global filters and the frame's list stand in", dump(h.query),
        dump({ searchString = "", minLevel = 10, sorts = {}, filters = { 9 },
            itemClassFilters = { { classID = 2, subClassID = 7 } } }))
    check("find filters: and the log says so", h.log("text= (default) level=10-0 (global) filters=9 (global) "
        .. "classes=2.7.- (list)"), true)

    local bad = { GetSearchString = raise, GetLevelFilterRange = raise, CalculateFiltersArray = raise,
        GetCategoryFilterData = raise }
    bad.SearchBox, bad.FilterButton = bad, bad
    h = loadPanel({ env = { Enum = FILTERS, g_auctionHouseFilters = 5, AuctionHouseFrame = {
        name = "AuctionHouseFrame", SearchBar = bad, GetCategoriesList = function() return bad end,
        CategoriesList = bad } } })
    h.open()
    h.click(h.panel.find)
    check("find filters: with none readable it asks for all green to epic weapons and armour", dump(h.query),
        dump({ searchString = "", sorts = {}, filters = { 8, 9, 10 },
            itemClassFilters = { { classID = 2 }, { classID = 4 } } }))
    check("find filters: from the defaults, raising nothing", tostring(h.log("text= (default) level=0-0 (default) "
        .. "filters=8,9,10 (default) classes=2.-.-,4.-.- (default)")) .. " " .. tostring(h.log("flip: error")),
        "true false")
end

-- A fresh list replaces the gear listed before, even one with the same first and last result; ADDED joins it.
do
    local h = loadPanel()
    h.gear = { [700] = { 2, 60, 4 }, [701] = { 2, 60, 4 }, [702] = { 2, 60, 4 }, [703] = { 2, 60, 4 } }
    h.open()
    h.browse = { result(700, 1000), result(701, 2000), result(702, 3000) }
    h.ctx.fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
    h.browse = { result(700, 1000), result(703, 2500), result(702, 3000) }
    h.ctx.fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
    check("auction panel list: a fresh list drops the rows of the one before", h.rows(),
        "Item700 +21s 58c | Item703 +6s 58c | Item702 +1s 58c")
    h.ctx.fire("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", { result(701, 2000) })
    check("auction panel list: a further page adds to them", h.rows(),
        "Item700 +21s 58c | Item701 +11s 58c | Item703 +6s 58c | Item702 +1s 58c")
    h.browse = {}
    h.ctx.fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
    check("auction panel list: an empty one leaves none", h.rows(), "")
end

-- Find gear against the price scan: held while the browse is unanswered, never the click path.
do
    local h = loadPanel()
    h.queue = { 16203, 16204 }
    h.open()
    h.tick()
    check("find and scan: the scan has a query out", table.concat(h.sent, " "), "scan16203")
    h.tick(1)
    h.click(h.panel.find)
    h.tick(8)
    check("find and scan: held, the scan neither times out nor sends", table.concat(h.sent, " ") .. " "
        .. tostring(h.log("timeout")), "scan16203 gear false")
    h.ctx.fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
    h.tick(3)
    check("find and scan: the held time does not count", h.log("timeout"), false)
    h.tick(2)
    h.tick()
    check("find and scan: a query the browse cost its answer is sent again from the timer", table.concat(h.sent, " ")
        .. " " .. tostring(h.log("timeout 16203 held")) .. " " .. tostring(h.log("path click")),
        "scan16203 gear scan16203 true false")
    h.unit = 5
    h.click(h.panel.find)
    h.ctx.fire("COMMODITY_SEARCH_RESULTS_UPDATED", 16203)
    h.tick()
    check("find and scan: a scan result during the hold is saved, the next query waits",
        h.ctx.addon.AuctionPrices.Price(16203).price .. " " .. #h.sent, "5 4")
    h.tick(10)
    check("find and scan: an unanswered browse frees the scan at its limit", h.sent[5], "scan16204")
    h.tick(5)
    local b = h.named("TandemAuctionScanButton")
    check("find and scan: a query no browse overlapped still ends the timer path", tostring(h.log("path click")) .. " "
        .. tostring(b.shown) .. " " .. b.count.text, "true true 1")
    h.update()
    h.click(h.panel.find)
    local n = #h.sent
    h.click(b)
    check("find and scan: Scan next sends nothing while held", #h.sent - n, 0)
    h.ctx.fire("AUCTION_HOUSE_CLOSED")
    h.open()
    h.tick()
    check("find and scan: closing the AH ends the hold", #h.sent - n, 1)
end

-- UPDATED fired twice for one search, or in place of ADDED, does not start Find over; another list does.
do
    local h = loadPanel()
    h.open()
    local find = h.panel.find
    local function title()
        find.scripts.OnEnter(find)
        return tostring(find.enabled) .. " " .. h.ctx.tip.title
    end
    local function updated(...)
        h.browse = { ... }
        h.ctx.fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
    end
    h.click(find)
    updated(result(700, 100), result(701, 100))
    updated(result(700, 100), result(701, 100))
    check("find updated: a second UPDATED for the same search keeps Find more", title(), "true Find more")
    h.click(find)
    updated(result(700, 100), result(701, 100))
    check("find updated: the same list again does not answer a further page", title(), "false Find more")
    updated(result(700, 100), result(701, 100), result(702, 100))
    check("find updated: a grown one does", title() .. " " .. #h.ctx.addon.Store.History("Realm", 702),
        "true Find more 1")
    h.click(find)
    h.browse[4] = result(703, 100)
    h.ctx.fire("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", { h.browse[4] })
    updated(unpack(h.browse))
    h.ctx.fire("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", { h.browse[4] })
    updated(unpack(h.browse))
    check("find updated: UPDATED and ADDED for one page, in either order, keep it too",
        title() .. " " .. table.concat(h.sent, " "),
        "true Find more gear more more")
    h.click(find)
    updated(result(700, 100), result(709, 100), result(702, 100), result(704, 100), result(705, 100))
    check("find updated: another list, though longer, is the player's", title(), "true Find gear")
    h.ctx.fire("AUCTION_HOUSE_CLOSED")
    h.open()
    h.click(find)
    updated()
    updated()
    check("find updated: an empty answer, fired twice, stays an answer", h.panel.summary.text,
        "None of the 0 items seen pays off")
end

-- The AH frame appears only after AUCTION_HOUSE_SHOW: a frame later, with the scan's icon, or with the next list.
do
    local after = {}
    local function late(env)
        after = {}
        local h = loadPanel({ env = env })
        h.frame = h.ctx.env.AuctionHouseFrame
        h.ctx.env.AuctionHouseFrame = nil
        h.queue = { 16203, 16204 }
        h.open()
        h.ctx.env.AuctionHouseFrame = h.frame
        return h
    end
    local h = late()
    h.tick()
    h.tick(5)
    h.panel = h.named("TandemVendorFlip")
    check("late AH frame: the scan's timer dying brings the panel up with Scan next on it", tostring(h.panel.shown)
        .. " " .. tostring(h.named("TandemAuctionScanButton").parent == h.panel) .. " "
        .. tostring(h.named("TandemAuctionScanButton").shown), "true true true")
    h.click(h.panel.find)
    h.ctx.t = h.ctx.t + 10
    h.update()
    check("late AH frame: that panel updates itself", h.log("flip: find timeout"), true)

    h = late({ C_Timer = { NewTicker = function() end,
        After = function(delay, fn) after[#after + 1] = { delay, fn } end } })
    local retries = 0
    for _, a in ipairs(after) do
        if a[1] == 0 then
            retries = retries + 1
            a[2]()
        end
    end
    h.panel = h.named("TandemVendorFlip")
    check("late AH frame: it is looked for again one frame later", tostring(retries > 0) .. " "
        .. tostring(h.panel and h.panel.shown), "true true")
    local buttons = 0
    for _, w in ipairs(h.ctx.ui.widgets) do
        buttons = buttons + (w.name == "TandemAuctionScanButton" and 1 or 0)
    end
    check("late AH frame: with the ticker refused Scan next comes with it, once", buttons .. " "
        .. tostring(h.named("TandemAuctionScanButton").shown), "1 true")
    h.ctx.fire("AUCTION_HOUSE_CLOSED")
    for _, a in ipairs(after) do
        if a[1] == 0 then a[2]() end
    end
    check("late AH frame: a retry after the close shows nothing", h.panel.shown, false)
end

-- Values are kept between browse events, info that never arrives is given up, item keys and history samples.
do
    local h = loadPanel()
    h.gear = { [700] = { 2, 60, 4 }, [701] = { 2, 60, 4 } }
    h.open()
    local D, AP = h.ctx.addon.Disenchant, h.ctx.addon.AuctionPrices
    local valued, trusted, Value, Trusted = 0, 0, D.Value, AP.Trusted
    D.Value = function(...) valued = valued + 1; return Value(...) end
    AP.Trusted = function(...) trusted = trusted + 1; return Trusted(...) end
    h.browse = { result(700, 1000), result(701, 1000) }
    h.ctx.fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
    check("auction panel values: each material's price is read once for all gear", valued .. " " .. trusted, "2 3")
    h.browse[3] = result(702, 5)
    h.ctx.fire("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", { h.browse[3] })
    check("auction panel values: a further page values only its own gear", valued .. " " .. trusted, "3 3")
    h.browse = { result(700, 1000), result(701, 1000), result(16204, 10, 9) }
    h.now = h.now + 3600
    h.ctx.fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
    check("auction panel values: a browsed material re-values the gear that yields it, reading only its price",
        valued - 3 .. " " .. trusted - 3, "3 1")
end

do
    local h = loadPanel()
    local VF = h.ctx.addon.VendorFlip
    h.open()
    h.browse = { result(700, 1000) }
    h.ctx.fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
    local loads = #h.loads
    h.update(VF.RETRY)
    check("auction panel retry: info that did not arrive is asked for again", #h.loads - loads .. " "
        .. h.panel.summary.text, "1 Reading 1 items...")
    for _ = 1, 20 do h.update(VF.RETRY) end
    check("auction panel retry: a few times, then it is given up", #h.loads - loads .. " " .. h.panel.summary.text,
        VF.RETRIES .. " None of the 1 items seen pays off")
    h.gear[700] = { 2, 60, 4 }
    h.ctx.fire("GET_ITEM_INFO_RECEIVED", 700, true)
    h.update()
    check("auction panel retry: info that arrives after all still counts", h.rows(), "Item700 +21s 58c")
    h.ctx.fire("AUCTION_HOUSE_CLOSED")
    h.gear = {}
    h.open()
    h.ctx.fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
    h.gear[700] = { 2, 60, 4 }
    h.update(VF.RETRY)
    check("auction panel retry: info that came without its event is found", h.rows(), "Item700 +21s 58c")
end

do
    local names = {}
    local h = loadPanel({ ah = { GetItemKeyInfo = function(key)
        return names[key.itemSuffix] and { itemName = names[key.itemSuffix] }
    end } })
    h.gear = { [700] = { 2, 60, 4 } }
    h.open()
    check("auction panel keys: the item key event registers", h.ctx.frame.registered.ITEM_KEY_ITEM_INFO_RECEIVED, true)
    h.browse = { result(700, 1500, 2, 1), result(700, 1000, 3, 2), result(700, 1200, 4, 3) }
    h.ctx.fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
    local sample = h.ctx.addon.Store.History("Realm", 700)
    check("history: the keys of one item make one sample, the lowest price and all listings",
        #sample .. " " .. sample[1].price .. " " .. sample[1].count, "1 1000 9")
    names[2] = "Cloak of the Owl"
    h.ctx.fire("ITEM_KEY_ITEM_INFO_RECEIVED", 700)
    local before = h.panel.rows[1].label.text
    h.update()
    check("auction panel keys: a suffix name that arrives late shows at the next redraw", before .. " > "
        .. h.panel.rows[1].label.text, "Item700 > Cloak of the Owl")
    h.ctx.fire("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", { result(700, 2000, 5, 4) })
    sample = h.ctx.addon.Store.History("Realm", 700)
    check("history: a dearer key on a further page keeps the list's lowest price", #sample .. " " .. sample[1].price
        .. " " .. sample[1].count, "1 1000 14")
end

-- Clients missing parts: no Enum, throttle, further pages, browse query or browse events; nothing raises.
do
    local h = loadPanel({ env = { Enum = false }, ah = { IsThrottledMessageSystemReady = false,
        RequestMoreBrowseResults = false, HasFullBrowseResults = false } })
    h.open()
    h.click(h.panel.find)
    check("auction panel degraded: no filter names send none", #h.query.filters, 0)
    h.ctx.fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
    h.click(h.panel.find)
    check("auction panel degraded: without further pages each click is a new query", table.concat(h.sent, " "),
        "gear gear")

    h = loadPanel({ ah = { SendBrowseQuery = false, GetBrowseResults = false } })
    h.open()
    h.ctx.fire("AUCTION_HOUSE_BROWSE_RESULTS_ADDED")
    h.panel.find.scripts.OnEnter(h.panel.find)
    check("auction panel degraded: without a browse query Find is greyed out and the list says to search",
        tostring(h.panel.find.enabled) .. " " .. h.panel.summary.text .. " " .. h.ctx.tip.lines[1].text .. " "
        .. tostring(h.log("error")),
        "false Search the Auction House for weapons and armour Not offered by this Auction House false")

    -- The AH frame may appear after the open event.
    h = loadPanel()
    local frame = h.ctx.env.AuctionHouseFrame
    h.ctx.env.AuctionHouseFrame = nil
    h.open()
    h.ctx.env.AuctionHouseFrame = frame
    h.ctx.fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
    h.panel = h.named("TandemVendorFlip")
    check("auction panel degraded: a late AH frame still gets the panel", h.panel and h.panel.shown, true)
end

-- The legacy list feeds the disenchant tab too; the probe icon sits in the header beside the others.
do
    local rows = { { 700, "Cloak of the Owl", 1, 1000 }, { 700, "Cloak of the Owl", 1, 900 }, { 700, "Cloak", 1, 0 } }
    local h = loadPanel({ env = { C_AuctionHouse = false, AuctionHouseFrame = false,
        AuctionFrame = { name = "AuctionFrame" }, QueryAuctionItems = function() end,
        GetNumAuctionItems = function() return #rows end,
        GetAuctionItemInfo = function(_, i)
            local r = rows[i]
            local out = { r[2], "icon", r[3] }
            out[10], out[17] = r[4], r[1]
            return unpack(out, 1, 17)
        end } })
    h.gear = { [700] = { 2, 60, 4 } }
    h.ctx.run("debug on")
    h.open()
    h.ctx.fire("AUCTION_ITEM_LIST_UPDATE")
    check("auction panel legacy: gear in the list is valued at its lowest buyout", h.rows(),
        "Cloak of the Owl +22s 58c")
    rows = { { 700, "Vest", 1, 1000 } }
    h.ctx.fire("AUCTION_ITEM_LIST_UPDATE")
    check("auction panel legacy: another list replaces it", h.rows(), "Vest +21s 58c")
    local probe
    for _, w in ipairs(h.ctx.ui.widgets) do
        if w.label == "Tandem probe" then probe = w end
    end
    check("auction panel: the probe icon is in the header, third from the right", tostring(probe.parent == h.panel)
        .. " " .. probe.points[1][1] .. " " .. probe.points[1][4], "true TOPRIGHT -70")
end

-- The price scan's own legacy lists leave the disenchant rows alone; every list the player asks for replaces them.
for _, hook in ipairs({ true, false }) do
    local rows, queries, ready = {}, 0, true
    local env = { C_AuctionHouse = false, AuctionHouseFrame = false, AuctionFrame = { name = "AuctionFrame" },
        QueryAuctionItems = function() queries = queries + 1 end,
        CanSendAuctionQuery = function() return ready, false end,
        GetNumAuctionItems = function() return #rows end,
        GetAuctionItemInfo = function(_, i)
            local r = rows[i]
            local out = { r[2], "icon", 1 }
            out[10], out[17] = r[3], r[1]
            return unpack(out, 1, 17)
        end }
    env.hooksecurefunc = false
    if hook then
        env.hooksecurefunc = function(name, fn)
            local original = env[name]
            env[name] = function(...)
                original(...)
                fn(...)
            end
        end
    end
    local h = loadPanel({ env = env })
    local name = hook and "auction panel legacy scan: " or "auction panel legacy scan, no hook: "
    -- The names alone: the scan changes the profits.
    local function names()
        local out = {}
        for _, r in ipairs(h.panel.rows) do
            if r.shown then out[#out + 1] = r.label.text end
        end
        return table.concat(out, " ")
    end
    local function list(...)
        rows = { ... }
        h.ctx.fire("AUCTION_ITEM_LIST_UPDATE")
        return names()
    end
    env = h.ctx.env
    h.gear = { [700] = { 2, 60, 4 }, [701] = { 2, 60, 4 } }
    h.queue = { 16204, 16203, 14344, 701 }
    local KEPT = "Cloak"
    h.open()
    list({ 700, "Cloak", 1000 })
    h.tick()
    list({ 16204, "Dust", 1000 })
    h.update()
    check(name .. "a scanned material's list keeps the gear", queries .. " " .. names(), "1 " .. KEPT)
    if hook then
        check(name .. "so does the same list fired again", list({ 16204, "Dust", 1000 }), KEPT)
        h.tick()
        check(name .. "even after the next query went out", list({ 16204, "Dust", 1000 }), KEPT)
        check(name .. "and that query's empty answer, fired twice", list() .. " / " .. list(), KEPT .. " / " .. KEPT)
        h.tick()
        h.tick(5)
        check(name .. "and an answer after its timeout", tostring(h.log("timeout 14344")) .. " "
            .. list({ 14344, "Shard", 20000 }), "true " .. KEPT)
        env.QueryAuctionItems("Dust")
        check(name .. "the player's own search for the same item replaces it", list({ 14344, "Shard", 20000 }), "")
        list({ 700, "Cloak", 1000 })
        env.QueryAuctionItems("Nothing")
        check(name .. "and so does the player's empty one", list(), "")
    else
        h.tick()
        list()
        check(name .. "so does an empty answer", names(), KEPT)
        check(name .. "a later list does not count as the scan's", list({ 16203, "Essence", 4000 }), "")
    end
    ready = false
    list({ 700, "Cloak", 1000 })
    check(name .. "a list of other items is the player's", list({ 701, "Vest", 2000 }), "Vest")
    check(name .. "nothing raised", h.log("error"), false)
end

-- A click on a disenchant row opens the item in the AH window and buys nothing.
do
    local BUSY, RELOAD = "The Auction House is busy: click again", "Type /reload before you buy"
    -- h.opened holds the results handed to SelectBrowseResult, h.page the item buy page, h.bought the purchases.
    local function loadOpen(select, ah)
        local opened, page, bought = {}, { shown = false }, {}
        function page.IsShown() return page.shown end
        local function buys() bought[#bought + 1] = true end
        ah = ah or {}
        ah.GetItemKeyInfo = ah.GetItemKeyInfo or function() return { itemName = "Suffixed" } end
        ah.PlaceBid, ah.StartCommoditiesPurchase, ah.ConfirmCommoditiesPurchase = buys, buys, buys
        local h = loadPanel({ ah = ah, env = { PlaceAuctionBid = buys, AuctionHouseFrame = {
            name = "AuctionHouseFrame", ItemBuyFrame = page,
            SelectBrowseResult = select or function(_, r)
                opened[#opened + 1] = r
                page.shown = true
            end } } })
        h.opened, h.page, h.bought = opened, page, bought
        h.gear = { [700] = { 2, 60, 4 }, [701] = { 2, 60, 4 } }
        h.open()
        function h.updated(...)
            h.browse = { ... }
            h.ctx.fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
        end
        h.updated(result(700, 1000), result(701, 2000))
        h.kept = h.rows()
        return h
    end

    local h = loadOpen()
    local row, key = h.panel.rows[2], h.browse[2].itemKey
    row.scripts.OnEnter(row)
    check("open row: the tooltip ends with what a click does", h.ctx.tip.lines[#h.ctx.tip.lines].text,
        "Click to open it in the Auction House")
    h.click(row)
    check("open row: SelectBrowseResult gets the row's own item key and price", #h.opened .. " "
        .. tostring(h.opened[1].itemKey == key) .. " " .. h.opened[1].minPrice, "1 true 2000")
    check("open row: it buys and searches nothing and keeps the list", #h.bought .. " " .. #h.sent .. " "
        .. tostring(h.rows() == h.kept) .. " " .. tostring(h.log("flip: open 701 direct shown=true")),
        "0 0 true true")

    -- The scan's hold lasts as long as the buy page, and not into the next visit.
    h.ctx.fire("AUCTION_HOUSE_CLOSED")
    h.page.shown = false
    h.queue = { 16203, 16204 }
    h.open()
    h.updated(result(700, 1000), result(701, 2000))
    h.click(h.panel.rows[1])
    for _ = 1, 30 do
        h.tick(1)
        h.update()
    end
    check("open row: the scan waits while the buy page shows", #h.sent, 0)
    h.click(h.panel.find)
    h.page.shown = false
    h.update()
    h.tick()
    check("open row: the page hiding does not end the hold Find needs", table.concat(h.sent, " "), "gear")
    h.updated(result(700, 1000), result(701, 2000))
    h.tick()
    check("open row: then the scan goes on", table.concat(h.sent, " "), "gear scan16203")
    h.ctx.fire("COMMODITY_SEARCH_RESULTS_UPDATED", 16203)
    h.click(h.panel.rows[1])
    h.update()
    h.page.shown = false
    h.update()
    h.tick()
    check("open row: the page hiding ends its own hold", h.sent[3], "scan16204")
    h.click(h.panel.rows[1])
    h.ctx.fire("AUCTION_HOUSE_CLOSED")
    h.queue = { 16203 }
    h.open()
    h.tick()
    check("open row: closing the AH ends it too", h.sent[4], "scan16203")

    -- A page that never shows holds the scan only briefly.
    h = loadOpen(function() end)
    h.ctx.fire("AUCTION_HOUSE_CLOSED")
    h.queue = { 16203 }
    h.open()
    h.updated(result(700, 1000))
    h.click(h.panel.rows[1])
    h.tick(2)
    h.update()
    local early = #h.sent
    h.tick(2)
    check("open row: without a page the hold runs out", early .. " " .. #h.sent .. " "
        .. tostring(h.log("open 700 direct shown=false")), "0 1 true")

    -- An item key the client has not loaded.
    local info
    h = loadOpen(nil, { GetItemKeyInfo = function() return info end })
    h.click(h.panel.rows[1])
    check("open row: an unloaded key opens nothing and says so", #h.opened .. " " .. #h.sent .. " "
        .. h.panel.summary.text .. " " .. tostring(h.log("open 700 loading shown=false")),
        "0 0 Loading: click again true")
    info = { itemName = "Suffixed" }
    h.click(h.panel.rows[1])
    check("open row: the next click opens it", #h.opened .. " " .. h.panel.summary.text, "1 2 pay off, best +21s 58c")

    -- A raising client, or one without the method, searches for the name.
    for name, select in pairs({ raising = function() error("boom") end, missing = false }) do
        h = loadOpen(select)
        h.ctx.env.AuctionHouseFrame.SelectBrowseResult = select or nil
        local ok = pcall(h.click, h.panel.rows[1])
        check("open row, " .. name .. ": a search for the name alone, nothing raised", tostring(ok) .. " "
            .. table.concat(h.sent, " ") .. " " .. dump(h.query) .. " " .. tostring(h.log("open 700 search")),
            "true gear " .. dump({ searchString = "Item700", sorts = {}, filters = {} }) .. " true")
        h.updated(result(700, 900))
        check("open row, " .. name .. ": its answer keeps the list", h.rows() .. " " .. #h.bought, h.kept .. " 0")
        h.updated(result(701, 2000))
        check("open row, " .. name .. ": the next list replaces it", h.rows(), "Suffixed +11s 58c")
        h.click(h.panel.rows[1])
        h.ctx.t = h.ctx.t + h.ctx.addon.VendorFlip.FIND_LIMIT
        h.update()
        h.updated(result(700, 1000))
        check("open row, " .. name .. ": a list after the time limit is the player's", h.rows(), "Suffixed +21s 58c")
        h.ctx.env.C_AuctionHouse.SendBrowseQuery = function() error("boom") end
        ok = pcall(h.click, h.panel.rows[1])
        check("open row, " .. name .. ": a raising search is logged, not raised", tostring(ok) .. " "
            .. tostring(h.log("flip: search error")) .. " " .. tostring(h.panel.find.enabled), "true true true")
    end

    -- The client fires one list several times, seconds apart.
    h = loadOpen(function() error("boom") end)
    h.ctx.fire("AUCTION_HOUSE_CLOSED")
    h.queue = { 16203 }
    h.open()
    local before = { result(700, 1000), result(701, 2000) }
    h.click(h.panel.find)
    h.updated(unpack(before))
    h.click(h.panel.rows[1])
    h.updated(unpack(before))
    h.tick(3)
    check("open row repeats: Find's list again is not the answer, the scan still waits", table.concat(h.sent, " ")
        .. " " .. h.panel.summary.text .. " " .. tostring(h.rows() == h.kept), "gear gear Searching... true")
    h.updated(result(700, 900))
    check("open row repeats: the real answer keeps the rows and ends the wait", h.rows() .. " "
        .. tostring(h.panel.find.enabled), h.kept .. " true")
    h.updated(result(700, 900))
    h.ctx.fire("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", { result(701, 100, 1, 5) })
    h.updated(result(700, 900))
    check("open row repeats: the answer again, a page of it between, keeps them too", h.rows(), h.kept)
    h.tick()
    check("open row repeats: then the scan goes on", h.sent[3], "scan16203")
    h.click(h.panel.rows[1])
    local waits = h.panel.summary.text
    h.updated(unpack(before))
    waits = waits .. " " .. h.panel.summary.text
    h.updated(result(700, 900))
    check("open row repeats: the same row clicked again is answered by the same list", waits .. " "
        .. tostring(h.panel.find.enabled) .. " " .. tostring(h.rows() == h.kept), "Searching... Searching... true true")
    h.click(h.panel.rows[2])
    h.updated(result(700, 900))
    waits = h.panel.summary.text
    h.updated(unpack(before))
    waits = waits .. " " .. h.panel.summary.text
    h.updated(result(701, 1900))
    check("open row repeats: another row's search is not answered by the first one's list, nor the rows changed", waits
        .. " " .. h.query.searchString .. " " .. tostring(h.panel.find.enabled) .. " " .. tostring(h.rows() == h.kept),
        "Searching... Searching... Item701 true true")
    h.updated(result(700, 1000), result(701, 1000))
    h.updated(result(701, 2000))
    check("open row repeats: the player's own search then replaces the rows", h.rows(), "Suffixed +11s 58c")
    h.updated(result(700, 900))
    check("open row repeats: the mark is gone with it", h.rows(), "Suffixed +22s 58c")
    h.click(h.panel.rows[1])
    h.updated()
    h.updated()
    check("open row repeats: an empty answer, fired twice, keeps them", h.rows(), "Suffixed +22s 58c")
    h.click(h.panel.find)
    h.updated()
    check("open row repeats: nor is the search's list, fired again, Find's answer", h.rows() .. " "
        .. h.panel.summary.text, "Suffixed +22s 58c Searching...")
    h.ctx.t = h.ctx.t + h.ctx.addon.VendorFlip.FIND_LIMIT
    h.update()
    check("open row repeats: that wait ends at the time limit", tostring(h.panel.find.enabled) .. " " .. h.rows(),
        "true Suffixed +22s 58c")

    h = loadOpen(function() error("boom") end)
    h.ctx.fire("AUCTION_HOUSE_CLOSED")
    h.queue = { 16203 }
    h.open()
    h.updated(unpack(before))
    h.click(h.panel.rows[1])
    h.updated(result(700, 900))
    h.click(h.panel.find)
    h.updated(result(700, 900))
    h.ctx.fire("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", { result(701, 100, 1, 5) })
    h.tick(3)
    check("open row repeats: Find waits on through the search's list, rows and scan as they were",
        table.concat(h.sent, " ") .. " " .. h.panel.summary.text .. " " .. tostring(h.rows() == h.kept),
        "gear gear Searching... true")
    h.updated(result(701, 1000), result(700, 1500))
    h.panel.find.scripts.OnEnter(h.panel.find)
    check("open row repeats: the real page one answers it", h.ctx.tip.title .. " " .. h.rows(),
        "Find more Suffixed +21s 58c | Suffixed +16s 58c")
    h.click(h.panel.find)
    check("open row repeats: and the next click asks for page two", table.concat(h.sent, " "), "gear gear more")

    -- One browse request at a time.
    h = loadOpen(function() error("boom") end)
    local VF, find = h.ctx.addon.VendorFlip, h.panel.find
    local rows = h.panel.rows
    h.click(find)
    h.click(rows[1])
    check("one request: a name search waits for Find", table.concat(h.sent, " ") .. " " .. h.panel.summary.text,
        "gear " .. BUSY)
    h.updated(result(700, 1000), result(701, 2000))
    find.scripts.OnEnter(find)
    local title = h.ctx.tip.title
    h.click(rows[1])
    h.click(rows[2])
    check("one request: and for another name search", title .. " " .. #h.sent .. " " .. h.panel.summary.text,
        "Find more 2 " .. BUSY)
    check("one request: Find waits for it too", tostring(VF.Find()) .. " " .. #h.sent .. " " .. h.panel.summary.text,
        "false 2 " .. BUSY)
    h.ctx.fire("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", { result(701, 100, 1, 5) })
    h.updated(result(700, 900))
    h.ctx.fire("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", { result(701, 100, 1, 6) })
    check("one request: further pages around the search leave the list", h.rows(), h.kept)
    h.click(find)
    h.ctx.fire("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", { result(701, 100, 1, 7) })
    check("one request: Find then asks for page one, a page before its answer ignored", table.concat(h.sent, " ")
        .. " " .. dump(h.query.itemClassFilters) .. " " .. tostring(h.rows() == h.kept),
        "gear gear gear " .. dump({ { classID = 2 }, { classID = 4 } }) .. " true")
    h.updated(result(700, 1000))
    h.ctx.fire("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", { result(701, 2000) })
    check("one request: after its answer pages join again", h.rows(), h.kept)
    h.ready = false
    h.click(rows[1])
    check("one request: nor is one sent while the throttle is not ready", #h.sent .. " " .. h.panel.summary.text,
        "3 " .. BUSY)

    -- The client blocks an action for Tandem.
    h = loadOpen()
    h.ctx.fire("ADDON_ACTION_BLOCKED", "Tandem", "Early()")
    h.click(h.panel.rows[1])
    check("blocked open: one before any open changes nothing", #h.opened, 1)
    h.ctx.fire("ADDON_ACTION_FORBIDDEN", "Other", "PlaceBid()")
    h.click(h.panel.rows[1])
    check("blocked open: nor does another addon's", #h.opened, 2)
    h.ctx.fire("AUCTION_HOUSE_CLOSED")
    h.ctx.fire("ADDON_ACTION_BLOCKED", "Tandem", "Closed()")
    h.page.shown = false
    h.open()
    h.updated(result(700, 1000), result(701, 2000))
    h.click(h.panel.rows[1])
    check("blocked open: nor one while the AH is closed", #h.opened, 3)
    h.ctx.fire("ADDON_ACTION_FORBIDDEN", "Tandem", "PlaceBid()")
    check("blocked open: one after an open says to reload and is logged", h.panel.summary.text .. " "
        .. tostring(h.log("flip: blocked PlaceBid()")), RELOAD .. " true")
    h.click(h.panel.rows[1])
    h.updated(result(700, 900))
    check("blocked open: from then on a click searches", #h.opened .. " " .. table.concat(h.sent, " ") .. " "
        .. tostring(h.rows() == h.kept) .. " " .. h.panel.summary.text, "3 gear true " .. RELOAD)
    h.ctx.fire("AUCTION_HOUSE_CLOSED")
    h.open()
    h.updated(result(700, 1000))
    h.click(h.panel.rows[1])
    check("blocked open: at the next visit too", #h.opened .. " " .. #h.sent, "3 2")
end

-- On the legacy list a click on a disenchant row searches for the name.
do
    local list, asked, bids, ready = { { 700, "Cloak of the Owl", 1000 } }, {}, 0, true
    local h = loadPanel({ env = { C_AuctionHouse = false, AuctionHouseFrame = false,
        AuctionFrame = { name = "AuctionFrame" }, CanSendAuctionQuery = function() return ready end,
        PlaceAuctionBid = function() bids = bids + 1 end,
        QueryAuctionItems = function(...) asked[#asked + 1] = { n = select("#", ...), ... } end,
        GetNumAuctionItems = function() return #list end,
        GetAuctionItemInfo = function(_, i)
            local out = { list[i][2], "icon", 1 }
            out[10], out[17] = list[i][3], list[i][1]
            return unpack(out, 1, 17)
        end } })
    h.gear = { [700] = { 2, 60, 4, 5000 }, [701] = { 2, 60, 4 } }
    h.open()
    h.ctx.fire("AUCTION_ITEM_LIST_UPDATE")
    local kept = h.rows()
    h.click(h.panel.rows[1])
    check("open row legacy: an exact search for the row's name, no bid", #asked .. " " .. asked[1][1] .. " "
        .. tostring(asked[1][8]) .. " " .. bids, "1 Cloak of the Owl true 0")
    list = { { 700, "Cloak of the Owl", 900 } }
    h.ctx.fire("AUCTION_ITEM_LIST_UPDATE")
    check("open row legacy: its answer keeps the list", h.rows(), kept)
    h.ctx.fire("AUCTION_ITEM_LIST_UPDATE")
    check("open row legacy: so does the same answer again", h.rows(), kept)
    h.click(h.panel.rows[1])
    h.ctx.fire("AUCTION_ITEM_LIST_UPDATE")
    check("open row legacy: the same row clicked again is answered by the same list", #asked .. " "
        .. h.panel.summary.text .. " " .. h.rows(), "2 1 pay off, best +21s 58c " .. kept)
    list = { { 701, "Vest", 1000 } }
    h.ctx.fire("AUCTION_ITEM_LIST_UPDATE")
    check("open row legacy: the next list replaces it", h.rows(), "Vest +21s 58c")
    h.click(h.panel.rows[1])
    h.ctx.fire("AUCTION_ITEM_LIST_UPDATE")
    check("open row legacy: the list from before the search is not the answer", h.panel.summary.text, "Searching...")
    local held = 0
    local AP = h.ctx.addon.AuctionPrices
    local release = AP.Release
    AP.Release = function() held = held + 1; release() end
    h.ctx.fire("AUCTION_ITEM_LIST_UPDATE")
    local early = held
    list = { { 701, "Vest", 900 } }
    h.ctx.fire("AUCTION_ITEM_LIST_UPDATE")
    check("open row legacy: the hold ends with the real answer, which keeps the list", early .. " "
        .. tostring(held > 0) .. " " .. h.rows(), "0 true Vest +21s 58c")
    ready = false
    h.click(h.panel.rows[1])
    check("open row legacy: too early, it says so", #asked .. " " .. h.panel.summary.text,
        "3 The Auction House is busy: click again")
end

-- On the legacy list, a second row's search and a late repeat of the first one's list.
do
    local before = { { 700, "Cloak of the Owl", 1000 }, { 700, "Cloak of the Bear", 1500 } }
    local list, asked = before, {}
    local h = loadPanel({ env = { C_AuctionHouse = false, AuctionHouseFrame = false,
        AuctionFrame = { name = "AuctionFrame" }, CanSendAuctionQuery = function() return true end,
        QueryAuctionItems = function(name) asked[#asked + 1] = name end,
        GetNumAuctionItems = function() return #list end,
        GetAuctionItemInfo = function(_, i)
            local out = { list[i][2], "icon", 1 }
            out[10], out[17] = list[i][3], list[i][1]
            return unpack(out, 1, 17)
        end } })
    h.gear = { [700] = { 2, 60, 4 } }
    local function updated(rows)
        list = rows
        h.ctx.fire("AUCTION_ITEM_LIST_UPDATE")
        return h.panel.summary.text
    end
    h.open()
    updated(before)
    local kept = h.rows()
    h.click(h.panel.rows[1])
    updated({ before[1] })
    h.click(h.panel.rows[2])
    local waits = updated({ before[1] })
    local done = updated({ before[2] })
    check("open row legacy: another row's search is not answered by the first one's list, nor the rows changed",
        table.concat(asked, ", ") .. " " .. waits .. " " .. tostring(done ~= waits) .. " "
        .. tostring(h.rows() == kept), "Cloak of the Owl, Cloak of the Bear Searching... true true")
end

-- zhTW: every text of the panel is translated.
do
    local h = loadPanel({ locale = "zhTW" })
    h.open()
    local p = h.panel
    local out = {}
    for _, b in ipairs({ p.tabs.disenchant, p.tabs.craft, p.tabs.vendor, p.find, p.scan }) do
        b.scripts.OnEnter(b)
        out[#out + 1] = h.ctx.tip.title
        check("zhTW auction panel: the note of " .. h.ctx.tip.title, h.ctx.tip.lines[1].text:find("^%a") == nil, true)
    end
    check("zhTW auction panel: the icons' names", table.concat(out, " "), "拆解 製造 賣店套利 尋找裝備 全掃冷卻中")
    local missing = {}
    for _, file in ipairs({ "VendorFlip", "AuctionPrices", "AuctionProbe" }) do
        local f = assert(io.open(addonDir .. file .. ".lua"))
        for key in f:read("*a"):gmatch('L%["(.-)"%]') do
            if rawget(h.ctx.addon.L, key) == nil then missing[#missing + 1] = key end
        end
        f:close()
    end
    check("zhTW auction panel: no text is left in English", table.concat(missing, " | "), "")
end

-- The incoming alert: five secure buttons in a battleground, each running one instance chat macro.

do
    local SECRET = secret()
    -- Loads the addon in a battleground; s holds the client's state. As in the client, the row and its buttons raise on
    -- a protected call in combat.
    local function loadIncoming(locale, extra)
        local s = { kind = "pvp", sub = "Stables", minimap = "Minimap place", zone = "Arathi Basin" }
        local env = {
            issecretvalue = function(v) return rawequal(v, SECRET) end,
            IsInInstance = function() return s.kind ~= "none", s.kind end,
            GetSubZoneText = function() return s.sub end,
            GetMinimapZoneText = function() return s.minimap end,
            GetZoneText = function() return s.zone end,
            InCombatLockdown = function() return s.combat == true end,
        }
        for k, v in pairs(extra or {}) do
            env[k] = v
        end
        local ui, printed = { widgets = {} }, {}
        env.print = function(line) printed[#printed + 1] = line end
        env.UIParent = { name = "UIParent" }
        local addon, _, _, _, fire = loadAddon(locale or "enUS", { env = env,
            widgets = function(kind, name, parent, template)
                local w = newWidget(ui, kind, name, parent, template)
                if name == "TandemIncoming" or (parent and parent.name == "TandemIncoming") then
                    for _, method in ipairs({ "SetAttribute", "Show", "Hide", "SetPoint", "SetSize" }) do
                        local plain = w[method]
                        w[method] = function(...)
                            if s.combat then
                                error("protected in combat: " .. method)
                            end
                            return plain(...)
                        end
                    end
                end
                return w
            end })
        s.fire, s.addon = fire, addon
        function s.row()
            for _, w in ipairs(ui.widgets) do
                if w.name == "TandemIncoming" then
                    return w
                end
            end
        end
        function s.buttons()
            local out = {}
            for _, w in ipairs(ui.widgets) do
                if w.kind == "Button" and w.parent == s.row() then
                    out[#out + 1] = w
                end
            end
            return out
        end
        -- Moves the player to a subzone.
        function s.move(sub)
            s.sub = sub
            s.fire("ZONE_CHANGED")
        end
        -- Clicks button i and returns the macro that runs, then what is printed.
        function s.click(i)
            local from = #printed
            local b = s.buttons()[i]
            local text = b:GetAttribute("type") == "macro" and b:GetAttribute("macrotext") or ""
            b.scripts.PostClick(b, "LeftButton")
            return text .. "|" .. table.concat(printed, " / ", from + 1)
        end
        -- The line above the row, and whether it is gold.
        function s.place()
            local line = s.row().place
            return line.text .. (line.textColor[3] == 0 and " gold" or " white")
        end
        return s
    end
    local FAILED = "|Tandem: the alert could not be sent"

    local s = loadIncoming()
    s.combat = true
    s.fire("PLAYER_ENTERING_WORLD")
    check("incoming: entering a battleground in combat waits", s.row(), nil)
    s.combat = false
    s.fire("PLAYER_REGEN_ENABLED")
    local row, labels, fits, secure = s.row(), {}, true, true
    for i, b in ipairs(s.buttons()) do
        labels[i] = b.label.text
        fits = fits and b.width >= 28 and b.width >= b.label:GetStringWidth() + 12 and b.height == 28
            and table.concat(b.clicks, ",") == "LeftButtonUp"
        secure = secure and b.template == "SecureActionButtonTemplate" and b:GetAttribute("useOnKeyDown") == false
    end
    check("incoming: combat end shows the five buttons", tostring(row.shown) .. " " .. table.concat(labels, " "),
        "true 1 2 3 more safe")
    check("incoming: each button fits its label and takes left clicks only", fits, true)
    check("incoming: the buttons are secure and act on release", secure, true)
    check("incoming: at the right edge of the screen", ("%s %s %s %d %d"):format(row.points[1][1],
        row.points[1][2].name, row.points[1][3], row.points[1][4], row.points[1][5]), "RIGHT UIParent RIGHT -16 -100")
    local right, apart = 0, true
    for _, b in ipairs(s.buttons()) do
        apart = apart and b.points[1][4] >= right
        right = b.points[1][4] + b.width
    end
    check("incoming: the buttons do not overlap and fill the row", tostring(apart) .. " " .. (row.width - right),
        "true 0")
    for i, want in ipairs({ "1 attacker coming in Stables", "2 attacker coming in Stables",
        "3 attacker coming in Stables", "4+ attacker coming in Stables", "Stables is safe" }) do
        check("incoming: button " .. i .. " runs one instance macro", s.click(i), "/instance !! " .. want .. "!!|")
    end
    check("incoming: the line above names the place", s.place(), "Stables white")
    s.move("")
    check("incoming: an empty subzone falls back to the minimap text", s.click(5),
        "/instance !! Minimap place is safe!!|")
    s.minimap = SECRET
    s.move("")
    check("incoming: a secret minimap text falls back to the zone", s.click(5), "/instance !! Arathi Basin is safe!!|")
    s.zone = ""
    s.move("")
    check("incoming: no place sends nothing and says so", s.click(1), FAILED)
    check("incoming: no place shows a question mark", s.place(), "? white")
    s.move("Farm")
    check("incoming: the macros follow the subzone", s.click(5), "/instance !! Farm is safe!!|")

    s.combat = true
    s.move("Stables")
    check("incoming: moving in combat keeps the macros' place", s.click(1), "/instance !! 1 attacker coming in Farm!!|")
    check("incoming: and marks it in gold", s.place(), "Farm gold")
    s.move("Farm")
    check("incoming: moving back in combat clears the mark", s.place(), "Farm white")
    s.move("Stables")
    s.combat = false
    s.fire("PLAYER_REGEN_ENABLED")
    check("incoming: combat end catches up", s.click(1) .. s.place(),
        "/instance !! 1 attacker coming in Stables!!|Stables white")

    s.kind = "none"
    s.fire("ZONE_CHANGED_NEW_AREA")
    check("incoming: leaving hides the row", row.shown, false)
    s.kind = "pvp"
    s.fire("ZONE_CHANGED_NEW_AREA")
    check("incoming: coming back shows the same row", tostring(row.shown) .. " " .. #s.buttons(), "true 5")

    for _, kind in ipairs({ "none", "arena", "party", "raid" }) do
        s = loadIncoming()
        s.kind = kind
        s.fire("PLAYER_ENTERING_WORLD")
        check("incoming: no row in " .. kind, s.row(), nil)
    end
    s = loadIncoming(nil, { SLASH_INSTANCE_CHAT1 = "/副本" })
    s.fire("ADDON_LOADED", "Tandem")
    s.fire("PLAYER_LOGIN")
    check("incoming: a login in a battleground shows it, with the client's own instance command", s.click(3),
        "/副本 !! 3 attacker coming in Stables!!|")

    s = loadIncoming("zhTW")
    s.sub = "獸欄"
    s.fire("PLAYER_ENTERING_WORLD")
    check("zhTW incoming: labels", s.buttons()[4].label.text .. " " .. s.buttons()[5].label.text, "更多 安全")
    check("zhTW incoming: attackers", s.click(4), "/instance !! 4+ 名敵人來襲：獸欄!!|")
    check("zhTW incoming: safe", s.click(5), "/instance !! 獸欄 安全!!|")
    s.minimap, s.zone = "", ""
    s.move("")
    check("zhTW incoming: failure line", s.click(5), "|Tandem：無法送出警報")
    check("zhTW incoming: feature name", s.addon.L["Incoming alert"], "來襲警報")
end

-- The quest tracker: its lists fade in a battleground and come back on leaving, through alpha and mouse alone.

do
    -- A frame that only takes alpha and mouse calls.
    local function part(alpha, mouse, children)
        local f = { alpha = alpha, mouse = mouse }
        function f.GetAlpha() return f.alpha end
        function f.SetAlpha(_, v) f.alpha = v end
        function f.IsMouseEnabled() return f.mouse end
        function f.EnableMouse(_, v) f.mouse = v end
        function f.GetChildren()
            if children then
                return children[1], children[2]
            end
        end
        return f
    end
    local function loadTracker(missing)
        local s = { kind = "none", lines = {} }
        s.item = part(1, true)
        s.lines[1] = part(1, true, { s.item })
        s.quests, s.scenario = part(0.8, false, s.lines), part(1, true)
        local env = {
            IsInInstance = function() return s.kind ~= "none", s.kind end,
            InCombatLockdown = function() return s.combat == true end,
            ObjectiveTrackerFrame = { SetCollapsed = function() s.tainted = true end },
            ScenarioObjectiveTracker = s.scenario,
            QuestObjectiveTracker = not missing and s.quests or nil,
        }
        local _, _, _, _, fire = loadAddon("enUS", { env = env })
        -- Goes to an instance kind; returns the quest list's alpha and the mouse of it, its line and the line's item.
        function s.go(kind, event)
            s.kind = kind
            fire(event or "PLAYER_ENTERING_WORLD")
            return ("%s %s %s %s"):format(s.quests.alpha, tostring(s.quests.mouse), tostring(s.lines[1].mouse),
                tostring(s.item.mouse))
        end
        return s
    end
    local SHOWN, FADED = "0.8 false true true", "0 false false false"
    local s = loadTracker()
    check("tracker: untouched outside", s.go("none"), SHOWN)
    check("tracker: a battleground fades the quests and their mouse", s.go("pvp"), FADED)
    check("tracker: the scenario list stays", s.scenario.alpha .. " " .. tostring(s.scenario.mouse), "1 true")
    s.lines[2] = part(1, true)
    s.go("pvp", "ZONE_CHANGED")
    check("tracker: a line added later lets clicks through", s.lines[2].mouse, false)
    s.combat = true
    check("tracker: leaving in combat waits", s.go("none"), FADED)
    s.combat = false
    check("tracker: combat end restores alpha and mouse", s.go("none", "PLAYER_REGEN_ENABLED"), SHOWN)
    check("tracker: and the later line", s.lines[2].mouse, true)
    check("tracker: the next battleground fades it again", s.go("pvp"), FADED)
    check("tracker: the client's collapse call, which taints, is never used", s.tainted, nil)
    s = loadTracker()
    s.combat = true
    check("tracker: entering in combat waits", s.go("pvp"), SHOWN)
    s.combat = false
    check("tracker: combat end fades it", s.go("pvp", "PLAYER_REGEN_ENABLED"), FADED)
    for _, kind in ipairs({ "arena", "party", "raid" }) do
        check("tracker: untouched in " .. kind, loadTracker().go(kind), SHOWN)
    end
    check("tracker: no quest list, no error", loadTracker(true).go("pvp"), SHOWN)
end

if failures > 0 then
    os.exit(1)
end
