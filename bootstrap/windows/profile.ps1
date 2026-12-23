Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-ManagedProfileLine {
    param([string]$Destination)

    $body = Join-Path $Destination '.config/oh-my-devenv/powershell/profile.ps1'
    $body = [Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent($body)
    "if (Test-Path -LiteralPath '$body' -PathType Leaf) { . '$body' } # oh-my-devenv"
}

function Read-ProfileFile {
    param([string]$Path)

    $bytes = [IO.File]::ReadAllBytes($Path)
    $signature = [Convert]::ToHexString($bytes, 0, [Math]::Min(4, $bytes.Length))
    $encoding = [Text.UTF8Encoding]::new($false, $true)
    $preambleLength = 0
    if ($signature -match '^(FFFE0000|0000FEFF)') {
        throw "Unsupported UTF-32 profile '$Path'."
    }
    if ($signature.StartsWith('FFFE')) {
        $encoding = [Text.UnicodeEncoding]::new($false, $true, $true)
        $preambleLength = 2
    } elseif ($signature.StartsWith('FEFF')) {
        $encoding = [Text.UnicodeEncoding]::new($true, $true, $true)
        $preambleLength = 2
    } elseif ($signature.StartsWith('EFBBBF')) {
        $encoding = [Text.UTF8Encoding]::new($true, $true)
        $preambleLength = 3
    }
    try {
        $content = $encoding.GetString($bytes, $preambleLength, $bytes.Length - $preambleLength)
    } catch [Text.DecoderFallbackException] {
        throw "Invalid profile encoding in '$Path'. Use UTF-8 or BOM-marked UTF-16."
    }
    @{
        Bytes = $bytes
        Content = $content
        Encoding = $encoding
    }
}

function Get-ManagedProfilePattern {
    param([string]$Destination)

    $line = Get-ManagedProfileLine -Destination $Destination
    '(?<![^\r\n])' + [regex]::Escape($line) + '(?:\r\n|\n|\r|$)'
}

function Get-LocalOverlayAuditPath {
    param([string]$Destination, [hashtable]$Overlay)

    $relative = Expand-LocalOverlayLocation -Location $Overlay.Location
    if (-not (Test-LocalOverlayParent -Destination $Destination -RelativePath $relative)) { return }
    $path = Join-Path ([IO.Path]::GetFullPath($Destination)) $relative
    if ($Overlay.Match -ceq 'exact') { return $path }
    $directory = [IO.Path]::GetDirectoryName($path)
    $pattern = [IO.Path]::GetFileName($path)
    Get-ChildItem -LiteralPath $directory -Force |
        Where-Object { $_.Name -like $pattern } | Sort-Object Name | ForEach-Object FullName
}

function Resolve-ProfilePath {
    param([string]$FilePath, [string[]]$Roots, [hashtable[]]$Overlays)

    $path = [IO.Path]::GetFullPath($FilePath)
    $linkedLeaf = $false
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    # Check the requested name and each redirection, including missing leaves below junctions.
    while ($seen.Add($path)) {
        foreach ($root in $Roots) {
            $relative = [IO.Path]::GetRelativePath($root, $path)
            if (Test-LocalOverlay -RelativePath $relative -Overlays $overlays) {
                throw [IO.InvalidDataException]::new("PowerShell profile '$FilePath' overlaps a user-owned overlay at '$path'. Select a different profile.")
            }
        }
        $parent = [IO.Path]::GetPathRoot($path)
        $redirected = $false
        foreach ($part in $path.Substring($parent.Length).Split([IO.Path]::DirectorySeparatorChar)) {
            $parent = [IO.Path]::Combine($parent, $part)
            $attributes = Get-FileAttribute -Path $parent
            if ($null -eq $attributes) {
                if ($linkedLeaf -and $Roots) { throw "Dangling link '$FilePath'." }
                break
            }
            if (-not ($attributes -band [IO.FileAttributes]::ReparsePoint)) {
                if ($parent -ne $path -and -not ($attributes -band [IO.FileAttributes]::Directory)) {
                    throw "Expected a directory at '$parent'. Move the conflicting entry aside before retrying."
                }
                continue
            }
            $target = if ($attributes -band [IO.FileAttributes]::Directory) {
                [IO.Directory]::ResolveLinkTarget($parent, $false)
            } else {
                [IO.File]::ResolveLinkTarget($parent, $false)
            }
            # Cloud placeholders can have a reparse tag without a link target.
            if ($null -eq $target) { continue }
            $suffix = $path.Substring($parent.Length).TrimStart([IO.Path]::DirectorySeparatorChar)
            if (-not $suffix) { $linkedLeaf = $true }
            $path = [IO.Path]::GetFullPath([IO.Path]::Combine($target.FullName, $suffix))
            $redirected = $true
            break
        }
        if (-not $redirected) { return $path }
    }
    throw "Cannot resolve '$FilePath'. Inspect its links."
}

function Resolve-ProfileFile {
    param([string]$ProfilePath, [string]$Destination)

    $overlays = @(Read-LocalOverlay -Manifest (Join-Path $PSScriptRoot '../manifests/local-overlays.tsv'))
    $roots = @($Destination, $HOME | Select-Object -Unique)
    $path = Resolve-ProfilePath -FilePath $ProfilePath -Roots $roots -Overlays $overlays
    # An overlay link can point back to the profile, even through a junction.
    foreach ($root in $roots) {
        foreach ($overlay in $overlays) {
            if ($overlay.Platform -cnotin 'windows', 'both') { continue }
            foreach ($slot in Get-LocalOverlayAuditPath -Destination $root -Overlay $overlay) {
                if (-not ((Get-FileAttribute -Path $slot) -band [IO.FileAttributes]::ReparsePoint)) { continue }
                if ((Resolve-ProfilePath -FilePath $slot) -eq $path) {
                    throw [IO.InvalidDataException]::new("PowerShell profile '$ProfilePath' overlaps a user-owned overlay at '$slot'. Select a different profile.")
                }
            }
        }
    }
    Resolve-RegularFile -Path $path
}

function Add-ManagedProfileLine {
    param([string]$ProfilePath, [string]$Destination, [string]$BackupRoot)

    $file = Resolve-ProfileFile -ProfilePath $ProfilePath -Destination $Destination
    $line = Get-ManagedProfileLine -Destination $Destination
    if ($null -eq $file) {
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($ProfilePath))
        $stream = [IO.File]::Open($ProfilePath, 'CreateNew', 'Write', 'Read')
        try {
            $bytes = [Text.Encoding]::UTF8.GetBytes($line + [Environment]::NewLine)
            $stream.Write($bytes, 0, $bytes.Length)
        } finally {
            $stream.Dispose()
        }
        return
    }

    $profileFile = Read-ProfileFile -Path $file.FullName
    if ($profileFile.Content -cmatch (Get-ManagedProfilePattern -Destination $Destination)) {
        return
    }

    $runDirectory = Backup-ExistingFile -Paths @($ProfilePath) -BackupRoot $BackupRoot -BeforeProfileEdit -PassThru
    $backup = Get-BackupPath -Path $ProfilePath -RunDirectory $runDirectory
    $newline = [regex]::Match($profileFile.Content, '\r\n|\n|\r').Value
    if (-not $newline) {
        $newline = [Environment]::NewLine
    }
    $append = $line + $newline
    if ($profileFile.Content -and $profileFile.Content -notmatch '[\r\n]$') {
        $append = $newline + $append
    }
    try {
        $current = Resolve-ProfileFile -ProfilePath $ProfilePath -Destination $Destination
        if ($null -eq $current -or $current.FullName -ne $file.FullName) { throw 'The profile path changed during backup.' }
        # Open an existing file only. Append mode would recreate a missing profile.
        $stream = [IO.File]::Open($current.FullName, 'Open', 'Write', 'Read')
        try {
            [void]$stream.Seek(0, 'End')
            $bytes = $profileFile.Encoding.GetBytes($append)
            $stream.Write($bytes, 0, $bytes.Length)
        } finally {
            $stream.Dispose()
        }
    } catch {
        throw "Could not append to profile '$ProfilePath'. Pre-edit backup: '$backup'. $_"
    }
}

