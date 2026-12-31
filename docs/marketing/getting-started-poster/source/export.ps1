# Exports the poster from poster.html with Microsoft Edge (headless):
#   ../exports/reelish-getting-started-4x5.png  2160 x 2700 (2x)
#   ../exports/reelish-getting-started-4x5.pdf  1080 x 1350 px page, vector text
#
#   powershell -ExecutionPolicy Bypass -File export.ps1

$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$out = Join-Path (Split-Path -Parent $here) 'exports'
New-Item -ItemType Directory -Force $out | Out-Null

$edge = @(
  "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe",
  "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe"
) | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $edge) { throw 'Microsoft Edge was not found.' }

$page = 'file:///' + ((Join-Path $here 'poster.html') -replace '\\', '/')
$profile = Join-Path $env:TEMP 'reelish-poster-edge'
$common = @('--headless=new', '--disable-gpu', '--hide-scrollbars',
  "--user-data-dir=$profile", '--allow-file-access-from-files',
  '--run-all-compositor-stages-before-draw', '--virtual-time-budget=4000')

$png = Join-Path $out 'reelish-getting-started-4x5.png'
& $edge @common '--window-size=1080,1350' '--force-device-scale-factor=2' "--screenshot=$png" $page | Out-Null

$pdf = Join-Path $out 'reelish-getting-started-4x5.pdf'
& $edge @common '--no-pdf-header-footer' "--print-to-pdf=$pdf" $page | Out-Null

Get-Item $png, $pdf | Select-Object Name, Length
