# Build a single-file Windows MSI installer for dbooks.
# Usage: powershell -ExecutionPolicy Bypass -File installer\build_msi.ps1 [-WixBin <dir with heat/candle/light>] [-SkipBuild]
param(
  [string]$WixBin = $env:WIX_BIN,
  [switch]$SkipBuild
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$release = Join-Path $root 'build\windows\x64\runner\Release'
$work = Join-Path $root 'build\msi_work'
$dist = Join-Path $root 'dist'

function Find-WixTool([string]$name) {
  if ($WixBin) {
    $p = Join-Path $WixBin $name
    if (Test-Path $p) { return $p }
  }
  $cmd = Get-Command $name -ErrorAction SilentlyContinue
  if ($cmd) { return $cmd.Source }
  throw "WiX tool '$name' not found. Download WiX Toolset v3 binaries (wix314-binaries.zip), extract it, and pass -WixBin <dir> or set WIX_BIN."
}

$heat = Find-WixTool 'heat.exe'
$candle = Find-WixTool 'candle.exe'
$light = Find-WixTool 'light.exe'

$pubspec = Get-Content (Join-Path $root 'pubspec.yaml') -Raw
if ($pubspec -notmatch '(?m)^version:\s*(\d+)\.(\d+)\.(\d+)') {
  throw 'Cannot read version from pubspec.yaml'
}
$verText = "$($Matches[1]).$($Matches[2]).$($Matches[3])"
$msiVersion = "$verText.0"

if (-not $SkipBuild) {
  Push-Location $root
  try {
    & flutter build windows --release
    if ($LASTEXITCODE -ne 0) { throw 'flutter build windows --release failed' }
  } finally {
    Pop-Location
  }
}

if (-not (Test-Path (Join-Path $release 'dbooks.exe'))) {
  throw "Release build not found: $release"
}

if (Test-Path $work) { Remove-Item $work -Recurse -Force }
New-Item -ItemType Directory -Path $work | Out-Null
New-Item -ItemType Directory -Path $dist -Force | Out-Null

$filesWxs = Join-Path $work 'AppFiles.wxs'
& $heat dir $release -cg AppFiles -dr INSTALLFOLDER -gg -scom -sreg -sfrag -srd -arch x64 -var var.SourceDir -out $filesWxs
if ($LASTEXITCODE -ne 0) { throw 'heat.exe failed' }

& $candle -arch x64 "-dSourceDir=$release" "-dVersion=$msiVersion" -out (Join-Path $work 'AppFiles.wixobj') $filesWxs
if ($LASTEXITCODE -ne 0) { throw 'candle.exe (AppFiles.wxs) failed' }

& $candle -arch x64 "-dVersion=$msiVersion" "-dIconPath=$root\windows\runner\resources\app_icon.ico" -ext WixUIExtension -out (Join-Path $work 'dbooks.wixobj') (Join-Path $PSScriptRoot 'dbooks.wxs')
if ($LASTEXITCODE -ne 0) { throw 'candle.exe (dbooks.wxs) failed' }

$msi = Join-Path $dist "dbooks-$verText-x64.msi"
if (Test-Path $msi) { Remove-Item $msi -Force }
& $light -ext WixUIExtension -sice:ICE38 -sice:ICE64 -sice:ICE91 -out $msi (Join-Path $work 'dbooks.wixobj') (Join-Path $work 'AppFiles.wixobj')
if ($LASTEXITCODE -ne 0) { throw 'light.exe failed' }
Get-ChildItem $dist -Filter '*.wixpdb' -ErrorAction SilentlyContinue | Remove-Item -Force

$size = [math]::Round((Get-Item $msi).Length / 1MB, 1)
Write-Output "MSI: $msi ($size MB)"
