# Simulation migration on build 27219645

The target is the existing single-process Zig CLI and C library on Windows. The reference is the supplied build, with independent recordings for observable behavior. Preserve local inputs, strict comparisons, branch determinism and offline data generation. Stop before training.

## Design decisions

| Architecture gate | Decision and driver | Cost or failure mode | Alternatives ruled out |
|---|---|---|---|
| Domain | The catalog owns behavior parameters. The match owns clocks and ordered actors. | Import omissions require recompilation. | Owner heuristics, a second engine |
| Data | Use the existing attack interval and distinguish presence at import. | Older archives retain their original behavior. | Patch archives in memory, new archive format |
| Workflow | Keep synchronous tick phases with explicit creation boundaries. | Order errors can surface many ticks later. | One global flush delay, an event bus |
| Integration | Keep evidence comparisons strict and inspect order separately. | Missing native fields bound the claim. | Compare totals only, require a new observer for legacy inputs |
| Modules | Give spatial queries and order tracking typed inputs. | Callers must pass aligned slices. | Rename files only, separate processes |
| Release | Compare each change to the same local manifest and retain old inputs. | A mismatch keeps verification open. | Replace old recordings, require Unity in CI |
| Reliability | Measure a fixed batch and fork active matches. | Synthetic agreement cannot verify native behavior. | Check wins only, distributed load tests |
| Operations | Limit diagnostics to selected ticks in a single replay. | Truncated diagnostics need a narrower window. | Always log, external telemetry |
| Security and identity | Use the same local user and read-only pipe checks before control. | Denied connections stop the check. | Broader ACLs, an extra server |
| Risk | Record first disagreements and separate coverage from fidelity. | Some scenarios require new evidence. | Infer parity from coverage, delay all fixes until exhaustive capture |

Hosting, compliance, physical safety, client platforms, deployment, commercial terms and infrastructure costs are unchanged.

| Code gate | Choice and driver | Alternatives ruled out |
|---|---|---|
| Fit | Reuse Shot history for initial projectiles. | Hardcoded resets, custom spike actor |
| Responsibilities | Keep extraction, simulation and replay separate for reproducibility. | Fix the comparator, duplicate the runtime |
| Interfaces | Use explicit slice inputs to isolate queries. | Pass a whole match, abstract provider objects |
| Types | Preserve binary32 arithmetic and integer ticks for exact replay. | Float tolerances, numeric emulation |
| State | Preserve factory holes and process order at forks. | Copy dense indices only, replay from tick zero |
| Abstraction | Share conversions for the same behavior. | Per-owner logic, dynamic dispatch |
| Errors | Retain named errors on malformed data and mismatches. | Silent defaults on invalid data, exception hierarchy |
| Resources | Reuse match scratch space and bound trace output. | Allocate on every contact, external pool |
| Concurrency | Keep one synchronous publisher for deterministic order. | Unordered callbacks, concurrent actor queues |
| Dependencies | Use the existing standard library and observer bindings. | External scripts at runtime, dependency injection framework |
| Security | Request only local pipe access with a single submission. | Change listener permissions, introduce credentials |
| Performance | Benchmark the uninstrumented replay path. | Optimize by guesswork, replace the engine |
| Configuration | Opt into diagnostics per invocation for reproducible runs. | Global debug state, configuration service |
| Compatibility | Treat absent capture fields as unobserved and compare every supplied value. | Rewrite old captures, fork the schema |
| Tests | Recheck strict recordings and checkpoint continuations. | Win-only checks, per-tower fixture suite |
| Observability | Keep causal order visible alongside sorted frame checks. | Dump final counters, record every tick by default |
| Readability | Document behavior at its phase with native method addresses. | Unexplained timing constants, generated code |
| Enforcement | Use Zig builds, standalone audits and replay exit status. | Manual inspection alone, new CI framework |

No additional gates apply.

## Evidence and migration

Use the local directory `runs/parity-22676/revision-1797211355503`. The original nineteen rows, source captures and PCAT files remain intact. `base.jsonl` reproduced 12 passes and 7 failures. The replacement manifest `suite.json` points only the two affected Medium rows at reassembled catalogs. PCAT version 96 and the public API are unchanged. Old files still load. Reassemble catalogs from source for any starting projectile whose omitted clear interval would otherwise be indistinguishable from a disabled behavior.

| Independent change | Strict result on 19 | Evidence |
|---|---:|---|
| Reproduction | 12 | base.jsonl |
| Preserve ClearHitBloonsModel even when the interval quantizes to zero | 14 | spikes.jsonl |
| Use the movement step before Grow changes the layer | 15 | grow.jsonl |
| Extract factory bookkeeping and spatial queries | 15 | split.jsonl byte-identical to grow.jsonl |
| Separate collision, weapon and travel work | 16 | full-volley.jsonl |
| Subsequent targeting, status, weapon and support corrections | 16 | First 19 rows of gate.jsonl |

