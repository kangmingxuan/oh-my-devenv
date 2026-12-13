#Requires -Version 7.6
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$PSNativeCommandArgumentPassing = 'Standard'

. (Join-Path $PSScriptRoot 'common.ps1')

$help = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
$help.Add('help', '  omd --help | help [<command>]')
$help.Add('where', '  omd where')
$help.Add('update', '  omd update')
$help.Add('check', '  omd check')
$help.Add('overlay', "  omd overlay list`n  omd overlay init <id> [--name <stem>]")
$help.Add('uninstall', '  omd uninstall [--confirm] [--no-backup]')

function Get-OmdUsage {
    param([string]$Topic)

    if ($Topic) { return $help[$Topic] }
    'Usage: omd [--config <path>] <command>'
    $help.Values
}

function Write-OmdUsageError {
    param([string]$Message)

    [Console]::Error.WriteLine($Message)
    [Console]::Error.WriteLine(((Get-OmdUsage) -join [Environment]::NewLine))
    exit 2
}

function Assert-OmdGitRoot {
    $prefix = Invoke-NativeCommand -Executable $git.Source -Arguments ($gitContext + @('rev-parse', '--show-prefix')) -AllowFailure
    if ($prefix.ExitCode -ne 0 -or $prefix.Stdout.TrimEnd("`r`n")) {
        throw "Expected a Git checkout at '$root'. See $releaseDocs."
    }
}

function Get-OmdLocation {
    $chezmoi = Get-PathApplication -Name chezmoi
    $git = Get-PathApplication -Name git
    $template = '{{ .chezmoi.sourceDir }}{{ "\n" }}{{ .chezmoi.configFile }}{{ "\n" }}{{ .chezmoi.destDir }}'
    $context = (Invoke-NativeCommand -Executable $chezmoi.Source -Arguments ($configOption + @('execute-template', $template))).Stdout
    $paths = $context.TrimEnd("`r`n") -split '\r?\n'
    if ($paths.Count -ne 3 -or '' -in $paths) { throw 'Could not read the source, config, and destination from chezmoi.' }
    $source, $configPath, $destination = $paths
    $configExists = [IO.File]::Exists($configPath).ToString().ToLowerInvariant()
    $effectiveConfig = Invoke-NativeCommand -Executable $chezmoi.Source -Arguments ($configOption + @('dump-config', '--format=json'))
    $scriptEnv = (ConvertFrom-Json -InputObject $effectiveConfig.Stdout -AsHashtable).scriptEnv
    $originalBackupRoot = $env:OH_MY_DEVENV_WINDOWS_BACKUP_ROOT
    try {
        if ($null -ne $scriptEnv -and $scriptEnv.Contains('OH_MY_DEVENV_WINDOWS_BACKUP_ROOT')) {
            $env:OH_MY_DEVENV_WINDOWS_BACKUP_ROOT = $scriptEnv['OH_MY_DEVENV_WINDOWS_BACKUP_ROOT']
        }
        $backup = Get-HookBackupRoot -Destination $destination -HomeDirectory $HOME
    } finally {
        $env:OH_MY_DEVENV_WINDOWS_BACKUP_ROOT = $originalBackupRoot
    }
    Assert-OmdGitRoot
    $head = Invoke-NativeCommand -Executable $git.Source -Arguments ($gitContext + @('symbolic-ref', '--quiet', '--short', 'HEAD')) -AllowFailure
    $branch = if ($head.ExitCode -eq 0) { $head.Stdout.TrimEnd("`r`n") } else { 'detached' }
    $revision = (Invoke-NativeCommand -Executable $git.Source -Arguments ($gitContext + @(
        'describe', '--always', '--dirty', '--match', 'v[0-9]*'))).Stdout.TrimEnd("`r`n")
    $sha = (Invoke-NativeCommand -Executable $git.Source -Arguments ($gitContext + @('rev-parse', '--short', 'HEAD'))).Stdout.TrimEnd("`r`n")
    if ($revision -cne $sha) { $revision = "$revision ($sha)" }
    "source: $source"
    "config: $configPath"
    "config_exists: $configExists"
    "destination: $destination"
    "backup_root: $backup"
    "branch: $branch"
    "revision: $revision"
}

