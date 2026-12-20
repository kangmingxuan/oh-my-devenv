Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'backup.ps1')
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
        if ($line -cnotmatch '\A([A-Z_][A-Z0-9_]*)\t(url|goproxy|flag)\t(unix|windows|both)\z' -or
            -not $rules.TryAdd($Matches[1], @{ Kind = $Matches[2]; Platform = $Matches[3] })) {
            throw "Invalid or duplicate bootstrap environment rule in '$Manifest' on line ${lineNumber}. Restore the manifest from the checkout."
        }
    }
    if (-not $rules.Count) { throw "Empty bootstrap environment manifest '$Manifest'. Restore it from the checkout." }

    try {
        $content = [Text.UTF8Encoding]::new($false, $true).GetString([IO.File]::ReadAllBytes($Path))
    } catch [Text.DecoderFallbackException] {
        throw "Invalid UTF-8 in bootstrap.env '$Path'. Save it as UTF-8 or move it aside before retrying."
    } catch {
        throw "Cannot read bootstrap.env '$Path'. Check its permissions or move it aside before retrying."
    }
    if ($content.StartsWith([char]0xFEFF)) { $content = $content.Substring(1) }
    $hostLabel = '[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?'
    $port = '0*([1-9][0-9]{0,3}|[1-5][0-9]{4}|6[0-4][0-9]{3}|65[0-4][0-9]{2}|655[0-2][0-9]|6553[0-5])'
    $url = 'https://{0}(\.{0})*(:{1})?(/([A-Za-z0-9._~+/-]|%[A-Fa-f0-9]{{2}})*)?' -f $hostLabel, $port
    $proxyItem = "(direct|off|$url)"
    $urlPattern = "\A$url\z"
    $goProxyPattern = "\A$proxyItem([,|]$proxyItem)*\z"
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
        elseif ($rules[$key].Kind -ceq 'url' -and -not [regex]::IsMatch($Matches[2], $urlPattern)) { 'expected a literal HTTPS URL' }
        elseif ($rules[$key].Kind -ceq 'goproxy' -and -not [regex]::IsMatch($Matches[2], $goProxyPattern)) { 'expected a Go proxy list of HTTPS URLs, direct, or off' }
        if ($problem) {
            throw "Invalid bootstrap.env '$Path' on line $lineNumber (${key}): $problem. Edit the line or move the file aside before retrying."
        }
        $values.Add($key, $Matches[2])
    }
    return ,$values
}

function Get-BootstrapOverlay {
    param([hashtable[]]$Overlays)

    $overlay = $Overlays | Where-Object Id -CEQ 'bootstrap_env'
    if (-not $overlay -or $overlay.Match -cne 'exact' -or $overlay.Platform -cnotin 'windows', 'both') {
        throw 'The local overlay inventory must define bootstrap_env as an exact Windows overlay. Restore local-overlays.tsv from the checkout.'
    }
    $overlay
}

function Get-BootstrapEnvironment {
    param([string]$Destination = $HOME, [hashtable[]]$Overlays)

    $manifests = Join-Path $PSScriptRoot '../manifests'
    if (-not $PSBoundParameters.ContainsKey('Overlays')) {
        $Overlays = @(Read-LocalOverlay -Manifest (Join-Path $manifests 'local-overlays.tsv'))
    }
    $overlay = Get-BootstrapOverlay -Overlays $Overlays
    $relative = Expand-LocalOverlayLocation -Location $overlay.Location
    if (-not (Test-LocalOverlayParent -Destination $Destination -RelativePath $relative)) {
        return ,([Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal))
    }
    $path = Join-Path $Destination $relative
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
