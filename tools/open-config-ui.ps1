# open-config-ui.ps1 - launch a transient localhost UI to edit config.json with one Apply click.
#
# Why a launcher: the File System Access API (showSaveFilePicker) does NOT work from a
# file:// page (not a secure context / opaque origin), so a bookmarked file:// page cannot
# write config.json in place. Serving the same page from http://127.0.0.1 makes it a secure
# context, so the page can POST the new config and this script writes it - one Apply click, done.
#
# Transport: a loopback TcpListener (NOT HttpListener) so it works for a normal user with no
# urlacl reservation and no admin. ASCII-only by design (Windows PowerShell 5.1 parses BOM-less
# files as the ANSI codepage; non-ASCII literals would break parsing). The served UI file
# (ui\block-limit.html) is a separate UTF-8 file and may contain non-ASCII freely.
#
# Routes:  GET /            -> serve ui\block-limit.html
#          GET /config      -> JSON { token, chosen, targets:[{path,exists,config}] }
#          POST /save       -> write config.json (atomic temp+Move); body { token, target, config }
#          POST /shutdown   -> stop the server
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools\open-config-ui.ps1 [-ConfigPath <path>] [-NoBrowser]

param(
    [string]$ConfigPath = '',
    [switch]$NoBrowser
)

$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $here '..\hooks\lib\common.ps1')

$htmlPath = Join-Path $here '..\ui\block-limit.html'
if (-not (Test-Path -LiteralPath $htmlPath)) { Write-Error "UI file not found: $htmlPath"; exit 1 }

$VALID_SENS = @('sensitive', 'tiered', 'cooccurrence')

function Get-HomeDir {
    if ($env:USERPROFILE) { return $env:USERPROFILE }
    return $HOME
}

function Get-FullPathSafe {
    param([string]$Path)
    try { return [System.IO.Path]::GetFullPath($Path) } catch { return $Path }
}

# Read a config.json into a normalized object; missing/invalid -> defaults.
function Read-ConfigFile {
    param([string]$Path)
    $o = [pscustomobject]@{ blockLimit = 100; sensitivity = 'sensitive'; debugFireLog = $true; lang = 'en' }
    try {
        if (Test-Path -LiteralPath $Path) {
            $raw = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
            $p = $raw | ConvertFrom-Json
            $bl = Get-Prop $p 'blockLimit'; if ($null -ne $bl) { $o.blockLimit = [int]$bl }
            $sv = Get-Prop $p 'sensitivity'; if ($sv) { $o.sensitivity = [string]$sv }
            $df = Get-Prop $p 'debugFireLog'; if ($null -ne $df) { $o.debugFireLog = [bool]$df }
            $o.lang = Resolve-Lang (Get-Prop $p 'lang')
        }
    } catch { }
    return $o
}

# Discover candidate config.json locations, most-authoritative first, de-duplicated.
function Get-Candidates {
    $list = New-Object System.Collections.ArrayList
    $seen = @{}
    $add = {
        param([string]$p)
        if ([string]::IsNullOrWhiteSpace($p)) { return }
        $full = Get-FullPathSafe $p
        $key = $full.ToLowerInvariant()
        if ($seen.ContainsKey($key)) { return }
        $seen[$key] = $true
        [void]$list.Add($full)
    }
    if ($ConfigPath) { & $add $ConfigPath }
    $home0 = Get-HomeDir
    # runtime-info.json config_path is the ground truth for an installed plugin
    $rtiGlobs = @(
        (Join-Path $home0 '.claude\plugins\data\*\state\runtime-info.json'),
        (Join-Path $home0 '.claude\toolcall-recover\state\runtime-info.json')
    )
    foreach ($g in $rtiGlobs) {
        try {
            Get-ChildItem -Path $g -ErrorAction SilentlyContinue | ForEach-Object {
                try {
                    $raw = [System.IO.File]::ReadAllText($_.FullName, [System.Text.Encoding]::UTF8)
                    $cp = Get-Prop ($raw | ConvertFrom-Json) 'config_path'
                    if ($cp) { & $add ([string]$cp) }
                } catch { }
            }
        } catch { }
    }
    if ($env:TOOLCALL_RECOVER_CONFIG) { & $add $env:TOOLCALL_RECOVER_CONFIG }
    if ($env:CLAUDE_PLUGIN_DATA) { & $add (Join-Path $env:CLAUDE_PLUGIN_DATA 'config.json') }
    # known install-method defaults
    & $add (Join-Path $home0 '.claude\plugins\data\toolcall-recover-win-toolcall-recover-win\config.json')
    & $add (Join-Path $home0 '.claude\plugins\data\toolcall-recover-win-inline\config.json')
    & $add (Join-Path $home0 '.claude\toolcall-recover\config.json')
    return $list
}

