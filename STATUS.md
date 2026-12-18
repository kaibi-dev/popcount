# Popcount Engine Status (Build 27219645 / Game 58.2)

## Current Verified Baseline

Run the single authoritative gate:

```powershell
python tools/gate.py           # Arch + build + unit tests + 183 core replays (~6.4s warm total; ~4.9s replay)
python tools/gate.py --fast    # Build + unit tests + arch budgets only (~0.4s warm)
python tools/gate.py --dev     # Skip LLVM ReleaseFast build for fast edit-loop iteration
python tools/gate.py --full    # All 10 suites / 293 replays in one LPT process (~13.6s warm total; ~11.6s replay)
python tools/gate.py --cross   # Parallel x86_64-linux-gnu, aarch64-linux-gnu, aarch64-macos cross-compile (~58s)
```

| Suite | Verified Result | Warm ReleaseFast Span | Scope |
| --- | ---: | ---: | --- |
| `strict` (PCAT 117) | **54 / 54 (100%)** | **0.78s** standalone (was 27.3s) | All 54 complete Round-500 Cubism internal-level captures |
| `parity_v2` (PCAT 117) | **12 / 12 (100%)** | **0.82s** standalone | Psi hero (r500 & lvl 20 r60–63), multi-tower buff pairs (Alch+Ninja, Shinobi, Drums overlap, Village MIB, Sniper/Dart target+upgrade), uncovered singles |
| `parity_v3` (PCAT 117) | **15 / 15 (100%)** | **1.06s** standalone | 10 mid-round active abilities (Psi Blast/Scream, CTA+Homeland, Overclock, Sabo/Grand Sabo, Phoenix/WLP, Spike Storm, Snowstorm/AZ, Glue Strike/Storm, Ground Zero/Tsar, First Strike), 4 multi-tower synergies (Poplust+AoW, Sub Commander+Flagship, Primary Mentoring, Permabrew+GM), and mid-round aim/target/upgrade/ability micro |
| `strict_legacy116` (PCAT 116) | **47 / 54** | **3.02s** batch span (was 21.9s) | Legacy PCAT 116 backward-compatibility check |
| `alltimers` | **30 / 30** | **4.85s** batch span (was 37.1s) | Original 30 trace/frame regressions |
| `age104` | **30 / 30** | **5.81s** standalone (was 41.4s) | Same 30 cases on rebuilt catalogs |
| `extratimers` | **2 / 2** | **1.40s** standalone (was 23.1s) | Detailed round-61 Cubism & Logs recordings |
| `extendedtimers` | **4 / 4** | **11.61s** batch span (was 232.4s) | Detailed round-100 same-seed follow-ups (6.75 GB raw JSONL) |
| `late` (`boundaries`) | **72 / 72** | **0.81s** standalone (was 7.3s) | Isolated late-round starts up to round 500 |
| `late_frames` | **27 / 27** | **0.85s** standalone (was 30.1s) | Detailed late-round frame captures |

## Architecture & Performance Scoreboard

| Metric | Pre-Refactor (`093f29b`) | Current (`2e990c2`) | Change |
| --- | ---: | ---: | --- |
| `World` SCC cycle size | 116 files | **13 files** | **-88.8%** (`catalog/`, `assets/`, `ingest/`, `combat/`, `bloons/`, `boss/`, `economy/`, `maps/`, `powers/` all 0) |
| `model.Attack` flat fields | 191 fields | **69 fields** | **-63.9%** (129+ tagged `AttackBehavior` variants, 64 B union, O(1) presence bitmask) |
| `World` fields & scheduling | 96 fields, 5-stream merge | **94 fields, unified `ProcessList`** | Locked creation-ordered `ProcessList` + dense process-effect arrays |
| Cross-platform math & builds | Windows `ucrtbase` only | **Pure-Zig UCRT-exact f32 (0 ULP)** | Bit-exact on `x86_64-windows`, `x86_64-linux-gnu`, `aarch64-linux-gnu`, `aarch64-macos` |
| Full replay gate (293 cases, 13.55 GB JSONL) | ~420.7s (266 cases) / 854s dev | **11.64s replay (13.63s total)** | **36.1× faster** (PEVD v2 lossless 768 MB cache + multiset matching + single-process LPT) |
| Default core gate (183 cases) | ~80s (156 cases) | **4.88s replay (6.42s total)** | **~12.5× faster** (`[build+unit]` **0.43s** warm) |
| Sim throughput (`logs-reference`, 12 lanes) | 330k / 1.49M ticks/s | **690k / 3.12M ticks/s** | **2.09× faster** (hash `7a4d9c8a15a464bb`; catalog load **2.08ms**, **7.2×**) |
| `assemble` (`dev117.pcat`, 5.71 MB) | 5.15s | **1.05s** | **4.90× faster** (parallel projection + canonical digest + SIMD grid, byte-identical SHA-256) |
| ReleaseFast `zig build cli` & 3-target cross | >362.8s timeout / 358.4s cross | **90.22s cold (~60s inc) / 58.4s cross** | **4.0× / 6.1× faster** (3 parallel LLVM `.o` units, 0 cold→sim imports, hot IR -81% bytes) |
| Complete live-game captures passing | 41 / 54 (13 failures) | **293 / 293 (0 failures)** | **+27 new V2+V3 hero/ability/multi-tower cohorts**, 0 failures remaining |

