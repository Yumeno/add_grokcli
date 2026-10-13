param(
    [string]$SpecFile = "",
    [Parameter(Mandatory=$true)][string]$Repo,
    [string]$Attachment = "",
    [string]$AttachmentList = "",
    [string]$Model = "",
    [int]$Timeout = 600,
    [string]$Session = "",
    [switch]$CloseSession,
    [switch]$AdoptChanges,
    [switch]$AllowMedia,
    [switch]$AllowMcp
)
[Console]::OutputEncoding = New-Object Text.UTF8Encoding($false)
$OutputEncoding = [Console]::OutputEncoding
$UuidRegex = '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
function Fail([int]$Code,[string]$Message) {
    Write-Output "[GROK_IMPLEMENT_ERROR] $Message"; [Console]::Error.WriteLine("Error: $Message"); exit $Code
}
function Test-ImagineRequest([string]$Text) {
    if ([string]::IsNullOrWhiteSpace($Text)) { return $false }
    # Only a whole operation line (anchored at both ends) unlocks Imagine tools; words in the body do not.
    return [bool]($Text -match '(?m)^[ \t　]*操作[ \t　]*[:：][ \t　]*(画像生成|画像編集|動画生成|動画編集)[ \t　]*\r?$')
}
if ($CloseSession -and -not $Session) { Fail 1 "-CloseSession requires -Session." }
if ($CloseSession -and $SpecFile) { Fail 1 "-CloseSession cannot be combined with -SpecFile." }
if ($AdoptChanges -and (-not $Session -or $CloseSession)) { Fail 1 "-AdoptChanges is only valid when continuing a session." }
if (-not $CloseSession -and -not $SpecFile) { Fail 1 "-SpecFile is required unless -CloseSession is given." }
if ($SpecFile -and -not (Test-Path -LiteralPath $SpecFile -PathType Leaf)) { Fail 1 "Spec file not found: $SpecFile" }
if (-not (Test-Path -LiteralPath $Repo -PathType Container)) { Fail 1 "Repository not found: $Repo" }
if ($Timeout -le 0) { Fail 1 "Timeout must be greater than zero." }
$requestedRoot = (Resolve-Path -LiteralPath $Repo).Path
$root = & git -C $requestedRoot -c core.excludesFile= rev-parse --show-toplevel
if ($LASTEXITCODE -ne 0 -or -not $root) { Fail 1 "Target is not a Git working tree" }
$root = (Resolve-Path -LiteralPath ($root | Select-Object -First 1)).Path
$verify = Join-Path $PSScriptRoot "grok-verify.ps1"
$wrapper = Join-Path $PSScriptRoot "grok-wrapper.ps1"

