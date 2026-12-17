# Popcount Engine Status (Build 27219645 / Game 58.2)

## Current Verified Baseline

Run the single authoritative gate:

```powershell
python tools/gate.py           # Build + unit tests + architecture budgets + core replay suites
python tools/gate.py --fast    # Build + unit tests + architecture budgets only
python tools/gate.py --full    # Include long age104 / round-61 / round-100 / late-frame suites
python tools/gate.py --cross   # Include x86_64-linux-gnu, aarch64-linux-gnu, aarch64-macos cross-compile
```

| Suite | Baseline | Scope |
| --- | ---: | --- |
| `alltimers` | 30 / 30 | Original 30 trace/frame regressions |
| `age104` | 30 / 30 | Same 30 cases on rebuilt catalogs |
| `extratimers` | 2 / 2 | Detailed round-61 Cubism & Logs recordings |
| `extendedtimers` | 4 / 4 | Detailed round-100 same-seed follow-ups |
| `late` (`boundaries`) | 72 / 72 | Isolated late-round starts up to round 500 |
| `late_frames` | 27 / 27 | Detailed late-round frame captures |
| `strict` (54 complete captures) | 41 / 54 | Round-500 Cubism internal-level replays (12 failing, 1 unbound owner + 4 capture-incomplete) |

## Architecture Refactor Progress

| Metric | Pre-Refactor (`093f29b`) | Current (`4a4de89`) | Target |
| --- | ---: | ---: | --- |
| `World` SCC cycle size | 116 files | **13 files** | < 15 files (zero `catalog/`/`assets/`/`ingest/` in cycle) — **DONE** |
| Cross-platform math | Windows `ucrtbase` only | **Pure-Zig UCRT-exact f32 (0 ULP)** | Bit-exact on Win/Linux/macOS, zero `ucrtbase` link — **DONE** |
| `World` fields / scheduling | 96 fields, 5-stream merge | **94 fields, unified `ProcessList`** | Unified creation-ordered `ProcessList` — **DONE** |
| `model.Attack` fields | 191 flat fields | **70 fields + 122 `AttackBehavior` variants** | Composable `AttackBehavior` pipeline (PCAT 117) — **DONE** |

## Open Parity Failures (12 Active + 1 Unbound Owner)

From the pinned 54-case strict Round-500 Cubism suite (`runs/behavior-27219645-umrol/phase2/verify105/ownership/score79/strict.json`):

| Mechanic Cluster | Failing Profiles | First Divergence |
| --- | --- | --- |
| Sub-tower / Carrier / Air-unit ownership | `MonkeyBuccaneer-500` (t1), `HeliPilot-500` (t81), `BeastHandler-310` (t167 owner) | Fire count / shot X / unbound child owner |
| Stackable status / freeze / slow ordering | `Skywarden-105` (t1087), `Mermonkey-042` (t327) | Bloon distance / HP |
| Bloonscrapper & special emission/damage | `Bloonscrapper-250` (t48 RNG), `Bloonscrapper-401` (t209 HP), `Bloonscrapper-205` (t320 dist) | RNG / HP / distance |
| Projectile / weapon / damage edge cases | `Mermonkey-501` (t47 shot X), `SpikeFactory-500` (t70 HP), `SuperMonkey-042` (t81 HP), `Druid-250` (t422 HP), `Alchemist-205` (t874 shot X) | Shot X / Bloon HP |
