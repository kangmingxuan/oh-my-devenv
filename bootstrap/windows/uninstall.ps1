<#
.SYNOPSIS
Preview or remove managed Windows configuration.

.DESCRIPTION
Close editors and wait for running Git commands to finish before uninstall because the pre-delete backup holds the content seen when it ran.

.PARAMETER Apply
Back up candidates, remove the managed configuration and recorded assets and user Path entries, and reset chezmoi script and entry state.

.PARAMETER RemoveNonEmptyBinPath
Remove the recorded .local\bin entry from the user Path even when the directory is non-empty.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [switch]$Apply,
    [string]$Config,
    [string]$Destination = $HOME,
    [string]$ProfilePath,
    [string]$BackupRoot,
    [string]$RegistryPath,
    [string]$StatePath,
    [hashtable]$FontTarget,
    [switch]$RemoveNonEmptyBinPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'common.ps1')

trap {
    Write-BootstrapFailure -Failure $_
    exit (Get-BootstrapExitCode -Failure $_)
}

if (-not $IsWindows) {
    throw 'The Windows uninstaller requires a Windows host.'
}

. (Join-Path $PSScriptRoot 'backup.ps1')
. (Join-Path $PSScriptRoot 'profile.ps1')
. (Join-Path $PSScriptRoot 'local-overlays.ps1')
. (Join-Path $PSScriptRoot 'user-path.ps1')
. (Join-Path $PSScriptRoot 'configured-user-path.ps1')
. (Join-Path $PSScriptRoot 'desktop.ps1')
. (Join-Path $PSScriptRoot 'completions.ps1')
. (Join-Path $PSScriptRoot 'stack-selection.ps1')
. (Join-Path $PSScriptRoot '../../dot_config/oh-my-devenv/powershell/init-cache.ps1')

if ($PSVersionTable.PSVersion -lt [version]'7.6') {
    throw "PowerShell 7.6 or later is required. Running $($PSVersionTable.PSVersion)."
}
$explicitPathTarget = $PSBoundParameters.ContainsKey('RegistryPath') -or $PSBoundParameters.ContainsKey('StatePath')
if ($explicitPathTarget -and ([string]::IsNullOrWhiteSpace($RegistryPath) -or [string]::IsNullOrWhiteSpace($StatePath))) {
    throw 'Specify both -RegistryPath and -StatePath.'
}
if ([IO.Path]::GetFullPath($Destination) -ne [IO.Path]::GetFullPath($HOME)) {
    if (-not $PSBoundParameters.ContainsKey('ProfilePath') -or ($Apply -and (-not $BackupRoot -or -not $Config))) {
        throw 'For alternate destinations, specify -ProfilePath. With -Apply, also pass -BackupRoot and the -Config used for apply.'
    }
}

function Assert-UninstallParent {
    param([string]$Root, [string]$Path, [switch]$AllowMissingParent)

    $parents = [Collections.Generic.Stack[string]]::new()
    if ($Path) {
        for ($parent = [IO.Path]::GetDirectoryName($Path); $parent -ne $Root; $parent = [IO.Path]::GetDirectoryName($parent)) {
            if (-not $parent) { throw "Managed path '$Path' escapes '$Root'." }
            $parents.Push($parent)
        }
    }
    for ($current = $Root; $current; $current = [IO.Path]::GetDirectoryName($current)) {
        $parents.Push($current)
    }
    foreach ($parent in $parents) {
        $attributes = Get-FileAttribute -Path $parent
        if ($AllowMissingParent -and $null -eq $attributes -and $parent.Length -gt $Root.Length) { return }
        if ($attributes -band [IO.FileAttributes]::ReparsePoint) {
            if (-not $Path) { throw "Destination is a reparse point '$parent'. Restore a non-linked directory." }
            throw "Refusing to remove '$Path' through reparse point '$parent'. Restore a non-linked directory."
        }
        if (-not ($attributes -band [IO.FileAttributes]::Directory)) {
            throw "Expected a non-linked directory at '$parent'. Restore the directory before retrying."
        }
    }
}

