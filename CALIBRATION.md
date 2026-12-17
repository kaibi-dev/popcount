# Live calibration

## Results for the local recording

Steam build 27219645, game 58.2, BloonsAgent 1.4.1, solo Logs on Medium, standard Medium mode. The game supplied one numeric model export and a separate post-tick stream. All simulation runs, searches and comparisons use local files. No window interaction is required for those operations.

| Round | Actions before start | Active ticks | Sampled frames | Bloon states | Projectile states | Weapon fires |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| 1 | Initial spikes | 4,282 | 4,281 | 64,620 | 4,281 | 0 |
| 2 | None | 4,430 | 4,429 | 115,150 | 0 | 0 |
| 3 | Free Dart Monkey | 3,142 | 3,141 | 28,381 | 529 | 32 |
| 4 | Sell the Dart Monkey | 4,329 | 4,328 | 157,450 | 0 | 0 |
| Total | Six decisions including starts | 16,183 | 16,179 | 365,601 | 4,810 | 32 |

The continuous replay matched the checked fields with no numerical tolerance for the frame data. Each end event replaces the last entity sample. The checker uses the recorded absolute round start for the spawn clock. It compares tick, frame, lives, shield, cash, weapon event timing, rate frames and animation offset. When recorded together, lastEmission and animationStartedAt are compared at fire time. Ordinary weapons stamp the active round clock when the windup begins. It compares unordered active bloons by name, path, HP, distance, XY and leak damage, and projectiles by owner, pierce and XY. For each group the checker also compares Z when present and rejects mixed height availability in the same frame. It normalizes serialized single-precision values and filters destroyed entries retained by the helper until cleanup. A match does not establish entity identity, projectile type, all intermediate callbacks, hidden cooldowns or RNG. The same recordings informed the implementation and serve as regression evidence.

The bridge polls at different idle times. The comparison reports those tick differences separately. Tower positions at decision boundaries use the companion's 0.01-unit placement tolerance. The combined capture adds the validated placement at (-132, -48) from the third idle capture. Geometry hashes, shop and empty tower states agreed. The source capture digest is stored in `placementSource`. This allows one continuous replay without resetting resources between rounds.

The 0.1 observer omitted the award model and initial spike specification. `settings1.json` explicitly assumes twice the ordinary 100 plus round-number award, a spike pile nine units before the exit, radius six, pierce twenty, damage one and immunity mask seventeen. These were calibrated from the recording and have no independent validation. The actual pop cash in these rounds was one per layer. No model contains the recorded hit times or enemy positions for a specific frame.

Of 1,795 exported tower entries, the local profile uses 83 reachable variants from Dart Monkey, Tack Shooter, Sniper Monkey and Wizard Monkey. It covers 44 layers in the preview through round 60. The selected Bomb Shooter, Boomerang Monkey and Ninja Monkey entries need additional behaviors. The coverage check identifies no imported direct attack against LeadCamo, first seen in round 59. It ignores cash, placement quality, line of sight and indirect damage. The planning baseline lost there in an offline 281-decision run. No live game was played beyond round 4.

## Direct bundle replay

The four recorded rounds also match when assembled directly from the installed bundles. The account's knowledge selection was unavailable. The following 28 inferred entries reproduce the observed numeric fields. Other selections can be indistinguishable in a short recording. Tower availability and upgrade permissions are separate inputs from the [recorded roster](KNOWLEDGE.md#reuse-recorded-purchase-permissions).

