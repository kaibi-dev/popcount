# Training inputs

Popcount writes reproducible decision data in Zig. The simulator supplies legal choices, observations, selected indices and verified episode outcomes. Model training and weights are outside this stage.

## Generate data

Use Zig 0.17.1 and a 64-bit little-endian host. These commands use PowerShell 7 from the project root and fresh output paths. See [Game data](CATALOG.md) for assembling real catalogs from local files.

```powershell
zig build cli
$pc = '.\zig-out\popcount.exe'
New-Item -ItemType Directory -Force runs | Out-Null
$cat = 'runs/training-demo.pcat'
& $pc pack examples/observation.json examples/models.json $cat
& $pc tactical $cat examples/tactical.json > runs/episode.json
& $pc verify $cat runs/episode.json
& $pc labels $cat runs/episode.json > runs/episode.jsonl
& $pc dataset runs/demo-set 42 5 $cat --script examples/tactical.json --jobs 4
```

The included fixture checks the pipeline. Its five seeds follow the same trajectory. Keep it out of model evaluation.

### Dataset command

```text
popcount dataset NEW_DIR FIRST_SEED COUNT CATALOG... [--holdout MAP]
                 [--plan | --script PROGRAM] [--jobs N]
```

Each catalog runs the same contiguous seeds. The default policy is greedy. Use `--plan` for the upgrade planner or `--script` for a timed program. Dataset seeds override a script's seed. Choose a new directory with an existing parent. A run supports up to 100,000 episodes and processes one catalog at a time. Workers share the catalog and keep independent match state. A synchronous call uses at most one worker per seed, including the caller. Default concurrency is one.

- **By seed** reserves the final fifth of seeds, rounded up, across all catalogs. Supply at least two seeds. Ranges containing the same System.Random seed twice, including opposite signs, are rejected.
- **By map** uses `--holdout Chutes` to reserve every Chutes scenario, including other heroes and modes, and keep all other maps for training. Both partitions need episodes. Keep related layouts and patches grouped when testing transfer.
- **Terminal results** require victory at the catalog end or defeat with exhausted lives. Each trace is serialized, parsed, replayed and checked for legal choices before its labels are emitted. A partial script, exhausted preview, failed episode, invalid split or duplicate scenario prevents publication. Negative examples retain their defeat outcome.
- **Files** use `train-000000.json` and `train-000000.jsonl` style names, with matching `validation-` files. A sibling `.partial` directory becomes the requested output only after all files and the manifest succeed. Existing output is preserved.
- **Provenance** in `manifest.json` includes the policy, optional script SHA-256, seed range, split rule, catalog hashes, map, mode, round interval, source snapshot and model hashes. Each episode names a zero-based scenario, split, seed, trace and label hashes, row count and final counters. Keep the source catalogs and script with the manifest.
- **Duplicate checks** use SHA-256 of the canonical command and replay steps without the episode's seed header. `uniqueTrajectories` counts distinct sequences per split. `repeatedAcrossSplits` counts sequences present in both. Review overlap and outcome skew before evaluation. A different seed can yield the same behavior. Closely related states may also occur in different sequences.

For example, after assembling these three catalogs, run a map split and check an episode with its matching catalog.

```powershell
& $pc dataset runs/map-set 42 4 runs/resort.pcat runs/cubism.pcat runs/chutes.pcat --holdout Chutes --jobs 4
$set = Get-Content runs/map-set/manifest.json -Raw | ConvertFrom-Json
$episode = $set.episodes[0]
& $pc verify runs/resort.pcat "runs/map-set/$($episode.trace)"
(Get-FileHash "runs/map-set/$($episode.labels)" -Algorithm SHA256).Hash -eq $episode.labelsSha256
```

## Trace and row contract

| Producer | Trace | Label rows | Evidence |
| --- | --- | --- | --- |
| `run`, `plan` | schema 1 | schema 2 | Offline round boundaries |
| `tactical` | schema 2 | schema 3 | Offline timed actions and exact choice masks |
| `live-labels` | saved companion trace and frames | schema 2 | Recording comparisons with a recording hash |

