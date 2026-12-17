# Engine design and btd6-tool integration

## Simulation architecture

The [Zig importer](native/ingest.zig) is shared by `popcount pack` and `pc_catalog_compile`. Each import uses one temporary arena. It verifies both input identities, compiles terrain and path caches, resolves the enemy and upgrade graphs, and indexes weapon dependencies before writing a catalog. The C caller owns the result and releases it with `pc_catalog_free`. The optional adapter reads the embedded viewer metadata. Loading a catalog for simulation skips that metadata.

A catalog is a versioned, immutable graph of one local scenario. `native/catalog/archive.zig` stores the graph, path buffers and separately length-prefixed adapter metadata in a bounded little-endian format. `native/catalog/catalog.zig` validates indices and dependencies for both JSON and binary input. The catalog owns all paths and precomputed placement data. Each match retains its catalog and owns its random stream, economy, towers, effects, clocks and transient output.

| Decision | Driver and cost | Failure behavior | Simpler and larger alternatives considered |
| --- | --- | --- | --- |
| One Zig match implementation | The CLI, C client, replay and sweep need the same transitions. New behavior takes native code and a build. | Every invalid command returns a named error. A missing model remains visible in coverage. | Keeping the Python fallback would split semantics. Embedding a game process in every worker would require a live installation. |
| Separate ingestion and runtime | Unity extraction and capture interpretation change with the patch. Repacking is required when the schema changes. | Reject stale versions, bad checksums and invalid graph references before creating a match. Keep raw captures separately. | Reparse every episode, or maintain a long-lived asset service. |
| Catalog shared by local matches | The graph is much larger than a typical decision. The host keeps a catalog reference until its last match closes. | Private match arenas isolate branches. A failed fork releases its arena and keeps the parent usable. | Clone the graph per episode, or share mutable state across processes. |
| Preserve ordered ticks and stable IDs | Hit order, cooldown boundaries and random draws affect outcomes. Simulation time grows with active frames. | Stop on a clock or entity limit. Report the first known discrepancy with its tick. | Skip all quiet intervals, or synchronize an external engine on each frame. |
| Rebind only structural edits | Ongoing shots, summons and status effects survive purchases. Remapping active entries costs work after each edit. | Prepare replacement storage separately. A binding error propagates to the caller. | Rebuild every tick, or maintain a global entity registry. |
| Indexed batches with borrowed rows | A model chooses its next action per lane. Callers must copy rows they keep. | Reject the complete vector on a bad index. Reset a failed lane or discard the batch after an execution error. | One JSON call per candidate, or a distributed actor service. |
| Parallelize probe families | Independent upgrade trees can share immutable data. Each worker needs its own scratch space. | A worker records the failing profile and stage. Worker creation failure reduces parallelism. | Run each edge through Python, or launch a separate process per tower. |
| Keep live transport outside the simulator | Training must be offline and the companion can change independently. A separate adapter maps live IDs. | A changed match or failed submission invalidates the trajectory. The default adapter only reads. | Drive the desktop, or build another mod for policy control. |

### State and time

`native/sim/match.zig` owns decisions, the absolute tick, the active-play clock and round transitions. `native/sim/world.zig` advances combat. `native/sim/binding.zig` translates tower and ability slots into the active world. Catalog profiles remain immutable, and modified attacks belong to the match. `native/replay/observe.zig` returns JSON or borrowed entity arrays. An active fork copies mutable state and builds independent storage for the continuation.

Between-round decisions share the same tick unless the caller explicitly advances idle time. The timed adapter can submit commands during combat. Comparing a recording distinguishes absolute tick offsets from the active-round timeline. Synthetic fork agreement checks determinism. A recording is independent evidence only for fields actually observed.

## Training inputs

[The C header](include/popcount.h) defines ABI 4. Call `pc_catalog_open` once, then `pc_batch_create` with one signed 32-bit seed per lane. Read `pc_batch_views` and pass one index per lane to `pc_batch_step`. `PC_HOLD` leaves a lane untouched. Use `pc_batch_reset` to replace the episode for one lane. Drop the batch and release the catalog when finished. The outer view table persists until batch destruction. A lane's arrays expire on advancement or reset. Never mutate the same batch concurrently.

The dense rows contain raw 32-bit floats. A view has one global row, a variable number of towers, the next round's groups, shop rows and a sparse list of legal choices. Each index addresses both a feature row and a separate executable action. Tower slots are local to the current observation. Profile, shop and layer indices are catalog-local. Keep the catalog hashes with the dataset. Negative one represents unavailable or inapplicable features. A sale has negative cost. Coverage estimates the length of track within base range using samples every four units.

