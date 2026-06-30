# strip-fences.ps1 - the main false-positive reducer (plan section 2-2).
# Removes code fences (```/~~~ with language info and leading indent allowed) and
# inline code spans (`...`), leaving only prose. Keep tag examples inside fences or
# backticks and they will not be flagged. ASCII-only by design.

function Remove-CodeRegions {
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return '' }

    # normalize newlines
    $norm = $Text -replace "`r`n", "`n" -replace "`r", "`n"
    $lines = $norm -split "`n", -1

    $bt = [char]96   # backtick
    $out = New-Object System.Collections.Generic.List[string]

    $inFence = $false
    $fenceChar = ''
    $fenceLen = 0

    foreach ($line in $lines) {
        if (-not $inFence) {
            # fence open? leading space + (3+ backticks or 3+ tildes) + optional info string
            $m = [regex]::Match($line, "^\s*($bt{3,}|~{3,})")
            if ($m.Success) {
                $marker = $m.Groups[1].Value
                $inFence = $true
                $fenceChar = $marker.Substring(0, 1)
                $fenceLen = $marker.Length
                continue   # drop the opening fence line
            }
            $out.Add($line)
        } else {
            # fence close? leading space + same marker char at least as long, then only spaces
            if ($fenceChar -eq $bt) { $closePat = "^\s*$bt{$fenceLen,}\s*$" } else { $closePat = "^\s*~{$fenceLen,}\s*$" }
            if ([regex]::IsMatch($line, $closePat)) {
                $inFence = $false
                $fenceChar = ''; $fenceLen = 0
                continue   # drop the closing fence line too
            }
            continue   # drop lines inside the fence
        }
    }
    # an unclosed fence drops everything to EOF (treated as code) - matches sed range behavior

    $result = ($out -join "`n")

    # inline code removal: backtick-delimited spans that do not cross a newline.
    $result = [regex]::Replace($result, "$bt$bt[^$bt]*$bt$bt", ' ')   # ``...``
    $result = [regex]::Replace($result, "$bt[^$bt`n]*$bt", ' ')       # `...`

    return $result
}
