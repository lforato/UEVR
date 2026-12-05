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
local SCAN_INTERVAL = 1.0      -- full UserWidget scan while the cockpit is not found yet
local SCAN_INTERVAL_FOUND = 5.0 -- once the cockpit guides are cached (rescans at once on level change / lost refs)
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
        enabled = true,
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
-- all six slots of the game's skill HUD, by position name; the three used by the gestures are the first three EQUIPPED ones
local SLOT_ORDER = { "VirtualRightTop", "VirtualRightBottom", "Bottom", "Right", "Left", "Top" }
local SLOT_BUTTON = { VirtualRightTop = "RB", VirtualRightBottom = "RT", Bottom = "A", Right = "B", Left = "X", Top = "Y" }
local CONSUME_NAMES = { "Left", "UP", "Right", "Down" }   -- DPadGuide KeyAssign_<name>: 1 left, 2 up, 3 right, 4 down
-- Widget references captured by the scan (UserWidgets only). They are re-captured from fresh objects on
-- every scan and validated with UEVR_UObjectHook.exists() before every use between scans.
local W = { fguide = nil, dguide = nil, key = {}, sk = {}, ckey = {}, citem = {} }
local guide_base = {}     -- "skills" / "consumables" -> { dx, dy, rule } (layout computed by the scan)
local skill_order = {}    -- slot names in use, in gesture order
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
    if rule and (rule.name == "skills" or rule.name == "consumables") then
        -- shown / hidden / moved every frame by guides_tick (driven by the triggers); the scan only provides the layout
        guide_base[rule.name] = { dx = dx, dy = dy, rule = rule, dirty = true }
        if rule.name == "skills" then W.fguide = widget else W.dguide = widget end
        status.moved = status.moved + 1
        status.matches[rule.name] = (status.matches[rule.name] or 0) + 1
        return
    end
    apply_scale(widget, rule, name)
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
    -- fresh references every scan (objects returned by the enumeration are alive right now)
    W.fguide, W.dguide, W.key, W.sk, W.ckey, W.citem = nil, nil, {}, {}, {}, {}
    if #widgets > 6000 then log_once("many_widgets", "[sao_hud] note: " .. #widgets .. " user widgets enumerated per scan") end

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

            -- skill / consumable circles (UserWidgets; the Image widgets inside them are read through properties)
            local fbt = full:match("WBP_Cockpit_C_%d+%.WidgetTree_%d+%.FaceButtonGuide%.WidgetTree_%d+%.([%w_]+)$")
            if fbt then
                local nm = fbt:match("^KeyAssign_(%a+)$")
                if nm then W.key[nm] = widget end
                nm = fbt:match("^SkillIcon_(%a+)$")
                if nm then W.sk[nm] = widget end
            end
            local slot_name = full:match("WBP_Cockpit_C_%d+%.WidgetTree_%d+%.DPadGuide%.WidgetTree_%d+%.KeyAssign_(%a+)$")
            if slot_name then W.ckey[slot_name] = widget end
            local item_name = full:match("WBP_Cockpit_C_%d+%.WidgetTree_%d+%.DPadGuide%.WidgetTree_%d+%.CurrentItem_(%a+)$")
            if item_name then W.citem[item_name] = widget end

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
local weapon_parts = {}     -- component address -> { obj, full, hand }: checked every 0.25 s
local weapon_check = 0.0
local weapon_reason = "start"
local function wvalid(o)    -- (valid() is defined further down the file)
    if o == nil then return false end
    local ok, r = pcall(function() return UEVR_UObjectHook.exists(o) end)
    return ok and r == true
end
local count_attached = 0
local weapon_dirty = false -- set when the offsets change in the overlay: re-apply to attached parts
local function weapon_tick(delta)
    local wc = config.weapons
    if wc == nil or not wc.enabled then
        if weapon_was_enabled then
            weapon_was_enabled = false
            local hook = get_hook()
            if hook then pcall(function() hook.remove_all_motion_controller_states() end) end
            weapon_attached = {}
            weapon_parts = {}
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
            weapon_parts = {}
            weapon_status = "paused (cutscene)"
            log_line("[sao_weapon] cutscene: hand attachments removed")
        end
        return
    elseif weapon_cut then
        weapon_cut = false
        weapon_timer = 99.0                       -- re-attach at once after the cutscene
        weapon_reason = "cutscene ended"
        log_line("[sao_weapon] cutscene over: re-attaching now")
    end
    weapon_timer = weapon_timer + delta
    -- every 0.25 s: are the attached parts still alive and drawn? (cheap: a handful of components)
    weapon_check = weapon_check + delta
    local need_rescan = false
    if weapon_check >= 0.25 then
        weapon_check = 0.0
        for addr, part in pairs(weapon_parts) do
            if not wvalid(part.obj) then
                weapon_parts[addr] = nil; weapon_attached[addr] = nil; need_rescan = true
                log_line("[sao_weapon] LOST " .. part.full .. " (component destroyed: respawn / re-equip / level change) - rescanning")
            else
                local hidden = false
                pcall(function() if part.obj:call("IsVisible") == false then hidden = true end end)
                pcall(function() if part.obj.bHiddenInGame == true then hidden = true end end)
                pcall(function() local o = part.obj:call("GetOwner"); if o ~= nil and o.bHidden == true then hidden = true; part.owner = o end end)
                if hidden then
                    pcall(function() part.obj:call("SetVisibility", true, false) end)
                    pcall(function() part.obj:call("SetHiddenInGame", false, false) end)
                    pcall(function() if part.owner ~= nil and wvalid(part.owner) then part.owner:call("SetActorHiddenInGame", false) end end)
                    part.unhid = (part.unhid or 0) + 1
                    if part.unhid <= 3 or part.unhid % 50 == 0 then
                        log_line("[sao_weapon] " .. part.full .. " was hidden by the game: shown again (" .. part.unhid .. "x)")
                    end
                end
            end
        end
    end
    -- full rescan: at once after a loss / cutscene, every 1 s while fewer than 2 parts are attached, else every 5 s
    local interval = ((count_attached or 0) >= 2) and 5.0 or 1.0
    if weapon_timer < interval and not weapon_dirty and not need_rescan then return end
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
                            weapon_parts[addr] = { obj = obj, full = full, hand = target.hand }
                            pcall(function() obj:call("SetVisibility", true, false) end)
                            pcall(function() obj:call("SetHiddenInGame", false, false) end)
                            log_line("[sao_weapon] attached " .. full .. " to hand " .. target.hand .. " (" .. weapon_reason .. ")")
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
    weapon_reason = "rescan"
    weapon_status = string.format("%d part(s) attached", count)
    if count < (count_attached or 0) then log_line(string.format("[sao_weapon] only %d part(s) found now (was %d): rescanning every 1 s", count, count_attached)) end
    count_attached = count