Standalone `labels` verifies the entire trace before writing any rows. A partial prefix omits `outcome`. A complete episode repeats its final `victory` or `defeat` on each row. The outcome, `chosen`, hashes, seed, step number, source and file names are supervision or metadata. Keep them out of the model input. Local replay checks determinism. See [Calibration](CALIBRATION.md) for independent game evidence.

Rows use zero-based indices and numeric features. `legal` is the sparse action mask. Score those rows and look up `legal[chosen]`. Avoid assigning a fixed meaning to an index across decisions. `global` contains round, cash, lives, shield, simulation tick, phase, activity and preview availability. `groups` describes the round schedule. `shop` contains base prices at the origin and remaining inventory. The selected site's `legal.cost` accounts for position discounts. Placement coverage samples the starting routes every four map units. Tower rows carry tiers, current target mode, income, attack results, next upgrade costs and hero progression. A negative slot or cost in a tower's upgrade columns means absent. Choice costs can be negative for sales or collection.

Schema 3 adds the following tables.

| Rows | Meaning |
| --- | --- |
| `live`, `controls` | Active frame and clock, cursor, resources, tower targeting, status and paragon degree. Control row i describes tower i. |
| `abilities`, `spells` | Tower slot and ability index or spell number, charge state, usability and timing |
| `bloons`, `projectiles` | Active positions, path progress, health and status, shot movement and lifetime |
| `items`, `units`, `pets`, `objects` | Inventory, deployed items, handler paths and merge parents, map interactions |
| `powers`, `devices`, `drops` | [Offline powers](POWERS.md), remaining charges and timers, Tech Bot links, totem rounds and uncollected power cash |
| `arguments` | For choice i at or after `argumentOffset`, read `arguments[i - argumentOffset]`. Slots identify ability, target tower, unit and map object. Also carries point count, second point, controller support and predicted degree. Earlier choices use one point for placement and zero otherwise. |

The exact field order and operation numbers are in [popcount.h](include/popcount.h). The C rows contain contiguous `float` columns. Shop, layer and profile identifiers are catalog-local. Keep dictionaries tied to the recorded hashes or remap before combining catalogs. `path` encodes the zero-based upgrade or handler path, spell, inventory or power number, or paragon investment according to the operation. Execution uses a separate integer command table. `elapsed` counts ticks since the previous action, or since the initial state for the first row. Delays after the last action are captured by trace result counters.

## Timed decisions and companion actions

[examples/tactical.json](examples/tactical.json) uses the `simulate` scheduler. Supply one to 16,384 offline steps and optionally `seed`, `budget`, `afterTicks` and `untilIdle`. In a timed script, each round needs an explicit `start`. A positive `frame` needs a `round`. `delay` is relative to the previous command, and active commands after the first occupy distinct ticks. `cash`, `bloon` and ability `wait_ready` gates wait until met or timed out. The default timeout is 600 ticks and the maximum program budget is 1,000,000. The recorder requires every command to be submitted. The separate companion protocol still accepts at most 128 commands per submission.

For pre-round orders, set `startThrough` to the final round to play. The compiler inserts one start per round after that round's purchases. A step without a round uses the preceding order's round, or the catalog's opening round for the first order. This format rejects explicit starts and timing gates. Set `untilIdle` to true to run the final round within the remaining budget. See [the round 100 examples](ROUND100.md).

`verify CATALOG TRACE --checkpoint FRAME` restores a fresh simulation from a mid-round fork on each eligible round of a tactical trace. The original can then be destroyed. The replay still checks each legal action mask, selected action, observation fingerprint, result and final fingerprint. The output reports the number of forks actually taken. A run with no eligible checkpoint fails.

For `tactical`, the optional top-level `policy` object can be supplied before recording.

```json
{
  "anchors": [{"x": 7, "y": 4}, {"x": -9, "y": 12}],
  "investments": [250000, 500000],
  "controllerOnly": false
}
```

The catalog placement grid, up to 16 path samples, center, leading and strongest current bloons, and a bounded site sample supply points for different operations. Additional anchors apply to placement and targeting. Use up to 32 unique anchors within x ±220 and y ±160, and up to 16 distinct positive investments. Zero investment is included automatically. Keep the vocabulary fixed across demonstrations. Unrepresented actions fail with `OutsideMask`. The mask samples continuous geometry and excludes unsupported and unavailable actions.

