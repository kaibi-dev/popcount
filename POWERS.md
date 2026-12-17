# Offline power inventory

Powers are opt-in. Each `--power NAME COUNT` grants a finite, positive number of uses to a fresh match. Grants are sorted by the installed game's power set and recorded in snapshot metadata. Unlisted powers have no stock. The price is informational. Granting and using a power never touches a player account or spends currency. There is no controller dispatch for these operations.

## Run the example

Use the local layout and executable from [Game data](CATALOG.md). Choose unused output paths. The [example](examples/powers.json) runs six Logs rounds and covers all fourteen standard power types.

```powershell
$names = 'SuperMonkeyStorm','MonkeyBoost','Thrive','DartTime','CashDrop',
    'BananaFarmer','Pontoon','RoadSpikes','GlueTrap','MoabMine','CamoTrap',
    'PortableLake','TechBot','EnergisingTotem'
$mods = 'PowerfulMonkeyStorm','LongerBoosts','SupaThrive','LongerDartTime',
    'BudgetCashDrops','FitFarmers','BudgetPontoons','JustOneMore',
    'SupersizeGlueTrap','MaulingMoabMines','BiggerCamoTrap','CheaperLakes','AmbushTech'
$grants = $names | ForEach-Object { '--power'; $_; '3' }
$knowledge = $mods | ForEach-Object { '--knowledge'; $_ }
& $pc assemble $layout $game Logs runs/powers.pcat @grants @knowledge --end-round 6 --export runs/powers
& $pc tactical runs/powers.pcat examples/powers.json > runs/powers.trace.json
& $pc verify runs/powers.pcat runs/powers.trace.json
& $pc labels runs/powers.pcat runs/powers.trace.json > runs/powers.labels.jsonl
```

## Commands

| JSON | Effect |
| --- | --- |
| `{"op":"power","power":"Thrive"}` | Use an untargeted power during a wave. |
| `{"op":"power","power":"RoadSpikes","x":-120,"y":-70}` | Place a track power. Point checks use the five-unit segment search. |
| `{"op":"power","power":"CashDrop","x":0,"y":0}` | Spawn a pickup at a map position. The collection delay is 60 ticks. |
| `{"op":"power","power":"TechBot","x":-60,"y":-12}` | Deploy a power tower, subject to terrain and footprint checks. |
| `{"op":"link","id":4,"target":6}` | Link Tech Bot 4 to tower 6. Omit `target` to unlink. |
| `{"op":"ambush","id":4,"x":-120,"y":-70}` | Gate linked casts on bloons entering the zone. Omit the coordinates to clear it. Requires AmbushTech. |

A successful use decrements the relevant stock once. Selling a power tower never restores a charge. Reset starts from the catalog inventory. Forks independently copy charges, timers, links and deployed effects. CHIMPS rejects all grants. Deflation rejects CashDrop, BananaFarmer and Thrive. The model's `canBeActivatedBetweenRounds` flag gates use. The five powers at the top of the next table require an active wave in this build.

| Power | Effect and selected knowledge |
| --- | --- |
| SuperMonkeyStorm | Damage all current bloons for 4,000. PowerfulMonkeyStorm raises it to 5,000. |
| MonkeyBoost | Existing towers use half the normal attack interval for 15 seconds. LongerBoosts adds five seconds. |
| Thrive | Current and next wave pop income and eligible existing tower income scale by 1.25. SupaThrive raises this to 1.30. Thrive cannot overlap itself. |
| DartTime | Bloon speed scales by 0.30 and tower attack speed by 0.70 for 10 seconds, including new spawns. LongerDartTime adds five seconds. |
| CashDrop | A 2,500 cash pickup bypasses income transforms. BudgetCashDrops lowers the listed price from 200 to 180. |
| BananaFarmer | Collect nearby pickups. FitFarmers increases the radius from 60 to 72. |
| Pontoon | Create a raised land polygon over water. BudgetPontoons lowers the listed price from 50 to 40. |
| RoadSpikes | Place a persistent 20-pierce pile. JustOneMore adds one pierce, also affecting PreGamePrep when selected. |
| GlueTrap | Slow eligible bloons by half. SupersizeGlueTrap changes the excluded tag from Moabs to Bad. Large bloons spend extra pierce. |
| MoabMine | Ten pierce and 5,000 base damage. MaulingMoabMines adds 1,250 base damage and adjusts the Boss modifier by −1,125. |
| CamoTrap | Strip camo for 500 pierce. BiggerCamoTrap adds 100 pierce. |
| PortableLake | Create a raised water polygon on land. CheaperLakes lowers the listed price from 50 to 40. |
| TechBot | Link one tower per device and trigger ready, supported direct casts. AmbushTech enables a 40-unit gate. |
| EnergisingTotem | Nearby towers use 75% of their attack interval for five completed rounds. The spent totem remains on the map. |

## Integration and evidence

The numeric `path` for `PC_POWER` is a `pc_power_kind` in [popcount.h](include/popcount.h). Tactical policy rows use slot indices. `pc_env_power_view` and the lane-indexed `pc_batch_power_view` return the same inventory, device and pickup tables emitted by [timed training labels](TRAINING.md). `remaining` uses active ticks except for Thrive, which uses rounds. The controller-only mask excludes all three operations. Stocked powers use the existing catalog compiler, projectile pipeline, ability checks, terrain and tower placement logic.

Reference build 27219645 supplies `powerSet`, `powers`, `allKnowledge`, `PowerDetailsModel.mods`, linked projectiles and power tower records. Relevant native addresses are relative to the supplied build.

| Area | Method offsets |
| --- | --- |
| Placement and effects | TrackPower 1282e10 and 1282fc0, CashDrop 1271860, DamageAll 1272490, CollectCashZone 1034600, PickupModel 15420f0, Simulation.AddCash bee580 |
| Timers | MonkeyBoost 1275180 and 1274e70, DartTime 12726f0, 1272c50, 1273010, 14459f0 and 145d260, Thrive 12826a0, 1282ae0, 1282b00 and 1281d20 |
| Towers and modifiers | TechBotLink 11951f0, 1196440, 1198c10, 1198f50 and 1199cf0, EnergisingTotem 1050400, GlueTrap 1449f00, RoadSpikes 1457f50, Deflation 1480860 |

The offline example recorded 35 decisions, won with 150 lives and 1,049.50 cash, and reproduced every selected mask entry on replay. Repacking the exported JSON produced identical archive bytes. Four seeded copies produced 140 verified labels but a single distinct trajectory. This fixture checks the pipeline and supplies little training diversity.

These results demonstrate internal reproducibility. No live reference run has independently verified all effects, placement boundaries or exact timing. Tech Bot currently skips actions requiring saved point or tower targets. Premium recharging, account inventory, event-specific and Pro upgrades are outside the standard grant surface.
