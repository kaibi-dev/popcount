# Roadmap to verified solo parity

Target Steam build 27219645, game 58.2. Keep one independent Zig simulator, the existing CLI and C ABI, checkpoint replay and offline data generation. New catalogs use PCAT 116 and the reader accepts PCAT 96 through 115. Stop before training. The [migration report](MIGRATION.md) records the measured baseline and design trade-offs. The [native experiments](NATIVE_REFERENCE.md) establish the limits of the current observer.

**Current work follows the [engine behavior inventory](ENGINE_PARITY.md).** All 30 original cases and both detailed round 61 recordings pass with rebuilt catalogs. All four same-seed follow-ups pass through round 100. The separate Cubism sweep passes 72 completed one-round starts up to 500, including 27 detailed repeats. The round 500 Sniper 502 reference hit the tick limit. Continue reviewing the underlying transitions and their callers even for mechanics that have passing recordings. The five original findings below remain as historical context.

The [verification workflow](VERIFICATION.md) records separate development and holdout outcomes. Follow the new mismatch list and the source ledger alongside these historical cases. The tick 61 Ninja and upgrade-time Engineer differences have narrower fixes. Their complete recordings still fail strict verification.

## Historical findings from the 25-pass baseline

The saved strict comparison passed 25 of 30 rows, including overlapping prefixes. Rows are zero-based. These are observations and experiments, with no assumption that two similar symptoms have the same cause.

| Row | First observed difference | Experiment |
|---|---|---|
| 29, Logs q9 | Round 50, tick 78,468. Same incoming position and two pierce left, different outgoing direction. Zig rejects three nearby Reds from hit history. | Trace the volley from 78,446 through 78,468. Find the first unequal history entry, target, eligible candidate, search deadline or turn calculation. |
| 15, Logs air | Decision 65, round 50. Ninja damage 28,475 native versus 28,703 Zig. | Replay the original separately. Capture the upgrade and next volley. Test any q9 explanation on this seed. |
| 10, Cubism | Decision 70, round 52. Ninja damage 33,360 versus 33,359 after a Village upgrade. | Trace zone registration, visibility at target selection, firing, contact order and expiry. |
| 11 and 22, Cubism | Decision 88, round 61. Small cash differences after Glue changes. In q5 the RNG peek agrees through 87 and Zig finishes 14 ticks late. | Find the first different contact, effect, movement step or synchronized draw. Inspect reward arithmetic if the preceding events match. |

Preserve each original capture. If the seed or template cannot be reproduced, record a new paired case and label it separately. Keep the original failure open until its own strict replay passes.

## Organize around state ownership

The last import audit found 134 Zig files directly under `native/` and 116 of 261 files in the dependency cycle containing `World`. Moving files changes paths. Breaking that cycle requires changing which code can see and mutate state.

| Destination under `native/` | Responsibility and boundary |
|---|---|
| Root | Keep thin build, CLI, C ABI and standalone audit entry points where Zig requires them. Preserve existing invocations. |
| `core/` | Numeric and path primitives, clocks, IDs and random streams. No match or catalog dependency. Start with `track.zig` and `random.zig`. |
| `catalog/`, existing `assets/` and `ingest/` | Separate immutable definitions and archive validation from extraction. Split mutable weapon state out of shared model inputs before moving those definitions. |
| `sim/` | Match and world composition, tick driver, binding, registration, factory flush, lifecycle and checkpoint ownership. Keep one ordered writer per match. |
| `combat/`, `bloons/` | Combat owns queries, flight, emission, collision and damage traversal. Bloons own layer transitions, regrowth and effect state. Pass explicit data across that boundary. |
| `towers/`, `maps/`, `economy/`, existing `boss/` | Group shared behavior first, then family-specific implementation. Keep weapon cadence and support together by responsibility. Isolate map rules, placement, prices and rewards. |
| `replay/`, existing `bridge/`, offline tools | Comparisons, recordings, calibration and external protocol translation consume the runtime. Keep runner, label export and planning dependencies out of ticks. |

The driver supplies typed, phase-specific views and bounded mutation operations. A query gets candidate order, snapshot geometry and the live fields it needs. It returns a result to the owning phase. Keep immediate callbacks synchronous where native order requires it. Avoid hidden world access via generic parameters, a universal event queue or an interface per tower. Split read-only data from mutation incrementally so the cost of passing more explicit inputs is visible in review.

## Implementation order

