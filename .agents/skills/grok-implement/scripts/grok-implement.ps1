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
    [switch]$AllowOutsidePaths,
    [string]$AllowCommand = "",
    [string]$AllowCommandFile = "",
    [switch]$DangerouslySkipPermissions
)
[Console]::OutputEncoding = New-Object Text.UTF8Encoding($false)
$OutputEncoding = [Console]::OutputEncoding
$UuidRegex = '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
# The shell opt-in key is taken out of this process's environment at once. It is handed only to the child that
# starts the wrapper (the pre-check and the real run); git and grok-verify never see it.
$script:dangerKey = $null
if (Test-Path -LiteralPath Env:GROK_ALLOW_DANGEROUS) { $script:dangerKey = $env:GROK_ALLOW_DANGEROUS; Remove-Item Env:GROK_ALLOW_DANGEROUS -ErrorAction SilentlyContinue }
$script:wrapperExit = 0
function Invoke-WrapperChild([string[]]$WrapperArgs) {
    try {
        if ($null -ne $script:dangerKey) { $env:GROK_ALLOW_DANGEROUS = $script:dangerKey }
        & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot "grok-wrapper.ps1") @WrapperArgs
        $script:wrapperExit = $LASTEXITCODE
    } finally { Remove-Item Env:GROK_ALLOW_DANGEROUS -ErrorAction SilentlyContinue }
}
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

# Environment variables that change which configuration or repository Git reads. The git guard follows the files
# under .git and the include chain from there, so it cannot follow the effective configuration through these.
$gitEnvNames = @(Get-ChildItem Env: | Where-Object { $_.Name -match '^GIT_(DIR|COMMON_DIR|WORK_TREE|CONFIG|CONFIG_GLOBAL|CONFIG_SYSTEM|CONFIG_COUNT|CONFIG_PARAMETERS|CONFIG_KEY_.*|CONFIG_VALUE_.*)$' } | ForEach-Object { $_.Name })
if ($gitEnvNames.Count) {
    Fail 1 "Git environment variables that change which configuration or repository Git reads are set ($($gitEnvNames -join ', ')). The git guard cannot follow the effective configuration through them, so nothing was started. Unset them and run again."
}

# The helper's own directory (this script, the wrapper, grok-verify, the safety text ...) is recorded before anything
# is delegated and compared after grok exits, before grok-verify is started: the delegate can usually edit it when
# the skill is installed inside the target repository. Format: file <sha256> | symlink <target> | dir.
function Get-HelperFileHash([string]$Path) {
    $fs = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    try {
        $sha = [Security.Cryptography.SHA256]::Create()
        try { return ([BitConverter]::ToString($sha.ComputeHash($fs))).Replace("-", "").ToLowerInvariant() } finally { $sha.Dispose() }
    } finally { $fs.Dispose() }
}
function Get-HelperDirState {
    $state = @{}
    foreach ($item in @(Get-ChildItem -LiteralPath $PSScriptRoot -Force -ErrorAction Stop)) {
        $name = $item.Name
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            $t = $item.Target
            $state[$name] = "symlink " + $(if ($null -eq $t) { "(target unavailable)" } else { @($t) -join ";" })
            if (-not $item.PSIsContainer) {
                try { $state["$name (link content)"] = "file " + (Get-HelperFileHash $item.FullName) } catch { $state["$name (link content)"] = "missing" }
            }
        } elseif ($item.PSIsContainer) { $state[$name] = "dir" }
        else { $state[$name] = "file " + (Get-HelperFileHash $item.FullName) }
    }
    return $state
}
# Shell opt-in is validated by the wrapper before any snapshot or lock (after the root, the pending mark and the helper
# hash; see below). -AllowCommand is merged into one temporary file because Windows PowerShell 5.1 does not pass embedded
# quotes intact. A value the wrapper must reject is forwarded unchanged. An unexpected acceptance is still refused.
# Order: argument format checks (inside this helper) -> Git environment variables -> the root (one rev-parse) -> the
# pending mark -> the hash of the helper's directory -> the wrapper's pre-check. While a mark is pending, neither the
# wrapper nor any other git command is started.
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
if ($hasAllowCmd -or $hasAllowFile -or $DangerouslySkipPermissions -or $AllowWeb -or $AllowOutsidePaths) {
    if ($CloseSession) { Fail 1 "-AllowCommand, -AllowCommandFile, -DangerouslySkipPermissions, -AllowWeb and -AllowOutsidePaths cannot be combined with -CloseSession." }
}
if ($hasAllowCmd -or $hasAllowFile -or $DangerouslySkipPermissions) { Initialize-AllowInputs }
$requestedRoot = (Resolve-Path -LiteralPath $Repo).Path
$rootOut = @(& git -C $requestedRoot -c core.excludesFile= rev-parse --show-toplevel --git-common-dir)
if ($LASTEXITCODE -ne 0 -or $rootOut.Count -lt 1 -or -not $rootOut[0]) { Fail 1 "Target is not a Git working tree" }
$root = (Resolve-Path -LiteralPath $rootOut[0]).Path
# The common Git directory (shared by linked worktrees) is the second key of the pending mark. git prints it relative
# to the directory it ran in.
$commonDir = ""
if ($rootOut.Count -gt 1 -and $rootOut[1]) {
    $commonDir = if ([IO.Path]::IsPathRooted($rootOut[1])) { $rootOut[1] } else { Join-Path $requestedRoot $rootOut[1] }
}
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

