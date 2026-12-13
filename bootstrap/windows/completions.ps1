Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'stack-selection.ps1')
. (Join-Path $PSScriptRoot '../../dot_config/oh-my-devenv/powershell/completions.ps1')

function Get-CompletionLocalData {
    param([string]$Destination, [string]$HomeDirectory = $HOME)

    # A disposable apply uses its own LocalAppData tree, including shipped assets.
    if ((ConvertTo-PathKey $Destination) -cne (ConvertTo-PathKey $HomeDirectory)) {
        return Join-Path $Destination 'AppData/Local'
    }
    $localData = [Environment]::GetFolderPath('LocalApplicationData')
    if (-not $localData) { throw 'Windows did not resolve the LocalApplicationData known folder.' }
    $localData
}

function Read-CompletionManifest {
    param([Parameter(Mandatory)][string]$Path, [string[]]$EnabledStacks)

    $known = @(Get-KnownStack)
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    # Close the file before validation can throw.
    foreach ($line in [IO.File]::ReadAllLines($Path)) {
        if ($line -match '^\s*#|^[ \t\r]*$') { continue }
        $entry = $line -replace '#.*$'
        $columns = $entry.Split("`t")
        if ($columns.Count -gt 2) {
            throw "Completion manifest entry must be '<command>' or '<command><TAB><stack>' in '$Path': '$entry'."
        }
        $name = $columns[0].Trim()
        if ($name -cnotmatch '^[A-Za-z0-9][A-Za-z0-9_.+-]*$') {
            throw "Invalid completion command name in '$Path': '$name'."
        }
        if (-not $seen.Add($name)) { throw "Duplicate completion command in '$Path': '$name'." }
        $stack = if ($columns.Count -eq 2) {
            $owner = $columns[1].Trim()
            if ($owner -cnotin $known) { throw "Unknown completion stack in '$Path': '$owner'." }
            $owner
        }
        if (-not $PSBoundParameters.ContainsKey('EnabledStacks') -or -not $stack -or $stack -cin $EnabledStacks) {
            @{ Name = $name; Stack = $stack }
        }
    }
}

function Get-PowerShellCompletionArgument {
    param([string]$Name)

    switch ($Name) {
        { $_ -in 'uv', 'ruff' } { 'generate-shell-completion'; 'powershell' }
        'uvx' { '--generate-shell-completion'; 'powershell' }
        'gh' { 'completion'; '-s'; 'powershell' }
        { $_ -in 'chezmoi', 'golangci-lint', 'dlv', 'mise', 'codex' } { 'completion'; 'powershell' }
        'bat' { '--completion'; 'ps1' }
        default { throw "Unsupported completion generator: '$Name'." }
    }
}

function Get-PowerShellCompletionSource {
    param([string]$Name, [string]$LocalData)

    $arguments = @(Get-PowerShellCompletionArgument -Name $Name)
    $command = Get-PathApplication -Name $Name -Optional
    if (-not $command) {
        Write-LogSkip -Message "PowerShell completion for '$Name': application is not on PATH."
        return
    }
    # This is the upstream mise --install location on Windows. PowerShell
    # needs an explicit loader, so copy the asset to the owned directory.
    $shipped = Join-Path $LocalData "PowerShell/completions/$Name.ps1"
    if (Test-Path -LiteralPath $shipped -PathType Leaf) {
        return @{ Shipped = $shipped }
    }
    @{ Application = $command; Arguments = $arguments }
}

