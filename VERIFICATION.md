# Testing engine behavior on build 27219645

Full parity remains open. Use the supplied method bodies to identify the rule and the smallest test that distinguishes it from the current implementation. Keep the game capture independent. [The review ledger](tools/behavior-reviews.json) records method tokens, RVAs, Zig owners, evidence and remaining questions. [Engine parity](ENGINE_PARITY.md) describes the earlier regressions.

## Current benchmark score

[Latest score](runs/behavior-27219645-umrol/phase2/verify105/ownership/score79/score.json) for PCAT 116. The scorer replayed 54 complete captures. Four other attempts lack recordings. In addition to the original 55 attempts below, three matching programs from earlier development logs passed on the current catalog. These were Sniper 000, Ninja 024 and Buccaneer 320. These three are also in the historical suites and count only once here.

| Measure | Count | Percentage |
| --- | ---: | ---: |
| Planned agreement | 41 / 3,682 | 1.11% |
| Attempt coverage | 58 / 3,682 | 1.57% |
| Attempted agreement | 41 / 58 | 70.68% |
| Conclusive agreement | 41 / 53 | 77.35% |
| Profiles passing at both single-tower sites | 1 / 1,665 | 0.06% |

Of the 3,624 untested scenarios, 3,272 are singles, 351 are pairs and one is the empty control. Engineer 230 is the only profile with both placements passing. The score measures agreement within this specific plan. Whole-engine parity remains unknown.

## What the percentages measure

The fixed development benchmark covers Cubism, Hard CHIMPS, round 500, seed 424242 and build 27219645. Its 3,682 programs include two placements for each of 1,665 reachable tower profiles, 351 pairs and one empty control. Each program gets one vote regardless of duration. A passing prefix earns no partial credit. The plan fixes which pairs and placements count. This benchmark cannot establish parity across other maps, rounds, seeds, upgrade sequences or hidden engine states.

[The scorer](tools/parity_score.py) pins the scenario definitions and game metadata independently of the current catalog hashes. It checks the regenerated plan against the catalog, matches native actions to the program, requires a repeated capture, checks the frame digest, then reruns the current executable at internal level. Old pass labels never count. Duplicate attempts, synthetic inputs, altered plans and inconsistent evidence invalidate the run. For a retry, use one authoritative recording per key. Keep the earlier log for comparison.

* **Planned agreement** divides passing programs by 3,682. Missed captures, unknown owners and untested programs remain in the denominator.
* **Attempt coverage** counts every distinct attempted program, including capture errors. **Attempted agreement** uses those attempts as its denominator.
* **Conclusive agreement** counts only passes and confirmed mismatches. It can increase if evidence is lost. Read it alongside coverage.
* **Both placements passed** counts profiles with two passing single-tower programs. A tower can pass without firing. The report lists these keys separately.

The report stores exact integer fractions and truncates displayed percentages to two decimal places. Only all 3,682 strict passes on one executable and catalog set `benchmarkConfirmed` to true. A complete run returns exit code 0. Exit code 1 means incomplete agreement and 2 means invalid input or evidence. `fullEnginePercent` remains null because no exhaustive list of reachable engine transitions exists. A method review or tower appearing in a trace does not certify every branch. This development set has been used to diagnose bugs. Fresh holdouts are still needed for independent validation.

Run from the repository root. The attempts log supplies recording paths and failed attempts. Use a fresh output directory.

```powershell
$root = 'runs/behavior-27219645-umrol/phase2/verify105/ownership'
python -B tools/parity_score.py "$root/recheck-scope" --plan "$root/group77/dev-plan.json" --catalog "$root/group77/dev.pcat" --attempts "$root/group76/report/results.jsonl" "$root/group79/additional.jsonl"
```

## Original 55 attempts with PCAT 116

On Cubism Hard CHIMPS, build 27219645 and seed 424242, **38 of 55 attempts match, 12 differ and five remain inconclusive**. Of the 51 complete recordings with an independent native repeat, one still lacks an owner mapping. All 17 PCAT 108 passes remain green. The 38 matches cover 134,283 synchronized RNG ticks, 18,182 ordered fires, 5,921,858 bloon states and 441,016 projectile states. They include 60 sentry births and 69,567 sentry states. Glue 051 still has no shots.

