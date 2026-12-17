# Static source dependencies, including standalone Zig roots. Run from any directory.
[CmdletBinding()]
param([switch]$Members)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path "$PSScriptRoot/../native").Path
$forward = @{}
$reverse = @{}
$violations = [Collections.Generic.List[string]]::new()
foreach ($file in Get-ChildItem -LiteralPath $root -Filter *.zig -Recurse -File) {
    $name = [IO.Path]::GetRelativePath($root,$file.FullName).Replace('\','/')
    $forward[$name] = @()
    $source = [IO.File]::ReadAllText($file.FullName) -replace '(?m)^\s*//.*$', ''
    foreach ($hit in [regex]::Matches($source,'@import\("([^"]+\.zig)"\)')) {
        $path = [IO.Path]::GetFullPath($hit.Groups[1].Value,$file.DirectoryName)
        $dep = [IO.Path]::GetRelativePath($root,$path).Replace('\','/')
        if ($forward[$name] -contains $dep) { continue }
        $forward[$name] += $dep
        $reverse[$dep] = @($reverse[$dep]) + $name
        if (($name -like 'core/*' -and $dep -notlike 'core/*') -or
            ($name -notmatch '^boss/(calendar|compile|project)\.zig$' -and $name -match '^(core|combat|bloons|towers|sim|maps|economy|boss)/' -and $dep -match '^(replay|bridge|ingest|assets)/') -or
            ($name -match '^(combat/(seeking|targeting|branches|grid)|sim/(events|factory|process))\.zig$' -and $dep -match '(^|/)(world|match)\.zig$')) {
            $violations.Add("$name -> $dep")
        }
    }
}
foreach ($dep in $reverse.Keys) {
    if (!$forward.ContainsKey($dep)) { $violations.Add("Missing import $dep from $($reverse[$dep])") }
}
function Get-ReachableFiles($edges, $start) {
    $seen = @{}
    $queue = [Collections.Generic.Stack[string]]::new()
    $queue.Push($start)
    while ($queue.Count) {
        $item = $queue.Pop()
        if ($seen.ContainsKey($item)) { continue }
        $seen[$item] = $true
        foreach ($next in $edges[$item]) { if ($next) { $queue.Push($next) } }
    }
    return $seen
}
$world = @($forward.Keys | Where-Object { $_ -match '(^|/)world\.zig$' })
if ($world.Count -ne 1) { throw 'Expected one world.zig' }
$uses = Get-ReachableFiles $forward $world[0]
$users = Get-ReachableFiles $reverse $world[0]
$cycle = @($uses.Keys | Where-Object { $users.ContainsKey($_) } | Sort-Object)
[pscustomobject]@{
    Files = $forward.Count
    Root = @($forward.Keys | Where-Object { $_ -notmatch '/' }).Count
    WorldCycle = $cycle.Count
    DirectWorldImports = @($reverse[$world[0]] | Where-Object { $_ }).Count
}
if ($Members) { $cycle }
if ($violations.Count) { throw ($violations -join [Environment]::NewLine) }