`controllerOnly: true` restricts choices to the companion operations `start`, `place`, `upgrade`, `level`, `target`, `sell`, `cursor`, `aim`, `collect`, `ability`, `remove`, `gizmo`, `item` and `spell`. Local extensions are `merge`, `pet`, `focus`, `marked`, `deposit`, `toggle`, `paragon`, `power`, `link` and `ambush`. One point uses `x` and `y`. Two points use `points` with two coordinate objects. A tower-targeted ability carries a target ID as required. An observation does not dispatch commands to the game. Resolve session-specific IDs against the actual companion state before using a command in another match.

For map interactions, `arguments.object` points into `objects`. Visible obstacles come first, followed by map controls. Regenerating removals, scene clicks, sequences and dungeon projectile upgrades have `controller = 0` and disappear from the controller-only action list. They remain observable. Regenerate tactical traces for maps with these controls because the observation and mask hashes can change. See [map binding](MAPS.md) and [private mask checks](CALIBRATION.md#replay-a-group-of-recordings).

## Native batches

Use `pc_env_decision` or `pc_batch_create` for round boundaries. `pc_batch_step` applies one index per lane. A start advances through the round. For explicit timing use `pc_env_tactical` or `pc_batch_create_tactical` with `pc_batch_tactical_views` and `pc_batch_step_timed`. A null options pointer selects the default policy. Batch creation copies the options arrays. Use `pc_env_tactical_actions` for a JSON array of the corresponding wire commands. Read `pc_env_power_view` or `pc_batch_power_view` once alongside the current view for optional power tables. Both original view layouts are unchanged.

- A timed action is applied first and then the lane advances by its requested ticks. `PC_HOLD` plus positive ticks waits. `PC_HOLD` plus zero leaves the lane untouched. `until_idle` stops at round end. Active and finished lanes have no greedy recommendation.
- One caller owns a batch. `pc_batch_set_jobs` selects 1–64 jobs including the caller, capped at the lane count. Serial is the default. Each match owns its mutable state. Optional workers sleep between calls and join on reconfiguration or drop.
- Invalid vector counts, indices or tick budgets reject the call before any lane advances. For an execution-time failure, inspect `pc_batch_lane_error` and use `pc_batch_reset` on affected lanes. Other lanes may have progressed.
- Treat observations and wire bytes as borrowed. Copy anything needed before another observation, action, step, reset or drop. Use the integer `actions` table for execution to preserve IDs and exact amounts.

## Local checks and throughput

```powershell
& $pc bench runs/resort.pcat 12 --jobs 1
& $pc bench runs/resort.pcat 12 --jobs 12
& $pc sweep runs/geraldo.pcat --policy --frames 8 --checkpoint 0 --jobs 3
```

The benchmark hash covers global and tower observations, chosen rows, legal counts and final counters. Full tactical replay separately checks complete numeric masks and state. The optional sweep round-trips representative commands and applies them on isolated forks with cooldowns cleared. It samples action classes. On Cubism with Geraldo it checked 1,748 regular and hero profiles, 3,358,823 candidates and 10,503 representative commands. A separate paragon sweep covered 14 profiles, 27,484 candidates and 77 commands. Both reported zero failures.

Local optimized Zig measurements used a Ryzen 5 5600X and Medium Standard catalogs. Each benchmark averaged two runs of 12 lanes starting at seed 42. Choices and counters matched across 1, 2, 4, 6 and 12 jobs. Rates exclude catalog loading.

| Map | Simulated ticks | Serial ticks/s | 12 jobs ticks/s |
| --- | ---: | ---: | ---: |
| Resort | 1,327,550 | 256,000 | 1,250,000 |
| Cubism with Quincy | 1,197,264 | 381,000 | 1,616,000 |

An end-to-end dataset run on Resort, Cubism with Quincy and Chutes used seeds 42–45. It produced 1,640 rows with 1,049,896 legal candidates in about 106 MB, including trace and manifest files. Generation, verification and publication took 9.64 seconds serial and 3.08 seconds with four jobs. Manifest and per-file hashes matched. Eight training episodes won. All four held-out Chutes episodes followed one losing trajectory. Those numbers measure pipeline performance. A useful evaluation set needs more diverse maps, openings and outcomes.