`count` includes start, affordable purchases, upgrades and hero levels, targeting changes and permitted sales. `build_count` ends just after start. `greedy` selects the first affordable upgrade, otherwise the best coverage per coin, otherwise start. This is a deterministic baseline. The mask enumerates a finite placement grid and omits timed ability and cursor commands. A zero count indicates a terminal state, an active round or exhausted preview. `phase` is 0 while playing, 1 on victory and 2 on defeat.

Native traces contain a seed, catalog hashes, executable controller decisions and fingerprints. `labels` verifies the entire trajectory before writing supervision. It leaves outcomes absent on incomplete previews. Treat simulated labels and independently checked demonstrations as separate sources. Split evaluation by map family before choosing policies, hold out patches separately and report performance by starting state. No optimizer, weights or online training are part of the simulator.

## Viewer and policy traces

[The viewer](popcount/viewer.py) reconstructs the run with the Zig simulation library. Each recorded decision has a separate boundary, including instant actions at the same tick. Frames store visible positions, hits, lives and cash for playback. The board draws them without running a second simulation. Shot effects persist briefly on the canvas.

To fork, the browser submits the original trace, a count of completed decisions and optionally a new action. `replay_prefix` checks the scenario, initial summary and each retained boundary. The engine applies new actions only between waves. An invalid action leaves the previous branch available. Rechecking from zero costs time proportional to the prefix, but avoids shared server sessions and keeps complete playback state out of training traces.

For model instrumentation use `rollout(env, policy, inspect=observer)`. The observer receives the environment, pre-action state and chosen action. Return a JSON-safe object with evidence from the policy call. Avoid sampling the model a second time. For example, a placement step could have this optional field.

```json
{
  "policy": {
    "name": "Example ranker",
    "value": 0.68,
    "entropy": 0.59,
    "metric": "Action probability",
    "candidates": [
      {"action": {"op": "place", "tower": "Prism", "x": -12, "y": 0}, "probability": 0.72},
      {"action": {"op": "place", "tower": "Prism", "x": 0, "y": 0}, "probability": 0.28}
    ]
  }
}
```

These numbers illustrate the format. Supply either a numeric `score` or a `probability` for each ranked candidate. The viewer shows the first 20 choices and retains the full object under Recorded data. The optional `reward`, `legalCount` and `summary` fields have dedicated displays. Scores describe the decision and never override the recorded action. An alternative must pass the same game checks as a manual action.

The server binds only to IPv4 loopback. It serves a fixed list of assets, the initially selected run and a JSON endpoint. Browser requests cannot supply filesystem paths. Load trusted scenario files from the CLI. Imported JSON requests are limited to 4 MiB. The viewer supports 512 decisions. When it reaches 30,000 frames or 250,000 combined entity samples, it doubles the interval between displayed frames, retaining every decision boundary. The simulation still executes every tick.

## Optional interface comparison

