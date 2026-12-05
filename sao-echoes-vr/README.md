# SAO: Echoes of Aincrad - UEVR mod (Quest 3)

A UEVR Lua mod for playing Echoes of Aincrad (Unreal Engine 5) in VR on a Meta Quest 3,
aiming for a Breath of the Wild style of immersion.

## Status

| Step | Feature | State |
|---|---|---|
| 1 | HUD safe area, minimap and notifications | First draft, **untested in headset** |
| 2 | Weapon in hand, swing attacks, directional skills | Planned |
| 3 | Reach-down consumables bar | Planned |
| 4 | Partner gestures, guard/parry/dodge, wrist HUD, menus | Planned |

## Install

1. Install SteamVR and connect the Quest 3 (Link cable, Air Link or Virtual Desktop).
2. Extract UEVR 1.05 (or a newer nightly) to its own folder.
3. Run `.\install.ps1` from this folder.
4. Start the game, then inject with `UEVRInjector.exe` (target `EchoesofAincrad-Win64-Shipping.exe`).

## Step 1 notes

* All UI shifts inward by one `safe_margin` (default 10%). Tune it live in the UEVR overlay.
* Widget names are **guesses** until the game has run once. With `discovery` on, the script
  writes every widget it finds to `sao_widget_log.txt` in the game's UEVR folder. Send that
  file back and the rule patterns get fixed to the real names.
* Assumption to verify: the minimap sits on the right edge, chat and notifications on the left.
  Each rule's `anchor` is the edge it hugs, so the shift always moves it toward the centre.
