local _, ns = ...

-- Item ready alert: a bag item on a cooldown longer than LONG seconds (篩鹽器's three days, not the Hearthstone's
-- hour) is announced when it can be used again, on Tandem's own frame below the killer banner for HOLD seconds, in
-- chat and with the raid warning sound. Out of combat only, cooldowns being secret in combat, the bags are scanned
-- LOGIN_DELAY seconds after login, then at most once a frame on bag and cooldown events and at combat end. Each
-- tracked item's ready time is kept as a time() epoch per character (in memory while the character is not known yet)
-- and one C_Timer per item fires at it, in combat too; it alerts only while the item is still in the bags. A live read
-- is trusted only when 0 < remaining <= duration (GetTime counts uptime, so one from before a reboot can be wrong),
-- else the saved ready time stands. A saved ready time already past whose item reads off cooldown alerts once, as at
-- login after the cooldown ended offline. Entries of items no longer in the bags are dropped only on a scan after the
-- login scan that found any bag item, since the bags can read empty right after login.
local ItemReady = {}
ns.ItemReady = ItemReady

ItemReady.LONG = 3600
local LOGIN_DELAY = 3
local HOLD = 8
local BAGS = 4
local L = ns.L

local call = ns.Store.Call
local ready = false
local started = false
local loginPending = true
local queued = false
local mem = {}
local loadedKey
local timers = {}
local insane = {}
local banner

local function now()
    return tonumber((call(GetTime))) or 0
end

local function epoch()
    return tonumber((call(time))) or 0
end

local function after(delay, fn)
    return type(C_Timer) == "table" and type(C_Timer.After) == "function" and pcall(C_Timer.After, delay, fn)
end

-- Loads the character's saved entries once it is known, keeping and saving what this session learned before then.
local function sync()
    local key = ns.Weights.CharacterKey()
    if key and key ~= loadedKey and ns.Store.db then
        loadedKey = key
        local saved = ns.Store.ItemCooldowns(key)
        for id, readyAt in pairs(mem) do
            if saved[id] == nil then
                saved[id] = readyAt
                ns.Store.SetItemCooldown(key, id, readyAt)
            end
        end
        mem = saved
    end
end

local function set(id, readyAt)
    mem[id] = readyAt
    if loadedKey then
        ns.Store.SetItemCooldown(loadedKey, id, readyAt)
    end
end

-- The set of item IDs in bags 0..4 and how many there are.
local function bagItems()
    local c = type(C_Container) == "table" and C_Container or {}
    local numSlots = c.GetContainerNumSlots or _G.GetContainerNumSlots
    local itemID = c.GetContainerItemID or _G.GetContainerItemID
    local items, count = {}, 0
    for bag = 0, tonumber(_G.NUM_BAG_SLOTS) or BAGS do
        local n = call(numSlots, bag)
        for slot = 1, type(n) == "number" and n or 0 do
            local id = call(itemID, bag, slot)
            if type(id) == "number" and not items[id] then
                items[id], count = true, count + 1
            end
        end
    end
    return items, count
end

-- start, duration of the item's cooldown, each nil when unreadable.
local function cooldown(id)
    local c = type(C_Container) == "table" and C_Container or {}
    local start, duration = call(c.GetItemCooldown or _G.GetItemCooldown, id)
    return tonumber(start), tonumber(duration)
end

local function name(id)
    local n = call(C_Item and C_Item.GetItemNameByID, id)
    if type(n) ~= "string" or n == "" then
        n = call(_G.GetItemInfo, id)
    end
    return type(n) == "string" and n ~= "" and n or "item:" .. id
end

-- Tandem's ready frame, made on first use: large green text at the top centre, below the killer banner, that hides
-- HOLD seconds after it shows.
local function alertFrame()
    if not banner then
        banner = CreateFrame("Frame", "TandemItemReadyAlert", UIParent)
        banner:SetSize(800, 60)
        banner:SetPoint("TOP", UIParent, "TOP", 0, -190)
        banner:SetFrameStrata("HIGH")
        banner.text = banner:CreateFontString(nil, "OVERLAY", "GameFontNormalHuge")
        banner.text:SetPoint("CENTER", banner, "CENTER", 0, 0)
        banner.text:SetTextColor(0.2, 1, 0.2)
        banner:SetScript("OnUpdate", function(self)
            if now() >= self.hideAt then
                self:Hide()
            end
        end)
    end
    return banner
