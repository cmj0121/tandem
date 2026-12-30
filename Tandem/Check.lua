local _, ns = ...

-- Which client APIs each feature needs, for /tandem check (decision 1). Every Forever API is unverified until checked
-- in game, so a feature whose API is missing stays dark instead of raising.
local Check = {}
ns.Check = Check

-- Per feature, its needs in order; a need is a list of alternative global paths, met when any one is present.
Check.FEATURES = {
    { name = "Item tooltip", needs = {
        { "TooltipDataProcessor.AddTooltipPostCall" }, { "Enum.TooltipDataType.Item" },
    } },
    { name = "Quest reward pick", needs = {
        { "GetNumQuestChoices" }, { "GetQuestItemLink" },
        { "QuestInfoRewardsFrame.RewardButtons", "QuestInfoRewardsFrameQuestInfoItem1", "QuestRewardItem1" },
    } },
    { name = "Upgrade alert", needs = {
        { "C_Container.GetContainerNumSlots", "GetContainerNumSlots" },
        { "C_Container.GetContainerItemID", "GetContainerItemID" },
        { "GetInventoryItemLink" },
    } },
    { name = "Item stats", needs = {
        { "C_Item.GetItemStats", "GetItemStats" },
    } },
    { name = "Stat search", needs = {
        { "C_TooltipInfo.GetItemByID" },
    } },
    { name = "Talent spec", needs = {
        { "GetTalentTabInfo", "C_ClassTalents.GetActiveConfigID", "C_SpecializationInfo.GetSpecialization",
            "GetSpecialization" },
    } },
    { name = "Trainer record", needs = {
        { "GetNumTrainerServices" }, { "GetTrainerServiceInfo" }, { "GetTrainerServiceLevelReq" },
        { "C_TooltipInfo.GetTrainerService" },
    } },
    { name = "Action bar borders", needs = {
        { "GetActionInfo" }, { "GetSpellInfo", "C_Spell.GetSpellInfo" }, { "IsSpellKnown", "IsPlayerSpell" },
        { "ActionButton1" },
    } },
    { name = "Upgrade borders", needs = {
        { "C_Container.GetContainerNumSlots", "GetContainerNumSlots" },
        { "C_Container.GetContainerItemID", "GetContainerItemID" },
        { "GetInventoryItemLink" },
        { "ContainerFrame1Item1", "ContainerFrameCombinedBags" },
    } },
    { name = "Layout", needs = {
        { "C_EditMode.GetLayouts" }, { "C_EditMode.SaveLayouts" }, { "C_EditMode.SetActiveLayout" },
        { "EditModeManagerFrame" }, { "EditModePresetLayoutManager.GetCopyOfPresetLayouts" },
        { "MainActionBar", "MainMenuBar" },
    } },
    { name = "XP bar", needs = {
        { "UnitXP" }, { "UnitXPMax" },
    } },
    { name = "Bag button", needs = {
        { "C_Container.GetContainerNumFreeSlots", "GetContainerNumFreeSlots" }, { "MainMenuBarBackpackButton" },
        { "InCombatLockdown" }, { "SecureActionButton_OnClick", "SecureActionButtonMixin" },
    } },
    { name = "Fishing rod", needs = {
        { "GetInventoryItemID" }, { "C_Container.GetContainerItemID", "GetContainerItemID" },
        { "C_Container.GetContainerNumFreeSlots", "GetContainerNumFreeSlots" }, { "InCombatLockdown" },
        { "SecureActionButton_OnClick", "SecureActionButtonMixin" },
        { "SecureCmdList.EQUIP_TO_SLOT", "SlashCmdList.EQUIP_TO_SLOT", "SLASH_EQUIP_TO_SLOT1" },
        { "C_Item.EquipItemByName", "EquipItemByName" },
    } },
    { name = "Fishing macro", needs = {
        { "CreateMacro" }, { "EditMacro" }, { "GetMacroIndexByName" }, { "GetMacroInfo" }, { "PickupMacro" },
        { "GetNumMacros" }, { "C_Item.GetItemSubClassInfo", "GetItemSubClassInfo" },
        { "C_Spell.GetSpellInfo", "GetSpellInfo" },
    } },
    { name = "Class macro button", needs = {
        { "InCombatLockdown" }, { "SecureActionButton_OnClick", "SecureActionButtonMixin" },
        { "IsPlayerSpell", "IsSpellKnown" }, { "C_Spell.GetSpellInfo", "GetSpellInfo" },
        { "C_UnitAuras.GetAuraDataByIndex", "UnitDebuff" }, { "UnitExists" }, { "UnitName" },
    } },
    -- The flyout's secure handlers, so its list opens and picks in combat; without them, out of combat only.
    { name = "Class macros", needs = {
        { "SecureHandlerWrapScript" }, { "SecureHandlerSetFrameRef" }, { "SecureHandler_OnClick" },
        { "SecureActionButton_OnClick", "SecureActionButtonMixin" },
    } },
    -- The craft button; its list opens in combat with the "Class macros" secure handlers.
    { name = "Craft button", needs = {
        { "InCombatLockdown" }, { "SecureActionButton_OnClick", "SecureActionButtonMixin" },
    } },
    { name = "Cure macro", needs = {
        { "CreateMacro" }, { "EditMacro" }, { "GetMacroIndexByName" }, { "GetMacroInfo" }, { "PickupMacro" },
        { "GetNumMacros" },
    } },
    { name = "Mute button", needs = {
        { "C_CVar.GetCVar", "GetCVar" }, { "C_CVar.SetCVar", "SetCVar" },
    } },
    { name = "Role button", needs = {
        { "C_EditMode.GetLayouts" }, { "C_EditMode.SaveLayouts" }, { "C_EditMode.SetActiveLayout" },
    } },
    { name = "Map info", needs = {
        { "C_Map.GetBestMapForUnit" }, { "C_Map.GetPlayerMapPosition" }, { "RequestTimePlayed" },
    } },
    { name = "Weapon procs", needs = {
        { "GetWeaponEnchantInfo" }, { "GetTime" },
    } },
    { name = "Eat button", needs = {
        { "InCombatLockdown" }, { "SecureActionButton_OnClick", "SecureActionButtonMixin" },
        { "C_Container.GetContainerNumSlots", "GetContainerNumSlots" },
        { "C_Container.GetContainerItemID", "GetContainerItemID" }, { "C_TooltipInfo.GetItemByID" },
        { "UnitPowerType" },
    } },
    -- Library book pins on the world map; the waypoint APIs a click uses are optional.
    { name = "Book pins", needs = {
        { "C_Map.GetMapInfo" }, { "WorldMapFrame.GetCanvas" }, { "WorldMapFrame.GetMapID" },
        { "WorldMapFrame.OnMapChanged" }, { "hooksecurefunc" },
    } },
    -- The nearby library book chat line; GetWorldPosFromMapPos is optional (map percent on the same map without it).
    { name = "Book alert", needs = {
        { "C_Map.GetBestMapForUnit" }, { "C_Map.GetPlayerMapPosition" }, { "C_Map.GetMapInfo" },
        { "C_Timer.NewTicker" },
    } },
    -- The long bag item cooldown alert.
    { name = "Item ready alert", needs = {
        { "C_Container.GetContainerNumSlots", "GetContainerNumSlots" },
        { "C_Container.GetContainerItemID", "GetContainerItemID" },
        { "C_Container.GetItemCooldown", "GetItemCooldown" }, { "GetTime" }, { "C_Timer.After" },
    } },
    -- The auction price scan; which AH API it drives is chosen when the AH opens.
    { name = "Auction prices", needs = {
        { "GetTime" }, { "C_Timer.NewTicker" },
    } },
    -- The battleground incoming alert; its buttons send through a chat macro, so it needs no chat API.
    { name = "Incoming alert", needs = {
        { "IsInInstance" }, { "InCombatLockdown" },
        { "GetSubZoneText", "GetMinimapZoneText", "GetZoneText" },
    } },
    -- The quest tracker collapsed in a battleground.
    { name = "Battleground tracker", needs = {
        { "IsInInstance" }, { "InCombatLockdown" },
        { "ObjectiveTrackerFrame.SetCollapsed", "ObjectiveTracker_Collapse" },
    } },
}

