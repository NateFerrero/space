# Space

A first-person Zig game set on the orbital hab **DEEP-89** and in the space around **Tau-9**. The player walks furnished rooms, rides a lift, boards a mini-cargo skiff, and flies it to **Quincy's Trading Post**. Rooms are data, not hardcoded levels. The engine parses them, stitches them together, and renders them.

The visual bar for interiors is `workspaces/spaceship.dfs`: beveled housings, tubes, lamps, keycaps, and live screens. New rooms should feel like that, not like placeholder boxes.

## Tech stack

- **Language:** Zig **0.17.1** (`/home/nate/.local/zig-x86_64-linux-0.17.1` on the usual machine). This is not 0.13/0.14. Do not use default-value function parameters. `std.meta.intToEnum` does not exist; range-check and use `@enumFromInt`.
- **Scenes:** `workspaces/*.dfs`. Each file is one Zig struct literal, parsed with the Zig ZON parser (`src/scene/dfs_parser.zig`). Unknown fields are hard errors.
- **App:** `src/main.zig` → `src/app.zig`. Library surface for tests and the headless runner is `src/lib.zig`.
- **Render:** Sokol via `vendor/sokol_impl.c` and `src/c/gpu_bridge.c`. Mesh, sky, world-quad (screens, plaques, shadows), and UI pipelines. Shaders live in `src/render/shaders/`.
- **Window:** GTK 4 / libadwaita, Wayland pointer-lock protocols, Manette gamepads, FreeType + Fontconfig. Headless smoke uses EGL (`src/c/egl_headless.c`) and does not need a display.
- **Save:** `~/.space/save.zon`, or `SPACE_SAVE_FILE` / `SPACE_SAVE`.

## Layout

| Path | What it is |
| --- | --- |
| `src/app.zig` | Frame loop, input, seating, airlock, scope, HUD |
| `src/camera.zig` | Seated, walk, orbit, free roam, and skiff flight |
| `src/scene/` | Parser, evaluator, expressions, mesh build, add-on stitching, tiles |
| `src/render/` | GPU renderer and GLSL |
| `src/c/` | C bridges (GPU, GTK, gamepad, font, audio, EGL) |
| `src/protocol.zig` | Control activation, toggles, requires-gates |
| `src/transition.zig` | Scene changes and the floating control HUD |
| `src/vehicle.zig` | Skiff fuel, credits, bay pressure |
| `src/tablet/` | AeriesOS e-ink tablet (launcher, notes, bank, VM) |
| `workspaces/` | Every playable room |
| `tests/headless.zig` | GPU smoke. Phases: lift, cabin, skiff, quincy |
| `src/tests.zig` | Unit tests. No GPU |

## Build and check

From the repo root:

```sh
zig build            # compile the game
zig build run        # open the default office
zig build run -- workspaces/cargo_bay_02.dfs
zig build test       # unit tests, no display
zig build smoke      # headless EGL smoke, about 40s, PNGs in tests/out/
```

`zig build test` can exit 0 while the compiler printed errors if you only look at the status line. Read the log. Success looks like `compile exe space debug native success` or `All N tests passed`. A cached compile is fine when the sources are unchanged. Zig hashes contents, so touching a file does not force a rebuild.

If the build fails creating its cache (`AccessDenied` under `~/.cache/zig` or `.zig-cache`), the shell is sandboxed. Run it unsandboxed.

Smoke loads real workspace files. A `.dfs` syntax error shows up there as `parse error:`, and a failed check prints `lift: FAIL`. Screenshots land in `tests/out/`.

## The world

Yaw `0` looks down **local −Z**. Positive yaw looks left (−X). Positive pitch looks up.

