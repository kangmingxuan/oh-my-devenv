Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Test-LocalOverlayAllowsSymlink {
    param([string]$Id, [string]$Sensitivity)

    $Sensitivity -ceq 'standard' -and $Id -cne 'bootstrap_env'
}

function Test-LocalOverlayPlaceholderLine {
    param([string]$Line)

    $Line -cnotmatch '^\s*[#;]' -and $Line -cmatch '<[a-z][a-z0-9-]{2,}>'
}

function Read-LocalOverlay {
    param([string]$Manifest)

    $ids = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $examples = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $locations = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $lineNumber = 0
    # Close the file before validation can throw.
    foreach ($line in [IO.File]::ReadAllLines($Manifest)) {
        $lineNumber++
        if ($line -match '^#|^\s*$') {
            continue
        }
        $fields = $line.Split([char]9)
        if ($fields.Count -ne 6) {
            throw "Expected six overlay fields on row ${lineNumber}: '$Manifest'."
        }
        $id, $example, $location, $match, $platform, $sensitivity = $fields
        $hasGlob = $location -match '[*?\[]'
        if ($id -cnotmatch '^[a-z][a-z0-9_]*$' -or $example -cnotmatch '\.example$' -or
            $location -cnotmatch '^\$(HOME|XDG_CONFIG_HOME)/' -or
            $match -cnotin @('exact', 'glob') -or ($match -ceq 'glob') -ne $hasGlob -or
            $platform -cnotin @('unix', 'windows', 'both') -or
            $sensitivity -cnotin @('standard', 'secret')) {
            throw "Invalid overlay on row ${lineNumber}: '$Manifest'."
        }
        if (-not ($ids.Add($id) -and $examples.Add($example) -and $locations.Add($location))) {
            throw "Duplicate overlay ID, example, or location on row ${lineNumber}: '$Manifest'."
        }
        @{
            Id = $id
            Example = $example
            Location = $location
            Match = $match
            Platform = $platform
            Sensitivity = $sensitivity
        }
    }
    if ($ids.Count -eq 0) {
        throw "Local overlay inventory is empty: '$Manifest'."
    }
}

function Expand-LocalOverlayLocation {
    param([string]$Location)

    $Location -creplace '^\$HOME/', '' -creplace '^\$XDG_CONFIG_HOME/', '.config/'
}

function Test-LocalOverlayParent {
    param([string]$Destination, [string]$RelativePath)

    $parent = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($Destination))
    $segments = $RelativePath -split '[\\/]'
    for ($i = 0; $i -lt $segments.Count; $i++) {
        $attributes = Get-FileAttribute -Path $parent
        if ($null -eq $attributes) { return $false }
        if (-not ($attributes -band [IO.FileAttributes]::Directory) -or
            (($attributes -band [IO.FileAttributes]::ReparsePoint) -and
                $null -ne [IO.Directory]::ResolveLinkTarget($parent, $false))) {
            throw "Expected a regular directory at '$parent'. Move it aside before retrying."
        }
        if ($i -eq $segments.Count - 1) { return $true }

        $segment = $segments[$i]
        if ($segment -match '^\s*$|:|[. ]$') { throw "Unsafe overlay path '$RelativePath'." }
        $parent = Join-Path $parent $segment
    }
}

function Test-LocalOverlay {
    param([string]$RelativePath, [hashtable[]]$Overlays)

    $relative = $RelativePath.Replace('\', '/')
    foreach ($overlay in $Overlays) {
        $location = Expand-LocalOverlayLocation -Location $overlay.Location
        if (($overlay.Match -eq 'exact' -and $relative -eq $location) -or
            ($overlay.Match -eq 'glob' -and $relative -like $location)) {
            return $true
        }
    }
    $false
}