function Build-ConfigPayload {
    param([string]$Token)
    $cands = @(Get-Candidates)
    $targets = New-Object System.Collections.ArrayList
    $chosen = -1
    $explicit = if ($ConfigPath) { Get-FullPathSafe $ConfigPath } else { '' }
    for ($i = 0; $i -lt $cands.Count; $i++) {
        $p = $cands[$i]
        $exists = [bool](Test-Path -LiteralPath $p)
        [void]$targets.Add([pscustomobject]@{ path = $p; exists = $exists; config = (Read-ConfigFile $p) })
        if ($chosen -lt 0 -and $explicit -and ($p -ieq $explicit)) { $chosen = $i }
    }
    if ($chosen -lt 0) { for ($i = 0; $i -lt $targets.Count; $i++) { if ($targets[$i].exists) { $chosen = $i; break } } }
    if ($chosen -lt 0) { $chosen = 0 }
    return [pscustomobject]@{ token = $Token; chosen = $chosen; targets = $targets }
}

function Save-Config {
    param([string]$Body, [string]$Token)
    $p = $null
    try { $p = $Body | ConvertFrom-Json } catch { return @{ status = 400; obj = @{ ok = $false; msg = 'invalid JSON body' } } }
    if ((Get-Prop $p 'token') -ne $Token) { return @{ status = 403; obj = @{ ok = $false; msg = 'bad token' } } }
    $target = [string](Get-Prop $p 'target')
    if ([string]::IsNullOrWhiteSpace($target)) { return @{ status = 400; obj = @{ ok = $false; msg = 'no target' } } }
    $tfull = Get-FullPathSafe $target
    # only allow writing to a discovered candidate (defense against blind cross-origin POST)
    $allowed = $false
    foreach ($c in @(Get-Candidates)) { if ($c -ieq $tfull) { $allowed = $true; break } }
    if (-not $allowed) { return @{ status = 400; obj = @{ ok = $false; msg = "target not allowed: $tfull" } } }
    $cfgIn = Get-Prop $p 'config'
    $res = Resolve-BlockLimit (Get-Prop $cfgIn 'blockLimit')
    $bl = if ($res.Infinite) { 65535 } else { $res.Limit }
    $sv = [string](Get-Prop $cfgIn 'sensitivity'); if ($VALID_SENS -notcontains $sv) { $sv = 'sensitive' }
    $dfb = $true; $df = Get-Prop $cfgIn 'debugFireLog'; if ($null -ne $df) { $dfb = [bool]$df }
    $lang = Resolve-Lang (Get-Prop $cfgIn 'lang')
    $obj = [ordered]@{ blockLimit = $bl; sensitivity = $sv; debugFireLog = $dfb; lang = $lang }
    Confirm-Dir (Split-Path -Parent $tfull)
    # preserve the very first original once (atomic write below guards against corruption)
    if ((Test-Path -LiteralPath $tfull) -and -not (Test-Path -LiteralPath "$tfull.bak")) {
        try { Copy-Item -LiteralPath $tfull -Destination "$tfull.bak" } catch { }
    }
    $json = ($obj | ConvertTo-Json -Depth 5)
    $tmp = "$tfull.tmp"
    $enc = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($tmp, $json, $enc)
    Move-Item -LiteralPath $tmp -Destination $tfull -Force
    return @{ status = 200; obj = @{ ok = $true; msg = $tfull; written = $obj } }
}

function Send-Response {
    param($Stream, [int]$Status, [string]$ContentType, [byte[]]$BodyBytes)
    $statusText = 'OK'
    switch ($Status) { 400 { $statusText = 'Bad Request' } 403 { $statusText = 'Forbidden' } 404 { $statusText = 'Not Found' } }
    $len = 0; if ($BodyBytes) { $len = $BodyBytes.Length }
    $head = "HTTP/1.1 $Status $statusText`r`n" +
            "Content-Type: $ContentType`r`n" +
            "Content-Length: $len`r`n" +
            "Cache-Control: no-store`r`n" +
            "Connection: close`r`n`r`n"
    $hb = [System.Text.Encoding]::ASCII.GetBytes($head)
    $Stream.Write($hb, 0, $hb.Length)
    if ($len -gt 0) { $Stream.Write($BodyBytes, 0, $len) }
    $Stream.Flush()
}

