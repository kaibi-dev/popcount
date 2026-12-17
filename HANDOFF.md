# Popcount handoff — 13 December 2026

Start with the [parity roadmap](PARITY_PLAN.md) for the current work order, module boundaries and acceptance gates. It supersedes the original first-15-minutes priorities below.

For the subsequent implementation, current strict cases and remaining differences, start with [the migration report](MIGRATION.md) and [native experiments](NATIVE_REFERENCE.md). The baseline below is retained for reproduction.

## Prompt for the next session

Work in `Y:\code\popcount` on Windows with Zig 0.17.1. Use the architecture-design and code-design skills. I want a clean, fast, independently verifiable Zig simulator for solo BTD6 on the supplied Steam build 27219645 (game 58.2), compatible with btd6-tool/MCP up to the start of model training. Approach the core from first principles. Challenge the current tick model against the supplied dump and recordings. Start implementing and validating the redesign in this session. Preserve the working CLI, C ABI, calibration inputs, checkpoint replay, observation/action contracts and data generation. Old demos are expendable. Keep Python out of the simulator. Small numbers of strong replay and invariant checks are preferable to a large unit-test collection. Parallelize independent work when useful.

Start with the baseline and evidence below. Fix a narrow cause at a time in the actual engine, prove it, then move to the next. Separate mechanical file moves from semantic changes. Keep a runnable migration path throughout. Avoid a second full engine, a giant rename-only change, and speculative interfaces for every tower. Preserve the user's existing dirty and untracked work. Do not reset, clean or replace the checkout. The supplied dump, game files and recordings stay local. Do not publish them.

### First 15 minutes

1. Read `DESIGN.md`, `CALIBRATION.md`, `REFERENCE.md`, `GHIDRA.md` and the relevant sections of `HEADLESS.md`. The newer results here supersede older counts. Run the baseline below and inventory the existing dependency graph before moving anything.
2. Inspect `native/sim/world.zig` from `advance` through `combat`, `projectiles` and `move`. Follow `native/sim/match.zig` and `binding.zig` for round changes, rebinding and forks. Read `native/replay/evidence.zig` and `calibration.zig` to understand what a comparison actually checks.
3. Start with the two Medium starting-spike cases and the Cornfield regrow. They have short, deterministic reproductions. Check the actual model and delegate order before committing fixes. Then handle projectile creation order, including the independent Logs case. Keep the strict comparator intact.
4. Deliver behavior fixes, a migration that reduces coupling and a before/after report by case. Explain unresolved mismatches with the first divergent event and the next experiment. A matching win, total cash, or self-replay alone does not establish parity.

### Baseline on this machine

Run from the repository root in PowerShell 7. The simulation comparisons need no running game. Use the development executable. On Windows the build explicitly links UCRT for single-precision trig. For standalone Zig probes include `-lucrtbase` because a different math implementation reproduced the old round-12 one-float failure.

```powershell
zig build cli lib tools check check-tools -Ddev -Drecording=runs/calibration/logs-medium --summary all
if ($LASTEXITCODE) { throw 'Build failed' }
$pc = '.\zig-out\popcount-dev.exe'
$run = 'runs/parity-22676'
$report = "$run/replay-$([guid]::NewGuid().ToString('N')).jsonl"
& $pc compare-suite "$run/suite.json" > $report
$exit = $LASTEXITCODE
Get-Content $report | ConvertFrom-Json | Where-Object failure |
    Select-Object @{n='trace';e={$_.case.trace}},failure,at
Get-Content $report -Tail 1
"compare-suite exit $exit"
```

Build passed 22/22 steps and 5/5 protocol tests. The suite intentionally returns nonzero while any case fails. Baseline `runs/parity-22676/results.jsonl` has **12 passes, 7 failures** from 19 overlapping recordings across five maps. Keep it unchanged. All paths in `suite.json` resolve from the repository root. The suite also needs `runs/round100-current/` and `runs/calibration/`. These are git-ignored files on this machine. Reuse the matching seed, roster, knowledge and map. Reassemble affected catalogs when changing imported models. Replaying a stale PCAT will miss importer changes.

To isolate a case, select the matching row by path, then run `& $pc compare $case.catalog $case.trace $case.frames` for frame data, or omit the frames argument for decision boundaries only. Evidence lines are one-based. A decision's start action and the resulting round cursor can differ by one. Read the JSONL failure location alongside stderr.

### Evidence and experiments

