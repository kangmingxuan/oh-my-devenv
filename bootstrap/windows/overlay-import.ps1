#Requires -Version 7.6
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Invoke-OmdPackGit {
    param([string[]]$Arguments, [string]$OutputPath)

    # Keep blob output binary. Never inherit Git settings or check out a tree.
    $start = [Diagnostics.ProcessStartInfo]::new((Get-PathApplication -Name git).Source)
    $start.WorkingDirectory = $scratch
    $start.UseShellExecute = $false
    $start.RedirectStandardOutput = $true
    $start.StandardOutputEncoding = [Text.Encoding]::UTF8
    $start.Environment.Clear()
    foreach ($key in 'SystemRoot', 'PATH', 'TEMP', 'TMP', 'ComSpec', 'PATHEXT', 'SystemDrive', 'WINDIR', 'ProgramData',
        'HTTPS_PROXY', 'https_proxy', 'ALL_PROXY', 'all_proxy', 'NO_PROXY', 'no_proxy',
        'GIT_SSL_CAINFO', 'GIT_SSL_CAPATH', 'SSL_CERT_FILE', 'SSL_CERT_DIR', 'CURL_CA_BUNDLE') {
        $value = [Environment]::GetEnvironmentVariable($key)
        if ($value) { $start.Environment[$key] = $value }
    }
    $start.Environment['HOME'] = $scratch
    $start.Environment['USERPROFILE'] = $scratch
    $start.Environment['GIT_CONFIG_NOSYSTEM'] = '1'
    $start.Environment['GIT_CONFIG_GLOBAL'] = Join-Path $scratch 'empty-config'
    $start.Environment['GIT_ALLOW_PROTOCOL'] = 'https'
    $start.Environment['GIT_CEILING_DIRECTORIES'] = [IO.Path]::GetDirectoryName($scratch)
    $start.Environment['GIT_TERMINAL_PROMPT'] = '0'
    if ($IsWindows -and -not $start.Environment['GIT_SSL_CAINFO'] -and -not $start.Environment['GIT_SSL_CAPATH']) {
        $start.ArgumentList.Add('-c')
        $start.ArgumentList.Add('http.sslBackend=schannel')
    }
    foreach ($item in @('-c', "core.hooksPath=$(Join-Path $scratch 'no-hooks')", '-c', 'http.followRedirects=false',
        '-c', 'fetch.fsckObjects=true') + $Arguments) {
        $start.ArgumentList.Add($item)
    }
    $process = [Diagnostics.Process]::Start($start)
    try {
        if ($OutputPath) {
            $stream = [IO.File]::Open($OutputPath, 'CreateNew', 'Write', 'None')
            try { $process.StandardOutput.BaseStream.CopyTo($stream) }
            finally { $stream.Dispose() }
        } else {
            $process.StandardOutput.ReadToEnd()
        }
        $process.WaitForExit()
        if ($process.ExitCode -ne 0) { throw "Pack Git operation failed (exit $($process.ExitCode)). Check the repository and preview again." }
    } finally { $process.Dispose() }
}

function Get-OmdRemoteEntry {
    param([string]$Head)

    $tree = Invoke-OmdPackGit -Arguments @('--git-dir=repo', 'ls-tree', '-r', '-t', '-z', $Head)
    foreach ($record in $tree.Split([char]0, [StringSplitOptions]::RemoveEmptyEntries)) {
        $metadata, $path = $record -split "`t", 2
        $mode, $type, $oid = $metadata.Split(' ')
        $kind = switch ("$mode $type") {
            '040000 tree' { 'tree' }
            '100644 blob' { 'blob' }
            '100755 blob' { 'blob' }
            default { 'invalid' }
        }
        [pscustomobject]@{ Path = $path; Kind = $kind; Source = $oid }
    }
}

function Get-OmdLocalEntry {
    param([string]$Directory, [string]$Prefix = '')

    foreach ($file in [IO.Directory]::EnumerateFileSystemEntries($Directory)) {
        $path = $Prefix + [IO.Path]::GetFileName($file)
        $attributes = Get-FileAttribute -Path $file
        $kind = if ($null -eq $attributes -or ($attributes -band ([IO.FileAttributes]::ReparsePoint -bor [IO.FileAttributes]::Device))) {
            'invalid'
        } elseif ($attributes -band [IO.FileAttributes]::Directory) { 'tree' }
        else { 'blob' }
        [pscustomobject]@{ Path = $path; Kind = $kind; Source = $file }
        if (-not $Prefix -and $kind -ceq 'tree') { Get-OmdLocalEntry -Directory $file -Prefix "$path/" }
    }
}

