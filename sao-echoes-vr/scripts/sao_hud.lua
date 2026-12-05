-- SAO: Echoes of Aincrad - VR HUD layout (UEVR Lua plugin)
-- Step 1: pull on-screen UI toward the centre (VR field of view is narrower than a monitor).
--
-- Built from the game's REAL widget names (found with the discovery log):
--   The in-game HUD is one live widget, WBP_Cockpit, whose children are named by role:
--   Minimap, Information (pickup notices), SystemAnnounceBox, PurposeLogs (quest log),
--   PlayerUnitGauge_*, DPadGuide (holds the ItemBelt), FaceButtonGuide, ButtonGuideLeft/Right, ...
--
-- Two mechanisms:
--   1. hud_scale: scales the whole WBP_Cockpit toward the screen centre. Everything on the HUD
--      moves inward at once (a 0.80 scale pulls each edge in by 10%).
--   2. rules: per-child nudges (e.g. minimap further left, notifications further right).
--
-- Only LIVE widgets (/Engine/Transient...) are touched. Template copies (/Game/...) are ignored.

local CONFIG_FILE = "sao_hud_config.json"
local LOG_FILE = "sao_widget_log.txt"
local SCAN_INTERVAL = 0.5
local CONFIG_VERSION = 2

local defaults = {
    config_version = CONFIG_VERSION,
    -- Scale of the whole HUD around the screen centre. 1.0 = untouched, lower = more centred.
    hud_scale = 0.80,
    -- Extra inward push for the rules below, as a fraction of UI width/height.
    safe_margin = 0.05,
    -- Log every new live widget name once (turn off when not needed).
    discovery = false,
    -- child: variable name of a direct child of WBP_Cockpit, or class name for top-level widgets.
    -- anchor: edge(s) the widget hugs; the nudge always moves it toward the centre.
    -- scale : multiplier on safe_margin.  ox/oy: extra manual offset in UI pixels (+x right, +y down).
    rules = {
        { name = "minimap",       child = "Minimap",           anchor = "right", scale = 1.0, ox = 0, oy = 0, enabled = true },
        { name = "notifications", child = "Information",       anchor = "left",  scale = 1.0, ox = 0, oy = 0, enabled = true },
        { name = "system_notice", child = "SystemAnnounceBox", anchor = "left",  scale = 1.0, ox = 0, oy = 0, enabled = true },
        { name = "quest_log",     child = "PurposeLogs",       anchor = "right", scale = 1.0, ox = 0, oy = 0, enabled = true },
        { name = "chat_dialog",   toplevel = "WBP_MessageWindow", anchor = "left", scale = 1.0, ox = 0, oy = 0, enabled = true },
    },
}

local config = defaults
do
    local loaded = json.load_file(CONFIG_FILE)
    if loaded ~= nil and loaded.config_version == CONFIG_VERSION and loaded.rules ~= nil then
        config = loaded
    else
        json.dump_file(CONFIG_FILE, defaults, 4) -- outdated or missing config: reset to new defaults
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
local logged_match = {}
local errors_logged = 0
local status = { root = 0, scanned = 0, matches = {} }

local function log_line(text)
    local f = io.open(LOG_FILE, "a")
    if f then
        f:write(text .. "\n")
        f:close()
    end
end

local function log_error(where, err)
    if errors_logged < 5 then
        errors_logged = errors_logged + 1
        log_line("[sao_hud] ERROR " .. where .. ": " .. tostring(err))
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
    return string.find(anchor or "", edge, 1, true) ~= nil
end

local function make_vec2(x, y)
    local v = StructObject.new(vector2d_struct)
    v.X = x
    v.Y = y
    return v
end

local function call_vec2(widget, fn_name, x, y, what)
    local ok, err = pcall(function()
        widget:call(fn_name, make_vec2(x, y))
    end)
    if not ok then log_error(what .. "/" .. fn_name, err) end
    return ok
end

local function nudge_for(rule, w, h)
    local m = config.safe_margin * (rule.scale or 1.0)
    local dx, dy = rule.ox or 0, rule.oy or 0
    local a = rule.anchor
    if has(a, "left") then dx = dx + m * w end
    if has(a, "right") then dx = dx - m * w end
    if has(a, "top") then dy = dy + m * h end
    if has(a, "bottom") then dy = dy - m * h end
    return dx, dy
