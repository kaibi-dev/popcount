# Popcount Engine Status (Build 27219645 / Game 58.2)

## Current Verified Baseline

Run the single authoritative gate:

```powershell
python tools/gate.py           # Arch + build + unit/protocol tests + 305 core replays (~7s warm)
python tools/gate.py --fast    # Build + unit tests + arch budgets only (~0.4s warm)
python tools/gate.py --dev     # Skip LLVM ReleaseFast build for fast edit-loop iteration
python tools/gate.py --full    # All 19 suites / 415 complete captures in one LPT process (~10.5s replay)
python tools/gate.py --cross   # Parallel x86_64-linux-gnu, aarch64-linux-gnu, aarch64-macos cross-compile
```

| Suite | Verified Result | Scope |
| --- | ---: | --- |
| `strict` (PCAT 117) | **54 / 54 (100%)** | All 54 complete Round-500 Cubism internal-level captures (all 27 base tower families) |
| `parity_v2` (PCAT 117) | **12 / 12 (100%)** | Psi hero (r500 & lvl 20 r60–63), multi-tower buff pairs (Alch+Ninja, Shinobi, Drums overlap, Village MIB, Sniper/Dart target+upgrade), uncovered singles |
| `parity_v3` (PCAT 117) | **15 / 15 (100%)** | 10 mid-round active abilities (Psi Blast/Scream, CTA+Homeland, Overclock, Sabo/Grand Sabo, Phoenix/WLP, Spike Storm, Snowstorm/AZ, Glue Strike/Storm, Ground Zero/Tsar, First Strike), 4 multi-tower synergies (Poplust+AoW, Sub Commander+Flagship, Primary Mentoring, Permabrew+GM), and mid-round aim/target/upgrade/ability micro |
| `parity_v4_heroes` (PCAT 117) | **7 / 7 (100%)** | Level-20 CHIMPS heroes + all active abilities: `ObynGreenfoot`, `StrikerJones`, `Gwendolin`, `PatFusty`, `CaptainChurchill`, `Quincy`, `Benjamin` |
| `parity_v4_hard` (PCAT 117) | **8 / 8 (100%)** | Hard Standard + live Monkey Knowledge: Benjamin economy/Bank Hack, BRF/Banana Central/Central Market/MWS, Bank+IMF Loan+`collect`, Mid-round Selling+Favored Trades, Trade Empire, Supply Drop/Elite Sniper/Support Chinook crates & planes, Sun Temple/TSG sacrifices, Lives leak+Mana Shield+Bomb Blitz |
| `parity_v6` (PCAT 117) | **14 / 14 (100%)** | All 10 remaining level-20 heroes (`Adora`, `Geraldo`, `Corvus`, `AdmiralBrickell`, `Silas`, `Sauda`, `Etienne`, `Ezili`, `Rosalia`, `DanDMonke` — **18/18 BTD6 heroes verified**), Dart/Boomerang/Buccaneer Paragons, and `PoD`/`Energizer`/`Ultraboost`/`Total Transformation` |
| `parity_v7` (PCAT 117) | **16 / 16 (100%)** | **All 7/7 BTD6 Bosses** (`Bloonarius`, `Lych`, `Vortex`, `Dreadbloon`, `Phayze`, `Blastapopoulos`, `Diamondback`), **all 7 remaining Paragons** (`Ninja`, `Ace`, `Wizard`, `Engineer`, `Sub`, `SpikeFactory`, `TackShooter` — **10/10 Paragons verified**), high-tier Temple/TSG sacrifices (golden blades, Spectres, SunAvatarMini), and BeastHandler 3× merge + T5 Giganotosaurus + Giant Condor pet reposition |
| `parity_v8` (PCAT 117) | **8 / 8 (100%)** | Complex maps (`Workshop` dual paths, `Cornfield` LOS/obstacles, `Sanctuary` moving platforms) and game modes (`Impoppable`, `AlternateBloonsRounds`, `DoubleMoabHealth`, `HalfCash`, `Reverse`) under all **43 exact exported live Monkey Knowledge IDs** |
| `parity_v9a` (PCAT 117) | **19 / 19 (100%)** | **All 7/7 Elite T5 Bosses** + Elite T1 Bloonarius, **7 more maps** (`Geared`, `MuddyPuddles`, `BloodyPuddles`, `FloodedValley`, `Encrypted`, `Ravine`, `GlacialTrail`), **3 more modes** (`PrimaryOnly`, `MilitaryOnly`, `MagicOnly`), and continuous Freeplay `R101–104` |
| `parity_v9b` (PCAT 117) | **8 / 8 (100%)** | **All 145/145 Monkey Knowledge** (`--knowledge all` combat incl. Wingmonkey, Door Gunner, Cross the Streams, Cold Front, Healthy Bananas), **all 14/14 Standard Powers** (incl. `SuperMonkeyStorm`, `PortableLake`, `Pontoon`, `TechBot` `link`/`ambush`, `BananaFarmer`), Geraldo ground turrets (`ShootyTurret`, `CreepyIdol`, `GenieBottle`), full 50k Temple, and genuine R61→R62 **Vengeful True Sun God (VTSG)** |
| `parity_v10` (PCAT 117) | **26 / 26 (100%)** | **All 26/26 non-Farm Tier-5 tower-family crosspath triples (78 Tier-5 crosspaths)** across every single BTD6 combat/support family |
| `parity_v11` (PCAT 117) | **16 / 16 (100%)** | Close-range **Dark Vengeful Adora + VTSG + Dark abilities**, max-merged **`500` Megalodon + `005` Pouakai** T5 BeastHandlers, `Easy/Easy` mode, **Workshop** `ReverseMotor` + `PowerCore` (`gizmo`), **Cornfield / Encrypted / Polyphemus / `#ouch`** removables (`remove`), and **10 more scripted/Expert maps** (`OneTwoTree`, `CoveredGarden`, `Erosion`, `BloonariusPrime`, `AncientPortal`, `TrickyTracks`, `DarkDungeons`, `Polyphemus`, `#ouch`, `Quad`) |
| `strict_legacy116` (PCAT 116) | **47 / 54** | Legacy PCAT 116 backward-compatibility check (7 known legacy schema failures) |
| `alltimers` | **30 / 30** | Original 30 trace/frame regressions |
| `age104` | **30 / 30** | Same 30 cases on rebuilt catalogs |
| `extratimers` | **2 / 2** | Detailed round-61 Cubism & Logs recordings |
| `extendedtimers` | **4 / 4** | Detailed round-100 same-seed follow-ups (6.75 GB raw JSONL) |
| `late` (`boundaries`) | **72 / 72** | Isolated late-round starts up to round 500 |
| `late_frames` | **27 / 27** | Detailed late-round frame captures |

