param([string]$ManifestPath, [string]$ColdName)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-FixtureAgentArchitecture {
    param([string]$Path)

    if ([IO.Path]::GetExtension($Path) -in '.cmd', '.bat') { return 'batch launcher' }
    $reader = [IO.BinaryReader]::new([IO.File]::OpenRead($Path))
    try {
        if ($reader.ReadUInt16() -ne 0x5a4d) { throw "Invalid executable '$Path'." }
        $reader.BaseStream.Position = 0x3c
        $reader.BaseStream.Position = $reader.ReadUInt32()
        if ($reader.ReadUInt32() -ne 0x4550) { throw "Invalid PE header in '$Path'." }
        switch ($reader.ReadUInt16()) {
            0x014c { 'x86' }
            0x8664 { 'x64' }
            0xaa64 { 'ARM64' }
            default { throw "Unsupported PE architecture in '$Path'." }
        }
    } finally {
        $reader.Dispose()
    }
}

function Write-FixtureAgentVersion {
    param([string]$Name, [string]$Launcher, [switch]$Cold)

    $PSNativeCommandUseErrorActionPreference = $false
    $version = & $Launcher '--version'
    if ($LASTEXITCODE -ne 0) { throw "'$Launcher --version' exited with code $LASTEXITCODE." }
    $architecture = Get-FixtureAgentArchitecture -Path $Launcher
    $runner = [Runtime.InteropServices.RuntimeInformation]::OSArchitecture
    Write-Host "Agent CLI ${Name}: $($version -join [Environment]::NewLine)"
    Write-Host "Launcher: $Launcher; runner: $runner; binary: $architecture"
    if ($Name -ceq 'herdr' -and $runner -eq 'ARM64' -and $Cold -and $architecture -ne 'x64') {
        throw "Expected the Herdr x64 release under emulation. Found '$architecture'."
    }
}

function Get-FixtureAgentProfileState {
    param([string]$ExpectedManagedText)

    $legacy = Join-Path (Split-Path (Split-Path $PROFILE.CurrentUserAllHosts)) 'WindowsPowerShell'
    foreach ($path in @($PROFILE.CurrentUserAllHosts, $PROFILE.CurrentUserCurrentHost,
        (Join-Path $legacy 'profile.ps1'), (Join-Path $legacy 'Microsoft.PowerShell_profile.ps1'),
        (Join-Path $legacy 'Microsoft.PowerShellISE_profile.ps1'))) {
        $bytes = $null
        if ($PSBoundParameters.ContainsKey('ExpectedManagedText') -and $path -eq $PROFILE.CurrentUserAllHosts) {
            $bytes = [Text.Encoding]::UTF8.GetBytes($ExpectedManagedText)
        } elseif ([IO.File]::Exists($path)) {
            $bytes = [IO.File]::ReadAllBytes($path)
        }
        @{ Path = $path; Bytes = $bytes }
    }
}

function Assert-FixtureAgentProfileState {
    param([hashtable[]]$State)

    foreach ($profileFile in $State) {
        $present = [IO.File]::Exists($profileFile.Path)
        if (($null -ne $profileFile.Bytes) -ne $present -or ($present -and
            -not [Linq.Enumerable]::SequenceEqual[byte]($profileFile.Bytes, [IO.File]::ReadAllBytes($profileFile.Path)))) {
            throw "Agent install changed PowerShell profile '$($profileFile.Path)'."
        }
        Write-Host "Agent install preserved PowerShell profile state at '$($profileFile.Path)'."
    }
}

