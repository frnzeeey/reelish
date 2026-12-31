# Exports the poster series from series.html with Microsoft Edge (headless):
#   ../exports/series/reelish-getting-started-N-<name>.png  2160 x 2700 (2x)
#   ../exports/series/reelish-getting-started-N-<name>.pdf  one 1080 x 1350 px page
#   ../exports/series/reelish-getting-started-series.pdf    all six, one per page
#
#   powershell -ExecutionPolicy Bypass -File export-series.ps1

$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$out = Join-Path (Split-Path -Parent $here) 'exports\series'
New-Item -ItemType Directory -Force $out | Out-Null

$edge = @(
  "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe",
  "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe"
) | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $edge) { throw 'Microsoft Edge was not found.' }

$page = 'file:///' + (Join-Path $here 'series.html').Replace('\', '/')
$profile = Join-Path $env:TEMP 'reelish-poster-edge'
$common = @('--headless=new', '--disable-gpu', '--hide-scrollbars',
  "--user-data-dir=$profile", '--allow-file-access-from-files',
  '--run-all-compositor-stages-before-draw', '--virtual-time-budget=4000')

$names = @('download-install', 'accept-terms', 'sign-in', 'add-a-source', 'press-play', 'enjoy')
for ($i = 1; $i -le 6; $i++) {
  $base = Join-Path $out ("reelish-getting-started-$i-" + $names[$i - 1])
  & $edge @common '--window-size=1080,1350' '--force-device-scale-factor=2' "--screenshot=$base.png" "$page#p$i" | Out-Null
  & $edge @common '--no-pdf-header-footer' "--print-to-pdf=$base.pdf" "$page#p$i" | Out-Null
}
& $edge @common '--no-pdf-header-footer' "--print-to-pdf=$(Join-Path $out 'reelish-getting-started-series.pdf')" $page | Out-Null

Get-ChildItem $out | Select-Object Name, Length