```powershell
zig build cli -Ddev
$pc = '.\zig-out\popcount-dev.exe'
$root = 'runs/calibration/logs-medium'
$game = (Get-Content -Raw btd6_engine_dump/dump-info.json | ConvertFrom-Json).install_dir
$layout = 'runs/model.layout'
& $pc roster "$root/idle1.json" "$root/models.json" runs/unlocks.json
$preset = @('--mode','Medium','--hero','Psi','--roster','runs/unlocks.json')
$knowledge = @(
    'MoreCash', 'BonusMonkey', 'ManaShield', 'PreGamePrep',
    'CheapRangs', 'ExtraDartPops', 'IncreasedLifespan', 'CrossbowReach',
    'FlatPackBuildings', 'FarmSubsidy', 'HeroicReach', 'ExtraBounce',
    'FastTackAttacks', 'BigBunch', 'FlameJet', 'HotMagic',
    'BudgetClusters', 'CheaperSolution', 'MagicTricks', 'FastGlue',
    'MoreSplattyGlue', 'NavalUpgrades', 'AirforceUpgrades', 'SpeedyBrewing',
    'LingeringMagic', '4And4', 'MegaMauler', 'ArcaneImpale'
)
foreach ($k in $knowledge) { $preset += @('--knowledge', $k) }
& $pc assemble $layout $game Logs runs/logs-bundle.pcat @preset
& $pc compare runs/logs-bundle.pcat "$root/combined-trace.json" "$root/frames.jsonl"
```

## CHIMPS on Cubism

An idle 58.2 solo capture on Cubism used Hard, internal mode `Clicks`, Psi and seed 284869318. Source comparison matched 497,531 fields, including all 28 shop entries, 95 round previews and 171,290 path coordinates. The model starts with $650, one life, zero shield and no towers. Banana Farm occupies its normal slot with zero stock. Rebuild older CHIMPS catalogs and regenerate traces because the shop order and projected income models changed.

The [CHIMPS projection](native/assets/chimps.zig) uses the supplied `ChimpsModModel.Mutate` (147c990) and `AbilityModel.IsHiddenWhenNoIncome` (15b9fb0). A separate offline check on Logs compared the same Sauda opening with and without a 0-0-3 Monkey Village bought before round 50. At the start of 55 both had $43,391 in cash plus purchased tower value. The village changed targeting outcomes without adding pop income. Selling, farm placement, powers and knowledge were rejected in separate checks. This does not establish combat parity on Cubism.

### Private CHIMPS comparison

The second Cubism capture used seed 55216889 on build 58.2 with Psi selected. All 497,531 source comparisons matched again. The private simulation started at tick zero with the game at the menu. No round ran in the visible match. The table compares the end of round 6 or the first defeat. Positions are map coordinates in placement order.

| Opening | Zig / native ticks | Cash in both | Zig / native damage by tower |
| --- | ---: | ---: | --- |
| Empty | 1,444 / 1,444 | $650 | Defeat in both |
| Dart at (−84, −60) | 1,512 / 1,512 | $459 | 24 / 24, defeat in both |
| Ninja at (−24, 0), Dart at (−60, 0) | 1,309 / 1,309 | $168 | (30, 27) / (30, 27) |
| Sub at (0, −48), Dart at (−24, 0) | 1,836 / 1,836 | $248 | (14, 43) / (14, 43) |

With no upgrades, Ninja and Dart matched all 10,184 sampled frames and five round endings through round 10. Both engines reached round 11 at tick 10,189 with one life, $1,063 and 518 total damage. Dart alone matched 1,511 sampled frames on round 6. The Sub and Dart boundary recording now passes round 8. A fresh Sub and Dart run on seed 649125254 matched 12,725 sampled frames through round 10, including 175,050 bloon states, 3,854 shot states and 320 fires. Both reached tick 12,730.

The supplied dump shows that Weapon.RoundStart (f42b30) preserves pending animation delays. TrackTarget.Process (101a570) can observe older bloons after movement and newer ones before movement. CollisionChecker.Process (1271b20) visits the projectile factory before movement delegates run. Every 60 ticks, Factory.Flush (1eaaa50) fills holes from the tail, changing which projectile spends pierce first. Checkpoints keep both factory orders and the previous collision grid.

ArriveAtTarget.OnBloonDestroyEvent (facb50) replaces a destroyed target with its final position. SetTarget (fad7e0) recalculates the flight time from the original launch position. This explains the Alchemist flask on round 19, where the Red moved once between launch and destruction.

### Upgraded Cubism comparison