| New internal match | Discriminating evidence |
| --- | --- |
| Dart 500 | Travel duration alone does not trigger an Age fraction. A boundary bounce changes the next direction while retaining the crossing position. |
| Ninja 050 | Weapon.Emit accumulates fractional pierce across projectiles, independently of the life-gain bonus. The earlier mismatch at tick 245 is gone. |
| Dartling 040 | Empty tag arrays do not spend extra pierce. An exhaust-pierce cooldown blocks the whole projectile even when a blocker callback is present. The second collision at tick 54 now agrees. |
| Desperado 501 | The short first clip survives setup upgrades. Double shots share a marker. The rate bonus queries Close. At ticks 307 and 308 the area shot uses target height and inherits the source projectile's actual hit list. |
| Desperado 051 | The rifle aims from the eject point and samples the collision grid once per diameter. The first three hits at tick 38 agree, the secondary attack respects the last target search at tick 43 and the extra hit at tick 434 is gone. |
| Skywarden 050 | Rod placement and discharge use separate clocks. The manager excludes its own tower. The first victim can acquire a charge. Stun damage is a separate hit and the BFB resumes moving on tick 1,073. |
| Engineer 230 at two sites, 200, 402 and 500 | A sentry inherits the deployment rotation and stores its aim relative to that angle. It selects by the path segment recorded before movement. Sentry credit stops on retirement even if its projectile keeps moving. |
| Engineer 025 | The full trap is a projectile from ticks 389 through 688. The next trap fires at tick 814. Removing fortification from the BFB at tick 1,349 credits the difference in descendant health, bringing total damage to 8,613,401. |
| Wizard 105 | A projectile aimed after emission leaves the tower facing unchanged. Both initial shots start at x = -1.99 at tick 38. |
| Ace 052 | The first bomb appears on tick 111. The explosion at tick 232 inherits the last airborne height of 2.0001. |
| Ace 015 | The extra shots at tick 40 share the selected alternate. The dart at tick 340 uses the previous target segment and the current bloon position. |
| Skywarden 501 | The arrows are spaced 60 degrees apart relative to the parent at tick 300. The next shot retains the bearing at height 20 on tick 307. Vacuum begins on contact at tick 308 and follows the path to y = 17.222519 at tick 309. |
| Monkey Sub 015 | Children turn by 25 degrees even with zero arc angle. Adding the parent bearing to the starting offset before the indexed turn (F2C2B9) gives the third child x = -15.897102 at tick 239. |
| Mortar 501 | Slow.Collide installs a 12-tick stun on DDT 113. The application consumes the first tick. Movement stops for ticks 35 through 45 and resumes at tick 46. |
| Boomerang 004 | FollowPath divides the easing coordinate by peak X. That fixes tick 138. Converting the direction back to the stored launch angle fixes the one-ULP error at tick 2,602. |
| Sniper 051 | The delayed bounce changes target after movement. A distant target takes damage at tick 309 after the shot moves to it at tick 308. The shot keeps its cached endpoint when a MOAB leaks at tick 1,807. |
| Monkey Sub 031 | The ballistic missile starts on the selected BAD collision circle at x = -48.41519 at tick 180. It keeps the circle offset as its target moves. |

Each of the 21 new matches covers 3,397 ticks. Two more first differences moved later. Mermonkey 042 now diverges on damage at tick 327 after a split. Skywarden 105 moves from tick 409 to 1,087. Across the 12 differences, 10 begin with actor fields, one with synchronized RNG and one with fire count. All six Engineer cases also pass with diagnostic collection enabled. These repeat checks do not increase the count of independent recordings. No numeric tolerances or skipped frames were added.

Skywarden 105 selects up to ten eligible shard targets by path segment. At tick 781 the last shard targets ZOMG 906. Chilled and freeze modifiers now retain their relative order and distinct freeze timers. At tick 1,087 the first remaining distance discrepancy for BFB 423 is 723.80396 simulated versus 723.81226 observed. This coincides with an expiring freeze while another freeze and a slow overlap. The order after expiry still needs investigation.

