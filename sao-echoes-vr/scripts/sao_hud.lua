-- SAO: Echoes of Aincrad - VR mod loader (UEVR Lua plugin)
--
-- This tiny script never needs to change. It loads the real logic from sao_hud_module.lua
-- (in UEVR's per-game "data" folder) and RELOADS it automatically whenever that file changes,
-- so edits show up in the running game within about a second: no restart, no re-injecting.
--
-- The module must return a table { tick = function(engine, delta), draw_ui = function() }
-- and must not register UEVR callbacks itself (they would be duplicated on every reload).

local MODULE_FILE = "sao_hud_module.lua" -- relative paths resolve to the per-game data folder
local LOG_FILE = "sao_widget_log.txt"
local CHECK_INTERVAL = 1.0

local module = nil
local last_source = nil
local elapsed = CHECK_INTERVAL -- check immediately on the first tick
local first_load_done = false

local function log_line(text)
    local f = io.open(LOG_FILE, "a")
    if f then
        f:write(text .. "\n")
        f:close()
    end
end

local function try_load_module()
    local f = io.open(MODULE_FILE, "r")
    if not f then
        if not first_load_done then
            first_load_done = true
            log_line("[sao_loader] " .. MODULE_FILE .. " not found in the data folder - run install.ps1")
        end
        return
    end
    local source = f:read("*a")
    f:close()

    if source == last_source then return end
    last_source = source
    first_load_done = true

    local chunk, parse_err = load(source, "sao_hud_module")
    if not chunk then
        log_line("[sao_loader] module parse error (keeping the previous version): " .. tostring(parse_err))
        return
    end

    local ok, result = pcall(chunk)
    if ok and type(result) == "table" then
        module = result
        log_line("[sao_loader] module (re)loaded")
    else
        log_line("[sao_loader] module failed to run (keeping the previous version): " .. tostring(result))
    end
end

uevr.sdk.callbacks.on_pre_engine_tick(function(engine, delta)
    elapsed = elapsed + delta
    if elapsed >= CHECK_INTERVAL then
        elapsed = 0.0
        local ok, err = pcall(try_load_module)
        if not ok then log_line("[sao_loader] load error: " .. tostring(err)) end
    end

    if module ~= nil and module.tick ~= nil then
        local ok, err = pcall(module.tick, engine, delta)
        if not ok then log_line("[sao_loader] tick error: " .. tostring(err)) end
    end
end)

uevr.sdk.callbacks.on_draw_ui(function()
    if module ~= nil and module.draw_ui ~= nil then
        local ok, err = pcall(module.draw_ui)
        if not ok then imgui.text("sao_hud draw error: " .. tostring(err)) end
    else
        imgui.text("SAO HUD module not loaded yet (run install.ps1, then play)")
    end
end)
