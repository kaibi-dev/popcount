# Contributing to Popcount

Use Zig 0.17.1. Run `zig build -Ddev` during development or `zig build` for optimized measurements. Both emit the executable and library into `zig-out`. `zig build cli` and `zig build lib` select one target.

## Check a change

The default development check uses Zig alone. It checks formatting, packs a fixture, replays decisions, exports labels, runs a batch and probes upgrades. Zig caches successful checks and tracks their input files. Choose a catalog and optional family for a larger or more focused sweep. Use the recording option to import and verify the local Logs evidence.

```powershell
zig build check -Ddev
zig build check -Ddev '-Dcatalog=runs/resort.pcat' '-Dfamily=DartMonkey'
zig build check '-Dcatalog=runs/resort.pcat' '-Drecording=runs/calibration/logs-medium' --summary all
```

For uncached output or timing, run the executable directly. `zig build -Ddev` builds both the development library and CLI. `zig build cli -Ddev` only builds the executable.

```powershell
zig build -Ddev
.\zig-out\popcount-dev.exe sweep runs/resort.pcat DartMonkey
.\zig-out\popcount-dev.exe bench runs/resort.pcat 4
```

The companion client and viewer have a separate Zig target. The protocol check stays offline. The final command reads the sibling MCP source as text. Use `--tool` to choose the checkout when more than one exists.

```powershell
zig build tools check-tools -Ddev
.\zig-out\popcount-tools-dev.exe audit --tool ..\btd6-tool
```

For a change to a recovered game model, use the [source and projection checks](CALIBRATION.md#compare-models-without-gameplay) on a saved observer export. Rebuild any local catalog after changing its input graph, and repack after a PCAT revision.

## Behavior changes

- Implement runtime behavior in `native/`. Keep extraction of names, references and static parameters in the asset compiler. Document the source build, class, method and RVA for ambiguous behavior. See [the design notes](DESIGN.md) and [local reference workflow](GHIDRA.md).
- Prefer a recorded divergence or an end-to-end scenario exercising the changed behavior. Preserve action order, random draws, seed and the first differing tick. Run focused checks during edits, then a full sweep and independent replay when the change is ready.
- Bump the PCAT version when the serialized layout changes. Update [the public C interface](include/popcount.h), Zig exports and adapter together for an ABI change. Exercise the shared library from a separate caller.
- Report catalog loading and simulation time separately. Include build mode, map, difficulty, mode, seed, batch size and CPU. Keep synthetic, simulated and observed results separate.
- Keep game binaries, decompilation output, personal traces, build artifacts and local catalogs outside commits. The live adapter is opt-in. Inspect the sibling protocol with `popcount-tools audit` before a new capture.