function Get-OmdUpdateBranch {
    $git = Get-PathApplication -Name git
    Assert-OmdGitRoot
    $status = Invoke-NativeCommand -Executable $git.Source -Arguments ($gitContext + @('status', '--porcelain', '--untracked-files=no'))
    if ($status.Stdout) {
        throw "Commit or set aside tracked changes in '$root' before updating. See $releaseDocs."
    }
    $head = Invoke-NativeCommand -Executable $git.Source -Arguments ($gitContext + @('symbolic-ref', '--quiet', '--short', 'HEAD')) -AllowFailure
    if ($head.ExitCode -ne 0) { throw "Switch '$root' to a release channel branch before updating. See $releaseDocs." }
    $branch = $head.Stdout.TrimEnd("`r`n")
    $upstream = Invoke-NativeCommand -Executable $git.Source -Arguments ($gitContext + @(
        'rev-parse', '--abbrev-ref', '--symbolic-full-name', '@{u}')) -AllowFailure
    if ($upstream.ExitCode -ne 0) { throw "Set the upstream for '$branch' in '$root' before updating. See $releaseDocs." }
    "Updating $branch from $($upstream.Stdout.TrimEnd("`r`n"))"
}

function Get-OmdOverlayParent {
    param([string]$RelativePath)

    $current = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($HOME))
    $attributes = Get-FileAttribute -Path $current
    if (-not ($attributes -band [IO.FileAttributes]::Directory) -or ($attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Expected a non-linked home directory at '$current'."
    }
    $segments = $RelativePath.Split('/')
    for ($i = 0; $i -lt $segments.Count - 1; $i++) {
        $segment = $segments[$i]
        if ($segment -cnotmatch '\A[A-Za-z0-9._-]+\z' -or $segment.EndsWith('.')) {
            throw "Unsafe overlay path '$RelativePath'."
        }
        $current = Join-Path $current $segment
        $attributes = Get-FileAttribute -Path $current
        if ($null -eq $attributes) {
            $current
        } elseif (-not ($attributes -band [IO.FileAttributes]::Directory) -or ($attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Expected a non-linked directory at '$current'."
        }
    }
}

function Get-OmdOverlayState {
    param([hashtable]$Overlay, [string]$RelativePath, [string]$Target)

    try {
        $null = @(Get-OmdOverlayParent -RelativePath $RelativePath)
        if ($Overlay.Match -ceq 'exact') {
            $audit = Get-OverlayFileAudit -Path $Target -Secrets:($Overlay.Id -ceq 'powershell_secrets')
            if ($null -eq $audit) { return 'absent' }
            if ($audit.BroadGrant) { return 'unsafe' }
            return 'present'
        }
        $parent = [IO.Path]::GetDirectoryName($Target)
        if (-not [IO.Directory]::Exists($parent)) { return 'absent' }
        $pattern = [IO.Path]::GetFileName($Target)
        $count = 0
        foreach ($entry in [IO.Directory]::EnumerateFileSystemEntries($parent)) {
            if ([IO.Path]::GetFileName($entry) -like $pattern) {
                $null = Get-OverlayFileAudit -Path $entry
                $count++
            }
        }
        if ($count) { return "$count active" }
        'absent'
    } catch {
        'unsafe'
    }
}

function Get-OmdOverlayList {
    param([hashtable[]]$Inventory)

    "id`tplatform`tmatch`ttarget`texample`tstate"
    foreach ($overlay in $Inventory) {
        $relative = Expand-LocalOverlayLocation -Location $overlay.Location
        $target = Join-Path $HOME $relative
        $state = if ($overlay.Platform -cin @('both', 'windows')) {
            Get-OmdOverlayState -Overlay $overlay -RelativePath $relative -Target $target
        } else {
            "unavailable ($($overlay.Platform))"
        }
        "$($overlay.Id)`t$($overlay.Platform)`t$($overlay.Match)`t$target`t$($overlay.Example)`t$state"
    }
}

function Get-OmdSecretsSecurity {
    $security = [Security.AccessControl.FileSecurity]::new()
    $security.SetAccessRuleProtection($true, $false)
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    try { $user = $identity.User.Value } finally { $identity.Dispose() }
    foreach ($sid in @('S-1-5-18', 'S-1-5-32-544', $user) | Select-Object -Unique) {
        $rights = if ($sid -cin @('S-1-5-18', 'S-1-5-32-544')) { 'FullControl' } else { 'Modify' }
        $trustee = [Security.Principal.SecurityIdentifier]::new($sid)
        $security.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($trustee, $rights, 'Allow'))
    }
    $security
}