The native host repeated all 138 decisions of the [seven-tower program](examples/cubism-100.json) from two resets on seed 649125254. With the Windows UCRT math build the upgraded opening matches through round 19. A longer recording first differs on round 22 at tick 23,794. The Ninja projectile position matches and its remaining pierce differs. The two full decision traces first diverge after round 22 with 517 Dart damage in Zig and 518 in the game. The [handoff](HANDOFF.md) describes the diagnostic experiment and the wider 19-case comparison.

### Replay a group of recordings

Create a JSON array with one catalog and trace per case. Paths resolve from the working directory. Supply a frame log where available.

```json
[
  {"catalog":"runs/recording.pcat","trace":"runs/calibration/logs-medium/combined-trace.json","frames":"runs/calibration/logs-medium/frames.jsonl"},
  {"catalog":"runs/cubism.pcat","trace":"runs/cubism-opening.json","frames":"runs/cubism-opening.jsonl"},
  {"catalog":"runs/cubism.pcat","trace":"runs/cubism-long.json"}
]
```

Run `& $pc compare-suite runs/cases.json > runs/report.jsonl`. Adjacent cases share a decoded catalog. Each replay starts a fresh match. The command reports each result, continues after mismatches and returns a nonzero exit code if any case failed. A failed replay includes the available decision number, round, Zig tick and evidence line. A passing boundary-only comparison says nothing about intermediate frames.

Private comparisons check the sparse policy view against recorded tower ownership, upgrades, prices, sell permissions and target modes wherever those signals exist. A placement outside the sampled grid can be replayed without a discrete action label. Private traces never qualify for `live-labels`.

## Compare models without gameplay

The [model audit](native/model_audit.zig) compares the selected local graph with the numeric observer export. Use the same layout, game path and preset as above. `--source` reads the fields exposed by [Observer.cs](observer/Observer.cs) before translating attacks to runtime form. Omit `--source` to see differences introduced when preparing simulation inputs. The report includes a `view` label. The two checks answer different questions.

```powershell
foreach ($map in 'Logs','Resort') {
    $recording = 'runs/calibration/' + $map.ToLower() + '-medium'
    $inputs = @($layout, $game, $map, "$recording/models.json", '--snapshot', "$recording/idle1.json")
    & $pc audit-models @inputs @preset --source --strict --details "runs/$map-fields.jsonl" > "runs/$map-source.json"
    if ($LASTEXITCODE) { throw "Source comparison failed on $map" }
    & $pc audit-models @inputs @preset --details "runs/$map-projection.jsonl" > "runs/$map-projection.json"
}
```

`--details` creates a fresh JSONL file with one record per difference. The JSON summary groups value, ordering, shape and missing-record differences. `--examples N` limits examples in each group. `--strict` returns `ModelMismatch` for any reported difference. Numeric comparisons use the bit pattern of the single-precision value, including signed zero.

| Source comparison | Logs Medium | Resort Medium | Tricky Tracks Hard | Logs Hard |
| --- | ---: | ---: | ---: | ---: |
| Fields compared | 536,231 | 474,858 | 738,650 | 544,758 |
| Coordinate pairs | 194,929 | 160,006 | 292,068 | 194,929 |
| Tower records | 1,795 | 1,795 | 1,795 | 1,795 |
| Upgrade edges | 3,043 | 3,043 | 3,043 | 3,043 |
| Attack models | 2,749 | 2,749 | 2,749 | 2,749 |
| Weapon models | 2,715 | 2,715 | 2,715 | 2,715 |
| Non-boss bloon models | 327 | 327 | 327 | 327 |
| Differences | 0 | 0 | 0 | 0 |

The first three checks used the Logs Medium roster. Logs Hard used a fresh roster, shop and 78 previews from a solo match at round 3. Its mode and difficulty both read `Hard`. The Tricky Tracks recording has no matching idle snapshot. Its audit excludes the live shop and round preview. It compares the unrounded upgrade costs on the model and includes the boss-only route in the source splitter order. The simulator separately calculates rounded shop prices and selects the ordinary paths.

