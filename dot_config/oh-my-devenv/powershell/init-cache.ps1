function Get-InitCacheDirectory {
    param([string]$LocalData)

    if (-not [IO.Path]::IsPathFullyQualified($LocalData)) { throw "Invalid local data directory '$LocalData'." }
    $directory = $LocalData
    foreach ($segment in 'oh-my-devenv', 'cache', 'powershell') {
        $directory = [IO.Path]::Combine($directory, $segment)
        try { $attributes = [IO.File]::GetAttributes($directory) }
        catch [IO.FileNotFoundException], [IO.DirectoryNotFoundException] { continue }
        if (-not ($attributes -band [IO.FileAttributes]::Directory) -or ($attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Expected a regular cache directory at '$directory'."
        }
    }
    $directory
}

function Get-InitCacheMarker {
    '# oh-my-devenv: cached by init-cache.ps1'
}

function Get-InitCacheHash {
    param([string]$Text)

    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($Text)))
}

function Read-InitCacheEntry {
    param([string]$Path)

    try { $attributes = [IO.File]::GetAttributes($Path) }
    catch [IO.FileNotFoundException], [IO.DirectoryNotFoundException] { return }
    if ($attributes -band ([IO.FileAttributes]::Directory -bor [IO.FileAttributes]::ReparsePoint)) {
        throw "Expected a regular cache file at '$Path'."
    }
    $encoding = [Text.UTF8Encoding]::new($false, $true)
    $header, $fingerprint, $body = $encoding.GetString([IO.File]::ReadAllBytes($Path)) -split "`n", 3
    if (-not [string]::Equals($header, (Get-InitCacheMarker), [StringComparison]::Ordinal) -or
        $fingerprint -cnotmatch '^# fingerprint: ([A-F0-9]{64}) ([A-F0-9]{64})$' -or
        [string]::IsNullOrWhiteSpace($body) -or $body.Contains("`r") -or (Get-InitCacheHash $body) -cne $Matches[2]) {
        throw "Unowned or damaged cache file '$Path'. Move it aside to restore caching."
    }
    try { $null = [scriptblock]::Create($body) }
    catch { throw "Invalid PowerShell in '$Path'. Move it aside to restore caching." }
    @{ Key = $Matches[1]; Body = $body }
}

function Get-OwnedInitCacheFile {
    param([string]$LocalData)

    $directory = Get-InitCacheDirectory $LocalData
    if ([IO.Directory]::Exists($directory)) {
        foreach ($path in [IO.Directory]::EnumerateFiles($directory, '*.ps1')) {
            try { if (Read-InitCacheEntry $path) { $path } }
            catch { Write-Warning $_.Exception.Message }
        }
    }
}

function Get-InitFileIdentity {
    param([IO.FileInfo]$File, [switch]$ExecutableAlias)

    $File.FullName
    $File.LastWriteTimeUtc.Ticks
    if ($File.LinkTarget) { $File = $File.ResolveLinkTarget($true) }
    elseif ($ExecutableAlias -and ($File.Attributes -band [IO.FileAttributes]::ReparsePoint) -and $File.Length -eq 0) {
        # App execution aliases expose neither the package version nor a .NET link target.
        if ($File.Name -ine 'oh-my-posh.exe') { throw "Unknown executable alias '$($File.FullName)'." }
        $packages = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey(
            'Software\Classes\Local Settings\Software\Microsoft\Windows\CurrentVersion\AppModel\Repository\Packages')
        try {
            $names = @($packages.GetSubKeyNames() -like 'ohmyposh.cli_*__96v55e8n804z4')
            if ($names.Count -ne 1) { throw "Cannot identify the registered package for '$($File.FullName)'." }
            $package = $packages.OpenSubKey($names[0])
            try { $File = [IO.FileInfo]::new([IO.Path]::Combine($package.GetValue('PackageRootFolder'), $File.Name)) }
            finally { $package.Dispose() }
        } finally { if ($packages) { $packages.Dispose() } }
    }
    $resolved = $File.FullName
    for ($parent = $File.Directory; $parent; $parent = $parent.Parent) {
        if (($parent.Attributes -band [IO.FileAttributes]::ReparsePoint) -and $parent.LinkTarget) {
            $resolved = [IO.Path]::Combine($parent.ResolveLinkTarget($true).FullName, [IO.Path]::GetRelativePath($parent.FullName, $resolved))
            break
        }
    }
    $resolved
    $File.LastWriteTimeUtc.Ticks
    $File.Length
}

