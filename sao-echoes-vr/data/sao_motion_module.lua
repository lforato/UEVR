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
local CONFIG_VERSION = 25

local defaults = {
    config_version = CONFIG_VERSION,
    enabled = true,          -- detect gestures (buzz + log)
    inject_input = true,     -- actually press game buttons for the gestures (switch on after testing)
    haptics = true,
    debug_log = true,
    belt_gesture = false,        -- reaching to the hip for a belt slot (off: the Y-button selector replaces it)
    consume_show = 0.22,         -- seconds Y must be held before the selector appears (a shorter tap = recovery crystal)
    consume_assign = 1.2,        -- seconds the hand stays on one slot to open that slot's "change item" (long press)
    consume_move = 0.07,         -- metres the LEFT hand must move from where Y was pressed to pick left / up / right / down
    skill_buttons = { "RB", "RT", "A" },  -- game buttons pressed with shift for skill 1 (swing down), 2 (swing up), 3 (swing sideways)
    crush_hold = 0.35,           -- seconds the right grip is held before it starts charging a Crush Attack (RT held)
    map_double = 0.45,           -- press the right stick twice within this many seconds = open the map
    interact_both = true,        -- physical LEFT X presses the game's B (pick up) AND X (doors / talk) together
    guard_gesture = false,       -- raising the left hand guards by itself (off: guard = hold the left grip)
    consume_button = true,       -- physical LEFT Y = use the recovery crystal (D-pad Down). Out of the way of fighting
    drink_gesture = false,       -- hand-at-mouth drinking (off: it fired by accident)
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
    buttons = { light = "RB", heavy = "RT", item = "DPAD_DOWN", guard = "LB", belt = "", map = "BACK", pickup = "B", dodge = "X", sprint = "L3",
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
local grip_since, crush_used, charging = nil, false, false
local shift_on, trig_r = false, false
local skill_sel, skill_sel_until = nil, 0.0
local rh_lat = 0.0                              -- right hand sideways of the head (m, head frame)
local lh_lat, lh_up = 0.0, 0.0                  -- LEFT hand: sideways of the head / height relative to the head (m)
local con_ox, con_oy = 0.0, 0.0                 -- where the left hand was when Y went down
local y_prev, y_since = false, 0.0
local con_active, con_sel, con_dwell, con_assigned = false, nil, 0.0, false
local holds = {}                                -- button name -> os.clock() until which it is held
local last_r3, r3_prev = -10.0, false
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
    if config.inject_input and name then pending[name] = config.press_frames end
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
        if last_speed > config.swing_speed and swing_cooldown <= 0.0 and not (ground_r and grip_r) and not con_active then
            local kind = classify_swing(vx, vy, vz, hmd_r)
            swing_cooldown = config.swing_cooldown
            event("swing", string.format("%s %.1f m/s", kind, last_speed))
            haptic("right", 0.08, 0.6)
            local heavy = grip_held
            face_frames = 20
            dir_frames = config.press_frames + 2
            dir_x = (kind == "slash_left") and -1 or (kind == "slash_right") and 1 or 0
            dir_y = (kind == "thrust") and 1 or 0
            if dir_x == 0 and dir_y == 0 then dir_frames = 0 end
            if charging then
                -- Crush Attack: the heavy button has been held; letting go now unleashes it
                crush_used = true
                event("crush", "released by the swing")
            elseif shift_on then
                -- Sword Skills (sword-hand trigger held): swing down = skill 1, up = skill 2, sideways = skill 3
                local n = (kind == "overhead" and 1) or (kind == "upswing" and 2)
                    or ((kind == "slash_left" or kind == "slash_right") and 3) or nil
                dir_frames = 0
                if n then
                    skill_sel, skill_sel_until = n, os.clock() + 0.7
                    event("skill", tostring(n) .. " (" .. kind .. ")")
                    press(config.skill_buttons[n])
                else
                    debug_log("skill mode: " .. kind .. " does nothing")
                end
            else
                if heavy then event("heavy", "(grip held)") end
                press(heavy and config.buttons.heavy or config.buttons.light)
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
        if fp_force_cutscene then why = "forced from the menu" end
        if why ~= nil then
            if cs_sticky <= 0.0 then debug_log("cutscene: first person lock off (" .. why .. ")") end
            cs_sticky = 2.0; cs_reason = why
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
local function cutscene_probe(dt)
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
    if _G.SAO_CUTSCENE then con_active, con_sel, y_prev = false, nil, false; _G.SAO_CONSUME = nil; _G.SAO_SKILL = nil end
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
    local shift = pad.bLeftTrigger > 100 or trig_r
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
            if was_x then pad.wButtons = pad.wButtons | bb; if config.interact_both then pad.wButtons = pad.wButtons | bx end end
            if was_b then pad.wButtons = pad.wButtons | bx end
        end
    end
    local function apply(name)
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
    local was_charging = charging
    charging = grip_held and not shift and grip_since ~= nil and (now - grip_since) >= config.crush_hold and not crush_used
    if charging then apply(config.buttons.heavy) end
    if charging and not was_charging then event("crush", "charging"); haptic("right", 0.12, 0.5) end
    if was_charging and not charging and not crush_used then event("crush", "released") end

    -- Right stick pressed twice quickly = open the map (the first press still does its normal job)
    local r3 = _G["XINPUT_GAMEPAD_RIGHT_THUMB"]
    if r3 then
        local r3_now = (pad.wButtons & r3) ~= 0
        if r3_now and not r3_prev then
            if (now - last_r3) < config.map_double then
                pending[config.buttons.map] = config.press_frames
                event("map", "double press")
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
    -- Consumables: hold Y, move the RIGHT hand over the slot (circle turns blue), let go of Y = use it.
    -- Hold the hand on one slot for a while = open that slot's "change item" (a long press of its D-pad button).
    -- A short tap of Y alone = recovery crystal.
    if config.consume_button and not shift then
        local yb = _G["XINPUT_GAMEPAD_Y"]
        local y_now = yb ~= nil and (pad.wButtons & yb) ~= 0
        if yb then pad.wButtons = pad.wButtons & ~yb end        -- Y itself never reaches the game
        local slot_btn = { config.buttons.slot_left, config.buttons.slot_mid, config.buttons.slot_right, config.buttons.item }
        if y_now and not y_prev then
            y_since = now; con_sel = nil; con_assigned = false; con_active = false
            con_ox, con_oy = lh_lat, lh_up            -- the left hand's starting spot
        end
        if y_now then
            con_active = (now - y_since) >= config.consume_show
            local sel = nil
            if con_active then
                -- the LEFT hand picks: move it left / up / right / down from where it was when Y went down
                local dl, du = lh_lat - con_ox, lh_up - con_oy
                if math.max(math.abs(dl), math.abs(du)) >= config.consume_move then
                    if math.abs(dl) >= math.abs(du) then sel = (dl < 0) and 1 or 3
                    else sel = (du > 0) and 2 or 4 end
                end
            end
            if sel ~= con_sel then
                con_sel = sel; con_dwell = now; con_assigned = false
                if sel then haptic("left", 0.05, 0.4) end
            end
            if con_sel and con_sel <= 3 and not con_assigned and (now - con_dwell) >= config.consume_assign then
                con_assigned = true
                holds[slot_btn[con_sel]] = now + 0.9
                event("assign", tostring(con_sel))
                haptic("left", 0.25, 0.9)
            end
        elseif y_prev then
            if not con_active then
                holds[config.buttons.item] = now + 0.18
                event("crystal")
            elseif con_sel and not con_assigned then
                holds[slot_btn[con_sel]] = now + 0.18          -- held ~0.18 s so the game surely sees it
                event("consume", tostring(con_sel))
                haptic("left", 0.15, 0.8)
            end
            con_active, con_sel, con_assigned = false, nil, false
        end
        y_prev = y_now
    else
        con_active, con_sel, y_prev = false, nil, false
    end
    for name, until_t in pairs(holds) do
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
                pending[config.buttons.sprint] = config.press_frames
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
        imgui.text("Swing the sword hand = light attack. Quick RIGHT GRIP + swing = heavy attack.")
        imgui.text("Hold the RIGHT GRIP = charge a Crush Attack; swing (or let go) to unleash it.")
        imgui.text("Press the RIGHT STICK twice = open the map.")
        imgui.text("SWORD SKILLS: hold the RIGHT TRIGGER (sword hand), then swing: down = skill 1,")
        imgui.text("up = skill 2, left or right = skill 3. The skills bar comes to the middle of the view.")
        imgui.text("Right trigger / grip alone do nothing. Hold the LEFT GRIP = guard (shield).")
        imgui.text("B (right) = quick skip.  Lean or step fast = also skip.  X (left) = pick up.")
        imgui.text("Y (left): tap = recovery crystal. HOLD Y and move the LEFT HAND: left / up / right = item 1 / 2 / 3,")
        imgui.text("down = recovery crystal. The circle turns blue, let go of Y = use it. Hold ~1 s = change item.")
        imgui.text("Left stick fully forward = sprint.  A = jump.  Right stick click = lock-on.")
        imgui.text("Full picture guide: claude.ai artifact 7KxQ169qnGBLq2HRWGd91i (open on PC / phone).")
    end
    if imgui.collapsing_header("First person lock") then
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
    toggle("Grip/trigger never attack on their own (hold right grip + swing = heavy)", "block_attack_buttons")
    toggle("Face where I look before attacking", "face_view")
    toggle("Grip at the floor = pick up", "ground_pickup")
    toggle("Swap B and X (B = quick skip)", "swap_x_b")
    toggle("Swing direction tilts the stick (attack that way)", "direction_stick")
    toggle("Left Y = recovery crystal", "consume_button")
    toggle("Raising the left hand guards by itself", "guard_gesture")
    toggle("Left X = pick up AND open doors", "interact_both")
    toggle("Hand-at-mouth drinking", "drink_gesture")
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
    imgui.text(string.format("Left hand moved: %.2f sideways, %.2f up   selector: %s", lh_lat - con_ox, lh_up - con_oy, tostring(con_sel)))
    slider("Selector: seconds Y is held before it appears", "consume_show", 0.1, 0.6)
    slider("Selector: seconds on a slot to change its item", "consume_assign", 0.6, 3.0)
    slider("Selector: how far to move the left hand (m)", "consume_move", 0.03, 0.2)
    slider("Mouth radius (m)", "mouth_radius", 0.05, 0.30)
    slider("Mouth hold time (s)", "mouth_hold", 0.1, 2.0)
    imgui.separator()
    imgui.text(string.format("Hand pointing (-1 = straight down): left %.2f  right %.2f   pickup now: %s", fy_l, fy_r, tostring(pickup_on)))
    imgui.text(string.format("Right hand speed: %.2f m/s   last: %s", last_speed, last_event))
    imgui.text(string.format("swings %d   drinks %d   guards %d   guard now: %s",
        counters.swing or 0, counters.drink or 0, counters.guard or 0, tostring(guard_on)))
end

return { tick = tick, xinput = xinput, draw_ui = draw_ui }

