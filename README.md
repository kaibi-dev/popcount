# Popcount

Popcount is an offline Zig simulation and training-data toolkit for BTD6. It reads a user-supplied engine dump and matching installed assets, compiles solo scenarios, and exposes the same match to the command line and C clients. A packed catalog is self-contained. Simulation, dataset creation and replay work offline with the game closed.

[Build and checks](CONTRIBUTING.md) · [Round 100 runs](ROUND100.md) · [Design](DESIGN.md) · [C interface](include/popcount.h) · [Training inputs](TRAINING.md) · [Local tools](TOOLS.md) · [Calibration](CALIBRATION.md)

## Start with the fixture

Use Zig 0.17.1 and a 64-bit little-endian host. The commands use PowerShell 7 at the project root and fresh output paths. The small included fixture can exercise the whole pipeline without game files.

```powershell
zig build check -Ddev
zig build cli tools -Ddev
$pc = '.\zig-out\popcount-dev.exe'
$tools = '.\zig-out\popcount-tools-dev.exe'
New-Item -ItemType Directory -Force runs | Out-Null
& $pc pack examples/observation.json examples/models.json runs/fixture.pcat
& $pc tactical runs/fixture.pcat examples/tactical.json > runs/fixture-trace.json
& $pc verify runs/fixture.pcat runs/fixture-trace.json
& $pc labels runs/fixture.pcat runs/fixture-trace.json > runs/fixture-rows.jsonl
& $tools view runs/fixture.pcat runs/fixture-trace.json --out runs/fixture-frames.json
```

Omit `--out` on the last command to serve the interactive replay viewer on loopback. For optimized measurements, `zig build` installs the simulator and shared library. `zig build tools` installs the companion client. Release filenames omit `-dev`.

## Assemble a game scenario

The reference is Steam build 27219645. Reuse the layout for other maps on the same build. `--export` saves the intermediate snapshot and models for inspection and repacking. Keep dumps, game data, traces and derived catalogs local.

```powershell
$game = (Get-Content -Raw btd6_engine_dump/dump-info.json | ConvertFrom-Json).install_dir
$layout = 'runs/model.layout'
$cat = 'runs/resort.pcat'
& $pc schema btd6_engine_dump $game $layout
& $pc assemble $layout $game Resort $cat --seed 42 --hero Quincy --export runs/resort
& $pc inspect $cat
& $pc coverage $cat
& $pc sweep $cat DartMonkey --policy --jobs 4
```

For more options see [game data](CATALOG.md), [maps](MAPS.md), [heroes](HEROES.md), [knowledge and unlocks](KNOWLEDGE.md), and [powers](POWERS.md). To follow a behavior back to the game code use [native evidence](REFERENCE.md) and [Ghidra](GHIDRA.md).

## Generate and verify decisions

```powershell
& $pc plan $cat 42 > runs/plan.json
& $pc verify $cat runs/plan.json
& $pc labels $cat runs/plan.json > runs/plan-rows.jsonl
& $pc bench $cat 12 --jobs 4
& $pc dataset runs/resort-set 42 8 $cat --plan --jobs 4
```

`run` uses the greedy baseline. `plan` considers upgrade sequences. `tactical` accepts a scripted episode. `labels` verifies the entire trace before exporting decisions. Only a terminal episode has a win or loss label. The [training guide](TRAINING.md) covers the batch API, action masks, duplicate trajectories and map holdouts. The current scope ends at verified training data.

## Use the companion

The [optional Zig tools](TOOLS.md) inspect the local btd6-tool or btd6-mcp checkout, capture solo observations, bind map controls and run the viewer. The protocol audit reads declarations as text. It works without launching a game or importing the sibling checkout.

```powershell
& $tools audit --tool ..\btd6-tool
```

With saved files, [compare models and replay observed frames](CALIBRATION.md#compare-models-without-gameplay) entirely offline. The [private host](HEADLESS.md) is a separate optional game-side reference. Using mods can flag an account.

## What the evidence covers

The [fixed parity benchmark](VERIFICATION.md#current-benchmark-score) scores 3,682 round-500 scenarios. Its [optional Python runner](tools/parity_score.py) replays local evidence with the Zig CLI. It reports the share of the plan that passed alongside the pass rate for conclusive attempts. Untested scenarios and incomplete captures cannot earn credit.

All 30 original trace cases and both detailed round 61 recordings pass with rebuilt catalogs. The 30 cases include the four runs that previously diverged in rounds 76 and 99. See [engine behavior parity](ENGINE_PARITY.md) for the current 30-row regression suite, the method inventory and the remaining gaps. The [session handoff](HANDOFF.md) describes the older 19-recording baseline. The [interaction audit](INTERACTIONS.md) and [difficult-map replays](DIFFICULT.md) cover separate offline checks.

| Evidence | Result | Scope |
| --- | --- | --- |
| Recorded observer fields | 2,792,028 field comparisons matched across five captures on Logs, Resort, Tricky Tracks and Cubism | Initial model data, including sampled paths |
| [Private Cubism CHIMPS](CALIBRATION.md#private-chimps-comparison) | Ninja with Dart and Sub with Dart matched through round 10. The upgraded opening matched through round 19. Projectile pierce differs in round 22 | Native repeatability and strict offline comparisons |
| Recorded Logs combat | Four Medium rounds, 16,179 sampled frames, 32 weapon fires | Actions, movement, shots, resources and observed timings within that recording |
| [Round 100 and beyond](ROUND100.md) | CHIMPS wins on Logs and Cubism. Extended CHIMPS on Logs reached round 131 | Offline, no knowledge, powers, cash grants or extra lives |
| Offline map audit | 91 playable scenes in both Standard and Reverse | Scripted scenarios and routing checks |
| Upgrade sweeps | 1,728 ordinary profiles across 27 families, plus separate hero and paragon probes | Synthetic resources, activations and deterministic branches |

Complete 1:1 gameplay equivalence remains unverified. The five saved exports cover selected model fields and include repeated values across scenarios. Independent evidence for heroes, bosses, map scripts, high-round combat and interactions between many effects remains limited. See [calibration](CALIBRATION.md) for reproduction commands and the distinction between source, projection and gameplay checks.
