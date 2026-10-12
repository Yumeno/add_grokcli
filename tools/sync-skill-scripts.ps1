param([switch]$Check)
$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path -Parent $PSScriptRoot
$SourceDir = Join-Path $RepoRoot "scripts"
$ReferenceSourceDir = Join-Path $RepoRoot "docs\references"
$SkillRoots = @(
    (Join-Path $RepoRoot ".agents\skills"),
    (Join-Path $RepoRoot ".claude\skills")
)
$CommonScripts = @("grok-wrapper.ps1", "grok-wrapper.sh")
$ImplementScripts = $CommonScripts + @(
    "grok-implement.ps1", "grok-implement.sh",
    "grok-verify.ps1", "grok-verify.sh",
    "grok-implement-safety.txt",
    "grok-artifact.ps1", "grok-artifact.sh"
)
function Get-ExpectedScripts([string]$SkillName) {
    if ($SkillName -eq "grok-implement") { return $ImplementScripts }
    return $CommonScripts
}
function Get-ExpectedReferences([string]$SkillName) {
    if ($SkillName -eq "grok-implement") { return @("imagine.md") }
    return @()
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
        $referenceTargetDir = Join-Path $skill.FullName "references"
        $expectedReferences = @(Get-ExpectedReferences $skill.Name)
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
            if ($expectedReferences.Count -eq 0) {
                if (Test-Path -LiteralPath $referenceTargetDir -PathType Container) {
                    $mismatches.Add("$($skill.FullName): unexpected references directory")
                }
            } else {
                foreach ($name in $expectedReferences) {
                    if (-not (Compare-FileBytes (Join-Path $ReferenceSourceDir $name) (Join-Path $referenceTargetDir $name))) {
                        $mismatches.Add("$($skill.FullName): references/$name")
                    }
                }
                if (Test-Path -LiteralPath $referenceTargetDir -PathType Container) {
                    foreach ($extra in Get-ChildItem -LiteralPath $referenceTargetDir -File) {
                        if ($expectedReferences -notcontains $extra.Name) {
                            $mismatches.Add("$($skill.FullName): unexpected reference $($extra.Name)")
                        }
                    }
                } else { $mismatches.Add("$($skill.FullName): references directory missing") }
            }
        } else {
            New-Item -ItemType Directory -Path $targetDir -Force | Out-Null
            foreach ($existing in Get-ChildItem -LiteralPath $targetDir -File -ErrorAction SilentlyContinue) {
                if ($expected -notcontains $existing.Name) { Remove-Item -LiteralPath $existing.FullName -Force }
            }
            foreach ($name in $expected) {
                Copy-Item -LiteralPath (Join-Path $SourceDir $name) -Destination (Join-Path $targetDir $name) -Force
            }
            if ($expectedReferences.Count -eq 0) {
                if (Test-Path -LiteralPath $referenceTargetDir -PathType Container) {
                    Remove-Item -LiteralPath $referenceTargetDir -Recurse -Force
                }
            } else {
                New-Item -ItemType Directory -Path $referenceTargetDir -Force | Out-Null
                foreach ($existing in Get-ChildItem -LiteralPath $referenceTargetDir -File -ErrorAction SilentlyContinue) {
                    if ($expectedReferences -notcontains $existing.Name) { Remove-Item -LiteralPath $existing.FullName -Force }
                }
                foreach ($name in $expectedReferences) {
                    Copy-Item -LiteralPath (Join-Path $ReferenceSourceDir $name) -Destination (Join-Path $referenceTargetDir $name) -Force
                }
            }
        }
    }
}
if ($mismatches.Count) {
    $mismatches | ForEach-Object { Write-Output $_ }
    exit 1
}
if ($Check) { Write-Output "skill scripts are in sync" } else { Write-Output "skill scripts synced" }
