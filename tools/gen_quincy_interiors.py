#!/usr/bin/env python3
"""
Programmatic Building Interior Designer & Generator for Quincy's Trading Post.

Selects 32 landmark buildings across all districts of Quincy's 5x5 city grid and
generates rich, cassette-futuristic enterable interior scenes:
  workspaces/quincy_int_<slug>.dfs

Every generated interior:
  - Uses the standard Space stitched-room frame:
      Origin (0, 0, 0) = center of street-level doorway threshold on outer wall face
      Local +Z         = out onto the city street / plaza
      Local -Z         = into the building interior (0.0 .. -10.8 m)
      Local +-X        = interior width (-5.4 .. +5.4 m), ceiling at y = 4.05 m
  - Includes beveled hardware, copper/steel conduit tubes, lamps, keycaps, hollow
    vessels, live SDF `.screen` terminals, interior door open/close button,
    switchable room lighting, interactive computer terminal, and an animated/lit
    centerpiece feature toggle.
  - Contains strictly NO characters, animals, or avatars.
"""

from __future__ import annotations
from dataclasses import dataclass
import math
import os


@dataclass(frozen=True)
class EnterableSpec:
    slug: str
    title: str
    subtitle: str
    tx: int
    tz: int
    qx: int
    qz: int
    ix: int  # 0 = inner [7.8..19.4], 1 = outer [24.4..36.0]
    iz: int  # 0 = inner [7.8..19.4], 1 = outer [24.4..36.0]
    face: str  # "avenue_x" (door on x=qx*7.8) or "avenue_z" (door on z=qz*7.8)
    layout: str
    palette: str  # "warm_wood" | "bazaar_brass" | "guild_deco" | "industrial" | "clean_med" | "neon_dark"
    screen_theme: str
    comp_title: str
    comp_lines: tuple[str, ...]
    comp_action_label: str
    comp_action_toast: str
    feature_label: str
    feature_on_prompt: str
    feature_off_prompt: str
    feature_toast_on: str
    feature_toast_off: str
    description: str