function Get-MiseInitContext {
    # An inherited mise session can emit a deactivation script containing the parent's environment.
    # Use the generator for custom discovery or project settings. Leave their resolution to mise.
    $variables = [Environment]::GetEnvironmentVariables()
    foreach ($key in $variables.Keys) {
        if ($key -like '__MISE_*' -or ($key -like 'MISE_*' -and $key -notin @(
            'MISE_DATA_DIR', 'MISE_STATE_DIR', 'MISE_CACHE_DIR', 'MISE_CONFIG_DIR', 'MISE_OFFLINE'))) { return }
    }
    foreach ($path in $env:XDG_CONFIG_HOME, $env:MISE_CONFIG_DIR) {
        if ($path -and -not [IO.Path]::IsPathFullyQualified($path)) { return }
    }
    $configHome = $env:XDG_CONFIG_HOME ? $env:XDG_CONFIG_HOME : [IO.Path]::Combine($HOME, '.config')
    $globalConfig = $env:MISE_CONFIG_DIR ? $env:MISE_CONFIG_DIR : [IO.Path]::Combine($configHome, 'mise')
    $cwd = $ExecutionContext.SessionState.Path.CurrentFileSystemLocation.ProviderPath
    $root = [IO.Path]::GetPathRoot($cwd)
    if ([IO.Directory]::Exists([IO.Path]::Combine($root, 'etc', 'mise'))) { return }
    $parts = [Collections.Generic.List[string]]::new()
    for ($parent = [IO.DirectoryInfo]::new($cwd); $parent; $parent = $parent.Parent) {
        foreach ($base in $parent.FullName, ([IO.Path]::Combine($parent.FullName, '.config'))) {
            if (-not [IO.Directory]::Exists($base)) { continue }
            foreach ($pattern in 'mise*.toml', '.mise*.toml') {
                if ([IO.Directory]::GetFiles($base, $pattern).Count) { return }
            }
            foreach ($name in 'mise', '.mise') {
                $path = [IO.Path]::Combine($base, $name)
                if ($path -ine $globalConfig -and [IO.Directory]::Exists($path) -and
                    ([IO.Directory]::GetFiles($path, '*.toml').Count -or [IO.Directory]::Exists([IO.Path]::Combine($path, 'conf.d')))) { return }
            }
        }
    }
    if ([IO.Directory]::Exists($globalConfig)) {
        if ([IO.Directory]::Exists([IO.Path]::Combine($globalConfig, 'conf.d'))) { return }
        foreach ($path in [IO.Directory]::GetFiles($globalConfig, '*.toml') | Sort-Object) {
            if ([IO.Path]::GetFileName($path) -like 'miserc*') { return }
            $parts.AddRange([string[]]@(Get-InitFileIdentity $path))
            # Custom settings can point at other directories or enable session-scoped secrets.
            if ([IO.File]::ReadAllText($path) -imatch '(?m)env_cache|shims_dir|system_data_dir|^\s*cd\s*=|\{\{') { return }
        }
    }
    $parts.AddRange([string[]]@($cwd, $env:PATH, $globalConfig, $env:HOME, $env:USERPROFILE, $env:LOCALAPPDATA,
        $env:XDG_DATA_HOME, $env:MISE_DATA_DIR, [IO.Directory]::Exists([IO.Path]::Combine($root, 'usr/local/share/mise/shims'))))
    $parts -join "`0"
}

