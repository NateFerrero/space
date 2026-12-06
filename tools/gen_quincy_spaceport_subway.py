#!/usr/bin/env python3
"""
Generator for Quincy's Subterranean Maglev Subway (`workspaces/quincy_subway.dfs`)
and Renn Heavy Spaceport Megawarehouse (`workspaces/quincy_spaceport_macro.dfs`).

Coordinates match `src/spaceport.zig`, `quincy_hub.dfs`, and `tools/gen_quincy_city.py`.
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


def build_subway_dfs() -> str:
    lines: list[str] = []
    w = lines.append

    # Walkable rects for all 6 stations, concourses, and street-to-platform stair ramps (y = 0 -> -8.0m)
    walk_rects = [
        # 1. Central Apron Station (x = -17..+25, z = -23.4..-17.5, y = -8.0) + Stairwell up to Founder's Plaza (z: -17.5 -> -5.5 => y: -8.0 -> 0.0)
        ".{ -17.2, 25.0, -23.4, -17.5, -8.0 }",
        ".{ 18.4, 22.2, -17.5, -5.5, -8.0, 0.0, 2 }",
        ".{ 18.2, 22.4, -5.5, -2.5, 0.0 }",
        # 2. West Guilds Station (tile -2,0 -> wx0=-160; platform x=-176..-160, stairs x=-175.4..-171.8, z=-19.0..-7.35 => y: -8.0 -> 0.0)
        ".{ -176.5, -159.5, -23.4, -19.0, -8.0 }",
        ".{ -175.4, -171.8, -19.0, -7.2, -8.0, 0.0, 2 }",
        # 3. East Refinery Station (tile +2,0 -> wx0=+160; platform x=159.5..176.5, stairs x=171.8..175.4, z=-19.0..-7.2 => y: -8.0 -> 0.0)
        ".{ 159.5, 176.5, -23.4, -19.0, -8.0 }",
        ".{ 171.8, 175.4, -19.0, -7.2, -8.0, 0.0, 2 }",
        # 4. Dreadnaught Spaceport Terminal (x = 308..334, z = -23.4..+12.0, y = -8.0) + Escalator Ramp up to Spaceport Atrium (x: 320 -> 344 => y: -8.0 -> +2.0)
        ".{ 308.0, 334.0, -23.4, 12.0, -8.0 }",
        ".{ 320.0, 344.0, -4.5, 4.5, -8.0, 2.0, 1 }",
        # 5. North Citadel Station (tile 0,-2 -> wz0=-160; ramp rises from z=-181 to the street at -193)
        ".{ -17.0, -11.2, -181.5, -155.5, -8.0 }",
        ".{ -15.1, -11.3, -193.2, -181.0, 0.0, -8.0, 2 }",
        # 6. South Grand Souk Station (tile 0,+2 -> wz0=+160; street exit near z=193.2)
        ".{ -17.0, -11.2, 155.5, 181.5, -8.0 }",
        ".{ -15.1, -11.3, 181.0, 193.2, -8.0, 0.0, 2 }",
    ]

    # Controls on platforms + onboard panels (host scope via `city_subway` mount!)
    ew_stations = [
        ("guilds", "West Guilds", -168.0, "sub_go_spaceport", "Call / Express -> Spaceport"),
        ("apron", "Central Apron", 16.0, "sub_go_spaceport", "Express -> Spaceport Warehouse"),
        ("refinery", "East Refinery", 168.0, "sub_go_spaceport", "Express -> Spaceport Warehouse"),
        ("spaceport", "Spaceport Terminal", 320.0, "sub_go_apron", "Return -> Central Apron"),
    ]

    ctrl_blocks: list[str] = []
    for slug, label, sx, var_name, prompt in ew_stations:
        ctrl_blocks.append(f"""        .{{
            .name = "sub_platform_btn_{slug}",
            .label = "QTP Metro // {label}",
            .set_var = .{var_name},
            .runtime = true,
            .prompt = "{prompt}",
            .hint = "Maglev Express Line",
            .instructions = "Summons or dispatches the East-West Express Maglev Train along the y = -8m subterranean tube.",
            .pos = {v3(sx + 3.2, -6.68, -18.2)},
            .normal = .{{ 0.0, 0.0, -1.0 }},
            .max_distance = 7.5,
        }},
        .{{
            .name = "sub_board_console_{slug}",
            .computer = .metro_line_map,
            .label = "Subway Line Selector",
            .prompt = "Select Metro Stop",
            .instructions = "Choose any station across Quincy's citywide underground subway network.",
            .pos = {v3(sx - 3.2, -6.68, -18.2)},
            .normal = .{{ 0.0, 0.0, -1.0 }},
            .max_distance = 7.5,
        }},""")

    for slug, label, sz in [("citadel", "North Citadel", -168.0), ("souk", "South Grand Souk", 168.0)]:
        ctrl_blocks.append(f"""        .{{
            .name = "sub_ns_console_{slug}",
            .computer = .metro_line_map,
            .label = "QTP Metro // {label}",
            .prompt = "Select Metro Stop",
            .instructions = "Choose North Citadel, Central Apron Transfer, South Souk, or East Spaceport Express.",
            .pos = {v3(-11.8, -6.68, sz)},
            .normal = .{{ -1.0, 0.0, 0.0 }},
            .max_distance = 7.5,
        }},""")

    # Geometry builder for tunnels, 6 stations, stairwells, headhouses, and 2 moving windowed maglev trains
    nodes: list[str] = []
    nw = nodes.append

    # 1. East-West Express Tunnel (`x = -182 .. +338`, `z = -25.2`, floor `y = -8.25`, ceiling `y = -3.70`)
    nw("""        .{
            .name = "ew_express_tunnel",
            .children = .{
                // Continuous subterranean roadbed & ceiling vault (-182m .. +338m = 520m)
                .{ .shape = .{ .box = .{ .dim = .{ 524.0, 0.35, 11.5 } } }, .pos = .{ 78.0, -8.18, -22.2 }, .material = .tunnel_concrete },
                .{ .shape = .{ .box = .{ .dim = .{ 524.0, 0.40, 11.5 } } }, .pos = .{ 78.0, -3.65, -22.2 }, .material = .tunnel_dark },
                // North outer tunnel wall (z = -27.5)
                .{ .shape = .{ .box = .{ .dim = .{ 524.0, 4.50, 0.45 } } }, .pos = .{ 78.0, -5.90, -27.6 }, .material = .tunnel_wall },
                // Superconducting cyan maglev guideway rails along z = -25.2
                .{ .shape = .{ .box = .{ .dim = .{ 520.0, 0.18, 0.28 } } }, .pos = .{ 78.0, -7.96, -25.85 }, .material = .maglev_rail },
                .{ .shape = .{ .box = .{ .dim = .{ 520.0, 0.18, 0.28 } } }, .pos = .{ 78.0, -7.96, -24.55 }, .material = .maglev_rail },
                .{ .shape = .{ .box = .{ .dim = .{ 520.0, 0.08, 0.16 } } }, .pos = .{ 78.0, -7.84, -25.20 }, .material = .strip_cyan },
                // Repeating structural tunnel rib frames & tunnel streak beacons (26 ribs every 20m -> makes speed unmistakable!)
                .{
                    .prefab = .ew_tunnel_rib,
                    .pos = .{ -170.0, 0.0, 0.0 },
                    .repeat = .{ .count = 26, .step = .{ 20.0, 0.0, 0.0 } },
                },
            },
        },""")

    # 2. North-South Loop Tunnel (`z = -186 .. +186`, `x = -18.8`)
    nw("""        .{
            .name = "ns_loop_tunnel",
            .children = .{
                .{ .shape = .{ .box = .{ .dim = .{ 10.5, 0.35, 376.0 } } }, .pos = .{ -15.8, -8.18, 0.0 }, .material = .tunnel_concrete },
                .{ .shape = .{ .box = .{ .dim = .{ 10.5, 0.40, 376.0 } } }, .pos = .{ -15.8, -3.65, 0.0 }, .material = .tunnel_dark },
                .{ .shape = .{ .box = .{ .dim = .{ 0.45, 4.50, 376.0 } } }, .pos = .{ -21.2, -5.90, 0.0 }, .material = .tunnel_wall },
                .{ .shape = .{ .box = .{ .dim = .{ 0.28, 0.18, 372.0 } } }, .pos = .{ -19.45, -7.96, 0.0 }, .material = .maglev_rail },
                .{ .shape = .{ .box = .{ .dim = .{ 0.28, 0.18, 372.0 } } }, .pos = .{ -18.15, -7.96, 0.0 }, .material = .maglev_rail },
                .{ .shape = .{ .box = .{ .dim = .{ 0.16, 0.08, 372.0 } } }, .pos = .{ -18.80, -7.84, 0.0 }, .material = .strip_amber },
                .{
                    .prefab = .ns_tunnel_rib,
                    .pos = .{ 0.0, 0.0, -170.0 },
                    .repeat = .{ .count = 18, .step = .{ 0.0, 0.0, 20.0 } },
                },
            },
        },""")

    # 3. Emit the 4 East-West Stations + Stairwells + Surface Headhouses
    ew_station_defs = [
        ("guilds", "WEST GUILDS STATION", "GUILD SPIRES • LINE A WEST", -168.0, -173.6, True),
        ("apron", "CENTRAL APRON STATION", "FOUNDER'S PLAZA • TRANSFER HUB", 16.0, 20.3, True),
        ("refinery", "EAST REFINERY STATION", "CRYO-D2 WORKS • INDUSTRIAL", 168.0, 173.6, True),
        ("spaceport", "SPACEPORT MEGAWAREHOUSE", "16-DREADNAUGHT YARD • TERMINUS", 320.0, None, False),
    ]
    for slug, title, sub, sx, stair_x, has_surface_stair in ew_station_defs:
        pw = 42.0 if slug == "apron" else (28.0 if slug == "spaceport" else 19.0)
        pcx = 4.0 if slug == "apron" else sx
        nw(f"""        .{{
            .name = "station_ew_{slug}",
            .children = .{{
                // Tiled platform deck (y = -8.0) & yellow tactile platform edge strip
                .{{ .shape = .{{ .box = .{{ .dim = .{{ {fmt(pw)}, 0.24, 6.4 }} }} }}, .pos = {v3(pcx, -8.12, -20.4)}, .material = .platform_tile }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ {fmt(pw)}, 0.05, 0.36 }} }} }}, .pos = {v3(pcx, -7.98, -23.35)}, .material = .hazard }},
                // South station backwall (at z = -17.3, except Spaceport which opens South into Concourse!)
                {"" if slug == "spaceport" else f'.{{ .shape = .{{ .box = .{{ .dim = .{{ {fmt(pw)}, 4.3, 0.35 }} }} }}, .pos = {v3(pcx, -5.85, -17.25)}, .material = .station_tile }},'}
                // Illuminated station overhead signbeam + twin CRT arrival boards
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 6.8, 0.78, 0.24 }}, .bevel = 0.03 }} }}, .pos = {v3(sx, -4.65, -21.2)}, .material = .brass }},
                .{{ .pos = {v3(sx, -4.65, -21.05)}, .rot = .{{ 0, 0, 0 }}, .screen = .{{ .size = .{{ 6.4, 0.58 }}, .theme = .cyan, .mode = .label, .title = "{title}", .lines = .{{ }}, .font_scale = 1.25 }} }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 5.6, 0.10, 0.32 }}, .bevel = 0.02 }} }}, .pos = {v3(sx, -3.92, -20.4)}, .material = .strip_warm }},
                // Interactive platform consoles & benches
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 1.2, 1.45, 0.28 }}, .bevel = 0.03 }} }}, .pos = {v3(sx - 3.2, -7.25, -17.85)}, .material = .dark_metal }},
                .{{ .pos = {v3(sx - 3.2, -7.05, -17.68)}, .rot = .{{ 0, 180, 0 }}, .screen = .{{ .size = .{{ 0.98, 0.62 }}, .theme = .cyan, .mode = .terminal, .title = "QTP METRO // EXPRESS", .lines = .{{ "{sub}", "STOP 1: WEST GUILDS", "STOP 2: CENTRAL APRON", "STOP 3: EAST REFINERY", "STOP 4: SPACEPORT 16x" }} }} }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 0.85, 1.35, 0.26 }}, .bevel = 0.03 }} }}, .pos = {v3(sx + 3.2, -7.30, -17.85)}, .material = .brass }},
                .{{ .pos = {v3(sx + 3.2, -7.12, -17.69)}, .rot = .{{ 0, 180, 0 }}, .screen = .{{ .size = .{{ 0.68, 0.48 }}, .theme = .amber, .mode = .terminal, .title = "EXPRESS CALL", .lines = .{{ "TO: SPACEPORT", "SPEED: 52 M/S", "CLICK TO RIDE" }} }} }},
                // Glass Platform Screen Frame flanking train boarding zone
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 4.2, 2.8, 0.12 }} }} }}, .pos = {v3(sx - 6.8, -6.6, -23.45)}, .material = .car_glass }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 4.2, 2.8, 0.12 }} }} }}, .pos = {v3(sx + 6.8, -6.6, -23.45)}, .material = .car_glass }},
            }},
        }},""")

        if has_surface_stair and stair_x is not None:
            # Sloped stair ramp from (stair_x, -8.0, -17.5) up to (stair_x, 0.0, -5.5) + Street-level Glass & Brass Metro Headhouse!
            nw(f"""        .{{
            .name = "metro_headhouse_{slug}",
            .children = .{{
                // Inclined stair/escalator spine (length ~14.4m, angle 33.7 deg: z=-17.5..-5.5, y=-8.0..0.0)
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 4.0, 0.32, 14.6 }} }} }}, .pos = {v3(stair_x, -4.12, -11.5)}, .rot = .{{ -33.7, 0.0, 0.0 }}, .material = .platform_tile }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 0.22, 1.05, 14.6 }} }} }}, .pos = {v3(stair_x - 2.0, -3.45, -11.5)}, .rot = .{{ -33.7, 0.0, 0.0 }}, .material = .brass }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 0.22, 1.05, 14.6 }} }} }}, .pos = {v3(stair_x + 2.0, -3.45, -11.5)}, .rot = .{{ -33.7, 0.0, 0.0 }}, .material = .brass }},
                // Shaft enclosure walls so descending below street slab looks crisp & architectural
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 0.32, 8.2, 13.5 }} }} }}, .pos = {v3(stair_x - 2.22, -4.1, -12.0)}, .material = .tunnel_wall }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 0.32, 8.2, 13.5 }} }} }}, .pos = {v3(stair_x + 2.22, -4.1, -12.0)}, .material = .tunnel_wall }},
                // Street-Level Illuminated Glass-and-Brass Subway Entrance Pavilion (open on +Z street side at z = -5.5!)
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 0.28, 3.3, 13.2 }} }} }}, .pos = {v3(stair_x - 2.22, 1.65, -12.1)}, .material = .car_glass }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 0.28, 3.3, 13.2 }} }} }}, .pos = {v3(stair_x + 2.22, 1.65, -12.1)}, .material = .car_glass }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 4.72, 3.3, 0.28 }} }} }}, .pos = {v3(stair_x, 1.65, -18.6)}, .material = .car_glass }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 5.2, 0.36, 13.8 }}, .bevel = 0.04 }} }}, .pos = {v3(stair_x, 3.42, -12.0)}, .material = .brass }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 4.8, 0.82, 0.22 }}, .bevel = 0.03 }} }}, .pos = {v3(stair_x, 3.98, -5.25)}, .material = .dark_metal }},
                .{{ .pos = {v3(stair_x, 3.98, -5.11)}, .rot = .{{ 0, 0, 0 }}, .screen = .{{ .size = .{{ 4.5, 0.64 }}, .theme = .cyan, .mode = .terminal, .title = "QTP METRO // SUBWAY", .lines = .{{ "{title}  •  WALK DOWN TO TRAINS -> SPACEPORT" }} }} }},
                .{{ .shape = .{{ .sphere = .{{ .r = 0.28, .rings = 6, .sectors = 8 }} }}, .pos = {v3(stair_x - 2.3, 3.95, -5.25)}, .material = .strip_cyan }},
                .{{ .shape = .{{ .sphere = .{{ .r = 0.28, .rings = 6, .sectors = 8 }} }}, .pos = {v3(stair_x + 2.3, 3.95, -5.25)}, .material = .strip_cyan }},
            }},
        }},""")

    # Spaceport Subterranean Grand Concourse & Escalator up to Warehouse Atrium (x = 320..344, y = -8.0 -> +2.0)
    nw("""        .{
            .name = "spaceport_subway_concourse",
            .children = .{
                .{ .shape = .{ .box = .{ .dim = .{ 28.0, 0.30, 30.0 } } }, .pos = .{ 321.0, -8.15, -2.5 }, .material = .platform_tile },
                .{ .shape = .{ .box = .{ .dim = .{ 28.0, 0.35, 30.0 } } }, .pos = .{ 321.0, -3.55, -2.5 }, .material = .tunnel_dark },
                .{ .shape = .{ .box = .{ .dim = .{ 0.40, 4.6, 30.0 } } }, .pos = .{ 307.2, -5.85, -2.5 }, .material = .station_tile },
                .{ .shape = .{ .box = .{ .dim = .{ 28.0, 4.6, 0.40 } } }, .pos = .{ 321.0, -5.85, 12.6 }, .material = .station_tile },
                .{ .shape = .{ .box = .{ .dim = .{ 6.0, 0.12, 22.0 } } }, .pos = .{ 321.0, -3.76, -2.5 }, .material = .strip_warm },
                // Grand Wide Escalator Ramp ascending East (x = 320..344, y = -8.0..+2.0, angle = 22.6 deg) into 16-Dreadnaught Warehouse!
                .{ .shape = .{ .box = .{ .dim = .{ 26.0, 0.38, 9.2 } } }, .pos = .{ 332.0, -3.15, 0.0 }, .rot = .{ 0.0, 0.0, 22.6 }, .material = .platform_tile },
                .{ .shape = .{ .box = .{ .dim = .{ 26.0, 1.10, 0.26 } } }, .pos = .{ 332.0, -2.45, -4.6 }, .rot = .{ 0.0, 0.0, 22.6 }, .material = .brass },
                .{ .shape = .{ .box = .{ .dim = .{ 26.0, 1.10, 0.26 } } }, .pos = .{ 332.0, -2.45, 4.6 }, .rot = .{ 0.0, 0.0, 22.6 }, .material = .brass },
                .{ .shape = .{ .bevel_box = .{ .dim = .{ 0.26, 0.92, 7.6 }, .bevel = 0.03 } }, .pos = .{ 319.5, -4.55, 0.0 }, .material = .brass },
                .{ .pos = .{ 319.34, -4.55, 0.0 }, .rot = .{ 0, -90, 0 }, .screen = .{ .size = .{ 7.2, 0.72 }, .theme = .amber, .mode = .label, .title = "ASCEND TO 16-DREADNAUGHT WAREHOUSE & DOCKS ↑", .lines = .{ }, .font_scale = 1.2 } },
            },
        },""")

    # 4. North Citadel & South Grand Souk Stations + Headhouses
    for slug, title, sz, st_z0, st_z1, rot_x, sign_z, sign_yaw in [
        ("citadel", "NORTH CITADEL STATION", -168.0, -193.2, -181.0, 34.0, -193.3, 0.0),
        ("souk", "SOUTH GRAND SOUK STATION", 168.0, 181.0, 193.2, -34.0, 193.3, 180.0),
    ]:
        mid_z = 0.5 * (st_z0 + st_z1)
        platform_center_z = sz + (0.5 if sz > 0.0 else -0.5)
        nw(f"""        .{{
            .name = "station_ns_{slug}",
            .children = .{{
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 6.4, 0.24, 26.0 }} }} }}, .pos = {v3(-14.0, -8.12, platform_center_z)}, .material = .platform_tile }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 0.36, 0.05, 24.0 }} }} }}, .pos = {v3(-16.95, -7.98, sz)}, .material = .hazard }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 0.24, 0.76, 6.2 }}, .bevel = 0.03 }} }}, .pos = {v3(-13.8, -4.65, sz)}, .material = .brass }},
                .{{ .pos = {v3(-13.95, -4.65, sz)}, .rot = .{{ 0, -90, 0 }}, .screen = .{{ .size = .{{ 5.8, 0.56 }}, .theme = .amber, .mode = .label, .title = "{title}", .lines = .{{ }}, .font_scale = 1.2 }} }},
                // Stair ramp + street headhouse at x = -13.2
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 3.8, 0.32, 14.4 }} }} }}, .pos = {v3(-13.2, -4.12, mid_z)}, .rot = .{{ {fmt(rot_x)}, 0.0, 0.0 }}, .material = .platform_tile }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 4.6, 0.36, 13.4 }}, .bevel = 0.04 }} }}, .pos = {v3(-13.2, 3.42, mid_z)}, .material = .brass }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 4.4, 0.78, 0.22 }}, .bevel = 0.03 }} }}, .pos = {v3(-13.2, 3.95, sign_z)}, .material = .dark_metal }},
                .{{ .pos = {v3(-13.2, 3.95, sign_z + (0.14 if sign_yaw == 0 else -0.14))}, .rot = .{{ 0, {fmt(sign_yaw)}, 0 }}, .screen = .{{ .size = .{{ 4.1, 0.60 }}, .theme = .cyan, .mode = .terminal, .title = "QTP METRO // LOOP LINE", .lines = .{{ "{title}  •  TRANSFER TO SPACEPORT" }} }} }},
            }},
        }},""")

    # 5. Live Moving Windowed Maglev Consists (`ew_maglev_car` driven by `sub_ew_x`, `ns_maglev_car` driven by `sub_ns_z`)
    nw("""        // =================================================================================
        // LIVE MOVING EAST-WEST EXPRESS MAGLEV TRAIN (`pos.x = sub_ew_x`, `z = -25.2`)
        // =================================================================================
        .{
            .name = "ew_maglev_train",
            .pos = .{ "sub_ew_x", -8.0, -25.2 },
            .rot = .{ 0.0, "sub_ew_door_yaw", 0.0 },
            .children = .{
                // Floor, roof, aerodynamic nose cones, and wide panoramic observation windows!
                .{ .shape = .{ .bevel_box = .{ .dim = .{ 15.2, 0.22, 2.95 }, .bevel = 0.04 } }, .pos = .{ 0.0, 0.06, 0.0 }, .material = .car_body },
                .{ .shape = .{ .bevel_box = .{ .dim = .{ 15.2, 0.24, 2.95 }, .bevel = 0.06 } }, .pos = .{ 0.0, 2.86, 0.0 }, .material = .car_body },
                .{ .shape = .{ .wedge = .{ .dim = .{ 1.8, 2.75, 2.90 } } }, .pos = .{ 8.4, 1.45, 0.0 }, .rot = .{ 0, -90, 0 }, .material = .brass },
                .{ .shape = .{ .wedge = .{ .dim = .{ 1.8, 2.75, 2.90 } } }, .pos = .{ -8.4, 1.45, 0.0 }, .rot = .{ 0, 90, 0 }, .material = .brass },
                // North window wall (continuous panoramic glass so tunnel ribs streak past!)
                .{ .shape = .{ .box = .{ .dim = .{ 14.8, 0.82, 0.12 } } }, .pos = .{ 0.0, 0.55, -1.42 }, .material = .car_body },
                .{ .shape = .{ .box = .{ .dim = .{ 14.6, 1.65, 0.06 } } }, .pos = .{ 0.0, 1.82, -1.42 }, .material = .car_glass },
                // South wall with twin motorized sliding doors (`sub_ew_doors`) facing the station platform (+Z)
                .{ .shape = .{ .box = .{ .dim = .{ 4.6, 0.82, 0.12 } } }, .pos = .{ -5.1, 0.55, 1.42 }, .material = .car_body },
                .{ .shape = .{ .box = .{ .dim = .{ 4.6, 0.82, 0.12 } } }, .pos = .{ 5.1, 0.55, 1.42 }, .material = .car_body },
                .{ .shape = .{ .box = .{ .dim = .{ 4.4, 1.65, 0.06 } } }, .pos = .{ -5.1, 1.82, 1.42 }, .material = .car_glass },
                .{ .shape = .{ .box = .{ .dim = .{ 4.4, 1.65, 0.06 } } }, .pos = .{ 5.1, 1.82, 1.42 }, .material = .car_glass },
                // Sliding door leaves
                .{ .shape = .{ .bevel_box = .{ .dim = .{ 1.35, 2.45, 0.08 }, .bevel = 0.02 } }, .pos = .{ "-0.70 - 1.35 * sub_ew_doors", 1.38, 1.42 }, .material = .car_glass },
                .{ .shape = .{ .bevel_box = .{ .dim = .{ 1.35, 2.45, 0.08 }, .bevel = 0.02 } }, .pos = .{ "0.70 + 1.35 * sub_ew_doors", 1.38, 1.42 }, .material = .car_glass },
                // Interior benches, brass grab poles, warm cove strip & live onboard route banner!
                .{ .shape = .{ .bevel_box = .{ .dim = .{ 4.0, 0.45, 0.52 }, .bevel = 0.03 } }, .pos = .{ -4.8, 0.38, -1.08 }, .material = .seat_ochre },
                .{ .shape = .{ .bevel_box = .{ .dim = .{ 4.0, 0.45, 0.52 }, .bevel = 0.03 } }, .pos = .{ 4.8, 0.38, -1.08 }, .material = .seat_ochre },
                .{ .shape = .{ .cylinder = .{ .r = 0.035, .h = 2.65, .sides = 8 } }, .pos = .{ -2.6, 1.45, 0.0 }, .material = .brass },
                .{ .shape = .{ .cylinder = .{ .r = 0.035, .h = 2.65, .sides = 8 } }, .pos = .{ 2.6, 1.45, 0.0 }, .material = .brass },
                .{ .shape = .{ .box = .{ .dim = .{ 12.5, 0.06, 0.22 } } }, .pos = .{ 0.0, 2.70, 0.0 }, .material = .strip_warm },
                .{ .pos = .{ 0.0, 2.48, -1.34 }, .rot = .{ 0, 0, 0 }, .screen = .{ .size = .{ 4.6, 0.34 }, .theme = .cyan, .mode = .label, .title = "EXPRESS LINE  •  GUILDS <-> APRON <-> REFINERY <-> SPACEPORT", .lines = .{ }, .font_scale = 0.85 } },
            },
        },

        // =================================================================================
        // LIVE MOVING NORTH-SOUTH LOOP MAGLEV TRAIN (`x = -18.8`, `pos.z = sub_ns_z`)
        // =================================================================================
        .{
            .name = "ns_maglev_train",
            .pos = .{ -18.8, -8.0, "sub_ns_z" },
            .rot = .{ 0.0, "sub_ns_door_yaw", 0.0 },
            .children = .{
                .{ .shape = .{ .bevel_box = .{ .dim = .{ 15.2, 0.22, 2.95 }, .bevel = 0.04 } }, .pos = .{ 0.0, 0.06, 0.0 }, .material = .car_body },
                .{ .shape = .{ .bevel_box = .{ .dim = .{ 15.2, 0.24, 2.95 }, .bevel = 0.06 } }, .pos = .{ 0.0, 2.86, 0.0 }, .material = .car_body },
                .{ .shape = .{ .box = .{ .dim = .{ 14.6, 1.65, 0.06 } } }, .pos = .{ 0.0, 1.82, -1.42 }, .material = .car_glass },
                .{ .shape = .{ .bevel_box = .{ .dim = .{ 1.35, 2.45, 0.08 }, .bevel = 0.02 } }, .pos = .{ "-0.70 - 1.35 * sub_ns_doors", 1.38, 1.42 }, .material = .car_glass },
                .{ .shape = .{ .bevel_box = .{ .dim = .{ 1.35, 2.45, 0.08 }, .bevel = 0.02 } }, .pos = .{ "0.70 + 1.35 * sub_ns_doors", 1.38, 1.42 }, .material = .car_glass },
                .{ .shape = .{ .box = .{ .dim = .{ 12.5, 0.06, 0.22 } } }, .pos = .{ 0.0, 2.70, 0.0 }, .material = .strip_amber },
            },
        },""")

    return f"""// =====================================================================================================
