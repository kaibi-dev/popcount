# Hero progression

The offline compiler reads the selected hero from `GameModel.heroSet`. Each profile follows its first upgrade edge to the corresponding `UpgradeModel.xpCost`. All 18 heroes and 342 level thresholds were read from local build 27219645. A level change updates the tower, abilities and hero-specific state in the existing match. [Hero logic](native/towers/heroes/hero.zig) owns the transition and [knowledge selection](native/assets/hero_knowledge.zig) reads its parameters.

## Reproduce a progression

With the layout and game path from [Game data](CATALOG.md), use a fresh output path.

```powershell
$pc = '.\zig-out\popcount.exe'
$cat = 'runs/hero.pcat'
& $pc assemble $layout $game Resort $cat --seed 42 --hero Quincy --knowledge Scholarships --knowledge EmpoweredHeroes --knowledge MonkeysTogetherStrong --knowledge SelfTaughtHeroes --knowledge MonkeyEducation
& $pc models $layout $game root/towers/Quincy/behaviors/HeroModel root/towers/Quincy/upgrades/0
& $pc sweep $cat Quincy --policy --frames 8 --checkpoint 0
```

In this setup, the first Quincy purchase starts at level 3 with zero relative XP. Level 4 requires 1,000 XP and costs 900 at placement. A normal beginner-map round 1 awards 40 base XP. The two tower modifiers and the shared bonus raise that to approximately 49.896. Selling and rebuying starts a new level 1 Quincy. Reloading a snapshot with a hero keeps its recorded progression.

The synthetic sweep sets the first-placement flag on its private match to cover levels 1 and 2 through the same path as a repurchase. `bypassedHeroInjectionLevels` reports the number of skipped starting levels restored for that check. Real rollouts and training rows retain the first-placement bonus.

## Source checks

The addresses are RVAs in the supplied GameAssembly. Matching fields and linked records come from the local model bundle.

| Behavior | Native reference | Applied rule |
| --- | --- | --- |
| Scholarships | `HeroCostToLevelModModel.Mutate` at `15f6d00`, `Hero.GetCostToLevelUp` at `1059ff0` | Multiply cost per XP by 0.9 on matching hero targets. A purchased level costs the remaining XP times this rate, with a minimum of 11. |
| Empowered Heroes | `HeroXpInjection.OnTowerCreated` at `1251aa0`, `TowerManager.CreateTower` at `e1f3d0`, `Hero.UpgradeToLevel` at `105a7f0` | The first fresh deployment gains two free levels. The ownership flag persists through sales and forks. The supplied knowledge record has zero flat XP. |
| Monkeys Together Strong | `HeroXPBonus` constructor at `1251910`, create and destroy at `1251530` and `12516e0` | Initialize at 1 and add or subtract 0.05 with each deployed hero. |
| Monkey Education and Self Taught Heroes | `TowerXpModModel.Mutate` at `1607db0`, `Tower.TransformXp` at `d15830`, `TransformTowerXp.TransformXp` at `10e8810` | Apply each selected tower modifier as `xp += xp * multiplier` in tower model order. All 360 regular hero profiles list 8% then 10%. Elite Military Training has no hero edge. |
| Silas | `ScaleHeroXpWithTowerCount.TransformXp` at `10bbec0` | From level 8, 5% per tier 3 or higher Ice Monkey or Skywarden up to 50%, before the added tower modifiers. |
| Round awards | `Simulation.GetXpForRound` at `bf3d90`, `DistributeXpToHeroes` at `bf0d10`, `Hero.AddXp` at `1059a60` | Apply map scaling and round transforms before the hero model rate and shared bonus. Direct grants bypass round transforms. A defeat does not award the failed round. |
| Promotions | `Hero.CheckForLevelUp` at `1059cb0`, `PurchaseHeroLevelUp` at `105a3c0` | Consume crossed thresholds in order, then configure the final profile once. A paid promotion clears relative XP and increases tower worth by the charge. Level 20 ends paid offers. |

## Offline audit

The audit ran 18 heroes on Resort, Medium Standard, seed 42, first without knowledge and then with the five selected modifiers. A Skywarden opening saved for the hero. Ordinary defense purchases continued while the hero received natural round XP. Separate branches bought a level, sold and repurchased the hero, and tested a losing round. Expected prices and relative XP used the 342 upgrade records, including Silas's count-dependent multiplier. Every hero completed both runs and the three branch checks. In both sets 17 openings won and Silas lost on round 48.

These comparisons check the local model data, reconstructed formulas and simulation paths. They provide no independent live hero recording. The supported knowledge injection is the level-only record in this build. Unrecognized injections with nonzero flat XP or hero-cost subtraction are rejected. Each scenario selects one solo hero. A capture taken after a sale would need historical placement information to recover the first-placement flag if no hero is present.
