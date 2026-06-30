# signatures.ps1 - leak signature detection (plan section 2-3, sensitivity knob).
# Input is raw text; Remove-CodeRegions is applied internally before matching.
# Default sensitivity = "sensitive" (user choice = nam parity; any single signature -> leak).
# ASCII-only by design.

# Return the list of matched signature type names (over the stripped text).
function Get-LeakSignatures {
    param([string]$Text)

    $stripped = Remove-CodeRegions $Text
    $found = New-Object System.Collections.Generic.List[string]
    if ([string]::IsNullOrEmpty($stripped)) { return $found }

    # high-confidence signatures (essentially never in legit prose; single-trigger even in tiered)
    if ([regex]::IsMatch($stripped, '<function_calls>'))    { $found.Add('wrapper') }
    if ([regex]::IsMatch($stripped, '<invoke\s+name='))     { $found.Add('invoke-attr') }
    if ([regex]::IsMatch($stripped, '<parameter\s+name='))  { $found.Add('parameter-attr') }
    if ([regex]::IsMatch($stripped, '(?m)^\s*court\s*$'))    { $found.Add('court-line') }
    if ([regex]::IsMatch($stripped, 'court\s*<'))            { $found.Add('court-tag') }
    # ordinary signatures (bare tag mentions; flagged when written outside fences = sensitive intent)
    if ([regex]::IsMatch($stripped, '<invoke'))             { $found.Add('invoke') }
    if ([regex]::IsMatch($stripped, '<parameter'))          { $found.Add('parameter') }
    if ([regex]::IsMatch($stripped, '</invoke>'))           { $found.Add('invoke-close') }
    if ([regex]::IsMatch($stripped, '</antml'))             { $found.Add('antml-close') }

    # Callers wrap with @(...) to take .Count. Do NOT use the comma operator here:
    # @() would treat the collection as a single element and .Count would always be 1.
    return $found
}

$script:HighConfidenceSignatures = @('wrapper', 'invoke-attr', 'parameter-attr', 'court-line', 'court-tag')

# Leak decision (bool). sensitivity: sensitive | tiered | cooccurrence
function Test-ToolcallLeak {
    param(
        [string]$Text,
        [string]$Sensitivity = 'sensitive'
    )
    $sigs = @(Get-LeakSignatures $Text)
    if ($sigs.Count -eq 0) { return $false }

    switch ($Sensitivity) {
        'cooccurrence' {
            return (@($sigs | Select-Object -Unique).Count -ge 2)
        }
        'tiered' {
            foreach ($s in $sigs) { if ($script:HighConfidenceSignatures -contains $s) { return $true } }
            return (@($sigs | Select-Object -Unique).Count -ge 2)
        }
        default {
            # sensitive (default): any single signature -> leak
            return $true
        }
    }
}
