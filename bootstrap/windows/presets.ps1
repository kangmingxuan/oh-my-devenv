Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Source after stack-selection.ps1.
function Get-PresetAnswer {
    param([Parameter(Mandatory)][string]$Name)
    $path = Join-Path $PSScriptRoot '../manifests/presets.tsv'
    $content = [Text.Encoding]::Latin1.GetString([IO.File]::ReadAllBytes($path))
    if ($content.Contains("`0") -or $content.Contains("`r")) { throw "${path}: NUL or CR is not allowed." }
    $known = @(Get-KnownStack)
    $stackPath = Join-Path $PSScriptRoot '../manifests/stacks.txt'
    $stackRows = ([IO.File]::ReadAllText($stackPath) -creplace '\n\z', '').Split("`n")
    $prompts = @('Install desktop baseline') + @($stackRows | ForEach-Object { $_.Split("`t")[1] })
    $expected = @('preset', 'desktopBaseline') + $known
    $rows = @((($content -creplace '\n\z', '').Split("`n")) | Where-Object { -not $_.StartsWith('#') })
    if ($rows.Count -lt 2 -or ($rows[0] -cne ($expected -join "`t"))) { throw "${path}: missing presets or header does not match stack inventory." }
    $ids = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $ordered = [Collections.Generic.List[string]]::new()
    $selected = $null
    foreach ($row in $rows[1..($rows.Count - 1)]) {
        $fields = $row.Split("`t")
        if ($fields.Count -ne $expected.Count -or $fields[0] -cnotmatch '^[a-z][a-z0-9-]*$' -or -not $ids.Add($fields[0])) {
            throw "${path}: invalid or duplicate preset or wrong column count."
        }
        $ordered.Add($fields[0])
        foreach ($value in $fields[1..($fields.Count - 1)]) {
            if ($value -cnotin @('true', 'false')) { throw "${path}: invalid boolean in $($fields[0])." }
        }
        if ($fields[0] -ceq $Name) {
            $selected = for ($i = 0; $i -lt $prompts.Count; $i++) { "$($prompts[$i])=$($fields[$i + 1])" }
        }
    }
    if ($null -eq $selected) { throw "Unknown preset '$Name'. Valid presets: $($ordered -join ', ')" }
    $selected -join ','
}
