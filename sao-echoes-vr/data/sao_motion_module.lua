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
local CONFIG_VERSION = 3

local defaults = {
    config_version = CONFIG_VERSION,
    enabled = true,          -- detect gestures (buzz + log)
    inject_input = false,    -- actually press game buttons for the gestures (switch on after testing)
    haptics = true,
    debug_log = true,
    swing_speed = 2.2,       -- m/s the right hand must exceed to count as a swing
    swing_cooldown = 0.35,   -- seconds between swings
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
    -- dodge B, sprint L3, belt slots D-pad Left/Up/Right, recovery crystal D-pad Down.
    buttons = { light = "RB", heavy = "RT", item = "DPAD_DOWN", guard = "LB", belt = "", dodge = "B", sprint = "L3",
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
local prev_right = nil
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

local failures, tripped = 0, false
local function tick_inner(engine, delta)
    if not config.enabled or delta <= 0 then return end
    if not vr.is_hmd_active() then return end

    local hmd_p, hmd_r = read_pose(vr.get_hmd_index())
    local rp = read_pose(vr.get_right_controller_index())
    local lp = read_pose(vr.get_left_controller_index())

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
        if last_speed > config.swing_speed and swing_cooldown <= 0.0 then
            local kind = classify_swing(vx, vy, vz, hmd_r)
            swing_cooldown = config.swing_cooldown
            event("swing", string.format("%s %.1f m/s", kind, last_speed))
            haptic("right", 0.08, 0.6)
            press((kind == "overhead" or kind == "thrust") and config.buttons.heavy or config.buttons.light)
        end
    end
    prev_right = { x = rp.x, y = rp.y, z = rp.z }

    -- Drink: either hand at the mouth for mouth_hold seconds --------------
    local mx, my, mz = rotate(hmd_r, 0, -config.mouth_down, -config.mouth_forward)
    mx, my, mz = hmd_p.x + mx, hmd_p.y + my, hmd_p.z + mz
    local at_mouth = dist(rp.x, rp.y, rp.z, mx, my, mz) < config.mouth_radius
        or dist(lp.x, lp.y, lp.z, mx, my, mz) < config.mouth_radius
    if at_mouth then
        mouth_timer = mouth_timer + delta
        if mouth_timer >= config.mouth_hold and not mouth_fired then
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
    local reaching = (hmd_p.y - lp.y) > config.reach_depth and not at_mouth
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
    local raised = math.abs(lp.y - hmd_p.y) < config.guard_height and ahead > config.guard_reach and not at_mouth
    if raised ~= guard_on then
        guard_on = raised
        if raised then event("guard", "up") else debug_log("guard down") end
    end
end

local function tick(engine, delta)
    if tripped then return end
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
    DPAD_LEFT = "XINPUT_GAMEPAD_DPAD_LEFT", DPAD_RIGHT = "XINPUT_GAMEPAD_DPAD_RIGHT",
    L3 = "XINPUT_GAMEPAD_LEFT_THUMB", R3 = "XINPUT_GAMEPAD_RIGHT_THUMB",
}

local function xinput(retval, user_index, state)
    if tripped or not config.inject_input then return end
    local pad = state.Gamepad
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
    local function toggle(label, key)
        local changed, value = imgui.checkbox(label, config[key])
        if changed then config[key] = value; save_config() end
    end
    toggle("Detect gestures (buzz + log)", "enabled")
    toggle("SEND game input for gestures (switch on after testing)", "inject_input")
    toggle("Haptics", "haptics")
    toggle("Log gestures", "debug_log")
    local function slider(label, key, lo, hi)
        local changed, value = imgui.slider_float(label, config[key], lo, hi)
        if changed then config[key] = value; save_config() end
    end
    slider("Swing speed needed (m/s)", "swing_speed", 0.8, 5.0)
    slider("Swing cooldown (s)", "swing_cooldown", 0.1, 1.0)
    slider("Mouth radius (m)", "mouth_radius", 0.05, 0.30)
    slider("Mouth hold time (s)", "mouth_hold", 0.1, 2.0)
    imgui.separator()
    imgui.text(string.format("Right hand speed: %.2f m/s   last: %s", last_speed, last_event))
    imgui.text(string.format("swings %d   drinks %d   guards %d   guard now: %s",
        counters.swing or 0, counters.drink or 0, counters.guard or 0, tostring(guard_on)))
end

return { tick = tick, xinput = xinput, draw_ui = draw_ui }
