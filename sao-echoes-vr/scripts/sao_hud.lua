-- SAO: Echoes of Aincrad - VR mod loader (UEVR Lua plugin)
--
-- This tiny script rarely needs to change. It loads the real logic from the module files in UEVR's
-- per-game "data" folder and RELOADS each one automatically whenever it changes, so edits show up in
-- the running game within about a second: no restart, no re-injecting.
--
-- A module returns a table with any of: tick(engine, delta), xinput(retval, user_index, state),
-- draw_ui(). Modules must not register UEVR callbacks themselves (they would be duplicated on reload).

local MODULES = {
    { file = "sao_hud_module.lua",    name = "hud" },
    { file = "sao_motion_module.lua", name = "motion" },
}
local LOG_FILE = "sao_widget_log.txt"
local CHECK_INTERVAL = 1.0

local elapsed = CHECK_INTERVAL -- check immediately on the first tick
local state = {}               -- name -> { module, last_source, warned_missing }
for _, m in ipairs(MODULES) do state[m.name] = { module = nil, last_source = nil } end

local function log_line(text)
    local f = io.open(LOG_FILE, "a")
    if f then
        f:write(text .. "\n")
        f:close()
    end
end

local function try_load(m)
    local st = state[m.name]
    local f = io.open(m.file, "r")
    if not f then
        if not st.warned_missing then
            st.warned_missing = true
            log_line("[sao_loader] " .. m.file .. " not found in the data folder - run install.ps1")
        end
        return
    end
    local source = f:read("*a")
    f:close()

    if source == st.last_source then return end
    st.last_source = source

    local chunk, parse_err = load(source, m.name)
    if not chunk then
        log_line("[sao_loader] " .. m.name .. " parse error (keeping the previous version): " .. tostring(parse_err))
        return
    end

    local ok, result = pcall(chunk)
    if ok and type(result) == "table" then
        st.module = result
        log_line("[sao_loader] " .. m.name .. " module (re)loaded")
    else
        log_line("[sao_loader] " .. m.name .. " failed to run (keeping the previous version): " .. tostring(result))
    end
end

local function call_all(fn_name, ...)
    for _, m in ipairs(MODULES) do
        local mod = state[m.name].module
        if mod ~= nil and mod[fn_name] ~= nil then
            local ok, err = pcall(mod[fn_name], ...)
            if not ok then log_line("[sao_loader] " .. m.name .. "." .. fn_name .. " error: " .. tostring(err)) end
        end
    end
end

uevr.sdk.callbacks.on_pre_engine_tick(function(engine, delta)
    elapsed = elapsed + delta
    if elapsed >= CHECK_INTERVAL then
        elapsed = 0.0
        for _, m in ipairs(MODULES) do
            local ok, err = pcall(try_load, m)
            if not ok then log_line("[sao_loader] load error (" .. m.name .. "): " .. tostring(err)) end
        end
    end
    call_all("tick", engine, delta)
end)

uevr.sdk.callbacks.on_xinput_get_state(function(retval, user_index, xstate)
    call_all("xinput", retval, user_index, xstate)
end)

uevr.sdk.callbacks.on_draw_ui(function()
    local any = false
    for _, m in ipairs(MODULES) do
        local mod = state[m.name].module
        if mod ~= nil and mod.draw_ui ~= nil then
            any = true
            imgui.separator()
            local ok, err = pcall(mod.draw_ui)
            if not ok then imgui.text("sao " .. m.name .. " draw error: " .. tostring(err)) end
        end
    end
    if not any then imgui.text("SAO modules not loaded yet (run install.ps1, then play)") end
end)
