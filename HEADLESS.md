# Native simulation experiments

For the measured local queue, isolated hosts, timing counters and strict repeat checks, see [Native reference experiments](NATIVE_REFERENCE.md).

## Why a second backend

A full solo episode on the installed game build needs the entire behavior graph, including map scripts, hidden state, target selection, projectiles, buffs, and income. Some behavior is missing from the numeric exports. Use the game's own headless test harness to exercise that graph locally. The independent Zig engine remains useful for offline development and differential testing. Keep their results distinguishable.

## Local commands

Modded play can flag an account. This host needs an explicitly armed observer, a fresh standard solo match and the matching capture. With the game closed, `.\observer\install.ps1 -GameDir $env:BTD6_DIR -Headless` builds and arms it once. `-Headless` and the ordinary `-Arm` observer mode are mutually exclusive. The [host](observer/HeadlessHost.cs) rejects co-op, loaded saves, active rounds and progressed games. It copies the model and initially publishes `captured`.

### Offline solo testing

With the game closed, arm a single launch for offline calibration.

```powershell
.\observer\install.ps1 -GameDir $env:BTD6_DIR -Headless -OfflineTests
```

On 58.2 the modding popup offers Continue, Logout and Close Game. The observer calls `Game.EnableOfflineMode()` before Continue and checks `Game.IsOfflineMode` again at the menu. Check `MelonLoader/Latest.log` for `Offline mode confirmed`. The game can still contact online services during startup. This setting does not disconnect the computer, sign out, or eliminate account flag risk.

The mod enables the player's temporary tower, upgrade and hero debug flags and treats maps and solo modes as unlocked for that offline player. It restores the flags on unload, player replacement, leaving offline mode or entering co-op. No profile unlocks, currency, consumables or purchases are granted. Mode restrictions, saves and the selected hero still apply. A normal launch without the marker does not enable these options.

Use a fresh map without a save. To record another template during the same armed launch, return to the menu and create `arm-next` in the launch directory with only the exact map ID on its first line. The observer consumes it at the next match start. A different map cancels that capture.

For a private geometry experiment under offline testing, an optional second line such as `geometry=Logs` reuses the immediately preceding capture of that map at the same difficulty. The first line must still identify the map opened in the game. Use forward paths. The clone uses the newly selected rules. Its trace records `rulesMap` separately from the geometry map. The live model export still describes the selected map. Use a matching independent snapshot for the geometry and check the initial state and action boundaries against a direct recording before drawing conclusions.

### Online startup

To accept the modding warning on a linked online account for one private calibration launch, run this command with the game closed.

```powershell
.\observer\install.ps1 -GameDir $env:BTD6_DIR -Headless -ContinueOnline
```

This accepts the risk of a modded account flag. The option is stored in the one-shot headless marker. Omit `-ContinueOnline` to review the warning manually. The observer waits up to three minutes for the active `ModdingPopup` and invokes its enabled Continue button once. It stops at the main menu or in a match and leaves offline mode, logout, unrelated dialogs and account settings alone. The observer logs the choice to `MelonLoader/Latest.log`.

### Private mailbox

If the game installation blocks mailbox writes, set `POPCOUNT_CAPTURE_DIR` in the game process environment before launch. Use an existing absolute directory on a local fixed drive that both processes can write. Only an armed headless launch reads this setting. The one-shot activation marker stays in the game folder. Substitute that directory for `$env:BTD6_DIR\UserData\Popcount` below.

