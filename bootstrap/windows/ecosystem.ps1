Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not $IsWindows) { throw 'The ecosystem helpers require native Windows.' }
if ($PSVersionTable.PSVersion -lt [version]'7.6') { throw 'PowerShell 7.6 or later is required.' }

. (Join-Path $PSScriptRoot 'stack-selection.ps1')

function Read-EcosystemManifest {
    param([Parameter(Mandatory)][string]$Path)

    [IO.File]::ReadLines($Path) | ForEach-Object {
        $entry = ($_ -creplace '#.*$').Trim()
        if ($entry) { $entry }
    }
}

function Get-GoToolBin {
    param([Parameter(Mandatory)][string]$GoExecutable)

    $options = @{
        Executable = $GoExecutable
        Environment = @{ GOFLAGS = $null; GOROOT = $null; GOTOOLCHAIN = 'local' }
        WorkingDirectory = "$env:SystemDrive\"
    }
    $directory = (Invoke-NativeCommand @options -Arguments @('env', 'GOBIN')).Stdout.TrimEnd("`r", "`n")
    if (-not $directory) {
        $goPath = (Invoke-NativeCommand @options -Arguments @('env', 'GOPATH')).Stdout.TrimEnd("`r", "`n")
        $firstWorkspace = Get-FirstGoWorkspace -PathList $goPath
        if (-not $firstWorkspace -or -not [IO.Path]::IsPathFullyQualified($firstWorkspace) -or $goPath -match '[\r\n]') {
            throw "'$GoExecutable env GOPATH' did not report a valid workspace. Reported '$goPath'."
        }
        $directory = Join-Path $firstWorkspace 'bin'
    } elseif (-not [IO.Path]::IsPathFullyQualified($directory) -or $directory -match '[\r\n]') {
        throw "'$GoExecutable env GOBIN' did not report a valid install directory. Reported '$directory'."
    }
    $pathError = Get-GoBinPathError -Directory $directory
    if ($pathError) { throw $pathError }
    $directory
}

function Read-GoToolManifest {
    param([Parameter(Mandatory)][string]$Path)

    foreach ($spec in Read-EcosystemManifest -Path $Path) {
        if ($spec -cnotmatch '^([^@\s]+)@(v[0-9]+\.[0-9]+\.[0-9]+(?:[-+][0-9A-Za-z.-]+)?)$') {
            throw "Go tool entry in '$Path' must pin an exact module version (module@vX.Y.Z): $spec"
        }
        $importPath = $Matches[1]
        $version = $Matches[2]
        $parts = $importPath -csplit '/'
        $name = $parts[-1]
        if ($parts.Count -gt 1 -and $name -cmatch '^v([2-9]|[1-9][0-9]+)$') { $name = $parts[-2] }
        @{ Spec = $spec; Name = $name; Version = $version; ImportPath = $importPath }
    }
}

function Get-GoToolBuildInfo {
    param([string]$GoExecutable, [string]$Binary, [switch]$AllowFailure)

    # Use the resolved toolchain and the default text build-info format.
    Invoke-NativeCommand -Executable $GoExecutable -Arguments @('version', '-m', $Binary) `
        -Environment @{ GOFLAGS = $null; GOROOT = $null; GOTOOLCHAIN = 'local' } -AllowFailure:$AllowFailure
}

function Get-GoToolBuildInfoProblem {
    param([hashtable]$Tool, [string[]]$BuildInfo)

    $pathLines = @($BuildInfo | Where-Object { $_ -cmatch '^\tpath\t' })
    if ($pathLines.Count -ne 1 -or ($pathLines[0] -csplit '\t', 3)[2] -cne $Tool.ImportPath) {
        return "Go tool '$($Tool.Name)' does not have command path '$($Tool.ImportPath)'."
    }
    $moduleLines = @($BuildInfo | Where-Object { $_ -cmatch '^\tmod\t' })
    if ($moduleLines.Count -eq 1) {
        $columns = $moduleLines[0] -csplit '\t'
        if ($columns.Count -ge 4 -and $columns[2] -and $columns[3] -ceq $Tool.Version) { return }
    }
    "Go tool '$($Tool.Name)' does not have module version '$($Tool.Version)'."
}

function Read-UvToolManifest {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$EnabledStacks
    )

    Assert-EnabledStack -EnabledStacks $EnabledStacks
    $known = @(Get-KnownStack)
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $namePattern = '[A-Za-z0-9]([A-Za-z0-9._-]*[A-Za-z0-9])?'
    $number = '(0|[1-9][0-9]*)'
    $localPart = "[a-z0-9]*[a-z][a-z0-9]*|$number"
    $versionPattern = '([1-9][0-9]*!)?{0}(\.{0})*((a|b|rc){0})?(\.post{0})?(\.dev{0})?(\+({1})(\.({1}))*)?' -f $number, $localPart
    $requirementPattern = '^' + $namePattern + '(==' + $versionPattern + ')?$'
    $rows = foreach ($line in [IO.File]::ReadAllLines($Path)) {
        if ($line -match '^\s*#|^[ \t\r]*$') { continue }
        $columns = ($line -creplace '#.*$').Split("`t")
        if ($columns.Count -gt 2) {
            throw "Expected a requirement and at most one TAB-separated stack in '$Path': '$line'."
        }
        $spec = $columns[0].Trim()
        if ($spec -cnotmatch $requirementPattern) {
            throw "Invalid uv tool entry in '$Path': '$spec'."
        }
        $name, $version = $spec -csplit '==', 2
        if (-not $seen.Add(($name -replace '[._-]+', '-'))) {
            throw "Duplicate uv tool in '$Path': '$name'."
        }
        $owner = if ($columns.Count -eq 2) {
            $stack = $columns[1].Trim()
            if ($stack -cnotin $known) { throw "Unknown uv tool stack in '$Path': '$stack'." }
            $stack
        }
        @{ Spec = $spec; Name = $name; Version = $version; Stack = $owner }
    }
    $rows | Where-Object { -not $_.Stack -or $_.Stack -cin $EnabledStacks }
}

