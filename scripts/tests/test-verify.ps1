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