end

-- Announces the items in one line and forgets them.
local function alert(ids)
    table.sort(ids)
    local names = {}
    for i, id in ipairs(ids) do
        names[i] = name(id)
        timers[id] = nil
        set(id, nil)
        ns.Debug.Log("itemready: ready " .. id)
    end
    local list = table.concat(names, ", ")
    local text = L["%s is ready to use!"]:format(list)
    local f = alertFrame()
    f.text:SetText(text)
    f.hideAt = now() + HOLD
    f:Show()
    print(L["Tandem: %s is ready to use!"]:format(list))
    call(PlaySound, SOUNDKIT and SOUNDKIT.RAID_WARNING or 8959)
end

-- A timer at its item's ready time: alerts it with every other tracked item ready within the same second, those
-- still in the bags; one no longer there is dropped silently.
local function fire(id, token)
    local t = timers[id]
    if not t or t.token ~= token then
        return
    end
    local items = bagItems()
    local due = {}
    for other, o in pairs(timers) do
        if o.readyAt <= t.readyAt + 1 then
            if items[other] then
                due[#due + 1] = other
            else
                timers[other] = nil
                set(other, nil)
                ns.Debug.Log("itemready: gone " .. other)
            end
        end
    end
    if #due > 0 then
        alert(due)
    end
end

-- Keeps one timer for the item at readyAt, replacing one set for another time.
local function schedule(id, readyAt)
    local t = timers[id]
    if t and t.readyAt == readyAt then
        return
    end
    local token = {}
    local delay = math.max(0, readyAt - epoch())
    if after(delay, function() fire(id, token) end) then
        timers[id] = { readyAt = readyAt, token = token }
        ns.Debug.Log(("itemready: track %d in %ds"):format(id, delay))
    end
end

-- One scan of the bags out of combat; login marks the first one, which drops nothing.
function ItemReady.Scan(login)
    if not ready or call(InCombatLockdown) == true then
        return
    end
    loginPending = false
    sync()
    local items, count = bagItems()
    local t, nowEpoch = now(), epoch()
    for id in pairs(items) do
        local start, duration = cooldown(id)
        if start and duration and duration > ItemReady.LONG then
            local remaining = start + duration - t
            if remaining > 0 and remaining <= duration then
                local readyAt = math.floor(nowEpoch + remaining + 0.5)
                if not mem[id] or math.abs(mem[id] - readyAt) > 1 then
                    set(id, readyAt)
                end
            elseif not mem[id] and not insane[id] then
                insane[id] = true
                ns.Debug.Log("itemready: insane read " .. id)
            end
        elseif mem[id] and mem[id] <= nowEpoch and (start == 0 or duration == 0) then
            alert({ id })
        end
    end
    for id, readyAt in pairs(mem) do
        if not login and count > 0 and not items[id] then
            timers[id] = nil
            set(id, nil)
        elseif readyAt > nowEpoch then
            schedule(id, readyAt)
        end
    end
end

-- Bag and cooldown events: one scan the next frame however many arrive, none before the login scan.
function ItemReady.Schedule()
    if not started or queued then
        return
    end
    queued = true
    if not after(0, function()
        queued = false
        ItemReady.Scan(loginPending)
    end) then
        queued = false
        ItemReady.Scan(loginPending)
    end
end

-- PLAYER_REGEN_ENABLED: the scans combat skipped.
function ItemReady.OnCombatEnd()
    if started then
        ItemReady.Scan(loginPending)
    end
end

-- PLAYER_LOGIN: registers the cooldown events on frame (Tandem's) and scans LOGIN_DELAY seconds later; false, never
-- scanning, when the client lacks the API.
function ItemReady.OnLogin(frame)
    ready = ns.Check.Ready("Item ready alert")
    if not ready then
        return false
    end
    ns.Store.RegisterEvent(frame, "SPELL_UPDATE_COOLDOWN")
    ns.Store.RegisterEvent(frame, "BAG_UPDATE_COOLDOWN")
    if not after(LOGIN_DELAY, function()
        started = true
        ItemReady.Scan(true)
    end) then
        started = true
        ItemReady.Scan(true)
    end
    return true
end
