# Downloads the latest windows-* GitHub release and updates the local install.
# Usage: powershell -ExecutionPolicy Bypass -File tools/update_windows.ps1 [-Tag windows-56] [-NoRelaunch]
param(
  [string]$Tag,
  [switch]$NoRelaunch
)

$ErrorActionPreference = 'Stop'

if (-not $Tag) {
  $releases = gh release list --limit 30 --json tagName | ConvertFrom-Json
  $Tag = ($releases | Where-Object { $_.tagName -like 'windows-*' } | Select-Object -First 1).tagName
  if (-not $Tag) {
    throw 'Could not find any windows-* release on GitHub.'
  }
}

$asset = "sheettick-$Tag.zip"
$installDir = Join-Path $env:LOCALAPPDATA 'Programs\SheetTick'
$exe = Join-Path $installDir 'sheettick.exe'
$tmp = Join-Path $env:TEMP "sheettick-update-$Tag"

if (Test-Path $tmp) {
  Remove-Item -Recurse -Force $tmp
}
New-Item -ItemType Directory -Path $tmp | Out-Null

try {
  Write-Host "Downloading $Tag ($asset)..."
  gh release download $Tag --pattern $asset --dir $tmp
  $zip = Join-Path $tmp $asset
  if (-not (Test-Path $zip)) {
    throw "Expected asset $asset was not downloaded."
  }

  $running = Get-Process -Name sheettick -ErrorAction SilentlyContinue
  if ($running) {
    Write-Host 'Stopping running SheetTick...'
    $running | Stop-Process -Force
    Start-Sleep -Milliseconds 600
  }

  New-Item -ItemType Directory -Path $installDir -Force | Out-Null
  Write-Host "Extracting to $installDir..."
  Expand-Archive -Path $zip -DestinationPath $installDir -Force
} finally {
  if (Test-Path $tmp) {
    Remove-Item -Recurse -Force $tmp
  }
}

if (-not $NoRelaunch -and (Test-Path $exe)) {
  Write-Host 'Relaunching SheetTick...'
  Start-Process $exe
}

Write-Host "Updated local SheetTick to $Tag."