function Get-OmdImportEntry {
    param([pscustomobject]$Entry, [hashtable[]]$Inventory, [string]$Snapshot, [ref]$Destination)

    $id, $leaf = $Entry.Path -split '/', 2
    $overlay = $Inventory | Where-Object { $_.Id.Equals($id, [StringComparison]::Ordinal) }
    if (-not $overlay) { throw 'Unknown slot.' }
    $relative = Expand-LocalOverlayLocation -Location $overlay.Location
    $Destination.Value = Join-Path $HOME $relative
    if ($overlay.Sensitivity -ceq 'secret') { throw "Provision '$id' separately with overlay init and a secret manager." }
    if ($overlay.Platform -cnotin @('both', 'windows')) { throw 'Unavailable on Windows.' }
    if ($overlay.Match -ceq 'glob') {
        $pattern = $relative.Split('/')[-1]
        if ($pattern -cnotmatch '\A\*(\.[A-Za-z0-9._-]+)?\z') { throw "Unsupported pattern '$pattern'." }
        if ($null -eq $leaf -and $Entry.Kind -ceq 'tree') {
            $directories.Add($id)
            return
        }
        if (-not $leaf -or $leaf -cnotmatch '\A[A-Za-z0-9][A-Za-z0-9._-]*\z' -or $leaf.Contains('..') -or
            -not $leaf.EndsWith($pattern.Substring(1), [StringComparison]::Ordinal)) {
            throw "Expected a safe leaf matching '$pattern'."
        }
        $relative = $relative.Substring(0, $relative.Length - $pattern.Length) + $leaf
    } elseif ($null -ne $leaf) { throw 'Expected a root file.' }
    $target = [IO.Path]::GetFullPath((Join-Path $HOME $relative))
    $Destination.Value = $target
    if ($Entry.Kind -cne 'blob') { throw 'Expected a regular file.' }
    foreach ($part in $relative.Split('/')) {
        if ($part -cnotmatch '\A[A-Za-z0-9._-]+\z' -or $part.EndsWith('.') -or
            $part -match '\A(CON|PRN|AUX|NUL|COM[0-9]|LPT[0-9])(\.|\z)') { throw "Unsafe overlay path '$relative'." }
    }
    $null = @(Get-OmdOverlayParent -RelativePath $relative)
    $null = @(Get-OmdMissingDirectory -Path ([IO.Path]::GetDirectoryName($target)))
    $separator = [IO.Path]::DirectorySeparatorChar
    foreach ($previous in $plan) {
        if (($target + $separator).StartsWith($previous.Target + $separator, [StringComparison]::OrdinalIgnoreCase) -or
            ($previous.Target + $separator).StartsWith($target + $separator, [StringComparison]::OrdinalIgnoreCase)) {
            throw "Duplicate or overlapping target '$target'."
        }
    }
    $attributes = Get-FileAttribute -Path $target
    $action = if ($null -eq $attributes) { 'create' }
    elseif ($attributes -band ([IO.FileAttributes]::Directory -bor [IO.FileAttributes]::ReparsePoint -bor [IO.FileAttributes]::Device)) {
        throw "Unsafe target '$target'."
    } else { 'conflict-skip' }
    if ($remote) {
        Invoke-OmdPackGit -Arguments @('--git-dir=repo', 'cat-file', 'blob', $Entry.Source) -OutputPath $Snapshot
    } else {
        $attributes = Get-FileAttribute -Path $Entry.Source
        if ($null -eq $attributes -or ($attributes -band ([IO.FileAttributes]::ReparsePoint -bor [IO.FileAttributes]::Directory -bor [IO.FileAttributes]::Device))) {
            throw 'Pack file changed.'
        }
        [IO.File]::Copy($Entry.Source, $Snapshot)
    }
    [pscustomobject]@{
        Id = $id
        Path = $Entry.Path
        Target = $target
        Source = $Snapshot
        Length = [IO.FileInfo]::new($Snapshot).Length
        Hash = (Get-FileHash -LiteralPath $Snapshot -Algorithm SHA256).Hash
        Action = $action
    }
}

