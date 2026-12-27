param(
    [string]$Destination = $HOME,
    [string]$ProfilePath,
    [string]$RegistryPath,
    [switch]$DesktopBaseline,
    [string]$ProbeFixtureBin,
    [string[]]$EnabledStacks,
    [string]$Config,
    [string]$EffectiveSelection
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Parse the optional format here so a missing value has the documented usage exit.
$jsonFormat = $args.Count -ne 0
if ($jsonFormat -and ($args.Count -ne 2 -or $args[0] -ine '-Format' -or $args[1] -ine 'Json')) {
    [Console]::Error.WriteLine('Expected check.ps1 [-Format Json] with optional checker parameters.')
    exit 2
}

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
. (Join-Path $PSScriptRoot 'configured-user-path.ps1')
$misePath = Join-Path $PSScriptRoot 'mise.ps1'
. $misePath
. (Join-Path $PSScriptRoot 'check-user-path.ps1')
. (Join-Path $PSScriptRoot 'ecosystem.ps1')
. (Join-Path $PSScriptRoot 'completions.ps1')
$bootstrapEnvPath = Join-Path $PSScriptRoot 'bootstrap-env.ps1'
. $bootstrapEnvPath
. (Join-Path $PSScriptRoot '../../dot_config/oh-my-devenv/powershell/init-cache.ps1')
. (Join-Path $PSScriptRoot '../../dot_config/oh-my-devenv/powershell/overlay-audit.ps1')

$checkerParameters = $PSBoundParameters
$hasEffectiveSelection = $checkerParameters.ContainsKey('EffectiveSelection')
$hasEnabledStacks = $checkerParameters.ContainsKey('EnabledStacks')
if ($hasEffectiveSelection) {
    if ($hasEnabledStacks -or $checkerParameters.ContainsKey('DesktopBaseline')) {
        [Console]::Error.WriteLine('Use the effective selection or explicit stack and desktop arguments.')
        exit 2
    }
    try {
        [System.Text.Json.JsonDocument]::Parse($EffectiveSelection).Dispose()
        $selection = ConvertFrom-Json -InputObject $EffectiveSelection -NoEnumerate -DateKind String
        if ($selection -isnot [array] -or $selection.Count -ne 2 -or $selection[0] -isnot [string] -or
            $selection[1] -isnot [string] -or $selection[1] -cnotin 'true', 'false') {
            throw 'Expected a stack string and a desktop choice.'
        }
        $EnabledStacks = $selection[0].Split(' ', [StringSplitOptions]::RemoveEmptyEntries)
        $DesktopBaseline = $selection[1] -ceq 'true'
    } catch {
        [Console]::Error.WriteLine('Invalid effective preset selection.')
        exit 2
    }
}
if ($hasEffectiveSelection -or $hasEnabledStacks) {
    try {
        $knownStacks = @(Get-KnownStack)
    } catch {
        [Console]::Error.WriteLine($_.Exception.Message)
        exit 1
    }
    foreach ($stack in $EnabledStacks) {
        if ($stack -cnotin $knownStacks) {
            $message = if ($hasEffectiveSelection) { 'Invalid effective preset selection.' }
                else { "Unknown enabled stack: '$stack'." }
            [Console]::Error.WriteLine($message)
            exit 2
        }
    }
}

function Add-CheckFinding {
    param([string]$Id, [string]$Status, [string]$Detail, [object]$Repair)

    if ($jsonFormat) {
        $checkRecords.Add((ConvertTo-CheckRecord -Catalog $checkCatalog -Id $Id -Status $Status -Detail $Detail -Repair $Repair))
    }
}

function Format-RepairArgument {
    param([string]$Value)
    "'$([Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent($Value))'"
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
$plainApplyRepair = "chezmoi apply$chezmoiTargetArgs"
$commonScript = Format-RepairArgument $commonPath
$packageScript = Format-RepairArgument $packagePath
$miseScript = Format-RepairArgument $misePath
$miseRepair = "& { . $commonScript; . $packageScript; . $miseScript; Update-HookPath -Managed; Install-Mise }"
$runtimeRepair = 'Push-Location "$env:SystemDrive\"; try { mise.exe install } finally { Pop-Location }'

function Invoke-EnvironmentCheck {
    if ($jsonFormat) {
        if (-not $Config) {
            $callerPath = $env:PATH
            try {
                Update-HookPath -Managed
                $configurationTool = Get-PathApplication -Name chezmoi
            } finally {
                $env:PATH = $callerPath
            }
            $configurationPath = Invoke-NativeCommand -Executable $configurationTool.Source -Arguments @(
                'execute-template', '{{ .chezmoi.configFile }}'
            )
            $effectiveConfigPath = $configurationPath.Stdout.TrimEnd("`r`n")
        } else {
            $effectiveConfigPath = $Config
        }
        if (-not $effectiveConfigPath -or -not [IO.File]::Exists($effectiveConfigPath)) {
            throw "Chezmoi configuration is missing. Run 'chezmoi init' first."
        }
    }
    Write-LogPhase -Message 'Running environment checks...'
    $checkName = 'Local overlay inventory'
    $checkId = 'overlay.audit'
    $checkRepair = $null
    $applyRepair = $null
    $checkDetail = $null
    try {
        $overlays = @(Read-LocalOverlay -Manifest (Join-Path $manifestRoot 'local-overlays.tsv'))
        $checkName = 'overlay bootstrap_env'
        $bootstrap = Get-BootstrapOverlay -Overlays $overlays
        $bootstrapRelative = Expand-LocalOverlayLocation -Location $bootstrap.Location
        if (Test-LocalOverlayParent -Destination $Destination -RelativePath $bootstrapRelative) {
            $null = Get-BootstrapEnvironment -Destination $Destination -Overlays $overlays
        }
        $secretsOverlayState = 'absent'
        $overlayFound = $false
        foreach ($overlay in $overlays) {
            if ($overlay.Platform -cnotin 'windows', 'both') { continue }
            $checkName = "overlay $($overlay.Id)"
            $isSecrets = $overlay.Sensitivity -ceq 'secret'
            $allowSymlink = Test-LocalOverlayAllowsSymlink -Id $overlay.Id -Sensitivity $overlay.Sensitivity
            foreach ($path in Get-LocalOverlayAuditPath -Destination $Destination -Overlay $overlay) {
                $subject = $checkName
                if ($overlay.Match -ceq 'glob') {
                    $leaf = [Uri]::EscapeDataString([IO.Path]::GetFileName($path))
                    $subject += "/$leaf"
                }
                $checkDetail = "${subject}: check failed. See diagnostics."
                $audit = Get-OverlayFileAudit -Path $path -Secrets:$isSecrets -AllowSymlink:$allowSymlink
                if ($null -eq $audit) { continue }
                $overlayFound = $true
                if ($audit.BroadGrant) {
                    $userSid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
                    $removeGrants = (Get-SecretsOverlayBroadSid | ForEach-Object { "'*$_'" }) -join ' '
                    $checkRepair = "icacls $(Format-RepairArgument $path) /inheritance:r /grant:r '*S-1-5-18:(F)' '*S-1-5-32-544:(F)' '*${userSid}:(M)' /remove:g $removeGrants"
                    throw "Unsafe ACL on '$path'. An Allow ACE grants access to $($audit.BroadGrant)."
                }
                if ($isSecrets) { $secretsOverlayState = 'present' }
                $placeholderLines = @(Read-LocalOverlayPlaceholderLine -Path $path)
                foreach ($lineNumber in $placeholderLines) {
                    Write-LogWarn -Message "${checkName}: unresolved placeholder in '$path' on line $lineNumber."
                    Add-CheckFinding -Id overlay.audit -Status warn -Detail "${subject}: unresolved placeholder on line $lineNumber."
                }
                if (-not $placeholderLines.Count) {
                    Add-CheckFinding -Id overlay.audit -Status ok -Detail "${subject}: verified."
                }
            }
            $checkDetail = $null
        }

        if (-not $overlayFound) {
            Add-CheckFinding -Id overlay.audit -Status skip -Detail 'No local overlay files to audit.'
        }

        $checkId = 'shell.profile'
        $checkName = 'PowerShell init cache'
        $checkRepair = 'Move the reported conflicting path aside and open a new PowerShell session to rebuild the cache.'
        $checkDetail = "${checkName}: $checkRepair"
        $completionLocalData = Get-CompletionLocalData -Destination $Destination
        $null = @(Get-OwnedInitCacheFile -LocalData $completionLocalData)
        $checkDetail = $null

        $checkId = 'config.selection'
        $checkName = 'Environment'
        $checkRepair = 'Make sure the chezmoi executable is on Path and open a new PowerShell session.'
        Update-HookPath -Managed
        $chezmoi = Get-PathApplication -Name chezmoi
        $chezmoiArgs = @(if ($Config) { "--config=$Config" })
        $explicitSelection = $hasEffectiveSelection -or $hasEnabledStacks -or
            $checkerParameters.ContainsKey('DesktopBaseline')
        if (-not $explicitSelection) { $applyRepair = $plainApplyRepair }
        $checkName = 'Stack configuration'
        $checkRepair = @(
            'For a reported boolean, set it with chezmoi edit-config.'
            "chezmoi edit-config$chezmoiTargetArgs"
            if ($applyRepair) { $applyRepair }
            "If the config is missing, run chezmoi init$chezmoiTargetArgs."
            "Save a private config copy before using 'chezmoi init' as described in docs/03-maintenance.md#release--rollout."
        )
        if (-not $hasEffectiveSelection -and -not $hasEnabledStacks) {
            $EnabledStacks = @(Get-ConfiguredStack -Chezmoi $chezmoi.Source -Config $Config)
            Assert-EnabledStack -EnabledStacks $EnabledStacks
            $knownStacks = @(Get-KnownStack)
        }
        $checkName = 'Desktop configuration'
        $needsDesktop = -not $hasEffectiveSelection -and -not $checkerParameters.ContainsKey('DesktopBaseline')
        # Hook 60 can run while the outer apply holds the saved state lock.
        $stateDirectory = [IO.Directory]::CreateTempSubdirectory('oh-my-devenv-data-').FullName
        try {
            $stateArgument = "--persistent-state=$(Join-Path $stateDirectory 'state.boltdb')"
            $data = Invoke-NativeCommand -Executable $chezmoi.Source -Arguments ($chezmoiArgs + @($stateArgument, 'data', '--format=json'))
            $saved = ConvertFrom-Json -InputObject $data.Stdout -AsHashtable -DateKind String
        } catch {
            if ($needsDesktop) { throw }
            $saved = $null
        } finally {
            [IO.Directory]::Delete($stateDirectory, $true)
        }
        if ($needsDesktop) {
            if ($saved['desktopBaseline'] -isnot [bool]) { throw "chezmoi configuration requires a boolean desktopBaseline. Set it with 'chezmoi edit-config'." }
            $DesktopBaseline = $saved['desktopBaseline']
        }
        $stacks = [ordered]@{}
        foreach ($stack in $knownStacks) { $stacks[$stack] = $stack -cin $EnabledStacks }
        $override = ConvertTo-Json -InputObject ([ordered]@{ desktopBaseline = [bool]$DesktopBaseline; stacks = $stacks }) -Compress
        $selectionDiffers = $false
        if ($explicitSelection) {
            $selectionDiffers = $saved -isnot [Collections.IDictionary] -or $saved['desktopBaseline'] -isnot [bool] -or
                $saved['desktopBaseline'] -ne [bool]$DesktopBaseline
            foreach ($stack in $knownStacks) {
                if ($selectionDiffers -or $saved['stacks'] -isnot [Collections.IDictionary] -or
                    $saved['stacks'][$stack] -isnot [bool] -or $saved['stacks'][$stack] -ne $stacks[$stack]) {
                    $selectionDiffers = $true
                    break
                }
            }
            $applyRepair = if ($selectionDiffers) {
                $plainApplyRepair + ' ' + (Format-RepairArgument "--override-data=$override")
            } else { $plainApplyRepair }
        }
        Add-CheckFinding -Id config.selection -Status ok -Detail 'Enabled stacks and desktop selection verified.'
        $Go = 'go' -cin $EnabledStacks
        $checkId = 'system.version'
        $checkName = 'git'
        $checkRepair = 'Install or update Git to the version in the diagnostic and put that executable on Path.'
        $gitVersion = Confirm-GitVersion
        $git = Get-PathApplication -Name git

        $checkId = 'managed.files'
        $checkName = 'Managed files'
        $checkRepair = $null
        $applyHint = if ($selectionDiffers) { 'Apply the selected configuration with the reported command.' } else { 'Run chezmoi apply.' }
        $fragment = Join-Path $Destination 'AppData/Local/Microsoft/Windows Terminal/Fragments/oh-my-devenv/desktop.json'
        $managedFiles = @(Get-ManagedFile -Executable $chezmoi.Source -Config $Config -Source $sourceRoot `
            -Destination $Destination -OverrideData $override | Where-Object {
                # The disabled fragment renders empty. Chezmoi lists it for removal.
                # Ignore future conditionally empty templates in .chezmoiignore or exclude them here.
                $DesktopBaseline -or [IO.Path]::GetFullPath($_) -ne [IO.Path]::GetFullPath($fragment)
            })
        if (-not $managedFiles.Count) {
            $checkDetail = 'No managed files found. Inspect the source directory and .chezmoiignore rules.'
            throw "$checkDetail Source: '$sourceRoot'."
        }
        foreach ($target in $managedFiles) {
            $relativePath = [IO.Path]::GetRelativePath($Destination, $target).Replace('\', '/')
            $checkName = "Managed file $relativePath"
            try {
                $managedFile = Resolve-RegularFile -Path $target
            } catch {
                $checkDetail = "Managed file '$relativePath': inspect the conflicting entry and move it aside before applying."
                throw "$checkDetail $_"
            }
            if ($null -eq $managedFile) {
                $checkRepair = $applyRepair
                $checkDetail = "Missing managed file '$relativePath'. $applyHint"
                throw "Missing managed file '$target'. $applyHint"
            }
            Write-LogOk -Name $relativePath
            Add-CheckFinding -Id managed.files -Status ok -Detail "Managed file ${relativePath}: verified."
        }

        $checkId = 'system.git-config'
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
        Add-CheckFinding -Id system.git-config -Status ok -Detail 'Git reads the managed global configuration.'

        $checkId = 'shell.profile'
        $checkName = 'PowerShell profile'
        $checkRepair = $null
        # Explicit check targets can be valid even without an alternate Hook 15 fixture.
        $explicitProfile = $checkerParameters.ContainsKey('ProfilePath')
        $scriptEnv = $null
        $originalProfilePath = $env:OH_MY_DEVENV_WINDOWS_PROFILE_PATH
        $hookProfilePath = try {
            $scriptEnv = Get-ConfiguredScriptEnvironment -Executable $chezmoi.Source -Config $Config
            if ($scriptEnv.Contains('OH_MY_DEVENV_WINDOWS_PROFILE_PATH')) {
                $env:OH_MY_DEVENV_WINDOWS_PROFILE_PATH = $scriptEnv['OH_MY_DEVENV_WINDOWS_PROFILE_PATH']
            }
            Get-HookProfilePath -Destination $Destination -HomeDirectory $HOME
        } catch {
            if (-not $explicitProfile) { throw }
            $null
        } finally {
            $env:OH_MY_DEVENV_WINDOWS_PROFILE_PATH = $originalProfilePath
        }
        if (-not $explicitProfile) { $ProfilePath = $hookProfilePath }
        try {
            $profileFile = Resolve-ProfileFile -ProfilePath $ProfilePath -Destination $Destination
        } catch [IO.InvalidDataException] {
            $checkDetail = "${checkName}: the path overlaps a user-owned overlay. Select a different profile."
            throw
        } catch {
            $checkDetail = "${checkName}: inspect the conflicting entry and move it aside before applying."
            throw "$checkDetail $_"
        }
        if ($null -eq $profileFile -or
            (Read-ProfileFile -Path $profileFile.FullName).Content -cnotmatch (Get-ManagedProfilePattern -Destination $Destination)) {
            if (-not $hookProfilePath -or [IO.Path]::GetFullPath($ProfilePath) -ne [IO.Path]::GetFullPath($hookProfilePath)) {
                $checkDetail = 'The managed line is missing. Check the profile path selected for Hook 15.'
                throw "$checkDetail Profile: '$ProfilePath'."
            }
            $checkRepair = $applyRepair
            throw "The managed line is missing from PowerShell profile '$ProfilePath'. $applyHint"
        }

        $checkId = 'runtime.mise'
        $checkName = 'mise toolchain'
        $checkRepair = $miseRepair
        if (Get-PathApplication -Name mise.exe -Optional) { $checkRepair = $runtimeRepair }
        Confirm-MiseToolchain
        Add-CheckFinding -Id runtime.mise -Status ok -Detail 'mise ls --missing: no configured tools are missing.'
        $configPath = Join-Path $Destination '.config/mise/config.toml'
        $checkId = 'shell.path'
        $checkName = 'User Path'
        $checkRepair = $null
        $explicitRegistry = $checkerParameters.ContainsKey('RegistryPath')
        $hookPathTarget = try {
            Get-ConfiguredHookUserPathTarget -ScriptEnvironment $scriptEnv -Destination $Destination -HomeDirectory $HOME
        } catch {
            if (-not $explicitRegistry) { throw }
            $null
        }
        if (-not $explicitRegistry) { $RegistryPath = $hookPathTarget.RegistryPath }
        $managedEntries = @(Get-ManagedProfilePathEntry -Go:$Go)
        $userPath = Read-UserPath -RegistryPath $RegistryPath
        Write-MiseUserPathWarning -PathValue $userPath -ShimsDirectory $managedEntries[0] -OnWarning {
            Add-CheckFinding -Id shell.path -Status warn -Detail 'User Path has entries that point into mise tool installations. Remove them from the user Path; the managed mise shims already provide the tools.'
        }
        $missingPath = @(Get-MissingUserPathEntry -PathValue $userPath -Entries $managedEntries)
        if ($missingPath.Count) {
            if (-not $hookPathTarget -or ($RegistryPath.TrimEnd('\') -replace '\\+', '\') -ne
                ($hookPathTarget.RegistryPath.TrimEnd('\') -replace '\\+', '\')) {
                $checkDetail = 'Missing directories in the user Path. Check the registry key selected for Hook 15.'
                throw "$checkDetail HKCU\${RegistryPath}: $($missingPath -join '; ')."
            }
            $checkRepair = $applyRepair
            throw "Missing directories in the user Path: $($missingPath -join '; '). $applyHint"
        }
        Write-LogOk -Name 'User Path' -Detail 'Managed directories are present.'
        Add-CheckFinding -Id shell.path -Status ok -Detail 'Managed User Path entries are present.'
        $checkId = 'runtime.mise'
        $checkName = 'mise toolchain'
        $checkRepair = $null
        $managedMiseTools = Get-ManagedMiseTool -Chezmoi $chezmoi.Source -Config $Config `
            -EnabledStacks $EnabledStacks -SourceRoot $sourceRoot
        $checkRepair = $runtimeRepair
        $runtimes = @(Get-MiseProfileCommand -ConfigPath $configPath -ShimsDirectory $managedEntries[0] `
            -ManagedTools $managedMiseTools)
        Add-CheckFinding -Id runtime.mise -Status ok -Detail 'mise profile commands: verified.'
        $checkId = 'ecosystem.go'
        $checkName = 'Go tools'
        $stackArgs = '@(' + (($EnabledStacks | ForEach-Object { Format-RepairArgument $_ }) -join ', ') + ')'
        $commands = $runtimes
        if ($Go) {
            $goManifest = Join-Path $manifestRoot 'ecosystem/go-tools.txt'
            $goScript = Format-RepairArgument (Join-Path $PSScriptRoot 'install-go-tools.ps1')
            $checkRepair = "& $goScript -ManifestPath $(Format-RepairArgument $goManifest) -Destination $(Format-RepairArgument $Destination)"
            $commands += @(Confirm-EcosystemTool -GoManifest $goManifest -EnabledStacks $EnabledStacks)
            Add-CheckFinding -Id ecosystem.go -Status ok -Detail 'Configured Go tools verified.'
        } else {
            Add-CheckFinding -Id ecosystem.go -Status skip -Detail 'The Go stack is disabled.'
        }
        $checkId = 'ecosystem.uv'
        $checkName = 'uv tools'
        $uvManifest = Join-Path $manifestRoot 'ecosystem/uv-tools.txt'
        $uvScript = Format-RepairArgument (Join-Path $PSScriptRoot 'install-uv-tools.ps1')
        $uvInstall = "& $uvScript -ManifestPath $(Format-RepairArgument $uvManifest) -EnabledStacks $stackArgs -Destination $(Format-RepairArgument $Destination)"
        $checkRepair = '& { $previousForce = $env:DOTFILES_FORCE_REINSTALL; try { $env:DOTFILES_FORCE_REINSTALL = ''1''; ' +
            $uvInstall + ' } finally { $env:DOTFILES_FORCE_REINSTALL = $previousForce } }'
        $uvTools = @(Confirm-EcosystemTool -UvManifest $uvManifest -EnabledStacks $EnabledStacks)
        if ($uvTools.Count) {
            $commands += $uvTools
            Add-CheckFinding -Id ecosystem.uv -Status ok -Detail 'Configured uv tools verified.'
        } else {
            Add-CheckFinding -Id ecosystem.uv -Status skip -Detail 'No uv tools are selected.'
        }
        if ('agents' -cin $EnabledStacks) {
            $checkId = 'agents.cli'
            $checkName = 'Agent CLIs'
            $checkRepair = $null
            $agentManifest = Join-Path $manifestRoot 'ecosystem/agent-clis.txt'
            . (Join-Path $PSScriptRoot 'install-agent-clis.ps1')
            Update-AgentPath -Go:$Go -RegistryPath $RegistryPath
            Confirm-AgentCli -ManifestPath $agentManifest -IncludeDesktop:$DesktopBaseline -SuppressSuccessStderr:$jsonFormat -OnFinding {
                param($FindingStatus, $FindingDetail)
                Add-CheckFinding -Id agents.cli -Status $FindingStatus -Detail $FindingDetail
            }
            Write-LogInfo -Message "Agent launchers verified (sign-in untested). Optional secrets overlay: $secretsOverlayState."
        } else {
            Add-CheckFinding -Id agents.cli -Status skip -Detail 'The agents stack is disabled.'
        }
        $checkId = 'shell.completions'
        $checkName = 'PowerShell completions'
        $completionManifest = Join-Path $manifestRoot 'shell/completions.txt'
        $completionScript = Format-RepairArgument (Join-Path $PSScriptRoot 'install-shell-completions.ps1')
        $checkRepair = "& $completionScript -Action install -Platform windows -ManifestPath $(Format-RepairArgument $completionManifest) " +
            "-Destination $(Format-RepairArgument $Destination) -EnabledStacks $stackArgs"
        Invoke-PowerShellCompletion -Action check -ManifestPath $completionManifest `
            -LocalData $completionLocalData -EnabledStacks $EnabledStacks
        $completionNames = @(Read-CompletionManifest -Path $completionManifest -EnabledStacks $EnabledStacks |
            ForEach-Object { $_.Name })
        Add-CheckFinding -Id shell.completions -Status ok -Detail 'Managed completion files verified.'
        $checkId = 'shell.profile'
        $checkName = 'PowerShell profile'
        $checkRepair = $null
        if (-not $checkerParameters.ContainsKey('ProbeFixtureBin')) {
            $ProbeFixtureBin = $env:OH_MY_DEVENV_WINDOWS_PROBE_BIN
        }
        $completionProbed = Confirm-ManagedProfile -ProfilePath $ProfilePath -Destination $Destination -Commands $commands -FixtureBin $ProbeFixtureBin `
            -CompletionLocalData $completionLocalData -CompletionNames $completionNames -Go:$Go -PassThru
        Add-CheckFinding -Id shell.profile -Status ok -Detail 'Managed PowerShell profile probe passed.'
        if ($completionProbed) {
            Add-CheckFinding -Id shell.completion-probe -Status ok -Detail 'The fresh PowerShell session generated completions.'
        } else {
            Add-CheckFinding -Id shell.completion-probe -Status skip -Detail 'The fresh PowerShell session ran no completion generator.'
        }
        $checkId = 'system.ssh'
        $checkName = 'SSH config'
        $checkRepair = 'Make sure the Windows OpenSSH client is installed and ssh.exe is on Path.'
        $checkDetail = "${checkName}: $checkRepair"
        $ssh = Get-PathApplication -Name ssh
        $checkDetail = $null
        Write-LogOk -Name 'SSH executable' -Detail $ssh.Source

        $checkRepair = $null
        $sshConfig = Join-Path $Destination '.ssh/config'
        try {
            $sshFile = Resolve-RegularFile -Path $sshConfig
        } catch {
            $checkDetail = "${checkName}: inspect the conflicting entry and move it aside before applying."
            throw "$checkDetail $_"
        }
        if ($null -eq $sshFile) {
            $checkRepair = $applyRepair
            throw "Missing managed SSH config '$sshConfig'. $applyHint"
        }
        # -G reads configuration without connecting. Omit -F to exercise the user's
        # default path and the same permission checks as a normal connection.
        $result = Invoke-NativeCommand -Executable $ssh.Source -Arguments @('-v', '-G', 'oh-my-devenv-check.invalid')
        if (-not (Test-SshConfigRead -Diagnostic $result.Stderr -Path $sshConfig)) {
            throw "SSH did not report reading its default user config at '$sshConfig'.`n$($result.Stderr)"
        }
        Write-LogOk -Name 'SSH config' -Detail "$sshConfig"
        Add-CheckFinding -Id system.ssh -Status ok -Detail 'SSH reads the managed user configuration.'

        $desktopPackageManifest = Join-Path $manifestRoot 'desktop/winget-packages.json'
        $packageManifests = @(
            Join-Path $manifestRoot 'system/winget-packages.json'
            if ($DesktopBaseline) { $desktopPackageManifest }
        )
        $checkId = 'system.packages'
        $checkName = 'WinGet packages'
        $checkRepair = @(foreach ($path in $packageManifests) {
            "& { . $commonScript; . $packageScript; Update-HookPath; Install-WinGetPackage -ManifestPath $(Format-RepairArgument $path) }"
        })
        Confirm-WinGetPackage -ManifestPath $packageManifests -OnMissing {
            param($ManifestFile, [string[]]$Missing)
            $id = if ($ManifestFile -ceq $desktopPackageManifest) { 'desktop.packages' } else { 'system.packages' }
            Add-CheckFinding -Id $id -Status error -Detail "WinGet packages: missing $($Missing -join ', '). Install them from the winget source using user scope."
        }
        Add-CheckFinding -Id system.packages -Status ok -Detail 'WinGet system package manifest verified.'
        if ($DesktopBaseline) {
            Add-CheckFinding -Id desktop.packages -Status ok -Detail 'WinGet desktop package manifest verified.'
            $checkId = 'desktop.assets'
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
            $checkRepair = $null
            try {
                $fragmentFile = Resolve-RegularFile -Path $fragment
            } catch {
                $checkDetail = "${checkName}: inspect the conflicting entry and move it aside before applying."
                throw "$checkDetail $_"
            }
            $checkRepair = $applyRepair
            if ($null -eq $fragmentFile) {
                throw "Missing Windows Terminal fragment '$fragment'. $applyHint"
            }
            Confirm-TerminalFragment -Path $fragment -Family $manifest.Family
            Add-CheckFinding -Id desktop.assets -Status ok -Detail 'Desktop font and Terminal fragment verified.'
        } else {
            Add-CheckFinding -Id desktop.packages -Status skip -Detail 'The desktop baseline is disabled.'
            Add-CheckFinding -Id desktop.assets -Status skip -Detail 'The desktop baseline is disabled.'
        }
        $checkId = 'system.version'
        Write-LogInfo -Message 'Core tools in this environment:'
        $checkName = 'chezmoi'
        $checkRepair = 'Repair the chezmoi executable reported in the diagnostic.'
        Write-LogOk -Name chezmoi -Detail (Invoke-NativeCommand -Executable $chezmoi.Source -Arguments @('--version')).Stdout.Trim()
        Add-CheckFinding -Id system.version -Status ok -Detail 'chezmoi: version probe passed.'
        $checkName = 'git'
        $checkRepair = $null
        Write-LogOk -Name git -Detail $gitVersion
        Add-CheckFinding -Id system.version -Status ok -Detail 'git: version requirement verified.'
        $checkName = 'mise'
        $checkRepair = 'Repair the mise.exe reported in the diagnostic.'
        Write-LogOk -Name mise -Detail (Invoke-GlobalMise -Arguments @('--version')).Stdout.Trim()
        Add-CheckFinding -Id system.version -Status ok -Detail 'mise: version probe passed.'
        $checkName = 'ssh'
        $checkRepair = 'Repair the ssh.exe reported in the diagnostic.'
        $version = Invoke-NativeCommand -Executable $ssh.Source -Arguments @('-V')
        Write-LogOk -Name ssh -Detail ($version.Stderr + $version.Stdout).Trim()
        Add-CheckFinding -Id system.version -Status ok -Detail 'ssh: version probe passed.'
        foreach ($runtime in $runtimes) {
            Write-LogOk -Name ([IO.Path]::GetFileNameWithoutExtension($runtime.Name)) -Detail $runtime.Version
        }
        Write-LogPhaseDone
        Write-LogSummary -Message 'All checks passed.' -Counts "$($runtimes.Count + 4) core tools"
    } catch {
        # Installing tools cannot repair an unreadable inventory or PATH shadowing.
        if ($checkId -cin 'ecosystem.go', 'ecosystem.uv' -and $_.Exception -is [IO.InvalidDataException]) {
            $checkRepair = $null
        }
        $script:CheckFailedBeforeReport = $jsonFormat -and $checkId -ceq 'config.selection'
        if ($jsonFormat -and -not $script:CheckFailedBeforeReport -and
            -not ($checkId -cin 'agents.cli', 'system.packages' -and $checkRecords.Count -and
            $checkRecords[$checkRecords.Count - 1].status -ceq 'error')) {
            $repair = switch ($checkId) {
                'ecosystem.go' { $checkRepair }
                'ecosystem.uv' { $checkRepair }
                'shell.completions' { $checkRepair }
                'overlay.audit' {
                    if ($checkRepair -is [string] -and $checkRepair.StartsWith('icacls ', [StringComparison]::Ordinal)) {
                        $checkRepair
                    }
                }
                default { if ($checkRepair -is [string] -and $checkRepair -ceq $applyRepair) { $checkRepair } }
            }
            Add-CheckFinding -Id $checkId -Status error -Detail ($checkDetail ?? "${checkName}: check failed. See diagnostics.") -Repair $repair
        }
        $displayName = if ($checkId -ceq 'managed.files') { 'Managed files' } else { $checkName }
        Write-LogMissing -Name $displayName
        Write-BootstrapFailure -Failure $_
        Write-LogSummaryFailed -Message 'Checks failed.' -Counts '1 failed check'
        foreach ($command in $checkRepair) { Write-LogNext -Message $command }
        Write-LogNext -Message 'Re-run the environment check after repairing.'
        $script:CheckExitCode = Get-BootstrapExitCode -Failure $_
    }
}

$script:CheckExitCode = 0
$script:CheckFailedBeforeReport = $false
if ($jsonFormat) {
    try {
        . (Join-Path $PSScriptRoot 'check-report.ps1')
        $checkCatalog = Read-CheckCatalog -Path (Join-Path $manifestRoot 'checks.tsv')
        $checkRecords = [Collections.Generic.List[object]]::new()
        Invoke-EnvironmentCheck *>&1 | ForEach-Object {
            if ($_ -is [Management.Automation.ErrorRecord] -or $_ -is [Management.Automation.WarningRecord]) {
                Write-LogStderr -Message ([string]$_)
            }
        }
        if ($script:CheckFailedBeforeReport) { exit 1 }
        if (-not $checkRecords.Count) { throw 'The checker produced no findings.' }
        $hasError = @($checkRecords | Where-Object status -CEQ error).Count -gt 0
        $document = ConvertTo-CheckReport -Checks ($checkRecords.ToArray())
        [Console]::Out.WriteLine($document)
        if ($hasError) { exit 1 }
        exit 0
    } catch {
        Write-LogError -Message "Could not produce an environment check report. $($_.Exception.Message)"
        exit 1
    }
}
Invoke-EnvironmentCheck
exit $script:CheckExitCode
