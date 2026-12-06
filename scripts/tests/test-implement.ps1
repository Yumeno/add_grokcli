$ErrorActionPreference = "Continue"
$Implement = Join-Path (Split-Path $PSScriptRoot -Parent) "grok-implement.ps1"
$Root = Join-Path $env:TEMP ("grok_impl_test_" + [guid]::NewGuid().ToString("N"))
$Repo = Join-Path $Root "repo"
$Session = Join-Path $Root "session.json"
$Spec = Join-Path $Root "spec.txt"
New-Item -ItemType Directory -Path $Repo -Force | Out-Null
git -C $Repo init -q
git -C $Repo config user.email "test@example.com"
git -C $Repo config user.name "test"
[IO.File]::WriteAllText((Join-Path $Repo "README.md"), "hello", (New-Object Text.UTF8Encoding($false)))
git -C $Repo add README.md
git -C $Repo commit -q -m "init"
[IO.File]::WriteAllText($Spec, "Add hello.txt", (New-Object Text.UTF8Encoding($false)))
$env:GROK_BIN = Join-Path $PSScriptRoot "grok.cmd"
$env:GROK_WRAPPER_CONFIG = Join-Path $Root "grok-wrapper.conf"
$env:FAKE_ARGS = Join-Path $Root "args.txt"
$env:FAKE_MODE = "success"
$passed = 0
$failed = 0
function Quote-Cmd([string]$Value) {
    if ($null -eq $Value) { return '""' }
    return '"' + ($Value -replace '"', '\"') + '"'
}
function Run([string[]]$Arguments) {
    $outFile = Join-Path $Root ("out-" + [guid]::NewGuid().ToString("N") + ".txt")
    $errFile = Join-Path $Root ("err-" + [guid]::NewGuid().ToString("N") + ".txt")
    $allArgs = @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $Implement) + $Arguments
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
    Case "not a git repo" {
        $plain = Join-Path $Root "plain"
        New-Item -ItemType Directory -Path $plain | Out-Null
        $result = Run @("-SpecFile", $Spec, "-Repo", $plain)
        if ($result.Code -eq 0 -or $result.Text -notmatch 'not a Git working tree') { throw $result.Text }
    }
    Case "dirty tree" {
        [IO.File]::WriteAllText((Join-Path $Repo "dirty.txt"), "x", (New-Object Text.UTF8Encoding($false)))
        $result = Run @("-SpecFile", $Spec, "-Repo", $Repo, "-Session", $Session)
        Remove-Item -LiteralPath (Join-Path $Repo "dirty.txt") -Force
        if ($result.Code -eq 0 -or $result.Text -notmatch 'not clean') { throw $result.Text }
    }
    Case "session inside repo" {
        $inside = Join-Path $Repo "session.json"
        $result = Run @("-SpecFile", $Spec, "-Repo", $Repo, "-Session", $inside)
        if ($result.Code -eq 0 -or $result.Text -notmatch 'outside the repository') { throw $result.Text }
    }
    Case "media spec enables imagine" {
        [IO.File]::WriteAllText($Spec, "# 仕様`n操作: 画像生成`n取り込みファイル名: assets/hero.jpg", (New-Object Text.UTF8Encoding($false)))
        $env:FAKE_PROMPT = Join-Path $Root "media-prompt.txt"
        $result = Run @("-SpecFile", $Spec, "-Repo", $Repo)
        [IO.File]::WriteAllText($Spec, "Add hello.txt", (New-Object Text.UTF8Encoding($false)))
        if ($result.Code -ne 0) { throw $result.Text }
        $argv = Get-Content -LiteralPath $env:FAKE_ARGS -Encoding UTF8
        if ($argv -notcontains "read_file,grep,list_dir,search_replace,image_gen,image_edit,image_to_video,reference_to_video") { throw "media tools were not allowed" }
        $prompt = Get-Content -LiteralPath $env:FAKE_PROMPT -Raw -Encoding UTF8
        if ($prompt -match 'imagine-spec') { throw "prompt must not instruct the callee to read imagine-spec" }
        Remove-Item Env:FAKE_PROMPT -ErrorAction SilentlyContinue
    }
    Case "body words do not enable imagine" {
        [IO.File]::WriteAllText($Spec, "静止画を画像生成する想定でコードを書く。edit the image, image to video, 動画を作る。`n本文の操作: 画像生成 は行頭でない", (New-Object Text.UTF8Encoding($false)))
        $result = Run @("-SpecFile", $Spec, "-Repo", $Repo)
        [IO.File]::WriteAllText($Spec, "Add hello.txt", (New-Object Text.UTF8Encoding($false)))
        if ($result.Code -ne 0) { throw $result.Text }
        $argv = Get-Content -LiteralPath $env:FAKE_ARGS -Encoding UTF8
        if ($argv -contains "read_file,grep,list_dir,search_replace,image_gen,image_edit,image_to_video,reference_to_video") { throw "body words must not allow media tools" }
        if ($argv -notcontains "read_file,grep,list_dir,search_replace") { throw "code-only tools expected" }
    }
    Case "operation line must be a whole line" {
        $full = "read_file,grep,list_dir,search_replace,image_gen,image_edit,image_to_video,reference_to_video"
        [IO.File]::WriteAllText($Spec, "操作: 画像生成する予定`n操作: 画像生成（ただし実行禁止）", (New-Object Text.UTF8Encoding($false)))
        $result = Run @("-SpecFile", $Spec, "-Repo", $Repo)
        if ($result.Code -ne 0) { throw $result.Text }
        if ((Get-Content -LiteralPath $env:FAKE_ARGS -Encoding UTF8) -contains $full) { throw "trailing text must not unlock media" }
        [IO.File]::WriteAllText($Spec, "# 仕様`r`n操作：動画生成　`r`n本文", (New-Object Text.UTF8Encoding($false)))
        $result = Run @("-SpecFile", $Spec, "-Repo", $Repo)
        [IO.File]::WriteAllText($Spec, "Add hello.txt", (New-Object Text.UTF8Encoding($false)))
        if ($result.Code -ne 0) { throw $result.Text }
        if ((Get-Content -LiteralPath $env:FAKE_ARGS -Encoding UTF8) -notcontains $full) { throw "fullwidth colon and trailing fullwidth space must unlock media" }
    }
    Case "allow media override and allow mcp passthrough" {
        $result = Run @("-SpecFile", $Spec, "-Repo", $Repo, "-AllowMedia", "-AllowMcp")
        if ($result.Code -ne 0) { throw $result.Text }
        $argv = Get-Content -LiteralPath $env:FAKE_ARGS -Encoding UTF8
        if ($argv -notcontains "read_file,grep,list_dir,search_replace,image_gen,image_edit,image_to_video,reference_to_video") { throw "-AllowMedia override ignored" }
        $denied = ""
        for ($i = 0; $i -lt $argv.Count - 1; $i++) { if ($argv[$i] -eq "--disallowed-tools") { $denied = $argv[$i + 1] } }
        if ($denied -match 'search_tool' -or $denied -match 'use_tool') { throw "-AllowMcp was not passed through: $denied" }
        $result = Run @("-SpecFile", $Spec, "-Repo", $Repo)
        if ($result.Code -ne 0) { throw $result.Text }
        $argv = Get-Content -LiteralPath $env:FAKE_ARGS -Encoding UTF8
        for ($i = 0; $i -lt $argv.Count - 1; $i++) { if ($argv[$i] -eq "--disallowed-tools") { $denied = $argv[$i + 1] } }
        if ($denied -notmatch 'search_tool' -or $denied -notmatch 'use_tool') { throw "MCP meta tools must be denied by default: $denied" }
    }
    Case "sandbox warning is surfaced through implement" {
        $env:FAKE_GROK_SANDBOX_WARN = "1"
        $result = Run @("-SpecFile", $Spec, "-Repo", $Repo)
        Remove-Item Env:FAKE_GROK_SANDBOX_WARN -ErrorAction SilentlyContinue
        if ($result.Code -ne 0 -or $result.Text -notmatch 'GROK: warning=sandbox_not_enforced profile=workspace') { throw "exit $($result.Code): $($result.Text)" }
    }
    Case "delegate and continue" {
        $env:FAKE_WRITE_FILE = Join-Path $Repo "hello.txt"
        $result = Run @("-SpecFile", $Spec, "-Repo", $Repo, "-Session", $Session)
        if ($result.Code -ne 0 -or $result.Text -notmatch '\[GROK_SESSION\] round=1') { throw $result.Text }
        $argv = Get-Content -LiteralPath $env:FAKE_ARGS -Encoding UTF8
        if ($argv -notcontains "--session-id" -or $argv -contains "--resume") { throw "first call must create a session id" }
        $denied = ""
        for ($i = 0; $i -lt $argv.Count - 1; $i++) { if ($argv[$i] -eq "--disallowed-tools") { $denied = $argv[$i + 1] } }
        if ($denied -notmatch 'image_gen') { throw "code spec must keep image tools denied" }
        $result = Run @("-SpecFile", $Spec, "-Repo", $Repo, "-Session", $Session)
        if ($result.Code -ne 0 -or $result.Text -notmatch '\[GROK_SESSION\] round=2') { throw $result.Text }
        $argv = Get-Content -LiteralPath $env:FAKE_ARGS -Encoding UTF8
        if ($argv -notcontains "--resume") { throw "continuation must resume" }
        [IO.File]::WriteAllText((Join-Path $Repo "other.txt"), "y", (New-Object Text.UTF8Encoding($false)))
        $result = Run @("-SpecFile", $Spec, "-Repo", $Repo, "-Session", $Session)
        if ($result.Code -eq 0 -or $result.Text -notmatch 'outside this delegation') { throw $result.Text }
        Remove-Item -LiteralPath (Join-Path $Repo "other.txt") -Force
        $result = Run @("-Repo", $Repo, "-Session", $Session, "-CloseSession")
        if ($result.Code -ne 0 -or (Test-Path -LiteralPath $Session)) { throw $result.Text }
    }
    Case "duplicate keys in the session file are rejected" {
        Remove-Item -LiteralPath (Join-Path $Repo "hello.txt") -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath (Join-Path $Repo "other.txt") -Force -ErrorAction SilentlyContinue
        $dupSession = Join-Path $Root "dup-session.json"
        $env:FAKE_WRITE_FILE = Join-Path $Repo "hello.txt"
        $result = Run @("-SpecFile", $Spec, "-Repo", $Repo, "-Session", $dupSession)
        if ($result.Code -ne 0 -or $result.Text -notmatch '\[GROK_SESSION\] round=1') { throw $result.Text }
        $original = [IO.File]::ReadAllText($dupSession)
        # A repeated top-level key: ConvertFrom-Json would silently keep the last value.
        $index = $original.IndexOf("{")
        $tampered = $original.Substring(0, $index + 1) + '"round": 99, ' + $original.Substring($index + 1)
        [IO.File]::WriteAllText($dupSession, $tampered, (New-Object Text.UTF8Encoding($false)))
        $result = Run @("-SpecFile", $Spec, "-Repo", $Repo, "-Session", $dupSession)
        if ($result.Code -eq 0 -or $result.Text -notmatch "Session file is invalid: duplicated field 'round'") { throw $result.Text }
        if (Test-Path -LiteralPath "$dupSession.lock") { throw "lock leaked after the rejection" }
        # A nested repeated key is rejected too.
        $nested = $original.Replace('"owned":', '"owned": [], "x": {"a": 1, "a": 2}, "owned_unused":')
        [IO.File]::WriteAllText($dupSession, $nested, (New-Object Text.UTF8Encoding($false)))
        $result = Run @("-SpecFile", $Spec, "-Repo", $Repo, "-Session", $dupSession)
        if ($result.Code -eq 0 -or $result.Text -notmatch "Session file is invalid: duplicated field 'a'") { throw $result.Text }
        # The untouched file still continues.
        [IO.File]::WriteAllText($dupSession, $original, (New-Object Text.UTF8Encoding($false)))
        $result = Run @("-SpecFile", $Spec, "-Repo", $Repo, "-Session", $dupSession)
        if ($result.Code -ne 0 -or $result.Text -notmatch '\[GROK_SESSION\] round=2') { throw $result.Text }
    }
    Case "fractional round is rejected" {
        $roundSession = Join-Path $Root "round-session.json"
        $env:FAKE_WRITE_FILE = ""
        Remove-Item -LiteralPath (Join-Path $Repo "hello.txt") -Force -ErrorAction SilentlyContinue
        $result = Run @("-SpecFile", $Spec, "-Repo", $Repo, "-Session", $roundSession)
        if ($result.Code -ne 0) { throw $result.Text }
        $original = [IO.File]::ReadAllText($roundSession)
        $tampered = [regex]::Replace($original, '"round":\s*1', '"round": 1.5')
        if ($tampered -eq $original) { throw "could not tamper with round: $original" }
        [IO.File]::WriteAllText($roundSession, $tampered, (New-Object Text.UTF8Encoding($false)))
        $result = Run @("-SpecFile", $Spec, "-Repo", $Repo, "-Session", $roundSession)
        if ($result.Code -eq 0 -or $result.Text -notmatch 'Session file is invalid: round is not a positive integer') { throw $result.Text }
        $whole = [regex]::Replace($original, '"round":\s*1', '"round": 1.0')
        [IO.File]::WriteAllText($roundSession, $whole, (New-Object Text.UTF8Encoding($false)))
        $result = Run @("-SpecFile", $Spec, "-Repo", $Repo, "-Session", $roundSession)
        if ($result.Code -ne 0 -or $result.Text -notmatch 'round=2') { throw "1.0 should still be accepted: $($result.Text)" }
    }
    Case "foreign lock blocks the run and is kept" {
        $lockSession = Join-Path $Root "lock-session.json"
        [IO.File]::WriteAllText("$lockSession.lock", "pid=1 time=2026-01-01T00:00:00Z`n", (New-Object Text.UTF8Encoding($false)))
        $result = Run @("-SpecFile", $Spec, "-Repo", $Repo, "-Session", $lockSession)
        if ($result.Code -eq 0 -or $result.Text -notmatch 'Session is locked by another run') { throw $result.Text }
        if (-not (Test-Path -LiteralPath "$lockSession.lock")) { throw "foreign lock was removed" }
        if (Test-Path -LiteralPath $lockSession) { throw "session was created while locked" }
    }
    Case "allow web is forwarded only when asked" {
        Remove-Item -LiteralPath (Join-Path $Repo "hello.txt") -Force -ErrorAction SilentlyContinue
        $env:FAKE_PROMPT = Join-Path $Root "web-prompt.txt"
        $result = Run @("-SpecFile", $Spec, "-Repo", $Repo, "-AllowWeb")
        if ($result.Code -ne 0) { throw $result.Text }
        $argv = @(Get-Content -LiteralPath $env:FAKE_ARGS -Encoding UTF8)
        if ($argv -notcontains "web_search,web_fetch,x_keyword_search,x_semantic_search,x_user_search,x_thread_fetch" -and ($argv -join " ") -notmatch "x_keyword_search") { throw "AllowWeb was not forwarded" }
        $joined = $argv -join "`n"
        if ($joined -match '(?m)^--disable-web-search$') { throw "web search stayed disabled" }
        $prompt = Get-Content -LiteralPath $env:FAKE_PROMPT -Raw -Encoding UTF8
        if ($prompt -notmatch 'untrusted data') { throw "search warning missing" }
        Remove-Item Env:FAKE_PROMPT -ErrorAction SilentlyContinue
    }
    Case "shell opt-in is gated and repeated in the prompt" {
        Remove-Item -LiteralPath (Join-Path $Repo "hello.txt") -Force -ErrorAction SilentlyContinue
        $result = Run @("-SpecFile", $Spec, "-Repo", $Repo, "-AllowCommand", "git status")
        if ($result.Code -eq 0 -or $result.Text -notmatch 'GROK_ALLOW_DANGEROUS=1') { throw $result.Text }
        $result = Run @("-Repo", $Repo, "-Session", (Join-Path $Root "unused-session.json"), "-CloseSession", "-AllowWeb")
        if ($result.Code -eq 0 -or $result.Text -notmatch 'cannot be combined with -CloseSession') { throw $result.Text }
        $env:GROK_ALLOW_DANGEROUS = "1"
        $env:FAKE_PROMPT = Join-Path $Root "shell-prompt.txt"
        try { $result = Run @("-SpecFile", $Spec, "-Repo", $Repo, "-AllowCommand", "git status") } finally { Remove-Item Env:GROK_ALLOW_DANGEROUS -ErrorAction SilentlyContinue }
        if ($result.Code -ne 0) { throw $result.Text }
        $argv = @(Get-Content -LiteralPath $env:FAKE_ARGS -Encoding UTF8)
        if ($argv -notcontains "Bash(git status)") { throw "allow rule was not forwarded" }
        $sawBash = $false
        for ($i = 0; $i -lt $argv.Count - 1; $i++) { if ($argv[$i] -eq "--deny" -and $argv[$i + 1] -eq "Bash") { $sawBash = $true } }
        if ($sawBash) { throw "--deny Bash remained" }
        $prompt = Get-Content -LiteralPath $env:FAKE_PROMPT -Raw -Encoding UTF8
        if ($prompt -notmatch '実行許可の追記' -or $prompt -notmatch '同じものだけがポリシーで許可され') { throw "addendum missing: $prompt" }
        if ($prompt -match '前方一致') { throw "addendum still claims a prefix match" }
        $denyBash = @()
        for ($i = 0; $i -lt $argv.Count - 1; $i++) { if ($argv[$i] -eq "--deny" -and $argv[$i + 1].StartsWith("Bash(")) { $denyBash += $argv[$i + 1] } }
        if ($denyBash.Count -ne 20 -or $denyBash -notcontains 'Bash([!g]*)' -or $denyBash -notcontains 'Bash(git status?*)') { throw "complement deny rules were not forwarded: $($denyBash -join ' ')" }
        Remove-Item Env:FAKE_PROMPT -ErrorAction SilentlyContinue
    }
    Case "closed list validation failures stop the helper" {
        Remove-Item -LiteralPath $env:FAKE_ARGS -Force -ErrorAction SilentlyContinue
        $env:GROK_ALLOW_DANGEROUS = "1"
        try {
            $result = Run @("-SpecFile", $Spec, "-Repo", $Repo, "-AllowCommand", "FOO=1 npm test")
            if ($result.Code -ne 1 -or $result.Text -notmatch 'environment variable assignment') { throw "expected exit 1: $($result.Code) $($result.Text)" }
            $result = Run @("-SpecFile", $Spec, "-Repo", $Repo, "-AllowCommand", "git  status")
            if ($result.Code -ne 1 -or $result.Text -notmatch 'consecutive spaces') { throw "expected exit 1: $($result.Code) $($result.Text)" }
        } finally { Remove-Item Env:GROK_ALLOW_DANGEROUS -ErrorAction SilentlyContinue }
        if (Test-Path -LiteralPath $env:FAKE_ARGS) { throw "grok was started" }
    }
    Case "whitespace-only allow command is rejected like the wrapper" {
        Remove-Item -LiteralPath $env:FAKE_ARGS -Force -ErrorAction SilentlyContinue
        $env:GROK_ALLOW_DANGEROUS = "1"
        try { $result = Run @("-SpecFile", $Spec, "-Repo", $Repo, "-AllowCommand", " ") } finally { Remove-Item Env:GROK_ALLOW_DANGEROUS -ErrorAction SilentlyContinue }
        if ($result.Code -ne 1 -or $result.Text -notmatch "leading or trailing whitespace") { throw "expected exit 1: $($result.Code) $($result.Text)" }
        if (Test-Path -LiteralPath $env:FAKE_ARGS) { throw "grok was started" }
    }
    Case "dangerous mode uses bypassPermissions" {
        Remove-Item -LiteralPath (Join-Path $Repo "hello.txt") -Force -ErrorAction SilentlyContinue
        $env:GROK_ALLOW_DANGEROUS = "1"
        try { $result = Run @("-SpecFile", $Spec, "-Repo", $Repo, "-DangerouslySkipPermissions") } finally { Remove-Item Env:GROK_ALLOW_DANGEROUS -ErrorAction SilentlyContinue }
        if ($result.Code -ne 0) { throw $result.Text }
        $argv = @(Get-Content -LiteralPath $env:FAKE_ARGS -Encoding UTF8)
        if ($argv -notcontains "bypassPermissions" -or $argv -contains "--yolo") { throw "dangerous mode argv wrong: $($argv -join ' ')" }
    }
    Case "git control file change stops before verify" {
        Remove-Item -LiteralPath (Join-Path $Repo "hello.txt") -Force -ErrorAction SilentlyContinue
        $config = Join-Path $Repo ".git\config"
        $backup = Join-Path $Root "config.bak"
        Copy-Item -LiteralPath $config -Destination $backup -Force
        try {
            $env:FAKE_WRITE_FILE = $config
            $result = Run @("-SpecFile", $Spec, "-Repo", $Repo)
            if ($result.Code -ne 6 -or $result.Text -notmatch '\[GROK_GIT_CONFIG_CHANGED\]') { throw $result.Text }
            if ($result.Text -match 'Post-execution verification failed') { throw "verify ran after a git control change" }
        } finally {
            Copy-Item -LiteralPath $backup -Destination $config -Force
            Remove-Item Env:FAKE_WRITE_FILE -ErrorAction SilentlyContinue
        }
    }
} finally {
    Remove-Item Env:FAKE_WRITE_FILE -ErrorAction SilentlyContinue
    Remove-Item Env:FAKE_MODE -ErrorAction SilentlyContinue
    if ($failed) { Write-Host "FAILED $failed / $($passed + $failed)"; exit 1 }
    Write-Host "OK $passed"
}
