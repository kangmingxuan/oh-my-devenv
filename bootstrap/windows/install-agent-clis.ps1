param([string]$ManifestPath)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Read-AgentManifest {
    param([Parameter(Mandatory)][string]$Path)

    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $lineNumber = 0
    foreach ($line in [IO.File]::ReadAllLines($Path)) {
        $lineNumber++
        if ($line -match '^\s*#|^\s*$') { continue }
        $columns = @(($line -replace '#.*$' -split "`t") | ForEach-Object { $_.Trim(' ', "`r") })
        if ($columns.Count -ne 3 -or $columns[0] -cnotmatch '^[A-Za-z0-9][A-Za-z0-9_.+-]*$' -or
            $columns[1] -cnotmatch '^https://[^\s\x00-\x1f\x7f]+$' -or $columns[2] -cnotmatch '^https://[^\s\x00-\x1f\x7f]+$') {
            throw "Invalid agent manifest '$Path' at line ${lineNumber}. Expected a command and two TAB-separated HTTPS URLs."
        }
        if (-not $seen.Add($columns[0])) {
            throw "Invalid agent manifest '$Path' at line ${lineNumber}. Duplicate command '$($columns[0])'."
        }
        @{ Name = $columns[0]; WindowsUrl = $columns[2] }
    }
}

function Find-AgentCli {
    param([string]$Name)

    Get-PathApplication -Name $Name -Optional | ForEach-Object Source
}

function Update-AgentPath {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Changes the current hook process environment.')]
    param([switch]$Go, [string]$RegistryPath = $env:OH_MY_DEVENV_WINDOWS_PATH_REGISTRY)

    if ($Go) { Initialize-ManagedGoEnvironment }
    $userPath = if ($RegistryPath) {
        $value = Read-UserPath -RegistryPath $RegistryPath
        if ($value.Kind -eq 'ExpandString') { [Environment]::ExpandEnvironmentVariables($value.Value) } else { $value.Value }
    } else {
        [Environment]::GetEnvironmentVariable('Path', 'User')
    }
    $parts = @(
        Get-ManagedProfilePathEntry -Go:$Go
        $env:PATH
        [Environment]::GetEnvironmentVariable('Path', 'Machine')
        $userPath
    )
    $env:PATH = ($parts -split [IO.Path]::PathSeparator | Where-Object { $_ } | Select-Object -Unique) -join [IO.Path]::PathSeparator
}

function Invoke-AgentInstaller {
    param([string]$Name, [string]$Path)

    $executable = if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' }
    $pwsh = Join-Path $PSHOME $executable
    $start = [Diagnostics.ProcessStartInfo]::new($pwsh)
    $start.UseShellExecute = $false
    $start.RedirectStandardInput = $true
    foreach ($argument in '-NoProfile', '-File', $Path) { $start.ArgumentList.Add($argument) }
    # The agy wrapper forwards this to native setup. Preserve the user's aliases.
    if ($Name -ceq 'agy') { $start.ArgumentList.Add('--skip-aliases') }
    $start.Environment['CODEX_NON_INTERACTIVE'] = '1'
    $process = [Diagnostics.Process]::Start($start)
    try {
        $process.StandardInput.Close()
        $process.WaitForExit()
        if ($process.ExitCode -ne 0) {
            throw (ConvertTo-NativeCommandException -Message "The $Name installer failed with exit $($process.ExitCode)." `
                -Result @{ ExitCode = $process.ExitCode })
        }
    } finally {
        $process.Dispose()
    }
}

function Invoke-AgentDownload {
    param([string]$Name, [string]$Url)

    $temporary = [IO.Directory]::CreateTempSubdirectory('oh-my-devenv-agent-')
    try {
        $installer = Join-Path $temporary.FullName 'install.ps1'
        try {
            Invoke-WebRequest -Uri $Url -OutFile $installer
        } catch {
            throw "Could not download the $name installer from $Url. $_"
        }
        Invoke-AgentInstaller -Name $name -Path $installer
    } finally {
        $temporary.Delete($true)
    }
}

function Install-AgentCli {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Called from an explicit bootstrap apply or repair.')]
    param([Parameter(Mandatory)][string]$ManifestPath)

    $rows = @(Read-AgentManifest -Path $ManifestPath)
    # Callers with a selected Go stack seed its managed entries before this refresh.
    foreach ($row in $rows) {
        Update-AgentPath
        $name = $row.Name
        $launcher = Find-AgentCli -Name $name
        if ($launcher) {
            Write-LogInfo -Message "Agent CLI ${name}: skipped installer; launcher $launcher"
            continue
        }
        Write-LogInfo -Message "Agent CLI ${name}: running installer (launcher missing)."
        Invoke-AgentDownload -Name $name -Url $row.WindowsUrl
        Update-AgentPath
        $launcher = Find-AgentCli -Name $name
        if (-not $launcher) {
            $message = "The installer did not put $name on Path."
            if ($name -ceq 'agy') {
                $message += ' See https://antigravity.google/docs/cli/troubleshooting#configure-your-shell-path for the Windows Path repair.'
            }
            throw $message
        }
        Write-LogOk -Name "Agent CLI ${name}: installed; launcher $launcher"
    }
}

function Confirm-AgentCli {
    param([string]$ManifestPath)

    $rows = @(Read-AgentManifest -Path $ManifestPath)
    foreach ($row in $rows) {
        $launcher = Find-AgentCli -Name $row.Name
        if (-not $launcher) {
            $helper = $PSCommandPath.Replace("'", "''")
            $manifestArgument = $ManifestPath.Replace("'", "''")
            Write-LogNext -Message "Run & '$helper' '$manifestArgument' to install missing agent CLIs."
            throw "Agent CLI '$($row.Name)' was not found on Path."
        }
        # Calling the resolved path supports both native applications and .cmd launchers.
        $PSNativeCommandUseErrorActionPreference = $false
        $version = & $launcher '--version'
        if ($LASTEXITCODE -ne 0) {
            throw (ConvertTo-NativeCommandException -Message "'$launcher --version' failed with exit $LASTEXITCODE. Repair that copy with its installer." `
                -Result @{ ExitCode = $LASTEXITCODE; Stdout = $version -join "`n" })
        }
        Write-LogOk -Name $row.Name -Detail ($version -join "`n")
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    . (Join-Path $PSScriptRoot 'common.ps1')
    . (Join-Path $PSScriptRoot 'user-path.ps1')
    trap {
        Write-BootstrapFailure -Failure $_
        exit (Get-BootstrapExitCode -Failure $_)
    }
    if ($PSVersionTable.PSVersion -lt [version]'7.6') { throw 'PowerShell 7.6 or later is required.' }
    if (-not $ManifestPath) { throw 'Specify the agent-clis.txt manifest path.' }
    $goStackPath = Join-Path $HOME '.config/oh-my-devenv/powershell/stack-go.txt'
    Update-AgentPath -Go:(Read-ManagedGoStack -Path $goStackPath)
    Install-AgentCli -ManifestPath $ManifestPath
}