```powershell
# $session points to the Tricky Tracks observer folder containing host.json and models.json.
$identity = Get-Content -Raw "$session/host.json" | ConvertFrom-Json
$hard = @('--hero', $identity.hero, '--seed', $identity.seed, '--roster', 'runs/unlocks.json')
foreach ($k in $knowledge) { $hard += @('--knowledge', $k) }
& $pc audit-models $layout $game TrickyTracks "$session/models.json" @hard --source --strict
```

The 327 bloon models include 68 Glued, 69 Shielded and 56 Zombie variants. Removing `LingeringMagic` from the Resort preset produced 375 lifetime differences and a failed strict check. Inferred knowledge and the unlock flags were supplied to the comparison. A successful check establishes equality only for the exported fields. The comparison excludes unobserved balances, internal state and gameplay outcomes.

The simulation view retains additional timing sources for curved and path-following shots, converts some launchers to separate mechanics, joins totem attacks to their owners and deduplicates an upgrade edge. For example the observer queries a straight-flight class for lifetime, while a returning boomerang uses its own path and age. Check discrepancies in both views before changing runtime behavior.

## Controlled solo waves

Use `--waves FILE` on `assemble` to replace the groups in specific authored rounds. Supply an array of round objects with a nonempty `groups` list. Each group requires the exact bloon name, a positive count, and finite start and end offsets in simulation frames. The simulator distributes emissions across that interval and uses the midpoint for a single emission. A scenario retains the selected mode’s income, rewards and all untouched rounds. Assembly rejects duplicate rounds, unsupported names, rounds outside the selection and procedural freeplay overrides. The exported snapshot records `meta.waveOverridesHash`.

```powershell
'[{"round":1,"groups":[{"bloon":"ZombieBlue","count":1,"start":0,"end":0},{"bloon":"ShieldedBlue","count":1,"start":240,"end":240},{"bloon":"GluedPink","count":2,"start":480,"end":600}]}]' | Set-Content -Encoding Ascii runs/waves.json
'{"steps":[{"op":"place","tower":"DartMonkey","x":-60,"y":-60},{"op":"start"}],"afterTicks":10000,"untilIdle":true}' | Set-Content -Encoding Ascii runs/variant-plan.json
& $pc assemble $layout $env:BTD6_DIR Logs runs/variants.pcat --mode Medium --end-round 2 --waves runs/waves.json
& $pc waves runs/variants.pcat
& $pc simulate runs/variants.pcat runs/variant-plan.json
```

The checked scenario reached round two at tick 3,216 with 148 lives, 666 cash, 13 damage and 14 pops. Repacking its exported JSON produced identical catalog bytes.

[Variant definitions](native/assets/variants.zig) resolve linked game assets and apply eligibility masks, child and regrowth references, tags, overlay availability and movement changes. A protected target absorbs five accepted damage events. A destroyed zombie waits 120 ticks as an immobile, invulnerable tombstone if the damage transaction leaves no children. The resurrected entity returns to its original unprefixed model. The decompiled path keeps zero health until the next hit, with the entity still targetable. This interpretation and the timer were exercised in the offline simulation. The saved four-round recording contains no variant combat to independently confirm them. Observer-only imports that omit shield or revival parameters cannot run those variants.

## Aircraft knowledge

Compile the two optional military knowledge models together from the installed graph.

```powershell
& $pc assemble $layout $game Logs runs/flight.pcat --mode Medium --end-round 6 --knowledge DoorGunner --knowledge Wingmonkey --export runs/flight
```

The Heli Pilot's Door Gunner control takes a tower ID. The Deploy control takes one placement point. The game swaps the controls during the trip. The companion uses the IDs in the current ability list. A carried tower retains its own attack clocks and damage credit. Its abilities pause until it lands. Regular Redeploy and Deploy share a recovery timer with pickup.

On Logs, a controlled offline check with extra cash and a ready pickup moved a Dart Monkey from (98, 80) onto a Special Poperations helicopter at tick 160. The mounted Dart Monkey damaged two Bloons independently of the helicopter. An occupied drop point was rejected. A successful drop reserved (94, -84), restored the tower there and started both 900-frame timers. Separate branches exercised selling the carrier, upgrading a target to tier five during approach and pausing a carried ability.

