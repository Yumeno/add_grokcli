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
    Case "delegate and continue" {
        $env:FAKE_WRITE_FILE = Join-Path $Repo "hello.txt"
        $result = Run @("-SpecFile", $Spec, "-Repo", $Repo, "-Session", $Session)
        if ($result.Code -ne 0 -or $result.Text -notmatch '\[GROK_SESSION\] round=1') { throw $result.Text }
        $argv = Get-Content -LiteralPath $env:FAKE_ARGS -Encoding UTF8
        if ($argv -notcontains "--session-id" -or $argv -contains "--resume") { throw "first call must create a session id" }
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
} finally {
    Remove-Item Env:FAKE_WRITE_FILE -ErrorAction SilentlyContinue
    Remove-Item Env:FAKE_MODE -ErrorAction SilentlyContinue
    if ($failed) { Write-Host "FAILED $failed / $($passed + $failed)"; exit 1 }
    Write-Host "OK $passed"
}