function Get-UninstallManagedFile {
    param([string]$Executable, [string]$Config, [string]$Source, [string]$Destination)

    try {
        return @{ Paths = @(Get-ManagedFile @PSBoundParameters); SelectionRecovered = $false }
    } catch {
        # Get-ManagedFile wraps the native failure on the first line.
        $lines = $_.Exception.Message -csplit '\r?\n'
        $suffix = ". Set it with 'chezmoi edit-config', then run 'chezmoi apply'. Save a private config copy before using 'chezmoi init' as described in docs/03-maintenance.md#release--rollout."
        if ($lines.Count -ne 2) { throw }
        $parts = $lines[1] -csplit 'error calling fail: '
        if ($parts.Count -ne 2 -or $parts[0] -cnotmatch '^chezmoi(?:\.exe)?: template: \.chezmoiignore:[^\r\n]*>: $') { throw }
        $pattern = '^chezmoi configuration requires a boolean (desktopBaseline|stacks\.[a-z][a-z0-9-]*)' +
            [regex]::Escape($suffix) + '\z'
        if ($parts[1] -cnotmatch $pattern) { throw }
        $key = $Matches[1]
        $known = @(Get-KnownStack)
        if ($key -cne 'desktopBaseline' -and $key.Substring('stacks.'.Length) -cnotin $known) { throw }
    }

    $stacks = @{}
    foreach ($stack in $known) { $stacks[$stack] = $true }
    $data = ConvertTo-Json -InputObject @{ desktopBaseline = $true; stacks = $stacks } -Compress
    Write-LogWarn -Message 'The saved chezmoi configuration has missing or invalid selection keys. Uninstall is enumerating managed targets from the current repository inventory.'
    $paths = @(Get-ManagedFile @PSBoundParameters -OverrideData $data)
    @{ Paths = $paths; SelectionRecovered = $true }
}

function Test-UninstallRecoveryAvailable {
    param([string]$Executable, [string]$Config)

    try {
        $firstRunBackup = Get-ConfiguredHookBackupRoot -Executable $Executable -Config $Config -Destination $HOME
        $attributes = Get-FileAttribute -Path $firstRunBackup
        ($attributes -band [IO.FileAttributes]::Directory) -and -not ($attributes -band [IO.FileAttributes]::ReparsePoint) -and
            [IO.Directory]::GetDirectories($firstRunBackup).Length -gt 0
    } catch {
        Write-LogWarn -Message "Could not check first-run recovery availability. $($_.Exception.Message)"
        $false
    }
}

function Get-UninstallRetainedPathEntry {
    param([string]$Bin, [string[]]$Entries, [string[]]$Removing, [switch]$RemoveNonEmptyBinPath)

    if ($RemoveNonEmptyBinPath) { return }
    $binKey = ConvertTo-PathKey $Bin
    $binEntries = @($Entries | Where-Object { (ConvertTo-PathKey $_) -ceq $binKey })
    if (-not $binEntries.Count) { return }
    $attributes = Get-FileAttribute -Path $Bin
    if ($null -eq $attributes -or -not ($attributes -band [IO.FileAttributes]::Directory)) { return }
    $contents = $null
    try {
        $contents = [IO.Directory]::EnumerateFileSystemEntries($Bin).GetEnumerator()
        while ($contents.MoveNext()) {
            if ($contents.Current -notin $Removing) { return $binEntries }
        }
    } catch [IO.DirectoryNotFoundException] {
        # A directory link can outlive its target.
        return
    } finally {
        if ($null -ne $contents) { $contents.Dispose() }
    }
}

