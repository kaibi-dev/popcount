# Popcount

[Contributing](CONTRIBUTING.md) · [Engine design](DESIGN.md) · [MIT license](LICENSE) · [Companion MCP project](https://github.com/kaibi-dev/btd6-mcp)

Popcount is an original tower-defense simulator with a Zig hot loop and a Python reference. Simulation, branching, replay, benchmarking and search run locally with no game, mod, sibling repository, server or network. Two maps and two patch versions are included. The rules are synthetic and the scores establish no BTD6 fidelity.

Upgrading an existing checkout? Rebuild with `python -m popcount build` and switch Python imports to `popcount`. Earlier replay files still work with the corresponding layout and rules.

## Watch a run or play it yourself

Run `python -m popcount view` from this checkout with Python 3.11+. This opens the viewer in a browser. It works offline with the Python reference engine and does not require Zig. Stop the loopback server with Ctrl+C.

- Choose a demo from the map menu, use **Open run** for a saved JSON trace, or launch with `python -m popcount view runs/best.json`.
- Drag the timeline. Space plays or pauses. Left and right move between decisions. Comma and period step through frames, including purchases that share a simulation tick.
- Click a tower for its range and stats. **Prism** is an original long-range tower with a single instant hit of 5 damage every 17 ticks within 52 units. **Chime** deals 2 damage every 10 ticks within 28 units. These are base stats for the included rules. The beam is a visual indicator of a hit.
- **Play from here** restores the selected decision. During a wave or at the result screen, it restores the setup before that wave. **New game** starts at the initial state. Choose a tower in the shop and click the map to build, or select an existing tower to upgrade, cycle targets or sell.
- **Export** downloads the active run, including incomplete branches. Export before returning to the original replay, changing maps or closing the tab. Reopen a partial trace in the viewer to continue. Command-line replay checks complete episodes.
- For a scored example, select **Place Prism** and open **Policy**. Hover an alternative to preview it or click to play that choice from the preceding state. The demo uses the greedy baseline. The viewer displays recorded scores, probabilities, value estimates and other [optional policy metadata](DESIGN.md#viewer-and-policy-traces) when present.

The viewer recognizes the four bundled map and patch combinations automatically. For your own scenarios supply matching `--layout`, `--rules` and optional `--patch` files. Use `--no-open` to print the address without launching a tab and `--port` to choose a local port.

## Build and verify

**Start here** with Python 3.11+ and Zig 0.17.1. The build uses the installed compiler and has no package downloads. Once built, the shared library only needs Python's standard library to run the CLI.

```powershell
python -m popcount build
python -m popcount demo
python -m popcount bench --layout examples/terrace.json --compare
python -m popcount run --engine zig --layout examples/terrace.json --search --out runs/best.json
python -m popcount run --engine python --layout examples/terrace.json --replay runs/best.json
zig test native/popcount.zig
python -m unittest discover -s tests -v
```

`run` and `demo` use Zig automatically if the local binary is current. Otherwise they report the Python fallback. Pass `--engine zig` to require the native library. Build before running tests to include native comparisons. Trace and snapshot writers refuse to overwrite files.

## Measured throughput

Single-thread measurements on the local Ryzen 5 5600X under Windows, with Zig 0.17.1 in fast mode and Python 3.13.17. Results vary with CPU load.

| Scenario | Openings | Warm batch | Full Zig search | Python search | Full speedup |
| --- | ---: | ---: | ---: | ---: | ---: |
| Terrace, popcount-1 | 191 | 0.922 ms | 10.391 ms | 654.537 ms | 63× |
| Courtyard, popcount-2 | 235 | 0.823 ms | 8.337 ms | 483.448 ms | 58× |

Warm timing takes the median of 201 runs over precomputed trajectories and legal sites, including the batch call and output allocation. The full search medians include constructing the environment, choosing a winner and returning its trace, over seven native and three Python runs. Timing excludes CLI startup, reading JSON, writing traces and model inference. Speedup includes policy precomputation and avoiding per-branch trace construction. These are tiny three-wave scenarios.

For repeated experiments, retain a compiled batch and consume scores in input order.

```python
from popcount.local import read, ruleset
from popcount.native import OpeningBatch, ZigPopcount

env = ZigPopcount(ruleset("examples/rules.json"), read("examples/terrace.json"))
batch = OpeningBatch(env)
results = batch.evaluate()
best = max(range(len(results)), key=lambda i: results[i].score())
print(batch.actions[best], results[best].score())
```

The policy is fixed after the first action. Repeating an identical deterministic batch gives the same results. For another policy use `ZigPopcount.step(action)` at each decision. It runs whole waves in Zig and handles idle decisions in Python.

## What the experiment shows

| Synthetic layout | Rules | Greedy result | Lives | Ticks |
| --- | --- | --- | ---: | ---: |
| Courtyard | popcount-1 | Victory | 3 | 780 |
| Courtyard | popcount-2 | Victory | 5 | 635 |
| Terrace | popcount-1 | Defeat | 0 | 939 |
| Terrace | popcount-2 | Victory | 5 | 704 |

The policy ranks a 12-unit placement grid by nearby track samples per unit cost. At later decisions it takes the first affordable upgrade before looking for another placement. On Terrace, the initial Prism costs 46 in popcount-1 and 41 in popcount-2. The first wave leaves 23 or 28 cash respectively. The 27-cost damage upgrade becomes available a wave earlier under popcount-2.

`--search` branches once per opening, including waiting, and runs the same greedy continuation on each branch. On Terrace with popcount-1, 19 of 191 choices win. Chime at (24, 24) finishes with four lives. The ranking uses victory, round reached, remaining lives and cash in that order. This is a search over one decision on a finite grid. Other positions, target changes and continuation policies could improve it.

## Running local experiments

- Edit a copy of [the layout](examples/courtyard.json) to change bounds and ordered polylines. Wave groups address lanes by zero-based index. Use `--layout` to select a file.
- [Rules](examples/rules.json) supply the economy, towers, upgrades and waves. Use `--rules` for a complete alternative. Use `--patch examples/rebalance.json` for a delta. The declared parent must match. Dictionaries merge existing keys and arrays replace whole arrays. Use the same arguments when replaying.
- [Popcount](popcount/local.py) advances arrivals, tower hits in insertion order, movement and exits. A tie goes to the earlier arrival. Towers fire instantly and have individual cooldowns. Geometry uses floating-point line segments, a fixed placement radius and a track exclusion distance. The current rules omit terrain, status effects and projectiles. Simulation time pauses between waves.
- `apply({"op":"start"})` followed by `advance()` steps one tick at a time. `fork()` copies the entire local state, including pending arrivals. `step({"op":"start"})` runs to the next decision or terminal state.
- [Episode traces](popcount/episodes.py) include rule and map hashes, a versioned backend, the initial summary, actions and results. Replay checks every recorded boundary, including the tick, and stops on the first divergence. These checks cover observed state at decisions. They do not prove internal equivalence between ticks.

## Optional interface tools

The offline engine never imports the live adapter. `python -m popcount audit` reads [the sibling MCP server](https://github.com/kaibi-dev/btd6-mcp/blob/ea908c9bf84851ca58d1c22b2dc25003daefb7f4/agent_mcp.py) as syntax, prints signatures and checks for changes to the scheduler operation set. Pass `--tool PATH` if the checkout lives elsewhere.

The optional tools recognize either `btd6-mcp` or `btd6-tool` next to this checkout. If both exist, select one with `--tool PATH`. Capture loads that checkout's `bridge.py` as Python code. Use only a checkout you trust.

With a compatible BloonsAgent already running on Windows, attach to a solo match between rounds with auto-start off, no menu or popup, no armed plan and the clock unpaused. Use the actual build and map revision for the two placeholders.

```powershell
python -m popcount capture --source base --patch "<game-build>" --revision "<map-revision>" --out runs/observation.json
```

The command reads full state, terrain and paths, shop and up to three upcoming rounds. It rechecks the decision before saving. It never starts a game or submits a move. The operator supplies the game build because the mod reports its own version. The source can also be `maplist` or `custom` for an already loaded compatible match. A label does not load a map or verify its origin. Snapshots include `customMapCode` when the companion supplies it. On older builds include the map code in the revision field. Live snapshots are partial observations and cannot restore a match.

The [Python adapter](popcount/live.py) defaults to read-only. A deliberate `Live(..., allow_actions=True)` enables five between-round decisions and an explicit one-shot micro plan. Use a single controller. A failed submission, timeout or changed match invalidates the trajectory. Inspect state before continuing. A timeout does not stop the game. A submitted micro plan can keep running independently. Check `plan_status()` and cancel by plan ID if needed. Reattach after resolving a plan.

See [the interface review and experiment plan](DESIGN.md) for the full action mapping, fidelity limits, patch strategy and proposed learning protocol. The live adapter has mock transport coverage. No live match results are claimed.