## Whole-Engine Parity Coverage Summary

| BTD6 Engine Dimension | Live-Verified at `internal` | Notes |
| --- | ---: | --- |
| **Base Tower Families & Tier-5 Paths** | **27 / 27 families · 100% T5 paths** | Every tower family, all 78 non-Farm T5 crosspaths, BananaFarm T5s (`parity_v4_hard`), and all 3 max-merged BeastHandler T5s (`500` Megalodon, `050` Giganotosaurus, `005` Pouakai) |
| **Heroes (Level 20 + Abilities)** | **18 / 18 (100%)** | Every hero in Game 58.2 verified via private-clone `--hero` captures (incl. Geraldo ground turrets `ShootyTurret`/`CreepyIdol`/`GenieBottle` and close-range **Dark Vengeful Adora** + Dark abilities) |
| **Paragons** | **10 / 10 (100%)** | Dart, Boomerang, Buccaneer, Ninja, Ace, Wizard, Engineer, Sub, SpikeFactory, TackShooter (incl. cash-slider investment, degree calculation, sub-towers, and sacrifice timing) |
| **Boss Encounters** | **7 / 7 Normal T1 + 7 / 7 Elite T5 (100%)** | `Bloonarius`, `Lych`, `Vortex`, `Dreadbloon`, `Phayze`, `Blastapopoulos`, `Diamondback` (skulls, segments, reflection, camo, heat, Lych Soul, Elite T5 encounters) |
| **Standard Powers** | **14 / 14 (100%)** | `SuperMonkeyStorm`, `MonkeyBoost`, `Thrive`, `TimeStop`/`DartTime`, `CashDrop`, `RoadSpikes`, `GlueTrap`, `MoabMine`, `CamoTrap`, `BananaFarmer`, `Pontoon`, `PortableLake`, `TechBot` (`link`/`ambush`), `EnergisingTotem` |
| **Monkey Knowledge** | **145 / 145 (`--knowledge all`)** | Full 145-ID `--knowledge all` live-verified across combat, pricing, cooldowns, Door Gunner, Wingmonkey, Cross the Streams, Cold Front, and genuine VTSG + Dark Vengeful Adora |
| **Game Modes & Freeplay** | **12 modes + Freeplay `R101–104`** | `Easy/Easy`, `Medium/Medium`, `Hard/Hard`, `Hard/Clicks` (CHIMPS), `Hard/Impoppable`, `Hard/AlternateBloonsRounds`, `Hard/DoubleMoabHealth`, `Hard/HalfCash`, `Medium/Reverse`, `PrimaryOnly`, `MilitaryOnly`, `MagicOnly`, continuous Freeplay |
| **Maps & Map Mechanics** | **24 maps + Gizmos + Removables** | `Cubism`, `Logs`, `DarkCastle`, `Cornfield` (`remove`), `Chutes`, `Workshop` (`gizmo` ReverseMotor + PowerCore), `Sanctuary`, `Geared`, `MuddyPuddles`, `BloodyPuddles`, `FloodedValley`, `Encrypted` (`remove`), `Ravine`, `GlacialTrail`, `OneTwoTree`, `CoveredGarden`, `Erosion`, `BloonariusPrime`, `AncientPortal`, `TrickyTracks`, `DarkDungeons`, `Polyphemus` (`remove`), `#ouch` (`remove`), `Quad` |