# 32 curated enterable buildings distributed across all districts of Quincy's Trading Post
ENTERABLE_BUILDINGS: tuple[EnterableSpec, ...] = (
    # --- Central Ring & Apron Gateways ---
    EnterableSpec(
        "harbor_customs", "Freeport Customs Hall", "QTP HARBOR AUTHORITY • MANIFESTS",
        0, 0, -1, -1, 0, 1, "avenue_x", "customs_registry", "guild_deco", "cyan",
        "QTP CUSTOMS // MANIFEST LEDGER",
        ("PORT STATUS    : DUTY-FREE OPEN", "INBOUND SKIFFS : CLEARED", "TARIFF EXEMPT  : FUEL & MEDS", "> STAMP TRANSIT MANIFEST"),
        "Stamp Transit Manifest", "Customs manifest stamped — freeport seal verified",
        "Scanner Arch", "Standby Scanner", "Power Scanner Arch", "Baggage X-ray arch energized", "Scanner arch in standby",
        "Harbor customs registry with brass queue stanchions, X-ray archway, bonded lockers, and manifest consoles.",
    ),
    EnterableSpec(
        "pilots_lounge", "The Apogee Pilots' Lounge", "ORBITAL CREW BAR • ESPRESSO & RADAR",
        0, 0, 1, 1, 0, 1, "avenue_x", "lounge_cafe", "warm_wood", "amber",
        "APOGEE LOUNGE // FLIGHT BOARD",
        ("TAU-9 SHEAR    : CALM 0.04G", "DEEP-89 WINDOW : OPEN", "HOUSE ROAST    : HIGH-ORBIT DARK", "> ORDER DOUBLE ESPRESSO SHOT"),
        "Pull Espresso Shot", "Steam valve hissed — fresh double espresso brewed",
        "Espresso Boiler", "Vent Steam Boiler", "Heat Steam Boiler", "Copper boiler pressurized — warm bar glow up", "Boiler set to simmer",
        "Cozy skiff-pilots' lounge with curved timber bar, copper steam manifold, leatherette booths, and live orbital weather radar.",
    ),
    EnterableSpec(
        "renn_museum", "Quincy Renn Heritage Gallery", "FOUNDER'S ARCHIVE • EST. ORBIT 01",
        0, -1, -1, 1, 0, 0, "avenue_x", "astro_science", "guild_deco", "plaque",
        "FOUNDER ARCHIVE // CHRONICLE",
        ("ARTIFACT 01    : RENN'S LAST LEDGER", "FREIGHTER HULL : 'SECOND WAGER'", "SHIELD IGNITION: DAY 114", "> PLAY AUDIO TRANSCRIPT LOG"),
        "Read Charter Log", "Displayed Quincy Renn's original orbital wager log",
        "Orrery Projector", "Pause Holo-Orrery", "Spin Holo-Orrery", "Tau-9 orbital orrery spinning", "Orrery locked at epoch",
        "Museum honoring freeport founder Quincy Renn with scale ship models, illuminated charter plaques, and a brass Tau-9 orrery.",
    ),
    EnterableSpec(
        "bank_clearinghouse", "Aeries Credit Clearinghouse", "INTERSTELLAR BULLION & LEDGER VAULT",
        0, -1, 1, 1, 0, 0, "avenue_x", "guild_exchange", "guild_deco", "amber",
        "AERIES CLEARING // EXCHANGE DESK",
        ("CR / DEUTERIUM : 1.40 CR/L", "TAU-9 BONDS    : 102.8 (+0.6%)", "VAULT SEAL     : ARMED", "> VERIFY FREEPORT CREDIT NOTE"),
        "Verify Credit Reserve", "Clearinghouse reserve signature authenticated",
        "Vault Floodlamps", "Dim Vault Spotlights", "Light Vault Door", "Vault inspection spotlights on", "Vault spotlights dimmed",
        "High-ceilinged bullion clearinghouse with teller security partitions, pneumatic tubes, and a massive circular steel vault door.",
    ),
    EnterableSpec(
        "spice_caravanserai", "House of Saffron & Tea", "GRAND SOUK APOTHECARY • RARE BOTANICALS",
        0, 1, 1, -1, 0, 0, "avenue_x", "bazaar_emporium", "bazaar_brass", "amber",
        "SAFFRON HOUSE // INVENTORY",
        ("CINDER SAFFRON : 18 CR / DRAM", "CLOUD OOLONG   : 9 CR / TIN", "STAR ANISE OIL : IN STOCK", "> SAMPLE AROMATIC INFUSION"),
        "Brew Spiced Tea", "Samovar tapped — cardamom & saffron steam rising",
        "Samovar Brazier", "Bank Samovar Coals", "Stoke Samovar", "Brass samovar glowing warm amber", "Samovar coals banked",
        "Fragrant merchant apothecary lined with copper spice canisters, woven carpets, hanging lanterns, and a central brass samovar.",
    ),
    EnterableSpec(
        "ship_chandler", "Vektor EVA & Ship Chandlery", "THRUSTER VALVES • HOSES • SEALS",
        1, 0, -1, 1, 0, 0, "avenue_z", "workshop_tinker", "industrial", "amber",
        "VEKTOR CHANDLERY // PARTS",
        ("RCS SOLENOID   : MK-IV IN STOCK", "VITON O-RINGS  : FULL METRIC SET", "FUEL COUPLER   : QTP STD", "> RUN PRESSURE BENCH CHECK"),
        "Test Valve Seal", "Bench manifold held 22.0 MPa — zero leak",
        "Bench Worklamp", "Turn Off Worklamp", "Turn On Worklamp", "Halogen inspection arm lit", "Worklamp off",
        "Shipfitter's chandlery stocked with coiled umbilical hoses, thruster nozzles, pressure gauges, and a heavy valve test bench.",
    ),
    EnterableSpec(
        "guild_brokerage", "Tau-9 Ore & Charter Brokerage", "MERCANTILE FUTURES • FREIGHT CONTRACTS",
        -1, 0, 1, 1, 0, 0, "avenue_z", "guild_exchange", "guild_deco", "cyan",
        "CHARTER DESK // LIVE TICKER",
        ("HELIUM-3 SPOT  : 84.5 CR", "IRIDIUM INGOT  : 310.0 CR", "OPEN HAULS     : 14 CONTRACTS", "> PING DEEP-89 CARGO BOARD"),
        "Refresh Spot Ticker", "Synced live commodity quotes from Tau-9 ring buoys",
        "Ticker Wall", "Mute Ticker Glow", "Boost Ticker Wall", "Exchange ticker boards set to high contrast", "Ticker wall dimmed",
        "Sleek brokerage floor with crescent triple-CRT trading desks, mineral sample vitrines, and glowing wall-wide commodity boards.",
    ),
    EnterableSpec(
        "cartography_office", "Deep-Sector Chart House", "ASTROGATION SURVEYS & EPHEMERIS",
        -1, 0, 1, -1, 0, 0, "avenue_z", "astro_science", "warm_wood", "cyan",
        "CHART HOUSE // EPHEMERIS",
        ("PRIMARY BODY   : TAU-9 (K2 DWARF)", "DEEP-89 INCLIN : 14.2 DEG", "LAGRANGE BUOYS : 6/6 GREEN", "> PLOT LOW-BURN RETURN ARC"),
        "Compute Transfer Arc", "Minimum-fuel tangent plotted between QTP and DEEP-89",
        "Chart Table", "Dim Chart Table", "Illuminate Star Table", "Backlit astrogation table glowing cyan", "Chart table dimmed",
        "Wood-paneled astrogation office centered on a backlit star-chart table, brass sextants, and rolled orbital survey tubes.",
    ),

    # --- Grand Souk & Southeast Bazaar ---
    EnterableSpec(
        "noodle_izakaya", "Orbital Broth & Skewer Bar", "HAND-PULLED NOODLES • LATE WATCH",
        1, 1, -1, -1, 0, 0, "avenue_x", "lounge_cafe", "bazaar_brass", "amber",
        "BROTH BAR // NIGHT MENU",
        ("MISO D2 RAMEN  : 11 CR", "CHARRED MUSHROOM: 7 CR", "GINGER TONIC   : 4 CR", "> RING KITCHEN ORDER BELL"),
        "Ring Counter Bell", "Crisp brass bell chimed across the noodle counter",
        "Simmer Cauldrons", "Turn Down Burners", "Simmer Stock Pots", "Induction stock cauldrons glowing hot", "Burners on low hold",
        "Intimate timber-counter noodle bar with six stools, hollow simmering stock cauldrons, paper-warm lanterns, and menu plaques.",
    ),
    EnterableSpec(
        "carpet_bazaar", "Loom & Tapestry Atelier", "WOVEN HAB-RUGS • ACOUSTIC DRAPERY",
        1, 1, -1, 1, 0, 0, "avenue_x", "bazaar_emporium", "bazaar_brass", "paper",
        "ATELIER LOOM // CATALOGUE",
        ("WEAVE PATTERN  : TAU-GEOMETRIC", "ACOUSTIC RATING: NRC 0.85", "CUSTOM CUTS    : AVAILABLE", "> INSPECT SAFFRON WARP THREAD"),
        "Inspect Weave Sample", "High-twist orbital wool & aramid backing verified",
        "Display Spots", "Dim Gallery Spots", "Light Tapestry Frames", "Halogen tapestry spotlights on", "Gallery spots dimmed",
        "Rich textile showroom displaying vertical woven rugs, stacked bolts of dyed fabric, and a brass cutting & measuring table.",
    ),
    EnterableSpec(
        "cyber_repair", "Solder & Logic Tinker Shop", "CRT RECAPS • TABLET ROMS • SENSORS",
        0, 1, -1, 1, 0, 0, "avenue_x", "workshop_tinker", "neon_dark", "green",
        "LOGIC BENCH // DIAGNOSTIC",
        ("OSCILLOSCOPE   : 100 MHz LOCKED", "AERIES-OS DIAG : PASS", "SPARE FLYBACKS : 8 UNITS", "> RUN CAPACITOR ESR SWEEP"),
        "Run ESR Sweep", "All logic rails nominal — ripple under 4 mV",
        "Scope Calibrator", "Stop Test Wave", "Inject Test Wave", "Calibration waveform active on bench rig", "Test wave paused",
        "Electronics repair nook packed with oscilloscope rigs, component drawer walls, articulated magnifier lamps, and spare CRTs.",
    ),
    EnterableSpec(
        "antiquities_vault", "Relics of the Old Drift", "CURIOSITIES • SALVAGED CHRONOMETERS",
        1, 2, -1, -1, 0, 0, "avenue_x", "bazaar_emporium", "warm_wood", "plaque",
        "OLD DRIFT // PROVENANCE",
        ("LOT 09         : FIRST-WAVE SEXTANT", "LOT 14         : BASALT CORE SEAL", "AUTHENTICITY   : ASSAYED", "> QUERY SALVAGE PROVENANCE"),
        "Check Provenance", "Registry match: recovered from Pioneer Survey Flotilla",
        "Curio Cases", "Dim Plinth Cases", "Light Curio Plinths", "Glass artifact plinths illuminated", "Curio cases dimmed",
        "Quiet collector's gallery with lit glass artifact plinths, velvet-lined curio shelves, and a brass appraisal desk.",
    ),
    EnterableSpec(
        "roastery_cafe", "Perigee Coffee Roastery", "SMALL-BATCH DRUM ROAST • CARGO DECK",
        0, 2, 1, -1, 0, 0, "avenue_x", "lounge_cafe", "warm_wood", "paper",
        "PERIGEE ROAST // BATCH LOG",
        ("DRUM TEMP      : 206 C (FIRST CRACK)", "ORIGIN         : HYDROPONIC TERRACE 4", "AROMA          : COCOA & CITRUS", "> VENT COOLING TRAY"),
        "Cycle Cooling Tray", "Cooling tray agitator spun — roasted beans aerated",
        "Roaster Drum", "Cool Roaster", "Fire Roaster Drum", "Copper roasting drum glowing warm", "Roaster drum cooling",
        "Aromatic roastery featuring a copper drum roaster with ceiling exhaust duct, bean sack pallets, and a marble espresso bar.",
    ),
    EnterableSpec(
        "ceramics_kiln", "Tau-Clay Kiln & Vessel Studio", "REFRACTORY STONEWARE • TEA VESSELS",
        1, 2, 1, -1, 0, 0, "avenue_x", "bazaar_emporium", "bazaar_brass", "amber",
        "KILN STUDIO // FIRING CURVE",
        ("CHAMBER TEMP   : 1240 C CONE 7", "GLAZE          : IRON CELADON", "COOLING ETA    : 03:20 HR", "> CHECK PYROMETER CONE"),
        "Read Pyrometer", "Refractory chamber holding steady at 1240 C",
        "Electric Kiln", "Bank Kiln Elements", "Energize Kiln Glow", "Kiln peephole glowing molten orange", "Kiln elements banked",
        "Pottery & refractory ceramic studio with throwing tables, rows of hollow glazed vessels, and a glowing electric kiln.",
    ),
    EnterableSpec(
        "night_arcade", "Starlight Vector Arcade", "RETRO CRT CABINETS • HIGH SCORES",
        2, 1, -1, -1, 0, 0, "avenue_x", "arcade_rec", "neon_dark", "cyan",
        "STARLIGHT // LEADERBOARD",
        ("1. Q.RENN      : 994,200 PTS", "2. D89-PILOT   : 812,450 PTS", "CABINETS       : FREE PLAY", "> DISPENSE COMMEMORATIVE TOKEN"),
        "Dispense Arcade Token", "Clink! Brass freeport arcade token dispensed",
        "Attract Mode", "Dim Neon Trim", "Boost Neon Attract", "Cabinet marquees & neon ribs at full glow", "Neon trim set to chill",
        "Neon-lit retro arcade lined with five sculpted CRT vector game cabinets, joystick decks, and a token exchange booth.",
    ),

    # --- West & Northwest Freehold Guild Spires ---
    EnterableSpec(
        "syndicate_boardroom", "Freehold Council Chamber", "MERCHANT SYNDICATE • CHARTER HALL",
        -1, -1, 1, 1, 0, 0, "avenue_x", "guild_exchange", "warm_wood", "plaque",
        "COUNCIL HALL // DOCKET",
        ("SESSION 412    : SHIELD TAX CAP", "DOCK EXPANSION : APPROVED", "QUORUM         : ADJOURNED", "> REVIEW CHARTER ARTICLE IV"),
        "Read Charter Article", "Article IV: Quincy's apron remains forever open to solo skiffs",
        "Cove Chandelier", "Dim Boardroom Ring", "Brighten Chandelier", "Brass chandelier ring at full illumination", "Boardroom set to recess",
        "Wood-and-brass council chamber centered on a long walnut board table, eight empty executive chairs, and statute screens.",
    ),
    EnterableSpec(
        "law_notary", "Admiralty Notary & Claims", "SALVAGE DEEDS • BERTH LEASES",
        -1, -1, -1, -1, 0, 0, "avenue_x", "customs_registry", "warm_wood", "paper",
        "ADMIRALTY // DEED REGISTRY",
        ("SALVAGE CODE   : TAU-9 MARITIME", "OPEN CLAIMS    : 0 DISPUTED", "SEAL PRESS     : READY", "> NOTARIZE FLIGHT LOGBOOK"),
        "Emboss Logbook Seal", "Heavy brass notary press stamped your flight log",
        "Banker Lamps", "Turn Off Desk Lamps", "Turn On Desk Lamps", "Emerald-glass notary lamps lit", "Desk lamps switched off",
        "Dignified legal registry lined with floor-to-ceiling bound archives, emerald desk lamps, and a brass embossing press.",
    ),
    EnterableSpec(
        "assay_lab", "Guild Spectrographic Assay Lab", "ISOTOPE PURITY • CORE GRADING",
        -2, 0, 1, -1, 0, 0, "avenue_z", "astro_science", "clean_med", "cyan",
        "ASSAY LAB // MASS SPEC",
        ("SAMPLE 88-A    : 99.94% DEUTERIUM", "PLATINUM TRACE : 42 PPM", "LASER LINE     : 488 NM LOCKED", "> RUN SPECTRAL CALIBRATION"),
        "Calibrate Spectrometer", "488 nm argon-cyan reference peak locked",
        "Laser Bench", "Shutter Assay Beam", "Enable Assay Beam", "Spectrometer optical rail glowing cyan", "Optical shutter closed",
        "Cleanroom metallurgical lab featuring a cyan laser spectrometer bench, core-sample racks, and purity readout consoles.",
    ),
    EnterableSpec(
        "comms_relay", "Subspace Tightbeam Annex", "DEEP-89 LINK • TELEMETRY ROUTING",
        -2, -1, 1, 1, 0, 0, "avenue_x", "guild_exchange", "neon_dark", "green",
        "TIGHTBEAM // LINK STATUS",
        ("TARGET         : HAB DEEP-89", "LATENCY        : 0.004 SEC", "PACKET LOSS    : 0.000%", "> SEND KEEPALIVE BEACON"),
        "Ping DEEP-89 Relay", "Tightbeam ACK received from DEEP-89 Bridge Spine",
        "Rack Status LEDs", "Dim Rack Strips", "Illuminate Patch Bays", "Server rack telemetry strips lit", "Patch bay strips dimmed",
        "Humming communications annex filled with 19-inch server racks, Overhead cable trays, wave oscilloscopes, and dish controls.",
    ),
    EnterableSpec(
        "watchmaker_atelier", "Chronometer & Gyro Guild", "PRECISION ESCAPEMENTS • INERTIAL RINGS",
        -2, 0, 1, 1, 0, 0, "avenue_z", "workshop_tinker", "warm_wood", "nixie",
        "CHRONO GUILD // ATOMIC SYNC",
        ("MASTER CLOCK   : CS-133 LOCKED", "DRIFT          : < 1 NS / YEAR", "GYRO JEWELS    : SAPPHIRE", "> SYNC POCKET CHRONOMETER"),
        "Sync Timepiece", "Synced to Freeport Cesium Master — zero drift",
        "Gimbal Rig", "Pause Test Gimbal", "Spin Brass Gimbal", "Three-axis brass gyro gimbal balanced", "Gimbal rig parked",
        "Precision horology & gyro-instrument workshop with brass gimbal rings, jeweler's lathes, and synchronized nixie clocks.",
    ),
    EnterableSpec(
        "skyline_club", "The Meridian Reading Salon", "QUIET OBSERVATION • CHARTS & TEA",
        -1, -2, 1, 1, 0, 0, "avenue_x", "lounge_cafe", "warm_wood", "amber",
        "MERIDIAN SALON // CATALOGUE",
        ("CURRENT VIEW   : TAU-9 TERMINATOR", "AMBIENT NOISE  : 28 dBA", "BEVERAGE       : BERGAMOT TEA", "> SELECT ACOUSTIC WAVEFORM"),
        "Cycle Ambient Tone", "Soft harmonic chord resonating through walnut panels",
        "Hearth Core", "Dim Hearth Element", "Warm Hearth Core", "Radiativeamber hearth strip glowing softly", "Hearth element banked",
        "Tranquil wood-paneled reading salon with tufted armchair alcoves, bookshelves, a brass globe, and a warm radiative hearth.",
    ),

    # --- East Deuterium Refinery, Foundry & Dockyards ---
    EnterableSpec(
        "refinery_control", "Cryo-Deuterium Control Room", "EAST REFINERY • PIPELINE DISPATCH",
        2, 0, -1, -1, 0, 0, "avenue_z", "industrial_plant", "industrial", "nixie",
        "CRYO-CONTROL // LOOP A & B",
        ("SPHERE 01-04   : 20.2 K LIQUID", "APRON FEED     : 18.4 MPa FLOW", "BOIL-OFF REC   : 99.9%", "> BALANCE APRON MANIFOLD"),
        "Balance Feed Pressure", "Apron kiosk fuel line trimmed to 18.4 MPa",
        "Cryo Sight-Glass", "Dim Sight-Tubes", "Backlight Cryo Loop", "Cryo sight-tubes glowing ice-cyan", "Sight-glass backlight off",
        "Industrial dispatch room overlooking insulated copper deuterium manifolds, valve wheels, and nixie pressure boards.",
    ),
    EnterableSpec(
        "foundry_workshop", "Plasma-Arc Machine & Fab Shop", "HULL PATCHES • CNC MILLING",
        1, -1, -1, 1, 0, 0, "avenue_x", "workshop_tinker", "industrial", "amber",
        "FAB SHOP // CNC GANTRY",
        ("SPINDLE        : TITANIUM GRADE 5", "TOLERANCE      : +-0.005 MM", "COOLANT        : CLOSED LOOP", "> ZERO GANTRY AXES"),
        "Zero Mill Axes", "5-axis gantry homed to reference datum",
        "Forge Worklight", "Dim Bay Floods", "Light CNC Workbay", "High-output sodium bay floods on", "Bay floods dimmed",
        "Heavy orbital machine shop with a 5-axis gantry mill, hydraulic press, overhead hoist beam, and alloy stock racks.",
    ),
    EnterableSpec(
        "customs_warehouse", "Bonded Cargo Vault 04", "PALLET RACKING • WEIGHBRIDGE",
        2, 0, -1, 1, 0, 0, "avenue_z", "industrial_plant", "industrial", "amber",
        "VAULT 04 // WEIGHBRIDGE",
        ("PALLET SLOTS   : 42 / 48 FILLED", "DECK SCALE     : 0.0 KG TARE", "ATMOSPHERE     : DRY NITROGEN", "> ZERO FLOOR WEIGHBRIDGE"),
        "Tare Weighbridge", "Floor scale zeroed — ready for cargo skid",
        "Aisle Beacons", "Dim Rack Strips", "Light Rack Aisles", "Warehouse rack guide strips lit", "Aisle strips dimmed",
        "High-bay bonded cargo warehouse with steel pallet racking, stamped containers, and a recessed floor weighbridge.",
    ),
    EnterableSpec(
        "power_substation", "Shield Capacitor Hall", "PLASMA DOME HARMONIC FEED",
        2, -1, -1, 1, 0, 0, "avenue_x", "industrial_plant", "neon_dark", "cyan",
        "CAPACITOR HALL // DOME GRID",
        ("DOME OUTPUT    : 44.8 MW STEADY", "HARMONIC LOCK  : 60.000 HZ", "CONTAINMENT    : 100% SEALED", "> TRIM PHASE CAPACITORS"),
        "Trim Phase Bank", "Plasma shield phase angle locked at 0.00 deg",
        "Coil Core Glow", "Dampen Coil Glow", "Excite Bus Coils", "Copper busbar coils humming electric cyan", "Coil excitation nominal",
        "Substation hall housing twin copper-wound toroidal capacitor banks that power Quincy's atmospheric plasma shield.",
    ),
    EnterableSpec(
        "dockmaster_berth", "Southeast Pier Watchhouse", "EXTERIOR MOORING • CLAMP TELEMETRY",
        1, 2, -1, 1, 0, 0, "avenue_x", "customs_registry", "industrial", "cyan",
        "PIER WATCH // MOORING CLAMPS",
        ("OUTER PIER SE  : CLAMPS READY", "UMBILICAL PURGE: COMPLETE", "BEACON STROBE  : ACTIVE", "> CYCLE MOORING TEST"),
        "Test Mag-Clamps", "Outer pier magnetic latches verified at 120 kN",
        "Pier Beacon", "Dim Watch Console", "Boost Radar Desk", "Mooring radar console at high brightness", "Watch console dimmed",
        "Harbor watchhouse monitoring the southeast deep-space mooring piers with clamp telemetry boards and EVA gear racks.",
    ),

    # --- Southwest & North Hab-Stacks, Clinics & Conservatories ---
    EnterableSpec(
        "medbay_clinic", "Freeport Triage & Med-Clinic", "ZERO-G ORTHO • DECOMPRESSION CARE",
        -1, 1, 1, -1, 0, 0, "avenue_x", "med_hydro", "clean_med", "cyan",
        "MED-CLINIC // BIO-SCANNER",
        ("TRIAGE BAY 01  : STERILE READY", "O2 SATURATION  : 99% NOMINAL", "RAD-DOSE LOG   : CLEAR", "> RUN DIAGNOSTIC SELF-TEST"),
        "Run Scanner Check", "Diagnostic biobed arch calibrated — all sensors green",
        "Surgical Ring", "Dim Exam Ring", "Light Scanner Arch", "Sterile exam ring illuminated", "Exam ring in soft standby",
        "Spotless orbital clinic equipped with a curved diagnostic biobed scanner, pharmacy cold-drawers, and vital-sign scopes.",
    ),
    EnterableSpec(
        "hydroponics_lab", "Sector-SW Hydroponic Bay", "AEROPONIC GREENS • OXYGEN EXCHANGE",
        -1, 1, 1, 1, 0, 0, "avenue_x", "med_hydro", "clean_med", "green",
        "HYDRO BAY // NUTRIENT LOOP",
        ("O2 OUTPUT      : +142 L / MIN", "PH / EC        : 5.8 / 1.6 mS", "CROP           : BASIL & KALE", "> MIST AEROPONIC TOWERS"),
        "Trigger Nutrient Mist", "Fine nutrient mist pulsed across six grow-towers",
        "Grow Spectrum", "Soften Grow Bars", "Full-Spectrum Grow", "Photosynthetic grow-bars at peak output", "Grow-bars on dusk cycle",
        "Lush indoor conservatory lined with illuminated vertical aeroponic grow-towers, nutrient sight-tanks, and O2 monitors.",
    ),
    EnterableSpec(
        "capsule_hotel", "Transit Sleeper Pod Hostel", "BY-THE-ORBIT BUNKS • QUIET CABINS",
        -2, 1, 1, -1, 0, 0, "avenue_x", "hab_service", "warm_wood", "amber",
        "SLEEPER HOSTEL // CHECK-IN",
        ("VACANT PODS    : 6 OF 8 CLEAN", "RATE           : 14 CR / ORBIT", "LOCKERS        : SEALED", "> TEST POD READING LAMP"),
        "Check Pod Availability", "Pods B-01 through B-06 sanitized and ready",
        "Pod Nightlights", "Dim Berth Lamps", "Warm Berth Lamps", "Amber capsule reading sconces lit", "Capsule sconces dimmed",
        "Compact cassette-futuristic transit hostel with two-tier wood-lined sleeper pods, luggage lockers, and a check-in kiosk.",
    ),
    EnterableSpec(
        "laundromat", "Spin & Steam Hab Laundromat", "CENTRIFUGAL WASH • PRESS LOCKERS",
        -1, 2, 1, -1, 0, 0, "avenue_x", "hab_service", "clean_med", "cyan",
        "SPIN-STEAM // WASHER BANK",
        ("DRUMS 1-6      : STANDBY CLEAN", "WATER RECLAIM  : 98.6% CLOSED", "CYCLE TIME     : 12 MIN", "> PULSE DRUM RINSE TEST"),
        "Pulse Drum Cycle", "Centrifugal water-reclaim manifold primed",
        "Drum Portholes", "Turn Off Drum LEDs", "Light Washer Drums", "Six chrome washer portholes glowing cyan", "Washer drum lights off",
        "Neighborhood hab laundromat with six chrome-porthole centrifugal washers, a folding table, detergent dispenser, and bench.",
    ),
    EnterableSpec(
        "botanical_teahouse", "North Dome Zen Pavilion", "SUNKEN GARDEN • QUIET CONTEMPLATION",
        0, -2, 1, 1, 0, 0, "avenue_x", "med_hydro", "warm_wood", "green",
        "ZEN PAVILION // ENVIRONMENT",
        ("HUMIDITY       : 54% DEW-BALANCED", "CANOPY FILTER  : TAU-9 GOLDEN", "TEA SERVICE    : SENCHA", "> CHIME BRONZE WATER BELL"),
        "Sound Water Chime", "Resonant bronze bell echoed softly under the dome",
        "Garden Lanterns", "Dim Garden Glow", "Light Stone Lanterns", "Warm garden lanterns lit around the greenery", "Garden lanterns dimmed",
        "Serene botanical pavilion built around a sunken orbital planter garden, low hinoki tea tables, and warm stone lanterns.",
    ),
    EnterableSpec(
        "transit_archive", "Tau-9 Colonial Survey Library", "GEOLOGICAL CORES • READING CARRELS",
        1, -2, -1, 1, 0, 0, "avenue_x", "astro_science", "warm_wood", "amber",
        "SURVEY LIBRARY // INDEX",
        ("CATALOGUE      : 48,200 CHARTS", "TAU-9 RINGS    : SILICATE-RICH", "CARRELS        : OPEN ACCESS", "> CALL UP ORBITAL SURVEY 01"),
        "Load Survey Plate 01", "Projected first-expedition Tau-9 ring survey onto viewer",
        "Carrel Lamps", "Dim Reading Carrels", "Light Study Carrels", "Warm reading carrel lamps illuminated", "Study carrels dimmed",
        "Quiet research library with walnut study carrels, data-crystal readers, book stacks, and a backlit Tau-9 relief table.",
    ),
)


