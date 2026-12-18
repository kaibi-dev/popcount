[CmdletBinding()]
param([string]$GameDir = $env:BTD6_DIR, [switch]$Arm, [switch]$Headless, [switch]$ContinueOnline, [switch]$OfflineTests, [string]$CaptureDir)
$ErrorActionPreference = 'Stop'
if (-not $GameDir) { throw 'Set BTD6_DIR or supply -GameDir.' }
if ($Arm -and $Headless) { throw 'Choose either -Arm for observation or -Headless for private simulation.' }
if ($ContinueOnline -and !$Headless) { throw '-ContinueOnline requires -Headless.' }
if ($OfflineTests -and (!$Headless -or $ContinueOnline)) { throw 'Use -OfflineTests with -Headless alone.' }
if ($CaptureDir -and !$Headless) { throw '-CaptureDir requires -Headless.' }
if (Get-Process -Name BloonsTD6 -ErrorAction SilentlyContinue) { throw 'Close BTD6 first.' }
$game = (Resolve-Path -LiteralPath $GameDir).Path
$target = Join-Path $game 'Mods/PopcountObserver.dll'
dotnet build "$PSScriptRoot/PopcountObserver.csproj" -c Release "-p:GameDir=$game"
if ($LASTEXITCODE -ne 0) { throw 'Build failed.' }
Copy-Item -LiteralPath "$PSScriptRoot/bin/Release/net6.0/PopcountObserver.dll" -Destination $target
if ($Arm -or $Headless) {
    $root = Join-Path $game 'UserData/Popcount'
    New-Item -ItemType Directory -Force -Path $root | Out-Null
    if ((Test-Path (Join-Path $root 'arm')) -or (Test-Path (Join-Path $root 'arm-headless'))) {
        throw 'A launch is already armed.'
    }
    $marker = if ($Headless) { 'arm-headless' } else { 'arm' }
    $choice = if ($OfflineTests) { 'offline-tests' } elseif ($ContinueOnline) { 'continue-online' } else { '' }
    if ($CaptureDir) {
        $resolvedCap = (Resolve-Path -LiteralPath $CaptureDir).Path
        $choice = if ($choice) { "$choice`ndir=$resolvedCap" } else { "dir=$resolvedCap" }
    }
    New-Item -ItemType File -Path (Join-Path $root $marker) -Value $choice | Out-Null
}
Get-FileHash -LiteralPath $target
