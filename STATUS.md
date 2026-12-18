# Popcount Engine Status (Build 27219645 / Game 58.2)

## Current Verified Baseline

Run the single authoritative gate:

```powershell
python tools/gate.py           # Arch + build + 296 unit tests + 236 core replays (~6s warm)
python tools/gate.py --fast    # Build + unit tests + arch budgets only (~0.4s warm)
python tools/gate.py --dev     # Skip LLVM ReleaseFast build for fast edit-loop iteration
python tools/gate.py --full    # All 15 suites / 346 complete captures in one LPT process (~9.6s replay, ~10.9s total)
python tools/gate.py --cross   # Parallel x86_64-linux-gnu, aarch64-linux-gnu, aarch64-macos cross-compile (~58s)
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
| `parity_v8` (PCAT 117) | **8 / 8 (100%)** | Complex maps (`Workshop` dual paths, `Cornfield` LOS/obstacles, `Sanctuary` moving platforms) and all remaining game modes (`Impoppable`, `AlternateBloonsRounds`, `DoubleMoabHealth`, `HalfCash`, `Reverse`) under all **43 exact exported live Monkey Knowledge IDs** |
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
| **Base Tower Families** | **27 / 27 (100%)** | Every tower family including `BeastHandler`, `Bloonscrapper`, `Desperado`, `Mermonkey`, `Skywarden`, `BananaFarm`, `MonkeyVillage` |
| **Heroes (Level 20 + Abilities)** | **18 / 18 (100%)** | Every hero in Game 58.2 verified via private-clone `--hero` captures (all 18 compile under `--knowledge all`) |
| **Paragons** | **10 / 10 (100%)** | Dart, Boomerang, Buccaneer, Ninja, Ace, Wizard, Engineer, Sub, SpikeFactory, TackShooter (incl. cash-slider investment, degree calculation, sub-towers, and sacrifice timing) |
| **Boss Encounters** | **7 / 7 (100%)** | `Bloonarius`, `Lych`, `Vortex`, `Dreadbloon`, `Phayze`, `Blastapopoulos`, `Diamondback` (round 40–41 encounters, auto-start next round, skulls, segments, reflection, camo, heat, Lych Soul) |
| **Game Modes** | **8 / 8 core modes** | `Hard/Clicks` (CHIMPS), `Hard/Hard`, `Medium/Medium`, `Hard/Impoppable`, `Hard/AlternateBloonsRounds`, `Hard/DoubleMoabHealth`, `Hard/HalfCash`, `Medium/Reverse` |
| **Maps** | **7 maps** | `Cubism`, `Logs`, `DarkCastle`, `Cornfield`, `Chutes`, `Workshop`, `Sanctuary` (multi-lane, LOS, moving platforms, dual paths) |
| **Monkey Knowledge** | **43 / 43 live profile IDs** | Automatically exported in `host.json` (`acquiredKnowledge`); full 145-ID `--knowledge all` compiles cleanly across all 18 heroes |

## Architecture & Performance Scoreboard

| Metric | Pre-Refactor (`093f29b`) | Current (`main`) | Change |
| --- | ---: | ---: | --- |
| `World` SCC cycle size | 116 files | **13 files** | **-88.8%** (`catalog/`, `assets/`, `ingest/`, `combat/`, `bloons/`, `boss/`, `economy/`, `maps/`, `powers/` all 0) |
| `model.Attack` flat fields | 191 fields | **69 fields** | **-63.9%** (129+ tagged `AttackBehavior` variants, 64 B union, O(1) presence bitmask) |
| `World` fields & scheduling | 96 fields, 5-stream merge | **94 fields, unified `ProcessList`** | Locked creation-ordered `ProcessList` + dense process-effect arrays |
| Cross-platform math & builds | Windows `ucrtbase` only | **Pure-Zig UCRT-exact f32 (0 ULP)** | Bit-exact on `x86_64-windows`, `x86_64-linux-gnu`, `aarch64-linux-gnu`, `aarch64-macos` |
| Full replay gate (15 suites, 346 captures) | ~420.7s (266 cases) | **8.23s replay (9.47s total)** | **51.1× faster** (PEVD v2 lossless 875 MB cache + integer-ID borrowed verification + LPT) |
| Sim throughput (`logs-reference`, 12×12) | 1.49M ticks/s | **3.80M ticks/s** (907k 1T) | **2.55× faster** (63,369× 60Hz realtime; hash `7a4d9c8a15a464bb`; load **1.55–1.74ms**, **~9×**) |
| Live BTD6 head-to-head (8 real workloads) | — | **12×–32× (1T) / 63×–172× (12T)** | **22.0× geomean 1T / 114× geomean 12T** vs native headless `UnityToSimulation.Simulate()` |
| `assemble` (`dev117.pcat`, 5.72 MB) | 5.15s | **0.54s internal (0.59s wall)** | **9.5× faster** (parallel projection + parallel `profiles.zig` + canonical digest + SIMD grid) |
| ReleaseFast `zig build cli` & 3-target cross | >362.8s timeout / 358.4s cross | **72.3s cold / 42.1s cross** | **>5.0× / 8.5× faster** (4 parallel LLVM `.o` units incl. shared `archive`, 0 cold→sim imports) |

## Remaining Niche Edge Cases (Optional Deep-Tail Follow-Ups)
- **Geraldo ground-tower placement in observer:** `UnityToSimulation.PurchaseGeraldoItem_Impl` (`0x7e10d0`) activates item behaviors without invoking the UI tower-placement path for `ShootyTurret`/`CreepyIdol`/`GenieBottle` (consumables + `BottleHotSauce` are live-verified; ground turrets need a dedicated observer placement hook).
- **Later-tier Bosses (T2–T5 / Elite) & VTSG (`There Can Be Only One`):** T1 normal Bosses (7/7) and Sun Temple/TSG sacrifices are live-verified; Elite T5 skulls, VTSG dark-mode Adora, and remaining map scripts (`Geared`, `MuddyPuddles`, `Encrypted`, `Ravine`, `Apopalypse`, `Deflation`, active Powers) can be added incrementally with the exact same pipeline.
