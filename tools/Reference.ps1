#requires -Version 7.4
# Orchestrate already armed, offline hosts. Never launch games, replay a
# command or select a map. Paths in the manifest are relative to its folder.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Manifest,
    [Parameter(Mandatory)][string]$Tools,
    [Parameter(Mandatory)][string]$Output
)
$ErrorActionPreference = 'Stop'
$tool = (Get-Item -LiteralPath $Tools).FullName
$base = Split-Path (Resolve-Path -LiteralPath $Manifest).Path
$config = Get-Content -LiteralPath $Manifest -Raw | ConvertFrom-Json -Depth 64
if ($config.schema -ne 1 -or !$config.workers.Count -or !$config.jobs.Count) { throw 'Invalid queue' }
$root = (New-Item -ItemType Directory -Path $Output).FullName
$workers = @{}
$leases = @()
try {
    foreach ($w in $config.workers) {
        $dir = (Get-Item -LiteralPath (Join-Path $base $w.host)).FullName
        $lease = [IO.File]::Open("$dir/runner.lock",'OpenOrCreate','ReadWrite','None')
        $leases += $lease
        $h = Get-Content -LiteralPath "$dir/host.json" -Raw | ConvertFrom-Json
        if (!$w.name -or $workers.ContainsKey($w.name) -or $h.session -cne $w.session -or
            $h.process -in $workers.Values.process -or $h.session -in $workers.Values.session -or
            $h.status -ne 'ready' -or $h.profileVersion -ne 1 -or (Test-Path -LiteralPath "$dir/request.json")) {
            throw "Duplicate, pending or unavailable host $($w.name)"
        }
        $proc = Get-Process -Id $h.process
        if ($proc.Name -ne 'BloonsTD6') { throw 'Unexpected host process' }
        $snapshot = (Get-Item -LiteralPath (Join-Path $base $w.snapshot)).FullName
        $workers[$w.name] = [ordered]@{
            host=$dir; session=$h.session; process=$h.process; started=$proc.StartTime.ToUniversalTime()
            snapshot=$snapshot; sha256=(Get-FileHash -LiteralPath $snapshot).Hash
            observer=(Get-FileHash -LiteralPath "$(Split-Path $proc.Path)/Mods/PopcountObserver.dll").Hash
            seed=$h.seed; identity=$h.expected; queue=@()
        }
    }
    $index = 0
    foreach ($j in $config.jobs) {
        $worker = $workers[$j.worker]
        if (!$worker -or !$j.scenario -or $j.batch -notin (1..4096) -or
            $j.page -notin (0..1024) -or ($j.page -and ($j.limit -lt 1 -or $j.limit -gt 1000000))) {
            throw "Invalid worker, scenario, batch, page or limit at job $index"
        }
        $program = (Get-Item -LiteralPath (Join-Path $base $j.program)).FullName
        $worker.queue += [ordered]@{
            index=$index++; scenario=$j.scenario; program=$program; sha256=(Get-FileHash -LiteralPath $program).Hash
            batch=$j.batch; page=$j.page; limit=$j.limit
        }
    }
    $plan = [ordered]@{schema=1; tools=(Get-FileHash -LiteralPath $tool).Hash; workers=$workers}
    $plan | ConvertTo-Json -Depth 64 | Set-Content -LiteralPath "$root/plan.json"
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $workers.Values | ForEach-Object -ThrottleLimit $workers.Count -Parallel {
        $ErrorActionPreference = 'Stop'
        $w = $_
        $root = $using:root
        $tool = $using:tool
        foreach ($j in $w.queue) {
            $dest = "$root/$($j.index)"
            $p = Get-Process -Id $w.process
            $h = Get-Content -LiteralPath "$($w.host)/host.json" -Raw | ConvertFrom-Json
            if ($p.StartTime.ToUniversalTime() -ne $w.started -or $h.session -cne $w.session -or
                (Test-Path -LiteralPath "$($w.host)/request.json") -or
                (Get-FileHash -LiteralPath $j.program).Hash -ne $j.sha256 -or
                (Get-FileHash -LiteralPath $w.snapshot).Hash -ne $w.sha256) { throw 'Worker or input changed' }
            $options = @('headless','--session',$w.host,'--snapshot',$w.snapshot,'--program',$j.program,
                '--profile','--batch',$j.batch,'--out',"$dest.trace")
            if ($j.page) { $options += @('--frames',"$dest.jsonl",'--page',$j.page,'--record-limit',$j.limit) }
            $before = $p.CPU
            $watch = [Diagnostics.Stopwatch]::StartNew()
            & $tool @options > "$dest.report" 2> "$dest.log"
            $watch.Stop()
            if ($LASTEXITCODE) { throw "Stopped at job $($j.index). Inspect $dest.log and the host acknowledgement." }
            $p.Refresh()
            $r = Get-Content -LiteralPath "$dest.report" -Raw | ConvertFrom-Json
            $m = $r.profile
            if ($m.rng.Count -ne 1 + $r.decisions -or $m.ticks -ne $r.tick -or
                ($j.page -and ($m.recorded -ne $m.ticks -or (Get-FileHash -LiteralPath "$dest.jsonl").Hash -ne $r.frames.sha256))) {
                throw "Invalid profile or recording at job $($j.index)"
            }
            [ordered]@{job=$j.index; wall=$watch.Elapsed.TotalSeconds; cpu=$p.CPU-$before; workingSet=$p.WorkingSet64
                native=$m.simulate/$m.frequency; loop=$m.tickLoop/$m.frequency; init=$m.init/$m.frequency
                serialize=$m.serialize/$m.frequency; write=$m.write/$m.frequency; ticks=$m.ticks
                requests=$m.requests; peakBatch=$m.maxBatch; reused=$m.sameBloonList
            } | ConvertTo-Json | Set-Content -LiteralPath "$dest.stats"
        }
    }
    $clock.Stop()
    [ordered]@{seconds=$clock.Elapsed.TotalSeconds; jobs=$index} | ConvertTo-Json | Set-Content "$root/elapsed.json"
    & "$PSScriptRoot/CompareReference.ps1" -Directory $root
} finally {
    foreach ($lease in $leases) { $lease.Dispose() }
}
