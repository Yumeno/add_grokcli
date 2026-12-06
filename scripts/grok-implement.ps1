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
    [switch]$AllowMcp,
    [switch]$AllowWeb,
    [string]$AllowCommand = "",
    [string]$AllowCommandFile = "",
    [switch]$DangerouslySkipPermissions
)
[Console]::OutputEncoding = New-Object Text.UTF8Encoding($false)
$OutputEncoding = [Console]::OutputEncoding
$UuidRegex = '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
$script:allowTemp = ""
function Remove-AllowTemp {
    if ($script:allowTemp) { Remove-Item -LiteralPath $script:allowTemp -Force -ErrorAction SilentlyContinue; $script:allowTemp = "" }
}
function Fail([int]$Code,[string]$Message) {
    Remove-AllowTemp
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

# Shell opt-in is validated by the wrapper before any snapshot, lock, or git command. -AllowCommand is
# merged into one temporary file because Windows PowerShell 5.1 does not pass embedded quotes intact.
# A value the wrapper must reject is forwarded unchanged. An unexpected acceptance is still refused.
# -AllowWeb is not part of this check: search is a separate opt-in and does not need GROK_ALLOW_DANGEROUS.
$hasAllowCmd = $PSBoundParameters.ContainsKey('AllowCommand')
$hasAllowFile = $PSBoundParameters.ContainsKey('AllowCommandFile')
$allowTemp = ""
$allowForPrompt = @()
$allowArgs = @()
$allowPassThrough = $false
function Initialize-AllowInputs {
    $cmdOk = $hasAllowCmd -and $AllowCommand.Length -gt 0 -and $AllowCommand -notmatch '^\s+$' -and $AllowCommand -notmatch '\p{Cc}' -and $AllowCommand.IndexOf([char]0xFEFF) -lt 0
    $fileText = $null
    $fileOk = $false
    if ($hasAllowFile) {
        try {
            $fileText = (New-Object Text.UTF8Encoding($false, $true)).GetString([IO.File]::ReadAllBytes($AllowCommandFile))
            $fileOk = $true
        } catch { $fileOk = $false }
    }
    if (($hasAllowCmd -and -not $cmdOk) -or ($hasAllowFile -and -not $fileOk)) {
        $script:allowPassThrough = $true
        if ($hasAllowCmd) { $script:allowArgs += @("-AllowCommand", $AllowCommand) }
        if ($hasAllowFile) { $script:allowArgs += @("-AllowCommandFile", $AllowCommandFile) }
    } elseif ($hasAllowCmd -or $hasAllowFile) {
        $allowLines = New-Object Collections.Generic.List[string]
        if ($hasAllowCmd) { $allowLines.Add($AllowCommand) }
        if ($hasAllowFile) {
            $n = 0
            foreach ($l in @($fileText -split "`r`n|`n")) {
                $n++
                if ($n -eq 1 -and $l.Length -gt 0 -and $l[0] -eq [char]0xFEFF) { $l = $l.Substring(1) }
                if ($l -notmatch '^[ \t]*$') { $allowLines.Add($l) }
            }
        }
        $script:allowForPrompt = @($allowLines)
        $script:allowTemp = Join-Path $env:TEMP ("grok-allow-" + [guid]::NewGuid().ToString("N") + ".txt")
        $tempText = ""
        if ($hasAllowCmd) { $tempText = $AllowCommand + "`n" }
        if ($hasAllowFile) {
            $body = $fileText
            if ($hasAllowCmd -and $body.Length -gt 0 -and $body[0] -eq [char]0xFEFF) { $body = $body.Substring(1) }
            $tempText += $body
        }
        [IO.File]::WriteAllText($script:allowTemp, $tempText, (New-Object Text.UTF8Encoding($false)))
        $script:allowArgs += @("-AllowCommandFile", $script:allowTemp)
    }
    if ($DangerouslySkipPermissions) { $script:allowArgs += "-DangerouslySkipPermissions" }
}
if ($hasAllowCmd -or $hasAllowFile -or $DangerouslySkipPermissions -or $AllowWeb) {
    if ($CloseSession) { Fail 1 "-AllowCommand, -AllowCommandFile, -DangerouslySkipPermissions and -AllowWeb cannot be combined with -CloseSession." }
}
if ($hasAllowCmd -or $hasAllowFile -or $DangerouslySkipPermissions) {
    Initialize-AllowInputs
    $validateArgs = @($script:allowArgs)
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot "grok-wrapper.ps1") -ValidateExecOptInOnly @validateArgs
    $validateCode = $LASTEXITCODE
    if ($validateCode -ne 0) { Remove-AllowTemp; exit $validateCode }
    if ($allowPassThrough) { Fail 1 "The allow command options were not accepted." }
}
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