function Invoke-OmdOverlayInit {
    param([hashtable[]]$Inventory, [string]$Id, [string]$Name)

    $overlay = $Inventory | Where-Object { $_.Id.Equals($Id, [StringComparison]::Ordinal) }
    if (-not $overlay) {
        $ids = ($Inventory | Where-Object { $_.Platform -cin @('both', 'windows') } | ForEach-Object { $_.Id }) -join ', '
        Write-OmdUsageError -Message "Unknown overlay '$Id'. Windows IDs: $ids"
    }
    if ($overlay.Platform -cnotin @('both', 'windows')) {
        Write-OmdUsageError -Message "Overlay '$Id' is unavailable on Windows ($($overlay.Platform) only)."
    }

    $relative = Expand-LocalOverlayLocation -Location $overlay.Location
    if ($overlay.Match -ceq 'exact') {
        if ($Name) { Write-OmdUsageError -Message "Overlay '$Id' does not accept --name." }
    } else {
        if (-not $Name) { Write-OmdUsageError -Message "Overlay '$Id' requires --name <stem>." }
        if ($Name -cnotmatch '\A[A-Za-z0-9][A-Za-z0-9._-]*\z' -or $Name.Contains('..') -or $Name.EndsWith('.') -or
            $Name -match '\A(CON|PRN|AUX|NUL|COM[0-9]|LPT[0-9])(\.|\z)') {
            Write-OmdUsageError -Message "Invalid overlay name '$Name'."
        }
        $pattern = $relative.Split('/')[-1]
        if ($pattern -cnotmatch '\A\*(\.[A-Za-z0-9._-]+)?\z') { throw "Unsupported overlay pattern '$pattern'." }
        $suffix = $pattern.Substring(1)
        if (-not $Name.EndsWith($suffix, [StringComparison]::OrdinalIgnoreCase)) { $Name += $suffix }
        $relative = $relative.Substring(0, $relative.Length - $pattern.Length) + $Name
    }
    $leaf = $relative.Split('/')[-1]
    if ($leaf -cnotmatch '\A[A-Za-z0-9._-]+\z' -or $leaf.EndsWith('.') -or
        $leaf -match '\A(CON|PRN|AUX|NUL|COM[0-9]|LPT[0-9])(\.|\z)') { throw "Unsafe overlay path '$relative'." }
    if ($overlay.Example -cnotmatch '\A[A-Za-z0-9][A-Za-z0-9._-]*\.example\z') {
        throw "Unsafe overlay example '$($overlay.Example)'."
    }
    $examplePath = Join-Path $root "docs/local-overlay-examples/$($overlay.Example)"
    $exampleAttributes = Get-FileAttribute -Path $examplePath
    if ($null -eq $exampleAttributes -or
        ($exampleAttributes -band ([IO.FileAttributes]::Directory -bor [IO.FileAttributes]::ReparsePoint))) {
        throw "Expected a readable, non-linked example at '$examplePath'."
    }
    $target = Join-Path $HOME $relative
    $missingParents = @(Get-OmdOverlayParent -RelativePath $relative)
    if ($null -ne (Get-FileAttribute -Path $target)) {
        throw "Overlay already exists at '$target'. Move it aside or merge the example manually."
    }
    $inputFile = [IO.File]::Open($examplePath, 'Open', 'Read', 'Read')
    try {
        $security = if ($Id -ceq 'powershell_secrets') { Get-OmdSecretsSecurity }
        foreach ($directory in $missingParents) {
            [void][IO.Directory]::CreateDirectory($directory)
            $null = @(Get-OmdOverlayParent -RelativePath $relative)
        }
        $missing = @(Get-OmdOverlayParent -RelativePath $relative)
        if ($missing.Count) { throw "Overlay directory disappeared: '$($missing[0])'." }
        $outputFile = if ($security) {
            # Set the protected DACL in the exclusive create call.
            [IO.FileSystemAclExtensions]::Create([IO.FileInfo]::new($target), 'CreateNew', 'Write', 'None', 4096, 'None', $security)
        } else {
            [IO.File]::Open($target, 'CreateNew', 'Write', 'None')
        }
        try { $inputFile.CopyTo($outputFile) }
        finally { $outputFile.Dispose() }
        $inputFile.Position = 0
        $reader = [IO.StreamReader]::new($inputFile)
        try {
            $placeholder = $false
            while ($null -ne ($line = $reader.ReadLine())) {
                if (Test-LocalOverlayPlaceholderLine -Line $line) {
                    $placeholder = $true
                    break
                }
            }
        } finally { $reader.Dispose() }
    } finally { $inputFile.Dispose() }
    "Created $target"
    if ($Id -ceq 'git_hooks') {
        Write-LogNext -Message 'Review the hook and register it with the managed Git dispatcher. See docs/local-overlay-examples/README.md.'
    }
    if ($placeholder) { Write-LogNext -Message 'Edit the placeholders in this overlay before running omd check.' }
}

