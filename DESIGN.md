# Experiment design and btd6-mcp review

## Offline architecture

The primary runtime is offline. Use a sequence of idle decisions with each round treated as one transition. There is no wall clock in the simulation. The sibling tool is an interface reference. Its [project file](https://github.com/kaibi-dev/btd6-mcp/blob/ea908c9bf84851ca58d1c22b2dc25003daefb7f4/mod/BloonsAgent.csproj) links Il2CppInterop and generated Il2CppAssemblies. The C# mod alone does not establish a Mono game build. Game assemblies and extracted game data are absent from the build.

1. [The compiler](popcount/native.py) loads the same JSON layouts and patched rules as the reference. It validates native integer fields and builds immutable wave schedules, upgrade chains and one sampled trajectory per distinct lane and speed. Equal-frame arrivals preserve the reference's order. Forks share compiled data.
2. [The Zig kernel](native/popcount.zig) uses contiguous caller-owned buffers. Enemy age indexes position directly. The scheduler jumps to the earliest possible shot, arrival or exit. A ready tower with no target checks again next tick. Deaths and exits trigger stable compaction to preserve tie order. Each wave starts with the previous wave's absolute cooldowns.
3. `popcount_wave` advances a decision-driven policy by one wave. `popcount_batch` scores a whole list of openings with a fixed greedy continuation. Static terrain and coverage are computed once, with affordability and tower overlap checked at decision time. A single branch produces the detailed winning trace. Neither kernel allocates, invokes Python or uses a game process.
4. [The Python reference](popcount/local.py) supports tick stepping, mid-wave debugging and replay. The decision trace version describes the rules, so a Zig trace replays through Python. [Differential tests](tests/test_native.py) cover 852 opening outcomes across two maps and two rule versions. They compare tick, round, outcome, cash and lives for every opening, plus complete observations in dedicated action tests. This is equivalence evidence for these scenarios only.

**Current constraints.** The native batch starts from a fresh scenario and allows 256 decisions. Wave schedules allow 65,536 arrivals per wave and a million ticks per unique trajectory. Each cached sample uses 24 bytes before compiler overhead. The original rules use integer damage, HP, cooldowns and currency. Geometry uses double precision. Squared-distance comparisons can differ from the Python distance function at floating-point boundaries. Persist a failing layout, patch and action prefix as a regression case before changing the reference. No arbitrary game mechanics, real map catalog or game-specific rules are included.

## Viewer and policy traces

[The viewer](popcount/viewer.py) reconstructs the run with the same Python engine used for parity tests. Each recorded decision has a separate boundary, including instant actions at the same tick. Frames store visible positions, hits, lives and cash for playback. The board draws them without running a second simulation. Shot effects persist briefly on the canvas.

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

The server binds only to IPv4 loopback. It serves a fixed list of assets, the initially selected run and a JSON endpoint. Browser requests cannot supply filesystem paths. Load trusted scenario files from the CLI. Imported JSON requests are limited to 4 MiB. The viewer supports 256 decisions, 30,000 frames and 250,000 combined unit and hit samples. These limits do not apply to the simulation kernel.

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

**Next offline acceptance test.** Add a held-out layout family and longer, denser original waves. Compare action legality, terminal outcomes and tower counters with the Python reference, then report throughput, peak memory and decision latency separately for scenario compilation, warm rollout and model inference. Extend the native batch interface to accept policy-selected actions at each boundary before training a general decision model. Keep any later real-game evaluation separate from the training runtime.
