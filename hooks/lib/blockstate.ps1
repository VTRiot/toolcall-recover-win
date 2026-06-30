# blockstate.ps1 - consecutive block-count state (plan sections 3-2 / 3-4 race safety).
# State is per-session (one file per session) so cross-session contention is structurally
# impossible. Same-session parallel SubagentStop contention is handled by an exclusive
# lock + bounded retry + fail-open. ASCII-only by design.

function Get-SessionDir {
    return (Join-Path (Get-StateDir) 'sessions')
}
function Get-CapHitDir {
    return (Join-Path (Get-StateDir) 'cap-hits')
}

function Get-SessionFile {
    param([string]$SessionId)
    return (Join-Path (Get-SessionDir) ((ConvertTo-SafeName $SessionId) + '.json'))
}

function Get-BlockCount {
    param([string]$SessionId)
    $f = Get-SessionFile $SessionId
    if (-not (Test-Path -LiteralPath $f)) { return 0 }
    try {
        $raw = [System.IO.File]::ReadAllText($f, [System.Text.Encoding]::UTF8)
        $o = $raw | ConvertFrom-Json
        $c = Get-Prop $o 'count'
        if ($null -eq $c) { return 0 }
        return [int]$c
    } catch { return 0 }
}

# On leak: increment count and return the new value. Returns $null if the lock could
# not be acquired (caller fails open). Closure captures $f / $SessionId for the action.
function Step-BlockCount {
    param([string]$SessionId)
    $f = Get-SessionFile $SessionId
    $lock = "$f.lock"
    $result = Invoke-WithFileLock -LockPath $lock -Action {
        $cur = Get-BlockCount $SessionId
        $next = $cur + 1
        Write-JsonAtomic -Path $f -Obj ([pscustomobject]@{ count = $next; updated = (Get-Date).ToString('o') })
        return $next
    }.GetNewClosure()
    return $result
}

# On clean Stop: reset count to 0. Failure is ignored (a later leak re-counts).
function Reset-BlockCount {
    param([string]$SessionId)
    $f = Get-SessionFile $SessionId
    $lock = "$f.lock"
    Invoke-WithFileLock -LockPath $lock -Action {
        Write-JsonAtomic -Path $f -Obj ([pscustomobject]@{ count = 0; updated = (Get-Date).ToString('o') })
        return 0
    }.GetNewClosure() | Out-Null
}

# Append a cap-hit record to a per-session jsonl (FileShare.Read so aggregators can read).
function Add-CapHit {
    param([string]$SessionId, $Record)
    $dir = Get-CapHitDir
    Confirm-Dir $dir
    $f = Join-Path $dir ((ConvertTo-SafeName $SessionId) + '.jsonl')
    $line = (($Record | ConvertTo-Json -Compress -Depth 10)) + "`n"
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($line)
    $fs = [System.IO.File]::Open($f, [System.IO.FileMode]::Append, [System.IO.FileAccess]::Write, [System.IO.FileShare]::Read)
    try { $fs.Write($bytes, 0, $bytes.Length) } finally { $fs.Dispose() }
}

# Clean up stale per-session/cap-hit files (>Days old, by mtime). Active files untouched.
function Clear-StaleState {
    param([int]$Days = 7)
    try {
        $cut = (Get-Date).AddDays(-$Days)
        foreach ($d in @((Get-SessionDir), (Get-CapHitDir))) {
            if (-not (Test-Path -LiteralPath $d)) { continue }
            Get-ChildItem -LiteralPath $d -File -ErrorAction SilentlyContinue |
                Where-Object { $_.LastWriteTime -lt $cut } |
                Remove-Item -Force -ErrorAction SilentlyContinue
        }
    } catch { }
}
