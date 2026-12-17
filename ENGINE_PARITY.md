# Solo engine behavior on build 27219645

Start from the supplied Simulation, Models and Data code. Use SimulationTests to find independent expectations. Recordings exercise selected paths through these rules. Passing a recording never closes the surrounding class or mechanic.

## Current result

The PCAT 116 round-500 replay matches 38 of 55 attempts at internal level. Another 12 differ and five remain inconclusive. All 17 prior passes held. The [verification report](VERIFICATION.md) identifies 21 new passes and the remaining failures. The review ledger still has 13,326 concrete Simulation methods without a review. The fixed benchmark also includes three older passing programs. Of 3,682 programs, 41 pass (1.11%) and 3,624 remain untested. Full engine parity is unproven.

The [verification workflow](VERIFICATION.md) adds decision and tick RNG comparisons, weapon order and ownership, model names and actor continuity. The new development and holdout cases expose open failures. Read those results alongside the earlier suites below.

Full solo behavior parity remains open. All 30 original trace cases pass with the existing regression catalogs and again after rebuilding all 15 local catalogs used across the suites. The two original detailed recordings match through round 61. Four same-seed follow-ups match through round 100. These checks overlap and give no percentage of engine coverage.

Two older bridge captures have different absolute polling times. The checker reports eleven nonzero tick offsets across rows 0 and 25, including initial readings. It checks the state fields for these bridge traces and treats timing offsets separately. All six detailed regressions and all completed late starts have zero decision tick differences. See [calibration](CALIBRATION.md) for the capture conventions.

| Original row | Map | Seed | Decisions | Sampled frames through round 100 | Height evidence |
| ---: | --- | ---: | ---: | ---: | --- |
| 10 | Cubism | 649125254 | 138 | 201,049 | XY only |
| 11 | Cubism | 288359968 | 138 | 200,638 | XYZ |
| 15 | Logs | 397233841 | 142 | 244,336 | XYZ |
| 22 | Cubism | 590771201 | 138 | 201,129 | XYZ |

The six detailed comparisons cover 1,038,765 sampled frames, 14,066,366 bloon states, 19,312,074 projectile states and 122,207 weapon fires. The checker compares height on 9,879,105 bloon states and 14,790,329 projectile states. The original recordings and row 10 omit height. An end event replaces the final actor sample. The original standard comparisons used multisets including multiplicity. The [continuity rerun](VERIFICATION.md) also checks live actor histories within each round. The six recordings still leave projectile model identity, list order, hidden RNG state and complete callback order unverified.

The four follow-ups come from private offline game simulations. The Logs run combines captured Logs geometry with Cubism CHIMPS rules on a private clone. All 142 recorded actions and resulting states match the original Logs trace. The original recordings remain intact. These programs and seeds informed the implementation, so independent holdouts remain open.

PCAT 116 stores InstantModel position, height and expiry rules for non-colliding projectiles. PCAT 115 orders the Chilled slow with other mutations. PCAT 114 stores the pierce grant on a projectile. PCAT 113 records the parent-relative turn before arc spread. PCAT 112 distinguishes projectile aim from owner rotation. PCAT 111 adds sentry rotation and the projectile identity of a full trap pickup. PCAT 110 adds the tower rotation flag for line emissions. PCAT 109 records the rod projectile, its placement timer and a separate fractional balance for life-based pierce. PCAT 108 stores the attack name used to retain weapon registration order through setup upgrades. PCAT 107 records sentry deployment rules, child identities and scheduling cursors. PCAT 106 separates rotation after spread from the base bearing. Reassemble from the game assets to also separate angle filter and pierce refresh intervals. PCAT 105 records weapon, projectile and orbit display model names. PCAT 104 adds the orbiting display projectiles to the attack model. PCAT 103 stores projectile height curves. PCAT 102 records explicit secondary camo detection and signed animation offsets. PCAT 101 retains a copied target's height, model offset and object reference for delayed child emissions. PCAT 100 adds cascading timers and regrowth override state. PCAT 99 preserves shared collision arrays across layer variants. PCAT 98 added regrowth overrides, projectile-origin checks, uniqueness and initial collision clocks. Versions 96 through 115 load with defaults. Reassemble for omitted model fields.

