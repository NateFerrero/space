#!/usr/bin/env python3
"""
Programmatic Master Urban Planner & Tile Generator for Quincy's Trading Post.

Generates all 25 streamed 80m x 80m city tiles:
  workspaces/quincy-<tx>-<tz>.dfs   for tx in -2..2, tz in -2..2

Includes:
  - 520+ buildings & structures across 6 organically blended districts.
  - 32 enterable buildings with hollow ground-floor storefront shells, see-through
    display windows, 3D SDF lintel nameplates, motorized sliding doors, door call
    pads, and nested `.addons` links to `workspaces/quincy_int_<slug>.dfs`.
  - Street & cross-alley `.walkable` bounds so solid buildings block the player at
    the sidewalk while open doors allow walking seamlessly inside.
  - Strictly NO characters, animals, or avatars.
"""

from __future__ import annotations
import math
import os
import random

from gen_quincy_interiors import ENTERABLE_BUILDINGS, EnterableSpec, lot_door_pose

TILE_SIZE = 80.0
MAX_ABS = 2
MIN_TX = -3
MAX_TX = 8
MIN_TZ = -2
MAX_TZ = 2
SHIELD_RING_R = 182.0

# Subway headhouse stairwell cutouts in local tile coordinates: (x0, x1, z0, z1)
SUBWAY_DECK_CUTOUTS: dict[tuple[int, int], tuple[float, float, float, float]] = {
    (0, 0): (18.0, 22.6, -18.8, -5.2),
    (-2, 0): (-15.8, -11.4, -19.2, -7.0),
    (2, 0): (11.4, 15.8, -19.2, -7.0),
    (0, -2): (-15.4, -11.0, -19.2, -7.0),
    (0, 2): (-15.4, -11.0, 7.0, 19.2),
}

# Building lots reserved for street-level QTP Metro Subway Headhouses: (tx, tz, qx, qz, ix, iz)
SUBWAY_RESERVED_LOTS: set[tuple[int, int, int, int, int, int]] = {
    (-2, 0, -1, -1, 0, 0),
    (2, 0, 1, -1, 0, 0),
    (0, -2, -1, -1, 0, 0),
    (0, 2, -1, 1, 0, 0),
}


def coupled_dome_u(wx: float, wz: float) -> float:
    u1 = math.hypot((wx - 40.0) / 325.0, wz / 228.0)
    u2 = math.hypot((wx - 420.0) / 205.0, wz / 228.0)
    return min(u1, u2)

# ---------------------------------------------------------------------------
# Street naming grid
# ---------------------------------------------------------------------------
# North-south streets (constant world X) run every 40 m at X = 40k + 20.
# East-west streets (constant world Z) are the central boulevard of each tile
# (Z = 80k) plus the two perimeter streets 20 m either side of it.
NS_STREET_NAMES: dict[float, str] = {
    -260.0: "Outer West Quay",
    -220.0: "Harbor West Reach",
    -180.0: "Far West Span",
    -140.0: "Westgate Approach",
    -100.0: "Guildhall Avenue",
    -60.0: "Artisan Row",
    -20.0: "Quincy Promenade",
    20.0: "Refinery Way",
    60.0: "Pipeline Straight",
    100.0: "Tanker Lane",
    140.0: "Eastgate Approach",
    180.0: "Far East Span",
    220.0: "Foundry Boulevard",
    260.0: "Spaceport Forecourt",
}

EW_STREET_NAMES: dict[float, str] = {
    -180.0: "Comet Gate Row",
    -160.0: "Comet Reach Boulevard",
    -140.0: "Starfall Street",
    -100.0: "Observatory Row",
    -80.0: "Astro Exchange Avenue",
    -60.0: "Orrery Lane",
    -20.0: "Harbor Cross",
    0.0: "Quincy Renn Boulevard",
    20.0: "Customs Row",
    60.0: "Saffron Street",
    80.0: "Spice Market Avenue",
    100.0: "Caravan Row",
    140.0: "Market Gate Row",
    160.0: "Grand Souk Boulevard",
    180.0: "Caravanserai Row",
}


def street_name_ns(world_x: float) -> str:
    key = round(world_x)
    return NS_STREET_NAMES.get(float(key), f"Cross Street {key:+d}")


def street_name_ew(world_z: float) -> str:
    key = round(world_z)
    return EW_STREET_NAMES.get(float(key), f"Market Street {key:+d}")


# Signposted destinations (world X, world Z), nearest four are shown per sign.
CITY_LANDMARKS: list[tuple[str, float, float]] = [
    ("FOUNDER'S PLAZA", 0.0, 3.5),
    ("SKIFF APRON", 0.0, 14.0),
    ("CENTRAL SUBWAY", 20.3, -12.0),
    ("FUEL KIOSK", 6.1, 8.0),
    ("CUSTOMS HALL", -7.8, -30.2),
    ("PILOTS' LOUNGE", 7.8, 30.2),
    ("GUILD SPIRES", -120.0, 0.0),
    ("DEUTERIUM REFINERY", 120.0, 0.0),
    ("HEAVY SPACEPORT", 320.0, 0.0),
    ("ASTRO EXCHANGE", 0.0, -120.0),
    ("GRAND SPICE SOUK", 0.0, 120.0),
]

TRAFFIC_SIGN_TEXT: tuple[str, ...] = (
    "SLOW • PEDESTRIANS",
    "YIELD TO SKIFFS",
    "PEDESTRIAN CROSSING",
    "LOADING ZONE",
    "NO PARKING",
    "CAUTION • BERTH TRAFFIC",
    "MIND THE STEP",
    "ONE WAY →",
)


def compass_to(wx: float, wz: float, tx: float, tz: float) -> tuple[str, str]:
    """Return (English compass word, arrow glyph) from a sign to a target."""
    dx = tx - wx
    dz = tz - wz
    if abs(dx) > abs(dz):
        return ("EAST", "→") if dx >= 0.0 else ("WEST", "←")
    return ("SOUTH", "↓") if dz >= 0.0 else ("NORTH", "↑")


def wayfinding_lines(wx: float, wz: float) -> list[str]:
    ranked = sorted(
        CITY_LANDMARKS,
        key=lambda lm: (math.hypot(lm[1] - wx, lm[2] - wz), lm[0]),
    )
    out: list[str] = []
    for name, lx, lz in ranked[:4]:
        word, arrow = compass_to(wx, wz, lx, lz)
        dist = max(5, int(round(math.hypot(lx - wx, lz - wz) / 5.0)) * 5)
        out.append(f"{name:<18}{word:<5} {arrow} {dist:>3}m")
    return out


ENTERABLE_BY_LOT: dict[tuple[int, int, int, int, int, int], EnterableSpec] = {
    (s.tx, s.tz, s.qx, s.qz, s.ix, s.iz): s for s in ENTERABLE_BUILDINGS
}


def fmt_f(v: float) -> str:
    s = f"{v:.2f}"
    if s == "-0.00":
        return "0.00"
    if s.endswith(".00"):
        return s[:-1]
    return s


def fmt_v3(x: float, y: float, z: float) -> str:
    return f".{{ {fmt_f(x)}, {fmt_f(y)}, {fmt_f(z)} }}"


def det_rng(tx: int, tz: int, salt: int = 0) -> random.Random:
    seed = ((tx + 10) * 73856093) ^ ((tz + 10) * 19349663) ^ (salt * 83492791) ^ 0x51C177
    return random.Random(seed)


def rotate_y_pt(lx: float, lz: float, yaw_deg: float) -> tuple[float, float]:
    rad = math.radians(yaw_deg)
    cy = math.cos(rad)
    sy = math.sin(rad)
    # Matches Mat4.fromTRS: x' = cy*x + sy*z, z' = -sy*x + cy*z
    return (cy * lx + sy * lz, -sy * lx + cy * lz)


def district_weights(wx: float, wz: float) -> dict[str, float]:
    """Smooth continuous district weights at world coordinate (wx, wz)."""
    centers = {
        "bazaar": (52.0, 82.0, 56.0),
        "guild": (-96.0, -36.0, 58.0),
        "industrial": (132.0, -24.0, 56.0),
        "hab": (-88.0, 98.0, 60.0),
        "citadel": (6.0, -128.0, 56.0),
    }
    out: dict[str, float] = {}
    total = 0.0
    for name, (cx, cz, sigma) in centers.items():
        d2 = (wx - cx) ** 2 + (wz - cz) ** 2
        w = math.exp(-d2 / (2.0 * sigma * sigma)) + 0.008
        out[name] = w
        total += w
    for k in out:
        out[k] /= total
    return out