function Update-UninstallUserPath {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'The uninstaller gates all changes with ShouldProcess.')]
    param([hashtable]$Target, [string]$Bin, [switch]$RemoveNonEmptyBinPath)

    $removal = Get-UserPathRemoval @Target
    $retained = @(Get-UninstallRetainedPathEntry -Bin $Bin -Entries $removal.Entries -RemoveNonEmptyBinPath:$RemoveNonEmptyBinPath)
    if (-not $retained.Count) {
        if ($Target.RegistryPath -eq 'Environment') { Remove-ManagedUserPath @Target }
        else { Remove-ManagedUserPath @Target -Notify {} }
        return
    }

    $before = Read-UserPath -RegistryPath $Target.RegistryPath
    $remaining = [Collections.Generic.List[string]]::new()
    $remaining.AddRange([string[]]($before.Value -split ';'))
    foreach ($entry in $removal.Entries) {
        if ($entry -cnotin $retained) { [void]$remaining.Remove($entry) }
    }
    $pathValue = $remaining -join ';'
    $directory = [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($Target.StatePath))
    $temporary = Join-Path $directory ([IO.Path]::GetRandomFileName())
    $registryUpdated = $false
    try {
        [IO.File]::WriteAllText($temporary, (ConvertTo-Json -InputObject $retained -Compress))
        if ($null -ne $before.Value -and $before.Value -cne $pathValue) {
            $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($Target.RegistryPath, $true)
            if ($null -ne $key) {
                try {
                    $key.SetValue('Path', $pathValue, $before.Kind)
                    $registryUpdated = $true
                } finally { $key.Dispose() }
            }
        }
        [IO.File]::Move($temporary, $Target.StatePath, $true)
    } finally {
        try { [IO.File]::Delete($temporary) }
        finally {
            if ($registryUpdated -and $Target.RegistryPath -eq 'Environment') { Send-UserPathChange }
        }
    }
    foreach ($entry in $retained) {
        Write-LogWarn -Message "User Path entry '$entry' is non-empty and was kept on user Path. Pass -RemoveNonEmptyBinPath to remove it."
    }
}

$chezmoi = Get-PathApplication -Name chezmoi
if (-not $Config) {
    $configurationPath = Invoke-NativeCommand -Executable $chezmoi.Source -Arguments @(
        'execute-template', '{{ .chezmoi.configFile }}'
    )
    $Config = $configurationPath.Stdout.TrimEnd("`r`n")
}
if (-not [IO.File]::Exists($Config)) {
    throw "Cannot read the chezmoi configuration at '$Config'. Restore the config used for apply and retry uninstall."
}
$explicitProfile = $PSBoundParameters.ContainsKey('ProfilePath')
if (-not $explicitPathTarget -or -not $explicitProfile) {
    # Match hook 15 even when the override exists only in the selected config.
    $scriptEnv = Get-ConfiguredScriptEnvironment -Executable $chezmoi.Source -Config $Config
}
$pathTarget = if ($explicitPathTarget) {
    @{ RegistryPath = $RegistryPath; StatePath = $StatePath }
} else {
    Get-ConfiguredHookUserPathTarget -ScriptEnvironment $scriptEnv -Destination $Destination -HomeDirectory $HOME
}
if (-not $explicitProfile) {
    $originalProfilePath = $env:OH_MY_DEVENV_WINDOWS_PROFILE_PATH
    try {
        if ($scriptEnv.Contains('OH_MY_DEVENV_WINDOWS_PROFILE_PATH')) {
            $env:OH_MY_DEVENV_WINDOWS_PROFILE_PATH = $scriptEnv['OH_MY_DEVENV_WINDOWS_PROFILE_PATH']
        }
        $ProfilePath = Get-HookProfilePath -Destination $Destination -HomeDirectory $HOME
    } finally {
        $env:OH_MY_DEVENV_WINDOWS_PROFILE_PATH = $originalProfilePath
    }
}
$source = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
$manifest = Join-Path $source 'bootstrap/manifests/local-overlays.tsv'
$overlays = @(Read-LocalOverlay -Manifest $manifest)
$root = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($Destination))
Assert-UninstallParent -Root $root
$profileFile = Resolve-ProfileFile -ProfilePath $ProfilePath -Destination $root
$localBin = Join-Path $root '.local\bin'
$pathRemoval = Get-UserPathRemoval @pathTarget
$localData = Get-CompletionLocalData -Destination $root
$cacheFiles = @(Get-OwnedInitCacheFile -LocalData $localData)
$completionManifest = Join-Path $source 'bootstrap/manifests/shell/completions.txt'
$completionFiles = @(Invoke-PowerShellCompletion -Action list -ManifestPath $completionManifest -LocalData $localData)
if (-not $FontTarget -and (ConvertTo-PathKey $root) -ceq (ConvertTo-PathKey $HOME)) {
    $FontTarget = Get-DesktopFontTarget -LocalData $localData
}
$fonts = @(if ($FontTarget) { Get-OwnedDesktopFont @FontTarget })
$prefix = $root + [IO.Path]::DirectorySeparatorChar
$inventory = Get-UninstallManagedFile -Executable $chezmoi.Source -Config $Config -Source $source -Destination $root

