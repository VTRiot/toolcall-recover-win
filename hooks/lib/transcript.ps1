# transcript.ps1 - extract the text of the last assistant message from a JSONL transcript.
# Equivalent of jq: map(select(.type=="assistant")) | last | .message.content | join text.
# Broken (polluted) lines are skipped via per-line try/catch. ASCII-only by design.

function Get-LastAssistantText {
    param([string]$TranscriptPath)

    if ([string]::IsNullOrEmpty($TranscriptPath)) { return '' }
    if (-not (Test-Path -LiteralPath $TranscriptPath)) { return '' }

    $lines = $null
    try {
        $lines = [System.IO.File]::ReadAllLines($TranscriptPath, [System.Text.Encoding]::UTF8)
    } catch {
        return ''
    }

    $lastAssistant = $null
    foreach ($line in $lines) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        $obj = $null
        try { $obj = $line | ConvertFrom-Json } catch { continue }   # skip broken lines
        if ((Get-Prop $obj 'type') -eq 'assistant') { $lastAssistant = $obj }
    }
    if ($null -eq $lastAssistant) { return '' }

    $message = Get-Prop $lastAssistant 'message'
    $content = Get-Prop $message 'content'
    if ($null -eq $content) { return '' }

    $texts = New-Object System.Collections.Generic.List[string]
    foreach ($block in @($content)) {
        if ((Get-Prop $block 'type') -eq 'text') {
            $t = Get-Prop $block 'text'
            if ($null -ne $t) { $texts.Add([string]$t) }
        }
    }
    return ($texts -join "`n")
}
