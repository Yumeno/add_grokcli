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
if ($env:FAKE_WRITE_FILE) { [IO.File]::WriteAllText($env:FAKE_WRITE_FILE, "fake change", (New-Object Text.UTF8Encoding($false))) }
if ($env:FAKE_STDERR) { [Console]::Error.WriteLine($env:FAKE_STDERR) }

function Write-Line($Obj) {
    $json = $Obj | ConvertTo-Json -Compress -Depth 6
    [Console]::Out.Write($json)
    [Console]::Out.Write("`n")
    [Console]::Out.Flush()
}
$mode = if ($env:FAKE_MODE) { $env:FAKE_MODE } else { "success" }
if ($mode -eq "sleep") { Start-Sleep -Seconds 5; $mode = "success" }
if ($mode -eq "fail") { [Console]::Error.WriteLine("fake failure"); exit 7 }
if ($mode -eq "malformed") { [Console]::Out.Write("not json`n") }
if ($mode -eq "tool") { Write-Line @{ type = "tool_call"; toolCallId = "call_1"; toolName = "read_file"; status = "in_progress" } }
if ($mode -eq "denied") { Write-Line @{ type = "tool_call_update"; toolCallId = "call_1"; toolName = "run_terminal_cmd"; status = "denied" } }
if ($mode -eq "error") { Write-Line @{ type = "error"; message = "boom" } }
if ($mode -ne "empty" -and $mode -ne "denied" -and $mode -ne "error") {
    Write-Line @{ type = "text"; data = "fake response" }
}
$stop = if ($env:FAKE_STOP) { $env:FAKE_STOP } else { "EndTurn" }
Write-Line @{ type = "end"; stopReason = $stop; sessionId = "00000000-0000-0000-0000-000000000001" }
exit 0