# Validate the full candidate list before editing the profile or removing files.
$candidates = foreach ($path in $inventory.Paths) {
    $fullPath = [IO.Path]::GetFullPath($path)
    if (-not $fullPath.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Managed path '$path' escapes '$root'."
    }
    if (Test-LocalOverlay -RelativePath $fullPath.Substring($prefix.Length) -Overlays $overlays) {
        throw "Managed path '$path' overlaps a user-owned overlay."
    }
    Assert-UninstallParent -Root $root -Path $fullPath -AllowMissingParent
    $attributes = Get-FileAttribute -Path $fullPath
    if ($null -eq $attributes) {
        continue
    }
    if ($attributes -band [IO.FileAttributes]::Directory) {
        throw "Expected a file, found a directory at '$fullPath'."
    }
    $fullPath
}

$stateBuckets = @('scriptState', 'entryState')
if (-not $Apply) {
    $retainedPath = @(Get-UninstallRetainedPathEntry -Bin $localBin -Entries $pathRemoval.Entries `
        -Removing $candidates -RemoveNonEmptyBinPath:$RemoveNonEmptyBinPath)
    Write-LogPhase -Message 'Uninstall preview'
    Write-LogWould -Action remove -Target "the managed line from '$ProfilePath' if present."
    foreach ($path in @($candidates; $completionFiles; $cacheFiles)) {
        Write-LogWould -Action remove -Target "'$path'."
    }
    foreach ($font in $fonts) {
        if ($font.File) { Write-LogWould -Action remove -Target "desktop font '$($font.Path)'." }
        if ($font.Registry) { Write-LogWould -Action remove -Target "HKCU\$($FontTarget.RegistryPath) value '$($font.Name)'." }
    }
    if ($FontTarget -and [IO.File]::Exists($FontTarget.StatePath)) {
        Write-LogWould -Action remove -Target "desktop font record '$($FontTarget.StatePath)'."
    }
    foreach ($entry in $pathRemoval.Entries) {
        if ($entry -cin $retainedPath) {
            Write-LogWould -Action skip -Target "non-empty user Path entry '$entry' (pass -RemoveNonEmptyBinPath to remove it)."
        } else {
            Write-LogWould -Action remove -Target "user Path entry '$entry'."
        }
    }
    if ([IO.File]::Exists($pathTarget.StatePath)) {
        $action = if ($retainedPath.Count) { 'update' } else { 'remove' }
        Write-LogWould -Action $action -Target "user Path record '$($pathTarget.StatePath)'."
    }
    foreach ($bucket in $stateBuckets) {
        Write-LogWould -Action reset -Target "chezmoi state bucket '$bucket'."
    }
    Write-LogPhaseDone
    Write-LogSummary -Message 'Dry-run complete. No files were deleted.'
    exit 0
}
$removeProfileLine = $null -ne $profileFile -and
    (Read-ProfileFile -Path $profileFile.FullName).Content -cmatch (Get-ManagedProfilePattern -Destination $root)
$backupCandidates = @($candidates | Where-Object { $_ }) + $completionFiles + $cacheFiles +
    @($fonts | Where-Object File | ForEach-Object Path)
if (-not $PSCmdlet.ShouldProcess($root, 'Back up and remove Windows configuration and reset chezmoi state')) {
    exit 0
}
Write-LogPhase -Message 'Uninstalling the baseline...'
if ($backupCandidates.Count -or $removeProfileLine) {
    if (-not $BackupRoot) {
        $BackupRoot = Get-LocalBackupRoot -Name 'chezmoi-uninstall-backup'
    }
    if ($removeProfileLine) {
        $canonicalProfile = Resolve-ProfileFile -ProfilePath $ProfilePath -Destination $root
        if ($null -eq $canonicalProfile -or $canonicalProfile.FullName -ne $profileFile.FullName) {
            throw "The profile path changed before backup. Inspect '$ProfilePath' before retrying."
        }
        $backupCandidates += $canonicalProfile.FullName
    }
    $backupRun = Backup-ExistingFile -Paths $backupCandidates -BackupRoot $BackupRoot -BeforeUninstall -PassThru
    if ($removeProfileLine) {
        $verifiedProfile = Resolve-ProfileFile -ProfilePath $ProfilePath -Destination $root
        if ($null -eq $verifiedProfile -or $verifiedProfile.FullName -ne $canonicalProfile.FullName) {
            throw "The profile path changed during backup. Inspect '$ProfilePath' before retrying."
        }
        $profileBackup = Get-BackupPath -Path $canonicalProfile.FullName -RunDirectory $backupRun
        Remove-ManagedProfileLine -ProfilePath $canonicalProfile.FullName -Destination $root -BackupPath $profileBackup -Confirm:$false
    }
}
foreach ($path in $candidates) {
    Assert-UninstallParent -Root $root -Path $path
    [IO.File]::Delete($path)
    Write-LogOk -Name removed -Detail "'$path'."
}
foreach ($path in $completionFiles) {
    Assert-UninstallParent -Root $localData -Path $path
    if (Test-OwnedPowerShellCompletion -Path $path) {
        [IO.File]::Delete($path)
        Write-LogOk -Name removed -Detail "'$path'."
    }
}
foreach ($path in $cacheFiles) {
    $null = Get-InitCacheDirectory -LocalData $localData
    if (Read-InitCacheEntry -Path $path) {
        [IO.File]::Delete($path)
        Write-LogOk -Name removed -Detail "'$path'."
    }
}
if ($FontTarget) { Remove-OwnedDesktopFont @FontTarget }
Update-UninstallUserPath -Target $pathTarget -Bin $localBin -RemoveNonEmptyBinPath:$RemoveNonEmptyBinPath

# Use the state database selected by the apply configuration.
foreach ($bucket in $stateBuckets) {
    $result = Invoke-NativeCommand -Executable $chezmoi.Source -Arguments @(
        "--config=$Config", "--source=$source", "--destination=$root", 'state', 'delete-bucket', "--bucket=$bucket"
    ) -AllowFailure
    if ($result.ExitCode -eq 0) {
        Write-LogOk -Name reset -Detail "chezmoi state bucket '$bucket'."
    } elseif ($result.Stderr.Trim() -ceq 'chezmoi: bucket not found') {
        Write-LogSkip -Message "chezmoi state bucket '$bucket' is already absent."
    } else {
        throw (ConvertTo-NativeCommandException -Message "Could not reset chezmoi state bucket '$bucket'." -Result $result)
    }
}
Write-LogPhaseDone
Write-LogSummary -Message 'Uninstall finished. Source checkout kept.'
$next = if ($inventory.SelectionRecovered) {
    "Save a private config copy, run 'chezmoi init', restore your local settings, then run 'chezmoi apply'. See docs/03-maintenance.md#release--rollout."
} else {
    'Re-run chezmoi apply to restore the baseline.'
}
Write-LogNext -Message $next
if ($root -eq [IO.Path]::GetFullPath($HOME) -and (Test-UninstallRecoveryAvailable -Executable $chezmoi.Source -Config $Config)) {
    $restoreScript = [Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent(
        (Join-Path $source 'bootstrap/windows/omd.ps1'))
    $restoreConfig = " --config '$([Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent($Config))'"
    Write-LogNext -Message "To recover pre-baseline files, preview: pwsh -NoProfile -File '$restoreScript'$restoreConfig restore"
    Write-LogNext -Message 'Add --apply after reviewing the preview.'
}
exit 0