- **DEEP-89, Deck B.** `spaceship.dfs` is the office. `corridor.dfs`, `cabin.dfs`, `bulkhead.dfs`, `command_bridge.dfs`, `bridge_spine.dfs`, and `lift_b_north.dfs` connect through doors and the lift.
- **Cargo Bay 02** (`cargo_bay_02.dfs`) is an add-on stitched from the bulkhead. Local origin is the station doorway. **+Z** is back into the ship, **−Z** runs through the bay and out the hangar mouth. The skiff berth is at about `z = -5.40`.
- **Skiff cockpit** (`skiff_cockpit.dfs`) is stitched onto that berth (and onto Quincy's apron). Its origin matches the berth. The pilot's eye is near `(0, 1.28, -0.35)`.
- **Tau-9** (`tau9_space.dfs`) is the flight. Leaving the open hangar loads this scene; the player still flies the skiff. Quincy is ahead, roughly `z = -360`. The plasma city shield must stay see-through.
- **Quincy's Trading Post** is `quincy_hub.dfs` plus the `quincy-*.dfs` tiles and the `quincy_lod_*.dfs` distant shells.

`workspaces/skiff.dfs` is a standalone hull study. The cabin the player sits in is `skiff_cockpit.dfs`.

## Working on a workspace

A `.dfs` file is one struct literal:

```zig
.{
    .space = 1,
    .name = "Room Name",
    .description = "One sentence a player could read.",
    .time = .{ .duration = 16.0, .loop = true },

    .camera = .{
        .mode = .walk, // seated | walk | orbit | fly | vehicle
        .seat_eye = .{ 0.0, 1.58, 0.0 },
        .target = .{ 0.0, 1.4, -2.0 },
        .yaw = 0.0,
        .pitch = -6.0,
        .fov = 62.0,
        .bounds = .{ -2.0, 2.0, -4.0, 1.0 }, // min_x, max_x, min_z, max_z
    },

    .vars = .{
        .lamp = 1.0,
        .pulse = "0.5 + 0.5 * sin(t * tau / 3.0)",
    },

    .materials = .{
        .panel = .{ .albedo = .{ 0.12, 0.13, 0.14 }, .roughness = 0.4, .metallic = 0.3 },
    },

    .nodes = .{
        .{ .shape = .{ .bevel_box = .{ .dim = .{ 1.2, 0.04, 0.6 }, .bevel = 0.008 } }, .pos = .{ 0, 0.8, 0 }, .material = .panel },
    },
}
```

Put a frame comment at the top of any room that gets stitched: origin, which way +Z points, and where the player stands. Cargo Bay 02 and the skiff cockpit are the pattern.

### Geometry

Shapes: `box`, `bevel_box`, `cylinder`, `sphere`, `torus`, `wedge`, `tube` (a point list plus `r`). Prefer `bevel_box` over a raw box for anything the player looks at.

`pos`, `rot` (degrees), and `scale` may be numbers or expression strings. `rot` is Euler `Rz * Ry * Rx`. A child rotates about its parent.

```zig
.rot = .{ 0, 0, "-150 + 280 * skiff_speed_norm" },
.pos = .{ "0.26 + 0.046 * skiff_beacon_x", "1.13 + 0.046 * skiff_beacon_y", -0.67 },
```

Expressions see scene vars plus anything the app publishes with `setRuntime`. Useful calls: `sin`, `cos`, `abs`, `min`, `max`, `clamp`, `mix`, `smoothstep`. `t` is the scene clock. `tau` is available.

### Materials

Fields: `albedo`, `roughness`, `metallic`, `emission`, `pattern`, `sheen`, `transmission`, `ior`, `clearcoat`, `clearcoat_roughness`. `emission` is a vec or an expression string.

`transmission` above **0.90** is the plasma pass: it draws after the sky, does not write depth, and must not hide the city. Canopy glass stays under that (the bay canopy is `0.55`) so it stays in the normal mesh pass.

### Screens and controls

A `.screen` on a node is a world quad facing local +Z. The player must be on the normal side. Themes: `amber`, `green`, `cyan`, `paper`, `plaque`. Modes: `terminal`, `telemetry`, `oscilloscope`, `radar`, `bot_face`, `clock`, `label`. `.states` swap title, lines, or theme when a `when` expression is true. The first match wins.

Controls are what Space activates. The HUD convention is fixed:

- `prompt` is the action while the toggle is **on**.
- `off_prompt` is the action while the toggle is **off**.
- `on_label` / `off_label` are status, not the verb.

A lamp uses `prompt = "Turn Off Lamp"`, `off_prompt = "Turn On Lamp"`, `default_on = true`. A closed door uses `prompt = "Open Door"` while the closed state is the "on" value. Do not invert this. `requires` is a condition such as `"skiff_boarded & station_sealed & bay_clear"`. `!` negates. Unknown control fields fail the parse.

`scope` limits who can see a control. An empty scope on a control inside an add-on is stamped with the link name at stitch time. Host controls keep scope `""`. While the player is seated in the skiff, only `skiff_cockpit` controls are offered. Do not let a seated player activate the bay fuel hose or anything else outside the cabin. Airlock steps they must perform from the seat are dash remotes in the cockpit scene.

### Add-ons, doors, tiles

An add-on is another `.dfs` mounted into the host, the way the lift car and the cargo bay are. Declare it on the host:

```zig
.addons = .{
    .{ .name = "skiff_cockpit", .label = "SKIFF COCKPIT", .scene = "skiff_cockpit.dfs", .pos = .{ 0, 0, -5.40 }, .auto = true, .min_load = 0.15 },
},
```

`auto` summons it as soon as the link exists. Nested links compose through the parent's mount. The stitched scene's `camera.bounds` become extra walkable floor. Doors that should open with the stitch publish `{name}_doors`.

A full scene change (office → corridor, hangar → Tau-9) is a transition, not an add-on. Spawns are named camera specs (`from_corridor`, `from_cargo_bay`) with an `entry_from` pose so the cutscene starts outside and ends at the seat.

Quincy's city is a tile grid (`src/scene/tiles.zig`) plus LOD shells. Distant tiles should stay cheap.

### Making something move

Static mesh plus an expression on `pos` or `rot` is the way to build a needle, lever, or horizon. Publish the number from the app every frame (`state.setRuntime("skiff_speed_norm", …, true)`) and declare the same name in the scene `.vars` so the file still parses alone. The state value wins when it exists.

There is no general "draw this texture" path. Dials, maps, and bezels are meshes and screen quads.

## Systems that cross files

**Skiff flight** (`src/camera.zig` `updateVehicle`). The mouse looks. W/S pitch the nose, A/D roll, E/Q change a throttle that stays put. Velocity is along the hull forward, not along the look direction. Positive pitch is nose up. Positive roll drops the right wing. Fuel burns with throttle, not with the stick.

**Boarding.** Sit in the bay, seal the station from the dash, wait for `bay_pressure` to fall, then open the exterior. The player cannot disembark into vacuum, and cannot operate the exterior until the bay is clear. Those rules live in `src/vehicle.zig` and `App.airlockBlocks`, not only in `requires`, because open and close are not symmetric.

**First person in the ship.** Embarked play is first person. The cockpit mesh is parented to the hull, including pitch and roll. Head look does not drag the dash around.

**Tablet.** AeriesOS is drawn by the app into an e-ink buffer (`src/tablet/`). The bank is host UI (`src/tablet/bank_ui.zig`), not a DFS computer. Its PIN and ledger persist in the save.

## When you change something

- A new control or material field needs a parser arm. If you skip it, the file fails with `unknown … field`.
- Moving a control from the bay floor into the cockpit means updating `tests/skiff_phase.zig`, which looks those controls up by name.
- A shader or pipeline change needs `zig build smoke`, not just `zig build test`. Unit tests do not create a GL context.
- Keep plasma (`transmission > 0.90`) from occluding Quincy. Do not put cockpit glass in that pass.
- Do not commit unless someone asked. Do not push unless someone asked.
