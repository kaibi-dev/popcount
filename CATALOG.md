# Offline game data

## Inputs for build 27219645

The [Zig asset reader](native/assets.zig) uses the user-supplied dump for the generated loader's field order, the matching local installation for numeric models and scene geometry, and explicit command-line selections for solo settings. It never loads a game DLL into the process. An independent observer export can supply settings from a recorded match. Keep dumps, game files, layouts, captures and catalogs local. The repository ignores `runs/`.

```powershell
zig build
$pc = '.\zig-out\popcount.exe'
$game = (Get-Content -Raw btd6_engine_dump/dump-info.json | ConvertFrom-Json).install_dir
$layout = 'runs/local.layout'
New-Item -ItemType Directory -Force runs | Out-Null
& $pc schema btd6_engine_dump $game $layout
& $pc models $layout $game
& $pc models $layout $game towers/DartMonkey/behaviors/AttackModel/weapons/0/projectile
& $pc scenes $game Resort
& $pc assemble $layout $game Resort runs/sauda.pcat --hero Sauda --difficulty Hard --mode Impoppable --seed 42 --export runs/sauda
& $pc inspect runs/sauda.pcat
& $pc coverage runs/sauda.pcat
```

Omit the map after `scenes` to list all map records with issues. Select a single hero by its model name. Repeat `--knowledge ID` to select individual knowledge nodes, or use `--knowledge all` by itself to include all 145 entries in the local model. One entry has no mutators. CHIMPS (`Clicks` internally) disables knowledge. See [Monkey Knowledge](KNOWLEDGE.md) for behavior and verification. Omitted selections default to Medium, Standard, seed zero, no hero and no knowledge. No account profile, save file, unlock status or premium balance is read. A locally assembled shop describes a synthetic solo setup. To check the actual available towers and placements from a match use [the observer import](CALIBRATION.md#recording-and-import).

## Isolated round starts

Use `--probe examples/probe-500.json` with `assemble` and the same seed and file with the [private reference](HEADLESS.md#start-a-private-clone-at-a-distant-round). The probe replaces both round flags and sets the starting cash and lives. Ordinary catalogs and probe traces cannot be mixed. Each isolated start has fresh tower and simulation state. Rebuild pre-existing freeplay catalogs to recalculate generated wave costs.

## Code and data flow

| Stage | Input and output | Validation |
| --- | --- | --- |
| [Source and layout](native/assets/source.zig) | Verify local hashes and recover the generated loader's allocation and field passes. Cache the resulting layout once for the build. | Reject changed addresses, widths, types, or a layout with a different digest. |
| [Model graph](native/assets/reader.zig) | Decode the pinned bundle. Use integer references so shared and cyclic records survive. | Bound sizes, check allocation order and consume the stream exactly. |
| [Scenes](native/assets/scene.zig) | Resolve path objects, terrain polygons, splitters and camera values. Compile [map events, obstacles and interactions](MAPS.md) with their gameplay data. | Report unsupported map mechanisms and fail assembly on unresolved gameplay dependencies. |
| [Solo setup](native/assets/preset.zig) | Resolve difficulty, mode, rounds, hero, knowledge and starting economy. | Require a supported combination of named inputs. Keep the geometry hash with the capture. |
| [Tower compilation](native/assets/compiler.zig) | Resolve towers and projectiles, link upgrades after all candidates exist, and record unresolved profiles. | Unsupported special mechanics remain visible. Missing ordinary shop models stop the import. |
| [Observer](native/assets/observer.zig) | Read numeric match data. Reuse layer closure, weapon normalization and upgrade linking. | Check build, map, bounds and settings before saving. Frame evidence stays separate. |
| [Catalog](native/ingest.zig) | Compile indexed immutable data from either input path. Serialize a versioned [archive](native/catalog/archive.zig). | Check references, hashes and paths. Each match retains only the graph and its mutable episode state. |

## Local checks

The pinned reader resolved 61 allocation groups and 1,028 classes. During the migration all 377,386 slots and 2,431,110 field values were compared with the previous reader. Geometry comparisons covered 92 map records. The [offline map audit](MAPS.md#reproduce-the-audit) exercises 91 playable stock scenes through Standard and Reverse with a fresh catalog and match for each. The remaining record is the pathless editor template.

New archives use PCAT 116. The reader accepts PCAT 96 through 115 and supplies defaults for missing fields. Version 116 preserves the InstantModel flags for following the target, ignoring its height and expiring on invalidation. Reassemble from game data to supply those flags. Version 115 registers the four Chilled slow effects in the same ordered list as freezing. Older catalogs still apply their independent slow timer. Version 114 preserves the pierce grant on an in-flight projectile so later shards inherit it. Version 113 adds the starting angle and step relative to a parent projectile. It also moves the vertical offset from path travel into the emitter. Reassemble to recover secondary arc settings and the Freeze boss immunity filter. Version 112 stores whether an emission aims the projectile at the live bloon after resolving its eject position. Older catalogs leave that behavior disabled. Version 111 records sentry deployment rotation, the full trap projectile model and the identity of a live pickup. Earlier snapshots default to zero rotation and lack the pickup projectile. Reassemble from installed models before using these paths for internal comparisons. Version 110 stores whether a line emission uses tower rotation. Older archives default to aiming from the eject point. Reassemble to recover the rotation flag and the lifetime of target-following instant shots with no Age behavior. Version 109 records the lightning rod projectile, the placement cooldown on the emitting projectile and the separate fractional pierce balance for life gain. Older archives start those counters at zero and omit the visible rod projectile. Reassemble from the installed assets to pick up the new rod metadata and parsed pierce tags. Version 108 records the attack name alongside the weapon name. This preserves registration order when an upgrade inserts a second attack with a matching weapon name. Older catalogs fall back to occurrence order. Reassemble from the local game to include these names, the persistent shred projectile, rate-based windups and revised instant projectile classification. Version 107 stores sentry model names, deployment position and height rules, child identity, counters and scheduling cursors. Reassemble for comparisons with child evidence. Version 106 preserves arc rotation applied after emission spread. Reassemble from the installed data to distinguish that rotation and separate the weapon angle filter interval from projectile pierce refresh. Version 105 retains weapon and projectile model names, including the orbit display projectile. Reassemble older exports that lack these names before [ordered replay](VERIFICATION.md). Version 104 preserves the count, radius and pierce of noncolliding Orbit projectiles separately from the damage weapon. Version 103 retains the height curve sampled during projectile arrival. Version 102 preserves secondary camo detection and signed animation offsets. Reassemble to pick up collision checker exclusions, all six CHIMPS bounty amounts and the updated freeplay group costs. Version 101 retains the target reference, saved height and model offset used by a later projectile emission. Older snapshots cannot recover that information for a projectile already in flight. Version 100 records whether a timed application refreshes an existing slot and which regrowth override has run. Version 99 preserves shared collision array identity when present in the model export. Older catalogs use per-layer rotation. Version 98 records regrowth overrides, whether targeting checks the projectile origin, effect uniqueness and the last collision check for existing shots. Compilation also preserves collision pass order when applying projectile effects. Reassemble from the installed game when the original export omitted these fields.

Version 96 contains the starting pierce after clamping, so its original maximum cannot be recovered. Repack exports containing `maxPierce` to retain the limit after buffs. Reassemble from the installed game to pick up `useAirUnitRotation` when the earlier export omitted it. Keep the old files for regression comparisons.

For a round trip, use `pack` on the exported files and compare the bytes. Pass a fresh output path. After a binary format change repack the JSON pair. Reassemble when the game-to-model translation changes.

```powershell
& $pc pack runs/sauda/snapshot.json runs/sauda/models.json runs/sauda-repacked.pcat
Get-FileHash runs/sauda.pcat,runs/sauda-repacked.pcat
zig build check '-Dcatalog=runs/sauda.pcat' '-Dfamily=Sauda'
```

`coverage` reports reachable profiles, excluded families, disconnected models and direct damage gaps. The sweep uses synthetic resources, waves and forked continuations. It identifies broken transitions and nondeterminism. Use recorded observations to evaluate absolute game agreement.
