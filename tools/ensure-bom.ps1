# ensure-bom.ps1 - dev maintenance helper.
#
# Windows PowerShell 5.1 parses BOM-less .ps1 as the system ANSI codepage, which
# corrupts non-ASCII string literals (silent fail). Runtime scripts (hooks\detect +
# hooks\lib) are intentionally ASCII-only and need no BOM. Only files that DO contain
# non-ASCII (e.g. the regression test with Japanese fixtures) require a UTF-8 BOM.
#
# This tool scans .ps1 under the repo and adds a BOM ONLY to files that contain
# non-ASCII bytes and lack one. ASCII files are left untouched.

$repo = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$bom = New-Object System.Text.UTF8Encoding($true)

Get-ChildItem -LiteralPath $repo -Recurse -Filter *.ps1 | ForEach-Object {
    $bytes = [System.IO.File]::ReadAllBytes($_.FullName)
    $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
    $hasNonAscii = $false
    foreach ($b in $bytes) { if ($b -gt 127) { $hasNonAscii = $true; break } }

    if ($hasNonAscii -and -not $hasBom) {
        $txt = [System.IO.File]::ReadAllText($_.FullName, [System.Text.Encoding]::UTF8)
        [System.IO.File]::WriteAllText($_.FullName, $txt, $bom)
        Write-Host ("BOM added (non-ASCII): " + $_.FullName)
    } elseif (-not $hasNonAscii -and $hasBom) {
        Write-Host ("note: ASCII file still has BOM (harmless): " + $_.FullName)
    } else {
        Write-Host ("ok: " + $_.FullName)
    }
}