## Architecture & Performance Scoreboard

| Metric | Pre-Refactor (`093f29b`) | Current (`main`) | Change |
| --- | ---: | ---: | --- |
| `World` SCC cycle size | 116 files | **13 files** | **-88.8%** (`catalog/`, `assets/`, `ingest/`, `combat/`, `bloons/`, `boss/`, `economy/`, `maps/`, `powers/` all 0) |
| `model.Attack` flat fields | 191 fields | **69 fields** | **-63.9%** (129+ tagged `AttackBehavior` variants, 64 B union, O(1) presence bitmask) |
| `World` fields & scheduling | 96 fields, 5-stream merge | **94 fields, unified `ProcessList`** | Locked creation-ordered `ProcessList` + dense process-effect arrays |
| Cross-platform math & builds | Windows `ucrtbase` only | **Pure-Zig UCRT-exact f32 (0 ULP)** | Bit-exact on `x86_64-windows`, `x86_64-linux-gnu`, `aarch64-linux-gnu`, `aarch64-macos` |
| Full replay gate (19 suites, 415 captures) | ~420.7s (266 cases) | **10.47s replay** | **40.2× faster** (PEVD v2 lossless cache + integer-ID borrowed verification + LPT) |
| Sim throughput (`logs-reference`, 12×12) | 1.49M ticks/s | **5.78M ticks/s** (1.11M 1T) | **3.88× faster** (96,365× 60Hz realtime; hash `7a4d9c8a15a464bb`; load **1.48–1.50ms**) |
| Live BTD6 head-to-head (8 real workloads) | — | **12×–32× (1T) / 63×–172× (12T)** | **22.0× geomean 1T / 114× geomean 12T** vs native headless `UnityToSimulation.Simulate()` |
| `assemble` (`dev117.pcat`, 5.72 MB) | 5.15s | **0.54s internal (0.59s wall)** | **9.5× faster** (parallel projection + parallel `profiles.zig` + canonical digest + SIMD grid) |
| ReleaseFast `zig build cli` & 3-target cross | >362.8s timeout / 358.4s cross | **72.3s cold / 42.1s cross** | **>5.0× / 8.5× faster** (4 parallel LLVM `.o` units incl. shared `archive`, 0 cold→sim imports) |

## Remaining Niche Edge Cases (Optional Deep-Tail Follow-Ups)
- **Additional niche game modes (`Deflation`, `Apopalypse`):** Engine support is already implemented (`native/sim/overlap.zig`, `native/assets/rules.zig`); live captures only need dismissing their initial mode-rules dialogs before snapshot capture.