When the observer loses a projectile owner after a sentry expires, replay requires the projectile ID in the immediately preceding frame and a recorded retirement for that exact child. An unseen projectile or a missing frame cannot supply the binding. The check continues to compare model, position, height, pierce and history.

Druid 502, Glue 205 and Sniper 520 hit the capture limit. The observer rejected Psi. Beast Handler 310 has an unknown fire owner at tick 167. A separate extended Druid probe was still active at tick 618,496 when the observer closed with a response publication error. This unfinished probe supplies no additional pass.

The earlier suites retained 81 known matches, 27 late timer matches, two detailed round-61 matches and four same-seed round-100 matches. Five of eight older internal timer cases pass. Three Engineer recordings lack child ownership evidence. Glue 024 now agrees across 32,169 ticks in rounds 139 through 142, including the former distance failure at tick 657 of round 139. The 28 synthetic controls met their expected outcomes. The coverage report includes the five older internal timer recordings with ownership evidence. It uses the latest Glue 024 replay. The [coverage report](runs/behavior-27219645-umrol/phase2/verify105/ownership/group79/coverage.json) tracks 1,815,273 sampled frames with actor continuity. Of 1,665 reachable profiles, 82 occur at a verified native start and 42 at an internal start. Of 221 exported behavior types, 70 have at least one partial method review. A start does not demonstrate that every behavior fired.

### Remaining round 500 differences

These are the first differing fields in independent runs. Later states can reflect accumulated divergence.

| Profile | Tick | Field | Simulator | Observer |
| --- | ---: | --- | ---: | ---: |
| Buccaneer 500 | 1 | Weapon fires | 0 | 1 |
| Mermonkey 501 | 47 | Shot X | 1.1746393 | 1.408944 |
| Bloonscrapper 250 | 48 | Next synchronized RNG value | 1044504899 | 29890013 |
| Spike Factory 500 | 70 | Bloon HP | 393200 | 393135 |
| Heli 500 | 81 | Shot X | -57.2677 | -57.009144 |
| Super 042 | 81 | Bloon HP | 393145 | 393154 |
| Bloonscrapper 401 | 209 | Bloon HP | 19659980 | 19659985 |
| Bloonscrapper 205 | 320 | Bloon distance | 449.58707 | 449.84393 |
| Mermonkey 042 | 327 | Bloon HP | 9829938 | 9829970 |
| Druid 250 | 422 | Bloon HP | 19659577 | 19659562 |
| Alchemist 205 | 874 | Shot X | 7.5440397 | 6.7669697 |
| Skywarden 105 | 1087 | Bloon distance | 723.80396 | 723.81226 |

### Independent source audit

The [strict source audit](runs/behavior-27219645-umrol/phase2/verify105/ownership/group79/audit.json) matches all 497,057 exported fields, including signed zeros. It checks 1,795 tower records, 3,043 upgrade edges, 2,749 attacks, 2,715 weapons, 327 layers, 171,290 coordinate pairs and 95 income entries. The raw weapon view now preserves the original animation offsets for 40 Dartling records. The loadout still applies the rate-based adjustment. This capture has no idle shop or round preview and the audit does not traverse nested projectile behavior.

### Reproduce the PCAT 116 comparison

The local evidence directory is `runs/behavior-27219645-umrol/phase2/verify105/ownership`. The reassembled catalog and export are in `group77`. The strict comparison, historical suites, diagnostics, controls, inventory and coverage are in `group79`. See the [first difference for every attempt](runs/behavior-27219645-umrol/phase2/verify105/ownership/group79/report/results.md) in the local workspace. The strict manifest pins the 51 complete recordings and reference reports. The delta report carries forward the four incomplete attempts from the baseline. Choose fresh output names. The commands return nonzero while differences remain.