function Remove-ManagedProfileLine {
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$ProfilePath, [string]$Destination, [Parameter(Mandatory)][string]$BackupPath)

    $file = Resolve-ProfileFile -ProfilePath $ProfilePath -Destination $Destination
    if ($null -eq $file) {
        return
    }
    $profileFile = Read-ProfileFile -Path $file.FullName
    $updated = [regex]::Replace($profileFile.Content, (Get-ManagedProfilePattern -Destination $Destination), '')
    if ($updated -cne $profileFile.Content -and $PSCmdlet.ShouldProcess($ProfilePath, 'Remove managed profile line')) {
        $bytes = $profileFile.Encoding.GetPreamble() + $profileFile.Encoding.GetBytes($updated)
        Write-ProfileReplacement -Path $file.FullName -Original $profileFile.Bytes -Bytes $bytes -BackupPath $BackupPath
    }
}

function Write-ProfileReplacement {
    param([string]$Path, [byte[]]$Original, [byte[]]$Bytes, [Parameter(Mandatory)][string]$BackupPath)

    $temporary = Join-Path ([IO.Path]::GetDirectoryName($Path)) ".oh-my-devenv-$(New-Guid).tmp"
    $created = $false
    $replaceFailed = $false
    try {
        $writer = [IO.File]::Open($temporary, 'CreateNew', 'Write', 'None')
        $created = $true
        try {
            $writer.Write($Bytes, 0, $Bytes.Length)
            $writer.Flush($true)
        } finally {
            $writer.Dispose()
        }
        if (-not [Linq.Enumerable]::SequenceEqual[byte]($Bytes, [IO.File]::ReadAllBytes($temporary))) {
            throw 'Could not verify the staged profile.'
        }

        # Allow atomic replacement while excluding in-place writers.
        $sharing = [IO.FileShare]::Read -bor [IO.FileShare]::Delete
        $reader = [IO.File]::Open($Path, 'Open', 'Read', $sharing)
        try {
            $currentHash = [Security.Cryptography.SHA256]::HashData($reader)
            $originalHash = [Security.Cryptography.SHA256]::HashData($Original)
            if (-not [Linq.Enumerable]::SequenceEqual[byte]($currentHash, $originalHash)) {
                throw 'The original profile changed after it was read.'
            }
            try {
                [IO.File]::Replace($temporary, $Path, [NullString]::Value)
            } catch {
                $replaceFailed = $true
                throw
            }
        } finally {
            $reader.Dispose()
        }
    } catch {
        if ($replaceFailed) {
            throw "Could not replace PowerShell profile '$Path'. Staged profile: '$temporary'. Pre-uninstall backup: '$BackupPath'. $_"
        }
        throw "Could not replace PowerShell profile '$Path'. $_"
    } finally {
        if ($created -and -not $replaceFailed) {
            [IO.File]::Delete($temporary)
        }
    }
}