1. **Freeze and map.** Reproduce the saved gate. Add a repeatable whole-tree Zig import report covering build roots, cycles and reverse edges. Allow existing debt explicitly. Reject new runtime imports of replay, bridge or extraction code and new back edges to `World` or `Match` from extracted leaves. Move the two independent core files in a mechanical change. Report cycle membership separately from directory counts.
2. **Make the first difference explainable.** Extend [bounded diagnostics](native/sim/events.zig) and the private observer with opt-in windows. Match native shot 118648 to Zig shot 5736 by owner, emission order and parent lineage. Capture old/new targets, search timing, ordered candidates, rejection reasons, layer history, grid epoch, process/factory positions and RNG where observable. Check TrackTarget callbacks at 1019bc0, 1019de0 and 101a2d0 against the local dump and Ghidra export. Repeat trace on/off across resets. Require identical common observations, including all 79,221 q9 frames, and zero dropped diagnostic records in the selected window.
3. **Separate identity from storage.** Test whether a hit follows a bloon, a particular layer lifetime or an inherited parent exclusion. Use EmitOnDamage.Collide (fe17a0), split siblings and regrowth back to the same model as controls. Replace approximations only where demonstrated. Centralize identity and history transfer across emission, binding, resets and forks. Prove a fork immediately before a disputed contact produces the same continuation.
4. **Make ordering explicit.** Walk Simulation.Simulate (bf99d0), FlushProcessList (bf18c0) and CollisionChecker.Process (1271b20). Distinguish registration lifetime from an owner/slot match in [process restoration](native/sim/process.zig). Preserve [factory holes](native/sim/factory.zig), stale spatial snapshots, child publication, weapon visits and travel order. Check same-slot replacement, upgrade and sale against uninterrupted execution. Compare cached and legacy execution where both apply.
5. **Resolve effects, then targeting.** Record application, first consumption, refresh, stacking and expiry relative to movement and visibility updates. Use the Village and Glue cases to test those rules. Extract seeking from [flight](native/combat/flight.zig) into a query with explicit candidate order, eligibility, retained target and search timing. Verify tie order and binary32 turning. If q9 proves an isolated targeting error earlier, fix it immediately and retain the witness.
6. **Finish the migration and measure.** Move remaining families as their dependencies become explicit. Require each extraction to remove an identified reverse dependency or isolate a documented responsibility. Profile identical uninstrumented replays and report repeated timings, allocation counts and independent-match scaling. The earlier 9.1% rate decline involved different trajectories. Establish a comparable baseline before optimizing.

## Review and regression rules

Use Zig 0.17.1 on Windows with UCRT. Run the build and [reproduction commands](MIGRATION.md#reproduction) using fresh output paths under ignored `runs/`.

```powershell
zig build cli lib tools check check-tools -Ddev -Drecording=runs/calibration/logs-medium --summary all
```

- **Mechanical change** — require byte-identical suite JSONL to the immediately preceding baseline, including failing rows. Compare hashes, run affected standalone audits with `-lucrtbase` and check public entry points.
- **Behavior change** — use one evidenced rule per change. Save a minimal witness, native method reference and before/after first difference. Preserve every pass and every previously matching prefix. Recheck fork, rebind and reset. A later failure is progress and remains open.
- **Evidence** — distinguish comparison failures from execution errors. Inspect every row even when the suite exits nonzero. Keep exact floats, ordering, RNG observations and terminal results. Never inject reference state or relax the comparator. Mark unavailable fields unobserved.

## Five completion gates

Maintain a versioned coverage ledger by build, map, mode, behavior, program and seed. Distinguish native matches, mismatches, synthetic coverage and missing observations. Reserve fresh seeds and programs for independent validation.

1. **Multi-map evidence** — reproduce the 30 rows, add missing frame captures and require repeatable seeded native controls with manifests and first-divergence reports.
2. **Combat timing** — pass 30/30 plus independent holdouts with exact available decisions, events, frame digests, RNG and outcomes. Checkpoint continuations and parallel Zig matches must agree with serial execution.
3. **Interactions and abilities** — turn the 1,748-profile sweeps into a coverage inventory. Add native witnesses for distinct mechanics, combinations, sales, upgrades, ability timing and effect removal. Track uncovered variants explicitly.
4. **Difficult maps and late rounds** — verify Standard and Reverse routing, obstacles, multi-lane behavior and post-100 outcomes with native runs. Include both Logs round-111 programs and continuous freeplay with prior-round state. Keep synthetic round-150 generation separate.
5. **MCP equivalence** — replay complete allowed solo rounds through the client and compare legal masks, accepted and rejected actions, ticks, events, observations, labels and terminal results. Keep visible-clock and private-host checks distinct. Schema coverage alone leaves this gate open.

Report parity only for the verified scope. List remaining unknowns and stop before model training.

## Native evidence work in parallel

Use [Reference.ps1](tools/Reference.ps1) and [CompareReference.ps1](tools/CompareReference.ps1) with local manifests and bounded captures. Start with 1,024 ticks per recording page or 4,096 per decision request. Measure simulation time separately from startup, callbacks, collection, serialization, IPC and disk. Report queue throughput under comparable load.

Keep one live private simulation on the Unity thread per isolated host. Shared factory cleanup, messaging and callbacks make interleaving unsafe to assume. Require independent writable profiles, saves, routing, mailboxes and lifecycle before testing multiple processes. Compare serial A/B/A and B/A/B controls against concurrent runs with reversed assignment. Reject any divergence before measuring scaling, CPU and peak memory. Keep current-user access, local-only evidence and offline solo restrictions. No co-op, paid purchases, persistent unlock changes or save overwrites.