```powershell
$root = 'runs/behavior-27219645-umrol/phase2/verify105/ownership'
.\zig-out\popcount-dev.exe compare-suite "$root/score77/strict.json" 2> "$root/recheck116.err" | Set-Content -Encoding ascii "$root/recheck116.out"
python -B tools/parity_lab.py delta "$root/recheck116" --baseline "$root/group10/report/results.jsonl" --results "$root/recheck116.out"
$game = 'Y:\SteamLibrary\steamapps\common\BloonsTD6'
$observer = (Get-ChildItem "$root/observer" -Recurse -Filter models.json | Sort-Object FullName | Select-Object -First 1).FullName
.\zig-out\popcount-dev.exe audit-models runs/dev-graphs/local-model.layout $game Cubism $observer --difficulty Hard --mode Clicks --hero Psi --seed 424242 --source --strict
```

## Earlier round 500 replay with PCAT 108

The 55 attempts on Cubism Hard CHIMPS, build 27219645, seed 424242, include 51 complete native recordings with repeat checks. The same internal comparisons now give **17 passes, 33 mismatches and five inconclusive outcomes**. Four attempts never produced a complete capture and one lacks an owner mapping for Beast Handler. Strict replay therefore accepts 17 of 51 complete recordings. All 12 prior passes remain green. Mortar 052, Mermonkey 003, Dartling 024, Wizard 240 and Alchemist 042 now pass. The first difference moved later in 15 other recordings.

The 17 passing cases cover 62,946 RNG ticks, 7,314 ordered fires, 2,760,640 bloon states and 145,958 projectile states. Glue 051 still has zero fires. Among the 33 failures, 24 first disagree on actor state, five on actor count, two on synchronized RNG, one on weapon order or timing and one on fire count. All six Engineer diagnostics still fail with collection enabled. No tolerance or frame skipping was added.

| Rule from the supplied code | Independent check | Remaining question |
| --- | --- | --- |
| TargetTrackOrDefaultAcidPool iterator (1136290) constructs a fixed position and subtracts layer height | Alchemist 042 passes. The first difference for 205 moves from tick 6 to 874. | The next launch differs in X. |
| AirUnit.Attatched (100c7d0) copies the parent transform after hover initialization (105c770) | Bloonscrapper 205 now matches through tick 319. | Travel distance differs at tick 320. |
| BurstWeaponBehavior.ProjectilesCreated (f91740) backdates the signed emission clock between shots | Skywarden 501 reaches tick 287. | Synchronized RNG differs there. |
| DamageInRingRadius.Collide (fd7890) compares spatial distance | The height test separates contacts at equal XY. Mortar 501 reaches tick 46. | Check knockback distance and timing. |
| Old attack registrations precede inserted attacks. Attack and weapon names disambiguate reused names. | Ace 015 matches the first 30 ticks, including launch positions before and after path movement. | Identical name pairs still use occurrence order. Live upgrades and controller replacement need further tests. |

The earlier 81 cases, 27 late starts, two round-61 recordings and four round-100 recordings passed in separate checks. These sets overlap. Four of the eight older internal cases passed, unchanged. The 28 verification controls returned their expected outcomes. The combined coverage report records 61 profiles present at native starts, 21 at internal level and 41 of 221 exported behavior names with a partially reviewed candidate. A passing start cannot establish the behavior of every model it contains.

### Reproduce the comparison

Run from the repository root after building the development CLI. The local replay uses the catalog in `group8/dev.pcat` and the case list in `group10/strict.json`. The saved report is in `group10/report`. Choose a fresh output directory for each comparison.

```powershell
$root = 'runs/behavior-27219645-umrol/phase2/verify105/ownership'
.\zig-out\popcount-dev.exe compare-suite "$root/group10/strict.json" 2> "$root/recheck.err" | Set-Content -Encoding ascii "$root/recheck.out"
python -B tools/parity_lab.py delta "$root/recheck" --baseline "$root/results.jsonl" --results "$root/recheck.out"
```

The delta command also accepts multiple suite files after `--results` for parallel runs. It matches by evidence paths and comparison options, permits catalog changes, rejects duplicates and incomplete totals, and carries capture failures forward. Both commands return a nonzero status while differences or inconclusive replays remain. Coverage accepts the resulting `results.jsonl`. The older results below remain a separate baseline.

## Earlier PCAT 107 round 500 verification with sentry evidence

