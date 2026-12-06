#!/usr/bin/env python3
"""
Generator for Renn Heavy Spaceport & 16-Dreadnaught Megawarehouse
(`workspaces/quincy_spaceport_macro.dfs`).

Preserves the full 16-slot cartridge & per-dock state interface published by
`src/spaceport.zig` (`sp_ship_0..15_{x,y,z}`, `sp_slot_1..16_present`,
`sp_conv_phase_0..7`, `sp_arm_clamp_0..7`, `sp_arm_reach_0..7`, `sp_dock_busy_0..7`,
`sp_xfer_active/y/z`, `board_dreadnaught_l1`, `board_dreadnaught_u2`, and
`board_dreadnaught_slot_1..16`), while providing:
  - Complete, unobstructed multi-deck catwalk concourses, escalators, high-clearance
    crossover skybridges, and telescoping jetbridges connecting every single one of
    the 16 cartridge berths (plus East Rim Observation Pier & Master Control Tower).
  - Architectural cathedral hangar detailing (portal frames, overhead gantry cranes,
    structural truss columns, fueling umbilicals, bay signage, unobstructed tower &
    pier archways at x = 600m).
  - Sculpted 112m Dreadnaught-class Destroyers matching `dreadnaught_bridge.dfs`
    (chined two-tone armor, superfiring twin railgun batteries, VLS cells, copper
    thermal radiator banks, grapple collars, twin radomes, and quad fusion bells).
"""

from __future__ import annotations
import os


def fmt(v: float) -> str:
    s = f"{v:.2f}"
    if s == "-0.00":
        return "0.00"
    if s.endswith(".00"):
        return s[:-1]
    return s


def v3(x: float, y: float, z: float) -> str:
    return f".{{ {fmt(x)}, {fmt(y)}, {fmt(z)} }}"


# Named 16-ship Dreadnaught roster (slots 1..16)
FLEET_ROSTER: list[tuple[int, str, str, str]] = [
    # (slot_id, ctrl_name, ship_name, pennant)
    (1, "board_dreadnaught_slot_1", "TNS Reliant", "DDG-01"),
    (2, "board_dreadnaught_slot_2", "TNS Defiant", "DDG-02"),
    (3, "board_dreadnaught_slot_3", "TNS Resolute", "DDG-03"),
    (4, "board_dreadnaught_l1", "TNS Vanguard", "DDG-04"),
    (5, "board_dreadnaught_slot_5", "TNS Intrepid", "DDG-05"),
    (6, "board_dreadnaught_slot_6", "TNS Ironclad", "DDG-06"),
    (7, "board_dreadnaught_slot_7", "TNS Valiant", "DDG-07"),
    (8, "board_dreadnaught_slot_8", "TNS Sovereign", "DDG-08"),
    (9, "board_dreadnaught_slot_9", "TNS Sentinel", "DDG-09"),
    (10, "board_dreadnaught_slot_10", "TNS Dauntless", "DDG-10"),
    (11, "board_dreadnaught_slot_11", "TNS Endurance", "DDG-11"),
    (12, "board_dreadnaught_slot_12", "TNS Hyperion", "DDG-12"),
    (13, "board_dreadnaught_slot_13", "TNS Aegis", "DDG-13"),
    (14, "board_dreadnaught_u2", "TNS Bastion", "DDG-14"),
    (15, "board_dreadnaught_slot_15", "TNS Paladin", "DDG-15"),
    (16, "board_dreadnaught_slot_16", "TNS Templar", "DDG-16"),
]

LANE_ZS = [-135.0, -45.0, 45.0, 135.0]
LANE_LETTERS = ["A", "B", "C", "D"]
DECK_KEEL_YS = [4.0, 50.0]
DECK_FLOOR_YS = [16.0, 62.0]
DECK_CODES = ["L1", "U2"]


def slot_geometry(slot_id: int) -> dict[str, float | int | str]:
    zero = slot_id - 1
    group = zero // 2
    deck = group // 4
    lane = group % 4
    col = zero % 2
    hull_x = 365.0 if col == 0 else 515.0
    bridge_x = hull_x + 18.0  # 383.0 or 533.0
    lz = LANE_ZS[lane]
    fy = DECK_FLOOR_YS[deck]
    # Catwalk edge & normal:
    # Lanes A (-135) & B (-45) sit NORTH (-Z) of their catwalk (-115..-105 and -25..-7.2):
    #   Player approaches from +Z looking -Z -> control & screen face +Z (normal = +1).
    # Lanes C (+45) & D (+135) sit SOUTH (+Z) of their catwalk (+15.7..+25 and +105..+115):
    #   Player approaches from -Z looking +Z -> control & screen face -Z (normal = -1).
    north_ship = lz < 0.0
    edge_z = (lz + 20.2) if north_ship else (lz - 20.2)  # -114.8, -24.8, +24.8, +114.8
    ctrl_z = (lz + 20.6) if north_ship else (lz - 20.6)  # -114.4, -24.4, +24.4, +114.4
    walk_z = (lz + 22.0) if north_ship else (lz - 22.0)  # disembark just outside the berth interaction point
    norm_z = 1.0 if north_ship else -1.0
    rot_y = 0.0 if north_ship else 180.0
    return {
        "slot_id": slot_id,
        "deck": deck,
        "lane": lane,
        "col": col,
        "hull_x": hull_x,
        "bridge_x": bridge_x,
        "lane_z": lz,
        "keel_y": DECK_KEEL_YS[deck],
        "floor_y": fy,
        "edge_z": edge_z,
        "ctrl_z": ctrl_z,
        "walk_z": walk_z,
        "norm_z": norm_z,
        "rot_y": rot_y,
        "north_ship": north_ship,
    }


