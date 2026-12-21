Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-ConfiguredScriptEnvironment {
    param([string]$Executable, [string]$Config)
    $arguments = @(if ($Config) { "--config=$Config" }) + @('dump-config', '--format=json')
    $effectiveConfig = Invoke-NativeCommand -Executable $Executable -Arguments $arguments
    $scriptEnv = (ConvertFrom-Json -InputObject $effectiveConfig.Stdout -AsHashtable -DateKind String)['scriptEnv']
    if ($null -eq $scriptEnv) { return @{} }
    $scriptEnv
}

function Get-ConfiguredHookBackupRoot {
    param([string]$Executable, [string]$Config, [string]$Destination)

    $scriptEnv = Get-ConfiguredScriptEnvironment -Executable $Executable -Config $Config
    $originalBackupRoot = $env:OH_MY_DEVENV_WINDOWS_BACKUP_ROOT
    try {
        if ($scriptEnv.Contains('OH_MY_DEVENV_WINDOWS_BACKUP_ROOT')) {
            $env:OH_MY_DEVENV_WINDOWS_BACKUP_ROOT = $scriptEnv['OH_MY_DEVENV_WINDOWS_BACKUP_ROOT']
        }
        Get-HookBackupRoot -Destination $Destination -HomeDirectory $HOME
    } finally {
        $env:OH_MY_DEVENV_WINDOWS_BACKUP_ROOT = $originalBackupRoot
    }
}

function Get-BackupPath {
    param([string]$Path, [string]$RunDirectory)

    if ($Path -notmatch '^([A-Za-z]):[\\/]([^\\/].*)$') {
        throw "Expected an absolute local drive path, got '$Path'. UNC and device paths are unsupported."
    }
    $drive = $Matches[1].ToUpperInvariant()
    $parts = $Matches[2] -split '[\\/]'
    foreach ($part in $parts) {
        if (-not $part -or $part -match '[<>:"|?*\x00-\x1f]|[ .]$' -or
            $part -match '^(CON|PRN|AUX|NUL|COM[1-9¹²³]|LPT[1-9¹²³])(?:\.|$)') {
            throw "Unsupported backup path component '$part' in '$Path'."
        }
    }
    $root = [IO.Path]::GetFullPath($RunDirectory)
    $relative = ('drives', $drive) + $parts -join [IO.Path]::DirectorySeparatorChar
    $mapped = [IO.Path]::GetFullPath([IO.Path]::Combine($root, $relative))
    $prefix = [IO.Path]::TrimEndingDirectorySeparator($root) + [IO.Path]::DirectorySeparatorChar
    if (-not $mapped.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Backup path '$mapped' escapes '$root'."
    }
    $mapped
}

function Get-FileAttribute {
    param([string]$Path)

    try {
        [IO.File]::GetAttributes($Path)
    } catch [IO.FileNotFoundException], [IO.DirectoryNotFoundException] {
        $null
    }
}

function Resolve-RegularFile {
    param([string]$Path, [switch]$SkipDangling)

    $attributes = Get-FileAttribute -Path $Path
    if ($null -eq $attributes) {
        return
    }
    if ($attributes -band [IO.FileAttributes]::ReparsePoint) {
        $target = [IO.File]::ResolveLinkTarget($Path, $true)
        if ($null -ne $target) {
            $attributes = Get-FileAttribute -Path $target.FullName
            if ($null -eq $attributes) {
                if ($SkipDangling) {
                    Write-LogSkip -Message "Dangling link '$Path'."
                    return
                }
                throw "Dangling link '$Path'."
            }
            if (($attributes -band [IO.FileAttributes]::ReparsePoint) -and
                $null -ne [IO.File]::ResolveLinkTarget($target.FullName, $true)) {
                throw "Unsupported link target '$($target.FullName)' for '$Path'."
            }
            $Path = $target.FullName
        }
    }
    if ($attributes -band [IO.FileAttributes]::Directory) {
        throw "Expected a file, found a directory at '$Path'."
    }
    [IO.FileInfo]::new($Path)
}

function Get-BackupRunName {
    '{0:yyyyMMddTHHmmssfffZ}-{1}' -f (Get-Date -AsUTC), (New-Guid)
}

function Protect-BackupRun {
    param([string]$Path)

    $acl = [Security.AccessControl.DirectorySecurity]::new()
    $acl.SetAccessRuleProtection($true, $false)
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    try {
        $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
            $identity.User, 'FullControl', 'ContainerInherit, ObjectInherit', 'None', 'Allow'))
    } finally { $identity.Dispose() }
    Set-Acl -LiteralPath $Path -AclObject $acl
}