The 52 ranked single-tower programs on Cubism Hard CHIMPS, seed 424242, produced 12 internal passes, 35 mismatches and five inconclusive outcomes. Three additional Engineer recaptures all differed. Of 55 attempts, 51 produced complete recordings with an independent native repeat. Strict comparison against PCAT 107 rejected 39 of those 51, including one unbound Beast Handler owner. The 12 passes span 45,961 ticks and 5,822 fires. Glue 051 never fired. These results measure the selected programs only.

| First discrepancy in the ranked cases | Count | Example |
| --- | ---: | --- |
| Actor state or count | 20 | Spike Factory 500 at tick 70, bloon HP 393200 simulated and 393135 observed |
| Ordered weapon event or fire count | 8 | Skywarden 501 at tick 45, last emission 39 simulated and -39 observed |
| Setup state | 5 | Ace 052 and 015 use Circle in the simulator and Centered in the game. Mermonkey 042 and 003 have excess range. Heli 500 switches to Pursuit in the game |
| Synchronized RNG | 2 | Super 042 at setup decision 5 and Dartling 024 at tick 1 |

Druid 502, Glue 205 and Sniper 520 reached the 100,000 tick capture limit. The private host rejected Psi placement in GetCosmeticsFromTowerModel. Beast Handler 310 needs a child ownership mapping at tick 167. None of these establishes a rule mismatch.

The local directory is `runs/behavior-27219645-umrol/phase2/verify105/ownership`. See `results.md` for each first difference, `results.jsonl` for classifications, `strict.json` for replay and `collect107.json` for six Engineer diagnostics. After the host stopped publishing responses, a fresh host resumed at index 12. Use indices 0 through 11 from `live` and 12 through 54 from `resume`. The combined comparison uses the newly assembled `final107.pcat`. The initial capture-time results use an older catalog.

### Sentry evidence and diagnostic replay

CreateTower.Exhausted (fd4f30) can deploy at the exact target. CreateTypedTower.CreateTower (fd6d30) uses projectile XY and terrain elevation. Sentry turns use the actor cursors recorded at creation. With child evidence the checker binds a sentry at birth by parent, model and exact position, then compares per-child damage and pops. An expired ID may identify a projectile still in flight. It cannot fire again. Other sub-tower models still need independent checks.

The three recaptures now reach exact projectile-coordinate differences at ticks 101, 43 and 301. In the second case all 12 births and 13,913 sentry samples matched through tick 3,397, but 187 frames differed. The other two first diverged in child damage at ticks 3,005 and 2,560. Engineer 402 and 500 both show a first projectile difference at tick 314, then a child damage difference at ticks 714 and 902 respectively.

Set `"collect":true` on a suite case to continue after actor count or state mismatches. The checker clears both actor histories after each such frame. It records counts and up to 16 sample ticks under `at.audit` and still rejects the case. Other errors stop replay immediately. Treat later discrepancies as possible consequences of the first error. Strict first-mismatch comparison remains the default.

The refreshed coverage report combines earlier passing recordings with the new strict results. It has 56 profiles at verified native starts, 16 of them internal. Of 221 exported behavior names, 34 have at least one partially reviewed source candidate. The 41 proposed singles can include previous failures. Presence at a passing start does not establish callback coverage.

## Earlier PCAT 106 experiments

The offline observer ran private Cubism CHIMPS simulations with Psi, one million cash and 16 million lives. Each recorded program ran twice from a reset with profiling enabled. The development seed was 424242 and the holdout seed was 915731. The two holdout cases were selected before running them. Their outcomes were excluded from tuning.

| Case | Rounds | Result after fixes |
| --- | --- | --- |
| Sniper 000 control | 500 | Passed 3,397 ticks and 36 fires |
| Ninja 024 | 500 | Passed 3,397 ticks, 116 fires and 1,914 projectile samples |
| Buccaneer 320 | 500 | Passed 3,397 ticks, 940 fires and 10,080 projectile samples |
| Engineer 230 at two sites and reduced 200 | 500 | Upgrade RNG matches. The first sentry fire has no independent owner mapping, so all three cases are inconclusive |
| Sniper 320 holdout | 139–142 | Passed 28,403 ticks, 299 fires and 12,713 live projectile samples |
| Glue 024 holdout | 139–142 | Bloon distance first differs at round 139 tick 657 (733.0502 simulated, 733.5111 observed) |