def lot_door_pose(spec: EnterableSpec) -> tuple[float, float, float, tuple[float, float, float, float]]:
    """
    Returns (door_x, door_z, door_yaw_deg, approach_rect_in_tile_frame) for `spec`
    inside its parent 80x80 tile!
    Building footprint is 11.6 x 11.6 m centered at (cx, cz):
      ix=0 -> |cx| = 13.6 (spans 7.8 .. 19.4)
      ix=1 -> |cx| = 30.2 (spans 24.4 .. 36.0)
    """
    cx = spec.qx * (13.6 if spec.ix == 0 else 30.2)
    cz = spec.qz * (13.6 if spec.iz == 0 else 30.2)
    half_w = 5.8

    if spec.face == "avenue_x":
        # Door is on the inner X face closest to x = 0 (at x = cx - qx * 5.8)
        door_x = cx - spec.qx * half_w
        door_z = cz
        if spec.qx > 0:
            # Building is at +X; door faces -X (onto x=0 avenue) -> local +Z must point (-1, 0, 0) -> rot_y = -90
            yaw = -90.0
            approach = (door_x - 2.2, door_x + 1.2, door_z - 0.85, door_z + 0.85)
        else:
            # Building is at -X; door faces +X -> local +Z must point (+1, 0, 0) -> rot_y = +90
            yaw = 90.0
            approach = (door_x - 1.2, door_x + 2.2, door_z - 0.85, door_z + 0.85)
    else:
        # Door is on the inner Z face closest to z = 0 (at z = cz - qz * 5.8)
        door_x = cx
        door_z = cz - spec.qz * half_w
        if spec.qz > 0:
            # Building is at +Z; door faces -Z (onto z=0 avenue) -> local +Z must point (0, 0, -1) -> rot_y = 180
            yaw = 180.0
            approach = (door_x - 0.85, door_x + 0.85, door_z - 2.2, door_z + 1.2)
        else:
            # Building is at -Z; door faces +Z -> local +Z must point (0, 0, +1) -> rot_y = 0
            yaw = 0.0
            approach = (door_x - 0.85, door_x + 0.85, door_z - 1.2, door_z + 2.2)

    return door_x, door_z, yaw, approach