end
-- ---------------------------------------------------------------------------
-- Skill / consumable guides: shown only while their trigger is held, re-asserted every frame
-- (the game animates these widgets, so a value set once can be overwritten).
-- Cost per frame: a few UFunction calls on 2-12 cached widgets, each validated with
-- UEVR_UObjectHook.exists() first (a cheap set lookup that is safe even for freed pointers).
-- ---------------------------------------------------------------------------
local elapsed = 0.0

local function valid(o)
    if o == nil then return false end
    local ok, res = pcall(function() return UEVR_UObjectHook.exists(o) end)
    return ok and res == true
end

local guide_err = { n = 0, off = false }
local function guide_call(o, fn, ...)
    if guide_err.off or not valid(o) then return false end
    local ok, err = pcall(o.call, o, fn, ...)
    if not ok then
        guide_err.n = guide_err.n + 1
        log_line("[sao_hud] guide error " .. guide_err.n .. " (" .. fn .. "): " .. tostring(err))
        if guide_err.n >= 8 then
            guide_err.off = true
            log_line("[sao_hud] skill / consumable guides switched OFF after 8 errors (HUD layout keeps working)")
        end
    end
    return ok
end

-- child Image of a UserWidget through its blueprint variable (no object enumeration)
local function child(o, prop)
    if not valid(o) then return nil end
    local ok, c = pcall(function() return o[prop] end)
    if ok and (type(c) == "userdata" or type(c) == "table") and valid(c) then return c end
    return nil
end

local function visible(o)
    if not valid(o) then return nil end
    local ok, v = pcall(function() return o:GetVisibility() end)
    if not ok or v == nil then return nil end
    return v ~= 1 and v ~= 2       -- 1 = Collapsed, 2 = Hidden
end

-- textures shipped with the game, looked up by their full path (no Texture2D enumeration)
local TEX_PATH = {
    T_Console_Tub_Arrow = "/Game/ROD/Widget/Console/Texture/",
    T_LongPressBG_Slective_Arrow = "/Game/ROD/Widget/Common/KeyAssign/",
    T_Console_Parameter_Arrow = "/Game/ROD/Widget/Console/Texture/",
    T_ChestMenu_Arrow = "/Game/ROD/Widget/Console/Texture/",
    T_Infomation_Arrow = "/Game/ROD/Widget/Cockpit/Information/Texture/",
    T_Wheel_TextBG_Arrow = "/Game/ROD/Widget/Cockpit/Wheel/",
    T_ChatMenu_ArrowIcon = "/Game/ROD/Widget/Console/ChatMenu/Texture/",
    T_Cockpit_Dot_V = "/Game/ROD/Widget/Cockpit/Common/Texture/",
    T_Cockpit_Dot_Ellipse_H_Single = "/Game/ROD/Widget/Cockpit/Common/Texture/",
    T_GaugeBossHP_GaugeBG_Dot = "/Game/ROD/Widget/Cockpit/UnitGauge/Texture/",
    T_BadState_Gauge_Dot = "/Game/ROD/Widget/Cockpit/PlayerStatus/Texture/",
    T_MonumentOfLife_Dot = "/Game/ROD/Widget/MonumentOfLife/Texture/",
    T_AreaTitle_Dot_C_H = "/Game/ROD/Widget/Cockpit/AreaTitle/Texture/",
    T_Console_Blacksmith_Circle_Dot = "/Game/ROD/Widget/Console/FX/",
    T_Cockpit_AroundDot_Single_C_H = "/Game/ROD/Widget/Cockpit/Common/Texture/",
}
local ARROW_TEXTURES = {
    "T_Console_Tub_Arrow", "T_LongPressBG_Slective_Arrow", "T_Console_Parameter_Arrow", "T_ChestMenu_Arrow",
    "T_Infomation_Arrow", "T_Wheel_TextBG_Arrow", "T_ChatMenu_ArrowIcon",
}
local DOT_TEXTURES = {
    "T_Cockpit_Dot_V", "T_Cockpit_Dot_Ellipse_H_Single", "T_GaugeBossHP_GaugeBG_Dot", "T_BadState_Gauge_Dot",
    "T_MonumentOfLife_Dot", "T_AreaTitle_Dot_C_H", "T_Console_Blacksmith_Circle_Dot", "T_Cockpit_AroundDot_Single_C_H",
}
local tex_cache, tex_retry = {}, {}
local function find_texture(name)
    local t = tex_cache[name]
    if t and valid(t) then return t end
    tex_cache[name] = nil
    local now = os.clock()
    if tex_retry[name] and now < tex_retry[name] then return nil end
    tex_retry[name] = now + 5.0
    local path = TEX_PATH[name]
    if not path then return nil end
    local ok, o = pcall(function() return uevr.api:find_uobject("Texture2D " .. path .. name .. "." .. name) end)
    if ok and o ~= nil then
        tex_cache[name] = o
        log_once("tex_ok_" .. name, "[sao_hud] texture " .. name .. " found")
        return o
    end
    log_once("tex_no_" .. name, "[sao_hud] texture " .. name .. " NOT loaded (will retry every 5 s)")
    return nil