The two unchanged reports have SHA-256 `09cdfb96afb8ed6e29c0b7cd5dd6b815ebb52f5325c02b2b508b7f91b00eac10`. The extended manifest adds independent seeds, overlapping prefixes and controller checks. A case count is not a count of independent games.

### What changed in the execution model

- Import now distinguishes absence of ClearHitBloons from its zero-frame encoding. The observer retains the raw interval. Compiled projectiles carrying the behavior clear history at least once per tick as in fc25a0. Dark Castle and Chutes use the same mechanism as other attacks. The two new catalogs passed the field audits.
- Grow.Process (1350df0) and Regenerate (13511b0) are separate from damage-driven layer changes. At Cornfield tick 32,025 the GreenRegrow still advances 0.9375 before becoming YellowRegrow. The late step is 325.25006. Keep movement, regrowth and status expiration distinct. This replay does not exhaust every slow and growth blocker combination.
- [Factory order](native/sim/factory.zig) tracks holes, tail replacement, flush epochs and dense remapping separately from process indices. [Weapon order](native/sim/process.zig) preserves registrations across binding by owner and slot. Simulation.Simulate (bf99d0) walks process objects and FlushProcessList (bf18c0) removes destroyed entries. A newly added attack can follow an older weapon on another tower. Replacing an attack with unrelated behavior at the same slot remains an identity risk.
- [Grid queries](native/combat/grid.zig) and [path leaders](native/combat/targeting.zig) operate on explicit inputs. CollisionChecker.Process (1271b20) visits projectile factory order. Existing contacts use the previous spatial snapshot. Publish contact children when that iterator closes. Refresh leading candidates after contacts, visit registered weapons, then run travel delegates marked during collision. Arrival children are published after those weapons. A new shot does not travel immediately. The uncached path retains its legacy sequencing.
- [Split work](native/combat/branches.zig) keeps damage branching depth-first. Sibling insertion order, entrance clamping, movement-relative status damage and seeking motion matter even when the same layers eventually pop. Cubism tick 23,794 originally gave the splash the Ninja's contact. The whole arc now matches.
- Weapon.Process (f41f80) and UpdatedModel (f43470) use the current period with the previous emission time. Retain the origin for ordinary reloads and identifiable support/supplier continuations. Keep pauses and bursts distinct. At Logs tick 55,756 the new support periods were 384 and 480. Native emissions at 55,923 and 56,018 include the 15-frame windup. Lost-target throws keep the last valid point and use the display heading, which a concurrent ally throw can change (110ce60 and f40350).
- TrackTargetSupplier.GeneratePoints (1134430) shuffles a stable distance order. Wrap currentPoint at lookup (1136dc0), allowing a list to grow between calls. At Logs tick 49,341 the lookup uses position 45 of the expanded list. At 57,443 friendly targeting consumes two synchronized draws before the caltrop offsets. That shot now targets (−79.730644, 15.181301).
- InstantDamageEmission (f33870) creates a projectile even if it is destroyed before the next collision pass. Retain its vacant slot. In Logs a Sniper shot at 66,468 left a hole, the flush at 66,480 filled it with the last Ninja shot and that shot spent pierce ahead of its siblings at 66,482. Ignoring the hole let aggregate damage hide the first error.
- Support.Initialise (10cfbc0) registers a zone. New range and visibility effects on other towers wait for simulation processing. Pending membership survives same-tick actions and forks. Tower.CanTargetCamo (d09410) queries a Village's own visibility behavior immediately. The private observer reports the explicit target ID `None` for a tower without target types. The adapter recognizes that sentinel only for an empty mode list with no selectable target. The comparison still requires no simulated mode.

The static root-level import scan went from 137 files with 102 mutually reachable from World to 134 with 98. Across all subdirectories it went from 258 with 118 mutually reachable to 261 with 116. These counts measure source dependencies. World and Match are still coupled. No second engine, change to floating-point tolerances or native-state injection was introduced.

### Reproduction

```powershell
$dir = 'runs/parity-22676/revision-1797211355503'
$pc = './zig-out/popcount-dev.exe'
$cases = Get-Content "$dir/all30.json" -Raw | ConvertFrom-Json
& $pc compare-suite "$dir/all30.json" > "$dir/replay-$([guid]::NewGuid().ToString('N')).jsonl"
$c = $cases[27]
& $pc compare $c.catalog $c.trace $c.frames --events 66482
```

