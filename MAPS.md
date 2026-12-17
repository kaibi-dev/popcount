# Solo maps

The pinned build contains 92 stock scene records. Both Standard and Reverse assemble and run offline on 91 scenes, including Tutorial. `BaseEditorMap` has no paths and is excluded. The engine uses the local scene's geometry and model references. [Catalog preparation](CATALOG.md) describes the required inputs.

## Reproduce the audit

Run these commands from the repository with a verified layout for Steam build 27219645. The standalone Zig audit reuses the ordinary tower projection within one run. It builds a fresh map, placement grid, catalog, archive and match for each scene. Scenes with a hidden map tower compile their own tower projection.

```powershell
$game = (Get-Content -Raw btd6_engine_dump/dump-info.json | ConvertFrom-Json).install_dir
$layout = 'runs/local.layout'
zig build-exe native/maps_audit.zig -O ReleaseFast -fno-llvm -femit-bin=runs/maps-audit.exe
& .\runs\maps-audit.exe $layout $game Standard 100 --jobs 3 > runs/maps-standard.jsonl
& .\runs\maps-audit.exe $layout $game Reverse 100 --jobs 3 > runs/maps-reverse.jsonl
& .\runs\maps-audit.exe $layout $game Standard 60 FrozenOver Encrypted DarkDungeons
```

Choose `Standard` or `Reverse` and 1–100 rounds. `--jobs` accepts 1–8 workers and defaults to one. Workers share immutable model data. Each uses a private allocator for its current scene. Output stays in map order. A failed map or unsupported gameplay scene gives a nonzero exit code. The report names the map and failing check. JSONL rows carry counts for removals, uses, route activity, fired events, movement, suspension, unlocks and damage.

Each match starts with synthetic funds and shield so that it can exercise every offered interaction and finish unopposed waves. The probe uses the ordinary placement, upgrade, targeting and command validators. It checks rejected purchases for state changes, verifies charges, branches during combat, compares the continuation, checks for illegal interior spawns and resets the match. Some maps have mutually exclusive lanes or later unlocks. `observed_lanes` counts active paths on the main run. `alternate_lanes` counts paths seen only on an untouched branch. A path marked active can still have zero traffic.

The full paired pass on the pinned data completed 9,100 rounds in each direction, plus 40 rounds on each of two untouched branches per direction. Each pass covered 225 paths on the main runs and three more on the branches, 136 removable objects on 41 maps and 137 simulation events on 36 maps. The two directions combined advanced 74,579,790 main-run ticks. These are offline execution and repeatability results. Measuring frame-level agreement with the game still requires independent [observations](CALIBRATION.md).

## Interacting with a map

`simulate` returns `after.obstacles` and `after.gizmos`. The current state includes available prices and interaction gates. The offline action mask also checks cash. Read the IDs from that scene or match. For example, this script activates both DarkDungeons fires on the pinned build and advances one simulation tick.

```powershell
$pc = '.\zig-out\popcount.exe'
& $pc assemble $layout $game DarkDungeons runs/dungeon.pcat --seed 42
@'
{"seed":42,"steps":[{"op":"gizmo","id":3161},{"op":"gizmo","id":3141},{"op":"start"}],"afterTicks":1}
'@ | Set-Content -Encoding utf8NoBOM runs/dungeon.json
& $pc simulate runs/dungeon.pcat runs/dungeon.json
```

| Command | Source | Live binding |
| --- | --- | --- |
| `remove` | Ordinary blocker or round-based excavation | Match the active obstacle name and position against fresh companion geometry. |
| `remove` with `offlineOnly` | Regenerating click areas in AncientPortal, CastleRevenge and Polyphemus | The companion's obstacle collection excludes `RegenRemovable`. |
| `gizmo`, kind `gizmo` | Workshop devices, TrickyTracks senders and DarkDungeons statue | Bind a unique model name and position, then verify the current price. The observation also exposes the area name. A controller can be present but unavailable. |
| `gizmo`, kind `click`, `sequence` or `projectile` | A Unity click, completed input sequence or dungeon projectile upgrade | Offline only. A sequence sends its completion signal in one command. |