The local experiment is under `runs/behavior-27219645-umrol/phase2/verify105/continuity`. The eight cases use `internalTimers.json` with the rebuilt PCAT 106 development catalog and the original PCAT 105 holdout. See `verified-internalTimers.out` for results, `combined.json` for coverage and `challenges-both/results.jsonl` for synthetic controls. These files are local and excluded from version control.

All 81 cases in `known106.json` passed 1,456 decision RNG boundaries. Eight have frame logs. The separate `early.json` and `long0.json` through `long3.json` cover the six detailed regressions. All 27 isolated starts in `lateTimers.json` passed ordered replay, including 15 with decision RNG profiles. Each of these frame comparisons also requires continuity.

Across the passing cases, 43 distinct frame logs supplied 1,648,863 sampled frames, 21,663,994 bloon continuations and 20,521,750 projectile continuations. The total includes the four passing internal cases and counts the two repeated round 61 logs once. Only the four internal cases verify per-tick synced values and firing owners, covering 38,594 ticks and 1,391 fires. Older recordings lack those fields.

The eight-case internal manifest includes alternate placements and a reduced reproduction. It has four complete matches, one state mismatch and three incomplete comparisons. All four nonpasses fail the CLI. The boundary-only Glue replay also diverges by five ticks on the decision starting round 141. The first observed frame discrepancy remains round 139. Do not derive a parity percentage from this selected sample. After a holdout informs a fix, retain it as a regression and reserve another unseen case for validation.

* **Engineer**. Entity.AddBehaviorsOrUpdateModels (12735f0) guards UpdatedModel with model equality. RandomPosition.UpdatedModel (1108b90) regenerates the placement shuffle. Retaining the matching deployment pattern avoids the extra draws. The reduced program places Engineer at (-12, 0) and buys two top upgrades. The second upgrade keeps the next synchronized value 25466784. The separate ordered diagnostic also stops on unknown projectile owners at ticks 44, 43 and 130. The boundary-only diagnostic (`boundary.json`, `diagnostic-boundary.err`) reports one tower against six in all three cases. The simulation keeps sentries separately from the visible tower list. All 15 surviving sentry positions match as multisets at tick 3,397. The first firing children (122, 122 and 80) are absent from the final snapshots. This gap motivated the PCAT 107 recaptures above.
* **Ninja**. RemoveBloonModifiers.Collide (ffb6a0) calls WillDamageBloon only when a Damage behavior exists. A projectile with no DamageModel can clear camo without changing HP. The test separates this case from a DamageModel with zero base damage. ProjectileOverTime.Process (135e720) runs CheckTick (135db00) against the round clock and reads the live host transform. At tick 489 the sticky explosion starts at X -102.532646. Sampling before movement yielded -102.11631.
* **Buccaneer**. ApplyRotation (110ce60) and GetEjectPosition (f40cb0) require the mount angle before computing the eject vector. ParallelEmission.Emit (f3a170) applies the longitudinal offset twice. Arc rotation (f27ce0) reads the direction after spread. The six-frame angle filter (f9b410) has its own interval independent of pierce refresh (ffb340). Reassemble affected catalogs from game assets for both changes in the export. These fixes preserve exact comparison at ticks 158, 171 and 650.

## Compare saved evidence

Run from the project root. A `compare-suite` manifest is a JSON array. Each case has `catalog` and `trace` paths, with optional `level`, `frames`, `reference` and `continuity`. Paths are relative to the working directory or absolute.

| Level | Requirements and checks |
| --- | --- |
| `standard` (default) | Existing binding, decisions, masks and boundary state. Optional frames add economy, live actor multisets and fire clocks where recorded |
| `ordered` | Requires frames. Checks weapon model, clock fields and firing sequence at each tick, plus projectile model names. Names require PCAT 105 or later |
| `internal` | Requires frames and a profile report. Adds mapped firing owner, per-tick synced next value including the end tick, heights and continuous live actor IDs |