# --- start loopback server ---
$token = [Guid]::NewGuid().ToString('N')
$listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
$listener.Start()
$port = ([System.Net.IPEndPoint]$listener.LocalEndpoint).Port
$url = "http://127.0.0.1:$port/"
Write-Host ("toolcall-recover config UI listening at " + $url)
Write-Host "Open it, adjust the values, click Apply. Press Ctrl+C (or Close in the page) to stop."
if (-not $NoBrowser) { try { Start-Process $url | Out-Null } catch { } }

$running = $true
try {
    while ($running) {
        $client = $listener.AcceptTcpClient()
        try {
            $ns = $client.GetStream()
            $ns.ReadTimeout = 10000
            $ms = New-Object System.IO.MemoryStream
            $buf = New-Object byte[] 8192
            $headerEnd = -1
            $contentLength = 0
            while ($true) {
                $n = 0
                try { $n = $ns.Read($buf, 0, $buf.Length) } catch { break }
                if ($n -le 0) { break }
                $ms.Write($buf, 0, $n)
                $bytes = $ms.ToArray()
                $txt = [System.Text.Encoding]::ASCII.GetString($bytes)
                if ($headerEnd -lt 0) {
                    $idx = $txt.IndexOf("`r`n`r`n")
                    if ($idx -ge 0) {
                        $headerEnd = $idx + 4
                        $m = [regex]::Match($txt, '(?im)^Content-Length:\s*(\d+)')
                        if ($m.Success) { $contentLength = [int]$m.Groups[1].Value }
                    }
                }
                if ($headerEnd -ge 0 -and ($ms.Length - $headerEnd) -ge $contentLength) { break }
            }
            $allBytes = $ms.ToArray()
            if ($headerEnd -lt 0) { $headerEnd = $allBytes.Length }
            $headerTxt = [System.Text.Encoding]::ASCII.GetString($allBytes, 0, $headerEnd)
            $firstLine = ($headerTxt -split "`r`n")[0]
            $parts = $firstLine -split ' '
            $method = ''; $rawPath = '/'
            if ($parts.Count -ge 2) { $method = $parts[0]; $rawPath = $parts[1] }
            $pathOnly = ($rawPath -split '\?')[0]
            $body = ''
            if ($contentLength -gt 0 -and ($allBytes.Length - $headerEnd) -ge $contentLength) {
                $bodyBytes = New-Object byte[] $contentLength
                [System.Array]::Copy($allBytes, $headerEnd, $bodyBytes, 0, $contentLength)
                $body = [System.Text.Encoding]::UTF8.GetString($bodyBytes)
            }

            if ($method -eq 'GET' -and ($pathOnly -eq '/' -or $pathOnly -eq '/block-limit.html' -or $pathOnly -eq '/index.html')) {
                $html = [System.IO.File]::ReadAllBytes($htmlPath)
                Send-Response $ns 200 'text/html; charset=utf-8' $html
            }
            elseif ($method -eq 'GET' -and $pathOnly -eq '/config') {
                $payload = Build-ConfigPayload $token
                $jb = [System.Text.Encoding]::UTF8.GetBytes(($payload | ConvertTo-Json -Depth 6))
                Send-Response $ns 200 'application/json; charset=utf-8' $jb
            }
            elseif ($method -eq 'POST' -and $pathOnly -eq '/save') {
                $r = Save-Config $body $token
                $jb = [System.Text.Encoding]::UTF8.GetBytes(($r.obj | ConvertTo-Json -Depth 6))
                Send-Response $ns $r.status 'application/json; charset=utf-8' $jb
                Write-Host ("save: status=" + $r.status + " " + ($r.obj.msg))
            }
            elseif ($pathOnly -eq '/shutdown') {
                $jb = [System.Text.Encoding]::UTF8.GetBytes('{"ok":true}')
                Send-Response $ns 200 'application/json; charset=utf-8' $jb
                $running = $false
            }
            else {
                $jb = [System.Text.Encoding]::UTF8.GetBytes('not found')
                Send-Response $ns 404 'text/plain; charset=utf-8' $jb
            }
        } catch {
        } finally {
            try { $client.Close() } catch { }
        }
    }
} finally {
    try { $listener.Stop() } catch { }
    Write-Host "config UI stopped."
}