function Get-PythonVersion {
    param([Parameter(Mandatory)][string]$Executable)

    $result = Invoke-NativeCommand -Executable $Executable -Arguments @(
        '-c', 'import sys; print("%d.%d.%d" % sys.version_info[:3])'
    )
    $result.Stdout.Trim()
}

function Get-UvToolEnvironmentProblem {
    param([string]$ToolDirectory, [string]$Name, [string]$ExpectedVersion)

    $directory = Join-Path $ToolDirectory $Name
    try {
        $running = Get-PythonVersion -Executable (Join-Path $directory 'Scripts/python.exe')
    } catch {
        return 'interpreter is missing or failed to start'
    }
    $builtOn = 'unknown'
    $config = Join-Path $directory 'pyvenv.cfg'
    if ([IO.File]::Exists($config)) {
        $version = Select-String -LiteralPath $config -Pattern '^version_info\s*=\s*(.*)$' -CaseSensitive |
            Select-Object -First 1
        if ($version) { $builtOn = ($version.Matches[0].Groups[1].Value -csplit '\.' | Select-Object -First 3) -join '.' }
    }
    if ($builtOn -cne $running) { return "built on Python $builtOn but runs Python $running" }
    if ($running -cne $ExpectedVersion) { "runs Python $running but mise selects Python $ExpectedVersion" }
}

function Get-UvToolVersion {
    param([string]$Snapshot, [string]$Name)

    $pattern = '^' + [regex]::Escape($Name) + ' v(\S+)'
    foreach ($line in $Snapshot -split '\r?\n') {
        if ($line -cmatch $pattern) { return $Matches[1] }
    }
}

function Confirm-ToolBinary {
    param([string]$Name, [string]$Directory)

    $binary = "$Name.exe"
    $application = Get-PathApplication -Name $binary
    $expected = [IO.Path]::GetFullPath((Join-Path $Directory $binary))
    if ((ConvertTo-PathKey -Path $application.Source) -cne (ConvertTo-PathKey -Path $expected)) {
        throw [IO.InvalidDataException]::new("$binary is shadowed. PATH selects '$($application.Source)'. Expected '$expected'.")
    }
    $expected
}

function Confirm-EcosystemTool {
    param(
        [string]$GoManifest,
        [string]$UvManifest,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$EnabledStacks
    )

    try {
        $goTools = @(if ($GoManifest) { Read-GoToolManifest -Path $GoManifest })
        $uvTools = @(if ($UvManifest) { Read-UvToolManifest -Path $UvManifest -EnabledStacks $EnabledStacks })
    } catch {
        throw [IO.InvalidDataException]::new($_.Exception.Message, $_.Exception)
    }
    if ($GoManifest) {
        $go = Get-MiseToolExecutable -Name go
        $goBin = Get-GoToolBin -GoExecutable $go
        Update-HookPath -Managed -GoBin $goBin
        foreach ($tool in $goTools) {
            $binary = Confirm-ToolBinary -Name $tool.Name -Directory $goBin
            $result = Get-GoToolBuildInfo -GoExecutable $go -Binary $binary
            $problem = Get-GoToolBuildInfoProblem -Tool $tool -BuildInfo ($result.Stdout -split '\r?\n')
            if ($problem) { throw "$problem`n$($result.Stdout)" }
            @{ Name = "$($tool.Name).exe"; Path = $binary }
        }
    }
    if ($uvTools.Count) {
        $uv = Get-MiseToolExecutable -Name uv
        $python = Get-MiseToolExecutable -Name python
        $pythonVersion = Get-PythonVersion -Executable $python
        $snapshot = (Invoke-NativeCommand -Executable $uv -Arguments @('tool', 'list')).Stdout
        $directory = (Invoke-NativeCommand -Executable $uv -Arguments @('tool', 'dir')).Stdout.Trim()
        $binDirectory = (Invoke-NativeCommand -Executable $uv -Arguments @('tool', 'dir', '--bin')).Stdout.Trim()
        foreach ($tool in $uvTools) {
            $current = Get-UvToolVersion -Snapshot $snapshot -Name $tool.Name
            if (-not $current -or ($tool.Version -and $current -cne $tool.Version)) {
                throw "uv tool '$($tool.Name)' has version '$current'. Expected '$($tool.Spec)'."
            }
            $binary = Confirm-ToolBinary -Name $tool.Name -Directory $binDirectory
            $problem = Get-UvToolEnvironmentProblem -ToolDirectory $directory -Name $tool.Name -ExpectedVersion $pythonVersion
            if ($problem) { throw "uv tool '$($tool.Name)': $problem." }
            @{ Name = "$($tool.Name).exe"; Path = $binary }
        }
    }
}
