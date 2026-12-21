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
$help.Add('check', '  omd check [--format json]')
$help.Add('doctor', '  omd doctor')
$help.Add('overlay', "  omd overlay list`n  omd overlay init <id> [--name <stem>]`n  omd overlay import <dir|https-git-url> [--apply] [--commit <full-sha>]")
$help.Add('uninstall', '  omd uninstall [--confirm]')
$help.Add('restore', '  omd restore [<timestamp>] [--apply]')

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
    . (Join-Path $PSScriptRoot 'backup.ps1')
    $backup = Get-ConfiguredHookBackupRoot -Executable $chezmoi.Source -Config $config -Destination $destination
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
        if (-not (Test-LocalOverlayParent -Destination $HOME -RelativePath $RelativePath)) { return 'absent' }
        $allowSymlink = Test-LocalOverlayAllowsSymlink -Id $Overlay.Id -Sensitivity $Overlay.Sensitivity
        $isSecrets = $Overlay.Sensitivity -ceq 'secret'
        $isExact = $Overlay.Match -ceq 'exact'
        $entries = @($Target)
        if (-not $isExact) {
            $parent = [IO.Path]::GetDirectoryName($Target)
            if (-not [IO.Directory]::Exists($parent)) { return 'absent' }
            $pattern = [IO.Path]::GetFileName($Target)
            $entries = [IO.Directory]::EnumerateFileSystemEntries($parent)
        }
        $count = 0
        foreach ($entry in $entries) {
            if (-not $isExact -and [IO.Path]::GetFileName($entry) -notlike $pattern) { continue }
            $audit = Get-OverlayFileAudit -Path $entry -Secrets:$isSecrets -AllowSymlink:$allowSymlink
            if ($null -eq $audit) { continue }
            if ($audit.BroadGrant) { return 'unsafe' }
            [IO.File]::OpenRead($entry).Dispose()
            if ($isExact) { return 'present' }
            $count++
        }
        if ($count) { return "$count active" }
        'absent'
    } catch {
        'unsafe'
    }
}

function Read-OmdOverlayCounterpart {
    param([hashtable[]]$Inventory)

    $manifest = Join-Path $PSScriptRoot '../manifests/local-overlay-counterparts.tsv'
    $attributes = Get-FileAttribute -Path $manifest
    if ($null -eq $attributes -or ($attributes -band ([IO.FileAttributes]::Directory -bor [IO.FileAttributes]::ReparsePoint))) {
        throw "Expected a regular file at '$manifest'."
    }
    $platforms = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::Ordinal)
    foreach ($slot in $Inventory) { $platforms.Add($slot.Id, $slot.Platform) }
    # Preserve BOM, CR and NUL bytes so the exact ASCII format rejects them.
    $content = [Text.Encoding]::Latin1.GetString([IO.File]::ReadAllBytes($manifest))
    $rows = ($content -creplace '\n\z', '').Split("`n")
    if (-not $rows[0].Equals("unix_id`twindows_id", [StringComparison]::Ordinal) -or $rows.Count -lt 2) {
        throw "Expected the overlay counterpart header and pairs in '$manifest'."
    }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $hints = @{}
    for ($i = 1; $i -lt $rows.Count; $i++) {
        $fields = $rows[$i].Split([char]9)
        if ($fields.Count -ne 2 -or -not $platforms.ContainsKey($fields[0]) -or
            -not $platforms.ContainsKey($fields[1]) -or $platforms[$fields[0]] -cne 'unix' -or
            $platforms[$fields[1]] -cne 'windows' -or -not $seen.Add($rows[$i])) {
            throw "${manifest}:$($i + 1): expected a unique Unix and Windows overlay pair."
        }
        if (-not $hints.ContainsKey($fields[0])) { $hints[$fields[0]] = @() }
        $hints[$fields[0]] += $fields[1]
    }
    $hints
}

