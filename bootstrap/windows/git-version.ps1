Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Source after common.ps1. The manifest holds one MAJOR.MINOR[.PATCH] line.
function Confirm-GitVersion {
    param(
        [string]$Executable,
        [string]$ManifestPath = (Join-Path $PSScriptRoot '../manifests/git-min-version.txt')
    )

    $versionPattern = '(?<major>[0-9]{1,9})\.(?<minor>[0-9]{1,9})(?:\.(?<patch>[0-9]{1,9}))?'
    $releaseSuffix = '(?:[.+~-][0-9A-Za-z][0-9A-Za-z.+~-]*)?(?: \([^()\p{Cc}]+\))?'
    $manifestError = "Invalid Git minimum version manifest '$ManifestPath'. Restore its single MAJOR.MINOR[.PATCH] line (1 to 9 digits per component)."
    try {
        $minimum = [IO.File]::ReadAllText($ManifestPath) -creplace '\r?\n\z', ''
    } catch {
        throw $manifestError
    }
    $required = [regex]::Match($minimum, "\A${versionPattern}\z")
    if (-not $required.Success) { throw $manifestError }
    $requiredPatch = if ($required.Groups['patch'].Success) { [int]$required.Groups['patch'].Value } else { 0 }
    $requiredVersion = [version]::new([int]$required.Groups['major'].Value, [int]$required.Groups['minor'].Value, $requiredPatch)
    $requirement = "Git $minimum or newer is required for merge.conflictstyle = zdiff3. Install or upgrade Git and ensure it is on PATH."

    if (-not $Executable) {
        $git = Get-PathApplication -Name git -Optional
        if (-not $git) { throw "Git was not found on PATH. $requirement" }
        $Executable = $git.Source
    }
    try {
        $output = (Invoke-NativeCommand -Executable $Executable -Arguments @('--version')).Stdout.TrimEnd("`r`n")
    } catch {
        throw [InvalidOperationException]::new("Could not run 'git --version'. $requirement`n$($_.Exception.Message)", $_.Exception)
    }
    $observed = [regex]::Match($output, "\Agit version ${versionPattern}${releaseSuffix}\z")
    if (-not $observed.Success) { throw "Could not parse 'git --version' output '$output'. $requirement" }
    $observedPatch = if ($observed.Groups['patch'].Success) { [int]$observed.Groups['patch'].Value } else { 0 }
    $observedVersion = [version]::new([int]$observed.Groups['major'].Value, [int]$observed.Groups['minor'].Value, $observedPatch)
    if ($observedVersion -lt $requiredVersion) { throw "Found '$output'. $requirement" }
    $output
}