end

-- ---------------------------------------------------------------------------
-- Main scan
-- ---------------------------------------------------------------------------
local function match_rule(full)
    -- direct child of the live cockpit:  ...WBP_Cockpit_C_123.WidgetTree_456.<Child>
    local child = full:match("WBP_Cockpit_C_%d+%.WidgetTree_%d+%.([%w_]+)$")
    -- top-level widget owned by the game instance:  ...BP_RODGameInstance_C_1.<Class>_C_2
    local top = full:match("BP_RODGameInstance_C_%d+%.([%w_]+)_C_%d+$")

    for _, rule in ipairs(config.rules) do
        if rule.enabled then
            if rule.child and child == rule.child then return rule end
            if rule.toplevel and top == rule.toplevel then return rule end
        end
    end
    return nil
end

local function scan()
    if user_widget_class == nil or vector2d_struct == nil then return end
    local widgets = user_widget_class:get_objects_matching(false)
    if widgets == nil then return end

    local w, h = ui_size()
    status.root = 0
    status.scanned = 0
    for k in pairs(status.matches) do status.matches[k] = 0 end

    for _, widget in ipairs(widgets) do
        local full = widget:get_full_name()

        -- Live objects only (skip /Game/... templates)
        if string.find(full, "/Engine/Transient", 1, true) then
            status.scanned = status.scanned + 1

            if config.discovery and not seen_names[full] then
                seen_names[full] = true
                log_line(full)
            end

            -- 1. HUD root: scale the whole cockpit toward the screen centre
            if full:match("BP_RODGameInstance_C_%d+%.WBP_Cockpit_C_%d+$") then
                status.root = status.root + 1
                local s = config.hud_scale or 1.0
                call_vec2(widget, "SetRenderScale", s, s, "cockpit")
                if not logged_match["__root"] then
                    logged_match["__root"] = true
                    log_line("[sao_hud] cockpit root found, scale " .. tostring(s))
                end
            else
                -- 2. Per-child nudges
                local rule = match_rule(full)
                if rule then
                    local dx, dy = nudge_for(rule, w, h)
                    call_vec2(widget, "SetRenderTranslation", dx, dy, rule.name)
                    status.matches[rule.name] = (status.matches[rule.name] or 0) + 1
                    if not logged_match[rule.name] then
                        logged_match[rule.name] = true
                        log_line(string.format("[sao_hud] rule '%s' matched, nudge (%.1f, %.1f)", rule.name, dx, dy))
                    end
                end
            end
        end
    end
end

local elapsed = 0.0
uevr.sdk.callbacks.on_pre_engine_tick(function(engine, delta)
    elapsed = elapsed + delta
    if elapsed < SCAN_INTERVAL then return end
    elapsed = 0.0
    local ok, err = pcall(scan)
    if not ok then log_error("scan", err) end
end)

-- ---------------------------------------------------------------------------
-- UEVR overlay: tune the layout live and save it
-- ---------------------------------------------------------------------------
uevr.sdk.callbacks.on_draw_ui(function()
    imgui.text("SAO Echoes of Aincrad - HUD layout")

    local s_changed, s_value = imgui.slider_float("HUD scale (lower = more centred)", config.hud_scale, 0.5, 1.0)
    if s_changed then
        config.hud_scale = s_value
        save_config()
    end

    local m_changed, m_value = imgui.slider_float("Extra inward nudge (rules)", config.safe_margin, 0.0, 0.25)
    if m_changed then
        config.safe_margin = m_value
        save_config()
    end

    local d_changed, d_value = imgui.checkbox("Discovery logging", config.discovery)
    if d_changed then
        config.discovery = d_value
        save_config()
    end

    imgui.separator()
    imgui.text(string.format("Live widgets scanned: %d   HUD root found: %d", status.scanned, status.root))
    if status.root == 0 then
        imgui.text("HUD root not found yet - start playing (not just the menu).")
    end
    for _, rule in ipairs(config.rules) do
        local e_changed, e_value = imgui.checkbox(
            string.format("%s [%s]  matched: %d", rule.name, rule.anchor, status.matches[rule.name] or 0),
            rule.enabled)
        if e_changed then
            rule.enabled = e_value
            save_config()
        end
    end
end)
