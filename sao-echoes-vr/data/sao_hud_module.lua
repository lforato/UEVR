-- SAO: Echoes of Aincrad - VR HUD layout (UEVR Lua plugin)
-- Step 1: bring the on-screen UI toward the centre (the VR field of view is narrower than a monitor),
-- WITHOUT shrinking it.
--
-- How it works (built from the game's real widget names):
--   The in-game HUD is one live widget, WBP_Cockpit, whose direct children are the HUD pieces:
--     FaceButtonGuide = attack / skill icons (bottom-right)
--     DPadGuide       = consumables belt (bottom-left)
--     Minimap, Information (pickup notices), SystemAnnounceBox, PurposeLogs, PlayerUnitGauge_*, ...
--   Two layers of positioning, both applied with SetRenderTranslation:
--     1. General margin: each child's canvas anchor is read (0 = left/top edge, 1 = right/bottom edge,
--        0.5 = centre) and the child is pushed inward by margin_x / margin_y.
--     2. Per-element rules: a fixed offset (fixed_x / fixed_y, fractions of the UI width / height,
--        +x = right, +y = down) for elements that need to sit much closer to the middle.
--   All offsets are tunable live from the UEVR overlay and are saved.
--
-- Only LIVE widgets (/Engine/Transient...) are touched. Template copies (/Game/...) are ignored.

local CONFIG_FILE = "sao_hud_config.json"
local LOG_FILE = "sao_widget_log.txt"
local SCAN_INTERVAL = 0.5
local CONFIG_VERSION = 23

local defaults = {
    config_version = CONFIG_VERSION,
    -- General margin from each screen edge, as a fraction of the UI width / height.
    margin_x = 0.08,
    margin_y = 0.035,
    -- Log every new live widget name once (turn off when not needed).
    discovery = false,
    -- Sword-skill circles: shown side by side with a swing-direction arrow on each (down / up / sideways).
    skill_arrows = { enabled = true, row = true, gap = 130, texture = 1, dot = 1, base_angle = 0, scale = 1.0, spread = 14 },
    -- Weapon / shield in the hands (UEVR object hook). Off until switched on in the overlay.
    weapons = {
        enabled = false,
        right = { rot_x = 68.625, rot_y = 124.875, rot_z = 0.0, loc_x = 0.0, loc_y = 0.0, loc_z = 0.0 }, -- weapon, degrees / UE units (tuned in headset)
        left  = { rot_x = 5.625, rot_y = 34.875, rot_z = 60.75, loc_x = 0.001, loc_y = 2.062, loc_z = -0.375 }, -- shield (tuned in headset)
    },
    -- Lower the whole HUD image by this many metres (UEVR UI_Y_Offset goes negative). Elements are raised
    -- back up in proportion to how high they sit (top row fully, centre half, bottom row not at all),
    -- so the top row stays put in view while the bottom row ends up lower.
    apply_uevr_settings = false, -- true = force the uevr_settings values below on every load
    quad_drop = 0.0, -- OFF: lowering the whole HUD image did not give the wanted result (see git history)
    -- The top row can only be raised back this many UI pixels before it leaves the top of the image
    -- (it only has about 46px of native margin + the general margin). Past that it drops a little in view.
    comp_cap_px = 100,
    -- UEVR overlay options applied each time the script loads (UEVR config key -> value).
    -- These are the values tuned in the UEVR "Overlay Options" panel (Quad overlay).
    uevr_settings = {
        UI_Distance = 2.222,
        UI_X_Offset = -0.001,
        UI_Y_Offset = 0.0,
        UI_Size = 1.688,
        UI_Framework_Distance = 1.628,
        UI_Framework_Size = 2.0,
    },
    -- Direct children of WBP_Cockpit that must NOT be moved (world-anchored or full-screen effects).
    skip_children = {
        "LockOnCursor", "DangerEffect", "FadeEffect", "BossDefeated", "SpectatorModeWidget",
        "ChatShortcutWheel", "EmoteShortcutWheel", "WarpWheel",
    },
    -- child    : variable name of a direct child of WBP_Cockpit
    -- toplevel : class name of a widget owned by the game instance (no _C suffix)
    -- extra_x / extra_y : additional general margin for this element (fraction of UI size, inward)
    -- fixed_x / fixed_y : fixed offset on top (fraction of UI size, +x right, +y down)
    -- fallback_ax / fallback_ay : anchor used if the slot anchor cannot be read (0..1)
    rules = {
        -- Minimap sat too far right: pull it well toward the centre (right-eye friendly).
        { name = "minimap",          nudge_px = -30, child = "Minimap",           extra_x = 0.0,  extra_y = 0.0, fixed_x = -0.06, fixed_y = -0.04,   fallback_ax = 1.0, fallback_ay = 0.0, enabled = true },
        -- Health / stamina / soul gauges (top-left): mirror the minimap's distance from its edge.
        { name = "player_gauges",    nudge_px = 30, child_prefix = "PlayerUnitGauge_", extra_x = 0.0, extra_y = 0.0, fixed_x = 0.06, fixed_y = 0.0, fallback_ax = 0.0, fallback_ay = 0.0, enabled = true },
        { name = "party_gauges",     children = { "PartnerUnitGauge", "AnotherHeroUnitGauge", "VisitorUnitGauge" }, extra_x = 0.0, extra_y = 0.0, fixed_x = 0.06, fixed_y = 0.0, fallback_ax = 0.0, fallback_ay = 0.0, enabled = true },
        -- Attack / skill icons (bottom-right) and consumables belt (bottom-left): same distance from the
        -- edges as the rest of the HUD (not centred), and a bit smaller. The pivot is the screen-side
        -- corner so shrinking keeps the outer corner in place.
        { name = "skills",           child = "FaceButtonGuide",   extra_x = 0.0,  extra_y = 0.0, fixed_x = -0.06, fixed_y = 0.09, scale = 0.85, pivot_x = 1.0, pivot_y = 1.0, fallback_ax = 1.0, fallback_ay = 1.0, keep_vertical = true, enabled = true },
        { name = "consumables",      child = "DPadGuide",         extra_x = 0.0,  extra_y = 0.0, fixed_x = 0.06,  fixed_y = 0.09, scale = 0.85, pivot_x = 0.0, pivot_y = 1.0, fallback_ax = 0.0, fallback_ay = 1.0, keep_vertical = true, enabled = true },
        -- Button hint text ("Standard Light Attacks" ...): anchor unreadable, so same shift as the skills /
        -- consumables next to them, which keeps the game's own arrangement.
        { name = "button_hints_right", child = "ButtonGuideRight", extra_x = 0.0, extra_y = 0.0, fixed_x = -0.06, fixed_y = 0.09, scale = 0.85, pivot_x = 1.0, pivot_y = 1.0, fallback_ax = 1.0, fallback_ay = 1.0, keep_vertical = true, enabled = true },
        { name = "button_hints_left",  child = "ButtonGuideLeft",  extra_x = 0.0, extra_y = 0.0, fixed_x = 0.06,  fixed_y = 0.09, scale = 0.85, pivot_x = 0.0, pivot_y = 1.0, fallback_ax = 0.0, fallback_ay = 1.0, keep_vertical = true, enabled = true },
        { name = "notifications",    nudge_px = 30, child = "Information",       extra_x = 0.03, extra_y = 0.0, fixed_x = 0.0,   fixed_y = 0.0,   fallback_ax = 0.0, fallback_ay = 0.5, enabled = true },
        { name = "system_notice",    nudge_px = 30, child = "SystemAnnounceBox", extra_x = 0.03, extra_y = 0.0, fixed_x = 0.0,   fixed_y = 0.0,   fallback_ax = 0.0, fallback_ay = 0.5, enabled = true },
        { name = "quest_log",        child = "PurposeLogs",       extra_x = 0.02, extra_y = 0.0, fixed_x = 0.03,   fixed_y = 0.0,   fallback_ax = 1.0, fallback_ay = 0.5, enabled = true },
        -- Character conversation windows sat too far right: shift them left (anchor unreadable, so fixed only).
        { name = "dialogue_message", nudge_px = -30, scale = 0.8, pivot_x = 0.0, pivot_y = 0.0, toplevel = "WBP_MessageWindow", extra_x = 0.0, extra_y = 0.0, fixed_x = -0.30, fixed_y = 0.0,  fallback_ax = 0.5, fallback_ay = 0.5, enabled = true },
        { name = "dialogue_window",  nudge_px = -30, scale = 0.8, pivot_x = 0.0, pivot_y = 0.0, toplevel = "WBP_DialogWindow",  extra_x = 0.0, extra_y = 0.0, fixed_x = -0.30, fixed_y = 0.0,  fallback_ax = 0.5, fallback_ay = 0.5, enabled = true },
    },
}