function Get-PoshDeviceFeatureState {
    param([IO.FileInfo]$Device)

    # The Windows store prefixes its Go gob payload with a little-endian length.
    $source = $Device.OpenRead()
    try {
        $reader = [IO.BinaryReader]::new($source)
        $size = $reader.ReadUInt32()
        if ($size -eq 0 -or $size -gt 10MB -or $size -gt $source.Length - 4) { return }
        $payload = [IO.MemoryStream]::new($reader.ReadBytes($size), $false)
    } finally { $source.Dispose() }

    # Read only the top-level map and entry fields. Other interface values are length-delimited.
    $reader = [IO.BinaryReader]::new($payload)
    function Read-GobUnsigned {
        $first = $reader.ReadByte()
        if ($first -lt 128) { return [uint64]$first }
        $count = 256 - $first
        if ($count -gt 8) { throw 'Invalid Oh My Posh cache integer.' }
        $value = [uint64]0
        for ($i = 0; $i -lt $count; $i++) { $value = ($value -shl 8) -bor $reader.ReadByte() }
        $value
    }
    function Read-GobType([ref]$FrameEnd) {
        do {
            if ($payload.Position -eq $FrameEnd.Value) {
                $length = Read-GobUnsigned
                if (!$length -or $length -gt $payload.Length - $payload.Position) { throw 'Invalid Oh My Posh cache frame.' }
                $FrameEnd.Value = $payload.Position + $length
            }
            $id = Read-GobUnsigned
            if ($payload.Position -gt $FrameEnd.Value) { throw 'Invalid Oh My Posh cache type.' }
            if (($id -band 1) -eq 0) { return $id } # Positive type ID starts a value.
            $payload.Position = $FrameEnd.Value     # Negative type ID declares a new type.
        } while ($payload.Position -lt $payload.Length)
        throw 'Missing Oh My Posh cache value.'
    }
    function Read-GobLength {
        $length = Read-GobUnsigned
        if ($length -gt $frameEnd - $payload.Position) { throw 'Invalid Oh My Posh cache field length.' }
        [int]$length
    }

    try {
        $length = Read-GobUnsigned
        if ($length -gt $payload.Length - $payload.Position) { return }
        $frameEnd = $payload.Position + $length
        $declaration = Read-GobUnsigned
        # Check the declared top-level map before interpreting any entries.
        if (($declaration -band 1) -eq 0 -or $reader.ReadByte() -ne 4 -or
            $reader.ReadByte() -ne 1 -or $reader.ReadByte() -ne 1) { return }
        $name = [Text.Encoding]::UTF8.GetString($reader.ReadBytes((Read-GobLength)))
        if ($name -cne 'Simple[*github.com/jandedobbeleer/oh-my-posh/src/cache.Entry[interface {}]]') { return }
        $payload.Position = $frameEnd
        if ((Read-GobType ([ref]$frameEnd)) -ne ($declaration + 1) -or (Read-GobUnsigned) -ne 0) { return }
        $entries = Read-GobUnsigned
        $features = @{}
        for ($i = 0; $i -lt $entries; $i++) {
            $key = [Text.Encoding]::UTF8.GetString($reader.ReadBytes((Read-GobLength)))
            $feature = $key -cin 'upgrade', 'notice'
            if ((Read-GobUnsigned) -ne 1) { return } # Entry.Value
            $typeName = [Text.Encoding]::UTF8.GetString($reader.ReadBytes((Read-GobLength)))
            if (!$typeName) { return }
            $type = Read-GobType ([ref]$frameEnd)
            $length = Read-GobLength
            if ($feature) {
                # The built-in bool has type ID 1 (wire ID 2) and a two-byte singleton value.
                if ($typeName -cne 'bool' -or $type -ne 2 -or $length -ne 2 -or $reader.ReadByte() -ne 0) { return }
                $value = $reader.ReadByte()
                if ($value -gt 1 -or $features.ContainsKey($key)) { return }
                $features[$key] = $value
            } else { $payload.Position += $length }
            if ((Read-GobUnsigned) -ne 1) { return } # Entry.Timestamp
            $null = Read-GobUnsigned
            if ((Read-GobUnsigned) -ne 1) { return } # Entry.TTL
            $ttl = Read-GobUnsigned
            if (($feature -and $ttl -ne 1) -or (Read-GobUnsigned) -ne 0) { return } # Feature TTL is -1.
        }
        if ($payload.Position -eq $payload.Length -and $frameEnd -eq $payload.Length) {
            "$($features['upgrade'])/$($features['notice'])"
        }
    } finally { $reader.Dispose() }
}

function Get-PoshInitCacheKey {
    param([string]$Key, [string]$Body)

    # The synchronous wrapper invokes the vendor's literal script path as its last command.
    $link = [regex]::Match($Body, "(?:^|;)\s*&\s*'(?<path>(?:[^']|'')*[\\/]init\.[^'\\/]+\.ps1)'\s*;?\s*\z")
    if (-not $link.Success) { return }
    $file = [IO.FileInfo]::new($link.Groups['path'].Value.Replace("''", "'"))
    if (-not $file.Exists) { return }
    # Device feature commands update this store without rewriting the adjacent init script.
    $device = [IO.FileInfo]::new([IO.Path]::Combine($file.DirectoryName, 'omp.cache'))
    if (-not $device.Exists -or ($device.Attributes -band [IO.FileAttributes]::ReparsePoint)) { return }
    $features = Get-PoshDeviceFeatureState $device
    if ($features) {
        Get-InitCacheHash (@($Key, $file.FullName, $file.Length, $file.LastWriteTimeUtc.Ticks, $features) -join "`0")
    }
}

