# Offline CHIMPS checkpoints

Each run uses Hard CHIMPS from round 6. The same Zig executable assembled the local catalogs and verified each trace. These checks measure deterministic replay. They do not establish agreement with a live match.

| Map | Strategy and outcome | Tick | Cash | Actions | Forks |
|---|---|---:|---:|---:|---:|
| Cornfield | Ninja and Dart into a 2-0-3 Tack and 3-0-0 Ninja. Cleared 25 with one life. | 32,832 | 1,706 | 31 | 20 |
| Dark Castle | Ninja and Dart covered the opening but leaked in 7. Expected defeat. | 2,116 | 199 | 4 | 2 |
| Cubism | Late-game control. Victory at 100 with one life. | 202,564 | 44,319.40 | 138 | 95 |

Run in PowerShell with a verified local model layout and a current Zig build.

```powershell
$game = (Get-Content -Raw btd6_engine_dump/dump-info.json | ConvertFrom-Json).install_dir
$layout = 'runs/dev-graphs/local-model.layout'
$exe = 'zig-out/popcount-dev.exe'
$d = 'runs/difficult'
New-Item -ItemType Directory -Force $d | Out-Null
function Test-MapReplay($map, $plan, $hero, $seed, $checkpoint) {
    & $exe assemble $layout $game $map "$d/$map.pcat" --difficulty Hard --mode CHIMPS --hero $hero --seed $seed --grid wide
    & $exe tactical "$d/$map.pcat" "examples/$plan.json" > "$d/$map.trace"
    & $exe verify "$d/$map.pcat" "$d/$map.trace" --checkpoint $checkpoint
}
Test-MapReplay Cornfield cornfield-25 Sauda 42 2
Test-MapReplay DarkCastle dark-castle-7 Sauda 42 2
Test-MapReplay Cubism cubism-100 Psi 55216889 32
```

## Late routing coverage

The separate [scene audit](MAPS.md) completed 100 rounds in both Standard and Reverse on Another Brick, Cornfield, Infernal, Dark Castle and Workshop. Workshop exercised 15 paths and Dark Castle seven. The audit uses synthetic resources to keep routing active. Difficult-map CHIMPS victories through 100 remain unverified.

```powershell
zig build-exe native/maps_audit.zig -O ReleaseFast -fno-llvm -femit-bin=runs/maps-audit.exe
foreach ($mode in 'Standard','Reverse') {
    & .\runs\maps-audit.exe $layout $game $mode 100 --jobs 3 AnotherBrick Cornfield Infernal DarkCastle Workshop
}
```
