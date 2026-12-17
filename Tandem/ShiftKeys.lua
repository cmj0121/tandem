local _, ns = ...

-- Shift with a number key presses that key's action button, so a macro's [mod:shift] clause casts. The client binds
-- Shift+1 to Shift+6 to the action bar pages by default and they never reach the button; at login every Shift key still
-- bound to a page gets an override binding to the action its plain key has. The saved bindings are never changed, a
-- Shift key bound to anything else is left alone, and the pages stay on Shift with the mouse wheel and the arrows.
local ShiftKeys = {}
ns.ShiftKeys = ShiftKeys

local PAGES = 6

local owner, pending

local call = ns.Store.Call

-- Overrides the page keys; waits for the end of combat, when bindings cannot change.
local function bind()
    if type(CreateFrame) ~= "function" or type(_G.SetOverrideBinding) ~= "function" then
        return
    end
    if call(InCombatLockdown) then
        pending = true
        return
    end
    pending = nil
    owner = owner or call(CreateFrame, "Frame")
    if not owner then
        return
    end
    pcall(_G.ClearOverrideBindings, owner)
    local bound = {}
    for page = 1, PAGES do
        local keys = { pcall(_G.GetBindingKey, "ACTIONPAGE" .. page) }
        for i = 2, #keys do
            local base = type(keys[i]) == "string" and keys[i]:match("^SHIFT%-(.+)$")
            local action = base and call(_G.GetBindingAction, base)
            if type(action) == "string" and action:find("^ACTIONBUTTON%d+$")
                and pcall(_G.SetOverrideBinding, owner, false, keys[i], action) then
                bound[#bound + 1] = keys[i] .. "=" .. action
            end
        end
    end
    ns.Debug.Log("shift keys: " .. (#bound > 0 and table.concat(bound, " ") or "none"))
end

-- PLAYER_LOGIN: the saved bindings are loaded by now.
function ShiftKeys.OnLogin()
    bind()
end

-- PLAYER_REGEN_ENABLED: binds the keys a login or reload in combat held back.
function ShiftKeys.OnCombatEnd()
    if pending then
        bind()
    end
end
