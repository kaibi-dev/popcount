# Popcount

Popcount is a standalone, cross-platform Zig simulation engine for BTD6 (targeting Steam build `27219645`, game `58.2`). It compiles game assets into self-contained `.pcat` catalogs and runs deterministic offline solo simulations via CLI and C ABI (`include/popcount.h`).

[Architecture & Refactor Plan](ARCHITECTURE.md) · [Current Status & Parity Gaps](STATUS.md) · [Build & Contributing](CONTRIBUTING.md) · [Catalog Assembly](CATALOG.md) · [Headless Observer](HEADLESS.md) · [Ghidra Workflow](GHIDRA.md) · [Local Tools](TOOLS.md)

## Quick Start

Requires Zig `0.17.1` and Python `3.10+`.

```powershell
# Run the full build, unit test, architecture budget, and parity regression gate
python tools/gate.py

# Fast build + unit tests + architecture checks only
python tools/gate.py --fast

# Include Linux/macOS cross-compilation check
python tools/gate.py --cross
```

### Fixture Smoke Test (No Game Files Required)

```powershell
zig build cli tools check -Ddev
$pc = '.\zig-out\popcount-dev.exe'
& $pc pack examples/observation.json examples/models.json runs/fixture.pcat
& $pc tactical runs/fixture.pcat examples/tactical.json > runs/fixture-trace.json
& $pc verify runs/fixture.pcat runs/fixture-trace.json
```

### Assemble a Game Catalog

```powershell
$game = (Get-Content -Raw btd6_engine_dump/dump-info.json | ConvertFrom-Json).install_dir
& $pc schema btd6_engine_dump $game runs/model.layout
& $pc assemble runs/model.layout $game Cubism runs/cubism.pcat --seed 42 --hero Quincy
```

### Live Browser Simulator & Maplist Importer

```bash
# Play or replay any catalog(s) in runs/ with the top-bar map switcher
./zig-out/popcount-tools view runs --port 8999

# Browse BTD6 Maplist and import custom map share codes offline (no game launch)
python3 tools/maplist.py list --limit 25
python3 tools/maplist.py fetch ZFGLPDU --out-dir runs
```

See [Local Tools](TOOLS.md#live-browser-play--offline-replay) for full keyboard shortcuts, 24-op live controls, and custom map options.