The suite exits nonzero on a discrepancy. Trace a single tick to see ordered records, including factory and process indices, grid candidates, rejections, pierce, history, layer, publication and RNG draw index where available. The buffer holds 4,096 events and 256 boundary samples and reports dropped records. It is absent from ordinary execution. Boundary diagnostics include the synchronized lookahead after each completed action. Native IDs and Zig IDs have separate namespaces. Use positions, owner mapping and creation order to identify corresponding actors. The strict sorted frame comparison still determines acceptance.

## Five validation milestones

### 1. Multi-map recordings

The final development build passed 22 of 22 steps and all 5 tool protocol tests. The unmodified historical inputs reproduced 12 passes. With affected Medium catalogs reassembled the same 19 cases give 16 passes, retaining every original pass. The expanded gate gives 25 passes and 5 failures in `gate.jsonl`. Passing cases account for 477,235 sampled frames and 12,802 fires including overlapping prefixes. This is an open fidelity gate.

Each row below identifies a local case in manifest order, starting at zero. The fixed comparison checks every available frame and decision. A dash in the frame column means the source contains decisions only. Full traces include the first failing decision. See [the separate native report](NATIVE_REFERENCE.md) for reset and batching controls.

| Row | Recording | Before | Current observation | Sampled frames on pass |
|---:|---|---|---|---:|
| 0 | Logs Medium combined | pass | pass | 16,179 |
| 1 | native3 dart6 | pass | pass | 1,511 |
| 2 | native3 ninja6 | pass | pass | 1,308 |
| 3 | native3 ninja10 | pass | pass | 10,184 |
| 4 | native3 sub6b | pass | pass | 1,835 |
| 5 | native3 opening | pass | pass | — |
| 6 | native3 sub2 | pass | pass | — |
| 7 | native3 dart | pass | pass | — |
| 8 | native5 sub | pass | pass | 12,725 |
| 9 | native5 upgraded | pass | pass | 21,929 |
| 10 | Cubism native5 full | round 22, tick 24,162 | decision 70, round 52, tick 73,554 | — |
| 11 | Cubism native4 full | round 22, tick 24,160 | decision 88, round 61, tick 90,784 | — |
| 12 | Cubism arc | round 22, tick 23,794 | pass | 24,714 |
| 13 | Dark Castle Medium | round 3, tick 3,813 | pass | 4,366 |
| 14 | Chutes Medium | round 3, tick 4,797 | pass | 7,050 |
| 15 | Logs air full | round 21, tick 31,343 | decision 65, round 50, tick 79,046 | — |
| 16 | Logs ninja | pass | pass | 16,162 |
| 17 | Dark Castle CHIMPS | pass | pass through defeat | 2,114 |
| 18 | Cornfield | round 25, tick 32,025 | pass | 32,810 |
| 19 | Logs seed 953786709 | new | pass through 22 | 32,153 |
| 20 | Cubism seed 747103971 | new | pass through 32 | 35,642 |
| 21 | Cubism seed 590771201 | new | pass through 36 | 42,919 |
| 22 | Cubism q5 full | new | decision 88, round 61, tick 91,004 | — |
| 23 | Logs seed 180861469 | new | pass through 35 | 49,780 |
| 24 | Logs private actions | new | pass, all tick deltas zero | — |
| 25 | Logs visible controller | new | pass, idle deltas below | — |
| 26 | Logs q6 | new | pass through 42 | 62,509 |
| 27 | Logs q7 | new | pass through 46 | 68,705 |
| 28 | Logs q8 Village | new | pass through 22 | 32,640 |
| 29 | Logs q9 | new | decision 65, round 50, frame 1,753, tick 78,468 | first difference at line 80,808 |

### 2. Combat timing

The old Logs and Cubism cases have no frames at their first remaining mismatch. The listed round is the one started by the command. Error messages after a round can show the next round.

- Row 10 reports Ninja damage 33,360 against 33,359. Obtain an instrumented frame capture around the first round after the Village visibility upgrade. Check target qualification, projectile lifetimes and support application.
- Rows 11 and 22 first disagree on cash in the round after Glue Gunner placement and five upgrades. The q5 synced peek matches through decision 87, then changes from expected 948877058 to 310182733. Zig ends 14 ticks late. Row 11 gives 7361.000018313527 against 7361.000029698014. Row 22 gives 7361.000017985702 against 7361.000026449561. Capture the first divergent contact and glue application before inspecting reward rounding. No tolerance was added.
- Row 15 reports Ninja damage 28,475 against 28,703. The new seed has matched RNG peeks through the upgrade at decision 64. In the new frames the intermediate failures involved shrapnel rotation at 69,607, hit exclusion at 76,794 and stun expiry at 77,483. Vector2.get_Rotation (1285b20) performs a single-precision conversion. EmitOnDamage.Collide (fe17a0) adds the current layerId to each fragment's collidedWith list at offset 0x160. Zig keys that exclusion by bloon ID and layer, which still needs verification on regrowth back to the same layer. SlowMaimMoab.Collide (1004220) installs a round-time mutator. ProcessMute (1276ef0) consumes the first tick before movement.