def fmt_f(v: float) -> str:
    s = f"{v:.2f}"
    if s == "-0.00":
        return "0.00"
    if s.endswith(".00"):
        return s[:-1]
    return s


def fmt_v3(x: float, y: float, z: float) -> str:
    return f".{{ {fmt_f(x)}, {fmt_f(y)}, {fmt_f(z)} }}"


class IntBuilder:
    def __init__(self) -> None:
        self.lines: list[str] = []

    def raw(self, indent: int, text: str) -> None:
        self.lines.append((" " * indent) + text)

    def box(self, indent: int, w: float, h: float, d: float, pos: tuple[float, float, float], mat: str, rot: tuple[float, float, float] | None = None) -> None:
        r = f", .rot = {fmt_v3(*rot)}" if rot else ""
        self.raw(indent, f".{{ .shape = .{{ .box = .{{ .dim = {fmt_v3(w, h, d)} }} }}, .pos = {fmt_v3(*pos)}{r}, .material = .{mat} }},")

    def bevel(self, indent: int, w: float, h: float, d: float, bev: float, pos: tuple[float, float, float], mat: str, rot: tuple[float, float, float] | None = None) -> None:
        r = f", .rot = {fmt_v3(*rot)}" if rot else ""
        self.raw(indent, f".{{ .shape = .{{ .bevel_box = .{{ .dim = {fmt_v3(w, h, d)}, .bevel = {fmt_f(bev)} }} }}, .pos = {fmt_v3(*pos)}{r}, .material = .{mat} }},")

    def cyl(self, indent: int, r: float, h: float, sides: int, pos: tuple[float, float, float], mat: str, rot: tuple[float, float, float] | None = None, cup_wall: float = 0.0) -> None:
        rot_s = f", .rot = {fmt_v3(*rot)}" if rot else ""
        cup_s = f", .cup_wall = {fmt_f(cup_wall)}" if cup_wall > 0.0 else ""
        self.raw(indent, f".{{ .shape = .{{ .cylinder = .{{ .r = {fmt_f(r)}, .h = {fmt_f(h)}, .sides = {sides}{cup_s} }} }}, .pos = {fmt_v3(*pos)}{rot_s}, .material = .{mat} }},")

    def sphere(self, indent: int, rx: float, ry: float, rz: float, pos: tuple[float, float, float], mat: str) -> None:
        self.raw(indent, f".{{ .shape = .{{ .sphere = .{{ .radii = {fmt_v3(rx, ry, rz)}, .rings = 7, .sectors = 12 }} }}, .pos = {fmt_v3(*pos)}, .material = .{mat} }},")

    def torus(self, indent: int, major: float, minor: float, pos: tuple[float, float, float], mat: str, rot: tuple[float, float, float] | None = None, arc: float = 360.0) -> None:
        rot_s = f", .rot = {fmt_v3(*rot)}" if rot else ""
        arc_s = f", .arc_deg = {fmt_f(arc)}" if abs(arc - 360.0) > 0.1 else ""
        self.raw(indent, f".{{ .shape = .{{ .torus = .{{ .major = {fmt_f(major)}, .minor = {fmt_f(minor)}{arc_s}, .sides = 18, .tube_sides = 8 }} }}, .pos = {fmt_v3(*pos)}{rot_s}, .material = .{mat} }},")

    def tube(self, indent: int, pts: list[tuple[float, float, float]], r: float, mat: str) -> None:
        p_str = ", ".join(fmt_v3(*p) for p in pts)
        self.raw(indent, f".{{ .shape = .{{ .tube = .{{ .points = .{{ {p_str} }}, .r = {fmt_f(r)}, .sides = 6 }} }}, .material = .{mat} }},")

    def screen(self, indent: int, pos: tuple[float, float, float], rot: tuple[float, float, float], size: tuple[float, float], theme: str, mode: str, title: str, lines: list[str]) -> None:
        l_str = ", ".join(f'"{ln}"' for ln in lines)
        self.raw(
            indent,
            f".{{ .pos = {fmt_v3(*pos)}, .rot = {fmt_v3(*rot)}, .screen = .{{ .size = .{{ {fmt_f(size[0])}, {fmt_f(size[1])} }}, "
            f'.theme = .{theme}, .mode = .{mode}, .title = "{title}", .lines = .{{ {l_str} }} }} }},',
        )


def emit_workstation_rig(ib: IntBuilder, x: float, y: float, z: float, yaw: float, theme: str, title: str, lines: list[str]) -> None:
    """Spaceship.dfs-caliber CRT terminal rig: beveled monitor, screen, keyboard with keycap rows, mouse, desk lamp & coiled cable."""
    ib.raw(16, f".{{ .pos = {fmt_v3(x, y, z)}, .rot = {fmt_v3(0.0, yaw, 0.0)}, .children = .{{")
    # Monitor plinth + beveled CRT housing (facing local +Z)
    ib.bevel(20, 0.28, 0.06, 0.22, 0.01, (0.0, 0.03, -0.12), "dark_metal")
    ib.bevel(20, 0.56, 0.40, 0.30, 0.025, (0.0, 0.26, -0.12), "trim_metal")
    ib.bevel(20, 0.50, 0.34, 0.04, 0.01, (0.0, 0.26, 0.02), "dark_metal")
    ib.screen(20, (0.0, 0.26, 0.045), (0.0, 0.0, 0.0), (0.45, 0.29), theme, "terminal", title, lines)
    # Mechanical keyboard wedge + 3 sculpted keycap rows
    ib.bevel(20, 0.42, 0.03, 0.16, 0.008, (0.0, 0.018, 0.18), "trim_metal", rot=(6.0, 0.0, 0.0))
    ib.bevel(20, 0.36, 0.018, 0.03, 0.004, (0.0, 0.036, 0.13), "accent_brass")
    ib.bevel(20, 0.36, 0.018, 0.03, 0.004, (0.0, 0.033, 0.18), "wall_upper")
    ib.bevel(20, 0.32, 0.018, 0.03, 0.004, (0.0, 0.030, 0.23), "wall_upper")
    # Brass banker/articulated desk lamp + power tube
    ib.cyl(20, 0.07, 0.03, 10, (0.38, 0.015, -0.08), "accent_brass")
    ib.tube(20, [(0.38, 0.03, -0.08), (0.38, 0.34, -0.06), (0.28, 0.40, 0.04)], 0.012, "accent_brass")
    ib.bevel(20, 0.18, 0.06, 0.11, 0.015, (0.26, 0.40, 0.05), "accent_brass")
    ib.box(20, 0.14, 0.02, 0.08, (0.26, 0.368, 0.05), "lamp_emit")
    ib.raw(16, "}},")


