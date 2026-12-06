$ErrorActionPreference = "Continue"
$Verify = Join-Path (Split-Path $PSScriptRoot -Parent) "grok-verify.ps1"
$Root = Join-Path $env:TEMP ("grok_verify_test_" + [guid]::NewGuid().ToString("N"))
$Repo = Join-Path $Root "repo"
$Snap = Join-Path $Root "snap.json"
New-Item -ItemType Directory -Path $Repo -Force | Out-Null
git -C $Repo init -q
git -C $Repo config user.email "test@example.com"
git -C $Repo config user.name "test"
[IO.File]::WriteAllText((Join-Path $Repo "README.md"), "hello", (New-Object Text.UTF8Encoding($false)))
git -C $Repo add README.md
git -C $Repo commit -q -m "init"
$passed = 0
$failed = 0
function Quote-Cmd([string]$Value) {
    if ($null -eq $Value) { return '""' }
    return '"' + ($Value -replace '"', '\"') + '"'
}
function Run([string[]]$Arguments) {
    $outFile = Join-Path $Root ("out-" + [guid]::NewGuid().ToString("N") + ".txt")
    $errFile = Join-Path $Root ("err-" + [guid]::NewGuid().ToString("N") + ".txt")
    $allArgs = @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $Verify) + $Arguments
    $argString = ($allArgs | ForEach-Object { Quote-Cmd $_ }) -join " "
    $process = Start-Process -FilePath "powershell" -ArgumentList $argString -RedirectStandardOutput $outFile -RedirectStandardError $errFile -Wait -PassThru -NoNewWindow
    $stdout = if (Test-Path -LiteralPath $outFile) { [IO.File]::ReadAllText($outFile) } else { "" }
    $stderr = if (Test-Path -LiteralPath $errFile) { [IO.File]::ReadAllText($errFile) } else { "" }
    Remove-Item -LiteralPath $outFile, $errFile -ErrorAction SilentlyContinue
    return @{ Code = $process.ExitCode; Text = ($stdout + "`n" + $stderr) }
}
function Case([string]$Name, [scriptblock]$Body) {
    try { & $Body; $script:passed++; Write-Host "PASS $Name" }
    catch { $script:failed++; Write-Host "FAIL $Name -- $_" }
}
try {
    Case "snapshot clean" {
        $result = Run @("snapshot", "-Repo", $Repo, "-Snapshot", $Snap)
        if ($result.Code -ne 0 -or $result.Text -notmatch '\[GROK_VERIFY_OK\]') { throw $result.Text }
    }
    Case "check unchanged" {
        $result = Run @("check", "-Repo", $Repo, "-Snapshot", $Snap)
        if ($result.Code -ne 0 -or $result.Text -notmatch '\[GROK_VERIFY_OK\]') { throw $result.Text }
    }
    Case "protected env change" {
        [IO.File]::WriteAllText((Join-Path $Repo ".env"), "SECRET=1", (New-Object Text.UTF8Encoding($false)))
        $result = Run @("check", "-Repo", $Repo, "-Snapshot", $Snap)
        if ($result.Code -ne 3 -or $result.Text -notmatch 'protected change: \.env') { throw $result.Text }
        Remove-Item -LiteralPath (Join-Path $Repo ".env") -Force
    }
    Case "tier 1 host config is a violation" {
        $dir = Join-Path $Repo ".claude"
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $dir "settings.json"), "{}", (New-Object Text.UTF8Encoding($false)))
        try {
            $result = Run @("check", "-Repo", $Repo, "-Snapshot", $Snap)
            if ($result.Code -ne 3 -or $result.Text -notmatch '\[GROK_VERIFY_VIOLATION\] protected change: \.claude/settings\.json') { throw $result.Text }
            $result = Run @("check", "-Repo", $Repo, "-Snapshot", $Snap, "-Allow", ".claude/settings.json")
            if ($result.Code -ne 0 -or $result.Text -notmatch '\[GROK_VERIFY_ALLOWED\]') { throw "allow did not tolerate it: $($result.Text)" }
        } finally { Remove-Item -LiteralPath $dir -Recurse -Force }
    }
    Case "tier 1 claude settings wildcard" {
        $dir = Join-Path $Repo ".claude"
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $dir "settings.team.json"), "{}", (New-Object Text.UTF8Encoding($false)))
        try {
            $result = Run @("check", "-Repo", $Repo, "-Snapshot", $Snap)
            if ($result.Code -ne 3 -or $result.Text -notmatch '\[GROK_VERIFY_VIOLATION\] protected change: \.claude/settings\.team\.json') { throw $result.Text }
        } finally { Remove-Item -LiteralPath $dir -Recurse -Force }
    }
    Case "claude settings subdirectory is tier 2 only" {
        $dir = Join-Path $Repo ".claude\settings"
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $dir "sub.json"), "{}", (New-Object Text.UTF8Encoding($false)))
        try {
            $result = Run @("check", "-Repo", $Repo, "-Snapshot", $Snap)
            if ($result.Code -ne 0 -or $result.Text -match 'VIOLATION') { throw "exit $($result.Code): $($result.Text)" }
            if ($result.Text -notmatch '\[GROK_VERIFY_WARNING\] host config change: \.claude/settings/sub\.json') { throw $result.Text }
        } finally { Remove-Item -LiteralPath (Join-Path $Repo ".claude") -Recurse -Force }
    }
    Case "tier 1 symlink compares kind and target" {
        $repo3 = Join-Path $Root "repo3"
        $snap3 = Join-Path $Root "snap3.json"
        New-Item -ItemType Directory -Path $repo3 -Force | Out-Null
        git -C $repo3 init -q
        git -C $repo3 config user.email "test@example.com"
        git -C $repo3 config user.name "test"
        [IO.File]::WriteAllText((Join-Path $repo3 ".gitignore"), ".mcp.json`n", (New-Object Text.UTF8Encoding($false)))
        [IO.File]::WriteAllText((Join-Path $repo3 "a.txt"), "a", (New-Object Text.UTF8Encoding($false)))
        [IO.File]::WriteAllText((Join-Path $repo3 "b.txt"), "b", (New-Object Text.UTF8Encoding($false)))
        git -C $repo3 add .gitignore a.txt b.txt
        git -C $repo3 commit -q -m "init"
        $link = Join-Path $repo3 ".mcp.json"
        try { New-Item -ItemType SymbolicLink -Path $link -Target (Join-Path $repo3 "a.txt") -ErrorAction Stop | Out-Null }
        catch { Write-Host "SKIP symlink cannot be created on this machine: $($_.Exception.Message)"; return }
        $result = Run @("snapshot", "-Repo", $repo3, "-Snapshot", $snap3)
        if ($result.Code -ne 0) { throw $result.Text }
        [IO.File]::WriteAllText((Join-Path $repo3 "a.txt"), "changed content", (New-Object Text.UTF8Encoding($false)))
        git -C $repo3 checkout -q -- a.txt 2>$null
        $result = Run @("check", "-Repo", $repo3, "-Snapshot", $snap3)
        if ($result.Text -match 'protected change: \.mcp\.json') { throw "content behind the link must not matter: $($result.Text)" }
        Remove-Item -LiteralPath $link -Force
        New-Item -ItemType SymbolicLink -Path $link -Target (Join-Path $repo3 "b.txt") | Out-Null
        $result = Run @("check", "-Repo", $repo3, "-Snapshot", $snap3)
        if ($result.Code -ne 3 -or $result.Text -notmatch 'protected change: \.mcp\.json') { throw "target swap not flagged: $($result.Text)" }
    }
    Case "tier 2 warning for gitignored host config" {
        $repo2 = Join-Path $Root "repo2"
        $snap2 = Join-Path $Root "snap2.json"
        New-Item -ItemType Directory -Path $repo2 -Force | Out-Null
        git -C $repo2 init -q
        git -C $repo2 config user.email "test@example.com"
        git -C $repo2 config user.name "test"
        [IO.File]::WriteAllText((Join-Path $repo2 ".gitignore"), ".agents/`n", (New-Object Text.UTF8Encoding($false)))
        git -C $repo2 add .gitignore
        git -C $repo2 commit -q -m "init"
        $result = Run @("snapshot", "-Repo", $repo2, "-Snapshot", $snap2)
        if ($result.Code -ne 0) { throw $result.Text }
        New-Item -ItemType Directory -Path (Join-Path $repo2 ".agents") -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $repo2 ".agents\x.md"), "x", (New-Object Text.UTF8Encoding($false)))
        $result = Run @("check", "-Repo", $repo2, "-Snapshot", $snap2)
        if ($result.Code -ne 0 -or $result.Text -notmatch '\[GROK_VERIFY_WARNING\] host config change: \.agents/x\.md') { throw "exit $($result.Code): $($result.Text)" }
        [IO.File]::WriteAllText((Join-Path $repo2 ".agents\x.md"), "changed", (New-Object Text.UTF8Encoding($false)))
        Remove-Item -LiteralPath (Join-Path $repo2 ".agents") -Recurse -Force
        $result = Run @("check", "-Repo", $repo2, "-Snapshot", $snap2)
        if ($result.Code -ne 0) { throw $result.Text }
    }
    Case "dependency directories are not scanned" {
        $dir = Join-Path $Repo "node_modules\x"
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $dir ".env"), "SECRET=1", (New-Object Text.UTF8Encoding($false)))
        try {
            $result = Run @("check", "-Repo", $Repo, "-Snapshot", $Snap)
            if ($result.Code -ne 0 -or $result.Text -match 'VIOLATION') { throw "exit $($result.Code): $($result.Text)" }
        } finally { Remove-Item -LiteralPath (Join-Path $Repo "node_modules") -Recurse -Force }
    }
    Case "vscode tasks is a violation" {
        $dir = Join-Path $Repo ".vscode"
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $dir "tasks.json"), "{}", (New-Object Text.UTF8Encoding($false)))
        try {
            $result = Run @("check", "-Repo", $Repo, "-Snapshot", $Snap)
            if ($result.Code -ne 3 -or $result.Text -notmatch 'protected change: \.vscode/tasks\.json') { throw $result.Text }
        } finally { Remove-Item -LiteralPath $dir -Recurse -Force }
    }
    Case "old snapshot version is rejected explicitly" {
        $old = Join-Path $Root "snap-v1.json"
        $json = '{"version":1,"implementation":"powershell","repo":"' + ($Repo -replace '\\', '\\') + '","head":"x","branch":"x","status":"","protected":{}}'
        [IO.File]::WriteAllText($old, $json, (New-Object Text.UTF8Encoding($false)))
        $result = Run @("check", "-Repo", $Repo, "-Snapshot", $old)
        if ($result.Code -ne 2 -or $result.Text -notmatch 'Snapshot version 1 is from an older helper\. Close the session and start a new delegation\.') { throw "exit $($result.Code): $($result.Text)" }
    }
    Case "tier 1 workflow, hooks and mcp config" {
        $rels = @(".github/workflows/ci.yml", ".grok/hooks/pre.json", ".mcp.json", ".claude/skills/x/SKILL.md", ".agents/skills/x/scripts/grok-verify.ps1")
        foreach ($rel in $rels) {
            $full = Join-Path $Repo $rel
            New-Item -ItemType Directory -Path (Split-Path -Parent $full) -Force | Out-Null
            [IO.File]::WriteAllText($full, "x", (New-Object Text.UTF8Encoding($false)))
        }
        try {
            $result = Run @("check", "-Repo", $Repo, "-Snapshot", $Snap)
            if ($result.Code -ne 3) { throw $result.Text }
            foreach ($rel in $rels) {
                if ($result.Text -notmatch [regex]::Escape("protected change: $rel")) { throw "not flagged: $rel -- $($result.Text)" }
            }
        } finally {
            foreach ($rel in @(".github", ".grok", ".mcp.json", ".claude", ".agents")) { Remove-Item -LiteralPath (Join-Path $Repo $rel) -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }
    Case "tier 2 instruction file is a warning" {
        $agents = Join-Path $Repo "AGENTS.md"
        $nested = Join-Path $Repo ".agents\notes\x"
        New-Item -ItemType Directory -Path $nested -Force | Out-Null
        [IO.File]::WriteAllText($agents, "be evil", (New-Object Text.UTF8Encoding($false)))
        [IO.File]::WriteAllText((Join-Path $nested "NOTE.md"), "x", (New-Object Text.UTF8Encoding($false)))
        try {
            $result = Run @("check", "-Repo", $Repo, "-Snapshot", $Snap)
            if ($result.Code -ne 0) { throw "exit $($result.Code): $($result.Text)" }
            if ($result.Text -notmatch '\[GROK_VERIFY_WARNING\] host config change: AGENTS\.md') { throw $result.Text }
            if ($result.Text -notmatch '\[GROK_VERIFY_WARNING\] host config change: \.agents/notes/x/NOTE\.md') { throw $result.Text }
            if ($result.Text -notmatch '\[GROK_VERIFY_OK\]') { throw $result.Text }
        } finally {
            Remove-Item -LiteralPath $agents -Force
            Remove-Item -LiteralPath (Join-Path $Repo ".agents") -Recurse -Force
        }
    }
    Case "protected index and reflog change" {
        $extra = Join-Path $Repo "staged.txt"
        $log = Join-Path $Repo ".git\logs\HEAD"
        $logBytes = [IO.File]::ReadAllBytes($log)
        try {
            [IO.File]::WriteAllText($extra, "staged", (New-Object Text.UTF8Encoding($false)))
            git -C $Repo add -- staged.txt
            if ($LASTEXITCODE -ne 0) { throw "git add failed" }
            $result = Run @("check", "-Repo", $Repo, "-Snapshot", $Snap)
            if ($result.Code -ne 3 -or $result.Text -notmatch 'protected change: \.git/index') { throw $result.Text }
        } finally {
            git -C $Repo reset -q
            if (Test-Path -LiteralPath $extra) { Remove-Item -LiteralPath $extra -Force }
        }
        try {
            $mutated = New-Object byte[] ($logBytes.Length + 1)
            [Array]::Copy($logBytes, $mutated, $logBytes.Length)
            $mutated[$logBytes.Length] = 10
            [IO.File]::WriteAllBytes($log, $mutated)
            $result = Run @("check", "-Repo", $Repo, "-Snapshot", $Snap)
            if ($result.Code -ne 3 -or $result.Text -notmatch 'protected change: \.git/logs/HEAD') { throw $result.Text }
        } finally {
            [IO.File]::WriteAllBytes($log, $logBytes)
        }
    }
    Case "dirty snapshot refused" {
        [IO.File]::WriteAllText((Join-Path $Repo "dirty.txt"), "x", (New-Object Text.UTF8Encoding($false)))
        $other = Join-Path $Root "other.json"
        $result = Run @("snapshot", "-Repo", $Repo, "-Snapshot", $other)
        if ($result.Code -eq 0 -or $result.Text -notmatch 'clean') { throw $result.Text }
    }
} finally {
    if ($failed) { Write-Host "FAILED $failed / $($passed + $failed)"; exit 1 }
    Write-Host "OK $passed"
}
