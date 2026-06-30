# common.ps1 - shared utilities (config resolution / uint16 limit / file lock / atomic write)
# Windows PowerShell 5.1 compatible. Property access goes through PSObject so it is
# safe under StrictMode. ASCII-only by design (see encoding note in detect script).

# StrictMode-safe property accessor: returns $null instead of throwing when absent.
function Get-Prop {
    param($Obj, [string]$Name)
    if ($null -eq $Obj) { return $null }
    $p = $Obj.PSObject.Properties[$Name]
    if ($p) { return $p.Value }
    return $null
}

# Replace characters not allowed in file names (session_id is used as a file name).
function ConvertTo-SafeName {
    param([string]$Name)
    if ([string]::IsNullOrEmpty($Name)) { return 'unknown' }
    return ($Name -replace '[^A-Za-z0-9._-]', '_')
}

# Config path resolution order (plan section 1):
# env override -> CLAUDE_PLUGIN_DATA -> ~\.claude\toolcall-recover
function Get-ConfigPath {
    if ($env:TOOLCALL_RECOVER_CONFIG) { return $env:TOOLCALL_RECOVER_CONFIG }
    if ($env:CLAUDE_PLUGIN_DATA) { return (Join-Path $env:CLAUDE_PLUGIN_DATA 'config.json') }
    $home0 = $env:USERPROFILE
    if (-not $home0) { $home0 = $HOME }
    return (Join-Path $home0 '.claude\toolcall-recover\config.json')
}

# Data root = directory of the resolved config file. State lives under it.
function Get-DataRoot {
    return (Split-Path -Parent (Get-ConfigPath))
}

function Get-StateDir {
    return (Join-Path (Get-DataRoot) 'state')
}

function Confirm-Dir {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) {
        New-Item -ItemType Directory -Path $Path -Force | Out-Null
    }
}

# Read config (read-only; worst case a stale value, never corruption).
# Missing/invalid falls back to internal defaults.
function Get-ToolcallConfig {
    $cfg = [pscustomobject]@{ BlockLimitRaw = 100; Sensitivity = 'sensitive'; DebugFireLog = $true; Lang = 'en' }
    try {
        $path = Get-ConfigPath
        if (Test-Path -LiteralPath $path) {
            $raw = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8)
            $o = $raw | ConvertFrom-Json
            $bl = Get-Prop $o 'blockLimit'
            if ($null -ne $bl) { $cfg.BlockLimitRaw = $bl }
            $sv = Get-Prop $o 'sensitivity'
            if ($sv) { $cfg.Sensitivity = [string]$sv }
            $df = Get-Prop $o 'debugFireLog'
            if ($null -ne $df) { $cfg.DebugFireLog = [bool]$df }
            $cfg.Lang = Resolve-Lang (Get-Prop $o 'lang')
        }
    } catch { }
    return $cfg
}

# Message language normalization. Accepts 'ja' or 'en'; anything else -> 'en' (default).
function Resolve-Lang {
    param($Raw)
    $s = ([string]$Raw).Trim().ToLowerInvariant()
    if ($s -eq 'ja') { return 'ja' }
    return 'en'
}

# uint16 semantics (plan section 3-1).
# Returns @{ Infinite=[bool]; Limit=[int] } (Limit is meaningless when Infinite).
function Resolve-BlockLimit {
    param($Raw)
    $n = 0
    # not parseable as an integer -> default 100
    if (-not [int]::TryParse([string]$Raw, [ref]$n)) { return @{ Infinite = $false; Limit = 100 } }
    if ($n -lt 0) { return @{ Infinite = $false; Limit = 100 } }      # negative -> default
    if ($n -ge 65535) { return @{ Infinite = $true; Limit = 65535 } } # infinity sentinel / round up
    return @{ Infinite = $false; Limit = $n }                         # 0..65534
}

# Run an action under an exclusive file lock (guards same-session parallel SubagentStop).
# Returns $null if the lock could not be acquired (caller should fail open).
# The action must return a value.
function Invoke-WithFileLock {
    param(
        [string]$LockPath,
        [scriptblock]$Action,
        [int]$Retries = 12,
        [int]$DelayMs = 25
    )
    Confirm-Dir (Split-Path -Parent $LockPath)
    for ($i = 0; $i -lt $Retries; $i++) {
        $fs = $null
        try {
            $fs = [System.IO.File]::Open($LockPath, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        } catch {
            Start-Sleep -Milliseconds $DelayMs
            continue
        }
        try {
            return (& $Action)
        } finally {
            $fs.Close(); $fs.Dispose()
        }
    }
    return $null
}

# Atomic write: write to temp then Move -Force (replace within the same volume),
# so other processes never observe a partially written file.
function Write-JsonAtomic {
    param([string]$Path, $Obj)
    Confirm-Dir (Split-Path -Parent $Path)
    $tmp = "$Path.tmp"
    $json = $Obj | ConvertTo-Json -Compress -Depth 10
    $enc = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($tmp, $json, $enc)
    Move-Item -LiteralPath $tmp -Destination $Path -Force
}