function Get-OmdOverlayList {
    param([hashtable[]]$Inventory)

    $hints = Read-OmdOverlayCounterpart -Inventory $Inventory
    "id`tplatform`tmatch`ttarget`texample`tstate"
    foreach ($overlay in $Inventory) {
        $relative = Expand-LocalOverlayLocation -Location $overlay.Location
        $target = Join-Path $HOME $relative
        $state = if ($overlay.Platform -cin @('both', 'windows')) {
            Get-OmdOverlayState -Overlay $overlay -RelativePath $relative -Target $target
        } else {
            $hint = if ($hints[$overlay.Id]) { ". Try $($hints[$overlay.Id] -join ', ')." }
            "unavailable ($($overlay.Platform))$hint"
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

    $hints = Read-OmdOverlayCounterpart -Inventory $Inventory
    $overlay = $Inventory | Where-Object { $_.Id.Equals($Id, [StringComparison]::Ordinal) }
    if (-not $overlay) {
        $ids = ($Inventory | Where-Object { $_.Platform -cin @('both', 'windows') } | ForEach-Object { $_.Id }) -join ', '
        Write-OmdUsageError -Message "Unknown overlay '$Id'. Windows IDs: $ids"
    }
    if ($overlay.Platform -cnotin @('both', 'windows')) {
        $hint = if ($hints[$Id]) { " Try $($hints[$Id] -join ', ')." }
        Write-OmdUsageError -Message "Overlay '$Id' is unavailable on Windows ($($overlay.Platform) only).$hint"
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
        $security = if ($overlay.Sensitivity -ceq 'secret') { Get-OmdSecretsSecurity }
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

function Get-OmdConfiguredDestination {
    $chezmoi = Get-PathApplication -Name chezmoi
    (Invoke-NativeCommand -Executable $chezmoi.Source -Arguments ($configOption + @(
        'execute-template', '{{ .chezmoi.destDir }}'))).Stdout.TrimEnd("`r`n")
}

function Get-OmdMissingDirectory {
    param([string]$Path)

    $current = [IO.Path]::GetPathRoot($Path)
    $attributes = Get-FileAttribute -Path $current
    if (-not ($attributes -band [IO.FileAttributes]::Directory) -or ($attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Expected a non-linked directory at '$current'."
    }
    $parts = $Path.Substring($current.Length).Split([IO.Path]::DirectorySeparatorChar, [StringSplitOptions]::RemoveEmptyEntries)
    foreach ($part in $parts) {
        $parent = $current
        $current = [IO.Path]::Combine($parent, $part)
        $attributes = Get-FileAttribute -Path $current
        if ($null -eq $attributes) {
            $current
        } elseif (-not ($attributes -band [IO.FileAttributes]::Directory) -or ($attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Expected a non-linked directory at '$current'."
        } elseif (-not [IO.Directory]::GetFileSystemEntries($parent, $part).Length) {
            # An NTFS short-name alias can bypass a protected path comparison.
            throw "Use the actual directory name in '$current'."
        }
    }
}

function Get-OmdSnapshotFile {
    param([string]$Directory, [string[]]$Parts = @(), [string]$Snapshot = $Directory)

    foreach ($path in [IO.Directory]::EnumerateFileSystemEntries($Directory)) {
        $name = [IO.Path]::GetFileName($path)
        $attributes = Get-FileAttribute -Path $path
        if ($null -eq $attributes -or ($attributes -band ([IO.FileAttributes]::ReparsePoint -bor [IO.FileAttributes]::Device))) {
            throw "Unsafe snapshot entry '$path'."
        }
        $isDirectory = $attributes -band [IO.FileAttributes]::Directory
        $components = $Parts + $name
        if ($Parts.Count -lt 2) {
            $validScaffold = if ($Parts.Count -eq 0) { $name -ceq 'drives' } else { $name -cmatch '\A[A-Za-z]\z' }
            if (-not ($isDirectory -and $validScaffold)) { throw "Unexpected snapshot entry '$path'." }
        } else {
            if ($name -match '[/\\]|\A(CONIN\$|CONOUT\$)(?: |\.|\z)' -or
                $name -match '\A(CON|PRN|AUX|NUL|COM[1-9¹²³]|LPT[1-9¹²³]) +\.') {
                throw "Invalid Windows path component '$name' in '$path'."
            }
            $target = $components[1].ToUpperInvariant() + ':\' + ($components[2..($components.Count - 1)] -join '\')
            # Validate using the same component rules as the backup writer.
            $null = Get-BackupPath -Path $target -RunDirectory $Snapshot
        }
        if ($isDirectory) {
            Get-OmdSnapshotFile -Directory $path -Parts $components -Snapshot $Snapshot
        } else {
            [pscustomobject]@{ Source = $path; Target = $target }
        }
    }
}

function Get-OmdRestorePlan {
    param([object[]]$Files, [string]$HomePath, [string]$ProfilePath, [string]$BackupRoot, [hashtable[]]$Inventory)

    $comparison = [StringComparison]::OrdinalIgnoreCase
    $separator = [IO.Path]::DirectorySeparatorChar
    $homePrefix = $HomePath.TrimEnd($separator) + $separator
    $backupPrefix = $BackupRoot.TrimEnd($separator) + $separator
    $targets = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $requiredDirectories = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($file in $Files) {
        $target = [IO.Path]::GetFullPath($file.Target)
        if ($target.StartsWith($homePrefix, $comparison)) {
            $relative = $target.Substring($homePrefix.Length)
            for ($prefix = $relative; $prefix; $prefix = [IO.Path]::GetDirectoryName($prefix)) {
                if (Test-LocalOverlay -RelativePath $prefix -Overlays $Inventory) {
                    throw "Snapshot target '$target' overlaps a user-owned overlay at '$prefix'."
                }
            }
            $target = [IO.Path]::Combine($HomePath, $relative)
        } elseif ($target.Equals($ProfilePath, $comparison)) {
            $target = $ProfilePath
        } else {
            throw "Snapshot target is outside HOME and is not the current PowerShell profile: '$target'."
        }
        if ($target.Equals($BackupRoot, $comparison) -or $target.StartsWith($backupPrefix, $comparison)) {
            throw "Snapshot target overlaps the first-run backup root: '$target'."
        }
        if (-not $targets.Add($target)) { throw "Duplicate snapshot target '$target'." }
        if ($requiredDirectories.Contains($target)) {
            throw "Snapshot target '$target' is also a required directory."
        }
        $parent = [IO.Path]::GetDirectoryName($target)
        for ($directory = $parent; $directory; $directory = [IO.Path]::GetDirectoryName($directory)) {
            if ($targets.Contains($directory)) {
                throw "Snapshot target '$directory' is also a required directory."
            }
            $null = $requiredDirectories.Add($directory)
        }
        $null = @(Get-OmdMissingDirectory -Path $parent)
        $sourceLength = [IO.FileInfo]::new($file.Source).Length
        $sourceHash = (Get-FileHash -LiteralPath $file.Source -Algorithm SHA256).Hash
        $attributes = Get-FileAttribute -Path $target
        $action = if ($null -eq $attributes) {
            'restore'
        } elseif (-not ($attributes -band ([IO.FileAttributes]::Directory -bor [IO.FileAttributes]::ReparsePoint -bor [IO.FileAttributes]::Device)) -and
            [IO.FileInfo]::new($target).Length -eq $sourceLength -and
            (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash -ceq $sourceHash) {
            'unchanged'
        } else { 'conflict' }
        [pscustomobject]@{ Source = $file.Source; Target = $target; Length = $sourceLength; Hash = $sourceHash; Action = $action }
    }
}

function Write-OmdPlannedFile {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'The dispatcher requires --apply and validates the complete plan before writing.')]
    param([pscustomobject]$Entry)

    $parent = [IO.Path]::GetDirectoryName($Entry.Target)
    foreach ($directory in @(Get-OmdMissingDirectory -Path $parent)) {
        $null = @(Get-OmdMissingDirectory -Path ([IO.Path]::GetDirectoryName($directory)))
        $null = [IO.Directory]::CreateDirectory($directory)
        if (@(Get-OmdMissingDirectory -Path $directory).Count) { throw "Directory disappeared: '$directory'." }
    }
    if (@(Get-OmdMissingDirectory -Path $parent).Count) { throw "Directory disappeared: '$parent'." }
    if ($null -ne (Get-FileAttribute -Path $Entry.Target)) { throw "Target appeared: '$($Entry.Target)'." }
    $attributes = Get-FileAttribute -Path $Entry.Source
    if ($null -eq $attributes -or ($attributes -band ([IO.FileAttributes]::Directory -bor [IO.FileAttributes]::ReparsePoint))) {
        throw "Source file changed: '$($Entry.Source)'."
    }
    $staged = Join-Path $parent ('.omd-restore-' + [Guid]::NewGuid().ToString('N'))
    $inputFile = [IO.File]::Open($Entry.Source, 'Open', 'Read', 'Read')
    try {
        $outputFile = [IO.File]::Open($staged, 'CreateNew', 'Write', 'None')
        try {
            try { $inputFile.CopyTo($outputFile) }
            finally { $outputFile.Dispose() }
            if ([IO.FileInfo]::new($staged).Length -ne $Entry.Length -or
                (Get-FileHash -LiteralPath $staged -Algorithm SHA256).Hash -cne $Entry.Hash) {
                throw "Staged bytes did not verify for '$($Entry.Target)'."
            }
            if (@(Get-OmdMissingDirectory -Path $parent).Count) { throw "Directory disappeared: '$parent'." }
            # The verified file and target are on the same filesystem. Move
            # publishes the complete file and fails if the target exists.
            [IO.File]::Move($staged, $Entry.Target)
        } finally { [IO.File]::Delete($staged) }
    } finally { $inputFile.Dispose() }
}

function Invoke-OmdRestore {
    param([string[]]$Operand)

    $timestampPattern = '\A[0-9]{8}T[0-9]{9}Z-[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\z'
    if ($Operand.Count -eq 1 -and [Array]::IndexOf(@('-h', '--help'), $Operand[0]) -ge 0) {
        Get-OmdUsage -Topic restore
        exit 0
    }
    $stamp = ''
    $apply = $false
    foreach ($argument in $Operand) {
        if ($argument.Equals('--apply', [StringComparison]::Ordinal)) {
            if ($apply) { Write-OmdUsageError -Message "Duplicate flag '$argument'." }
            $apply = $true
        } elseif (-not $stamp -and $argument -cmatch $timestampPattern) {
            $stamp = $argument
        } else {
            Write-OmdUsageError -Message "Invalid restore argument '$argument'. Use a timestamp in YYYYMMDDTHHmmssfffZ-<guid> format."
        }
    }
    $homePath = [IO.Path]::GetFullPath($HOME)
    if ($config) {
        $configured = Get-OmdConfiguredDestination
        if (-not $configured -or (ConvertTo-PathKey ([IO.Path]::GetFullPath($configured))) -cne (ConvertTo-PathKey $homePath)) {
            throw "Chezmoi destination '$configured' differs from HOME '$homePath'."
        }
    }
    . (Join-Path $PSScriptRoot 'backup.ps1')
    $chezmoi = Get-PathApplication -Name chezmoi
    $backupRoot = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath(
        (Get-ConfiguredHookBackupRoot -Executable $chezmoi.Source -Config $config -Destination $HOME)))
    $missing = @(Get-OmdMissingDirectory -Path $backupRoot)
    [string[]]$snapshots = if (-not $missing.Count) {
        if ($stamp) { $stamp }
        else {
            foreach ($entry in [IO.Directory]::EnumerateFileSystemEntries($backupRoot)) {
                $name = [IO.Path]::GetFileName($entry)
                if ($name -cmatch $timestampPattern) { $name }
            }
        }
    }
    if (-not $snapshots) {
        "No first-run backups found at '$backupRoot'."
        if ($stamp -or $apply) { exit 1 }
        exit 0
    }
    [Array]::Sort($snapshots, [StringComparer]::Ordinal)
    $hookProfile = Get-HookProfilePath -Destination $HOME -HomeDirectory $HOME
    # The backup format stores local drive paths only.
    $profilePath = if ($hookProfile -cmatch '\A[A-Za-z]:[\\/]') {
        [IO.Path]::GetFullPath($hookProfile)
    }
    foreach ($name in $snapshots) {
        $snapshot = Join-Path $backupRoot $name
        if (@(Get-OmdMissingDirectory -Path $snapshot).Count) { throw "Snapshot directory does not exist: '$snapshot'." }
    }
    if ($snapshots.Count -gt 1) {
        foreach ($name in $snapshots) {
            $entries = @(Get-OmdSnapshotFile -Directory (Join-Path $backupRoot $name))
            $profileOnly = $entries.Count -gt 0 -and -not @($entries | Where-Object {
                -not $_.Target.Equals($profilePath, [StringComparison]::OrdinalIgnoreCase)
            }).Count
            $description = if ($profileOnly) { ', profile-only' } else { '' }
            "$name ($($entries.Count) files$description)"
        }
        'Pass an explicit timestamp to select a first-run backup.'
        if ($apply) { exit 2 }
        exit 0
    }
    $snapshot = Join-Path $backupRoot $snapshots[0]
    $files = @(Get-OmdSnapshotFile -Directory $snapshot)
    if (-not $files.Count) { throw "No regular files in snapshot '$snapshot'." }
    . (Join-Path $PSScriptRoot 'local-overlays.ps1')
    $manifest = Join-Path $root 'bootstrap/manifests/local-overlays.tsv'
    if ((Get-FileAttribute -Path $manifest) -band ([IO.FileAttributes]::Directory -bor [IO.FileAttributes]::ReparsePoint)) {
        throw "Expected a regular inventory at '$manifest'."
    }
    $inventory = @(Read-LocalOverlay -Manifest $manifest)
    $plan = @(Get-OmdRestorePlan -Files $files -HomePath $homePath -ProfilePath $profilePath -BackupRoot $backupRoot -Inventory $inventory)
    $counts = @{ restore = 0; unchanged = 0; conflict = 0 }
    "Snapshot $($snapshots[0])"
    foreach ($entry in $plan) {
        $counts[$entry.Action]++
        $action = $entry.Action
        if ($apply -and $action -ceq 'restore') {
            Write-OmdPlannedFile -Entry $entry
            $action = 'restored'
        }
        "  $action '$($entry.Target)'"
    }
    if ($apply) {
        "Summary: restored=$($counts.restore) unchanged=$($counts.unchanged) conflict=$($counts.conflict)"
        if ($counts.conflict) { exit 1 }
    } else {
        "Summary: restore=$($counts.restore) unchanged=$($counts.unchanged) conflict=$($counts.conflict)"
        $direct = [Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent(
            (Join-Path $PSScriptRoot 'omd.ps1'))
        $previewConfig = if ($config) {
            " --config '$([Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent($config))'"
        } else { '' }
        "After review, run: pwsh -NoProfile -File '$direct'$previewConfig restore $($snapshots[0]) --apply"
    }
    exit 0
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
            & $chezmoi.Source @configOption "--source=$root" update
            exit $LASTEXITCODE
        }
        'doctor' {
            if ($operands.Count) { Write-OmdUsageError -Message 'doctor takes no arguments.' }
            $skill = Join-Path $root '.agents/skills/devenv-doctor/SKILL.md'
            if (-not [IO.File]::Exists($skill) -or
                ([IO.File]::GetAttributes($skill) -band [IO.FileAttributes]::ReparsePoint)) {
                throw "Expected a regular skill file at '$skill'."
            }
            $bytes = [IO.File]::ReadAllBytes($skill)
            [Console]::OpenStandardOutput().Write($bytes, 0, $bytes.Length)
        }
        'check' {
            if ($operands.Count -and ($operands.Count -ne 2 -or $operands[0] -cne '--format' -or $operands[1] -cne 'json')) {
                Write-OmdUsageError -Message 'Expected check [--format json].'
            }
            . (Join-Path $PSScriptRoot 'backup.ps1')
            $callerPath = $env:PATH
            try {
                Update-HookPath -Managed
                $chezmoi = Get-PathApplication -Name chezmoi
            } finally {
                $env:PATH = $callerPath
            }
            $scriptEnv = Get-ConfiguredScriptEnvironment -Executable $chezmoi.Source -Config $config
            try {
                $context = (Invoke-NativeCommand -Executable $chezmoi.Source -Arguments ($configOption + @(
                    "--source=$root", 'execute-template',
                    '{{ list .chezmoi.destDir .chezmoi.configFile (includeTemplate "check-selection" .) | mustToJson }}'
                ))).Stdout
            } catch {
                if ($operands.Count) { throw }
                Write-BootstrapFailure -Failure $_
                Write-LogSummaryFailed -Message 'Checks failed.' -Counts '1 failed check'
                $targetOptions = @("--source=$root") + $configOption | ForEach-Object {
                    "'$([Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent($_))'"
                }
                $targetArgs = $targetOptions -join ' '
                Write-LogNext -Message 'For a reported boolean, set it with the first command, then apply with the second.'
                Write-LogNext -Message "chezmoi edit-config $targetArgs"
                Write-LogNext -Message "chezmoi apply $targetArgs"
                Write-LogNext -Message "If the config is missing, run chezmoi init $targetArgs."
                Write-LogNext -Message "Save a private config copy before using 'chezmoi init' as described in docs/03-maintenance.md#release--rollout."
                Write-LogNext -Message 'Re-run the environment check after repairing.'
                exit 1
            }
            $destination, $configPath, $selection = ConvertFrom-Json -InputObject $context
            $checkArguments = @('-NoProfile', '-File', (Join-Path $PSScriptRoot 'check.ps1'),
                '-Destination', $destination, '-Config', $configPath, '-EffectiveSelection', $selection)
            if ($operands.Count) { $checkArguments += @('-Format', 'Json') }
            $result = Invoke-NativeCommand -Executable $pwsh -Arguments $checkArguments -Environment $scriptEnv -Live -AllowFailure
            exit $result.ExitCode
        }
        'overlay' {
            if (-not $operands.Count -or [Array]::IndexOf(@('list', 'init', 'import'), $operands[0]) -lt 0) {
                Write-OmdUsageError -Message 'Expected overlay list, init, or import.'
            }
            $isList = $operands[0].Equals('list', [StringComparison]::Ordinal)
            $name = ''
            if ($isList) {
                if ($operands.Count -ne 1) { Write-OmdUsageError -Message 'overlay list takes no arguments.' }
            } elseif ($operands[0] -ceq 'init') {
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
            elseif ($operands[0] -ceq 'import') {
                . (Join-Path $PSScriptRoot 'overlay-import.ps1')
                Invoke-OmdOverlayImport -Operand $operands -Inventory $inventory
            }
            else { Invoke-OmdOverlayInit -Inventory $inventory -Id $operands[1] -Name $name }
        }
        'restore' { Invoke-OmdRestore -Operand $operands }
        'uninstall' {
            $flags = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
            foreach ($flag in $operands) {
                if ([Array]::IndexOf(@('--confirm', '--no-backup'), $flag) -lt 0) {
                    Write-OmdUsageError -Message "Unknown uninstall argument '$flag'."
                }
                if (-not $flags.Add($flag)) { Write-OmdUsageError -Message "Duplicate flag '$flag'." }
            }
            if ($flags.Contains('--no-backup')) {
                Write-OmdUsageError -Message "--no-backup is not supported on Windows because uninstall preserves a verified PowerShell profile backup for safe rollback. Run 'omd uninstall --confirm' instead."
            }
            $configured = Get-OmdConfiguredDestination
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
