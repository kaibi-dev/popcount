# Popcount Engine Status (Build 27219645 / Game 58.2)

## Current Verified Baseline

Run the single authoritative gate:

```powershell
python tools/gate.py           # Build + 135 unit tests + arch budgets + 156 core replays (~18s warm; ~8.3s replay)
python tools/gate.py --fast    # Build + 135 unit tests + arch budgets only
python tools/gate.py --dev     # Skip LLVM ReleaseFast build for fast edit-loop iteration
python tools/gate.py --full    # All 8 suites (266 replay cases, ~46s replay)
python tools/gate.py --cross   # Parallel x86_64-linux-gnu, aarch64-linux-gnu, aarch64-macos cross-compile
```

| Suite | Verified Result | Replay Time (Native Parallel) | Scope |
| --- | ---: | ---: | --- |
| `strict` (PCAT 117) | **54 / 54 (100%)** | **1.73s** (was 27.3s) | All 54 complete Round-500 Cubism internal-level captures |
| `parity_v2` (PCAT 117) | **12 / 12 (100%)** | **~1.1s** | Psi hero (r500 & lvl 20 r60–63), multi-tower buff pairs (Alch+Ninja, Shinobi, Drums overlap, Village MIB, Sniper/Dart target+upgrade), uncovered singles |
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

## Broad-Parity Fixes Landed (`bf56e8a`, `ba28886`)

- **Multi-tower supports:** `CallToArms`/`Homeland` source-tower exclusion (`0x114CCA0`/`0x114D5F0`) and `RateSupportModel` priority/uniqueness (`0x10B1E00`).
- **Boss & projectile gates:** `ExpireProjectileOnBossSpawnedModel` (`0xFE23E0`), `Projectile.get_CanBeReflected` (`0xFB48B0`/`0x1376170` for `CantBeReflected` + `PowerProjectile`), and conditional `IgnoreAllMutatorsTower.FilterMutation` (`0x105DB90`).
- **Map scripts & audits:** `SellRegenRemovableActionModel` (`0x12CD5A0`), `AdoraSunGodDarkMapTriggerModel` (`0x12B95B0`), and recursive nested child behavior auditing in `solo_audit.zig`.
- **Observer & capture bridge:** `PrivateTowerSkin` Harmony prefix (`0x13A1F80`) unblocking Psi/hero placement in `observer/HeadlessHost.cs`, cumulative `cashSpent`, unified `--micro`/`--program` timed-action strict frame recording, and distinct stall diagnostics (`RecordingBudgetExhausted`, `RoundTickCeiling`, `HostException`, `ClockFailure`).

## Next Frontier for Full 1:1 Parity (Requires Fresh BTD6 Captures)

All 266 existing offline recordings pass (100% of complete captures). Reaching full whole-engine parity now requires collecting **new live-game BTD6 captures** using the freshly built `observer/PopcountObserver.dll` and unified timed-action frame bridge:
1. **Heroes & abilities:** Psi (levels 1/10/20, unblocked by `PrivateTowerSkin`), Corvus, Geraldo, Silas, Adora, Benjamin, Brickell — with timed mid-round ability activations.
2. **Multi-tower pairs & synergies:** Overlapping Brew/Stim/Permabrew, Drums/MIB/CTA/Homeland, Overclock/Ultraboost, Shinobi/Poplust/Sub Commander, Temple sacrifices.
3. **Stalling & multi-round holdouts:** Retry `Druid-502`, `Glue-205`, `Sniper-520` with `--record-limit 1000000` (or fixed-horizon prefix comparison) plus cross-round freeplay, Paragons, and boss encounters.