function Get-ProfileProbePath {
    param([string]$FixtureBin, [switch]$Go)

    $managed = @(Get-ManagedProfilePathEntry -Go:$Go | ForEach-Object { ConvertTo-PathKey -Path $_ })
    $parts = @(
        $FixtureBin
        [Environment]::GetEnvironmentVariable('Path', 'Machine')
        [Environment]::GetEnvironmentVariable('Path', 'User')
    )
    ($parts -split [IO.Path]::PathSeparator | Where-Object {
        $_ -and (ConvertTo-PathKey -Path $_) -cnotin $managed
    } | Select-Object -Unique) -join [IO.Path]::PathSeparator
}

function Get-ManagedPoshThemeName {
    $directory = Join-Path $PSScriptRoot '../../dot_config/oh-my-devenv/powershell'
    $themes = @(Get-ChildItem -LiteralPath $directory -Filter '*.omp.json' -File)
    if ($themes.Count -ne 1) { throw "Expected one managed Oh My Posh theme in '$directory'. Found $($themes.Count)." }
    $themes[0].Name
}

function Get-PoshProbeFailureMessage {
    param([string]$ExpectedPoshConfig, [string]$ActualPoshConfig, [string]$ResolvedPoshSource)

    $summary = 'Oh My Posh did not load the managed theme.'
    if ($ActualPoshConfig) {
        return "$summary`nExpected '$ExpectedPoshConfig', got '$ActualPoshConfig'. Check the managed theme and profile, then run chezmoi apply."
    }

    $lines = @(
        $summary
        "Expected '$ExpectedPoshConfig'."
        if ($ResolvedPoshSource) {
            $version = 'unavailable'
            if ([IO.Path]::IsPathFullyQualified($ResolvedPoshSource) -and
                $ResolvedPoshSource.EndsWith('.exe', [StringComparison]::OrdinalIgnoreCase) -and
                [IO.File]::Exists($ResolvedPoshSource)) {
                try {
                    $result = Invoke-NativeCommand -Executable $ResolvedPoshSource -Arguments @('--version') `
                        -CloseStandardInput -AllowFailure -TimeoutSeconds 3
                    $observed = ([string]$result.Stdout).Trim()
                    if ($result.ExitCode -eq 0 -and $observed.Length -le 64 -and
                        $observed -cmatch '\Av?[0-9]+(?:\.[0-9]+){2}(?:[-+][0-9A-Za-z.-]+)*\z') {
                        $version = $observed
                    }
                } catch {
                    # Keep the original profile failure when the version query cannot run or times out.
                    $version = 'unavailable'
                }
            }
            "Init executable '$ResolvedPoshSource' (version $version)."
        } else {
            "Init did not run. If no startup warning appears and 'Get-Command oh-my-posh' finds nothing, oh-my-posh is not on the Machine or User PATH: install it or rerun 'chezmoi apply'."
        }
        'PowerShell init must set POSH_CONFIG to the managed theme (added in Oh My Posh v29.22.1).'
        'Check any startup warning, theme readability, and CURSOR_AGENT (run outside Cursor agent mode if set).'
        'Run ''Get-Command oh-my-posh -All -CommandType Application'' to check PATH shadowing, and repair or update the selected copy.'
        'For WinGet, run ''winget list'' to find its package ID, then run "winget upgrade --id ''<package-id>'' --exact".'
        'Open a new PowerShell session and run ''omd check'' (or rerun ''chezmoi apply'' if apply stopped).'
    )
    $lines -join "`n"
}

function Confirm-ManagedProfile {
    param([string]$ProfilePath, [string]$Destination, [hashtable[]]$Commands = @(), [string]$FixtureBin,
        [string]$CompletionLocalData, [string[]]$CompletionNames = @(), [switch]$Go, [switch]$PassThru)

    $stackPath = Join-Path $Destination '.config/oh-my-devenv/powershell/stack-go.txt'
    if ((Read-ManagedGoStack -Path $stackPath) -ne [bool]$Go) {
        throw "The managed Go stack data in '$stackPath' differs from the active configuration. Run chezmoi apply."
    }

    $arguments = @('-NoLogo', '-NonInteractive')
    $fixtureProfile = (ConvertTo-PathKey -Path $ProfilePath) -cne
        (ConvertTo-PathKey -Path $PROFILE.CurrentUserAllHosts)
    if ($fixtureProfile) {
        $arguments += '-NoProfile'
    }
    $successMarker = "oh-my-devenv-profile-probe-$(New-Guid)"
    $arguments += @('-File', (Join-Path $PSScriptRoot 'profile-probe.ps1'), '-SuccessMarker', $successMarker)
    $arguments += '-Go:$' + ([bool]$Go).ToString().ToLowerInvariant()
    $omdBin = Join-Path $Destination '.local/bin'
    if ($IsWindows) { $arguments += @('-ExpectedOmdBin', $omdBin) }
    $themeDirectory = Join-Path $Destination '.config/oh-my-devenv/powershell'
    $arguments += @('-ExpectedPoshConfig', (Join-Path $themeDirectory (Get-ManagedPoshThemeName)))
    if ($fixtureProfile) {
        $arguments += @('-FixtureProfilePath', $ProfilePath)
    }
    $probeEnvironment = @{
        PATH = Get-ProfileProbePath -FixtureBin $FixtureBin -Go:$Go
        OH_MY_DEVENV_PROBE_COMMANDS = ConvertTo-Json -InputObject $Commands -Compress
        OH_MY_DEVENV_PROBE_COMPLETIONS = ConvertTo-Json -InputObject $CompletionNames -Compress
        OH_MY_DEVENV_PROFILE_LOADED = $null
        OH_MY_DEVENV_PROBE_PROMPT = '1'
        OH_MY_DEVENV_PROBE_COMPLETION_LOCAL_DATA = $CompletionLocalData
        OH_MY_DEVENV_COMPLETIONS_LOADED = $null
        OH_MY_DEVENV_POSH_CONFIG = $null
        POSH_CONFIG = $null
        POSH_SESSION_ID = $null
    }
    if ($IsWindows -and $fixtureProfile -and
        (ConvertTo-PathKey $Destination) -cne (ConvertTo-PathKey $HOME)) {
        $probeEnvironment.PATH = $omdBin + [IO.Path]::PathSeparator + $probeEnvironment.PATH
    }
    $pwsh = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
    $root = if ($IsWindows) { "$env:SystemDrive\" }
    try {
        $result = Invoke-NativeCommand -Executable $pwsh -Arguments $arguments -Environment $probeEnvironment `
            -WorkingDirectory $root -TimeoutSeconds 90
        $lines = $result.Stdout -split '\r?\n'
        if ($lines -cnotcontains $successMarker) {
            throw 'The child PowerShell did not report the profile probe success marker.'
        }
    } catch {
        throw [InvalidOperationException]::new("PowerShell profile check failed for '$ProfilePath'. $($_.Exception.Message)", $_.Exception)
    }
    $completionProbed = $lines -ccontains "$successMarker completions"
    $detail = if ($completionProbed) {
        'Loaded managed settings, PATH, Oh My Posh, and generated completions.'
    } else {
        'Loaded managed settings, PATH, and Oh My Posh.'
    }
    Write-LogOk -Name 'PowerShell profile' -Detail $detail
    if ($PassThru) { $completionProbed }
}
