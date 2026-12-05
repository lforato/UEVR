# SAO: Echoes of Aincrad - UEVR mod (Quest 3)

A UEVR Lua mod for playing Echoes of Aincrad (Unreal Engine 5) in VR on a Meta Quest 3,
aiming for a Breath of the Wild style of immersion. Always use a UEVR **nightly** build.

## Status

| Step | Feature | State |
|---|---|---|
| 1 | HUD margins, minimap, notifications, gauges, skills, consumables, dialogue | Working draft, tuned in headset |
| 2 | Weapon in hand, swing attacks, directional skills | Planned |
| 3 | Reach-down consumables bar | Planned |
| 4 | Partner gestures, guard/parry/dodge, wrist HUD, menus | Planned |

## Layout

| File | Goes to | Purpose |
|---|---|---|
| `scripts/sao_hud.lua` | `%APPDATA%\UnrealVRMod\EchoesofAincrad-Win64-Shipping\scripts\` | Tiny loader. Never needs to change. |
| `data/sao_hud_module.lua` | `...\EchoesofAincrad-Win64-Shipping\data\` | The real logic. Hot-reloaded when it changes. |
| `...\data\sao_hud_config.json` | (created by the mod) | Positions, sizes and UEVR overlay values. Reloaded when edited. |

## Install

1. Install SteamVR and connect the Quest 3.
2. Run `.\install.ps1` from this folder.
3. Start the game, inject your UEVR nightly, and play.
4. Open the UEVR overlay (Insert, or L3 + R3) and choose **LuaLoader > Script UI**.

## Fast iteration

After the loader is installed once and scripts have been reset once in UEVR, later changes
need no restart or re-injection:

* Run `.\install.ps1` again and the running game reloads the module within about a second.
* Edit `sao_hud_config.json` (or use the sliders under "Tune each element") and it applies live.

## How the HUD layout works

The HUD is one live widget, `WBP_Cockpit`, with named children (`Minimap`, `FaceButtonGuide`
= attack skills, `DPadGuide` = consumables, `PlayerUnitGauge_*`, ...).

1. A general margin pushes each child away from the edge its canvas anchor sits on.
2. Per-element rules add a fixed offset (and optional size) on top.
3. UEVR overlay values (distance, size, offsets) are set from `uevr_settings` on load.

The overlay type is **Quad**, so `UI_Cylinder_Angle` has no effect for this profile.

## Motion controls (step 2/3 groundwork)

`data/sao_motion_module.lua` (loaded by the same loader) detects Quest 3 gestures:

* **Swing** - right hand faster than `swing_speed`; sideways = light attack, overhead/thrust = heavy.
* **Drink** - a hand held at the mouth for `mouth_hold` seconds uses the selected consumable.
* **Guard** - left hand raised in front of the face holds the guard button.

It is detect-only by default: you feel a buzz and gestures are logged to `sao_widget_log.txt`.
Tick **SEND game input for gestures** in LuaLoader > Script UI once the button mapping in
`sao_motion_config.json` (`buttons`) is verified in the game. The mapping is a best guess.
The loader changed (it now handles several modules and gamepad input), so reset scripts in the UEVR
overlay (or restart the game) once after installing.