def primary_district_info(tx: int, tz: int) -> tuple[str, str, str, list[str], str]:
    if tx >= 8:
        return (
            "Spaceport Cantilevered Rim Docks",
            "Overhanging orbital launch piers with articulated robotic catch/release arms and crash-defense barricades.",
            "cyan",
            [
                f"EAST RIM DOCKS [{tx:+d},{tz:+d}]",
                "ROBOTIC ARMS : AUTO-CATCH",
                "LAUNCH THRUST: AUTO-RELEASE",
                "CRASH GUARD  : ARMED",
            ],
            "spaceport",
        )
    if tx >= 4:
        return (
            "Renn Heavy Dreadnaught Yard",
            "Cathedral-scale double-decker warehouse staging 16 Dreadnaught destroyers across 8 heavy conveyor slipways.",
            "amber",
            [
                f"MEGAWAREHOUSE [{tx:+d},{tz:+d}]",
                "CAPACITY : 16 DREADNAUGHTS",
                "DECK L1 + DECK U2 ACTIVE",
                "METRO LINE A : BELOW (-8M)",
            ],
            "spaceport",
        )
    if tx == 3:
        return (
            "Spaceport Industrial Forecourt",
            "Heavy propellant tank farms, foundry gantries, and arterial approach to the 16-Dreadnaught Spaceport.",
            "nixie",
            [
                f"SPACEPORT GATE [{tx:+d},{tz:+d}]",
                "EAST -> 16-DREADNAUGHT YARD",
                "WEST -> REFINERY & APRON",
                "SUBWAY EXPRESS : -8.0M",
            ],
            "industrial",
        )
    if tx == 0 and tz == 0:
        return (
            "Central Apron & Customs Ring",
            "Central freeport apron framed by customs colonnades, fuel manifolds, and arterial gateways.",
            "cyan",
            [
                "SECTOR 0,0 : RENN APRON",
                "QUINCY RENN BLVD : EAST-WEST",
                "QUINCY PROMENADE : NORTH-SOUTH",
                "REFINERY WAY : NORTH-SOUTH",
                "N -> ASTRO EXCHANGE",
                "S -> GRAND SPICE SOUK",
                "E -> DEUTERIUM REFINERY",
                "W -> FREEHOLD GUILD SPIRES",
            ],
            "apron",
        )
    wx, wz = tx * TILE_SIZE, tz * TILE_SIZE
    w = district_weights(wx, wz)
    top = max(w.items(), key=lambda kv: kv[1])[0]
    is_corner = abs(tx) == 2 and abs(tz) == 2
    rim = " • Mooring Pier" if is_corner else (" • Shield Rim" if (abs(tx) == 2 or abs(tz) == 2) else "")

    info = {
        "bazaar": (
            f"Grand Souk & Caravanserai{rim}",
            "Covered spice arcades, terraced merchant houses, awning catwalks, and glowing trade-script signboards.",
            "amber",
            [
                f"SOUK QUADRANT [{tx:+d},{tz:+d}]",
                "SPICE • SILK • RARE ORES",
                "DUTY-FREE CARAVANSERAI",
                "STALL TARIFF : 2.5% QTP",
            ],
        ),
        "guild": (
            f"Freehold Guild Spires{rim}",
            "Stepped art-deco commerce towers, glazed skybridges, exchange tickers, and astrogation masts.",
            "cyan",
            [
                f"GUILD QUARTER [{tx:+d},{tz:+d}]",
                "TAU-9 MERCANTILE INDEX +4.2",
                "BONDED CHARTER BROKERS",
                "SKYBRIDGE LEVEL : OPEN",
            ],
        ),
        "industrial": (
            f"Deuterium Refinery & Yards{rim}",
            "Pressurized fuel spheres, distillation towers, copper manifold bridges, and cargo gantry yards.",
            "nixie",
            [
                f"REFINERY WORKS [{tx:+d},{tz:+d}]",
                "D2 MANIFOLD : 18.4 MPa",
                "CRYO-SPHERE TEMP : 20.3 K",
                "APRON FEED LINE : ACTIVE",
            ],
        ),
        "hab": (
            f"Terraced Hab-Stacks & Gardens{rim}",
            "Layered orbital apartment ziggurats, recessed balconies, and glowing geodesic hydroponic conservatories.",
            "green",
            [
                f"HAB TERRACES [{tx:+d},{tz:+d}]",
                "BIO-DOME O2 : 21.2% NOM",
                "RESIDENTIAL STACKS A-F",
                "QUIET HOURS : ORBIT NIGHT",
            ],
        ),
        "citadel": (
            f"North Astro-Exchange{rim}",
            "High clearinghouse towers, botanical oxygen domes, and northern harbor beacon terraces.",
            "cyan",
            [
                f"ASTRO CITADEL [{tx:+d},{tz:+d}]",
                "DEEP-89 VECTOR : TRACKED",
                "ORBITAL PERIOD : 10.7 HR",
                "SHIELD HARMONIC : 99.8%",
            ],
        ),
    }
    t_sub, desc, thm, t_lines = info[top]
    return t_sub, desc, thm, t_lines, top


def choose_archetype(wx: float, wz: float, rng: random.Random) -> str:
    w = district_weights(wx, wz)
    r = rng.random()
    acc = 0.0
    for k in ("bazaar", "guild", "industrial", "hab", "citadel"):
        acc += w[k]
        if r <= acc:
            return k
    return "hab"


class NodeBuilder:
    def __init__(self) -> None:
        self.lines: list[str] = []
        self.node_count: int = 0
        self.building_count: int = 0

    def raw(self, indent: int, text: str) -> None:
        self.lines.append((" " * indent) + text)

    def prim(
        self,
        indent: int,
        shape_str: str,
        pos: tuple[float, float, float],
        mat: str,
        rot: tuple[float, float, float] | None = None,
    ) -> None:
        pad = " " * indent
        rot_part = f", .rot = {fmt_v3(*rot)}" if rot is not None else ""
        self.lines.append(f"{pad}.{{ .shape = {shape_str}, .pos = {fmt_v3(*pos)}{rot_part}, .material = .{mat} }},")
        self.node_count += 1

    def box(self, indent: int, w: float, h: float, d: float, pos: tuple[float, float, float], mat: str, rot: tuple[float, float, float] | None = None) -> None:
        self.prim(indent, f".{{ .box = .{{ .dim = {fmt_v3(w, h, d)} }} }}", pos, mat, rot)

    def bevel_box(self, indent: int, w: float, h: float, d: float, bevel: float, pos: tuple[float, float, float], mat: str, rot: tuple[float, float, float] | None = None) -> None:
        self.prim(indent, f".{{ .bevel_box = .{{ .dim = {fmt_v3(w, h, d)}, .bevel = {fmt_f(bevel)} }} }}", pos, mat, rot)

    def wedge(self, indent: int, w: float, h: float, d: float, pos: tuple[float, float, float], mat: str, rot: tuple[float, float, float] | None = None) -> None:
        self.prim(indent, f".{{ .wedge = .{{ .dim = {fmt_v3(w, h, d)} }} }}", pos, mat, rot)

    def cyl(self, indent: int, r: float, h: float, sides: int, pos: tuple[float, float, float], mat: str, rot: tuple[float, float, float] | None = None, r_top: float | None = None) -> None:
        if r_top is not None and abs(r_top - r) > 1e-3:
            sh = f".{{ .cylinder = .{{ .r_bottom = {fmt_f(r)}, .r_top = {fmt_f(r_top)}, .h = {fmt_f(h)}, .sides = {sides} }} }}"
        else:
            sh = f".{{ .cylinder = .{{ .r = {fmt_f(r)}, .h = {fmt_f(h)}, .sides = {sides} }} }}"
        self.prim(indent, sh, pos, mat, rot)

    def sphere(self, indent: int, rx: float, ry: float, rz: float, rings: int, sectors: int, pos: tuple[float, float, float], mat: str) -> None:
        if abs(rx - ry) < 1e-3 and abs(ry - rz) < 1e-3:
            sh = f".{{ .sphere = .{{ .r = {fmt_f(rx)}, .rings = {rings}, .sectors = {sectors} }} }}"
        else:
            sh = f".{{ .sphere = .{{ .radii = {fmt_v3(rx, ry, rz)}, .rings = {rings}, .sectors = {sectors} }} }}"
        self.prim(indent, sh, pos, mat)

    def torus(self, indent: int, major: float, minor: float, sides: int, tube_sides: int, pos: tuple[float, float, float], mat: str, rot: tuple[float, float, float] | None = None, arc_deg: float = 360.0) -> None:
        arc_part = f", .arc_deg = {fmt_f(arc_deg)}" if abs(arc_deg - 360.0) > 0.1 else ""
        sh = f".{{ .torus = .{{ .major = {fmt_f(major)}, .minor = {fmt_f(minor)}{arc_part}, .sides = {sides}, .tube_sides = {tube_sides} }} }}"
        self.prim(indent, sh, pos, mat, rot)

    def screen_node(
        self,
        indent: int,
        pos: tuple[float, float, float],
        rot: tuple[float, float, float],
        size: tuple[float, float],
        theme: str,
        title: str,
        lines: list[str],
        mode: str = "terminal",
        font_scale: float | None = None,
    ) -> None:
        pad = " " * indent
        joined = ", ".join(f'"{ln}"' for ln in lines)
        fs_part = f", .font_scale = {fmt_f(font_scale)}" if font_scale is not None else ""
        self.lines.append(
            f"{pad}.{{ .pos = {fmt_v3(*pos)}, .rot = {fmt_v3(*rot)}, .screen = .{{ "
            f".size = .{{ {fmt_f(size[0])}, {fmt_f(size[1])} }}, .theme = .{theme}, .mode = .{mode}, "
            f'.title = "{title}", .lines = .{{ {joined} }}{fs_part} }} }},'
        )
        self.node_count += 1

    def begin_group(self, indent: int, name: str, pos: tuple[float, float, float] | None = None, rot_y: float = 0.0) -> None:
        pad = " " * indent
        self.lines.append(f"{pad}.{{")
        self.lines.append(f'{pad}    .name = "{name}",')
        if pos is not None:
            self.lines.append(f"{pad}    .pos = {fmt_v3(*pos)},")
        if abs(rot_y) > 0.01:
            self.lines.append(f"{pad}    .rot = {fmt_v3(0.0, rot_y, 0.0)},")
        self.lines.append(f"{pad}    .children = .{{")
        self.node_count += 1

    def end_group(self, indent: int) -> None:
        pad = " " * indent
        self.lines.append(f"{pad}    }},")
        self.lines.append(f"{pad}}},")


