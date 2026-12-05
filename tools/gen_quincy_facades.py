#!/usr/bin/env python3
"""
Programmatic Building Facade & Urban Surface Texture Atlas Generator
for Quincy's Trading Post (512x512 RGBA8, 8x8 cells of 64x64 texels).

Outputs:
  - src/render/assets/quincy_facades.rgba   (raw RGBA8 embedded into Renderer)
  - tests/out/quincy_facade_atlas_preview.png (composite RGB preview for inspection)

Texel encoding:
  - Alpha < 128 (structural / non-emissive):
      RGB = albedo multiplier around 128 (128 => 1.0x material albedo, <128 darker AO/trim, >128 highlight/trim)
      A   = smoothness in 0..127 (0 = rough recessed groove, 125 = smooth reflective glass/brass)
  - Alpha >= 128 (emissive window / signage / beacon):
      RGB = self-illuminated color (interior room light, blinds silhouette, neon glyph, furnace slit)
      A   = 128..255 -> emissive intensity factor ((A - 128) / 127.0)
"""

from __future__ import annotations
import math
import os
import struct
import zlib

ATLAS_W = 512
ATLAS_H = 512
CELL = 64
GRID = 8


def clamp_byte(v: float) -> int:
    if v <= 0.0:
        return 0
    if v >= 255.0:
        return 255
    return int(v + 0.5)


def hash2(x: int, y: int, seed: int = 0) -> float:
    n = (x * 374761393 + y * 668265263 + seed * 1442695041) & 0xFFFFFFFF
    n = (n ^ (n >> 13)) * 1274126177 & 0xFFFFFFFF
    n = n ^ (n >> 16)
    return (n & 0xFFFFFF) / float(0x1000000)


def make_struct_px(r_mul: float, g_mul: float, b_mul: float, smooth: float) -> tuple[int, int, int, int]:
    """Structural pixel: r/g/b around 1.0 mapped to 128; alpha in 0..126."""
    a = max(0, min(126, int(smooth * 126.0 + 0.5)))
    return (
        clamp_byte(r_mul * 128.0),
        clamp_byte(g_mul * 128.0),
        clamp_byte(b_mul * 128.0),
        a,
    )


def make_emissive_px(r: float, g: float, b: float, strength: float) -> tuple[int, int, int, int]:
    """Emissive pixel: r/g/b in 0..1, strength in 0.02..1.0 mapped to alpha 129..255."""
    s = max(0.02, min(1.0, strength))
    a = max(129, min(255, int(128.0 + s * 127.0 + 0.5)))
    return (
        clamp_byte(r * 255.0),
        clamp_byte(g * 255.0),
        clamp_byte(b * 255.0),
        a,
    )


def set_cell_px(buf: bytearray, row: int, col: int, x: int, y: int, rgba: tuple[int, int, int, int]) -> None:
    gx = col * CELL + x
    gy = row * CELL + y
    idx = (gy * ATLAS_W + gx) * 4
    buf[idx] = rgba[0]
    buf[idx + 1] = rgba[1]
    buf[idx + 2] = rgba[2]
    buf[idx + 3] = rgba[3]


