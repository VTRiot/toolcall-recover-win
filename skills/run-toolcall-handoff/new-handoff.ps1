# new-handoff.ps1 - generate a handoff-set skeleton with originating-CC identifiers.
#
# Identifiers are taken deterministically from the cap-hit record the detect hook
# wrote (state\cap-hits\<session>.jsonl) plus the environment - never guessed.
# Narrative sections are left as placeholders for CC to fill from CLEAN context.
# ASCII-only by design; the Japanese template lives in handoff-template.md (UTF-8).
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File new-handoff.ps1 `
#       [-ProjectRoot <path>] [-OutDir <path>] [-SessionId <id>] [-Label <text>]
#
# Defaults: ProjectRoot = current directory; OutDir = <ProjectRoot>\handoff;
#           SessionId = latest cap-hit on record.

param(
    [string]$ProjectRoot = (Get-Location).Path,
    [string]$OutDir = '',
    [string]$SessionId = '',
    [string]$Label = 'CC working on toolcall-recover (set -Label to override)'
)

$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path

# locate plugin config/state via the same resolution the hook uses
. (Join-Path $here '..\..\hooks\lib\common.ps1')

$stateCapDir = Join-Path (Get-StateDir) 'cap-hits'

# pick the most recent cap-hit record (across all sessions) unless SessionId given
$latest = $null
if (Test-Path -LiteralPath $stateCapDir) {
    $files = Get-ChildItem -LiteralPath $stateCapDir -Filter *.jsonl -ErrorAction SilentlyContinue
    foreach ($file in $files) {
        foreach ($line in [System.IO.File]::ReadAllLines($file.FullName, [System.Text.Encoding]::UTF8)) {
            if ([string]::IsNullOrWhiteSpace($line)) { continue }
            $rec = $null
            try { $rec = $line | ConvertFrom-Json } catch { continue }
            if ($SessionId -and (Get-Prop $rec 'session_id') -ne $SessionId) { continue }
            if ($null -eq $latest) { $latest = $rec; continue }
            if ((Get-Prop $rec 'time') -gt (Get-Prop $latest 'time')) { $latest = $rec }
        }
    }
}

$ccSession    = if ($latest) { [string](Get-Prop $latest 'session_id') } elseif ($SessionId) { $SessionId } else { 'unknown' }
$ccTranscript = if ($latest) { [string](Get-Prop $latest 'transcript_path') } else { '(not recorded)' }
$trigger      = if ($latest) { ('block limit reached (' + (Get-Prop $latest 'block_count') + ' / limit=' + (Get-Prop $latest 'limit') + ')') } else { 'manual' }

$now   = Get-Date
$ts    = $now.ToString('yyyyMMdd-HHmmss')
$sid8  = (ConvertTo-SafeName $ccSession)
if ($sid8.Length -gt 8) { $sid8 = $sid8.Substring(0, 8) }
$handoffId = "$ts-$sid8"

$template = [System.IO.File]::ReadAllText((Join-Path $here 'handoff-template.md'), [System.Text.Encoding]::UTF8)
$out = $template
$out = $out.Replace('{{HANDOFF_ID}}',        $handoffId)
$out = $out.Replace('{{TIMESTAMP}}',         $now.ToString('o'))
$out = $out.Replace('{{TRIGGER}}',           $trigger)
$out = $out.Replace('{{POLLUTED}}',          'true')
$out = $out.Replace('{{CC_SESSION_ID}}',     $ccSession)
$out = $out.Replace('{{CC_PROJECT_ROOT}}',   $ProjectRoot)
$out = $out.Replace('{{CC_TRANSCRIPT_PATH}}',$ccTranscript)
$out = $out.Replace('{{CC_HOST}}',           $env:COMPUTERNAME)
$out = $out.Replace('{{CC_OS_USER}}',        $env:USERNAME)
$out = $out.Replace('{{CC_LABEL}}',          $Label)

if ([string]::IsNullOrWhiteSpace($OutDir)) { $OutDir = Join-Path $ProjectRoot 'handoff' }
Confirm-Dir $OutDir
$outPath = Join-Path $OutDir "handoff-$handoffId.md"
$enc = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText($outPath, $out, $enc)

Write-Host "HANDOFF_SKELETON: $outPath"
Write-Host "cc_session_id=$ccSession  cc_host=$($env:COMPUTERNAME)  cc_os_user=$($env:USERNAME)"
Write-Host "NEXT: fill the prose placeholders (purpose/status/done/next/constraints) from CLEAN memory; do not quote polluted output."
