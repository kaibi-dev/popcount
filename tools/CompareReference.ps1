#requires -Version 7.4
# Recheck saved local output without a game process. Compare the actual event
# bytes, including native IDs and fire order. Session IDs identify workers.
param([Parameter(Mandatory)][string]$Directory)
$ErrorActionPreference = 'Stop'
function Read-Result([string]$file) {
    Get-Content -LiteralPath "$Directory/$file" -Raw | ConvertFrom-Json -Depth 100 -AsHashtable
}
function Compare-Events([string]$expected,[string]$actual) {
    $left = [IO.File]::OpenText($expected)
    try {
        $right = [IO.File]::OpenText($actual)
        try {
            for ($line=1; ; $line++) {
                $a=$left.ReadLine()
                $b=$right.ReadLine()
                if (![string]::Equals($a,$b,[StringComparison]::Ordinal)) {
                    $tick = if ($a) { ($a | ConvertFrom-Json).tick } elseif ($b) { ($b | ConvertFrom-Json).tick }
                    throw "First event mismatch at line $line tick $tick"
                }
                if ($null -eq $a) { throw 'Frame file byte encoding differs' }
            }
        } finally { $right.Dispose() }
    } finally { $left.Dispose() }
}
function Compare-Value($a,$b,[string]$where) {
    $left = ConvertTo-Json -InputObject $a -Depth 100 -Compress
    $right = ConvertTo-Json -InputObject $b -Depth 100 -Compress
    if (![string]::Equals($left,$right,[StringComparison]::Ordinal)) { throw "First mismatch in $where" }
}

$plan = Read-Result 'plan.json'
$baseline = @{}
$frames = @{}
$jobs = @($plan.workers.Values | ForEach-Object { $_.queue } | Sort-Object index)
foreach ($job in $jobs) {
    $key = $job.scenario
    $i = $job.index
    try {
        $trace = Read-Result "$i.trace"
        $report = Read-Result "$i.report"
        if ($trace.steps.Count -ne $report.decisions -or $report.profile.rng.Count -ne (1 + $trace.steps.Count) -or
            $report.profile.ticks -ne $report.tick -or $report.profile.rng[0].tick -ne $trace.initial.tick) {
            throw 'Incomplete trace or RNG profile'
        }
        $trace.meta.Remove('session')
        if (!$baseline.ContainsKey($key)) {
            $baseline[$key] = @{trace=$trace; report=$report; program=$job.sha256; index=$i}
        }
        $first = $baseline[$key]
        Compare-Value $first.program $job.sha256 'program'
        Compare-Value $first.trace.meta $trace.meta 'scenario identity'
        Compare-Value $first.report.initial $report.initial 'initial checks'
        Compare-Value $first.trace.initial $trace.initial 'initial state'
        Compare-Value $first.report.profile.rng[0] $report.profile.rng[0] 'initial RNG'
        if ($job.page) {
            $path = (Get-Item -LiteralPath "$Directory/$i.jsonl").FullName
            $digest = (Get-FileHash -LiteralPath $path).Hash
            if (!$frames.ContainsKey($key)) { $frames[$key] = @{path=$path; digest=$digest} }
            if ($frames[$key].digest -ne $digest) { Compare-Events $frames[$key].path $path }
            if ($digest -ne $report.frames.sha256) { throw 'Frame file digest mismatch' }
        }
        for ($n=0; $n -lt [Math]::Max($first.trace.steps.Count,$trace.steps.Count); $n++) {
            $where = "decision $($n+1) tick $($first.trace.steps[$n].after.tick)"
            Compare-Value $first.trace.steps[$n] $trace.steps[$n] $where
            if ($report.profile.rng[$n+1].tick -ne $trace.steps[$n].after.tick) { throw "RNG sample time at $where" }
            Compare-Value $first.report.profile.rng[$n+1] $report.profile.rng[$n+1] "RNG at $where"
        }
        foreach ($field in 'tick','phase','round','lives','cash','decisions') {
            Compare-Value $first.report[$field] $report[$field] "final $field"
        }
        $stats = Read-Result "$i.stats"
        [pscustomobject]@{job=$i; scenario=$key; baseline=$first.index; batch=$job.batch; page=$job.page
            calls=$stats.requests; nativeTPS=[int]($stats.ticks/$stats.native)
            wallTPS=[int]($stats.ticks/$stats.wall); seconds=[Math]::Round($stats.wall,3)}
    } catch {
        throw "Scenario $key job $i compared with job $($baseline[$key].index). $_"
    }
}
