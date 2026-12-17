# Capture-backed simulation

## Reference evidence

The local reference is Steam build `27219645`, Unity `6000.3.28f1`. The dump's `dump-info.json` identifies GameAssembly by SHA-256 `4ac7ccf8eae5f8cdd7d8167faeba3bb9071237036214c6cbbe247d2ae44ee836`. The relevant native method listings are under `raw/cpp2il_isil/IsilDump/Assembly-CSharp/Assets/Scripts`. Field identities come from the corresponding `src` declarations. Numeric constants were checked against the matching local binary. The runtime never loads the binary or dump.

| Native evidence | Behavior implemented |
| --- | --- |
| `Models/Rounds/BloonGroupModel.GetEmissions`, `RoundModel.get_emissions` | One member uses the interval midpoint. Multiple members use an inclusive interval with a rounded single-precision gap, product and sum. Number events in group order before scheduling. |
| `Simulation/Track/Spawner.AddEmissions`, `Process`, `Simulation.Simulate` | Add the absolute start tick in single precision. Increment time before testing due events. Process equal-frame events in original index order. The inspection command shows relative model times only. |
| `Track/Spawners/AlternateBloonsSplitter.SpawnRout`, `AlternateRoundSplitter.GetCurrentActivePath` | Use the original emission index modulo path count, or the zero-based round index plus offset divided by rounds per path, wrapping or clamping. |
| `Spawner.Emit`, `Models/Bloons/BloonModel.set_Speed`, `Bloon.Process`, `UpdatePositionAlongTrack`, `Path.DistanceToPath`, `IsEndOfMap` | Ordinary start at the greater of zero and spawn distance less 1.25 radii. Multiply speed by binary32 1/60 and accumulate distance in binary32. Check the leak marker, radius clearance and final path end for a path without exits. |
| `Models/Towers/Weapons/WeaponModel.set_Rate`, `TargetStrong.GetTarget` | Truncate binary32 rate times 60 to frames. Strong ranks by model danger. Visible-target ordering is still approximate. |
| `Tower.get_SaleValue`, `TowerToSimulation.get_sellFor`, Unity `Mathf.CeilToInt` | Use the ordinary sale cap of 95%, binary32 multiplication, a ten-million cap and ceiling. The native conversion calls the same routine as CeilToInt. Captured towers retain the observed sale quote until upgraded. |
| `Path..cctor`, `DistanceToPointInfo`, `DistanceToPointInfoBloon`, `PathSegment..ctor`, `PathSegment.IsInRange`, `Attack.GetPathSegmentsInRange` | Index the raw cache with truncated binary32 distance divided by 0.01. Use a four-unit vertical offset for ordinary bloons. Test range against raw segment midpoints with a maximum segment size of seven. |
| `Weapon.Process`, `get_IsReloadReady`, `SpawnDart`, `GetEjectPosition`, `RotateToTarget`, `Vector3.get_Rotation`, `Rotate`, `AddDisplaySpaceHeight` | Acquire before the windup, then rotate and offset the shot. Preserve binary32 intermediates for degree conversion and the camera tangent. The default 60-degree camera and aim height of 10 are calibrated for this recording. |
| `BloonModel.GetTotalLeakDamage`, `BloonDegradeStepper.UpdateDamageResult`, `SpawnChildren.CreatedChildren`, `Grow.Process` | Resolve repeated child references, damage carry and layer timers. Separate surviving siblings by the smaller of 8.6 and 26.7 divided by count. Multi-child and regrowth behavior still needs independent validation. |
| `Damage.Collide`, `DamageModel.CapDamage`, `DamageModifierForTagModel.DoesApplyBonus` | Filter by properties and tags. Apply ordinary additives before the multiplier and cap, then uncapped additives. Dynamic tags, armour and fractional damage remain incomplete. |
| `BonusCashPerRoundModel.GetCashForRound`, `BonusCashPerRound.OnRoundEnd`, `PreGamePrep.AddRoadSpikesToEndOfTrack` | Model the one-based round award and optionally place the initial spikes at a distance from each exit. The original recording needs explicit settings for these values. |

The sibling checkout inspected at `90275dda02243af1db27d23ab5e38e9f414a33a3` defines the data and actions in `mod/Observation.cs`, `mod/Actions.cs` and `mod/RoundState.cs`. See [tests](tests/test_simulation.py) for boundary cases. The tests use synthetic inputs, including a case where eight emissions over 57 ticks end on frame 58 at origin zero and frame 57 at origin 120.

## What the local dump covers

[The Ghidra guide](GHIDRA.md) covers the typed pseudocode export, its warning report, and how to look up a method by name, token or address. Use `popcount-tools decompile --show Weapon.CalcRateFrames` to inspect the cached firing cadence.

