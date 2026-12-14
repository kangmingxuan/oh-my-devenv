param(
    [string]$Destination = $HOME,
    [string]$ProfilePath = $PROFILE.CurrentUserAllHosts,
    [string]$RegistryPath = 'Environment',
    [switch]$DesktopBaseline,
    [string]$ProbeFixtureBin,
    [string[]]$EnabledStacks,
    [string]$Config
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$commonPath = Join-Path $PSScriptRoot 'common.ps1'
. $commonPath

if (-not $IsWindows) {
    Write-LogError -Message 'This check requires native Windows.'
    exit 1
}
if ($PSVersionTable.PSVersion -lt [version]'7.6') {
    Write-LogError -Message "PowerShell 7.6 or later is required. Running $($PSVersionTable.PSVersion)."
    exit 1
}
. (Join-Path $PSScriptRoot 'backup.ps1')
. (Join-Path $PSScriptRoot 'profile.ps1')
$packagePath = Join-Path $PSScriptRoot 'system-packages.ps1'
. $packagePath
$desktopPath = Join-Path $PSScriptRoot 'desktop.ps1'
. $desktopPath
. (Join-Path $PSScriptRoot 'git-version.ps1')
. (Join-Path $PSScriptRoot 'user-path.ps1')
$misePath = Join-Path $PSScriptRoot 'mise.ps1'
. $misePath
. (Join-Path $PSScriptRoot 'check-user-path.ps1')
. (Join-Path $PSScriptRoot 'ecosystem.ps1')
. (Join-Path $PSScriptRoot 'completions.ps1')
$bootstrapEnvPath = Join-Path $PSScriptRoot 'bootstrap-env.ps1'
. $bootstrapEnvPath
. (Join-Path $PSScriptRoot '../../dot_config/oh-my-devenv/powershell/init-cache.ps1')
. (Join-Path $PSScriptRoot '../../dot_config/oh-my-devenv/powershell/overlay-audit.ps1')

function Format-RepairArgument {
    param([string]$Value)
    "'$([Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent($Value))'"
}

function Get-LocalOverlayAuditPath {
    param([string]$Destination, [hashtable]$Overlay)

    $path = Join-Path $Destination (Expand-LocalOverlayLocation -Location $Overlay.Location)
    if ($Overlay.Match -ceq 'exact') { return $path }

    $directory = [IO.Path]::GetDirectoryName($path)
    $attributes = Get-FileAttribute -Path $directory
    if ($null -eq $attributes) { return }
    if (-not ($attributes -band [IO.FileAttributes]::Directory) -or
        (($attributes -band [IO.FileAttributes]::ReparsePoint) -and
            $null -ne [IO.Directory]::ResolveLinkTarget($directory, $false))) {
        throw "Expected a regular directory at '$directory'. Move it aside before retrying."
    }
    $pattern = [IO.Path]::GetFileName($path)
    Get-ChildItem -LiteralPath $directory -Force |
        Where-Object { $_.Name -like $pattern } | Sort-Object Name | ForEach-Object FullName
}

function Read-LocalOverlayPlaceholderLine {
    param([string]$Path)

    try {
        $lineNumber = 0
        foreach ($line in [IO.File]::ReadLines($Path)) {
            $lineNumber++
            if (Test-LocalOverlayPlaceholderLine -Line $line) { $lineNumber }
        }
    } catch {
        throw "Could not read '$Path'."
    }
}

$sourceRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$manifestRoot = [IO.Path]::GetFullPath((Join-Path $sourceRoot 'bootstrap/manifests'))
$chezmoiTargetArgs = ' ' + (Format-RepairArgument "--source=$sourceRoot")
if ($Config) { $chezmoiTargetArgs += ' ' + (Format-RepairArgument "--config=$Config") }
if ($PSBoundParameters.ContainsKey('Destination')) {
    $chezmoiTargetArgs += ' ' + (Format-RepairArgument "--destination=$Destination")
}
$initRepair = "chezmoi init$chezmoiTargetArgs"
$applyRepair = "chezmoi apply$chezmoiTargetArgs"
$commonScript = Format-RepairArgument $commonPath
$packageScript = Format-RepairArgument $packagePath
$miseScript = Format-RepairArgument $misePath
$miseRepair = "& { . $commonScript; . $packageScript; . $miseScript; Update-HookPath -Managed; Install-Mise }"
$runtimeRepair = 'Push-Location "$env:SystemDrive\"; try { mise.exe install } finally { Pop-Location }'

Write-LogPhase -Message 'Running environment checks...'
$checkName = 'Local overlay inventory'
$checkRepair = $null
try {
    $checkName = 'overlay bootstrap_env'
    $null = Get-BootstrapEnvironment -Destination $Destination
    $checkName = 'Local overlay inventory'
    $secretsOverlayState = 'absent'
    $overlays = @(Read-LocalOverlay -Manifest (Join-Path $manifestRoot 'local-overlays.tsv'))
    foreach ($overlay in $overlays) {
        if ($overlay.Platform -cnotin 'windows', 'both') { continue }
        $checkName = "overlay $($overlay.Id)"
        $isSecrets = $overlay.Id -ceq 'powershell_secrets'
        foreach ($path in Get-LocalOverlayAuditPath -Destination $Destination -Overlay $overlay) {
            $audit = Get-OverlayFileAudit -Path $path -Secrets:$isSecrets
            if ($null -eq $audit) { continue }
            if ($audit.BroadGrant) {
                $userSid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
                $removeGrants = (Get-SecretsOverlayBroadSid | ForEach-Object { "'*$_'" }) -join ' '
                $checkRepair = "icacls $(Format-RepairArgument $path) /inheritance:r /grant:r '*S-1-5-18:(F)' '*S-1-5-32-544:(F)' '*${userSid}:(M)' /remove:g $removeGrants"
                throw "Unsafe ACL on '$path'. An Allow ACE grants access to $($audit.BroadGrant)."
            }
            if ($isSecrets) { $secretsOverlayState = 'present' }
            foreach ($lineNumber in Read-LocalOverlayPlaceholderLine -Path $path) {
                Write-LogWarn -Message "${checkName}: unresolved placeholder in '$path' on line $lineNumber."
            }
        }
    }

    $checkName = 'PowerShell init cache'
    $checkRepair = 'Move the reported conflicting path aside and open a new PowerShell session to rebuild the cache.'
    $completionLocalData = Get-CompletionLocalData -Destination $Destination
    $null = @(Get-OwnedInitCacheFile -LocalData $completionLocalData)

    $checkName = 'Environment'
    $checkRepair = 'Make sure the chezmoi executable is on Path and open a new PowerShell session.'
    Update-HookPath -Managed
    $chezmoi = Get-PathApplication -Name chezmoi
    $chezmoiArgs = @(if ($Config) { "--config=$Config" })
    $checkName = 'Stack configuration'
    $checkRepair = $initRepair
    if (-not $PSBoundParameters.ContainsKey('EnabledStacks')) {
        $EnabledStacks = @(Get-ConfiguredStack -Chezmoi $chezmoi.Source -Config $Config)
    }
    Assert-EnabledStack -EnabledStacks $EnabledStacks
    $checkName = 'Desktop configuration'
    $checkRepair = $initRepair
    if (-not $PSBoundParameters.ContainsKey('DesktopBaseline')) {
        $data = Invoke-NativeCommand -Executable $chezmoi.Source -Arguments ($chezmoiArgs + @('data', '--format=json'))
        $savedDesktop = (ConvertFrom-Json -InputObject $data.Stdout -AsHashtable)['desktopBaseline']
        if ($savedDesktop -isnot [bool]) { throw "chezmoi configuration requires a boolean desktopBaseline. Run 'chezmoi init' first." }
        $DesktopBaseline = $savedDesktop
    }
    $Go = 'go' -cin $EnabledStacks
    $checkName = 'git'
    $checkRepair = 'Install or update Git to the version in the diagnostic and put that executable on Path.'
    $gitVersion = Confirm-GitVersion
    $git = Get-PathApplication -Name git

    $checkName = 'Managed files'
    $checkRepair = $applyRepair
    foreach ($relativePath in @('.gitconfig', '.config/mise/config.toml', '.local/bin/omd.ps1', '.local/bin/omd.cmd',
        '.config/oh-my-devenv/powershell/profile.ps1',
        '.config/oh-my-devenv/powershell/environment.ps1', '.config/oh-my-devenv/powershell/completions.ps1',
        '.config/oh-my-devenv/powershell/init-cache.ps1', '.config/oh-my-devenv/powershell/overlay-audit.ps1')) {
        $target = Join-Path $Destination $relativePath
        if ($null -eq (Resolve-RegularFile -Path $target)) {
            throw "Missing managed file '$target'. Run chezmoi apply."
        }
        Write-LogOk -Name $relativePath
    }

    $checkName = 'Git config'
    $checkRepair = 'Correct the environment or Git settings that select the global config so Git reads the reported managed file.'
    $gitConfig = [IO.Path]::GetFullPath((Join-Path $Destination '.gitconfig'))
    $result = Invoke-NativeCommand -Executable $git.Source -Arguments @('var', 'GIT_CONFIG_GLOBAL')
    # Git can read an XDG global file in addition to the managed home file.
    $gitGlobalPaths = @($result.Stdout.TrimEnd("`r`n") -split '\r?\n' | Where-Object { $_ })
    $gitGlobalKeys = @($gitGlobalPaths | ForEach-Object { ConvertTo-PathKey -Path ([IO.Path]::GetFullPath($_)) })
    if ((ConvertTo-PathKey -Path $gitConfig) -cnotin $gitGlobalKeys) {
        throw "Git global config paths '$($gitGlobalPaths -join "', '")' do not include managed file '$gitConfig'."
    }
    Write-LogOk -Name "Git config" -Detail "$gitConfig"

    $checkName = 'PowerShell profile'
    $checkRepair = $applyRepair
    if ($null -eq (Resolve-RegularFile -Path $ProfilePath) -or
        (Read-ProfileFile -Path $ProfilePath).Content -cnotmatch (Get-ManagedProfilePattern -Destination $Destination)) {
        throw "The managed line is missing from PowerShell profile '$ProfilePath'. Run chezmoi apply."
    }

    $checkName = 'mise toolchain'
    $checkRepair = $miseRepair
    if (Get-PathApplication -Name mise.exe -Optional) { $checkRepair = $runtimeRepair }
    Confirm-MiseToolchain
    $configPath = Join-Path $Destination '.config/mise/config.toml'
    $checkName = 'User Path'
    $checkRepair = $applyRepair
    $managedEntries = @(Get-ManagedProfilePathEntry -Go:$Go)
    $userPath = Read-UserPath -RegistryPath $RegistryPath
    Write-MiseUserPathWarning -PathValue $userPath -ShimsDirectory $managedEntries[0]
    $missingPath = @(Get-MissingUserPathEntry -PathValue $userPath -Entries $managedEntries)
    if ($missingPath.Count) {
        throw "Missing directories in the user Path: $($missingPath -join '; '). Run chezmoi apply."
    }
    Write-LogOk -Name 'User Path' -Detail 'Managed directories are present.'
    $checkName = 'mise toolchain'
    $checkRepair = $runtimeRepair
    $runtimes = @(Get-MiseProfileCommand -ConfigPath $configPath -ShimsDirectory $managedEntries[0])
    $checkName = 'Ecosystem tools'
    $stackArgs = '@(' + (($EnabledStacks | ForEach-Object { Format-RepairArgument $_ }) -join ', ') + ')'
    $commands = $runtimes
    if ($Go) {
        $goManifest = Join-Path $manifestRoot 'ecosystem/go-tools.txt'
        $goScript = Format-RepairArgument (Join-Path $PSScriptRoot 'install-go-tools.ps1')
        $checkRepair = "& $goScript -ManifestPath $(Format-RepairArgument $goManifest) -Destination $(Format-RepairArgument $Destination)"
        $commands += @(Confirm-EcosystemTool -GoManifest $goManifest -EnabledStacks $EnabledStacks)
    }
    $uvManifest = Join-Path $manifestRoot 'ecosystem/uv-tools.txt'
    $uvScript = Format-RepairArgument (Join-Path $PSScriptRoot 'install-uv-tools.ps1')
    $uvInstall = "& $uvScript -ManifestPath $(Format-RepairArgument $uvManifest) -EnabledStacks $stackArgs -Destination $(Format-RepairArgument $Destination)"
    $checkRepair = '& { $previousForce = $env:DOTFILES_FORCE_REINSTALL; try { $env:DOTFILES_FORCE_REINSTALL = ''1''; ' +
        $uvInstall + ' } finally { $env:DOTFILES_FORCE_REINSTALL = $previousForce } }'
    $commands += @(Confirm-EcosystemTool -UvManifest $uvManifest -EnabledStacks $EnabledStacks)
    if ('agents' -cin $EnabledStacks) {
        $checkName = 'Agent CLIs'
        $checkRepair = $null
        $agentManifest = Join-Path $manifestRoot 'ecosystem/agent-clis.txt'
        . (Join-Path $PSScriptRoot 'install-agent-clis.ps1')
        Update-AgentPath -Go:$Go -RegistryPath $RegistryPath
        Confirm-AgentCli -ManifestPath $agentManifest -IncludeDesktop:$DesktopBaseline
        Write-LogInfo -Message "Agent launchers verified (sign-in untested). Optional secrets overlay: $secretsOverlayState."
    }
    $checkName = 'PowerShell completions'
    $completionManifest = Join-Path $manifestRoot 'shell/completions.txt'
    $completionScript = Format-RepairArgument (Join-Path $PSScriptRoot 'install-shell-completions.ps1')
    $checkRepair = "& $completionScript -Action install -Platform windows -ManifestPath $(Format-RepairArgument $completionManifest) " +
        "-Destination $(Format-RepairArgument $Destination) -EnabledStacks $stackArgs"
    Invoke-PowerShellCompletion -Action check -ManifestPath $completionManifest `
        -LocalData $completionLocalData -EnabledStacks $EnabledStacks
    $completionNames = @(Read-CompletionManifest -Path $completionManifest -EnabledStacks $EnabledStacks |
        ForEach-Object { $_.Name })
    $checkName = 'PowerShell profile'
    $checkRepair = $applyRepair
    Confirm-ManagedProfile -ProfilePath $ProfilePath -Destination $Destination -Commands $commands -FixtureBin $ProbeFixtureBin `
        -CompletionLocalData $completionLocalData -CompletionNames $completionNames -Go:$Go

    $checkName = 'SSH config'
    $checkRepair = 'Make sure the Windows OpenSSH client is installed and ssh.exe is on Path.'
    $ssh = Get-PathApplication -Name ssh
    Write-LogOk -Name 'SSH executable' -Detail $ssh.Source

    $checkRepair = $applyRepair
    $sshConfig = Join-Path $Destination '.ssh/config'
    if ($null -eq (Resolve-RegularFile -Path $sshConfig)) {
        throw "Missing managed SSH config '$sshConfig'. Run chezmoi apply."
    }
    # -G reads configuration without connecting. Omit -F to exercise the user's
    # default path and the same permission checks as a normal connection.
    $result = Invoke-NativeCommand -Executable $ssh.Source -Arguments @('-v', '-G', 'oh-my-devenv-check.invalid')
    if (-not (Test-SshConfigRead -Diagnostic $result.Stderr -Path $sshConfig)) {
        throw "SSH did not report reading its default user config at '$sshConfig'.`n$($result.Stderr)"
    }
    Write-LogOk -Name 'SSH config' -Detail "$sshConfig"

    $packageManifests = @(
        Join-Path $manifestRoot 'system/winget-packages.json'
        if ($DesktopBaseline) { Join-Path $manifestRoot 'desktop/winget-packages.json' }
    )
    $checkName = 'WinGet packages'
    $checkRepair = @(foreach ($path in $packageManifests) {
        "& { . $commonScript; . $packageScript; Update-HookPath; Install-WinGetPackage -ManifestPath $(Format-RepairArgument $path) }"
    })
    Confirm-WinGetPackage -ManifestPath $packageManifests
    if ($DesktopBaseline) {
        $checkName = 'Desktop baseline'
        $checkRepair = 'Resolve the LocalAppData or Windows Terminal requirement in the diagnostic.'
        $localData = Get-DesktopLocalData -Destination $Destination
        $target = Get-DesktopFontTarget -LocalData $localData
        $fontManifest = Join-Path $manifestRoot 'desktop/maple-mono-nf-cn.env'
        $desktopScript = Format-RepairArgument $desktopPath
        $bootstrapEnvScript = Format-RepairArgument $bootstrapEnvPath
        $checkRepair = "& { . $commonScript; . $desktopScript; . $bootstrapEnvScript; " +
            "`$target = Get-DesktopFontTarget -LocalData $(Format-RepairArgument $localData); " +
            "Invoke-WithBootstrapEnvironment -Destination $(Format-RepairArgument $Destination) -Action { " +
            "Install-DesktopFont -Manifest (Read-DesktopFontManifest -Path $(Format-RepairArgument $fontManifest)) @target } }"
        $manifest = Read-DesktopFontManifest -Path $fontManifest
        Confirm-DesktopFont -Manifest $manifest @target
        $checkName = 'Windows Terminal fragment'
        $checkRepair = $applyRepair
        $fragment = Join-Path $Destination 'AppData/Local/Microsoft/Windows Terminal/Fragments/oh-my-devenv/desktop.json'
        if ($null -eq (Resolve-RegularFile -Path $fragment)) {
            throw "Missing Windows Terminal fragment '$fragment'. Run chezmoi apply."
        }
        Confirm-TerminalFragment -Path $fragment -Family $manifest.Family
    }
    Write-LogInfo -Message 'Core tools in this environment:'
    $checkName = 'chezmoi'
    $checkRepair = 'Repair the chezmoi executable reported in the diagnostic.'
    Write-LogOk -Name chezmoi -Detail (Invoke-NativeCommand -Executable $chezmoi.Source -Arguments @('--version')).Stdout.Trim()
    $checkName = 'git'
    $checkRepair = $null
    Write-LogOk -Name git -Detail $gitVersion
    $checkName = 'mise'
    $checkRepair = 'Repair the mise.exe reported in the diagnostic.'
    Write-LogOk -Name mise -Detail (Invoke-GlobalMise -Arguments @('--version')).Stdout.Trim()
    $checkName = 'ssh'
    $checkRepair = 'Repair the ssh.exe reported in the diagnostic.'
    $version = Invoke-NativeCommand -Executable $ssh.Source -Arguments @('-V')
    Write-LogOk -Name ssh -Detail ($version.Stderr + $version.Stdout).Trim()
    foreach ($runtime in $runtimes) {
        Write-LogOk -Name ([IO.Path]::GetFileNameWithoutExtension($runtime.Name)) -Detail $runtime.Version
    }
    Write-LogPhaseDone
    Write-LogSummary -Message 'All checks passed.' -Counts "$($runtimes.Count + 4) core tools"
} catch {
    Write-LogMissing -Name $checkName
    Write-BootstrapFailure -Failure $_
    Write-LogSummaryFailed -Message 'Checks failed.' -Counts '1 failed check'
    foreach ($command in $checkRepair) { Write-LogNext -Message $command }
    Write-LogNext -Message 'Re-run the environment check after repairing.'
    exit (Get-BootstrapExitCode -Failure $_)
}
exit 0