## Parity V2 & V3 Fixes Landed (`cace340`, `5f505e3`, `7265d3d`, `6c76372`, `8110076`)

- **Mid-round timed actions & active abilities:** Added `during` mid-round replay and `(tower, name)` ability resolution (`7265d3d`, `ff0187f`), tower-scoped `ActivateAttack` scheduling (`0x1129860`, `0x112a930`), fractional volley RNG sequencing (`0x00f42d40`, `0x00fb5840`), summoned `Phoenix`/`LordPhoenix` child lifecycle & detached-shot ownership (`0x01121710`, `0x00fb3260`), per-child `AddPoppedCash` float staging for planes & orbiting children (`0x00d08c40`, `0x00bfc570`), and First Strike Instant expiry/trajectory (`0xfac0c0`, `0xfe79d0`, `0xfca970`, `0xfc6540`).
- **Status, Wind, Slow & Psi parity:** Psi first-child health & `Mutable.ProcessMute` expiry (`0x13081A0`, `0xFF96F0`), `MoveWithWind` process ordering, split inheritance & off-track seeker grid fallback (`0x135A3E0`, `0x135A620`, `0x1309FB0`), Sabotage cast-relative duration (`0x010045e0`), overlapping Snowstorm zones & freeze immunity (`0x01362320`, `0x029ab3a0`, `0x00fe4020`), and Glue Storm cascading mutation priority (`0x01508030`, `0x01277880`).
- **Multi-tower supports, targeting & precision:** Shinobi delayed zone & duplicate-name pierce (`0x10CE610`, `0x10BAD90`), supported crit lifetime (`0xF96120`, `0x10A3210`), knockback entrance threshold (`0x12F28A0`), Poplust/Avatar of Wrath single-path `damageUsed` momentum (`0x1045600`, `0x12f43d0`, `0x1308e40`), Advanced Intel shared sight (`0x11153e0`, `0x1130850`), Primary Mentoring projectile speed & cluster target refresh (`0x10ad450`, `0x1550300`), and Mortar/Dartling `randomOffset` & reload-rotation precision (`0x1287b90`, `0x111d130`).

## Next Frontier for Full 1:1 Parity (V4 Candidates)

All **293** real-game recordings across all 10 suites pass (**100%** of complete captures). Remaining untested BTD6 surfaces for V4 live captures:
1. **Additional Heroes:** Geraldo (shop items), Corvus (spells/mana), Adora (Blood Sacrifice/Sun God), Brickell (Naval Tactics/Mega Mine), Silas, Benjamin, Ezili, Pat Fusty, Etienne, Sauda, Rosalia.
2. **Hard Standard / Economy & Selling:** Banana Farms (top/mid Bank+IMF/bottom Marketplace), mid-round tower selling, lives leak & Mana Shield, Monkey Knowledge.
3. **Endgame / Special Rules:** Paragons (degree calculation + paragon abilities), True Sun God / VTSG sacrifices, Boss encounters, and stalling holdouts (`Druid-502`, `Glue-205`, `Sniper-520` with `--record-limit 1000000`).