A `reference` points to the JSON report from the private headless command with `--profile`. The checker binds its result hash to the canonical trace and checks one synced RNG sample before the program and one after each decision. With frames, it also checks the SHA-256 of the exact JSONL bytes. Supply the report only when the profile exists. A missing sample in a requested profile fails. Hashes detect mixed files and accidental edits. They provide no authentication of the observer.

Set `"continuity":true` with standard or ordered replay to require actor histories independently of model names or RNG samples. Internal replay always enables this check. It requires frames and rejects missing or duplicate live IDs. Actors need independent local IDs. For each sampled tick, the checker sorts both sets by previous history group and current state. Actors with indistinguishable histories share a group until they diverge. Labels are reset at round boundaries because the final tick has no actor sample. This detects many ID swaps while admitting indistinguishable actors and unrelated numeric ID sequences. It cannot establish parent-child lineage, callback order, hit lists, hidden timers, unsynced randomness or every intermediate draw. It checks the next synced value at sample times. Engine state never comes from the recording.

The CLI emits one JSON row per case plus a summary and exits nonzero on any nonpass. For a fire callback, `at.eventTick` can be one ahead of `at.tick`, the last simulated tick. The runner saves the first diagnostic and the complete error stream. It treats evidence and setup failures as inconclusive. Keep those separate when prioritizing simulation work.

## Generate development cases and holdouts

Use a fresh directory for each experiment. The local game is unnecessary for plan generation, preflight, comparison and coverage once the exports and recordings exist. Use Python 3.10+ for orchestration. The simulation and comparator remain in Zig.

```powershell
zig build cli lib tools check check-tools -Ddev -Drecording=runs/calibration/logs-medium --summary all
python -B -m unittest discover -s tools -p test_parity_lab.py
$pc = '.\zig-out\popcount-dev.exe'
$pt = '.\zig-out\popcount-tools-dev.exe'
$layout = 'runs/dev-graphs/local-model.layout'
$dir = "runs/parity-$(Get-Date -Format yyyyMMdd-HHmmss)"
New-Item -ItemType Directory -Path $dir
'{"first":500,"last":500,"cash":1000000,"lives":16000000}' | Set-Content -Encoding ascii "$dir/dev-probe.json"
'{"first":139,"last":142,"cash":1000000,"lives":16000000}' | Set-Content -Encoding ascii "$dir/reserve-probe.json"
& $pc assemble $layout $env:BTD6_DIR Cubism "$dir/dev.pcat" --difficulty Hard --mode Clicks --hero Psi --seed 424242 --probe "$dir/dev-probe.json" --export "$dir/dev"
& $pc assemble $layout $env:BTD6_DIR Cubism "$dir/reserve.pcat" --difficulty Hard --mode Clicks --hero Psi --seed 915731 --probe "$dir/reserve-probe.json" --export "$dir/reserve"
python tools/parity_lab.py generate "$dir/development.json" --source "$dir/dev"
python tools/parity_lab.py generate "$dir/held.json" --source "$dir/reserve" --shuffle 106 --holdout "$dir/development.json"
python tools/parity_lab.py run "$dir/dry" --plan "$dir/development.json" --catalog "$dir/dev.pcat" --dry --limit 12
```

The generator traverses exported shop and upgrade edges, excludes hero XP transitions and avoids CHIMPS sales. It samples valid sites, single towers, family pairs and staggered upgrades where the round range permits them. A route can still be unaffordable or require a special prerequisite. The runner verifies catalog hashes and selected program keys, writes its selection before execution and refuses to overwrite an experiment. Dry runs are Zig-only checks. Holdouts require a different seed and exclude identical development action lists even if the final round differs. The same map, families and related placements can still overlap.

## Capture and reduce