def emit_enterable_building(
    nb: NodeBuilder,
    spec: EnterableSpec,
    door_x: float,
    door_z: float,
    door_yaw: float,
    wx: float,
    wz: float,
    rng: random.Random,
) -> None:
    """
    Emit a landmark enterable building whose ground floor (y = 0..4.2m) is a true
    hollow storefront shell oriented in the doorway frame:
      - Origin (0,0,0) = street doorway threshold, +Z = out to street, -Z = 0..-11.6m interior
      - Flanking see-through display windows (`store_glass`, transmission = 0.36)
      - Illuminated 3D SDF venue nameplate above the entrance
      - Twin motorized sliding doors driven by `qtp_<slug>_doors * (1.0 - qtp_<slug>_closed)`
      - Full upper stories / tower / dome rising above y = 4.2m!
    """
    arch = choose_archetype(wx, wz, rng)
    dist_center = math.hypot(wx, wz)
    rim_taper = max(0.45, min(1.0, (218.0 - dist_center) / 92.0))
    s_id = f"qtp_{spec.slug}"
    open_expr_l = f"-0.48 - 0.92 * {s_id}_doors * (1.0 - {s_id}_closed)"
    open_expr_r = f"0.48 + 0.92 * {s_id}_doors * (1.0 - {s_id}_closed)"

    wall_mat_map = {
        "bazaar": "bazaar_sand",
        "guild": "guild_bronze",
        "industrial": "ind_steel",
        "citadel": "guild_pearl",
        "hab": "hab_warm",
    }
    shell_mat = wall_mat_map.get(arch, "guild_bronze")

    nb.building_count += 1
    nb.begin_group(8, f"enterable_{spec.slug}", (door_x, 0.0, door_z), rot_y=door_yaw)

    # 1. Hollow Ground-Floor Storefront Shell (11.6m wide [-5.8..5.8], 11.6m deep [0..-11.6], 4.2m tall)
    # Interior base sub-floor (visible through display windows even before stitching)
    nb.box(16, 11.3, 0.03, 11.3, (0.0, 0.015, -5.80), "dark_hull")
    # Left, Right, and Back exterior walls
    nb.box(16, 0.28, 4.20, 11.6, (-5.66, 2.10, -5.80), shell_mat)
    nb.box(16, 0.28, 4.20, 11.6, (5.66, 2.10, -5.80), shell_mat)
    nb.box(16, 11.6, 4.20, 0.28, (0.0, 2.10, -11.46), shell_mat)
    # Ground-floor ceiling / second-floor structural slab
    nb.box(16, 11.8, 0.34, 11.8, (0.0, 4.18, -5.80), "brass_trim")

    # Front Storefront Facade at z = 0.0 (with 1.90m-wide doorway [-0.95..+0.95] & twin display windows!)
    nb.box(16, 1.15, 4.10, 0.32, (-5.22, 2.05, -0.12), shell_mat)
    nb.box(16, 1.15, 4.10, 0.32, (5.22, 2.05, -0.12), shell_mat)
    nb.box(16, 0.55, 2.85, 0.34, (-1.22, 1.42, -0.10), "brass_trim")
    nb.box(16, 0.55, 2.85, 0.34, (1.22, 1.42, -0.10), "brass_trim")
    # Window sills & upper transom band
    nb.box(16, 3.16, 0.72, 0.30, (-3.08, 0.36, -0.12), shell_mat)
    nb.box(16, 3.16, 0.72, 0.30, (3.08, 0.36, -0.12), shell_mat)
    nb.box(16, 11.6, 1.25, 0.32, (0.0, 3.48, -0.12), shell_mat)
    # See-through Storefront Display Windows (transmission = 0.36, non-plasma mesh pass)
    nb.box(16, 3.12, 2.12, 0.06, (-3.08, 1.78, -0.10), "store_glass")
    nb.box(16, 3.12, 2.12, 0.06, (3.08, 1.78, -0.10), "store_glass")
    # Projecting Brass Entrance Canopy + Illuminated Venue Signboard
    nb.bevel_box(16, 4.6, 0.22, 1.35, 0.03, (0.0, 2.94, 0.45), 0.03 if False else "brass_trim") if False else None
    nb.bevel_box(16, 4.6, 0.22, 1.35, 0.03, (0.0, 2.94, 0.45), "brass_trim")
    nb.box(16, 3.8, 0.06, 0.24, (0.0, 2.81, 0.65), "strip_warm")
    nb.bevel_box(16, 3.9, 0.76, 0.16, 0.02, (0.0, 3.48, 0.10), "dark_hull")
    nb.screen_node(
        16,
        (0.0, 3.48, 0.20),
        (0.0, 0.0, 0.0),
        (3.65, 0.62),
        spec.screen_theme,
        spec.title.upper(),
        [spec.subtitle],
    )
    # Exterior Door Call Pad Housing on right portal pier (x = 1.22, y = 1.28, z = 0.09)
    nb.bevel_box(16, 0.24, 0.36, 0.06, 0.01, (1.22, 1.28, 0.09), "dark_hull")
    nb.box(16, 0.12, 0.10, 0.02, (1.22, 1.32, 0.13), "beacon_cyan")

    # Twin Motorized Sliding Entrance Doors (glide apart into wall pockets when summoned!)
    nb.raw(
        16,
        f'.{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 0.96, 2.74, 0.08 }}, .bevel = 0.015 }} }}, '
        f'.pos = .{{ "{open_expr_l}", 1.37, -0.06 }}, .material = .store_glass }},',
    )
    nb.node_count += 1
    nb.raw(
        16,
        f'.{{ .shape = .{{ .bevel_box = .{{ .dim = .{{ 0.96, 2.74, 0.08 }}, .bevel = 0.015 }} }}, '
        f'.pos = .{{ "{open_expr_r}", 1.37, -0.06 }}, .material = .store_glass }},',
    )
    nb.node_count += 1
    # Brass door stiles/handles moving with doors
    nb.raw(
        16,
        f'.{{ .shape = .{{ .box = .{{ .dim = .{{ 0.08, 2.74, 0.11 }} }} }}, '
        f'.pos = .{{ "-0.04 - 0.92 * {s_id}_doors * (1.0 - {s_id}_closed)", 1.37, -0.06 }}, .material = .brass_trim }},',
    )
    nb.node_count += 1
    nb.raw(
        16,
        f'.{{ .shape = .{{ .box = .{{ .dim = .{{ 0.08, 2.74, 0.11 }} }} }}, '
        f'.pos = .{{ "0.04 + 0.92 * {s_id}_doors * (1.0 - {s_id}_closed)", 1.37, -0.06 }}, .material = .brass_trim }},',
    )
    nb.node_count += 1

    # 2. Upper Building Mass rising from y = 4.35m (matches surrounding district skyline!)
    base_y = 4.35
    if arch == "guild" or arch == "citadel":
        t_mat = "guild_slate" if arch == "guild" else "guild_pearl"
        shaft_h = rng.uniform(16.0, 28.0) * rim_taper
        nb.box(16, 9.8, shaft_h, 9.8, (0.0, base_y + shaft_h * 0.5, -5.80), t_mat)
        top_y = base_y + shaft_h
        crown_h = 5.5 * rim_taper
        nb.box(16, 6.8, crown_h, 6.8, (0.0, top_y + crown_h * 0.5, -5.80), "guild_bronze")
        top_y += crown_h
        nb.cyl(16, 0.16, 6.0, 8, (0.0, top_y + 3.0, -5.80), "brass_trim", r_top=0.04)
        nb.sphere(16, 0.26, 0.26, 0.26, 5, 8, (0.0, top_y + 6.1, -5.80), "beacon_cyan")
    elif arch == "bazaar":
        h2 = rng.uniform(5.5, 9.5) * rim_taper
        nb.box(16, 10.2, h2, 10.2, (0.0, base_y + h2 * 0.5, -5.80), "bazaar_terra")
        top_y = base_y + h2
        nb.sphere(16, 3.4, 2.4, 3.4, 7, 12, (0.0, top_y + 0.9, -5.80), "copper_dome")
    elif arch == "industrial":
        h2 = rng.uniform(6.5, 11.5) * rim_taper
        nb.box(16, 10.6, h2, 10.6, (0.0, base_y + h2 * 0.5, -5.80), "ind_rust")
        top_y = base_y + h2
        nb.cyl(16, 0.65, 7.5, 10, (2.8, top_y + 3.75, -8.2), "copper_dome")
        nb.sphere(16, 0.25, 0.25, 0.25, 5, 8, (2.8, top_y + 7.6, -8.2), "beacon_amber")
    else:
        h2 = rng.uniform(9.0, 15.0) * rim_taper
        nb.box(16, 10.0, h2, 10.0, (0.0, base_y + h2 * 0.5, -5.80), "hab_cool")
        top_y = base_y + h2
        nb.sphere(16, 3.6, 2.5, 3.6, 7, 12, (0.0, top_y + 0.9, -5.80), "bio_dome")

    nb.end_group(8)


