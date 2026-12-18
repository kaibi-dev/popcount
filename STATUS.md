# Popcount Engine Status (Build 27219645 / Game 58.2)

## Current Verified Baseline

Run the single authoritative gate:

```powershell
python tools/gate.py           # Arch + build + unit tests + 198 core replays (alltimers, late, strict, parity_v2, parity_v3, parity_v4_heroes, parity_v4_hard)
python tools/gate.py --fast    # Build + unit tests + arch budgets only (~0.4s warm)
python tools/gate.py --dev     # Skip LLVM ReleaseFast build for fast edit-loop iteration
python tools/gate.py --full    # All 12 suites / 308 complete replays in one LPT process
python tools/gate.py --cross   # Parallel x86_64-linux-gnu, aarch64-linux-gnu, aarch64-macos cross-compile (~58s)
```

| Suite | Verified Result | Scope |
| --- | ---: | --- |
| `strict` (PCAT 117) | **54 / 54 (100%)** | All 54 complete Round-500 Cubism internal-level captures |
| `parity_v2` (PCAT 117) | **12 / 12 (100%)** | Psi hero (r500 & lvl 20 r60–63), multi-tower buff pairs (Alch+Ninja, Shinobi, Drums overlap, Village MIB, Sniper/Dart target+upgrade), uncovered singles |
| `parity_v3` (PCAT 117) | **15 / 15 (100%)** | 10 mid-round active abilities (Psi Blast/Scream, CTA+Homeland, Overclock, Sabo/Grand Sabo, Phoenix/WLP, Spike Storm, Snowstorm/AZ, Glue Strike/Storm, Ground Zero/Tsar, First Strike), 4 multi-tower synergies (Poplust+AoW, Sub Commander+Flagship, Primary Mentoring, Permabrew+GM), and mid-round aim/target/upgrade/ability micro |
| `parity_v4_heroes` (PCAT 117) | **7 / 7 (100%)** | All 7 remaining owned heroes at level 20 + all active abilities on zero-MK CHIMPS (`ObynGreenfoot`, `StrikerJones`, `Gwendolin`, `PatFusty`, `CaptainChurchill`, `Quincy`, `Benjamin`) — **8/8 owned BTD6 heroes verified** |
| `parity_v4_hard` (PCAT 117) | **8 / 8 (100%)** | Hard Standard + 31 live Monkey Knowledge IDs: Benjamin economy/Bank Hack, BRF/Banana Central/Central Market/MWS, Bank+IMF Loan+`collect`, Mid-round Selling+Favored Trades, Trade Empire, Supply Drop/Elite Sniper/Support Chinook crates & planes, Sun Temple/TSG sacrifices, Lives leak+Mana Shield+Bomb Blitz |
| `strict_legacy116` (PCAT 116) | **47 / 54** | Legacy PCAT 116 backward-compatibility check |
| `alltimers` | **30 / 30** | Original 30 trace/frame regressions |
| `age104` | **30 / 30** | Same 30 cases on rebuilt catalogs |
| `extratimers` | **2 / 2** | Detailed round-61 Cubism & Logs recordings |
| `extendedtimers` | **4 / 4** | Detailed round-100 same-seed follow-ups (6.75 GB raw JSONL) |
| `late` (`boundaries`) | **72 / 72** | Isolated late-round starts up to round 500 |
| `late_frames` | **27 / 27** | Detailed late-round frame captures |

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

## Parity V4 & V5 Fixes Landed (`82a1955`, `5e3fdf4`, `aa3c7a4`, `611303f`, `751342f`)