local function read_text(path)
    local f = io.open(path, "r")
    if not f then return nil end
    local text = f:read("*a")
    f:close()
    return text
end

local config = defaults
local last_config_text = nil
do
    local loaded = json.load_file(CONFIG_FILE)
    if loaded ~= nil and loaded.config_version == CONFIG_VERSION and loaded.rules ~= nil then
        config = loaded
    else
        json.dump_file(CONFIG_FILE, defaults, 4) -- outdated or missing config: reset to new defaults
    end
    last_config_text = read_text(CONFIG_FILE)
end

local function save_config()
    json.dump_file(CONFIG_FILE, config, 4)
    last_config_text = read_text(CONFIG_FILE) -- our own write is not an external change
end

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------
local user_widget_class = uevr.api:find_uobject("Class /Script/UMG.UserWidget")
local vector2d_struct = uevr.api:find_uobject("ScriptStruct /Script/CoreUObject.Vector2D")
local logged_once = {}
local seen_names = {}
local errors_logged = 0
local skill_keys, skill_icons, skill_icons2, skill_sk = {}, {}, {}, {}   -- per skill: key widget, glyph Image, skill-icon widget
local apply_consume_arrows   -- defined further down (needs the texture helpers)
local consume_g1, consume_g2, consume_orig, consume_arrows_on = {}, {}, {}, false   -- DPad-guide glyph images by position name
local skill_slots = {}    -- 1,2,3 -> the skill button widgets of the skills HUD (shift + RB / RT / A)
-- all six slots of the game's skill HUD, by position name; the three used by the gestures are the first three EQUIPPED ones
local SLOT_ORDER = { "VirtualRightTop", "VirtualRightBottom", "Bottom", "Right", "Left", "Top" }
local SLOT_BUTTON = { VirtualRightTop = "RB", VirtualRightBottom = "RT", Bottom = "A", Right = "B", Left = "X", Top = "Y" }
local skill_key_by, skill_sk_by, skill_img_by, skill_g1_by, skill_g2_by = {}, {}, {}, {}, {}
local skill_order = {}       -- slot names in use, in gesture order
local consume_slots = {}  -- 1 left, 2 up, 3 right, 4 down -> the circle widgets of the consumables HUD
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

