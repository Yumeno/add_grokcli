param([Parameter(ValueFromRemainingArguments=$true)][string[]]$Arguments)
[Console]::OutputEncoding = New-Object Text.UTF8Encoding($false)
$OutputEncoding = [Console]::OutputEncoding
if ($env:FAKE_ARGS) { [IO.File]::WriteAllLines($env:FAKE_ARGS, @($Arguments), (New-Object Text.UTF8Encoding($false))) }
if ($env:FAKE_CWD) { [IO.File]::WriteAllText($env:FAKE_CWD, (Get-Location).Path, (New-Object Text.UTF8Encoding($false))) }
if ($env:FAKE_ENV) {
    $lines = @(Get-ChildItem Env: | Where-Object { $_.Name -like "GROK_*" } | Sort-Object Name | ForEach-Object { "$($_.Name)=$($_.Value)" })
    [IO.File]::WriteAllLines($env:FAKE_ENV, $lines, (New-Object Text.UTF8Encoding($false)))
}
$promptPath = ""
for ($i = 0; $i -lt $Arguments.Count - 1; $i++) {
    if ($Arguments[$i] -eq "--prompt-file") { $promptPath = $Arguments[$i + 1] }
}
if ($promptPath -and $env:FAKE_PROMPT -and (Test-Path -LiteralPath $promptPath)) {
    [IO.File]::Copy($promptPath, $env:FAKE_PROMPT, $true)
}
if ($env:FAKE_WRITE_FILE) { $writeText = if ($env:FAKE_WRITE_CONTENT) { $env:FAKE_WRITE_CONTENT } else { "fake change" }; [IO.File]::WriteAllText($env:FAKE_WRITE_FILE, $writeText, (New-Object Text.UTF8Encoding($false))) }
if ($env:FAKE_STDERR) { [Console]::Error.WriteLine($env:FAKE_STDERR) }
if ($env:FAKE_GROK_SANDBOX_WARN) { [Console]::Error.WriteLine("warning: sandbox could not be applied: this build has no sandbox enforcement for this platform. The 'read-only' profile is not in effect.") }

function Write-Line($Obj) {
    $json = $Obj | ConvertTo-Json -Compress -Depth 6
    [Console]::Out.Write($json)
    [Console]::Out.Write("`n")
    [Console]::Out.Flush()
}
$mode = if ($env:FAKE_MODE) { $env:FAKE_MODE } else { "success" }
if ($mode -eq "sleep") { Start-Sleep -Seconds 5; $mode = "success" }
# leftover-end / leftover-noend: a child that outlives this process keeps holding the output pipes (it ends by itself after 10 s).
# leftover-end writes text and end; leftover-noend writes text only.
$noEnd = $false
if ($mode -eq "leftover-end" -or $mode -eq "leftover-noend") {
    $noEnd = ($mode -eq "leftover-noend")
    Start-Process -FilePath "powershell" -ArgumentList "-NoProfile", "-Command", "Start-Sleep -Seconds 10" -NoNewWindow | Out-Null
    $mode = "success"
}
# leftover-flood: like leftover-end, but the child keeps writing lines to stdout without a pause (it ends by itself after 20 s).
if ($mode -eq "leftover-flood") {
    $flood = '$e = (Get-Date).AddSeconds(20); while ((Get-Date) -lt $e) { [Console]::Out.WriteLine(\"leftover-noise\") }'
    Start-Process -FilePath "powershell" -ArgumentList "-NoProfile", "-Command", $flood -NoNewWindow | Out-Null
    $mode = "success"
}
if ($mode -eq "fail") { [Console]::Error.WriteLine("fake failure"); exit 7 }
if ($mode -eq "malformed") { [Console]::Out.Write("not json`n") }
if ($mode -eq "tool") { Write-Line @{ type = "tool_call"; toolCallId = "call_1"; toolName = "read_file"; status = "in_progress" } }
if ($mode -eq "denied") { Write-Line @{ type = "tool_call_update"; toolCallId = "call_1"; toolName = "run_terminal_cmd"; status = "denied" } }
if ($mode -eq "policy-denied") {
    Write-Line @{ type = "tool_call"; toolCallId = "call-1-0"; toolName = "read_file"; status = "pending" }
    Write-Line @{ type = "tool_call_update"; toolCallId = "call-1-0" }
    Write-Line @{ type = "tool_call_update"; toolCallId = "call-1-0"; status = "failed"; content = @(@{ type = "content"; content = @{ type = "text"; text = 'Tool `read_file` was not executed: Denied by permission policy: deny rule on read matching "**/.env"' } }) }
}
if ($mode -eq "policy-denied-upper") {
    Write-Line @{ type = "tool_call"; toolCallId = "call-2-0"; toolName = "read_file"; status = "pending" }
    Write-Line @{ type = "tool_call_update"; toolCallId = "call-2-0"; status = "FAILED"; content = @(@{ type = "content"; content = @{ type = "text"; text = 'Tool `read_file` was not executed: Denied by permission policy: deny rule on read matching "**/.env"' } }) }
}
if ($mode -eq "failed-plain") {
    Write-Line @{ type = "tool_call"; toolCallId = "call-3-0"; toolName = "read_file"; status = "pending" }
    Write-Line @{ type = "tool_call_update"; toolCallId = "call-3-0"; status = "failed"; content = @(@{ type = "content"; content = @{ type = "text"; text = "boom" } }) }
}
if ($mode -eq "failed-rawoutput-lure") {
    Write-Line @{ type = "tool_call"; toolCallId = "call-4-0"; toolName = "read_file"; status = "pending" }
    Write-Line @{ type = "tool_call_update"; toolCallId = "call-4-0"; status = "failed"; content = @(@{ type = "content"; content = @{ type = "text"; text = "boom" } }); rawOutput = "Tool x was not executed: Denied by permission policy: lure" }
}
if ($mode -eq "error") { Write-Line @{ type = "error"; message = "boom" } }
if ($mode -ne "empty" -and $mode -ne "denied" -and $mode -ne "error") {
    Write-Line @{ type = "text"; data = "fake response" }
}
if ($noEnd) { exit 0 }
$stop = if ($env:FAKE_STOP) { $env:FAKE_STOP } else { "EndTurn" }
Write-Line @{ type = "end"; stopReason = $stop; sessionId = "00000000-0000-0000-0000-000000000001" }
exit 0
