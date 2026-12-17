# Popcount Engine Status (Build 27219645 / Game 58.2)

## Current Verified Baseline

Run the single authoritative gate:

```powershell
python tools/gate.py           # Build + unit tests + architecture budgets + core replay suites
python tools/gate.py --fast    # Build + unit tests + architecture budgets only
python tools/gate.py --full    # Include legacy PCAT 116, age104, round-61/100, and late-frame suites
python tools/gate.py --cross   # Include x86_64-linux-gnu, aarch64-linux-gnu, aarch64-macos cross-compile
```

| Suite | Verified Result | Scope |
| --- | ---: | --- |
| `strict` (PCAT 117) | **54 / 54 (100%)** | All 54 complete Round-500 Cubism internal-level captures (RNG, ordered fires, heights, actor continuity, sub-tower ownership) |
| `strict_legacy116` (PCAT 116) | **47 / 54** | Legacy PCAT 116 backward-compatibility check (0 regressions; remaining 7 require PCAT 117 behaviors) |
| `alltimers` | **30 / 30** | Original 30 trace/frame regressions |
| `age104` | **30 / 30** | Same 30 cases on rebuilt catalogs |
| `extratimers` | **2 / 2** | Detailed round-61 Cubism & Logs recordings |
| `extendedtimers` | **4 / 4** | Detailed round-100 same-seed follow-ups |
| `late` (`boundaries`) | **72 / 72** | Isolated late-round starts up to round 500 |
| `late_frames` | **27 / 27** | Detailed late-round frame captures |

## Architecture Refactor Scoreboard

| Metric | Pre-Refactor (`093f29b`) | Current (`dfda8f7`) | Change |
| --- | ---: | ---: | --- |
| `World` SCC cycle size | 116 files | **13 files** | **-88.8%** (`catalog/`, `assets/`, `ingest/`, `combat/`, `bloons/`, `boss/`, `economy/`, `maps/`, `powers/` all 0) |
| `model.Attack` flat fields | 191 fields | **70 fields** | **-63.4%** (122+ sparse/family behaviors moved to composable `AttackBehavior` tagged union) |
| `World` fields & scheduling | 96 fields, 5-stream merge | **94 fields, unified `ProcessList`** | Locked creation-ordered `ProcessList` matching `Simulation.Simulate` (`0xBF99D0`) |
| Cross-platform math & builds | Windows `ucrtbase` only | **Pure-Zig UCRT-exact f32 (0 ULP)** | Bit-exact across `x86_64-windows`, `x86_64-linux-gnu`, `aarch64-linux-gnu`, `aarch64-macos` |
| Disk footprint (`runs/`) | 55.3 GB (79 `group*` loops) | **~26 GB** | Freed **33.1 GB** while keeping 100% of ground-truth recordings & Ghidra caches |
| Strict Round-500 captures | 41 / 54 (13 open failures) | **54 / 54 (0 failures)** | **+13 passes**, all 13 open failures eliminated |

## Next Parity Expansion Horizon

All 54 complete Round-500 strict captures now pass (4 additional captures in the original 58-attempt batch were capture-side incomplete: 3 hit the host tick limit, 1 host-rejected Psi). Next high-value parity work should target **fresh, independent captures** rather than re-running the solved set:
- Multi-tower combinations (351 pairs in the development plan) and buff/synergy stacks.
- Active abilities, heroes, and mid-round upgrades/sales across diverse maps & seeds.
- Continuous multi-round freeplay and holdout seeds.
