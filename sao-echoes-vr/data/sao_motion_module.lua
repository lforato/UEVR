-- SAO: Echoes of Aincrad - VR motion controls + first person camera (hot-reloaded by the loader)
--
-- The module registers no callbacks itself; the loader calls tick, xinput and draw_ui.
--
-- Safety rules used everywhere in this file:
--   * no enumeration of UObjects at all (no get_objects_matching): only the player controller, its pawn and
--     its camera manager are touched, a few times per second at most for the state checks;
--   * every engine call is inside pcall; each feature has its own error counter and switches itself off
--     (logged once) after a few errors, without disabling the rest of the mod.

local CONFIG_FILE = "sao_motion_config.json"
local LOG_FILE = "sao_widget_log.txt"
local CONFIG_VERSION = 34

local defaults = {
    config_version = CONFIG_VERSION,
    enabled = true,              -- read the controllers (gestures)
    inject_input = true,         -- press game buttons for the gestures
    haptics = true,
    debug_log = true,
    consume_button = true,       -- LEFT TRIGGER = consumables selector
    consume_move = 0.07,         -- metres the LEFT HAND moves (left / up / right / down) to pick a consumable
    consume_tap = 0.35,          -- a trigger press shorter than this with no hand movement = recovery crystal
    consume_assign = 2.0,        -- seconds the hand stays in one direction = open that slot's "change item"
    skill_buttons = { "RB", "RT", "A" },  -- fallback buttons (with shift) for skill 1 / 2 / 3 if the HUD has not reported the equipped slots
    crush_charge = 0.6,          -- RIGHT TRIGGER + swing = posture-break attack: seconds the heavy button is held down
    skill_pre = 0.12,            -- skill sequence: shift (LT) alone this long before the skill button ...
    skill_hold = 0.25,           -- ... the skill button held this long ...
    skill_post = 0.10,           -- ... then shift released this long after the button
    map_double = 0.45,           -- right stick pressed twice within this many seconds = map
    press_time = 0.12,           -- seconds an injected button stays down
    x_hold = 0.3,                -- LEFT X: tap = items (game B), held this long = interact (doors / talk / checkpoints)
    skill_speed = 4.5,           -- UNUSED (kept for old configs): every attack uses swing_speed
    skill_sector = 50,           -- degrees either side of straight down (skill 1) / straight up (skill 2); the rest = skill 3
    swing_speed = 6.0,           -- m/s needed for an attack swing (fires at swing_speed / eagerness)
    strong_speed = 4.5,          -- UNUSED (kept for old configs): every attack uses swing_speed
    swing_cooldown = 0.5,        -- UNUSED (kept for old configs): swings re-arm by speed (rearm_ratio) + rearm_gap
    rearm_ratio = 0.6,           -- a new attack is armed once the hand slows below this part of swing_speed (or reverses)
    rearm_gap = 0.1,             -- ... and at least this many seconds after the last attack
    attack_press = 0.15,         -- seconds an attack button stays down (longer automatically when the game runs slow)
    eagerness = 1.2,             -- Attack eagerness: >1 = fires earlier (threshold / eagerness; acceleration onset too)
    onset_accel = 45.0,          -- m/s^2: a hand already at 70% of the threshold and accelerating this hard fires now
    swap_x_b = true,             -- physical B = game X (dodge / quick skip), physical X = tap/hold logic above
    direction_stick = true,      -- a sideways / forward swing also tilts the left stick that way for the attack
    direction_amount = 0.7,
    block_attack_buttons = true, -- the real grip / trigger never attack by themselves: only swinging does
    face_view = true,            -- before every attack, turn the character to where you are looking
    aim_head = true,             -- UEVR aim method = head
    press_frames = 4,
    buttons = { light = "RB", heavy = "RT", item = "DPAD_DOWN", map = "BACK", pickup = "B", door = "X", checkpoint = "A",
                dodge = "X", sprint = "L3", slot_left = "DPAD_LEFT", slot_mid = "DPAD_UP", slot_right = "DPAD_RIGHT" },
    dodge_speed = 1.3,           -- m/s sideways/back head movement (leaning / stepping) that counts as a dodge
    dodge_cooldown = 0.6,
    auto_sprint = true,          -- left stick fully forward = sprint
    sprint_stick = 0.92,
    sprint_after = 0.35,
    -- First person camera: the VR camera sits at the hero's eyes all the time, cutscenes included.
    fp_lock = true,
    fp_pin = true,               -- primary: pin the view to the head in UEVR's stereo view hook (fallback: camera offsets)
    fp_eye_forward = 12.0,       -- cm in front of the head bone (so the hero's own head is behind the camera)
    fp_eye_up = 6.0,             -- cm above the head bone
    fp_cut_forward = 28.0,       -- cutscenes: cm in front of the head bone (the hero's head is shown there, stay outside it)
    fp_cut_up = 6.0,             -- cutscenes: cm above the head bone
    fp_cutscene_yaw = true,      -- while the game looks through another camera (cutscenes / talk), keep the view direction steady
    fp_yaw_sign = 1,             -- flip (-1) if cutscene cameras turn your view the WRONG way twice as fast
    fp_cut_roomscale_off = true, -- cutscenes: UEVR roomscale movement off (it moved the sequence-driven hero, which
                                 -- snapped back: leaning looked mirrored); the head offset moves the view instead
    fp_mirror_fix = false,       -- fallback: invert the sideways head offset during cutscenes
    fp_cut_hold_yaw = true,      -- cutscenes: view yaw set ONCE from the hero's facing (re-set only on a hard cut)
    fp_cut_aim_off = true,       -- cutscenes: UEVR 'aim modifies control rotation' off (head turn -> pawn -> view loop)
    fp_turn_fix = false,         -- fallback: invert head TURNING in cutscenes
}

local config = defaults
do
    local loaded = json.load_file(CONFIG_FILE)
    if loaded ~= nil and loaded.config_version == CONFIG_VERSION and loaded.buttons ~= nil then
        config = loaded
        for k, v in pairs(defaults) do if config[k] == nil then config[k] = v end end
        if config.scheme ~= 2 then
            -- new controls (grip / trigger / grip+trigger): skills as permissive as a normal attack
            config.scheme = 2
            config.skill_speed = config.swing_speed
            config.crush_hold = nil
            pcall(json.dump_file, CONFIG_FILE, config, 4)
        end
    else
        json.dump_file(CONFIG_FILE, defaults, 4)
    end
end

local function save_config() pcall(json.dump_file, CONFIG_FILE, config, 4) end

local function log_line(text)
    local f = io.open(LOG_FILE, "a")
    if f then f:write(text .. "\n"); f:close() end
end

local function debug_log(text)
    if config.debug_log then log_line("[sao_motion] " .. text) end
end

-- Camera diagnostics: always written, rate limited per key (interval in s); suppressed lines are counted
local cam_log_state = {}
local function cam_log(key, interval, text)
    local now = os.clock()
    local s = cam_log_state[key]
    if s == nil then s = { t = -1000.0, skipped = 0 }; cam_log_state[key] = s end
    if (now - s.t) < interval then s.skipped = s.skipped + 1; return end
    local extra = s.skipped > 0 and string.format(" (+%d similar)", s.skipped) or ""
    s.t, s.skipped = now, 0
    log_line("[sao_motion] cam: " .. text .. extra)
end

-- Per-feature circuit breaker: 5 errors -> that feature is switched off (logged once with the reason)
local breaker = {}
local function guarded(name, fn, ...)
    local b = breaker[name]
    if b == nil then b = { errors = 0, off = false }; breaker[name] = b end
    if b.off then return nil end
    local ok, res = pcall(fn, ...)
    if not ok then
        b.errors = b.errors + 1
        log_line("[sao_motion] " .. name .. " error " .. b.errors .. ": " .. tostring(res))
        if b.errors >= 5 then
            b.off = true
            log_line("[sao_motion] " .. name .. " switched OFF after 5 errors (the rest of the mod keeps running)")
        end
        return nil
    end
    return res
end

-- ---------------------------------------------------------------------------
-- Math helpers (OpenXR space: +y up, -z forward)
-- ---------------------------------------------------------------------------
local function rotate(q, x, y, z)
    local qx, qy, qz, qw = q.x, q.y, q.z, q.w
    local tx = 2 * (qy * z - qz * y)
    local ty = 2 * (qz * x - qx * z)
    local tz = 2 * (qx * y - qy * x)
    return x + qw * tx + (qy * tz - qz * ty),
           y + qw * ty + (qz * tx - qx * tz),
           z + qw * tz + (qx * ty - qy * tx)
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
local prev_right = nil
local swing_cooldown = 0.0
local last_speed = 0.0
local last_event = "-"
local hmd_prev = nil
local dodge_cd = 0.0
local sprint_since, sprint_fired = nil, false
local grip_held = false
local face_frames = 0
local dir_frames, dir_x, dir_y = 0, 0, 0
local grip_r = false
local grip_since, grip_ready = nil, false
local shift_on, trig_r = false, false
local skill_sel, skill_sel_until = nil, 0.0
local skill_mode = false                         -- right grip AND right trigger held = sword skills (game shift)
-- one skill = a timed sequence: shift alone, then shift + button, then shift alone, then nothing.
-- While it runs nothing else is sent (no dodge / guard / stick / attack), so the game sees a clean combo.
local skill_seq = nil                            -- { t0, n, btn, kind }
local function seq_running(now) return skill_seq ~= nil and (now - skill_seq.t0) < (config.skill_pre + config.skill_hold + config.skill_post) end
local skill_tries = 0
local lh_lat, lh_up = 0.0, 0.0                  -- LEFT hand: sideways of the head / height relative to the head (m, head frame)
local lh_valid = false
local con_ox, con_oy = 0.0, 0.0                 -- where the left hand was when the left trigger went down
local con_since, lt_prev = 0.0, false
local con_active, con_sel, con_dwell, con_assigned = false, nil, 0.0, false
local x_prev, x_since, x_sent, x_button = false, 0.0, false, "X"
local last_r3, r3_prev = -10.0, false
local holds = {}                                -- button name -> os.clock() until which it is held
local aim_applied = false
local counters = { swing = 0, dodge = 0 }

local function haptic(hand, duration, amplitude)
    if not config.haptics then return end
    pcall(function()
        local src = (hand == "right") and vr.get_right_joystick_source() or vr.get_left_joystick_source()
        vr.trigger_haptic_vibration(0.0, duration, 1.0, amplitude, src)
    end)
end

local function press(name)
    if config.inject_input and name and name ~= "" then holds[name] = os.clock() + config.press_time end
end

local function event(name, detail)
    last_event = name .. (detail and (" " .. detail) or "")
    counters[name] = (counters[name] or 0) + 1
    debug_log(last_event)
end

local function classify_swing(vx, vy, vz, hmd_rot)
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

-- ---------------------------------------------------------------------------
-- Attacks: the swing engine. Sampled in the engine tick AND in every controller poll (more samples, and a
-- swing seen in a poll is injected in that same poll). Fires on the FIRST sample over swing_speed (rising
-- edge), re-arms when the hand slows down / reverses (combos back and forth), buffers one swing that comes
-- while the previous attack is still being pressed. The modifiers alone decide the attack type.
-- ---------------------------------------------------------------------------
local swing = { samples = {}, armed = true, fire_t = -10.0, dvx = 0.0, dvy = 0.0, dvz = 0.0, buffered = nil, frame_dt = 1 / 60, count = 0 }
local atk_dbg = { decision = "-", speed = 0.0, grip = false, trig = false, angle = nil, t_cross = nil, inj = nil, btn = nil }
local function attack_press_time()
    return math.max(config.attack_press or 0.15, 4.0 * swing.frame_dt)   -- at least ~4 game frames
end
local function attack_busy(now)
    if seq_running(now) then return true end
    local h1, h2 = holds[config.buttons.light], holds[config.buttons.heavy]
    return (h1 ~= nil and now < h1) or (h2 ~= nil and now < h2)
end
local HAPTIC = { light = { 0.04, 0.45 }, strong = { 0.10, 0.9 }, break_ = { 0.22, 0.7 }, skill = { 0.14, 1.0 } }
local function fire_attack(a, now)
    -- a = { vx, vy, vz, hmd_r, speed, grip, trig, t_cross }
    local kind = classify_swing(a.vx, a.vy, a.vz, a.hmd_r)
    counters.swing = (counters.swing or 0) + 1
    face_frames = 20
    dir_frames = config.press_frames + 2
    dir_x = (kind == "slash_left") and -1 or (kind == "slash_right") and 1 or 0
    dir_y = (kind == "thrust") and 1 or 0
    if dir_x == 0 and dir_y == 0 then dir_frames = 0 end
    local dur = attack_press_time()
    local dec, btn, ang, hp
    if a.grip and a.trig then
        -- Sword Skill: ALWAYS one of the three, chosen by direction in the (sideways, vertical) plane of the
        -- head (forward part ignored): -90 = straight down, +90 = up; three sectors cover the whole circle
        local fx, _, fz = rotate(a.hmd_r, 0, 0, -1)
        local yaw = math.atan(fx, -fz)
        local lat = a.vx * math.cos(-yaw) + a.vz * math.sin(-yaw)
        local half = math.max(5.0, math.min(85.0, config.skill_sector or 50))
        ang = 0.0
        if math.abs(lat) + math.abs(a.vy) > 0.3 then ang = math.deg(math.atan(a.vy, math.abs(lat))) end
        local n
        if ang <= -90.0 + half then n = 1 elseif ang >= 90.0 - half then n = 2 else n = 3 end
        debug_log(string.format("skill direction: %.0f deg (sideways %.1f, vertical %.1f m/s, sector +-%.0f) -> skill %d", ang, lat, a.vy, half, n))
        dir_frames, face_frames = 0, 0
        skill_sel, skill_sel_until = n, now + 0.7
        local sm = rawget(_G, "SAO_SKILLMAP")
        btn = (type(sm) == "table" and sm[n]) or config.skill_buttons[n]
        dec, hp = "skill " .. n, HAPTIC.skill
        if config.inject_input and btn then
            skill_tries = skill_tries + 1
            skill_seq = { t0 = now, n = n, btn = btn, kind = kind, id = skill_tries }
            holds = {}                             -- nothing else pending may mix into the combo
            local slots = rawget(_G, "SAO_SKILLSLOTS")
            log_line(string.format("[sao_motion] skill try #%d: skill %d (%s swing %.1f m/s, %.0f deg, slot %s) -> LT alone %.2f s, LT+%s %.2f s, LT alone %.2f s",
                skill_tries, n, kind, a.speed, ang, type(slots) == "table" and tostring(slots[n]) or "?", config.skill_pre, tostring(btn),
                config.skill_hold, config.skill_post))
            _G.SAO_SKILL_TRY = { id = skill_tries, n = n, btn = btn, t = now }   -- the HUD logs the game's reaction
        end
        event("skill", tostring(n) .. " (" .. kind .. ") -> shift + " .. tostring(btn))
    elseif a.grip then
        btn, dec, hp = config.buttons.heavy, "strong", HAPTIC.strong        -- grip + swing = ALWAYS strong
        if config.inject_input then holds[btn] = now + dur end
        event("heavy", string.format("grip + swing %.1f m/s", a.speed))
    elseif a.trig then
        btn, dec, hp = config.buttons.heavy, "break", HAPTIC.break_         -- trigger + swing = ALWAYS posture break
        if config.inject_input then holds[btn] = now + math.max(config.crush_charge, dur) end
        event("crush", string.format("trigger + swing %.1f m/s: heavy held %.2f s", a.speed, config.crush_charge))
    else
        btn, dec, hp = config.buttons.light, "normal", HAPTIC.light
        if config.inject_input then holds[btn] = now + dur end
        event("swing", string.format("%s %.1f m/s", kind, a.speed))
    end
    haptic("right", hp[1], hp[2])
    atk_dbg = { decision = dec .. " (" .. kind .. ")", speed = a.speed, grip = a.grip, trig = a.trig, angle = ang,
                t_cross = a.t_cross, inj = nil, btn = btn }
end
-- one pose sample of the right hand; returns true when an attack was fired or buffered
local function swing_step(now, rp, hmd_r)
    local S = swing.samples
    local last = S[#S]
    if last ~= nil and (now - last.t) < 0.002 then return false end          -- same instant (tick + poll)
    S[#S + 1] = { t = now, x = rp.x, y = rp.y, z = rp.z }
    while #S > 4 do table.remove(S, 1) end
    if #S < 2 then return false end
    -- speed: the faster of (last step) and (window of up to 3 steps / 60 ms): favour firing.
    -- direction: the INSTANT velocity of the last step (onset direction), not the averaged arc.
    local cur = S[#S]
    local best, bvx, bvy, bvz = 0.0, 0.0, 0.0, 0.0
    local p1 = S[#S - 1]
    local idt = cur.t - p1.t
    local ivx, ivy, ivz = 0.0, 0.0, 0.0
    if idt >= 0.004 then ivx, ivy, ivz = (cur.x - p1.x) / idt, (cur.y - p1.y) / idt, (cur.z - p1.z) / idt end
    local ispeed = math.sqrt(ivx * ivx + ivy * ivy + ivz * ivz)
    local accel = (swing.prev_ispeed ~= nil and idt >= 0.004) and (ispeed - swing.prev_ispeed) / idt or 0.0
    swing.prev_ispeed = ispeed
    for i = #S - 1, 1, -1 do
        local p = S[i]
        local dt = cur.t - p.t
        if dt > 0.06 and i < #S - 1 then break end
        if dt >= 0.004 then
            local vx, vy, vz = (cur.x - p.x) / dt, (cur.y - p.y) / dt, (cur.z - p.z) / dt
            local sp = math.sqrt(vx * vx + vy * vy + vz * vz)
            if sp > best then best, bvx, bvy, bvz = sp, vx, vy, vz end
        end
    end
    last_speed = best
    local eager = math.max(0.5, math.min(2.0, config.eagerness or 1.2))
    local thr = config.swing_speed / eager
    swing.accel = accel
    if not swing.armed and (now - swing.fire_t) >= (config.rearm_gap or 0.1) then
        local reversed = (bvx * swing.dvx + bvy * swing.dvy + bvz * swing.dvz) < 0.0
        if best < thr * (config.rearm_ratio or 0.6) or reversed then swing.armed = true end
    end
    local onset = best >= thr or (best >= 0.85 * thr and accel >= (config.onset_accel or 45.0) / eager)
    if not (swing.armed and onset) then return false end
    if con_active then return false end                      -- consumables selector open: the hand is choosing
    if ispeed > 0.3 then bvx, bvy, bvz = ivx, ivy, ivz end   -- onset direction
    swing.armed, swing.fire_t = false, now
    swing.dvx, swing.dvy, swing.dvz = bvx, bvy, bvz
    local a = { vx = bvx, vy = bvy, vz = bvz, hmd_r = hmd_r, speed = best, grip = grip_held, trig = shift_on, t_cross = now }
    if attack_busy(now) then
        swing.buffered = a                     -- fires as soon as the previous attack input is released
        debug_log(string.format("attack buffered (%.1f m/s): previous input still held", best))
    else
        fire_attack(a, now)
    end
    return true
end
local function swing_sample(now)
    local rp = read_pose(vr.get_right_controller_index())
    local _, hmd_r = read_pose(vr.get_hmd_index())
    return swing_step(now, rp, hmd_r)
end

-- ---------------------------------------------------------------------------
-- Game state: is normal gameplay input wanted? (cheap: controller / pawn / camera manager only, 10x per second)
--   raw  = pass the controller to the game untouched (pause menu, cinematic mode, no hero, or another camera
--          while movement is blocked = a real cutscene / event). Entering and leaving are debounced (0.3 s).
--   view = the game looks through a camera that is not the hero's (cutscene / talk camera)
-- ---------------------------------------------------------------------------
local gate = { raw = false, view_other = false, why = "", check_in = 0.0, raw_cand = false, cand_since = 0.0,
               vt_addr = nil, vt_name = "?" }
local function gate_check()
    local why = nil
    local view_other = false
    local pc = uevr.api:get_player_controller(0)
    local pawn = pc and pc:K2_GetPawn() or nil
    if pawn == nil then
        why = "no hero"
    else
        local cam = pc.PlayerCameraManager
        pcall(function()
            local vt = cam.ViewTarget.Target
            if vt ~= nil and vt:get_address() ~= pawn:get_address() then
                view_other = true
                local a = vt:get_address()
                if a ~= gate.vt_addr then        -- name only when the view target changes (no string work per check)
                    gate.vt_addr = a
                    local ok, n = pcall(function() return vt:get_full_name() end)
                    gate.vt_name = ok and tostring(n) or "?"
                end
            end
        end)
        local paused = nil
        pcall(function() paused = pc:IsPaused() end)
        if paused == nil then
            -- IsPaused may not be exposed to scripts: ask GameplayStatics (static UFunction on its default object)
            pcall(function()
                local gs = uevr.api:find_uobject("GameplayStatics /Script/Engine.Default__GameplayStatics")
                if gs then paused = gs:call("IsGamePaused", pc) end
            end)
        end
        if paused == true then why = "game paused (menu)" end
        pcall(function() if why == nil and pc.bCinematicMode == true then why = "cinematic mode" end end)
        if why == nil and view_other then
            pcall(function() if pc:IsMoveInputIgnored() == true then why = "cutscene camera + movement blocked" end end)
        end
    end
    return why, view_other
end

local function gate_update(dt)
    gate.check_in = gate.check_in - dt
    if gate.check_in > 0.0 then return end
    gate.check_in = 0.1
    local ok, why, view_other = pcall(gate_check)
    if not ok then why, view_other = nil, false end
    view_other = view_other == true
    if view_other ~= gate.view_other then
        if view_other then
            cam_log("cut_on", 0.5, "cutscene START (signal: view target is not the hero -> " .. tostring(gate.vt_name) .. ")")
        else
            cam_log("cut_off", 0.5, "cutscene END (signal: view target is the hero again)")
            gate.vt_addr = nil
        end
    end
    gate.view_other = view_other
    local cand = why ~= nil
    local now = os.clock()
    if cand ~= gate.raw_cand then gate.raw_cand = cand; gate.cand_since = now end
    if cand ~= gate.raw and (now - gate.cand_since) >= 0.3 then
        gate.raw = cand
        gate.why = why or ""
        debug_log(cand and ("normal controller input (" .. tostring(why) .. ")") or "gameplay input again")
        cam_log("raw", 0.5, cand and ("menu/cinematic state START (signal: " .. tostring(why) .. ")") or "menu/cinematic state END")
        if cand then
            holds = {}
            con_active, con_sel, lt_prev = false, nil, false
        end
    end
    _G.SAO_CUTSCENE = gate.raw or gate.view_other
    _G.SAO_INPUT_RAW = gate.raw
end

-- ---------------------------------------------------------------------------
-- Gestures
-- ---------------------------------------------------------------------------
local function face_view()
    local pc = uevr.api:get_player_controller(0)
    if not pc then return end
    local pawn = pc:K2_GetPawn()
    if not pawn then return end
    local rot = pc:GetControlRotation()
    pawn:K2_SetActorRotation({ Pitch = 0.0, Yaw = rot.Yaw, Roll = 0.0 }, false)
end

local function tick_inner(delta)
    if not config.enabled or delta <= 0 then return end
    if not vr.is_hmd_active() then lh_valid = false; return end

    local hmd_p, hmd_r = read_pose(vr.get_hmd_index())
    local rp = read_pose(vr.get_right_controller_index())
    local lp = read_pose(vr.get_left_controller_index())

    -- left hand position in the head's frame (consumables selector)
    do
        local rxv, _, rzv = rotate(hmd_r, 1, 0, 0)
        lh_lat = (lp.x - hmd_p.x) * rxv + (lp.z - hmd_p.z) * rzv
        lh_up = lp.y - hmd_p.y
        lh_valid = true
    end

    if config.aim_head and not aim_applied then
        aim_applied = true
        local ok, err = pcall(function() vr.set_mod_value("VR_AimMethod", "1") end)
        debug_log("aim method -> head " .. (ok and "ok" or tostring(err)))
    end
    if gate.raw then prev_right, hmd_prev = nil, nil; swing.samples = {}; swing.buffered = nil; return end   -- cutscene / menu: no gestures at all

    if config.inject_input and config.face_view and face_frames > 0 then
        face_frames = face_frames - 1
        guarded("face_view", face_view)
    end

    swing_cooldown = math.max(0.0, swing_cooldown - delta)
    dodge_cd = math.max(0.0, dodge_cd - delta)

    -- the swing first: a head movement that comes with a swing is never a dodge
    swing.frame_dt = swing.frame_dt * 0.9 + math.min(delta, 0.2) * 0.1
    swing_step(os.clock(), rp, hmd_r)

    -- Dodge: quick sideways / backward head movement (lean or step)
    if hmd_prev ~= nil then
        local hvx, hvz = (hmd_p.x - hmd_prev.x) / delta, (hmd_p.z - hmd_prev.z) / delta
        local fx0, _, fz0 = rotate(hmd_r, 0, 0, -1)
        local forward = hvx * fx0 + hvz * fz0
        local hspeed = math.sqrt(hvx * hvx + hvz * hvz)
        if hspeed > config.dodge_speed and forward < hspeed * 0.5 and dodge_cd <= 0.0 and not con_active
                and not skill_mode and not seq_running(os.clock())
                and last_speed < config.swing_speed * 0.5 and (os.clock() - swing.fire_t) > 0.35 then   -- swinging: never a dodge
            dodge_cd = config.dodge_cooldown
            event("dodge", string.format("%.1f m/s", hspeed))
            haptic("left", 0.1, 0.5)
            haptic("right", 0.1, 0.5)
            press(config.buttons.dodge)
        end
    end
    hmd_prev = { x = hmd_p.x, z = hmd_p.z }

end

-- ---------------------------------------------------------------------------
-- First person camera, always on (cutscenes included), no calibration:
-- UEVR adds VR_Camera{Forward,Right,Up}Offset (UE units = cm, in the game camera's yaw frame) to the game
-- camera position (see FFakeStereoRenderingHook::calculate_stereo_view_offset). Every frame we set them to
-- (hero eyes - game camera), so the VR camera sits at the hero's eyes whatever the game camera does.
-- While the game looks through another camera (cutscene / talk), the UEVR rotation offset cancels that
-- camera's turning, so the view direction stays where it was: only your head turns it.
-- ---------------------------------------------------------------------------
local OFFSET_NAMES = { f = "VR_CameraForwardOffset", r = "VR_CameraRightOffset", u = "VR_CameraUpOffset" }
local fp_status = "starting"
local fp_last = nil            -- last offsets written {f,r,u}
local fp_yaw = { active = false, ref = 0.0, orig = nil, last_game_yaw = nil }
local fp_first_logged = false

local function set_offsets(f, r, u)
    vr.set_mod_value(OFFSET_NAMES.f, string.format("%.2f", f))
    vr.set_mod_value(OFFSET_NAMES.r, string.format("%.2f", r))
    vr.set_mod_value(OFFSET_NAMES.u, string.format("%.2f", u))
end

local function yaw_quat(deg)
    local q = UEVR_Quaternionf.new()
    local h = math.rad(deg) * 0.5
    q.x, q.y, q.z, q.w = 0.0, math.sin(h), 0.0, math.cos(h)
    return q
end

local function quat_mul(a, b)
    local q = UEVR_Quaternionf.new()
    q.w = a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z
    q.x = a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y
    q.y = a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x
    q.z = a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w
    return q
end

local function yaw_release()
    if fp_yaw.active then
        fp_yaw.active = false
        if fp_yaw.orig then pcall(function() vr.set_rotation_offset(fp_yaw.orig) end) end
        _G.SAO_FP_ROT_ORIG = nil
        debug_log("camera: view direction follows the game camera again")
    end
end

-- a hot reload in the middle of a cutscene: put the saved rotation offset back first
do
    local saved = rawget(_G, "SAO_FP_ROT_ORIG")
    if saved then
        pcall(function()
            local q = UEVR_Quaternionf.new()
            q.x, q.y, q.z, q.w = saved.x, saved.y, saved.z, saved.w
            vr.set_rotation_offset(q)
        end)
        _G.SAO_FP_ROT_ORIG = nil
    end
end

local function fp_off()
    if fp_last ~= nil then
        pcall(set_offsets, 0.0, 0.0, 0.0)
        fp_last = nil
    end
    yaw_release()
end

-- PRIMARY first person path: UEVR's on_early_calculate_stereo_view_offset hands us the game camera
-- position / rotation of THIS frame before UEVR adds VR_Camera*Offset and the HMD pose. We replace them
-- with the hero's eyes, so cutscene / talk cameras and hard cuts never reach the VR view (no lag, no flash).
-- Yaw: the game's own camera yaw in normal play (stick turning keeps working), frozen at the last
-- gameplay yaw while another camera is in use. Pitch / roll 0 (HMD only; VR_DecoupledPitch stays true).
-- UEVR callbacks cannot be removed, so the callback is registered ONCE per game session (guarded by a
-- global) and only calls _G.SAO_CAM_PIN_FN, which each (re)loaded version of this module replaces.
-- ---- head position (shared by the pin and the offset fallback) ----
-- UEVR returns FVector as a Vector3d binding (x/y/z and X/Y/Z both work). GetSocketLocation with an
-- unknown name silently returns the mesh ORIGIN (the feet), so the name is probed once per mesh with
-- DoesSocketExist / GetBoneIndex and the result is logged.
local HEAD_NAMES = { "head", "Head", "HEAD", "bip001 Head", "Bip001 Head", "Bip001-Head", "Bip001_Head",
                     "head_01", "Head_M", "neck_01", "Neck", "spine_05", "spine_03" }
local head_probe = { mesh_addr = nil, name = nil, retry_t = -100.0 }
local function finite(v) return type(v) == "number" and v == v and v > -1e7 and v < 1e7 end
local function vec3(v)
    if v == nil then return nil end
    local x, y, z = v.x, v.y, v.z
    if x == nil then x, y, z = v.X, v.Y, v.Z end
    if finite(x) and finite(y) and finite(z) then return x, y, z end
    return nil
end
local function rot_yaw(v)              -- FRotator binding: Yaw (alias of y)
    if v == nil then return nil end
    local y = v.Yaw
    if y == nil then y = v.y end
    if finite(y) then return y end
    return nil
end
local probe_cache, probe_count = {}, 0      -- mesh address -> { name = socket or false, t }
local function head_name(mesh)
    local addr = mesh:get_address()
    local pc_ = probe_cache[addr]
    if pc_ ~= nil and (pc_.name or (os.clock() - pc_.t) < 5.0) then return pc_.name or nil end
    if probe_count > 64 then probe_cache, probe_count = {}, 0 end
    head_probe.mesh_addr, head_probe.retry_t, head_probe.name = addr, os.clock(), nil
    local found, report = nil, {}
    for _, n in ipairs(HEAD_NAMES) do
        local okS, sock = pcall(function() return mesh:call("DoesSocketExist", n) end)
        local okB, bone = pcall(function() return mesh:call("GetBoneIndex", n) end)
        local has = (okS and sock == true) or (okB and type(bone) == "number" and bone >= 0)
        if has then
            report[#report + 1] = string.format("%s(socket=%s bone=%s)", n, tostring(okS and sock), tostring(okB and bone))
            if found == nil then found = n end
        end
    end
    local asset = "?"
    pcall(function()
        local m = mesh.SkeletalMeshAsset or mesh.SkeletalMesh
        if m ~= nil then asset = m:get_full_name() end
    end)
    head_probe.name = found
    if probe_cache[addr] == nil then probe_count = probe_count + 1 end
    probe_cache[addr] = { name = found or false, t = os.clock() }
    cam_log("probe", 2.0, string.format("head probe on %s: existing [%s] -> using %s", asset,
        #report > 0 and table.concat(report, ", ") or "none of " .. #HEAD_NAMES .. " names",
        found or "actor location + 70 cm"))
    return found
end
-- returns x, y, z (cm, world), source text; nil when nothing could be read
local function read_head(pawn)
    local mesh = nil
    pcall(function() mesh = pawn.Mesh end)
    if mesh ~= nil and UEVR_UObjectHook.exists(mesh) then
        local ok, x, y, z, name = pcall(function()
            local n = head_name(mesh)
            if n == nil then return nil end
            local a, b, c = vec3(mesh:call("GetSocketLocation", n))
            return a, b, c, n
        end)
        if not ok then cam_log("head_err", 5.0, "head socket read failed: " .. tostring(x) .. " (using the actor location)")
        elseif x ~= nil and (math.abs(x) + math.abs(y)) > 1.0 then return x, y, z, name end
    end
    local x, y, z = vec3(pawn:call("K2_GetActorLocation"))
    -- an actor still at the world origin = the level is loading: not a real position (would pin the view to 0,0)
    if x ~= nil and (math.abs(x) + math.abs(y)) > 1.0 then return x, y, z + 70.0, "actor + 70 cm" end
    return nil
end

local pin = { x = 0.0, y = 0.0, z = 0.0, t = -10.0, cutscene = false, frozen_yaw = nil, ok_t = -10.0, errors = 0, off = false,
              logged = false, src = "?", have = false, cand = nil, trace = 0, was_cut = false, yaw_logged = nil,
              out_x = 0.0, out_y = 0.0, out_z = 0.0, out_yaw = 0.0, in_yaw = 0.0 }
-- In cutscenes the hero on screen is often a COPY placed by the level sequence while the local pawn is
-- hidden / parked elsewhere (the view ended up behind the hero). Every 1.5 s during a cutscene (never per
-- tick, guarded by a breaker) look for the hero that is actually shown: objects of the pawn's class plus
-- characters wearing the same skeletal mesh asset; prefer a visible one that is not the local pawn when the
-- pawn itself is hidden. The view then sits at THAT hero's eyes and looks the way it looks.
local hero = { obj = nil, addr = nil, next_t = 0.0, logged_cut = false, name = "pawn" }
local function actor_visible(a)
    local vis = true
    pcall(function() if a.bHidden == true then vis = false end end)
    pcall(function()
        local m = a.Mesh
        if m ~= nil then
            local v = m:call("IsVisible")
            if v == false then vis = false end
            if m.bHiddenInGame == true then vis = false end
        end
    end)
    return vis
end
local function mesh_asset(a)
    local n = nil
    pcall(function() local m = a.Mesh; local s = m.SkeletalMeshAsset or m.SkeletalMesh; if s then n = s:get_full_name() end end)
    return n
end
local function find_shown_hero(pawn)
    local camx, camy, camz = nil, nil, nil
    pcall(function() local pc = uevr.api:get_player_controller(0); camx, camy, camz = vec3(pc.PlayerCameraManager:GetCameraLocation()) end)
    local pawn_addr = pawn:get_address()
    local asset = mesh_asset(pawn)
    local seen, cands = {}, {}
    local function consider(o)
        if o == nil or #cands >= 40 then return end
        local okA, a = pcall(function() return o:get_address() end)
        if not okA or seen[a] then return end
        seen[a] = true
        if not UEVR_UObjectHook.exists(o) then return end
        local full = "?"
        pcall(function() full = o:get_full_name() end)
        if full:find("Default__", 1, true) then return end
        local x, y, z = vec3(o:call("K2_GetActorLocation"))
        if x == nil then return end
        local yaw = rot_yaw(o:call("K2_GetActorRotation")) or 0.0
        local d = camx and math.sqrt((x - camx) ^ 2 + (y - camy) ^ 2 + (z - camz) ^ 2) or -1
        cands[#cands + 1] = { o = o, addr = a, full = full, x = x, y = y, z = z, yaw = yaw, vis = actor_visible(o), dist = d, is_pawn = (a == pawn_addr) }
    end
    consider(pawn)
    pcall(function()
        for _, o in ipairs(pawn:get_class():get_objects_matching(false) or {}) do consider(o) end
    end)
    if asset ~= nil then
        pcall(function()
            local ccls = uevr.api:find_uobject("Class /Script/Engine.Character")
            local n = 0
            for _, o in ipairs(ccls and ccls:get_objects_matching(false) or {}) do
                n = n + 1
                if n > 300 then break end
                if mesh_asset(o) == asset then consider(o) end
            end
        end)
    end
    local pawn_c, best = nil, nil
    for _, c in ipairs(cands) do
        if c.is_pawn then pawn_c = c
        elseif c.vis and (best == nil or (c.dist >= 0 and (best.dist < 0 or c.dist < best.dist))) then best = c end
    end
    local pick = pawn_c
    if best ~= nil and (pawn_c == nil or not pawn_c.vis) then pick = best end
    if not hero.logged_cut then
        hero.logged_cut = true
        local parts = {}
        for _, c in ipairs(cands) do
            parts[#parts + 1] = string.format("%s%s at %.0f %.0f %.0f yaw %.0f visible %s cam dist %.0f", c.is_pawn and "[PAWN] " or "",
                c.full:match("[^%.]+$") or c.full, c.x, c.y, c.z, c.yaw, tostring(c.vis), c.dist)
        end
        cam_log("hero_cands", 0.0, string.format("cutscene hero candidates (%d): %s -> following %s", #cands, table.concat(parts, " | "),
            pick and (pick.is_pawn and "the pawn" or pick.full) or "nothing"))
    end
    return pick
end

-- ---- cutscenes and UEVR roomscale movement ----
-- With VR_RoomscaleMovement on, UEVR moves the PAWN by the head offset every frame and recentres the standing
-- origin (FFakeStereoRenderingHook::calculate_stereo_view_offset). In a cutscene the level sequence puts the
-- pawn back on its track every tick, so a lean is undone one frame later and the visible motion is the
-- snap-back the other way: head movement looks mirrored. During cutscenes roomscale is switched off (the view
-- offset alone moves the head, relative to our pin) and restored afterwards with a recentre, so the head
-- movement made during the cutscene is not pushed onto the hero.
local rs = { off_by_us = false }
do
    local saved = rawget(_G, "SAO_ROOMSCALE_ORIG")      -- hot reload in the middle of a cutscene
    if saved ~= nil then pcall(function() vr.set_mod_value("VR_RoomscaleMovement", saved) end); _G.SAO_ROOMSCALE_ORIG = nil end
    -- the game closed / crashed during a cutscene: UEVR may have saved roomscale OFF; put it back
    if config.rs_restore then
        pcall(function() vr.set_mod_value("VR_RoomscaleMovement", "true") end)
        config.rs_restore = nil; save_config()
        log_line("[sao_motion] cam: roomscale movement restored ON (was left off by an interrupted cutscene)")
    end
end
local function recenter_standing()
    pcall(function()
        local o = UEVR_Vector3f.new()
        vr.get_standing_origin(o)
        local hp = read_pose(vr.get_hmd_index())
        o.x, o.z = hp.x, hp.z
        vr.set_standing_origin(o)
    end)
end
-- VR_AimModifyPlayerControlRotation off during cutscenes (same crash-safe flag mechanism)
local aim = { off_by_us = false }
do
    if config.aim_restore then
        pcall(function() vr.set_mod_value("VR_AimModifyPlayerControlRotation", "true") end)
        config.aim_restore = nil; save_config()
        log_line("[sao_motion] cam: aim control rotation restored ON (was left off by an interrupted cutscene)")
    end
end
local function aim_cutscene(cut)
    if cut and config.fp_cut_aim_off and not aim.off_by_us then
        local cur = "?"
        pcall(function() cur = tostring(vr:get_mod_value("VR_AimModifyPlayerControlRotation")) end)
        if cur:find("true", 1, true) then
            vr.set_mod_value("VR_AimModifyPlayerControlRotation", "false")
            aim.off_by_us = true
            config.aim_restore = true; save_config()
            cam_log("aim_off", 0.5, "cutscene: UEVR aim-modifies-control-rotation OFF (head turn must not turn the hero)")
        end
    elseif (not cut or not config.fp_cut_aim_off) and aim.off_by_us then
        vr.set_mod_value("VR_AimModifyPlayerControlRotation", "true")
        aim.off_by_us = false
        config.aim_restore = nil; save_config()
        cam_log("aim_on", 0.5, "cutscene over: UEVR aim-modifies-control-rotation back ON")
    end
end
local function roomscale_cutscene(cut)
    if cut and config.fp_cut_roomscale_off and not rs.off_by_us then
        local cur = "?"
        pcall(function() cur = tostring(vr:get_mod_value("VR_RoomscaleMovement")) end)
        if cur:find("true", 1, true) then
            recenter_standing()
            vr.set_mod_value("VR_RoomscaleMovement", "false")
            rs.off_by_us = true
            _G.SAO_ROOMSCALE_ORIG = "true"
            config.rs_restore = true; save_config()
            cam_log("rs_off", 0.5, "cutscene: UEVR roomscale movement OFF (it moved the sequence-driven hero, which snapped back = mirrored head movement)")
        end
    elseif (not cut or not config.fp_cut_roomscale_off) and rs.off_by_us then
        recenter_standing()
        vr.set_mod_value("VR_RoomscaleMovement", "true")
        rs.off_by_us = false
        _G.SAO_ROOMSCALE_ORIG = nil
        config.rs_restore = nil; save_config()
        cam_log("rs_on", 0.5, "cutscene over: UEVR roomscale movement back ON (standing origin recentred)")
    end
end
-- head position in the tracking space relative to the standing origin, turned by UEVR's rotation offset:
-- x = to the right of the view, z = backwards (the frame UEVR uses for head_offset)
local head = { lat = 0.0, scale = 100.0, scale_t = -100.0 }
local function head_sample(now)
    local hp = read_pose(vr.get_hmd_index())
    local o = UEVR_Vector3f.new()
    vr.get_standing_origin(o)
    local q = UEVR_Quaternionf.new()
    vr.get_rotation_offset(q)
    local x = rotate(q, hp.x - o.x, 0.0, hp.z - o.z)
    head.lat = x
    local _, hr = read_pose(vr.get_hmd_index())
    local fx, _, fz = rotate(hr, 0, 0, -1)
    head.yaw = math.deg(math.atan(fx, -fz))        -- OpenXR: forward -z, right +x -> + = turned right
    if now - head.scale_t > 5.0 then
        head.scale_t = now
        local ws = 1.0
        pcall(function() ws = tonumber(vr:get_mod_value("VR_WorldScale")) or 1.0 end)
        if not (ws > 0.01 and ws < 100.0) then ws = 1.0 end
        head.scale = 100.0 * ws
    end
end

local PIN_JUMP = 300.0       -- cm in one tick: more than that is treated as a bad read (held) ...
local PIN_SETTLE = 0.5       -- ... unless the new place stays put this long (a real teleport / level change)
-- Game thread (pre engine tick): read the head and cache it as plain numbers. The stereo callback below
-- never touches a UObject: it only does arithmetic on these cached, already validated values.
local function pin_sample()
    local now = os.clock()
    pin.cutscene = gate.view_other
    if pin.cutscene and not pin.was_cut then pin.trace = 20; pin.diag = nil end    -- log the first 20 samples of a cutscene
    pin.was_cut = pin.cutscene
    guarded("roomscale_cut", roomscale_cutscene, pin.cutscene)
    guarded("aim_cut", aim_cutscene, pin.cutscene)
    guarded("head_sample", head_sample, now)
    -- yaw frozen / released (set by the callback, logged here: no file IO on the render thread)
    local frozen = pin.frozen_yaw ~= nil
    if frozen ~= (pin.yaw_logged == true) then
        pin.yaw_logged = frozen
        cam_log(frozen and "yaw_f" or "yaw_r", 0.5, frozen and string.format("yaw FROZEN at %.1f deg", pin.frozen_yaw)
            or "yaw RELEASED (follows the game camera / right stick again)")
    end

    local x, y, z, src = nil, nil, nil, nil
    local pawn = uevr.api:get_local_pawn(0)
    if pawn ~= nil and not UEVR_UObjectHook.exists(pawn) then pawn = nil end
    -- cutscene: which hero is shown? (search at the start and every 1.5 s, never per tick)
    if not pin.cutscene then
        if hero.addr ~= nil then cam_log("hero_back", 0.5, "cutscene over: following the pawn again") end
        hero.obj, hero.addr, hero.logged_cut, hero.name, hero.yaw = nil, nil, false, "pawn", nil
    elseif pawn ~= nil and now >= hero.next_t and not (breaker.hero_find and breaker.hero_find.off) then
        hero.next_t = now + 1.5
        local pick = guarded("hero_find", find_shown_hero, pawn)
        if pick ~= nil then
            local new_addr = (not pick.is_pawn) and pick.addr or nil
            if new_addr ~= hero.addr then
                cam_log("hero_sw", 0.5, new_addr and ("cutscene: following the SHOWN hero " .. pick.full) or "cutscene: following the pawn (it is the one shown)")
            end
            hero.obj, hero.addr, hero.name = (not pick.is_pawn) and pick.o or nil, new_addr, pick.is_pawn and "pawn" or (pick.full:match("[^%.]+$") or "hero copy")
        end
    end
    local target = pawn
    if hero.obj ~= nil then
        if UEVR_UObjectHook.exists(hero.obj) then target = hero.obj
        else hero.obj, hero.addr, hero.next_t = nil, nil, 0.0 end   -- gone: search again next tick
    end
    hero.yaw = nil
    if target ~= nil then
        x, y, z, src = read_head(target)
        if pin.cutscene then
            local okY, yw = pcall(function() return rot_yaw(target:call("K2_GetActorRotation")) end)
            if okY and yw ~= nil then hero.yaw = yw end
        end
        if target ~= pawn and src ~= nil then src = hero.name .. ": " .. src end
    end
    -- In a cutscene the hero plays animations (kneeling, falling, leaning) and the head bone swings with them:
    -- following it makes the view lurch. Keep the standing eye position instead: capsule location + the
    -- eye offset measured during normal play. The view still stays on the hero (and follows root motion).
    if x ~= nil then
        local okA, ax, ay, az = pcall(function() return vec3(target:call("K2_GetActorLocation")) end)
        if okA and ax ~= nil and (math.abs(ax) + math.abs(ay)) > 1.0 then
            if not pin.cutscene then
                pin.eye = { x = x - ax, y = y - ay, z = z - az }
            elseif pin.eye then
                x, y, z, src = ax + pin.eye.x, ay + pin.eye.y, az + pin.eye.z, "actor + standing eye offset (cutscene)"
            end
        end
    end
    local status
    if x == nil then
        status = "unreadable, holding last good"
    elseif not pin.have then
        pin.x, pin.y, pin.z, pin.src, pin.have, pin.cand = x, y, z, src, true, nil
        status = "first"
        cam_log("pin_first", 5.0, string.format("pin head at %.0f %.0f %.0f cm (source %s)", x, y, z, src))
    else
        local dx, dy, dz = x - pin.x, y - pin.y, z - pin.z
        local d = math.sqrt(dx * dx + dy * dy + dz * dz)
        if d <= PIN_JUMP then
            pin.x, pin.y, pin.z, pin.cand = x, y, z, nil
            if src ~= pin.src then cam_log("pin_src", 1.0, "pin head source " .. tostring(pin.src) .. " -> " .. tostring(src)); pin.src = src end
            status = "ok"
        else
            local c = pin.cand
            if c ~= nil and math.abs(x - c.x) + math.abs(y - c.y) + math.abs(z - c.z) < 60.0 then
                if now - c.t >= PIN_SETTLE then
                    cam_log("pin_tp", 1.0, string.format("pin head moved %.0f m and stayed there: accepted (%.0f %.0f %.0f, %s)", d / 100.0, x, y, z, src))
                    pin.x, pin.y, pin.z, pin.src, pin.cand = x, y, z, src, nil
                    pin.yaw_resample = true                -- hard cut: take the hero's facing again
                    status = "teleport accepted"
                else
                    status = string.format("jump %.1f m, holding", d / 100.0)
                end
            else
                pin.cand = { x = x, y = y, z = z, t = now }
                status = string.format("jump %.1f m, holding", d / 100.0)
                cam_log("pin_jump", 1.0, string.format("pin head jumped %.1f m in one tick (to %.0f %.0f %.0f, %s): holding %.0f %.0f %.0f",
                    d / 100.0, x, y, z, src, pin.x, pin.y, pin.z))
            end
        end
    end
    -- cutscene view yaw: the shown hero's facing, followed at most 90 deg/s (the world never spins)
    if pin.cutscene and config.fp_cut_hold_yaw then
        -- set ONCE from the hero's facing (no following: the player's own head turn can reach the hero's yaw
        -- through UEVR's aim / control rotation, which fed back into the view = turning felt mirrored)
        if pin.view_yaw == nil or pin.yaw_resample then
            pin.yaw_resample = false
            pin.view_yaw = hero.yaw or pin.out_yaw
            cam_log("view_yaw", 0.5, string.format("cutscene: view yaw HELD at %.0f deg (%s)", pin.view_yaw, hero.yaw and "hero facing" or "last view yaw"))
        end
    elseif pin.cutscene and hero.yaw ~= nil then
        local dt = math.min(0.1, math.max(0.0, now - (pin.yaw_t or now)))
        if pin.view_yaw == nil then
            pin.view_yaw = pin.out_yaw
            cam_log("view_yaw", 1.0, string.format("cutscene: view turns toward the hero's facing %.0f deg (from %.0f, max 90 deg/s)", hero.yaw, pin.out_yaw))
        end
        local d = (hero.yaw - pin.view_yaw + 540.0) % 360.0 - 180.0
        local step = 90.0 * dt
        pin.view_yaw = pin.view_yaw + math.max(-step, math.min(step, d))
    elseif not pin.cutscene then
        pin.view_yaw = nil
    end
    pin.yaw_t = now
    -- the held value stays usable: always during a cutscene, otherwise up to 2 s (then the game camera)
    if pin.have and (x ~= nil or pin.cutscene) then pin.t = now end
    if x == nil then cam_log("pin_unread", 2.0, "pin head unreadable (" .. (pawn == nil and "no pawn" or "no mesh/actor location") .. "), holding last good") end
    if pin.trace > 0 then
        pin.trace = pin.trace - 1
        log_line(string.format("[sao_motion] cam: cutscene pin sample %d: head %s %s | held %.0f %.0f %.0f | camera out %.0f %.0f %.0f yaw %.1f (game yaw %.1f) | %s",
            20 - pin.trace, x and string.format("%.0f %.0f %.0f", x, y, z) or "-", tostring(src), pin.x, pin.y, pin.z,
            pin.out_x, pin.out_y, pin.out_z, pin.out_yaw, pin.in_yaw, status))
    end
    -- 'cutscene head turning' diagnostic: HMD yaw vs the yaw we wrote vs the final view yaw after UEVR
    if pin.cutscene and head.yaw ~= nil then
        if pin.turn == nil then
            pin.turn = { h0 = head.yaw, f0 = pin.post_yaw, w0 = pin.out_yaw, last = 0.0 }
            pin.hmd_yaw0 = head.yaw
        else
            local function wrap(a) return (a + 540.0) % 360.0 - 180.0 end
            if pin.turn.f0 == nil then pin.turn.f0 = pin.post_yaw end
            local h = wrap(head.yaw - pin.turn.h0)
            pin.hmd_dyaw = h
            if pin.turn.pending == nil and math.abs(wrap(h - pin.turn.last)) > 20.0 then
                pin.turn.pending = now + 0.1                                       -- let a few frames render first
            end
            if pin.turn.pending ~= nil and now >= pin.turn.pending and pin.turn.f0 ~= nil and pin.post_yaw ~= nil then
                pin.turn.pending = nil
                pin.turn.last = h
                local fin = wrap(pin.post_yaw - pin.turn.f0)                       -- whole final view
                local w = wrap(pin.out_yaw - pin.turn.w0)                          -- what we wrote
                local f = wrap((pin.post_yaw - pin.out_yaw) - (pin.turn.f0 - pin.turn.w0))   -- UEVR's head part
                cam_log("turn_diag", 0.3, string.format("cutscene: hmd turned %s %.0f deg -> head part of the view turned %s %.0f deg (final view %+.0f deg, we wrote %+.0f deg)%s",
                    h > 0 and "RIGHT" or "LEFT", math.abs(h), f > 0 and "RIGHT" or "LEFT", math.abs(f), fin, w,
                    ((h > 0) ~= (f > 0) or (h > 0) ~= (fin > 0)) and "  <- INVERTED" or ""))
            end
        end
    elseif not pin.cutscene then
        pin.turn, pin.hmd_dyaw = nil, nil
    end
    -- 'cutscene head movement' diagnostic: once per cutscene, when the head has moved 10 cm sideways
    if pin.cutscene and pin.have then
        if pin.diag == nil then
            pin.diag = { lat0 = head.lat, x0 = pin.x, y0 = pin.y, done = false }
        elseif not pin.diag.done and math.abs(head.lat - pin.diag.lat0) > 0.10 then
            pin.diag.done = true
            local r = math.rad(pin.out_yaw)
            local rx, ry = -math.sin(r), math.cos(r)               -- the view's right in the world
            local pawn_side = (pin.x - pin.diag.x0) * rx + (pin.y - pin.diag.y0) * ry
            local mirror = config.fp_mirror_fix and -1 or 1
            log_line(string.format("[sao_motion] cam: cutscene head movement: head %.0f cm %s (view frame) -> view moves %.0f cm %s by the head offset%s; the followed hero moved %.0f cm along the view's right meanwhile (roomscale %s)",
                math.abs(head.lat - pin.diag.lat0) * 100, (head.lat - pin.diag.lat0) > 0 and "RIGHT" or "LEFT",
                math.abs(head.lat - pin.diag.lat0) * head.scale, ((head.lat - pin.diag.lat0) * mirror) > 0 and "RIGHT" or "LEFT",
                config.fp_mirror_fix and " (mirror fix ON)" or "", pawn_side, rs.off_by_us and "OFF by the mod" or "unchanged"))
        end
    end
end
local function pin_apply(position, rotation)
    if not pin.have or (os.clock() - pin.t) > 2.0 then return false end   -- no good head position: leave the game camera
    local px, py, pz = pin.x, pin.y, pin.z
    if not (finite(px) and finite(py) and finite(pz)) then return false end
    local yaw = rotation.y
    if not finite(yaw) then return false end
    pin.in_yaw = yaw
    if pin.cutscene then
        pin.frozen_yaw = pin.frozen_yaw or yaw
        yaw = pin.view_yaw or pin.frozen_yaw         -- the shown hero's facing (held / rate limited), else held
        if config.fp_turn_fix and finite(pin.hmd_dyaw) then
            yaw = yaw + 2.0 * pin.hmd_dyaw            -- mirrored turning (final = base - h) becomes base + h
        end
        if not finite(yaw) then return false end
    else
        pin.frozen_yaw = nil
    end
    local r = math.rad(yaw)
    local fwd = pin.cutscene and (config.fp_cut_forward or 28.0) or config.fp_eye_forward
    local ox = px + math.cos(r) * fwd
    local oy = py + math.sin(r) * fwd
    if pin.cutscene and config.fp_mirror_fix and finite(head.lat) then
        -- UEVR adds lat * scale along the view's right afterwards: pre-subtract twice that = mirrored
        local k = -2.0 * head.lat * head.scale
        ox, oy = ox - math.sin(r) * k, oy + math.cos(r) * k
    end
    local oz = pz + (pin.cutscene and (config.fp_cut_up or 6.0) or config.fp_eye_up)
    position.x, position.y, position.z = ox, oy, oz
    rotation.x, rotation.y, rotation.z = 0.0, yaw, 0.0
    pin.out_x, pin.out_y, pin.out_z, pin.out_yaw = ox, oy, oz, yaw
    return true
end
local function pin_enabled()
    return config.fp_lock and config.fp_pin and not pin.off and not (breaker.pin_sample and breaker.pin_sample.off)
end
_G.SAO_CAM_PIN_FN = function(position, rotation)
    if not pin_enabled() then return end
    local ok, res = pcall(pin_apply, position, rotation)     -- pure Lua arithmetic, no engine calls
    if not ok then
        pin.errors = pin.errors + 1
        log_line("[sao_motion] camera pin error " .. pin.errors .. ": " .. tostring(res))
        if pin.errors >= 5 then
            pin.off = true
            log_line("[sao_motion] camera pin switched OFF after 5 errors - using the camera offset fallback")
        end
    elseif res then
        pin.ok_t = os.clock()
        if not pin.logged then pin.logged = true; debug_log("first person: camera pinned to the hero's head (stereo view hook)") end
    end
end
if rawget(_G, "SAO_CAM_PIN_REGISTERED") ~= true then
    local ok, err = pcall(function()
        local reg = uevr.sdk.callbacks.on_early_calculate_stereo_view_offset
        if reg == nil then error("callback not available in this UEVR build") end
        reg(function(device, view_index, world_to_meters, position, rotation, is_double)
            local fn = rawget(_G, "SAO_CAM_PIN_FN")
            if fn then fn(position, rotation) end
        end)
    end)
    _G.SAO_CAM_PIN_REGISTERED = ok
    log_line("[sao_motion] stereo view hook " .. (ok and "registered" or ("NOT available: " .. tostring(err) .. " - using camera offsets")))
end
_G.SAO_CAM_POST_FN = function(rotation)
    local y = rotation.y
    if type(y) == "number" and y == y then pin.post_yaw = y end   -- final view yaw after UEVR (diagnostic only)
end
if rawget(_G, "SAO_CAM_POST_REGISTERED") ~= true then
    local ok, err = pcall(function()
        local reg = uevr.sdk.callbacks.on_post_calculate_stereo_view_offset
        if reg == nil then error("not available") end
        reg(function(device, view_index, world_to_meters, position, rotation, is_double)
            local fn = rawget(_G, "SAO_CAM_POST_FN")
            if fn then pcall(fn, rotation) end
        end)
    end)
    _G.SAO_CAM_POST_REGISTERED = ok
    log_line("[sao_motion] post stereo view hook " .. (ok and "registered (turn diagnostic)" or ("NOT available: " .. tostring(err))))
end
local function pin_active() return pin_enabled() and (os.clock() - pin.ok_t) < 0.5 end

local function fp_tick()
    if not config.fp_lock then fp_off(); fp_status = "off"; return end
    if pin_active() then
        fp_off()                                       -- offsets / rotation offset stay neutral while the pin works
        fp_status = (gate.view_other and "pinned to the head, cutscene camera ignored" or "pinned to the hero's head")
            .. " (" .. tostring(pin.src) .. ")"
        return
    end
    local pc = uevr.api:get_player_controller(0)
    local pawn = pc and pc:K2_GetPawn() or nil
    local cam = pc and pc.PlayerCameraManager or nil
    if pawn == nil or cam == nil then fp_status = "waiting for the hero"; return end
    local clx, cly, clz = vec3(cam:GetCameraLocation())
    local cyaw = rot_yaw(cam:GetCameraRotation())
    if clx == nil or cyaw == nil then
        cam_log("fp_nocam", 5.0, "offset path: camera location/rotation unreadable")
        fp_status = "waiting for the camera"; return
    end
    local cr = { Yaw = cyaw }
    local ax, ay, az = vec3(pawn:call("K2_GetActorLocation"))
    local hx, hy, hz, src = read_head(pawn)
    -- the 3900 cm clamps seen live came from the very first frame: the camera manager still reports the
    -- world origin while the level loads (and the head socket name was never checked). Wait instead.
    if hx == nil or ax == nil or (math.abs(clx) + math.abs(cly) + math.abs(clz)) < 1.0 then
        cam_log("fp_wait", 5.0, string.format("offset path waiting: camera %s, actor %s, head %s",
            string.format("%.0f %.0f %.0f", clx, cly, clz), ax and string.format("%.0f %.0f %.0f", ax, ay, az) or "-",
            hx and string.format("%.0f %.0f %.0f", hx, hy, hz) or "-"))
        fp_off(); fp_status = "waiting for the camera"; return
    end
    local pyaw = cyaw
    pcall(function() local y = rot_yaw(pawn:call("K2_GetActorRotation")); if y then pyaw = y end end)
    local pr = math.rad(pyaw)
    local ex = hx + math.cos(pr) * config.fp_eye_forward
    local ey = hy + math.sin(pr) * config.fp_eye_forward
    local ez = hz + config.fp_eye_up
    local dx, dy, dz = ex - clx, ey - cly, ez - clz
    local yaw = math.rad(cyaw)
    local c, s = math.cos(yaw), math.sin(yaw)
    local f, r, u = dx * c + dy * s, -dx * s + dy * c, dz
    local diag = string.format("camera %.0f %.0f %.0f yaw %.0f | actor %.0f %.0f %.0f | head %.0f %.0f %.0f (%s) -> offsets %.0f / %.0f / %.0f cm",
        clx, cly, clz, cyaw, ax, ay, az, hx, hy, hz, src, f, r, u)
    if math.abs(f) > 3000.0 or math.abs(r) > 3000.0 or math.abs(u) > 3000.0 then
        cam_log("fp_bad", 5.0, "offset path REJECTED (more than 30 m): " .. diag)   -- never write garbage offsets
        fp_status = "camera far from the hero, waiting"; return
    end
    cam_log("fp_diag", 10.0, "offset path: " .. diag)
    if fp_last == nil or math.abs(f - fp_last.f) > 0.05 or math.abs(r - fp_last.r) > 0.05 or math.abs(u - fp_last.u) > 0.05 then
        set_offsets(f, r, u)
        fp_last = { f = f, r = r, u = u }
    end
    if not fp_first_logged then
        fp_first_logged = true
        debug_log(string.format("first person: camera moved to the hero's eyes (%.0f / %.0f / %.0f cm, %s)", f, r, u, tostring(src)))
    end

    -- keep the view direction steady while another camera is used (cutscenes / talk)
    if config.fp_cutscene_yaw and gate.view_other then
        if not fp_yaw.active and fp_yaw.last_game_yaw ~= nil then
            local orig = UEVR_Quaternionf.new()
            vr.get_rotation_offset(orig)
            fp_yaw.orig, fp_yaw.ref, fp_yaw.active = orig, fp_yaw.last_game_yaw, true
            _G.SAO_FP_ROT_ORIG = { x = orig.x, y = orig.y, z = orig.z, w = orig.w }
            debug_log(string.format("camera: other camera in use, view direction held (game yaw %.0f)", fp_yaw.ref))
        end
        if fp_yaw.active then
            local d = (cr.Yaw - fp_yaw.ref) * (config.fp_yaw_sign or 1)
            vr.set_rotation_offset(quat_mul(fp_yaw.orig, yaw_quat(d)))
        end
        fp_status = string.format("cutscene camera: at the hero's eyes, direction held (%.0f deg)", cr.Yaw - fp_yaw.ref)
    else
        yaw_release()
        fp_yaw.last_game_yaw = cr.Yaw
        fp_status = string.format("at the hero's eyes (%.0f / %.0f / %.0f cm)", f, r, u)
    end
end

local screen2d_reset = false
local function tick(engine, delta)
    delta = delta or 0.0
    if not screen2d_reset then
        screen2d_reset = true
        pcall(function() vr.set_mod_value("VR_2DScreenMode", "false") end)   -- never the flat 2D screen
    end
    gate_update(delta)
    if config.fp_lock and config.fp_pin then guarded("pin_sample", pin_sample) end
    if breaker.fp_tick and breaker.fp_tick.off then fp_off() else guarded("fp_tick", fp_tick) end
    guarded("gestures", tick_inner, delta)
end

-- ---------------------------------------------------------------------------
-- XInput (called by the loader for every controller read)
-- ---------------------------------------------------------------------------
local BUTTONS = {
    A = "XINPUT_GAMEPAD_A", B = "XINPUT_GAMEPAD_B", X = "XINPUT_GAMEPAD_X", Y = "XINPUT_GAMEPAD_Y",
    LB = "XINPUT_GAMEPAD_LEFT_SHOULDER", RB = "XINPUT_GAMEPAD_RIGHT_SHOULDER",
    DPAD_UP = "XINPUT_GAMEPAD_DPAD_UP", DPAD_DOWN = "XINPUT_GAMEPAD_DPAD_DOWN",
    DPAD_LEFT = "XINPUT_GAMEPAD_DPAD_LEFT", DPAD_RIGHT = "XINPUT_GAMEPAD_DPAD_RIGHT", BACK = "XINPUT_GAMEPAD_BACK",
    L3 = "XINPUT_GAMEPAD_LEFT_THUMB", R3 = "XINPUT_GAMEPAD_RIGHT_THUMB",
}

-- X held: which button does the interaction need? The HUD module reads the game's own action icon
-- (FaceButtonGuide.AccessIcon = "interact with X" icon) and publishes it in _G.SAO_PROMPT.
local function interact_button()
    local p = rawget(_G, "SAO_PROMPT")
    if type(p) == "table" and p.t and (os.clock() - p.t) < 1.5 and p.access ~= nil then
        if p.access then return config.buttons.door, "X prompt shown" end
        return config.buttons.checkpoint, "no X prompt (checkpoint / jump prompt)"
    end
    return config.buttons.door, "prompt unknown"
end

local function xinput_inner(state)
    local pad = state.Gamepad
    local now = os.clock()
    if gate.raw or not config.inject_input then
        -- menus / cutscenes: the controller goes to the game exactly as it is
        _G.SAO_SKILL = { active = false, t = now }
        _G.SAO_CONSUME = { active = false, t = now }
        x_prev, lt_prev, con_active, con_sel = false, false, false, nil
        skill_seq, skill_mode = nil, false
        return
    end
    local rb = _G["XINPUT_GAMEPAD_RIGHT_SHOULDER"]
    trig_r = pad.bRightTrigger > 100                    -- sword-hand trigger held = skill mode (game's shift)
    local lt_now = pad.bLeftTrigger > 100               -- left trigger: consumables selector
    pad.bLeftTrigger = 0                                -- never reaches the game directly
    shift_on = trig_r
    grip_r = (rb ~= nil) and ((pad.wButtons & rb) ~= 0)
    grip_held = grip_r
    local was_mode = skill_mode
    skill_mode = trig_r and grip_r                      -- grip AND trigger = sword skills
    if skill_mode ~= was_mode then debug_log(skill_mode and "skill mode ON (grip + trigger)" or "skill mode off") end
    local shift = skill_mode
    local seq = seq_running(now)
    if not seq and skill_seq ~= nil then
        log_line(string.format("[sao_motion] skill try #%d: sequence done (%.2f s)", skill_seq.id, now - skill_seq.t0))
        skill_seq = nil
    end
    -- sample the swing in the poll too: an attack seen here is injected in this very poll
    if config.enabled then
        local okh, hmd_on = pcall(vr.is_hmd_active)
        if okh and hmd_on then guarded("swing_poll", swing_sample, now) end
    end
    if config.block_attack_buttons then
        if rb then pad.wButtons = pad.wButtons & ~rb end
        pad.bRightTrigger = 0
    end

    -- X / B: physical B = game X; physical X tap = game B (items), hold = interact
    if seq then
        -- skill sequence running: the physical face buttons, shoulders and the left stick click cannot mix in
        -- (guard on LB, dodge on B->X, jump on A ...): the game gets exactly our shift + skill button
        for _, nm in ipairs({ "A", "B", "X", "Y", "LB", "RB", "L3", "R3", "DPAD_UP", "DPAD_DOWN", "DPAD_LEFT", "DPAD_RIGHT" }) do
            local bit = _G[BUTTONS[nm]]
            if bit then pad.wButtons = pad.wButtons & ~bit end
        end
        pad.bRightTrigger = 0
        x_prev = false
    elseif config.swap_x_b and not shift then
        local bx, bb = _G["XINPUT_GAMEPAD_X"], _G["XINPUT_GAMEPAD_B"]
        if bx and bb then
            local was_x, was_b = (pad.wButtons & bx) ~= 0, (pad.wButtons & bb) ~= 0
            pad.wButtons = pad.wButtons & ~(bx | bb)
            if was_b then pad.wButtons = pad.wButtons | bx end
            if was_x and not x_prev then x_since, x_sent = now, false end
            if was_x and (now - x_since) >= config.x_hold then
                if not x_sent then
                    x_sent = true
                    local why
                    x_button, why = interact_button()
                    event("interact", "X held: " .. why .. " -> game " .. tostring(x_button))
                end
                holds[x_button] = now + 0.1                    -- kept down while the physical X is held
            end
            if (not was_x) and x_prev and not x_sent then
                holds[config.buttons.pickup] = now + 0.2
                event("interact", "X tap: item")
            end
            x_prev = was_x
        end
    else
        x_prev = false
    end

    local function apply(name)
        if atk_dbg.inj == nil and atk_dbg.btn == name and atk_dbg.t_cross ~= nil then atk_dbg.inj = now end
        if name == "LT" then pad.bLeftTrigger = 255
        elseif name == "RT" then pad.bRightTrigger = 255
        else
            local bit = _G[BUTTONS[name] or ""]
            if bit then pad.wButtons = pad.wButtons | bit end
        end
    end

    -- swing direction: tilt the left stick that way for the attack (only if the stick is idle)
    if seq then dir_frames = 0 end
    if config.direction_stick and dir_frames > 0 then
        dir_frames = dir_frames - 1
        if math.abs(pad.sThumbLX) < 8000 and math.abs(pad.sThumbLY) < 8000 then
            pad.sThumbLX = math.floor(dir_x * config.direction_amount * 32767)
            pad.sThumbLY = math.floor(dir_y * config.direction_amount * 32767)
        end
    end

    -- right stick twice = map (single clicks still reach the game: lock-on)
    local r3 = _G["XINPUT_GAMEPAD_RIGHT_THUMB"]
    if r3 and not seq then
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

    -- skill mode (grip + trigger): we hold the game's shift (left trigger). A trigger alone never shifts.
    if shift then apply("LT") end
    _G.SAO_SKILL = { active = shift, sel = (now < skill_sel_until) and skill_sel or nil, t = now }

    -- Consumables: hold the LEFT TRIGGER, move the LEFT HAND left / up / right = item 1 / 2 / 3, down = crystal,
    -- let go = use it. Quick tap without moving = crystal. Hand kept in one direction ~2 s = change that item.
    -- The left stick is never touched: you keep walking.
    if config.consume_button and not shift and not seq then
        local slot_btn = { config.buttons.slot_left, config.buttons.slot_mid, config.buttons.slot_right, config.buttons.item }
        if lt_now and not lt_prev then
            con_since, con_sel, con_assigned, con_dwell = now, nil, false, now
            con_ox, con_oy = lh_lat, lh_up
            debug_log("consumables: selector open")
        end
        if lt_now then
            con_active = true
            local sel = con_sel
            local moved = false
            if lh_valid then
                local dl, du = lh_lat - con_ox, lh_up - con_oy
                if math.max(math.abs(dl), math.abs(du)) >= config.consume_move then
                    moved = true
                    if math.abs(dl) >= math.abs(du) then sel = (dl < 0) and 1 or 3
                    else sel = (du > 0) and 2 or 4 end
                end
            end
            if sel ~= con_sel then
                con_sel = sel; con_dwell = now; con_assigned = false
                haptic("left", 0.05, 0.4)
            end
            if not moved then con_dwell = now end
            if con_sel and con_sel <= 3 and not con_assigned and (now - con_dwell) >= config.consume_assign then
                con_assigned = true
                holds[slot_btn[con_sel]] = now + 0.9
                event("assign", tostring(con_sel))
                haptic("left", 0.25, 0.9)
            end
        elseif lt_prev then
            if con_sel and not con_assigned then
                holds[slot_btn[con_sel]] = now + 0.18
                event(con_sel == 4 and "crystal" or "consume", tostring(con_sel))
                haptic("left", 0.15, 0.8)
            elseif not con_sel and (now - con_since) < config.consume_tap then
                holds[config.buttons.item] = now + 0.18
                event("crystal", "tap")
            else
                debug_log("consumables: closed without a choice")
            end
            con_active, con_sel, con_assigned = false, nil, false
        end
        lt_prev = lt_now
    else
        con_active, con_sel, lt_prev = false, nil, false
    end
    _G.SAO_CONSUME = { active = con_active, sel = con_sel, assigned = con_assigned, t = now }

    for name, until_t in pairs(holds) do
        if now < until_t then apply(name) else holds[name] = nil end
    end
    -- the skill sequence is applied last (and owns the pad while it runs): LT alone, LT + button, LT alone
    if seq then
        local e = now - skill_seq.t0
        apply("LT")                                                -- shift for the whole sequence
        if e >= config.skill_pre and e < config.skill_pre + config.skill_hold then apply(skill_seq.btn) end
    end
    -- a swing that came while the previous attack was still pressed: fire it now that the input is free
    -- (this poll already sent the release, so the game sees a new press on the next poll)
    if swing.buffered ~= nil and not attack_busy(now) then
        local a = swing.buffered
        swing.buffered = nil
        if (now - a.t_cross) < 1.0 then fire_attack(a, now) end
    end

    -- auto sprint: stick fully pushed for a moment = one sprint press
    if config.auto_sprint and config.buttons.sprint and not seq then
        local x, y = pad.sThumbLX / 32767.0, pad.sThumbLY / 32767.0
        if math.sqrt(x * x + y * y) > config.sprint_stick then
            sprint_since = sprint_since or now
            if not sprint_fired and (now - sprint_since) >= config.sprint_after then
                sprint_fired = true
                holds[config.buttons.sprint] = now + config.press_time
            end
        else
            sprint_since, sprint_fired = nil, false
        end
    end
end

-- Only the pad UEVR drives (the lowest user index the game polls, like UEVR's own VR mod). The game may also
-- poll pads 1-3 (empty states): running the edge-triggered logic on those would see every held button
-- "released" each frame (stray item uses, X taps, R3 double clicks = map).
local xinput_index = nil
local function xinput(retval, user_index, state)
    if state == nil or state.Gamepad == nil then return end
    if type(user_index) == "number" then
        if xinput_index == nil or user_index < xinput_index then xinput_index = user_index end
        if user_index ~= xinput_index then return end
    end
    guarded("xinput", xinput_inner, state)
end

-- ---------------------------------------------------------------------------
-- Overlay
-- ---------------------------------------------------------------------------
local function draw_ui()
    imgui.text("SAO motion controls (Quest 3)")
    if imgui.collapsing_header("How to play (controls)") then
        imgui.text("Swing the sword = normal attack.   RIGHT GRIP + swing = strong attack.")
        imgui.text("RIGHT TRIGGER + swing = posture-break attack (heavy button held).  Grip / trigger alone do nothing.")
        imgui.text("SWORD SKILLS: hold the RIGHT GRIP AND the RIGHT TRIGGER (three circles appear), then swing:")
        imgui.text("  down = skill 1,  up = skill 2,  sideways (either way) = skill 3.")
        imgui.text("CONSUMABLES: hold the LEFT TRIGGER (four circles appear in the middle), move the LEFT HAND")
        imgui.text("  left / up / right = item 1 / 2 / 3, down = recovery crystal; let go = use it.")
        imgui.text("  Quick tap = crystal.  Keep the hand there ~2 s (circle turns green) = change that item.")
        imgui.text("X (left): tap = pick up / items,  hold = doors / talk / checkpoints.  B = dodge / skip.")
        imgui.text("LEFT GRIP = guard.  Lean or step fast = dodge.  A = jump.  Y = partner (game's own).")
        imgui.text("Right stick click = lock-on, twice = map.  Left stick fully forward = sprint.")
    end
    local function toggle(label, key)
        local changed, value = imgui.checkbox(label, config[key])
        if changed then config[key] = value; save_config() end
    end
    imgui.text("Camera: " .. fp_status)
    toggle("First person camera at the hero's eyes (also in cutscenes) - untick only in an emergency", "fp_lock")
    toggle("Pin the view to the head in the stereo hook (best; untick = offset fallback)", "fp_pin")
    toggle("Fallback only: cutscenes keep my view direction steady", "fp_cutscene_yaw")
    toggle("Cutscenes: switch UEVR roomscale movement off (fixes mirrored head movement)", "fp_cut_roomscale_off")
    toggle("Mirror fix: invert sideways head movement in cutscenes (only if it still feels swapped)", "fp_mirror_fix")
    toggle("Hold view yaw in cutscenes (set once from the hero's facing)", "fp_cut_hold_yaw")
    toggle("Cutscenes: UEVR aim does not turn the hero (aim-modifies-control-rotation off)", "fp_cut_aim_off")
    toggle("Turn fix (invert turning in cutscenes) - only if turning still feels swapped", "fp_turn_fix")
    if imgui.button("Cutscene camera turns the wrong way: flip") then
        config.fp_yaw_sign = -(config.fp_yaw_sign or 1); save_config(); yaw_release()
    end
    local function slider(label, key, lo, hi)
        local changed, value = imgui.slider_float(label, config[key], lo, hi)
        if changed then config[key] = value; save_config() end
    end
    slider("Eyes in front of the head bone (cm)", "fp_eye_forward", -10.0, 40.0)
    slider("Eyes above the head bone (cm)", "fp_eye_up", -30.0, 30.0)
    slider("Cutscenes: eyes in front of the head bone (cm)", "fp_cut_forward", 0.0, 80.0)
    slider("Cutscenes: eyes above the head bone (cm)", "fp_cut_up", -30.0, 30.0)
    imgui.separator()
    toggle("Read the controllers (gestures)", "enabled")
    toggle("Send game input for gestures", "inject_input")
    toggle("Grip/trigger never attack on their own (only swinging attacks)", "block_attack_buttons")
    toggle("Face where I look before attacking", "face_view")
    toggle("Swap B and X (B = dodge / quick skip)", "swap_x_b")
    toggle("Swing direction tilts the stick (attack that way)", "direction_stick")
    toggle("Left trigger = consumables selector", "consume_button")
    toggle("Haptics", "haptics")
    toggle("Log gestures", "debug_log")
    slider("Swing speed needed for EVERY attack and skill (m/s)", "swing_speed", 0.8, 9.0)
    slider("Attack eagerness (higher = fires earlier; 1 = exactly at the speed above)", "eagerness", 0.6, 2.0)
    slider("Skill sectors: degrees around straight down (1) / up (2); the rest = sideways (3)", "skill_sector", 20.0, 80.0)
    slider("Posture-break attack: heavy button held (s)", "crush_charge", 0.2, 2.0)
    slider("Skill: shift alone before the button (s)", "skill_pre", 0.0, 0.4)
    slider("Skill: button held (s)", "skill_hold", 0.05, 0.6)
    slider("Next attack armed when the hand slows below this part of the speed", "rearm_ratio", 0.3, 0.9)
    slider("Shortest time between two attacks (s)", "rearm_gap", 0.05, 0.5)
    slider("Consumables: hand movement to pick (m)", "consume_move", 0.03, 0.20)
    slider("Consumables: seconds in one direction to change the item", "consume_assign", 0.6, 4.0)
    imgui.separator()
    if imgui.collapsing_header("Attacks debug") then
        imgui.text(string.format("Right hand speed now %.2f m/s, accel %.0f m/s2 (fires at %.1f, eagerness %.1f, armed %s)   attacks %d",
            last_speed, swing.accel or 0, config.swing_speed / math.max(0.5, config.eagerness or 1.2), config.eagerness or 1.2, tostring(swing.armed), counters.swing or 0))
        imgui.text(string.format("Modifiers: grip %s  trigger %s  -> %s", grip_held and "HELD" or "-", shift_on and "HELD" or "-",
            (grip_held and shift_on) and "skill" or grip_held and "strong" or shift_on and "posture break" or "normal"))
        imgui.text(string.format("Last attack: %s at %.1f m/s (grip %s, trigger %s)%s", atk_dbg.decision, atk_dbg.speed,
            tostring(atk_dbg.grip), tostring(atk_dbg.trig), atk_dbg.angle and string.format(", angle %.0f deg", atk_dbg.angle) or ""))
        imgui.text(string.format("Swing over threshold -> button sent to the game: %s",
            (atk_dbg.inj and atk_dbg.t_cross) and string.format("%.0f ms", (atk_dbg.inj - atk_dbg.t_cross) * 1000) or "-"))
        imgui.text(string.format("Button held %.2f s per attack (game frame %.0f ms)", attack_press_time(), swing.frame_dt * 1000))
    end
    imgui.text(string.format("Input: %s   left hand moved %.2f sideways, %.2f up   selector %s",
        gate.raw and ("game's own (" .. gate.why .. ")") or "VR gestures", lh_lat - con_ox, lh_up - con_oy, tostring(con_sel)))
    imgui.text(string.format("Right hand speed: %.2f m/s   last: %s   swings %d", last_speed, last_event, counters.swing or 0))
    for name, b in pairs(breaker) do
        if b.off then imgui.text("Feature switched off after errors: " .. name .. " (see log)") end
    end
end

return { tick = tick, xinput = xinput, draw_ui = draw_ui }