Collect a matching idle capture with [the Zig tools](TOOLS.md#optional-solo-capture-and-control) while the match is still open. Return to the main menu and wait for `host.json` to say `ready`. The host processes requests only with no active match or popup. Use the exact folder containing that matching `host.json`.

```powershell
zig build tools -Ddev
$tools = '.\zig-out\popcount-tools-dev.exe'
$session = "$env:BTD6_DIR\UserData\Popcount\<launch>\<match>"
$inputs = @('--session', $session, '--snapshot', 'runs/idle.json')
& $tools headless @inputs --verify
& $tools headless @inputs --actions runs/idle-actions.json --verify --out runs/private.json
& $tools headless @inputs --replay runs/private.json
& $tools headless @inputs --micro runs/steps.json --verify --out runs/private-micro.json
& $tools headless @inputs --compare runs/live-trace.json --frames "$session/frames.jsonl" --changes "$session/changes.jsonl" --verify
```

The main menu releases the original power models used by the cosmetic lookup in build 58.2. During synchronous private calls only, the observer clones the supplied power projectile without applying a player skin. This lets Pre-Game Prep request its spike model without consulting menu cosmetics. Ordinary matches use the game's normal routine.

The revised host reads the private tower inventory, resolves the base bloon through the cloned model during simulation and requires a completed tick callback. A clock increment alone can occur on a failed tick. A Cubism CHIMPS reset on build 58.2 reproduced the initial boundary and all 28 shop entries. The private simulation ran while the game stayed at the menu.

The default command checks initialization, including the shop, round previews and captured placement masks. `--actions` accepts an array of idle commands. `--plan` selects the built-in policy. `--micro` accepts an ordered timed array and reports the stop reason and number submitted. `--replay` checks a private trace against the same host session. `--compare` takes a separately recorded controller trace and observer frames. Omit `--changes` for an older recording without mutation timestamps. `--verify` repeats the full operation from another reset and compares the returned data and final state. Output files must be new.

### Reproduce a private run with a known seed

Use `--seed` with a signed 32-bit value from an earlier trace on the same map, mode, hero and game build. The host must advertise `seedVersion` 1 and confirm offline mode. It sets the seed on the private clone at each reset. The saved template and the menu session keep their original seed. The trace reports the requested seed. Omit this option to use the template seed.

```powershell
& $tools headless @inputs --seed 649125254 --program examples/cubism-100.json --out runs/cubism-repeat.trace --frames runs/cubism-repeat.jsonl --page 1024 --record-limit 300000 --batch 4096
```

Check the initial snapshot and every common decision against the original run before using the new frames to diagnose a mismatch. Assemble the comparison catalog with the same seed. A matching seed alone does not establish an equivalent template.

### Start a private clone at a distant round

Use a matching idle template and an offline host advertising `probeVersion` 1. Follow the startup precautions above. The probe sets the initial round, end round, cash and lives on the private model copy. It raises the copy's maximum health if needed. It leaves the template and the active game alone. The host checks the map, rules, hero, shop and remaining initial state. The original round preview is skipped because the start has changed.

These are independent starts. An isolated round 500 does not carry the RNG draws, projectiles, tower cooldowns or other state of a run through rounds 1 through 499. Compare several starts with the same seed and change one build at a time. For a continuing sequence, make `last` larger and use a program whose `startThrough` covers those rounds.

The four fields in [the example probe](examples/probe-500.json) are integers. Rounds satisfy `1 <= first <= last <= 9999`. Starting lives must be positive and cash can be zero. Both have a maximum of 16,777,216. Use the same probe and seed for the catalog and reference. A trace with different probe metadata fails binding. Existing catalogs must be rebuilt to include the probe.

With the Cubism Hard Clicks template, Psi, and the variables from the mailbox instructions, choose a fresh output directory for each collection.

```powershell
$pc = '.\zig-out\popcount-dev.exe'
$layout = 'runs/dev-graphs/local-model.layout'
$probe = 'examples/probe-500.json'
$dir = 'runs/probe-' + [guid]::NewGuid().ToString('N')
New-Item -ItemType Directory -Path $dir | Out-Null
& $pc assemble $layout $env:BTD6_DIR Cubism "$dir/round.pcat" --difficulty Hard --mode Clicks --hero Psi --seed 424242 --probe $probe
if ($LASTEXITCODE) { throw 'Assembly failed' }
foreach ($case in 'empty-500', 'cubism-ice-500') {
    & $tools headless @inputs --seed 424242 --probe $probe --program "examples/$case.json" --batch 4096 --out "$dir/$case.trace"
    if ($LASTEXITCODE) { throw "Capture failed for $case" }
    & $pc compare "$dir/round.pcat" "$dir/$case.trace"
}
```

The [empty program](examples/empty-500.json) isolates spawning, path travel and leakage. The [Ice program](examples/cubism-ice-500.json) adds a single 2-0-5 tower before the start. Add `--frames NEW.jsonl --page 256 --record-limit 60000` to a fresh capture and supply the resulting file as the final argument to `compare` for frame evidence. A matching end state can hide timing errors. A time limit or incomplete recording is inconclusive.

For generated sweeps, see the [verification workflow](VERIFICATION.md). Observer event version 2 includes the firing tower ID and the synchronized next random value after each tick. With `childVersion: 1`, frames and terminal events also include sub-tower IDs, parents, model names, XY positions, damage and pops. Fire events include parent IDs. Internal replay currently binds these records only for sentry models. Keep the JSON report from `--profile --verify` alongside the trace and frames. A suite case with `"level":"internal"` needs all three paths, including the report as `reference`. A case with `"level":"ordered"` can use older frame logs with weapon clocks and model names. Both levels need a catalog containing those names. Add `"continuity":true` on standard or ordered cases with per-frame actor IDs to compare histories within each round. Internal cases always check continuity.

For a sweep, write one row per completed capture in a JSON array. Use the same catalog for adjacent cases with the same starting conditions. A row needs `catalog` and `trace` paths. Include a `frames` path for detailed captures. Run `compare-suite` once per array. It continues after each case failure, prints the decision, round and tick when available, and exits unsuccessfully if any case failed. Keep a separate list of reference runs that timed out. The [late-round results](ENGINE_PARITY.md#independent-late-round-starts) include both local manifests.

### Compare a round program with the native engine

Use the [round 100 examples](ROUND100.md) on a compatible fresh Logs template. The air lineup uses no hero. The private match must cover the program's rounds and have the required towers and upgrades unlocked. CHIMPS normally ends on round 100. A Hard Standard template ending on round 80 cannot validate an extended 100-round program.

```powershell
& $tools headless @inputs --program examples/logs-air-100.json --verify --out runs/native-logs.json
& $pc compare runs/matching-logs.pcat runs/native-logs.json
```

On Cubism use `examples/cubism-100.json` for the seven-tower program. For a short recording, use the first two placements and omit upgrades. Capture frame events only for the rounds under investigation. Long frame logs can be large.

```powershell
$opening = Get-Content -Raw examples/cubism-100.json | ConvertFrom-Json
$opening.steps = $opening.steps[0..1]
$opening.startThrough = 10
$opening | ConvertTo-Json -Depth 8 > runs/opening.json
& $tools headless @inputs --program runs/opening.json --frames runs/cubism-opening.jsonl --verify --out runs/cubism-opening.json
& $pc compare runs/cubism.pcat runs/cubism-opening.json runs/cubism-opening.jsonl
```

The first pass stages the event stream. With `--verify`, the second pass compares the event totals and SHA-256 digest without writing a second log. The console report includes these values. The raw event totals include destroyed entries until the next factory cleanup. The offline comparator counts active entities. Native repeatability and agreement with Zig are separate checks.

`--program` accepts pre-round `steps`, `startThrough` and `untilIdle: true`. It validates the commands and binds each one-based purchase ordinal to the new native tower ID on every reset. Raw `--actions` continues to take native IDs. A terminal defeat stops the program and records the decisions reached. Check the terminal phase and round in the output.

Use the captured map, mode, difficulty, hero, seed, knowledge and roster for the local catalog. Read the private random seed from `host.json`. For a catalog imported from a capture, the snapshot hash must match the private session's capture. Comparison checks the elapsed tick count at every decision and the economy, tower and combat counters available at that boundary. Private traces are labeled `popcount-headless-v1`. They cannot replace observer frames or enter `live-labels`.

The [file client](native/bridge/channel.zig) publishes each request with a fresh token and the host's next sequence number. It waits for the host to remove the request after writing its response. A missing or mismatched acknowledgement leaves the command unresolved. Inspect `host.json` and `response.json` before reattaching. Do not retry an uncertain action. The client releases the private instance on normal completion.

The Zig client completed two independent resets on the installed 58.2 Windows host with a local workspace mailbox. Both runs of `examples/cubism-100.json` won Cubism CHIMPS on round 100 at tick 201,144. All 138 decision states matched with `--verify`. The victory response reports 101 because the spawner has advanced past the last played round. See the [offline comparison](CALIBRATION.md#private-chimps-comparison) for the remaining differences.

## Decisions for the local host

| Architecture gate | Decision and driver | Accepted cost and failure behavior | Alternatives rejected |
| --- | --- | --- | --- |
| Domain | The game owns a private simulation. The client owns the action history and policy. | Requires a compatible game installation. Refuse unsupported setups. | Guess missing damage rules, reimplement all native types before testing |
| Hosting | Use the installed MelonLoader environment and one armed solo session. | One local controller. No request processing during co-op or a different match. | Drive the actual match for each branch, host a game service |
| Data governance | Write experiment data only beneath the game user directory and ignored local runs. Omit profile and account identifiers. | Keep local evidence for reproducibility. No cloud synchronization. | Collect the player profile, upload game data |
| Security | A fixed set of JSON commands can access only a separate headless bridge. | An invalid or stale command fails. No game menu, store, premium currency, save or network operations. | Generic method dispatch, public service |
| Access | Explicit startup opt-in and a fresh local session directory. | Same-user filesystem trust. Stop on a failed isolation check. | Permanent control endpoint, identity provider |
| Data | Use the active solo game model as the initial source and clone mutable state. | Verify initialization and fail closed on mismatched options. A branch needs a reproducible origin. | Edit the original, deserialize arbitrary game objects |
| Workflow | Step the private clock synchronously in bounded chunks and number commands. | Delay between chunks. Never repeat a timed-out action. | Frame polling of live play, distributed job queue |
| API | Keep the companion's action vocabulary and tower instance semantics. Version the host request protocol. | Unsupported operations must return an error. | UI clicks, a second policy interface per platform |
| Boundaries | An opt-in host shares the observer build, with separate native model, observation and command code. | One plugin update. The read-only path still works without enabling the host. | Modify BloonsAgent, independent network daemons |
| Clients | The Zig tools executable sends local requests without display interaction. | The game must already be ready. Fail on warnings rather than dismissing them. | Desktop macros, remote sessions |
| Deployment | Build against the local assemblies and enable once on launch. | A changed game or helper may need a rebuild. Stop instead of cross-version execution. | Bundle installed binaries, silent startup activation |
| Release | Check a cloned initial state before stepping, then repeat known actions and compare independent results. | New behavior needs evidence. No parity inferred from a successful build. | Declare compatibility by signatures, require a game for all tests |
| Reliability | Run Unity work on its main thread and validate private and visible instance identity. | Bound ticks per call. Abandon the private run on unexpected visible changes. | Concurrent Unity mutation, blocking for an entire episode |
| Operations | Report build, session, clock, operation, failure stage and verification outcome. | Local files consume space. Reject incomplete recordings. | Console-only reports, hosted telemetry |
| Cost | Reuse the installed test runner and deterministic replay for branching. | Reset and replay consume CPU. | One Unity process per branch, custom serialization of native heaps |
| Risk | Use the native test mode with XP disabled and isolate private events from visible gameplay callbacks. | Requires verification on this build. The modded-account warning applies. | Expose a second active player, modify account settings |

No physical safety, commercial or additional architecture gates apply.

| Code gate | Decision and driver | Quicker and more elaborate alternatives rejected |
| --- | --- | --- |
| Fit | Reuse the local .NET 6 observer build and Zig CLI. | Hardcoded local script, new application stack |
| Responsibilities | Separate lifecycle, clock, gameplay actions, observation and client verification. | One global controller, general plugin framework |
| Interfaces | Explicit op names with a session, command number and bounded payload. | Free-form requests, generated RPC bindings |
| Types | Keep object IDs, game ticks and numeric fields in game units. | Strings for all numbers, type-per-parameter |
| State | One cloned model per simulation with a headless-only bridge. | Static live references for actions, native heap serialization |
| Abstraction | Delegate gameplay to the engine bridge and keep transport independent. | Reimplement an approximation in the mod, virtualize Unity |
| Errors | Surface invalid commands and stop on uncertain side effects. | Best-effort retries, distributed transactions |
| Resources | Close writers and release the test bridge on lifecycle boundaries. | Rely on process exit, pool unbounded clones |
| Concurrency | Serialize commands inside the Unity update callback. | Background Unity calls, a multi-tenant scheduler |
| Dependencies | Reference locally installed game and mod assemblies only. | Download a binary distribution, rebuild Unity |
| Security | Fixed paths and command types, explicit arm and no live mutation methods. | Dynamic evaluation, external authentication service |
| Performance | Bounded stepping with optional observations. | Record a full frame for every simulation, build a new native optimizer |
| Configuration | Pin compatible build and require an explicit session path. | Guess the most recent match, service discovery |
| Compatibility | Support the existing idle policy interface plus tick-level operations. | Change the companion, redefine every client |
| Tests | Repeat seeded runs, align controller results and reject malformed inputs. | Happy-path-only tests, mandatory game dependency on CI |
| Observability | Report the first difference and preserve source labels. | Silent fallback, external metrics service |
| Readability | Use named methods and describe native call paths and limits. | Inline native listings, generated source mirrors |
| Enforcement | Compile against actual bindings and run offline contract checks. | Review alone, second build system |

No additional code gates apply.