-- Client paths /tandem check reports for in-game diagnosis; they gate nothing.
Check.PROBES = {
    "LootButton1", "LootFrame.ScrollBox", "LootFrame_Update", "ContainerFrame1Item1.IconBorder",
    "ContainerFrame1Item1.NewItemTexture", "ContainerFrame1Item1.UpgradeIcon", "Enum.EditModeSystem.ChatFrame",
    "MainStatusTrackingBarContainer", "BagsBar", "Enum.EditModeSystem.MicroMenu", "Enum.EditModeSystem.Minimap",
    "Enum.EditModeSystem.AuraFrame", "Enum.EditModeActionBarSetting.HideBarArt", "MainActionBar.EndCaps",
    "MainMenuBar.EndCaps", "MainMenuBarArtFrame.LeftEndCap", "MainMenuBarLeftEndCap",
    "Enum.EditModeSystem.ObjectiveTracker", "Enum.EditModeUnitFrameSystemIndices.Party",
    "Enum.EditModeUnitFrameSystemIndices.Raid",
}

local function walk(path)
    local v = _G
    for key in path:gmatch("[^.]+") do
        if type(v) ~= "table" then
            return nil
        end
        v = v[key]
    end
    return v
end

-- Returns the value at the dotted global path, or nil; never raises on a missing or non-table step. A step that
-- raises (an __index metamethod on a client frame) counts as missing.
function Check.Get(path)
    local ok, v = pcall(walk, path)
    if ok then
        return v
    end
end

-- Returns true when the dotted global path resolves to a value.
function Check.Has(path)
    return Check.Get(path) ~= nil
end

-- Returns true when every need of the named feature is met; a feature gates on this before touching its API.
function Check.Ready(name)
    for _, feature in ipairs(Check.FEATURES) do
        if feature.name == name then
            for _, need in ipairs(feature.needs) do
                local met = false
                for _, path in ipairs(need) do
                    met = met or Check.Has(path)
                end
                if not met then
                    return false
                end
            end
            return true
        end
    end
    return false
end

-- Returns { {name, ok, apis = { {path, ok}, ... }}, ... } in FEATURES order; ok when every need is met.
function Check.Status()
    local out = {}
    for _, feature in ipairs(Check.FEATURES) do
        local ok, apis = true, {}
        for _, need in ipairs(feature.needs) do
            local met = false
            for _, path in ipairs(need) do
                local has = Check.Has(path)
                met = met or has
                apis[#apis + 1] = { path = path, ok = has }
            end
            ok = ok and met
        end
        out[#out + 1] = { name = feature.name, ok = ok, apis = apis }
    end
    return out
end

-- Returns { {path, ok}, ... } in PROBES order.
function Check.Probes()
    local out = {}
    for i, path in ipairs(Check.PROBES) do
        out[i] = { path = path, ok = Check.Has(path) }
    end
    return out
end