def palette_materials(pal: str) -> str:
    palettes = {
        "warm_wood": """
        .floor_mat = .{ .albedo = .{ 0.42, 0.28, 0.18 }, .roughness = 0.38, .pattern = .wood, .pattern_scale = 0.9, .pattern_strength = 0.42 },
        .rug_mat = .{ .albedo = .{ 0.58, 0.26, 0.20 }, .roughness = 0.78, .sheen = 0.35, .pattern = .rug, .pattern_scale = 0.65, .pattern_strength = 0.65 },
        .wall_lower = .{ .albedo = .{ 0.34, 0.23, 0.15 }, .roughness = 0.44, .pattern = .wood, .pattern_scale = 0.7, .pattern_strength = 0.35 },
        .wall_upper = .{ .albedo = .{ 0.76, 0.72, 0.64 }, .roughness = 0.62, .pattern = .fabric, .pattern_scale = 0.8, .pattern_strength = 0.18 },
        .counter_mat = .{ .albedo = .{ 0.30, 0.20, 0.13 }, .roughness = 0.30, .clearcoat = 0.35, .pattern = .wood, .pattern_scale = 1.1, .pattern_strength = 0.40 },
        .upholstery = .{ .albedo = .{ 0.52, 0.24, 0.18 }, .roughness = 0.65, .sheen = 0.42, .pattern = .fabric, .pattern_scale = 1.4, .pattern_strength = 0.30 },""",
        "bazaar_brass": """
        .floor_mat = .{ .albedo = .{ 0.56, 0.44, 0.32 }, .roughness = 0.54, .pattern = .city_plaza, .pattern_scale = 0.65, .pattern_strength = 0.80 },
        .rug_mat = .{ .albedo = .{ 0.72, 0.34, 0.22 }, .roughness = 0.76, .sheen = 0.45, .pattern = .rug, .pattern_scale = 0.55, .pattern_strength = 0.75 },
        .wall_lower = .{ .albedo = .{ 0.58, 0.38, 0.26 }, .roughness = 0.56, .pattern = .hull_panel, .pattern_scale = 0.6, .pattern_strength = 0.25 },
        .wall_upper = .{ .albedo = .{ 0.80, 0.70, 0.56 }, .roughness = 0.64, .pattern = .fabric, .pattern_scale = 0.7, .pattern_strength = 0.22 },
        .counter_mat = .{ .albedo = .{ 0.44, 0.28, 0.18 }, .roughness = 0.36, .pattern = .wood, .pattern_scale = 1.0, .pattern_strength = 0.38 },
        .upholstery = .{ .albedo = .{ 0.22, 0.52, 0.54 }, .roughness = 0.68, .sheen = 0.45, .pattern = .fabric, .pattern_scale = 1.3, .pattern_strength = 0.32 },""",
        "guild_deco": """
        .floor_mat = .{ .albedo = .{ 0.26, 0.28, 0.32 }, .roughness = 0.26, .metallic = 0.18, .clearcoat = 0.40, .pattern = .checker, .pattern_scale = 0.9, .pattern_strength = 0.28 },
        .rug_mat = .{ .albedo = .{ 0.18, 0.30, 0.42 }, .roughness = 0.72, .sheen = 0.38, .pattern = .rug, .pattern_scale = 0.6, .pattern_strength = 0.55 },
        .wall_lower = .{ .albedo = .{ 0.24, 0.26, 0.30 }, .roughness = 0.36, .metallic = 0.48, .pattern = .hull_panel, .pattern_scale = 0.7, .pattern_strength = 0.28 },
        .wall_upper = .{ .albedo = .{ 0.62, 0.65, 0.70 }, .roughness = 0.48, .metallic = 0.15 },
        .counter_mat = .{ .albedo = .{ 0.22, 0.24, 0.28 }, .roughness = 0.24, .metallic = 0.52, .clearcoat = 0.45 },
        .upholstery = .{ .albedo = .{ 0.18, 0.26, 0.34 }, .roughness = 0.58, .sheen = 0.35, .pattern = .fabric, .pattern_scale = 1.2, .pattern_strength = 0.28 },""",
        "industrial": """
        .floor_mat = .{ .albedo = .{ 0.24, 0.26, 0.28 }, .roughness = 0.48, .metallic = 0.42, .pattern = .grid, .pattern_scale = 0.7, .pattern_strength = 0.38 },
        .rug_mat = .{ .albedo = .{ 0.84, 0.60, 0.14 }, .roughness = 0.48, .pattern = .hazard, .pattern_scale = 1.8, .pattern_strength = 0.48 },
        .wall_lower = .{ .albedo = .{ 0.30, 0.32, 0.35 }, .roughness = 0.44, .metallic = 0.58, .pattern = .hull_panel, .pattern_scale = 0.65, .pattern_strength = 0.36 },
        .wall_upper = .{ .albedo = .{ 0.46, 0.48, 0.50 }, .roughness = 0.46, .metallic = 0.42, .pattern = .hull_panel, .pattern_scale = 0.5, .pattern_strength = 0.28 },
        .counter_mat = .{ .albedo = .{ 0.34, 0.36, 0.40 }, .roughness = 0.34, .metallic = 0.68, .pattern = .brushed_metal, .pattern_scale = 0.8, .pattern_strength = 0.25 },
        .upholstery = .{ .albedo = .{ 0.28, 0.30, 0.32 }, .roughness = 0.62, .pattern = .fabric, .pattern_scale = 1.2, .pattern_strength = 0.25 },""",
        "clean_med": """
        .floor_mat = .{ .albedo = .{ 0.72, 0.76, 0.78 }, .roughness = 0.28, .clearcoat = 0.30, .pattern = .grid, .pattern_scale = 0.55, .pattern_strength = 0.22 },
        .rug_mat = .{ .albedo = .{ 0.26, 0.62, 0.58 }, .roughness = 0.52, .pattern = .grid, .pattern_scale = 0.8, .pattern_strength = 0.28 },
        .wall_lower = .{ .albedo = .{ 0.62, 0.68, 0.72 }, .roughness = 0.34, .metallic = 0.22, .pattern = .hull_panel, .pattern_scale = 0.7, .pattern_strength = 0.22 },
        .wall_upper = .{ .albedo = .{ 0.84, 0.87, 0.90 }, .roughness = 0.38 },
        .counter_mat = .{ .albedo = .{ 0.76, 0.80, 0.84 }, .roughness = 0.22, .metallic = 0.25, .clearcoat = 0.40 },
        .upholstery = .{ .albedo = .{ 0.24, 0.58, 0.64 }, .roughness = 0.48, .sheen = 0.25, .pattern = .fabric, .pattern_scale = 1.4, .pattern_strength = 0.22 },""",
        "neon_dark": """
        .floor_mat = .{ .albedo = .{ 0.14, 0.15, 0.20 }, .roughness = 0.32, .metallic = 0.35, .pattern = .grid, .pattern_scale = 0.85, .pattern_strength = 0.42 },
        .rug_mat = .{ .albedo = .{ 0.22, 0.16, 0.34 }, .roughness = 0.68, .sheen = 0.40, .pattern = .rug, .pattern_scale = 0.6, .pattern_strength = 0.65 },
        .wall_lower = .{ .albedo = .{ 0.16, 0.18, 0.24 }, .roughness = 0.38, .metallic = 0.52, .pattern = .hull_panel, .pattern_scale = 0.6, .pattern_strength = 0.34 },
        .wall_upper = .{ .albedo = .{ 0.22, 0.24, 0.32 }, .roughness = 0.44, .metallic = 0.38 },
        .counter_mat = .{ .albedo = .{ 0.20, 0.22, 0.28 }, .roughness = 0.26, .metallic = 0.62, .clearcoat = 0.45 },
        .upholstery = .{ .albedo = .{ 0.48, 0.18, 0.36 }, .roughness = 0.58, .sheen = 0.40, .pattern = .fabric, .pattern_scale = 1.3, .pattern_strength = 0.30 },""",
    }
    return palettes[pal]


