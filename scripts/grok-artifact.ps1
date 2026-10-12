param(
    [Parameter(Position=0, Mandatory=$true)][ValidateSet("import")][string]$Command,
    [Parameter(Mandatory=$true)][string]$Repo,
    [Parameter(Mandatory=$true)][string]$Source,
    [Parameter(Mandatory=$true)][string]$Destination,
    [Parameter(Mandatory=$true)][string]$SessionId,
    [switch]$Overwrite
)
$ErrorActionPreference = "Stop"
function Fail([string]$Message) { Write-Output "[GROK_ARTIFACT_ERROR] $Message"; exit 1 }

$MaxImageDimension = 8192
$MaxImagePixels = 64000000
$MaxVideoBytes = 512MB

Add-Type -Namespace GrokCliWin32 -Name ArtifactNativeMethods -MemberDefinition @'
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

function Get-Win32RealPath([string]$Path) {
    $INVALID_HANDLE = [IntPtr]::new(-1)
    $share = 0x00000001 -bor 0x00000002 -bor 0x00000004
    $handle = [GrokCliWin32.ArtifactNativeMethods]::CreateFileW(
        $Path, 0, $share, [IntPtr]::Zero, 3, 0x02000000, [IntPtr]::Zero)
    if ($handle -eq $INVALID_HANDLE) { Fail "Could not open path to resolve its real location: $Path" }
    try {
        $sb = New-Object Text.StringBuilder 32768
        $len = [GrokCliWin32.ArtifactNativeMethods]::GetFinalPathNameByHandleW($handle, $sb, $sb.Capacity, 0)
        if ($len -eq 0 -or $len -ge $sb.Capacity) { Fail "Could not resolve the real path of: $Path" }
        $resolved = $sb.ToString(0, [int]$len)
    } finally {
        [void][GrokCliWin32.ArtifactNativeMethods]::CloseHandle($handle)
    }
    if ($resolved.StartsWith('\\?\UNC\')) { return '\\' + $resolved.Substring(8) }
    if ($resolved.StartsWith('\\?\')) { return $resolved.Substring(4) }
    return $resolved
}

function Test-IsLink([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return $false }
    $item = Get-Item -LiteralPath $Path -Force
    return (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)
}

function Test-AnyComponentIsLink([string]$Path) {
    $current = $Path
    while ($true) {
        if (Test-IsLink $current) { return $true }
        $parent = Split-Path -Parent $current
        if (-not $parent -or $parent -eq $current) { break }
        $current = $parent
    }
    return $false
}

function Protected([string]$RelPath) {
    $p = $RelPath.Replace("\","/"); $name = [IO.Path]::GetFileName($p)
    return ($p -ieq ".git" -or $p -ilike ".git/*" -or $name -ieq ".env" -or
        $name -ilike ".env.*" -or $name -imatch '\.(pem|key|p12|pfx)$')
}

function Get-Be32([byte[]]$Bytes,[int]$Offset) {
    return (([uint32]$Bytes[$Offset] -shl 24) -bor ([uint32]$Bytes[$Offset+1] -shl 16) -bor
        ([uint32]$Bytes[$Offset+2] -shl 8) -bor [uint32]$Bytes[$Offset+3])
}

try {
    if ($Source -match "[\r\n]" -or $Destination -match "[\r\n]") { Fail "path contains a line break" }
    if (($Destination -replace '^[A-Za-z]:', '') -match ':') { Fail "Destination name must not contain ':' : $Destination" }
    if ($SessionId -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') {
        Fail "Invalid session id: $SessionId"
    }
    if (-not (Test-Path -LiteralPath $Repo -PathType Container)) { Fail "Repository not found: $Repo" }
    $requestedRoot = (Resolve-Path -LiteralPath $Repo).Path
    $top = & git -C $requestedRoot -c core.excludesFile= rev-parse --show-toplevel
    if ($LASTEXITCODE -ne 0 -or -not $top) { Fail "Not a Git repository: $requestedRoot" }
    $root = Get-Win32RealPath ((Resolve-Path -LiteralPath ($top | Select-Object -First 1)).Path)

    $sessionsRoot = if ($env:GROK_SESSIONS_DIR) { $env:GROK_SESSIONS_DIR } else { Join-Path $env:USERPROFILE ".grok\sessions" }
    if (-not (Test-Path -LiteralPath $sessionsRoot -PathType Container)) { Fail "Sessions directory not found: $sessionsRoot" }
    $sessionsRoot = Get-Win32RealPath $sessionsRoot

    if (-not (Test-Path -LiteralPath $Source)) { Fail "Source not found: $Source" }
    if (Test-AnyComponentIsLink $Source) { Fail "Source path must not contain a link" }
    $sourceItem = Get-Item -LiteralPath $Source -Force
    if ($sourceItem.PSIsContainer) { Fail "Source is not a regular file: $Source" }
    $sourceReal = Get-Win32RealPath $Source
    $sessionsPrefix = $sessionsRoot.TrimEnd("\","/") + [IO.Path]::DirectorySeparatorChar
    if (-not $sourceReal.StartsWith($sessionsPrefix, [StringComparison]::OrdinalIgnoreCase)) {
        Fail "Source is not inside the Grok sessions directory"
    }
    $parts = $sourceReal.Substring($sessionsPrefix.Length).Split([IO.Path]::DirectorySeparatorChar)
    if ($parts.Count -ne 4 -or $parts[1] -ne $SessionId -or ($parts[2] -ne "images" -and $parts[2] -ne "videos")) {
        Fail "Source is not images or videos directly under session $SessionId"
    }
    $sourceBytes = [IO.File]::ReadAllBytes($sourceReal)
    if ($sourceBytes.Length -eq 0) { Fail "Source file is empty: $Source" }

    $type = $null; $width = 0; $height = 0
    $pngSig = [byte[]](0x89,0x50,0x4E,0x47,0x0D,0x0A,0x1A,0x0A)
    $isPng = ($sourceBytes.Length -ge 8) -and (-not (Compare-Object $sourceBytes[0..7] $pngSig))
    $isJpeg = ($sourceBytes.Length -ge 3) -and $sourceBytes[0] -eq 0xFF -and $sourceBytes[1] -eq 0xD8 -and $sourceBytes[2] -eq 0xFF
    $isMp4 = ($sourceBytes.Length -ge 12) -and ([Text.Encoding]::ASCII.GetString($sourceBytes[4..7]) -eq "ftyp")
    if ($parts[2] -eq "images" -and $isPng) {
        $type = "png"
        if ($sourceBytes.Length -lt 33) { Fail "could not read image dimensions" }
        $ihdrLen = Get-Be32 $sourceBytes 8
        $ihdrTag = [Text.Encoding]::ASCII.GetString($sourceBytes[12..15])
        if ($ihdrTag -ne "IHDR" -or $ihdrLen -ne 13) { Fail "could not read image dimensions" }
        $width = [int](Get-Be32 $sourceBytes 16)
        $height = [int](Get-Be32 $sourceBytes 20)
    } elseif ($parts[2] -eq "images" -and $isJpeg) {
        $type = "jpeg"
        $pos = 2
        $found = $false
        while ($pos + 2 -le $sourceBytes.Length) {
            if ($sourceBytes[$pos] -ne 0xFF) { $pos++; continue }
            $marker = $sourceBytes[$pos+1]
            if ($marker -eq 0xFF) { $pos++; continue }
            if (($marker -ge 0xD0 -and $marker -le 0xD7) -or $marker -eq 0x01 -or $marker -eq 0xD8) { $pos += 2; continue }
            if ($marker -eq 0xD9 -or $marker -eq 0xDA) { break }
            if ($pos + 4 -gt $sourceBytes.Length) { Fail "could not read image dimensions" }
            $segLen = ([int]$sourceBytes[$pos+2] -shl 8) -bor [int]$sourceBytes[$pos+3]
            if ($segLen -lt 2 -or ($pos + 2 + $segLen) -gt $sourceBytes.Length) { Fail "could not read image dimensions" }
            $isSof = ($marker -ge 0xC0 -and $marker -le 0xCF) -and $marker -ne 0xC4 -and $marker -ne 0xC8 -and $marker -ne 0xCC
            if ($isSof) {
                if ($segLen -lt 8) { Fail "could not read image dimensions" }
                $nf = [int]$sourceBytes[$pos+9]
                if ($segLen -ne (8 + 3 * $nf)) { Fail "could not read image dimensions" }
                $height = ([int]$sourceBytes[$pos+5] -shl 8) -bor [int]$sourceBytes[$pos+6]
                $width = ([int]$sourceBytes[$pos+7] -shl 8) -bor [int]$sourceBytes[$pos+8]
                $found = $true
                break
            }
            $pos += 2 + $segLen
        }
        if (-not $found) { Fail "could not read image dimensions" }
    } elseif ($parts[2] -eq "videos" -and $isMp4) {
        $type = "mp4"
        if ($sourceBytes.Length -gt $MaxVideoBytes) { Fail "video is larger than the import guard" }
    } else {
        Fail "unsupported or unrecognized media content"
    }
    if ($type -ne "mp4") {
        if ($width -le 0 -or $height -le 0) { Fail "could not read image dimensions" }
        if ($width -gt $MaxImageDimension -or $height -gt $MaxImageDimension -or ([int64]$width * [int64]$height) -gt $MaxImagePixels) {
            Fail "image dimensions out of range: ${width}x${height}"
        }
    }

    $destFull = if ([IO.Path]::IsPathRooted($Destination)) { [IO.Path]::GetFullPath($Destination) } else { [IO.Path]::GetFullPath((Join-Path $root $Destination)) }
    $destParent = Split-Path -Parent $destFull
    if (-not $destParent -or -not (Test-Path -LiteralPath $destParent -PathType Container)) { Fail "Destination parent directory does not exist: $destParent" }
    if (Test-AnyComponentIsLink $destParent) { Fail "Destination parent must not contain a link" }
    $destParentReal = Get-Win32RealPath $destParent
    $destName = Split-Path -Leaf $destFull
    if (($destName -split '\.',2)[0] -match '^(?i)(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])$' -or $destName -match '[. ]$') {
        Fail "Destination name is a reserved device name or ends with a dot/space: $destName"
    }
    $destResolved = Join-Path $destParentReal $destName
    $rootPrefix = $root.TrimEnd("\","/") + [IO.Path]::DirectorySeparatorChar
    if (-not $destResolved.StartsWith($rootPrefix, [StringComparison]::OrdinalIgnoreCase)) {
        Fail "Destination must be inside the repository: $Destination"
    }
    $destRel = $destResolved.Substring($rootPrefix.Length).Replace("\","/")
    if (Protected $destRel) { Fail "Destination is a protected path: $destRel" }
    $ext = [IO.Path]::GetExtension($destName).ToLowerInvariant()
    $extOk = switch ($type) {
        "png" { $ext -eq ".png" }
        "jpeg" { $ext -eq ".jpg" -or $ext -eq ".jpeg" }
        "mp4" { $ext -eq ".mp4" }
    }
    if (-not $extOk) { Fail "destination extension does not match media type $type" }
    if (Test-IsLink $destResolved) { Fail "Destination must not be a link" }
    if ((Test-Path -LiteralPath $destResolved) -and -not $Overwrite) { Fail "Destination already exists: $destRel" }

    $sourceHasher = [Security.Cryptography.SHA256]::Create()
    try { $sourceHash = ([BitConverter]::ToString($sourceHasher.ComputeHash($sourceBytes))).Replace("-","").ToLowerInvariant() }
    finally { $sourceHasher.Dispose() }
    $tempPath = Join-Path $destParentReal (".grok-artifact-" + [guid]::NewGuid().ToString("N") + ".tmp")
    try {
        [IO.File]::WriteAllBytes($tempPath, $sourceBytes)
        $destHash = (Get-FileHash -LiteralPath $tempPath -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($sourceHash -ne $destHash) {
            Remove-Item -LiteralPath $tempPath -Force -ErrorAction SilentlyContinue
            Fail "Copied file hash does not match source"
        }
        if (Test-IsLink $destResolved) {
            Remove-Item -LiteralPath $tempPath -Force -ErrorAction SilentlyContinue
            Fail "Destination must not be a link"
        }
        Move-Item -LiteralPath $tempPath -Destination $destResolved -Force:$Overwrite
    } catch {
        Remove-Item -LiteralPath $tempPath -Force -ErrorAction SilentlyContinue
        throw
    }
    Write-Output "[GROK_ARTIFACT_OK] type=$type width=$width height=$height bytes=$($sourceBytes.Length) sha256=$sourceHash source=$sourceReal destination=$destRel"
    exit 0
} catch { Fail $_.Exception.Message }
