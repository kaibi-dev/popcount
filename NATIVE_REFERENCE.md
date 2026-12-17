# Offline native reference experiments

Build 27219645, game 58.2, observer 0.3.5. Use one private simulation per isolated game process. Keep the Unity thread as the owner. For full recordings, start with the optimized Zig tools client and 1,024 ticks per page. This won most paired tests. For decisions alone try 4,096 ticks per request. Neither is a universal speed limit.

## Running a queue

Use [the offline launch and template procedure](HEADLESS.md) with `-Headless -OfflineTests`. Verify offline confirmation in the log, a fresh unsaved solo map, the original idle snapshot and a ready host at the menu. Leave the visible game idle. Use a dedicated local directory under ignored `runs/`. Keep captures, plans, credentials and templates local. Never share a mailbox with another controller. A runner lock coordinates copies of this script only. Never resubmit an unacknowledged action.

Build with `zig build tools`. PowerShell 7.4 or newer reads a local manifest like this one, with paths relative to its directory. Use the actual session value from the chosen host.json. The same scenario name means the same program and initial conditions.

```json
{
  "schema": 1,
  "workers": [
    {"name":"solo","host":"host-directory","session":"replace-from-host","snapshot":"idle.json"}
  ],
  "jobs": [
    {"worker":"solo","scenario":"opening","program":"opening.json","batch":1024,"page":0},
    {"worker":"solo","scenario":"opening","program":"opening.json","batch":4096,"page":1024,"limit":55000},
    {"worker":"solo","scenario":"other","program":"other.json","batch":4096,"page":0},
    {"worker":"solo","scenario":"opening","program":"opening.json","batch":1024,"page":256,"limit":55000}
  ]
}
```

```powershell
$dest = "runs/reference-$([guid]::NewGuid().ToString('N'))"
./tools/Reference.ps1 -Manifest runs/local/queue.json -Tools ./zig-out/popcount-tools.exe -Output $dest
./tools/CompareReference.ps1 -Directory $dest
```

The second command also works after game exit. The runner creates a new directory, pins process start time, PID and session, fingerprints snapshot, program, tool and installed DLL, then serializes work per worker. The plan records paths and hashes. Retain those files for reproduction. Workers have separate queues and output indices. Failure stops that queue. Inspect the job log, response and pending request before doing anything else. It neither starts nor kills games.

Each program runs from a new private reset. Page zero uses the unrecorded path. A positive page requires a total recording limit in ticks. The host can return a shorter page after 16,000 entity samples. The client streams events in order to a staged file. A deliberate 10-tick limit aborted with TickLimit, released the simulation and published neither trace nor frames. A duplicate lease was rejected before submission.

For a single program use `headless --session DIR --snapshot IDLE --program PROGRAM --out TRACE --profile --batch 4096`. Add `--frames FILE --page 1024 --record-limit 55000` for frame evidence. Batch accepts 1–4,096 and defaults to 1,024. Page accepts 1–1,024 and defaults to 128. Traced starts use pages. Profiling requires offline mode and profileVersion 1. The previous defaults remain usable for ordinary replay.

The first job per scenario supplies the decision baseline. The first recorded job supplies the frame baseline. Require at least two of each kind for the respective repeat claim. Compare scenario metadata apart from worker session, initial checks and state, every action and resulting state, terminal fields and both non-consuming RNG peeks at reset and every decision. Multiple actions can share a tick. Hash the actual ordered JSONL including native IDs. If files disagree, stream to the first different line and tick. A changed copy of a frame was caught at line 2 tick 1. A repeated digest cannot establish correctness of the engine itself. Keep these native checks separate from [strict Zig comparisons](MIGRATION.md).

## Measurements

Local results are under `runs/parity-22676/revision-1797211355503/measure/`. An offline rerun checked 34 jobs from q2 through q9, grouped within each queue. The single Dart controls in some queues supplied reset variation. Their presence alone does not verify repetition. The table gives individual runs on a Ryzen 5 5600X. Game startup and template capture are outside the wall clock. Stopwatch measurements are nested. Divide by the reported frequency. Simulate surrounds the synchronous bridge call, including required patches and any enabled fire callback. Tick loop includes clock checks and draining transient outputs. Trace includes ticks and frame capture. Dispatch includes initialization, checks and action handling. Encode and publish measure host response serialization and file replacement separately. Requests count through the last decision, excluding the metrics query and release. Wall time includes the CLI, IPC, client decoding and output. No recording collectors run in the decision-only measurements.

| Queue and workload | Batch or page | Ticks | Calls | Simulate s | Wall s | Wall ticks/s |
|---|---:|---:|---:|---:|---:|---:|
| q3 Cubism through 36, dev | batch 4096 | 42,950 | 49 | 2.288 | 4.088 | 10,506 |
| q4 same, optimized | batch 4096 | 42,950 | 49 | 2.603 | 4.859 | 8,840 |
| q4 recorded | page 256 | 42,950 | 266 | 2.400 | 12.215 | 3,516 |
| q4 recorded | page 1024 | 42,950 | 141 | 2.344 | 9.583 | 4,482 |
| q5 Cubism victory | batch 1024 | 201,224 | 370 | 31.087 | 39.836 | 5,051 |
| q5 Cubism victory | batch 4096 | 201,224 | 153 | 32.304 | 37.454 | 5,373 |
| q6 Logs through 42 | batch 4096 | 62,546 | 59 | 3.925 | 5.768 | 10,844 |
| q6 recorded | page 256 | 62,546 | 356 | 4.968 | 21.138 | 2,959 |
| q6 recorded | page 1024 | 62,546 | 182 | 4.715 | 17.244 | 3,627 |