def build_interior_dfs(spec: EnterableSpec) -> str:
    s = f"qtp_{spec.slug}"
    v_lights = f"{s}_lights"
    v_closed = f"{s}_closed"
    v_feat = f"{s}_feat"
    v_act = f"{s}_act"

    ib = IntBuilder()

    # --- 1. Interior Shell (11.0m wide x 10.8m deep, inset cleanly inside 11.6x11.6 exterior shell) ---
    ib.raw(8, '.{ .name = "interior_shell", .children = .{')
    # Finished floor + central runner carpet/grid
    ib.box(12, 11.0, 0.06, 10.8, (0.0, 0.03, -5.50), "floor_mat")
    ib.box(12, 3.6, 0.02, 7.6, (0.0, 0.065, -4.80), "rug_mat")
    # Coffered ceiling + structural ribs + overhead copper utility pipes
    ib.box(12, 11.0, 0.12, 10.8, (0.0, 3.96, -5.50), "wall_upper")
    for rz in (-2.4, -5.5, -8.6):
        ib.bevel(12, 10.8, 0.22, 0.32, 0.02, (0.0, 3.82, rz), "dark_metal")
        ib.box(12, 6.8, 0.06, 0.18, (0.0, 3.70, rz), "lamp_emit")
    ib.tube(12, [(-4.8, 3.62, -0.5), (-4.8, 3.62, -10.2), (4.8, 3.62, -10.2)], 0.055, "copper_mat")
    # Interior wainscot & upper lining on left (-5.42), right (+5.42), and back (-10.82) walls
    ib.box(12, 0.14, 1.35, 10.7, (-5.42, 0.68, -5.50), "wall_lower")
    ib.box(12, 0.12, 2.55, 10.7, (-5.43, 2.65, -5.50), "wall_upper")
    ib.box(12, 0.14, 1.35, 10.7, (5.42, 0.68, -5.50), "wall_lower")
    ib.box(12, 0.12, 2.55, 10.7, (5.43, 2.65, -5.50), "wall_upper")
    ib.box(12, 10.9, 1.35, 0.14, (0.0, 0.68, -10.82), "wall_lower")
    ib.box(12, 10.9, 2.55, 0.12, (0.0, 2.65, -10.83), "wall_upper")
    # Brass wainscot chair-rail around all 3 walls
    ib.box(12, 0.16, 0.06, 10.7, (-5.40, 1.36, -5.50), "accent_brass")
    ib.box(12, 0.16, 0.06, 10.7, (5.40, 1.36, -5.50), "accent_brass")
    ib.box(12, 10.9, 0.06, 0.16, (0.0, 1.36, -10.80), "accent_brass")
    # Interior doorway switch plates (right = door close, left = room lights)
    ib.bevel(12, 0.22, 0.32, 0.05, 0.01, (1.28, 1.22, -0.22), "dark_metal")
    ib.box(12, 0.10, 0.08, 0.02, (1.28, 1.25, -0.25), "feat_emit")
    ib.bevel(12, 0.22, 0.32, 0.05, 0.01, (-1.28, 1.22, -0.22), "dark_metal")
    ib.box(12, 0.10, 0.08, 0.02, (-1.28, 1.25, -0.25), "lamp_emit")
    ib.raw(8, "}},")

    # --- 2. Venue-Specific Architectural Furniture & Centerpiece Hardware ---
    ib.raw(8, '.{ .name = "venue_furnishings", .children = .{')
    term_pos = (3.35, 1.18, -7.85)
    term_norm = (-0.7, 0.0, 0.7)
    feat_pos = (0.0, 1.30, -6.20)

    if spec.layout == "customs_registry":
        # Long brass-railed service counter at z = -7.8, X-ray scanner arch on left, archive shelves on right
        ib.bevel(12, 7.6, 1.05, 0.95, 0.03, (0.0, 0.53, -7.80), "counter_mat")
        ib.bevel(12, 7.8, 0.08, 1.10, 0.02, (0.0, 1.08, -7.80), "accent_brass")
        emit_workstation_rig(ib, 2.2, 1.12, -7.80, 0.0, spec.screen_theme, spec.comp_title, list(spec.comp_lines[:3]))
        term_pos = (2.2, 1.32, -7.40)
        term_norm = (0.0, 0.0, 1.0)
        # Scanner archway / inspection portal on left (-3.2, z=-4.5)
        ib.bevel(12, 0.35, 2.45, 1.4, 0.03, (-4.1, 1.22, -4.5), "trim_metal")
        ib.bevel(12, 0.35, 2.45, 1.4, 0.03, (-2.3, 1.22, -4.5), "trim_metal")
        ib.bevel(12, 2.2, 0.35, 1.4, 0.03, (-3.2, 2.52, -4.5), "accent_brass")
        ib.box(12, 1.45, 0.08, 1.1, (-3.2, 2.32, -4.5), "feat_emit")
        feat_pos = (-3.2, 1.50, -4.5)
        # Right wall archive shelves / bonded cages
        for sy in (0.75, 1.55, 2.35):
            ib.box(12, 0.65, 0.06, 5.6, (4.95, sy, -4.6), "counter_mat")
            ib.bevel(12, 0.45, 0.42, 0.85, 0.02, (4.95, sy + 0.24, -3.4), "trim_metal")
            ib.bevel(12, 0.45, 0.42, 0.85, 0.02, (4.95, sy + 0.24, -5.6), "accent_brass")
        # Queue stanchions
        for sx in (-1.4, 1.4):
            ib.cyl(12, 0.04, 0.95, 8, (sx, 0.48, -5.6), "accent_brass")
        ib.tube(12, [(-1.4, 0.88, -5.6), (0.0, 0.76, -5.6), (1.4, 0.88, -5.6)], 0.022, "upholstery")

    elif spec.layout == "lounge_cafe":
        # Curved/L-shaped bar on right (+2.8, z=-5.5), copper espresso/broth boiler, 5 barstools, 3 cozy booths on left!
        ib.bevel(12, 1.05, 1.08, 6.2, 0.04, (2.85, 0.54, -5.8), "counter_mat")
        ib.bevel(12, 1.22, 0.08, 6.4, 0.02, (2.85, 1.10, -5.8), "accent_brass")
        # Back-bar bottle/vessel shelving + menu screen
        ib.box(12, 0.55, 2.6, 5.8, (5.05, 1.35, -5.8), "wall_lower")
        ib.screen(12, (4.74, 2.35, -5.8), (0.0, -90.0, 0.0), (2.2, 0.78), spec.screen_theme, "terminal", spec.comp_title, list(spec.comp_lines[:4]))
        # Copper steam boiler / simmering stock pots (centerpiece feature)
        ib.cyl(12, 0.34, 0.78, 14, (2.95, 1.52, -4.6), "copper_mat")
        ib.cyl(12, 0.24, 0.32, 12, (2.95, 1.30, -5.6), "copper_mat", cup_wall=0.02)
        ib.cyl(12, 0.24, 0.32, 12, (2.95, 1.30, -6.3), "trim_metal", cup_wall=0.02)
        ib.box(12, 0.48, 0.10, 1.6, (2.95, 1.15, -5.9), "feat_emit")
        ib.tube(12, [(2.95, 1.90, -4.6), (2.95, 3.60, -4.6), (4.8, 3.60, -4.6)], 0.045, "copper_mat")
        feat_pos = (2.65, 1.45, -4.6)
        # Workstation terminal at end of bar
        emit_workstation_rig(ib, 2.85, 1.14, -8.2, -90.0, spec.screen_theme, spec.comp_title, list(spec.comp_lines[:3]))
        term_pos = (2.35, 1.34, -8.2)
        term_norm = (-1.0, 0.0, 0.0)
        # Barstools
        for sz in (-3.6, -4.8, -6.0, -7.2):
            ib.cyl(12, 0.04, 0.74, 8, (1.85, 0.37, sz), "dark_metal")
            ib.cyl(12, 0.22, 0.08, 12, (1.85, 0.76, sz), "upholstery")
        # 2 Booth alcoves along left wall (-3.8)
        for bz in (-3.8, -7.6):
            ib.bevel(12, 1.8, 0.07, 1.1, 0.02, (-3.9, 0.74, bz), "counter_mat")
            ib.cyl(12, 0.07, 0.72, 10, (-3.9, 0.36, bz), "dark_metal")
            ib.cyl(12, 0.055, 0.11, 10, (-3.7, 0.83, bz - 0.15), "copper_mat", cup_wall=0.01)
            for sgn in (-0.95, 0.95):
                ib.bevel(12, 1.85, 0.46, 0.58, 0.03, (-3.9, 0.23, bz + sgn), "upholstery")
                ib.bevel(12, 1.85, 0.55, 0.16, 0.03, (-3.9, 0.68, bz + sgn * 1.22), "upholstery")

    elif spec.layout == "bazaar_emporium":
        # Central display/samovar/kiln island + left/right tiered apothecary & curio shelving + back appraisal counter
        ib.bevel(12, 2.4, 0.96, 2.4, 0.04, (0.0, 0.48, -5.4), "counter_mat")
        ib.cyl(12, 0.52, 1.15, 14, (0.0, 1.52, -5.4), "copper_mat")
        ib.torus(12, 0.58, 0.05, (0.0, 1.55, -5.4), "accent_brass", rot=(90.0, 0.0, 0.0))
        ib.sphere(12, 0.32, 0.32, 0.32, (0.0, 2.22, -5.4), "feat_emit")
        feat_pos = (0.0, 1.45, -4.1)
        # Left & right spice/vessel/tapestry shelves
        for sx in (-4.85, 4.85):
            for sy in (0.65, 1.45, 2.25):
                ib.box(12, 0.75, 0.06, 7.2, (sx, sy, -5.2), "counter_mat")
                for vz in (-2.6, -4.2, -5.8, -7.4):
                    ib.cyl(12, 0.16, 0.36, 10, (sx, sy + 0.21, vz), "copper_mat" if vz < -5.0 else "accent_brass", cup_wall=0.018)
        # Back merchant desk + terminal
        ib.bevel(12, 4.6, 1.02, 0.90, 0.03, (0.0, 0.51, -9.2), "counter_mat")
        emit_workstation_rig(ib, -1.1, 1.02, -9.2, 0.0, spec.screen_theme, spec.comp_title, list(spec.comp_lines[:3]))
        term_pos = (-1.1, 1.28, -8.8)
        term_norm = (0.0, 0.0, 1.0)

    elif spec.layout == "guild_exchange":
        # Monumental vault door / ticker wall at back (-10.4), conference/brokerage desk in center, vitrines on sides
        ib.cyl(12, 1.55, 0.32, 24, (0.0, 1.85, -10.55), "trim_metal", rot=(90.0, 0.0, 0.0))
        ib.torus(12, 1.58, 0.12, (0.0, 1.85, -10.42), "accent_brass")
        ib.torus(12, 0.52, 0.05, (0.0, 1.85, -10.32), "accent_brass")
        ib.box(12, 3.6, 0.12, 0.25, (0.0, 3.55, -10.45), "feat_emit")
        feat_pos = (0.0, 1.65, -9.6)
        # Twin wall-mounted ticker screens flanking the vault/emblem
        ib.screen(12, (-3.3, 2.25, -10.72), (0.0, 0.0, 0.0), (2.4, 1.15), spec.screen_theme, "telemetry", spec.comp_title, list(spec.comp_lines[:4]))
        ib.screen(12, (3.3, 2.25, -10.72), (0.0, 0.0, 0.0), (2.4, 1.15), spec.screen_theme, "oscilloscope", "HARMONIC INDEX", ["TAU-9 SPOT +1.8%", "VOLUME NOMINAL"])
        # Central walnut/bronze brokerage / council table + chairs
        ib.bevel(12, 2.2, 0.09, 4.4, 0.03, (0.0, 0.78, -5.4), "counter_mat")
        ib.bevel(12, 1.2, 0.74, 3.2, 0.03, (0.0, 0.37, -5.4), "dark_metal")
        for cz in (-3.9, -5.4, -6.9):
            for cx_s in (-1.55, 1.55):
                ib.bevel(12, 0.52, 0.08, 0.52, 0.02, (cx_s, 0.46, cz), "upholstery")
                ib.bevel(12, 0.08, 0.58, 0.50, 0.02, (cx_s + (0.24 if cx_s > 0 else -0.24), 0.76, cz), "upholstery")
        emit_workstation_rig(ib, 0.0, 0.83, -3.6, 0.0, spec.screen_theme, spec.comp_title, list(spec.comp_lines[:3]))
        term_pos = (0.0, 1.12, -3.2)
        term_norm = (0.0, 0.0, 1.0)

    elif spec.layout == "astro_science":
        # Central illuminated holo-orrery / planetary survey table + perimeter glass display vitrines
        ib.cyl(12, 1.55, 0.88, 20, (0.0, 0.44, -5.4), "counter_mat")
        ib.torus(12, 1.58, 0.06, (0.0, 0.90, -5.4), "accent_brass", rot=(90.0, 0.0, 0.0))
        # Animated brass orbital rings + Tau-9 glowing sphere
        ib.sphere(12, 0.34, 0.34, 0.34, (0.0, 1.62, -5.4), "feat_emit")
        ib.torus(12, 0.95, 0.025, (0.0, 1.62, -5.4), "accent_brass", rot=(72.0, 20.0, 0.0))
        ib.torus(12, 1.28, 0.020, (0.0, 1.62, -5.4), "trim_metal", rot=(108.0, -35.0, 0.0))
        feat_pos = (0.0, 1.35, -3.8)
        # 4 Illuminated glass display plinths on sides
        for px in (-3.9, 3.9):
            for pz in (-3.6, -7.2):
                ib.bevel(12, 0.95, 1.05, 0.95, 0.02, (px, 0.52, pz), "counter_mat")
                ib.box(12, 0.82, 0.85, 0.82, (px, 1.48, pz), "glass_pane")
                ib.sphere(12, 0.18, 0.24, 0.18, (px, 1.38, pz), "copper_mat")
        # Research console at back
        ib.bevel(12, 3.8, 0.82, 0.90, 0.03, (0.0, 0.41, -9.4), "counter_mat")
        emit_workstation_rig(ib, 0.0, 0.82, -9.4, 0.0, spec.screen_theme, spec.comp_title, list(spec.comp_lines[:3]))
        term_pos = (0.0, 1.12, -8.95)
        term_norm = (0.0, 0.0, 1.0)

    elif spec.layout == "workshop_tinker":
        # Heavy L-bench, CNC/gimbal test rig in center-back, coiled hoses on walls, nixie clock/oscilloscope bank
        ib.bevel(12, 1.1, 0.92, 6.8, 0.03, (-4.3, 0.46, -5.6), "counter_mat")
        ib.screen(12, (-5.28, 1.85, -4.4), (0.0, 90.0, 0.0), (1.5, 0.65), "nixie", "clock", "MASTER CHRONO", ["SYNC : LOCKED"])
        ib.screen(12, (-5.28, 1.85, -6.8), (0.0, 90.0, 0.0), (1.5, 0.65), spec.screen_theme, "oscilloscope", "BENCH SCOPE", ["RIPPLE < 2mV"])
        # Centerpiece gimbal / CNC / pressure test rig at (1.8, 0, -6.2)
        ib.bevel(12, 2.6, 0.95, 2.2, 0.04, (1.8, 0.48, -6.2), "dark_metal")
        ib.torus(12, 0.68, 0.05, (1.8, 1.65, -6.2), "accent_brass", rot=(25.0, 40.0, 0.0))
        ib.cyl(12, 0.22, 0.95, 12, (1.8, 1.45, -6.2), "copper_mat")
        ib.box(12, 2.2, 0.10, 0.18, (1.8, 2.45, -6.2), "feat_emit")
        ib.bevel(12, 2.4, 1.55, 0.22, 0.02, (1.8, 1.72, -7.15), "trim_metal")
        feat_pos = (0.4, 1.40, -6.2)
        # Coiled hoses on right wall + terminal desk
        for hz in (-3.2, -5.0):
            ib.torus(12, 0.38, 0.055, (5.22, 1.65, hz), "copper_mat", rot=(0.0, 90.0, 0.0))
        ib.bevel(12, 2.8, 0.86, 0.95, 0.03, (-1.6, 0.43, -9.4), "counter_mat")
        emit_workstation_rig(ib, -1.6, 0.86, -9.4, 0.0, spec.screen_theme, spec.comp_title, list(spec.comp_lines[:3]))
        term_pos = (-1.6, 1.15, -8.9)
        term_norm = (0.0, 0.0, 1.0)

    elif spec.layout == "arcade_rec":
        # 5 Sculpted retro CRT arcade cabinets along left & right walls + neon ceiling ribs + prize/token booth at back!
        cab_specs = [
            (-4.2, -3.4, 90.0, "cyan", "radar", "TAU-9 INTERCEPT"),
            (-4.2, -5.4, 90.0, "amber", "oscilloscope", "GRAV-SLING 89"),
            (-4.2, -7.4, 90.0, "green", "telemetry", "ASTEROID MINER"),
            (4.2, -4.4, -90.0, "nixie", "clock", "HYPER-PINBALL"),
            (4.2, -6.6, -90.0, "cyan", "radar", "SHIELD DEFENDER"),
        ]
        for cx_c, cz_c, cyaw, cthm, cmode, ctitle in cab_specs:
            ib.raw(12, f".{{ .pos = {fmt_v3(cx_c, 0.0, cz_c)}, .rot = {fmt_v3(0.0, cyaw, 0.0)}, .children = .{{")
            ib.bevel(16, 0.82, 1.92, 0.86, 0.03, (0.0, 0.96, 0.0), "dark_metal")
            ib.bevel(16, 0.84, 0.24, 0.92, 0.02, (0.0, 1.84, 0.06), "feat_emit")
            ib.bevel(16, 0.84, 0.08, 0.36, 0.02, (0.0, 0.98, 0.48), "accent_brass")
            ib.cyl(16, 0.02, 0.12, 8, (-0.18, 1.06, 0.48), "copper_mat")
            ib.sphere(16, 0.04, 0.04, 0.04, (-0.18, 1.13, 0.48), "feat_emit")
            ib.screen(16, (0.0, 1.38, 0.44), (-14.0, 0.0, 0.0), (0.66, 0.50), cthm, cmode, ctitle, ["INSERT TOKEN", "1P READY"])
            ib.raw(12, "}},")
        feat_pos = (-3.4, 1.40, -5.4)
        # Token counter at back
        ib.bevel(12, 3.8, 1.0, 0.95, 0.03, (0.0, 0.50, -9.2), "counter_mat")
        emit_workstation_rig(ib, 0.0, 1.0, -9.2, 0.0, spec.screen_theme, spec.comp_title, list(spec.comp_lines[:3]))
        term_pos = (0.0, 1.25, -8.7)
        term_norm = (0.0, 0.0, 1.0)

    elif spec.layout == "industrial_plant":
        # Twin towering copper/cryo toroidal stacks + overhead piping + operator control podium
        for sx in (-3.2, 3.2):
            ib.cyl(12, 1.05, 3.4, 16, (sx, 1.75, -6.8), "copper_mat")
            for ty in (0.9, 1.8, 2.7):
                ib.torus(12, 1.12, 0.09, (sx, ty, -6.8), "trim_metal", rot=(90.0, 0.0, 0.0))
            ib.box(12, 0.28, 2.2, 0.28, (sx + (-0.98 if sx > 0 else 0.98), 1.75, -6.8), "feat_emit")
            ib.torus(12, 0.28, 0.035, (sx + (-1.12 if sx > 0 else 1.12), 1.35, -6.8), "accent_brass", rot=(0.0, 90.0, 0.0))
        ib.tube(12, [(-3.2, 3.45, -6.8), (0.0, 3.65, -6.8), (3.2, 3.45, -6.8)], 0.14, "copper_mat")
        feat_pos = (-2.0, 1.40, -6.8)
        # Operator console facing the stacks/front
        ib.bevel(12, 3.4, 0.92, 1.0, 0.03, (0.0, 0.46, -3.8), "counter_mat")
        emit_workstation_rig(ib, 0.0, 0.92, -3.8, 0.0, spec.screen_theme, spec.comp_title, list(spec.comp_lines[:3]))
        term_pos = (0.0, 1.18, -3.3)
        term_norm = (0.0, 0.0, 1.0)

    elif spec.layout == "med_hydro":
        # Left & right aeroponic/botanical planter towers OR medbay cabinets + central biobed/zen garden feature
        if spec.slug == "medbay_clinic":
            ib.bevel(12, 1.25, 0.68, 2.45, 0.05, (0.0, 0.34, -5.6), "counter_mat")
            ib.bevel(12, 1.08, 0.14, 2.30, 0.04, (0.0, 0.74, -5.6), "upholstery")
            ib.torus(12, 1.05, 0.09, (0.0, 1.15, -6.2), "trim_metal", arc=180.0)
            ib.torus(12, 0.96, 0.04, (0.0, 1.15, -6.2), "feat_emit", arc=180.0)
        else:
            # Sunken/raised botanical planter island with lush greenery & grow ring
            ib.cyl(12, 1.65, 0.48, 18, (0.0, 0.24, -5.5), "accent_brass")
            ib.cyl(12, 1.48, 0.56, 18, (0.0, 0.28, -5.5), "foliage_mat")
            ib.sphere(12, 0.95, 1.35, 0.95, (0.0, 1.35, -5.5), "foliage_mat")
            ib.torus(12, 1.45, 0.05, (0.0, 2.85, -5.5), "feat_emit", rot=(90.0, 0.0, 0.0))
        feat_pos = (0.0, 1.35, -4.0)
        for sx in (-4.4, 4.4):
            for sz in (-3.6, -6.8):
                ib.cyl(12, 0.42, 2.8, 12, (sx, 1.45, sz), "foliage_mat" if spec.slug != "medbay_clinic" else "glass_pane")
                ib.box(12, 0.12, 2.6, 0.12, (sx + (-0.48 if sx > 0 else 0.48), 1.45, sz), "feat_emit")
        ib.bevel(12, 3.4, 0.88, 0.90, 0.03, (0.0, 0.44, -9.3), "counter_mat")
        emit_workstation_rig(ib, 0.0, 0.88, -9.3, 0.0, spec.screen_theme, spec.comp_title, list(spec.comp_lines[:3]))
        term_pos = (0.0, 1.16, -8.85)
        term_norm = (0.0, 0.0, 1.0)

    else:  # hab_service (capsule hotel / laundromat)
        for sx, rot_y in ((-4.3, 90.0), (4.3, -90.0)):
            for sz in (-3.4, -5.6, -7.8):
                if spec.slug == "laundromat":
                    ib.bevel(12, 0.95, 1.35, 1.15, 0.04, (sx, 0.68, sz), "wall_upper")
                    px = sx + (-0.49 if sx > 0 else 0.49)
                    ib.torus(12, 0.34, 0.045, (px, 0.78, sz), "trim_metal", rot=(0.0, 90.0, 0.0))
                    ib.cyl(12, 0.30, 0.04, 14, (px, 0.78, sz), "feat_emit", rot=(0.0, 0.0, 90.0))
                else:
                    # Two-tier sleeper capsule pod
                    ib.bevel(12, 1.35, 2.35, 1.95, 0.04, (sx, 1.18, sz), "counter_mat")
                    px = sx + (-0.66 if sx > 0 else 0.66)
                    for py in (0.62, 1.72):
                        ib.bevel(12, 0.08, 0.72, 1.65, 0.02, (px, py, sz), "upholstery")
                        ib.box(12, 0.06, 0.10, 0.45, (px, py + 0.28, sz), "feat_emit")
                _ = rot_y
        feat_pos = (-3.4, 1.15, -5.6)
        # Central folding table / bench + back check-in kiosk
        ib.bevel(12, 1.4, 0.76, 3.2, 0.03, (0.0, 0.38, -5.5), "counter_mat")
        ib.bevel(12, 3.2, 0.92, 0.90, 0.03, (0.0, 0.46, -9.3), "counter_mat")
        emit_workstation_rig(ib, 0.0, 0.92, -9.3, 0.0, spec.screen_theme, spec.comp_title, list(spec.comp_lines[:3]))
        term_pos = (0.0, 1.18, -8.85)
        term_norm = (0.0, 0.0, 1.0)

    ib.raw(8, "}},")

    comp_lines_zon = ",\n                ".join(f'"{ln}"' for ln in spec.comp_lines)
    pal_mats = palette_materials(spec.palette)
    feat_rgb = "0.35, 0.92, 1.0" if spec.screen_theme in ("cyan", "green") else "1.0, 0.72, 0.28"

    return f"""// =====================================================================================================
// {spec.title.upper()} // Quincy's Trading Post (Tile {spec.tx},{spec.tz})
//
// Stitched enterable building interior (`quincy_int_{spec.slug}.dfs`). Also playable standalone.
// FRAME  Local origin (0, 0, 0) = center of street-level entrance threshold on outer facade, y = 0 floor.
//        Local +Z points out onto the street; local -Z runs into the room (0 .. -10.8 m); +-X = +-5.4 m.
// =====================================================================================================
.{{
    .space = 1,
    .name = "Quincy // {spec.title}",
    .description = "{spec.description}",
    .time = .{{ .duration = 32.0, .loop = true }},

    .camera = .{{
        .mode = .walk,
        .seat_eye = .{{ 0.0, 1.58, -1.65 }},
        .target = .{{ 0.0, 1.42, -5.50 }},
        .distance = 3.0,
        .yaw = 0.0,
        .pitch = -3.0,
        .fov = 62.0,
        .far = 420.0,
        .walk_speed = 2.4,
        .bounds = .{{ -2.4, 2.4, -8.5, -0.30 }},
    }},

    .walkable = .{{
        .{{ -3.3, 3.3, -3.0, -0.45 }},
        .{{ -3.2, 3.2, -8.6, -6.8 }},
    }},

    .glances = .{{
        .{{ .name = "Centerpiece", .yaw = 0.0, .pitch = -4.0 }},
        .{{ .name = "Left Alcove", .yaw = 58.0, .pitch = -4.0 }},
        .{{ .name = "Right Alcove", .yaw = -58.0, .pitch = -4.0 }},
        .{{ .name = "Street Window", .yaw = 180.0, .pitch = -2.0 }},
    }},

    .vars = .{{
        .pulse = "0.5 + 0.5 * sin(t * tau / 4.0)",
        .{v_lights} = 1.0,
        .{v_closed} = 0.0,
        .{v_feat} = 1.0,
        .{v_act} = 0.0,
    }},

    .computers = .{{
        .{s}_comp = .{{
            .title = "{spec.comp_title}",
            .subtitle = "{spec.subtitle}",
            .theme = .{spec.screen_theme},
            .usage_guide = "{spec.description}",
            .lines = .{{
                {comp_lines_zon},
            }},
            .actions = .{{
                .{{
                    .label = "{spec.comp_action_label}",
                    .desc = "{spec.subtitle}",
                    .set_var = .{v_act},
                    .toast = "{spec.comp_action_toast}",
                    .close_on_exec = false,
                }},
            }},
        }},
    }},

    .controls = .{{
        .{{
            .name = "{s}_door_btn",
            .label = "Entrance Door",
            .toggle_var = .{v_closed},
            .runtime = true,
            .default_value = 0.0,
            .prompt = "Open Door",
            .off_prompt = "Close Door",
            .on_label = "Entrance • CLOSED",
            .off_label = "Entrance • OPEN",
            .toast_on = "Entrance doors slid shut",
            .toast_off = "Entrance doors open to street",
            .pos = .{{ 1.28, 1.22, -0.28 }},
            .normal = .{{ 0.0, 0.0, -1.0 }},
            .max_distance = 4.2,
        }},
        .{{
            .name = "{s}_lights_btn",
            .label = "Room Lights",
            .toggle_var = .{v_lights},
            .default_on = true,
            .prompt = "Turn Off Lights",
            .off_prompt = "Turn On Lights",
            .on_label = "Lights • ON",
            .off_label = "Lights • OFF",
            .toast_on = "Interior ceiling fixtures on",
            .toast_off = "Interior lights dimmed",
            .pos = .{{ -1.28, 1.22, -0.28 }},
            .normal = .{{ 0.0, 0.0, -1.0 }},
            .max_distance = 4.2,
        }},
        .{{
            .name = "{s}_terminal_btn",
            .computer = .{s}_comp,
            .label = "{spec.title} Console",
            .prompt = "Open Console",
            .instructions = "{spec.subtitle}",
            .pos = {fmt_v3(*term_pos)},
            .normal = {fmt_v3(*term_norm)},
            .max_distance = 4.8,
        }},
        .{{
            .name = "{s}_feat_btn",
            .label = "{spec.feature_label}",
            .toggle_var = .{v_feat},
            .default_on = true,
            .prompt = "{spec.feature_on_prompt}",
            .off_prompt = "{spec.feature_off_prompt}",
            .on_label = "{spec.feature_label} • ACTIVE",
            .off_label = "{spec.feature_label} • STANDBY",
            .toast_on = "{spec.feature_toast_on}",
            .toast_off = "{spec.feature_toast_off}",
            .pos = {fmt_v3(*feat_pos)},
            .max_distance = 5.0,
        }},
    }},

    .lights = .{{
        .{{ .name = "{s}_ceil", .pos = .{{ 0.0, 3.45, -5.2 }}, .color = .{{ 1.0, 0.88, 0.70 }}, .intensity = "1.85 * {v_lights}", .radius = 12.0 }},
        .{{ .name = "{s}_accent", .pos = {fmt_v3(feat_pos[0], 2.2, feat_pos[2])}, .color = .{{ {feat_rgb} }}, .intensity = "1.15 * {v_feat}", .radius = 7.5 }},
    }},

    .materials = .{{{pal_mats}
        .dark_metal = .{{ .albedo = .{{ 0.14, 0.16, 0.19 }}, .roughness = 0.36, .metallic = 0.72 }},
        .trim_metal = .{{ .albedo = .{{ 0.54, 0.57, 0.62 }}, .roughness = 0.28, .metallic = 0.78 }},
        .accent_brass = .{{ .albedo = .{{ 0.84, 0.64, 0.30 }}, .roughness = 0.25, .metallic = 0.86 }},
        .copper_mat = .{{ .albedo = .{{ 0.76, 0.46, 0.28 }}, .roughness = 0.28, .metallic = 0.82, .pattern = .brushed_metal, .pattern_scale = 0.8, .pattern_strength = 0.24 }},
        .foliage_mat = .{{ .albedo = .{{ 0.22, 0.56, 0.30 }}, .roughness = 0.68, .pattern = .foliage, .pattern_scale = 1.4, .pattern_strength = 0.45 }},
        .glass_pane = .{{ .albedo = .{{ 0.42, 0.66, 0.74 }}, .roughness = 0.10, .transmission = 0.48, .ior = 1.48 }},
        .lamp_emit = .{{ .albedo = .{{ 1.0, 0.90, 0.72 }}, .roughness = 0.20, .emission = "[2.1, 1.65, 1.05] * (0.12 + 0.88 * {v_lights})" }},
        .feat_emit = .{{ .albedo = .{{ {feat_rgb} }}, .roughness = 0.18, .emission = "[{feat_rgb}] * (0.15 + 1.85 * {v_feat})" }},
    }},

    .nodes = .{{
{chr(10).join(ib.lines)}
    }},
}}
"""


def main() -> None:
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    ws_dir = os.path.join(root, "workspaces")
    seen_lots: set[tuple[int, int, int, int, int, int]] = set()
    for spec in ENTERABLE_BUILDINGS:
        lot_key = (spec.tx, spec.tz, spec.qx, spec.qz, spec.ix, spec.iz)
        assert lot_key not in seen_lots, f"Duplicate lot {lot_key} for {spec.slug}"
        seen_lots.add(lot_key)
        out_path = os.path.join(ws_dir, f"quincy_int_{spec.slug}.dfs")
        src = build_interior_dfs(spec)
        with open(out_path, "w", encoding="utf-8") as f:
            f.write(src)
    print(f"Generated {len(ENTERABLE_BUILDINGS)} enterable building interiors in {ws_dir}/quincy_int_*.dfs")


if __name__ == "__main__":
    main()