def gen_row0_bazaar(buf: bytearray, col: int) -> None:
    """Row 0: Trading Post Bazaar — striped awnings, arched alcoves, warm merchant vitrines, brass trim."""
    awning_palettes = [
        ((1.35, 0.72, 0.52), (1.28, 1.18, 0.96)),  # terracotta & cream
        ((0.62, 1.10, 1.18), (1.25, 1.16, 0.92)),  # teal & parchment
        ((1.32, 0.98, 0.48), (0.72, 0.58, 0.48)),  # saffron & umber
        ((1.18, 0.58, 0.62), (1.24, 1.15, 0.96)),  # crimson & linen
    ]
    aw_a, aw_b = awning_palettes[col % len(awning_palettes)]
    warm_tints = [
        (1.00, 0.78, 0.42),
        (1.00, 0.68, 0.34),
        (0.95, 0.86, 0.56),
        (0.45, 0.92, 0.88),
    ]
    win_col = warm_tints[(col * 3 + 1) % len(warm_tints)]
    shuttered = (col in (2, 6))

    for y in range(CELL):
        for x in range(CELL):
            n = (hash2(x, y, 100 + col) - 0.5) * 0.08
            # Base weathered sandstone/plaster wall with horizontal ashlar courses
            course = 1.0 if (y % 8 == 0) else 0.0
            mortar_v = 1.0 if ((x + (y // 8) * 16) % 32 == 0 and y > 10) else 0.0
            base = 0.98 + n - 0.14 * max(course, mortar_v)
            px = make_struct_px(base, base * 0.98, base * 0.94, 0.28)

            # Top carved cornice & brass frieze band (y = 0..6)
            if y < 5:
                dentil = 1.18 if ((x // 4) % 2 == 0 and y in (2, 3)) else 0.78
                px = make_struct_px(dentil * 1.10, dentil * 0.96, dentil * 0.74, 0.62)
            elif y in (5, 6):
                px = make_struct_px(0.55, 0.50, 0.44, 0.20)

            # Floor plinth at bottom (y = 58..63)
            if y >= 58:
                pl = 0.72 + n * 0.5 - (0.12 if y == 58 else 0.0)
                px = make_struct_px(pl, pl * 0.97, pl * 0.95, 0.35)

            # Striped merchant awning (y = 10..21, x = 5..58)
            if 10 <= y <= 21 and 5 <= x <= 58:
                stripe = ((x - 5) // 5) % 2
                c = aw_a if stripe == 0 else aw_b
                slope_shade = 1.08 - (y - 10) * 0.028
                scallop = (y == 21 and ((x - 5) % 5 in (0, 4)))
                if not scallop:
                    px = make_struct_px(c[0] * slope_shade, c[1] * slope_shade, c[2] * slope_shade, 0.22)
                else:
                    px = make_struct_px(0.45, 0.42, 0.38, 0.15)
            elif y == 22 and 6 <= x <= 57:
                # Cast shadow under awning
                px = make_struct_px(0.52, 0.48, 0.46, 0.20)

            # Arched shopfront / bazaar alcove (x = 9..54, y = 24..57)
            cx = (x - 31.5) / 21.5
            in_arch_rect = (10 <= x <= 53 and 26 <= y <= 57)
            if in_arch_rect:
                # Frame border
                if x in (10, 11, 52, 53) or y in (26, 27, 56, 57) or (col % 2 == 1 and x in (31, 32)):
                    px = make_struct_px(1.12, 0.92, 0.58, 0.78)  # brass mullion frame
                elif shuttered:
                    louver = 0.64 if (y % 3 == 0) else 0.88
                    px = make_struct_px(louver * 0.85, louver * 0.88, louver * 0.92, 0.48)
                else:
                    # Lit merchant display window with shelf silhouettes & hanging lantern
                    shelf = (y in (38, 47))
                    jar = (y in (35, 36, 37, 44, 45, 46) and ((x * 7 + col * 3) % 9 < 4))
                    edge_vignette = max(0.45, 1.0 - 0.32 * abs(cx) - 0.15 * abs((y - 41.0) / 16.0))
                    if shelf:
                        px = make_struct_px(0.32, 0.26, 0.22, 0.55)
                    elif jar:
                        px = make_emissive_px(win_col[0] * 0.55, win_col[1] * 0.48, win_col[2] * 0.42, 0.35 * edge_vignette)
                    else:
                        lantern_boost = 1.25 if (abs(x - 22) <= 2 and abs(y - 31) <= 2) or (abs(x - 42) <= 2 and abs(y - 31) <= 2) else 0.85
                        s = min(1.0, 0.68 * edge_vignette * lantern_boost)
                        px = make_emissive_px(win_col[0], win_col[1], win_col[2], s)

            # Small side wall lantern sconce on cols 0, 3, 5, 7
            if col in (0, 3, 5, 7) and 3 <= x <= 6 and 28 <= y <= 33:
                if x in (4, 5) and 29 <= y <= 32:
                    px = make_emissive_px(1.0, 0.76, 0.36, 0.92)
                else:
                    px = make_struct_px(0.42, 0.38, 0.34, 0.65)

            set_cell_px(buf, 0, col, x, y, px)


def gen_row1_hab(buf: bytearray, col: int) -> None:
    """Row 1: Terraced Hab-Stacks — modular concrete/alloy bays, recessed windows with blinds, AC louver pods, balconies."""
    room_tints = [
        (1.00, 0.80, 0.48),  # warm tungsten
        (0.88, 0.94, 1.00),  # cool daylight
        (1.00, 0.66, 0.36),  # amber lamp
        (0.46, 0.88, 0.96),  # desk terminal cyan
    ]
    left_tint = room_tints[col % 4]
    right_tint = room_tints[(col + 2) % 4]
    has_balcony = (col % 2 == 0)
    has_ac_pod = (col in (1, 3, 4, 6))

    for y in range(CELL):
        for x in range(CELL):
            n = (hash2(x, y, 200 + col) - 0.5) * 0.06
            # Precast panel seams
            seam = (x in (0, 63) or y in (0, 1, 62, 63) or x == 32)
            base = (0.72 if seam else 1.02) + n
            px = make_struct_px(base, base, base * 1.01, 0.22 if seam else 0.42)

            # Horizontal floor slab band (y = 0..4 and y = 58..63)
            if 2 <= y <= 5:
                px = make_struct_px(0.84 + n, 0.85 + n, 0.88 + n, 0.36)

            # Twin apartment windows (left x=6..26, right x=37..57, y=12..42)
            for wi, (wx0, wx1, wtint) in enumerate(((6, 26, left_tint), (37, 57, right_tint))):
                if wx0 <= x <= wx1 and 12 <= y <= 42:
                    if x in (wx0, wx0 + 1, wx1 - 1, wx1) or y in (12, 13, 41, 42) or y == 25:
                        # Anodized dark frame
                        px = make_struct_px(0.42, 0.44, 0.48, 0.72)
                    else:
                        # Venetian blinds / upper shade in some variants
                        blind_cut = 14 + ((col * 5 + wi * 7) % 10)
                        if y < blind_cut and (y % 2 == 0):
                            px = make_struct_px(0.62, 0.60, 0.56, 0.45)
                        else:
                            grad = 0.68 + 0.28 * ((y - 12) / 30.0)
                            px = make_emissive_px(wtint[0], wtint[1], wtint[2], min(0.95, grad))

            # AC / life-support louver box under one window
            if has_ac_pod and 8 <= x <= 22 and 45 <= y <= 56:
                if x in (8, 22) or y in (45, 56):
                    px = make_struct_px(0.66, 0.68, 0.72, 0.55)
                elif x <= 16:
                    # Circular fan grille hint
                    d = math.hypot(x - 12.0, y - 50.5)
                    fan = 0.36 if d < 4.2 and int(d) % 2 == 0 else 0.56
                    px = make_struct_px(fan, fan, fan * 1.04, 0.35)
                else:
                    slat = 0.42 if (y % 2 == 0) else 0.74
                    px = make_struct_px(slat, slat, slat, 0.40)

            # Recessed balcony railing across lower zone (y = 44..58)
            if has_balcony and 35 <= x <= 59 and 44 <= y <= 58:
                if y in (44, 45):
                    # Brass/steel top handrail
                    px = make_struct_px(1.18, 1.02, 0.72, 0.82)
                elif y == 58:
                    px = make_struct_px(0.58, 0.60, 0.64, 0.45)
                elif x % 4 == 0:
                    px = make_struct_px(0.76, 0.78, 0.82, 0.68)
                else:
                    px = make_struct_px(0.46, 0.48, 0.52, 0.25)

            set_cell_px(buf, 1, col, x, y, px)


def gen_row2_guild(buf: bytearray, col: int) -> None:
    """Row 2: Freehold Guild & Commerce Spires — sleek curtain-wall mullions, brass spandrels, tall executive glazing."""
    exec_tints = [
        (0.58, 0.90, 1.00),  # crisp corporate cyan
        (1.00, 0.86, 0.58),  # warm gold exchange floor
        (0.78, 0.92, 0.98),  # cool astrogation white-blue
        (0.42, 0.96, 0.78),  # clearinghouse jade-cyan
    ]
    gtint = exec_tints[col % 4]

    for y in range(CELL):
        for x in range(CELL):
            n = (hash2(x, y, 300 + col) - 0.5) * 0.04
            # Spandrel band at top/bottom (y = 0..11, y = 54..63)
            if y < 11 or y >= 54:
                # Brushed bronze/titanium spandrel with art-deco chevron/fluting
                flute = 1.12 if (x % 6 in (2, 3)) else 0.84
                if y in (0, 10, 54, 63):
                    px = make_struct_px(1.22, 1.02, 0.68, 0.88)  # polished brass trim bar
                else:
                    px = make_struct_px(flute * 0.92 + n, flute * 0.90 + n, flute * 0.86 + n, 0.68)
            else:
                # 4 tall curtain-wall panes separated by crisp vertical mullions
                mullion = (x in (0, 1, 15, 16, 31, 32, 47, 48, 62, 63))
                transom = (y in (32, 33))
                if mullion:
                    is_brass = (x in (0, 31, 32, 63))
                    if is_brass:
                        px = make_struct_px(1.20, 1.00, 0.66, 0.88)
                    else:
                        px = make_struct_px(0.52, 0.56, 0.62, 0.78)
                elif transom:
                    px = make_struct_px(0.58, 0.62, 0.68, 0.75)
                else:
                    pane_idx = x // 16
                    pane_on = ((col + pane_idx * 3) % 5 != 0)
                    if pane_on:
                        # Subtle ceiling light fixture streak near top of each floor section
                        local_y = (y - 11) if y < 32 else (y - 34)
                        ceil_boost = 1.25 if (2 <= local_y <= 5) else (0.72 + 0.01 * local_y)
                        px = make_emissive_px(gtint[0], gtint[1], gtint[2], min(0.98, 0.70 * ceil_boost))
                    else:
                        # Dark reflective architectural glass
                        sky_grad = 0.42 + 0.18 * (1.0 - y / 64.0)
                        px = make_struct_px(sky_grad * 0.85, sky_grad * 0.98, sky_grad * 1.12, 0.96)

            set_cell_px(buf, 2, col, x, y, px)


def gen_row3_industrial(buf: bytearray, col: int) -> None:
    """Row 3: Deuterium Refinery & Foundry Cladding — corrugated ribs, rivets, louvers, glowing furnace/gauge slits."""
    for y in range(CELL):
        for x in range(CELL):
            n = (hash2(x, y, 400 + col) - 0.5) * 0.07
            # Vertical corrugated steel wave
            wave = 0.5 + 0.5 * math.sin((x / 4.0) * math.tau)
            rib = 0.78 + 0.34 * wave + n
            px = make_struct_px(rib, rib * 0.99, rib * 0.97, 0.45 + 0.20 * wave)

            # Heavy horizontal structural I-beam / rivet flange
            if y in (0, 1, 2, 30, 31, 32, 61, 62, 63):
                rivet = 1.16 if (y in (1, 31, 62) and x % 8 == 4) else 0.66
                px = make_struct_px(rivet, rivet * 0.98, rivet * 0.95, 0.58)

            # Hazard stripe band on cols 1, 4, 7 (y = 53..59)
            if col in (1, 4, 7) and 53 <= y <= 59:
                diag = ((x + y) // 5) % 2
                if diag == 0:
                    px = make_struct_px(1.38, 1.08, 0.32, 0.42)
                else:
                    px = make_struct_px(0.30, 0.30, 0.32, 0.38)

            # Ventilation louver bank (x = 8..28, y = 8..26)
            if 8 <= x <= 28 and 8 <= y <= 26:
                if x in (8, 28) or y in (8, 26):
                    px = make_struct_px(0.52, 0.54, 0.56, 0.62)
                else:
                    slat = 0.34 if (y % 3 == 0) else 0.78
                    px = make_struct_px(slat, slat, slat * 1.02, 0.36)

            # Narrow glowing inspection / reactor / sodium slit windows (x = 36..56, y = 12..22 or y = 38..46)
            if 36 <= x <= 56 and 12 <= y <= 21:
                if x in (36, 56, 46) or y in (12, 21):
                    px = make_struct_px(0.45, 0.46, 0.48, 0.65)
                elif col % 2 == 0:
                    px = make_emissive_px(1.00, 0.54, 0.16, 0.88)  # sodium refinery amber-orange
                else:
                    px = make_emissive_px(0.36, 0.88, 0.96, 0.80)  # pressure gauge cyan

            # Vertical pipe / conduit clamp on cols 2, 5, 6
            if col in (2, 5, 6) and 40 <= x <= 47 and 34 <= y <= 60:
                cyl = 1.0 - abs((x - 43.5) / 4.0) * 0.45
                if y in (40, 52):
                    px = make_struct_px(1.18, 0.92, 0.52, 0.78)  # brass pipe collar
                else:
                    px = make_struct_px(cyl * 1.05, cyl * 0.78, cyl * 0.56, 0.72)  # copper pipe

            set_cell_px(buf, 3, col, x, y, px)


def gen_row4_warehouse(buf: bytearray, col: int) -> None:
    """Row 4: Bonded Customs Storage & Cargo Hangar Bays — roll-up shutter doors, clerestory windows, status beacons."""
    beacon_cols = [
        (0.28, 0.96, 0.58),  # open green
        (1.00, 0.68, 0.20),  # loading amber
        (0.35, 0.86, 1.00),  # customs cyan
        (1.00, 0.36, 0.28),  # sealed coral-red
    ]
    bcol = beacon_cols[col % 4]

    for y in range(CELL):
        for x in range(CELL):
            n = (hash2(x, y, 500 + col) - 0.5) * 0.05
            base = 0.96 + n
            px = make_struct_px(base, base, base * 1.02, 0.38)

            # Heavy side pilasters (x < 7 or x > 56)
            if x < 7 or x > 56 or y < 5:
                rib = 0.78 if (y % 8 == 0) else 0.92
                px = make_struct_px(rib + n, rib + n, rib * 1.03 + n, 0.48)

            # High clerestory transom windows (x = 9..54, y = 7..16)
            if 9 <= x <= 54 and 7 <= y <= 16:
                if x in (9, 20, 31, 42, 54) or y in (7, 16):
                    px = make_struct_px(0.46, 0.48, 0.52, 0.70)
                else:
                    px = make_emissive_px(0.96, 0.84, 0.62, 0.72)

            # Bay status light bar (x = 26..37, y = 19..22)
            if 26 <= x <= 37 and 19 <= y <= 22:
                if x in (26, 37) or y in (19, 22):
                    px = make_struct_px(0.35, 0.36, 0.38, 0.65)
                else:
                    px = make_emissive_px(bcol[0], bcol[1], bcol[2], 0.94)

            # Segmented roll-up cargo bay door (x = 10..53, y = 25..63)
            if 10 <= x <= 53 and 25 <= y <= 63:
                if x in (10, 11, 52, 53) or y in (25, 26):
                    px = make_struct_px(0.42, 0.44, 0.48, 0.68)
                elif y >= 59:
                    # Hazard bumper sill
                    diag = ((x + y) // 4) % 2
                    px = make_struct_px(1.32, 1.02, 0.28, 0.40) if diag == 0 else make_struct_px(0.28, 0.28, 0.30, 0.40)
                else:
                    groove = (y % 4 == 0)
                    slat = 0.62 if groove else (0.86 + 0.08 * ((y % 4) / 3.0))
                    # Stencil bar accent in middle of shutter
                    if 39 <= y <= 43 and 18 <= x <= 45 and ((x // 3 + col) % 2 == 0):
                        px = make_struct_px(1.22, 1.05, 0.62, 0.45)
                    else:
                        px = make_struct_px(slat, slat * 1.01, slat * 1.03, 0.52)

            set_cell_px(buf, 4, col, x, y, px)


def gen_row5_neon(buf: bytearray, col: int) -> None:
    """Row 5: Night-Market & Neon Signage Band — backlit freeport trade glyphs, neon border tubes, dark sign housing."""
    neon_themes = [
        ((0.25, 0.92, 1.00), (1.00, 0.62, 0.22)),  # cyan & amber
        ((1.00, 0.42, 0.58), (0.35, 0.96, 0.82)),  # coral-magenta & mint-jade
        ((1.00, 0.78, 0.24), (0.98, 0.96, 0.90)),  # gold & warm white
        ((0.32, 0.96, 0.64), (1.00, 0.54, 0.24)),  # jade & tangerine
    ]
    c_main, c_acc = neon_themes[col % 4]

    for y in range(CELL):
        for x in range(CELL):
            # Dark structural sign casing + mounting struts
            strut = (x in (0, 1, 62, 63) or y in (0, 1, 62, 63))
            px = make_struct_px(0.32 if strut else 0.44, 0.34 if strut else 0.46, 0.38 if strut else 0.52, 0.55)

            # Signboard recessed face (x = 4..59, y = 6..57)
            if 4 <= x <= 59 and 6 <= y <= 57:
                # Neon border tube
                on_border = (x in (5, 6, 57, 58) and 7 <= y <= 56) or (y in (7, 8, 55, 56) and 5 <= x <= 58)
                if on_border:
                    px = make_emissive_px(c_acc[0], c_acc[1], c_acc[2], 0.92)
                else:
                    # Procedural geometric trade-script glyph blocks (8x3 grid of crisp strokes)
                    gx = (x - 9) // 6
                    gy = (y - 12) // 13
                    lx = (x - 9) % 6
                    ly = (y - 12) % 13
                    in_glyph_area = (9 <= x <= 55 and 12 <= y <= 50 and lx < 5 and ly < 10)
                    if in_glyph_area:
                        h = int(hash2(gx + col * 11, gy, 610 + col) * 256)
                        # Pseudo-katakana / cassette-futuristic block glyph strokes
                        stroke = (
                            (ly in (0, 1) and (h & 1))
                            or (ly in (4, 5) and (h & 2))
                            or (ly in (8, 9) and (h & 4))
                            or (lx in (0, 1) and (h & 8))
                            or (lx in (3, 4) and (h & 16))
                            or (lx == 2 and (h & 32))
                        )
                        if stroke:
                            use_c = c_main if gy != 2 else c_acc
                            px = make_emissive_px(use_c[0], use_c[1], use_c[2], 0.96)
                        else:
                            px = make_struct_px(0.24, 0.26, 0.32, 0.85)
                    else:
                        px = make_struct_px(0.26, 0.28, 0.34, 0.80)

            set_cell_px(buf, 5, col, x, y, px)


def gen_row6_plaza(buf: bytearray, col: int) -> None:
    """Row 6: Freeport Boulevard & Plaza Paving — interlocking basalt/sandstone flagstones, brass grates, guide leds."""
    for y in range(CELL):
        for x in range(CELL):
            n = (hash2(x, y, 700 + col) - 0.5) * 0.06
            # Staggered ashlar flagstone grid
            row_id = y // 16
            x_off = (row_id % 2) * 16
            stone_x = (x + x_off) // 32
            joint = (y % 16 == 0) or ((x + x_off) % 32 == 0)
            tone = 0.92 + (hash2(stone_x, row_id, 750 + col) - 0.5) * 0.18 + n

            if joint:
                px = make_struct_px(0.56, 0.55, 0.54, 0.16)
            else:
                px = make_struct_px(tone, tone * 0.99, tone * 0.97, 0.38)

            # Brass utility / drainage grate on cols 2, 5
            if col in (2, 5) and 20 <= x <= 43 and 20 <= y <= 43:
                if x in (20, 21, 42, 43) or y in (20, 21, 42, 43):
                    px = make_struct_px(1.16, 0.96, 0.62, 0.72)
                elif y % 3 == 0 or x == 31:
                    px = make_struct_px(0.86, 0.74, 0.52, 0.62)
                else:
                    px = make_struct_px(0.24, 0.24, 0.26, 0.12)

            # Subtle recessed transit guide strip on cols 0, 4
            if col in (0, 4) and 30 <= y <= 33 and 6 <= x <= 57 and (x % 8 < 5):
                px = make_emissive_px(0.96, 0.76, 0.36, 0.42)

            set_cell_px(buf, 6, col, x, y, px)


def gen_row7_dome(buf: bytearray, col: int) -> None:
    """Row 7: Hydroponic Geodesic & Rooftop Tech Cladding — hex/truss panels, coolant conduits, bio-glow cells."""
    for y in range(CELL):
        for x in range(CELL):
            n = (hash2(x, y, 800 + col) - 0.5) * 0.05
            # Diagonal X-truss & panel grid
            border = (x in (0, 1, 31, 32, 62, 63) or y in (0, 1, 31, 32, 62, 63))
            diag1 = abs((x % 32) - (y % 32)) <= 1
            diag2 = abs((x % 32) + (y % 32) - 31) <= 1

            if border:
                px = make_struct_px(0.64, 0.68, 0.72, 0.65)
            elif diag1 or diag2:
                px = make_struct_px(0.82, 0.84, 0.88, 0.72)
            else:
                # Cols 0..3: backlit hydroponic / plasma-capacitor glass; Cols 4..7: opaque technical roof plates
                if col < 4:
                    cx = (x % 32) - 15.5
                    cy = (y % 32) - 15.5
                    dist = math.hypot(cx, cy) / 16.0
                    if col % 2 == 0:
                        # Verdant hydroponic conservatory glow
                        px = make_emissive_px(0.38, 0.88, 0.54, max(0.35, 0.78 - 0.30 * dist))
                    else:
                        # Shield bastion plasma-cyan cell
                        px = make_emissive_px(0.34, 0.84, 1.00, max(0.35, 0.82 - 0.32 * dist))
                else:
                    plate = 0.86 + n
                    px = make_struct_px(plate * 0.94, plate * 0.97, plate * 1.02, 0.52)

            set_cell_px(buf, 7, col, x, y, px)


def write_png_rgb(path: str, width: int, height: int, rgba_buf: bytearray) -> None:
    """Write a visual inspection PNG showing both structural shading and glowing windows."""
    raw_rows = bytearray()
    for y in range(height):
        raw_rows.append(0)  # filter type 0
        row_off = y * width * 4
        for x in range(width):
            i = row_off + x * 4
            r, g, b, a = rgba_buf[i], rgba_buf[i + 1], rgba_buf[i + 2], rgba_buf[i + 3]
            if a >= 128:
                s = 0.45 + 0.75 * ((a - 128) / 127.0)
                pr = clamp_byte(r * s)
                pg = clamp_byte(g * s)
                pb = clamp_byte(b * s)
            else:
                # Preview against warm sandstone-titanium neutral base (168, 160, 152)
                pr = clamp_byte((r / 128.0) * 166.0)
                pg = clamp_byte((g / 128.0) * 158.0)
                pb = clamp_byte((b / 128.0) * 150.0)
            raw_rows.extend((pr, pg, pb))

    def png_chunk(tag: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)

    ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    compressed = zlib.compress(bytes(raw_rows), level=6)
    png_bytes = b"\x89PNG\r\n\x1a\n" + png_chunk(b"IHDR", ihdr) + png_chunk(b"IDAT", compressed) + png_chunk(b"IEND", b"")
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f:
        f.write(png_bytes)


def main() -> None:
    buf = bytearray(ATLAS_W * ATLAS_H * 4)
    for col in range(GRID):
        gen_row0_bazaar(buf, col)
        gen_row1_hab(buf, col)
        gen_row2_guild(buf, col)
        gen_row3_industrial(buf, col)
        gen_row4_warehouse(buf, col)
        gen_row5_neon(buf, col)
        gen_row6_plaza(buf, col)
        gen_row7_dome(buf, col)

    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    out_rgba = os.path.join(root, "src", "render", "assets", "quincy_facades.rgba")
    out_png = os.path.join(root, "tests", "out", "quincy_facade_atlas_preview.png")
    os.makedirs(os.path.dirname(out_rgba), exist_ok=True)
    with open(out_rgba, "wb") as f:
        f.write(buf)
    write_png_rgb(out_png, ATLAS_W, ATLAS_H, buf)
    print(f"Generated {out_rgba} ({len(buf)} bytes, {ATLAS_W}x{ATLAS_H} RGBA8) and {out_png}")


if __name__ == "__main__":
    main()