try {
    $arguments = [string[]]$args
    $offset = 0
    $config = ''
    if ($arguments.Count -gt 0) {
        if ($arguments[0].Equals('--config', [StringComparison]::Ordinal)) {
            if ($arguments.Count -lt 2 -or -not $arguments[1] -or $arguments[1].StartsWith('--', [StringComparison]::Ordinal)) {
                Write-OmdUsageError -Message '--config requires a path.'
            }
            $config = $arguments[1]
            $offset = 2
        } elseif ($arguments[0].StartsWith('--config=', [StringComparison]::Ordinal)) {
            $config = $arguments[0].Substring('--config='.Length)
            if (-not $config) { Write-OmdUsageError -Message '--config requires a path.' }
            $offset = 1
        }
    }
    if ($arguments.Count -le $offset) { Write-OmdUsageError -Message 'A command is required.' }
    $command = $arguments[$offset]
    $operands = @($arguments | Select-Object -Skip ($offset + 1))
    if ([Array]::IndexOf(@('--help', '-h'), $command) -ge 0) {
        if ($operands.Count) { Write-OmdUsageError -Message 'Unexpected arguments after help.' }
        Get-OmdUsage
        exit 0
    }
    if (-not $help.Contains($command)) { Write-OmdUsageError -Message "Unknown command '$command'." }

    $root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
    $gitContext = @('--no-optional-locks', '-C', $root)
    $releaseDocs = Join-Path $root 'docs/02-reference.md#release-channels'
    $configOption = @(if ($config) { "--config=$config" })
    $childConfig = @(if ($config) { '-Config'; $config })
    $pwsh = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
    switch -CaseSensitive ($command) {
        'help' {
            if ($operands.Count -gt 1) { Write-OmdUsageError -Message 'Expected at most one help topic.' }
            if ($operands.Count) {
                if (-not $help.Contains($operands[0])) { Write-OmdUsageError -Message "Unknown help topic '$($operands[0])'." }
                Get-OmdUsage -Topic $operands[0]
            } else { Get-OmdUsage }
        }
        'where' {
            if ($operands.Count) { Write-OmdUsageError -Message 'where takes no arguments.' }
            Update-HookPath -Managed
            Get-OmdLocation
        }
        'update' {
            if ($operands.Count) { Write-OmdUsageError -Message 'update takes no arguments.' }
            Update-HookPath -Managed
            Get-OmdUpdateBranch
            $chezmoi = Get-PathApplication -Name chezmoi
            & $chezmoi.Source @configOption "--source=$root" update --init
            exit $LASTEXITCODE
        }
        'check' {
            if ($operands.Count) { Write-OmdUsageError -Message 'check takes no arguments.' }
            & $pwsh -NoProfile -File (Join-Path $PSScriptRoot 'check.ps1') @childConfig -Destination $HOME
            exit $LASTEXITCODE
        }
        'overlay' {
            if (-not $operands.Count -or [Array]::IndexOf(@('list', 'init'), $operands[0]) -lt 0) {
                Write-OmdUsageError -Message 'Expected overlay list or overlay init.'
            }
            $isList = $operands[0].Equals('list', [StringComparison]::Ordinal)
            $name = ''
            if ($isList) {
                if ($operands.Count -ne 1) { Write-OmdUsageError -Message 'overlay list takes no arguments.' }
            } else {
                if ($operands.Count -notin @(2, 4) -or -not $operands[1] -or $operands[1].StartsWith('-') -or
                    ($operands.Count -eq 4 -and (-not $operands[2].Equals('--name', [StringComparison]::Ordinal) -or -not $operands[3]))) {
                    Write-OmdUsageError -Message 'Expected overlay init <id> [--name <stem>].'
                }
                if ($operands.Count -eq 4) { $name = $operands[3] }
            }
            . (Join-Path $PSScriptRoot 'local-overlays.ps1')
            . (Join-Path $PSScriptRoot 'backup.ps1')
            . (Join-Path $root 'dot_config/oh-my-devenv/powershell/overlay-audit.ps1')
            $manifest = Join-Path $root 'bootstrap/manifests/local-overlays.tsv'
            if ((Get-FileAttribute -Path $manifest) -band ([IO.FileAttributes]::Directory -bor [IO.FileAttributes]::ReparsePoint)) {
                throw "Expected a regular inventory at '$manifest'."
            }
            $inventory = @(Read-LocalOverlay -Manifest $manifest)
            if ($isList) { Get-OmdOverlayList -Inventory $inventory }
            else { Invoke-OmdOverlayInit -Inventory $inventory -Id $operands[1] -Name $name }
        }
        'uninstall' {
            $flags = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
            foreach ($flag in $operands) {
                if ([Array]::IndexOf(@('--confirm', '--no-backup'), $flag) -lt 0) {
                    Write-OmdUsageError -Message "Unknown uninstall argument '$flag'."
                }
                if (-not $flags.Add($flag)) { Write-OmdUsageError -Message "Duplicate flag '$flag'." }
            }
            if ($flags.Contains('--no-backup')) {
                if (-not $flags.Contains('--confirm')) { Write-OmdUsageError -Message '--no-backup requires --confirm.' }
                Write-OmdUsageError -Message "--no-backup is not supported on Windows because uninstall preserves a verified PowerShell profile backup for safe rollback. Run 'omd uninstall --confirm' instead."
            }
            $chezmoi = Get-PathApplication -Name chezmoi
            $configured = (Invoke-NativeCommand -Executable $chezmoi.Source -Arguments ($configOption + @(
                'execute-template', '{{ .chezmoi.destDir }}'))).Stdout.TrimEnd("`r`n")
            if (-not $configured -or (ConvertTo-PathKey ([IO.Path]::GetFullPath($configured))) -cne
                (ConvertTo-PathKey ([IO.Path]::GetFullPath($HOME)))) {
                $direct = Join-Path $PSScriptRoot 'uninstall.ps1'
                throw "Chezmoi destination '$configured' differs from HOME '$HOME'. For an alternate destination, run '$direct' with -Destination and -ProfilePath. With -Apply, also pass -Config and -BackupRoot. Reuse the fixture's -RegistryPath and -StatePath."
            }
            $apply = @(if ($flags.Contains('--confirm')) { '-Apply'; '-Confirm:$false' })
            & $pwsh -NoProfile -File (Join-Path $PSScriptRoot 'uninstall.ps1') @childConfig -Destination $HOME @apply
            exit $LASTEXITCODE
        }
    }
    exit 0
} catch {
    Write-BootstrapFailure -Failure $_
    exit 1
}
