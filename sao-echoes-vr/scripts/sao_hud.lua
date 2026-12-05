-- SAO: Echoes of Aincrad - VR HUD layout (UEVR Lua plugin)
-- Step 1: pull on-screen UI toward the centre (VR field of view is narrower than a monitor).
--
-- How it works
--   * Every SCAN_INTERVAL seconds we enumerate UMG UserWidgets in the game.
--   * Each widget whose name matches a rule is shifted with SetRenderTranslation.
--   * "inward" means: widgets near the LEFT edge move right, widgets near the RIGHT edge move left.
--   * Discovery mode logs every widget name it sees to sao_widget_log.txt so rule patterns
--     can be tuned to the game's REAL widget names (the defaults below are educated guesses).

local CONFIG_FILE = "sao_hud_config.json"
local LOG_FILE = "sao_widget_log.txt"
local SCAN_INTERVAL = 0.5

local defaults = {
    -- Fraction of the UI width/height pulled inward on every edge (0.10 = 10%).
    safe_margin = 0.10,
    -- UEVR wraps the 2D UI on a cylinder; a smaller angle pulls the left/right edges toward you.
    -- The existing profile uses 90, which pushes edge UI too far out. 0 = leave UEVR's value alone.
    ui_cylinder_angle = 65.0,
    -- Log all widget names so patterns can be tuned. Turn off once rules are final.
    discovery = true,
    -- pattern: Lua pattern matched against the lowercase widget full name.
    -- anchor : which screen edge(s) the widget hugs: left, right, top, bottom (combine with "+").
    -- scale  : multiplier on safe_margin for this widget (1.0 = full margin).
    -- ox, oy : extra manual offset in UI pixels (+x right, +y down).
    rules = {
        { name = "minimap",       pattern = "minimap",       anchor = "right",      scale = 1.5, ox = 0, oy = 0, enabled = true },
        { name = "notifications", pattern = "notif",         anchor = "left",       scale = 1.5, ox = 0, oy = 0, enabled = true },
        { name = "chat",          pattern = "chat",          anchor = "left+bottom", scale = 1.5, ox = 0, oy = 0, enabled = true },
        { name = "player_status", pattern = "playerstatus",  anchor = "left+top",   scale = 1.0, ox = 0, oy = 0, enabled = true },
        { name = "boss_bar",      pattern = "boss",          anchor = "top",        scale = 1.0, ox = 0, oy = 0, enabled = true },
        { name = "quest_tracker", pattern = "questtrack",    anchor = "right+top",  scale = 1.0, ox = 0, oy = 0, enabled = true },
        { name = "subtitles",     pattern = "subtitle",      anchor = "bottom",     scale = 1.0, ox = 0, oy = 0, enabled = true },
    },
}

local config = defaults
do
    local loaded = json.load_file(CONFIG_FILE)
    if loaded ~= nil and loaded.rules ~= nil then
        config = loaded
    else
        json.dump_file(CONFIG_FILE, defaults, 4)
    end
end

local function save_config()
    json.dump_file(CONFIG_FILE, config, 4)
end

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------
local user_widget_class = uevr.api:find_uobject("Class /Script/UMG.UserWidget")
local vector2d_struct = uevr.api:find_uobject("ScriptStruct /Script/CoreUObject.Vector2D")
local seen_names = {}
local first_error_logged = false

local function log_line(text)
    local f = io.open(LOG_FILE, "a")
    if f then
        f:write(text .. "\n")
        f:close()
    end
end

local function ui_size()
    local ok, w, h = pcall(function()
        return uevr.params.vr:get_ui_width(), uevr.params.vr:get_ui_height()
    end)
    if ok and w and h and w > 0 and h > 0 then
        return w, h
    end
    return 1920, 1080
end

local function has(anchor, edge)
    return string.find(anchor, edge, 1, true) ~= nil
end

local function offset_for(rule, w, h)
    local m = config.safe_margin * (rule.scale or 1.0)
    local dx, dy = rule.ox or 0, rule.oy or 0
    local a = rule.anchor or ""
    if has(a, "left") then dx = dx + m * w end
    if has(a, "right") then dx = dx - m * w end
    if has(a, "top") then dy = dy + m * h end
    if has(a, "bottom") then dy = dy - m * h end
    return dx, dy
end

local function set_translation(widget, x, y)
    local ok, err = pcall(function()
        local v = StructObject.new(vector2d_struct)
        v.X = x
        v.Y = y
        widget:call("SetRenderTranslation", v)
    end)
    if not ok and not first_error_logged then
        first_error_logged = true
        log_line("SetRenderTranslation failed: " .. tostring(err))
    end
end

-- Global UI geometry (applies to the whole 2D UI quad, independent of widget names)
local function apply_ui_geometry()
    local angle = config.ui_cylinder_angle or 0
    if angle > 0 then
        pcall(function()
            uevr.params.vr:set_mod_value("UI_Cylinder_Angle", string.format("%.3f", angle))
        end)
    end
end
apply_ui_geometry()

-- ---------------------------------------------------------------------------
-- Main scan
-- ---------------------------------------------------------------------------
local elapsed = 0.0

local function scan()
    if user_widget_class == nil then return end
    local widgets = user_widget_class:get_objects_matching(false)
    if widgets == nil then return end

    local w, h = ui_size()

    for _, widget in ipairs(widgets) do
        local full = widget:get_full_name()
        local lower = string.lower(full)

        if config.discovery and not seen_names[full] then
            seen_names[full] = true
            log_line(full)
        end

        for _, rule in ipairs(config.rules) do
            if rule.enabled and string.find(lower, rule.pattern) then
                local dx, dy = offset_for(rule, w, h)
                set_translation(widget, dx, dy)
                break
            end
        end
    end
end

uevr.sdk.callbacks.on_pre_engine_tick(function(engine, delta)
    elapsed = elapsed + delta
    if elapsed < SCAN_INTERVAL then return end
    elapsed = 0.0
    local ok, err = pcall(scan)
    if not ok and not first_error_logged then
        first_error_logged = true
        log_line("scan failed: " .. tostring(err))
    end
end)

-- ---------------------------------------------------------------------------
-- In-VR / desktop UI (UEVR overlay): tune the layout live and save it
-- ---------------------------------------------------------------------------
uevr.sdk.callbacks.on_draw_ui(function()
    imgui.text("SAO Echoes of Aincrad - HUD layout")

    local changed, value = imgui.slider_float("Safe margin (all UI)", config.safe_margin, 0.0, 0.30)
    if changed then
        config.safe_margin = value
        save_config()
    end

    local a_changed, a_value = imgui.slider_float("UI cylinder angle (lower = edges closer)", config.ui_cylinder_angle or 90.0, 30.0, 120.0)
    if a_changed then
        config.ui_cylinder_angle = a_value
        apply_ui_geometry()
        save_config()
    end

    local d_changed, d_value = imgui.checkbox("Discovery logging", config.discovery)
    if d_changed then
        config.discovery = d_value
        save_config()
    end

    imgui.text("Rules (edit " .. CONFIG_FILE .. " to change patterns):")
    for _, rule in ipairs(config.rules) do
        local e_changed, e_value = imgui.checkbox(rule.name .. " [" .. rule.anchor .. "]", rule.enabled)
        if e_changed then
            rule.enabled = e_value
            save_config()
        end
    end
end)
