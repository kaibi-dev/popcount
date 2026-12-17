# Knowledge and tower unlocks

A scenario can combine three independent inputs. The game mode supplies restrictions, knowledge changes mechanics, and the roster limits which purchases the policy can make. An assembled catalog never queries an account.

## Select knowledge

Use exact model IDs from the local GameModel. Omit the flag for no knowledge or repeat it for individual nodes. `--knowledge all` selects the full list. The Clicks mode (CHIMPS) disables knowledge. Duplicate IDs, an unknown ID and unavailable modifiers fail assembly.

```powershell
$pc = '.\zig-out\popcount-dev.exe'
$game = (Get-Content -Raw btd6_engine_dump/dump-info.json | ConvertFrom-Json).install_dir
$layout = 'runs/model.layout'
& $pc models $layout $game allKnowledge/CrossTheStreams
& $pc assemble $layout $game Cubism runs/streams.pcat --knowledge CrossTheStreams --knowledge EmergencyUnlock
& $pc assemble $layout $game Cubism runs/full.pcat --hero Quincy --difficulty Hard --mode Impoppable --knowledge all --export runs/full
& $pc sweep runs/full.pcat --frames 720 --checkpoint 83 --policy --jobs 4
```

Build 27219645 contains 145 IDs. `GrandPrixSpree` has no mutator entries. Selection describes an already acquired set. It bypasses purchase prerequisites, ignores UI-only effects and does not award account currency or experience. The exported snapshot stores the expanded, sorted list in `meta.knowledge`.

| Where a rule runs | Examples | Implementation |
| --- | --- | --- |
| Scenario assembly | Starting cash, shield, free towers, discounts, upgrade costs | [Selection](native/assets/knowledge.zig) |
| Tower model compilation | Extra pierce, weapon cooldown, 4And4, Tiny Tornadoes, target filters | [Mutators](native/assets/modifiers.zig) and [graph edits](native/assets/patch.zig) |
| Changes to the team | Come On Everybody, Paragon of Power, Flanking Maneuvers, discounts | [Team rules](native/sim/knowledge.zig) |
| Active simulation | Cross the Streams, Vine Rupture, Emergency Unlock, coordinated mortars | [Beam intersections](native/combat/streams.zig), [forest](native/towers/forest.zig), [targeting](native/towers/abilities/aim_abilities.zig) |
| Hero, flight and inventory | Hero levels, Door Gunner, Wingmonkey, Tech Bot | [Heroes](HEROES.md), [aircraft checks](CALIBRATION.md#aircraft-knowledge), [powers](POWERS.md) |

Compilation preserves repeated references within each tower. Separate towers can refer to the same original record, such as the Energizer and paragon pulse. Mutating one shared instance twice changes pierce. The compiler gives each owner an independent view before applying modifiers in the tower's declared order.

## Reuse recorded purchase permissions

By default the synthetic shop exposes all ordinary unlocks allowed by the selected rules. Supply a roster to train on the subset observed by the companion. Generate it from a saved idle snapshot and its matching numeric observer export.

```powershell
$root = 'runs/calibration/logs-medium'
& $pc roster "$root/idle1.json" "$root/models.json" runs/roster.json
& $pc assemble $layout $game Resort runs/limited.pcat --roster runs/roster.json --hero Psi --export runs/limited
```

This small JSON file contains the schema and build, tower availability by base ID, and upgrade permissions by upgrade name. The catalog records its digest as `meta.unlocks`. It contains no placement, combat or pricing data. A different solo scenario may reuse the same mask. Capture a representative shop because mode restrictions and the selected hero affect which entries are observed. In the saved Logs example there are 28 tower flags and 450 unique upgrade flags.

A missing tower or upgrade flag blocks that offer. Hero level progression follows the hero model. Legacy observer exports omit the separate paragon unlock bit, so paragon purchases remain disabled under that mask unless a corresponding upgrade name is explicitly enabled. Powers still require an explicit inventory. The roster neither grants purchases nor changes the actual game account.

## Checks and limits

A Cubism run with all knowledge selected matched 1,748 ordinary and Quincy profiles across direct and forked rollouts, 3,016 upgrade steps and 408 ability activations. Three aimed beams created one burst per intersecting pair at tick 210. A fork from tick 209 reproduced the three positions and the random stream. A separate ability scenario checked target restoration, mortar coordination, vine delays and temporary camo detection.

These are deterministic Zig probes. [Saved model comparisons](CALIBRATION.md#compare-models-without-gameplay) independently constrain the subset of effects visible in the observer fields. Multiple combinations of knowledge can produce the same exported values.
