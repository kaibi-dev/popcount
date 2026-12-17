# Round 100 on Logs and Cubism

See [the migration report](MIGRATION.md) for the latest strict replay results and [the reference experiment log](NATIVE_REFERENCE.md) for native timing. Earlier results below describe their own revisions.

These runs exercise purchases, upgrade legality, combat, round transitions, action masks and restoration from a running match. The programs use the shop and starting resources of the assembled scenario. No shield injection, free purchases, knowledge or powers are configured.

## Reproduce the runs

Use the Zig build and layout from the [setup guide](README.md#assemble-a-game-scenario). Use new output paths on each run. The example uses PowerShell 7.4 or newer so redirected native JSON is preserved.

```powershell
$run = "runs/round100-$PID"
New-Item -ItemType Directory -Path $run -ErrorAction Stop | Out-Null
foreach ($mode in @('Standard','CHIMPS')) {
    $catalog = "$run/$mode.pcat"
    & $pc assemble $layout $game Logs $catalog --difficulty Hard --mode $mode --end-round 100 --hero Sauda --seed 42
    if ($LASTEXITCODE) { throw "Could not assemble $mode" }
    foreach ($name in @('logs-100','logs-air-100')) {
        $trace = "$run/$mode-$name.json"
        & $pc tactical $catalog "examples/$name.json" > $trace
        if ($LASTEXITCODE) { throw "Program failed for $mode $name" }
        & $pc verify $catalog $trace --checkpoint 120
        if ($LASTEXITCODE) { throw "Divergence in $mode $name" }
        $result = (Get-Content -Raw -LiteralPath $trace | ConvertFrom-Json).result
        if ($result.phase -ne 'victory' -or $result.round -ne 100) { throw "Incomplete run for $name" }
    }
}
```

Hard Standard normally ends at 80. The explicit end-round override extends this test through 100. Medium Standard starts at round 1 and can use the same override. CHIMPS starts at 6 and already ends at 100. Catalogs with a different layout, seed or placement grid need fresh traces.

## Cubism CHIMPS

The [Cubism program](examples/cubism-100.json) uses Ninja, Dart, Alchemist, Tack Shooter, Village, Glue and Wizard. Psi occupies a shop slot and is never purchased. The recorded scenario uses the local roster exported from the idle capture. Use the same seed and roster for a direct comparison.

```powershell
& $pc assemble $layout $game Cubism "$run/cubism.pcat" --difficulty Hard --mode CHIMPS --hero Psi --seed 649125254 --roster runs/round100-current/cubism5-roster.json
& $pc tactical "$run/cubism.pcat" examples/cubism-100.json > "$run/cubism.json"
& $pc verify "$run/cubism.pcat" "$run/cubism.json" --checkpoint 120
& $pc labels "$run/cubism.pcat" "$run/cubism.json" > "$run/cubism.jsonl"
```

On build 58.2, two private runs from separate resets each won at tick 201,144. The offline program won at tick 202,158, 1,014 ticks later. Both finished round 100 with one life and $44,319.40 rounded to cents. The program submitted 43 purchases and upgrades and 95 round starts. Zig verified all 138 decisions across 95 checkpoint restores and exported 138 offline training rows. The [frame and decision comparisons](CALIBRATION.md#upgraded-cubism-comparison) show the first differences.

## Beyond round 100

Normal CHIMPS stops with victory at 100. To keep the same restrictions after that point, assemble a longer scenario before the episode. Set the program's `startThrough` as well. Changing only the catalog leaves a program that stops issuing starts at 100. The default round set in build 58.2 supplies rounds through 140. The seeded freeplay generator starts at 141.

```powershell
$long = "$run/long.pcat"
& $pc assemble $layout $game Logs $long --difficulty Hard --mode CHIMPS --end-round 150 --hero Sauda --seed 42
$program = Get-Content -Raw examples/logs-extended.json | ConvertFrom-Json
$prior = @($program.steps | Where-Object { $_.round -le 111 })
$later = @($program.steps | Where-Object { $_.round -gt 111 })
$target = @{ op = 'target'; id = 8; previous = $true; round = 111 }
$program.steps = $prior + @($target) + $later
$program | ConvertTo-Json -Depth 12 > "$run/extended-target.json"
& $pc tactical $long "$run/extended-target.json" > "$run/long-trace.json"
& $pc verify $long "$run/long-trace.json" --checkpoint 120
& $pc waves $long 42 > "$run/waves.jsonl"
```

The current Zig build loses on 111 with the unchanged program. The commands above add one targeting change after the Sniper upgrade on 111, leaving the example intact. The resulting seed-42 trace cleared round 131 and was idle at the start of 132, tick 386,741. This is a Zig-only result. The following historical run predates the timing changes.

The [extended lineup](examples/logs-extended.json) upgrades Ninja on 101, places Sniper on 105 and upgrades it to 5-2-0 on 111. It adds a 5-0-2 Monkey Ace before round 124. With starts enabled through 150 it cleared 130 and lost on 131 at tick 379,080. A separate earlier undefended run starting at 141 lost on tick 1,268. These runs exercised the offline engine. The private game host has yet to validate combat after 100 or the generated schedule. For an unknown survival limit use `simulate` first, since `tactical` requires every scripted decision to be submitted.

To exercise the freeplay generator and round payouts independently of the defense, run the existing [solo audit](native/solo_audit.zig).

```powershell
zig run native/solo_audit.zig -fno-llvm -O fast -- $layout $game Clicks Freeplay
```

This audit uses a synthetic shield and no towers. The Medium Standard case on Cubism completed rounds 138–300 twice with 24,501 spawns and 800,619 ticks per run. It checks that a reset with the same seed reproduces cash, leaks, enemy count and elapsed ticks with a different step size. The separate CHIMPS case checked 95 starts and 7,644 spawns. These are scheduler checks only.

## Earlier offline results on Logs

These earlier benchmarks predate the projectile ordering and target destruction fixes. [Sauda and Tack Shooter](examples/logs-100.json) opens with Sauda and adds Ninja, Alchemist, Tack Shooter, Village, Glue and Wizard. [Sniper and Ace](examples/logs-air-100.json) opens with Ninja, uses Sniper and Ace, and never buys the hero. The two runs share seed 42 and the same catalog for each mode.

| Mode | Lineup | Rounds | Decisions | Ticks | Weapon fires | Shots | Lives left |
| --- | --- | --- | ---: | ---: | ---: | ---: | ---: |
| Medium Standard extended | Sauda | 1–100 | 143 | 251,018 | 33,051 | 335,144 | 150 |
| Hard Standard extended | Sauda | 3–100 | 141 | 241,916 | 33,676 | 342,338 | 100 |
| Hard Standard extended | Sniper | 3–100 | 145 | 246,273 | 28,236 | 143,549 | 100 |
| CHIMPS | Sauda | 6–100 | 138 | 236,372 | 33,464 | 341,236 | 1 |
| CHIMPS | Sniper | 6–100 | 142 | 241,600 | 28,348 | 144,093 | 1 |

The Sniper program also finished CHIMPS with no hero in the catalog. Both lineups won separate CHIMPS simulations on seeds 1, 9876 and −13. Those extra seeds exercise variation in random draws. They do not provide independent native evidence.

A trace records actual purchase decisions, starts, ticks, mask hashes, observation fingerprints and the final outcome. Ordinary `verify` replays those values. Adding `--checkpoint 120` creates a new match at frame 120 of each eligible round and destroys the old one before continuing. The verifier compares the subsequent decisions and final result to the original trace. Frames past the end of a short round are skipped.

The collision grid uses a fixed order derived from the supplied build's `CollisionGrid` constructor (2abfcf0), `Fill` (2abf670), `CollisionState.MoveNext` (2ac0880) and `Projectile.CollideBloons` (fb1290). The [offset table](native/combat/neighbor_order.zig) reproduced the managed sort order for all 5,427 offsets. The [grid](native/combat/grid.zig) keeps indices valid through the collision pass while actors can append children. Older spawn-order simulation traces can diverge.

## What the checks establish

These figures measure repeatability within Popcount. For independent measurements, compare the [saved observer recording](CALIBRATION.md) or [run the same program on a matching private game template](HEADLESS.md#compare-a-round-program-with-the-native-engine). The existing four-round observer comparison covers an early Dart opening. It cannot establish that late rounds, complex upgrades, collision timing or a complete CHIMPS run match the game.
