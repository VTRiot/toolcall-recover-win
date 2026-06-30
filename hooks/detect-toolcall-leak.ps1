# detect-toolcall-leak.ps1 - Stop / SubagentStop tripwire (PowerShell port)
#
# If the last assistant message leaks raw tool-call markup into prose, block and
# force regeneration. Keep blocking up to the uint16 block limit; on reaching the
# limit, release + record + notify (see plan section 3-3). On any internal hook
# error or undecidable state, exit 0 (fail open) so normal work is not stopped.
#
# Ported from nam-tech-studio/toolcall-recover (MIT, bash+jq).
#
# ENCODING NOTE: this file is intentionally ASCII-only. Windows PowerShell 5.1
# parses BOM-less files as the system ANSI codepage, which would corrupt non-ASCII
# string literals and can break parsing entirely (silent fail). User-facing
# Japanese text lives in hooks\messages\*.txt and is read with an explicit UTF-8
# decoder (BOM-independent). Do NOT add non-ASCII literals to this file.

Set-StrictMode -Version Latest

# Read a UTF-8 message file (BOM-independent); return $fallback on any error.
function Read-MessageFile {
    param([string]$Path, [string]$Fallback)
    try {
        if (Test-Path -LiteralPath $Path) {
            return [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
        }
    } catch { }
    return $Fallback
}

try {
    $ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
    . (Join-Path $ScriptDir 'lib\common.ps1')
    . (Join-Path $ScriptDir 'lib\transcript.ps1')
    . (Join-Path $ScriptDir 'lib\strip-fences.ps1')
    . (Join-Path $ScriptDir 'lib\signatures.ps1')
    . (Join-Path $ScriptDir 'lib\blockstate.ps1')

    $msgDir = Join-Path $ScriptDir 'messages'

    # --- read stdin (hook event JSON) ---
    $stdin = [Console]::In.ReadToEnd()

    $cfg = Get-ToolcallConfig

    # --- fire smoke log (plan section 6-2; disable with debugFireLog=false) ---
    if ($cfg.DebugFireLog) {
        try {
            $sd = Get-StateDir
            Confirm-Dir $sd
            $firedLog = Join-Path $sd 'hook-fired.log'

            # observability breadcrumb: record the RESOLVED paths so operators
            # never again look in the wrong directory (the r2 measurement-error
            # class). Written INSIDE the resolved state dir (not the fallback),
            # so its mere presence pinpoints where state actually goes.
            try {
                $rti = [pscustomobject]@{
                    updated         = ((Get-Date).ToString('o'))
                    script_dir      = $ScriptDir
                    plugin_root_env = [string]$env:CLAUDE_PLUGIN_ROOT
                    plugin_data_env = [string]$env:CLAUDE_PLUGIN_DATA
                    config_path     = (Get-ConfigPath)
                    state_dir       = $sd
                    hook_fired_log  = $firedLog
                }
                Write-JsonAtomic (Join-Path $sd 'runtime-info.json') $rti
            } catch { }

            $snippet = $stdin
            if ($snippet.Length -gt 4000) { $snippet = $snippet.Substring(0, 4000) }
            $entry = ((Get-Date).ToString('o')) + ' | ' + ($snippet -replace "`r?`n", ' ') + "`n"
            $bytes = [System.Text.Encoding]::UTF8.GetBytes($entry)
            $fsL = [System.IO.File]::Open($firedLog, [System.IO.FileMode]::Append, [System.IO.FileAccess]::Write, [System.IO.FileShare]::ReadWrite)
            try { $fsL.Write($bytes, 0, $bytes.Length) } finally { $fsL.Dispose() }
        } catch { }
    }

    if ([string]::IsNullOrWhiteSpace($stdin)) { exit 0 }

    $input0 = $null
    try { $input0 = $stdin | ConvertFrom-Json } catch { exit 0 }

    $sessionId     = [string](Get-Prop $input0 'session_id')
    $transcript    = [string](Get-Prop $input0 'transcript_path')
    $hookEventName = [string](Get-Prop $input0 'hook_event_name')
    if ([string]::IsNullOrEmpty($hookEventName)) { $hookEventName = 'Stop' }
    if ([string]::IsNullOrEmpty($sessionId)) { $sessionId = 'unknown' }

    # best-effort cleanup of stale per-session state
    Clear-StaleState -Days 7

    # --- extract last assistant text ---
    $text = Get-LastAssistantText $transcript
    if ([string]::IsNullOrEmpty($text)) { exit 0 }

    # --- leak detection ---
    $leak = Test-ToolcallLeak -Text $text -Sensitivity $cfg.Sensitivity

    if (-not $leak) {
        Reset-BlockCount $sessionId   # clean Stop -> reset consecutive-block count
        exit 0
    }

    # --- resolve uint16 block limit ---
    $lim = Resolve-BlockLimit $cfg.BlockLimitRaw

    # message language (config 'lang'; 'ja'|'en', default 'en')
    $lang = $cfg.Lang

    $reason = Read-MessageFile (Join-Path $msgDir "reason.$lang.txt") `
        'The final message leaked raw tool-call markup. Re-issue intended tool calls via the proper function-call channel and regenerate a clean final message with no markup in prose. Do not apologize; keep blocking until clean.'

    if ($lim.Infinite) {
        # infinite (nam original behavior): never give up, keep blocking
        Step-BlockCount $sessionId | Out-Null
        [pscustomobject]@{ decision = 'block'; reason = $reason } | ConvertTo-Json -Compress -Depth 5
        exit 0
    }

    # finite limit
    $cur = Get-BlockCount $sessionId
    if ($cur -ge $lim.Limit) {
        # === limit reached (plan section 3-3): release + record + notify ===
        $rec = [pscustomobject]@{
            time            = (Get-Date).ToString('o')
            session_id      = $sessionId
            hook_event_name = $hookEventName
            transcript_path = $transcript
            block_count     = $cur
            limit           = $lim.Limit
        }
        try { Add-CapHit $sessionId $rec } catch { }
        Reset-BlockCount $sessionId   # new leaks afterwards start a fresh count

        $noticeTmpl = Read-MessageFile (Join-Path $msgDir "cap-notice.$lang.txt") `
            'toolcall-recover: block limit ({limit}) reached. Giving up auto-recovery. Treat the session as polluted; generate a handoff set with run-toolcall-handoff and migrate to a new session. Including cc_session_id helps the new session resume.'
        $notice = $noticeTmpl.Replace('{limit}', [string]$lim.Limit)

        [pscustomobject]@{
            hookSpecificOutput = [pscustomobject]@{
                hookEventName     = $hookEventName
                additionalContext = $notice
            }
        } | ConvertTo-Json -Compress -Depth 5
        exit 0
    }

    # below limit -> increment and block
    $next = Step-BlockCount $sessionId
    if ($null -eq $next) {
        # lock contention: could not count -> fail open (do not block)
        exit 0
    }
    [pscustomobject]@{ decision = 'block'; reason = $reason } | ConvertTo-Json -Compress -Depth 5
    exit 0

} catch {
    # internal hook error -> fail open (never stop the user's work)
    exit 0
}