// QTP UNDERGROUND MAGLEV SUBWAY NETWORK (`quincy_subway.dfs`)
//
// Auto-stitched beneath Quincy's Trading Post at y = -8.0m (`city_subway` mount at origin (0, 0, 0)).
// Connects Central Apron (steps from your landed Skiff), West Guilds, North Citadel, South Grand Souk,
// East Refinery, and the colossal 16-Dreadnaught Spaceport Megawarehouse via live moving maglev trains.
// =====================================================================================================
.{{
    .space = 1,
    .name = "Quincy // Underground Maglev Subway",
    .description = "Citywide subterranean maglev transit network at y = -8m linking Founder's Apron directly to the 16-Dreadnaught Spaceport Megawarehouse.",
    .time = .{{ .duration = 32.0, .loop = true }},

    .camera = .{{
        .mode = .walk,
        .seat_eye = .{{ 16.0, -6.42, -20.5 }},
        .target = .{{ 16.0, -6.5, -25.2 }},
        .yaw = 0.0,
        .pitch = -3.0,
        .fov = 62.0,
        .far = 1200.0,
        .walk_speed = 3.6,
        .bounds = .{{ -17.2, 25.0, -23.4, -17.5 }},
    }},

    .walkable = .{{
        {",\n        ".join(walk_rects)},
    }},

    .computers = .{{
        .metro_line_map = .{{
            .title = "QTP METRO // CITYWIDE SUBWAY",
            .subtitle = "EXPRESS EAST-WEST & NORTH-SOUTH MAGLEV",
            .theme = .cyan,
            .usage_guide = "Select a destination station, then step aboard the windowed maglev car when platform doors glide open. Express service reaches the 16-Dreadnaught Spaceport in ~7 seconds.",
            .lines = .{{
                "LINE A (E-W EXPRESS) : GUILDS <-> APRON <-> REFINERY <-> SPACEPORT",
                "LINE B (N-S LOOP)    : CITADEL <-> APRON <-> GRAND SOUK",
                "CRUISE VELOCITY      : 52.0 M/S SUPERCONDUCTING MAGLEV",
                "> SELECT DESTINATION STATION BELOW",
            }},
            .actions = .{{
                .{{ .label = "Express -> Dreadnaught Spaceport (+320m)", .desc = "East Terminus beneath the 16-Dreadnaught Warehouse.", .set_var = .sub_go_spaceport, .toast = "Express Maglev routed to Dreadnaught Spaceport", .close_on_exec = true }},
                .{{ .label = "Central Founder's Apron (0m)", .desc = "Main transfer hub beside your landed Skiff.", .set_var = .sub_go_apron, .toast = "Maglev routed to Central Apron", .close_on_exec = true }},
                .{{ .label = "East Deuterium Refinery (+168m)", .desc = "Cryo-D2 works & industrial district.", .set_var = .sub_go_refinery, .toast = "Express Maglev routed to East Refinery", .close_on_exec = true }},
                .{{ .label = "West Guild Spires (-168m)", .desc = "Freehold commerce towers & skybridges.", .set_var = .sub_go_guilds, .toast = "Express Maglev routed to West Guilds", .close_on_exec = true }},
                .{{ .label = "North Astro-Citadel (-168m N)", .desc = "North Loop Line terminus.", .set_var = .sub_go_citadel, .toast = "Loop Maglev routed to North Citadel", .close_on_exec = true }},
                .{{ .label = "South Grand Souk (+168m S)", .desc = "South Loop Line spice market terminus.", .set_var = .sub_go_souk, .toast = "Loop Maglev routed to South Grand Souk", .close_on_exec = true }},
            }},
        }},
    }},

    .controls = .{{
{chr(10).join(ctrl_blocks)}
    }},

    .vars = .{{
        .pulse = "0.5 + 0.5 * sin(t * tau / 4.0)",
        .sub_ew_x = 16.0,
        .sub_ew_door_yaw = 0.0,
        .sub_ew_doors = 1.0,
        .sub_ew_moving = 0.0,
        .sub_ew_stop = 1.0,
        .sub_ns_z = -22.0,
        .sub_ns_door_yaw = 90.0,
        .sub_ns_doors = 1.0,
        .sub_ns_moving = 0.0,
        .sub_ns_stop = 1.0,
        .sub_go_guilds = 0.0,
        .sub_go_apron = 0.0,
        .sub_go_refinery = 0.0,
        .sub_go_spaceport = 0.0,
        .sub_go_citadel = 0.0,
        .sub_go_souk = 0.0,
    }},

    .lights = .{{
        .{{ .name = "apron_sub_glow", .pos = .{{ 16.0, -4.4, -20.5 }}, .color = .{{ 1.0, 0.86, 0.64 }}, .intensity = 2.6, .radius = 32.0 }},
        .{{ .name = "spaceport_sub_glow", .pos = .{{ 322.0, -4.2, -6.0 }}, .color = .{{ 0.45, 0.92, 1.0 }}, .intensity = 2.8, .radius = 38.0 }},
    }},

    .materials = .{{
        .tunnel_concrete = .{{ .albedo = .{{ 0.22, 0.24, 0.27 }}, .roughness = 0.68, .metallic = 0.15, .pattern = .hull_panel, .pattern_scale = 0.35, .pattern_strength = 0.32 }},
        .tunnel_wall = .{{ .albedo = .{{ 0.18, 0.20, 0.24 }}, .roughness = 0.56, .metallic = 0.32, .pattern = .hull_panel, .pattern_scale = 0.45, .pattern_strength = 0.35 }},
        .tunnel_dark = .{{ .albedo = .{{ 0.11, 0.13, 0.16 }}, .roughness = 0.48, .metallic = 0.55 }},
        .platform_tile = .{{ .albedo = .{{ 0.36, 0.38, 0.42 }}, .roughness = 0.42, .metallic = 0.20, .pattern = .city_plaza, .pattern_scale = 0.55, .pattern_strength = 0.85 }},
        .station_tile = .{{ .albedo = .{{ 0.54, 0.52, 0.46 }}, .roughness = 0.36, .metallic = 0.18, .pattern = .grid, .pattern_scale = 1.6, .pattern_strength = 0.28 }},
        .maglev_rail = .{{ .albedo = .{{ 0.52, 0.58, 0.66 }}, .roughness = 0.22, .metallic = 0.88 }},
        .brass = .{{ .albedo = .{{ 0.84, 0.64, 0.30 }}, .roughness = 0.24, .metallic = 0.86 }},
        .dark_metal = .{{ .albedo = .{{ 0.12, 0.14, 0.18 }}, .roughness = 0.36, .metallic = 0.68 }},
        .car_body = .{{ .albedo = .{{ 0.58, 0.62, 0.68 }}, .roughness = 0.26, .metallic = 0.82, .pattern = .brushed_metal, .pattern_scale = 1.2, .pattern_strength = 0.20 }},
        .car_glass = .{{ .albedo = .{{ 0.52, 0.78, 0.90 }}, .roughness = 0.06, .transmission = 0.58, .ior = 1.48 }},
        .seat_ochre = .{{ .albedo = .{{ 0.72, 0.44, 0.18 }}, .roughness = 0.68, .sheen = 0.30, .pattern = .fabric, .pattern_scale = 3.0, .pattern_strength = 0.22 }},
        .hazard = .{{ .albedo = .{{ 0.90, 0.66, 0.14 }}, .roughness = 0.44, .pattern = .hazard, .pattern_scale = 2.0, .pattern_strength = 0.50 }},
        .strip_warm = .{{ .albedo = .{{ 1.0, 0.88, 0.68 }}, .roughness = 0.20, .emission = .{{ 2.3, 1.75, 1.0 }} }},
        .strip_cyan = .{{ .albedo = .{{ 0.35, 0.92, 1.0 }}, .roughness = 0.18, .emission = .{{ 0.5, 2.0, 2.6 }} }},
        .strip_amber = .{{ .albedo = .{{ 1.0, 0.68, 0.22 }}, .roughness = 0.20, .emission = .{{ 2.2, 1.25, 0.30 }} }},
    }},

    .prefabs = .{{
        .ew_tunnel_rib = .{{
            .children = .{{
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 0.42, 4.4, 0.42 }} }} }}, .pos = .{{ 0.0, -5.9, -27.2 }}, .material = .dark_metal }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 0.42, 0.38, 5.2 }} }} }}, .pos = .{{ 0.0, -3.9, -24.8 }}, .material = .dark_metal }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 1.8, 0.10, 0.14 }} }} }}, .pos = .{{ 0.0, -4.3, -27.1 }}, .material = .strip_cyan }},
            }},
        }},
        .ns_tunnel_rib = .{{
            .children = .{{
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 0.42, 4.4, 0.42 }} }} }}, .pos = .{{ -20.8, -5.9, 0.0 }}, .material = .dark_metal }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 4.8, 0.38, 0.42 }} }} }}, .pos = .{{ -18.6, -3.9, 0.0 }}, .material = .dark_metal }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 0.14, 0.10, 1.8 }} }} }}, .pos = .{{ -20.7, -4.3, 0.0 }}, .material = .strip_amber }},
            }},
        }},
    }},

    .nodes = .{{
{chr(10).join(nodes)}
    }},
}}
"""


def build_spaceport_macro_dfs() -> str:
    lane_zs = [-135.0, -45.0, 45.0, 135.0]
    deck_ys = [4.0, 50.0]  # Keel heights (track beds at y = 2.0 and y = 48.0)

    # Walkable catwalks, ramps, boarding gantries, edge dock observation pier, and y = +66m Master Control Tower!
    walk_rects = [
        # Street-to-Warehouse West Forecourt Ramp (x: 268 -> 290, z: -9..+9, y: 0.0 -> +2.0)
        ".{ 268.0, 290.0, -9.0, 9.0, 0.0, 2.0, 1 }",
        # Warehouse West Grand Atrium Floor (y = +2.0m, connects directly to Subway Escalator top at x = 344!)
        ".{ 290.0, 355.0, -165.0, 165.0, 2.0 }",
        # Ramp from Atrium (y = +2.0m) up to Lower Deck Boarding Mezzanine (y = +16.0m) along z = -8..+8, x = 355..395
        ".{ 355.0, 395.0, -7.0, 7.0, 2.0, 16.0, 1 }",
        # Lower Deck Central Spine Gantry (y = +16.0m) running all the way through the warehouse & out onto the Edge-of-City Dock Pier!
        ".{ 395.0, 692.0, -8.5, 8.5, 16.0 }",
        # Lower Deck Cross-Gantry to Staged Dreadnaught #1 Boarding Hatch (`board_dreadnaught_l1` at x=525, z=-22.5, y=16.0)
        ".{ 512.0, 538.0, -25.0, 8.5, 16.0 }",
        # Express Escalator Spine from Lower Gantry (y = +16.0m) up to Upper Heavy Deck U2 Gantry (y = +62.0m) along x = 410..505, z = 8.5..15.5
        ".{ 410.0, 505.0, 8.5, 15.5, 16.0, 62.0, 1 }",
        # Upper Heavy Deck U2 Central Gantry (y = +62.0m) + Cross-Gantry to Staged Dreadnaught #6 (`board_dreadnaught_u2` at x=525, z=+22.5)
        ".{ 505.0, 582.0, -8.5, 25.0, 62.0 }",
        # Short Command Stair from Upper Gantry (y = +62.0m) into Cantilevered Spaceport Master Control Tower (y = +66.0m, x = 582..608)
        ".{ 572.0, 586.0, -6.5, 6.5, 62.0, 66.0, 1 }",
        ".{ 586.0, 608.0, -16.0, 16.0, 66.0 }",
    ]

    nodes: list[str] = []
    nw = nodes.append

    # 1. Megawarehouse Cathedral Structural Shell (x = 280..600m, z = -200..200m, y = 0..96m)
    nw("""        .{
            .name = "megawarehouse_shell",
            .children = .{
                // Massive Lower Heavy Deck Slab (y = -0.2..2.0m), framed cleanly around Subway Escalator Well [318..345, -5..+5]!
                .{ .shape = .{ .box = .{ .dim = .{ 330.0, 2.2, 197.0 } } }, .pos = .{ 440.0, 0.9, -103.5 }, .material = .deck_concrete },
                .{ .shape = .{ .box = .{ .dim = .{ 330.0, 2.2, 197.0 } } }, .pos = .{ 440.0, 0.9, 103.5 }, .material = .deck_concrete },
                .{ .shape = .{ .box = .{ .dim = .{ 43.0, 2.2, 10.0 } } }, .pos = .{ 296.5, 0.9, 0.0 }, .material = .deck_concrete },
                .{ .shape = .{ .box = .{ .dim = .{ 260.0, 2.2, 10.0 } } }, .pos = .{ 475.0, 0.9, 0.0 }, .material = .deck_concrete },
                // Sub-hull orbital girder foundation below y = -8.5m (leaves subterranean subway concourse completely clear!)
                .{ .shape = .{ .box = .{ .dim = .{ 340.0, 8.0, 412.0 } } }, .pos = .{ 440.0, -12.6, 0.0 }, .material = .hull_dark },

                // Upper Heavy Deck U2 Structural Truss Slab at y = 46.0..48.0m (open atrium slot at x = 290..355 so you see BOTH decks at once!)
                .{ .shape = .{ .box = .{ .dim = .{ 252.0, 2.2, 396.0 } } }, .pos = .{ 474.0, 46.9, 0.0 }, .material = .deck_concrete },
                .{ .shape = .{ .box = .{ .dim = .{ 252.0, 1.2, 6.0 } } }, .pos = .{ 474.0, 45.4, 0.0 }, .material = .hazard },

                // Cathedral Roof Vault at y = 94.0..96.5m + Skylight Light-Strips
                .{ .shape = .{ .box = .{ .dim = .{ 324.0, 2.4, 404.0 } } }, .pos = .{ 440.0, 95.2, 0.0 }, .material = .ind_steel },
                .{ .shape = .{ .box = .{ .dim = .{ 328.0, 1.4, 408.0 } } }, .pos = .{ 440.0, 96.8, 0.0 }, .material = .brass },
                .{ .shape = .{ .box = .{ .dim = .{ 290.0, 0.35, 3.2 } } }, .pos = .{ 445.0, 93.8, -135.0 }, .material = .strip_warm },
                .{ .shape = .{ .box = .{ .dim = .{ 290.0, 0.35, 3.2 } } }, .pos = .{ 445.0, 93.8, -45.0 }, .material = .strip_warm },
                .{ .shape = .{ .box = .{ .dim = .{ 290.0, 0.35, 3.2 } } }, .pos = .{ 445.0, 93.8, 45.0 }, .material = .strip_warm },
                .{ .shape = .{ .box = .{ .dim = .{ 290.0, 0.35, 3.2 } } }, .pos = .{ 445.0, 93.8, 135.0 }, .material = .strip_warm },

                // North & South Colossal Industrial Side Walls (z = +-200m, 96m tall!) with Structural Buttresses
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
                .{ .shape = .{ .box = .{ .dim = .{ 4.0, 95.0, 28.0 } } }, .pos = .{ 600.0, 47.5, -186.0 }, .material = .hull_dark },
                .{ .shape = .{ .box = .{ .dim = .{ 4.0, 95.0, 32.0 } } }, .pos = .{ 600.0, 47.5, -90.0 }, .material = .hull_dark },
                .{ .shape = .{ .box = .{ .dim = .{ 4.0, 95.0, 32.0 } } }, .pos = .{ 600.0, 47.5, 0.0 }, .material = .hull_dark },
                .{ .shape = .{ .box = .{ .dim = .{ 4.0, 95.0, 32.0 } } }, .pos = .{ 600.0, 47.5, 90.0 }, .material = .hull_dark },
                .{ .shape = .{ .box = .{ .dim = .{ 4.0, 95.0, 28.0 } } }, .pos = .{ 600.0, 47.5, 186.0 }, .material = .hull_dark },
                // Horizontal lintel beams above Lower & Upper Portals
                .{ .shape = .{ .box = .{ .dim = .{ 4.2, 9.0, 400.0 } } }, .pos = .{ 600.0, 42.5, 0.0 }, .material = .ind_steel },
                .{ .shape = .{ .box = .{ .dim = .{ 4.2, 9.0, 400.0 } } }, .pos = .{ 600.0, 90.5, 0.0 }, .material = .ind_steel },
            },
        },""")

    # 2. Walkable Ramps, Boarding Gantries, Edge Dock Observation Pier & Master Control Tower (y = +66m)
    nw("""        .{
            .name = "gantries_and_control_tower",
            .children = .{
                // West Forecourt Entry Ramp (x = 268..290)
                .{ .shape = .{ .box = .{ .dim = .{ 23.0, 0.45, 18.0 } } }, .pos = .{ 279.0, 0.9, 0.0 }, .rot = .{ 0, 0, 5.0 }, .material = .deck_concrete },
                // Atrium -> Lower Gantry Ramp (x = 355..395, y = 2 -> 16m, angle = 19.3 deg)
                .{ .shape = .{ .box = .{ .dim = .{ 42.5, 0.50, 14.0 } } }, .pos = .{ 375.0, 8.8, 0.0 }, .rot = .{ 0, 0, 19.3 }, .material = .ind_steel },
                // Lower Deck Central Spine Catwalk + Edge-of-City Dock Observation Pier (x = 395..692, y = 16.0m)
                .{ .shape = .{ .box = .{ .dim = .{ 298.0, 0.55, 17.0 } } }, .pos = .{ 543.5, 15.72, 0.0 }, .material = .ind_steel },
                .{ .shape = .{ .box = .{ .dim = .{ 298.0, 1.15, 0.25 } } }, .pos = .{ 543.5, 16.55, -8.4 }, .material = .hazard },
                .{ .shape = .{ .box = .{ .dim = .{ 298.0, 1.15, 0.25 } } }, .pos = .{ 543.5, 16.55, 8.4 }, .material = .hazard },
                // Boarding Finger Pier to Lower Staged Dreadnaught #1 (`z = -25..+8.5` at `x = 525`)
                .{ .shape = .{ .box = .{ .dim = .{ 26.0, 0.50, 34.0 } } }, .pos = .{ 525.0, 15.72, -8.5 }, .material = .ind_steel },
                .{ .shape = .{ .bevel_box = .{ .dim = .{ 2.8, 2.4, 0.32 }, .bevel = 0.04 } }, .pos = .{ 525.0, 17.2, -24.8 }, .material = .brass },
                .{ .pos = .{ 525.0, 17.4, -24.6 }, .rot = .{ 0, 0, 0 }, .screen = .{ .size = .{ 2.5, 1.1 }, .theme = .cyan, .mode = .terminal, .title = "BERTH L1-02 // TNS VANGUARD", .lines = .{ "112M DREADNAUGHT DESTROYER", "CONVEYOR SLED : LOCKED GREEN", "CLICK TO BOARD BRIDGE -> LAUNCH" } } },

                // Express Escalator Spine from Lower Gantry (y = 16m) to Upper Deck Gantry (y = 62m) along x = 410..505
                .{ .shape = .{ .box = .{ .dim = .{ 106.0, 0.55, 7.2 } } }, .pos = .{ 457.5, 38.8, 12.0 }, .rot = .{ 0, 0, 25.8 }, .material = .ind_steel },
                .{ .shape = .{ .box = .{ .dim = .{ 106.0, 1.15, 0.25 } } }, .pos = .{ 457.5, 39.6, 8.5 }, .rot = .{ 0, 0, 25.8 }, .material = .brass },
                .{ .shape = .{ .box = .{ .dim = .{ 106.0, 1.15, 0.25 } } }, .pos = .{ 457.5, 39.6, 15.5 }, .rot = .{ 0, 0, 25.8 }, .material = .brass },

                // Upper Deck U2 Boarding Gantry (y = 62.0m) + Finger Pier to Upper Dreadnaught #6 (`x = 525, z = +25`)
                .{ .shape = .{ .box = .{ .dim = .{ 78.0, 0.55, 34.0 } } }, .pos = .{ 543.0, 61.72, 8.2 }, .material = .ind_steel },
                .{ .shape = .{ .bevel_box = .{ .dim = .{ 2.8, 2.4, 0.32 }, .bevel = 0.04 } }, .pos = .{ 525.0, 63.2, 24.8 }, .material = .brass },
                .{ .pos = .{ 525.0, 63.4, 24.6 }, .rot = .{ 0, 180, 0 }, .screen = .{ .size = .{ 2.5, 1.1 }, .theme = .amber, .mode = .terminal, .title = "BERTH U2-03 // TNS BASTION", .lines = .{ "UPPER DECK 112M DREADNAUGHT", "CONVEYOR SLED : READY", "CLICK TO BOARD BRIDGE -> LAUNCH" } } },

                // Cantilevered Panoramic Spaceport Master Control Tower (x = 586..608, z = -16..+16, y = 66.0m)
                .{ .shape = .{ .box = .{ .dim = .{ 16.0, 0.50, 13.0 } } }, .pos = .{ 579.0, 63.8, 0.0 }, .rot = .{ 0, 0, 15.9 }, .material = .ind_steel },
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
                            "ROBOTIC ARMS   : AUTO-RELEASE ON THRUST • AUTO-CATCH <= 8 M/S",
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
                        },
                    },
                },
            },
        },""")

    # 3. 8 Heavy Conveyor Slipways + 8 Cantilevered Edge-of-City Docks + 16 Articulated Robotic Arms + 8 Crash Barricades!
    for deck_i, keel_y in enumerate(deck_ys):
        bed_y = keel_y - 2.0  # 2.0m and 48.0m
        for lane_i, lz in enumerate(lane_zs):
            dock_idx = deck_i * 4 + lane_i
            clamp_var = "sp_ai_clamp" if dock_idx == 2 else "sp_arm_clamp"
            # Conveyor slipway runs from x = 295 to x = 716 (421m total, protruding 116m past the x = 600 wall!)
            nw(f"""        .{{
            .name = "conveyor_and_dock_{dock_idx}",
            .children = .{{
                // Heavy Conveyor Track Bed (x = 295..716) + Cantilevered Orbital Dock Girder Spine (x = 600..718)
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 422.0, 1.1, 26.0 }} }} }}, .pos = {v3(505.0, bed_y + 0.45, lz)}, .material = .hull_dark }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 118.0, 4.8, 34.0 }} }} }}, .pos = {v3(659.0, bed_y - 2.2, lz)}, .material = .ind_steel }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 118.0, 0.85, 1.2 }} }} }}, .pos = {v3(659.0, bed_y + 1.2, lz - 16.4)}, .material = .hazard }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 118.0, 0.85, 1.2 }} }} }}, .pos = {v3(659.0, bed_y + 1.2, lz + 16.4)}, .material = .hazard }},
                // Animated Conveyor Belt Tread Slats scrolling Eastward with `sp_conv_phase`!
                .{{
                    .shape = .{{ .box = .{{ .dim = .{{ 3.6, 0.28, 22.0 }} }} }},
                    .pos = .{{ "302.0 + 18.0 * sp_conv_phase", {fmt(bed_y + 1.12)}, {fmt(lz)} }},
                    .repeat = .{{ .count = 23, .step = .{{ 18.0, 0.0, 0.0 }} }},
                    .material = .hazard,
                }},
                // Edge-of-City Approach Strobe Beacons at x = 716m overhanging Tau-9 void
                .{{ .shape = .{{ .sphere = .{{ .r = 1.15, .rings = 6, .sectors = 8 }} }}, .pos = {v3(716.0, bed_y + 2.4, lz - 16.0)}, .material = .status_beacon }},
                .{{ .shape = .{{ .sphere = .{{ .r = 1.15, .rings = 6, .sectors = 8 }} }}, .pos = {v3(716.0, bed_y + 2.4, lz + 16.0)}, .material = .status_beacon }},

                // TITANIC ARTICULATED ROBOTIC LAUNCH / CATCH / DEFENSE ARMS (Port & Starboard at x = 668m!)
                // Auto-open on release, reach out on slow approach (`sp_arm_reach`), clamp hull (`{clamp_var}`),
                // and cross into crimson X-barricade stance (`sp_arm_defend`) when crash threat is detected!
                .{{
                    .pos = {v3(668.0, keel_y + 6.0, lz - 24.5)},
                    .rot = .{{ "-26.0 + 24.0 * {clamp_var} + 58.0 * sp_arm_defend - 12.0 * sp_arm_reach", "14.0 * sp_arm_reach - 28.0 * sp_arm_defend", 0.0 }},
                    .prefab = .robotic_dock_arm_port,
                }},
                .{{
                    .pos = {v3(668.0, keel_y + 6.0, lz + 24.5)},
                    .rot = .{{ "26.0 - 24.0 * {clamp_var} - 58.0 * sp_arm_defend + 12.0 * sp_arm_reach", "-14.0 * sp_arm_reach + 28.0 * sp_arm_defend", 0.0 }},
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

    # 4. ALL 16 STAGED 112m DREADNAUGHT-CLASS DESTROYERS (`2 Stacked Decks x 4 Lanes x 2 Columns = 16 Warships`!)
    # Facing East (+X, `rot = (0, -90, 0)` so local -Z bow points straight toward the East Rim Launch Docks!)
    slot_num = 0
    for deck_i, keel_y in enumerate(deck_ys):
        for lane_i, lz in enumerate(lane_zs):
            dock_idx = deck_i * 4 + lane_i
            for col_i, bx in enumerate([365.0, 515.0]):
                slot_num += 1
                if col_i == 1 and dock_idx == 1:
                    # Player-boardable Lower Deck Dreadnaught #1 (`TNS Vanguard`) — hides when player pilots it!
                    pos_expr = f'.{{ {fmt(bx)}, "{fmt(keel_y)} - 450.0 * dread_slot_l1_away", {fmt(lz)} }}'
                    pref = "staged_dreadnaught"
                elif col_i == 1 and dock_idx == 6:
                    # Player-boardable Upper Deck Dreadnaught #6 (`TNS Bastion`) — hides when player pilots it!
                    pos_expr = f'.{{ {fmt(bx)}, "{fmt(keel_y)} - 450.0 * dread_slot_u2_away", {fmt(lz)} }}'
                    pref = "staged_dreadnaught"
                elif col_i == 1 and dock_idx == 2:
                    # Live AI Showcase Dreadnaught (`TNS Ironclad`) — rolls out on conveyor & launches into space!
                    pos_expr = f'.{{ "{fmt(bx)} + sp_ai_x", {fmt(keel_y)}, {fmt(lz)} }}'
                    pref = "ai_showcase_dreadnaught"
                else:
                    pos_expr = v3(bx, keel_y, lz)
                    pref = "staged_dreadnaught"
                nw(f'        .{{ .name = "dreadnaught_bay_{slot_num:02d}", .prefab = .{pref}, .pos = {pos_expr}, .rot = .{{ 0.0, -90.0, 0.0 }} }},')

    return f"""// =====================================================================================================
// RENN HEAVY SPACEPORT & 16-DREADNAUGHT MEGAWAREHOUSE (`quincy_spaceport_macro.dfs`)
//
// Auto-stitched on Quincy's Eastern Industrial Rim (`x = +280m .. +718m, z = -200m .. +200m, y = 0 .. 96m`).
// Stages 16 true-scale (112m) Dreadnaught-class Destroyers across 2 stacked heavy decks (8 per deck),
// with 8 heavy conveyor slipways, 8 cantilevered edge-of-city launch docks, 16 articulated robotic
// catch/release/defense arms, and 8 armored crash-barricade blast shutters + repulsor shields.
// =====================================================================================================
.{{
    .space = 1,
    .name = "Quincy // Renn Heavy Dreadnaught Spaceport",
    .description = "Double-decker 16-Dreadnaught industrial spaceport with conveyor slipways, robotic auto-catch/auto-release dock arms, and crash-defense blast barricades.",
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
            .usage_guide = "Dispatch staged Dreadnaughts along the heavy conveyor slipways to the East Rim Robotic Arms, test the Spaceport Crash-Defense Barricade lockdown, or reset perimeter alarms.",
            .lines = .{{
                "WAREHOUSE CAPACITY : 16 DREADNAUGHT DESTROYERS (DECK L1 + DECK U2)",
                "CONVEYOR SLIPWAYS  : 8 ACTIVE -> CANTILEVERED EDGE LAUNCH DOCKS",
                "ROBOTIC DOCK ARMS  : AUTO-RELEASE ON THRUST • AUTO-CATCH <= 8 M/S",
                "CRASH BARRICADE    : AUTO-SEALS & REJECTS HIGH-SPEED APPROACHES",
                "> SELECT SPACEPORT COMMAND",
            }},
            .actions = .{{
                .{{
                    .label = "Dispatch Dreadnaught (Conveyor -> Launch)",
                    .desc = "Rolls TNS Ironclad out on Conveyor Lane 2 to the Robotic Arms for live orbital launch & catch.",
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
        .{{
            .name = "use_spaceport_tower_console",
            .computer = .spaceport_dispatch,
            .label = "Spaceport Master Dispatch",
            .prompt = "Open Fleet & Defense CRT",
            .instructions = "Command the 16-Dreadnaught conveyor belts, robotic launch/catch arms, and crash-defense barricades.",
            .pos = .{{ 604.8, 67.35, 0.0 }},
            .normal = .{{ -1.0, 0.0, 0.0 }},
            .max_distance = 8.5,
        }},
        .{{
            .name = "use_dock_pier_console",
            .computer = .spaceport_dispatch,
            .label = "East Rim Dock Control",
            .prompt = "Open Dock & Arm Telemetry",
            .instructions = "Edge-of-city observation pier console overlooking the cantilevered robotic grapple arms.",
            .pos = .{{ 684.0, 17.25, 0.0 }},
            .normal = .{{ -1.0, 0.0, 0.0 }},
            .max_distance = 9.0,
        }},
        .{{
            .name = "board_dreadnaught_l1",
            .label = "TNS Vanguard (Deck L1)",
            .set_var = .dread_board_ping,
            .runtime = true,
            .prompt = "Board Dreadnaught Bridge",
            .hint = "112m Capital Destroyer",
            .instructions = "Step onto the panoramic Command Bridge of TNS Vanguard, ride the conveyor belt out to the edge-of-city robotic arms, and launch into Tau-9 space!",
            .pos = .{{ 525.0, 17.35, -24.2 }},
            .normal = .{{ 0.0, 0.0, 1.0 }},
            .max_distance = 8.5,
        }},
        .{{
            .name = "board_dreadnaught_u2",
            .label = "TNS Bastion (Deck U2)",
            .set_var = .dread_board_ping,
            .runtime = true,
            .prompt = "Board Dreadnaught Bridge",
            .hint = "Upper Deck Destroyer",
            .instructions = "Board Upper Deck Dreadnaught TNS Bastion on Heavy Deck U2 (`y = +62m`) and ride the upper conveyor out to Rim Dock #6!",
            .pos = .{{ 525.0, 63.35, 24.2 }},
            .normal = .{{ 0.0, 0.0, -1.0 }},
            .max_distance = 8.5,
        }},
    }},

    .vars = .{{
        .pulse = "0.5 + 0.5 * sin(t * tau / 4.0)",
        .pulse_fast = "0.5 + 0.5 * sin(t * tau * 2.4)",
        .dread_slot_l1_away = 0.0,
        .dread_slot_u2_away = 0.0,
        .sp_conv_phase = "0.5 + 0.5 * sin(t * tau / 6.0)",
        .sp_conv_active = 0.0,
        .sp_arm_held = 0.0,
        .sp_arm_clamp = 0.0,
        .sp_arm_reach = 0.0,
        .sp_arm_defend = 0.0,
        .sp_barricade = 0.0,
        .sp_alert = 0.0,
        .sp_ai_x = 0.0,
        .sp_ai_clamp = 0.0,
        .sp_ai_thrust = 0.0,
        .sp_cmd_ai_launch = 0.0,
        .sp_cmd_barricade_drill = 0.0,
        .sp_cmd_reset_alarm = 0.0,
        .dread_board_ping = 0.0,
    }},

    .lights = .{{
        .{{ .name = "warehouse_l1_glow", .pos = .{{ 460.0, 36.0, 0.0 }}, .color = .{{ 1.0, 0.78, 0.48 }}, .intensity = 3.4, .radius = 220.0 }},
        .{{ .name = "warehouse_u2_glow", .pos = .{{ 480.0, 86.0, 0.0 }}, .color = .{{ 0.55, 0.88, 1.0 }}, .intensity = 3.2, .radius = 220.0 }},
        .{{ .name = "east_rim_docks", .pos = .{{ 675.0, 42.0, 0.0 }}, .color = .{{ 0.38, 0.92, 1.0 }}, .intensity = 3.0, .radius = 180.0 }},
    }},

    .materials = .{{
        .deck_concrete = .{{ .albedo = .{{ 0.28, 0.30, 0.34 }}, .roughness = 0.54, .metallic = 0.28, .pattern = .city_plaza, .pattern_scale = 0.18, .pattern_strength = 0.85 }},
        .warehouse_wall = .{{ .albedo = .{{ 0.38, 0.41, 0.46 }}, .roughness = 0.46, .metallic = 0.58, .pattern = .facade_warehouse, .pattern_scale = 0.14, .pattern_strength = 0.92 }},
        .ind_steel = .{{ .albedo = .{{ 0.44, 0.47, 0.52 }}, .roughness = 0.38, .metallic = 0.70, .pattern = .facade_industrial, .pattern_scale = 0.22, .pattern_strength = 0.88 }},
        .hull_dark = .{{ .albedo = .{{ 0.13, 0.15, 0.19 }}, .roughness = 0.42, .metallic = 0.75, .pattern = .hull_panel, .pattern_scale = 0.28, .pattern_strength = 0.35 }},
        .dread_hull = .{{ .albedo = .{{ 0.30, 0.34, 0.40 }}, .roughness = 0.36, .metallic = 0.74, .pattern = .hull_panel, .pattern_scale = 0.20, .pattern_strength = 0.38 }},
        .dread_trim = .{{ .albedo = .{{ 0.56, 0.59, 0.64 }}, .roughness = 0.26, .metallic = 0.84 }},
        .brass = .{{ .albedo = .{{ 0.84, 0.64, 0.30 }}, .roughness = 0.25, .metallic = 0.86 }},
        .copper = .{{ .albedo = .{{ 0.76, 0.46, 0.28 }}, .roughness = 0.28, .metallic = 0.82 }},
        .arm_orange = .{{ .albedo = .{{ 0.90, 0.48, 0.14 }}, .roughness = 0.34, .metallic = 0.55 }},
        .hazard = .{{ .albedo = .{{ 0.90, 0.64, 0.14 }}, .roughness = 0.44, .pattern = .hazard, .pattern_scale = 0.75, .pattern_strength = 0.52 }},
        .barricade_armor = .{{ .albedo = .{{ 0.24, 0.22, 0.24 }}, .roughness = 0.38, .metallic = 0.80, .pattern = .hazard, .pattern_scale = 0.35, .pattern_strength = 0.65 }},
        .tower_glass = .{{ .albedo = .{{ 0.55, 0.80, 0.92 }}, .roughness = 0.06, .transmission = 0.55, .ior = 1.48 }},
        .repulsor_grid = .{{ .albedo = .{{ 1.0, 0.22, 0.16 }}, .roughness = 0.08, .emission = "[2.8, 0.35, 0.20] * sp_barricade * (0.55 + 0.45 * pulse_fast)", .transmission = 0.72, .ior = 1.12 }},
        .status_beacon = .{{ .albedo = .{{ 0.3, 0.95, 0.8 }}, .roughness = 0.18, .emission = "[3.0, 0.28, 0.18] * sp_alert * (0.4 + 0.6 * pulse_fast) + [0.35, 2.1, 2.6] * (1.0 - sp_alert) * (0.55 + 0.45 * pulse)" }},
        .strip_warm = .{{ .albedo = .{{ 1.0, 0.88, 0.68 }}, .roughness = 0.20, .emission = .{{ 2.3, 1.75, 1.0 }} }},
        .fusion_idle = .{{ .albedo = .{{ 0.35, 0.85, 1.0 }}, .roughness = 0.15, .emission = .{{ 0.35, 1.25, 1.85 }} }},
        .fusion_ai = .{{ .albedo = .{{ 0.50, 0.92, 1.0 }}, .roughness = 0.10, .emission = "[0.6, 2.4, 3.6] * (0.20 + 1.8 * sp_ai_thrust)" }},
    }},

    .prefabs = .{{
        // Articulated Port & Starboard Robotic Launch / Catch / Defense Booms (28m reach!)
        .robotic_dock_arm_port = .{{
            .children = .{{
                .{{ .shape = .{{ .cylinder = .{{ .r = 2.4, .h = 5.2, .sides = 12 }} }} , .material = .hull_dark }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 3.2, 2.8, 16.0 }}, .bevel = 0.18 }} }}, .pos = .{{ 0.0, 3.5, 7.5 }}, .rot = .{{ -22.0, 0.0, 0.0 }}, .material = .arm_orange }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 2.6, 2.4, 12.5 }}, .bevel = 0.15 }} }}, .pos = .{{ 0.0, 7.2, 18.2 }}, .rot = .{{ 14.0, 0.0, 0.0 }}, .material = .dread_trim }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 6.8, 5.4, 1.4 }} }} }}, .pos = .{{ 0.0, 5.8, 24.2 }}, .material = .hazard }},
                .{{ .shape = .{{ .sphere = .{{ .r = 0.95, .rings = 6, .sectors = 8 }} }}, .pos = .{{ 0.0, 8.8, 23.5 }}, .material = .status_beacon }},
            }},
        }},
        .robotic_dock_arm_stbd = .{{
            .children = .{{
                .{{ .shape = .{{ .cylinder = .{{ .r = 2.4, .h = 5.2, .sides = 12 }} }} , .material = .hull_dark }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 3.2, 2.8, 16.0 }}, .bevel = 0.18 }} }}, .pos = .{{ 0.0, 3.5, -7.5 }}, .rot = .{{ 22.0, 0.0, 0.0 }}, .material = .arm_orange }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 2.6, 2.4, 12.5 }}, .bevel = 0.15 }} }}, .pos = .{{ 0.0, 7.2, -18.2 }}, .rot = .{{ -14.0, 0.0, 0.0 }}, .material = .dread_trim }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 6.8, 5.4, 1.4 }} }} }}, .pos = .{{ 0.0, 5.8, -24.2 }}, .material = .hazard }},
                .{{ .shape = .{{ .sphere = .{{ .r = 0.95, .rings = 6, .sectors = 8 }} }}, .pos = .{{ 0.0, 8.8, -23.5 }}, .material = .status_beacon }},
            }},
        }},

        // True-scale 112m x 38m x 30m Staged Dreadnaught-Class Destroyer + Heavy Conveyor Cradle (12 clean primitives per ship -> 16 * 12 = 192 nodes!)
        .staged_dreadnaught = .{{
            .children = .{{
                // Heavy Tracked Conveyor Cradle Sled under keel
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 24.0, 1.8, 74.0 }} }} }}, .pos = .{{ 0.0, -0.8, -22.0 }}, .material = .hazard }},
                // Main 112m Armored Destroyer Hull, Stepped Bow, Sponsons, Citadel Bridge & Quad Fusion Bells
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 18.0, 9.6, 86.0 }}, .bevel = 0.45 }} }}, .pos = .{{ 0.0, 5.2, -28.0 }}, .material = .dread_hull }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 12.2, 6.8, 26.0 }}, .bevel = 0.35 }} }}, .pos = .{{ 0.0, 5.4, -78.0 }}, .material = .dread_hull }},
                .{{ .shape = .{{ .wedge = .{{ .dim = .{{ 11.6, 4.2, 22.0 }} }} }}, .pos = .{{ 0.0, 9.8, -74.0 }}, .material = .dread_trim }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 38.0, 6.8, 58.0 }}, .bevel = 0.35 }} }}, .pos = .{{ 0.0, 5.4, -22.0 }}, .material = .hull_dark }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 13.4, 6.5, 26.0 }}, .bevel = 0.25 }} }}, .pos = .{{ 0.0, 12.2, -10.0 }}, .material = .dread_hull }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 9.4, 3.8, 8.0 }}, .bevel = 0.15 }} }}, .pos = .{{ 0.0, 15.8, -18.0 }}, .material = .tower_glass }},
                .{{ .shape = .{{ .cylinder = .{{ .r_bottom = 0.8, .r_top = 0.25, .h = 10.0, .sides = 8 }} }}, .pos = .{{ 0.0, 22.5, -14.0 }}, .material = .dread_trim }},
                .{{ .shape = .{{ .box = .{{ .dim = .{{ 3.8, 1.8, 12.0 }} }} }}, .pos = .{{ 0.0, 11.2, -42.0 }}, .material = .dread_trim }},
                .{{ .shape = .{{ .cylinder = .{{ .r = 3.1, .h = 6.2, .sides = 12 }} }}, .pos = .{{ -7.2, 7.8, 16.5 }}, .rot = .{{ 90, 0, 0 }}, .material = .fusion_idle }},
                .{{ .shape = .{{ .cylinder = .{{ .r = 3.1, .h = 6.2, .sides = 12 }} }}, .pos = .{{ 7.2, 7.8, 16.5 }}, .rot = .{{ 90, 0, 0 }}, .material = .fusion_idle }},
            }},
        }},

        .ai_showcase_dreadnaught = .{{
            .children = .{{
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 18.0, 9.6, 86.0 }}, .bevel = 0.45 }} }}, .pos = .{{ 0.0, 5.2, -28.0 }}, .material = .dread_hull }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 12.2, 6.8, 26.0 }}, .bevel = 0.35 }} }}, .pos = .{{ 0.0, 5.4, -78.0 }}, .material = .dread_hull }},
                .{{ .shape = .{{ .wedge = .{{ .dim = .{{ 11.6, 4.2, 22.0 }} }} }}, .pos = .{{ 0.0, 9.8, -74.0 }}, .material = .dread_trim }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 38.0, 6.8, 58.0 }}, .bevel = 0.35 }} }}, .pos = .{{ 0.0, 5.4, -22.0 }}, .material = .hull_dark }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 13.4, 6.5, 26.0 }}, .bevel = 0.25 }} }}, .pos = .{{ 0.0, 12.2, -10.0 }}, .material = .dread_hull }},
                .{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 9.4, 3.8, 8.0 }}, .bevel = 0.15 }} }}, .pos = .{{ 0.0, 15.8, -18.0 }}, .material = .tower_glass }},
                .{{ .shape = .{{ .cylinder = .{{ .r = 3.2, .h = 6.5, .sides = 12 }} }}, .pos = .{{ -7.2, 7.8, 16.5 }}, .rot = .{{ 90, 0, 0 }}, .material = .fusion_ai }},
                .{{ .shape = .{{ .cylinder = .{{ .r = 3.2, .h = 6.5, .sides = 12 }} }}, .pos = .{{ 7.2, 7.8, 16.5 }}, .rot = .{{ 90, 0, 0 }}, .material = .fusion_ai }},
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
    ws = os.path.join(root, "workspaces")
    sub_path = os.path.join(ws, "quincy_subway.dfs")
    sp_path = os.path.join(ws, "quincy_spaceport_macro.dfs")
    with open(sub_path, "w", encoding="utf-8") as f:
        f.write(build_subway_dfs())
    with open(sp_path, "w", encoding="utf-8") as f:
        f.write(build_spaceport_macro_dfs())
    print(f"Wrote {sub_path} and {sp_path}")


if __name__ == "__main__":
    main()
