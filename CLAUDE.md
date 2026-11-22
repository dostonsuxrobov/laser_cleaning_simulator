# Laser Cleaning Simulator

Godot 4.7 (GDScript) game about stripping rust with a laser. The player cleans
a rusty machine room and the machine comes back to life. The game opens on
the level select (`ui/level_select.tscn`); the levels are listed in
`levels/levels.gd`, in play order: the Generator
(`levels/generator/generator.tscn`, the first level: one small machine, no
ladder), Gearworks (`levels/gearworks/gearworks.tscn`) and the older robot
arm (`levels/robot_arm.tscn`). Start the game with `play.bat`.

## Game design rules

These hold for every level, model and feature. Check new work against them.

1. **Rust only where the player can clean it.** No rust may sit on surface the
   laser cannot properly reach: between meshing gear teeth, on a shaft inside
   its bearing, in a gap against another part or the floor, under a low part,
   behind something. Such surface starts clean. Not even a thin rusty fringe
   is left around it. `tools/reach_tool.gd` enforces this. It takes every
   crevice and every out-of-reach cell out of the zone maps. Run it again after
   **any** change to geometry, placement or player reach.
2. **Plenty of dings.** Each finished zone gives a ding (sound + flash). That
   is the core reward loop, so it must come often but still be earned: about
   one ding per 10–40 s of cleaning, roughly 0.4–4 m² of surface per zone at
   `laser_power = 3`. Split big parts into recognisable pieces (a spoke, one
   face of a tower, a band, an end of an axle), at most 16 zones per cleanable.
   No zone should be a 10 m² slog, and none should be a speck.
3. **Minimal on-screen instructions.** Prompts name only the one action needed
   right now, e.g. `[E] Pick up`, `[LMB] Place`. Don't explain movement such as
   "W up / S down". Controls should be self-evident instead (on the ladder, W
   goes the way the player faces). Every prompt and hint uses the one style:
   `PromptPanel` (`ui/prompt_panel.gd`), a dark rounded box with the key or
   mouse icon (`ui/*_key.png`, `ui/*_click.png`) and a word or two, e.g. the
   LMB icon + "Place". No bare text labels and no "[E]" written out.
   **All prompts and hints appear in the one spot** (bottom centre): build
   them with `PromptPanel.add_to(layer)`, never position one by hand.
   **Only one prompt on screen at a time.** An in-world prompt claims the
   screen with `PromptPanel.set_claim(self, true)` while it matters; the
   tutorial hint hides and comes back once nothing claims the screen.
   Hints teach in context (`ui/hint_system.gd`): one nobody acts on gives way
   after 20 s, one the player already did unprompted is skipped, and Dirt
   Vision and Crouch wait for the moment they are useful.
4. **No UI may catch clicks at the screen centre.** With the mouse captured,
   clicks land there first; a HUD control with the default `mouse_filter`
   (Stop) swallows them before the game sees them. Give HUD controls
   `mouse_filter = Ignore`.
5. **Dirt vision (Q) shows only the dirt.** Objects become fully invisible; no
   ghost shell or outline that could hide dirt behind it. (The timelapse
   camera still sees the parts as they are; see the layers in
   `autoloads/dirt_vision.gd`.)
6. **Reach comes from the ladder.** It is a two-sided A-frame: both sides can be
   climbed, and the player can step onto the top cap and walk off a stepped
   edge to climb back down. Mouse wheel turns it while carried. The laser
   shines through it (it is on physics layer 2; the beam only hits layer 1).
   It stands on the floor only, never on a machine part.
7. **ESC always pauses.** The pause menu and the result screen sit above the
   HUD and every prompt. Past 97 % the pause menu offers "Finish job". The
   job time counts cleaning only: not the pause menu, the start-up scan or
   the finale.
8. **The finished level is the reward.** The machine keeps running behind the
   result screen, and "Look around" lets the player walk through it.
   `machine.gd` can also light one small lamp per finished zone
   (`zone_lamp_paths`), so the machine answers every ding (the Generator).
9. **Beam size is a trade-off** (`gun/sprayer.gd`, Focus): the widest beam
   covers ground fastest, a narrow one burns a spot through far quicker.
10. **The first level teaches by its layout** (`tools/blender/build_generator.py`):
   the player starts facing the smallest zone, one zone is near the floor
   (crouch), one is thin (narrow beam), one is on the far side. With no
    ladder, nothing rusty may sit higher than a standing player can clean.

## Asset pipeline (Gearworks and Generator)

All models and textures of both levels are generated. Don't hand-edit the
outputs.

1. `C:\Blender\blender.exe --background --python tools/blender/build_gearworks.py`
   (zones, finishes and the ladder model are defined there), or
   `.../build_generator.py` for the Generator. The second uses the helpers of
   the first.
2. `godot --headless --import --path .`
3. `godot --path . res://tools/reach_tool.tscn` (the reach pass, rule 1; add
   `-- --level=generator` for the Generator)
4. `godot --headless --import --path .`

When the zone list changes, update `zone_names` of the parts in the level's
scene to match `tools/build/<level>_layout.json`.

## Tools on this machine

- Godot: `C:\Godot\Godot_v4.7.2-stable_win64_console.exe` (not on PATH).
- Blender 5.2: `C:\Blender\blender.exe`.
- Python: bare `python` is the Windows Store stub and hangs. Use
  `C:\Blender\5.2\python\bin\python.exe` (has numpy).

## Tests

They need a real renderer (the dirt mask lives on the GPU), so never run
them with `--headless`. All three must pass before work is done:

- `godot --path . res://tests/generator_test.tscn` (add `-- --shots=<folder>` for screenshots)
- `godot --path . res://tests/gearworks_test.tscn`
- `godot --path . res://tests/cleaning_test.tscn` (robot-arm level)

The robot-arm test prints many `Index p_y = 650 is out of bounds` errors. They
were already there before the Gearworks work and are harmless.