The following evidence distinguishes actual engine observations from tests in a scratch copy. Production sources are in `native/` only. Under `runs/parity-22676/`, `diag/native` adds instrumentation, `phase-experiment/native` changes three behaviors together, and `experiment.jsonl` reports **5 passes out of the 9 selected cases**. That subset had 2 passes in the baseline. These are diagnostic experiments. Reproduce each change independently. Never copy the scratch tree over production or relax equality. Some older ignored probes in other folders deliberately change the comparator.

**1. Lost behavior in the starting-spike importer. High confidence.** Dark Castle Medium first fails at round 3 tick 3,813, evidence line 3,856. Chutes Medium fails at round 3 tick 4,797, line 4,849. Each reports exactly $1 too little. The native spike spends pierce on a Blue and again on the resulting Red with the same ID one tick later. See Dark Castle ID 1197 and Chutes ID 879. Zig's `Shot.allows` rejects the Red because `hasHit` is still true. A probe of the supplied assets in `prep-probe/native/assets/knowledge.zig` found `ClearHitBloonsModel` interval 0.001 seconds, quantized to zero frames. Native `ClearHitBloons.Process` (fc25a0) clears when due. The general importer in `native/assets/flight.zig` clamps to at least one frame. The special path in `assets/knowledge.zig` and `ingest.zig:prepare` drops the behavior, and zero means disabled at runtime. Clearing world-shot hit history each tick in the scratch copy made all 4,366 and 7,050 frames pass. Implement this via the actual projectile behavior, scoped to models that carry it. Avoid using owner −1 as a proxy. Check observer capture, model audit, old catalog compatibility and reassembly.

**2. Regrow changes speed too early. High confidence.** Cornfield CHIMPS round 25 tick 32,025, line 33,289. Native ID 39166 changes GreenRegrow to YellowRegrow. Starting distance 324.31256 becomes 325.25006, a Green step of 0.9375. Zig uses Yellow speed immediately, reaching 325.97922. `native/bloons/bloon.zig:move` updates the layer before reading movement speed. The probe used the pre-growth step for the ordinary movement branch and passed all 31 decisions and 32,810 sampled frames. Establish actual movement vs `Grow.Process` (1350df0) and `Grow.Regenerate` (13511b0) ordering. Cover slows, growth blocking, leaks and regrowth during status effects. Avoid treating all layer changes like regrowth.

**3. Same-tick creation and collision order. Strong evidence, exact scheduling unresolved.** Cubism `arc.jsonl` round 22 tick 23,794, line 24,592. Two Ninja shots and a flask splash share the tick. Native shot IDs 14514 and 14525 precede splash 14536. Native remaining pierce is 1, 2, 15. Zig processes splash 903 before 904 and 905 and yields 2, 2, 14 in corresponding Ninja/Ninja/splash order. Total damage can agree while attribution diverges. The two full Cubism traces both first fail after round 22, Dart damage 517 vs 518. Zig flushes queued children at the end of `World.projectiles` before existing weapons advance. In the experiment, deferring that flush until after the weapon loop moved the frame mismatch to tick 24,473 on round 23 and the two full traces to rounds 30 and 27. Investigate when each child is created, inserted, allowed to collide and first allowed to travel. A blanket postponed flush can break other triggers. Use the source to recover these boundaries.

**4. Logs remains independent.** The `Logs-chimps/air.json` decision trace first diverges after round 21 at Zig tick 31,343, Ninja damage 1,998 vs 1,997. The scratch experiment did not move it. Its separate `ninja.jsonl` ends at round 10 and passes all 16,162 samples. Obtain a same-seed round-21 combat capture if possible, or record a new seed with both program and frames and retain the old case separately. Do not infer its cause from Cubism. The native air program won twice at tick 244,431 with 142 identical decisions. The previous Logs template was released on switching maps.

**Already resolved in the working tree.** Windows CRT trig fixed the round-12 float mismatch. The previous Cubism upgraded recording now passes 21,929 samples. Projectile blockers use the game's grid traversal and its occupied-cell rules, which moved Logs past round 7 and made Dark Castle CHIMPS pass all 2,114 samples through defeat at tick 2,116. Split siblings wait a tick before moving. Lost-target arcs distinguish an invalid initial target from a target destroyed in flight. Keep those as regression cases.

### Design the engine around lifecycle and ownership

A static scan of root-level Zig imports found 137 files directly in `native/`, 258 Zig files overall. Of the 137, 102 were mutually reachable through imports with `world.zig`, including `match.zig`. Each imports 53 root peers. This is a source dependency graph, not a runtime call graph. Moving files without removing bidirectional dependencies will preserve the problem.

Use this as a proposed target. Adjust after reading the code.

