$ErrorActionPreference = "Continue"
$Scripts = Split-Path $PSScriptRoot -Parent
$Root = Join-Path $env:TEMP ("grok_install_test_" + [guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Path $Root -Force | Out-Null
$passed = 0
$failed = 0
function Case([string]$Name, [scriptblock]$Body) {
    try { & $Body; $script:passed++; Write-Host "PASS $Name" }
    catch { $script:failed++; Write-Host "FAIL $Name -- $_" }
}
function Install-Case([string]$Script, [string]$SourceKind) {
    $dest = Join-Path $Root ([guid]::NewGuid().ToString("N"))
    $keeper = Join-Path $dest "skills\keep-me"
    New-Item -ItemType Directory -Path $keeper -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $keeper "SKILL.md"), "keep", (New-Object Text.UTF8Encoding($false)))
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Scripts $Script) -DestinationRoot $dest
    if ($LASTEXITCODE -ne 0) { throw "installer exit $LASTEXITCODE" }
    foreach ($name in @("ask-grok", "ask-grok-with-context", "grok-implement", "list-grok-models", "set-grok-model")) {
        $skill = Join-Path $dest "skills\$name\SKILL.md"
        if (-not (Test-Path -LiteralPath $skill)) { throw "missing $name" }
    }
    if (-not (Test-Path -LiteralPath (Join-Path $keeper "SKILL.md"))) { throw "unrelated skill removed" }
    $installed = Get-Content -LiteralPath (Join-Path $dest "skills\ask-grok\SKILL.md") -Raw -Encoding UTF8
    if ($SourceKind -eq "claude" -and $installed -notmatch 'disable-model-invocation:\s*true') { throw "claude frontmatter missing" }
    if ($SourceKind -eq "agents" -and $installed -match 'disable-model-invocation') { throw "agents copy must not carry claude frontmatter" }
}
try {
    Case "codex" { Install-Case "install-for-codex.ps1" "agents" }
    Case "claude" { Install-Case "install-for-claude-code.ps1" "claude" }
    Case "antigravity" { Install-Case "install-for-antigravity.ps1" "agents" }
} finally {
    if ($failed) { Write-Host "FAILED $failed / $($passed + $failed)"; exit 1 }
    Write-Host "OK $passed"
}