if (-not ("GrokCliWin32.NativeMethods" -as [type])) {
    Add-Type -Namespace GrokCliWin32 -Name NativeMethods -MemberDefinition @'
[DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
public static extern IntPtr CreateFileW(
    string lpFileName, uint dwDesiredAccess, uint dwShareMode,
    IntPtr lpSecurityAttributes, uint dwCreationDisposition,
    uint dwFlagsAndAttributes, IntPtr hTemplateFile);
[DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
public static extern uint GetFinalPathNameByHandleW(
    IntPtr hFile, System.Text.StringBuilder lpszFilePath, uint cchFilePath, uint dwFlags);
[DllImport("kernel32.dll", SetLastError = true)]
public static extern bool CloseHandle(IntPtr hObject);
'@
}
function Get-Win32RealPath([string]$Path) {
    $INVALID_HANDLE = [IntPtr]::new(-1)
    $share = 0x00000001 -bor 0x00000002 -bor 0x00000004
    $handle = [GrokCliWin32.NativeMethods]::CreateFileW($Path, 0, $share, [IntPtr]::Zero, 3, 0x02000000, [IntPtr]::Zero)
    if ($handle -eq $INVALID_HANDLE) { Fail 1 "Could not open path to resolve its real location: $Path" }
    try {
        $sb = New-Object Text.StringBuilder 32768
        $len = [GrokCliWin32.NativeMethods]::GetFinalPathNameByHandleW($handle, $sb, $sb.Capacity, 0)
        if ($len -eq 0 -or $len -ge $sb.Capacity) { Fail 1 "Could not resolve the real path of: $Path" }
        $resolved = $sb.ToString(0, [int]$len)
    } finally { [void][GrokCliWin32.NativeMethods]::CloseHandle($handle) }
    if ($resolved.StartsWith('\\?\UNC\')) { $resolved = '\\' + $resolved.Substring(8) }
    elseif ($resolved.StartsWith('\\?\')) { $resolved = $resolved.Substring(4) }
    return $resolved
}
$root = Get-Win32RealPath $root

function Join-Display([string[]]$Items) {
    return (($Items | ForEach-Object { $_ -replace "`r?`n", '\n' }) -join ',')
}
function Get-SessionPath([string]$Path) {
    $full = [IO.Path]::GetFullPath($Path)
    $parent = Split-Path -Parent $full
    if (-not (Test-Path -LiteralPath $parent -PathType Container)) { Fail 1 "Session directory not found: $parent" }
    $realParent = Get-Win32RealPath $parent
    $full = Join-Path $realParent (Split-Path -Leaf $full)
    if ($full.StartsWith($root + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase) -or ($full -ieq $root)) {
        Fail 1 "Session file must be outside the repository: $Path"
    }
    return $full
}
function Test-IsLink([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return $false }
    $item = Get-Item -LiteralPath $Path -Force
    return (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)
}
function New-FileExclusive([string]$Path) {
    try {
        $fs = [IO.File]::Open($Path, [IO.FileMode]::CreateNew)
        $fs.Close()
    } catch { Fail 1 "Could not create session file exclusively: $Path" }
}
function Get-DirtyPaths {
    $raw = & git -C $root -c core.excludesFile= status --porcelain=v1 --untracked-files=all -z 2>$null
    if ($LASTEXITCODE -ne 0) { Fail 1 "Could not read Git status." }
    $joined = ($raw -join "`n")
    $fields = New-Object Collections.Generic.List[string]
    foreach ($f in ([Text.Encoding]::UTF8.GetString([Text.Encoding]::UTF8.GetBytes($joined)) -split "`0")) {
        if ($f -ne "") { $fields.Add($f) }
    }
    $paths = New-Object Collections.Generic.List[string]
    $i = 0
    while ($i -lt $fields.Count) {
        $entry = $fields[$i]
        if ($entry.Length -lt 3) { $i++; continue }
        $status = $entry.Substring(0, 2)
        $paths.Add($entry.Substring(3).Replace("\", "/"))
        if ($status[0] -eq 'R' -or $status[1] -eq 'R') {
            $i++
            if ($i -lt $fields.Count) { $paths.Add($fields[$i].Replace("\", "/")) }
        }
        $i++
    }
    return @($paths | Sort-Object -Unique)
}
function Test-OwnedPathValid([string]$Path) {
    if ([string]::IsNullOrEmpty($Path)) { Fail 1 "Session file is invalid: empty owned entry." }
    if ($Path.StartsWith("/") -or [IO.Path]::IsPathRooted($Path)) { Fail 1 "Session file is invalid: owned entry is absolute: $Path" }
    if ($Path -match '^[A-Za-z]:') { Fail 1 "Session file is invalid: owned entry is absolute: $Path" }
    if ($Path.Contains("\")) { Fail 1 "Session file is invalid: owned entry must use forward slashes: $Path" }
    foreach ($seg in $Path -split '/') { if ($seg -eq '..') { Fail 1 "Session file is invalid: owned entry contains '..': $Path" } }
}
# ConvertFrom-Json and JavaScriptSerializer both keep the last value for a repeated key without error,
# so repeated keys are found with a small tokenizer. Input must already be known to be valid JSON.
function Find-DuplicateJsonKey([string]$Json) {
    Add-Type -AssemblyName System.Web.Extensions
    $ser = New-Object System.Web.Script.Serialization.JavaScriptSerializer
    $stack = New-Object Collections.Generic.List[object]
    $i = 0
    $n = $Json.Length
    while ($i -lt $n) {
        $c = $Json[$i]
        if ($c -eq '"') {
            $start = $i + 1
            $i++
            while ($i -lt $n -and $Json[$i] -ne '"') { if ($Json[$i] -eq '\') { $i++ }; $i++ }
            $rawKey = $Json.Substring($start, $i - $start)
            $top = if ($stack.Count) { $stack[$stack.Count - 1] } else { $null }
            if ($null -ne $top -and $top.IsObject -and $top.ExpectKey) {
                $key = [string]$ser.DeserializeObject('"' + $rawKey + '"')
                if (-not $top.Seen.Add($key)) { return $key }
                $top.ExpectKey = $false
            }
        } elseif ($c -eq '{') {
            $stack.Add([pscustomobject]@{ IsObject = $true; ExpectKey = $true; Seen = (New-Object Collections.Generic.HashSet[string]([StringComparer]::Ordinal)) })
        } elseif ($c -eq '[') {
            $stack.Add([pscustomobject]@{ IsObject = $false; ExpectKey = $false; Seen = $null })
        } elseif ($c -eq '}' -or $c -eq ']') {
            if ($stack.Count) { $stack.RemoveAt($stack.Count - 1) }
        } elseif ($c -eq ',') {
            if ($stack.Count -and $stack[$stack.Count - 1].IsObject) { $stack[$stack.Count - 1].ExpectKey = $true }
        }
        $i++
    }
    return $null
}
function Read-SessionStrict([string]$Path, [string]$ExpectedSnapshot) {
    $raw = Get-Content -LiteralPath $Path -Raw -Encoding UTF8
    try { $obj = $raw | ConvertFrom-Json } catch { Fail 1 "Session file is invalid: not valid JSON." }
    $dupKey = Find-DuplicateJsonKey $raw
    if ($null -ne $dupKey) { Fail 1 "Session file is invalid: duplicated field '$dupKey'." }
    $props = @($obj.PSObject.Properties | ForEach-Object { $_.Name })
    $dupes = @($props | Group-Object | Where-Object { $_.Count -gt 1 })
    if ($dupes.Count) { Fail 1 "Session file is invalid: duplicated field '$($dupes[0].Name)'." }
    $known = @("version","repo","snapshot","round","owned","grok_session")
    $unknown = @($props | Where-Object { $known -notcontains $_ })
    if ($unknown.Count) { Fail 1 "Session file is invalid: unknown field '$($unknown[0])'." }
    foreach ($req in @("version","repo","snapshot","round","grok_session")) {
        if (-not ($props -contains $req)) { Fail 1 "Session file is invalid: missing field '$req'." }
    }
    if ($obj.version -ne 1) { Fail 1 "Session file is invalid: unsupported version." }
    if ($obj.repo -isnot [string] -or $obj.repo -ine $root) { Fail 1 "Session belongs to a different repository: $($obj.repo)" }
    if ($obj.snapshot -isnot [string] -or $obj.snapshot -ine $ExpectedSnapshot) { Fail 1 "Session file is invalid: unexpected snapshot path: $($obj.snapshot)" }
    if ($obj.grok_session -isnot [string] -or $obj.grok_session -notmatch $UuidRegex) { Fail 1 "Session file is invalid: grok_session is not a UUID." }
    $roundOk = $false
    if ($obj.round -is [int] -or $obj.round -is [long] -or $obj.round -is [decimal] -or $obj.round -is [double]) {
        $roundDecimal = [decimal]$obj.round
        if ([decimal]::Truncate($roundDecimal) -eq $roundDecimal -and $roundDecimal -ge 1) { $roundOk = $true }
    }
    if (-not $roundOk) { Fail 1 "Session file is invalid: round is not a positive integer: $($obj.round)" }
    $ownedList = @()
    if ($null -ne $obj.owned) { $ownedList = @($obj.owned) }
    foreach ($p in $ownedList) { Test-OwnedPathValid ([string]$p) }
    return [ordered]@{ round = [int]$obj.round; owned = @($ownedList | ForEach-Object { [string]$_ }); grok_session = [string]$obj.grok_session }
}
function Write-Session([string]$Path, [string]$Snap, [int]$Round, [string[]]$Owned, [string]$GrokSession) {
    $obj = [ordered]@{ version=1; repo=$root; snapshot=$Snap; round=$Round; owned=@($Owned); grok_session=$GrokSession }
    [IO.File]::WriteAllText($Path, ($obj | ConvertTo-Json -Depth 8), (New-Object Text.UTF8Encoding($false)))
}

$lockPath = $null
$lockHeld = $false
function Enter-SessionLock([string]$Path) {
    $script:lockPath = "$Path.lock"
    try {
        $fs = [IO.File]::Open($script:lockPath, [IO.FileMode]::CreateNew)
        $writer = New-Object IO.StreamWriter($fs, (New-Object Text.UTF8Encoding($false)))
        $writer.Write("pid=$PID time=$((Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ'))`n")
        $writer.Flush(); $writer.Close(); $fs.Close()
        $script:lockHeld = $true
    } catch {
        $info = ""
        if (Test-Path -LiteralPath $script:lockPath -PathType Leaf) { $info = (Get-Content -LiteralPath $script:lockPath -Raw -ErrorAction SilentlyContinue) }
        Fail 1 "Session is locked by another run (lock: $($script:lockPath), $info). Remove the lock file manually if that run is no longer active."
    }
}
function Exit-SessionLock {
    if ($script:lockHeld) {
        Remove-Item -LiteralPath $script:lockPath -Force -ErrorAction SilentlyContinue
        $script:lockHeld = $false
    }
}

if ($Session) {
    $sessionPath = Get-SessionPath $Session
    $snapshotSidecar = "$sessionPath.snapshot"
    if (Test-IsLink $sessionPath) { Fail 1 "Session file must not be a link." }
    if (Test-IsLink $snapshotSidecar) { Fail 1 "Session file must not be a link." }
}
if ($CloseSession) {
    Enter-SessionLock $sessionPath
    try {
        if (-not (Test-Path -LiteralPath $sessionPath -PathType Leaf)) { Fail 1 "Session file not found: $Session" }
        Remove-Item -LiteralPath $sessionPath -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $snapshotSidecar -Force -ErrorAction SilentlyContinue
        Write-Output "[GROK_SESSION] closed path=$sessionPath"
        exit 0
    } finally { Exit-SessionLock }
}
if ($Session) { Enter-SessionLock $sessionPath }

$owned = @()
$round = 1
$grokSession = ""
try {
    if ($Session -and (Test-Path -LiteralPath $sessionPath -PathType Leaf)) {
        $parsed = Read-SessionStrict $sessionPath $snapshotSidecar
        $snapshot = $snapshotSidecar
        if (-not (Test-Path -LiteralPath $snapshot -PathType Leaf)) { Fail 1 "Session snapshot not found: $snapshot" }
        $snapObj = Get-Content -LiteralPath $snapshot -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($snapObj.repo -and ($snapObj.repo -ine $root)) { Fail 1 "Session snapshot belongs to a different repository: $($snapObj.repo)" }
        $owned = @($parsed.owned)
        $round = [int]$parsed.round + 1
        $grokSession = $parsed.grok_session
        $dirtyNow = Get-DirtyPaths
        $ownedSet = New-Object Collections.Generic.HashSet[string]([StringComparer]::OrdinalIgnoreCase)
        foreach ($p in $owned) { [void]$ownedSet.Add($p) }
        $outside = @($dirtyNow | Where-Object { -not $ownedSet.Contains($_) })
        if ($outside.Count) {
            if (-not $AdoptChanges) { Fail 1 "Working tree has changes outside this delegation session: $(Join-Display $outside)" }
            $owned = @($owned + $outside | Sort-Object -Unique)
            Write-Output "[GROK_SESSION] adopted=$($outside.Count) paths=$(Join-Display $outside)"
        }
    } else {
        if ($AdoptChanges) { Fail 1 "-AdoptChanges is only valid when continuing a session." }
        $dirty = & git -C $root -c core.excludesFile= status --porcelain=v1 --untracked-files=all
        if ($LASTEXITCODE -ne 0) { Fail 1 "Could not read Git status" }
        if ($dirty) { Fail 1 "Working tree is not clean. Commit or stash changes before delegation." }
        $grokSession = [guid]::NewGuid().ToString()
        if ($Session) {
            $snapshot = $snapshotSidecar
            if (Test-Path -LiteralPath $snapshot) { Fail 1 "Session snapshot already exists: $snapshot" }
        } else {
            $snapshot = Join-Path $env:TEMP ("grok-verify-" + [guid]::NewGuid().ToString("N") + ".json")
        }
        & powershell -NoProfile -ExecutionPolicy Bypass -File $verify snapshot -Repo $root -Snapshot $snapshot | Out-Null
        if ($LASTEXITCODE -ne 0) { Fail $LASTEXITCODE "Could not create pre-execution snapshot." }
        if ($Session) {
            New-FileExclusive $sessionPath
            Write-Session $sessionPath $snapshot 1 @() $grokSession
        }
    }

    $promptFile = Join-Path $env:TEMP ("grok-impl-prompt-" + [guid]::NewGuid().ToString("N") + ".txt")
    $spec = Get-Content -LiteralPath $SpecFile -Raw -Encoding UTF8
    $safety = Get-Content -LiteralPath (Join-Path $PSScriptRoot "grok-implement-safety.txt") -Raw -Encoding UTF8
    [IO.File]::WriteAllText($promptFile, "$safety`n`n---`n`n$spec", (New-Object Text.UTF8Encoding($false)))
    try {
        $procArgs = @("-Mode","implement","-PromptFile",$promptFile,"-WorkDir",$root,"-Timeout",[string]$Timeout)
        if ($Session -and $round -gt 1) { $procArgs += @("-Resume",$grokSession) } else { $procArgs += @("-SessionId",$grokSession) }
        if ($Attachment) { $procArgs += @("-Attachment",$Attachment) }
        if ($AttachmentList) { $procArgs += @("-AttachmentList",$AttachmentList) }
        if ($Model) { $procArgs += @("-Model",$Model) }
        if ($AllowMedia -or (Test-ImagineRequest $spec)) { $procArgs += "-AllowMedia" }
        if ($AllowMcp) { $procArgs += "-AllowMcp" }
        & powershell -NoProfile -ExecutionPolicy Bypass -File $wrapper @procArgs
        $code = $LASTEXITCODE
        & powershell -NoProfile -ExecutionPolicy Bypass -File $verify check -Repo $root -Snapshot $snapshot
        $verifyCode = $LASTEXITCODE
        $sessionWriteFailed = $false
        if ($Session) {
            $finalDirty = Get-DirtyPaths
            $ownedSet = New-Object Collections.Generic.HashSet[string]([StringComparer]::OrdinalIgnoreCase)
            foreach ($p in $owned) { [void]$ownedSet.Add($p) }
            foreach ($p in $finalDirty) { [void]$ownedSet.Add($p) }
            $newOwned = @($ownedSet | Sort-Object)
            try {
                Write-Session $sessionPath $snapshot $round $newOwned $grokSession
                Write-Output "[GROK_SESSION] round=$round owned=$($newOwned.Count) path=$sessionPath"
            } catch { $sessionWriteFailed = $true }
        }
        if ($sessionWriteFailed) {
            [Console]::Error.WriteLine("[GROK_IMPLEMENT_ERROR] Could not update session file $sessionPath (wrapper_exit=$code verify_exit=$verifyCode)")
            exit 4
        }
        if ($verifyCode -ne 0) { Fail $verifyCode "Post-execution verification failed. Changes were not rolled back." }
        if ($code -ne 0) { Fail $code "Grok run failed with exit code $code. See the wrapper output above." }
    } finally {
        if (-not $Session) { Remove-Item -LiteralPath $snapshot -Force -ErrorAction SilentlyContinue }
        Remove-Item -LiteralPath $promptFile -Force -ErrorAction SilentlyContinue
    }
} finally { Exit-SessionLock }