- **All 8 Owned Level-20 Heroes & Abilities (CHIMPS zero-MK):**
  - `ObynGreenfoot`: dormant track supplier initialization & round reset (`0x112a410`, `0x10db570`), Poplust ordering (`0x10aa6e0`), Nature's Ward Totem collision, creation order & expiry (`0xfd4f30`, `0x10c0f60`, `0x10e38d0`).
  - `StrikerJones`: Mortar rate/range/pierce support (`0x10a2850`), post-damage pushback (`0xff9d30`), Target Focus rotation (`0x110ce60`, `0xf3d0d0`).
  - `Gwendolin`: dormant Cocktail supplier preparation & target selection (`0x11347d0`, `0x1134430`, `0x111c5b0`).
  - `PatFusty`: slap inheritance across splits, Big Squeeze immunity/release timing & attack pause (`0xfae230`, `0xfdd4b0`, `0x135b5f0`, `0x117fe60`).
  - `CaptainChurchill`: independent turret/chassis rotation, local-angle rounding & MOAB Barrage post-movement resolution (`0x1032bd0`, `0x1032f00`, `0x1358870`).
  - `Quincy`: immediate contact retargeting across 60-frame factory flushes & ability rebinds (`0xffde40`, `0x12af4b0`, `0x1eaaa50`) and Storm of Arrows cast-turn timing (`0xf33bc0`).
  - `Benjamin`: CHIMPS zero-payout income & zero-cash Trojan stripping (`0x147c990`, `0x1014520`), Knuth reservoir `RandomTarget` sampling (`0x1108fb0`, `0x1c2c060`), pre-movement Trojan steering (`0x101a570`), Syphon spawn altitude (`0x10d1530`), Bank Hack additive bonus (`0x10129b0`), and Syphon round-factor rounding (`0x1328e30`).
- **Hard Standard + 31 Live Monkey Knowledge IDs (All 18 Heroes Compile Under `--knowledge all`):**
  - Fixed `IncompleteMutation` on Sniper/Ice/Dartling MK collision passes (`0x15f1160`, `0x15f1500`, `0x15f5fa0`, `0x1519a40`), `LingeringMagic` double-precision cutoff (`0x15fb4d0`), `FlatPackBuildings` resale, `PreGamePrep`, `MoreValuableBananas`, `HardPress`, and `RecurringRangs`.
  - **Farms, Banks/IMF, Trade Empire:** real `Projectile` farm crates with camo collision & `Factory.Flush` ordering (`0xf9ad80`, `0xf3d6d0`, `0xface00`, `0xfb0f30`, `0x1eaaa50`), market salvage (`0xfbec90`), Banana Central buff (`0x1012e70`), and exact `f32` bank/earnings checks (`0x10206a0`).
  - **Mid-Round Selling, Supply/Chinook, Sun Temple/TSG:** late ground-purchase `ProcessList` ordering (`0xbf18c0`, `0xf41f80`), `TargetEliteTargetting` tie-breaking (`0x1113df0`), Supply Drop & Chinook delivery planes/crates (`0xfc9470`, `0xfca970`), Temple sacrifice ID retirement, eject height (`0xfbcd80`), and retained aim/reload (`0x1073f00`, `0xf3ea50`).

## Next Frontier for Full 1:1 Parity (V6 Candidates)

All **308** real-game recordings across all 12 suites pass (**100%** of complete captures). Remaining untested BTD6 surfaces for V6 live captures:
1. **High-Value Temple Sacrifices ($50k+ per category) & VTSG:** Exercise Sun Temple / True Sun God Primary golden blades, Magic mini-avatars, and Support discount/buffs (V4 Temple capture had Primary < $10k threshold).
2. **Paragons & Bosses:** Add `paragon` action to `observer/NativeActions.cs` to capture Dart/Boomerang/Buccaneer/Ace/Ninja/Wizard/Sub/Engi/Spactory/Tack Paragons + degree calculation & paragon abilities, plus Boss encounters.
3. **Additional Maps & Unowned Heroes:** Multi-path / obstacle / map-script maps (Dark Castle, Cornfield, Chutes, Muddy/Bloody Puddles, Workshop, Geared, Sanctuary), plus remaining unowned heroes if unlocked (`Adora`, `Geraldo`, `Corvus`, `AdmiralBrickell`, `Silas`, `Sauda`, `Etienne`, `Ezili`, `Rosalia`).