## Independent late-round starts

All 72 completed one-round probes match at all 783 decision boundaries, including tick counts. The 27 detailed captures repeat a subset of those cases. Their recorded actions and boundary states agree with the corresponding originals. The detailed checks cover 235,737 sampled frames, 4,303,893 bloon states, 1,270,850 projectile states and 28,969 weapon fires with matching clocks. Every actor sample includes height.

Each probe starts a private Cubism Hard Clicks clone with Psi, seed 424242, 1,000,000 cash and 16,000,000 lives. The isolated starts exclude prior rounds' RNG use, cooldowns, effects, projectiles and purchases. The game was closed after recording and the original observer DLL was restored and checked by SHA-256.

| Program | Starting rounds | Completed | Detailed |
| --- | --- | ---: | ---: |
| Empty track | 81, 95, 98, 100, 101, 111, 119, 120, 130, 135, 139, 140, 141, 142, 150, 160, 180, 200, 250, 300, 500 | 21 | 7 |
| Seven towers from [the Cubism program](examples/cubism-100.json) | 81, 98, 100, 120, 140, 141, 150, 200, 500 | 9 | 0 |
| Sniper 502 | 81, 98, 100, 140, 150, 200 | 6 | 1 |
| Ice 205 and Bomb 205, individually | 100, 140, 150, 500 | 8 | 5 |
| Sniper 025, Boomerang 502, Druid 015 and 250, Wizard 052, Super 203 and Spike Factory 205, individually | 100, 140, 150, 500 | 28 | 14 |

The separate round 500 Sniper 502 reference reached the one-million-tick limit. That case is inconclusive and excluded. The successful runs cover one seed and a limited set of placements. Continuous late freeplay, more seeds, other maps and untested ability combinations remain open.

### Working back from the discrepancies

The local file `phase2/late/discrepancies.json` lists every case in descending round order. It retains earlier differences from several revisions, so those entries do not measure a single starting build. The raw traces, frame recordings and result streams remain alongside the report.

* Empty tracks exposed two independent errors. The first round 500 simulation ended 120 ticks early with 307,036 fewer lives. Recomputing post-80 leak values fixed the life cost per layer. Freeplay group pricing also changed the generated wave and its duration.
* The single-tower runs exposed class-specific freeze, stun and damage rules, projectile collision exclusions, clock changes on life loss, delayed cleanup and secondary camo detection. A separate run with the seven-tower defense could hide these differences.
* On round 150 the permanent Phoenix fires after older bloons move. At tick 2,505 a faster MOAB has overtaken the leading ZOMG. The weapon reads the published target order and the target's live position.
* Round 500 ticks 296 through 301 distinguish the lightning split's collision history from its shared reservations. At tick 303 a new vine band damages a BAD. Zone membership uses the previously generated radius. Round 150 independently distinguishes this order at tick 542.
* Orbit owns three noncolliding projectiles alongside a separate damage weapon. Once those positions matched, round 500 tick 140 exposed ricochet targeting before the victim moved. Delayed retargeting uses the published path segments and live positions on the projectile's processing turn.

## Source coverage

The [review ledger](tools/behavior-reviews.json) links individual native identities to the Zig implementation, a rule, a discriminating check and unresolved cases. The 244 entries are partial reviews of 225 Simulation methods and 19 Models methods. Many earlier implementations have no entry yet. Neither a missing entry nor a shared function address establishes behavior.

| Namespace | Concrete methods | Distinct body addresses in namespace | Abstract | Explicit review flags on concrete methods |
| --- | ---: | ---: | ---: | ---: |
| Simulation | 13,581 | 11,101 | 244 | 44 |
| Models | 11,214 | 9,363 | 74 | 19 |
| SimulationTests | 224 | 131 | 6 | 3 |
| Data | 4,228 | 2,584 | 30 | 34 |

All 29,247 concrete methods in those pinned indexes have a local body and a report entry. Ghidra also emits ordinary warnings, including 10,193 Simulation methods. Treat generated C as a reading aid. Check ambiguous constants, branches, generic dispatch and layouts against the instruction listing. Global helpers, external libraries and indirect calls can fall outside these four indexes. For example, the immunity rule also depends on the static initializer and method at RVA 5165E0 in `btd6_engine_dump/raw/cpp2il_isil/IsilDump/Assembly-CSharp/BloonPropertyHelper.txt`.

