# DEEP-89 & Tau-9 Room Dimensions and Map Coordinate Reference

Keep this file in sync whenever a `.dfs` room's bounds, mount offset, or rotation changes, and update `src/tablet/map_ui.zig` + `src/app.zig` (`buildMapSnapshot`) to match.

All map coordinates are in meters, top-down: **`+X` = East (right)**, **`-Z` = North (up)**, **`+Z` = South (down)**.
Yaw `0°` faces `-Z` (North/Up); `+90°` faces `-X` (West/Left); `-90°` faces `+X` (East/Right).

---

## 1. DEEP-89 // Deck A (`deck_a.dfs`, stitched at Lift B-North origin)

Origin `(0, 0, 0)` = Lift B-North landing doorway (`+Z` steps out of lift into Lobby).

| Room ID | Room Name | Map `min_x .. max_x` | Map `min_z .. max_z` | Dimensions (`W × D`) |
| --- | --- | --- | --- | --- |
| `0` | Lift B-North (`lift_b_north.dfs`) | `-0.85 .. 0.85` | `-1.95 .. 0.00` | `1.70m × 1.95m` |
| `1` | Deck A Lobby & Dispatch | `-3.10 .. 3.10` | `0.00 .. 7.80` | `6.20m × 7.80m` |
| `2` | Engineering Lab (West) | `-14.50 .. -4.50` | `1.50 .. 9.50` | `10.00m × 8.00m` |
| `3` | Cargo Holds 1–4 (East) | `4.50 .. 15.50` | `1.00 .. 10.50` | `11.00m × 9.50m` |
| `4` | Storage Archive (A–Z + 00–99, SE) | `4.50 .. 15.50` | `-7.00 .. 1.00` | `11.00m × 8.00m` |
| `5` | Fabrication & Sintering Bay (SW) | `-14.50 .. -4.50` | `-6.50 .. 1.50` | `10.00m × 8.00m` |
| `6` | Aeries Core Server Room (NW) | `-14.50 .. -4.50` | `9.50 .. 17.50` | `10.00m × 8.00m` |
| `7` | Indoor Garden & Rejuvenation (N) | `-6.50 .. 6.50` | `11.50 .. 23.50` | `13.00m × 12.00m` |

Connectors:
- West Connector (Lobby <-> Eng Lab): `x: [-4.50 .. -3.10]`, `z: [3.50 .. 6.70]` (3.2m clear)
- East Connector (Lobby <-> Cargo Holds): `x: [3.10 .. 4.50]`, `z: [3.50 .. 6.70]` (3.2m clear)
- North Corridor (Lobby <-> Garden): `x: [-1.60 .. 1.60]`, `z: [7.80 .. 11.50]` (3.2m clear)

Deck A doorways are open passageways (no door leaf can block a route). The west/east lobby arches and
north garden entry are 3.2m wide; lab/fabrication, lab/server, and cargo/storage openings are 2.0m
wide. The storage room has open A–M and N–Z shelf banks plus a south-wall numeric archive for 00–99.

---

## 2. DEEP-89 // Deck B (Anchored at `bulkhead.dfs` origin)

| Room ID | Scene / Add-on | Map `min_x .. max_x` | Map `min_z .. max_z` | Dimensions (`W × D`) | Local -> Map Transform |
| --- | --- | --- | --- | --- | --- |
| `0` | `spaceship.dfs` (Bay 04 Office) | `-5.45 .. -1.05` | `10.30 .. 15.20` | `4.40m × 4.90m` | `mx = pz - 3.80`, `mz = 12.75 - px`, `yaw + 90°` |
| `1` | `corridor.dfs` (Sector Corridor) | `-1.05 .. 1.05` | `2.65 .. 13.40` | `2.10m × 10.75m` | `mx = px`, `mz = pz + 8.85` |
| `2` | `cabin.dfs` (Cabin B-02, `rot_y = +90°`) | `-7.67 .. -1.05` | `4.50 .. 6.10` | `6.62m × 1.60m` | `mx = -1.72 + pz`, `mz = 5.50 - px`, `yaw + 90°` |
| `3` | `bulkhead.dfs` (Pressure Bulkhead) | `-1.85 .. 1.75` | `-2.45 .. 2.65` | `3.60m × 5.10m` | `mx = px`, `mz = pz` |
| `4` | `lift_b_north.dfs` (Lift, `rot_y = -90°`) | `1.75 .. 5.19` | `-2.95 .. -1.25` | `3.44m × 1.70m` | `mx = 3.24 - pz`, `mz = -2.10 + px`, `yaw - 90°` |
| `5` | `cargo_bay_02.dfs` (`rot_y = -90°`) | `1.75 .. 14.44` | `-2.10 .. 2.10` | `12.69m × 4.20m` | `mx = 3.24 - pz`, `mz = px`, `yaw - 90°` |

- **Skiff Berth**: `(8.64, 0.0)` in Deck B map space (`(0, -5.40)` in `cargo_bay_02.dfs` local).

---

## 3. DEEP-89 // Deck C (Anchored at `bridge_spine.dfs` origin)

