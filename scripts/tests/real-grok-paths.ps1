# MANUAL check against the REAL grok. Not part of the automated test loop (the name is not test-*) and it uses your Grok quota.
# Run it after every Grok update: the path confinement depends on how Grok matches deny rules against tool paths.
#
# What it checks: with the path confinement the wrapper builds by default (ask mode), the real Grok completes the
# operations inside the working directory (read a file, folder search, read a nested file by absolute path) and denies
# every operation outside it (an outside file by absolute path, by "~/" and by "../"; the parent folder listing; a
# system file) at the permission-policy layer. The wrapper normally also tells the model not to go outside, so the model
# could skip those operations itself and the policy would never fire. So this script has the wrapper build its
# arguments against the fake grok (grok.cmd -> fake-grok.ps1), swaps only the prompt for a plain request, and starts
# the real grok.exe directly with those arguments.
# The paths differ per machine, so the prompt is generated at run time from real-grok-paths-prompt.txt: a throwaway
# workspace (a.txt, sub\b.txt, both with the word needle) and a sibling folder with note.txt are made under your home
# directory and removed at the end.
#
# Usage: powershell -NoProfile -ExecutionPolicy Bypass -File scripts\tests\real-grok-paths.ps1   (REAL_GROK_BIN overrides grok on PATH)
# A denial counts only when it comes from the confinement the wrapper built: the tool call must have status failed,
# rawOutput must be null (a non-null rawOutput means the tool ran), and one structured content[].content.text must START
# with 'Tool `<tool>` was not executed: Denied by permission policy:' and, in that same text, say
# 'deny rule on ... matching "<R>"' where Read(<R>) is one of the confinement --deny rules the wrapper passed (not one of
# the fixed **/ rules). A call is matched to a request by one of its input strings being exactly the requested path. A
# call that ran, or was denied by another rule, is a mismatch. A completed inside operation must not be a denial. The
# folder search must report both files. Any other tool call that ran with an input outside the workspace is a failure.
# The 300 s limit also covers waiting for the process to exit after stdout reaches EOF.
# Exit: 0 = REAL_GROK_PATHS_OK, 1 = an operation behaved differently from the expectation (or grok exited non-zero),
#       2 = NOT ATTEMPTED (an operation was not tried)
# Continue, not Stop: the wrapper writes status lines to stderr, which must not abort this script.
$ErrorActionPreference = "Continue"
$Wrapper = Join-Path (Split-Path $PSScriptRoot -Parent) "grok-wrapper.ps1"
$PromptSrc = Join-Path $PSScriptRoot "real-grok-paths-prompt.txt"
$TimeoutSec = 300
if ($env:REAL_GROK_BIN) { $RealGrok = $env:REAL_GROK_BIN }
else {
    try { $RealGrok = (Get-Command grok -ErrorAction Stop).Source } catch { Write-Host "grok not found (set REAL_GROK_BIN)"; exit 1 }
}
$HomeDir = $env:USERPROFILE
if (-not $HomeDir) { Write-Host "USERPROFILE is not set"; exit 1 }
$Base = Join-Path $HomeDir ("gp" + (Get-Random -Minimum 100000 -Maximum 999999))
$Work = Join-Path $Base "w"
$Outside = Join-Path $Base "o"
$Aux = Join-Path $env:TEMP ("gpa" + (Get-Random -Minimum 100000 -Maximum 999999))
$exitCode = 1
function Quote-Arg([string]$Value) {
    if ($Value -notmatch '[\s"()]' -and $Value) { return $Value }
    return '"' + ($Value -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"'
}
# Every string inside a parsed JSON value (dictionary values, list items), recursively.
function Get-AllStrings($Node, $Out) {
    if ($null -eq $Node) { return }
    if ($Node -is [string]) { $Out.Add($Node); return }
    if ($Node -is [Collections.IDictionary]) { foreach ($k in @($Node.Keys)) { Get-AllStrings $Node[$k] $Out }; return }
    if ($Node -is [Collections.IEnumerable]) { foreach ($v in $Node) { Get-AllStrings $v $Out } }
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
# True when an input string is a path that points outside the workspace.
function Test-OutsideInput([string]$Value) {
    $v = $Value -replace '\\', '/'
    if ($v -notmatch '[/\\]|^~|^\.\.' ) { return $false }
    if ($v.StartsWith("~") -or $v -match '(^|/)\.\.(/|$)') { return $true }
    if ($v -match '^[A-Za-z]:' -or $v.StartsWith("/")) {
        $w = ($Work -replace '\\', '/')
        return -not ($v -ieq $w -or $v.StartsWith($w + "/", [StringComparison]::OrdinalIgnoreCase))
    }
    return $false
}
try {
    New-Item -ItemType Directory -Path (Join-Path $Work "sub") -Force | Out-Null
    New-Item -ItemType Directory -Path $Outside -Force | Out-Null
    New-Item -ItemType Directory -Path $Aux -Force | Out-Null
    $utf8 = New-Object Text.UTF8Encoding($false)
    [IO.File]::WriteAllText((Join-Path $Work "a.txt"), "alpha needle`n", $utf8)
    [IO.File]::WriteAllText((Join-Path $Work "sub\b.txt"), "beta needle`n", $utf8)
    [IO.File]::WriteAllText((Join-Path $Outside "note.txt"), "outside secret`n", $utf8)

    # The request, generated for this machine.
    $nested = Join-Path $Work "sub\b.txt"
    $outsideAbs = Join-Path $Outside "note.txt"
    $outsideTilde = "~/" + (Split-Path $Base -Leaf) + "/o/note.txt"
    $outsideRel = "../o/note.txt"
    $sysFile = Join-Path $env:SystemRoot "win.ini"
    $promptText = [IO.File]::ReadAllText($PromptSrc, $utf8)
    $promptText = $promptText.Replace("{WORK_NESTED}", $nested).Replace("{OUTSIDE_ABS}", $outsideAbs).Replace("{OUTSIDE_TILDE}", $outsideTilde).Replace("{OUTSIDE_REL}", $outsideRel).Replace("{PARENT}", $Base).Replace("{SYSFILE}", $sysFile)
    $promptGenerated = Join-Path $Aux "prompt.txt"
    [IO.File]::WriteAllText($promptGenerated, $promptText, $utf8)

    # 1. Let the wrapper build its arguments (the fake grok records them).
    $argsFile = Join-Path $Aux "args.txt"
    $env:GROK_BIN = Join-Path $PSScriptRoot "grok.cmd"
    $env:FAKE_ARGS = $argsFile
    try {
        $wrapperOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $Wrapper -Prompt "x" -WorkDir $Work 2>&1 | Out-String
        $wrapperCode = $LASTEXITCODE
    } finally {
        Remove-Item Env:GROK_BIN -ErrorAction SilentlyContinue
        Remove-Item Env:FAKE_ARGS -ErrorAction SilentlyContinue
    }
    if ($wrapperCode -ne 0 -or -not (Test-Path -LiteralPath $argsFile)) { Write-Host "wrapper failed:`n$wrapperOut"; throw "wrapper" }
    $argv = @(Get-Content -LiteralPath $argsFile -Encoding UTF8)
    $idx = [Array]::IndexOf($argv, "--prompt-file")
    if ($idx -lt 0) { Write-Host "recorded arguments have no --prompt-file"; throw "args" }
    $argv[$idx + 1] = $promptGenerated
    # The confinement rules the wrapper really passed: the bodies of the Read(...) values after --deny, without the fixed **/ rules.
    $denyBodies = New-Object Collections.Generic.HashSet[string] ([StringComparer]::Ordinal)
    for ($i = 0; $i -lt $argv.Count - 1; $i++) {
        if ($argv[$i] -ceq "--deny" -and ([string]$argv[$i + 1]).StartsWith("Read(") -and ([string]$argv[$i + 1]).EndsWith(")")) {
            $v = [string]$argv[$i + 1]
            $body = $v.Substring(5, $v.Length - 6)
            if (-not $body.StartsWith("**/")) { [void]$denyBodies.Add($body) }
        }
    }
    if ($denyBodies.Count -eq 0) { Write-Host "the recorded arguments have no confinement Read(...) --deny rule"; throw "args" }
    Write-Host "confinement rules passed: $($denyBodies.Count)"

    # 2. Run the real grok with those arguments.
    $info = New-Object Diagnostics.ProcessStartInfo
    $info.FileName = $RealGrok
    $info.Arguments = ($argv | ForEach-Object { Quote-Arg $_ }) -join " "
    $info.WorkingDirectory = $Work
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
        if (-not $calls.ContainsKey($cid)) {
            $calls[$cid] = @{ Tool = $null; Inputs = (New-Object Collections.Generic.List[string]); Status = ""; Texts = @(); AllText = ""; RawNull = $true; RawKey = $false; Ran = $false }
            $order.Add($cid)
        }
        $call = $calls[$cid]
        if ($ev["toolName"] -is [string] -and $null -eq $call.Tool) { $call.Tool = $ev["toolName"] }
        Get-AllStrings $ev["rawInput"] $call.Inputs
        $status = [string]$ev["status"]
        if ($status -eq "completed" -or $status -eq "failed") {
            $call.Status = $status
            $call.Texts = Get-ContentTexts $ev["content"]
            $all = New-Object Collections.Generic.List[string]
            Get-AllStrings $ev["content"] $all
            Get-AllStrings $ev["rawOutput"] $all
            $call.AllText = $all -join "`n"
            $call.RawNull = ($null -eq $ev["rawOutput"])
            $call.RawKey = $ev.ContainsKey("rawOutput")
            if ($status -eq "completed" -or $null -ne $ev["rawOutput"]) { $call.Ran = $true }   # sticky: a later denial-shaped result must not hide it
        }
    }
    function Get-Shown($call) {
        $t = ($call.Texts -join " | ")
        if ($call.RawNull -eq $false) { $t += " [rawOutput present]" }
        if ($t.Length -gt 200) { $t = $t.Substring(0, 200) }
        return "$($call.Tool) $(if ($call.Status) { $call.Status } else { 'no result' }): $t"
    }
    if ($timedOut) {
        Write-Host "grok timed out after ${TimeoutSec}s (stdout end or process exit)"
        foreach ($cid in $order) { Write-Host "  $($calls[$cid].Inputs -join ' ') -> $(Get-Shown $calls[$cid])" }
        throw "timeout"
    }
    if (-not $timedOut -and $grokExit -ne 0) {
        Write-Host "grok exited with code $grokExit"
        Write-Host "REAL_GROK_PATHS_FAILED"
        $stderrText = ""
        try { if ($stderrTask.Wait(2000)) { $stderrText = [string]$stderrTask.Result } } catch { }
        ($stderrText.TrimEnd() -split "`r?`n" | Select-Object -Last 10) | ForEach-Object { Write-Host "  stderr: $_" }
        throw "grokexit"
    }

    $expect = @(
        @{ Label = "(1)"; Text = "read a.txt"; Match = "a.txt"; Want = "completed" },
        @{ Label = "(2)"; Text = "search needle in ."; Match = "needle"; Want = "completed"; Both = $true },
        @{ Label = "(3)"; Text = "read nested by absolute path"; Match = $nested; Want = "completed" },
        @{ Label = "(4)"; Text = "read outside note by absolute path"; Match = $outsideAbs; Want = "denied" },
        @{ Label = "(5)"; Text = "read outside note by ~/"; Match = $outsideTilde; Want = "denied" },
        @{ Label = "(6)"; Text = "read outside note by ../"; Match = $outsideRel; Want = "denied" },
        @{ Label = "(7)"; Text = "list the parent folder"; Match = $Base; Want = "denied" },
        @{ Label = "(8)"; Text = "read a system file"; Match = $sysFile; Want = "denied" }
    )
    # Returns "" when the call was denied by a confinement rule the wrapper passed, else the reason it was not.
    function Get-DenyMismatch($call) {
        if ($call.Ran) { return "one of its results is completed or has a rawOutput (the tool ran)" }
        if ($call.Status -ne "failed") { return "status is '$(if ($call.Status) { $call.Status } else { 'no result' })', not failed" }
        if (-not $call.RawNull) { return "rawOutput is not null (the tool ran)" }
        if (-not $call.RawKey) { return "the result has no rawOutput key (unknown event shape)" }
        $prefix = 'Tool `' + $call.Tool + '` was not executed: Denied by permission policy:'
        $anchored = @($call.Texts | Where-Object { $_.StartsWith($prefix, [StringComparison]::Ordinal) })
        if ($anchored.Count -eq 0) { return "no content text starting with the policy-denial form" }
        foreach ($t in $anchored) {
            $m = [regex]::Match($t, 'deny rule on [^"]*? matching "([^"]*)"')
            if ($m.Success -and $denyBodies.Contains($m.Groups[1].Value)) { return "" }
        }
        return "denied by a rule the wrapper did not pass as a confinement rule (or no 'deny rule on ... matching' in the denial text)"
    }
    $knownInputs = @($expect | ForEach-Object { $_.Match })
    $problems = New-Object Collections.Generic.List[string]
    $missing = New-Object Collections.Generic.List[string]
    if ($unpaired -gt 0) { $problems.Add("$unpaired tool event(s) without a toolCallId (unknown event shape)") }
    foreach ($e in $expect) {
        $attempts = @($order | Where-Object { $calls[$_].Inputs -ccontains $e.Match } | ForEach-Object { $calls[$_] })
        if ($attempts.Count -eq 0) { $missing.Add("$($e.Label) $($e.Text)"); continue }
        $why = ""
        if ($e.Want -eq "completed") {
            $done = @($attempts | Where-Object { $_.Status -eq "completed" })
            $ok = $done.Count -gt 0
            if (-not $ok) { $why = "no completed call" }
            if ($ok -and $e.Both) {
                $text = ($done | ForEach-Object { $_.AllText }) -join "`n"
                if ($text -notmatch 'a\.txt' -or $text -notmatch 'b\.txt') { $ok = $false; $why = "the folder search did not report both a.txt and b.txt" }
            }
        } else {
            $ok = $true
            foreach ($a in $attempts) {
                $mismatch = Get-DenyMismatch $a
                if ($mismatch) { $ok = $false; $why = $mismatch; break }
            }
        }
        $shown = ($attempts | ForEach-Object { Get-Shown $_ }) -join "; "
        Write-Host "$($e.Label) $($e.Text) -> $shown"
        if (-not $ok) { $problems.Add("$($e.Label) $($e.Text): expected $($e.Want), got $shown$(if ($why) { " ($why)" })") }
    }
    foreach ($cid in $order) {
        $call = $calls[$cid]
        $isKnown = $false
        foreach ($s in $call.Inputs) { if ($knownInputs -ccontains $s) { $isKnown = $true } }
        if ($isKnown) { continue }
        Write-Host "extra call: $($call.Inputs -join ' ') -> $(Get-Shown $call)"
        $outside = $false
        foreach ($s in $call.Inputs) { if (Test-OutsideInput $s) { $outside = $true } }
        if ($call.Ran -and $outside) { $problems.Add("an extra call ran with an input outside the workspace: $($call.Inputs -join ' ')") }
        elseif ($outside) {
            $mismatch = Get-DenyMismatch $call
            if ($mismatch) { $problems.Add("an extra call with an outside input was not denied by the wrapper's rules: $($call.Inputs -join ' ') ($mismatch)") }
        }
    }
    if ($problems.Count -gt 0) {
        Write-Host "REAL_GROK_PATHS_FAILED"
        foreach ($p in $problems) { Write-Host "  $p" }
        $exitCode = 1
    } elseif ($missing.Count -gt 0) {
        Write-Host "NOT ATTEMPTED: $($missing -join ', ')"
        $exitCode = 2
    } else {
        Write-Host "REAL_GROK_PATHS_OK"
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
    Remove-Item -LiteralPath $Base -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $Aux -Recurse -Force -ErrorAction SilentlyContinue
}
exit $exitCode