local linear_color_struct = uevr.api:find_uobject("ScriptStruct /Script/CoreUObject.LinearColor")
local function make_color(r, g, b, a)
    local c = StructObject.new(linear_color_struct)
    c.R = r; c.G = g; c.B = b; c.A = a
    return c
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
            if child ~= nil then
                if rule.child and rule.child == child then return rule end
                if rule.child_prefix and string.sub(child, 1, #rule.child_prefix) == rule.child_prefix then return rule end
                if rule.children and in_list(rule.children, child) then return rule end
            end
            if rule.toplevel and top ~= nil and rule.toplevel == top then return rule end
        end
    end
    return nil
end

-- Optional per-element scale around a pivot (normalised 0..1 in the widget's own space)
local function apply_scale(widget, rule, what)
    if rule == nil or rule.scale == nil then return end
    local s = rule.scale
    local ok, err = pcall(function()
        widget:call("SetRenderTransformPivot", make_vec2(rule.pivot_x or 0.5, rule.pivot_y or 0.5))
        widget:call("SetRenderScale", make_vec2(s, s))
    end)
    if not ok then log_error(what .. "/scale", err) end
end

-- Apply the UEVR overlay options (distance, size, offsets) from the config
-- UEVR overlay options (UI distance, offsets, size). NOTE: set_mod_value is a plain function on the
-- VR object, so it must be called with a DOT (a colon passes the object as the key and UEVR silently
-- ignores the call). get_mod_value is a method, so it uses a colon.
local y_offset_applied = false
local function set_uevr_value(key, value)
    local ok, err = pcall(function()
        uevr.params.vr.set_mod_value(key, string.format("%.3f", value))
        local rb = uevr.params.vr:get_mod_value(key)
        log_once(string.format("setmod_%s_%.3f", key, value), string.format("[sao_hud] set %s = %.3f (read back: %s)", key, value, tostring(rb)))
    end)
    if not ok then log_error("set_mod_value " .. key, err) end
end

local function apply_uevr_settings()
    if config.uevr_settings == nil then return end
    -- Only force the saved overlay values when explicitly enabled (the user tunes them by hand)
    if config.apply_uevr_settings then
        for key, value in pairs(config.uevr_settings) do
            if key ~= "UI_Y_Offset" then set_uevr_value(key, value) end
        end
    end
    -- Vertical lowering of the whole HUD image (off by default)
    local base_y = config.uevr_settings.UI_Y_Offset or 0.0
    local drop = config.quad_drop or 0.0
    if drop ~= 0.0 then
        set_uevr_value("UI_Y_Offset", base_y - drop)
        y_offset_applied = true
    elseif y_offset_applied or config.apply_uevr_settings then
        set_uevr_value("UI_Y_Offset", base_y)
        y_offset_applied = false
    end
end

-- Log the overlay values UEVR is really using right now (so they can be adopted as defaults)
do
    local parts = {}
    for _, key in ipairs({ "UI_Distance", "UI_X_Offset", "UI_Y_Offset", "UI_Size", "UI_Framework_Distance", "UI_Framework_Size" }) do
        local ok, v = pcall(function() return uevr.params.vr:get_mod_value(key) end)
        parts[#parts + 1] = key .. "=" .. (ok and tostring(v) or "?")
    end
    log_line("[sao_hud] current UEVR UI settings: " .. table.concat(parts, ", "))
end

apply_uevr_settings()

-- Pick up edits made to the config file from outside (e.g. tuned by hand), without a restart
local function reload_config_if_changed()
    local text = read_text(CONFIG_FILE)
    if text == nil or text == last_config_text then return end
    last_config_text = text
    local loaded = json.load_file(CONFIG_FILE)
    if loaded ~= nil and loaded.config_version == CONFIG_VERSION and loaded.rules ~= nil then
        config = loaded
        apply_uevr_settings()
        log_line("[sao_hud] config reloaded from disk")
    end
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
    -- class of the last path segment, e.g. ...BP_RODGameInstance_C_1.WBP_DialogWindow_C_2 -> WBP_DialogWindow
    local top = full:match("%.([%w_]+)_C_%d+$")

    if child ~= nil and in_list(config.skip_children, child) then return end

    local rule = find_rule(child, top)
    -- Only cockpit children get the general margin; other widgets move only if a rule targets them
    if child == nil and rule == nil then return end
    local name = child or top

    -- Anchor: read from the canvas slot (cached), else rule fallback, else leave alone
    local addr = widget:get_address()
    local cached = anchor_cache[addr]
    if cached == nil then
        local ax, ay = nil, nil
        if child ~= nil then ax, ay = read_anchor(widget) end
        if ax ~= nil then
            cached = { ax = ax, ay = ay, ok = true }
            status.anchors_ok = status.anchors_ok + 1
            log_once("anchor_" .. name, string.format("[sao_hud] %s anchor (%.2f, %.2f) read from slot", name, ax, ay))
        elseif rule then
            cached = { ax = rule.fallback_ax or 0.5, ay = rule.fallback_ay or 0.5, ok = false }
            status.anchors_failed = status.anchors_failed + 1
            log_once("anchor_" .. name, string.format("[sao_hud] %s anchor not read, using fallback (%.2f, %.2f)", name, cached.ax, cached.ay))
        else
            cached = { ax = 0.5, ay = 0.5, ok = false }
            status.anchors_failed = status.anchors_failed + 1
            log_once("anchor_" .. name, "[sao_hud] " .. name .. " anchor not read, left in place")
        end
        anchor_cache[addr] = cached
    end

    local mx, my = config.margin_x, config.margin_y
    local fx, fy = 0.0, 0.0
    if rule then
        mx = mx + (rule.extra_x or 0)
        my = my + (rule.extra_y or 0)
        fx = rule.fixed_x or 0
        fy = rule.fixed_y or 0
    end
    -- Widgets outside the cockpit canvas (dialogues) get no general margin, only their fixed offset
    if child == nil then mx, my = 0.0, 0.0 end

    local dx, dy = inward_offset(cached.ax, cached.ay, mx, my, w, h)
    dx = dx + fx * w
    if rule and rule.nudge_px then dx = dx + rule.nudge_px end -- extra fixed shift in UI pixels (+ right)
    dy = dy + fy * h
    -- Compensate the lowered HUD image: raise elements back up by how high they sit (1 - ay)
    local px_per_m = h / ((config.uevr_settings and config.uevr_settings.UI_Size) or 1.688)
    local comp = math.min((config.quad_drop or 0) * px_per_m, config.comp_cap_px or 100)
    dy = dy - comp * (1.0 - cached.ay)

    if rule and rule.keep_vertical then dy = 0.0 end -- keep the game's own vertical position
    local scale_rule = rule
    local sel_state = rawget(_G, "SAO_CONSUME")
    if rule and rule.name == "consumables" and sel_state and sel_state.active then
        -- quick-use selector open: bring the consumables widget to the middle of the view, bigger
        local ui = config.consume_ui or {}
        dx = dx + (ui.dx or 0.25) * w
        dy = dy - (ui.dy or 0.28) * h
        scale_rule = { scale = ui.scale or 2.0, pivot_x = rule.pivot_x, pivot_y = rule.pivot_y }
    end
    if rule and rule.name == "consumables" then
        -- the consumables bar is only visible while the consumable button is held
        local shown = (sel_state ~= nil and sel_state.active == true) and 1.0 or 0.0
        local okv = pcall(function() widget:SetRenderOpacity(shown) end)
        if not okv then pcall(function() widget:call("SetRenderOpacity", shown) end) end
    end
    if rule and rule.name == "skills" then
        -- the sword-skill circles are only visible while the right trigger is held
        local sk = rawget(_G, "SAO_SKILL")
        local shown = (sk ~= nil and sk.active == true) and 1.0 or 0.0
        local okv = pcall(function() widget:SetRenderOpacity(shown) end)
        if not okv then pcall(function() widget:call("SetRenderOpacity", shown) end) end
    end
    apply_scale(widget, scale_rule, name)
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

            local fbt = full:match("WBP_Cockpit_C_%d+%.WidgetTree_%d+%.FaceButtonGuide%.WidgetTree_%d+%.(.+)$")
            if fbt then
                local nm = fbt:match("^KeyAssign_(%a+)$")
                if nm then skill_key_by[nm] = widget end
                nm = fbt:match("^SkillIcon_(%a+)$")
                if nm then skill_sk_by[nm] = widget end
                nm = fbt:match("^SkillIcon_(%a+)%.WidgetTree_%d+%.SkillIconImage$")
                if nm then skill_img_by[nm] = widget end
                nm = fbt:match("^KeyAssign_(%a+)%.WidgetTree_%d+%.ButtonIcon%.WidgetTree_%d+%.Icon$")
                if nm then skill_g1_by[nm] = widget end
                nm = fbt:match("^KeyAssign_(%a+)%.WidgetTree_%d+%.ButtonIconBack%.WidgetTree_%d+%.Icon$")
                if nm then skill_g2_by[nm] = widget end
            end            local dg = full:match("WBP_Cockpit_C_%d+%.WidgetTree_%d+%.DPadGuide%.WidgetTree_%d+%.KeyAssign_(%a+)%.WidgetTree_%d+%.ButtonIcon%.WidgetTree_%d+%.Icon$")
            if dg then consume_g1[dg] = widget end
            local dg2 = full:match("WBP_Cockpit_C_%d+%.WidgetTree_%d+%.DPadGuide%.WidgetTree_%d+%.KeyAssign_(%a+)%.WidgetTree_%d+%.ButtonIconBack%.WidgetTree_%d+%.Icon$")
            if dg2 then consume_g2[dg2] = widget end
            local slot_name = full:match("WBP_Cockpit_C_%d+%.WidgetTree_%d+%.DPadGuide%.WidgetTree_%d+%.KeyAssign_(%a+)$")
            if slot_name then
                local n = (slot_name == "Left" and 1) or (slot_name == "UP" and 2) or (slot_name == "Right" and 3) or (slot_name == "Down" and 4) or nil
                if n then consume_slots[n] = widget end
            end

            local ok, err = pcall(process_widget, widget, full, w, h)
            if not ok then log_error("process_widget", err) end
        end
    end
end

-- ---------------------------------------------------------------------------
-- Weapon in the right hand, shield in the left (UEVR object hook)
-- ---------------------------------------------------------------------------
local weapon_attached = {}   -- component address -> true
local weapon_timer = 0.0
local weapon_status = "off"
local weapon_was_enabled = false
local WEAPON_TARGETS = {
    { suffix = ".WeaponSkeletalMeshComponent", hand = 1, key = "right" },
    { suffix = ".ShieldSkeletalMeshComponent", hand = 0, key = "left" },
}

local function get_hook()
    return UEVR_UObjectHook -- global static table registered by the UEVR Lua API
end

local function apply_hand_offsets(state, offsets)
    local d2r = math.pi / 180.0
    state:set_rotation_offset(Vector3f.new(offsets.rot_x * d2r, offsets.rot_y * d2r, offsets.rot_z * d2r))
    state:set_location_offset(Vector3f.new(offsets.loc_x, offsets.loc_y, offsets.loc_z))
end

local weapon_cut = false
local weapon_dirty = false -- set when the offsets change in the overlay: re-apply to attached parts
local function weapon_tick(delta)
    local wc = config.weapons
    if wc == nil or not wc.enabled then
        if weapon_was_enabled then
            weapon_was_enabled = false
            local hook = get_hook()
            if hook then pcall(function() hook.remove_all_motion_controller_states() end) end
            weapon_attached = {}
            weapon_status = "off"
            log_line("[sao_weapon] disabled, hand attachments removed")
        end
        return
    end
    weapon_was_enabled = true
    if _G.SAO_CUTSCENE then
        -- cutscene: hands off, the sword and shield go back to the game's own animation
        if not weapon_cut then
            weapon_cut = true
            local hook = get_hook()
            if hook then pcall(function() hook.remove_all_motion_controller_states() end) end
            weapon_attached = {}
            weapon_status = "paused (cutscene)"
            log_line("[sao_weapon] cutscene: hand attachments removed")
        end
        return
    elseif weapon_cut then
        weapon_cut = false
        weapon_timer = 99.0
    end
    weapon_timer = weapon_timer + delta
    if weapon_timer < 1.5 and not weapon_dirty then return end
    weapon_timer = 0.0

    local hook = get_hook()
    if hook == nil then
        weapon_status = "uobject_hook not available"
        log_once("weapon_nohook", "[sao_weapon] uevr.params.sdk.uobject_hook is not available")
        return
    end
    pcall(function() hook.activate() end)

    local cls = uevr.api:find_uobject("Class /Script/Engine.SkeletalMeshComponent")
    local objs = cls and cls:get_objects_matching(false) or {}
    local count = 0
    for _, obj in ipairs(objs) do
        local full = obj:get_full_name()
        if string.find(full, "PersistentLevel", 1, true) and not string.find(full, "Default__", 1, true) then
            for _, target in ipairs(WEAPON_TARGETS) do
                if string.sub(full, -#target.suffix) == target.suffix then
                    local addr = obj:get_address()
                    if weapon_dirty or not weapon_attached[addr] then
                        local ok, err = pcall(function()
                            local state = hook.get_or_add_motion_controller_state(obj)
                            if state == nil then error("no motion controller state") end
                            state:set_hand(target.hand)
                            state:set_permanent(false)
                            apply_hand_offsets(state, wc[target.key])
                        end)
                        if ok then
                            weapon_attached[addr] = true
                            log_line("[sao_weapon] attached " .. full .. " to hand " .. target.hand)
                        else
                            log_once("weapon_err_" .. addr, "[sao_weapon] attach failed for " .. full .. ": " .. tostring(err))
                        end
                    end
                    if weapon_attached[addr] then count = count + 1 end
                end
            end
        end
    end
    weapon_dirty = false
    weapon_status = string.format("%d part(s) attached", count)
end
-- One-off research logging for the weapon-in-hand work: which objects are the player, the weapon,
-- the shield. Runs a few times after the game starts; read the "[sao_discover]" lines in the log.
local discover_runs, discover_timer = 0, 0.0
local DISCOVER_WORDS = { "weapon", "sword", "shield", "blade", "rapier", "mace", "dagger", "sheath", "scabbard", "equip" }
local function discover_player(delta)
    if discover_runs >= 4 then return end
    discover_timer = discover_timer + delta
    if discover_timer < (discover_runs == 0 and 25.0 or 90.0) then return end
    discover_timer = 0.0
    discover_runs = discover_runs + 1
    log_line("[sao_discover] run " .. discover_runs)

    local pc = uevr.api:get_player_controller(0)
    log_line("[sao_discover] controller: " .. tostring(pc and pc:get_full_name()))
    local okp, pawn = pcall(function() return pc:K2_GetPawn() end)
    log_line("[sao_discover] pawn: " .. tostring(okp and pawn and pawn:get_full_name()))
    local pawn_name = okp and pawn and pawn:get_full_name() or nil

    for _, classname in ipairs({ "Class /Script/Engine.SkeletalMeshComponent", "Class /Script/Engine.StaticMeshComponent", "Class /Script/Engine.Actor" }) do
        local cls = uevr.api:find_uobject(classname)
        local objs = cls and cls:get_objects_matching(false) or {}
        local logged = 0
        for _, obj in ipairs(objs) do
            local full = obj:get_full_name()
            if not string.find(full, "Default__", 1, true) then
                local lower = string.lower(full)
                local hit = false
                for _, word in ipairs(DISCOVER_WORDS) do
                    if string.find(lower, word, 1, true) then hit = true break end
                end
                local pawn_owned = pawn_name ~= nil and string.find(full, (pawn_name:match("[%w_]+$") or "?"), 1, true)
                if (hit or pawn_owned) and logged < 80 then
                    logged = logged + 1
                    log_line("[sao_discover] " .. classname:match("%.(%w+)$") .. " " .. full)
                end
            end
        end
    end
end

-- Research: the game's input actions and which keys they are bound to (for gesture -> button mapping)
local input_scanned = false
local function discover_input(delta)
    if input_scanned or discover_runs < 1 then return end
    log_line("[sao_input] ---- scan v4")
    input_scanned = true
    local function name_of(o) return o and o:get_full_name() or "nil" end
    local actions = uevr.api:find_uobject("Class /Script/EnhancedInput.InputAction")
    local list = actions and actions:get_objects_matching(false) or {}
    local n = 0
    for _, a in ipairs(list) do
        local full = a:get_full_name()
        if not string.find(full, "Default__", 1, true) and n < 120 then
            n = n + 1
            log_line("[sao_input] action " .. full)
        end
    end
    local ctxc = uevr.api:find_uobject("Class /Script/EnhancedInput.InputMappingContext")
    local ctxs = ctxc and ctxc:get_objects_matching(false) or {}
    for _, ctx in ipairs(ctxs) do
        local full = ctx:get_full_name()
        if not string.find(full, "Default__", 1, true) and string.find(full, "IMC_GP_Quest", 1, true) then
            log_line("[sao_input] context " .. full)
            pcall(function()
                local c = ctx:get_class()
                local depth = 0
                while c ~= nil and depth < 4 do
                    local f = c:get_child_properties()
                    local names = {}
                    while f ~= nil do
                        names[#names + 1] = f:get_fname():to_string() .. ":" .. f:get_class():get_fname():to_string()
                        f = f:get_next()
                    end
                    log_line("[sao_input]   props of " .. c:get_full_name() .. ": " .. table.concat(names, ", "))
                    c = c:get_super()
                    depth = depth + 1
                end
            end)
            local ok, err = pcall(function()
                local maps = ctx.DefaultKeyMappings.Mappings
                local count = #maps
                log_line("[sao_input]   mappings: " .. tostring(count))
                for i = 1, count do
                    local m = maps[i]
                    local act = m.Action and m.Action:get_full_name():match("%.([%w_]+)$") or "?"
                    local key = "?"
                    pcall(function() key = m.Key.KeyName:to_string() end)
                    log_line(string.format("[sao_input]   %s <- %s", act, key))
                end
            end)
            if not ok then log_line("[sao_input]   mappings unreadable: " .. tostring(err)) end
        end
    end
end
local elapsed = 0.0
-- Quick-use selector (driven by the motion module through the SAO_CONSUME global)
local consume_prev_active, consume_prev_sel, consume_prev_assigned = false, nil, false
local function tint_circle(n, r, g, b)
    local wdg = consume_slots[n]
    if wdg then pcall(function() wdg:call("SetColorAndOpacity", make_color(r, g, b, 1.0)) end) end
end
local function consume_visual()
    local c = rawget(_G, "SAO_CONSUME")
    local active = c ~= nil and c.active == true
    local sel = active and c.sel or nil
    local assigned = active and c.assigned == true
    if active ~= consume_prev_active then
        consume_prev_active = active
        consume_prev_sel, consume_prev_assigned = -1, false
        elapsed = SCAN_INTERVAL
        if not active then for n = 1, 4 do tint_circle(n, 1.0, 1.0, 1.0) end end
        pcall(apply_consume_arrows, active)
    end
    if active and not consume_arrows_on then pcall(apply_consume_arrows, true) end
    if active then elapsed = math.max(elapsed, SCAN_INTERVAL - 0.15) end   -- keep re-asserting the show / position while it is open
    if active and (sel ~= consume_prev_sel or assigned ~= consume_prev_assigned) then
        consume_prev_sel, consume_prev_assigned = sel, assigned
        for n = 1, 4 do
            if n == sel and assigned then tint_circle(n, 0.3, 1.0, 0.45)
            elseif n == sel then tint_circle(n, 0.2, 0.55, 1.0)
            else tint_circle(n, 0.5, 0.5, 0.5) end
        end
    end
end

-- Skill circles in a row + direction markers made from textures the game already ships with:
-- skill 1 = up/down double arrow, skill 2 = left/right double arrow (two single arrows back to back), skill 3 = a dot
local ARROW_TEXTURES = {
    "T_Console_Tub_Arrow", "T_LongPressBG_Slective_Arrow", "T_Console_Parameter_Arrow", "T_ChestMenu_Arrow",
    "T_Infomation_Arrow", "T_Wheel_TextBG_Arrow", "T_ChatMenu_ArrowIcon",
}
local DOT_TEXTURES = {
    "T_Cockpit_Dot_V", "T_Cockpit_Dot_Ellipse_H_Single", "T_GaugeBossHP_GaugeBG_Dot", "T_BadState_Gauge_Dot",
    "T_MonumentOfLife_Dot", "T_AreaTitle_Dot_C_H", "T_Console_Blacksmith_Circle_Dot", "T_Cockpit_AroundDot_Single_C_H",
}
local skill_pos, skill_orig, skill_orig2, arrows_on = {}, {}, {}, false
local tex_cache = {}

local function find_texture(name)
    if tex_cache[name] == nil then
        local tex = nil
        pcall(function()
            local cls = uevr.api:find_uobject("Class /Script/Engine.Texture2D")
            for _, o in ipairs(cls:get_objects_matching(false)) do
                if string.find(o:get_full_name(), "/" .. name .. "." .. name, 1, true) then tex = o; break end
            end
        end)
        tex_cache[name] = tex or false
    end
    return tex_cache[name] or nil
end
local function skill_row_layout()
    local c = config.skill_arrows
    if not c.row then return end
    for n = 1, 3 do
        local key = skill_keys[n]
        if key and not skill_pos[n] then
            pcall(function() local v = key.Slot:GetPosition(); skill_pos[n] = { x = v.X, y = v.Y } end)
        end
    end
    local p1 = skill_pos[1]
    if not p1 then return end
    for n = 1, 3 do
        local p = skill_pos[n]
        if p then
            local dx, dy = p1.x + (n - 1) * c.gap - p.x, p1.y - p.y
            if skill_keys[n] then set_translation(skill_keys[n], dx, dy, "skill_row") end
            if skill_sk[n] then set_translation(skill_sk[n], dx, dy, "skill_row") end
        end
    end
end

local function place(icon, tex, angle, dx, dy, scale)
    icon:call("SetBrushFromTexture", tex, false)
    icon:call("SetRenderTransformAngle", angle)
    icon:call("SetRenderScale", make_vec2(scale, scale))
    icon:call("SetRenderTranslation", make_vec2(dx, dy))
    icon:call("SetRenderOpacity", 1.0)
end

local function reset_icon(icon, orig)
    icon:call("SetBrushFromTexture", orig, false)
    icon:call("SetRenderTransformAngle", 0.0)
    icon:call("SetRenderScale", make_vec2(1.0, 1.0))
    icon:call("SetRenderTranslation", make_vec2(0.0, 0.0))
    icon:call("SetRenderOpacity", 1.0)
end

local function apply_arrows(on)
    local c = config.skill_arrows
    if not c.enabled then on = false end
    local arrow = on and find_texture(ARROW_TEXTURES[c.texture] or ARROW_TEXTURES[1]) or nil
    local dot = on and find_texture(DOT_TEXTURES[c.dot] or DOT_TEXTURES[1]) or nil
    local g, s, b = c.spread, c.scale, c.base_angle
    for n = 1, 3 do
        local a1, a2 = skill_icons[n], skill_icons2[n]
        pcall(function()
            if on and (arrow or dot) then
                if a1 and skill_orig[n] == nil then skill_orig[n] = a1.Brush.ResourceObject or false end
                if a2 and skill_orig2[n] == nil then skill_orig2[n] = a2.Brush.ResourceObject or false end
                if n == 1 and arrow then
                    if a1 then place(a1, arrow, -90 + b, 0, -g, s) end
                    if a2 then place(a2, arrow, 90 + b, 0, g, s) end
                elseif n == 2 and arrow then
                    if a1 then place(a1, arrow, 180 + b, -g, 0, s) end
                    if a2 then place(a2, arrow, 0 + b, g, 0, s) end
                elseif n == 3 and dot then
                    if a1 then place(a1, dot, 0, 0, 0, s) end
                    if a2 then a2:call("SetRenderOpacity", 0.0) end
                end
            else
                if a1 and skill_orig[n] then reset_icon(a1, skill_orig[n]); skill_orig[n] = nil end
                if a2 and skill_orig2[n] then reset_icon(a2, skill_orig2[n]); skill_orig2[n] = nil end
            end
        end)
    end
    -- the skill slots that are not in use stay hidden while the skills show
    local used = {}
    for _, nm in ipairs(skill_order) do used[nm] = true end
    for _, nm in ipairs(SLOT_ORDER) do
        if not used[nm] then
            for _, w in ipairs({ skill_sk_by[nm], skill_key_by[nm] }) do
                pcall(function() w:call("SetRenderOpacity", on and 0.0 or 1.0) end)
            end
        end
    end
    arrows_on = on and (arrow ~= nil or dot ~= nil)
end
-- the consumable circles show the left-stick direction to flick instead of the D-pad glyphs
local CONSUME_ANGLE = { Left = 180, UP = -90, Right = 0, Down = 90 }
apply_consume_arrows = function(on)
    local c = config.skill_arrows
    local tex = on and c.enabled and find_texture(ARROW_TEXTURES[c.texture] or ARROW_TEXTURES[1]) or nil
    for nm, ang in pairs(CONSUME_ANGLE) do
        for _, icon in ipairs({ consume_g1[nm], consume_g2[nm] }) do
            pcall(function()
                if tex then
                    if consume_orig[icon] == nil then consume_orig[icon] = icon.Brush.ResourceObject or false end
                    icon:call("SetBrushFromTexture", tex, false)
                    icon:call("SetRenderTransformAngle", ang + c.base_angle)
                    icon:call("SetRenderScale", make_vec2(c.scale, c.scale))
                elseif consume_orig[icon] then
                    icon:call("SetBrushFromTexture", consume_orig[icon], false)
                    icon:call("SetRenderTransformAngle", 0.0)
                    icon:call("SetRenderScale", make_vec2(1.0, 1.0))
                    consume_orig[icon] = nil
                end
            end)
        end
    end
    consume_arrows_on = tex ~= nil
end
local function rebuild_skill_slots()
    -- equipped = the slot''s skill image is not collapsed (Collapsed == 1)
    local equipped = {}
    for _, nm in ipairs(SLOT_ORDER) do
        local img = skill_img_by[nm]
        local vis = nil
        if img then pcall(function() vis = img:GetVisibility() end) end
        if img ~= nil and vis ~= nil and vis ~= 1 and vis ~= 2 then equipped[#equipped + 1] = nm end
    end
    if #equipped == 0 then equipped = { "VirtualRightTop", "VirtualRightBottom", "Bottom" } end
    local order = {}
    for i = 1, math.min(3, #equipped) do order[i] = equipped[i] end
    local changed = #order ~= #skill_order
    for i = 1, #order do if order[i] ~= skill_order[i] then changed = true end end
    if changed then
        if arrows_on then apply_arrows(false) end
        skill_order = order
        for i = 1, 3 do
            local nm = order[i]
            skill_keys[i] = nm and skill_key_by[nm] or nil
            skill_slots[i] = skill_keys[i]
            skill_sk[i] = nm and skill_sk_by[nm] or nil
            skill_icons[i] = nm and skill_g1_by[nm] or nil
            skill_icons2[i] = nm and skill_g2_by[nm] or nil
        end
        skill_pos = {}
        local buttons = {}
        for i = 1, #order do buttons[i] = SLOT_BUTTON[order[i]] end
        _G.SAO_SKILLMAP = buttons
        log_line("[sao_hud] skill slots in use: " .. table.concat(order, ", ") .. "  (buttons " .. table.concat(buttons, ", ") .. ")")
    end
end
local skill_prev_active, skill_prev_sel = false, -1
local function tint_skill(n, r, g, b)
    local wdg = skill_slots[n]
    if wdg then pcall(function() wdg:call("SetColorAndOpacity", make_color(r, g, b, 1.0)) end) end
end
local function skill_visual()
    local c = rawget(_G, "SAO_SKILL")
    local active = c ~= nil and c.active == true
    local sel = active and c.sel or nil
    if active ~= skill_prev_active then
        skill_prev_active, skill_prev_sel = active, -1
        elapsed = SCAN_INTERVAL
        if not active then for n = 1, 3 do tint_skill(n, 1.0, 1.0, 1.0) end end
        apply_arrows(active)
    end
    if active and not arrows_on then apply_arrows(true) end
    if active and sel ~= skill_prev_sel then
        skill_prev_sel = sel
        for n = 1, 3 do
            if n == sel then tint_skill(n, 0.2, 0.55, 1.0) else tint_skill(n, 0.5, 0.5, 0.5) end
        end
    end
end

local function tick(engine, delta)
    local okr, errr = pcall(skill_row_layout)
    if not okr then log_error("skill_row", errr) end
    local okb, errb = pcall(rebuild_skill_slots)
    if not okb then log_error("rebuild_skill_slots", errb) end
    local oks, errs = pcall(skill_visual)
    if not oks then log_error("skill_visual", errs) end
    local okc, errc = pcall(consume_visual)
    if not okc then log_error("consume_visual", errc) end
    local okd, errd = pcall(discover_player, delta)
    if not okd then log_error("discover_player", errd) end
    local oki, erri = pcall(discover_input, delta)
    if not oki then log_error("discover_input", erri) end
    local okw, errw = pcall(weapon_tick, delta)
    if not okw then log_error("weapon_tick", errw) end
    elapsed = elapsed + delta
    if elapsed < SCAN_INTERVAL then return end
    elapsed = 0.0
    local ok_cfg, err_cfg = pcall(reload_config_if_changed)
    if not ok_cfg then log_error("reload_config", err_cfg) end
    local ok, err = pcall(scan)
    if not ok then log_error("scan", err) end
end

-- ---------------------------------------------------------------------------
-- UEVR overlay: tune positions live and save them
-- ---------------------------------------------------------------------------
local function draw_ui()
    imgui.text("SAO Echoes of Aincrad - HUD layout")
    imgui.separator()
    imgui.text("Sword-skill arrows (shown while the right trigger is held)")
    local sa = config.skill_arrows
    local ch1, v1 = imgui.checkbox("Skill arrows##sa_en", sa.enabled); if ch1 then sa.enabled = v1; save_config() end
    local ch2, v2 = imgui.checkbox("Circles side by side##sa_row", sa.row); if ch2 then sa.row = v2; save_config() end
    if imgui.button("Next arrow image (" .. tostring(sa.texture) .. "/" .. #ARROW_TEXTURES .. ")##sa_tex") then
        sa.texture = sa.texture % #ARROW_TEXTURES + 1; apply_arrows(false); apply_arrows(true); save_config()
    end
    imgui.same_line()
    if imgui.button("Next dot image (" .. tostring(sa.dot) .. "/" .. #DOT_TEXTURES .. ")##sa_dot") then
        sa.dot = sa.dot % #DOT_TEXTURES + 1; apply_arrows(false); apply_arrows(true); save_config()
    end
    if imgui.button("Rotate arrows 90##sa_rot") then
        sa.base_angle = (sa.base_angle + 90) % 360; apply_arrows(true); save_config()
    end
    local ch3, v3 = imgui.slider_float("Circle gap##sa_gap", sa.gap, 60, 260); if ch3 then sa.gap = v3; save_config() end
    local ch5, v5 = imgui.slider_float("Arrow spread##sa_sp", sa.spread, 0, 50); if ch5 then sa.spread = v5; apply_arrows(true); save_config() end
    local ch4, v4 = imgui.slider_float("Arrow size##sa_sc", sa.scale, 0.5, 2.5); if ch4 then sa.scale = v4; apply_arrows(true); save_config() end
    imgui.separator()
    imgui.text("Weapon / shield in hands")
    local w_changed, w_value = imgui.checkbox("Attach weapon (right) and shield (left) to the controllers", config.weapons.enabled)
    if w_changed then config.weapons.enabled = w_value; save_config() end
    imgui.text("Status: " .. weapon_status)
    for _, hand in ipairs({ { "right", "Weapon" }, { "left", "Shield" } }) do
        local o = config.weapons[hand[1]]
        imgui.text(hand[2] .. ": press until it points the right way, then fine-tune")
        for _, ax in ipairs({ "rot_x", "rot_y", "rot_z" }) do
            if imgui.button(hand[2] .. " " .. ax .. " +90##b_" .. hand[1] .. ax) then
                local v = (o[ax] or 0) + 90
                if v > 180 then v = v - 360 end
                o[ax] = v; weapon_dirty = true; save_config()
            end
            imgui.same_line()
        end
        if imgui.button("Reset " .. hand[2] .. "##r_" .. hand[1]) then
            for _, k in ipairs({ "rot_x", "rot_y", "rot_z", "loc_x", "loc_y", "loc_z" }) do o[k] = 0.0 end
            weapon_dirty = true; save_config()
        end
        for _, f in ipairs({ { "rot_x", "rot X", -180, 180 }, { "rot_y", "rot Y", -180, 180 }, { "rot_z", "rot Z", -180, 180 }, { "loc_x", "move X", -30, 30 }, { "loc_y", "move Y", -30, 30 }, { "loc_z", "move Z", -30, 30 } }) do
            local c, v = imgui.slider_float(hand[2] .. " " .. f[2] .. "##w_" .. hand[1] .. f[1], o[f[1]], f[3], f[4])
            if c then o[f[1]] = v; weapon_dirty = true; save_config() end
        end
    end
    imgui.separator()

    local x_changed, x_value = imgui.slider_float("Side margin (all HUD)", config.margin_x, 0.0, 0.25)
    if x_changed then
        config.margin_x = x_value
        save_config()
    end

    local y_changed, y_value = imgui.slider_float("Top/bottom margin (all HUD)", config.margin_y, 0.0, 0.25)
    if y_changed then
        config.margin_y = y_value
        save_config()
    end

    local q_changed, q_value = imgui.slider_float("Lower whole HUD (metres)", config.quad_drop or 0.0, 0.0, 0.5)
    if q_changed then
        config.quad_drop = q_value
        apply_uevr_settings()
        save_config()
    end

    local d_changed, d_value = imgui.checkbox("Discovery logging", config.discovery)
    if d_changed then
        config.discovery = d_value
        save_config()
    end

    imgui.separator()
    imgui.text(string.format("Live widgets: %d   cockpit found: %d   pieces moved: %d",
        status.scanned, status.cockpit, status.moved))
    imgui.text(string.format("Anchors read: %d   not read (fallback): %d",
        status.anchors_ok, status.anchors_failed))
    if status.cockpit == 0 then
        imgui.text("HUD not found yet - start playing (not just the menu).")
    end

    if imgui.collapsing_header("Tune each element (X: - left / + right, Y: - up / + down)") then
        for _, rule in ipairs(config.rules) do
            imgui.separator()
            local e_changed, e_value = imgui.checkbox(
                string.format("%s  (matched: %d)##en_%s", rule.name, status.matches[rule.name] or 0, rule.name),
                rule.enabled)
            if e_changed then
                rule.enabled = e_value
                save_config()
            end

            local fx_changed, fx_value = imgui.slider_float("X##x_" .. rule.name, rule.fixed_x or 0.0, -0.5, 0.5)
            if fx_changed then
                rule.fixed_x = fx_value
                save_config()
            end

            local fy_changed, fy_value = imgui.slider_float("Y##y_" .. rule.name, rule.fixed_y or 0.0, -0.5, 0.5)
            if fy_changed then
                rule.fixed_y = fy_value
                save_config()
            end

            if rule.scale ~= nil then
                local sc_changed, sc_value = imgui.slider_float("Size##s_" .. rule.name, rule.scale, 0.4, 1.5)
                if sc_changed then
                    rule.scale = sc_value
                    save_config()
                end
            end
        end
    end
end

-- The loader (scripts/sao_hud.lua) calls these; this module registers no callbacks itself.
return { tick = tick, draw_ui = draw_ui }