Wingmonkey was available on all 65 Ace profiles, including the 27 with Centered Path. Four Aces grouped by the order in which Wingmonkey was selected. The two leaders consumed four initial synchronized draws. A 180-frame step and 180 single steps from the same fork gave identical positions, flight state, cash and random stream. These are offline consistency checks against behavior derived from the local dump. Neither flight pattern has an independent live trajectory recording here.

## Local reproduction

These paths are local to this workspace. Raw match data, the game dump and compiled mods remain excluded from version control. Commands creating files require unused output names.

```powershell
zig build check '-Drecording=runs/calibration/logs-medium'
zig build
$pc = '.\zig-out\popcount.exe'
$root = 'runs/calibration/logs-medium'
& $pc import-models "$root/combined-snapshot.json" "$root/models.json" runs/rebuilt.json "$root/settings1.json"
& $pc pack "$root/combined-snapshot.json" runs/rebuilt.json runs/recording.pcat
& $pc coverage runs/recording.pcat
& $pc compare runs/recording.pcat "$root/combined-trace.json" "$root/frames.jsonl"
& $pc live-labels runs/recording.pcat "$root/combined-trace.json" "$root/frames.jsonl" | Set-Content -Encoding Ascii runs/checked-again.jsonl
```

The output contains six verified decisions. A row includes the pre-action observation, legal choices and a zero-based chosen index. Tower slots refer to the current observation. Only modeled offers and measured sites appear in the mask. Retain the original inputs, trace and hashes. Keep examples from the same map family together in evaluation splits.

## Recording and import

Modded play can flag a game account. The optional observer requires an existing compatible MelonLoader, Mod Helper and BloonsAgent setup, the local game assemblies and a .NET 6 targeting pack. With the game closed, `observer/install.ps1 -GameDir $env:BTD6_DIR -Arm` builds, copies the observer and arms a local marker consumed at startup. The 0.2 source records the first solo match of that launch. The original 0.1 installation records solo matches throughout its armed launch. Subsequent launches are dormant unless explicitly armed again. The observer never controls the game or dismisses account dialogs.