function Invoke-FixtureAgentColdInstall {
    param([string]$Name, [string]$Source, [string]$Pwsh)

    $id = 'agentci-' + [Guid]::NewGuid().ToString('N').Substring(0, 10)
    $password = [Security.SecureString]::new()
    foreach ($character in ('Aa1!' + [Guid]::NewGuid().ToString('N')).ToCharArray()) { $password.AppendChar($character) }
    $password.MakeReadOnly()
    $stage = Join-Path $env:PUBLIC $id
    $process = $null
    $account = New-LocalUser -Name $id -Password $password
    try {
        # Use the built-in Users SID so the group resolves on any locale.
        Add-LocalGroupMember -SID 'S-1-5-32-545' -Member $account
        foreach ($relativePath in @(
            'bootstrap/windows/common.ps1', 'bootstrap/windows/user-path.ps1', 'bootstrap/windows/install-agent-clis.ps1',
            'bootstrap/windows/tests/agent-acceptance.ps1', 'bootstrap/manifests/ecosystem/agent-clis.txt',
            'dot_config/oh-my-devenv/powershell/environment.ps1'
        )) {
            $target = Join-Path $stage $relativePath
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
            [IO.File]::Copy((Join-Path $Source $relativePath), $target)
        }
        icacls.exe $stage /grant "*$($account.SID.Value):(OI)(CI)RX"
        if ($LASTEXITCODE -ne 0) { throw "Could not grant the temporary user access to '$stage'." }

        $start = [Diagnostics.ProcessStartInfo]::new($Pwsh)
        $start.UseShellExecute = $false
        $start.UserName = $account.Name
        $start.Domain = $env:COMPUTERNAME
        $start.Password = $password
        $start.LoadUserProfile = $true
        $start.WorkingDirectory = $stage
        $start.RedirectStandardInput = $true
        $start.RedirectStandardOutput = $true
        $start.RedirectStandardError = $true
        foreach ($argument in '-NoProfile', '-NonInteractive', '-File', (Join-Path $stage 'bootstrap/windows/tests/agent-acceptance.ps1'),
            '-ManifestPath', (Join-Path $stage 'bootstrap/manifests/ecosystem/agent-clis.txt'), '-ColdName', $Name) {
            $start.ArgumentList.Add($argument)
        }
        $process = [Diagnostics.Process]::Start($start)
        $process.StandardInput.Close()
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(600000)) {
            $process.Kill($true)
            $process.WaitForExit()
            throw "Cold $Name install timed out in the disposable user profile."
        }
        Write-Host $stdout.GetAwaiter().GetResult()
        Write-Host $stderr.GetAwaiter().GetResult()
        if ($process.ExitCode -ne 0) { throw "Cold $Name install exited with code $($process.ExitCode)." }
    } finally {
        if ($process) { $process.Dispose() }
        try {
            Get-CimInstance Win32_UserProfile -Filter "SID='$($account.SID.Value)'" | Remove-CimInstance
        } finally {
            Remove-LocalUser -SID $account.SID
            if ([IO.Directory]::Exists($stage)) { [IO.Directory]::Delete($stage, $true) }
        }
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    if (-not $IsWindows -or -not $ManifestPath) { throw 'Run the agent acceptance probe on its hosted Windows runner.' }
    $helpers = Split-Path -Parent $PSScriptRoot
    . (Join-Path $helpers 'common.ps1')
    . (Join-Path $helpers 'user-path.ps1')
    $probeManifest = $ManifestPath
    . (Join-Path $helpers 'install-agent-clis.ps1')

    $rows = @(Read-AgentManifest -Path $probeManifest)
    if ($ColdName) {
        foreach ($variable in Get-ChildItem Env: | Where-Object Name -Match 'TOKEN|API_KEY|CREDENTIAL|PASSWORD|^(CODEX_HOME|CLAUDE_CONFIG_DIR)$') {
            [Environment]::SetEnvironmentVariable($variable.Name, $null)
        }
        $row = $rows | Where-Object Name -CEQ $ColdName
        if (-not $row) { throw "Unknown agent '$ColdName'." }
        if ((Split-Path -Leaf $HOME) -notlike 'agentci-*' -or (Split-Path -Leaf $HOME) -cne $env:USERNAME) {
            throw "The installer fallback did not start in its disposable user profile: '$HOME'."
        }
        [void][IO.Directory]::CreateDirectory((Join-Path $HOME 'AppData/Local'))
        $machinePath = [Environment]::GetEnvironmentVariable('Path', 'Machine')
        $initialUserPath = [Environment]::GetEnvironmentVariable('Path', 'User')
        $managedPath = @(Get-ManagedProfilePathEntry)
        $env:PATH = $machinePath
        # An image can ship a machine-wide copy. Hide only its launcher
        # directories in this fallback process, leaving the registry intact.
        $preinstalled = @(Get-Command -Name $ColdName -CommandType Application -All -ErrorAction SilentlyContinue |
            ForEach-Object { ConvertTo-PathKey -Path (Split-Path -Parent $_.Source) })
        $maskedMachinePath = ($machinePath -split ';' | Where-Object { (ConvertTo-PathKey -Path $_) -notin $preinstalled }) -join ';'
        $env:PATH = ($managedPath + $maskedMachinePath + $initialUserPath | Where-Object { $_ }) -join ';'
        $existingLauncher = Find-AgentCli -Name $ColdName
        if ($existingLauncher) { throw "Cold $ColdName lookup resolved '$existingLauncher' before install." }
        Write-Host "Agent CLI ${ColdName}: cold lookup confirmed. Running official installer in '$HOME'."
        $profileState = @(Get-FixtureAgentProfileState)
        Invoke-AgentDownload -Name $ColdName -Url $row.WindowsUrl
        Assert-FixtureAgentProfileState -State $profileState
        $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
        Write-Host "Disposable user Path after install: $userPath"
        $env:PATH = ($managedPath + $maskedMachinePath + $userPath | Where-Object { $_ }) -join ';'
        $launcher = Find-AgentCli -Name $ColdName
        if (-not $launcher) { throw "Cold $ColdName install did not expose a launcher." }
        if (-not ([IO.Path]::GetFullPath($launcher)).StartsWith($HOME + '\', [StringComparison]::OrdinalIgnoreCase)) {
            throw "Cold $ColdName resolved outside the disposable profile: '$launcher'."
        }
        Write-FixtureAgentVersion -Name $ColdName -Launcher $launcher -Cold
    } else {
        if ($env:OH_MY_DEVENV_PROFILE_LOADED -cne '1') { throw 'Fresh pwsh did not load the managed profile.' }
        foreach ($row in $rows) {
            $launcher = Get-Command -Name $row.Name -ErrorAction Stop
            if ($launcher.CommandType -ne 'Application') { throw "The managed profile selected '$launcher' instead of an application." }
            Write-FixtureAgentVersion -Name $row.Name -Launcher $launcher.Source
        }
    }
}