`popcount-tools symbols --game <install> --out <new-report.json>` compares the supplied listings with method definitions in the installed metadata. The build fingerprint must match. For this build the simulation namespace contains 1,908 types and 13,825 method definitions. All 13,581 concrete definitions have a disassembly listing and 244 definitions are abstract. The CSV alone would omit 431 disassembled definitions. There are 1,242 listings with at least one unimplemented ISIL instruction. Inspect the original native instructions in those cases. A listing may end early and its presence does not establish that Popcount implements the behavior.

## Execution and verification

[The Zig match](native/sim/match.zig) owns tower commands, round transitions, clocks and cash. The [combat world](native/sim/world.zig) advances live entities and projectile queues. The [Zig catalog compiler](native/ingest.zig) resolves graph references before a session. Each fork retains the immutable catalog and gets independent mutable storage.

[Model checks](native/offline/sweep.zig) exercise placement, upgrades, a synthetic wave and checkpoint forks. `popcount sweep CATALOG [FAMILY]` runs 598 frames with a fork at 106 when the round is still active. `popcount sweep CATALOG FAMILY --baseline OLD` compares against a saved report. Use `--frames`, `--checkpoint` and `--jobs` to control the workload. Pass multiple family names to restrict the sweep to those families. Redirect stdout to save a report. The command exits with an error on regressions and includes the changed fields in the report. Schema 5 includes a native fingerprint over observable state, ordered entities and counters. Older report formats compare shared counters and paths only.

`zig build check '-Dcatalog=runs/resort.pcat' '-Drecording=runs/calibration/logs-medium'` also checks the local Logs capture. The replay is evidence against an independent game recording. Model checks are implementation consistency checks. Neither measures the fraction of the entire game reproduced.

## Offline behavior evidence

Use [the catalog importer](CATALOG.md) for a new offline session. It recovers the reader from the supplied local listings, checks the native binary, and decodes the installed model bundle. The Zig simulation uses the methods below. A C# declaration identifies a field or a signature. Use the matching ISIL and disassembly for the method body. For instance, the assembly for `Ability.OnPreLivesLost` uses a bitwise test for the leak condition even though the ISIL renders it as a comparison.

| Native method or model | Simulation rule | Regression coverage |
| --- | --- | --- |
| `Ability.Initialise`, `UpdatedModel`, `Process`, `ResetCooldown`, `AbilityCooldownScaleSupport.MutatorTower` | Track cooldown as remaining active frames. Retain the fraction on tier changes unless reset is requested. Apply the per-tick rate from the current support scale. | [Cooldown, charge, input and upgrade cases](native/towers/abilities/activate.zig) |
| `TapTowerAbilityBehavior.GetCustomInputClass`, `Overclock.Activate`, `TakeAimModel.TakeAimMutator.Mutate`, `Darkshift.Process` | Validate tower and point inputs before spending a charge. Rebuild affected ranges, visibility and projectile parameters from templates. | [Targeting and delayed repositioning](native/towers/abilities/activate.zig) |
| `ActivateAttack.Activate`, `ActivateAttack.Process`, `MorphTower.FinishActivation`, `MutateRemoveAllAttacksOnAbilityActivate.Process` | Use temporary weapon clocks, pause ordinary attacks when requested, and discard temporary slots on expiry. | [Transformation and upgrade checks](native/towers/abilities/activate.zig) |
| `MarkedToPop.Process`, `FilterMarkedToPop.FilterBloon`, `DesperadoMark.GetModifiedDamage` | Check phase changes when the weapon is ready. Exclude previously selected ancestors within a phase. Apply the mark multiplier to Desperado damage. | [Desperado catalog probes](native/offline/sweep.zig) |
| `Bloon.Leaked`, `Simulation.CalcDamageFromBloon`, `AbilityDamageAll.Activate`, `Immunity.UpdateImmunities` | Allow pre-leak effects to destroy the leaking bloon. Resolve immunity by base ID before consuming shield or lives. | [Passive abilities](native/towers/abilities/activate.zig) |
| `Bloon.RemoveAllMutators`, `AddMutatorForNumLayers`, `UnstableConcoctionSplash.PreDegrade` | Separate a blimp split from a layer charge. Capture the source type and fortification before degradation, then apply the two splash damage tables. | [Alchemist catalog probes](native/offline/sweep.zig) |
| `BloonscrapperAbilityBehavior.ModifyAbilityCooldownScale`, `Bloonscrapper.ConvertScrapToCash`, `ScrapProjectile.OnEmit`, `ScrapMutator.Mutate` | Convert only stored scrap. Snapshot charge for an explosion and its children. Overfill changes the shared cooldown in steps. | [Cash and sale](native/towers/abilities/activate.zig), [payload scaling](native/combat/flight.zig) |
| `TravelCurvy.Initialise`, `TravelCurvy.Process`, `RandomEmission.Emit` | Consume the initial direction draw before the spread draw. Reverse the turn when the next increment exceeds the limit. | [Catalog probes](native/offline/sweep.zig) |
| `ScaleDamageWithTime.GetDamageMultiplier`, `ScaleProjectileOverTime.CreateBonusProjectile`, `Freeze.Collide` | Calculate growth from elapsed frames. Cap child size, handle wall impact and depletion once, and require an actual tag match for freeze overrides. | [Mermonkey catalog probes](native/offline/sweep.zig) |
| `CheckAirUnitOverTrack.FilterEmission`, `EmissionOverTime.Emit`, `EmissionOverTime.Process`, `FallToGround.SetStartPosition` | Check segment centers using the five-unit radius in this build. Start each subsequent bomb at the current aircraft position. Advance vertical descent independently of the fuse. | [Delayed bomber releases](native/combat/flight.zig) |