Follow [offline solo testing](HEADLESS.md#offline-solo-testing) first, including the startup and account risks. Use a ready private host with `eventVersion = 2` and a matching idle snapshot. The commands below use the session directory containing `host.json` and the idle snapshot path. The runner does not install mods, launch the game or change account settings.

```powershell
python tools/parity_lab.py run "$dir/live" --plan "$dir/development.json" --catalog "$dir/dev.pcat" --session $session --snapshot $snapshot --offset 0 --limit 3 --reduce 5
python tools/parity_lab.py run "$dir/reserved" --plan "$dir/held.json" --catalog "$dir/reserve.pcat" --session $session --snapshot $snapshot --limit 2
& $pc compare-suite "$dir/live/suite.json"
```

Each trial gets its own native capture, report, program and suite. Reduction first shortens the run, then tries deleting groups of actions and remapping dependent tower ordinals. It retains only trials with the original error class, round, tick and first diagnostic. The attempt budget limits additional captures per failure. This can leave a nonminimal reproduction. Holdout reduction is disabled. If interrupted, inspect the host and existing trial files before starting another run. After testing, close the game and restore the prior observer.

## Coverage and negative controls

```powershell
& $pt parity tools/behavior-reviews.json | Set-Content -Encoding utf8 "$dir/inventory.jsonl"
python tools/parity_lab.py coverage "$dir/coverage.json" --source "$dir/dev" --plan "$dir/development.json" --inventory "$dir/inventory.jsonl" --results "$dir/live/results.jsonl" "$dir/reserved/results.jsonl"
```

Coverage accepts JSONL from the runner or CLI. It links exported behavior names to candidate classes in the pinned source inventory. Review evidence is method-specific. A profile earns a native start only if present when a round started in a passing private replay. Passing through an upgrade during setup earns no start. Profiles on other seeds or maps of the same patch are labeled with their own context. Presence cannot prove that a particular callback executed. The continuity summary counts passing frame files once by resolved path, even when multiple catalogs or levels replay them. Keep one path per recording to avoid double counting copies.

The optional development plan supplies a greedy queue of single-tower cases for behavior names absent from passing internal starts. The first three suggested models were SuperMonkey-401, SpikeFactory-500 and Druid-250. To run the ranking directly, add `--queue "$dir/coverage.json" --offset 0 --limit 52` to the development capture command with a fresh output directory. Offsets then index the ranking. The runner validates the plan fingerprint, case keys, models and offsets, and stops on host timeout or loss of readiness. Check whether a timed-out command took effect before resuming. The tested export had 1,765 profiles, 1,665 reachable routes, 3,682 development candidates and 1,402 reserved candidates. The local evidence set contained 46 profiles with passing native starts, including four with internal checks. Of 221 exported behavior names, all had source candidates and 32 had at least one partially reviewed candidate. The queue proposed 52 singles covering 173 additional names. Fourteen more were unreachable by these singles.

Use [parity_controls.py](tools/parity_controls.py) to challenge the verifier without modifying source recordings. Supply a passing internal suite with a weapon fire and multiple live bloons, an internal suite with an early live projectile and an ordered suite whose first case has distinguishable simultaneous fires. Each of the first two suites must contain one case. The optional `--history` checks require two bloons and two projectiles in the passing control, each pair distinguishable by position across two consecutive frames. A pair can appear at any point in the round. Only the expected outcomes pass the controls.

```powershell
python tools/parity_controls.py "$dir/controls" --control $controlSuite --projectile $shotSuite --ordered $orderedSuite --history
```

For the six additional sentry controls, supply `--sentries $engineerSuite` with an internal Engineer case that deploys and fires before the first mismatch. The PCAT 107 control run produced all 28 expected outcomes. False parent, missing child, duplicate ID and altered damage were rejected at tick 11, changed identity at tick 12 and false fire parent at tick 44.

The earlier control run produced all 22 expected outcomes. The original and consistently renumbered recordings passed with identical metrics even after reversing actor lists. A one-tick swap of two bloon IDs at tick 31 and a separate swap of projectile IDs at tick 159 each passed the multiset check. Both explicit continuity and internal replay rejected each swap on its exact tick. The other 14 corruptions were rejected, including reversed firing order, model substitutions, missing evidence, wrong synced values and mismatched hashes. Synthetic copies have their own hashes. Coverage skips the marked control rows in `results.jsonl`.
