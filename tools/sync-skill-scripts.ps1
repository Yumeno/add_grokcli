param([switch]$Check)
$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path -Parent $PSScriptRoot
$SourceDir = Join-Path $RepoRoot "scripts"
$SkillRoots = @(
    (Join-Path $RepoRoot ".agents\skills"),
    (Join-Path $RepoRoot ".claude\skills")
)
$CommonScripts = @("grok-wrapper.ps1", "grok-wrapper.sh")
$ImplementScripts = $CommonScripts + @(
    "grok-implement.ps1", "grok-implement.sh",
    "grok-verify.ps1", "grok-verify.sh",
    "grok-implement-safety.txt"
)
function Get-ExpectedScripts([string]$SkillName) {
    if ($SkillName -eq "grok-implement") { return $ImplementScripts }
    return $CommonScripts
}
function Compare-FileBytes([string]$Left, [string]$Right) {
    if (-not (Test-Path -LiteralPath $Right -PathType Leaf)) { return $false }
    $leftBytes = [IO.File]::ReadAllBytes($Left)
    $rightBytes = [IO.File]::ReadAllBytes($Right)
    if ($leftBytes.Length -ne $rightBytes.Length) { return $false }
    for ($i = 0; $i -lt $leftBytes.Length; $i++) {
        if ($leftBytes[$i] -ne $rightBytes[$i]) { return $false }
    }
    return $true
}
$mismatches = New-Object Collections.Generic.List[string]
foreach ($skillRoot in $SkillRoots) {
    if (-not (Test-Path -LiteralPath $skillRoot -PathType Container)) { continue }
    foreach ($skill in Get-ChildItem -LiteralPath $skillRoot -Directory) {
        $targetDir = Join-Path $skill.FullName "scripts"
        $expected = @(Get-ExpectedScripts $skill.Name)
        if ($Check) {
            foreach ($name in $expected) {
                if (-not (Compare-FileBytes (Join-Path $SourceDir $name) (Join-Path $targetDir $name))) {
                    $mismatches.Add("$($skill.FullName): $name")
                }
            }
            if (Test-Path -LiteralPath $targetDir -PathType Container) {
                foreach ($extra in Get-ChildItem -LiteralPath $targetDir -File) {
                    if ($expected -notcontains $extra.Name) { $mismatches.Add("$($skill.FullName): unexpected $($extra.Name)") }
                }
            } else { $mismatches.Add("$($skill.FullName): scripts directory missing") }
        } else {
            New-Item -ItemType Directory -Path $targetDir -Force | Out-Null
            foreach ($existing in Get-ChildItem -LiteralPath $targetDir -File -ErrorAction SilentlyContinue) {
                if ($expected -notcontains $existing.Name) { Remove-Item -LiteralPath $existing.FullName -Force }
            }
            foreach ($name in $expected) {
                Copy-Item -LiteralPath (Join-Path $SourceDir $name) -Destination (Join-Path $targetDir $name) -Force
            }
        }
    }
}
if ($mismatches.Count) {
    $mismatches | ForEach-Object { Write-Output $_ }
    exit 1
}
if ($Check) { Write-Output "skill scripts are in sync" } else { Write-Output "skill scripts synced" }