The ordinary-model audit buys upgrades, simulates a synthetic wave, exercises supported active abilities with accelerated readiness and checks deterministic replay with `--verify`. An audit pass establishes reachability and repeatability. It cannot establish equivalence to a separate engine. Keep the saved-frame comparison, geometry comparison and any future isolated native results distinct. The Logs comparison uses explicit knowledge and aligns idle ticks at decision boundaries. Its first four rounds cover only a small subset of interactions.

## Model profile

Start with `popcount import-models SNAPSHOT OBSERVER OUT [SETTINGS]` or the [offline assembler](CATALOG.md). Use [models.json](examples/models.json) with [observation.json](examples/observation.json) as an executable fixture.

- Match the snapshot's `patch` label. The two files are hashed independently for replay. A matching label alone cannot confirm the running build.
- Set `routing.type` to `AlternateBloons` or `AlternateRound`. List independent paths in splitter order using captured `pathId` values. Supply `spawnDist` and `leakDist` in path units. The bridge returns world points and total lengths but omits the runtime distance markers. For alternate rounds also set `roundsPerPath`, nonnegative `currentRoundOffset` and `doesNotLoop`. A single lane can use AlternateBloons with one path.
- For each exact group name and child layer, supply base speed in units per second, layer HP, collision radius, danger, total current leak damage, cash per destroyed layer and camo flag. Set `child` to the next name or explicitly leave it null for a leaf. Enter end-of-round awards under `roundCash` using one-based display numbers. Set `sellMultiplier` as a fraction.
- Key towers by model name. The template includes bases for queried placement IDs and models for existing towers. Enter the ordered target IDs, base range, camo detection, weapon rate in seconds, integer damage and pierce, straight-line projectile speed in units per second, radius and lifetime in frames. Each upgrade has a zero-based path, current cost and destination model. Include only available transitions and define their destination models. Each model describes the entire resulting attack. The simulator trusts this graph for crosspath eligibility.
- For previously placed towers supply `readyIn` keyed by decimal instance ID, in ticks from the captured decision. The bridge omits this state. Use zero only for a ready tower. If tower details are present, rate, damage and pierce must agree. One unbuffed attack with one weapon is supported.
- Only profiled shop entries participate. Without a placement query there are no build sites for that tower. Positive observations are filtered for newly occupied circular footprints. Selling an initial tower cannot reveal sites that the original capture marked invalid. Shop price, free count, remaining inventory, owner, initial offers and sale quotes come from the snapshot.

## What still needs calibration

The offline clock pauses between decisions. One tick moves existing bloons, handles leaks, emits due groups, moves existing shots, then acquires targets and fires. New shots move on the next tick. A round finishes when the queue and live bloons are empty or lives run out. Reaching the end of a short preview leaves the next round idle. The engine caps a round at 65,536 emissions and one million ticks.

The cached-path backend uses the recorded collision order, segment targeting and camera transforms. Hand-authored profiles without caches retain interpolated paths and swept-circle collisions for synthetic tests. The two modes are distinguished by the model hash. See [calibration evidence](CALIBRATION.md) for checked fields. Branching damage, regeneration, camo, arc and instant attacks, blimp layers and cooldown carry are only partly modeled. Special blimp behaviors, bosses, status effects, line of sight, path junctions, heroes, powers, abilities, freeplay and arbitrary map scripts remain outside the verified scope. Hidden state cannot be restored from a decision snapshot alone.

For calibration, begin with a single ordinary path and no towers. Compare round boundaries and leaks with the same build and settings. Then add one unbuffed tower, a single upgrade and a target change. Use `compare` on a recorded Live trace. It checks round, phase, lives, shield, available cash and selected tower fields, allowing less than 0.01 world units of position error. Tick deltas are simulated minus observed, including the initial decision. The tool does not infer a win beyond the supplied trace. Individual timing and combat disagreements need isolated fixtures before a native implementation.