def emit_building(
    nb: NodeBuilder,
    bname: str,
    lx: float,
    lz: float,
    w: float,
    d: float,
    wx: float,
    wz: float,
    rng: random.Random,
) -> float:
    """Emit a solid multi-part exterior building at local (lx, lz)."""
    arch = choose_archetype(wx, wz, rng)
    dist_center = math.hypot(wx, wz)
    rim_taper = max(0.40, min(1.0, (218.0 - dist_center) / 92.0))
    apron_ease = min(1.0, max(0.48, (dist_center - 22.0) / 36.0))
    h_scale = rim_taper * apron_ease

    face_x = -1.0 if lx > 0 else 1.0
    face_z = -1.0 if lz > 0 else 1.0

    nb.building_count += 1
    nb.begin_group(8, bname, (lx, 0.0, lz))

    if arch == "bazaar":
        mat_base = rng.choice(("bazaar_sand", "bazaar_terra", "bazaar_ochre"))
        mat_upper = rng.choice(("hab_warm", "bazaar_sand", "bazaar_terra"))
        h1 = rng.uniform(5.4, 9.0)
        nb.box(16, w, h1, d, (0.0, h1 * 0.5, 0.0), mat_base)
        nb.box(16, w + 0.70, 0.32, d + 0.70, (0.0, min(3.7, h1 * 0.62), 0.0), "brass_trim")
        top_h = h1
        if rng.random() < 0.80:
            w2, d2 = w * rng.uniform(0.68, 0.86), d * rng.uniform(0.68, 0.86)
            h2 = rng.uniform(4.2, 8.8) * h_scale
            ox = rng.uniform(-0.08, 0.08) * w
            oz = rng.uniform(-0.08, 0.08) * d
            nb.box(16, w2, h2, d2, (ox, h1 + h2 * 0.5, oz), mat_upper)
            top_h += h2
            if rng.random() < 0.54:
                dr = min(w2, d2) * 0.38
                nb.sphere(16, dr, dr * 0.72, dr, 7, 12, (ox, top_h + dr * 0.26, oz), "copper_dome")
                nb.cyl(16, 0.07, 1.5, 6, (ox, top_h + dr * 0.95, oz), "brass_trim")
            else:
                nb.box(16, w2 * 0.75, 1.85, 0.32, (ox, top_h + 0.92, oz + face_z * d2 * 0.46), "neon_sign")
        if abs(lx) < 16.0:
            nb.box(16, 0.95, 2.6, 0.22, (face_x * (w * 0.5 + 0.52), 4.6, 0.0), "neon_sign")
        elif abs(lz) < 16.0:
            nb.box(16, 0.22, 2.6, 0.95, (0.0, 4.6, face_z * (d * 0.5 + 0.52)), "neon_sign")

    elif arch == "guild":
        mat_tower = rng.choice(("guild_bronze", "guild_slate", "guild_pearl"))
        podium_h = rng.uniform(5.8, 8.8)
        nb.box(16, w, podium_h, d, (0.0, podium_h * 0.5, 0.0), "guild_bronze")
        nb.box(16, w + 0.5, 0.40, d + 0.5, (0.0, podium_h, 0.0), "brass_trim")
        w2, d2 = w * rng.uniform(0.72, 0.88), d * rng.uniform(0.72, 0.88)
        shaft_h = rng.uniform(17.0, 36.0) * h_scale
        nb.box(16, w2, shaft_h, d2, (0.0, podium_h + shaft_h * 0.5, 0.0), mat_tower)
        top_h = podium_h + shaft_h
        w3, d3 = w2 * 0.66, d2 * 0.66
        crown_h = rng.uniform(4.8, 10.0) * h_scale
        nb.box(16, w3, crown_h, d3, (0.0, top_h + crown_h * 0.5, 0.0), mat_tower)
        top_h += crown_h
        if rng.random() < 0.68:
            spire_h = rng.uniform(5.0, 9.5)
            nb.cyl(16, 0.18, spire_h, 8, (0.0, top_h + spire_h * 0.5, 0.0), "brass_trim", r_top=0.04)
            nb.sphere(16, 0.26, 0.26, 0.26, 5, 8, (0.0, top_h + spire_h + 0.16, 0.0), "beacon_cyan")
        else:
            nb.box(16, w3 + 0.55, 0.45, d3 + 0.55, (0.0, top_h + 0.22, 0.0), "strip_warm")
        if abs(lx) < 16.0 and rng.random() < 0.65:
            nb.box(16, 0.85, 3.4, 0.24, (face_x * (w * 0.5 + 0.48), 5.4, 0.0), "neon_sign")

    elif arch == "industrial":
        kind = rng.random()
        if kind < 0.36 and min(w, d) >= 6.0:
            base_h = 2.5
            nb.box(16, w, base_h, d, (0.0, base_h * 0.5, 0.0), "ind_steel")
            tr = min(w, d) * 0.42
            nb.sphere(16, tr, tr, tr, 9, 14, (0.0, base_h + tr * 0.92, 0.0), "tank_alloy")
            nb.torus(16, tr * 1.04, 0.22, 16, 6, (0.0, base_h + tr * 0.92, 0.0), "hazard_mat", rot=(90.0, 0.0, 0.0))
            top_h = base_h + tr * 1.85
        else:
            mat_ind = rng.choice(("ind_steel", "ind_rust", "warehouse_bay"))
            h1 = rng.uniform(7.5, 16.0) * h_scale
            nb.box(16, w, h1, d, (0.0, h1 * 0.5, 0.0), mat_ind)
            top_h = h1
            if rng.random() < 0.60:
                col_h = rng.uniform(5.5, 12.5) * h_scale
                sx = w * 0.26
                sz = d * 0.24
                nb.cyl(16, 0.65, col_h, 10, (sx, top_h + col_h * 0.5, sz), "copper_dome")
                nb.cyl(16, 0.52, col_h * 0.82, 10, (-sx, top_h + col_h * 0.41, sz), "tank_alloy")
                nb.sphere(16, 0.26, 0.26, 0.26, 5, 8, (sx, top_h + col_h + 0.2, sz), "beacon_amber")
            else:
                nb.wedge(16, w * 0.86, 2.4, d * 0.46, (0.0, top_h + 1.2, -d * 0.22), "ind_steel")
                nb.wedge(16, w * 0.86, 2.4, d * 0.46, (0.0, top_h + 1.2, d * 0.22), "ind_steel")
                top_h += 2.4

    elif arch == "citadel":
        mat_c = rng.choice(("guild_pearl", "guild_slate", "hab_cool"))
        h1 = rng.uniform(11.0, 21.0) * h_scale
        nb.box(16, w, h1, d, (0.0, h1 * 0.5, 0.0), mat_c)
        w2, d2 = w * 0.74, d * 0.74
        h2 = rng.uniform(8.5, 18.5) * h_scale
        nb.box(16, w2, h2, d2, (0.0, h1 + h2 * 0.5, 0.0), "guild_pearl")
        top_h = h1 + h2
        dr = min(w2, d2) * 0.44
        nb.sphere(16, dr, dr * 0.80, dr, 8, 12, (0.0, top_h + dr * 0.35, 0.0), "bio_dome")

    else:
        mat_h = rng.choice(("hab_warm", "hab_cool", "hab_terra"))
        h1 = rng.uniform(8.8, 17.0) * h_scale
        nb.box(16, w, h1, d, (0.0, h1 * 0.5, 0.0), mat_h)
        w2, d2 = w * rng.uniform(0.66, 0.84), d * rng.uniform(0.66, 0.84)
        h2 = rng.uniform(6.2, 13.5) * h_scale
        ox = rng.choice((-1.0, 1.0)) * (w - w2) * 0.35
        oz = rng.choice((-1.0, 1.0)) * (d - d2) * 0.35
        nb.box(16, w2, h2, d2, (ox, h1 + h2 * 0.5, oz), mat_h)
        top_h = h1 + h2
        if rng.random() < 0.50:
            dr = min(w2, d2) * 0.42
            nb.sphere(16, dr, dr * 0.68, dr, 7, 12, (ox, top_h + dr * 0.25, oz), "bio_dome")
        else:
            nb.box(16, w2 * 0.42, 2.5, d2 * 0.42, (ox, top_h + 1.25, oz), "ind_steel")
            nb.box(16, (w - w2) * 0.75, 0.55, d * 0.62, (-ox * 1.1, h1 + 0.28, 0.0), "greenery")
        if abs(lx) < 16.0 and rng.random() < 0.45:
            nb.box(16, 0.80, 2.2, 0.20, (face_x * (w * 0.5 + 0.44), 4.2, 0.0), "neon_sign")

    nb.end_group(8)
    return top_h


def emit_mooring_berth(nb: NodeBuilder, bname: str, lx: float, lz: float, wx: float, wz: float) -> None:
    nb.building_count += 1
    yaw = math.degrees(math.atan2(wx, wz))
    nb.begin_group(8, bname, (lx, 0.0, lz), rot_y=yaw)
    nb.box(16, 9.2, 5.4, 7.6, (0.0, 2.7, -2.0), "warehouse_bay")
    nb.box(16, 9.8, 0.45, 8.2, (0.0, 5.55, -2.0), "hazard_mat")
    nb.box(16, 2.8, 1.2, 11.0, (0.0, 2.2, 6.5), "dark_hull")
    nb.torus(16, 2.4, 0.28, 14, 6, (0.0, 2.6, 11.5), "brass_trim")
    nb.cyl(16, 0.18, 8.5, 8, (3.4, 6.8, -2.0), "ind_steel", r_top=0.06)
    nb.sphere(16, 0.32, 0.32, 0.32, 5, 8, (3.4, 11.2, -2.0), "beacon_amber")
    nb.end_group(8)


def emit_market_stall(nb: NodeBuilder, sname: str, lx: float, lz: float, rot_y: float, canopy_mat: str) -> None:
    nb.building_count += 1
    nb.begin_group(8, sname, (lx, 0.0, lz), rot_y=rot_y)
    nb.box(16, 3.4, 0.95, 1.3, (0.0, 0.48, 0.0), "bazaar_sand")
    nb.box(16, 3.8, 0.16, 2.4, (0.0, 2.55, 0.15), canopy_mat, rot=(6.0, 0.0, 0.0))
    nb.cyl(16, 0.05, 2.55, 6, (-1.65, 1.28, -0.55), "brass_trim")
    nb.cyl(16, 0.05, 2.55, 6, (1.65, 1.28, -0.55), "brass_trim")
    nb.cyl(16, 0.26, 0.65, 8, (-0.95, 1.28, 0.0), "copper_dome")
    nb.bevel_box(16, 0.75, 0.48, 0.55, 0.03, (0.85, 1.20, 0.0), "guild_slate")
    nb.end_group(8)