The latest q9 discrepancy concerns native shot 118648 and Zig shot 5736. Before tick 78,468 both are at (−72.94910, −20.85815) with two pierce left. Native moves to (−76.36693, −17.208708), Zig to (−73.88727, −15.946957). All three nearby Reds are rejected by Zig hit history. Check TrackTarget.GetNewTarget (1019de0) and the collision callback (1019bc0) across the preceding five ticks. Record the current and previous target, search deadline and hit list for that volley. Comparing one frame alone cannot distinguish stale targeting from a different inherited hit list. The q9 native control still repeated all 65 decisions and the complete 79,221-frame recording.

### 3. Interactions and abilities

Both six-job Logs sweeps visited 1,748 profiles with 3,016 upgrades each and no failures. Policy activated 61 distinct abilities 344 times. Reversed stress activated 60 distinct abilities 334 times. Resort and Cubism each visited 14 paragon profiles and activated 16 abilities. The interaction audit checks an unprocessed zone fork, one idle tick, Overclock, sale and an unchanged control. Village range changed from 40 to 44, Dart range from 32 to 35.2, and the upgrade price from 140 to 120. These are offline coverage and consistency checks. They do not prove native parity for every ability.

### 4. Difficult maps and late rounds

During migration the Standard and Reverse synthetic routing audits reached round 100 on Another Brick, Cornfield, Infernal, Workshop and Dark Castle. Their synthetic resources make them routing checks. Generated waves reached round 150 on the extended Logs catalog. The original extended plan ends in defeat at round 111, tick 283,668 on the final engine. The tactical command correctly reports IncompleteProgram because commands at round 124 were never submitted. The same plan on an intermediate build before the Sniper shrapnel and status changes survived through 130. The saved prefix through 111 reproduces the earlier defeat. Its checkpoint replay verified 159 decisions and 106 restores at interval 120. There are nine fortified and 22 regular ZOMGs in this wave. Test the impact of Sniper layer exclusions and stun duration against a short native case before using this as a strategy benchmark. No late-round native recording establishes which outcome is correct. Native post-100 agreement remains untested.

| Zig checkpoint replay | Commands | Forks | Result |
|---|---:|---:|---|
| Cornfield | 31 | 20 | next round 26, tick 32,832 |
| Dark Castle | 4 | 2 | defeat at 2,116 |
| Cubism | 138 | 95 | victory at 201,783 |
| Logs air | 142 | 95 | victory at 245,355 |
| Logs extended, original prefix | 159 | 106 | defeat on 111 at 283,668 |
| Logs extended, one target change | 188 | 126 | round 132 at 386,741 |

Changing only the Sniper priority immediately after the upgrade on 111 produced two useful controls. Cycling forward lost on 131 at tick 418,793. Cycling backward cleared 131 and reached 132 at tick 386,741. [The reproduction commands](ROUND100.md) derive that program without editing the old one. Local inputs and recording are `strong-plan.json` and `strong-late.json`.

These are self-replays. In particular, both victories still have earlier native discrepancies.

The four-lane, one-job development bench on the same Logs catalog changed from 504,568 ticks in 27.027 s (18,669 ticks/s) to 503,790 in 29.687 s (16,970 ticks/s). Both made 684 decisions with 382,932 legal choices and 210 rounds. The decision hash changed from `0ad10d7703b340a4` to `6b34494365db1e65`. The measured rate declined about 9.1%. This is a single pair with different trajectories. Profile the added per-tick checks on identical replays before attributing the cost.

### 5. MCP and observation equivalence

The schema audit found 59 tools with no missing entries. The Windows same-user pipe returned access denied from the Y: client. The equivalent local installation under LocalAppData worked with a mock and the live read-only state request without changing ACLs. Keep the mailbox and pipe checks separate. No cause at the OS policy level has been established.

The live solo check placed a Ninja at (−36, 0) with starting cash, changed First to Last and back, and left 220. It did not start a visible round. The private repeated program compared three actions with exact ticks. The combined visible controller trace has idle tick deltas of −1360, −1363, −2164 and −2168 under the existing visible-clock rules. The separate observer fragment has no completed rounds and correctly fails frame validation with MissingRounds. Six labels were exported from the earlier Logs Medium recording. Full live action, event and observation equivalence remains open. No model training was run.


