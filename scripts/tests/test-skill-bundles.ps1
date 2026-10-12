$ErrorActionPreference = "Stop"
$Sync = Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) "tools\sync-skill-scripts.ps1"
& powershell -NoProfile -ExecutionPolicy Bypass -File $Sync -Check
if ($LASTEXITCODE -ne 0) { Write-Host "FAIL bundle check"; exit 1 }
Write-Host "OK bundle check"
