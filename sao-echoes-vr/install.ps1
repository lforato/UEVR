# Copies the SAO: Echoes of Aincrad VR scripts into UEVR's per-game folder.
# Usage:  .\install.ps1
# UEVR reads Lua scripts from %APPDATA%\UnrealVRMod\<game process name>\scripts

$ErrorActionPreference = 'Stop'
$gameProcess = 'EchoesofAincrad-Win64-Shipping'
$target = Join-Path $env:APPDATA "UnrealVRMod\$gameProcess\scripts"
$source = Join-Path $PSScriptRoot 'scripts'

New-Item -ItemType Directory -Force $target | Out-Null
Copy-Item -Path (Join-Path $source '*.lua') -Destination $target -Force

Write-Host "Installed scripts to: $target"
Get-ChildItem $target -Filter *.lua | ForEach-Object { Write-Host "  $($_.Name)" }