end

-- which skill slots are in use: the first three whose skill image is not collapsed (checked once per scan)
local function rebuild_skill_slots()
    -- The game only shows the skill icons of the shift layer while the right trigger is held; outside that the
    -- check sees "1 slot" and the skill buttons flip between layers (skill 3 landed on A or Y at random).
    -- So after the first pass, only re-read the equipped slots while the skills guide is up.
    local st = rawget(_G, "SAO_SKILL")
    if #skill_order > 0 and not (type(st) == "table" and st.active == true) then return end
    local equipped, report = {}, {}
    for _, nm in ipairs(SLOT_ORDER) do
        local img = child(W.sk[nm], "SkillIconImage")
        local vis = img and visible(img) or nil
        report[#report + 1] = nm .. "=" .. (img == nil and "?" or tostring(vis))
        if vis == true then equipped[#equipped + 1] = nm end
    end
    if #equipped == 0 then equipped = { "VirtualRightTop", "VirtualRightBottom", "Bottom" } end
    local order = {}
    for i = 1, math.min(3, #equipped) do order[i] = equipped[i] end
    local changed = #order ~= #skill_order
    for i = 1, #order do if order[i] ~= skill_order[i] then changed = true end end
    if changed then
        skill_order = order
        local buttons = {}
        for i = 1, #order do buttons[i] = SLOT_BUTTON[order[i]] end
        _G.SAO_SKILLMAP = buttons
        _G.SAO_SKILLSLOTS = order
        log_line("[sao_hud] skill slots in use: " .. table.concat(order, ", ") .. "  (buttons " .. table.concat(buttons, ", ")
            .. ")  equipped check: " .. table.concat(report, " "))
    end
end

-- Canvas box of a guide child (centre + size, in the guide's own coordinates; same space as its render
-- translation, so the guide's own scale does not matter). Cached per widget; nil if unreadable.
local pos_cache = {}
local function slot_box(o, nm)
    if not valid(o) then return nil end
    local addr = o:get_address()
    local c = pos_cache[addr]
    if c ~= nil then return c or nil end
    local ok, box, info = pcall(function()
        local layout = o.Slot:GetLayout()
        local off, an, al = layout.Offsets, layout.Anchors, layout.Alignment
        local w, h = off.Right, off.Bottom            -- size when the anchors are a point
        if an.Minimum.X ~= an.Maximum.X or an.Minimum.Y ~= an.Maximum.Y then error("stretched anchors") end
        local b = { cx = off.Left + (0.5 - al.X) * w, cy = off.Top + (0.5 - al.Y) * h, w = w, h = h,
                    ax = an.Minimum.X, ay = an.Minimum.Y }
        return b, string.format("anchor %.2f,%.2f centre %.1f,%.1f size %.1f,%.1f", b.ax, b.ay, b.cx, b.cy, w, h)
    end)
    if ok and type(box) == "table" and type(box.cx) == "number" then
        pos_cache[addr] = box
        log_line("[sao_hud] box " .. nm .. ": " .. info)
        return box
    end
    pos_cache[addr] = false
    log_line("[sao_hud] box " .. nm .. ": canvas position NOT readable (" .. tostring(box) .. ")")
    -- diagnostics for the next iteration: what kind of container holds this widget, and what can be read from it
    pcall(function()
        local s = o.Slot
        local cls = "?"
        pcall(function() cls = s:get_full_name() end)
        local parts = { "slot=" .. tostring(cls) }
        pcall(function() local d = o:GetDesiredSize(); parts[#parts + 1] = string.format("desired=%.1f,%.1f", d.X, d.Y) end)
        pcall(function() local p = s.Padding; parts[#parts + 1] = string.format("padding=%.1f,%.1f,%.1f,%.1f", p.Left, p.Top, p.Right, p.Bottom) end)
        pcall(function() parts[#parts + 1] = "halign=" .. tostring(s.HorizontalAlignment) .. " valign=" .. tostring(s.VerticalAlignment) end)
        pcall(function() parts[#parts + 1] = string.format("row=%s col=%s rowspan=%s colspan=%s layer=%s", tostring(s.Row), tostring(s.Column), tostring(s.RowSpan), tostring(s.ColumnSpan), tostring(s.Layer)) end)
        pcall(function() local n = s.Nudge; parts[#parts + 1] = string.format("nudge=%.1f,%.1f", n.X, n.Y) end)
        pcall(function() local g = s.Parent; parts[#parts + 1] = "grid=" .. tostring(g:get_full_name()) end)
        pcall(function() local p = s:GetPosition(); parts[#parts + 1] = string.format("pos=%.1f,%.1f", p.X, p.Y) end)
        pcall(function() local p = s.LayoutData.Offsets; parts[#parts + 1] = string.format("layoutdata=%.1f,%.1f,%.1f,%.1f", p.Left, p.Top, p.Right, p.Bottom) end)
        log_line("[sao_hud] box " .. nm .. " info: " .. table.concat(parts, " "))
    end)
    return nil
end
local function circle_pos(o, nm)
    local b = slot_box(o, nm)
    return b and { x = b.cx, y = b.cy } or nil
end

-- GridSlot Nudge (offset from the cell centre) of a widget; remembers the game's own value
local nudge_orig = {}
local function orig_nudge(o)
    if not valid(o) then return nil end
    local addr = o:get_address()
    if nudge_orig[addr] == nil then
        local ok, x, y = pcall(function() local n = o.Slot.Nudge; return n.X, n.Y end)
        nudge_orig[addr] = (ok and type(x) == "number" and type(y) == "number") and { x, y } or false
    end
    return nudge_orig[addr] or nil
end
local nudge_set = {}
local function set_nudge(o, x, y)
    if orig_nudge(o) == nil then return end
    local addr = o:get_address()
    local l = nudge_set[addr]
    if l and l[1] == x and l[2] == y then return end        -- already there: do not invalidate the layout every frame
    nudge_set[addr] = { x, y }
    local ok, err = pcall(function() o.Slot:SetNudge(make_vec2(x, y)) end)
    if not ok then log_once("nudge_err", "[sao_hud] SetNudge failed: " .. tostring(err)) end
end

local marker_check, marker_state = 0.0, {}
-- put a texture on an Image (only when it differs: SetBrushFromTexture invalidates the layout); rotation
-- around the centre, uniform scale, so the shape stays straight
local function set_icon(icon, tex, angle, dx, dy, scale, key)
    if not valid(icon) or tex == nil then return end
    local cur = nil
    pcall(function() cur = icon.Brush.ResourceObject end)
    local same = false
    pcall(function() same = cur ~= nil and cur:get_address() == tex:get_address() end)
    if not same then
        guide_call(icon, "SetBrushFromTexture", tex, true)   -- true = image size from the texture (no stretching)
        if not marker_state[key] then marker_state[key] = true; log_line(string.format("[sao_hud] marker %s applied (angle %d)", key, angle)) end
    end
    guide_call(icon, "SetRenderTransformPivot", make_vec2(0.5, 0.5))
    guide_call(icon, "SetRenderTransformAngle", angle)
    guide_call(icon, "SetRenderScale", make_vec2(scale, scale))
    guide_call(icon, "SetRenderTranslation", make_vec2(dx, dy))
    guide_call(icon, "SetVisibility", 4)        -- SelfHitTestInvisible: drawn
    guide_call(icon, "SetRenderOpacity", 1.0)
end

-- ---- reflection helpers (diagnostics; property lists cached per class) ----
local class_props = {}
local function widget_prop_names(o)
    local ok, cls = pcall(function() return o:get_class() end)
    if not ok or cls == nil then return {} end
    local key = cls:get_address()
    if class_props[key] then return class_props[key] end
    local names = {}
    pcall(function()
        local c, depth = cls, 0
        while c ~= nil and depth < 3 do
            local cname = c:get_fname():to_string()
            if cname == "UserWidget" or cname == "Widget" then break end
            local f = c:get_child_properties()
            while f ~= nil do
                local fc = f:get_class()
                if fc ~= nil and fc:get_fname():to_string() == "ObjectProperty" then names[#names + 1] = f:get_fname():to_string() end
                f = f:get_next()
            end
            c = c:get_super_struct(); depth = depth + 1
        end
    end)
    class_props[key] = names
    return names
end
local function widget_children(o)
    local out = {}
    for _, n in ipairs(widget_prop_names(o)) do
        local c = child(o, n)
        if c then out[#out + 1] = { n, c } end
    end
    return out
end
local function widget_state(o)
    local parts = {}
    for _, nc in ipairs(widget_children(o)) do
        local n, c = nc[1], nc[2]
        local s = n
        local okv, v = pcall(function() return c:GetVisibility() end)
        if okv and v ~= nil then s = s .. " vis=" .. tostring(v) end
        local okp, p = pcall(function() return c.Percent end)
        if okp and type(p) == "number" then s = s .. string.format(" pct=%.2f", p) end
        local oko, op = pcall(function() return c.RenderOpacity end)
        if oko and type(op) == "number" then s = s .. string.format(" op=%.2f", op) end
        parts[#parts + 1] = s
    end
    return parts
end

-- did the game react to a skill try? snapshot the skill circle's parts at the swing and 0.7 s later
local try_seen, try_before, try_at, try_info = 0, nil, nil, nil
local function skill_feedback()
    local tr = rawget(_G, "SAO_SKILL_TRY")
    if type(tr) == "table" and tr.id ~= try_seen then
        try_seen = tr.id
        local nm = skill_order[tr.n]
        local o = nm and W.sk[nm] or nil
        if o and valid(o) then
            try_before = widget_state(o); try_at = os.clock()
            try_info = { id = tr.id, n = tr.n, nm = nm, btn = tr.btn, o = o }
            log_once("skillparts_" .. nm, "[sao_hud] SkillIcon_" .. nm .. " parts: " .. table.concat(try_before, "; "))
        else
            log_line(string.format("[sao_hud] skill try #%d: skill %d has no known circle (slots %s)", tr.id, tr.n, table.concat(skill_order, ",")))
        end
    end
    if try_at and (os.clock() - try_at) >= 0.7 then
        local info = try_info
        try_at = nil
        if valid(info.o) then
            local after = widget_state(info.o)
            local diffs = {}
            for i = 1, math.max(#after, #try_before) do
                if after[i] ~= try_before[i] then diffs[#diffs + 1] = tostring(try_before[i]) .. " -> " .. tostring(after[i]) end
            end
            log_line(string.format("[sao_hud] skill try #%d (skill %d = %s, button %s): game reaction %s", info.id, info.n, info.nm,
                tostring(info.btn), #diffs > 0 and ("CHANGED: " .. table.concat(diffs, "; "))
                or "NONE on the skill circle (no cooldown shown: input ignored, no mana, or cooldown not on this widget)"))
        end
    end
end

-- absolute (screen) centre of a widget from its cached geometry; scale = absolute px per local unit
local slate_lib = nil
local function abs_center(o)
    if not valid(o) then return nil end
    local ok, x, y, sc = pcall(function()
        if slate_lib == nil or not valid(slate_lib) then
            slate_lib = uevr.api:find_uobject("SlateBlueprintLibrary /Script/UMG.Default__SlateBlueprintLibrary")
        end
        local g = o:GetCachedGeometry()
        local ls = slate_lib:GetLocalSize(g)
        local as = slate_lib:GetAbsoluteSize(g)
        local p = slate_lib:LocalToAbsolute(g, make_vec2(ls.X * 0.5, ls.Y * 0.5))
        return p.X, p.Y, (ls.X > 0) and (as.X / ls.X) or 1.0
    end)
    if ok and type(x) == "number" and type(y) == "number" and type(sc) == "number" and sc > 0 then return x, y, sc end
    log_once("abs_err", "[sao_hud] absolute widget position not readable: " .. tostring(x))
    return nil
end

-- skill circles: each marker sits centred on its skill circle. The glyph (KeyAssign, in another grid) is
-- moved by MEASURING both on screen (cached geometry) and correcting its render translation step by step,
-- so it does not depend on how the two grids are laid out. Markers: big, bright yellow, glyph extras hidden.
local glyph_t, row_log = {}, 0
local MARKER_TINT = { 1.0, 0.85, 0.1 }
local function skill_markers(row_dx)
    local c = config.skill_arrows
    if not c.enabled then return end
    local arrow = find_texture(ARROW_TEXTURES[c.texture] or ARROW_TEXTURES[1])
    local dot = find_texture(DOT_TEXTURES[c.dot] or DOT_TEXTURES[1])
    local g, s, b = c.spread, c.scale, c.base_angle
    for n = 1, 3 do
        local nm = skill_order[n]
        local key = nm and W.key[nm]
        if key then
            local gt = glyph_t[nm] or { 0.0, 0.0 }
            local sx, sy = abs_center(W.sk[nm])
            local kx, ky, ksc = abs_center(key)
            if sx and kx then
                local ex, ey = (sx - kx) / ksc, (sy - ky) / ksc
                if math.abs(ex) > 1.0 or math.abs(ey) > 1.0 then
                    gt = { math.max(-800, math.min(800, gt[1] + ex)), math.max(-800, math.min(800, gt[2] + ey)) }
                end
                if row_log > 0 then
                    log_line(string.format("[sao_hud] skill %d (%s): circle at %.0f,%.0f px, glyph at %.0f,%.0f px (off by %.1f,%.1f) -> glyph shift %.1f,%.1f",
                        n, nm, sx, sy, kx, ky, ex, ey, gt[1], gt[2]))
                end
            end
            glyph_t[nm] = gt
            guide_call(key, "SetRenderTranslation", make_vec2(gt[1], gt[2]))
            guide_call(key, "SetVisibility", 4)
            local bi, bb = child(key, "ButtonIcon"), child(key, "ButtonIconBack")
            guide_call(bi, "SetVisibility", 4); guide_call(bi, "SetRenderOpacity", 1.0)
            local a1 = child(bi, "Icon")
            local a2 = child(bb, "Icon")
            -- everything else in the glyph (rings, lit backgrounds, labels) is hidden: only the marker shows
            for _, nc in ipairs(widget_children(key)) do
                if nc[1] ~= "ButtonIcon" and nc[1] ~= "ButtonIconBack" then guide_call(nc[2], "SetRenderOpacity", 0.0) end
            end
            for _, nc in ipairs(widget_children(bi)) do
                if nc[1] ~= "Icon" then guide_call(nc[2], "SetRenderOpacity", 0.0) end
            end
            log_once("glyphparts_" .. nm, "[sao_hud] KeyAssign_" .. nm .. " parts: " .. table.concat(widget_state(key), "; ")
                .. " | ButtonIcon parts: " .. table.concat(widget_state(bi or key), "; "))
            s = c.scale * 1.6
            if a1 == nil and a2 == nil then log_once("noicon_" .. nm, "[sao_hud] skill " .. n .. " (" .. nm .. "): glyph Image not reachable through ButtonIcon.Icon") end
            -- trigger + swing DOWN = skill 1, UP = skill 2, HORIZONTAL = skill 3
            if n == 1 then
                set_icon(a1, arrow, 90 + b, 0, 0, s, "skill1_down")
                if a2 then guide_call(a2, "SetRenderOpacity", 0.0) end
            elseif n == 2 then
                set_icon(a1, arrow, -90 + b, 0, 0, s, "skill2_up")
                if a2 then guide_call(a2, "SetRenderOpacity", 0.0) end
            else
                set_icon(a1, arrow, 180 + b, -g, 0, s, "skill3_left")
                set_icon(a2, arrow, 0 + b, g, 0, s, "skill3_right")
                if bb then guide_call(bb, "SetVisibility", 4); guide_call(bb, "SetRenderOpacity", 1.0) end
            end
            for _, a in ipairs({ a1, n == 3 and a2 or nil }) do
                guide_call(a, "SetColorAndOpacity", make_color(MARKER_TINT[1], MARKER_TINT[2], MARKER_TINT[3], 1.0))
            end
        end
    end
    if row_log > 0 then row_log = row_log - 1 end
end

-- consumables: the four D-pad glyphs become four straight arrows in a clean cross between the circles,
-- each pointing at its circle (left / up / right item, down = crystal). Positions come from the glyphs'
-- and circles' real canvas boxes; fallback: a cross around the glyphs' own centre, spaced by their size.
local CONSUME_ANGLE = { Left = 180, UP = -90, Right = 0, Down = 90 }
local CONSUME_DIR = { Left = { -1, 0 }, UP = { 0, -1 }, Right = { 1, 0 }, Down = { 0, 1 } }
local CIRCLE_OF = { Left = "Left", UP = "Up", Right = "Right" }
local function consume_markers()
    local c = config.skill_arrows
    if not c.enabled then return end
    local arrow = find_texture(ARROW_TEXTURES[c.texture] or ARROW_TEXTURES[1])
    local boxes, cx, cy, n, ksize = {}, 0.0, 0.0, 0, 0.0
    for _, nm in ipairs(CONSUME_NAMES) do
        local bx = slot_box(W.ckey[nm], "DPad KeyAssign_" .. nm)
        if bx then boxes[nm] = bx; cx = cx + bx.cx; cy = cy + bx.cy; n = n + 1; ksize = math.max(ksize, bx.w, bx.h) end
    end
    local layout_ok = n == 4
    local R = nil
    if layout_ok then
        cx, cy = cx / 4, cy / 4
        -- distance from the cross centre to the inner edge of each item circle, minus half an arrow
        for nm, cname in pairs(CIRCLE_OF) do
            local cb = slot_box(W.citem[cname], "CurrentItem_" .. cname)
            if cb then
                local d = CONSUME_DIR[nm]
                local dist = (cb.cx - cx) * d[1] + (cb.cy - cy) * d[2] - 0.5 * math.max(cb.w, cb.h) - 0.6 * ksize * c.scale
                if dist > 0 then R = (R == nil) and dist or math.min(R, dist) end
            end
        end
        R = R or (0.9 * ksize)
        R = math.max(R, 0.6 * ksize)
        log_once("cross_" .. string.format("%.0f", R), string.format("[sao_hud] consumable arrows: cross at %.1f,%.1f radius %.1f (glyph size %.1f)", cx, cy, R, ksize))
    else
        log_once("cross_fallback", "[sao_hud] consumable arrows: glyph boxes not readable - arrows stay on the game's glyph spots")
    end
    for _, nm in ipairs(CONSUME_NAMES) do
        local key = W.ckey[nm]
        if key then
            if layout_ok then
                local d, bx = CONSUME_DIR[nm], boxes[nm]
                guide_call(key, "SetRenderTranslation", make_vec2(cx + d[1] * R - bx.cx, cy + d[2] * R - bx.cy))
            end
            local a1 = child(child(key, "ButtonIcon"), "Icon")
            local a2 = child(child(key, "ButtonIconBack"), "Icon")
            set_icon(a1, arrow, CONSUME_ANGLE[nm] + c.base_angle, 0, 0, c.scale, "consume_" .. nm)
            if a2 then guide_call(a2, "SetRenderOpacity", 0.0) end
        end
    end
end

local function fresh(name)
    local s = rawget(_G, name)
    if type(s) ~= "table" or s.active ~= true then return nil end
    if s.t ~= nil and (os.clock() - s.t) > 0.5 then return nil end   -- no controller reads for 0.5 s (disconnect, reload)
    return s
end

-- While a trigger is held its guide must be drawn even if the game has collapsed / hidden it (out of combat,
-- HUD auto-hide): force it visible, and give the game its own visibility back when the trigger is let go.
local forced_vis = {}   -- "skills" / "consumables" -> { o = widget, v = the game's visibility }
local function force_shown(key, o, on)
    local f = forced_vis[key]
    if on then
        if o and visible(o) == false then
            if f == nil or f.o ~= o then
                local ok, v = pcall(function() return o:GetVisibility() end)
                forced_vis[key] = { o = o, v = ok and v or 1 }
            end
            guide_call(o, "SetVisibility", 4)   -- SelfHitTestInvisible: drawn, no clicks
        end
    elseif f ~= nil then
        forced_vis[key] = nil
        -- only if it still shows our value (the game may have changed it meanwhile: keep the game's choice)
        if valid(f.o) then
            local ok, v = pcall(function() return f.o:GetVisibility() end)
            if ok and v == 4 then guide_call(f.o, "SetVisibility", f.v) end
        end
    end
end

local last = { skill = nil, consume = nil, csel = -1, cass = false }
local prompt_check = 0.0
local rescan_now = false
local last_pawn = nil
local pawn_check = 0.0
local function guides_tick(delta)
    if guide_err.off then return end
    -- drop references to widgets that no longer exist (level change / cockpit rebuilt) until the next scan
    if W.fguide and not valid(W.fguide) then W.fguide = nil; rescan_now = true; log_line("[sao_hud] skills guide gone (level change?) - rescanning") end
    if W.dguide and not valid(W.dguide) then W.dguide = nil; rescan_now = true; log_line("[sao_hud] consumables guide gone (level change?) - rescanning") end
    local w, h = ui_size()
    local sk = fresh("SAO_SKILL")
    local cs = fresh("SAO_CONSUME")
    local sk_on, cs_on = sk ~= nil, cs ~= nil
    marker_check = marker_check - delta

    -- sword skills (right trigger): the guide itself, then the three used circles in one row
    local fb = guide_base.skills
    force_shown("skills", W.fguide, sk_on and fb ~= nil)
    if W.fguide and fb then
        -- the guide itself stays drawn (it also holds the interact / jump / dodge action icons and the partner
        -- gauges): only the six skill circles are hidden while the right trigger is not held
        guide_call(W.fguide, "SetRenderOpacity", 1.0)
        if not sk_on then
            for _, nm in ipairs(SLOT_ORDER) do
                guide_call(W.sk[nm], "SetRenderOpacity", 0.0)
                guide_call(W.key[nm], "SetRenderOpacity", 0.0)
            end
        end
        if fb.dirty or sk_on ~= last.skill then
            fb.dirty = false
            apply_scale(W.fguide, fb.rule, "skills")
            set_translation(W.fguide, fb.dx, fb.dy, "skills")
        end
        if sk_on then
            if sk_on ~= last.skill then log_line("[sao_hud] skills shown (grip + trigger)"); row_log = 2 end
            local used = {}
            for _, nm in ipairs(skill_order) do used[nm] = true end
            -- the circles and their glyphs are GridSlots (all in cell 0,0) placed by their Nudge: read the nudges,
            -- put the used circles in one horizontal row around their average, glyph (marker) on the circle
            local cx, cy, np = 0.0, 0.0, 0
            if config.skill_arrows.row then
                for n, nm in ipairs(skill_order) do
                    local no = orig_nudge(W.sk[nm])
                    if no then cx = cx + no[1]; cy = cy + no[2]; np = np + 1 end
                end
            end
            local row_ok = np == #skill_order and np > 0
            if row_ok then cx, cy = cx / np, cy / np end
            local gapv = math.max(config.skill_arrows.gap or 130, 160)
            local row_dx = {}
            for n, nm in ipairs(skill_order) do
                row_dx[n] = { 0.0, 0.0 }
                if row_ok then
                    local tx, ty = cx + (n - (np + 1) / 2) * gapv, cy
                    set_nudge(W.sk[nm], tx, ty)
                    set_nudge(W.key[nm], tx, ty)
                end
                guide_call(W.sk[nm], "SetRenderTranslation", make_vec2(0.0, 0.0))
                guide_call(W.sk[nm], "SetRenderOpacity", 1.0)
                guide_call(W.key[nm], "SetRenderOpacity", 1.0)   -- the marker circle (the game fades it with shift)
                local tint = (sk.sel == n) and { 0.2, 0.55, 1.0 } or { 1.0, 1.0, 1.0 }
                guide_call(W.sk[nm], "SetColorAndOpacity", make_color(tint[1], tint[2], tint[3], 1.0))
            end
            for _, nm in ipairs(SLOT_ORDER) do
                if not used[nm] then
                    guide_call(W.sk[nm], "SetRenderOpacity", 0.0)
                    guide_call(W.key[nm], "SetRenderOpacity", 0.0)
                end
            end
            if marker_check <= 0.0 or sk_on ~= last.skill then skill_markers(row_dx) end
        end
    end
    last.skill = sk_on

    -- consumables (left trigger): big in the middle, arrows for the hand directions, hovered = blue, change item = green
    local db = guide_base.consumables
    force_shown("consumables", W.dguide, cs_on and db ~= nil)
    if W.dguide and db then
        guide_call(W.dguide, "SetRenderOpacity", cs_on and 1.0 or 0.0)
        if cs_on then
            local ui = config.consume_ui or {}
            set_translation(W.dguide, db.dx + (ui.dx or 0.25) * w, db.dy - (ui.dy or 0.28) * h, "consumables")
            apply_scale(W.dguide, { scale = ui.scale or 2.0, pivot_x = db.rule.pivot_x, pivot_y = db.rule.pivot_y }, "consumables")
            if cs_on ~= last.consume then log_line("[sao_hud] consumables shown (left trigger)") end
            if cs_on ~= last.consume or marker_check <= 0.0 or cs.sel ~= last.csel or (cs.assigned == true) ~= last.cass then
                last.csel, last.cass = cs.sel, cs.assigned == true
                for n, nm in ipairs(CONSUME_NAMES) do
                    local col = { 0.5, 0.5, 0.5 }
                    if n == cs.sel then col = cs.assigned and { 0.3, 1.0, 0.45 } or { 0.2, 0.55, 1.0 } end
                    guide_call(W.ckey[nm], "SetColorAndOpacity", make_color(col[1], col[2], col[3], 1.0))
                    guide_call(W.ckey[nm], "SetRenderOpacity", 1.0)
                end
                consume_markers()
            end
        elseif cs_on ~= last.consume or db.dirty then
            db.dirty = false
            set_translation(W.dguide, db.dx, db.dy, "consumables")
            apply_scale(W.dguide, db.rule, "consumables")
            last.csel = -1
        end
    end
    last.consume = cs_on
    if marker_check <= 0.0 then marker_check = 0.3 end

    -- interaction prompt for the motion module: is the game's "interact (X)" icon shown?
    prompt_check = prompt_check - delta
    if prompt_check <= 0.0 then
        prompt_check = 0.2
        local acc = child(W.fguide, "AccessIcon")
        if acc then
            local v = visible(acc)
            _G.SAO_PROMPT = { access = v, t = os.clock() }
            if v ~= last.access then last.access = v; log_line("[sao_hud] interact (X) icon " .. (v and "shown" or "hidden")) end
        else
            _G.SAO_PROMPT = nil
            if W.fguide then log_once("no_access", "[sao_hud] FaceButtonGuide.AccessIcon not readable: X hold will press X") end
        end
    end
end

local function tick(engine, delta)
    delta = delta or 0.0
    local okg, errg = pcall(guides_tick, delta)
    if not okg then log_error("guides_tick", errg) end
    local okf, errf = pcall(skill_feedback)
    if not okf then log_error("skill_feedback", errf) end
    local okw, errw = pcall(weapon_tick, delta)
    if not okw then log_error("weapon_tick", errw) end
    elapsed = elapsed + delta
    local interval = (W.fguide and W.dguide) and SCAN_INTERVAL_FOUND or SCAN_INTERVAL
    pawn_check = pawn_check + delta
    if pawn_check >= 1.0 and not rescan_now then
        pawn_check = 0.0
        -- level change / respawn: a different hero pawn means a rescan now (cheap check, once per second)
        local okp, addr = pcall(function() local p = uevr.api:get_local_pawn(0); return p and p:get_address() or 0 end)
        if okp and addr ~= last_pawn then
            if last_pawn ~= nil then rescan_now = true end
            last_pawn = addr
        end
    end
    if elapsed < interval and not rescan_now then return end
    elapsed = 0.0
    rescan_now = false
    local ok_cfg, err_cfg = pcall(reload_config_if_changed)
    if not ok_cfg then log_error("reload_config", err_cfg) end
    local ok, err = pcall(scan)
    if not ok then log_error("scan", err) end
    local okb, errb = pcall(rebuild_skill_slots)
    if not okb then log_error("rebuild_skill_slots", errb) end
end

-- ---------------------------------------------------------------------------
-- UEVR overlay: tune positions live and save them
-- ---------------------------------------------------------------------------
local function draw_ui()
    imgui.text("SAO Echoes of Aincrad - HUD layout")
    imgui.separator()
    imgui.text("Sword-skill arrows (shown while the right grip AND trigger are held)")
    local sa = config.skill_arrows
    local ch1, v1 = imgui.checkbox("Skill arrows##sa_en", sa.enabled); if ch1 then sa.enabled = v1; save_config() end
    local ch2, v2 = imgui.checkbox("Circles side by side##sa_row", sa.row); if ch2 then sa.row = v2; save_config() end
    if imgui.button("Next arrow image (" .. tostring(sa.texture) .. "/" .. #ARROW_TEXTURES .. ")##sa_tex") then
        sa.texture = sa.texture % #ARROW_TEXTURES + 1; marker_check = 0.0; save_config(); log_line("[sao_hud] arrow texture now " .. tostring(ARROW_TEXTURES[sa.texture]) .. ", base angle " .. sa.base_angle .. " deg")
    end
    imgui.same_line()
    if imgui.button("Next dot image (" .. tostring(sa.dot) .. "/" .. #DOT_TEXTURES .. ")##sa_dot") then
        sa.dot = sa.dot % #DOT_TEXTURES + 1; marker_check = 0.0; save_config()
    end
    if imgui.button("Turn arrows 45 deg (if they look crooked)##sa_rot") then
        sa.base_angle = (sa.base_angle + 45) % 360; marker_check = 0.0; save_config(); log_line("[sao_hud] arrow base angle now " .. sa.base_angle .. " deg, texture " .. tostring(ARROW_TEXTURES[sa.texture]))
    end
    local ch3, v3 = imgui.slider_float("Circle gap##sa_gap", sa.gap, 60, 260); if ch3 then sa.gap = v3; save_config() end
    local ch5, v5 = imgui.slider_float("Arrow spread##sa_sp", sa.spread, 0, 50); if ch5 then sa.spread = v5; marker_check = 0.0; save_config() end
    local ch4, v4 = imgui.slider_float("Arrow size##sa_sc", sa.scale, 0.5, 2.5); if ch4 then sa.scale = v4; marker_check = 0.0; save_config() end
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