The [Unity IL2CPP manual](https://docs.unity.com/en-us/engine/6000.0/manual/programming-environment/scripting-backends/il2cpp/il2cpp-introduction) describes the conversion of managed intermediate language to C++ and then platform-native code. [Il2CppInterop](https://github.com/BepInEx/Il2CppInterop) generates .NET bindings for runtime interaction. A C# signature in those bindings describes a callable interface. It does not establish the internal rules, event order or hidden state of the native implementation.

For a useful comparison, separate direct observations (tower ID, offered cost, displayed range, tick, cash and outcome) from inferred behavior (why a target was selected or when a hit was processed). Keep the game build, mod build and measurement method with each observation. No observation is required to run Popcount.

The existing bridge has separate capabilities. It is isolated from offline play. Any claim about actual BTD6 performance would need independent evidence.

| Capability | Installed game through BloonsAgent | Popcount |
| --- | --- | --- |
| Version selection | Run the intended game build and compatible mod. Record both. | Load complete rules or a named delta. |
| Advance | Real simulation advances independently. Poll until idle or terminal. | Advance one tick or run a wave synchronously. |
| Reset and branch | The tool has menu actions and conditional retries. No arbitrary snapshot restore or branch. | Construct a new instance or fork any tick. |
| Timing | In-process plan evaluated on Unity updates | Fixed tick order |
| Legality | Current shop, placement and upgrade queries, then game validation | Local geometry, offers and cash |
| Evaluation use | Real outcomes, including unsupported or interrupted attempts as separate records | Algorithm experiments and regression tests |

A second read of the same game state cannot identify all future behavior. The API omits internal random state, full combat behavior, pending simulation jobs and complete cooldown state. `tower_detail` exposes selected attack properties. Entity pages can describe different ticks. An observation is insufficient for exact rollback. A faster environment trained on observations would need separate accuracy measurements for its predictions. It should never be used as the final judge of real-game wins.

## Audited interface

Reviewed the local sibling at commit `ea908c9bf84851ca58d1c22b2dc25003daefb7f4`. Its README identifies BloonsAgent 1.4.1 built against game build 58.2.12456. That identifies the build used by the project, without establishing the installed version. The 58 MCP entry points in [agent_mcp.py](https://github.com/kaibi-dev/btd6-mcp/blob/ea908c9bf84851ca58d1c22b2dc25003daefb7f4/agent_mcp.py) break down as follows.

| Group | MCP entry points | Role |
| --- | --- | --- |
| Scene and setup (8) | `title`, `maps`, `maplist_maps`, `maplist_play`, `new_game`, `resume_save`, `heroes`, `game_controls` | Driver, outside policy |
| Observation (12) | `state`, `events`, `shop`, `map_geometry`, `rounds`, `bloons`, `projectiles`, `threats`, `tower_detail`, `abilities`, `hero`, `placements` | Inputs and legality checks |
| Decisions (12) | `place`, `upgrade`, `tower_action`, `aim`, `aim_path`, `cursor`, `remove_obstacle`, `ability`, `item`, `spell`, `gizmo`, `game_action` | Some wrappers expand into several operations |
| Planning and scheduling (7) | `find_placements`, `priority`, `play_until`, `wait_for`, `micro`, `micro_status`, `micro_cancel` | Helpers and timed control |
| Options and recovery (3) | `set_option`, `acknowledge_popup`, `retry_last_round` | Driver only |
| Multiplayer (13) | `coop_cash`, `resolve_cash`, `lobby_state`, `lobby_ready`, `lobby_action`, `lobby_connect`, `emotes`, `emote`, `chat_status`, `chat_probe`, `chat_pair`, `chat_read`, `chat_send` | Excluded from solo training |
| Archives (3) | `messageboards`, `read_messageboard`, `export_messageboard` | Excluded |

### Action encoding

Use pipe operation names for policy actions. Inject the current match token in the adapter. Keep session IDs, UI text and confirmation tokens out of learned features. The 14 scheduled op names come from `MicroStep` and [Timeline.cs](https://github.com/kaibi-dev/btd6-mcp/blob/ea908c9bf84851ca58d1c22b2dc25003daefb7f4/mod/Timeline.cs). The five starred rows are also direct decisions in both environments.

| Op | Parameters | MCP equivalent |
| --- | --- | --- |
| `start` * | none | `game_action("start")` |
| `place` * | shop tower ID, x, y | `place` |
| `upgrade` * | tower instance ID, path 0–2 | `upgrade` |
| `target` * | tower ID, previous boolean | `tower_action("target")`. `priority` cycles and checks exact IDs. |
| `sell` * | tower ID | `tower_action("sell")` |
| `level` | hero tower ID | `tower_action("level")` |
| `collect` | optional bank ID | `tower_action("collect")` for one bank or `game_action("collect")` for all |
| `aim` | tower ID with x,y or ordered points | `aim` or `aim_path` |
| `cursor` | x,y | `cursor` |
| `ability` | ability ID, optional target tower and/or points | `ability` |
| `remove` | obstacle ID | `remove_obstacle` |
| `gizmo` | map object ID | `gizmo` |
| `item` | item name, x,y | `item` |
| `spell` | spell name | `spell` |

The adapter sends micro plans through [bridge.py](https://github.com/kaibi-dev/btd6-mcp/blob/ea908c9bf84851ca58d1c22b2dc25003daefb7f4/bridge.py). It checks plan length and op names. The mod validates arguments and performs the actual checks in [Actions.cs](https://github.com/kaibi-dev/btd6-mcp/blob/ea908c9bf84851ca58d1c22b2dc25003daefb7f4/mod/Actions.cs) and [Tactics.cs](https://github.com/kaibi-dev/btd6-mcp/blob/ea908c9bf84851ca58d1c22b2dc25003daefb7f4/mod/Tactics.cs). Python MCP convenience functions and Pydantic validation are bypassed. A new tower's ID arrives after placement. Split the plan before referencing that ID. The first baseline proposes only place, upgrade and start. The broader action interface allows hand-authored tests before adding new policy outputs.

### Timing and evidence

- [RoundState.cs](https://github.com/kaibi-dev/btd6-mcp/blob/ea908c9bf84851ca58d1c22b2dc25003daefb7f4/mod/RoundState.cs) uses one-based rounds. Idle reports the upcoming round and frame zero. Tick spans rounds. Terminal state can be inactive, so test the outcome first.
- [Agent.cs](https://github.com/kaibi-dev/btd6-mcp/blob/ea908c9bf84851ca58d1c22b2dc25003daefb7f4/mod/Agent.cs) calls `RunMicro` before processing a queued pipe request in `OnUpdate`. [Micro.cs](https://github.com/kaibi-dev/btd6-mcp/blob/ea908c9bf84851ca58d1c22b2dc25003daefb7f4/mod/Micro.cs) and Timeline submit at most one eligible step per check. Round, frame and delay gates are lower bounds. A fast game can skip past a requested frame. A positive delay while idle can stall on a stationary clock. Use an external wall-time watchdog.
- A plan contains 1–128 steps. After timing gates, optional minimum cash, enemy presence and ability readiness gates can wait for up to the configured timeout in simulation ticks, default 600. The server ends a completed plan with `submitted`. Verify effects separately.
- A direct `step` checks the requested change in a later state. It never resends a missing acknowledgement. The event queue holds 256 process-wide entries. For future timed traces, scope events to the match and sequence, mark gaps, and record requested frame, actual submit tick and observed effect separately. The current adapter checks state only. It assumes exclusive control.
- [Observation.cs](https://github.com/kaibi-dev/btd6-mcp/blob/ea908c9bf84851ca58d1c22b2dc25003daefb7f4/mod/Observation.cs) provides up to 500 live entities per page, 20 rounds per preview, and current available cash separately from cash. [planning.py](https://github.com/kaibi-dev/btd6-mcp/blob/ea908c9bf84851ca58d1c22b2dc25003daefb7f4/planning.py) ranks placement by length in range. This ignores walls, attack patterns and lane importance. A placement query validates up to 256 points. The game rechecks affordability and legality when a purchase is submitted.

## Patch and map protocol

1. **Keep three identifiers separate.** Record the game build, mod/protocol build and experiment schema. The current adapter accepts an operator-supplied game build. First proposed change in the sibling is to expose a verified game build in state and a capability list. Pin tool commit, policy revision, run settings, mode, difficulty, hero, knowledge, unlocks, speed and starting observation for benchmark runs. Mark unobserved settings unknown. A changed version label alone cannot change installed behavior.
2. **Index maps by provenance.** Keep an immutable map identity and revision, source memberships, parent/remix family, collection date and split in a scenario manifest. A custom map may also belong to Maplist. Avoid double counting it. Capture geometry separately for each run. Its hash can change when obstacles, object IDs or active paths change, so it is insufficient as a permanent identity.
3. **Separate launch from play.** `MenuAction` in Agent.cs searches `StandardMaps` and checks unlocks and saves. The current adapter only attaches. For base automation, use an unlocked unsaved standard map and check the returned identity. The companion's `maplist_maps` and `maplist_play` use online services to select and launch current Maplist entries in solo Hard CHIMPS. They are outside the offline simulation. For other custom maps, check the loaded code, paths and valid placements. Track unsupported cases explicitly.
4. **Measure agreement by observables.** First repeat a fixed opening on the same build and settings. Compare legal placements, costs, IDs mapped by creation order, tiers, lives, shield, cash, per-tower damage and terminal outcome at idle boundaries. Record the earliest differing field and round. Measure timing jitter separately. Keep crash, timeout, unexpected popup, retry and match changes distinct from defeat. Hold out old-build traces when evaluating a patch transition.

## Small model and evaluation sequence

**Start with a candidate ranker.** Enumerate affordable offers, a set of confirmed placement points and a wait action. Store candidate sets alongside the action actually taken. Use a shared small network over candidate features and pooled lane and tower features. Encode cash remaining after purchase, lane coverage by relevant enemy type, path progress, overlap with other towers, terrain, upgrade deltas and upcoming demand. Transform coordinates consistently with geometry. Use instance IDs only to execute the chosen action. Exclude map names and outcome fields from model inputs.

**Get useful labels cheaply.** First compare the simple baseline, waiting for savings, and opening search on original layouts. The winning fraction of continuations is policy-dependent. A failed rollout does not prove an opening cannot win. For BTD6, collect consented solo demonstration decisions and outcomes through the game-backed adapter. Retain failed attempts. Train on observed choices and calibrated value estimates. Evaluate chosen actions in the game before drawing transfer conclusions. Add tactical plans only after the round-level benchmark is stable.

**Measure generalization.** Split by map family before generating examples. Hold out entire base layouts, an immutable Maplist selection and unseen custom families. Reserve a later patch for temporal evaluation. Report first-attempt win rate per map and macro-average per source, paired against the same baseline. Break out invalid actions, interruptions, decision latency, spend, lives and round reached. Report coverage and failures alongside conditional win rates. Keep retries and best-of-many search results separate from first attempts. Use equal wall-time or rollout budgets for search comparisons.