function New-BackupRun {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Internal backup allocation must succeed before any target change.')]
    param([string]$BackupRoot, [switch]$Staging)

    # Inspect from the drive root down before creating any missing directories.
    $BackupRoot = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($BackupRoot))
    $parents = [Collections.Generic.Stack[string]]::new()
    for ($current = $BackupRoot; $current; $current = [IO.Path]::GetDirectoryName($current)) {
        $parents.Push($current)
    }
    foreach ($current in $parents) {
        $attributes = Get-FileAttribute -Path $current
        if ($null -eq $attributes) { break }
        if (-not ($attributes -band [IO.FileAttributes]::Directory) -or ($attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Expected a non-linked directory at '$current'. Move it aside before retrying."
        }
    }
    [void][IO.Directory]::CreateDirectory($BackupRoot)
    $name = if ($Staging) { ".staging-$(New-Guid)" } else { Get-BackupRunName }
    $directory = Join-Path $BackupRoot $name
    # Directory.CreateDirectory also succeeds on an existing directory.
    (New-Item -Path $directory -ItemType Directory -ErrorAction Stop).FullName
}

function Copy-VerifiedFile {
    param([string]$Source, [string]$Destination)

    try {
        if ($null -ne (Get-FileAttribute -Path $Destination)) {
            throw 'The backup destination already exists.'
        }
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Destination))
        Copy-Item -LiteralPath $Source -Destination $Destination -ErrorAction Stop

        $sourceFile = [IO.FileInfo]::new($Source)
        $copy = [IO.FileInfo]::new($Destination)
        if ($copy.LastWriteTimeUtc -ne $sourceFile.LastWriteTimeUtc) {
            $copy.LastWriteTimeUtc = $sourceFile.LastWriteTimeUtc
        }
        if ($copy.Length -ne $sourceFile.Length -or
            (Get-FileHash -LiteralPath $Destination).Hash -ne (Get-FileHash -LiteralPath $Source).Hash) {
            throw 'The backup differs from the source.'
        }
    } catch {
        throw "Could not back up '$Source' to '$Destination'. $_"
    }
}

function Backup-ExistingFile {
    param([string[]]$Paths, [string]$BackupRoot, [switch]$BeforeUninstall, [switch]$BeforeProfileEdit, [switch]$PassThru)

    $purpose = if ($BeforeUninstall) { 'Pre-uninstall backup' }
        elseif ($BeforeProfileEdit) { 'Pre-edit profile backup' }
        else { 'First-run backup' }
    $runDirectory = $null
    $staging = $null
    try {
        foreach ($path in $Paths) {
            try {
                # Validate the local-drive path before touching it.
                $null = Get-BackupPath -Path $path -RunDirectory $BackupRoot
                $file = Resolve-RegularFile -Path $path -SkipDangling:(-not ($BeforeUninstall -or $BeforeProfileEdit))
                if ($null -eq $file) {
                    if ($BeforeUninstall) { throw 'The uninstall candidate no longer exists.' }
                    if ($BeforeProfileEdit) { throw 'The profile no longer exists.' }
                    continue
                }
                if (-not $runDirectory) {
                    $runDirectory = New-BackupRun -BackupRoot $BackupRoot -Staging:(-not $BeforeUninstall)
                    if (-not $BeforeUninstall) { $staging = $runDirectory }
                    Protect-BackupRun -Path $runDirectory
                }
                $destination = Get-BackupPath -Path $path -RunDirectory $runDirectory
                Copy-VerifiedFile -Source $file.FullName -Destination $destination
            } catch {
                throw "$purpose failed for '$path' under '$BackupRoot'. $_"
            }
        }
        if ($staging) {
            # Restore ignores staging names. Directory.Move rejects an occupied destination.
            $runDirectory = Join-Path ([IO.Path]::GetDirectoryName($staging)) (Get-BackupRunName)
            try {
                [IO.Directory]::Move($staging, $runDirectory)
                $staging = $null
            } catch {
                $kind = if ($BeforeProfileEdit) { 'profile' } else { 'first-run' }
                throw "Could not publish $kind snapshot '$runDirectory'. $_"
            }
        }
    } finally {
        if ($staging) {
            try {
                [IO.Directory]::Delete($staging, $true)
            } catch {
                Write-Warning -Message "Could not remove backup staging directory '$staging'. $_" -WarningAction Continue
            }
        }
    }
    if ($runDirectory) {
        if ($BeforeUninstall -or $BeforeProfileEdit) {
            Write-LogOk -Name backed-up -Detail "$runDirectory"
        } else {
            Write-LogWarn -Message "${purpose} completed: $runDirectory"
        }
        if ($PassThru) {
            $runDirectory
        }
    } else {
        Write-LogSkip -Message 'No pre-existing managed files to back up.'
    }
}