function Invoke-OmdOverlayImport {
    param([string[]]$Operand, [hashtable[]]$Inventory)

    if ($Operand.Count -lt 2 -or -not $Operand[1] -or $Operand[1].StartsWith('-')) {
        Write-OmdUsageError -Message 'Expected a pack directory or HTTPS Git URL.'
    }
    $pack = $Operand[1]
    $apply = $false
    $commit = ''
    for ($i = 2; $i -lt $Operand.Count; $i++) {
        if ($Operand[$i] -ceq '--apply' -and -not $apply) { $apply = $true }
        elseif ($Operand[$i] -ceq '--commit' -and -not $commit) {
            $i++
            if ($i -ge $Operand.Count -or $Operand[$i] -cnotmatch '\A[0-9a-fA-F]{40}\z') {
                Write-OmdUsageError -Message 'Expected --commit <40-hex SHA>. Preview again.'
            }
            $commit = $Operand[$i].ToLowerInvariant()
        } else { Write-OmdUsageError -Message 'Unexpected or duplicate overlay import argument.' }
    }
    $remote = $pack -cmatch '\Ahttps://([A-Za-z0-9][A-Za-z0-9.-]*|\[[0-9a-fA-F:.]*:[0-9a-fA-F:.]+\])(:[0-9]+)?/([A-Za-z0-9._~/-]|%[0-9a-fA-F]{2})+\z'
    if ($remote) {
        if ($apply -and -not $commit) { Write-OmdUsageError -Message 'Remote apply requires --commit <40-hex SHA>. Preview again.' }
    } else {
        if ($commit -or ($pack -creplace '\A[A-Za-z]:[\\/]', '') -match ':' -or $pack -match '\A[\\/]{2}') {
            Write-OmdUsageError -Message 'Use a local directory or a credential-free HTTPS Git URL without a query or fragment. Only HTTPS accepts --commit.'
        }
        $pack = [IO.Path]::GetFullPath($pack, $PWD.ProviderPath)
        if (@(Get-OmdMissingDirectory -Path $pack).Count) { throw 'Expected a non-linked local pack directory.' }
    }
    'Review before applying. Imported overlays may contain executable configuration.'
    $scratch = [IO.Directory]::CreateTempSubdirectory('omd-import-').FullName
    try {
        if ($remote) {
            $null = Invoke-OmdPackGit -Arguments @('clone', '--quiet', '--bare', '--depth=1', '--no-tags',
                '--no-recurse-submodules', '--template=', '--', $pack, 'repo')
            $head = (Invoke-OmdPackGit -Arguments @('--git-dir=repo', 'rev-parse', '--verify', 'HEAD^{commit}')).Trim()
            if ($head -cnotmatch '\A[0-9a-f]{40}\z') { throw 'Expected a 40-hex pack HEAD.' }
            "HEAD $head"
            if ($commit -and $head -cne $commit) { throw 'Pack HEAD differs from --commit. Preview again.' }
            $entries = @(Get-OmdRemoteEntry -Head $head)
        } else { $entries = @(Get-OmdLocalEntry -Directory $pack) }
        $plan = [Collections.Generic.List[object]]::new()
        $directories = [Collections.Generic.List[string]]::new()
        $invalid = $false
        $entryIndex = 0
        foreach ($entry in $entries) {
            $entryIndex++
            $destination = '-'
            try {
                $item = Get-OmdImportEntry -Entry $entry -Inventory $Inventory -Snapshot (Join-Path $scratch $entryIndex) -Destination ([ref]$destination)
                if ($item) {
                    $plan.Add($item)
                    "$($item.Action)`t$($item.Path)`t$($item.Target)"
                }
            } catch {
                $safeName = $entry.Path -replace '[^A-Za-z0-9/._-]', '?'
                Write-LogError -Message "reject`t$safeName`t$destination`t$($_.Exception.Message)"
                $invalid = $true
            }
        }
        foreach ($id in $directories) {
            if (-not @($plan | Where-Object { $_.Id -ceq $id }).Count) {
                Write-LogError -Message "reject: no valid leaves in '$id'."
                $invalid = $true
            }
        }
        if ($invalid -or -not $plan.Count) { throw 'Fix rejected entries or supply a nonempty pack for this platform. No overlays written.' }
        if ($plan.Action -ccontains 'conflict-skip') { 'Inspect conflict-skip paths and merge manually if needed.' }
        if ($apply) {
            foreach ($item in $plan) {
                if ($item.Action -cne 'create') { continue }
                try { Write-OmdPlannedFile -Entry $item }
                catch { throw "Failed to create '$($item.Target)'. Earlier files remain. Preview again. $($_.Exception.Message)" }
                "created`t$($item.Path)`t$($item.Target)"
            }
        }
    } finally { Remove-Item -LiteralPath $scratch -Recurse -Force }
}
