-- SAO: Echoes of Aincrad - VR HUD layout (UEVR Lua plugin)
-- Step 1: add margins so on-screen UI sits further from the screen edges
-- (the VR field of view is narrower than a monitor), WITHOUT shrinking it.
--
-- How it works (built from the game's real widget names):
--   The in-game HUD is one live widget, WBP_Cockpit, whose direct children are the HUD pieces
--   (Minimap, Information, PlayerUnitGauge_*, DPadGuide/ItemBelt, ...). Each child sits in a
--   canvas slot with an anchor (0 = left/top edge, 1 = right/bottom edge, 0.5 = centre).
--   For every child we read that anchor and push it inward:
--       dx = (0.5 - anchor_x) * 2 * margin_x * UI_width      (left edge -> +x, right edge -> -x)
--       dy = (0.5 - anchor_y) * 2 * margin_y * UI_height     (top edge  -> +y, bottom edge -> -y)
--   Centred or full-screen elements get ~0, so only edge-hugging UI moves.
--   Optional per-element extras (rules) are added on top, e.g. minimap a bit further in.
--
-- Only LIVE widgets (/Engine/Transient...) are touched. Template copies (/Game/...) are ignored.

local CONFIG_FILE = "sao_hud_config.json"
local LOG_FILE = "sao_widget_log.txt"
local SCAN_INTERVAL = 0.5
local CONFIG_VERSION = 3

local defaults = {
    config_version = CONFIG_VERSION,
    -- Margin from each screen edge, as a fraction of the UI width / height (0.08 = 8%).
    margin_x = 0.08,
    margin_y = 0.06,
    -- Log every new live widget name once (turn off when not needed).
    discovery = false,
    -- Direct children of WBP_Cockpit that must NOT be moved (world-anchored or full-screen effects).
    skip_children = {
        "LockOnCursor", "DangerEffect", "FadeEffect", "BossDefeated", "SpectatorModeWidget",
        "ChatShortcutWheel", "EmoteShortcutWheel", "WarpWheel",
    },
    -- Extra per-element nudges on top of the general margin.
    -- child   : variable name of a direct child of WBP_Cockpit (or toplevel = class name of a
    --           widget owned by the game instance, e.g. WBP_MessageWindow).
    -- extra_x / extra_y : additional margin as a fraction of UI width/height, applied toward the
    --           centre by the anchor side (positive = further in).
    -- fallback_ax / fallback_ay : anchor used only if the slot anchor cannot be read
    --           (0 = left/top, 1 = right/bottom).
    rules = {
        { name = "minimap",       child = "Minimap",           extra_x = 0.03, extra_y = 0.0, fallback_ax = 1.0, fallback_ay = 0.0, enabled = true },
        { name = "notifications", child = "Information",       extra_x = 0.03, extra_y = 0.0, fallback_ax = 0.0, fallback_ay = 0.5, enabled = true },
        { name = "system_notice", child = "SystemAnnounceBox", extra_x = 0.03, extra_y = 0.0, fallback_ax = 0.0, fallback_ay = 0.5, enabled = true },
        { name = "quest_log",     child = "PurposeLogs",       extra_x = 0.02, extra_y = 0.0, fallback_ax = 1.0, fallback_ay = 0.5, enabled = true },
        { name = "chat_dialog",   toplevel = "WBP_MessageWindow", extra_x = 0.03, extra_y = 0.0, fallback_ax = 0.0, fallback_ay = 1.0, enabled = true },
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
local logged_once = {}
local seen_names = {}
local errors_logged = 0
local anchor_cache = {} -- widget address -> { ax, ay, ok }
local status = { scanned = 0, cockpit = 0, moved = 0, anchors_ok = 0, anchors_failed = 0, matches = {} }

local function log_line(text)
    local f = io.open(LOG_FILE, "a")
    if f then
        f:write(text .. "\n")
        f:close()
    end
end

local function log_once(key, text)
    if not logged_once[key] then
        logged_once[key] = true
        log_line(text)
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

local function make_vec2(x, y)
    local v = StructObject.new(vector2d_struct)
    v.X = x
    v.Y = y
    return v
end

local function set_translation(widget, x, y, what)
    local ok, err = pcall(function()
        widget:call("SetRenderTranslation", make_vec2(x, y))
    end)
    if not ok then log_error(what .. "/SetRenderTranslation", err) end
    return ok
end

-- Read the canvas-slot anchor of a widget: returns ax, ay (0..1) or nil if unreadable.
local function read_anchor(widget)
    local ok, ax, ay = pcall(function()
        local slot = widget.Slot
        local layout = slot:GetLayout()
        local anchors = layout.Anchors
        local minx, miny = anchors.Minimum.X, anchors.Minimum.Y
        local maxx, maxy = anchors.Maximum.X, anchors.Maximum.Y
        return (minx + maxx) / 2.0, (miny + maxy) / 2.0
    end)
    if ok and type(ax) == "number" and type(ay) == "number" then
        return ax, ay
    end
    return nil, nil
end

local function in_list(list, value)
    for _, v in ipairs(list) do
        if v == value then return true end
    end
    return false
end

local function find_rule(child, top)
    for _, rule in ipairs(config.rules) do
        if rule.enabled then
            if rule.child and child ~= nil and rule.child == child then return rule end
            if rule.toplevel and top ~= nil and rule.toplevel == top then return rule end
        end
    end
    return nil
end

-- Offset toward the centre for an element anchored at (ax, ay)
local function inward_offset(ax, ay, mx, my, w, h)
    return (0.5 - ax) * 2.0 * mx * w, (0.5 - ay) * 2.0 * my * h
end

-- ---------------------------------------------------------------------------
-- Main scan
-- ---------------------------------------------------------------------------
local function process_widget(widget, full, w, h)
    -- direct child of the live cockpit:  ...WBP_Cockpit_C_123.WidgetTree_456.<Child>
    local child = full:match("WBP_Cockpit_C_%d+%.WidgetTree_%d+%.([%w_]+)$")
    -- top-level widget owned by the game instance:  ...BP_RODGameInstance_C_1.<Class>_C_2
    local top = full:match("BP_RODGameInstance_C_%d+%.([%w_]+)_C_%d+$")

    if child == nil and top ~= "WBP_MessageWindow" then return end
    if child ~= nil and in_list(config.skip_children, child) then return end

    local rule = find_rule(child, top)
    local name = child or top

    -- Anchor: read from the canvas slot (cached), else rule fallback, else leave alone
    local addr = widget:get_address()
    local cached = anchor_cache[addr]
    if cached == nil then
        local ax, ay = read_anchor(widget)
        if ax ~= nil then
            cached = { ax = ax, ay = ay, ok = true }
            status.anchors_ok = status.anchors_ok + 1
            log_once("anchor_" .. name, string.format("[sao_hud] %s anchor (%.2f, %.2f) read from slot", name, ax, ay))
        elseif rule then
            cached = { ax = rule.fallback_ax or 0.5, ay = rule.fallback_ay or 0.5, ok = false }
            status.anchors_failed = status.anchors_failed + 1
            log_once("anchor_" .. name, string.format("[sao_hud] %s anchor unreadable, using fallback (%.2f, %.2f)", name, cached.ax, cached.ay))
        else
            cached = { ax = 0.5, ay = 0.5, ok = false }
            status.anchors_failed = status.anchors_failed + 1
            log_once("anchor_" .. name, "[sao_hud] " .. name .. " anchor unreadable, left in place")
        end
        anchor_cache[addr] = cached
    end

    local mx, my = config.margin_x, config.margin_y
    if rule then
        mx = mx + (rule.extra_x or 0)
        my = my + (rule.extra_y or 0)
    end

    -- Top-level widgets (the message window) are not in the cockpit canvas: only apply when a rule says so
    if child == nil and rule == nil then return end

    local dx, dy = inward_offset(cached.ax, cached.ay, mx, my, w, h)
    if set_translation(widget, dx, dy, name) then
        status.moved = status.moved + 1
        if rule then status.matches[rule.name] = (status.matches[rule.name] or 0) + 1 end
        log_once("moved_" .. name, string.format("[sao_hud] %s shifted (%.1f, %.1f)", name, dx, dy))
    end
end

local function scan()
    if user_widget_class == nil or vector2d_struct == nil then return end
    local widgets = user_widget_class:get_objects_matching(false)
    if widgets == nil then return end

    local w, h = ui_size()
    status.scanned, status.cockpit, status.moved = 0, 0, 0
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

            if full:match("BP_RODGameInstance_C_%d+%.WBP_Cockpit_C_%d+$") then
                status.cockpit = status.cockpit + 1
                log_once("cockpit", "[sao_hud] live cockpit found")
            end

            local ok, err = pcall(process_widget, widget, full, w, h)
            if not ok then log_error("process_widget", err) end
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
-- UEVR overlay: tune the margins live and save them
-- ---------------------------------------------------------------------------
uevr.sdk.callbacks.on_draw_ui(function()
    imgui.text("SAO Echoes of Aincrad - HUD margins")

    local x_changed, x_value = imgui.slider_float("Side margin (fraction of width)", config.margin_x, 0.0, 0.25)
    if x_changed then
        config.margin_x = x_value
        save_config()
    end

    local y_changed, y_value = imgui.slider_float("Top/bottom margin (fraction of height)", config.margin_y, 0.0, 0.25)
    if y_changed then
        config.margin_y = y_value
        save_config()
    end

    local d_changed, d_value = imgui.checkbox("Discovery logging", config.discovery)
    if d_changed then
        config.discovery = d_value
        save_config()
    end

    imgui.separator()
    imgui.text(string.format("Live widgets: %d   cockpit found: %d   HUD pieces moved: %d",
        status.scanned, status.cockpit, status.moved))
    imgui.text(string.format("Anchors read from slots: %d   failed (fallback used): %d",
        status.anchors_ok, status.anchors_failed))
    if status.cockpit == 0 then
        imgui.text("HUD not found yet - start playing (not just the menu).")
    end
    for _, rule in ipairs(config.rules) do
        local e_changed, e_value = imgui.checkbox(
            string.format("%s  extra %.0f%%  matched: %d", rule.name, (rule.extra_x or 0) * 100, status.matches[rule.name] or 0),
            rule.enabled)
        if e_changed then
            rule.enabled = e_value
            save_config()
        end
    end
end)