## Architecture decisions

Local experimenters need deterministic branches from the same inputs and a way to find the first disagreement with BloonsAgent. The game remains authoritative. A capture omits hidden state and the dump omits balance tables. Treat those as limits on what can be tested.

| Gate | Decision and driver | Trade-off and failure | Alternatives considered |
| --- | --- | --- | --- |
| Domain | The reference simulation owns per-tick state and drives the default CLI and viewer. | Compilation errors stop an episode before a match is created. | Extending the instant-hit loop hides projectile state. A complete Unity runtime is outside the evidence available. |
| Security | Accept local JSON so experiments run offline. The trusted bridge stays behind explicit capture. | Validate inputs and bound expansion. Invalid models stop loading. | Importing a dump would execute foreign code. A sandbox service adds a deployment. |
| Data | Pair a schema-1 observation with explicit patch-specific models and hash both. | More inputs to keep. Reject wrong patches and edited geometry. | A build label misses edits. A catalog database is unnecessary for local files. |
| Workflows | Advance synchronously from an idle decision through the observed rounds. | No speculative freeplay. Refuse to start beyond preview coverage. | Ending at the preview would invent victories. A background scheduler complicates branching. |
| Integration | Reuse the five pipe actions. Compare recorded effects with locally mapped tower IDs. | Partial coverage only. Report the first difference. | Raw IDs differ by process. Automatic live playback risks altering a match. |
| Boundaries | Zig compiles the catalog and advances the match. The capture adapter reads the independent frame log and compares the observations. | The importer requires a matching pair of exports. | A second simulation path would require verifying both implementations. |
| Release | Pin reference evidence and run deterministic fixtures in the existing check. | Fixtures can miss live drift. A mismatch fails tests. | Manual runs miss edge cases. Requiring an installed game would break offline CI. |
| Reliability | Limit work per round and preserve the actual end round. | Long inputs may stop with an error. | Unbounded stepping can hang. A distributed worker pool has no current driver. |
| Clients | Use the existing loopback viewer so a branch exercises the actual engine. | Playback requires recomputation. Invalid actions leave the old trace intact. | Text-only playback hides timing. A browser simulation creates another implementation. |
| Risk | Label inferred mechanics and retain build identity for calibration. | No whole-game fidelity claim until live comparisons support it. | Treating all observations as exact hides unknowns. Waiting for all models would delay testing the clock. |

Hosting, tenancy, compliance, physical safety, identity, deployment, operations, commercial and infrastructure cost gates are unchanged. No other architecture gates apply.

## Code decisions

| Gate | Decision and driver | Quicker and more elaborate alternatives rejected |
| --- | --- | --- |
| Fit | A sibling backend keeps legacy replay deterministic. | Editing demo rules, creating a second package distribution |
| Responsibilities | Separate group expansion from combat so a raw preview alone can be checked. | Inline expansion, plug-in discovery |
| Interfaces | Reuse state, shop, placements, step, fork and replay for existing policies. | A bespoke loop, an RPC server |
| Data | Round individual binary32 operations for the observed clock and speed formulas. | Double arithmetic, a full numeric emulation layer |
| State | Each fork owns its mutable state and returns detached observations. | Shallow copying, a persistent object graph |
| Abstraction | Explicit model transitions cover different upgrades and child layers. | Fixed stat bonuses, a behavior scripting language |
| Errors | Missing data or unsupported actions fail before submission. | Guessing defaults, an exception hierarchy per field |
| Resources | Read local files through the existing CLI and bound emission counts. | Unbounded arrays, streamed storage |
| Dependencies | Use standard library math and binary32 conversion for portability. | Implicit platform rounding, adding a numerical runtime |
| Security | Check data shapes, finite values and references at import. | Blind dictionary access, a schema service |
| Performance | Sort by due frame and emission index once per round. | Scanning all groups each tick, a general event runtime |
| Configuration | Supply explicit model JSON because the reference has no balance bundles. | Hardcoded prices, a global configuration manager |
| Compatibility | Version the backend and preserve schema-1 capture defaults. | Relabeling old traces, migrating the demo ABI |
| Tests | Combine hand-computed timing vectors, mock pipe calls and replay. | Checking only victories, coupling CI to a match |
| Observability | Include decision number and field on disagreement. | A boolean result, remote telemetry |
| Readability | Document reference locations and assumptions alongside a runnable small example. | Unexplained constants, generated listings |
| Enforcement | Use independent assertions in unittest and the existing project check. | Manual inspection, a new build system |

Concurrency and cancellation are unchanged. No additional code gates apply.
