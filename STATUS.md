# Popcount Engine Status (Build 27219645 / Game 58.2)

## Current Verified Baseline

Run the single authoritative gate:

```powershell
python tools/gate.py           # Build + unit tests + arch budgets + 183 core replays (alltimers, late, strict, parity_v2, parity_v3)
python tools/gate.py --fast    # Build + unit tests + arch budgets only
python tools/gate.py --dev     # Skip LLVM ReleaseFast build for fast edit-loop iteration
python tools/gate.py --full    # All 10 suites (293 replay cases)
python tools/gate.py --cross   # Parallel x86_64-linux-gnu, aarch64-linux-gnu, aarch64-macos cross-compile
```

| Suite | Verified Result | Replay Time (Native Parallel) | Scope |
| --- | ---: | ---: | --- |
| `strict` (PCAT 117) | **54 / 54 (100%)** | **1.73s** (was 27.3s) | All 54 complete Round-500 Cubism internal-level captures |
| `parity_v2` (PCAT 117) | **12 / 12 (100%)** | **~1.5s** | Psi hero (r500 & lvl 20 r60–63), multi-tower buff pairs (Alch+Ninja, Shinobi, Drums overlap, Village MIB, Sniper/Dart target+upgrade), uncovered singles |
| `parity_v3` (PCAT 117) | **15 / 15 (100%)** | **~2.5s** | 10 mid-round active abilities (Psi Blast/Scream, CTA+Homeland, Overclock, Sabo/Grand Sabo, Phoenix/WLP, Spike Storm, Snowstorm/AZ, Glue Strike/Storm, Ground Zero/Tsar, First Strike), 4 multi-tower synergies (Poplust+AoW, Sub Commander+Flagship, Primary Mentoring, Permabrew+GM), and mid-round aim/target/upgrade/ability micro |
| `strict_legacy116` (PCAT 116) | **47 / 54** | **1.74s** (was 21.9s) | Legacy PCAT 116 backward-compatibility check |
| `alltimers` | **30 / 30** | **5.37s** (was 37.1s) | Original 30 trace/frame regressions |
| `age104` | **30 / 30** | **6.25s** (was 41.4s) | Same 30 cases on rebuilt catalogs |
| `extratimers` | **2 / 2** | **2.04s** (was 23.1s) | Detailed round-61 Cubism & Logs recordings |
| `extendedtimers` | **4 / 4** | **22.52s** (was 232.4s) | Detailed round-100 same-seed follow-ups |
| `late` (`boundaries`) | **72 / 72** | **1.17s** (was 7.3s) | Isolated late-round starts up to round 500 |
| `late_frames` | **27 / 27** | **4.14s** (was 30.1s) | Detailed late-round frame captures |

## Architecture & Performance Scoreboard

| Metric | Pre-Refactor (`093f29b`) | Current (`bf56e8a`) | Change |
| --- | ---: | ---: | --- |
| `World` SCC cycle size | 116 files | **13 files** | **-88.8%** (`catalog/`, `assets/`, `ingest/`, `combat/`, `bloons/`, `boss/`, `economy/`, `maps/`, `powers/` all 0) |
| `model.Attack` flat fields | 191 fields | **69 fields** | **-63.9%** (129+ tagged `AttackBehavior` variants, 64 B union, O(1) presence bitmask) |
| `World` fields & scheduling | 96 fields, 5-stream merge | **94 fields, unified `ProcessList`** | Locked creation-ordered `ProcessList` + incremental actor indexing |
| Cross-platform math & builds | Windows `ucrtbase` only | **Pure-Zig UCRT-exact f32 (0 ULP)** | Bit-exact on `x86_64-windows`, `x86_64-linux-gnu`, `aarch64-linux-gnu`, `aarch64-macos` |
| All 8 suites (266 replays) | ~420.7s | **46.1s** | **9.1× faster** (single catalog load + native `compare-suite --jobs` + zero-alloc `evidence.zig`) |
| `strict` 54-case replay | 27.3s (13.8s Rel 1T) | **1.78s** | **15.3× faster** (10.2× over Rel 1T) |
| Sim throughput (`logs-reference`) | ~366k / 1.51M ticks/s | **340k–422k / 1.32M–1.89M ticks/s** | Deterministic hash `7a4d9c8a15a464bb` across 1 and 12 jobs |
| Strict Round-500 captures | 41 / 54 (13 failures) | **54 / 54 (0 failures)** | **+13 passes**, zero failures remaining |

## Parity V2 & V3 Fixes Landed (`cace340`, `5f505e3`, `7265d3d`, `6c76372`, `8110076`)

- **Mid-round timed actions & active abilities:** Added `during` mid-round replay and `(tower, name)` ability resolution (`7265d3d`, `ff0187f`), tower-scoped `ActivateAttack` scheduling (`0x1129860`, `0x112a930`), fractional volley RNG sequencing (`0x00f42d40`, `0x00fb5840`), summoned `Phoenix`/`LordPhoenix` child lifecycle & detached-shot ownership (`0x01121710`, `0x00fb3260`), per-child `AddPoppedCash` float staging for planes & orbiting children (`0x00d08c40`, `0x00bfc570`), and First Strike Instant expiry/trajectory (`0xfac0c0`, `0xfe79d0`, `0xfca970`, `0xfc6540`).
- **Status, Wind, Slow & Psi parity:** Psi first-child health & `Mutable.ProcessMute` expiry (`0x13081A0`, `0xFF96F0`), `MoveWithWind` process ordering, split inheritance & off-track seeker grid fallback (`0x135A3E0`, `0x135A620`, `0x1309FB0`), Sabotage cast-relative duration (`0x010045e0`), overlapping Snowstorm zones & freeze immunity (`0x01362320`, `0x029ab3a0`, `0x00fe4020`), and Glue Storm cascading mutation priority (`0x01508030`, `0x01277880`).
- **Multi-tower supports, targeting & precision:** Shinobi delayed zone & duplicate-name pierce (`0x10CE610`, `0x10BAD90`), supported crit lifetime (`0xF96120`, `0x10A3210`), knockback entrance threshold (`0x12F28A0`), Poplust/Avatar of Wrath single-path `damageUsed` momentum (`0x1045600`, `0x12f43d0`, `0x1308e40`), Advanced Intel shared sight (`0x11153e0`, `0x1130850`), Primary Mentoring projectile speed & cluster target refresh (`0x10ad450`, `0x1550300`), and Mortar/Dartling `randomOffset` & reload-rotation precision (`0x1287b90`, `0x111d130`).

## Next Frontier for Full 1:1 Parity (V4 Candidates)

All **293** real-game recordings across all 10 suites pass (**100%** of complete captures). Remaining untested BTD6 surfaces for V4 live captures:
1. **Additional Heroes:** Geraldo (shop items), Corvus (spells/mana), Adora (Blood Sacrifice/Sun God), Brickell (Naval Tactics/Mega Mine), Silas, Benjamin, Ezili, Pat Fusty, Etienne, Sauda, Rosalia.
2. **Hard Standard / Economy & Selling:** Banana Farms (top/mid Bank+IMF/bottom Marketplace), mid-round tower selling, lives leak & Mana Shield, Monkey Knowledge.
3. **Endgame / Special Rules:** Paragons (degree calculation + paragon abilities), True Sun God / VTSG sacrifices, Boss encounters, and stalling holdouts (`Druid-502`, `Glue-205`, `Sniper-520` with `--record-limit 1000000`).