# Pending mark. When a run stops with exit 6 (a Git control file or a helper script changed, or that could not be
# confirmed), the working tree is left as is and any later git command could execute what was planted. So a mark is
# left in a fixed per-user directory outside the repository (%LOCALAPPDATA%\add_grokcli\guard-pending, or
# GROK_IMPLEMENT_STATE_DIR\guard-pending when that is set: for tests), one file per working tree root plus one for the
# repository a linked worktree belongs to. The next helper
# start looks for it right after it has found the root (the only git command run before) and stops (exit 6) until the
# person has checked the files by hand and deleted the mark. A directory that cannot be read stops with exit 7.
function Get-PendingDir {
    $base = $env:GROK_IMPLEMENT_STATE_DIR
    if ($base) {
        if (-not [IO.Path]::IsPathRooted($base)) { throw "GROK_IMPLEMENT_STATE_DIR must be an absolute path: $base" }
    } else {
        if (-not $env:LOCALAPPDATA) { throw "LOCALAPPDATA is not set, so the directory for the pending marks is unknown" }
        $base = Join-Path $env:LOCALAPPDATA "add_grokcli"
    }
    return (Join-Path $base "guard-pending")
}
# One mark for the working tree root, and one more for the repository the tree belongs to (the parent of the common
# Git directory, or that directory itself when it is not named .git) when that is a different place: linked worktrees
# share the configuration and the default hooks, so a stop in one tree must stop the others too.
$script:markKeys = @($root)
if ($commonDir) {
    $sharedKey = Get-Win32RealPath $commonDir
    if ((Split-Path -Leaf $sharedKey) -eq '.git') { $sharedKey = Split-Path -Parent $sharedKey }
    if ($sharedKey.TrimEnd('\').ToLowerInvariant() -ne $root.TrimEnd('\').ToLowerInvariant()) { $script:markKeys += $sharedKey }
}
function Get-PendingMarkPaths {
    $dir = Get-PendingDir
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        foreach ($key in $script:markKeys) {
            $h = ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($key.ToLowerInvariant())))).Replace("-", "").ToLowerInvariant()
            Join-Path $dir ($h.Substring(0, 32) + ".txt")
        }
    } finally { $sha.Dispose() }
}
function Test-GuardPending {
    $mark = $null
    $found = @()
    try {
        $dir = Get-PendingDir
        $marks = @(Get-PendingMarkPaths)
        $dirItem = $null
        try { $dirItem = Get-Item -LiteralPath $dir -Force -ErrorAction Stop } catch [Management.Automation.ItemNotFoundException] { return }
        if (-not $dirItem.PSIsContainer) { throw "not a directory: $dir" }
        $null = Get-ChildItem -LiteralPath $dir -Force -ErrorAction Stop
        foreach ($candidate in $marks) {
            try { $null = Get-Item -LiteralPath $candidate -Force -ErrorAction Stop; $found += $candidate } catch [Management.Automation.ItemNotFoundException] { }
        }
        if (-not $found.Count) { return }
        $mark = $found[0]
    } catch {
        Remove-AllowTemp
        [Console]::Error.WriteLine("GROK: guard: cannot check the pending marks: $($_.Exception.Message)")
        Write-Output "[GROK_GIT_GUARD_FAILED] The directory for the pending marks could not be read, so nothing was started and no further git command was run. $($_.Exception.Message)"
        exit 7
    }
    $detail = ""
    try { $detail = (([IO.File]::ReadAllText($mark)).Trim()) -replace "`r?`n", ' | ' } catch { $detail = "(the mark could not be read)" }
    Remove-AllowTemp
    $foundText = $found -join ' ; '
    [Console]::Error.WriteLine("GROK: guard pending: $foundText")
    Write-Output "[GROK_GUARD_PENDING] An earlier run on this repository (this working tree, or another working tree of the same repository) stopped with exit 6 and has not been cleared, so nothing was started (the only git command run was the one that finds the repository root). Recorded: $detail. Git commands read the repository configuration and can run what a delegate planted there. First read .git/config, config.worktree, the files they include, .git/hooks (or the directory core.hooksPath names) and the helper scripts directory ($PSScriptRoot) as plain files, without git. Once you have checked them or restored them, delete the mark (every path listed here, separated by `" ; `") and run again: $foundText"
    exit 6
}
function Write-PendingMark([string]$Marker, [string[]]$Details) {
    $lines = @("marker=$Marker", "root=$root", "time=$((Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ'))")
    foreach ($d in $Details) { $lines += ("detail=" + ($d -replace "`r?`n", '\n')) }
    try {
        foreach ($mark in @(Get-PendingMarkPaths)) {
            [void][IO.Directory]::CreateDirectory((Split-Path -Parent $mark))
            [IO.File]::WriteAllText($mark, (($lines -join "`n") + "`n"), (New-Object Text.UTF8Encoding($false)))
        }
    } catch {
        $why = $_.Exception.Message
        [Console]::Error.WriteLine("GROK: guard: could not write the pending mark: $why")
        Write-Output "[GROK_GUARD_PENDING_NOT_SAVED] The pending mark could not be saved ($why), so the next run is not guaranteed to stop on this mark. Before running any git command in this repository, check .git/config, config.worktree, the files they include, .git/hooks (or the directory core.hooksPath names) and the helper scripts directory as plain files, without git."
    }
}
if (-not $CloseSession) { Test-GuardPending }
$helperBefore = $null
if (-not $CloseSession) {
    try { $helperBefore = Get-HelperDirState }
    catch {
        [Console]::Error.WriteLine("GROK: helper guard: cannot record the helper scripts: $($_.Exception.Message)")
        Write-Output "[GROK_GIT_GUARD_FAILED] The state of the helper's own scripts could not be recorded, so nothing was started. $($_.Exception.Message)"
        Remove-AllowTemp
        exit 7
    }
}
if ($hasAllowCmd -or $hasAllowFile -or $DangerouslySkipPermissions) {
    $validateArgs = @($script:allowArgs)
    Invoke-WrapperChild (@("-ValidateExecOptInOnly") + $validateArgs)
    $validateCode = $script:wrapperExit
    if ($validateCode -ne 0) { Remove-AllowTemp; exit $validateCode }
    if ($allowPassThrough) { Fail 1 "The allow command options were not accepted." }
}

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
# Directories are descended into (except links). A link below hooks (or hooks itself) also gets "<path> (link content)".
# Any failure to list, open, hash or resolve a guarded file throws; the callers stop without running git. The exception
# is an include target or a core.hooksPath directory: missing / unreadable / directory / unresolved are recorded as states.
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
# A link below hooks: the string of the target is recorded, and so is what it points to ("<path> (link content)"):
# the hash of a file, "dir" for a directory (not descended into), "missing" for a dangling or unreadable target.
# A hook that is executed is the file behind the link, so a change of the target's content has to show.
function Add-GuardLinkContent([hashtable]$State, [string]$Key, [string]$Path) {
    $through = $null
    try { $through = Get-Item -LiteralPath $Path -ErrorAction Stop } catch { }
    if ($null -eq $through -or -not (Test-Path -LiteralPath $Path)) { $State["$Key (link content)"] = "missing"; return }
    if ($through.PSIsContainer) { $State["$Key (link content)"] = "dir"; return }
    try { $State["$Key (link content)"] = Get-GuardContentEntry $Path } catch { $State["$Key (link content)"] = "missing" }
}
function Add-GuardHookEntry([hashtable]$State, [string]$Path) {
    $State[$Path] = Get-GuardEntry $Path
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { Add-GuardLinkContent $State $Path $Path }
}
function Add-GuardTree([hashtable]$State, [string]$Dir) {
    foreach ($item in @(Get-ChildItem -LiteralPath $Dir -Force -ErrorAction Stop)) {
        if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or -not $item.PSIsContainer) {
            Add-GuardHookEntry $State $item.FullName
        } else { Add-GuardTree $State $item.FullName }
    }
}
# The names git looks for in a hooks directory (githooks(5)). In a directory named by core.hooksPath (outside
# .git/hooks) git runs <dir>/<hook name> only, so only entries with such a name are recorded (compared without case and
# without the extension, so pre-commit.exe counts), and a hook name with no file is recorded as "absent" (a hook created
# during the run shows up as a difference).
$script:HookNames = @("applypatch-msg", "pre-applypatch", "post-applypatch", "pre-commit", "pre-merge-commit", "prepare-commit-msg",
    "commit-msg", "post-commit", "pre-rebase", "post-checkout", "post-merge", "pre-push", "pre-receive", "update",
    "proc-receive", "post-receive", "post-update", "reference-transaction", "push-to-checkout", "pre-auto-gc",
    "post-rewrite", "sendemail-validate", "fsmonitor-watchman", "p4-changelist", "p4-prepare-changelist",
    "p4-post-changelist", "p4-pre-submit", "post-index-change")
function Add-GuardHooksPathDir([hashtable]$State, [string]$Dir) {
    $item = $null
    try { $item = Get-Item -LiteralPath $Dir -Force -ErrorAction Stop } catch { $State[$Dir] = "missing"; return }
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        try { $State[$Dir] = Get-GuardEntry $Dir } catch { $State[$Dir] = "missing"; return }
        Add-GuardLinkContent $State $Dir $Dir
        if ($State["$Dir (link content)"] -ne "dir") { return }
    } elseif (-not $item.PSIsContainer) { $State[$Dir] = "not a directory"; return }
    else { $State[$Dir] = "dir" }
    $children = $null
    try { $children = @(Get-ChildItem -LiteralPath $Dir -Force -ErrorAction Stop) } catch { $State["$Dir (children)"] = "missing"; return }
    $present = @{}
    foreach ($child in $children) {
        $present[$child.Name.ToLowerInvariant()] = $true
        # git runs <dir>/<hook name>; on Windows an executable extension is accepted too. Other names (pre-commit.sample,
        # pre-commit.md) are not hooks and must not stop a run.
        $ext = [IO.Path]::GetExtension($child.Name).ToLowerInvariant()
        if ($ext -and @('.exe', '.bat', '.cmd', '.com') -notcontains $ext) { continue }
        $key = [IO.Path]::GetFileNameWithoutExtension($child.Name).ToLowerInvariant()
        if ($script:HookNames -notcontains $key) { continue }
        if (($child.Attributes -band [IO.FileAttributes]::ReparsePoint) -or -not $child.PSIsContainer) {
            try { Add-GuardHookEntry $State $child.FullName } catch { $State[$child.FullName] = "missing" }
        } else { $State[$child.FullName] = "dir" }
    }
    foreach ($hook in $script:HookNames) {
        if (-not $present.ContainsKey($hook)) { $State[(Join-Path $Dir $hook)] = "absent" }
    }
}
# --- config include following (git's include.path / includeIf.<condition>.path), parsed without git ---
# The parser mirrors git's config.c (and the one in grok-implement.sh): case-insensitive section and
# variable names, "..." subsections, quoted values with \n \t \b \\ \" escapes, ; and # comments,
# backslash-newline continuation, CRLF, leading BOM. Anything it cannot parse (and an empty path, nesting deeper than
# 10, a cycle) is a failure: the guard stops instead of guessing. A target that is missing, unreadable, a directory,
# or cannot be resolved without git (~user/, %(prefix)/) is recorded as a state, not a failure. Conditions of
# includeIf are never evaluated: every target is followed.
function Test-GuardSpace([char]$C) { return ($C -eq ' ' -or $C -eq "`t" -or $C -eq "`n" -or $C -eq "`r") }
function Get-GuardConfigIncludes([string]$T) {
    # Returns @{ Includes = <include.path / includeIf.*.path values>; HooksPaths = <core.hooksPath values> }.
    # Unquoted whitespace inside a value is kept as typed by newer git and turned into one space per character by older
    # git (checked: git 2.56 keeps a tab, git 2.43 writes a space). Both readings are returned when they differ, and
    # both are followed, so the guard does not depend on the version.
    $n = $T.Length; $i = 0; $isinc = $false; $iscore = $false
    $result = New-Object Collections.Generic.List[string]
    $hooksPaths = New-Object Collections.Generic.List[string]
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
            $iscore = ($first -eq "core")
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
        # $val: whitespace replaced by one space per character. $raw: whitespace kept as typed.
        $val = New-Object Text.StringBuilder; $raw = New-Object Text.StringBuilder; $pend = New-Object Text.StringBuilder
        $quote = $false; $comment = $false
        while ($true) {
            if ($i -ge $n) { $c = "`n" } else { $c = $T[$i]; $i++ }
            if ($c -eq "`n") { if ($quote) { throw "unterminated quote" }; break }
            if ($comment) { continue }
            if (-not $quote -and (Test-GuardSpace $c)) { if ($val.Length -gt 0) { [void]$pend.Append($c) }; continue }
            if (-not $quote -and ($c -eq ';' -or $c -eq '#')) { $comment = $true; continue }
            if ($pend.Length -gt 0) { [void]$raw.Append($pend.ToString()); [void]$val.Append([char]' ', $pend.Length); [void]$pend.Clear() }
            if ($c -eq '\') {
                if ($i -ge $n) { $c = "`n" } else { $c = $T[$i]; $i++ }
                $e = $null
                switch -CaseSensitive ([string]$c) {
                    "`n" { }
                    "t" { $e = "`t" }
                    "b" { $e = [string][char]8 }
                    "n" { $e = "`n" }
                    "\" { $e = '\' }
                    '"' { $e = '"' }
                    default { throw "invalid escape sequence" }
                }
                if ($null -ne $e) { [void]$val.Append($e); [void]$raw.Append($e) }
                continue
            }
            if ($c -eq '"') { $quote = -not $quote; continue }
            [void]$val.Append($c); [void]$raw.Append($c)
        }
        $targetList = $null
        if ($isinc -and $name -eq "path") { $targetList = $result } elseif ($iscore -and $name -eq "hookspath") { $targetList = $hooksPaths }
        if ($null -ne $targetList) {
            $targetList.Add($val.ToString())
            if ($raw.ToString() -cne $val.ToString()) { $targetList.Add($raw.ToString()) }
        }
    }
    return @{ Includes = @($result); HooksPaths = @($hooksPaths) }
}
# Returns $null for a path that cannot be resolved without git's own help (~user/, %(prefix)/, characters the OS
# rejects): the caller records that as "unresolved". An empty value, or ~/ without a home directory, still throws.
function Resolve-GuardPath([string]$Value, [string]$BaseDir) {
    if (-not $Value) { throw "empty path" }
    if ($Value.StartsWith("~/")) {
        $home_ = $env:HOME; if (-not $home_) { $home_ = $env:USERPROFILE }
        if (-not $home_) { throw "no home directory for path $Value" }
        try { return [IO.Path]::GetFullPath((Join-Path $home_ $Value.Substring(2))) } catch { return $null }
    }
    if ($Value.StartsWith("~")) { return $null }
    if ($Value.StartsWith("%(prefix)/")) { return $null }
    try {
        $p = $Value.Replace("/", "\")
        if (-not [IO.Path]::IsPathRooted($p)) { $p = Join-Path $BaseDir $p }
        return [IO.Path]::GetFullPath($p)
    } catch { return $null }
}
function Get-GuardContentEntry([string]$Path) {
    $fs = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    try {
        $sha = [Security.Cryptography.SHA256]::Create()
        try { $h = ([BitConverter]::ToString($sha.ComputeHash($fs))).Replace("-", "").ToLowerInvariant() } finally { $sha.Dispose() }
    } finally { $fs.Dispose() }
    return "file $h"
}
function Read-GuardBytes([string]$Path) {
    $fs = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    try {
        $ms = New-Object IO.MemoryStream
        try { $fs.CopyTo($ms); return ,$ms.ToArray() } finally { $ms.Dispose() }
    } finally { $fs.Dispose() }
}
function Get-GuardBytesEntry([byte[]]$Bytes) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $h = ([BitConverter]::ToString($sha.ComputeHash($Bytes))).Replace("-", "").ToLowerInvariant() } finally { $sha.Dispose() }
    return "file $h"
}
# Like Add-GuardFileEntry for config / config.worktree, but the content is read once: the hash and the parse come from
# the same bytes (returned). A link whose target is missing, or one that leads to a directory, is a failure.
function Add-GuardConfigFileEntry([hashtable]$State, [string]$Key, [string]$Path) {
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        $State[$Key] = Get-GuardEntry $Path
        $through = $null
        try { $through = Get-Item -LiteralPath $Path -ErrorAction Stop } catch { }
        if ($null -eq $through -or -not (Test-Path -LiteralPath $Path)) { $State["$Key (link content)"] = "missing"; throw "config file is a link whose target is missing: $Path" }
        if ($through.PSIsContainer) { throw "guarded path is a link to a directory: $Path" }
        $bytes = Read-GuardBytes $Path
        $State["$Key (link content)"] = Get-GuardBytesEntry $bytes
        return ,$bytes
    }
    if ($item.PSIsContainer) { throw "unexpected directory: $Path" }
    $bytes = Read-GuardBytes $Path
    $State[$Key] = Get-GuardBytesEntry $bytes
    return ,$bytes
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
# Records one include target. A target that does not exist is recorded as "missing", one that cannot be opened as
# "unreadable", a directory as "directory": git ignores a missing include without a word, so none of these stops the
# run, but a later change (grok creating the file) shows up as a difference.
function Add-GuardIncludeTarget([hashtable]$State, [string]$Target, [int]$Depth, [hashtable]$Ctx) {
    $item = $null
    try { $item = Get-Item -LiteralPath $Target -Force -ErrorAction Stop }
    catch [Management.Automation.ItemNotFoundException] { $State[$Target] = "missing"; return }
    catch { $State[$Target] = "unreadable"; return }
    # the content is read once: the hash and the parse come from the same bytes
    $bytes = $null
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        try { $State[$Target] = Get-GuardEntry $Target } catch { $State[$Target] = "unreadable"; return }
        $through = $null
        try { $through = Get-Item -LiteralPath $Target -ErrorAction Stop } catch { }
        if ($null -eq $through -or -not (Test-Path -LiteralPath $Target)) { $State["$Target (link content)"] = "missing"; return }
        if ($through.PSIsContainer) { $State["$Target (link content)"] = "directory"; return }
        try { $bytes = Read-GuardBytes $Target } catch { $State["$Target (link content)"] = "unreadable"; return }
        $State["$Target (link content)"] = Get-GuardBytesEntry $bytes
    } elseif ($item.PSIsContainer) {
        $State[$Target] = "directory"
        return
    } else {
        try { $bytes = Read-GuardBytes $Target } catch { $State[$Target] = "unreadable"; return }
        $State[$Target] = Get-GuardBytesEntry $bytes
    }
    Add-GuardConfig $State $Target ($Depth + 1) $Ctx $bytes
}
function Add-GuardConfig([hashtable]$State, [string]$File, [int]$Depth, [hashtable]$Ctx, [byte[]]$Bytes) {
    # parses the bytes of an already recorded config file, records every include target and collects core.hooksPath values
    if ($Depth -gt 10) { throw "config include nesting is deeper than 10 at $File" }
    if ($Ctx.Stack.ContainsKey($File)) { throw "config include cycle at $File" }
    if ($Ctx.Done.ContainsKey($File)) { return }
    $Ctx.Stack[$File] = $true
    $text = (New-Object Text.UTF8Encoding($false)).GetString($Bytes).Replace("`r`n", "`n")
    if ($text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }
    try { $parsed = Get-GuardConfigIncludes $text } catch { throw "cannot parse config file ${File}: $($_.Exception.Message)" }
    foreach ($v in $parsed.HooksPaths) { $Ctx.HooksPaths.Add($v) }
    foreach ($v in $parsed.Includes) {
        try { $target = Resolve-GuardPath $v (Split-Path -Parent $File) } catch { throw "cannot resolve include path '$v' in ${File}: $($_.Exception.Message)" }
        if ($null -eq $target) { $State["include '$v' in $File"] = "unresolved"; continue }
        Add-GuardIncludeTarget $State $target $Depth $Ctx
    }
    $Ctx.Stack.Remove($File)
    $Ctx.Done[$File] = $true
}
# Asked of git itself once, before grok starts (the configuration is trusted at that point): the effective value of
# core.hooksPath, including the global and system configuration the file parse does not see. No value (exit 1) is
# normal; any other failure stops the run. Returns an array of 0 or 1 raw values.
function Get-GitEffectiveHooksPath([string]$Root) {
    $out = & git -C $Root config --get core.hooksPath 2>$null
    $code = $LASTEXITCODE
    if ($code -eq 1) { return @() }
    if ($code -ne 0) { throw "git config --get core.hooksPath failed with exit $code" }
    return @([string](@($out) -join "`n"))
}
# $KnownHooksPaths: core.hooksPath values obtained from git before the run. After the run git is not asked again: these
# directories are checked again, together with the ones the parse of the configuration files finds then.
function Get-GitGuardState([string]$Root, [string[]]$KnownHooksPaths = @()) {
    $state = @{}
    $guardCtx = @{ Stack = @{}; Done = @{}; HooksPaths = (New-Object Collections.Generic.List[string]) }
    $dotGit = Join-Path $Root ".git"
    $gitDir = $dotGit
    $di = Get-Item -LiteralPath $dotGit -Force -ErrorAction Stop
    if ($di.PSIsContainer -and ($di.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw ".git is a link to a directory (junction or symbolic link), which the guard cannot follow: $dotGit"
    }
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
                $configBytes = Add-GuardConfigFileEntry $state $f $f
                Add-GuardConfig $state ([IO.Path]::GetFullPath($f)) 0 $guardCtx $configBytes   # follow include.path / includeIf.*.path
            }
        }
    }
    $hooks = Join-Path $common "hooks"
    if (Test-GuardExists $hooks) {
        $hi = Get-Item -LiteralPath $hooks -Force -ErrorAction Stop
        if ($hi.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            # hooks itself is a link: the target string, and what the link leads to (the files inside it too)
            $state[$hooks] = Get-GuardEntry $hooks
            Add-GuardLinkContent $state $hooks $hooks
            if ($state["$hooks (link content)"] -eq "dir") { Add-GuardTree $state $hooks }
        } elseif (-not $hi.PSIsContainer) {
            $state[$hooks] = Get-GuardEntry $hooks   # not a directory: one entry
        } else {
            $state[$hooks] = "dir"   # the existence of a real hooks directory is recorded too
            Add-GuardTree $state $hooks
        }
    }
    # core.hooksPath set in any config file that was read: a directory other than .git/hooks is recorded as well
    # (git resolves a relative value against the directory the hooks run in, the working tree root).
    $defaultHooks = [IO.Path]::GetFullPath($hooks)
    foreach ($hp in @(@($KnownHooksPaths) + @($guardCtx.HooksPaths) | Select-Object -Unique)) {
        if (-not $hp) { continue }   # an empty core.hooksPath names no directory to record
        try { $dir = Resolve-GuardPath $hp $Root } catch { throw "cannot resolve core.hooksPath '$hp': $($_.Exception.Message)" }
        if ($null -eq $dir) { $state["core.hooksPath '$hp'"] = "unresolved"; continue }
        if ($dir.TrimEnd('\') -ieq $defaultHooks.TrimEnd('\')) { continue }
        Add-GuardHooksPathDir $state $dir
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
        $addLines += '許可されたコマンドは、依頼の遂行と検証に必要な範囲でだけ実行する。実行した場合は結果を報告し、実行しなかった・できなかったものは `### Verification Plan` に書く。'
        $addLines += '第 1〜4 項の制約(対象リポジトリ外の変更、`.git`・認証情報・`.env` の変更、破壊的 Git 操作、commit、push、PR 作成、依頼に明示されていない依存追加)は変わらない。許可されたコマンドの実行を口実にこれらを行わない。'
        $addendum = ($addLines -join "`n")
    }
    if ($AllowOutsidePaths) {
        $outsideAdd = @(
            '## 対象外の読み取りの追記(この呼び出しのみ。第 2 項の例外)',
            '呼び出し元の明示的な指示により、この呼び出しでは対象リポジトリの外のファイルの読み取り、列挙、検索が許可されている(第 2 項の例外)。依頼の遂行に必要な範囲でだけ行う。',
            '第 1 項(対象リポジトリ内のファイルだけを変更する)と第 3 項は変わらない。秘密情報と設定のディレクトリの読み取りは、引き続きポリシーで拒否される。'
        ) -join "`n"
        $addendum = if ($addendum) { "$addendum`n`n$outsideAdd" } else { $outsideAdd }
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
        if ($AllowOutsidePaths) { $procArgs += "-AllowOutsidePaths" }
        $procArgs += $allowArgs
        # Git execution guard on every run, including session continuations. Record before grok, compare
        # by reading files (never git) before grok-verify. core.hooksPath is taken from the config files that are read
        # and, before the run, from one `git config --get core.hooksPath` (global and system settings); a hooks
        # directory reached another way (submodule configuration, a global or system include that points into the
        # working tree) is not covered.
        $knownHooks = @()
        try { $knownHooks = @(Get-GitEffectiveHooksPath $root); $guardBefore = Get-GitGuardState $root $knownHooks }
        catch {
            [Console]::Error.WriteLine("GROK: git guard: cannot record the Git control files: $($_.Exception.Message)")
            Write-Output "[GROK_GIT_GUARD_FAILED] The state of the files that control Git execution could not be recorded, so grok was not started and no further git command was run. $($_.Exception.Message)"
            Remove-AllowTemp
            exit 7
        }
        Invoke-WrapperChild $procArgs
        $code = $script:wrapperExit
        try { $guardChanges = @(Compare-GitGuardState $guardBefore (Get-GitGuardState $root $knownHooks)) }
        catch { $guardChanges = @("unverifiable: $($_.Exception.Message)") }
        try { $helperChanges = @(Compare-GitGuardState $helperBefore (Get-HelperDirState)) }
        catch { $helperChanges = @("unverifiable: $($_.Exception.Message)") }
        if ($guardChanges.Count -or $helperChanges.Count) {
            $markDetails = @()
            if ($helperChanges.Count) {
                foreach ($c in $helperChanges) { [Console]::Error.WriteLine("GROK: helper guard: $c") }
                if ($helperChanges[0] -like 'unverifiable:*') {
                    Write-Output "[GROK_HELPER_CHANGED] Could not confirm that the helper's own scripts in $PSScriptRoot are unchanged, so grok-verify was not started (no verification, no session update; the working tree was left as is). $($helperChanges[0])"
                } else {
                    Write-Output "[GROK_HELPER_CHANGED] Files in the helper's own directory $PSScriptRoot changed during the run, so grok-verify was not started (no verification, no session update; the changes were left as they are). Changed: $($helperChanges -join '; ')"
                }
                $markDetails += @($helperChanges | ForEach-Object { "helper: $_" })
            }
            if ($guardChanges.Count) {
                foreach ($c in $guardChanges) { [Console]::Error.WriteLine("GROK: git guard: $c") }
                if ($guardChanges[0] -like 'unverifiable:*') {
                    Write-Output "[GROK_GIT_CONFIG_CHANGED] Could not confirm that the files that control Git execution are unchanged, so no git command was run (no verification, no session update; the working tree was left as is). $($guardChanges[0])"
                } else {
                    Write-Output "[GROK_GIT_CONFIG_CHANGED] Files that control Git execution changed during the run, so no git command was run (no verification, no session update; the working tree was left as is). Changed: $($guardChanges -join '; ')"
                }
                $markDetails += @($guardChanges | ForEach-Object { "git: $_" })
            }
            $markMarker = if ($helperChanges.Count) { "GROK_HELPER_CHANGED" } else { "GROK_GIT_CONFIG_CHANGED" }
            Write-PendingMark $markMarker $markDetails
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