## Rules exercised

| Transition | Evidence and open scope |
| --- | --- |
| Aircraft attachment, movement and emission | The primary weapon sees the pre-movement transform. Later weapons can see the advanced plane. Preserve the distinction between arc direction and the eject transform. Check other aircraft, carrier-launched units and rotation overrides separately. |
| Rate changes | A simple reload uses the previous emission and current period. A newly registered rate zone processes after existing weapons. Inspect same-tick registration of new recipients, removal, burst timing and pauses separately. |
| Flight and collision | Tracking consumes the current turn limit before acceleration. A Moabs exclusion narrows the candidate search. Legacy catalogs use a unique common class bit when available. Flattened filters and other behavior orders need independent probes. |
| Damage and splitting | Immune contact can consume ordinary pierce. Periodic damage keeps its own registration position across refresh. A sibling inherits tick phase and receives a new registration. Check destruction callbacks, regrowth and multi-layer branching. |
| Cash | Tower pop rewards accumulate in single precision per owner. Settlement widens the subtotals and makes one positive shared payment. Recheck unusual income modifiers, sold sources, loans and very large sums. |
| Projectile models | Apply a positive pierce limit after support mutations. Check live projectile updates, negative modifiers and child-specific caps. |

### Cases that require more than boundary totals

* Logs, tick 34909. A caltrop travels toward a path segment two units above the sampled track. Its first moving height is 5.1214914.
* Logs, ticks 86542 and 86643. The initial Ace volley leaves the copied ground transform at -3.6. Movement sets aircraft Z to 250 before the next volley at 246.4.
* Cubism, ticks 89738 and 94138. A contact splat starts at the MOAB's height of 120. A lingering effect later uses its outgoing host's height of 20.
* Cubism, tick 103000. The target was a MOAB when the windup began. After destruction, its copied Z is 120 and its final model offset is 20. The weapon fires at 100.
* Logs, ticks 91231 and 236234. The falling projectile reaches 27 in both cases. One explosion inherits a target surface of 100. In the other, the original slot was reused before a factory flush, and the explosion stays at 27.
* Cubism, tick 128153. The game reports two acid timers with 210 and 137 frames left. The child has a single acid callback. On the same build a cascading Wizard burn refreshes one timer and keeps the original damage model.
* Cubism, ticks 140129 through 140230. A scheduled Rainbow precedes six later children. After the next factory flush, two potential targets share a segment. Their order decides how a Wizard projectile steers.
* Logs, tick 139728. Strong air targeting breaks a danger tie by exact progress on the same path. Three BFBs share a segment when the missiles launch. The first visible difference is 91 ticks later.
* Logs, tick 86460. The collision grid still holds an object destroyed after the previous fill. The factory reuses that object during a later split. Ignoring the old reference leaves an extra Yellow alive even though cash agrees again at the decision boundary.
* Cubism, tick 97280. The parent has changed from a MOAB to a Ceramic. Its published height is still 120. The new model offset is 20. The projectile therefore launches at 100.
* Logs, tick 103024. Explosive damage accepted against a Rainbow carries through its Zebra children. An independent hit on a Zebra still checks immunity.
* Logs, tick 107121. The game models for Moab and MoabFortified use the same additional collision array. Both read the last rotation written to that array within the current world.
* Cubism, tick 110600. The five seeking projectiles register before a later split in the same tick. They steer using the new target's position before its movement turn.
* Cubism, ticks 113160 and 113161. An invalid target can still receive a destruction subscription when the pooled object is live again. Destruction before travel can replace the endpoint.
* Cubism, tick 128054. The final brew charge applies to the emitted projectile. The observer reads the restored rate at the end of SpawnDart.

## Reproduce locally

Run from the repository root with the local dump, four Ghidra caches and recordings. The inventory checks the indexed build, binary verification flag, export status, file presence and reviewed method identities. It fails on unknown, duplicate, incomplete or mismatched ledger entries and missing bodies. It cannot validate the semantics of a decompilation.