function Get-ToolInitScript {
    [CmdletBinding()]
    param([string]$Executable, [string[]]$Arguments, [string]$Theme,
        [string]$LocalData = ($env:OH_MY_DEVENV_PROBE_CACHE_LOCAL_DATA ?? [Environment]::GetFolderPath('LocalApplicationData')))

    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    $name = [IO.Path]::GetFileNameWithoutExtension($Executable)
    $target = $null
    try {
        $context = switch ($name) {
            'mise' { Get-MiseInitContext }
            'zoxide' { "$env:_ZO_ECHO`0$env:_ZO_RESOLVE_SYMLINKS" }
            'oh-my-posh' { "$env:OMP_CACHE_DIR`0$env:LOCALAPPDATA`0$env:CURSOR_AGENT`0$env:TERM_PROGRAM`0$env:HOME`0$env:USERPROFILE" }
        }
        if ($null -ne $context) {
            $directory = Get-InitCacheDirectory $LocalData
            $target = [IO.Path]::Combine($directory, "$name.ps1")
            $parts = @($name; $Arguments; $context; Get-InitFileIdentity $Executable -ExecutableAlias; if ($Theme) { Get-InitFileIdentity $Theme })
            $key = Get-InitCacheHash ($parts -join "`0")
            $entry = Read-InitCacheEntry $target
            if ($entry) {
                $expected = if ($Theme) {
                    # Native init prunes expired Oh My Posh session files.
                    $age = [datetime]::UtcNow - [IO.File]::GetLastWriteTimeUtc($target)
                    if ($age -ge [timespan]::Zero -and $age -lt [timespan]::FromDays(1)) {
                        Get-PoshInitCacheKey $key $entry.Body
                    }
                } else { $key }
                if ($entry.Key -ceq $expected) {
                    # The original native generator completed successfully before its script ran.
                    $global:LASTEXITCODE = 0
                    return $entry.Body
                }
            }
        }
    } catch {
        Write-Warning "Skipping the $name init cache. $($_.Exception.Message)"
        $target = $null
    }

    $PSNativeCommandUseErrorActionPreference = $false
    $output = & $Executable @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$name $Arguments exited with code $LASTEXITCODE." }
    $body = ($output -join "`n").ReplaceLineEndings("`n")
    if ([string]::IsNullOrWhiteSpace($body)) { return }
    $null = [scriptblock]::Create($body)
    if (-not $target -or ($name -eq 'mise' -and $body.Contains('__MISE_ENV_CACHE_KEY'))) { return $body }
    $cached = $body
    if ($Theme) {
        $guid = '[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}'
        $assignment = [regex]('^\s*\$env:POSH_SESSION_ID\s*=\s*(["''])' + $guid + '\1(?=\s*[;\n])')
        if (-not $assignment.IsMatch($body)) { return $body }
        $cached = $assignment.Replace($body, '$$env:POSH_SESSION_ID = [guid]::NewGuid().ToString()', 1)
    }
    $temporary = $null
    try {
        if ($Theme) {
            $key = Get-PoshInitCacheKey $key $cached
            if (-not $key) { return $body }
        }
        $null = Get-InitCacheDirectory $LocalData
        [void][IO.Directory]::CreateDirectory($directory)
        $stage = [IO.Path]::Combine($directory, [IO.Path]::GetRandomFileName())
        $stream = [IO.File]::Open($stage, 'CreateNew', 'Write', 'None')
        $temporary = $stage
        try {
            $text = "$(Get-InitCacheMarker)`n# fingerprint: $key $(Get-InitCacheHash $cached)`n$cached"
            $stream.Write([Text.Encoding]::UTF8.GetBytes($text))
        } finally { $stream.Dispose() }
        $null = Get-InitCacheDirectory $LocalData
        $current = Read-InitCacheEntry $target
        if ((-not $entry -and -not $current) -or ($entry -and $current -and $current.Key -ceq $entry.Key -and $current.Body -ceq $entry.Body)) {
            [IO.File]::Move($temporary, $target, [bool]$current)
            $temporary = $null
        }
    } catch { Write-Warning "Could not save the $name init cache. $($_.Exception.Message)" }
    finally {
        if ($temporary) {
            try { $null = Get-InitCacheDirectory $LocalData; [IO.File]::Delete($temporary) }
            catch { Write-Warning $_.Exception.Message }
        }
    }
    # On misses the tool has already initialized this session (including Oh My Posh's session store).
    $body
}
