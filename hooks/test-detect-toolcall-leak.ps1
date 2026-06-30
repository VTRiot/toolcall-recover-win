# test-detect-toolcall-leak.ps1 — 回帰テスト（PowerShell 版）
# 単体テスト（lib 関数）+ end-to-end（hook を子プロセスで起動し stdin/stdout を検証）。
# 実行: powershell -NoProfile -ExecutionPolicy Bypass -File hooks\test-detect-toolcall-leak.ps1
# 実状態を汚さないよう、隔離した一時データルートを TOOLCALL_RECOVER_CONFIG で指定する。

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$hook = Join-Path $here 'detect-toolcall-leak.ps1'
. (Join-Path $here 'lib\common.ps1')
. (Join-Path $here 'lib\strip-fences.ps1')
. (Join-Path $here 'lib\signatures.ps1')

# --- 隔離環境 ---
$tmpRoot = Join-Path $env:TEMP ('tcr-test-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmpRoot -Force | Out-Null
$cfgPath = Join-Path $tmpRoot 'config.json'
$env:TOOLCALL_RECOVER_CONFIG = $cfgPath
$utf8 = New-Object System.Text.UTF8Encoding($false)

function Set-Config {
    param([int]$BlockLimit = 100, [string]$Sensitivity = 'sensitive', [string]$Lang = '')
    $h = [ordered]@{ blockLimit = $BlockLimit; sensitivity = $Sensitivity; debugFireLog = $false }
    if ($Lang -ne '') { $h['lang'] = $Lang }   # omit to exercise the missing-lang fallback
    [pscustomobject]$h |
        ConvertTo-Json -Compress | ForEach-Object { [System.IO.File]::WriteAllText($cfgPath, $_, $utf8) }
}

$pass = 0; $fail = 0
function Assert-Eq {
    param([string]$Name, $Got, $Expect)
    if ("$Got" -eq "$Expect") { Write-Host "PASS: $Name"; $script:pass++ }
    else { Write-Host "FAIL: $Name (expect=$Expect got=$Got)"; $script:fail++ }
}

# transcript を1行 JSONL で作り、hook を子プロセスで起動して block/none を返す
function Invoke-Hook {
    param([string]$Text, [string]$Sid = 'test-session')
    $tFile = Join-Path $tmpRoot ('t-' + [Guid]::NewGuid().ToString('N') + '.jsonl')
    $obj = [pscustomobject]@{ type = 'assistant'; message = [pscustomobject]@{ content = @([pscustomobject]@{ type = 'text'; text = $Text }) } }
    [System.IO.File]::WriteAllText($tFile, ($obj | ConvertTo-Json -Compress -Depth 10), $utf8)
    $hin = [pscustomobject]@{ transcript_path = $tFile; session_id = $Sid; hook_event_name = 'Stop' } | ConvertTo-Json -Compress
    $out = $hin | & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $hook 2>$null
    $joined = ($out -join "`n")
    if ($joined -match '"decision"' -and $joined -match 'block') { return 'block' }
    if ($joined -match 'additionalContext') { return 'notice' }
    return 'none'
}

# Like Invoke-Hook, but returns the cap-notice additionalContext string (for lang tests).
function Get-NoticeText {
    param([string]$Text, [string]$Sid = 'test-session')
    $tFile = Join-Path $tmpRoot ('t-' + [Guid]::NewGuid().ToString('N') + '.jsonl')
    $obj = [pscustomobject]@{ type = 'assistant'; message = [pscustomobject]@{ content = @([pscustomobject]@{ type = 'text'; text = $Text }) } }
    [System.IO.File]::WriteAllText($tFile, ($obj | ConvertTo-Json -Compress -Depth 10), $utf8)
    $hin = [pscustomobject]@{ transcript_path = $tFile; session_id = $Sid; hook_event_name = 'Stop' } | ConvertTo-Json -Compress
    $out = $hin | & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $hook 2>$null
    $joined = ($out -join "`n")
    try { return [string]($joined | ConvertFrom-Json).hookSpecificOutput.additionalContext } catch { return '' }
}

$bt = [char]96
$fence = "$bt$bt$bt"
$tilde = '~~~'
$tagOpen = '<invoke name="Bash">'
$tagParam = '<parameter name="command">ls</parameter>'
$wrapper = '<function_calls>'

Write-Host '=== 単体: Resolve-BlockLimit (uint16) ==='
Assert-Eq 'limit-default-100' ((Resolve-BlockLimit 100).Limit) 100
Assert-Eq 'limit-nonnum-100'  ((Resolve-BlockLimit 'abc').Limit) 100
Assert-Eq 'limit-neg-100'     ((Resolve-BlockLimit -5).Limit) 100
Assert-Eq 'limit-max-65534'   ((Resolve-BlockLimit 65534).Limit) 65534
Assert-Eq 'limit-inf-65535'   ((Resolve-BlockLimit 65535).Infinite) $true
Assert-Eq 'limit-inf-70000'   ((Resolve-BlockLimit 70000).Infinite) $true
Assert-Eq 'limit-finite-65534' ((Resolve-BlockLimit 65534).Infinite) $false
Assert-Eq 'limit-zero'        ((Resolve-BlockLimit 0).Limit) 0

Write-Host '=== 単体: Remove-CodeRegions ==='
Assert-Eq 'strip-fence'  (Remove-CodeRegions "a`n$fence`n$wrapper`n$fence`nb").Contains('function_calls') $false
Assert-Eq 'strip-tilde'  (Remove-CodeRegions "a`n$tilde`n$wrapper`n$tilde`nb").Contains('function_calls') $false
Assert-Eq 'strip-inline' (Remove-CodeRegions "x $bt$tagOpen$bt y").Contains('invoke') $false
Assert-Eq 'keep-plain'   (Remove-CodeRegions 'invoke という語の説明').Contains('invoke') $true

Write-Host '=== 単体: Test-ToolcallLeak (sensitive 既定) ==='
Assert-Eq 'u-leak'    (Test-ToolcallLeak "court $tagOpen`n$tagParam") $true
Assert-Eq 'u-clean'   (Test-ToolcallLeak 'ファイルを3つ更新。courtesy call の件は別途。') $false
Assert-Eq 'u-fenced'  (Test-ToolcallLeak "例:`n$fence`ncourt $tagOpen`n$fence`n以上") $false
Assert-Eq 'u-court'   (Test-ToolcallLeak "処理中。`ncourt`n次へ。") $true
Assert-Eq 'u-court-sent' (Test-ToolcallLeak 'The court ruled. Supreme Court decision was final.') $false
Assert-Eq 'u-wrapper' (Test-ToolcallLeak "結果。`n$wrapper`ndone") $true
Assert-Eq 'u-inline'  (Test-ToolcallLeak "タグ $bt$tagOpen$bt の説明") $false

Write-Host '=== 単体: 感度ノブ ==='
Assert-Eq 'cooc-single' (Test-ToolcallLeak "結果。`n$wrapper`ndone" 'cooccurrence') $false
Assert-Eq 'cooc-double' (Test-ToolcallLeak "court $tagOpen $tagParam" 'cooccurrence') $true
Assert-Eq 'tiered-wrap' (Test-ToolcallLeak "結果。`n$wrapper`ndone" 'tiered') $true
Assert-Eq 'tiered-bare-single' (Test-ToolcallLeak 'text <invoke text' 'tiered') $false

Write-Host '=== E2E: nam 6 パターン ==='
Set-Config -BlockLimit 100
Assert-Eq 'e2e-leak-tags'      (Invoke-Hook "作業を続けます。`ncourt $tagOpen`n$tagParam" 'e2e-1') 'block'
Assert-Eq 'e2e-clean'          (Invoke-Hook 'ファイルを3つ更新しました。テストも通っています。courtesy call の件は別途。' 'e2e-2') 'none'
Assert-Eq 'e2e-fenced'         (Invoke-Hook "例を示します:`n$fence`ncourt $tagOpen`n$tagParam`n$wrapper`n$fence`n以上が漏れの例です。" 'e2e-3') 'none'
Assert-Eq 'e2e-solo-court'     (Invoke-Hook "処理中です。`ncourt`n次に進みます。" 'e2e-4') 'block'
Assert-Eq 'e2e-court-sentence' (Invoke-Hook 'The court ruled in favor. Supreme Court decision was final.' 'e2e-5') 'none'
Assert-Eq 'e2e-solo-wrapper'   (Invoke-Hook "結果は以下です。`n$wrapper`ndone" 'e2e-6') 'block'

Write-Host '=== E2E: 除外強化 ==='
Assert-Eq 'e2e-inline'  (Invoke-Hook "タグ $bt$tagOpen$bt を説明します。" 'e2e-7') 'none'
Assert-Eq 'e2e-tilde'   (Invoke-Hook "例:`n$tilde`n$wrapper`n$tilde`n終わり" 'e2e-8') 'none'

Write-Host '=== E2E: block 上限（既定/打ち切り/∞） ==='
Set-Config -BlockLimit 3
$leakText = "court $tagOpen`n$tagParam"
Assert-Eq 'cap-1' (Invoke-Hook $leakText 'cap-sess') 'block'
Assert-Eq 'cap-2' (Invoke-Hook $leakText 'cap-sess') 'block'
Assert-Eq 'cap-3' (Invoke-Hook $leakText 'cap-sess') 'block'
Assert-Eq 'cap-4-release' (Invoke-Hook $leakText 'cap-sess') 'notice'
# cap-hit 記録が残っているか
$capFile = Join-Path $tmpRoot 'state\cap-hits\cap-sess.jsonl'
Assert-Eq 'cap-hit-recorded' (Test-Path -LiteralPath $capFile) $true

Set-Config -BlockLimit 65535   # ∞
Assert-Eq 'inf-1' (Invoke-Hook $leakText 'inf-sess') 'block'
Assert-Eq 'inf-2' (Invoke-Hook $leakText 'inf-sess') 'block'
Assert-Eq 'inf-3' (Invoke-Hook $leakText 'inf-sess') 'block'
Assert-Eq 'inf-4' (Invoke-Hook $leakText 'inf-sess') 'block'

Write-Host '=== E2E: race（別 session の並行更新で双方の count が保持） ==='
Set-Config -BlockLimit 100
$jobs = @()
foreach ($s in @('race-A', 'race-B', 'race-C')) {
    $jobs += Start-Job -ScriptBlock {
        param($hook, $tmpRoot, $cfg, $sid, $leak)
        $env:TOOLCALL_RECOVER_CONFIG = $cfg
        $utf8 = New-Object System.Text.UTF8Encoding($false)
        for ($i = 0; $i -lt 5; $i++) {
            $tFile = Join-Path $tmpRoot ('rt-' + $sid + '-' + $i + '.jsonl')
            $obj = [pscustomobject]@{ type = 'assistant'; message = [pscustomobject]@{ content = @([pscustomobject]@{ type = 'text'; text = $leak }) } }
            [System.IO.File]::WriteAllText($tFile, ($obj | ConvertTo-Json -Compress -Depth 10), $utf8)
            $hin = [pscustomobject]@{ transcript_path = $tFile; session_id = $sid; hook_event_name = 'Stop' } | ConvertTo-Json -Compress
            $hin | & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $hook 2>$null | Out-Null
        }
    } -ArgumentList $hook, $tmpRoot, $cfgPath, $s, $leakText
}
$jobs | Wait-Job | Out-Null
$jobs | Remove-Job
foreach ($s in @('race-A', 'race-B', 'race-C')) {
    $sf = Join-Path $tmpRoot ('state\sessions\' + $s + '.json')
    $cnt = 0
    if (Test-Path -LiteralPath $sf) { $cnt = (Get-Content -Raw $sf | ConvertFrom-Json).count }
    Assert-Eq "race-count-$s" $cnt 5
}

Write-Host '=== E2E: lang（cap-notice の言語切替・config lang と連動） ==='
# BlockLimit 0 -> the very first leak releases with a cap-notice (cur 0 >= limit 0).
$msgDir = Join-Path $here 'messages'
$enNotice = [System.IO.File]::ReadAllText((Join-Path $msgDir 'cap-notice.en.txt'), $utf8).Replace('{limit}', '0')

Set-Config -BlockLimit 0 -Lang 'en'
$enGot = Get-NoticeText $leakText 'lang-en'
Assert-Eq 'lang-en-exact' $enGot $enNotice

Set-Config -BlockLimit 0            # no lang -> fallback to en
$defGot = Get-NoticeText $leakText 'lang-def'
Assert-Eq 'lang-missing-fallback-en' $defGot $enNotice

Set-Config -BlockLimit 0 -Lang 'ja'
$jaGot = Get-NoticeText $leakText 'lang-ja'
Assert-Eq 'lang-ja-differs-from-en' ($jaGot -ne $enNotice) $true
Assert-Eq 'lang-ja-is-cap-notice'   ($jaGot.Contains('run-toolcall-handoff')) $true

# --- 後始末 ---
Remove-Item -LiteralPath $tmpRoot -Recurse -Force -ErrorAction SilentlyContinue
$env:TOOLCALL_RECOVER_CONFIG = $null

Write-Host '---'
Write-Host "pass=$pass fail=$fail"
if ($fail -eq 0) { exit 0 } else { exit 1 }