```powershell
zig build cli lib tools check check-tools -Ddev -Drecording=runs/calibration/logs-medium --summary all
$pc = '.\zig-out\popcount-dev.exe'
$pt = '.\zig-out\popcount-tools-dev.exe'
$dir = 'runs/behavior-27219645-umrol'
& $pt parity tools/behavior-reviews.json | Set-Content -Encoding utf8 "$dir/inventory.jsonl"
Select-String -Path "$dir/inventory.jsonl" -Pattern '"summary"'
$cases = "$dir/phase2/age104"
& $pc compare-suite "$dir/phase2/alltimers.json"
& $pc compare-suite "$cases/suite.json"
& $pc compare-suite "$cases/extratimers.json"
& $pc compare-suite "$cases/extendedtimers.json"
$late = "$dir/phase2/late"
& $pc compare-suite "$late/boundaries.json"
& $pc compare-suite "$late/frames.json"
```

The first two manifests exercise the same 30 original cases with mixed-version and rebuilt catalogs. The third checks both detailed round 61 recordings. The fourth checks the four offline follow-ups through round 100. The last two check the isolated starts with PCAT 104 catalogs. See the [private probe instructions](HEADLESS.md#start-a-private-clone-at-a-distant-round) to collect new cases. Local captures and catalogs are excluded from version control. Row 0 used the default seed of zero because the original omitted the seed. Row 25 shares the Logs seed of 180861469 with row 23. For Medium cases the roster and captured knowledge presets supply missing settings. See [catalog assembly](CATALOG.md) for rebuilding.

Tests include reload deadlines, acceleration, contact, split rewards, mutation ordering, regrowth, expiry, targeting and settlement. Offline tactical replay with forks checks internal reproducibility only. Checkpoint 120 verified 95 forks apiece for the Logs and Cubism victories through round 100. It also verified one fork for each of the Wizard 150, Druid 150 and 500, and Boomerang 150 and 500 follow-ups.

## Next reviews

1. Follow `Simulate` through process registration, the factory lists and the damage stepper. Check callback ordering on addition, cancellation, refresh, layer change, child publication and expiry. Include transitions with no surviving actors.
2. Trace each modifier from the Models constructor through compilation, binding, emission and live updates. Test repeated changes within one tick as well as fork, sale and reset. Preserve model fields until their last consumer.
3. Select independent examples from SimulationTests and add small Zig tests before expanding the replay suite. Review dispatch targets and the unindexed helper when a call leaves the cached namespace. Use the [decompilation workflow](GHIDRA.md) for missing evidence.
4. Keep map scripts, rounds and RNG, hero and boss state, abilities, economic transformations, power interactions, player inputs and client observations open until their transitions have evidence. Use the [completion gates](PARITY_PLAN.md#five-completion-gates) to assess scope.

## Decisions

| Area | Choice and driver | Trade-off and failure | Alternatives rejected |
| --- | --- | --- | --- |
| Domain and responsibilities | Track native methods by namespace and metadata token, since shared addresses can dispatch different behavior. | Several methods may implement one rule. An unmapped token stays open. | Counts by RVA alone, a second simulator |
| Data and compatibility | Join a reviewed ledger to the pinned local indexes. Preserve legacy reads and the public C ABI. | Requires the local cache. Reject unknown build, token or method identity. Reassemble to recover missing fields. | Pasting generated C, maintaining a separate database |
| Workflow and observability | Emit a local inventory of methods, source locations and gaps to guide inspection. | Indexing costs time outside the tick loop. Missing evidence must be visible. | Searching only failures, tracing all actors continuously |
| Modules and interfaces | Keep audit tooling outside the simulation. Put runtime corrections at the owner of each transition. | Internal state must survive rebinding. Check both uninterrupted and forked runs. | Scenario overrides, a generic dispatch framework |
| State and performance | Reproduce the transform visible to each consumer in registration order. | Validate takeoff, ongoing flight and upgrades separately. | First-tick exceptions, global reordering |
| Release and tests | Require a code reference, a discriminating check and preservation of earlier matching prefixes. | A later mismatch is still open. | Relying on totals, demanding all scenarios before correcting one rule |

Hosting, access, compliance, deployment, commercial terms and clients are unchanged. The work uses existing local tools and storage. There is no new service, external data transfer, runtime configuration or concurrency model.
