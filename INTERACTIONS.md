# Offline interaction and ability audit

These checks use local build 27219645, Medium Standard, seed 42, Quincy and the default placement grid. They exercise simulated behavior. They do not establish frame parity with BTD6.

## What changed

A full sweep found 14 combat failures on Beast Handler 040, 050 and their crosspaths. A target could disappear during an attack animation, leaving a valid position without a live bloon. The simulator then aborted with `MissingInstantTarget`.

In the local Ghidra output, `InstantDamageEmission.Emit` (RVA `0xf33870`) sets the projectile position from the target. `Process` (`0xf33bc0`) only calls `CollideBloon` when a bloon exists. [Weapon emission](native/towers/weapon.zig) now keeps the position and expiration behavior while skipping direct damage without a victim. All 14 affected profiles completed the rerun. The 0-4-0 Beast Handler used `T Rex STOMP`, fired 10 times and reached tick 598 with a matching fork.

## Measured results

| Workload | Profiles visited | Upgrade edges | Profiles firing | Activations | Distinct ability names | Forks checked | Failures |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Logs mixed wave | 1,748 | 3,016 | 1,620 | 344 | 61 | 1,729 | 0 |
| Logs blimps, reversed activation order | 1,748 | 3,016 | 1,544 | 334 | 60 | 1,691 | 0 |
| Resort paragons | 14 | 14 | 13 | 16 | 16 | 10 | 0 |
| Cubism paragons | 14 | 14 | 13 | 16 | 16 | 10 | 0 |

The [sweep](native/offline/sweep.zig) visits each reachable profile, including non-attacking support towers. It grants synthetic cash and shield, replaces the round with a [test wave](native/offline/probe.zig), clears initial cooldowns and activates eligible abilities. At tick 106 it forks each still-active match and checks that both branches agree through tick 598 or the end of the wave. A missing fork can mean the wave already ended. Activation counts include repeated abilities across different upgrades.

The [policy audit](native/offline/tactical.zig) inspected 3,307,962 candidates across 1,748 mixed-wave masks. It applied 10,380 representative commands across 13 operation types on independent forks. The Resort and Cubism runs inspected 46,425 and 45,398 candidates respectively. Each applied 77 commands across seven operation types. The audit samples coordinate families and checks separate ability IDs. It does not execute every candidate.

A separate paragon sweep on Logs reached 13 of 14 profiles. Its placement search could not find a contributor site for Monkey Buccaneer. Resort and Cubism each supplied enough suitable sites for all 14.

## Three-tower interaction

The [standalone Zig audit](native/interactions.zig) places a Dart Monkey, a 0-2-2 Monkey Village and a 0-4-0 Engineer. It checks that the Village adds camo detection, increases Dart range from 32 to 35.2 and reduces the first top-path upgrade from 140 to 120. It clears the Engineer's initial cooldown and forks the match. Casting Overclock on the Village raises its range from 40 to 44 and consumes readiness only in the casting branch. Selling that Village restores the original Dart range, visibility and price. The control branch retains the discount and camo detection.

## Reproduction

Run from the repository root in PowerShell with the local game and dump available. The commands read files offline. They do not start a game or connect to the companion.

```powershell
$root = 'runs/interactions'
zig build cli -Ddev -p $root
$p = "$root/popcount-dev.exe"
$game = (Get-Content btd6_engine_dump/dump-info.json -Raw | ConvertFrom-Json).install_dir
$layout = "$root/model.layout"
& $p schema btd6_engine_dump $game $layout
& $p assemble $layout $game Logs "$root/logs.pcat" --seed 42 --hero Quincy
& $p assemble $layout $game Resort "$root/resort.pcat" --seed 42 --hero Quincy
& $p assemble $layout $game Cubism "$root/cubism.pcat" --seed 42 --hero Quincy
& $p sweep "$root/logs.pcat" --policy --jobs 6 > "$root/normal.json"
& $p sweep "$root/logs.pcat" --stress --reverse --jobs 6 > "$root/stress.json"
& $p sweep "$root/resort.pcat" --paragons --policy --jobs 6 > "$root/resort-paragons.json"
& $p sweep "$root/cubism.pcat" --paragons --policy --jobs 6 > "$root/cubism-paragons.json"
zig run native/interactions.zig -fno-llvm -ODebug -- "$root/logs.pcat"
foreach ($name in 'normal','stress','resort-paragons','cubism-paragons') {
    $r = Get-Content "$root/$name.json" -Raw | ConvertFrom-Json
    $r.summary
    $r.policy
    $r.failures
}
```

The catalogs and machine-readable reports remain under the ignored `runs/` directory. The synthetic shields, funding and cooldown resets make these unsuitable as training episodes. Use [verified decision traces](TRAINING.md) for that purpose.