def emit_street_signs(nb: NodeBuilder, tx: int, tz: int) -> None:
    """Street-name blades, traffic signs and wayfinding boards at every cross street."""
    wx0 = tx * TILE_SIZE
    wz0 = tz * TILE_SIZE
    intersections = (
        (-21.9, 0.0),
        (21.9, 0.0),
        (-21.9, -21.9),
        (21.9, -21.9),
        (-21.9, 21.9),
        (21.9, 21.9),
    )

    for idx, (cx, cz) in enumerate(intersections):
        # Stand the post on the near corner of the junction, 0.45 m inside the
        # curb so neither blade nor wayfinding board clips a building facade.
        px = cx - math.copysign(1.55, cx)
        pz = (cz - math.copysign(1.55, cz)) if abs(cz) > 1.0 else 6.45
        wx = wx0 + cx
        wz = wz0 + cz

        ns_key = wx0 + (20.0 if cx > 0.0 else -20.0)
        ew_key = wz0 + (0.0 if abs(cz) < 1.0 else (20.0 if cz > 0.0 else -20.0))
        ns_name = street_name_ns(ns_key).upper()
        ew_name = street_name_ew(ew_key).upper()

        # The wayfinding panel looks back toward the middle of the junction.
        yaw = math.degrees(math.atan2(cx - px, cz - pz))
        traffic = TRAFFIC_SIGN_TEXT[(tx * 7 + tz * 11 + idx * 5) % len(TRAFFIC_SIGN_TEXT)]
        traffic_font = min(1.2, 12.5 / max(len(traffic), 1))
        dests = wayfinding_lines(wx, wz)

        nb.begin_group(8, f"street_sign_{tx}_{tz}_{idx}", (px, 0.0, pz))
        # Post, foot and beacon finial.
        nb.cyl(16, 0.34, 0.16, 12, (0.0, 0.08, 0.0), "hazard_mat")
        nb.cyl(16, 0.10, 4.40, 8, (0.0, 2.20, 0.0), "dark_hull")
        nb.sphere(16, 0.16, 0.16, 0.16, 5, 8, (0.0, 4.48, 0.0), "beacon_cyan")

        # East-west street blade (readable from north and south).
        nb.bevel_box(16, 2.70, 0.40, 0.09, 0.015, (0.0, 3.62, 0.0), "brass_trim")
        nb.screen_node(
            16, (0.0, 3.62, 0.055), (0.0, 0.0, 0.0), (2.54, 0.32),
            "paper", f"← {ew_name} →", [], mode="label",
        )
        nb.screen_node(
            16, (0.0, 3.62, -0.055), (0.0, 180.0, 0.0), (2.54, 0.32),
            "paper", f"← {ew_name} →", [], mode="label",
        )

        # North-south street blade, rotated to run along Z (readable from east/west).
        nb.begin_group(16, f"street_blade_{tx}_{tz}_{idx}_ns", rot_y=90.0)
        nb.bevel_box(16, 2.70, 0.40, 0.09, 0.015, (0.0, 3.20, 0.0), "brass_trim")
        nb.screen_node(
            16, (0.0, 3.20, 0.055), (0.0, 0.0, 0.0), (2.54, 0.32),
            "paper", f"← {ns_name} →", [], mode="label",
        )
        nb.screen_node(
            16, (0.0, 3.20, -0.055), (0.0, 180.0, 0.0), (2.54, 0.32),
            "paper", f"← {ns_name} →", [], mode="label",
        )
        nb.end_group(16)

        # City wayfinding board: four nearest destinations with compass bearings.
        nb.begin_group(16, f"wayfinding_{tx}_{tz}_{idx}", rot_y=yaw)
        nb.bevel_box(16, 2.74, 1.22, 0.10, 0.02, (0.0, 2.55, 0.0), "brass_trim")
        nb.screen_node(
            16, (0.0, 2.55, 0.065), (0.0, 0.0, 0.0), (2.58, 1.06),
            "cyan", "QTP WAYFINDING  •  N ↑  E →  S ↓  W ←", dests,
        )
        nb.screen_node(
            16, (0.0, 2.55, -0.065), (0.0, 180.0, 0.0), (2.58, 1.06),
            "cyan", "QTP WAYFINDING  •  N ↑  E →  S ↓  W ←", dests,
        )
        nb.end_group(16)

        # Regulatory / traffic sign on the same post.
        nb.begin_group(16, f"traffic_sign_{tx}_{tz}_{idx}", rot_y=yaw)
        nb.bevel_box(16, 1.46, 0.56, 0.09, 0.015, (0.0, 1.55, 0.0), "hazard_mat")
        nb.screen_node(
            16, (0.0, 1.55, 0.055), (0.0, 0.0, 0.0), (1.34, 0.44),
            "paper", traffic, [], mode="label", font_scale=traffic_font,
        )
        nb.screen_node(
            16, (0.0, 1.55, -0.055), (0.0, 180.0, 0.0), (1.34, 0.44),
            "paper", traffic, [], mode="label", font_scale=traffic_font,
        )
        nb.end_group(16)
        nb.end_group(8)