The observer writes under `UserData/Popcount/<session>/<match>/` in the game directory. A limit of 100,000 events or approximately 256 MiB bounds the frame file. An interrupted recording cannot verify an unfinished round. Use [the optional Zig client](TOOLS.md#optional-solo-capture-and-control) to collect the matching idle snapshot, complete preview and placement probes. Its idle controller records a schema 1 action trace and checks each resulting game state. The second command below submits actions to the visible game and requires an explicit opt-in.

```powershell
zig build tools -Ddev
$tools = '.\zig-out\popcount-tools-dev.exe'
& $tools capture --source base --patch 27219645 --revision 27219645 --rounds 60 --all-placements --out runs/idle.json
& $tools live --allow-actions --source base --patch 27219645 --revision 27219645 --actions runs/idle-actions.json --out runs/live-trace.json
```

```powershell
& $pc import-models "$root/combined-snapshot.json" "$root/models.json" runs/resolved.json "$root/settings1.json"
```

The newer observer source also exports tag damage parameters, round bonus, double-cash state and initial spike values. It compiled against the installed assemblies. These additions have not been exercised in a second live session. New recordings with complete settings can omit the final settings file on a fresh game. Supply `ready` as a mapping of existing tower IDs to remaining cooldown ticks for a midgame capture. Older recordings also require `round_cash_factor` and may need `prep`. Keep runtime exports from the same match with the capture. A matching version and geometry cannot prove that account or mode modifiers are identical.

## Decisions

The supplied engine reference establishes code paths. Runtime balance, map caches and process order need separate evidence. For offline experiments, a discrepancy must remain reproducible without another match. The [baseline decisions](REFERENCE.md#architecture-decisions) still apply with these additions.

| Gate | Decision and driver | Cost and failure behavior | Alternatives rejected |
| --- | --- | --- | --- |
| Domain | Treat the installed build as the authority for recorded episodes. Keep model inputs separate from test outcomes. | A recorded win is evidence for one setting only. Missing observations invalidate the check. | Self-replay misses engine drift. Embedding Unity would require a second installation. |
| Hosting and security | Enable a read-only observer for an explicitly armed local session. Solo matches only. | Requires the modded client. The observer stays dormant without the marker. | Always-on recording collects unrelated play. A new network endpoint expands access. |
| Data | Save numeric models, map coordinates and bounded frame evidence locally, outside source control. | Files consume space. Record failures and stop if the writer fails. | Polls miss frames. A database adds unnecessary dependencies. |
| Integration | Use the companion for controls and a separate local file for evidence. | Pair the same map, mode and match recording. Reject incompatible inputs. | Editing the companion couples releases. A second controller risks duplicated actions. |
| Reliability and release | Verify against the installed assembly references and offline fixtures. | Tests without the game cannot certify parity. Distinguish missing evidence from success. | Smoke tests alone miss divergence. Game-dependent CI prevents offline development. |
| Clients and operations | Use the pipe and CLI in the background so the desktop remains available. | Stop at account dialogs or unavailable actions. | Desktop macros require focus. An autonomous service is unnecessary. |

No changes to tenancy, compliance, physical safety, identity, commercial or pricing gates. No additional architecture gates apply.

| Code gate | Decision and driver | Quicker and more elaborate alternatives rejected |
| --- | --- | --- |
| Fit | Target the installed .NET 6 MelonLoader bindings for live values. | Guessing balance constants, embedding the game binary |
| Responsibilities | A C# observer records runtime evidence. Zig imports numeric models and checks the separate recording. | Forking BloonsAgent, building a new control server |
| Interfaces | Version data files and preserve pipe operation names to keep controllers interchangeable. | Unversioned dumps, a schema registry |
| Types | Carry exact IDs, ticks, flags and measured model values. | Name-based heuristics, a mirror of all engine types |
| State | Bind telemetry to one solo match and reset at restart so episodes stay separate. | Global state across matches, replicated sessions |
| Abstraction | Extend the model graph for actual layer and projectile variants. | Hardcoded names, a behavior scripting system |
| Errors | Reject unsupported behavior and report where evidence diverges. | Silent approximation, custom exception per field |
| Resources | Bound the recording and close files at lifecycle boundaries. | Infinite logs, a telemetry service |
| Concurrency | Sample simulation state in the game callback to avoid racing entity pages. | Independent polling, multithreaded Unity access |
| Dependencies | Reuse installed mod assemblies and Zig's standard library. | Platform-specific memory reads, external model services |
| Security | Only fixed output locations and explicit activation for local recordings. | Permanently running collectors, remote configuration |
| Performance | Reuse immutable path samples for deterministic movement. | Reconstructing geometry on each tick, a new native ABI before validation |
| Configuration | Keep match settings and per-round modifiers in the inputs. | Universal constants, persistent user settings |
| Compatibility | Preserve the companion controller and version simulation semantics. | Overwriting existing mods, a multi-version compatibility service |
| Tests | Check observed frames and actions as well as deterministic fixtures. | Checking final outcomes alone, requiring every game build in CI |
| Observability | Name the round, frame and first differing field so regressions are actionable. | Pass/fail flags, hosted tracing |
| Readability | Document model provenance and unverified scope in the repository. | Inline unexplained constants, copying native listings |
| Enforcement | Require successful mod compilation, project checks and explicit coverage reports. | Manual-only checks, a second CI system |

No additional code gates apply.

## Training boundary

Decision data stays local. The first consumer needs an observation, legal actions, chosen index and outcome with a source label. Build each row before executing the decision and release the episode only after every transition verifies. This keeps hidden future events out of the features. Group rows by map family when constructing evaluation splits. A prefix has no victory label.

`labels` and `live-labels` produce the same sparse JSONL schema. The latter accepts only captured shop and placement data. It checks the whole trace, including the independent frame log and legal indices, before writing. No model weights are trained.