- q2 varied batch size, page size and reset order on Cubism seed 590771201. An opening through 10 took 10,189 ticks. Batch 256 needed 57 calls and reached 3,619 wall ticks/s. Batch 4096 needed 14 and reached 5,855–7,186. Best observed unrecorded bridge rate was about 22,295 ticks/s. A Dart-only defeat at tick 2,948 separated repeats. The unprofiled recorded control and profiled opening had identical bytes.
- Through round 36, all four q3/q4 recordings matched, with 42,919 frames and 1,472 fires. The dev client took 24.845 s and 20.260 s for the same page sizes. Optimized q4 at 1024 spent 0.249 s initializing, 2.401 s in tick loops, 4.586 s in trace, 4.872 s in dispatch, 0.428 s encoding and 0.170 s publishing 44,439,049 response bytes. The client and wait time matter. Avoid a mailbox exchange per tick.
- Full Cubism repeated all 138 decisions, outcomes and RNG samples across an intervening defeat. The 4096 run actually reached that batch size. The unrecorded bridge sustained 6,229–6,473 ticks/s across the two full games. No full-length frame equality claim follows from these runs. Game CPU time was 43.0 and 52.3 s respectively for batches 4096 and 1024. Working set at completion was about 2.0–2.1 GB. Cold start to offline confirmation took about a minute including title wait. Reuse the armed host.
- Logs seed 180861469 matched all 50 decisions. Both q6 recordings contained 62,509 frames, 1,614 fires, 570,352 bloon and 300,911 shot samples. Their SHA-256 was `09e723189255923af153390ab85510cd2e1b826f1fa270fd32e6d12bcc75ed50`. These results describe one process. Timing variation includes normal system load.

Later queues ran while offline Zig development continued. In q7 the two Logs through 46 recordings matched all 68,705 frames, taking 21.82 s at page 1024 and 24.17 s at 256. In q8 both Village placement tests matched all 32,640 frames. In q9 the Logs through 50 repeats matched all 79,221 frames but the 1024-page run took 50.06 s versus 34.99 s at 256. Simulate time alone varied from 12.63 s to 8.16 s under concurrent local load. Avoid treating that pair as a page-size effect. Compare matched repeated workloads and report contention.

## Isolation findings

The local dump and Ghidra exports distinguish simulation-owned state from process-owned state.

1. SimulationTestUtilities.CreateSimulation (beda70) constructs UnityToSimulation in test mode, initializes the round set, signals game initialization on the messaging system, calls MatchReady and SetCallbacks, and disables XP. Simulation construction (bfda40) and initialization (bf43f0) provide local clocks, process state and synchronized and unsynchronized RNGs. The observer already batches Simulate (bf99d0) synchronously without a Unity frame per tick. Keep the required callbacks and per-tick drains. A batch still occupies the Unity thread.
2. FactoryFactory.typeInfo and StaticRootObjectTypeInfoWithFactoryCache<T>.info are static. GetFactory (1bcfcd0) and GetRaw (1bcfd40) reach shared type state. The referenced factories contain mutable active LockLists and pools. Flush (12e0580) and Clear (12e0270) walk the registry. Simulation.Delete (beff10) calls through to clearing active and pooled objects (1ea9910). Repeated resets also observed the same Bloon active-list pointer. Pointer reuse alone would be inconclusive.
3. Static instance counts, Targetting.tempTargetList, global messaging, display and player callbacks and process-wide Harmony patches need their own ownership audit. Thread-local observer guards do not separate factory storage. Even alternating live instances on the main thread risks clearing another simulation. Keep a single live instance until construction, ticking and destruction can all be isolated. Replacing registries or suppressing callbacks would alter the reference.
4. Separate processes would isolate these managed and native statics. This installation still shares a Steam profile, player data, mod directory and startup markers. BloonsAgent.v1 is a fixed current-user pipe with no worker selector. Multiple listeners could receive the wrong live command. Separate mailbox directories alone cannot protect the account or saves. No second game was launched. The runner accepts distinct already isolated offline hosts but cannot provision that isolation. Concurrent throughput and cross-process equivalence remain unmeasured.

Before using multiple workers, require independent writable state and unambiguous routing for each host. Collect serial A/B/A and B/A/B controls, then repeat simultaneously with distinct seeds and reversed worker assignment. Compare the same scenario across workers, including every recorded byte, reset, termination and RNG sample. Measure total ticks over elapsed queue time, per-process CPU, peak memory and launch costs. Reject any divergence before considering speedup. Keep the single-host path available throughout.