- `native/core/` owns IDs, numerics, RNG, tick units and small value types. Keep it independent of gameplay and I/O.
- Keep `assets/` and `ingest/` for build-specific extraction and validated compilation. Put immutable runtime definitions and PCAT checks in `catalog/`. Recover behavior fields from source once. Avoid parallel hand-built representations such as PreGamePrep.
- `sim/` owns the match, ordered simulation, entity lifecycle, clocks, state restoration and scheduling. Separate process order, factory order, collision snapshots, and pending insertion or destruction. Pick explicit publication points. A checkpoint must preserve the same future actor order, RNG position, cooldowns and unfinished work.
- Group `combat/`, `bloons/`, `towers/`, `maps/`, `economy/` and existing `boss/` by responsibility. Extract small state views and operations at real seams. A low-level query should not need all of Match. Start with grid and path inputs, which can be passed as data. Move one dependency group at a time. Prefer direct typed slices and functions over a new general event bus.
- `adapters/` or existing `bridge/` owns MCP, observer and host protocols. Separate `replay/` and `training/` from game mutation. Keep thin entry points for CLI and C ABI. Update all Zig roots, standalone audits, build paths and documentation links during moves. Zig imports are file-relative and a file loaded as its own root has a different module boundary.
- For each behavior change compare the exact same traces, collect per-case regressions and run checkpoint restores. For pure restructuring, require no changed results. Measure simulation throughput before adding extra per-tick work.

Prioritize a bounded, opt-in event trace for the first bad tick. Capture tick and phase, spawn/creation ordinal, stable owner, process and factory slots, previous grid membership, contact candidates and rejection reason, hit history, before/after pierce and layer, queued child publication and RNG draw index. Keep ordinary runs allocation-light. `evidence.zig` sorts entity rows, so it cannot reveal causal order or identity on its own. Native IDs and Zig IDs differ. Align by creation, owner and action history. Preserve the original comparison as the acceptance test.

### Sources, validation and operations

- Treat `btd6_engine_dump/` as the supplied local reference. C# stubs often lack bodies. Cross-check `runs/ghidra-27219645/methods.tsv` and cached `c/<8-digit lowercase RVA>.c`, then inspect disassembly for ambiguous decompiler output. Starting points are `Simulation.Simulate` bf99d0, `CollisionChecker.Process` 1271b20, `CollisionGrid.Fill` 2abf670, `CollisionState.MoveNext` 2ac0880, `Factory.Flush` 1eaaa50, `Projectile.CollideBloons` fb1290, `ArriveAtTarget.SetTarget` fad7e0 and `OnBloonDestroyEvent` facb50.
- Use `INTERACTIONS.md`, `DIFFICULT.md`, `MAPS.md`, `ROUND100.md`, `TOOLS.md` and `TRAINING.md` for reproduction. Results span several revisions. Rerun the relevant checks on the new engine. The two Logs upgrade sweeps visited 1,748 profiles each after the instant-emission fix. Historical extended Logs runs cleared 130. There is no native post-100 validation yet. Map routing audits with synthetic resources are not CHIMPS wins.
- Current unresolved integration issue: the Zig named-pipe client returned Windows error 5 even with a same-user mock. The existing .NET named-pipe client worked. The Zig private mailbox and schema audit are separate and work. Protocol tests and six saved action checks do not prove live execution. Preserve current-user access control. Verify the actual Zig pipe path separately with read-only requests before using it for actions.
- Work offline from recordings first. The user authorized Windows mod installation and restarts, offline test unlocks, fresh solo maps without existing saves, and private simulations. No co-op, paid purchases, save overwrites or persistent unlock edits. Use background commands without desktop automation. Observer 0.3.4 was installed with `-Headless -OfflineTests` and confirmed offline in the log. It calls the game's offline switch and uses temporary player debug flags and solo map/mode checks. All 89 listed maps reported available. CHIMPS retained its Farm ban. This is not network isolation. The modded account warning applies. Recheck live state before acting. Last observed at the menu with a Cornfield host, no visible round in progress. Follow `HEADLESS.md` and use one controller at a time. Do not replay an unacknowledged action.
- Retain the five priorities: repeatable multi-map evidence, exact combat timing, interactions and abilities, difficult maps and late rounds, and MCP observation/action equivalence. Stop before model training. Give evidence and remaining risks rather than a percentage.

### Suggested first deliverable

Reproduce the seven baseline failures, fix the confirmed spike and regrow causes in isolation, and extract one simulation boundary with unchanged replay output. Then tackle same-tick publication and Logs. Keep a short migration log with before/after strict counts, first divergence by recording, checkpoint results and any model/schema migration. If a previously passing recording fails, investigate before moving on.