def generate_tile(tx: int, tz: int) -> tuple[str, int, int, int]:
    rng = det_rng(tx, tz)
    wx0 = tx * TILE_SIZE
    wz0 = tz * TILE_SIZE
    title_sub, desc, screen_theme, totem_lines, top_code = primary_district_info(tx, tz)
    nb = NodeBuilder()
    tile_enterables: list[tuple[EnterableSpec, float, float, float, tuple[float, float, float, float]]] = []

    # Spaceport Megawarehouse & Cantilevered Edge Docks (`tx >= 4`):
    # `quincy_spaceport_macro.dfs` supplies the 96m warehouse, 16 Dreadnaughts, conveyors & robotic arms;
    # these tiles contribute lightweight bay-side gantry details without blocking slipways or open orbital void!
    if tx >= 4:
        nb.begin_group(8, "spaceport_sector_details")
        if tx < 8:
            # Overhead gantry crane bridge & service floodlights inside the warehouse bay
            nb.box(16, 1.4, 1.8, 76.0, (-12.0, 39.5, 0.0), "hazard_mat")
            nb.box(16, 1.4, 1.8, 76.0, (12.0, 86.5, 0.0), "hazard_mat")
            nb.bevel_box(16, 4.2, 2.2, 2.8, 0.06, (-18.0, 3.1, 0.0), "ind_steel")
            nb.cyl(16, 0.85, 4.2, 10, (-18.0, 4.1, 3.2), "copper_dome")
            nb.cyl(16, 0.85, 4.2, 10, (-18.0, 4.1, -3.2), "tank_alloy")
            nb.sphere(16, 0.35, 0.35, 0.35, 5, 8, (-18.0, 6.5, 0.0), "beacon_amber")
            nb.building_count += 2
        else:
            # `tx == 8` (`wx0 = +640`): Open orbital void beneath the cantilevered launch docks — NO solid street slab!
            nb.cyl(16, 0.35, 12.0, 8, (28.0, 8.0, 0.0), "ind_steel")
            nb.sphere(16, 0.65, 0.65, 0.65, 6, 8, (28.0, 14.5, 0.0), "beacon_cyan")
            nb.building_count += 1
        nb.end_group(8)

        dfs_sp = f"""// Quincy's Trading Post Spaceport Sector Tile ({tx},{tz}) — lightweight shipyard & dock bay detail.
.{{
    .space = 1,
    .name = "Quincy {tx},{tz} // {title_sub}",
    .description = "{desc}",
    .time = .{{ .duration = 32.0, .loop = true }},
    .camera = .{{
        .mode = .walk,
        .seat_eye = .{{ 0.0, 17.58, 0.0 }},
        .yaw = -90.0,
        .pitch = -4.0,
        .fov = 60.0,
        .far = 1200.0,
        .walk_speed = 3.6,
        .bounds = .{{ -40.0, 40.0, -8.5, 8.5 }},
    }},
    .walkable = .{{
        .{{ -40.0, 40.0, -8.5, 8.5, 16.0 }},
    }},
    .vars = .{{
        .pulse = "0.5 + 0.5 * sin(t * tau / 4.0)",
    }},
    .lights = .{{
        .{{ .name = "bay_fill", .pos = .{{ 0.0, 26.0, 0.0 }}, .color = .{{ 1.0, 0.76, 0.44 }}, .intensity = 2.2, .radius = 68.0 }},
    }},
    .materials = .{{
        .ind_steel = .{{ .albedo = .{{ 0.42, 0.45, 0.49 }}, .roughness = 0.44, .metallic = 0.65, .pattern = .facade_industrial, .pattern_scale = 0.26, .pattern_strength = 0.92 }},
        .copper_dome = .{{ .albedo = .{{ 0.74, 0.46, 0.30 }}, .roughness = 0.30, .metallic = 0.78 }},
        .tank_alloy = .{{ .albedo = .{{ 0.62, 0.65, 0.70 }}, .roughness = 0.26, .metallic = 0.80 }},
        .hazard_mat = .{{ .albedo = .{{ 0.88, 0.64, 0.14 }}, .roughness = 0.46, .pattern = .hazard, .pattern_scale = 1.8, .pattern_strength = 0.45 }},
        .beacon_cyan = .{{ .albedo = .{{ 0.35, 0.92, 1.0 }}, .roughness = 0.18, .emission = .{{ 0.6, 2.1, 2.6 }} }},
        .beacon_amber = .{{ .albedo = .{{ 1.0, 0.72, 0.28 }}, .roughness = 0.20, .emission = .{{ 2.4, 1.4, 0.4 }} }},
    }},
    .nodes = .{{
{chr(10).join(nb.lines)}
    }},
}}
"""
        return dfs_sp, nb.building_count, nb.node_count, 0

    # 1. Foundation, Arterial Avenues, Plaza Roundabout & Wayfinding Totem
    nb.begin_group(8, "tile_deck_and_streets")
    cut = SUBWAY_DECK_CUTOUTS.get((tx, tz))
    if cut is None:
        nb.box(16, 80.0, 0.40, 80.0, (0.0, -0.20, 0.0), "plaza_deck")
    else:
        cx0, cx1, cz0, cz1 = cut
        # Frame the 80x80m deck slab cleanly around the Subway Stairwell opening!
        if cx0 > -40.0:
            w_l = cx0 - (-40.0)
            nb.box(16, w_l, 0.40, 80.0, (-40.0 + 0.5 * w_l, -0.20, 0.0), "plaza_deck")
        if cx1 < 40.0:
            w_r = 40.0 - cx1
            nb.box(16, w_r, 0.40, 80.0, (cx1 + 0.5 * w_r, -0.20, 0.0), "plaza_deck")
        w_m = cx1 - cx0
        if cz0 > -40.0:
            d_n = cz0 - (-40.0)
            nb.box(16, w_m, 0.40, d_n, (0.5 * (cx0 + cx1), -0.20, -40.0 + 0.5 * d_n), "plaza_deck")
        if cz1 < 40.0:
            d_s = 40.0 - cz1
            nb.box(16, w_m, 0.40, d_s, (0.5 * (cx0 + cx1), -0.20, cz1 + 0.5 * d_s), "plaza_deck")
    nb.box(16, 79.6, 1.40, 1.20, (0.0, -1.05, 39.2), "dark_hull")
    nb.box(16, 79.6, 1.40, 1.20, (0.0, -1.05, -39.2), "dark_hull")
    nb.box(16, 1.20, 1.40, 79.6, (39.2, -1.05, 0.0), "dark_hull")
    nb.box(16, 1.20, 1.40, 79.6, (-39.2, -1.05, 0.0), "dark_hull")

    if not (tx == 0 and tz == 0):
        nb.box(16, 9.8, 0.05, 80.0, (0.0, 0.025, 0.0), "avenue_stone")
        nb.box(16, 80.0, 0.05, 9.8, (0.0, 0.03, 0.0), "avenue_stone")
        nb.box(16, 3.8, 0.04, 76.0, (-21.9, 0.02, 0.0), "avenue_stone")
        nb.box(16, 3.8, 0.04, 76.0, (21.9, 0.02, 0.0), "avenue_stone")
        nb.box(16, 76.0, 0.04, 3.8, (0.0, 0.02, -21.9), "avenue_stone")
        nb.box(16, 76.0, 0.04, 3.8, (0.0, 0.02, 21.9), "avenue_stone")

        nb.cyl(16, 3.4, 0.32, 16, (0.0, 0.16, 0.0), "brass_trim")
        if top_code in ("hab", "bazaar"):
            nb.cyl(16, 2.9, 0.46, 16, (0.0, 0.25, 0.0), "greenery")
            nb.sphere(16, 1.35, 1.85, 1.35, 7, 10, (0.0, 1.55, 0.0), "greenery")
            nb.cyl(16, 0.22, 1.1, 8, (0.0, 0.65, 0.0), "bazaar_terra")
        elif top_code in ("guild", "citadel"):
            nb.cyl(16, 0.45, 4.2, 10, (0.0, 2.1, 0.0), "guild_bronze", r_top=0.18)
            nb.torus(16, 1.45, 0.10, 18, 6, (0.0, 4.4, 0.0), "brass_trim", rot=(35.0, 25.0, 0.0))
            nb.torus(16, 1.10, 0.08, 16, 6, (0.0, 4.4, 0.0), "beacon_cyan", rot=(-40.0, 65.0, 0.0))
        else:
            nb.cyl(16, 1.65, 2.8, 12, (0.0, 1.5, 0.0), "copper_dome")
            nb.torus(16, 1.85, 0.16, 14, 6, (0.0, 2.1, 0.0), "hazard_mat", rot=(90.0, 0.0, 0.0))

        nb.bevel_box(16, 1.25, 2.35, 0.28, 0.03, (5.6, 1.18, -5.6), "dark_hull", rot=(0.0, -35.0, 0.0))
        nb.screen_node(
            16,
            (5.50, 1.38, -5.46),
            (0.0, -35.0, 0.0),
            (1.06, 0.72),
            screen_theme,
            "QUINCY FREEPORT // DIRECTORY",
            totem_lines,
        )
    else:
        nb.box(16, 10.5, 0.05, 14.0, (0.0, 0.025, -33.0), "avenue_stone")
        nb.box(16, 10.5, 0.05, 14.0, (0.0, 0.025, 33.0), "avenue_stone")
        nb.box(16, 14.0, 0.05, 10.5, (-33.0, 0.025, 0.0), "avenue_stone")
        nb.box(16, 14.0, 0.05, 10.5, (33.0, 0.025, 0.0), "avenue_stone")
        nb.bevel_box(16, 1.45, 2.45, 0.30, 0.03, (5.8, 1.22, -25.5), "dark_hull", rot=(0.0, -20.0, 0.0))
        nb.screen_node(
            16,
            (5.74, 1.42, -25.33),
            (0.0, -20.0, 0.0),
            (1.22, 0.82),
            "cyan",
            "QUINCY'S TRADING POST // MAP",
            totem_lines,
        )

    lamp_offsets = (-32.0, -14.0, 14.0, 32.0) if not (tx == 0 and tz == 0) else (-34.0, 34.0)
    for lo in lamp_offsets:
        for side in (-5.3, 5.3):
            nb.cyl(16, 0.09, 4.3, 6, (side, 2.15, lo), "dark_hull")
            nb.box(16, 0.58, 0.16, 0.28, (side - (0.22 if side > 0 else -0.22), 4.32, lo), "strip_warm")
    nb.end_group(8)

    # 2. Building Quadrants (aligned with street bounds [-7.35..7.35] and cross-alley bounds [19.9..23.9])
    quad_signs = ((-1, -1), (1, -1), (-1, 1), (1, 1))
    b_idx = 0
    bands = [(7.8, 19.4), (24.4, 36.0)]

    for qx, qz in quad_signs:
        for ix, (xb0, xb1) in enumerate(bands):
            for iz, (zb0, zb1) in enumerate(bands):
                cx = qx * 0.5 * (xb0 + xb1)
                cz = qz * 0.5 * (zb0 + zb1)
                wx = wx0 + cx
                wz = wz0 + cz

                if tx == 0 and tz == 0 and math.hypot(cx, cz) < 30.8:
                    continue

                if (tx, tz, qx, qz, ix, iz) in SUBWAY_RESERVED_LOTS:
                    continue

                # Check if this exact lot is one of the 32 curated enterable buildings!
                ent_spec = ENTERABLE_BY_LOT.get((tx, tz, qx, qz, ix, iz))
                if ent_spec is not None:
                    door_x, door_z, door_yaw, approach = lot_door_pose(ent_spec)
                    emit_enterable_building(nb, ent_spec, door_x, door_z, door_yaw, wx, wz, rng)
                    tile_enterables.append((ent_spec, door_x, door_z, door_yaw, approach))
                    continue

                du = coupled_dome_u(wx, wz)
                if abs(du - 0.96) < 0.035 and tx < 3:
                    continue

                if du > 1.02 and tx < 3:
                    b_idx += 1
                    emit_mooring_berth(nb, f"berth_{b_idx}", cx, cz, wx, wz)
                    continue

                avail_w = xb1 - xb0
                avail_d = zb1 - zb0
                w_dist = district_weights(wx, wz)
                split_prob = 0.72 if (w_dist["bazaar"] > 0.26 or w_dist["hab"] > 0.26) else 0.52

                if rng.random() < split_prob:
                    if rng.random() < 0.5:
                        sub_w = (avail_w - 1.2) * 0.5
                        for sgn in (-1.0, 1.0):
                            bx = cx + sgn * (sub_w * 0.5 + 0.6)
                            bw = sub_w * rng.uniform(0.90, 0.98)
                            bd = avail_d * rng.uniform(0.86, 0.96)
                            b_idx += 1
                            emit_building(nb, f"bldg_{b_idx}", bx, cz, bw, bd, wx0 + bx, wz, rng)
                    else:
                        sub_d = (avail_d - 1.2) * 0.5
                        for sgn in (-1.0, 1.0):
                            bz = cz + sgn * (sub_d * 0.5 + 0.6)
                            bw = avail_w * rng.uniform(0.86, 0.96)
                            bd = sub_d * rng.uniform(0.90, 0.98)
                            b_idx += 1
                            emit_building(nb, f"bldg_{b_idx}", cx, bz, bw, bd, wx, wz0 + bz, rng)
                else:
                    bw = avail_w * rng.uniform(0.88, 0.98)
                    bd = avail_d * rng.uniform(0.88, 0.98)
                    b_idx += 1
                    emit_building(nb, f"bldg_{b_idx}", cx, cz, bw, bd, wx, wz, rng)

    # 3. Street-Level Stalls, Skybridges, Shade Canopies, Pipelines & Shield Bastions
    nb.begin_group(8, "district_infrastructure")
    w_center = district_weights(wx0, wz0)

    if (w_center["bazaar"] > 0.24 or w_center["hab"] > 0.28) and not (tx == 0 and tz == 0):
        stall_idx = 0
        for sz in (-28.5, 28.5):
            for sx, srot in ((-5.8, 90.0), (5.8, -90.0)):
                if math.hypot(wx0 + sx, wz0 + sz) < SHIELD_RING_R - 8.0:
                    stall_idx += 1
                    cmat = "awning_cloth" if stall_idx % 2 == 0 else "awning_teal"
                    emit_market_stall(nb, f"stall_{stall_idx}", sx, sz, srot, cmat)

    if (w_center["guild"] + w_center["citadel"] > 0.38) and not (tx == 0 and tz == 0):
        nb.box(16, 12.4, 0.45, 2.8, (0.0, 11.2, -13.5), "guild_bronze")
        nb.box(16, 12.2, 2.20, 2.5, (0.0, 12.5, -13.5), "bio_dome")
        nb.box(16, 12.4, 0.35, 2.8, (0.0, 13.75, -13.5), "brass_trim")
        if rng.random() < 0.72:
            nb.box(16, 2.8, 0.45, 12.4, (13.5, 14.2, 0.0), "guild_bronze")
            nb.box(16, 2.5, 2.20, 12.2, (13.5, 15.5, 0.0), "bio_dome")

    if w_center["bazaar"] > 0.26 and not (tx == 0 and tz == 0):
        for az in (-26.0, -14.0, 14.0, 26.0):
            nb.box(16, 10.6, 0.14, 3.2, (0.0, 6.6, az), "awning_cloth" if az > 0 else "awning_teal", rot=(0.0, 0.0, 3.0))
            nb.sphere(16, 0.22, 0.28, 0.22, 5, 8, (0.0, 6.15, az), "beacon_amber")

    if tz == 0 and tx in (0, 1, 2, 3):
        px_start = 18.0 if tx == 0 else -40.0
        px_end = 38.0 if tx == 3 else 40.0
        plen = px_end - px_start
        pmid = 0.5 * (px_start + px_end)
        nb.cyl(16, 0.28, plen, 10, (pmid, 5.8, 6.2), "copper_dome", rot=(0.0, 0.0, 90.0))
        nb.cyl(16, 0.22, plen, 10, (pmid, 6.45, 6.2), "tank_alloy", rot=(0.0, 0.0, 90.0))
        for gx in range(int(px_start) + 4, int(px_end), 14):
            nb.box(16, 0.45, 6.6, 0.45, (float(gx), 3.3, 6.2), "dark_hull")
            nb.box(16, 0.70, 0.35, 1.4, (float(gx), 6.1, 6.2), "hazard_mat")

    if w_center["industrial"] > 0.25 and not (tx == 0 and tz == 0):
        nb.box(16, 0.65, 9.5, 0.65, (-19.5, 4.75, 21.9), "hazard_mat")
        nb.box(16, 0.65, 9.5, 0.65, (-7.5, 4.75, 21.9), "hazard_mat")
        nb.box(16, 13.2, 0.75, 0.85, (-13.5, 9.35, 21.9), "hazard_mat")
        nb.bevel_box(16, 2.4, 2.4, 5.8, 0.05, (6.0, 1.2, -21.9), "bazaar_terra")
        nb.bevel_box(16, 2.4, 2.4, 5.8, 0.05, (6.0, 3.6, -21.9), "guild_slate")

    if tx == 0 and tz == 0:
        for _, gate_pos, gate_rot in (
            ("north", (0.0, 0.0, -29.0), 0.0),
            ("south", (0.0, 0.0, 29.0), 0.0),
            ("east", (29.0, 0.0, 0.0), 90.0),
            ("west", (-29.0, 0.0, 0.0), 90.0),
        ):
            gx, _, gz = gate_pos
            if abs(gate_rot) < 1.0:
                nb.box(16, 1.8, 8.6, 1.8, (gx - 5.8, 4.3, gz), "guild_bronze")
                nb.box(16, 1.8, 8.6, 1.8, (gx + 5.8, 4.3, gz), "guild_bronze")
                nb.box(16, 13.8, 1.6, 2.1, (gx, 9.2, gz), "brass_trim")
                nb.box(16, 9.6, 1.25, 0.35, (gx, 9.2, gz + (1.1 if gz < 0 else -1.1)), "neon_sign")
            else:
                nb.box(16, 1.8, 8.6, 1.8, (gx, 4.3, gz - 5.8), "guild_bronze")
                nb.box(16, 1.8, 8.6, 1.8, (gx, 4.3, gz + 5.8), "guild_bronze")
                nb.box(16, 2.1, 1.6, 13.8, (gx, 9.2, gz), "brass_trim")
                nb.box(16, 0.35, 1.25, 9.6, (gx + (1.1 if gx < 0 else -1.1), 9.2, gz), "neon_sign")

    if tx == MIN_TX or abs(tz) == MAX_TZ:
        if tz == MIN_TZ:
            nb.box(16, 79.0, 1.15, 0.55, (0.0, 0.58, -39.4), "brass_trim")
        if tz == MAX_TZ:
            nb.box(16, 79.0, 1.15, 0.55, (0.0, 0.58, 39.4), "brass_trim")
        if tx == MIN_TX:
            nb.box(16, 0.55, 1.15, 79.0, (-39.4, 0.58, 0.0), "brass_trim")

    nb.end_group(8)

    # 4. Street-name blades, traffic signs and wayfinding boards at every cross street.
    emit_street_signs(nb, tx, tz)

    # Build .vars, .addons, and .controls sections for any enterable buildings on this tile!
    extra_vars: list[str] = []
    addon_lines: list[str] = []
    ctrl_lines: list[str] = []

    for spec, dx, dz, dyaw, app in tile_enterables:
        s_id = f"qtp_{spec.slug}"
        extra_vars.append(f"        .{s_id}_doors = 0.0,")
        extra_vars.append(f"        .{s_id}_closed = 0.0,")
        addon_lines.append(
            f"""        .{{
            .name = "{s_id}",
            .label = "{spec.title.upper()}",
            .scene = "quincy_int_{spec.slug}.dfs",
            .pos = {fmt_v3(dx, 0.0, dz)},
            .rot = .{{ 0.0, {fmt_f(dyaw)}, 0.0 }},
            .min_load = 0.22,
            .closed_var = .{s_id}_closed,
            .approach = .{{ {fmt_f(app[0])}, {fmt_f(app[1])}, {fmt_f(app[2])}, {fmt_f(app[3])} }},
        }},"""
        )
        # Exterior door call pad in tile space: local (1.22, 1.28, 0.18) and normal (0, 0, 1)
        ox, oz = rotate_y_pt(1.22, 0.18, dyaw)
        nx, nz = rotate_y_pt(0.0, 1.0, dyaw)
        ctrl_lines.append(
            f"""        .{{
            .name = "enter_{s_id}",
            .addon = .{s_id},
            .label = "{spec.title}",
            .prompt = "Open Door",
            .done_label = "{spec.title} • OPEN",
            .done_prompt = "Step Inside",
            .done_badge = "OPEN",
            .instructions = "{spec.description}",
            .pos = {fmt_v3(dx + ox, 1.28, dz + oz)},
            .normal = {fmt_v3(nx, 0.0, nz)},
            .max_distance = 8.0,
        }},"""
        )

    addons_block = ""
    if addon_lines:
        addons_block = "    .addons = .{\n" + "\n".join(addon_lines) + "\n    },\n"
    controls_block = ""
    if ctrl_lines:
        controls_block = "    .controls = .{\n" + "\n".join(ctrl_lines) + "\n    },\n"
    vars_extra = ("\n" + "\n".join(extra_vars)) if extra_vars else ""
    street_walkable_extra: list[str] = []
    if (tx, tz) == (0, -2):
        # North Citadel subway ramp exits onto this sidewalk strip (the street slab is here).
        street_walkable_extra.append(".{ -15.4, -11.0, -40.0, -19.2 }")
    elif (tx, tz) == (0, 2):
        # South Grand Souk subway ramp exits onto this sidewalk strip (the street slab is here).
        street_walkable_extra.append(".{ -15.4, -11.0, 19.2, 40.0 }")
    street_walkable_block = "\n".join(f"        {rect}," for rect in street_walkable_extra)

    if w_center["bazaar"] >= max(w_center["guild"], w_center["industrial"]):
        light_col = "{ 1.00, 0.78, 0.46 }"
    elif w_center["guild"] >= w_center["industrial"]:
        light_col = "{ 0.62, 0.88, 1.00 }"
    else:
        light_col = "{ 1.00, 0.68, 0.36 }"

    dfs = f"""// Quincy's Trading Post city tile ({tx},{tz}) — programmatically generated urban fabric.
.{{
    .space = 1,
    .name = "Quincy {tx},{tz} // {title_sub}",
    .description = "{desc}",
    .time = .{{ .duration = 32.0, .loop = true }},
    .camera = .{{
        .mode = .walk,
        .seat_eye = .{{ 0.0, 1.58, 0.0 }},
        .yaw = 0.0,
        .pitch = -4.0,
        .fov = 60.0,
        .far = 520.0,
        .walk_speed = 3.2,
        .bounds = .{{ -7.35, 7.35, -40.0, 40.0 }},
    }},
    .walkable = .{{
        .{{ -40.0, 40.0, -7.35, 7.35 }},
        .{{ -23.9, -19.9, -40.0, 40.0 }},
        .{{ 19.9, 23.9, -40.0, 40.0 }},
        .{{ -40.0, 40.0, -23.9, -19.9 }},
        .{{ -40.0, 40.0, 19.9, 23.9 }},
{street_walkable_block}
    }},
{addons_block}{controls_block}    .vars = .{{
        .pulse = "0.5 + 0.5 * sin(t * tau / 4.0)",{vars_extra}
    }},
    .environment = .{{
        .sky_top = .{{ 0.02, 0.05, 0.10 }},
        .sky_horizon = .{{ 0.08, 0.14, 0.22 }},
        .sky_bottom = .{{ 0.04, 0.05, 0.07 }},
        .nebula_color = .{{ 0.12, 0.30, 0.42 }},
        .nebula_accent = .{{ 0.55, 0.25, 0.12 }},
        .planet_dir = .{{ 0.1, -0.65, -0.75 }},
        .planet_color = .{{ 0.86, 0.65, 0.42 }},
        .planet_radius = 0.28,
        .star_density = 1.2,
        .sun_dir = .{{ -0.4, 0.7, -0.5 }},
        .sun_intensity = 0.95,
        .ambient = 0.40,
        .fog_color = .{{ 0.06, 0.08, 0.12 }},
        .fog_density = 0.0028,
    }},
    .lights = .{{
        .{{ .name = "district_fill", .pos = .{{ 0.0, 14.0, 0.0 }}, .color = .{light_col}, .intensity = 2.2, .radius = 58.0 }},
    }},
    .materials = .{{
        .plaza_deck = .{{ .albedo = .{{ 0.34, 0.35, 0.38 }}, .roughness = 0.58, .metallic = 0.12, .pattern = .city_plaza, .pattern_scale = 0.28, .pattern_strength = 0.88 }},
        .avenue_stone = .{{ .albedo = .{{ 0.25, 0.27, 0.31 }}, .roughness = 0.48, .metallic = 0.18, .pattern = .city_plaza, .pattern_scale = 0.42, .pattern_strength = 0.92 }},
        .dark_hull = .{{ .albedo = .{{ 0.15, 0.17, 0.20 }}, .roughness = 0.42, .metallic = 0.72, .pattern = .hull_panel, .pattern_scale = 0.5, .pattern_strength = 0.35 }},
        .store_glass = .{{ .albedo = .{{ 0.36, 0.58, 0.68 }}, .roughness = 0.10, .transmission = 0.38, .ior = 1.48 }},
        .bazaar_sand = .{{ .albedo = .{{ 0.72, 0.60, 0.46 }}, .roughness = 0.62, .metallic = 0.05, .pattern = .facade_bazaar, .pattern_scale = 0.26, .pattern_strength = 0.92 }},
        .bazaar_terra = .{{ .albedo = .{{ 0.68, 0.44, 0.34 }}, .roughness = 0.58, .metallic = 0.06, .pattern = .facade_bazaar, .pattern_scale = 0.26, .pattern_strength = 0.92 }},
        .bazaar_ochre = .{{ .albedo = .{{ 0.74, 0.58, 0.36 }}, .roughness = 0.60, .metallic = 0.06, .pattern = .facade_bazaar, .pattern_scale = 0.25, .pattern_strength = 0.92 }},
        .hab_warm = .{{ .albedo = .{{ 0.64, 0.58, 0.52 }}, .roughness = 0.54, .metallic = 0.12, .pattern = .facade_hab, .pattern_scale = 0.28, .pattern_strength = 0.90 }},
        .hab_cool = .{{ .albedo = .{{ 0.50, 0.56, 0.64 }}, .roughness = 0.50, .metallic = 0.18, .pattern = .facade_hab, .pattern_scale = 0.28, .pattern_strength = 0.90 }},
        .hab_terra = .{{ .albedo = .{{ 0.62, 0.48, 0.42 }}, .roughness = 0.56, .metallic = 0.10, .pattern = .facade_hab, .pattern_scale = 0.28, .pattern_strength = 0.90 }},
        .guild_bronze = .{{ .albedo = .{{ 0.52, 0.44, 0.34 }}, .roughness = 0.32, .metallic = 0.62, .pattern = .facade_guild, .pattern_scale = 0.24, .pattern_strength = 0.92 }},
        .guild_slate = .{{ .albedo = .{{ 0.38, 0.45, 0.54 }}, .roughness = 0.28, .metallic = 0.58, .pattern = .facade_guild, .pattern_scale = 0.24, .pattern_strength = 0.92 }},
        .guild_pearl = .{{ .albedo = .{{ 0.66, 0.68, 0.72 }}, .roughness = 0.30, .metallic = 0.48, .pattern = .facade_guild, .pattern_scale = 0.24, .pattern_strength = 0.90 }},
        .ind_steel = .{{ .albedo = .{{ 0.42, 0.45, 0.49 }}, .roughness = 0.44, .metallic = 0.65, .pattern = .facade_industrial, .pattern_scale = 0.26, .pattern_strength = 0.92 }},
        .ind_rust = .{{ .albedo = .{{ 0.52, 0.38, 0.31 }}, .roughness = 0.52, .metallic = 0.52, .pattern = .facade_industrial, .pattern_scale = 0.26, .pattern_strength = 0.92 }},
        .warehouse_bay = .{{ .albedo = .{{ 0.48, 0.50, 0.54 }}, .roughness = 0.46, .metallic = 0.48, .pattern = .facade_warehouse, .pattern_scale = 0.22, .pattern_strength = 0.92 }},
        .neon_sign = .{{ .albedo = .{{ 0.24, 0.26, 0.32 }}, .roughness = 0.22, .metallic = 0.35, .pattern = .facade_neon, .pattern_scale = 0.42, .pattern_strength = 1.15 }},
        .bio_dome = .{{ .albedo = .{{ 0.42, 0.68, 0.64 }}, .roughness = 0.18, .metallic = 0.25, .pattern = .facade_dome, .pattern_scale = 0.35, .pattern_strength = 0.95 }},
        .brass_trim = .{{ .albedo = .{{ 0.82, 0.64, 0.32 }}, .roughness = 0.26, .metallic = 0.84 }},
        .copper_dome = .{{ .albedo = .{{ 0.74, 0.46, 0.30 }}, .roughness = 0.30, .metallic = 0.78, .pattern = .brushed_metal, .pattern_scale = 0.6, .pattern_strength = 0.28 }},
        .tank_alloy = .{{ .albedo = .{{ 0.62, 0.65, 0.70 }}, .roughness = 0.26, .metallic = 0.80, .pattern = .hull_panel, .pattern_scale = 0.45, .pattern_strength = 0.30 }},
        .awning_cloth = .{{ .albedo = .{{ 0.78, 0.46, 0.28 }}, .roughness = 0.74, .sheen = 0.35, .pattern = .rug, .pattern_scale = 0.7, .pattern_strength = 0.55 }},
        .awning_teal = .{{ .albedo = .{{ 0.24, 0.58, 0.62 }}, .roughness = 0.72, .sheen = 0.35, .pattern = .rug, .pattern_scale = 0.7, .pattern_strength = 0.55 }},
        .greenery = .{{ .albedo = .{{ 0.22, 0.52, 0.28 }}, .roughness = 0.72, .pattern = .foliage, .pattern_scale = 1.2, .pattern_strength = 0.45 }},
        .hazard_mat = .{{ .albedo = .{{ 0.88, 0.64, 0.14 }}, .roughness = 0.46, .pattern = .hazard, .pattern_scale = 1.8, .pattern_strength = 0.45 }},
        .strip_warm = .{{ .albedo = .{{ 1.0, 0.88, 0.68 }}, .roughness = 0.20, .emission = .{{ 2.2, 1.65, 0.95 }} }},
        .beacon_cyan = .{{ .albedo = .{{ 0.35, 0.92, 1.0 }}, .roughness = 0.18, .emission = .{{ 0.6, 2.1, 2.6 }} }},
        .beacon_amber = .{{ .albedo = .{{ 1.0, 0.72, 0.28 }}, .roughness = 0.20, .emission = .{{ 2.4, 1.4, 0.4 }} }},
        .shield_arc = .{{ .albedo = .{{ 0.35, 0.85, 1.0 }}, .roughness = 0.05, .emission = "[0.16, 0.58, 0.95] * (0.55 + 0.45 * pulse)", .transmission = 0.97, .ior = 1.05 }},
    }},
    .nodes = .{{
{chr(10).join(nb.lines)}
    }},
}}
"""
    return dfs, nb.building_count, nb.node_count, len(tile_enterables)