# Git execution guard: a file change under .git (config, config.worktree, commondir, hooks/*) can make the
# next git command run arbitrary code (core.fsmonitor, core.pager, diff.external, hooks ...). So the state of
# these files is recorded before grok starts, and after grok exits it is compared by reading the files directly,
# before any git command runs. This code never calls git.
# Record format (one entry per path, identical in grok-implement.sh):
#   file <sha256 of the content>      a regular file (read through the entry itself)
#   symlink <link target string>      a symbolic link or any other reparse point (junction ...): never followed,
#                                     a link to a directory is one entry and is not descended into
#   other                             a device or anything else that is not a regular file: only the kind, never opened
# Directories are descended into (except links); a hooks directory that is itself a link is one entry.
# Any failure to list, open, hash or resolve something throws; the callers stop without running git.
function Get-GuardEntry([string]$Path) {
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        $t = $item.Target
        if ($null -eq $t) { return "symlink (reparse point, target unavailable: $($item.LinkType))" }
        return "symlink " + (@($t) -join ";")
    }
    if ($item.PSIsContainer) { throw "unexpected directory: $Path" }
    if ($item.Attributes -band [IO.FileAttributes]::Device) { return "other" }   # only the kind, never opened
    $fs = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    try {
        $sha = [Security.Cryptography.SHA256]::Create()
        try { $h = ([BitConverter]::ToString($sha.ComputeHash($fs))).Replace("-", "").ToLowerInvariant() } finally { $sha.Dispose() }
    } finally { $fs.Dispose() }
    if ($h.Length -ne 64) { throw "hash failed: $Path" }
    return "file $h"
}
function Test-GuardExists([string]$Path) {
    try { $null = Get-Item -LiteralPath $Path -Force -ErrorAction Stop; return $true }
    catch [Management.Automation.ItemNotFoundException] { return $false }
}
function Resolve-GuardDir([string]$Base, [string]$P) {
    if (-not [IO.Path]::IsPathRooted($P)) { $P = Join-Path $Base $P }
    return [IO.Path]::GetFullPath($P)
}
function Add-GuardTree([hashtable]$State, [string]$Dir) {
    foreach ($item in @(Get-ChildItem -LiteralPath $Dir -Force -ErrorAction Stop)) {
        if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or -not $item.PSIsContainer) {
            $State[$item.FullName] = Get-GuardEntry $item.FullName
        } else { Add-GuardTree $State $item.FullName }
    }
}
# --- config include following (git's include.path / includeIf.<condition>.path), parsed without git ---
# The parser mirrors git's config.c (and the one in grok-implement.sh): case-insensitive section and
# variable names, "..." subsections, quoted values with \n \t \b \\ \" escapes, ; and # comments,
# backslash-newline continuation, CRLF, leading BOM. Anything it cannot parse, and anything it cannot resolve
# (~user/, %(prefix)/, empty paths, a directory as the target, nesting deeper than 10, a cycle), is a failure:
# the guard stops instead of guessing. Conditions of includeIf are never evaluated: every target is followed.
function Test-GuardSpace([char]$C) { return ($C -eq ' ' -or $C -eq "`t" -or $C -eq "`n" -or $C -eq "`r") }
function Get-GuardConfigIncludes([string]$T) {
    $n = $T.Length; $i = 0; $isinc = $false
    $result = New-Object Collections.Generic.List[string]
    while ($i -lt $n) {
        $c = $T[$i]
        if (Test-GuardSpace $c) { $i++; continue }
        if ($c -eq '#' -or $c -eq ';') { while ($i -lt $n -and $T[$i] -ne "`n") { $i++ }; continue }
        if ($c -eq '[') {
            $i++; $sec = ""
            while ($true) {
                if ($i -ge $n) { throw "unterminated section header" }
                $c = $T[$i]; $i++
                if ($c -eq ']') { break }
                if (Test-GuardSpace $c) {
                    if ($c -eq "`n") { throw "bad section header" }
                    while ($true) {
                        if ($i -ge $n) { throw "bad section header" }
                        $c = $T[$i]; $i++
                        if ($c -eq "`n") { throw "bad section header" }
                        if (-not (Test-GuardSpace $c)) { break }
                    }
                    if ($c -ne '"') { throw "bad section header" }
                    while ($true) {
                        if ($i -ge $n) { throw "bad section header" }
                        $c = $T[$i]; $i++
                        if ($c -eq "`n") { throw "bad section header" }
                        if ($c -eq '"') { break }
                        if ($c -eq '\') {
                            if ($i -ge $n) { throw "bad section header" }
                            $c = $T[$i]; $i++
                            if ($c -eq "`n") { throw "bad section header" }
                        }
                    }
                    if ($i -ge $n -or $T[$i] -ne ']') { throw "bad section header" }
                    $i++; break
                }
                if ($c -cmatch '^[a-zA-Z0-9.\-]$') { $sec += $c } else { throw "bad section header" }
            }
            $sec = $sec.ToLowerInvariant(); $first = $sec.Split('.')[0]
            $isinc = ($first -eq "include" -or $first -eq "includeif")
            continue
        }
        if ($c -cnotmatch '^[a-zA-Z]$') { throw "bad config line" }
        $name = ""
        while ($i -lt $n -and $T[$i] -cmatch '^[a-zA-Z0-9\-]$') { $name += $T[$i]; $i++ }
        $name = $name.ToLowerInvariant()
        while ($i -lt $n -and ($T[$i] -eq ' ' -or $T[$i] -eq "`t")) { $i++ }
        if ($i -ge $n -or $T[$i] -eq "`n") {
            if ($isinc -and $name -eq "path") { throw "include path without a value" }
            continue
        }
        if ($T[$i] -ne '=') { throw "bad config line" }
        $i++
        $val = New-Object Text.StringBuilder; $quote = $false; $space = 0; $comment = $false
        while ($true) {
            if ($i -ge $n) { $c = "`n" } else { $c = $T[$i]; $i++ }
            if ($c -eq "`n") { if ($quote) { throw "unterminated quote" }; break }
            if ($comment) { continue }
            if (-not $quote -and (Test-GuardSpace $c)) { if ($val.Length -gt 0) { $space++ }; continue }
            if (-not $quote -and ($c -eq ';' -or $c -eq '#')) { $comment = $true; continue }
            while ($space -gt 0) { [void]$val.Append(' '); $space-- }
            if ($c -eq '\') {
                if ($i -ge $n) { $c = "`n" } else { $c = $T[$i]; $i++ }
                switch -CaseSensitive ([string]$c) {
                    "`n" { }
                    "t" { [void]$val.Append("`t") }
                    "b" { [void]$val.Append([char]8) }
                    "n" { [void]$val.Append("`n") }
                    "\" { [void]$val.Append('\') }
                    '"' { [void]$val.Append('"') }
                    default { throw "invalid escape sequence" }
                }
                continue
            }
            if ($c -eq '"') { $quote = -not $quote; continue }
            [void]$val.Append($c)
        }
        if ($isinc -and $name -eq "path") { $result.Add($val.ToString()) }
    }
    return ,@($result)
}
function Resolve-GuardInclude([string]$Value, [string]$From) {
    if (-not $Value) { throw "empty include path" }
    if ($Value.StartsWith("~/")) {
        $home_ = $env:HOME; if (-not $home_) { $home_ = $env:USERPROFILE }
        if (-not $home_) { throw "no home directory for include path $Value" }
        return [IO.Path]::GetFullPath((Join-Path $home_ $Value.Substring(2)))
    }
    if ($Value.StartsWith("~")) { throw "unsupported include path (~user): $Value" }
    if ($Value.StartsWith("%(prefix)/")) { throw "unsupported include path (%(prefix)): $Value" }
    $p = $Value.Replace("/", "\")
    if (-not [IO.Path]::IsPathRooted($p)) { $p = Join-Path (Split-Path -Parent $From) $p }
    return [IO.Path]::GetFullPath($p)
}
function Get-GuardContentEntry([string]$Path) {
    $fs = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    try {
        $sha = [Security.Cryptography.SHA256]::Create()
        try { $h = ([BitConverter]::ToString($sha.ComputeHash($fs))).Replace("-", "").ToLowerInvariant() } finally { $sha.Dispose() }
    } finally { $fs.Dispose() }
    return "file $h"
}
# Records a top-level guard file (config, config.worktree, .git file, commondir). When it is a link, the string
# of the target is not enough: the content it points to is recorded as well, under "<key> (link content)", the
# same way include targets are. A directory behind the link is a failure; a dangling link is recorded as missing.
function Add-GuardFileEntry([hashtable]$State, [string]$Key, [string]$Path) {
    $State[$Key] = Get-GuardEntry $Path
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if (-not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { return }
    $through = $null
    try { $through = Get-Item -LiteralPath $Path -ErrorAction Stop } catch { }
    if ($null -eq $through -or -not (Test-Path -LiteralPath $Path)) { $State["$Key (link content)"] = "missing"; return }
    if ($through.PSIsContainer) { throw "guarded path is a link to a directory: $Path" }
    $State["$Key (link content)"] = Get-GuardContentEntry $Path
}
function Add-GuardConfig([hashtable]$State, [string]$File, [int]$Depth, [hashtable]$Ctx) {
    # parses an already recorded config file and records every include target
    if ($Depth -gt 10) { throw "config include nesting is deeper than 10 at $File" }
    if ($Ctx.Stack.ContainsKey($File)) { throw "config include cycle at $File" }
    if ($Ctx.Done.ContainsKey($File)) { return }
    $Ctx.Stack[$File] = $true
    $bytes = [IO.File]::ReadAllBytes($File)
    $text = (New-Object Text.UTF8Encoding($false)).GetString($bytes).Replace("`r`n", "`n")
    if ($text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }
    try { $incs = Get-GuardConfigIncludes $text } catch { throw "cannot parse config file ${File}: $($_.Exception.Message)" }
    foreach ($v in $incs) {
        try { $target = Resolve-GuardInclude $v $File } catch { throw "cannot resolve include path '$v' in ${File}: $($_.Exception.Message)" }
        $item = $null
        try { $item = Get-Item -LiteralPath $target -Force -ErrorAction Stop } catch [Management.Automation.ItemNotFoundException] { }
        if ($null -eq $item) { $State[$target] = "missing"; continue }
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            $State[$target] = Get-GuardEntry $target
            $through = $null
            try { $through = Get-Item -LiteralPath $target -ErrorAction Stop } catch { }
            if ($null -eq $through -or -not (Test-Path -LiteralPath $target)) { $State["$target (link content)"] = "missing"; continue }
            if ($through.PSIsContainer) { throw "included path is not a file: $target" }
            $State["$target (link content)"] = Get-GuardContentEntry $target
            Add-GuardConfig $State $target ($Depth + 1) $Ctx
        } elseif ($item.PSIsContainer) {
            throw "included path is not a file: $target"
        } else {
            $State[$target] = Get-GuardEntry $target
            Add-GuardConfig $State $target ($Depth + 1) $Ctx
        }
    }
    $Ctx.Stack.Remove($File)
    $Ctx.Done[$File] = $true
}
function Get-GitGuardState([string]$Root) {
    $state = @{}
    $guardCtx = @{ Stack = @{}; Done = @{} }
    $dotGit = Join-Path $Root ".git"
    $gitDir = $dotGit
    $di = Get-Item -LiteralPath $dotGit -Force -ErrorAction Stop
    if (-not $di.PSIsContainer) {
        Add-GuardFileEntry $state "$dotGit (gitdir file)" $dotGit
        $text = [IO.File]::ReadAllText($dotGit)
        if ($text -notmatch '(?m)^gitdir:\s*(.+?)\s*$') { throw ".git file has no gitdir line" }
        $gitDir = Resolve-GuardDir $Root $matches[1]
        if (-not (Test-Path -LiteralPath $gitDir -PathType Container)) { throw "gitdir not found: $gitDir" }
    }
    $common = $gitDir
    $commonFile = Join-Path $gitDir "commondir"
    if (Test-GuardExists $commonFile) {
        Add-GuardFileEntry $state $commonFile $commonFile
        $c = ([IO.File]::ReadAllText($commonFile)).Trim()
        if (-not $c) { throw "commondir is empty: $commonFile" }
        $common = Resolve-GuardDir $gitDir $c
        if (-not (Test-Path -LiteralPath $common -PathType Container)) { throw "commondir target not found: $common" }
    }
    foreach ($dir in @($common, $gitDir) | Select-Object -Unique) {
        foreach ($name in @("config", "config.worktree")) {
            $f = Join-Path $dir $name
            if (Test-GuardExists $f) {
                Add-GuardFileEntry $state $f $f
                Add-GuardConfig $state ([IO.Path]::GetFullPath($f)) 0 $guardCtx   # follow include.path / includeIf.*.path
            }
        }
    }
    $hooks = Join-Path $common "hooks"
    if (Test-GuardExists $hooks) {
        $hi = Get-Item -LiteralPath $hooks -Force -ErrorAction Stop
        if (($hi.Attributes -band [IO.FileAttributes]::ReparsePoint) -or -not $hi.PSIsContainer) {
            # hooks itself is a link (or not a directory): one entry, nothing inside is looked at
            $state[$hooks] = Get-GuardEntry $hooks
        } else {
            $state[$hooks] = "dir"   # the existence of a real hooks directory is recorded too
            Add-GuardTree $state $hooks
        }
    }
    return $state
}
function Compare-GitGuardState($Before, $After) {
    $changes = New-Object Collections.Generic.List[string]
    foreach ($k in ($Before.Keys | Sort-Object)) {
        if (-not $After.ContainsKey($k)) { $changes.Add("removed: $k") }
        elseif ($After[$k] -ne $Before[$k]) { $changes.Add("modified: $k") }
    }
    foreach ($k in ($After.Keys | Sort-Object)) { if (-not $Before.ContainsKey($k)) { $changes.Add("added: $k") } }
    return @($changes)
}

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
    # Without dangerous, the wrapper builds a closed list (allow + complement deny), so only the exact strings pass.
    # With dangerous nothing is restricted, so the addendum makes no matching claim.
    $addendum = ""
    if ($allowForPrompt.Count -or $DangerouslySkipPermissions) {
        $addLines = @('## 実行許可の追記(この呼び出しのみ。第 6 項の例外)')
        if ($DangerouslySkipPermissions) { $addLines += '呼び出し元の明示的な指示により、この呼び出しではシェルコマンドの実行が承認なしで許可されている。' }
        if ($allowForPrompt.Count) {
            if ($DangerouslySkipPermissions) {
                $addLines += '呼び出し元の明示的な指示により、この呼び出しでは次のコマンドの実行が許可されている。`;` や `&&` でつないだ列は、呼び出し元が許可した範囲ではない。'
            } else {
                $addLines += '呼び出し元の明示的な指示により、この呼び出しでは次のコマンドの実行が許可されている。先頭の空白を除いたコマンド文字列が列挙したものと同じものだけがポリシーで許可される。引数の追加、引用符での言い換え、環境変数代入や `timeout` の前置、連結は、実測した形では拒否された。別のコマンドも拒否される想定である。'
            }
            foreach ($c in $allowForPrompt) { $addLines += "- $c" }
        }
        $addLines += '許可されたコマンドは、依頼の検証に必要な範囲でだけ実行する。実行した場合は結果を報告し、実行しなかった・できなかったものは `### Verification Plan` に書く。'
        $addLines += '第 1〜4 項の制約(対象リポジトリ外の変更、`.git`・認証情報・`.env` の変更、破壊的 Git 操作、commit、push、PR 作成、依存追加)は変わらない。許可されたコマンドの実行を口実にこれらを行わない。'
        $addendum = ($addLines -join "`n")
    }
    $promptText = if ($addendum) { "$safety`n`n$addendum`n`n---`n`n$spec" } else { "$safety`n`n---`n`n$spec" }
    [IO.File]::WriteAllText($promptFile, $promptText, (New-Object Text.UTF8Encoding($false)))
    try {
        $procArgs = @("-Mode","implement","-PromptFile",$promptFile,"-WorkDir",$root,"-Timeout",[string]$Timeout)
        if ($Session -and $round -gt 1) { $procArgs += @("-Resume",$grokSession) } else { $procArgs += @("-SessionId",$grokSession) }
        if ($Attachment) { $procArgs += @("-Attachment",$Attachment) }
        if ($AttachmentList) { $procArgs += @("-AttachmentList",$AttachmentList) }
        if ($Model) { $procArgs += @("-Model",$Model) }
        if ($AllowMedia -or (Test-ImagineRequest $spec)) { $procArgs += "-AllowMedia" }
        if ($AllowMcp) { $procArgs += "-AllowMcp" }
        if ($AllowWeb) { $procArgs += "-AllowWeb" }
        $procArgs += $allowArgs
        # Git execution guard on every run, including session continuations. Record before grok, compare
        # by reading files (never git) before grok-verify. core.hooksPath outside .git/hooks is not covered.
        try { $guardBefore = Get-GitGuardState $root }
        catch {
            [Console]::Error.WriteLine("GROK: git guard: cannot record the Git control files: $($_.Exception.Message)")
            Write-Output "[GROK_GIT_GUARD_FAILED] The state of the files that control Git execution could not be recorded, so grok was not started and no further git command was run. $($_.Exception.Message)"
            Remove-AllowTemp
            exit 7
        }
        & powershell -NoProfile -ExecutionPolicy Bypass -File $wrapper @procArgs
        $code = $LASTEXITCODE
        try { $guardChanges = @(Compare-GitGuardState $guardBefore (Get-GitGuardState $root)) }
        catch { $guardChanges = @("unverifiable: $($_.Exception.Message)") }
        if ($guardChanges.Count) {
            foreach ($c in $guardChanges) { [Console]::Error.WriteLine("GROK: git guard: $c") }
            Write-Output "[GROK_GIT_CONFIG_CHANGED] Files that control Git execution changed during the run, so no git command was run (no verification, no session update; the working tree was left as is). Changed: $($guardChanges -join '; ')"
            Remove-AllowTemp
            exit 6
        }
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
        Remove-AllowTemp
        if (-not $Session) { Remove-Item -LiteralPath $snapshot -Force -ErrorAction SilentlyContinue }
        Remove-Item -LiteralPath $promptFile -Force -ErrorAction SilentlyContinue
    }
} finally { Exit-SessionLock }
