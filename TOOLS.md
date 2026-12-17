# Optional local tools

The Zig executable `popcount-tools` contains the BloonsAgent client, private host client, browser replay server, and reference utilities. The simulator and library build independently. No Python interpreter, package manager or running MCP server is required.

```powershell
zig build cli tools check-tools -Ddev
$pc = '.\zig-out\popcount-dev.exe'
$tools = '.\zig-out\popcount-tools-dev.exe'
& $tools --help
```

Omit `-Ddev` for optimized release builds named `popcount.exe` and `popcount-tools.exe`. Only `tools` installs the optional executable. `check-tools` exercises capture, map binding and browser replay against local fixtures. It never connects to the game.

## Offline replay

```powershell
& $pc pack examples/observation.json examples/models.json runs/view.pcat
& $pc tactical runs/view.pcat examples/tactical.json > runs/episode.json
& $pc verify runs/view.pcat runs/episode.json
& $tools view runs/view.pcat runs/episode.json --out runs/pictures.json
& $tools view runs/view.pcat runs/episode.json
```

With `--out`, the tool writes a new JSON file with frames, decisions and sample indices, then exits. Without it, the viewer prints a loopback URL. Open it manually and stop the server with Ctrl+C. `--port N` selects a fixed port. The server embeds the four web assets, checks Host and Origin, and accepts at most 4 MiB per request. It cannot open paths from browser input or access the live adapters.

Omit the trace to inspect greedy play. Import a complete `run`, `plan` or `tactical` trace against the same catalog. Native traces pass through the simulator's verifier. The browser exports an inspectable trace for reopening and branching here. Each edit creates a fresh match and checks every retained boundary. When reviewing a timed action mid-wave, take over at the preceding idle decision. The shop uses the simulator's affordable positions and site prices. Display coordinates are rounded to three decimal places. The viewer accepts at most 512 decisions and thins long runs while retaining each decision boundary. Use `compare` or `verify` for numerical evidence.

## Dump and model inspection

```powershell
& $tools symbols --namespace Simulation
& $tools decompile --show Bank.PayInterest
& $tools decompile --namespace Models --list LightningModel
```

The [Ghidra guide](GHIDRA.md) covers preparing a fresh cache and resolving metadata operands. Reading a prepared cache only needs this executable. A fresh export uses the existing .NET metadata reader, Ghidra and its JDK.

For numeric checks use the [offline model audit](CALIBRATION.md#compare-models-without-gameplay). It compares installed data with a saved observer export. [Controlled solo waves](CALIBRATION.md#controlled-solo-waves) can exercise particular bloon variants in the same simulation used for training.

## Companion compatibility

```powershell
& $tools audit --tool ..\btd6-tool
```

The [static audit](native/bridge/audit.zig) reads the local `agent_mcp.py` declarations as text. It reports signatures, an interface hash, differences in `MicroStep.op` and missing or additional field names in `field_drift`. It never imports or executes the checkout. Omit `--tool` when exactly one of `../btd6-tool` or `../btd6-mcp` exists. The checked checkout exposed 59 tool signatures, 14 scheduler operations and 18 step fields. A field or operation mismatch blocks live actions. This check does not verify field types, defaults or game access.

Capture checks each placements reply against the requested `BaseId` and each tower detail against its observed identity, model, tiers, owner and location. It rejects changes in ability observations, speed or round bounds across a capture. When arming a micro plan the acknowledgement must echo its first normalized step as `next`. A mismatched receipt can still mean the companion accepted the plan. Inspect status before sending more commands.

On this machine the Zig client received Windows error 5 when launched from the mapped workspace. Installing the same build under the user's local application directory worked with the same restricted pipe. Keep CurrentUserOnly enabled. Check the actual client before submitting actions.

```powershell
$prefix = Join-Path $env:LOCALAPPDATA 'Popcount'
zig build tools -p $prefix
$tools = Join-Path $prefix 'popcount-tools.exe'
& $tools state
```

`state` is a read-only request and works at the menu. A pipe open failure sends no bytes. See [the experiment report](NATIVE_REFERENCE.md) for the separate private mailbox.

The [Windows client](native/bridge/pipe.zig) talks directly to `\\.\pipe\BloonsAgent.v1`. It frames a UTF-8 JSON request with a little-endian 32-bit byte count, reads the entire response, then sends the one-byte acknowledgement. Requests are bounded at 64 KiB and replies at 32 MiB. The client sends only the designated operation and never resubmits on timeout. The sibling MCP tool remains a separate client.

## Optional solo capture and control

Modded play can flag an account. These commands assume the user has already handled any warnings and selected the intended solo match. The tool does not launch the game, dismiss dialogs, select saves or operate the desktop. Use one controller at a time.

```powershell
& $tools capture --source base --patch 27219645 --revision 27219645 --rounds 60 --all-placements --out runs/idle.json
& $tools live --status
```

Capture is read-only and requires an idle solo match with autoplay off. Use `--placements TOWER` repeatedly for selected grids or `--details` for placed towers. The default preview is three rounds, read in pages of up to twenty. For map lists and custom maps, specify `--source maplist` or `--source custom` and an appropriate `--revision`. The build and revision are operator-supplied. Repeated reads check match identity, recovery count and decision state around the capture.

An idle action file is a JSON array of `place`, `upgrade`, `target`, `sell`, `level` or `start` actions. A timed plan is an array of one to 128 BloonsAgent micro steps. Fields include `round`, `frame`, `delay`, `cash`, `bloon`, `timeout` and ability `wait_ready`. Supply observed runtime IDs. Split a plan when a placement must return a new ID. Try `popcount simulate CATALOG SCRIPT` first for an offline check. The native simulator accepts an array or its richer script envelope, while the companion accepts the steps array.

```powershell
# File-only remapping for a plan containing remove or gizmo
& $tools bind-map runs/export/snapshot.json runs/idle.json runs/steps.json --out runs/bound.json
```

The [binder](native/bridge/binding.zig) checks geometry digests and map identity, then requires a unique same-kind object with matching name, position within 0.01 units on each axis, and current price. It rejects scene-only clicks and ambiguous matches. It translates only map IDs. Tower and ability IDs must already belong to the captured match. Recheck the capture after changing matches or map state.

The following commands affect the visible game. Each requires explicit `--allow-actions` and a successful sibling audit. The two submission forms are alternatives.

```powershell
& $tools live --allow-actions --actions runs/idle-actions.json --source base --patch 27219645 --revision 27219645 --out runs/live-trace.json
& $tools live --allow-actions --micro runs/bound.json --out runs/receipt.json
& $tools live --status
& $tools live --allow-actions --cancel '<plan-id>'
```

The idle controller waits for the specific effect of each submitted action and records a schema 1 trace. A micro submission returns the scheduler receipt. Poll status before taking further control. Canceling stops pending commands only. A timeout, stale attachment or missing acknowledgement can leave commands running. Inspect the current state before acting again.

See [calibration](CALIBRATION.md) for pairing the action trace with independent observer data, and [private simulation](HEADLESS.md) for operating a separately armed headless host. Avoid exposing captures, game data, generated C or local credentials in commits.