def main() -> None:
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    ws_dir = os.path.join(root, "workspaces")
    total_buildings = 0
    total_nodes = 0
    total_enterable = 0
    grid_nodes: dict[tuple[int, int], int] = {}

    for tz in range(MIN_TZ, MAX_TZ + 1):
        for tx in range(MIN_TX, MAX_TX + 1):
            dfs_src, b_cnt, n_cnt, ent_cnt = generate_tile(tx, tz)
            out_path = os.path.join(ws_dir, f"quincy-{tx}-{tz}.dfs")
            with open(out_path, "w", encoding="utf-8") as f:
                f.write(dfs_src)
            total_buildings += b_cnt
            total_nodes += n_cnt
            total_enterable += ent_cnt
            grid_nodes[(tx, tz)] = n_cnt
            ent_tag = f" ({ent_cnt} enterable)" if ent_cnt else ""
            print(f"  quincy-{tx}-{tz}.dfs : {b_cnt:2d} structures, {n_cnt:3d} nodes{ent_tag}")

    assert total_enterable == len(ENTERABLE_BUILDINGS), (
        f"Expected {len(ENTERABLE_BUILDINGS)} enterable buildings, placed {total_enterable}"
    )

    max_ring_nodes = 0
    for cz in range(MIN_TZ, MAX_TZ + 1):
        for cx in range(MIN_TX, MAX_TX + 1):
            s = sum(
                grid_nodes.get((cx + dx, cz + dz), 0)
                for dz in (-1, 0, 1)
                for dx in (-1, 0, 1)
            )
            max_ring_nodes = max(max_ring_nodes, s)

    print(f"\nGenerated {len(grid_nodes)} Quincy city tiles: {total_buildings} structures ({total_enterable} enterable with interiors), {total_nodes} nodes.")
    print(f"Worst-case 3x3 streamed neighborhood: {max_ring_nodes} nodes (MAX_NODES = 16384).")


if __name__ == "__main__":
    main()
