# Installs the SAO: Echoes of Aincrad VR mod into UEVR's per-game folder.
#   scripts\sao_hud.lua      -> <game>\scripts\            (small loader, rarely changes)
#   data\sao_hud_module.lua  -> <game>\data\               (real logic, hot-reloaded by the loader)
# Usage:  .\install.ps1
# After the first run (and one script reset in UEVR), later runs apply to the running game
# within about a second - no restart needed.

param([switch]$WithMotion)  # motion controls are opt-in until proven in the headset
$ErrorActionPreference = 'Stop'
$gameProcess = 'EchoesofAincrad-Win64-Shipping'
$root = Join-Path $env:APPDATA "UnrealVRMod\$gameProcess"
$scriptsTarget = Join-Path $root 'scripts'
$dataTarget = Join-Path $root 'data'

New-Item -ItemType Directory -Force $scriptsTarget | Out-Null
New-Item -ItemType Directory -Force $dataTarget | Out-Null

Copy-Item -Path (Join-Path $PSScriptRoot 'scripts\*.lua') -Destination $scriptsTarget -Force
Get-ChildItem (Join-Path $PSScriptRoot 'data\*.lua') | Where-Object { $WithMotion -or $_.Name -ne 'sao_motion_module.lua' } | Copy-Item -Destination $dataTarget -Force

Write-Host "Loader  -> $scriptsTarget"
Get-ChildItem $scriptsTarget -Filter *.lua | ForEach-Object { Write-Host "  $($_.Name)" }
Write-Host "Module  -> $dataTarget"
Get-ChildItem $dataTarget -Filter sao_*.lua | ForEach-Object { Write-Host "  $($_.Name)" }
