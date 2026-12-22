function Get-InitCacheDirectory {
    param([Parameter(Mandatory)][string]$LocalData)

    if (-not [IO.Path]::IsPathFullyQualified($LocalData)) { throw "Invalid local data directory '$LocalData'. Specify a fully qualified path and retry." }
    $directory = $LocalData
    foreach ($segment in 'oh-my-devenv', 'cache', 'powershell') {
        $directory = [IO.Path]::Combine($directory, $segment)
        try { $attributes = [IO.File]::GetAttributes($directory) }
        catch [IO.FileNotFoundException], [IO.DirectoryNotFoundException] { continue }
        if (-not ($attributes -band [IO.FileAttributes]::Directory) -or ($attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Expected a regular cache directory at '$directory'. Move it aside and retry."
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

    try {
        $attributes = [IO.File]::GetAttributes($Path)
        if ($attributes -band ([IO.FileAttributes]::Directory -bor [IO.FileAttributes]::ReparsePoint)) {
            throw "Expected a regular cache file at '$Path'. Move it aside and retry."
        }
        $bytes = [IO.File]::ReadAllBytes($Path)
        $encoding = [Text.UTF8Encoding]::new($false, $true)
        $header, $fingerprint, $body = $encoding.GetString($bytes) -split "`n", 3
    } catch [IO.FileNotFoundException], [IO.DirectoryNotFoundException] { return }
    catch [Text.DecoderFallbackException] { throw "Invalid UTF-8 in '$Path'. Move it aside and retry." }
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
    param([Parameter(Mandatory)][string]$LocalData)

    $directory = Get-InitCacheDirectory -LocalData $LocalData
    if ([IO.Directory]::Exists($directory)) {
        foreach ($path in [IO.Directory]::EnumerateFileSystemEntries($directory, '*.ps1')) {
            if (Read-InitCacheEntry -Path $path) { $path }
        }
    }
}

function Get-InitFileIdentity {
    param([IO.FileInfo]$File)

    $File.FullName
    $File.LastWriteTimeUtc.Ticks
    if ($File.LinkTarget) { $File = $File.ResolveLinkTarget($true) }
    elseif (($File.Attributes -band [IO.FileAttributes]::ReparsePoint) -and $File.Length -eq 0) {
        throw "Cannot identify the target of '$($File.FullName)'."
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
    # Admit a variable only when its value alone determines its effect on the activation script;
    # every admitted value is part of the key. Variables that select config files (other than
    # MISE_CONFIG_DIR, whose TOML files are hashed below), shim directories, or session state stay out.
    $allowedVariables = @(
        'MISE_DATA_DIR', 'MISE_STATE_DIR', 'MISE_CACHE_DIR', 'MISE_CONFIG_DIR', 'MISE_INSTALLS_DIR',
        'MISE_BASH_PATH', 'MISE_OFFLINE', 'MISE_GITHUB_ATTESTATIONS', 'MISE_AQUA_GITHUB_ATTESTATIONS'
    )
    foreach ($key in [Environment]::GetEnvironmentVariables().Keys) {
        if ($key -like '__MISE_*' -or ($key -like 'MISE_*' -and $key -notin $allowedVariables)) { return }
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
            $content = [IO.File]::ReadAllText($path)
            if ($content -imatch '(?m)env_cache|shims_dir|system_data_dir|^\s*cd\s*=|\{\{') { return }
            $parts.Add((Get-InitCacheHash $content))
        }
    }
    $parts.AddRange([string[]]@($cwd, $env:PATH, $globalConfig, $env:HOME, $env:USERPROFILE, $env:LOCALAPPDATA,
        $env:XDG_DATA_HOME, [IO.Directory]::Exists([IO.Path]::Combine($root, 'usr/local/share/mise/shims'))))
    foreach ($name in $allowedVariables) {
        $value = [Environment]::GetEnvironmentVariable($name)
        $parts.Add(($null -eq $value ? $name : "$name=$value"))
    }
    $parts -join "`0"
}

function Get-NativeToolInitScript {
    [CmdletBinding()]
    param([string]$Executable, [string[]]$Arguments = @())

    if ($IsWindows -and [IO.Path]::GetExtension($Executable) -ieq '.exe') {
        # Start directly so a shell-execute retry cannot mask the Windows launch error.
        $start = [Diagnostics.ProcessStartInfo]::new($Executable)
        $start.UseShellExecute = $false
        $start.RedirectStandardOutput = $true
        $start.RedirectStandardError = $true
        $start.StandardOutputEncoding = [Text.UTF8Encoding]::new($false)
        $start.StandardErrorEncoding = $start.StandardOutputEncoding
        $cwd = $ExecutionContext.SessionState.Path.CurrentFileSystemLocation.ProviderPath
        if ($cwd -and [IO.Directory]::Exists($cwd)) { $start.WorkingDirectory = $cwd }
        foreach ($argument in $Arguments) { $start.ArgumentList.Add($argument) }

        try { $process = [Diagnostics.Process]::Start($start) }
        catch [Management.Automation.MethodInvocationException] {
            $cause = $_.Exception.InnerException
            throw [InvalidOperationException]::new("Could not start '$Executable': $($cause.Message)", $cause)
        }
        try {
            $stdoutRead = $process.StandardOutput.ReadToEndAsync()
            $stderrRead = $process.StandardError.ReadToEndAsync()
            $process.WaitForExit()
            $exitCode = $process.ExitCode
            $global:LASTEXITCODE = $exitCode
            $stdout = $stdoutRead.GetAwaiter().GetResult()
            $stderr = $stderrRead.GetAwaiter().GetResult().Trim()
        } finally { $process.Dispose() }

        if ($exitCode -ne 0) {
            $message = "$([IO.Path]::GetFileNameWithoutExtension($Executable)) $Arguments exited with code $exitCode."
            if ($stderr) { $message += "`n$stderr" }
            throw $message
        }
        if ($stderr) { Write-Warning $stderr }
        return ($stdout -creplace '\r?\n\z', '').ReplaceLineEndings("`n")
    }

    $PSNativeCommandUseErrorActionPreference = $false
    $encoding = [Console]::OutputEncoding
    try {
        [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
        $output = & $Executable @Arguments
        if ($LASTEXITCODE -ne 0) { throw "$([IO.Path]::GetFileNameWithoutExtension($Executable)) $Arguments exited with code $LASTEXITCODE." }
        ($output -join "`n").ReplaceLineEndings("`n")
    } finally { [Console]::OutputEncoding = $encoding }
}

function Get-ToolInitScript {
    [CmdletBinding()]
    param([string]$Executable, [string[]]$Arguments, [Parameter(Mandatory)][string]$LocalData)

    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    $name = [IO.Path]::GetFileNameWithoutExtension($Executable)
    $target = $null
    try {
        $context = switch ($name) {
            'mise' { Get-MiseInitContext }
            'zoxide' { "$env:_ZO_ECHO`0$env:_ZO_RESOLVE_SYMLINKS" }
        }
        if ($null -ne $context) {
            $directory = Get-InitCacheDirectory $LocalData
            $target = [IO.Path]::Combine($directory, "$name.ps1")
            $parts = @($name; $Arguments; $context; Get-InitFileIdentity $Executable)
            $key = Get-InitCacheHash ($parts -join "`0")
            $entry = Read-InitCacheEntry $target
            if ($entry -and $entry.Key -ceq $key) {
                $global:LASTEXITCODE = 0
                return $entry.Body
            }
        }
    } catch {
        Write-Warning "Skipping the $name init cache. $($_.Exception.Message)"
        $target = $null
    }

    $body = Get-NativeToolInitScript -Executable $Executable -Arguments $Arguments
    if ([string]::IsNullOrWhiteSpace($body)) { return }
    $null = [scriptblock]::Create($body)
    if (-not $target -or ($name -eq 'mise' -and $body.Contains('__MISE_ENV_CACHE_KEY'))) { return $body }
    $temporary = $null
    try {
        $null = Get-InitCacheDirectory $LocalData
        [void][IO.Directory]::CreateDirectory($directory)
        $stage = [IO.Path]::Combine($directory, [IO.Path]::GetRandomFileName())
        $stream = [IO.File]::Open($stage, 'CreateNew', 'Write', 'None')
        $temporary = $stage
        try {
            $text = "$(Get-InitCacheMarker)`n# fingerprint: $key $(Get-InitCacheHash $body)`n$body"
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
    $body
}