| Room ID | Scene | Map `min_x .. max_x` | Map `min_z .. max_z` | Dimensions (`W × D`) |
| --- | --- | --- | --- | --- |
| `0` | `bridge_spine.dfs` | `-1.80 .. 1.80` | `-4.30 .. 4.55` | `3.60m × 8.85m` |
| `1` | `command_bridge.dfs` | `-3.35 .. 3.35` | `-11.60 .. -4.30` | `6.70m × 7.30m` |
| `2` | `astro_chart_lounge.dfs` | `3.35 .. 6.75` | `-9.80 .. -6.50` | `3.40m × 3.30m` |

---

## 4. Tau-9 Local Space & Quincy's Trading Post

- **Tau-9 (`tau9_space.dfs`)**:
  - DEEP-89 Cargo Bay 02 origin at `(0, 0, 0)` (station exterior LOD at `(0, 0, 12)`).
  - Quincy's Trading Post (`QUINCY_SPACE_POS`) mounted at `(135.0, -22.0, -520.0)`.
  - Coupled Plasma Shield Domes (in Quincy local space):
    - Main City Dome: center `(40.0, -4.0, 0.0)`, radii `(325.0, 118.0, 228.0)`.
    - Spaceport Dome: center `(420.0, 12.0, 0.0)`, radii `(205.0, 132.0, 228.0)` — terminates at `x = +625m` so the cantilevered launch docks (`x = +668m`) sit outside the shield in open vacuum.
- **Quincy's Trading Post (`quincy_hub.dfs`)**:
  - **12×5 Tile Grid**: `tx = -3..8`, `tz = -2..2` (`80m × 80m` per tile = `960m × 400m` total footprint, `x: -280 .. +680`, `z: -200 .. +200`).
  - **Founder's Apron (unchanged Skiff berth)**: `[-26.5 .. 26.5, -26.5 .. 26.5]`, Skiff Berth at `(0.0, 0.0, 14.0)`.
  - **Citywide Underground Maglev Subway (`quincy_subway.dfs` at `y = -8.0m`)**:
    - **EW Express Line** (`z = -25.2m`, `x: -168 .. +320m`): West Freehold (`x = -168`), Central Apron (`x = +16`, stairwell at `x: 18.8..21.8, z: -17.5..-5.5`), Refinery Yard (`x = +152`), Spaceport Terminal (`x = +320`, escalator up into Megawarehouse Atrium at `x: 320..342, z: -3.5..+3.5`).
    - **NS Loop Line** (`x = -18.8m`, `z: -168 .. +168m`): North Astro-Exchange (`z = -168`), Central Transfer (`z = -22`), Grand Souk (`z = +168`).
  - **Industrial Spaceport & 16-Dreadnaught Megawarehouse (`quincy_spaceport_macro.dfs`)**:
    - **Megawarehouse (`x: 280 .. 600m`, `z: -200 .. +200m`, height `96m`)**: 2 stacked heavy decks (`y = 4.0m` Lower Keel / `y = 16.0m` Boarding Gantry, and `y = 50.0m` Upper Keel / `y = 62.0m` Upper Catwalk) × 4 parallel E-W conveyor lanes (`z = {-135, -45, +45, +135}`) × 2 deep (`x = 365m` Deep Storage, `x = 515m` Ready Position) = **16 Dreadnaught Destroyers (`112m × 38m × 30m`, Cartridge Berths `01..16`)**.
    - **Catwalk & Jetbridge Network**:
      - Atrium (`y = 2.0m`, `x = 290..355m`) -> 3 Atrium Escalator Ramps (`x = 355..395m` at `z = -88, 0, +88`) up to Deck L1 (`y = 16.0m`).
      - **Grand West Concourses (`x = 330..345.5m, z = -115..+115m`)** at both `y = 16.0m` (L1) and `y = 62.0m` (U2), connected via both the **West Scenic Escalator (`x = 325m, z = -88..+4m`)** and the **Central Spine Escalator (`x = 410..505m, z = 12m`)**.
      - **3 Column-Supported Boarding Piers per Deck (`x = 345..592m`)**: North Pier (`z = -115..-105m`, Berths `01,02,09,10`), Central Mezzanine (`z = -25..+25m`, Berths `03..06,11..14`), and South Pier (`z = +105..+115m`, Berths `07,08,15,16`), each with retractable telescoping boarding jetbridges (`x = 383m` & `533m`), plus **East High-Clearance Crossover Skybridges (`x = 552..562m` at `y = 35.5m` & `81.5m`)**.
    - **8 Cantilevered Edge-of-City Launch Docks (`x: 600 .. 718m`, arm cradle center `x = 668.0m`)**: Articulated robotic arms auto-release on intentional thrust/attitude input, auto-catch slow approaches (`<= 14 m/s` Dreadnaught / `<= 7.5 m/s` Skiff), and trigger full blast-shutter + repulsor barricade lockdown when an incoming crash is suspected.
    - **Spaceport Harbor Control Tower (`x: 586 .. 608m`, `z: -16 .. +16m`)**: Observation deck at `y = 66.0m`, East Rim Observation Pier at `x = 592..692m, y = 16.0m`.
