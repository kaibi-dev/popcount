# Reading native simulation functions

The local export is under `runs/ghidra-27219645`. Look up a method by a case-insensitive name fragment, original metadata token, or RVA. The Zig tools executable reads a prepared cache directly. All commands here run from the repository root.

```powershell
zig build tools -Ddev
$tools = '.\zig-out\popcount-tools-dev.exe'
& $tools decompile --list PathMovement
& $tools decompile --show Bank.PayInterest
& $tools decompile --show 0x06003e99
& $tools decompile --show 0x00f40010
& $tools decompile --show 0x0111ee80
& $tools decompile --namespace SimulationTests --show SimulationTestUtilities.CreateSimulation
& $tools decompile --namespace Models --list LightningModel
& $tools decompile --namespace Data --list RoundSet
```

`index.json` maps each original token to the declaring type, Cpp2IL listing, method ordinal, address, and pseudocode file. Files use `c/<eight-digit-lowercase-RVA>.c`. Each header identifies the selected managed methods sharing that entry point. Open the corresponding raw listing in `btd6_engine_dump/raw/cpp2il_isil/IsilDump/Assembly-CSharp/Assets/Scripts/Simulation` to compare the instructions with the recovered control flow.

## Build the cache

Use the build recorded in `btd6_engine_dump/dump-info.json`, the matching local GameAssembly.dll, .NET 10, [Ghidra](https://github.com/NationalSecurityAgency/ghidra) and its supported JDK. The tested Windows setup uses Ghidra 12.2 and a JDK 25 installation in `.dev/decompile`. Other installations can set `GHIDRA_HOME` and `JAVA_HOME` or pass `--ghidra` and `--java`.

```powershell
& $tools decompile Simulation.Simulate Weapon.CalcRateFrames Bank.PayInterest
& $tools decompile --all
& $tools decompile --namespace Models --all
& $tools decompile --namespace Data --all
& $tools decompile --namespace SimulationTests --all
```

Use `--game` and `--dump` to override the input locations. `--out` chooses a dedicated, reusable work directory. The default Simulation directory is `runs/ghidra-27219645`. Other namespaces append their lowercase name, e.g. `runs/ghidra-27219645-models`. A targeted export records progress in `selected.tsv`, then merges its rows into `report.tsv`. A complete export writes `all.tsv` and rebuilds the report. Run one export per work directory. The first run imports the PE as data. Later runs open the project read-only and apply names and types in memory. No game launch, account, telemetry, network service or GUI interaction is involved. The normal simulator has no dependency on Ghidra or the local game binary.

1. [ReadIl2Cpp.cs](tools/ReadIl2Cpp.cs) reads the custom attributes and signatures of the supplied Cpp2IL stubs through a metadata reader. The original token attributes are important because the generated assemblies can use different row numbers.
2. [The Zig input builder](native/bridge/prepare.zig) verifies build hashes, checks the declaring types and ranges against [the listing audit](native/bridge/symbols.zig), and resolves inherited fields. For generic backing fields at offset zero it only accepts offsets supported by recognizable direct getter loads. Windows runtime function records give bounds for non-leaf disassembly.
3. [ExportSimulation.java](tools/ghidra/ExportSimulation.java) limits disassembly to reachable instructions, marks known tail calls, and applies type and field information. The class layouts include virtual method pointers and their method-info arguments for slots recovered from the dump. One [decompiler interface](https://ghidra.re/ghidra_docs/api/ghidra/app/decompiler/DecompInterface.html) processes the selected bodies. The temporary project view is discarded afterward.

Use `& $tools decompile --prepare --all` to regenerate the index and type tables without launching Ghidra. Add `--namespace Models`, `--namespace Data` or `--namespace SimulationTests` to prepare that namespace. Use a separate output directory when testing a fresh export against an existing cache. `& $tools decompile --usage --all` counts resolved PE metadata slots without rebuilding the Ghidra inputs.

## Metadata operands

[The Zig operand decoder](native/bridge/operands.zig) reads the tagged metadata slots in the pinned Windows PE before runtime initialization. It verifies the native type indices against all 31,250 definitions in the supplied metadata. New exports include inline comments beside the raw addresses. To label an existing cache without restarting Ghidra, run `& $tools decompile --annotate --all`. Pass the same `--namespace` as the original export. This step requires the matching binary and metadata.

The complete table contains 115,591 entries. The decoder resolved 60,820 method references, 28,099 string literals, 23,728 class references, 2,008 type references, 932 field references and four data references. Multiple entries can refer to the same method. These are separate from the method counts below.

In `TargetFriendly.<GetTargets>d__4.MoveNext` at RVA `0x0111ee80`, the operand at `0x185680fd8` describes `Enumerable.OrderBy<Tower, int>`. The one at `0x1857299d8` is the string `"GlueGunner"`. This identifies a tier check that could otherwise be mistaken for a generic attack filter. A method descriptor can be a delegate target, a generic context or a parameter to shared code. Confirm how the caller uses it.

## Evidence and limitations

On build 27219645 the audit found 13,825 simulation method definitions, including 244 abstract declarations. Cpp2IL attributes supplied 431 addresses omitted by the CSV. The remaining 13,150 matched the CSV by token, RVA, raw offset and length. The complete run exported 11,101 distinct bodies covering 13,581 concrete entries. All exported headers were checked against the original declaring type and token.

| Namespace | Concrete methods | Distinct bodies | No warning | Warning | Review | Incomplete or failed |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Simulation | 13,581 | 11,101 | 1,209 | 9,848 | 44 | 0 |
| Models | 11,214 | 9,363 | 1,393 | 7,951 | 19 | 0 |
| Data | 4,228 | 2,584 | 298 | 2,252 | 34 | 0 |
| SimulationTests | 224 | 131 | 32 | 96 | 3 | 0 |

The four namespaces cover 29,247 concrete methods at 23,007 distinct addresses after deduplicating cross-namespace stubs. The counts include the successful retry of `ProfileModel.Validate` with a longer timeout. All four exports were checked for missing bodies and mismatched token headers.

- `warning` covers routine notices about overlapping global symbols or calls to non-returning helpers, as well as type and dead-code warnings.
- `review` flags uncertain control flow, unimplemented operations or unresolved jumps. Compare the raw instructions at the reported address.
- `incomplete` flags bad instruction markers. A decompiler failure, timeout or missing output needs investigation even when an older cached file exists.

Find individual results in `report.tsv`, with launch diagnostics in `headless.log` and `ghidra.log`. Generated C is an interpretation of optimized x64. Shared stubs, indirect calls, generic arguments, value-type returns, and locals can have ambiguous types. Verify calling conventions, arithmetic order, branch boundaries and constants against the bytes before porting them. Export coverage says nothing about how many of these behaviors the Zig simulation implements.

The game data, generated pseudocode, and project stay in ignored local directories. Only the reader, automation and documentation belong in version control.