def build_spaceport_macro_dfs() -> str:
    # -------------------------------------------------------------------------
    # 1. ELEVATION-SAFE WALKABLE NETWORK (40 clean non-overlapping rects)
    #    Connects Street/Subway -> Atrium -> L1 Concourse & All 8 L1 Berths
    #    (+ East Skybridge + Rim Observation Pier) -> Dual Escalators ->
    #    U2 Concourse & All 8 U2 Berths (+ U2 Skybridge + Master Control Tower).
    # -------------------------------------------------------------------------
    walk_rects = [
        # Ground forecourt ramp (x = 268..290 -> y = 0..2m) & Atrium floor cut around Subway Escalator [318..346, -8.5..+8.5]
        ".{ 268.0, 290.4, -9.0, 9.0, 0.0, 2.0, 1 }",
        ".{ 290.0, 318.4, -140.0, 140.0, 2.0 }",
        ".{ 345.6, 355.4, -140.0, 140.0, 2.0 }",
        ".{ 318.0, 346.0, -140.0, -8.5, 2.0 }",
        ".{ 318.0, 346.0, 8.5, 140.0, 2.0 }",

        # Three Atrium -> Lower Deck L1 (y = 2 -> 16m) Escalator Ramps at x = 355..395 (North, Central, South)
        ".{ 355.0, 395.0, -92.0, -84.0, 2.0, 16.0, 1 }",
        ".{ 394.8, 406.0, -105.5, -83.8, 16.0 }",
        ".{ 355.0, 395.0, -7.0, 7.0, 2.0, 16.0, 1 }",
        ".{ 355.0, 395.0, 84.0, 92.0, 2.0, 16.0, 1 }",
        ".{ 394.8, 406.0, 83.8, 105.5, 16.0 }",

        # Lower Deck L1 (y = 16.0m): Grand West Concourse (x = 330..345.5) + 3 Wide Longitudinal Boarding Piers
        ".{ 330.0, 345.5, -115.0, 115.0, 16.0 }",
        ".{ 345.0, 592.0, -115.0, -105.0, 16.0 }",
        ".{ 345.0, 592.0, -25.0, -7.2, 16.0 }",
        ".{ 345.0, 592.0, 15.7, 25.0, 16.0 }",
        ".{ 394.8, 410.2, -7.5, 16.0, 16.0 }",
        ".{ 504.8, 514.2, -7.5, 16.0, 16.0 }",
        ".{ 564.0, 592.0, -25.0, 25.0, 16.0 }",
        ".{ 591.5, 692.0, -8.5, 8.5, 16.0 }",
        ".{ 345.0, 592.0, 105.0, 115.0, 16.0 }",

        # Lower Deck L1 High-Clearance East Skybridge (x = 552..562, y = 35.5m -> clears 33.5m Dreadnaught masts!)
        ".{ 514.0, 552.2, -5.0, 5.0, 16.0, 35.5, 1 }",
        ".{ 552.0, 562.0, -65.5, 65.5, 35.5 }",
        ".{ 552.0, 562.0, -105.2, -65.3, 16.0, 35.5, 2 }",
        ".{ 552.0, 562.0, 65.3, 105.2, 35.5, 16.0, 2 }",

        # Dual L1 -> U2 (y = 16 -> 62m) Express Escalators: West Gallery Escalator + Central Spine Escalator
        ".{ 320.0, 330.5, -96.0, -87.8, 16.0 }",
        ".{ 320.0, 329.5, -88.0, 4.0, 16.0, 62.0, 2 }",
        ".{ 320.0, 330.5, 3.8, 12.0, 62.0 }",
        ".{ 410.0, 505.0, 8.5, 15.5, 16.0, 62.0, 1 }",

        # Upper Deck U2 (y = 62.0m): Grand West Sky-Concourse + 3 Wide Longitudinal Boarding Piers
        ".{ 330.0, 345.5, -115.0, 115.0, 62.0 }",
        ".{ 345.0, 592.0, -115.0, -105.0, 62.0 }",
        ".{ 345.0, 592.0, -25.0, -6.8, 62.0 }",
        ".{ 345.0, 592.0, 15.7, 25.0, 62.0 }",
        ".{ 345.0, 409.8, -7.0, 16.0, 62.0 }",
        ".{ 504.8, 514.2, -7.0, 16.0, 62.0 }",
        ".{ 564.0, 572.2, -25.0, 25.0, 62.0 }",
        ".{ 345.0, 592.0, 105.0, 115.0, 62.0 }",

        # Upper Deck U2 High-Clearance East Skybridge (x = 552..562, y = 81.5m -> clears 79.5m U2 Dreadnaught masts!)
        ".{ 514.0, 552.2, -5.0, 5.0, 62.0, 81.5, 1 }",
        ".{ 552.0, 562.0, -65.5, 65.5, 81.5 }",
        ".{ 552.0, 562.0, -105.2, -65.3, 62.0, 81.5, 2 }",
        ".{ 552.0, 562.0, 65.3, 105.2, 81.5, 62.0, 2 }",

        # Master Control Tower Command Stair (y = 62 -> 66m) & Panoramic Observation Deck (x = 586..608)
        ".{ 571.8, 586.4, -6.5, 6.5, 62.0, 66.0, 1 }",
        ".{ 585.8, 608.0, -16.0, 16.0, 66.0 }",
    ]

    # -------------------------------------------------------------------------
    # 2. CONTROLS (Master Tower, East Dock Pier, and ALL 16 Cartridge Berths!)
    # -------------------------------------------------------------------------
    ctrl_blocks: list[str] = [
        """        .{
            .name = "use_spaceport_tower_console",
            .computer = .spaceport_dispatch,
            .label = "Spaceport Master Dispatch",
            .prompt = "Open Fleet & Defense CRT",
            .instructions = "Command the 16-Dreadnaught conveyor belts, robotic launch/catch arms, and crash-defense barricades.",
            .pos = .{ 604.8, 67.35, 0.0 },
            .normal = .{ -1.0, 0.0, 0.0 },
            .max_distance = 8.5,
        },""",
        """        .{
            .name = "use_dock_pier_console",
            .computer = .spaceport_dispatch,
            .label = "East Rim Dock Control",
            .prompt = "Open Dock & Arm Telemetry",
            .instructions = "Edge-of-city observation pier console overlooking the cantilevered robotic grapple arms.",
            .pos = .{ 684.0, 17.25, 0.0 },
            .normal = .{ -1.0, 0.0, 0.0 },
            .max_distance = 9.0,
        },""",
    ]

    for slot_id, cname, ship_name, pennant in FLEET_ROSTER:
        g = slot_geometry(slot_id)
        deck_code = DECK_CODES[int(g["deck"])]
        lane_let = LANE_LETTERS[int(g["lane"])]
        pos_role = "Deep Storage" if int(g["col"]) == 0 else "Ready Position"
        if slot_id == 6:
            label_s = f"{ship_name} • Berth 06"
            hint_s = "Next Departure • Lower L1 / Lane C"
        else:
            label_s = f"{ship_name} • Berth {slot_id:02d}"
            hint_s = f"Deck {deck_code} / Lane {lane_let} • {pos_role}"
        ctrl_blocks.append(f"""        .{{
            .name = "{cname}",
            .label = "{label_s}",
            .set_var = .dread_board_ping,
            .runtime = true,
            .requires = "sp_slot_{slot_id}_present",
            .prompt = "Board {ship_name} ({pennant})",
            .hint = "{hint_s}",
            .instructions = "Cross the telescoping boarding jetbridge onto {ship_name}'s Command Bridge. Press E at the telegraph to transfer to a green robot arm.",
            .pos = {v3(float(g["bridge_x"]), float(g["floor_y"]) + 1.42, float(g["ctrl_z"]))},
            .normal = {v3(0.0, 0.0, float(g["norm_z"]))},
            .max_distance = 7.5,
        }},""")

    # -------------------------------------------------------------------------
    # 3. STATE VARS (all runtime slots & per-dock anims declared with defaults)
    # -------------------------------------------------------------------------
    var_lines = [
        '.pulse = "0.5 + 0.5 * sin(t * tau / 4.0)",',
        '.pulse_fast = "0.5 + 0.5 * sin(t * tau * 2.4)",',
        ".dread_slot_l1_away = 0.0,",
        ".dread_slot_u2_away = 0.0,",
        ".qtp_clearance = 1.0,",
        ".sp_conv_phase = 0.0,",
        ".sp_conv_active = 0.0,",
        ".sp_arm_held = 0.0,",
        ".sp_arm_clamp = 0.0,",
        ".sp_arm_reach = 0.0,",
        ".sp_arm_defend = 0.0,",
        ".sp_barricade = 0.0,",
        ".sp_alert = 0.0,",
        ".sp_ai_x = 0.0,",
        ".sp_ai_clamp = 0.0,",
        ".sp_ai_thrust = 0.0,",
        ".sp_ai_sled = 1.0,",
        ".sp_next_ship_slot = 6.0,",
        ".sp_next_departure_sec = 150.0,",
        ".sp_dispatch_rolling = 0.0,",
        ".sp_xfer_active = 0.0,",
        ".sp_xfer_z = 0.0,",
        ".sp_xfer_y = 1.4,",
        ".sp_cmd_ai_launch = 0.0,",
        ".sp_cmd_barricade_drill = 0.0,",
        ".sp_cmd_reset_alarm = 0.0,",
        ".dread_board_ping = 0.0,",
    ]
    for i in range(8):
        var_lines.append(f".sp_conv_phase_{i} = 0.0,")
        var_lines.append(f".sp_arm_clamp_{i} = 0.0,")
        var_lines.append(f".sp_arm_reach_{i} = 0.0,")
        var_lines.append(f".sp_dock_busy_{i} = 0.0,")
    for s in range(1, 17):
        var_lines.append(f".sp_slot_{s}_present = 1.0,")
    for i in range(16):
        g = slot_geometry(i + 1)
        var_lines.append(f".sp_ship_{i}_x = {fmt(float(g['hull_x']))},")
        var_lines.append(f".sp_ship_{i}_y = {fmt(float(g['keel_y']))},")
        var_lines.append(f".sp_ship_{i}_z = {fmt(float(g['lane_z']))},")

    # -------------------------------------------------------------------------
    # 4. SCENE NODES: CATHEDRAL HANGAR, COMPLETE CATWALKS, JETBRIDGES, DOCKS, SHIPS
    # -------------------------------------------------------------------------
    nodes: list[str] = []
    nw = nodes.append

    # 4A. Megawarehouse Cathedral Shell + Unobstructed East Portal Archways + Overhead Gantry Cranes
    nw("""        .{
            .name = "megawarehouse_shell",
            .children = .{
                // Lower Heavy Deck Slab (y = -0.2..2.0m), framed around Subway Escalator Well [318..346, -8.5..+8.5]
                .{ .shape = .{ .box = .{ .dim = .{ 330.0, 2.2, 193.0 } } }, .pos = .{ 440.0, 0.9, -105.5 }, .material = .deck_concrete },
                .{ .shape = .{ .box = .{ .dim = .{ 330.0, 2.2, 193.0 } } }, .pos = .{ 440.0, 0.9, 105.5 }, .material = .deck_concrete },
                .{ .shape = .{ .box = .{ .dim = .{ 43.0, 2.2, 18.0 } } }, .pos = .{ 296.5, 0.9, 0.0 }, .material = .deck_concrete },
                .{ .shape = .{ .box = .{ .dim = .{ 259.0, 2.2, 18.0 } } }, .pos = .{ 475.5, 0.9, 0.0 }, .material = .deck_concrete },
                // Safety Balustrades & Cyan Portal Arch framing Subway Escalator Arrival Well!
                .{ .shape = .{ .box = .{ .dim = .{ 29.0, 1.15, 0.28 } } }, .pos = .{ 332.0, 2.58, -8.65 }, .material = .brass_trim },
                .{ .shape = .{ .box = .{ .dim = .{ 29.0, 1.15, 0.28 } } }, .pos = .{ 332.0, 2.58, 8.65 }, .material = .brass_trim },
                .{ .shape = .{ .box = .{ .dim = .{ 0.28, 1.15, 17.6 } } }, .pos = .{ 317.6, 2.58, 0.0 }, .material = .brass_trim },
                .{ .shape = .{ .bevel_box = .{ .dim = .{ 0.85, 5.4, 18.4 }, .bevel = 0.08 } }, .pos = .{ 346.5, 5.2, 0.0 }, .material = .hull_dark },
                .{ .pos = .{ 345.95, 5.2, 0.0 }, .rot = .{ 0, -90, 0 }, .screen = .{ .size = .{ 16.8, 1.35 }, .theme = .cyan, .mode = .label, .title = "WELCOME TO RENN SPACEPORT  •  RAMP AHEAD -> BERTHS 01-16", .lines = .{ }, .font_scale = 0.95 } },
                // Sub-hull orbital girder foundation below y = -8.5m (leaves subterranean subway concourse clear!)
                .{ .shape = .{ .box = .{ .dim = .{ 340.0, 8.0, 412.0 } } }, .pos = .{ 440.0, -12.6, 0.0 }, .material = .hull_dark },

                // Upper Heavy Deck U2 Structural Truss Slab at y = 46.0..48.0m (open atrium slot at x = 280..348 so BOTH decks are visible!)
                // Framed cleanly around Central L1->U2 Escalator penetration [410..505, 8.2..15.8]!
                .{ .shape = .{ .box = .{ .dim = .{ 252.0, 2.2, 208.0 } } }, .pos = .{ 474.0, 46.9, -96.0 }, .material = .deck_concrete },
                .{ .shape = .{ .box = .{ .dim = .{ 252.0, 2.2, 184.0 } } }, .pos = .{ 474.0, 46.9, 108.0 }, .material = .deck_concrete },
                .{ .shape = .{ .box = .{ .dim = .{ 62.0, 2.2, 8.2 } } }, .pos = .{ 379.0, 46.9, 12.0 }, .material = .deck_concrete },
                .{ .shape = .{ .box = .{ .dim = .{ 95.0, 2.2, 8.2 } } }, .pos = .{ 552.5, 46.9, 12.0 }, .material = .deck_concrete },
                .{ .shape = .{ .box = .{ .dim = .{ 1.2, 1.4, 396.0 } } }, .pos = .{ 348.2, 46.2, 0.0 }, .material = .hazard },

                // Heavy Inter-Bay Structural Support Stanchions carrying U2 Deck & Cathedral Roof (along z = -90, 0, +90)
                .{
                    .shape = .{ .bevel_box = .{ .dim = .{ 3.4, 94.0, 3.4 }, .bevel = 0.14 } },
                    .pos = .{ 360.0, 48.0, -90.0 },
                    .repeat = .{ .count = 5, .step = .{ 56.0, 0.0, 0.0 } },
                    .material = .hull_dark,
                },
                .{
                    .shape = .{ .bevel_box = .{ .dim = .{ 3.4, 94.0, 3.4 }, .bevel = 0.14 } },
                    .pos = .{ 360.0, 48.0, 90.0 },
                    .repeat = .{ .count = 5, .step = .{ 56.0, 0.0, 0.0 } },
                    .material = .hull_dark,
                },

                // Overhead Traveling Bridge Gantry Cranes under L1 Ceiling (y = 43.8m) & U2 Cathedral Vault (y = 91.8m)
                .{ .prefab = .overhead_gantry_crane, .pos = .{ 405.0, 43.8, 0.0 } },
                .{ .prefab = .overhead_gantry_crane, .pos = .{ 518.0, 43.8, 0.0 } },
                .{ .prefab = .overhead_gantry_crane, .pos = .{ 405.0, 91.8, 0.0 } },
                .{ .prefab = .overhead_gantry_crane, .pos = .{ 518.0, 91.8, 0.0 } },

                // Cathedral Roof Vault at y = 94.0..96.8m + Continuous Skylight Luminaires
                .{ .shape = .{ .box = .{ .dim = .{ 324.0, 2.4, 404.0 } } }, .pos = .{ 440.0, 95.2, 0.0 }, .material = .ind_steel },
                .{ .shape = .{ .box = .{ .dim = .{ 328.0, 1.4, 408.0 } } }, .pos = .{ 440.0, 96.8, 0.0 }, .material = .brass },
                .{ .shape = .{ .box = .{ .dim = .{ 290.0, 0.35, 3.2 } } }, .pos = .{ 445.0, 93.8, -135.0 }, .material = .strip_warm },
                .{ .shape = .{ .box = .{ .dim = .{ 290.0, 0.35, 3.2 } } }, .pos = .{ 445.0, 93.8, -45.0 }, .material = .strip_warm },
                .{ .shape = .{ .box = .{ .dim = .{ 290.0, 0.35, 3.2 } } }, .pos = .{ 445.0, 93.8, 45.0 }, .material = .strip_warm },
                .{ .shape = .{ .box = .{ .dim = .{ 290.0, 0.35, 3.2 } } }, .pos = .{ 445.0, 93.8, 135.0 }, .material = .strip_warm },
                // L1 Under-Slab Bay Illumination Strips (brightens all 8 Lower Deck warships!)
                .{ .shape = .{ .box = .{ .dim = .{ 240.0, 0.30, 2.6 } } }, .pos = .{ 472.0, 45.65, -135.0 }, .material = .strip_warm },
                .{ .shape = .{ .box = .{ .dim = .{ 240.0, 0.30, 2.6 } } }, .pos = .{ 472.0, 45.65, -45.0 }, .material = .strip_warm },
                .{ .shape = .{ .box = .{ .dim = .{ 240.0, 0.30, 2.6 } } }, .pos = .{ 472.0, 45.65, 45.0 }, .material = .strip_warm },
                .{ .shape = .{ .box = .{ .dim = .{ 240.0, 0.30, 2.6 } } }, .pos = .{ 472.0, 45.65, 135.0 }, .material = .strip_warm },

                // North & South Colossal Industrial Side Walls (z = +-200m, 96m tall!) with Exterior Buttresses
                .{ .shape = .{ .box = .{ .dim = .{ 322.0, 94.0, 2.4 } } }, .pos = .{ 440.0, 48.0, -200.0 }, .material = .warehouse_wall },
                .{ .shape = .{ .box = .{ .dim = .{ 322.0, 94.0, 2.4 } } }, .pos = .{ 440.0, 48.0, 200.0 }, .material = .warehouse_wall },
                .{
                    .shape = .{ .box = .{ .dim = .{ 4.5, 96.0, 5.5 } } },
                    .pos = .{ 295.0, 48.0, -201.5 },
                    .repeat = .{ .count = 8, .step = .{ 42.0, 0.0, 0.0 } },
                    .material = .hull_dark,
                },
                .{
                    .shape = .{ .box = .{ .dim = .{ 4.5, 96.0, 5.5 } } },
                    .pos = .{ 295.0, 48.0, 201.5 },
                    .repeat = .{ .count = 8, .step = .{ 42.0, 0.0, 0.0 } },
                    .material = .hull_dark,
                },

                // West City-Facing Grand Facade (x = 280m, with 24m-wide pedestrian archway at z = 0!)
                .{ .shape = .{ .box = .{ .dim = .{ 2.8, 94.0, 186.0 } } }, .pos = .{ 280.0, 48.0, -107.0 }, .material = .warehouse_wall },
                .{ .shape = .{ .box = .{ .dim = .{ 2.8, 94.0, 186.0 } } }, .pos = .{ 280.0, 48.0, 107.0 }, .material = .warehouse_wall },
                .{ .shape = .{ .box = .{ .dim = .{ 2.8, 72.0, 28.0 } } }, .pos = .{ 280.0, 60.0, 0.0 }, .material = .warehouse_wall },
                // Giant Skyline Marquee visible from Founder's Apron!
                .{ .shape = .{ .bevel_box = .{ .dim = .{ 3.2, 11.5, 136.0 }, .bevel = 0.25 } }, .pos = .{ 277.8, 82.0, 0.0 }, .material = .hull_dark },
                .{ .pos = .{ 276.0, 82.0, 0.0 }, .rot = .{ 0, -90, 0 }, .screen = .{ .size = .{ 132.0, 9.2 }, .theme = .amber, .mode = .label, .title = "RENN HEAVY SPACEPORT  •  16-DREADNAUGHT YARD", .lines = .{ }, .font_scale = 1.15 } },

                // East Rim Portal Wall Pillars at x = 600.0m (framing the 8 massive 56m x 38m Dreadnaught Launch Portals!)
                // NOTE: Central x = 600, z = 0 pier is cleanly split around BOTH the L1 Observation Pier Archway (y = 16..23.5m)
                // AND the U2 Master Control Tower room (y = 66..71.5m) so walking is 100% unobstructed!
                .{ .shape = .{ .box = .{ .dim = .{ 4.0, 95.0, 28.0 } } }, .pos = .{ 600.0, 47.5, -186.0 }, .material = .hull_dark },
                .{ .shape = .{ .box = .{ .dim = .{ 4.0, 95.0, 32.0 } } }, .pos = .{ 600.0, 47.5, -90.0 }, .material = .hull_dark },
                .{ .shape = .{ .box = .{ .dim = .{ 4.0, 15.6, 32.0 } } }, .pos = .{ 600.0, 7.8, 0.0 }, .material = .hull_dark },
                .{ .shape = .{ .box = .{ .dim = .{ 4.0, 7.9, 6.8 } } }, .pos = .{ 600.0, 19.55, -12.6 }, .material = .hull_dark },
                .{ .shape = .{ .box = .{ .dim = .{ 4.0, 7.9, 6.8 } } }, .pos = .{ 600.0, 19.55, 12.6 }, .material = .hull_dark },
                .{ .shape = .{ .box = .{ .dim = .{ 4.0, 42.0, 32.0 } } }, .pos = .{ 600.0, 44.5, 0.0 }, .material = .hull_dark },
                .{ .shape = .{ .box = .{ .dim = .{ 4.0, 23.5, 32.0 } } }, .pos = .{ 600.0, 83.25, 0.0 }, .material = .hull_dark },
                .{ .shape = .{ .box = .{ .dim = .{ 4.0, 95.0, 32.0 } } }, .pos = .{ 600.0, 47.5, 90.0 }, .material = .hull_dark },
                .{ .shape = .{ .box = .{ .dim = .{ 4.0, 95.0, 28.0 } } }, .pos = .{ 600.0, 47.5, 186.0 }, .material = .hull_dark },
                // Horizontal lintel beams above Lower & Upper Portals
                .{ .shape = .{ .box = .{ .dim = .{ 4.2, 9.0, 400.0 } } }, .pos = .{ 600.0, 42.5, 0.0 }, .material = .ind_steel },
                .{ .shape = .{ .box = .{ .dim = .{ 4.2, 9.0, 400.0 } } }, .pos = .{ 600.0, 90.5, 0.0 }, .material = .ind_steel },
            },
        },""")

    # 4B. Complete Multi-Deck Catwalks, Escalators, High-Clearance Skybridges & Control Tower!
    catwalk_children: list[str] = [
        """                // Street-facing entrance marker visible from the Quincy city grid.
                .{ .shape = .{ .bevel_box = .{ .dim = .{ 0.62, 5.2, 0.62 }, .bevel = 0.06 } }, .pos = .{ 269.0, 2.8, -8.0 }, .material = .hazard },
                .{ .shape = .{ .bevel_box = .{ .dim = .{ 0.62, 5.2, 0.62 }, .bevel = 0.06 } }, .pos = .{ 289.0, 2.8, -8.0 }, .material = .hazard },
                .{ .shape = .{ .bevel_box = .{ .dim = .{ 21.0, 1.15, 0.72 }, .bevel = 0.05 } }, .pos = .{ 279.0, 5.45, -8.0 }, .material = .brass_trim },
                .{ .pos = .{ 279.0, 5.48, -7.62 }, .screen = .{ .size = .{ 19.8, 0.86 }, .theme = .cyan, .mode = .label, .title = "RENN HEAVY SPACEPORT • 16 DREADNAUGHT BERTHS", .lines = .{ }, .font_scale = 1.1 } },
                .{ .pos = .{ 279.0, 5.48, -8.38 }, .rot = .{ 0, 180, 0 }, .screen = .{ .size = .{ 19.8, 0.86 }, .theme = .amber, .mode = .label, .title = "METRO EXPRESS • CENTRAL APRON → SPACEPORT", .lines = .{ }, .font_scale = 1.1 } },
                .{ .shape = .{ .cylinder = .{ .r = 0.20, .h = 5.0, .sides = 10 } }, .pos = .{ 279.0, 8.45, -8.0 }, .material = .strip_cyan },
                .{ .shape = .{ .sphere = .{ .r = 0.62, .rings = 8, .sectors = 12 } }, .pos = .{ 279.0, 11.1, -8.0 }, .material = .strip_cyan },
                // West Forecourt Entry Ramp (x = 268..290)
                .{ .shape = .{ .box = .{ .dim = .{ 23.0, 0.45, 18.0 } } }, .pos = .{ 279.0, 0.9, 0.0 }, .rot = .{ 0, 0, 5.0 }, .material = .deck_concrete },

                // Three Atrium -> L1 Escalator Ramps (x = 355..395, y = 2 -> 16m, angle = 19.3 deg) + Side Handrails
                .{ .shape = .{ .box = .{ .dim = .{ 42.5, 0.55, 8.4 } } }, .pos = .{ 375.0, 8.85, -88.0 }, .rot = .{ 0, 0, 19.3 }, .material = .ind_steel },
                .{ .shape = .{ .box = .{ .dim = .{ 42.5, 1.10, 0.24 } } }, .pos = .{ 375.0, 9.65, -92.1 }, .rot = .{ 0, 0, 19.3 }, .material = .brass_trim },
                .{ .shape = .{ .box = .{ .dim = .{ 42.5, 1.10, 0.24 } } }, .pos = .{ 375.0, 9.65, -83.9 }, .rot = .{ 0, 0, 19.3 }, .material = .brass_trim },
                .{ .shape = .{ .box = .{ .dim = .{ 11.5, 0.65, 22.0 } } }, .pos = .{ 400.4, 15.68, -94.5 }, .material = .ind_steel },

                .{ .shape = .{ .box = .{ .dim = .{ 42.5, 0.55, 14.4 } } }, .pos = .{ 375.0, 8.85, 0.0 }, .rot = .{ 0, 0, 19.3 }, .material = .ind_steel },
                .{ .shape = .{ .box = .{ .dim = .{ 42.5, 1.10, 0.24 } } }, .pos = .{ 375.0, 9.65, -7.1 }, .rot = .{ 0, 0, 19.3 }, .material = .brass_trim },
                .{ .shape = .{ .box = .{ .dim = .{ 42.5, 1.10, 0.24 } } }, .pos = .{ 375.0, 9.65, 7.1 }, .rot = .{ 0, 0, 19.3 }, .material = .brass_trim },

                .{ .shape = .{ .box = .{ .dim = .{ 42.5, 0.55, 8.4 } } }, .pos = .{ 375.0, 8.85, 88.0 }, .rot = .{ 0, 0, 19.3 }, .material = .ind_steel },
                .{ .shape = .{ .box = .{ .dim = .{ 42.5, 1.10, 0.24 } } }, .pos = .{ 375.0, 9.65, 83.9 }, .rot = .{ 0, 0, 19.3 }, .material = .brass_trim },
                .{ .shape = .{ .box = .{ .dim = .{ 42.5, 1.10, 0.24 } } }, .pos = .{ 375.0, 9.65, 92.1 }, .rot = .{ 0, 0, 19.3 }, .material = .brass_trim },
                .{ .shape = .{ .box = .{ .dim = .{ 11.5, 0.65, 22.0 } } }, .pos = .{ 400.4, 15.68, 94.5 }, .material = .ind_steel },

                // Dual L1 -> U2 Express Escalators:
                // 1) West Atrium Scenic Escalator (x = 324.8, z = -88 -> +4, y = 16 -> 62m, angle = -26.5 deg around X)
                .{ .shape = .{ .box = .{ .dim = .{ 11.0, 0.65, 9.0 } } }, .pos = .{ 325.2, 15.68, -92.0 }, .material = .ind_steel },
                .{ .shape = .{ .box = .{ .dim = .{ 9.8, 0.60, 103.0 } } }, .pos = .{ 324.8, 38.85, -42.0 }, .rot = .{ -26.57, 0, 0 }, .material = .ind_steel },
                .{ .shape = .{ .box = .{ .dim = .{ 0.26, 1.15, 103.0 } } }, .pos = .{ 320.0, 39.65, -42.0 }, .rot = .{ -26.57, 0, 0 }, .material = .brass_trim },
                .{ .shape = .{ .box = .{ .dim = .{ 0.26, 1.15, 103.0 } } }, .pos = .{ 329.6, 39.65, -42.0 }, .rot = .{ -26.57, 0, 0 }, .material = .brass_trim },
                .{ .shape = .{ .box = .{ .dim = .{ 11.0, 0.65, 9.0 } } }, .pos = .{ 325.2, 61.68, 8.0 }, .material = .ind_steel },

                // 2) Central Spine Express Escalator (x = 410..505, z = 12.0, y = 16 -> 62m, angle = 25.8 deg)
                .{ .shape = .{ .box = .{ .dim = .{ 106.0, 0.60, 7.4 } } }, .pos = .{ 457.5, 38.85, 12.0 }, .rot = .{ 0, 0, 25.8 }, .material = .ind_steel },
                .{ .shape = .{ .box = .{ .dim = .{ 106.0, 1.15, 0.25 } } }, .pos = .{ 457.5, 39.65, 8.4 }, .rot = .{ 0, 0, 25.8 }, .material = .brass_trim },
                .{ .shape = .{ .box = .{ .dim = .{ 106.0, 1.15, 0.25 } } }, .pos = .{ 457.5, 39.65, 15.6 }, .rot = .{ 0, 0, 25.8 }, .material = .brass_trim },

                // L1 East Rim Observation Pier extending outside x = 600 Portal Archway (x = 592..692, y = 16.0m)
                .{ .shape = .{ .box = .{ .dim = .{ 102.0, 0.75, 17.2 } } }, .pos = .{ 641.5, 15.62, 0.0 }, .material = .ind_steel },
                .{ .shape = .{ .box = .{ .dim = .{ 102.0, 1.15, 0.26 } } }, .pos = .{ 641.5, 16.58, -8.5 }, .material = .hazard },
                .{ .shape = .{ .box = .{ .dim = .{ 102.0, 1.15, 0.26 } } }, .pos = .{ 641.5, 16.58, 8.5 }, .material = .hazard },
                .{ .shape = .{ .box = .{ .dim = .{ 0.26, 1.15, 17.2 } } }, .pos = .{ 692.4, 16.58, 0.0 }, .material = .hazard },
                .{ .shape = .{ .bevel_box = .{ .dim = .{ 1.1, 1.15, 3.8 }, .bevel = 0.04 } }, .pos = .{ 685.0, 16.58, 0.0 }, .material = .hull_dark },
                .{ .pos = .{ 684.4, 17.25, 0.0 }, .rot = .{ 0, -90, 0 }, .screen = .{ .size = .{ 2.8, 0.78 }, .theme = .cyan, .mode = .terminal, .title = "EAST RIM // ROBOTIC ARMS", .lines = .{ "GREEN BEACON : CATCH READY", "DISPATCH OR DRILL LOCKDOWN" } } },

                // Cantilevered Panoramic Spaceport Master Control Tower (x = 586..608, z = -16..+16, y = 66.0m)
                .{ .shape = .{ .box = .{ .dim = .{ 16.0, 0.55, 13.4 } } }, .pos = .{ 579.0, 63.85, 0.0 }, .rot = .{ 0, 0, 15.9 }, .material = .ind_steel },
                .{ .shape = .{ .box = .{ .dim = .{ 16.0, 1.10, 0.24 } } }, .pos = .{ 579.0, 64.60, -6.6 }, .rot = .{ 0, 0, 15.9 }, .material = .brass_trim },
                .{ .shape = .{ .box = .{ .dim = .{ 16.0, 1.10, 0.24 } } }, .pos = .{ 579.0, 64.60, 6.6 }, .rot = .{ 0, 0, 15.9 }, .material = .brass_trim },
                .{ .shape = .{ .bevel_box = .{ .dim = .{ 24.0, 0.65, 33.0 }, .bevel = 0.08 } }, .pos = .{ 597.0, 65.68, 0.0 }, .material = .hull_dark },
                .{ .shape = .{ .bevel_box = .{ .dim = .{ 24.6, 0.55, 33.6 }, .bevel = 0.08 } }, .pos = .{ 597.0, 71.2, 0.0 }, .material = .brass },
                .{ .shape = .{ .box = .{ .dim = .{ 0.14, 4.8, 32.6 } } }, .pos = .{ 608.8, 68.5, 0.0 }, .material = .tower_glass },
                .{ .shape = .{ .box = .{ .dim = .{ 23.6, 4.8, 0.14 } } }, .pos = .{ 597.0, 68.5, -16.2 }, .material = .tower_glass },
                .{ .shape = .{ .box = .{ .dim = .{ 23.6, 4.8, 0.14 } } }, .pos = .{ 597.0, 68.5, 16.2 }, .material = .tower_glass },
                // Master Dispatch Console inside Control Tower overlooking all 8 Edge Docks!
                .{ .shape = .{ .bevel_box = .{ .dim = .{ 1.4, 1.15, 7.6 }, .bevel = 0.05 } }, .pos = .{ 605.8, 66.58, 0.0 }, .material = .hull_dark },
                .{
                    .pos = .{ 605.05, 67.35, 0.0 },
                    .rot = .{ 0, -90, 0 },
                    .screen = .{
                        .size = .{ 4.2, 0.92 },
                        .theme = .cyan,
                        .mode = .terminal,
                        .title = "SPACEPORT MASTER CONTROL // 16-DREADNAUGHT DISPATCH",
                        .lines = .{
                            "STAGED FLEET   : 16 / 16 DREADNAUGHT DESTROYERS (2 DECKS x 8)",
                            "CONVEYOR BELTS : 8 HEAVY SLIPWAYS -> EAST RIM LAUNCH DOCKS",
                            "ROBOTIC ARMS   : AUTO-RELEASE ON THRUST • AUTO-CATCH <= 14 M/S",
                            "CRASH DEFENSE  : ARMED — AUTO-BARRICADES & DEFLECTS ON THREAT",
                        },
                        .states = .{
                            .{
                                .when = "sp_alert",
                                .theme = .amber,
                                .title = "RED ALERT // CRASH BARRICADE LOCKDOWN ACTIVE!",
                                .lines = .{
                                    "THREAT RADAR   : INCOMING CRASH SUSPECTED — LOCKDOWN ENGAGED!",
                                    "BLAST SHUTTERS : 8 / 8 SEALED (12M ARMORED CHEVRON)",
                                    "ROBOTIC ARMS   : CROSSED DEFENSE POSTURE + REPULSOR FIELD",
                                    "CONVEYOR LINES : EMERGENCY HALTED — USE CONSOLE TO RESET",
                                },
                            },
                            .{
                                .when = "qtp_clearance & !sp_alert",
                                .theme = .green,
                                .title = "CLEARED FOR DEPARTURE / LANDING",
                                .lines = .{
                                    "QTP-SPACEPORT    : CLEARANCE VALID",
                                    "ROBOTIC ARMS     : GREEN WHEN AN ARM IS AVAILABLE",
                                    "SAFE DREADNAUGHT : APPROACH <= 14 M/S",
                                    "CARTRIDGE        : 16 POSITIONS / 8 TRANSFER LANES",
                                },
                            },
                            .{
                                .when = "!qtp_clearance & !sp_alert",
                                .theme = .amber,
                                .title = "DEPARTURE / LANDING HOLD",
                                .lines = .{
                                    "QTP-SPACEPORT    : CLEARANCE REQUIRED",
                                    "HAIL THE MASTER CONTROL TOWER",
                                },
                            },
                        },
                    },
                },"""
    ]

    # Build L1 (y = 16.0m) & U2 (y = 62.0m) Grand West Concourses, 3 Structural Piers, Support Columns, Guardrails & East High-Clearance Skybridges!
    for deck_i, fy in enumerate(DECK_FLOOR_YS):
        dcode = DECK_CODES[deck_i]
        slab_base_y = 2.0 if deck_i == 0 else 48.0
        col_h = fy - slab_base_y - 0.6  # 13.4m
        col_cy = slab_base_y + col_h * 0.5
        sky_y = fy + 19.5  # 35.5m and 81.5m (clears 33.5m / 79.5m Dreadnaught radar masts!)
        b_start = 1 if deck_i == 0 else 9

        catwalk_children.append(f"""
                // =====================================================================
                // DECK {dcode} CATWALK CONCOURSE, 3 STRUCTURAL PIERS & OVERHEAD SKYBRIDGE (y = {fmt(fy)}m)
                // =====================================================================
                // Grand West Concourse (x = 330..345.5, z = -115..+115) behind all 112m ship aft bells
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 16.0, 0.72, 231.0 }}, .bevel = 0.08 }} }}, .pos = {v3(337.8, fy - 0.36, 0.0)}, .material = .ind_steel }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 0.26, 1.12, 231.0 }} }} }}, .pos = {v3(330.0, fy + 0.56, 0.0)}, .material = .brass_trim }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 0.26, 1.12, 79.0 }} }} }}, .pos = {v3(345.5, fy + 0.56, -65.0)}, .material = .hazard }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 0.26, 1.12, 79.0 }} }} }}, .pos = {v3(345.5, fy + 0.56, 65.0)}, .material = .hazard }},
                // Overhead Concourse Wayfinding Banner
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 0.65, 1.35, 36.0 }}, .bevel = 0.06 }} }}, .pos = {v3(338.0, fy + 4.4, 0.0)}, .material = .hull_dark }},
                .{{ .pos = {v3(338.4, fy + 4.4, 0.0)}, .rot = .{{ 0, 90, 0 }}, .screen = .{{ .size = .{{ 34.8, 1.05 }}, .theme = .cyan, .mode = .label, .title = "DECK {dcode} CONCOURSE  •  ← NORTH BERTHS {b_start:02d}-{b_start+3:02d}  |  SOUTH BERTHS {b_start+4:02d}-{b_start+7:02d} →", .lines = .{{ }}, .font_scale = 0.92 }} }},

                // 1) North Boarding Pier (x = 345..592, z = -115..-105, 10m wide) + Under-Deck Columns & Guardrails
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 248.0, 0.75, 10.4 }}, .bevel = 0.08 }} }}, .pos = {v3(468.5, fy - 0.38, -110.0)}, .material = .ind_steel }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 246.0, 0.10, 0.22 }} }} }}, .pos = {v3(468.5, fy + 0.04, -113.8)}, .material = .strip_cyan }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 248.0, 1.12, 0.24 }} }} }}, .pos = {v3(468.5, fy + 0.56, -104.9)}, .material = .brass_trim }},
                .{{
                    .shape = .{{ .box = .{{ .dim = .{{ 1.2, {fmt(col_h)}, 1.2 }} }} }},
                    .pos = {v3(356.0, col_cy, -110.0)},
                    .repeat = .{{ .count = 7, .step = .{{ 36.0, 0.0, 0.0 }} }},
                    .material = .hull_dark,
                }},

                // 2) Central Grand Mezzanine (x = 345..592, z = -25..+25, cut around Central Escalator [410..505, 8.2..15.8])
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 248.0, 0.75, 33.2 }}, .bevel = 0.08 }} }}, .pos = {v3(468.5, fy - 0.38, -8.4)}, .material = .ind_steel }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 248.0, 0.75, 9.4 }}, .bevel = 0.08 }} }}, .pos = {v3(468.5, fy - 0.38, 20.4)}, .material = .ind_steel }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 65.0, 0.75, 8.0 }} }} }}, .pos = {v3(377.5, fy - 0.38, 12.0)}, .material = .ind_steel }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 87.0, 0.75, 8.0 }} }} }}, .pos = {v3(548.5, fy - 0.38, 12.0)}, .material = .ind_steel }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 246.0, 0.10, 0.22 }} }} }}, .pos = {v3(468.5, fy + 0.04, -23.8)}, .material = .strip_cyan }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 246.0, 0.10, 0.22 }} }} }}, .pos = {v3(468.5, fy + 0.04, 23.8)}, .material = .strip_cyan }},
                .{{
                    .shape = .{{ .box = .{{ .dim = .{{ 1.4, {fmt(col_h)}, 1.4 }} }} }},
                    .pos = {v3(356.0, col_cy, -18.0)},
                    .repeat = .{{ .count = 7, .step = .{{ 36.0, 0.0, 0.0 }} }},
                    .material = .hull_dark,
                }},
                .{{
                    .shape = .{{ .box = .{{ .dim = .{{ 1.4, {fmt(col_h)}, 1.4 }} }} }},
                    .pos = {v3(356.0, col_cy, 18.0)},
                    .repeat = .{{ .count = 7, .step = .{{ 36.0, 0.0, 0.0 }} }},
                    .material = .hull_dark,
                }},

                // 3) South Boarding Pier (x = 345..592, z = +105..+115, 10m wide) + Under-Deck Columns & Guardrails
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 248.0, 0.75, 10.4 }}, .bevel = 0.08 }} }}, .pos = {v3(468.5, fy - 0.38, 110.0)}, .material = .ind_steel }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 246.0, 0.10, 0.22 }} }} }}, .pos = {v3(468.5, fy + 0.04, 113.8)}, .material = .strip_cyan }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 248.0, 1.12, 0.24 }} }} }}, .pos = {v3(468.5, fy + 0.56, 104.9)}, .material = .brass_trim }},
                .{{
                    .shape = .{{ .box = .{{ .dim = .{{ 1.2, {fmt(col_h)}, 1.2 }} }} }},
                    .pos = {v3(356.0, col_cy, 110.0)},
                    .repeat = .{{ .count = 7, .step = .{{ 36.0, 0.0, 0.0 }} }},
                    .material = .hull_dark,
                }},

                // 4) East High-Clearance Overhead Crossover Skybridge (x = 552..562, y = {fmt(sky_y)}m -> clears 112m Dreadnaught masts!)
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 10.4, 0.72, 132.0 }}, .bevel = 0.08 }} }}, .pos = {v3(557.0, sky_y - 0.36, 0.0)}, .material = .ind_steel }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 0.24, 1.15, 132.0 }} }} }}, .pos = {v3(551.9, sky_y + 0.56, 0.0)}, .material = .hazard }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 0.24, 1.15, 132.0 }} }} }}, .pos = {v3(562.1, sky_y + 0.56, 0.0)}, .material = .hazard }},
                // Central Spine Skybridge Ramp (x = 514..552, z = -5..+5, angle = 27.1 deg)
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 43.0, 0.55, 10.2 }} }} }}, .pos = {v3(533.0, fy + 9.65, 0.0)}, .rot = .{{ 0, 0, 27.1 }}, .material = .ind_steel }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 43.0, 1.10, 0.22 }} }} }}, .pos = {v3(533.0, fy + 10.45, -5.0)}, .rot = .{{ 0, 0, 27.1 }}, .material = .brass_trim }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 43.0, 1.10, 0.22 }} }} }}, .pos = {v3(533.0, fy + 10.45, 5.0)}, .rot = .{{ 0, 0, 27.1 }}, .material = .brass_trim }},
                // North & South Skybridge Ramps down to North & South Piers (outside +-65m ship lanes, angle = +-26.0 deg)
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 10.2, 0.55, 44.5 }} }} }}, .pos = {v3(557.0, fy + 9.65, -85.2)}, .rot = .{{ -26.0, 0, 0 }}, .material = .ind_steel }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 0.22, 1.10, 44.5 }} }} }}, .pos = {v3(552.0, fy + 10.45, -85.2)}, .rot = .{{ -26.0, 0, 0 }}, .material = .brass_trim }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 0.22, 1.10, 44.5 }} }} }}, .pos = {v3(562.0, fy + 10.45, -85.2)}, .rot = .{{ -26.0, 0, 0 }}, .material = .brass_trim }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 10.2, 0.55, 44.5 }} }} }}, .pos = {v3(557.0, fy + 9.65, 85.2)}, .rot = .{{ 26.0, 0, 0 }}, .material = .ind_steel }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 0.22, 1.10, 44.5 }} }} }}, .pos = {v3(552.0, fy + 10.45, 85.2)}, .rot = .{{ 26.0, 0, 0 }}, .material = .brass_trim }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 0.22, 1.10, 44.5 }} }} }}, .pos = {v3(562.0, fy + 10.45, 85.2)}, .rot = .{{ 26.0, 0, 0 }}, .material = .brass_trim }},""")

        # Ship-side safety guardrails along the 4 boarding edges (-114.9, -24.9, +24.9, +114.9),
        # interrupted cleanly at x = 383 (+-3.5m) and x = 533 (+-3.5m) for the 16 Jetbridge Boarding Gates!
        for edge_z in [-114.9, -24.9, 24.9, 114.9]:
            # 3 segments: [345.5 .. 379.2], [386.8 .. 529.2], [536.8 .. 592.0]
            for rx0, rx1 in [(345.5, 379.2), (386.8, 529.2), (536.8, 592.0)]:
                rlen = rx1 - rx0
                rcx = 0.5 * (rx0 + rx1)
                catwalk_children.append(
                    f"                .{{ .shape = .{{ .box = .{{ .dim = .{{ {fmt(rlen)}, 1.12, 0.22 }} }} }}, .pos = {v3(rcx, fy + 0.56, edge_z)}, .material = .hazard }},"
                )

    nw(f"""        .{{
            .name = "gantries_and_control_tower",
            .children = .{{
{chr(10).join(catwalk_children)}
            }},
        }},""")

    # 4C. 16 Retractable Telescoping Boarding Jetbridges + Berth Portals + Lateral Transfer Track!
    berth_children: list[str] = [
        """                // Cross-track rails at x=468/536 meet the transfer carriage wheels
                // (x=502 +/- 34) while the 74m table supports the ship's under-keel sled.
                .{ .shape = .{ .box = .{ .dim = .{ 3.0, 1.2, 360.0 } } }, .pos = .{ 468.0, 1.7, 0.0 }, .material = .hull_dark },
                .{ .shape = .{ .box = .{ .dim = .{ 3.0, 1.2, 360.0 } } }, .pos = .{ 536.0, 1.7, 0.0 }, .material = .hull_dark },
                .{ .shape = .{ .box = .{ .dim = .{ 3.0, 1.2, 360.0 } } }, .pos = .{ 468.0, 47.7, 0.0 }, .material = .hull_dark },
                .{ .shape = .{ .box = .{ .dim = .{ 3.0, 1.2, 360.0 } } }, .pos = .{ 536.0, 47.7, 0.0 }, .material = .hull_dark },
                .{
                    .name = "single_hull_cross_transfer_carriage",
                    .pos = .{ 502.0, "sp_xfer_y", "sp_xfer_z" },
                    .scale = .{ "sp_xfer_active", "sp_xfer_active", "sp_xfer_active" },
                    .children = .{
                        .{ .shape = .{ .bevel_box = .{ .dim = .{ 74.0, 1.8, 42.0 }, .bevel = 0.25 } }, .material = .ind_steel },
                        .{ .shape = .{ .box = .{ .dim = .{ 68.0, 0.16, 0.55 } } }, .pos = .{ 0.0, 0.98, -19.0 }, .material = .hazard },
                        .{ .shape = .{ .box = .{ .dim = .{ 68.0, 0.16, 0.55 } } }, .pos = .{ 0.0, 0.98, 19.0 }, .material = .hazard },
                        .{ .shape = .{ .cylinder = .{ .r = 1.6, .h = 1.2, .sides = 10 } }, .pos = .{ -34.0, 1.5, 0.0 }, .material = .brass },
                        .{ .shape = .{ .cylinder = .{ .r = 1.6, .h = 1.2, .sides = 10 } }, .pos = .{ 34.0, 1.5, 0.0 }, .material = .brass },
                    },
                },"""
    ]

    for slot_id, _cname, ship_name, pennant in FLEET_ROSTER:
        g = slot_geometry(slot_id)
        bx = float(g["bridge_x"])
        fy = float(g["floor_y"])
        ez = float(g["edge_z"])
        ry = float(g["rot_y"])
        dcode = DECK_CODES[int(g["deck"])]
        llet = LANE_LETTERS[int(g["lane"])]
        role_tag = "DEEP" if int(g["col"]) == 0 else "READY"
        theme = "cyan" if int(g["col"]) == 1 else "amber"
        pres = f"sp_slot_{slot_id}_present"
        # Side kiosk offset so the 4.3m-wide jetbridge gate post (+-2.15) never overlaps the 2.45m kiosk!
        kiosk_x = bx - 3.75 if bool(g["north_ship"]) else bx + 3.75
        sign_z = ez + (0.38 if bool(g["north_ship"]) else -0.38)
        umbilical_x = float(g["hull_x"]) - 8.0
        berth_children.append(f"""                // Berth {slot_id:02d}: {ship_name} ({pennant}) — Fixed Gate Arch + Retracting Telescoping Jetbridge + Fuel Umbilical
                .{{ .name = "berth_gate_{slot_id:02d}", .prefab = .berth_gate_arch, .pos = {v3(bx, fy, ez)}, .rot = .{{ 0.0, {fmt(ry)}, 0.0 }} }},
                .{{ .name = "berth_jetbridge_{slot_id:02d}", .prefab = .telescoping_jetbridge, .pos = {v3(bx, fy, ez)}, .rot = .{{ 0.0, {fmt(ry)}, 0.0 }}, .scale = .{{ "{pres}", "{pres}", "{pres}" }} }},
                .{{ .name = "berth_umbilical_{slot_id:02d}", .prefab = .fuel_umbilical_tower, .pos = {v3(umbilical_x, float(g["keel_y"]) - 2.0, ez)}, .rot = .{{ 0.0, {fmt(ry)}, 0.0 }} }},
                .{{ .name = "berth_panel_{slot_id:02d}", .prefab = .cartridge_boarding_panel, .pos = {v3(kiosk_x, fy + 1.45, ez)}, .rot = .{{ 0.0, {fmt(ry)}, 0.0 }}, .scale = .{{ "{pres}", "{pres}", "{pres}" }} }},
                .{{ .name = "berth_label_{slot_id:02d}", .pos = {v3(bx, fy + 3.65, sign_z)}, .rot = .{{ 0.0, {fmt(ry)}, 0.0 }}, .screen = .{{ .size = .{{ 5.2, 0.52 }}, .theme = .{theme}, .mode = .label, .title = "BERTH {slot_id:02d} • {ship_name.upper()} ({pennant}) • {dcode}/{llet} {role_tag}", .font_scale = 0.88 }} }},""")

    berth_children.append("""                // Scheduled Departure Call Beacon on Berth 06 (TNS Ironclad)
                .{ .shape = .{ .sphere = .{ .r = 0.50, .rings = 7, .sectors = 10 } }, .pos = .{ 533.0, 20.6, 24.5 }, .material = .manifest_beacon },
                .{
                    .pos = .{ 536.2, 20.2, 24.5 },
                    .rot = .{ 0, 180, 0 },
                    .screen = .{
                        .size = .{ 3.4, 1.0 },
                        .theme = .amber,
                        .mode = .terminal,
                        .title = "NEXT DEPARTURE • TNS IRONCLAD",
                        .lines = .{ "LOWER L1 • LANE C • BERTH 06", "METRO → RAMP → SOUTH PROMENADE" },
                        .states = .{
                            .{
                                .when = "sp_dispatch_rolling",
                                .theme = .amber,
                                .title = "TNS IRONCLAD • ON THE MOVE",
                                .lines = .{ "FOLLOW GREEN ARM MARKERS", "NEXT CALL IN HUD / SPACEPORT BOARD" },
                            },
                        },
                    },
                },""")

    nw(f"""        .{{
            .name = "cartridge_access_and_transfer",
            .children = .{{
{chr(10).join(berth_children)}
            }},
        }},""")

    # 4D. Fixed Robotic Arm Foundations on all 8 Cantilevered Edge Docks
    found_children: list[str] = []
    for deck_i, keel_y in enumerate(DECK_KEEL_YS):
        cyl_y = 5.5 if deck_i == 0 else 51.5
        tie_y = 3.0 if deck_i == 0 else 49.2
        pad_y = 2.5 if deck_i == 0 else 48.7
        for lz in LANE_ZS:
            for side_z in [lz - 29.5, lz + 29.5]:
                found_children.append(f"                .{{ .shape = .{{ .cylinder = .{{ .r = 2.8, .h = 8.6, .sides = 14 }} }}, .pos = {v3(668.0, cyl_y, side_z)}, .material = .ind_steel }},")
                found_children.append(f"                .{{ .shape = .{{ .box = .{{ .dim = .{{ 68.0, 2.4, 2.8 }} }} }}, .pos = {v3(634.0, tie_y, side_z)}, .material = .hull_dark }},")
                found_children.append(f"                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 8.0, 0.8, 8.0 }}, .bevel = 0.15 }} }}, .pos = {v3(668.0, pad_y, side_z)}, .material = .brass }},")
                found_children.append(f"                .{{ .shape = .{{ .cylinder = .{{ .r = 0.22, .h = 4.4, .sides = 8 }} }}, .pos = {v3(668.0, keel_y + 8.0, side_z)}, .material = .brass }},")

    nw(f"""        .{{
            .name = "robotic_arm_fixed_foundations",
            .children = .{{
{chr(10).join(found_children)}
            }},
        }},""")

    # 4E. 8 Conveyor Slipways + 8 Cantilevered Docks + 16 Articulated Robotic Arms + 8 Blast Shutters
    for deck_i, keel_y in enumerate(DECK_KEEL_YS):
        bed_y = keel_y - 2.0  # 2.0m and 48.0m
        for lane_i, lz in enumerate(LANE_ZS):
            dock_idx = deck_i * 4 + lane_i
            if dock_idx == 2:
                clamp_expr = f"max(sp_ai_clamp, sp_arm_clamp_{dock_idx})"
                reach_expr = f"max(sp_ai_clamp, sp_arm_reach_{dock_idx})"
                active_expr = f"max(sp_ai_clamp, max(sp_arm_clamp_{dock_idx}, sp_arm_reach_{dock_idx}))"
            else:
                clamp_expr = f"sp_arm_clamp_{dock_idx}"
                reach_expr = f"sp_arm_reach_{dock_idx}"
                active_expr = f"max(sp_arm_clamp_{dock_idx}, sp_arm_reach_{dock_idx})"

            nw(f"""        .{{
            .name = "conveyor_and_dock_{dock_idx}",
            .children = .{{
                // Heavy Conveyor Track Bed (x = 295..716) + Cantilevered Orbital Dock Girder Spine (x = 600..718)
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 422.0, 1.1, 26.0 }} }} }}, .pos = {v3(505.0, bed_y + 0.45, lz)}, .material = .hull_dark }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 118.0, 4.8, 34.0 }} }} }}, .pos = {v3(659.0, bed_y - 2.2, lz)}, .material = .ind_steel }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 118.0, 0.85, 1.2 }} }} }}, .pos = {v3(659.0, bed_y + 1.2, lz - 16.4)}, .material = .hazard }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 118.0, 0.85, 1.2 }} }} }}, .pos = {v3(659.0, bed_y + 1.2, lz + 16.4)}, .material = .hazard }},
                // Animated Conveyor Belt Tread Slats scrolling Eastward with `sp_conv_phase_{dock_idx}`!
                .{{
                    .shape = .{{ .box = .{{ .dim = .{{ 3.6, 0.28, 22.0 }} }} }},
                    .pos = .{{ "302.0 + 18.0 * sp_conv_phase_{dock_idx}", {fmt(bed_y + 1.12)}, {fmt(lz)} }},
                    .repeat = .{{ .count = 23, .step = .{{ 18.0, 0.0, 0.0 }} }},
                    .material = .hazard,
                }},
                // Paired readiness beacons on the fixed robotic-arm foundations.
                .{{ .shape = .{{ .sphere = .{{ .r = 1.15, .rings = 6, .sectors = 8 }} }}, .pos = {v3(668.0, keel_y + 11.0, lz - 29.5)}, .material = .arm_status_{dock_idx} }},
                .{{ .shape = .{{ .sphere = .{{ .r = 1.15, .rings = 6, .sectors = 8 }} }}, .pos = {v3(668.0, keel_y + 11.0, lz + 29.5)}, .material = .arm_status_{dock_idx} }},

                // TITANIC ARTICULATED ROBOTIC LAUNCH / CATCH / DEFENSE ARMS (Port & Starboard at x = 668m!)
                .{{
                    .pos = {v3(668.0, keel_y + 6.0, lz - 29.5)},
                    .rot = .{{ "-18.0 + 26.0 * {clamp_expr} + 20.0 * {reach_expr} + 58.0 * sp_arm_defend", "90.0 * (1.0 - {active_expr}) - 135.0 * sp_arm_defend", 0.0 }},
                    .prefab = .robotic_dock_arm_port,
                }},
                .{{
                    .pos = {v3(668.0, keel_y + 6.0, lz + 29.5)},
                    .rot = .{{ "18.0 - 26.0 * {clamp_expr} - 20.0 * {reach_expr} - 58.0 * sp_arm_defend", "-90.0 * (1.0 - {active_expr}) + 135.0 * sp_arm_defend", 0.0 }},
                    .prefab = .robotic_dock_arm_stbd,
                }},

                // 12m-THICK ARMORED CRASH BARRICADE BLAST SHUTTER + REPULSOR BARRIER (`sp_barricade` slams it shut!)
                .{{
                    .shape = .{{ .bevel_box = .{{ .dim = .{{ 5.5, 36.0, 56.0 }}, .bevel = 0.25 }} }},
                    .pos = .{{ 601.5, "{fmt(keel_y + 52.0)} - 36.0 * sp_barricade", {fmt(lz)} }},
                    .material = .barricade_armor,
                }},
                .{{
                    .shape = .{{ .box = .{{ .dim = .{{ 0.65, 34.0, 52.0 }} }} }},
                    .pos = .{{ 704.0, "{fmt(keel_y + 16.0)}", {fmt(lz)} }},
                    .scale = .{{ 1.0, "0.001 + 0.999 * sp_barricade", 1.0 }},
                    .material = .repulsor_grid,
                }},
            }},
        }},""")

    # 4F. ALL 16 CARTRIDGE DREADNAUGHT WARSHIPS (`sp_ship_0..15_{x,y,z}`)
    for i in range(16):
        slot_num = i + 1
        pref = "ai_showcase_dreadnaught" if i == 5 else "staged_dreadnaught"
        nw(
            f'        .{{ .name = "dreadnaught_bay_{slot_num:02d}", .prefab = .{pref}, .pos = .{{ "sp_ship_{i}_x", "sp_ship_{i}_y", "sp_ship_{i}_z" }}, .rot = .{{ 0.0, -90.0, 0.0 }} }},'
        )

    return f"""// =====================================================================================================
// RENN HEAVY SPACEPORT & 16-DREADNAUGHT MEGAWAREHOUSE (`quincy_spaceport_macro.dfs`)
//
// Auto-stitched on Quincy's Eastern Industrial Rim (`x = +280m .. +718m, z = -200m .. +200m, y = 0 .. 96m`).
// Stages 16 true-scale (112m) Dreadnaught-class Destroyers across 2 stacked heavy decks (8 per deck),
// with full column-supported catwalk concourses, overhead crossover skybridges, telescoping boarding
// jetbridges to every cartridge berth, 8 heavy conveyor slipways, 8 cantilevered edge-of-city robotic
// launch/catch docks, and 8 armored crash-barricade blast shutters + repulsor shields.
// =====================================================================================================
.{{
    .space = 1,
    .name = "Quincy // Renn Heavy Dreadnaught Spaceport",
    .description = "Double-decker 16-Dreadnaught industrial spaceport with full catwalk & jetbridge network, conveyor slipways, robotic auto-catch/auto-release dock arms, and crash-defense blast barricades.",
    .time = .{{ .duration = 32.0, .loop = true }},

    .camera = .{{
        .mode = .walk,
        .seat_eye = .{{ 596.0, 67.58, 0.0 }},
        .target = .{{ 668.0, 42.0, 0.0 }},
        .yaw = -90.0,
        .pitch = -10.0,
        .fov = 62.0,
        .far = 4000.0,
        .walk_speed = 4.2,
        .bounds = .{{ 586.0, 608.0, -16.0, 16.0 }},
    }},

    .walkable = .{{
        {",\n        ".join(walk_rects)},
    }},

    .computers = .{{
        .spaceport_dispatch = .{{
            .title = "RENN SPACEPORT // FLEET & DEFENSE CONTROL",
            .subtitle = "16-DREADNAUGHT STAGING • CONVEYORS • CRASH BARRICADE",
            .theme = .cyan,
            .usage_guide = "Dispatch any of the 16 cartridge ships. Rear-column hulls are transferred around their ready-slot blocker onto a spare robot arm before the requested ship rolls out.",
            .lines = .{{
                "WAREHOUSE CAPACITY : 16 DREADNAUGHT DESTROYERS (DECK L1 + DECK U2)",
                "CARTRIDGE         : 16 HULLS • 8 LANES • 2 DEEP • ALL JETBRIDGES LIVE",
                "CONVEYOR SLIPWAYS  : IDLE UNTIL A TRANSFER IS CALLED",
                "ROBOTIC ARMS      : GREEN = CATCH READY • CAPTURE <= 14 M/S",
                "CRASH BARRICADE    : AUTO-SEALS & REJECTS HIGH-SPEED APPROACHES",
                "> SELECT SPACEPORT COMMAND",
            }},
            .actions = .{{
                .{{
                    .label = "Dispatch Dreadnaught (Conveyor -> Launch)",
                    .desc = "Rolls TNS Ironclad out on Conveyor Lane C to the Robotic Arms for live orbital launch & catch.",
                    .set_var = .sp_cmd_ai_launch,
                    .toast = "Conveyor Sled 02 engaged — rolling 112m Dreadnaught to East Rim!",
                    .close_on_exec = true,
                }},
                .{{
                    .label = "Toggle Crash Barricade Lockdown Drill",
                    .desc = "Slams all 8 armored blast shutters, halts conveyors, and locks robotic arms in defense stance.",
                    .toggle_var = .sp_cmd_barricade_drill,
                    .toast = "Toggled Spaceport Crash-Defense Barricade Drill",
                    .close_on_exec = false,
                }},
                .{{
                    .label = "Reset Perimeter Alarm & Open Docks",
                    .desc = "Clears any triggered crash lockdown and retracts blast barricades.",
                    .set_var = .sp_cmd_reset_alarm,
                    .toast = "Spaceport Perimeter: ALL CLEAR — Docks open for slow auto-catch",
                    .close_on_exec = true,
                }},
            }},
        }},
    }},

    .controls = .{{
{chr(10).join(ctrl_blocks)}
    }},

    .vars = .{{
        {chr(10).join("        " + ln for ln in var_lines).lstrip()}
    }},

    .lights = .{{
        .{{ .name = "warehouse_l1_glow", .pos = .{{ 460.0, 36.0, 0.0 }}, .color = .{{ 1.0, 0.78, 0.48 }}, .intensity = 3.6, .radius = 240.0 }},
        .{{ .name = "warehouse_u2_glow", .pos = .{{ 480.0, 86.0, 0.0 }}, .color = .{{ 0.55, 0.88, 1.0 }}, .intensity = 3.4, .radius = 240.0 }},
        .{{ .name = "east_rim_docks", .pos = .{{ 675.0, 42.0, 0.0 }}, .color = .{{ 0.38, 0.92, 1.0 }}, .intensity = 3.0, .radius = 180.0 }},
        .{{ .name = "dock_worklight_0", .pos = .{{ 668.0, 26.0, -135.0 }}, .color = .{{ 0.42, 0.88, 0.56 }}, .intensity = "0.35 + 5.2 * sp_dock_busy_0", .radius = 52.0 }},
        .{{ .name = "dock_worklight_1", .pos = .{{ 668.0, 26.0, -45.0 }}, .color = .{{ 0.42, 0.88, 0.56 }}, .intensity = "0.35 + 5.2 * sp_dock_busy_1", .radius = 52.0 }},
        .{{ .name = "dock_worklight_2", .pos = .{{ 668.0, 26.0, 45.0 }}, .color = .{{ 0.42, 0.88, 0.56 }}, .intensity = "0.35 + 5.2 * sp_dock_busy_2", .radius = 52.0 }},
        .{{ .name = "dock_worklight_3", .pos = .{{ 668.0, 26.0, 135.0 }}, .color = .{{ 0.42, 0.88, 0.56 }}, .intensity = "0.35 + 5.2 * sp_dock_busy_3", .radius = 52.0 }},
        .{{ .name = "dock_worklight_4", .pos = .{{ 668.0, 72.0, -135.0 }}, .color = .{{ 0.42, 0.88, 0.56 }}, .intensity = "0.35 + 5.2 * sp_dock_busy_4", .radius = 52.0 }},
        .{{ .name = "dock_worklight_5", .pos = .{{ 668.0, 72.0, -45.0 }}, .color = .{{ 0.42, 0.88, 0.56 }}, .intensity = "0.35 + 5.2 * sp_dock_busy_5", .radius = 52.0 }},
        .{{ .name = "dock_worklight_6", .pos = .{{ 668.0, 72.0, 45.0 }}, .color = .{{ 0.42, 0.88, 0.56 }}, .intensity = "0.35 + 5.2 * sp_dock_busy_6", .radius = 52.0 }},
        .{{ .name = "dock_worklight_7", .pos = .{{ 668.0, 72.0, 135.0 }}, .color = .{{ 0.42, 0.88, 0.56 }}, .intensity = "0.35 + 5.2 * sp_dock_busy_7", .radius = 52.0 }},
    }},

    .materials = .{{
        .deck_concrete = .{{ .albedo = .{{ 0.28, 0.30, 0.34 }}, .roughness = 0.54, .metallic = 0.28, .pattern = .city_plaza, .pattern_scale = 0.18, .pattern_strength = 0.85 }},
        .warehouse_wall = .{{ .albedo = .{{ 0.38, 0.41, 0.46 }}, .roughness = 0.46, .metallic = 0.58, .pattern = .facade_warehouse, .pattern_scale = 0.14, .pattern_strength = 0.92 }},
        .ind_steel = .{{ .albedo = .{{ 0.44, 0.47, 0.52 }}, .roughness = 0.38, .metallic = 0.70, .pattern = .facade_industrial, .pattern_scale = 0.22, .pattern_strength = 0.88 }},
        .hull_dark = .{{ .albedo = .{{ 0.11, 0.13, 0.17 }}, .roughness = 0.42, .metallic = 0.78, .pattern = .hull_panel, .pattern_scale = 0.28, .pattern_strength = 0.36 }},
        .hull_slate = .{{ .albedo = .{{ 0.23, 0.27, 0.33 }}, .roughness = 0.46, .metallic = 0.58, .pattern = .hull_panel, .pattern_scale = 0.42, .pattern_strength = 0.30 }},
        .linen = .{{ .albedo = .{{ 0.80, 0.78, 0.72 }}, .roughness = 0.88, .pattern = .fabric, .pattern_scale = 5.0, .pattern_strength = 0.10, .sheen = 0.30 }},
        .dread_hull = .{{ .albedo = .{{ 0.30, 0.34, 0.40 }}, .roughness = 0.36, .metallic = 0.74, .pattern = .hull_panel, .pattern_scale = 0.20, .pattern_strength = 0.42 }},
        .dread_trim = .{{ .albedo = .{{ 0.56, 0.59, 0.64 }}, .roughness = 0.26, .metallic = 0.84 }},
        .brass = .{{ .albedo = .{{ 0.84, 0.64, 0.30 }}, .roughness = 0.25, .metallic = 0.86 }},
        .brass_trim = .{{ .albedo = .{{ 0.74, 0.58, 0.32 }}, .roughness = 0.24, .metallic = 0.82 }},
        .copper = .{{ .albedo = .{{ 0.76, 0.46, 0.28 }}, .roughness = 0.28, .metallic = 0.82 }},
        .radiator_copper = .{{ .albedo = .{{ 0.68, 0.38, 0.22 }}, .roughness = 0.32, .metallic = 0.80, .pattern = .grid, .pattern_scale = 1.5, .pattern_strength = 0.45 }},
        .pennant_red = .{{ .albedo = .{{ 0.74, 0.17, 0.14 }}, .roughness = 0.40, .metallic = 0.28 }},
        .arm_orange = .{{ .albedo = .{{ 0.90, 0.48, 0.14 }}, .roughness = 0.34, .metallic = 0.55 }},
        .hazard = .{{ .albedo = .{{ 0.90, 0.64, 0.14 }}, .roughness = 0.44, .pattern = .hazard, .pattern_scale = 0.75, .pattern_strength = 0.52 }},
        .strip_cyan = .{{ .albedo = .{{ 0.4, 0.95, 1.0 }}, .roughness = 0.18, .emission = .{{ 0.5, 1.9, 2.4 }} }},
        .barricade_armor = .{{ .albedo = .{{ 0.24, 0.22, 0.24 }}, .roughness = 0.38, .metallic = 0.80, .pattern = .hazard, .pattern_scale = 0.35, .pattern_strength = 0.65 }},
        .tower_glass = .{{ .albedo = .{{ 0.55, 0.80, 0.92 }}, .roughness = 0.06, .transmission = 0.55, .ior = 1.48 }},
        .repulsor_grid = .{{ .albedo = .{{ 1.0, 0.22, 0.16 }}, .roughness = 0.08, .emission = "[2.8, 0.35, 0.20] * sp_barricade * (0.55 + 0.45 * pulse_fast)", .transmission = 0.72, .ior = 1.12 }},
        .status_beacon = .{{ .albedo = .{{ 0.24, 0.92, 0.42 }}, .roughness = 0.18, .emission = "[0.25, 2.4, 0.65] * qtp_clearance * (1.0 - sp_alert) + [2.8, 0.18, 0.10] * sp_alert + [2.1, 1.0, 0.16] * (1.0 - qtp_clearance)" }},
        .arm_status_0 = .{{ .albedo = .{{ 0.24, 0.92, 0.42 }}, .roughness = 0.18, .emission = "[0.25, 2.4, 0.65] * qtp_clearance * (1.0 - sp_alert) * (1.0 - sp_dock_busy_0) + [2.8, 0.18, 0.10] * sp_alert + [2.1, 1.0, 0.16] * sp_dock_busy_0" }},
        .arm_status_1 = .{{ .albedo = .{{ 0.24, 0.92, 0.42 }}, .roughness = 0.18, .emission = "[0.25, 2.4, 0.65] * qtp_clearance * (1.0 - sp_alert) * (1.0 - sp_dock_busy_1) + [2.8, 0.18, 0.10] * sp_alert + [2.1, 1.0, 0.16] * sp_dock_busy_1" }},
        .arm_status_2 = .{{ .albedo = .{{ 0.24, 0.92, 0.42 }}, .roughness = 0.18, .emission = "[0.25, 2.4, 0.65] * qtp_clearance * (1.0 - sp_alert) * (1.0 - sp_dock_busy_2) + [2.8, 0.18, 0.10] * sp_alert + [2.1, 1.0, 0.16] * sp_dock_busy_2" }},
        .arm_status_3 = .{{ .albedo = .{{ 0.24, 0.92, 0.42 }}, .roughness = 0.18, .emission = "[0.25, 2.4, 0.65] * qtp_clearance * (1.0 - sp_alert) * (1.0 - sp_dock_busy_3) + [2.8, 0.18, 0.10] * sp_alert + [2.1, 1.0, 0.16] * sp_dock_busy_3" }},
        .arm_status_4 = .{{ .albedo = .{{ 0.24, 0.92, 0.42 }}, .roughness = 0.18, .emission = "[0.25, 2.4, 0.65] * qtp_clearance * (1.0 - sp_alert) * (1.0 - sp_dock_busy_4) + [2.8, 0.18, 0.10] * sp_alert + [2.1, 1.0, 0.16] * sp_dock_busy_4" }},
        .arm_status_5 = .{{ .albedo = .{{ 0.24, 0.92, 0.42 }}, .roughness = 0.18, .emission = "[0.25, 2.4, 0.65] * qtp_clearance * (1.0 - sp_alert) * (1.0 - sp_dock_busy_5) + [2.8, 0.18, 0.10] * sp_alert + [2.1, 1.0, 0.16] * sp_dock_busy_5" }},
        .arm_status_6 = .{{ .albedo = .{{ 0.24, 0.92, 0.42 }}, .roughness = 0.18, .emission = "[0.25, 2.4, 0.65] * qtp_clearance * (1.0 - sp_alert) * (1.0 - sp_dock_busy_6) + [2.8, 0.18, 0.10] * sp_alert + [2.1, 1.0, 0.16] * sp_dock_busy_6" }},
        .arm_status_7 = .{{ .albedo = .{{ 0.24, 0.92, 0.42 }}, .roughness = 0.18, .emission = "[0.25, 2.4, 0.65] * qtp_clearance * (1.0 - sp_alert) * (1.0 - sp_dock_busy_7) + [2.8, 0.18, 0.10] * sp_alert + [2.1, 1.0, 0.16] * sp_dock_busy_7" }},
        .manifest_beacon = .{{ .albedo = .{{ 1.0, 0.68, 0.20 }}, .roughness = 0.18, .emission = "[0.25, 2.4, 0.65] * (1.0 - sp_dispatch_rolling) + [2.4, 1.1, 0.16] * sp_dispatch_rolling" }},
        .strip_warm = .{{ .albedo = .{{ 1.0, 0.88, 0.68 }}, .roughness = 0.20, .emission = .{{ 2.3, 1.75, 1.0 }} }},
        .fusion_idle = .{{ .albedo = .{{ 0.05, 0.07, 0.09 }}, .roughness = 0.32, .metallic = 0.62 }},
        .fusion_ai = .{{ .albedo = .{{ 0.07, 0.10, 0.13 }}, .roughness = 0.18, .metallic = 0.50, .emission = "[0.65, 2.4, 3.6] * sp_ai_thrust" }},
        .nav_port = .{{ .albedo = .{{ 1.0, 0.20, 0.16 }}, .roughness = 0.2, .emission = .{{ 2.2, 0.22, 0.16 }} }},
        .nav_stbd = .{{ .albedo = .{{ 0.20, 1.0, 0.45 }}, .roughness = 0.2, .emission = .{{ 0.20, 2.2, 0.60 }} }},
    }},

    .prefabs = .{{
        // Overhead Traveling Bridge Gantry Crane spanning 380m across all 4 ship lanes!
        .overhead_gantry_crane = .{{
            .children = .{{
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 2.6, 2.2, 388.0 }} }} }}, .pos = .{{ -2.8, 0.0, 0.0 }}, .material = .hazard }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 2.6, 2.2, 388.0 }} }} }}, .pos = .{{ 2.8, 0.0, 0.0 }}, .material = .hazard }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 9.4, 1.8, 12.0 }}, .bevel = 0.12 }} }}, .pos = .{{ 0.0, -1.6, -90.0 }}, .material = .hull_dark }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 9.4, 1.8, 12.0 }}, .bevel = 0.12 }} }}, .pos = .{{ 0.0, -1.6, 90.0 }}, .material = .hull_dark }},
                .{{ .shape = .{{ .cylinder = .{{ .r = 0.35, .h = 5.5, .sides = 8 }} }}, .pos = .{{ 0.0, -4.8, -90.0 }}, .material = .dread_trim }},
                .{{ .shape = .{{ .cylinder = .{{ .r = 0.35, .h = 5.5, .sides = 8 }} }}, .pos = .{{ 0.0, -4.8, 90.0 }}, .material = .dread_trim }},
            }},
        }},

        // Fixed Berth Gate Archway on the Catwalk Edge
        .berth_gate_arch = .{{
            .children = .{{
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 0.48, 3.8, 0.48 }}, .bevel = 0.05 }} }}, .pos = .{{ -2.15, 1.9, 0.0 }}, .material = .hull_dark }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 0.48, 3.8, 0.48 }}, .bevel = 0.05 }} }}, .pos = .{{ 2.15, 1.9, 0.0 }}, .material = .hull_dark }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 5.6, 0.62, 0.68 }}, .bevel = 0.06 }} }}, .pos = .{{ 0.0, 3.65, 0.0 }}, .material = .brass_trim }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 3.8, 0.08, 0.14 }} }} }}, .pos = .{{ 0.0, 3.28, 0.22 }}, .material = .strip_cyan }},
            }},
        }},

        // Retractable Telescoping Boarding Jetbridge spanning from Catwalk Edge (z = 0) to Ship Bridge Hatch (z = -15.4m)!
        .telescoping_jetbridge = .{{
            .children = .{{
                // Extending Walk Deck & Bellows Collar docking into Dreadnaught Bridge Airlock
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 3.1, 0.32, 15.4 }}, .bevel = 0.05 }} }}, .pos = .{{ 0.0, 0.72, -7.7 }}, .rot = .{{ 5.2, 0.0, 0.0 }}, .material = .ind_steel }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 0.12, 2.35, 15.0 }} }} }}, .pos = .{{ -1.48, 1.95, -7.6 }}, .rot = .{{ 5.2, 0.0, 0.0 }}, .material = .tower_glass }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 0.12, 2.35, 15.0 }} }} }}, .pos = .{{ 1.48, 1.95, -7.6 }}, .rot = .{{ 5.2, 0.0, 0.0 }}, .material = .tower_glass }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 3.35, 0.24, 15.2 }}, .bevel = 0.05 }} }}, .pos = .{{ 0.0, 3.18, -7.6 }}, .rot = .{{ 5.2, 0.0, 0.0 }}, .material = .hull_slate }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 2.4, 0.08, 14.2 }} }} }}, .pos = .{{ 0.0, 3.02, -7.6 }}, .rot = .{{ 5.2, 0.0, 0.0 }}, .material = .strip_warm }},
                // Cushioned Brass Airlock Seal Collar against Hull
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 3.5, 2.85, 0.65 }}, .bevel = 0.08 }} }}, .pos = .{{ 0.0, 2.65, -15.1 }}, .material = .brass }},
            }},
        }},

        // Deuterium Fueling & Cryo-Coolant Umbilical Stanchion beside each Cartridge Slot
        .fuel_umbilical_tower = .{{
            .children = .{{
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 1.6, 12.5, 1.6 }}, .bevel = 0.10 }} }}, .pos = .{{ 0.0, 6.25, -1.8 }}, .material = .hull_dark }},
                .{{ .shape = .{{ .cylinder = .{{ .r = 0.28, .h = 11.8, .sides = 8 }} }}, .pos = .{{ -0.55, 6.2, -1.2 }}, .material = .copper }},
                .{{ .shape = .{{ .cylinder = .{{ .r = 0.22, .h = 11.8, .sides = 8 }} }}, .pos = .{{ 0.55, 6.2, -1.2 }}, .material = .brass }},
                .{{ .shape = .{{ .sphere = .{{ .r = 0.36, .rings = 6, .sectors = 8 }} }}, .pos = .{{ 0.0, 12.8, -1.8 }}, .material = .strip_cyan }},
            }},
        }},

        // Oversized articulated grapples: hydraulic shoulders, twin rams, elbow bearings,
        // deep capture jaws and live readiness beacons sized for a 112m hull.
        .robotic_dock_arm_port = .{{
            .children = .{{
                .{{ .shape = .{{ .cylinder = .{{ .r = 3.2, .h = 7.0, .sides = 14 }} }} , .material = .hull_dark }},
                .{{ .shape = .{{ .torus = .{{ .major = 3.0, .minor = 0.42, .sides = 14, .tube_sides = 6 }} }}, .pos = .{{ 0.0, 2.5, 0.0 }}, .rot = .{{ 90.0, 0.0, 0.0 }}, .material = .dread_trim }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 4.8, 4.2, 20.0 }}, .bevel = 0.22 }} }}, .pos = .{{ 0.0, 4.0, 9.0 }}, .rot = .{{ -18.0, 0.0, 0.0 }}, .material = .arm_orange }},
                .{{ .shape = .{{ .torus = .{{ .major = 2.6, .minor = 0.38, .sides = 14, .tube_sides = 6 }} }}, .pos = .{{ 0.0, 7.0, 20.0 }}, .rot = .{{ 90.0, 0.0, 0.0 }}, .material = .brass_trim }},
                .{{ .shape = .{{ .cylinder = .{{ .r = 0.42, .h = 11.0, .sides = 10 }} }}, .pos = .{{ -1.65, 5.7, 18.5 }}, .rot = .{{ 90.0, 0.0, 0.0 }}, .material = .dread_trim }},
                .{{ .shape = .{{ .cylinder = .{{ .r = 0.42, .h = 11.0, .sides = 10 }} }}, .pos = .{{ 1.65, 5.7, 18.5 }}, .rot = .{{ 90.0, 0.0, 0.0 }}, .material = .dread_trim }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 4.2, 3.8, 17.0 }}, .bevel = 0.18 }} }}, .pos = .{{ 0.0, 8.8, 29.0 }}, .rot = .{{ 12.0, 0.0, 0.0 }}, .material = .dread_trim }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 8.8, 6.2, 2.8 }}, .bevel = 0.22 }} }}, .pos = .{{ 0.0, 10.4, 39.0 }}, .material = .hull_dark }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 1.8, 7.2, 4.6 }}, .bevel = 0.12 }} }}, .pos = .{{ -3.4, 10.3, 39.0 }}, .rot = .{{ 0.0, 0.0, -8.0 }}, .material = .hazard }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 1.8, 7.2, 4.6 }}, .bevel = 0.12 }} }}, .pos = .{{ 3.4, 10.3, 39.0 }}, .rot = .{{ 0.0, 0.0, 8.0 }}, .material = .hazard }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 8.8, 0.34, 1.0 }} }} }}, .pos = .{{ 0.0, 13.65, 39.0 }}, .material = .brass_trim }},
                .{{ .shape = .{{ .sphere = .{{ .r = 1.25, .rings = 7, .sectors = 10 }} }}, .pos = .{{ 0.0, 14.7, 38.5 }}, .material = .status_beacon }},
            }},
        }},
        .robotic_dock_arm_stbd = .{{
            .children = .{{
                .{{ .shape = .{{ .cylinder = .{{ .r = 3.2, .h = 7.0, .sides = 14 }} }} , .material = .hull_dark }},
                .{{ .shape = .{{ .torus = .{{ .major = 3.0, .minor = 0.42, .sides = 14, .tube_sides = 6 }} }}, .pos = .{{ 0.0, 2.5, 0.0 }}, .rot = .{{ 90.0, 0.0, 0.0 }}, .material = .dread_trim }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 4.8, 4.2, 20.0 }}, .bevel = 0.22 }} }}, .pos = .{{ 0.0, 4.0, -9.0 }}, .rot = .{{ 18.0, 0.0, 0.0 }}, .material = .arm_orange }},
                .{{ .shape = .{{ .torus = .{{ .major = 2.6, .minor = 0.38, .sides = 14, .tube_sides = 6 }} }}, .pos = .{{ 0.0, 7.0, -20.0 }}, .rot = .{{ 90.0, 0.0, 0.0 }}, .material = .brass_trim }},
                .{{ .shape = .{{ .cylinder = .{{ .r = 0.42, .h = 11.0, .sides = 10 }} }}, .pos = .{{ -1.65, 5.7, -18.5 }}, .rot = .{{ 90.0, 0.0, 0.0 }}, .material = .dread_trim }},
                .{{ .shape = .{{ .cylinder = .{{ .r = 0.42, .h = 11.0, .sides = 10 }} }}, .pos = .{{ 1.65, 5.7, -18.5 }}, .rot = .{{ 90.0, 0.0, 0.0 }}, .material = .dread_trim }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 4.2, 3.8, 17.0 }}, .bevel = 0.18 }} }}, .pos = .{{ 0.0, 8.8, -29.0 }}, .rot = .{{ -12.0, 0.0, 0.0 }}, .material = .dread_trim }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 8.8, 6.2, 2.8 }}, .bevel = 0.22 }} }}, .pos = .{{ 0.0, 10.4, -39.0 }}, .material = .hull_dark }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 1.8, 7.2, 4.6 }}, .bevel = 0.12 }} }}, .pos = .{{ -3.4, 10.3, -39.0 }}, .rot = .{{ 0.0, 0.0, 8.0 }}, .material = .hazard }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 1.8, 7.2, 4.6 }}, .bevel = 0.12 }} }}, .pos = .{{ 3.4, 10.3, -39.0 }}, .rot = .{{ 0.0, 0.0, -8.0 }}, .material = .hazard }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 8.8, 0.34, 1.0 }} }} }}, .pos = .{{ 0.0, 13.65, -39.0 }}, .material = .brass_trim }},
                .{{ .shape = .{{ .sphere = .{{ .r = 1.25, .rings = 7, .sectors = 10 }} }}, .pos = .{{ 0.0, 14.7, -38.5 }}, .material = .status_beacon }},
            }},
        }},

        // =========================================================================
        // REFINED 112m x 38m x 30m STAGED DREADNAUGHT-CLASS DESTROYER
        // Matches hero `dreadnaught_bridge.dfs`: chined two-tone armor, knife-edge
        // prow, superfiring twin railgun batteries, VLS cells, copper radiators,
        // brass grapple collars, bridge airlock collars, twin radomes & QUAD fusion bells!
        // =========================================================================
        .staged_dreadnaught = .{{
            .children = .{{
                // Heavy Tracked Conveyor Cradle Sled + Brass Docking Clamps
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 24.5, 1.8, 76.0 }}, .bevel = 0.18 }} }}, .pos = .{{ 0.0, -0.8, -23.0 }}, .material = .hazard }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 12.6, 2.6, 90.0 }} }} }}, .pos = .{{ 0.0, 1.4, -30.0 }}, .material = .hull_dark }},

                // Layered Two-Tone Main Hull Casemate & Stepped Knife-Edge Destroyer Prow
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 18.6, 6.2, 86.0 }}, .bevel = 0.42 }} }}, .pos = .{{ 0.0, 5.4, -28.0 }}, .material = .dread_hull }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 16.2, 3.6, 78.0 }}, .bevel = 0.32 }} }}, .pos = .{{ 0.0, 9.2, -26.0 }}, .material = .hull_slate }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 12.6, 6.2, 26.0 }}, .bevel = 0.35 }} }}, .pos = .{{ 0.0, 5.4, -78.0 }}, .material = .dread_hull }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 8.2, 4.8, 12.0 }}, .bevel = 0.28 }} }}, .pos = .{{ 0.0, 5.6, -90.0 }}, .material = .hull_slate }},
                .{{ .shape = .{{ .wedge = .{{ .dim = .{{ 11.8, 3.6, 24.0 }} }} }}, .pos = .{{ 0.0, 9.6, -75.0 }}, .material = .dread_trim }},
                .{{ .shape = .{{ .cylinder = .{{ .r_bottom = 0.50, .r_top = 0.14, .h = 13.0, .sides = 8 }} }}, .pos = .{{ 0.0, 6.6, -98.0 }}, .rot = .{{ 90, 0, 0 }}, .material = .dread_trim }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 12.8, 0.55, 3.6 }} }} }}, .pos = .{{ 0.0, 8.85, -69.0 }}, .material = .pennant_red }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 12.8, 0.38, 1.6 }} }} }}, .pos = .{{ 0.0, 8.88, -65.0 }}, .material = .brass }},

                // Foredeck Weather Deck + Superfiring Twin-Barrel Railgun Batteries (Turret A & Turret B)
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 14.4, 1.8, 48.0 }}, .bevel = 0.22 }} }}, .pos = .{{ 0.0, 10.2, -46.0 }}, .material = .hull_dark }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 4.8, 1.8, 5.8 }}, .bevel = 0.16 }} }}, .pos = .{{ 0.0, 12.3, -58.0 }}, .material = .dread_trim }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 0.58, 0.58, 10.2 }} }} }}, .pos = .{{ -1.1, 12.5, -64.5 }}, .material = .hull_dark }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 0.58, 0.58, 10.2 }} }} }}, .pos = .{{ 1.1, 12.5, -64.5 }}, .material = .hull_dark }},
                .{{ .shape = .{{ .cylinder = .{{ .r = 3.8, .h = 1.8, .sides = 12 }} }}, .pos = .{{ 0.0, 11.8, -39.0 }}, .material = .hull_slate }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 4.8, 1.8, 5.8 }}, .bevel = 0.16 }} }}, .pos = .{{ 0.0, 14.0, -39.0 }}, .material = .dread_trim }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 0.58, 0.58, 10.2 }} }} }}, .pos = .{{ -1.1, 14.2, -45.5 }}, .material = .hull_dark }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 0.58, 0.58, 10.2 }} }} }}, .pos = .{{ 1.1, 14.2, -45.5 }}, .material = .hull_dark }},

                // Sculpted Broadside Sponsons (38m beam), Copper Radiators, Grapple Hardpoints & Nav Strobes
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 10.2, 6.4, 64.0 }}, .bevel = 0.38 }} }}, .pos = .{{ -13.9, 5.2, -22.0 }}, .material = .hull_dark }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 10.2, 6.4, 64.0 }}, .bevel = 0.38 }} }}, .pos = .{{ 13.9, 5.2, -22.0 }}, .material = .hull_dark }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 7.8, 2.2, 54.0 }}, .bevel = 0.24 }} }}, .pos = .{{ -13.2, 9.0, -21.0 }}, .material = .hull_slate }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 7.8, 2.2, 54.0 }}, .bevel = 0.24 }} }}, .pos = .{{ 13.2, 9.0, -21.0 }}, .material = .hull_slate }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 1.4, 2.6, 36.0 }} }} }}, .pos = .{{ -9.4, 8.8, -18.0 }}, .material = .radiator_copper }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 1.4, 2.6, 36.0 }} }} }}, .pos = .{{ 9.4, 8.8, -18.0 }}, .material = .radiator_copper }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 1.3, 5.6, 5.8 }}, .bevel = 0.12 }} }}, .pos = .{{ -19.0, 5.4, -18.0 }}, .material = .hazard }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 1.3, 5.6, 5.8 }}, .bevel = 0.12 }} }}, .pos = .{{ 19.0, 5.4, -18.0 }}, .material = .hazard }},
                .{{ .shape = .{{ .sphere = .{{ .r = 0.65, .rings = 5, .sectors = 8 }} }}, .pos = .{{ -19.2, 8.8, -51.0 }}, .material = .nav_port }},
                .{{ .shape = .{{ .sphere = .{{ .r = 0.65, .rings = 5, .sectors = 8 }} }}, .pos = .{{ 19.2, 8.8, -51.0 }}, .material = .nav_stbd }},

                // Tiered Citadel Superstructure, Bridge Glazing, Brass Jetbridge Collars, Radomes & Mast
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 14.2, 4.2, 30.0 }}, .bevel = 0.28 }} }}, .pos = .{{ 0.0, 11.4, -8.0 }}, .material = .dread_hull }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 9.6, 3.9, 8.2 }}, .bevel = 0.16 }} }}, .pos = .{{ 0.0, 15.6, -18.0 }}, .material = .tower_glass }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 9.9, 0.55, 8.8 }}, .bevel = 0.12 }} }}, .pos = .{{ 0.0, 17.65, -18.0 }}, .material = .hull_dark }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 0.55, 2.55, 2.25 }}, .bevel = 0.08 }} }}, .pos = .{{ -4.85, 14.45, -18.0 }}, .material = .brass }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 0.55, 2.55, 2.25 }}, .bevel = 0.08 }} }}, .pos = .{{ 4.85, 14.45, -18.0 }}, .material = .brass }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 23.0, 11.4, 21.0 }}, .bevel = 0.38 }} }}, .pos = .{{ 0.0, 7.2, 6.2 }}, .material = .hull_dark }},
                .{{ .shape = .{{ .sphere = .{{ .r = 1.60, .rings = 7, .sectors = 10 }} }}, .pos = .{{ -4.6, 15.2, -6.5 }}, .material = .linen }},
                .{{ .shape = .{{ .sphere = .{{ .r = 1.60, .rings = 7, .sectors = 10 }} }}, .pos = .{{ 4.6, 15.2, -6.5 }}, .material = .linen }},
                .{{ .shape = .{{ .cylinder = .{{ .r_bottom = 0.85, .r_top = 0.28, .h = 10.5, .sides = 8 }} }}, .pos = .{{ 0.0, 23.2, -13.5 }}, .material = .dread_trim }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 8.4, 0.75, 0.42 }} }} }}, .pos = .{{ 0.0, 27.2, -13.5 }}, .material = .copper }},

                // True Quad Aft Deuterium-Fusion Drive Bells with Copper Manifolds!
                .{{ .shape = .{{ .cylinder = .{{ .r_bottom = 2.2, .r_top = 3.4, .h = 6.5, .sides = 14 }} }}, .pos = .{{ -7.4, 8.8, 16.8 }}, .rot = .{{ 90, 0, 0 }}, .material = .fusion_idle }},
                .{{ .shape = .{{ .cylinder = .{{ .r_bottom = 2.2, .r_top = 3.4, .h = 6.5, .sides = 14 }} }}, .pos = .{{ 7.4, 8.8, 16.8 }}, .rot = .{{ 90, 0, 0 }}, .material = .fusion_idle }},
                .{{ .shape = .{{ .cylinder = .{{ .r_bottom = 2.2, .r_top = 3.4, .h = 6.5, .sides = 14 }} }}, .pos = .{{ -7.4, 3.0, 16.8 }}, .rot = .{{ 90, 0, 0 }}, .material = .fusion_idle }},
                .{{ .shape = .{{ .cylinder = .{{ .r_bottom = 2.2, .r_top = 3.4, .h = 6.5, .sides = 14 }} }}, .pos = .{{ 7.4, 3.0, 16.8 }}, .rot = .{{ 90, 0, 0 }}, .material = .fusion_idle }},
            }},
        }},

        // Live Scheduled-Dispatch Dreadnaught (`TNS Ironclad` in Berth 06) with `fusion_ai` drive spool!
        .ai_showcase_dreadnaught = .{{
            .children = .{{
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 24.0, 1.8, 74.0 }} }} }}, .pos = .{{ 0.0, -0.8, -22.0 }}, .scale = .{{ "sp_ai_sled", "sp_ai_sled", "sp_ai_sled" }}, .material = .hazard }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 12.6, 2.6, 90.0 }} }} }}, .pos = .{{ 0.0, 1.4, -30.0 }}, .material = .hull_dark }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 18.6, 6.2, 86.0 }}, .bevel = 0.42 }} }}, .pos = .{{ 0.0, 5.4, -28.0 }}, .material = .dread_hull }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 16.2, 3.6, 78.0 }}, .bevel = 0.32 }} }}, .pos = .{{ 0.0, 9.2, -26.0 }}, .material = .hull_slate }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 12.6, 6.2, 26.0 }}, .bevel = 0.35 }} }}, .pos = .{{ 0.0, 5.4, -78.0 }}, .material = .dread_hull }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 8.2, 4.8, 12.0 }}, .bevel = 0.28 }} }}, .pos = .{{ 0.0, 5.6, -90.0 }}, .material = .hull_slate }},
                .{{ .shape = .{{ .wedge = .{{ .dim = .{{ 11.8, 3.6, 24.0 }} }} }}, .pos = .{{ 0.0, 9.6, -75.0 }}, .material = .dread_trim }},
                .{{ .shape = .{{ .cylinder = .{{ .r_bottom = 0.50, .r_top = 0.14, .h = 13.0, .sides = 8 }} }}, .pos = .{{ 0.0, 6.6, -98.0 }}, .rot = .{{ 90, 0, 0 }}, .material = .dread_trim }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 12.8, 0.55, 3.6 }} }} }}, .pos = .{{ 0.0, 8.85, -69.0 }}, .material = .pennant_red }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 12.8, 0.38, 1.6 }} }} }}, .pos = .{{ 0.0, 8.88, -65.0 }}, .material = .brass }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 14.4, 1.8, 48.0 }}, .bevel = 0.22 }} }}, .pos = .{{ 0.0, 10.2, -46.0 }}, .material = .hull_dark }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 4.8, 1.8, 5.8 }}, .bevel = 0.16 }} }}, .pos = .{{ 0.0, 12.3, -58.0 }}, .material = .dread_trim }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 0.58, 0.58, 10.2 }} }} }}, .pos = .{{ -1.1, 12.5, -64.5 }}, .material = .hull_dark }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 0.58, 0.58, 10.2 }} }} }}, .pos = .{{ 1.1, 12.5, -64.5 }}, .material = .hull_dark }},
                .{{ .shape = .{{ .cylinder = .{{ .r = 3.8, .h = 1.8, .sides = 12 }} }}, .pos = .{{ 0.0, 11.8, -39.0 }}, .material = .hull_slate }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 4.8, 1.8, 5.8 }}, .bevel = 0.16 }} }}, .pos = .{{ 0.0, 14.0, -39.0 }}, .material = .dread_trim }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 0.58, 0.58, 10.2 }} }} }}, .pos = .{{ -1.1, 14.2, -45.5 }}, .material = .hull_dark }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 0.58, 0.58, 10.2 }} }} }}, .pos = .{{ 1.1, 14.2, -45.5 }}, .material = .hull_dark }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 10.2, 6.4, 64.0 }}, .bevel = 0.38 }} }}, .pos = .{{ -13.9, 5.2, -22.0 }}, .material = .hull_dark }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 10.2, 6.4, 64.0 }}, .bevel = 0.38 }} }}, .pos = .{{ 13.9, 5.2, -22.0 }}, .material = .hull_dark }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 7.8, 2.2, 54.0 }}, .bevel = 0.24 }} }}, .pos = .{{ -13.2, 9.0, -21.0 }}, .material = .hull_slate }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 7.8, 2.2, 54.0 }}, .bevel = 0.24 }} }}, .pos = .{{ 13.2, 9.0, -21.0 }}, .material = .hull_slate }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 1.4, 2.6, 36.0 }} }} }}, .pos = .{{ -9.4, 8.8, -18.0 }}, .material = .radiator_copper }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 1.4, 2.6, 36.0 }} }} }}, .pos = .{{ 9.4, 8.8, -18.0 }}, .material = .radiator_copper }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 1.3, 5.6, 5.8 }}, .bevel = 0.12 }} }}, .pos = .{{ -19.0, 5.4, -18.0 }}, .material = .hazard }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 1.3, 5.6, 5.8 }}, .bevel = 0.12 }} }}, .pos = .{{ 19.0, 5.4, -18.0 }}, .material = .hazard }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 14.2, 4.2, 30.0 }}, .bevel = 0.28 }} }}, .pos = .{{ 0.0, 11.4, -8.0 }}, .material = .dread_hull }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 9.6, 3.9, 8.2 }}, .bevel = 0.16 }} }}, .pos = .{{ 0.0, 15.6, -18.0 }}, .material = .tower_glass }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 9.9, 0.55, 8.8 }}, .bevel = 0.12 }} }}, .pos = .{{ 0.0, 17.65, -18.0 }}, .material = .hull_dark }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 0.55, 2.55, 2.25 }}, .bevel = 0.08 }} }}, .pos = .{{ -4.85, 14.45, -18.0 }}, .material = .brass }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 0.55, 2.55, 2.25 }}, .bevel = 0.08 }} }}, .pos = .{{ 4.85, 14.45, -18.0 }}, .material = .brass }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 23.0, 11.4, 21.0 }}, .bevel = 0.38 }} }}, .pos = .{{ 0.0, 7.2, 6.2 }}, .material = .hull_dark }},
                .{{ .shape = .{{ .cylinder = .{{ .r_bottom = 0.85, .r_top = 0.28, .h = 10.5, .sides = 8 }} }}, .pos = .{{ 0.0, 23.2, -13.5 }}, .material = .dread_trim }},
                .{{ .shape = .{{ .cylinder = .{{ .r_bottom = 2.2, .r_top = 3.5, .h = 6.6, .sides = 14 }} }}, .pos = .{{ -7.4, 8.8, 16.8 }}, .rot = .{{ 90, 0, 0 }}, .material = .fusion_ai }},
                .{{ .shape = .{{ .cylinder = .{{ .r_bottom = 2.2, .r_top = 3.5, .h = 6.6, .sides = 14 }} }}, .pos = .{{ 7.4, 8.8, 16.8 }}, .rot = .{{ 90, 0, 0 }}, .material = .fusion_ai }},
                .{{ .shape = .{{ .cylinder = .{{ .r_bottom = 2.2, .r_top = 3.5, .h = 6.6, .sides = 14 }} }}, .pos = .{{ -7.4, 3.0, 16.8 }}, .rot = .{{ 90, 0, 0 }}, .material = .fusion_ai }},
                .{{ .shape = .{{ .cylinder = .{{ .r_bottom = 2.2, .r_top = 3.5, .h = 6.6, .sides = 14 }} }}, .pos = .{{ 7.4, 3.0, 16.8 }}, .rot = .{{ 90, 0, 0 }}, .material = .fusion_ai }},
                .{{ .shape = .{{ .cylinder = .{{ .r_bottom = 0.45, .r_top = 2.8, .h = 18.0, .sides = 12 }} }}, .pos = .{{ -7.4, 8.8, "22.0 + 8.5 * sp_ai_thrust" }}, .scale = .{{ "sp_ai_thrust", "sp_ai_thrust", "sp_ai_thrust" }}, .rot = .{{ 90, 0, 0 }}, .material = .fusion_ai }},
                .{{ .shape = .{{ .cylinder = .{{ .r_bottom = 0.45, .r_top = 2.8, .h = 18.0, .sides = 12 }} }}, .pos = .{{ 7.4, 8.8, "22.0 + 8.5 * sp_ai_thrust" }}, .scale = .{{ "sp_ai_thrust", "sp_ai_thrust", "sp_ai_thrust" }}, .rot = .{{ 90, 0, 0 }}, .material = .fusion_ai }},
            }},
        }},

        .cartridge_boarding_panel = .{{
            .children = .{{
                .{{ .shape = .{{ .cylinder = .{{ .r = 0.12, .h = 1.45, .sides = 8 }} }}, .pos = .{{ 0.0, -0.72, 0.0 }}, .material = .brass_trim }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 2.45, 1.42, 0.22 }}, .bevel = 0.06 }} }}, .material = .hull_dark }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 2.20, 0.09, 0.08 }} }} }}, .pos = .{{ 0.0, 0.56, 0.14 }}, .material = .brass_trim }},
                .{{ .pos = .{{ 0.0, -0.02, 0.13 }}, .screen = .{{
                    .size = .{{ 2.18, 1.04 }},
                    .theme = .cyan,
                    .mode = .label,
                    .title = "JETBRIDGE READY",
                    .lines = .{{ "BOARD BRIDGE", "E: ROLL TO ARM" }},
                    .font_scale = 0.72,
                }} }},
            }},
        }},
    }},

    .nodes = .{{
{chr(10).join(nodes)}
    }},
}}
"""


def main() -> None:
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    sp_path = os.path.join(root, "workspaces", "quincy_spaceport_macro.dfs")
    with open(sp_path, "w", encoding="utf-8") as f:
        f.write(build_spaceport_macro_dfs())
    print(f"Wrote {sp_path}")


if __name__ == "__main__":
    main()