function Invoke-PowerShellCompletion {
    param(
        [Parameter(Mandatory)][ValidateSet('install', 'check', 'list')][string]$Action,
        [Parameter(Mandatory)][string]$ManifestPath,
        [Parameter(Mandatory)][string]$LocalData,
        [string[]]$EnabledStacks
    )

    $hasSelection = $PSBoundParameters.ContainsKey('EnabledStacks')
    if ($Action -eq 'list' -and $hasSelection) { throw 'Completion list takes no stack selection.' }
    if ($Action -ne 'list') {
        if (-not $hasSelection) { throw 'EnabledStacks is required for completion install and check.' }
        Assert-EnabledStack -EnabledStacks $EnabledStacks
    }
    $directory = Get-PowerShellCompletionDirectory -LocalData $LocalData
    if ($Action -eq 'list') {
        $null = Read-CompletionManifest -Path $ManifestPath
        Get-OwnedPowerShellCompletion -Directory $directory | ForEach-Object FullName
        return
    }

    $entries = @(Read-CompletionManifest -Path $ManifestPath -EnabledStacks $EnabledStacks)
    $targets = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $missing = 0
    foreach ($entry in $entries) {
        $name = $entry.Name
        $source = Get-PowerShellCompletionSource -Name $name -LocalData $LocalData
        if (-not $source) { continue }
        $target = Join-Path $directory "$name.ps1"
        [void]$targets.Add($target)
        if ($Action -eq 'check') {
            if ((Test-OwnedPowerShellCompletion -Path $target) -and
                (Get-Content -LiteralPath $target -TotalCount 2 | Select-Object -Skip 1)) {
                Write-LogOk -Name $name -Detail "PowerShell completion: $target"
            } else {
                Write-LogMissing -Name $name -Detail "Owned PowerShell completion: $target"
                $missing++
            }
            continue
        }
        $item = Get-Item -LiteralPath $target -Force -ErrorAction SilentlyContinue
        $unownedTargetError = "Refusing to overwrite unowned PowerShell completion '$target'. Inspect the reported path, move the item aside, and rerun chezmoi apply."
        if ($item -and -not (Test-OwnedPowerShellCompletion -Path $target)) {
            throw $unownedTargetError
        }

        $content = if ($source.ContainsKey('Shipped')) {
            [IO.File]::ReadAllText($source.Shipped)
        } else {
            (Invoke-NativeCommand -Executable $source.Application.Source -Arguments $source.Arguments `
                -WorkingDirectory "$env:SystemDrive/" -TimeoutSeconds 30).Stdout
        }
        if ([string]::IsNullOrWhiteSpace($content)) {
            throw "Empty PowerShell completion for '$name'."
        }
        $tokens = $parseErrors = $null
        $null = [Management.Automation.Language.Parser]::ParseInput($content, [ref]$tokens, [ref]$parseErrors)
        if ($parseErrors.Count) {
            throw "Invalid PowerShell completion for '$name': $($parseErrors[0].Message)"
        }

        $content = $content.TrimStart()
        $bytes = [Text.Encoding]::UTF8.GetBytes("$(Get-PowerShellCompletionMarker)`n$content")
        if ($item -and [Linq.Enumerable]::SequenceEqual[byte]($bytes, [IO.File]::ReadAllBytes($target))) {
            Write-LogSkip -Message "PowerShell completion up to date: $target"
            continue
        }

        [void][IO.Directory]::CreateDirectory($directory)
        $temporary = Join-Path $directory ([IO.Path]::GetRandomFileName())
        try {
            [IO.File]::WriteAllBytes($temporary, $bytes)
            if ($item -and -not (Test-OwnedPowerShellCompletion -Path $target)) {
                throw $unownedTargetError
            }
            [IO.File]::Move($temporary, $target, [bool]$item)
        } finally {
            [IO.File]::Delete($temporary)
        }
        $operation = if ($item) { 'Updated' } else { 'Installed' }
        Write-LogOk -Name $name -Detail "$operation PowerShell completion: $target"
    }
    foreach ($file in Get-OwnedPowerShellCompletion -Directory $directory) {
        if ($targets.Contains($file.FullName)) { continue }
        if ($Action -eq 'check') {
            Write-LogMissing -Name $file.BaseName -Detail "stale: $($file.FullName)"
            $missing++
        } elseif (Test-OwnedPowerShellCompletion -Path $file.FullName) {
            [IO.File]::Delete($file.FullName)
            Write-LogOk -Name removed -Detail "obsolete PowerShell completion: $($file.FullName)"
        }
    }
    if ($missing) { throw "PowerShell completion check found $($missing) missing or stale files." }
}
