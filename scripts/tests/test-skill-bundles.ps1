$ErrorActionPreference = "Stop"
$Sync = Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) "tools\sync-skill-scripts.ps1"
& powershell -NoProfile -ExecutionPolicy Bypass -File $Sync -Check
if ($LASTEXITCODE -ne 0) { Write-Host "FAIL bundle check"; exit 1 }
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$skillPaths = @(
    (Join-Path $repo ".agents\skills\grok-implement\SKILL.md"),
    (Join-Path $repo ".claude\skills\grok-implement\SKILL.md")
)
foreach ($path in $skillPaths) {
    $text = [IO.File]::ReadAllText($path)
    if ($text -notmatch '画像・動画の生成・編集') { Write-Host "FAIL missing caller section: $path"; exit 1 }
    if ($text -notmatch 'references/imagine\.md') { Write-Host "FAIL caller does not read bundled imagine.md: $path"; exit 1 }
    if ($text -match 'imagine-spec\\SKILL\.md') { Write-Host "FAIL caller still opens imagine-spec: $path"; exit 1 }
}
Write-Host "OK bundle check"