The [bridge](native/bridge/binding.zig) resolves mapped controls using observed runtime IDs. Scene IDs are local Unity references. Copying them directly into a live plan can address a different object.

## Simulation and evidence

| System | Runtime and source evidence |
| --- | --- |
| Paths | [Scene reader](native/assets/scene.zig), [routing](native/ingest/routes.zig), [track](native/core/track.zig) and [schedule](native/sim/schedule.zig) preserve route order and direction, distinct spawn and leak marks, path-point speed, immunity and targeting flags. Entrance choice and reaching a junction use separate counters. See `Splitter.Rout` at RVA `12a2470` and `MoabOnlySplitter.Rout` at `12a6c60`. |
| Obstacles | [Map state](native/maps/maps.zig) changes placement surfaces and sight blockers, handles stacked towers, delayed rewards and repeatable areas. `Map.DestroyArea` at `1295230`, `Map.SellRemoveable` at `129e130` and `Map.SellRegenRemovable` at `129dfb0` have distinct effects. |
| Events | [Scene actions](native/assets/map_actions.zig) resolve Unity references. [Runtime events](native/maps/map_events.zig) deliver creation, round, MOAB spawn, sale, tower, timer, pop and click signals. One-shot and multi-trigger gates follow `MapEvent.TriggerTriggered` and `Trigger` at `12c68b0` and `12c68e0`. |
| Moving areas | [Platform state](native/maps/map_motion.zig) moves polygons and their occupants using Sanctuary animation curves and Geared rotation steps. See `MovingPlatformAction.MoveSimAreas` at `12c7840` and `RotateAreaAction.Process` at `12cccb0`. GlacialTrail suspends eligible towers on their individual round schedules. |
| Devices and attacks | [Gizmos](native/maps/map_gizmos.zig) track duration, activation prices and train queues. [Map weapons](native/maps/map_fire.zig) use the common combat path for pierce, damage, child projectiles and pop income. See `WorkshopPowerCore.Activate` at `12b8910`, `TrickyTracksTrainController.Process` at `12b7070` and `BloonsPoppedTrigger.OnBloonPopped` at `12ba040`. |
| Hidden towers | [Map tower actions](native/maps/map_towers.zig) and [actor behavior](native/maps/map_actor.zig) consume the local `PowerModel.tower` definitions without adding a player purchase or inventory charge. See `EncryptedTrigger.CheckStep1` at `12bc5f0`, `MapItemVsProjectileBehavior.FilterProjectile` at `1252370` and `TrackTargetOrOrbitTower.GetProjectileState` at `1017110`. |

The targeted probes use 30 chip-tagged mortar hits on FrozenOver, four class-specific graves and tier-five temple sacrifices on Encrypted, both statue projectile upgrades on DarkDungeons, and ten submarine suspensions over 100 Polyphemus rounds. Separate branches purchase and upgrade all three tier-five Mermonkeys on LuminousCove and a True Sun God in the LotusIsland shrine. They check the cave door, the five cooldown reductions and that a normal temple does not activate the dark projectiles. A separate AncientPortal probe drives the final 15,000-pop threshold and activates the bomb in both directions.

## Limits

The audit covers fresh, seeded Medium solo runs. It does not load a game save, reproduce co-op input, simulate editor maps, award achievements, or exercise boss-only spawn triggers. It skips presentation-only audio, animation and unlock rewards. The Unity gesture recognizer runs outside the simulation. The current model represents the DarkDungeons flames' real-time window at 60 ticks per second and applies Geared's intermission rotation at the round boundary. It does not compare those timings against a running client. Hidden tower placement, shot order, unusual split choices and movement during simultaneous edits still need independent traces.
