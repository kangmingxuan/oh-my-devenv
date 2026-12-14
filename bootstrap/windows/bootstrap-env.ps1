Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'local-overlays.ps1')

function Read-BootstrapEnvironment {
    param([string]$Path, [string]$Manifest)

    $values = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
    try {
        $attributes = [IO.File]::GetAttributes($Path)
    } catch [IO.FileNotFoundException], [IO.DirectoryNotFoundException] {
        return ,$values
    } catch {
        throw "Cannot inspect bootstrap.env '$Path'. Check its permissions or move it aside before retrying."
    }
    if ($attributes -band ([IO.FileAttributes]::Directory -bor [IO.FileAttributes]::ReparsePoint -bor [IO.FileAttributes]::Device)) {
        throw "overlay bootstrap_env: expected a regular file at '$Path'. Move it aside before retrying."
    }

    try {
        $manifestText = [Text.Encoding]::UTF8.GetString([IO.File]::ReadAllBytes($Manifest))
    } catch {
        throw "Cannot read bootstrap environment manifest '$Manifest'. Restore it from the checkout before retrying."
    }
    $rules = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $lineNumber = 0
    foreach ($line in ($manifestText -split '\r?\n')) {
        $lineNumber++
        if ($line -cmatch '\A[ \t]*(#.*)?\z' -and -not $line.Contains([char]0)) { continue }
        if ($line -cnotmatch '\A([A-Z_][A-Z0-9_]*)\t(url|flag)\t(unix|windows|both)\z' -or
            -not $rules.TryAdd($Matches[1], @{ Kind = $Matches[2]; Platform = $Matches[3] })) {
            throw "Invalid or duplicate bootstrap environment rule in '$Manifest' on line ${lineNumber}. Restore the manifest from the checkout."
        }
    }
    if (-not $rules.Count) { throw "Empty bootstrap environment manifest '$Manifest'. Restore it from the checkout." }

    try {
        $content = [Text.Encoding]::UTF8.GetString([IO.File]::ReadAllBytes($Path))
    } catch {
        throw "Cannot read bootstrap.env '$Path'. Check its permissions or move it aside before retrying."
    }
    $hostLabel = '[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?'
    $url = '\Ahttps://{0}(\.{0})*(/([A-Za-z0-9._~+/-]|%[A-Fa-f0-9]{{2}})*)?\z' -f $hostLabel
    $lineNumber = 0
    foreach ($line in ($content -split '\r?\n')) {
        $lineNumber++
        $key = '<assignment>'
        if ($line -cmatch '\A(?:export[ \t]+)?([A-Z_][A-Z0-9_]*)=') { $key = $Matches[1] }
        if ($line -cmatch '\A[ \t]*(#.*)?\z' -and -not $line.Contains([char]0)) { continue }
        $problem = if ($line -cnotmatch '\A([A-Z_][A-Z0-9_]*)=(.*)\z' -or $line.Contains([char]0)) { 'expected literal KEY=VALUE' }
        elseif (-not $rules.ContainsKey($key)) { 'unknown key' }
        elseif ($rules[$key].Platform -cnotin 'windows', 'both') { 'key is unavailable on Windows' }
        elseif ($values.ContainsKey($key)) { 'duplicate key' }
        elseif ($rules[$key].Kind -ceq 'flag' -and $Matches[2] -cne '1') { 'expected flag value 1' }
        elseif ($rules[$key].Kind -ceq 'url' -and -not [regex]::IsMatch($Matches[2], $url)) { 'expected a literal HTTPS URL' }
        if ($problem) {
            throw "Invalid bootstrap.env '$Path' on line $lineNumber (${key}): $problem. Edit the line or move the file aside before retrying."
        }
        $values.Add($key, $Matches[2])
    }
    return ,$values
}

function Get-BootstrapEnvironment {
    param([string]$Destination = $HOME)

    $manifests = Join-Path $PSScriptRoot '../manifests'
    $overlay = Read-LocalOverlay -Manifest (Join-Path $manifests 'local-overlays.tsv') |
        Where-Object { $_.Id -ceq 'bootstrap_env' }
    if (-not $overlay -or $overlay.Match -cne 'exact' -or $overlay.Platform -cnotin 'windows', 'both') {
        throw 'The local overlay inventory must define bootstrap_env as an exact Windows overlay. Restore local-overlays.tsv from the checkout.'
    }
    $path = Join-Path $Destination (Expand-LocalOverlayLocation -Location $overlay.Location)
    Read-BootstrapEnvironment -Path $path -Manifest (Join-Path $manifests 'bootstrap-env.tsv')
}

function Invoke-WithBootstrapEnvironment {
    param([string]$Destination = $HOME, [Parameter(Mandatory)][scriptblock]$Action)

    $values = Get-BootstrapEnvironment -Destination $Destination
    $previous = @{}
    try {
        foreach ($key in $values.Keys) {
            $previous[$key] = [Environment]::GetEnvironmentVariable($key, 'Process')
            Set-Item -LiteralPath "Env:$key" -Value $values[$key]
        }
        & $Action
    } finally {
        foreach ($key in $previous.Keys) {
            Set-Item -LiteralPath "Env:$key" -Value $previous[$key]
        }
    }
}
