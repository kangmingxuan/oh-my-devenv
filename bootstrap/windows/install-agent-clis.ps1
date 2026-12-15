[CmdletBinding(PositionalBinding = $false)]
param([string]$ManifestPath, [switch]$IncludeDesktop)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Read-AgentManifest {
    param([Parameter(Mandatory)][string]$Path)

    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $lineNumber = 0
    $rows = foreach ($line in [IO.File]::ReadAllLines([IO.Path]::GetFullPath($Path, $PWD.ProviderPath))) {
        $lineNumber++
        if ($line -match '^\s*#|^\s*$') { continue }
        $columns = @(($line -replace '#.*$' -split "`t") | ForEach-Object { $_.Trim(' ', "`r") })
        if ($columns.Count -ne 4 -or $columns[0] -cnotmatch '^[A-Za-z0-9][A-Za-z0-9_.+-]*$' -or
            $columns[1] -cnotmatch '^https://[^\s\p{Cc}]+$' -or $columns[2] -cnotmatch '^https://[^\s\p{Cc}]+$' -or
            $columns[3] -cnotin 'always', 'desktop') {
            throw "Invalid agent manifest '$Path' at line ${lineNumber}. Expected four TAB-separated fields: command, two HTTPS URLs, and always or desktop."
        }
        if (-not $seen.Add($columns[0])) {
            throw "Invalid agent manifest '$Path' at line ${lineNumber}. Duplicate command '$($columns[0])'."
        }
        @{ Name = $columns[0]; WindowsUrl = $columns[2]; Scope = $columns[3] }
    }
    if ($rows) { $rows }
}

function Get-AgentHostArchitecture {
    [Runtime.InteropServices.RuntimeInformation]::OSArchitecture
}

function Get-AgentRowDecision {
    param([hashtable]$Row, [switch]$IncludeDesktop)

    if ($Row.Scope -ceq 'desktop' -and -not $IncludeDesktop) { return 'desktop-off' }
    if ($Row.Name -cin 'herdr-core', 'herdr-app' -and
        (Get-AgentHostArchitecture) -eq [Runtime.InteropServices.Architecture]::Arm64) { return 'Windows ARM64' }
    'eligible'
}

function Test-AgentRowSelected {
    param([hashtable]$Row, [switch]$IncludeDesktop, [scriptblock]$OnFinding)

    $decision = Get-AgentRowDecision -Row $Row -IncludeDesktop:$IncludeDesktop
    if ($decision -ceq 'eligible') { return $true }
    if ($decision -cne 'desktop-off') {
        Write-LogSkip -Message "Agent CLI $($Row.Name): skipped (unsupported architecture: $decision)."
    }
    if ($OnFinding) {
        $reason = if ($decision -ceq 'desktop-off') { 'desktop baseline is disabled' } else { "unsupported architecture ($decision)" }
        & $OnFinding 'skip' "Agent CLI $($Row.Name): $reason."
    }
    $false
}

function Find-AgentCli {
    param([string]$Name)

    Get-PathApplication -Name $Name -Optional | ForEach-Object Source
}

function Update-AgentPath {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Changes the current hook process environment.')]
    param([switch]$Go, [string]$RegistryPath = $env:OH_MY_DEVENV_WINDOWS_PATH_REGISTRY)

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
    [CmdletBinding(PositionalBinding = $false)]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Called from an explicit bootstrap apply or repair.')]
    param([Parameter(Mandatory)][string]$ManifestPath, [switch]$IncludeDesktop)

    if (-not $PSBoundParameters.ContainsKey('IncludeDesktop')) { throw 'Specify -IncludeDesktop:$true or -IncludeDesktop:$false.' }
    $rows = @(Read-AgentManifest -Path $ManifestPath)
    # Callers with a selected Go stack seed its managed entries before this refresh.
    foreach ($row in $rows) {
        if (-not (Test-AgentRowSelected -Row $row -IncludeDesktop:$IncludeDesktop)) { continue }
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

function Get-AgentCliVersion {
    param([Parameter(Mandatory)][string]$Launcher, [switch]$SuppressSuccessStderr)

    $result = Invoke-NativeCommand -Executable $Launcher -Arguments '--version' -CloseStandardInput -AllowFailure
    if ($result.ExitCode -ne 0) {
        throw (ConvertTo-NativeCommandException -Message "'$Launcher --version' failed with exit $($result.ExitCode). Repair that copy with its installer." -Result $result)
    }
    if (-not $SuppressSuccessStderr -and $result.Stderr) { Write-LogStderr -Message $result.Stderr.TrimEnd("`r`n") }
    $result.Stdout.TrimEnd("`r`n")
}

function Confirm-AgentCli {
    [CmdletBinding(PositionalBinding = $false)]
    param(
        [Parameter(Mandatory)][string]$ManifestPath,
        [switch]$IncludeDesktop,
        [switch]$SuppressSuccessStderr,
        [scriptblock]$OnFinding
    )

    if (-not $PSBoundParameters.ContainsKey('IncludeDesktop')) { throw 'Specify -IncludeDesktop:$true or -IncludeDesktop:$false.' }
    $rows = @(Read-AgentManifest -Path $ManifestPath)
    foreach ($row in $rows) {
        if (-not (Test-AgentRowSelected -Row $row -IncludeDesktop:$IncludeDesktop -OnFinding $OnFinding)) { continue }
        $launcher = Find-AgentCli -Name $row.Name
        if (-not $launcher) {
            $helper = [Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent([IO.Path]::GetFullPath($PSCommandPath))
            $manifestArgument = [Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent([IO.Path]::GetFullPath($ManifestPath, $PWD.ProviderPath))
            $flag = $IncludeDesktop.IsPresent.ToString().ToLowerInvariant()
            Write-LogNext -Message "Run & '$helper' -ManifestPath '$manifestArgument' -IncludeDesktop:`$$flag to install missing agent CLIs."
            if ($OnFinding) { & $OnFinding 'error' "Agent CLI $($row.Name): launcher is missing." }
            throw "Agent CLI '$($row.Name)' was not found on Path."
        }
        try {
            Write-LogOk -Name $row.Name -Detail (Get-AgentCliVersion -Launcher $launcher -SuppressSuccessStderr:$SuppressSuccessStderr)
        } catch {
            if ($OnFinding) { & $OnFinding 'error' "Agent CLI $($row.Name): version probe failed. Repair the selected launcher." }
            throw
        }
        if ($OnFinding) { & $OnFinding 'ok' "Agent CLI $($row.Name): version probe passed." }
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
    if (-not $PSBoundParameters.ContainsKey('IncludeDesktop')) { throw 'Specify -IncludeDesktop:$true or -IncludeDesktop:$false.' }
    $goStackPath = Join-Path $HOME '.config/oh-my-devenv/powershell/stack-go.txt'
    Update-AgentPath -Go:(Read-ManagedGoStack -Path $goStackPath)
    Install-AgentCli -ManifestPath $ManifestPath -IncludeDesktop:$IncludeDesktop
}
