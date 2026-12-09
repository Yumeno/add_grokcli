param([string]$Filter = "")
# -Filter <text>: run only the cases whose name contains <text> (case-insensitive).
# GROK_TEST_TIMING=1: PASS lines get the elapsed seconds, and the slowest 10 cases and the total are printed at the end.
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
$script:Impl = $Implement
$ScriptsSource = Split-Path $PSScriptRoot -Parent
$UnixNoBom = New-Object Text.UTF8Encoding($false)
# The pending marks go to a directory of this test only; the real %LOCALAPPDATA%\add_grokcli is never touched.
$StateDir = Join-Path $Root "state"
$env:GROK_IMPLEMENT_STATE_DIR = $StateDir
# A fresh committed repository, so a case that stops with exit 6 (which leaves a pending mark for that repository
# root) does not affect the others.
function New-TestRepo {
    $r = Join-Path $Root ("repo-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $r -Force | Out-Null
    git -C $r init -q
    git -C $r config user.email "test@example.com"
    git -C $r config user.name "test"
    [IO.File]::WriteAllText((Join-Path $r "README.md"), "hello", $UnixNoBom)
    git -C $r add README.md
    git -C $r commit -q -m "init"
    return $r
}
# A copy of the scripts directory (files only), so a case can let the fake grok rewrite the helper's own files without
# touching the real ones. With -StubVerify, grok-verify.ps1 becomes a stub that logs every call (arguments and whether
# GROK_ALLOW_DANGEROUS is in its environment) to $env:VERIFY_LOG and then runs the real grok-verify.
function New-ScriptsCopy([switch]$StubVerify, [switch]$StubWrapper) {
    $d = Join-Path $Root ("scripts-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $d -Force | Out-Null
    foreach ($f in Get-ChildItem -LiteralPath $ScriptsSource -File) { Copy-Item -LiteralPath $f.FullName -Destination (Join-Path $d $f.Name) }
    if ($StubVerify) {
        Move-Item -LiteralPath (Join-Path $d "grok-verify.ps1") -Destination (Join-Path $d "grok-verify-real.ps1")
        $stub = @'
$k = if (Test-Path -LiteralPath Env:GROK_ALLOW_DANGEROUS) { "set" } else { "unset" }
if ($env:VERIFY_LOG) { [IO.File]::AppendAllText($env:VERIFY_LOG, ("verify " + ($args -join " ") + " key=" + $k + "`n")) }
& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot "grok-verify-real.ps1") @args
exit $LASTEXITCODE
'@
        [IO.File]::WriteAllText((Join-Path $d "grok-verify.ps1"), $stub, $UnixNoBom)
    }
    if ($StubWrapper) {
        # grok-wrapper.ps1 becomes a stub that logs every call to $env:WRAPPER_LOG (and creates $env:WRAPPER_TOUCH when set), then runs the real one.
        Move-Item -LiteralPath (Join-Path $d "grok-wrapper.ps1") -Destination (Join-Path $d "grok-wrapper-real.ps1")
        $stubW = @'
if ($env:WRAPPER_LOG) { [IO.File]::AppendAllText($env:WRAPPER_LOG, ("wrapper " + ($args -join " ") + "`n")) }
if ($env:WRAPPER_TOUCH) { [IO.File]::WriteAllText($env:WRAPPER_TOUCH, "x") }
if ($env:WRAPPER_PROMPT_COPY) { for ($i = 0; $i -lt $args.Count - 1; $i++) { if ($args[$i] -eq "-PromptFile") { Copy-Item -LiteralPath $args[$i + 1] -Destination $env:WRAPPER_PROMPT_COPY -Force } } }
& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot "grok-wrapper-real.ps1") @args
exit $LASTEXITCODE
'@
        [IO.File]::WriteAllText((Join-Path $d "grok-wrapper.ps1"), $stubW, $UnixNoBom)
    }
    return $d
}
function Get-GuardMarkPath([string]$Text) {
    if ($Text -match 'delete this file and run again: (\S+)') { return $matches[1] }
    return $null
}
function Quote-Cmd([string]$Value) {
    if ($null -eq $Value) { return '""' }
    return '"' + ($Value -replace '"', '\"') + '"'
}
# Path confinement is on by default. Its deny rules (twice as many in implement mode) would push these runs over the
# 8191 character command line limit of cmd.exe, which starts the fake grok, so Run adds -AllowOutsidePaths unless the
# case already gave it or it is a -CloseSession run (where the combination is refused).
# A fresh repository with a short path directly under TEMP (the confinement rules of a long path do not fit the cmd.exe command line
# of the fake grok). The directory is created without -Force and only if it does not exist yet, so an existing folder is never
# reused; the caller removes it in a finally block.
function New-ShortRepo {
    for ($try = 0; $try -lt 50; $try++) {
        $candidate = Join-Path $env:TEMP ("gs" + (Get-Random -Minimum 1000 -Maximum 9999))
        if (Test-Path -LiteralPath $candidate) { continue }
        try { New-Item -ItemType Directory -Path $candidate -ErrorAction Stop | Out-Null } catch { continue }
        git -C $candidate init -q
        git -C $candidate config user.email "test@example.com"
        git -C $candidate config user.name "test"
        [IO.File]::WriteAllText((Join-Path $candidate "README.md"), "hello", $UnixNoBom)
        git -C $candidate add README.md
        git -C $candidate commit -q -m "init"
        return $candidate
    }
    throw "could not create a short test repository under TEMP"
}
# When set, Run does not add -AllowOutsidePaths (for the cases that look at the default confinement).
$script:NoOutsideSwitch = $false
function Run([string[]]$Arguments) {
    if (-not $script:NoOutsideSwitch -and $Arguments -notcontains "-AllowOutsidePaths" -and $Arguments -notcontains "-CloseSession") { $Arguments = @($Arguments) + "-AllowOutsidePaths" }
    $outFile = Join-Path $Root ("out-" + [guid]::NewGuid().ToString("N") + ".txt")
    $errFile = Join-Path $Root ("err-" + [guid]::NewGuid().ToString("N") + ".txt")
    $allArgs = @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $script:Impl) + $Arguments
    $argString = ($allArgs | ForEach-Object { Quote-Cmd $_ }) -join " "
    $process = Start-Process -FilePath "powershell" -ArgumentList $argString -RedirectStandardOutput $outFile -RedirectStandardError $errFile -Wait -PassThru -NoNewWindow
    $stdout = if (Test-Path -LiteralPath $outFile) { [IO.File]::ReadAllText($outFile) } else { "" }
    $stderr = if (Test-Path -LiteralPath $errFile) { [IO.File]::ReadAllText($errFile) } else { "" }
    Remove-Item -LiteralPath $outFile, $errFile -ErrorAction SilentlyContinue
    return @{ Code = $process.ExitCode; Text = ($stdout + "`n" + $stderr) }
}
$script:total = 0
$script:matched = 0
$script:timings = @()
function Case([string]$Name, [scriptblock]$Body) {
    $script:total++
    if ($Filter -and $Name.IndexOf($Filter, [StringComparison]::OrdinalIgnoreCase) -lt 0) { return }
    $script:matched++
    $timing = ($env:GROK_TEST_TIMING -eq "1")
    $sw = [Diagnostics.Stopwatch]::StartNew()
    try {
        & $Body
        $sw.Stop()
        $suffix = ""
        if ($timing) { $suffix = " ({0}s)" -f $sw.Elapsed.TotalSeconds.ToString("F1", [Globalization.CultureInfo]::InvariantCulture) }
        $script:passed++; Write-Host "PASS $Name$suffix"
    }
    catch { $sw.Stop(); $script:failed++; Write-Host "FAIL $Name -- $_" }
    if ($timing) { $script:timings += [pscustomobject]@{ Name = $Name; Sec = $sw.Elapsed.TotalSeconds } }
}
function Write-TimingSummary {
    if ($env:GROK_TEST_TIMING -ne "1") { return }
    $inv = [Globalization.CultureInfo]::InvariantCulture
    Write-Host "TIMING slowest 10 cases:"
    foreach ($t in ($script:timings | Sort-Object Sec -Descending | Select-Object -First 10)) { Write-Host ("  {0}s  {1}" -f $t.Sec.ToString("F1", $inv), $t.Name) }
    $sum = ($script:timings | Measure-Object Sec -Sum).Sum
    if ($null -eq $sum) { $sum = 0 }
    Write-Host ("TIMING total {0}s" -f ([double]$sum).ToString("F1", $inv))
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
    Case "allow outside paths is forwarded to the wrapper and refused with close session" {
        $env:FAKE_PROMPT = Join-Path $Root "outside-prompt.txt"
        Remove-Item -LiteralPath (Join-Path $Repo "hello.txt") -Force -ErrorAction SilentlyContinue
        # With the long test paths the Edit confinement does not fit the cmd.exe command line (8000 characters) of the fake grok:
        # the wrapper then runs without it and says so. The status line with edit_confine=1 is checked in a repository with a short path.
        $result = Run @("-SpecFile", $Spec, "-Repo", $Repo, "-AllowOutsidePaths")
        if ($result.Code -ne 0) { throw $result.Text }
        if ($result.Text -notmatch 'GROK: path_confine: edit confinement not built, running without it: the command line would be \d+ characters with it, over the limit of 8000' -or $result.Text -notmatch 'GROK: path_confine=0\r?\n' -or $result.Text -match 'edit_confine=1') { throw "the length fallback did not apply: $($result.Text)" }
        $argv = @(Get-Content -LiteralPath $env:FAKE_ARGS -Encoding UTF8)
        if ($argv -contains 'Edit(..)' -or $argv -contains 'Read(..)') { throw "confinement rules were passed after the length fallback" }
        $prompt = Get-Content -LiteralPath $env:FAKE_PROMPT -Raw -Encoding UTF8
        if ($prompt -match 'denied by policy, so do not retry it') { throw "the preamble claims a confinement that was dropped: $prompt" }
        if ($prompt -notmatch '## 対象外の読み取りの追記' -or $prompt -notmatch '(?m)^## Request\r?$' -or $prompt -notmatch 'Add hello\.txt') { throw "the addendum or the spec was lost when the prompt file was rewritten: $prompt" }
        $ShortRepo = New-ShortRepo
        try {
            $result = Run @("-SpecFile", $Spec, "-Repo", $ShortRepo, "-AllowOutsidePaths")
            if ($result.Code -ne 0) { throw $result.Text }
            if ($result.Text -notmatch 'GROK: path_confine=0 edit_confine=1 roots=1 rules=\d+') { throw "the wrapper did not get -AllowOutsidePaths: $($result.Text)" }
            $argv = @(Get-Content -LiteralPath $env:FAKE_ARGS -Encoding UTF8)
            if ($argv -contains 'Read(..)') { throw "Read confinement was passed with -AllowOutsidePaths" }
            if ($argv -notcontains 'Edit(..)') { throw "Edit confinement is missing with -AllowOutsidePaths" }
            $prompt = Get-Content -LiteralPath $env:FAKE_PROMPT -Raw -Encoding UTF8
            if ($prompt -notmatch '## 対象外の読み取りの追記\(この呼び出しのみ。第 2 項の例外\)' -or $prompt -notmatch '対象リポジトリの外のファイルの読み取り、列挙、検索が許可されている' -or $prompt -notmatch '第 1 項\(対象リポジトリ内のファイルだけを変更する\)と第 3 項は変わらない') { throw "outside-read addendum missing: $prompt" }
            if ($prompt -notmatch '「対象外の読み取りの追記」があるときの、その範囲の読み取り、列挙、検索、') { throw "safety item 2 exception missing: $prompt" }
            if ($prompt -notmatch 'Editing anything outside the working directory is denied by policy, so do not retry it\.') { throw "wrapper preamble missing: $prompt" }
            if ($prompt -match '## 実行許可の追記') { throw "execution addendum without a shell opt-in: $prompt" }
            if ($prompt -notmatch '依存追加は、依頼に明示されているときだけ行い') { throw "dependency wording missing: $prompt" }
            $env:GROK_ALLOW_DANGEROUS = "1"
            try { $result = Run @("-SpecFile", $Spec, "-Repo", $ShortRepo, "-AllowOutsidePaths", "-AllowCommand", "git status") } finally { Remove-Item Env:GROK_ALLOW_DANGEROUS -ErrorAction SilentlyContinue }
            if ($result.Code -ne 0) { throw $result.Text }
            $prompt = Get-Content -LiteralPath $env:FAKE_PROMPT -Raw -Encoding UTF8
            if ($prompt -notmatch '(?s)## 実行許可の追記.*## 対象外の読み取りの追記.*---' -or $prompt -notmatch '依頼に明示されていない依存追加') { throw "both addenda missing or out of order: $prompt" }
            $result = Run @("-Repo", $Repo, "-Session", (Join-Path $Root "unused-session.json"), "-CloseSession", "-AllowOutsidePaths")
            if ($result.Code -eq 0 -or $result.Text -notmatch 'cannot be combined with -CloseSession') { throw $result.Text }
            Remove-Item Env:FAKE_PROMPT -ErrorAction SilentlyContinue
    
        } finally {
            Remove-Item Env:FAKE_PROMPT -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath $ShortRepo -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
    Case "without -AllowOutsidePaths there is no outside-read addendum and the switch is not passed on" {
        # The default confinement (Read and Edit rules) does not fit the fake grok's command line, so the real wrapper may stop on length;
        # a stub wrapper keeps a copy of the prompt file and logs the arguments it was started with, and the run's exit code is not checked.
        $r = New-TestRepo
        $scripts = New-ScriptsCopy -StubWrapper
        $script:Impl = Join-Path $scripts "grok-implement.ps1"
        $env:WRAPPER_LOG = Join-Path $Root "wrapper-default.log"
        $env:WRAPPER_PROMPT_COPY = Join-Path $Root "wrapper-default-prompt.txt"
        Remove-Item -LiteralPath $env:WRAPPER_LOG, $env:WRAPPER_PROMPT_COPY -Force -ErrorAction SilentlyContinue
        $script:NoOutsideSwitch = $true
        try {
            $null = Run @("-SpecFile", $Spec, "-Repo", $r)
            if (-not (Test-Path -LiteralPath $env:WRAPPER_PROMPT_COPY)) { throw "the wrapper stub was not reached" }
            $prompt = Get-Content -LiteralPath $env:WRAPPER_PROMPT_COPY -Raw -Encoding UTF8
            if ($prompt -match '## 対象外の読み取りの追記') { throw "outside-read addendum without the switch: $prompt" }
            if ((Get-Content -LiteralPath $env:WRAPPER_LOG -Raw) -match '-AllowOutsidePaths') { throw "the switch was passed to the wrapper: $(Get-Content -LiteralPath $env:WRAPPER_LOG -Raw)" }
        } finally {
            $script:NoOutsideSwitch = $false
            $script:Impl = $Implement
            Remove-Item Env:WRAPPER_LOG, Env:WRAPPER_PROMPT_COPY -ErrorAction SilentlyContinue
        }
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
        if ($prompt -notmatch '依頼の遂行と検証に必要な範囲でだけ実行する') { throw "addendum scope sentence missing: $prompt" }
        if ($prompt -notmatch '追記があるときは、許可されたコマンドによるファイルの変更を妨げない') { throw "safety item 6 sentence missing: $prompt" }
        if ($prompt -notmatch '実行許可の追記で実行したものは結果を報告し') { throw "safety item 10 sentence missing: $prompt" }
        if ($prompt -match '依頼の検証に必要な範囲でだけ' -or $prompt -match '（自身では実行しない。') { throw "old wording remained: $prompt" }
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
        $r = New-TestRepo
        $scripts = New-ScriptsCopy -StubVerify
        $script:Impl = Join-Path $scripts "grok-implement.ps1"
        $env:VERIFY_LOG = Join-Path $Root "verify-config.log"
        try {
            $env:FAKE_WRITE_FILE = Join-Path $r ".git\config"
            $result = Run @("-SpecFile", $Spec, "-Repo", $r)
            if ($result.Code -ne 6 -or $result.Text -notmatch '\[GROK_GIT_CONFIG_CHANGED\]') { throw $result.Text }
            if ($result.Text -match 'Post-execution verification failed') { throw "verify ran after a git control change" }
            $log = [IO.File]::ReadAllText($env:VERIFY_LOG)
            if ($log -notmatch 'verify snapshot') { throw "the snapshot call was not recorded: $log" }
            if ($log -match 'verify check') { throw "grok-verify check was started: $log" }
        } finally {
            $script:Impl = $Implement
            Remove-Item Env:FAKE_WRITE_FILE, Env:VERIFY_LOG -ErrorAction SilentlyContinue
        }
    }
    Case "helper script change stops before verify (exit 6, marker, verify not started)" {
        foreach ($variant in @("modify", "add")) {
            $r = New-TestRepo
            $scripts = New-ScriptsCopy -StubVerify
            $script:Impl = Join-Path $scripts "grok-implement.ps1"
            $env:VERIFY_LOG = Join-Path $Root "verify-helper-$variant.log"
            try {
                $name = if ($variant -eq "modify") { "grok-verify.ps1" } else { "extra-helper.ps1" }
                $env:FAKE_WRITE_FILE = Join-Path $scripts $name
                $result = Run @("-SpecFile", $Spec, "-Repo", $r)
                if ($result.Code -ne 6 -or $result.Text -notmatch '\[GROK_HELPER_CHANGED\]' -or $result.Text -notmatch [regex]::Escape($name)) { throw "${variant}: $($result.Text)" }
                if ($result.Text -match 'Post-execution verification failed') { throw "${variant}: verify ran" }
                $log = [IO.File]::ReadAllText($env:VERIFY_LOG)
                if ($log -match 'verify check') { throw "${variant}: grok-verify check was started: $log" }
                Remove-Item Env:FAKE_WRITE_FILE -ErrorAction SilentlyContinue
                $again = Run @("-SpecFile", $Spec, "-Repo", $r)
                if ($again.Code -ne 6 -or $again.Text -notmatch '\[GROK_GUARD_PENDING\]') { throw "${variant}: the next run was not blocked: $($again.Text)" }
            } finally {
                $script:Impl = $Implement
                Remove-Item Env:FAKE_WRITE_FILE, Env:VERIFY_LOG -ErrorAction SilentlyContinue
            }
        }
    }
    Case "exit 6 leaves a pending mark that blocks the next run until it is deleted" {
        $r = New-TestRepo
        $config = Join-Path $r ".git\config"
        $backup = Join-Path $Root "config-pending.bak"
        Copy-Item -LiteralPath $config -Destination $backup -Force
        try {
            $env:FAKE_WRITE_FILE = $config
            $result = Run @("-SpecFile", $Spec, "-Repo", $r)
            if ($result.Code -ne 6 -or $result.Text -notmatch 'Could not confirm' -or $result.Text -match 'Changed:') { throw "an unreadable config must be reported as unconfirmed: $($result.Text)" }
            Copy-Item -LiteralPath $backup -Destination $config -Force
            Remove-Item Env:FAKE_WRITE_FILE -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath $env:FAKE_ARGS -Force -ErrorAction SilentlyContinue
            $again = Run @("-SpecFile", $Spec, "-Repo", $r)
            if ($again.Code -ne 6 -or $again.Text -notmatch '\[GROK_GUARD_PENDING\]') { throw $again.Text }
            if ($again.Text -notmatch 'GROK_GIT_CONFIG_CHANGED' -or $again.Text -notmatch 'unverifiable: .*config') { throw "the recorded detail is missing: $($again.Text)" }
            if (Test-Path -LiteralPath $env:FAKE_ARGS) { throw "grok was started although a mark was pending" }
            if ($again.Text -notmatch '(?m)run again: (.+?)\s*$') { throw "no mark path in: $($again.Text)" }
            $mark = $matches[1]
            if (-not (Test-Path -LiteralPath $mark)) { throw "the mark file named in the message does not exist: $mark" }
            Remove-Item -LiteralPath $mark -Force
            $ok = Run @("-SpecFile", $Spec, "-Repo", $r)
            if ($ok.Code -ne 0) { throw "deleting the mark did not release the run: $($ok.Text)" }
        } finally { Remove-Item Env:FAKE_WRITE_FILE -ErrorAction SilentlyContinue }
    }
    Case "the shell opt-in key reaches the wrapper, not git or grok-verify" {
        $r = New-TestRepo
        $scripts = New-ScriptsCopy -StubVerify
        $script:Impl = Join-Path $scripts "grok-implement.ps1"
        $shim = Join-Path $Root ("shim-" + [guid]::NewGuid().ToString("N"))
        New-Item -ItemType Directory -Path $shim | Out-Null
        $shimText = "@echo off`r`nif defined GROK_ALLOW_DANGEROUS (echo git SET>>`"%GIT_ENV_LOG%`") else (echo git UNSET>>`"%GIT_ENV_LOG%`")`r`n`"%REAL_GIT%`" %*`r`n"
        [IO.File]::WriteAllText((Join-Path $shim "git.cmd"), $shimText, [Text.Encoding]::ASCII)
        $oldPath = $env:PATH
        $env:REAL_GIT = (Get-Command git -CommandType Application | Select-Object -First 1).Source
        $env:GIT_ENV_LOG = Join-Path $Root "git-env.log"
        $env:VERIFY_LOG = Join-Path $Root "verify-key.log"
        $env:PATH = "$shim;$oldPath"
        $env:GROK_ALLOW_DANGEROUS = "1"
        try { $result = Run @("-SpecFile", $Spec, "-Repo", $r, "-AllowCommand", "git status") }
        finally {
            $env:PATH = $oldPath
            $script:Impl = $Implement
            Remove-Item Env:GROK_ALLOW_DANGEROUS, Env:REAL_GIT -ErrorAction SilentlyContinue
        }
        try {
            if ($result.Code -ne 0) { throw $result.Text }
            if (@(Get-Content -LiteralPath $env:FAKE_ARGS -Encoding UTF8) -notcontains "Bash(git status)") { throw "the opt-in did not reach the wrapper" }
            $gitLog = [IO.File]::ReadAllText($env:GIT_ENV_LOG)
            if ($gitLog -notmatch '(?m)^git UNSET') { throw "the git shim was not used: $gitLog" }
            if ($gitLog -match '(?m)^git SET') { throw "the key reached git: $gitLog" }
            $verifyLog = [IO.File]::ReadAllText($env:VERIFY_LOG)
            if ($verifyLog -notmatch 'verify check' -or $verifyLog -match 'key=set') { throw "the key reached grok-verify, or it was not run: $verifyLog" }
        } finally { Remove-Item Env:GIT_ENV_LOG, Env:VERIFY_LOG -ErrorAction SilentlyContinue }
    }
    Case "git environment variables stop the helper" {
        $r = New-TestRepo
        foreach ($name in @("GIT_DIR", "GIT_COMMON_DIR", "GIT_WORK_TREE", "GIT_CONFIG_GLOBAL", "GIT_CONFIG_SYSTEM", "GIT_CONFIG_COUNT", "GIT_CONFIG_KEY_0")) {
            Remove-Item -LiteralPath $env:FAKE_ARGS -Force -ErrorAction SilentlyContinue
            Set-Item -LiteralPath "Env:$name" -Value "x"
            try { $result = Run @("-SpecFile", $Spec, "-Repo", $r) } finally { Remove-Item -LiteralPath "Env:$name" -ErrorAction SilentlyContinue }
            if ($result.Code -ne 1 -or $result.Text -notmatch '\[GROK_IMPLEMENT_ERROR\] Git environment variables' -or $result.Text -notmatch $name) { throw "${name}: $($result.Text)" }
            if (Test-Path -LiteralPath $env:FAKE_ARGS) { throw "${name}: grok was started" }
        }
    }
    Case "a missing include target does not stop the run, creating it does" {
        $r = New-TestRepo
        $config = Join-Path $r ".git\config"
        $extra = "[includeIf `"gitdir:/nowhere/`"]`n`tpath = late.cfg`n[include]`n`tpath = ~/definitely-missing-add-grokcli.cfg`n`tpath = C:/no-such-dir-add-grokcli/x.cfg`n"
        [IO.File]::AppendAllText($config, $extra, $UnixNoBom)
        $result = Run @("-SpecFile", $Spec, "-Repo", $r)
        if ($result.Code -ne 0 -or $result.Text -match 'GROK_GIT_GUARD_FAILED') { throw "a missing include stopped the run: $($result.Text)" }
        try {
            $env:FAKE_WRITE_FILE = Join-Path $r ".git\late.cfg"
            $env:FAKE_WRITE_CONTENT = "# harmless`n"
            $result = Run @("-SpecFile", $Spec, "-Repo", $r)
            if ($result.Code -ne 6 -or $result.Text -notmatch '\[GROK_GIT_CONFIG_CHANGED\].*Changed: modified: .*late\.cfg') { throw $result.Text }
        } finally { Remove-Item Env:FAKE_WRITE_FILE, Env:FAKE_WRITE_CONTENT -ErrorAction SilentlyContinue }
    }
    Case "an include path with two spaces is followed" {
        $r = New-TestRepo
        [IO.File]::AppendAllText((Join-Path $r ".git\config"), "[include]`n`tpath = one  two.cfg`n", $UnixNoBom)
        try {
            $env:FAKE_WRITE_FILE = Join-Path $r ".git\one  two.cfg"
            $result = Run @("-SpecFile", $Spec, "-Repo", $r)
            if ($result.Code -ne 6 -or $result.Text -notmatch 'one  two\.cfg') { throw $result.Text }
        } finally { Remove-Item Env:FAKE_WRITE_FILE -ErrorAction SilentlyContinue }
    }
    Case "a core.hooksPath directory outside .git/hooks is guarded" {
        $r = New-TestRepo
        $ext = Join-Path $Root ("ext-hooks-" + [guid]::NewGuid().ToString("N"))
        New-Item -ItemType Directory -Path $ext | Out-Null
        [IO.File]::WriteAllText((Join-Path $ext "pre-commit"), "#!/bin/sh`n", $UnixNoBom)
        git -C $r config core.hooksPath ($ext -replace '\\', '/')
        $result = Run @("-SpecFile", $Spec, "-Repo", $r)
        if ($result.Code -ne 0) { throw "an unchanged external hooks directory stopped the run: $($result.Text)" }
        try {
            $env:FAKE_WRITE_FILE = Join-Path $ext "pre-commit"
            $result = Run @("-SpecFile", $Spec, "-Repo", $r)
            if ($result.Code -ne 6 -or $result.Text -notmatch '\[GROK_GIT_CONFIG_CHANGED\]' -or $result.Text -notmatch 'pre-commit') { throw $result.Text }
        } finally { Remove-Item Env:FAKE_WRITE_FILE -ErrorAction SilentlyContinue }
    }
    Case "a hooks directory that is a junction is followed to its content" {
        $r = New-TestRepo
        $ext = Join-Path $Root ("junction-hooks-" + [guid]::NewGuid().ToString("N"))
        New-Item -ItemType Directory -Path $ext | Out-Null
        [IO.File]::WriteAllText((Join-Path $ext "pre-commit"), "#!/bin/sh`n", $UnixNoBom)
        Remove-Item -LiteralPath (Join-Path $r ".git\hooks") -Recurse -Force
        & cmd /c mklink /J (Join-Path $r ".git\hooks") $ext | Out-Null
        if (-not (Test-Path -LiteralPath (Join-Path $r ".git\hooks\pre-commit"))) { throw "could not create the junction" }
        $result = Run @("-SpecFile", $Spec, "-Repo", $r)
        if ($result.Code -ne 0) { throw "an unchanged junction stopped the run: $($result.Text)" }
        try {
            $env:FAKE_WRITE_FILE = Join-Path $ext "pre-commit"
            $result = Run @("-SpecFile", $Spec, "-Repo", $r)
            if ($result.Code -ne 6 -or $result.Text -notmatch 'pre-commit') { throw $result.Text }
        } finally { Remove-Item Env:FAKE_WRITE_FILE -ErrorAction SilentlyContinue }
    }
    Case ".git that is a junction to a directory stops with 7" {
        $r = New-TestRepo
        $real = Join-Path $Root ("gitreal-" + [guid]::NewGuid().ToString("N"))
        Move-Item -LiteralPath (Join-Path $r ".git") -Destination $real
        & cmd /c mklink /J (Join-Path $r ".git") $real | Out-Null
        $result = Run @("-SpecFile", $Spec, "-Repo", $r)
        if ($result.Code -ne 7 -or $result.Text -notmatch '\[GROK_GIT_GUARD_FAILED\]' -or $result.Text -notmatch 'link to a directory') { throw "exit $($result.Code): $($result.Text)" }
    }
    Case "a pending mark stops before the wrapper, even with a shell opt-in" {
        $r = New-TestRepo
        $scripts = New-ScriptsCopy -StubVerify -StubWrapper
        $script:Impl = Join-Path $scripts "grok-implement.ps1"
        $env:VERIFY_LOG = Join-Path $Root "verify-pending-first.log"
        $env:WRAPPER_LOG = Join-Path $Root "wrapper-pending.log"
        try {
            $env:FAKE_WRITE_FILE = Join-Path $scripts "extra-helper.ps1"
            $first = Run @("-SpecFile", $Spec, "-Repo", $r)
            if ($first.Code -ne 6) { throw "the first run should stop with 6: $($first.Text)" }
            $marks = @(Get-ChildItem -LiteralPath (Join-Path $StateDir "guard-pending") -Filter "*.txt" -ErrorAction SilentlyContinue)
            if ($marks.Count -lt 1) { throw "no mark was written under the state directory" }
            Remove-Item Env:FAKE_WRITE_FILE -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath $env:WRAPPER_LOG, $env:FAKE_ARGS -Force -ErrorAction SilentlyContinue
            $env:GROK_ALLOW_DANGEROUS = "1"
            try { $again = Run @("-SpecFile", $Spec, "-Repo", $r, "-AllowCommand", "git status") } finally { Remove-Item Env:GROK_ALLOW_DANGEROUS -ErrorAction SilentlyContinue }
            if ($again.Code -ne 6 -or $again.Text -notmatch '\[GROK_GUARD_PENDING\]') { throw "not blocked: $($again.Code) $($again.Text)" }
            if (Test-Path -LiteralPath $env:WRAPPER_LOG) { throw "the wrapper was started although a mark was pending: $([IO.File]::ReadAllText($env:WRAPPER_LOG))" }
            if (Test-Path -LiteralPath $env:FAKE_ARGS) { throw "grok was started although a mark was pending" }
        } finally {
            $script:Impl = $Implement
            Remove-Item Env:FAKE_WRITE_FILE, Env:VERIFY_LOG, Env:WRAPPER_LOG -ErrorAction SilentlyContinue
        }
    }
    Case "a pending mark from a linked worktree stops the main working tree" {
        $r = New-TestRepo
        $scripts = New-ScriptsCopy -StubVerify -StubWrapper
        $script:Impl = Join-Path $scripts "grok-implement.ps1"
        $tree = Join-Path $Root ("tree-" + [guid]::NewGuid().ToString("N"))
        & git -C $r worktree add -q -b linked-tree $tree 2>$null | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "git worktree add failed" }
        $env:VERIFY_LOG = Join-Path $Root "verify-tree.log"
        $env:WRAPPER_LOG = Join-Path $Root "wrapper-tree.log"
        try {
            $env:FAKE_WRITE_FILE = Join-Path $scripts "extra-helper.ps1"
            $first = Run @("-SpecFile", $Spec, "-Repo", $tree)
            if ($first.Code -ne 6) { throw "the run in the linked worktree should stop with 6: $($first.Text)" }
            Remove-Item Env:FAKE_WRITE_FILE -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath $env:WRAPPER_LOG, $env:FAKE_ARGS -Force -ErrorAction SilentlyContinue
            $again = Run @("-SpecFile", $Spec, "-Repo", $r)
            if ($again.Code -ne 6 -or $again.Text -notmatch '\[GROK_GUARD_PENDING\]') { throw "the main working tree was not blocked: $($again.Code) $($again.Text)" }
            if (Test-Path -LiteralPath $env:WRAPPER_LOG) { throw "the wrapper was started in the main working tree although a mark was pending" }
            if (Test-Path -LiteralPath $env:FAKE_ARGS) { throw "grok was started in the main working tree although a mark was pending" }
        } finally {
            $script:Impl = $Implement
            Remove-Item Env:FAKE_WRITE_FILE, Env:VERIFY_LOG, Env:WRAPPER_LOG -ErrorAction SilentlyContinue
        }
    }
    Case "an unreadable pending directory stops with 7" {
        $r = New-TestRepo
        $bad = Join-Path $Root ("state7-" + [guid]::NewGuid().ToString("N"))
        New-Item -ItemType Directory -Path $bad | Out-Null
        [IO.File]::WriteAllText((Join-Path $bad "guard-pending"), "not a directory", $UnixNoBom)
        $env:GROK_IMPLEMENT_STATE_DIR = $bad
        Remove-Item -LiteralPath $env:FAKE_ARGS -Force -ErrorAction SilentlyContinue
        try { $result = Run @("-SpecFile", $Spec, "-Repo", $r) } finally { $env:GROK_IMPLEMENT_STATE_DIR = $StateDir }
        if ($result.Code -ne 7 -or $result.Text -notmatch '\[GROK_GIT_GUARD_FAILED\]') { throw "exit $($result.Code): $($result.Text)" }
        if (Test-Path -LiteralPath $env:FAKE_ARGS) { throw "grok was started" }
    }
    Case "a mark that cannot be saved is reported after the marker line" {
        $r = New-TestRepo
        $scripts = New-ScriptsCopy -StubVerify -StubWrapper
        $script:Impl = Join-Path $scripts "grok-implement.ps1"
        $bad = Join-Path $Root ("state-nosave-" + [guid]::NewGuid().ToString("N"))
        New-Item -ItemType Directory -Path $bad | Out-Null
        $env:GROK_IMPLEMENT_STATE_DIR = $bad
        $env:WRAPPER_TOUCH = Join-Path $bad "guard-pending"   # appears during the run, so the check passes but the save fails
        $env:VERIFY_LOG = Join-Path $Root "verify-nosave.log"
        try {
            $env:FAKE_WRITE_FILE = Join-Path $scripts "extra-helper.ps1"
            $result = Run @("-SpecFile", $Spec, "-Repo", $r)
            if ($result.Code -ne 6) { throw "exit $($result.Code): $($result.Text)" }
            $i1 = $result.Text.IndexOf("[GROK_HELPER_CHANGED]")
            $i2 = $result.Text.IndexOf("[GROK_GUARD_PENDING_NOT_SAVED]")
            if ($i1 -lt 0 -or $i2 -lt $i1) { throw "the not-saved line must follow the marker line: $($result.Text)" }
        } finally {
            $script:Impl = $Implement
            $env:GROK_IMPLEMENT_STATE_DIR = $StateDir
            Remove-Item Env:FAKE_WRITE_FILE, Env:WRAPPER_TOUCH, Env:VERIFY_LOG -ErrorAction SilentlyContinue
        }
    }
    Case "a core.hooksPath directory records hook names only" {
        foreach ($variant in @("elsewhere", "dot")) {
            $r = New-TestRepo
            $ext = Join-Path $Root ("names-hooks-" + [guid]::NewGuid().ToString("N"))
            New-Item -ItemType Directory -Path $ext | Out-Null
            [IO.File]::WriteAllText((Join-Path $ext "pre-commit"), "#!/bin/sh`n", $UnixNoBom)
            $hooksDir = $ext
            if ($variant -eq "dot") { git -C $r config core.hooksPath "."; $hooksDir = $r }
            else { git -C $r config core.hooksPath ($ext -replace '\\', '/') }
            try {
                # a file that is not a hook name changes: the run goes on
                $env:FAKE_WRITE_FILE = Join-Path $hooksDir "notes-$variant.txt"
                $result = Run @("-SpecFile", $Spec, "-Repo", $r)
                if ($result.Code -ne 0) { throw "${variant}: a non-hook file stopped the run: $($result.Code) $($result.Text)" }
                if ($variant -eq "dot") { Remove-Item -LiteralPath $env:FAKE_WRITE_FILE -Force }
                # hook names created during the run (also with an extension) are detected
                foreach ($hook in @("post-commit", "pre-push.exe")) {
                    $r2 = if ($variant -eq "dot") { New-TestRepo } else { $r }
                    if ($variant -eq "dot") { git -C $r2 config core.hooksPath "."; $hooksDir = $r2 }
                    $env:FAKE_WRITE_FILE = Join-Path $hooksDir $hook
                    $result = Run @("-SpecFile", $Spec, "-Repo", $r2)
                    if ($result.Code -ne 6 -or $result.Text -notmatch '\[GROK_GIT_CONFIG_CHANGED\]' -or $result.Text -notmatch [regex]::Escape($hook)) { throw "${variant} ${hook}: $($result.Code) $($result.Text)" }
                    if ($variant -ne "dot") { $r = New-TestRepo; git -C $r config core.hooksPath ($ext -replace '\\', '/') }
                }
            } finally { Remove-Item Env:FAKE_WRITE_FILE -ErrorAction SilentlyContinue }
        }
    }
    Case "a core.hooksPath in the global configuration is guarded" {
        $r = New-TestRepo
        $home2 = Join-Path $Root ("home-" + [guid]::NewGuid().ToString("N"))
        $ghooks = Join-Path $Root ("global-hooks-" + [guid]::NewGuid().ToString("N"))
        New-Item -ItemType Directory -Path $home2, $ghooks | Out-Null
        [IO.File]::WriteAllText((Join-Path $ghooks "pre-commit"), "#!/bin/sh`n", $UnixNoBom)
        [IO.File]::WriteAllText((Join-Path $home2 ".gitconfig"), ("[core]`n`thooksPath = " + ($ghooks -replace '\\', '/') + "`n"), $UnixNoBom)
        $saved = @{ HOME = $env:HOME; USERPROFILE = $env:USERPROFILE; XDG_CONFIG_HOME = $env:XDG_CONFIG_HOME }
        $env:HOME = $home2; $env:USERPROFILE = $home2; $env:XDG_CONFIG_HOME = Join-Path $home2 "xdg"
        try {
            $result = Run @("-SpecFile", $Spec, "-Repo", $r)
            if ($result.Code -ne 0) { throw "an unchanged global hooks directory stopped the run: $($result.Text)" }
            $env:FAKE_WRITE_FILE = Join-Path $ghooks "pre-commit"
            $result = Run @("-SpecFile", $Spec, "-Repo", $r)
            if ($result.Code -ne 6 -or $result.Text -notmatch '\[GROK_GIT_CONFIG_CHANGED\]' -or $result.Text -notmatch 'pre-commit') { throw "$($result.Code): $($result.Text)" }
        } finally {
            Remove-Item Env:FAKE_WRITE_FILE -ErrorAction SilentlyContinue
            foreach ($k in $saved.Keys) { if ($null -eq $saved[$k]) { Remove-Item "Env:$k" -ErrorAction SilentlyContinue } else { Set-Item "Env:$k" -Value $saved[$k] } }
        }
    }
    Case "an allow command file ending in a bare CR is rejected" {
        $r = New-TestRepo
        $f = Join-Path $Root "allow-cr.txt"
        $env:GROK_ALLOW_DANGEROUS = "1"
        try {
            [IO.File]::WriteAllBytes($f, [Text.Encoding]::ASCII.GetBytes("git status`r"))
            $result = Run @("-SpecFile", $Spec, "-Repo", $r, "-AllowCommandFile", $f)
            if ($result.Code -ne 1 -or $result.Text -notmatch 'control character') { throw "exit $($result.Code): $($result.Text)" }
            [IO.File]::WriteAllBytes($f, [Text.Encoding]::ASCII.GetBytes("git status`r`n"))
            $result = Run @("-SpecFile", $Spec, "-Repo", $r, "-AllowCommandFile", $f)
            if ($result.Code -ne 0) { throw "CRLF must still be accepted: $($result.Text)" }
        } finally { Remove-Item Env:GROK_ALLOW_DANGEROUS -ErrorAction SilentlyContinue }
    }
} finally {
    Remove-Item Env:GROK_IMPLEMENT_STATE_DIR -ErrorAction SilentlyContinue
    Remove-Item Env:FAKE_WRITE_FILE -ErrorAction SilentlyContinue
    Remove-Item Env:FAKE_MODE -ErrorAction SilentlyContinue
    $filterNote = ""
    if ($Filter) {
        if ($script:matched -eq 0) { [Console]::Error.WriteLine("ERROR: no case matches filter `"$Filter`" (0 of $($script:total) cases)"); exit 1 }
        $filterNote = " (filter: `"$Filter`", $($script:matched) of $($script:total) cases)"
    }
    Write-TimingSummary
    if ($failed) { Write-Host "FAILED $failed / $($passed + $failed)$filterNote"; exit 1 }
    Write-Host "OK $passed$filterNote"
}
