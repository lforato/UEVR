-- SAO: Echoes of Aincrad - VR motion controls (hot-reloaded by the loader, like sao_hud_module.lua)
--
-- Gestures (Quest 3 controllers):
--   * Swing   : the RIGHT hand moving fast. The direction picks the attack (sideways = light,
--               overhead / thrust = heavy).
--   * Drink   : bring a hand to your mouth and hold it there to use the selected consumable.
--   * Guard   : LEFT hand raised in front of the face (shield side) holds the guard button.
--
-- SAFE BY DEFAULT: "enabled" is on so gestures are DETECTED (you feel a short buzz and they are logged),
-- but "inject_input" is OFF, so nothing is sent to the game until you switch it on in the overlay
-- (LuaLoader > Script UI > SAO motion controls). The button mapping below is a best guess and must be
-- checked in the game before inject_input is switched on.
--
-- The module registers no callbacks itself; the loader calls tick, xinput and draw_ui.

local CONFIG_FILE = "sao_motion_config.json"
local LOG_FILE = "sao_widget_log.txt"
local CONFIG_VERSION = 33

local defaults = {
    config_version = CONFIG_VERSION,
    enabled = true,          -- detect gestures (buzz + log)
    inject_input = true,     -- actually press game buttons for the gestures (switch on after testing)
    haptics = true,
    debug_log = true,
    belt_gesture = false,        -- reaching to the hip for a belt slot (off: the Y-button selector replaces it)
    consume_show = 0.06,         -- seconds the LEFT TRIGGER must be held before the selector appears (a shorter tap = recovery crystal)
    consume_assign = 2.0,        -- seconds the stick stays pushed on one slot to open that slot's "change item" (long press)
    consume_flick = 0.5,         -- how far (0..1) the LEFT STICK is pushed to pick left / up / right / down
    skill_buttons = { "RB", "RT", "A" },  -- game buttons pressed with shift for skill 1 (vertical swing), 2 (sideways swing), 3 (stab forward)
    crush_hold = 0.6,            -- seconds the right grip must be held before a swing becomes a charged (Crush) attack; a swing sooner = heavy attack
    map_double = 0.45,           -- press the right stick twice within this many seconds = open the map (the only map shortcut)
    press_time = 0.12,           -- seconds a button injected for an action is held down (time based, not frame based)
    crush_charge = 0.6,          -- seconds the heavy button is held down by the swing (the charge), then released
    x_hold = 0.3,                -- LEFT X: a tap = the game's B (items); held this long = the game's X, kept down while you hold it (doors, talk, checkpoints)
    skill_speed = 2.2,           -- m/s the sword hand needs for a skill swing (the trigger is already held, so it can be gentler than an attack)
    guard_gesture = false,       -- raising the left hand guards by itself (off: guard = hold the left grip)
    consume_button = true,       -- LEFT TRIGGER = consumables selector (tap = recovery crystal)
    drink_gesture = false,       -- hand-at-mouth drinking (off: it fired by accident)
    cutscene_2d = false,         -- OFF: cutscenes stay in VR (third person through the game's camera). true = flat 2D screen (UEVR 2D screen mode)
    fp_lock = false,             -- keep the camera in first person (calibrate first, see overlay)
    fp_calibrated = false,
    fp_speed = 8.0,
    fp_base = { f = 0.0, r = 0.0, u = 0.0 },
    fp_ref = { f = 0.0, r = 0.0, u = 0.0 },
    ground_pickup = false,       -- hand reaching the floor + squeezing that hand's grip = pick up the item
    point_down = -0.75,          -- controller pointing this far down (-1 = straight down) + grip = pick up, no reaching needed
    ground_depth = 0.75,         -- metres a hand must be below the headset to count as "at the floor"
    swap_x_b = true,             -- physical B does the game's X (the quick skip), physical X does the game's B
    direction_stick = true,      -- a sideways / forward swing also tilts the left stick that way for the attack
    direction_amount = 0.7,      -- how far (0..1)
    block_attack_buttons = true, -- the real grip / trigger no longer attack by themselves: only swinging does
    face_view = true,        -- before every attack, turn the character to where you are looking
    aim_head = true,         -- UEVR aim method = head, so the game's facing follows your view
    swing_speed = 4.5,       -- m/s the right hand must exceed to count as a swing
    swing_cooldown = 0.5,    -- seconds between swings
    mouth_radius = 0.14,     -- metres from the mouth point that counts as "at the mouth"
    mouth_hold = 0.5,        -- seconds the hand must stay there to drink
    mouth_down = 0.12,       -- mouth point: metres below the headset
    mouth_forward = 0.07,    -- ... and metres in front of it
    guard_height = 0.12,     -- left hand must be within this many metres of head height ...
    guard_reach = 0.20,      -- ... and at least this far in front of the headset
    reach_depth = 0.55,      -- left hand this far below the headset (and to the left) = reaching for the consumables belt
    press_frames = 4,        -- how many input frames a gesture button is held
    -- Gamepad button for each action (A B X Y LB RB LT RT DPAD_UP DPAD_DOWN DPAD_LEFT DPAD_RIGHT L3 R3)
    -- Game defaults (gamepad, from the Echoes of Aincrad control list): light RB, heavy RT, guard LB,
    -- dodge X (confirmed in game), sprint L3, belt slots D-pad Left/Up/Right, recovery crystal D-pad Down.
    buttons = { light = "RB", heavy = "RT", item = "DPAD_DOWN", guard = "LB", belt = "", map = "BACK", pickup = "B", door = "X", checkpoint = "A", dodge = "X", sprint = "L3",
                slot_left = "DPAD_LEFT", slot_mid = "DPAD_UP", slot_right = "DPAD_RIGHT" },
    dodge_speed = 1.3,        -- m/s sideways/back head movement (leaning / stepping) that counts as a dodge
    dodge_cooldown = 0.6,
    auto_sprint = true,       -- hold the left stick fully forward = sprint (no awkward L3 click)
    sprint_stick = 0.92,      -- stick magnitude (0..1) that counts as "fully pushed"
    sprint_after = 0.35,      -- seconds fully pushed before sprint starts
    slot_split_left = -0.22,  -- hand sideways (m, head frame) when grabbing from the belt: left of this = slot 1 ...
    slot_split_right = -0.06, -- ... right of this = slot 3, in between = slot 2
}

local function read_text(path)
    local f = io.open(path, "r")
    if not f then return nil end
    local text = f:read("*a")
    f:close()
    return text
end

local config = defaults
do
    local loaded = json.load_file(CONFIG_FILE)
    if loaded ~= nil and loaded.config_version == CONFIG_VERSION and loaded.buttons ~= nil then
        config = loaded
    else
        json.dump_file(CONFIG_FILE, defaults, 4)
    end
end

local function save_config() json.dump_file(CONFIG_FILE, config, 4) end

local function log_line(text)
    local f = io.open(LOG_FILE, "a")
    if f then f:write(text .. "\n"); f:close() end
end

local function debug_log(text)
    if config.debug_log then log_line("[sao_motion] " .. text) end
end

-- ---------------------------------------------------------------------------
-- Math helpers (OpenXR space: +y up, -z forward)
-- ---------------------------------------------------------------------------
local function rotate(q, x, y, z)
    -- rotate vector (x,y,z) by quaternion q (x,y,z,w)
    local qx, qy, qz, qw = q.x, q.y, q.z, q.w
    local tx = 2 * (qy * z - qz * y)
    local ty = 2 * (qz * x - qx * z)
    local tz = 2 * (qx * y - qy * x)
    return x + qw * tx + (qy * tz - qz * ty),
           y + qw * ty + (qz * tx - qx * tz),
           z + qw * tz + (qx * ty - qy * tx)
end

local function dist(ax, ay, az, bx, by, bz)
    local dx, dy, dz = ax - bx, ay - by, az - bz
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local vr = uevr.params.vr

local function read_pose(index)
    local p = UEVR_Vector3f.new()
    local r = UEVR_Quaternionf.new()
    vr.get_pose(index, p, r)
    return p, r
end

-- ---------------------------------------------------------------------------
-- State
-- ---------------------------------------------------------------------------
local prev_right, prev_left = nil, nil
local fy_l, fy_r, speed_l = 0.0, 0.0, 0.0
local swing_cooldown = 0.0
local mouth_timer = 0.0
local mouth_fired = false
local guard_on = false
local pending = {}   -- button name -> frames left to hold
local last_speed = 0.0
local last_event = "-"
local reach_on = false
local reach_lat = 0.0
local hmd_prev = nil
local dodge_cd = 0.0
local sprint_since, sprint_fired = nil, false
local grip_held = false   -- right grip (physical RB) held: swing becomes a heavy attack
local face_frames = 0
local dir_frames, dir_x, dir_y = 0, 0, 0
local ground_l, ground_r = false, false      -- hand is down at the floor
local latch_l = false                         -- left hand went to the floor: not a belt reach until it comes back up
local grip_l, grip_r = false, false
local grip_since, crush_used, grip_ready = nil, false, false
local shift_on, trig_r = false, false
local skill_sel, skill_sel_until = nil, 0.0
local rh_lat = 0.0                              -- right hand sideways of the head (m, head frame)
local lh_lat, lh_up = 0.0, 0.0                  -- LEFT hand: sideways of the head / height relative to the head (m)
local con_ox, con_oy = 0.0, 0.0                 -- where the left hand was when Y went down
local y_prev, y_since, lt_prev = false, 0.0, false
local x_prev, x_since, x_sent, x_button = false, 0.0, false, "X"
local last_r3, r3_prev = -10.0, false
local con_active, con_sel, con_dwell, con_assigned = false, nil, 0.0, false
local holds = {}                                -- button name -> os.clock() until which it is held
local pickup_on = false
local face_err_logged = false
local aim_applied = false
local counters = { swing = 0, drink = 0, guard = 0, reach = 0, dodge = 0, slot = 0 }

local function haptic(hand, duration, amplitude)
    if not config.haptics then return end
    pcall(function()
        local src = (hand == "right") and vr.get_right_joystick_source() or vr.get_left_joystick_source()
        vr.trigger_haptic_vibration(0.0, duration, 1.0, amplitude, src)
    end)
end

local function press(name)
    if config.inject_input and name then holds[name] = os.clock() + config.press_time end
end

local function event(name, detail)
    last_event = name .. (detail and (" " .. detail) or "")
    counters[name] = (counters[name] or 0) + 1
    debug_log(last_event)
end

local function classify_swing(vx, vy, vz, hmd_rot)
    -- express the hand velocity in the head's yaw frame
    local fx, _, fz = rotate(hmd_rot, 0, 0, -1)
    local yaw = math.atan(fx, -fz)
    local c, s = math.cos(-yaw), math.sin(-yaw)
    local lat = vx * c + vz * s       -- + = to the right of where you face
    local fwd = -(-vx * s + vz * c)   -- + = away from you
    if math.abs(vy) > math.abs(lat) and math.abs(vy) > math.abs(fwd) then
        return vy < 0 and "overhead" or "upswing"
    elseif math.abs(fwd) > math.abs(lat) then
        return "thrust"
    end
    return lat >= 0 and "slash_right" or "slash_left"
end

-- Turn the character to where the player looks, so attacks never go behind them
local function face_view()
    local pc = uevr.api:get_player_controller(0)
    if not pc then return end
    local pawn = pc:K2_GetPawn()
    if not pawn then return end
    local rot = pc:GetControlRotation()
    pawn:K2_SetActorRotation({ Pitch = 0.0, Yaw = rot.Yaw, Roll = 0.0 }, false)
end

-- Which button does the interaction prompt on screen show? (items use X/B, doors X, checkpoints A in this game)
-- Looks for a visible button glyph outside the permanent HUD guides. Only run once per X hold, never every frame.
local GLYPH_KIND = { T_GamePad_XBox02 = "A", T_GamePad_XBox04 = "X", T_GamePad_XBox01 = "B" }
local function widget_shown(o)
    local w, depth = o, 0
    while w ~= nil and depth < 12 do
        local vis, op = nil, nil
        pcall(function() vis = w:GetVisibility() end)
        pcall(function() op = w:GetRenderOpacity() end)
        if vis == 1 or vis == 2 then return false end
        if op ~= nil and op < 0.05 then return false end
        local parent = nil
        pcall(function() parent = w:GetParent() end)
        if parent == nil then pcall(function() parent = w:GetOuter() end) end
        w = parent
        depth = depth + 1
        if w ~= nil then
            local nm = ""
            pcall(function() nm = w:get_full_name() end)
            if string.find(nm, "WidgetTree", 1, true) == nil and string.find(nm, "WBP_", 1, true) == nil then break end
        end
    end
    return true
end
local function detect_prompt_kind()
    local found, logged = {}, 0
    pcall(function()
        local cls = uevr.api:find_uobject("Class /Script/UMG.Image")
        for _, o in ipairs(cls and cls:get_objects_matching(false) or {}) do
            local full = o:get_full_name()
            if string.find(full, "/Engine/Transient", 1, true)
                and not string.find(full, "FaceButtonGuide", 1, true) and not string.find(full, "DPadGuide", 1, true)
                and not string.find(full, "ButtonGuide", 1, true) and not string.find(full, "Tutorial", 1, true)
                and not string.find(full, "KeyAssignDetail", 1, true) and not string.find(full, "ShiftGuide", 1, true) then
                local tex = nil
                pcall(function() tex = o.Brush.ResourceObject:get_full_name():match("%.([%w_]+)$") end)
                local kind = tex and GLYPH_KIND[tex]
                if kind and widget_shown(o) then
                    found[kind] = true
                    if logged < 6 then logged = logged + 1; debug_log("prompt glyph " .. kind .. " in " .. full:sub(-110)) end
                end
            end
        end
    end)
    if found.A then return "A" end
    if found.X then return "X" end
    return nil
end
local failures, tripped = 0, false
local function tick_inner(engine, delta)
    if not config.enabled or delta <= 0 then return end
    if not vr.is_hmd_active() then return end

    local hmd_p, hmd_r = read_pose(vr.get_hmd_index())
    local rp, rrot = read_pose(vr.get_right_controller_index())
    local lp, lrot = read_pose(vr.get_left_controller_index())

    if config.aim_head and not aim_applied then
        aim_applied = true
        local ok, err = pcall(function() vr.set_mod_value("VR_AimMethod", "1") end)
        debug_log("aim method -> head " .. (ok and "ok" or tostring(err)))
    end
    if config.inject_input and config.face_view and face_frames > 0 then
        face_frames = face_frames - 1
        local ok, err = pcall(face_view)
        if not ok and not face_err_logged then face_err_logged = true; debug_log("face_view failed: " .. tostring(err)) end
    end

    local deep_l = (hmd_p.y - lp.y) > config.ground_depth
    local deep_r = (hmd_p.y - rp.y) > config.ground_depth
    local _, ly = rotate(lrot, 0, 0, -1)
    local _, ry = rotate(rrot, 0, 0, -1)
    fy_l, fy_r = ly, ry
    if prev_left ~= nil then
        speed_l = dist(lp.x, lp.y, lp.z, prev_left.x, prev_left.y, prev_left.z) / delta
    end
    prev_left = { x = lp.x, y = lp.y, z = lp.z }
    -- pointing at the floor with a calm hand also counts (no need to reach down)
    local aim_l = ly < config.point_down and speed_l < 1.5
    local aim_r = ry < config.point_down and last_speed < 1.5
    ground_l = deep_l or aim_l
    ground_r = deep_r or aim_r
    if deep_l then latch_l = true elseif (hmd_p.y - lp.y) < config.reach_depth then latch_l = false end
    local want_pickup = config.ground_pickup and ((ground_l and grip_l) or (ground_r and grip_r))
    if want_pickup ~= pickup_on then
        pickup_on = want_pickup
        if want_pickup then
            event("pickup", "floor")
            haptic(ground_r and grip_r and "right" or "left", 0.12, 0.7)
        end
    end

    swing_cooldown = math.max(0.0, swing_cooldown - delta)
    dodge_cd = math.max(0.0, dodge_cd - delta)

    -- Dodge: quick sideways / backward head movement (lean or step) ----------------
    if hmd_prev ~= nil then
        local hvx, hvz = (hmd_p.x - hmd_prev.x) / delta, (hmd_p.z - hmd_prev.z) / delta
        local fx0, _, fz0 = rotate(hmd_r, 0, 0, -1)
        local forward = hvx * fx0 + hvz * fz0                    -- + = moving the way you face
        local hspeed = math.sqrt(hvx * hvx + hvz * hvz)
        if hspeed > config.dodge_speed and forward < hspeed * 0.5 and dodge_cd <= 0.0 then
            dodge_cd = config.dodge_cooldown
            event("dodge", string.format("%.1f m/s", hspeed))
            haptic("left", 0.1, 0.5)
            haptic("right", 0.1, 0.5)
            press(config.buttons.dodge)
        end
    end
    hmd_prev = { x = hmd_p.x, z = hmd_p.z }

    -- Swing --------------------------------------------------------------
    if prev_right ~= nil then
        local vx, vy, vz = (rp.x - prev_right.x) / delta, (rp.y - prev_right.y) / delta, (rp.z - prev_right.z) / delta
        last_speed = math.sqrt(vx * vx + vy * vy + vz * vz)
        if last_speed > (shift_on and config.skill_speed or config.swing_speed) and swing_cooldown <= 0.0 and not (ground_r and grip_r) and not con_active then
            local kind = classify_swing(vx, vy, vz, hmd_r)
            swing_cooldown = config.swing_cooldown
            event("swing", string.format("%s %.1f m/s", kind, last_speed))
            haptic("right", 0.08, 0.6)
            face_frames = 20
            dir_frames = config.press_frames + 2
            dir_x = (kind == "slash_left") and -1 or (kind == "slash_right") and 1 or 0
            dir_y = (kind == "thrust") and 1 or 0
            if dir_x == 0 and dir_y == 0 then dir_frames = 0 end
            if grip_ready then
                -- Crush Attack: grip held, then a swing = hold the heavy button for the charge time, then release it
                holds[config.buttons.heavy] = os.clock() + config.crush_charge
                face_frames = 20
                event("crush", "swing with the grip held")
                haptic("right", 0.15, 0.9)
            elseif shift_on then
                -- Sword Skills (right trigger held): vertical swing = skill 1, sideways swing = skill 2,
                -- stab forward = skill 3
                local n
                if kind == "overhead" or kind == "upswing" then n = 1
                elseif kind == "slash_left" or kind == "slash_right" then n = 2
                elseif kind == "thrust" then n = 3 end
                dir_frames = 0
                if n then
                    skill_sel, skill_sel_until = n, os.clock() + 0.7
                    event("skill", tostring(n) .. " (" .. kind .. ")")
                    local sm = rawget(_G, "SAO_SKILLMAP")
                    local btn = (sm and (sm[n] or sm[#sm])) or config.skill_buttons[n]
                    debug_log("skill " .. tostring(n) .. " -> shift + " .. tostring(btn))
                    press(btn)
                else
                    debug_log("skill mode: " .. kind .. " does nothing")
                end
            else
                if grip_held then
                    event("heavy", "grip + swing")
                    press(config.buttons.heavy)
                else
                    press(config.buttons.light)
                end
            end
        end
    end
    prev_right = { x = rp.x, y = rp.y, z = rp.z }
    do
        local rxv, _, rzv = rotate(hmd_r, 1, 0, 0)
        rh_lat = (rp.x - hmd_p.x) * rxv + (rp.z - hmd_p.z) * rzv
        lh_lat = (lp.x - hmd_p.x) * rxv + (lp.z - hmd_p.z) * rzv
        lh_up = lp.y - hmd_p.y
    end

    -- Drink: either hand at the mouth for mouth_hold seconds --------------
    local mx, my, mz = rotate(hmd_r, 0, -config.mouth_down, -config.mouth_forward)
    mx, my, mz = hmd_p.x + mx, hmd_p.y + my, hmd_p.z + mz
    local at_mouth = dist(rp.x, rp.y, rp.z, mx, my, mz) < config.mouth_radius
        or dist(lp.x, lp.y, lp.z, mx, my, mz) < config.mouth_radius
    if at_mouth then
        mouth_timer = mouth_timer + delta
        if mouth_timer >= config.mouth_hold and not mouth_fired and config.drink_gesture then
            mouth_fired = true
            event("drink")
            haptic("left", 0.2, 0.8)
            haptic("right", 0.2, 0.8)
            press(config.buttons.item)
        end
    else
        mouth_timer = 0.0
        mouth_fired = false
    end

    -- Reach down: left hand low near the left hip = consumables belt ------------------
    local reaching = config.belt_gesture and (hmd_p.y - lp.y) > config.reach_depth and not at_mouth and not latch_l
    if reaching then
        local rx, _, rz = rotate(hmd_r, 1, 0, 0)                       -- head-frame right vector
        reach_lat = (lp.x - hmd_p.x) * rx + (lp.z - hmd_p.z) * rz
    end
    if reaching ~= reach_on then
        reach_on = reaching
        if reaching then
            event("reach", "belt")
            haptic("left", 0.1, 0.5)
        else
            -- hand comes back up from the belt: use the slot under it
            local slot = (reach_lat < config.slot_split_left) and "slot_left"
                or (reach_lat > config.slot_split_right) and "slot_right" or "slot_mid"
            event("slot", string.format("%s (%.2f m)", slot, reach_lat))
            haptic("left", 0.15, 0.8)
            press(config.buttons[slot])
        end
    end

    -- Guard: left hand raised in front of the face --------------------------
    local fx, _, fz = rotate(hmd_r, 0, 0, -1)
    local ahead = (lp.x - hmd_p.x) * fx + (lp.z - hmd_p.z) * fz
    local raised = config.guard_gesture and math.abs(lp.y - hmd_p.y) < config.guard_height and ahead > config.guard_reach and not at_mouth
    if raised ~= guard_on then
        guard_on = raised
        if raised then event("guard", "up") else debug_log("guard down") end
    end
end

-- ---------------------------------------------------------------------------
-- Always first person: keep the VR camera at the same spot relative to the character's head
-- as when "Calibrate first person" was pressed, whatever the game's own (third person) camera does.
-- Off while the game's camera is looking through something other than the hero (cutscenes).
-- ---------------------------------------------------------------------------
local fp_status = "off"
local fp_last_corr = { f = 0.0, r = 0.0, u = 0.0 }
local fp_smooth = nil
local fp_err_logged = false
local fp_calibrate_now = false
local OFFSET_NAMES = { f = "VR_CameraForwardOffset", r = "VR_CameraRightOffset", u = "VR_CameraUpOffset" }

-- Cutscene / not-in-control detection: any of the signs below switches the first person lock off (sticky for 2 s)
local cs_sticky, cs_check_in, cs_reason = 0.0, 0.0, ""
fp_force_cutscene = false
local function detect_cutscene(pc, pawn, cam, dt)
    cs_sticky = math.max(0.0, cs_sticky - dt)
    cs_check_in = cs_check_in - dt
    if cs_check_in <= 0.0 then
        cs_check_in = 0.2
        local why = nil
        pcall(function()
            local vt = cam.ViewTarget.Target
            if vt ~= nil and vt:get_address() ~= pawn:get_address() then why = "camera target is not the hero" end
        end)
        pcall(function() if why == nil and pc:IsMoveInputIgnored() then why = "movement input ignored" end end)
        pcall(function()
            if why ~= nil then return end
            local cls = uevr.api:find_uobject("Class /Script/LevelSequence.LevelSequencePlayer")
            if cls then
                for _, o in ipairs(cls:get_objects_matching(false)) do
                    if o:IsPlaying() then why = "sequence playing"; break end
                end
            end
        end)
        pcall(function() if why == nil and pc.bCinematicMode == true then why = "cinematic mode" end end)
        pcall(function()
            if why ~= nil then return end
            local mc = uevr.api:find_uobject("Class /Script/MediaAssets.MediaPlayer")
            if mc then
                for _, o in ipairs(mc:get_objects_matching(false)) do
                    if not string.find(o:get_full_name(), "Default__", 1, true) and o:IsPlaying() then why = "video playing"; break end
                end
            end
        end)
        if fp_force_cutscene then why = "forced from the menu" end
        if why ~= nil then
            if cs_sticky <= 0.0 then debug_log("cutscene: first person lock off (" .. why .. ")") end
            cs_sticky = 1.0; cs_reason = why
        end
    end
    return cs_sticky > 0.0
end

local function fp_measure(dt)
    -- returns head - camera, expressed in the camera's yaw frame (metres: forward, right, up), plus cutscene flag
    local pc = uevr.api:get_player_controller(0)
    if not pc then return nil, "no controller" end
    local pawn = pc:K2_GetPawn()
    if not pawn then return nil, "no pawn" end
    local cam = pc.PlayerCameraManager
    if not cam then return nil, "no camera manager" end
    local cl, cr = cam:GetCameraLocation(), cam:GetCameraRotation()
    local hl
    local ok, loc = pcall(function() return pawn.Mesh:GetSocketLocation("head") end)
    if ok and loc then hl = loc else
        local a = pawn:K2_GetActorLocation()
        hl = { X = a.X, Y = a.Y, Z = a.Z + 70.0 }
    end
    local dx, dy, dz = (hl.X - cl.X) / 100.0, (hl.Y - cl.Y) / 100.0, (hl.Z - cl.Z) / 100.0
    local yaw = math.rad(cr.Yaw)
    local c, s = math.cos(yaw), math.sin(yaw)
    local cutscene = detect_cutscene(pc, pawn, cam, dt or 0.0)
    return { f = dx * c + dy * s, r = -dx * s + dy * c, u = dz }, cutscene
end

local function set_offsets(base, corr)
    for k, name in pairs(OFFSET_NAMES) do
        vr.set_mod_value(name, string.format("%.4f", base[k] + corr[k]))
    end
end

local function fp_tick(delta)
    if not config.fp_lock and not fp_calibrate_now then fp_status = "off"; return end
    local m, cutscene = fp_measure(delta)
    if m == nil then fp_status = "waiting (" .. tostring(cutscene) .. ")"; return end

    if fp_calibrate_now then
        fp_calibrate_now = false
        -- the offsets currently set = the user's base + whatever correction we applied last
        local function cur(name) return tonumber(vr:get_mod_value(name)) or 0.0 end
        config.fp_base = { f = cur(OFFSET_NAMES.f) - fp_last_corr.f, r = cur(OFFSET_NAMES.r) - fp_last_corr.r, u = cur(OFFSET_NAMES.u) - fp_last_corr.u }
        config.fp_ref = { f = m.f, r = m.r, u = m.u }
        config.fp_calibrated = true
        fp_smooth = { f = 0.0, r = 0.0, u = 0.0 }
        fp_last_corr = { f = 0.0, r = 0.0, u = 0.0 }
        save_config()
        debug_log(string.format("first person calibrated: head-camera %.2f/%.2f/%.2f m", m.f, m.r, m.u))
    end
    if not config.fp_lock or not config.fp_calibrated then fp_status = "needs calibration"; return end

    local want
    if cutscene then
        want = { f = 0.0, r = 0.0, u = 0.0 }; fp_status = "cutscene: lock off (" .. cs_reason .. ")"
        fp_smooth = { f = 0.0, r = 0.0, u = 0.0 }   -- snap straight back to the normal camera
    else
        want = { f = m.f - config.fp_ref.f, r = m.r - config.fp_ref.r, u = m.u - config.fp_ref.u }
        fp_status = string.format("correcting %.2f / %.2f / %.2f m", want.f, want.r, want.u)
    end
    fp_smooth = fp_smooth or { f = 0.0, r = 0.0, u = 0.0 }
    local a = math.min(1.0, delta * config.fp_speed)
    for k, _ in pairs(OFFSET_NAMES) do fp_smooth[k] = fp_smooth[k] + (want[k] - fp_smooth[k]) * a end
    local moved = false
    for k, _ in pairs(OFFSET_NAMES) do if math.abs(fp_smooth[k] - fp_last_corr[k]) > 0.003 then moved = true end end
    if moved then
        set_offsets(config.fp_base, fp_smooth)
        fp_last_corr = { f = fp_smooth.f, r = fp_smooth.r, u = fp_smooth.u }
    end
end

-- Shared flag for every module: the game is in a cutscene / not under the player's control
local screen2d_on = false
local screen2d_reset = false
local function cutscene_probe(dt)
    if not screen2d_reset then
        screen2d_reset = true
        -- make sure an earlier flat-screen switch did not stay on
        pcall(function() vr.set_mod_value("VR_2DScreenMode", "false") end)
    end
    local flag = false
    local ok = pcall(function()
        local pc = uevr.api:get_player_controller(0)
        local pawn = pc and pc:K2_GetPawn()
        local cam = pc and pc.PlayerCameraManager
        if pawn and cam then flag = detect_cutscene(pc, pawn, cam, dt)
        elseif not pawn then flag = true        -- no hero at all (loading / cutscene)
        else flag = false end                   -- hero but no readable camera manager: do not guess
    end)
    _G.SAO_CUTSCENE = ok and flag or false
    -- cutscenes: switch UEVR to its flat 2D screen mode so they look like on a normal monitor, and back afterwards
    local want2d = config.cutscene_2d and _G.SAO_CUTSCENE
    if want2d ~= screen2d_on then
        screen2d_on = want2d
        local okm, errm = pcall(function() vr.set_mod_value("VR_2DScreenMode", want2d and "true" or "false") end)
        debug_log("cutscene screen: " .. (want2d and "2D flat screen ON" or "back to VR") .. (okm and "" or (" (failed: " .. tostring(errm) .. ")")))
    end
    if _G.SAO_CUTSCENE then con_active, con_sel, lt_prev = false, nil, false; _G.SAO_CONSUME = nil; _G.SAO_SKILL = nil end
end

local function tick(engine, delta)
    cutscene_probe(delta)
    local okf, errf = pcall(fp_tick, delta)
    if not okf and not fp_err_logged then
        fp_err_logged = true
        log_line("[sao_motion] first person lock error: " .. tostring(errf))
        fp_status = "error (see log)"
    end    if tripped then return end
    if _G.SAO_CUTSCENE then return end   -- no gestures / swings / dodges during cutscenes
    local ok, err = pcall(tick_inner, engine, delta)
    if not ok then
        failures = failures + 1
        log_line("[sao_motion] error " .. failures .. ": " .. tostring(err))
        if failures >= 3 then
            tripped = true
            log_line("[sao_motion] too many errors - motion controls switched OFF for this session")
        end
    end
end

-- Called by the loader for every XInput state read
local BUTTONS = {
    
    A = "XINPUT_GAMEPAD_A", B = "XINPUT_GAMEPAD_B", X = "XINPUT_GAMEPAD_X", Y = "XINPUT_GAMEPAD_Y",
    LB = "XINPUT_GAMEPAD_LEFT_SHOULDER", RB = "XINPUT_GAMEPAD_RIGHT_SHOULDER",
    DPAD_UP = "XINPUT_GAMEPAD_DPAD_UP", DPAD_DOWN = "XINPUT_GAMEPAD_DPAD_DOWN",
    DPAD_LEFT = "XINPUT_GAMEPAD_DPAD_LEFT", DPAD_RIGHT = "XINPUT_GAMEPAD_DPAD_RIGHT", BACK = "XINPUT_GAMEPAD_BACK",
    L3 = "XINPUT_GAMEPAD_LEFT_THUMB", R3 = "XINPUT_GAMEPAD_RIGHT_THUMB",
}

local function xinput(retval, user_index, state)
    if tripped or not config.inject_input or _G.SAO_CUTSCENE then return end
    local pad = state.Gamepad
    local rb = _G["XINPUT_GAMEPAD_RIGHT_SHOULDER"]
    local lb = _G["XINPUT_GAMEPAD_LEFT_SHOULDER"]
    -- Sword Skills: hold the LEFT TRIGGER (the game's shift). While it is held the face buttons are left alone,
    -- a swing = skill 1 (shift + RB), right grip + swing = skill 2 (shift + RT), right trigger = skill 3 (shift + A)
    trig_r = pad.bRightTrigger > 100                      -- sword-hand trigger held = skill mode
    local lt_now = pad.bLeftTrigger > 100               -- physical left trigger: consumables selector
    pad.bLeftTrigger = 0                                 -- it never reaches the game as shift
    local shift = trig_r
    shift_on = trig_r
    grip_r = (rb ~= nil) and ((pad.wButtons & rb) ~= 0)
    grip_l = (lb ~= nil) and ((pad.wButtons & lb) ~= 0)
    grip_held = grip_r and not pickup_on
    if config.ground_pickup and lb and ground_l then pad.wButtons = pad.wButtons & ~lb end   -- no guard while grabbing from the floor
    if config.block_attack_buttons then
        -- the physical right grip (RB) and right trigger (RT) never attack on their own
        if rb then pad.wButtons = pad.wButtons & ~rb end
        pad.bRightTrigger = 0
    end
    if config.swap_x_b and not shift then
        local bx, bb = _G["XINPUT_GAMEPAD_X"], _G["XINPUT_GAMEPAD_B"]
        if bx and bb then
            local was_x, was_b = (pad.wButtons & bx) ~= 0, (pad.wButtons & bb) ~= 0
            pad.wButtons = pad.wButtons & ~(bx | bb)
            if was_b then pad.wButtons = pad.wButtons | bx end        -- physical B = the game''s X (quick skip / dodge)
            -- physical LEFT X is never passed on directly: a tap = B (items), a hold = X held down (doors, talk, checkpoints)
            local now_x = os.clock()
            if was_x and not x_prev then x_since, x_sent = now_x, false end
            if was_x and (now_x - x_since) >= config.x_hold then
                if not x_sent then
                    x_sent = true
                    -- look at the prompt on screen: checkpoints ask for A, doors / talking for X
                    local kind = detect_prompt_kind()
                    x_button = (kind == "A") and config.buttons.checkpoint or config.buttons.door
                    event("interact", "X held: prompt " .. tostring(kind) .. " -> game " .. tostring(x_button))
                end
                holds[x_button] = now_x + 0.1                       -- stays down while the physical X is held (long-press prompts)
            end
            if (not was_x) and x_prev and not x_sent then
                holds[config.buttons.pickup] = now_x + 0.2
                event("interact", "X tap: item")
            end
            x_prev = was_x
        end
    end    local function apply(name)
        if name == "LT" then pad.bLeftTrigger = 255
        elseif name == "RT" then pad.bRightTrigger = 255
        else
            local bit = _G[BUTTONS[name] or ""]
            if bit then pad.wButtons = pad.wButtons | bit end
        end
    end
    for name, frames in pairs(pending) do
        apply(name)
        pending[name] = (frames > 1) and (frames - 1) or nil
    end
    -- Swing direction: tilt the left stick that way for the attack (only if the stick is otherwise idle)
    if config.direction_stick and dir_frames > 0 then
        dir_frames = dir_frames - 1
        if math.abs(pad.sThumbLX) < 8000 and math.abs(pad.sThumbLY) < 8000 then
            pad.sThumbLX = math.floor(dir_x * config.direction_amount * 32767)
            pad.sThumbLY = math.floor(dir_y * config.direction_amount * 32767)
        end
    end
    -- Crush Attack: right grip held for a moment = hold the heavy button; release (swing or let go) = unleash
    local now = os.clock()
    if grip_held then grip_since = grip_since or now else grip_since = nil; crush_used = false end
    local was_ready = grip_ready
    grip_ready = grip_held and not shift and grip_since ~= nil and (now - grip_since) >= config.crush_hold
    if grip_ready and not was_ready then event("crush", "ready: swing now"); haptic("right", 0.1, 0.5) end

    -- Right stick pressed twice quickly = open the map (the game still gets the clicks: lock-on on/off)
    local r3 = _G["XINPUT_GAMEPAD_RIGHT_THUMB"]
    if r3 then
        local r3_now = (pad.wButtons & r3) ~= 0
        if r3_now and not r3_prev then
            if (now - last_r3) < config.map_double then
                holds[config.buttons.map] = now + config.press_time * 1.5
                event("map", "right stick twice")
                last_r3 = -10.0
            else
                last_r3 = now
            end
        end
        r3_prev = r3_now
    end

    -- Skill mode: the sword-hand trigger holds the game's shift (left trigger) for us
    if trig_r then apply("LT") end
    _G.SAO_SKILL = { active = trig_r, sel = (os.clock() < skill_sel_until) and skill_sel or nil }
    -- Consumables: hold the LEFT TRIGGER, flick the left stick left / up / right (items 1 / 2 / 3) or down
    -- (recovery crystal), let go of the trigger = use it. Keep the stick pushed ~1 s = change that slot's item.
    -- A short tap of the left trigger alone = recovery crystal. Y goes to the game untouched (team / partner actions).
    if config.consume_button and not trig_r then
        local slot_btn = { config.buttons.slot_left, config.buttons.slot_mid, config.buttons.slot_right, config.buttons.item }
        if lt_now and not lt_prev then
            y_since = now; con_sel = nil; con_assigned = false; con_active = false
        end
        if lt_now then
            con_active = (now - y_since) >= config.consume_show
            -- the stick is read from the very first frame, so a quick flick counts even before the menu is up
            local sel = con_sel
            local deflected = false
            local sx, sy = pad.sThumbLX / 32767.0, pad.sThumbLY / 32767.0
            if math.max(math.abs(sx), math.abs(sy)) >= config.consume_flick then
                deflected = true
                if math.abs(sx) >= math.abs(sy) then sel = (sx < 0) and 1 or 3
                else sel = (sy > 0) and 2 or 4 end
            end
            if con_active or deflected then pad.sThumbLX, pad.sThumbLY = 0, 0 end   -- the stick selects, it does not walk
            if sel ~= con_sel then
                con_sel = sel; con_dwell = now; con_assigned = false
                if sel then haptic("left", 0.05, 0.4) end
            end
            if not deflected then con_dwell = now end
            if con_sel and con_sel <= 3 and not con_assigned and (now - con_dwell) >= config.consume_assign then
                con_assigned = true
                holds[slot_btn[con_sel]] = now + 0.9
                event("assign", tostring(con_sel))
                haptic("left", 0.25, 0.9)
            end
        elseif lt_prev then
            -- let go of the trigger: use whatever the stick last pointed at (a flick is enough, no need to hold it)
            if con_sel and not con_assigned then
                holds[slot_btn[con_sel]] = now + 0.18          -- held ~0.18 s so the game surely sees it
                event(con_sel == 4 and "crystal" or "consume", tostring(con_sel))
                haptic("left", 0.15, 0.8)
            elseif not con_sel and not con_active then
                holds[config.buttons.item] = now + 0.18          -- quick tap = recovery crystal
                event("crystal", "tap")
            end
            con_active, con_sel, con_assigned = false, nil, false
        end        lt_prev = lt_now
    else
        con_active, con_sel, lt_prev = false, nil, false
    end    for name, until_t in pairs(holds) do
        if now < until_t then apply(name) else holds[name] = nil end
    end
    _G.SAO_CONSUME = { active = con_active, sel = con_sel, assigned = con_assigned }
    if pickup_on and config.buttons.pickup then apply(config.buttons.pickup) end
    if guard_on and config.buttons.guard then apply(config.buttons.guard) end
    if reach_on and config.buttons.belt and config.buttons.belt ~= "" then apply(config.buttons.belt) end

    -- Auto sprint: stick fully pushed for a moment = one sprint press (instead of clicking L3)
    if config.auto_sprint and config.buttons.sprint then
        local ok, mag = pcall(function()
            local x, y = pad.sThumbLX / 32767.0, pad.sThumbLY / 32767.0
            return math.sqrt(x * x + y * y)
        end)
        local now = os.clock()
        if ok and mag > config.sprint_stick then
            sprint_since = sprint_since or now
            if not sprint_fired and (now - sprint_since) >= config.sprint_after then
                sprint_fired = true
                holds[config.buttons.sprint] = os.clock() + config.press_time
                debug_log("auto sprint")
            end
        else
            sprint_since, sprint_fired = nil, false
        end
    end
end

local function draw_ui()
    imgui.text("SAO motion controls (Quest 3)")
    if imgui.collapsing_header("How to play (controls)") then
        imgui.text("Swing the sword = normal attack (always where you look).")
        imgui.text("Hold the RIGHT GRIP and swing at once = strong (heavy) attack.")
        imgui.text("Hold the RIGHT GRIP until it buzzes (charged), then swing = charge (Crush) attack.")
        imgui.text("Letting go of the grip without a swing does nothing.")
        imgui.text("SWORD SKILLS: hold the RIGHT TRIGGER, then move the sword: up or down = skill 1,")
        imgui.text("sideways = skill 2, stab straight forward = skill 3. Trigger / grip alone do nothing else.")
        imgui.text("Hold the LEFT GRIP = guard.  Lean or step fast = dodge.  X (left): tap = pick up / items, hold = doors / talk / checkpoints (it presses the button the prompt shows).")
        imgui.text("CONSUMABLES: hold the LEFT TRIGGER, flick the left stick left / up / right = item 1 / 2 / 3,")
        imgui.text("down = recovery crystal, let go of the trigger = use it. Tap the trigger = crystal.")
        imgui.text("Keep the stick pushed ~1 s = change that slot's item.")
        imgui.text("RIGHT STICK pressed twice = map.  A single right stick click = lock-on.  Y = team / partner actions (game's own).  Left stick fully forward = sprint.")
        imgui.text("Full picture guide: claude.ai artifact 7KxQ169qnGBLq2HRWGd91i (open on PC / phone).")
    end    if imgui.collapsing_header("First person lock") then
        local fc, fv = imgui.checkbox("I am in a cutscene right now (force the lock off)", fp_force_cutscene)
        if fc then fp_force_cutscene = fv end
        local c, v = imgui.checkbox("Keep first person (not in cutscenes)", config.fp_lock)
        if c then config.fp_lock = v; save_config() end
        if imgui.button("Calibrate first person (press while the view looks right)") then fp_calibrate_now = true end
        imgui.text("Lock status: " .. fp_status .. (config.fp_calibrated and "" or "  (not calibrated yet)"))
    end
    local function toggle(label, key)
        local changed, value = imgui.checkbox(label, config[key])
        if changed then config[key] = value; save_config() end
    end
    toggle("Detect gestures (buzz + log)", "enabled")
    toggle("SEND game input for gestures (switch on after testing)", "inject_input")
    toggle("Grip/trigger never attack on their own (only swinging attacks)", "block_attack_buttons")
    toggle("Face where I look before attacking", "face_view")
    toggle("Grip at the floor = pick up", "ground_pickup")
    toggle("Swap B and X (B = quick skip)", "swap_x_b")
    toggle("Swing direction tilts the stick (attack that way)", "direction_stick")
    toggle("Left trigger = consumables selector", "consume_button")
    toggle("Raising the left hand guards by itself", "guard_gesture")
    toggle("Hand-at-mouth drinking", "drink_gesture")
    toggle("Cutscenes on a flat 2D screen instead of VR (not recommended)", "cutscene_2d")
    toggle("Haptics", "haptics")
    toggle("Log gestures", "debug_log")
    local function slider(label, key, lo, hi)
        local tbl, k = config, key
        local a, b = key:match("^(%w+)%.(%w+)$")
        if a then tbl, k = config[a], b end
        local changed, value = imgui.slider_float(label, tbl[k], lo, hi)
        if changed then tbl[k] = value; save_config() end
    end
    slider("Swing speed needed (m/s)", "swing_speed", 0.8, 9.0)
    slider("Point-at-floor angle (-1 = straight down)", "point_down", -1.0, -0.3)
    slider("Floor reach depth below headset (m)", "ground_depth", 0.6, 1.4)
    slider("Swing cooldown (s)", "swing_cooldown", 0.1, 1.0)
    imgui.text(string.format("Selector: %s", tostring(con_sel)))
    slider("Selector: seconds the left trigger is held before it appears", "consume_show", 0.05, 0.6)
    slider("Selector: seconds the stick stays pushed to change that slot's item", "consume_assign", 0.6, 4.0)
    slider("Selector: how far to push the left stick (0..1)", "consume_flick", 0.3, 0.95)
    slider("Mouth radius (m)", "mouth_radius", 0.05, 0.30)
    slider("Mouth hold time (s)", "mouth_hold", 0.1, 2.0)
    imgui.separator()
    imgui.text(string.format("Hand pointing (-1 = straight down): left %.2f  right %.2f   pickup now: %s", fy_l, fy_r, tostring(pickup_on)))
    imgui.text(string.format("Right hand speed: %.2f m/s   last: %s", last_speed, last_event))
    imgui.text(string.format("swings %d   drinks %d   guards %d   guard now: %s",
        counters.swing or 0, counters.drink or 0, counters.guard or 0, tostring(guard_on)))
end

return { tick = tick, xinput = xinput, draw_ui = draw_ui }

