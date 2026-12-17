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
| `strict` (54 complete captures) | **47 / 54** | Round-500 Cubism internal-level replays (7 failing + 4 capture-incomplete) |

## Architecture Refactor Progress

| Metric | Pre-Refactor (`093f29b`) | Current (`bb8581c`) | Target |
| --- | ---: | ---: | --- |
| `World` SCC cycle size | 116 files | **13 files** | < 15 files (zero `catalog/`/`assets/`/`ingest/` in cycle) — **DONE** |
| Cross-platform math | Windows `ucrtbase` only | **Pure-Zig UCRT-exact f32 (0 ULP)** | Bit-exact on Win/Linux/macOS, zero `ucrtbase` link — **DONE** |
| `World` fields / scheduling | 96 fields, 5-stream merge | **94 fields, unified `ProcessList`** | Unified creation-ordered `ProcessList` — **DONE** |
| `model.Attack` fields | 191 flat fields | **70 fields + 122 `AttackBehavior` variants** | Composable `AttackBehavior` pipeline (PCAT 117) — **DONE** |

## Open Parity Failures (7 Remaining — All Behavior-Model Extraction Gaps)

Cleared in Wave 6A (`ce2e698`, `bb8581c`): `Mermonkey-042`, `SpikeFactory-500`, `SuperMonkey-042`, `Skywarden-105`, `Druid-250`, `BeastHandler-310` (**6/6 PASS**, 41 → 47 / 54).

Remaining 7 profiles in `strict.json` (all require PCAT 117 behavior preservation + reassembly):

| Mechanic Cluster | Failing Profiles | First Divergence |
| --- | --- | --- |
| Attack rotation & targeting behaviors | `HeliPilot-500` (t81), `Mermonkey-501` (t47), `Alchemist-205` (t874), `Bloonscrapper-401` (t209) | Shot X / Bloon HP |
| Bloonscrapper display RNG & zone immunity | `Bloonscrapper-250` (t48 RNG), `Bloonscrapper-205` (t320 dist) | Synced RNG / Bloon distance |
| Carrier sub-tower spawner pipeline | `MonkeyBuccaneer-500` (t1) | Fire count (spawner weapon + child planes) |
