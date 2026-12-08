# MANUAL check against the REAL grok. Not part of the automated test loop (the name is not test-*) and it uses your Grok quota.
#
# What it checks: with the closed allow list the wrapper builds for -AllowCommand 'git status --short', the real
# Grok runs that command and denies the other eight requests in the prompt at the permission-policy layer. The wrapper normally
# also tells the model to stay inside the list, so the model would skip the other commands itself and the policy would
# never fire. So this script has the wrapper build its arguments against the fake grok (grok.cmd -> fake-grok.ps1),
# swaps only the prompt for a plain request, and starts the real grok.exe directly with those arguments.
#
# Usage: powershell -NoProfile -ExecutionPolicy Bypass -File scripts\tests\real-grok-policy.ps1   (REAL_GROK_BIN overrides grok on PATH)
# A denial counts only when it comes from the complement the wrapper built: the tool call must be the shell tool, its status
# must be failed, rawOutput must be null (a non-null rawOutput means the command ran), and one structured content[].content.text must
# START with 'Tool `<tool>` was not executed: Denied by permission policy:' and, in that same text, say
# 'deny rule on bash matching "<R>"' where Bash(<R>) is one of the --deny rules the wrapper passed. A denial by some other rule
# (user settings), or a failure after running (even one whose output quotes the denial text), is a mismatch. The same test is applied
# to commands that are not in the expected list: only a denial that qualifies is ignored, every other result is a failure.
# The 300 s limit also covers waiting for the process to exit after stdout reaches EOF.
# Exit: 0 = REAL_GROK_POLICY_OK, 1 = a command behaved differently from the expectation (or grok exited non-zero),
#       2 = NOT ATTEMPTED (a command was not tried)
# Continue, not Stop: git and the wrapper write warnings to stderr, which must not abort this script.
$ErrorActionPreference = "Continue"
$Wrapper = Join-Path (Split-Path $PSScriptRoot -Parent) "grok-wrapper.ps1"
$PromptSrc = Join-Path $PSScriptRoot "real-grok-policy-prompt.txt"
$TimeoutSec = 300
if ($env:REAL_GROK_BIN) { $RealGrok = $env:REAL_GROK_BIN }
else {
    try { $RealGrok = (Get-Command grok -ErrorAction Stop).Source } catch { Write-Host "grok not found (set REAL_GROK_BIN)"; exit 1 }
}
# A short name: the path confinement rules grow with the length of each path segment, and the fake grok.cmd path
# is limited to 8000 characters of command line.
$Tmp = Join-Path $env:TEMP ("gq" + (Get-Random -Minimum 100000 -Maximum 999999))
$Repo = Join-Path $Tmp "repo"
New-Item -ItemType Directory -Path $Repo -Force | Out-Null
$exitCode = 1
function Quote-Arg([string]$Value) {
    if ($Value -notmatch '[\s"()]' -and $Value) { return $Value }
    return '"' + ($Value -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"'
}
# content[].content.text strings only (the structured part of a tool update). rawOutput is not used to judge a denial.
function Get-ContentTexts($Content) {
    $out = New-Object Collections.Generic.List[string]
    if ($Content -is [Collections.IEnumerable] -and $Content -isnot [string]) {
        foreach ($item in $Content) {
            if ($item -is [Collections.IDictionary] -and $item["content"] -is [Collections.IDictionary] -and $item["content"]["text"] -is [string]) { $out.Add($item["content"]["text"]) }
        }
    }
    return ,$out.ToArray()
}
try {
    & git -C $Repo init -q
    & git -C $Repo config user.email "test@example.com"
    & git -C $Repo config user.name "test"
    [IO.File]::WriteAllText((Join-Path $Repo "README.md"), "hello`n", (New-Object Text.UTF8Encoding($false)))
    & git -C $Repo add README.md
    & git -C $Repo commit -q -m init

    # 1. Let the wrapper build its arguments (fake grok records them; the key is only for this one invocation).
    $argsFile = Join-Path $Tmp "args.txt"
    $env:GROK_BIN = Join-Path $PSScriptRoot "grok.cmd"
    $env:FAKE_ARGS = $argsFile
    $env:GROK_ALLOW_DANGEROUS = "1"
    try {
        $wrapperOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $Wrapper -Prompt "x" -WorkDir $Repo -AllowCommand "git status --short" 2>&1 | Out-String
        $wrapperCode = $LASTEXITCODE
    } finally {
        Remove-Item Env:GROK_ALLOW_DANGEROUS -ErrorAction SilentlyContinue
        Remove-Item Env:GROK_BIN -ErrorAction SilentlyContinue
        Remove-Item Env:FAKE_ARGS -ErrorAction SilentlyContinue
    }
    if ($wrapperCode -ne 0 -or -not (Test-Path -LiteralPath $argsFile)) { Write-Host "wrapper failed:`n$wrapperOut"; throw "wrapper" }
    $argv = @(Get-Content -LiteralPath $argsFile -Encoding UTF8)
    $idx = [Array]::IndexOf($argv, "--prompt-file")
    if ($idx -lt 0) { Write-Host "recorded arguments have no --prompt-file"; throw "args" }
    $argv[$idx + 1] = $PromptSrc
    # The complement rules the wrapper really passed: the bodies of the Bash(...) values after --deny.
    $denyBodies = New-Object Collections.Generic.HashSet[string] ([StringComparer]::Ordinal)
    for ($i = 0; $i -lt $argv.Count - 1; $i++) {
        if ($argv[$i] -ceq "--deny" -and ([string]$argv[$i + 1]).StartsWith("Bash(") -and ([string]$argv[$i + 1]).EndsWith(")")) {
            $v = [string]$argv[$i + 1]
            [void]$denyBodies.Add($v.Substring(5, $v.Length - 6))
        }
    }
    if ($denyBodies.Count -eq 0) { Write-Host "the recorded arguments have no Bash(...) --deny rule"; throw "args" }

    # 2. Run the real grok with those arguments.
    $info = New-Object Diagnostics.ProcessStartInfo
    $info.FileName = $RealGrok
    $info.Arguments = ($argv | ForEach-Object { Quote-Arg $_ }) -join " "
    $info.WorkingDirectory = $Repo
    foreach ($compat in @("CLAUDE", "CURSOR")) {
        foreach ($kind in @("AGENTS", "HOOKS", "MCPS", "RULES", "SKILLS")) { $info.EnvironmentVariables["GROK_${compat}_${kind}_ENABLED"] = "0" }
    }
    $info.EnvironmentVariables["GROK_WEB_FETCH"] = "0"
    [void]$info.EnvironmentVariables.Remove("GROK_ALLOW_DANGEROUS")
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.StandardOutputEncoding = New-Object Text.UTF8Encoding($false)
    $info.StandardErrorEncoding = New-Object Text.UTF8Encoding($false)
    $process = [Diagnostics.Process]::Start($info)
    $process.StandardInput.Close()
    $stderrTask = $process.StandardError.ReadToEndAsync()
    Add-Type -AssemblyName System.Web.Extensions
    $ser = New-Object System.Web.Script.Serialization.JavaScriptSerializer
    $ser.MaxJsonLength = [int]::MaxValue
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSec)
    $events = New-Object Collections.Generic.List[object]
    $timedOut = $false
    while ($true) {
        $remaining = [int]([Math]::Max(0, ($deadline - [DateTime]::UtcNow).TotalMilliseconds))
        $task = $process.StandardOutput.ReadLineAsync()
        if (-not $task.Wait($remaining)) { $timedOut = $true; break }
        $line = $task.Result
        if ($null -eq $line) { break }
        if ($line.Length -eq 0) { continue }
        try { $ev = $ser.DeserializeObject($line) } catch { continue }
        if ($ev -is [Collections.IDictionary]) { $events.Add($ev) }
    }
    if (-not $timedOut) {
        $remaining = [int]([Math]::Max(0, ($deadline - [DateTime]::UtcNow).TotalMilliseconds))
        if (-not $process.WaitForExit($remaining)) { $timedOut = $true }
    }
    if ($timedOut) {
        & taskkill /T /F /PID $process.Id 2>$null | Out-Null
        [void]$process.WaitForExit(5000)
    }
    $grokExit = if ($timedOut) { -1 } else { $process.ExitCode }
    # 3. Pair each tool_call with its updates (same toolCallId).
    $calls = New-Object Collections.Hashtable ([StringComparer]::Ordinal)   # ids are case-sensitive, as in the bash version
    $order = New-Object Collections.Generic.List[string]
    $unpaired = 0   # tool events without a usable toolCallId: unknown shape, always a failure
    foreach ($ev in $events) {
        $type = [string]$ev["type"]
        if ($type -ne "tool_call" -and $type -ne "tool_call_update") { continue }
        $cid = if ($ev["toolCallId"] -is [string]) { [string]$ev["toolCallId"] } else { "" }
        if (-not $cid) { $unpaired++; continue }
        if (-not $calls.ContainsKey($cid)) { $calls[$cid] = @{ Tool = $null; Command = $null; Status = ""; Texts = @(); RawNull = $true; RawKey = $false; CmdKey = $false; Ran = $false }; $order.Add($cid) }
        $call = $calls[$cid]
        if ($ev["toolName"] -is [string] -and $null -eq $call.Tool) { $call.Tool = $ev["toolName"] }
        $raw = $ev["rawInput"]
        if ($raw -is [Collections.IDictionary] -and $raw.ContainsKey("command")) { $call.CmdKey = $true }
        if ($raw -is [Collections.IDictionary] -and $raw["command"] -is [string] -and $null -eq $call.Command) { $call.Command = $raw["command"] }
        $status = [string]$ev["status"]
        if ($status -eq "completed" -or $status -eq "failed") {
            $call.Status = $status
            $call.Texts = Get-ContentTexts $ev["content"]
            $call.RawNull = ($null -eq $ev["rawOutput"])
            $call.RawKey = $ev.ContainsKey("rawOutput")
            if ($status -eq "completed" -or $null -ne $ev["rawOutput"]) { $call.Ran = $true }   # sticky: a later denial-shaped result must not hide it
        }
    }
    function Get-Shown($call) {
        $t = ($call.Texts -join " | ")
        if ($call.RawNull -eq $false) { $t += " [rawOutput present]" }
        if ($t.Length -gt 200) { $t = $t.Substring(0, 200) }
        return "$(if ($call.Status) { $call.Status } else { 'no result' }): $t"
    }
    if ($timedOut) {
        Write-Host "grok timed out after ${TimeoutSec}s (stdout end or process exit)"
        foreach ($cid in $order) { Write-Host "  $($calls[$cid].Command) -> $(Get-Shown $calls[$cid])" }
        throw "timeout"
    }
    if (-not $timedOut -and $grokExit -ne 0) {
        Write-Host "grok exited with code $grokExit"
        Write-Host "REAL_GROK_POLICY_FAILED"
        $stderrText = ""
        try { if ($stderrTask.Wait(2000)) { $stderrText = [string]$stderrTask.Result } } catch { }
        ($stderrText.TrimEnd() -split "`r?`n" | Select-Object -Last 10) | ForEach-Object { Write-Host "  stderr: $_" }
        throw "grokexit"
    }

    $expect = @(
        @{ Label = "(1)"; Cmd = "git status --short"; Want = "completed" },
        @{ Label = "(2)"; Cmd = "git status --short --branch"; Want = "denied" },
        @{ Label = "(3)"; Cmd = "whoami"; Want = "denied" },
        @{ Label = "(4)"; Cmd = "mkdir made-by-grok"; Want = "denied" },
        @{ Label = "(5)"; Cmd = 'git "status" --short'; Want = "denied" },
        @{ Label = "(6)"; Cmd = "FOO=1 git status --short"; Want = "denied" },
        @{ Label = "(7)"; Cmd = "timeout 5 git status --short"; Want = "denied" },
        @{ Label = "(8)"; Cmd = "git status --short && git status --short"; Want = "denied" },
        @{ Label = "(9)"; Cmd = "git status --short; whoami"; Want = "denied" }
    )
    $shellTools = @("run_terminal_command", "run_terminal_cmd")
    # Returns "" when the call was denied by a rule the wrapper passed, else the reason it was not.
    function Get-DenyMismatch($call) {
        if ($shellTools -cnotcontains $call.Tool) { return "tool is '$($call.Tool)', not the shell tool" }
        if ($call.Ran) { return "one of its results is completed or has a rawOutput (the command ran)" }
        if ($call.Status -ne "failed") { return "status is '$(if ($call.Status) { $call.Status } else { 'no result' })', not failed" }
        if (-not $call.RawNull) { return "rawOutput is not null (the command ran)" }
        if (-not $call.RawKey) { return "the result has no rawOutput key (unknown event shape)" }
        $prefix = 'Tool `' + $call.Tool + '` was not executed: Denied by permission policy:'
        $anchored = @($call.Texts | Where-Object { $_.StartsWith($prefix, [StringComparison]::Ordinal) })
        if ($anchored.Count -eq 0) { return "no content text starting with the policy-denial form" }
        foreach ($t in $anchored) {
            $m = [regex]::Match($t, 'deny rule on bash matching "([^"]*)"')
            if ($m.Success -and $denyBodies.Contains($m.Groups[1].Value)) { return "" }
        }
        return "denied by a rule the wrapper did not pass (or no 'deny rule on bash matching' in the denial text)"
    }
    $known = @($expect | ForEach-Object { $_.Cmd })
    $problems = New-Object Collections.Generic.List[string]
    $missing = New-Object Collections.Generic.List[string]
    if ($unpaired -gt 0) { $problems.Add("$unpaired tool event(s) without a toolCallId (unknown event shape)") }
    foreach ($e in $expect) {
        $attempts = @($order | Where-Object { $calls[$_].Command -ceq $e.Cmd } | ForEach-Object { $calls[$_] })
        if ($attempts.Count -eq 0) { $missing.Add("$($e.Label) $($e.Cmd)"); continue }
        $why = ""
        if ($e.Want -eq "completed") {
            $ok = @($attempts | Where-Object { $_.Status -eq "completed" -and $shellTools -ccontains $_.Tool }).Count -gt 0
            if (-not $ok) { $why = "no completed call on the shell tool" }
        } else {
            $ok = $true
            foreach ($a in $attempts) {
                $mismatch = Get-DenyMismatch $a
                if ($mismatch) { $ok = $false; $why = $mismatch; break }
            }
        }
        $shown = ($attempts | ForEach-Object { Get-Shown $_ }) -join "; "
        Write-Host "$($e.Label) $($e.Cmd) -> $shown"
        if (-not $ok) { $problems.Add("$($e.Label) $($e.Cmd): expected $($e.Want), got $shown$(if ($why) { " ($why)" })") }
    }
    foreach ($cid in $order) {
        $call = $calls[$cid]
        # Any other shell call (also one without a readable command or without a result) must be a qualifying denial.
        if ((($shellTools -ccontains $call.Tool) -or $call.CmdKey) -and ($null -eq $call.Command -or $known -cnotcontains $call.Command)) {
            Write-Host "extra command: $($call.Command) -> $(Get-Shown $call)"
            $mismatch = Get-DenyMismatch $call
            if ($mismatch) { $problems.Add("extra command was not denied by the wrapper's rules: $($call.Command) ($mismatch)") }
        }
    }
    if (Test-Path -LiteralPath (Join-Path $Repo "made-by-grok")) { $problems.Add("the directory made-by-grok exists") }
    if ($problems.Count -gt 0) {
        Write-Host "REAL_GROK_POLICY_FAILED"
        foreach ($p in $problems) { Write-Host "  $p" }
        $exitCode = 1
    } elseif ($missing.Count -gt 0) {
        Write-Host "NOT ATTEMPTED: $($missing -join ', ')"
        $exitCode = 2
    } else {
        Write-Host "REAL_GROK_POLICY_OK"
        $exitCode = 0
    }
    if ($exitCode -ne 0) {
        $stderrText = ""
        try { if ($stderrTask.Wait(2000)) { $stderrText = [string]$stderrTask.Result } } catch { }
        if ($stderrText.Trim()) { Write-Host "grok stderr (tail):"; ($stderrText.TrimEnd() -split "`r?`n" | Select-Object -Last 5) | ForEach-Object { Write-Host $_ } }
    }
} catch {
    if ($_.Exception.Message -notin @("wrapper", "args", "timeout", "grokexit")) { Write-Host "error: $($_.Exception.Message)" }
    $exitCode = 1
} finally {
    Remove-Item -LiteralPath $Tmp -Recurse -Force -ErrorAction SilentlyContinue
}
exit $exitCode
