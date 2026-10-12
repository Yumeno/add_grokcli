$ErrorActionPreference = "Stop"
$Artifact = Join-Path (Split-Path $PSScriptRoot -Parent) "grok-artifact.ps1"
$Root = Join-Path $env:TEMP ("grok_artifact_test_" + [guid]::NewGuid().ToString("N"))
$Repo = Join-Path $Root "repo"
$Sessions = Join-Path $Root "sessions"
$SessionId = "11111111-1111-1111-1111-111111111111"
$ImageDir = Join-Path $Sessions ("encoded\" + $SessionId + "\images")
$Source = Join-Path $ImageDir "1.jpg"
New-Item -ItemType Directory -Path $ImageDir -Force | Out-Null
New-Item -ItemType Directory -Path (Join-Path $Repo "assets") -Force | Out-Null
git -C $Repo init -q
git -C $Repo config user.email "test@example.com"
git -C $Repo config user.name "test"
[IO.File]::WriteAllText((Join-Path $Repo "README.md"), "hello", (New-Object Text.UTF8Encoding($false)))
git -C $Repo add README.md
git -C $Repo commit -q -m "init"
$jpeg = [byte[]](
    0xFF,0xD8,0xFF,0xE0,0x00,0x10,0x4A,0x46,0x49,0x46,0x00,0x01,0x01,0x00,0x00,0x01,0x00,0x01,0x00,0x00,
    0xFF,0xC0,0x00,0x0B,0x08,0x00,0x01,0x00,0x01,0x01,0x01,0x11,0x00,
    0xFF,0xDA,0x00,0x08,0x01,0x01,0x00,0x00,0x3F,0x00,0x7F,
    0xFF,0xD9
)
[IO.File]::WriteAllBytes($Source, $jpeg)
$env:GROK_SESSIONS_DIR = $Sessions
$passed = 0
$failed = 0
function Run([string[]]$Arguments) {
    $outFile = Join-Path $Root ("out-" + [guid]::NewGuid().ToString("N") + ".txt")
    $errFile = Join-Path $Root ("err-" + [guid]::NewGuid().ToString("N") + ".txt")
    $all = @("-NoProfile","-ExecutionPolicy","Bypass","-File",$Artifact) + $Arguments
    $argString = ($all | ForEach-Object { '"' + ($_ -replace '"','\"') + '"' }) -join " "
    $process = Start-Process -FilePath "powershell" -ArgumentList $argString -RedirectStandardOutput $outFile -RedirectStandardError $errFile -Wait -PassThru -NoNewWindow
    $text = ""
    if (Test-Path -LiteralPath $outFile) { $text += [IO.File]::ReadAllText($outFile) }
    if (Test-Path -LiteralPath $errFile) { $text += [IO.File]::ReadAllText($errFile) }
    return @{ Code = $process.ExitCode; Text = $text }
}
function Case([string]$Name, [scriptblock]$Body) {
    try { & $Body; $script:passed++; Write-Host "PASS $Name" }
    catch { $script:failed++; Write-Host "FAIL $Name -- $_" }
}
try {
    $dest = Join-Path $Repo "assets\hero.jpg"
    Case "import jpeg" {
        $result = Run @("import","-Repo",$Repo,"-SessionId",$SessionId,"-Source",$Source,"-Destination",$dest)
        if ($result.Code -ne 0 -or $result.Text -notmatch '\[GROK_ARTIFACT_OK\] type=jpeg width=1 height=1') { throw $result.Text }
        if (-not (Test-Path -LiteralPath $dest)) { throw "destination missing" }
    }
    Case "refuse overwrite" {
        $result = Run @("import","-Repo",$Repo,"-SessionId",$SessionId,"-Source",$Source,"-Destination",$dest)
        if ($result.Code -eq 0 -or $result.Text -notmatch 'already exists') { throw $result.Text }
    }
    Case "refuse outside session" {
        $outside = Join-Path $Root "other.jpg"
        [IO.File]::WriteAllBytes($outside, $jpeg)
        $result = Run @("import","-Repo",$Repo,"-SessionId",$SessionId,"-Source",$outside,"-Destination",(Join-Path $Repo "assets\other.jpg"))
        if ($result.Code -eq 0 -or $result.Text -notmatch 'sessions directory') { throw $result.Text }
    }
    Case "refuse protected destination" {
        $result = Run @("import","-Repo",$Repo,"-SessionId",$SessionId,"-Source",$Source,"-Destination",(Join-Path $Repo ".env"))
        if ($result.Code -eq 0 -or $result.Text -notmatch 'protected') { throw $result.Text }
    }
} finally {
    Remove-Item Env:GROK_SESSIONS_DIR -ErrorAction SilentlyContinue
    if ($failed) { Write-Host "FAILED $failed / $($passed + $failed)"; exit 1 }
    Write-Host "OK $passed"
}
