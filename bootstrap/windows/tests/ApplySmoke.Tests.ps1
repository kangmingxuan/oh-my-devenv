[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '',
    Justification = 'Pester shares fixture variables between setup, helpers and tests.')]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Describe 'Isolated Windows apply' -Skip:(-not $IsWindows) {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot 'TestHarness.psm1') -Force
        $windows = Split-Path -Parent $PSScriptRoot
        $checkout = [IO.Path]::GetFullPath((Join-Path $windows '../..'))
        . (Join-Path $windows 'common.ps1')
        . (Join-Path $windows 'backup.ps1')
        . (Join-Path $windows 'check-report.ps1')
        . (Join-Path $windows 'completions.ps1')
        . (Join-Path $windows 'ecosystem.ps1')
        . (Join-Path $windows 'local-overlays.ps1')
        . (Join-Path $windows 'profile.ps1')
        . (Join-Path $windows 'user-path.ps1')
        . (Join-Path $PSScriptRoot 'fixtures/git-defaults.ps1')

        $chezmoi = (Get-PathApplication -Name chezmoi).Source
        $git = (Get-PathApplication -Name git).Source
        $pwsh = Join-Path $PSHOME 'pwsh.exe'
        $registryKeys = [Collections.Generic.List[string]]::new()
        $compiledStub = Join-Path $TestDrive 'compiled-stub.exe'
        New-TestStubExecutable -OutputPath $compiledStub -SourcePath (Join-Path $PSScriptRoot 'fixtures/ApplySmokeStub.cs') `
            -AdditionalSourcePath (Join-Path $PSScriptRoot 'EcosystemStub.cs')
        $miseTemplate = '{{ (includeTemplate "dot_config/mise/config.toml.tmpl" . | fromToml).tools | toJson }}'

        function Write-ApplyFixtureText {
            param([string]$Path, [string]$Content)

            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path))
            [IO.File]::WriteAllText($Path, $Content)
        }

        function Invoke-ApplyFixtureChezmoi {
            param([string[]]$Arguments, [switch]$AllowFailure)

            Invoke-NativeCommand -Executable $chezmoi -AllowFailure:$AllowFailure -TimeoutSeconds 150 `
                -WorkingDirectory $fixture -Environment $environment -Arguments ($chezmoiArgs + $Arguments)
        }

        function Invoke-ApplyFixtureScript {
            param([string]$Name, [string[]]$Arguments, [hashtable]$ChildEnvironment = $environment, [switch]$AllowFailure)

            Invoke-NativeCommand -Executable $pwsh -AllowFailure:$AllowFailure -TimeoutSeconds 120 `
                -WorkingDirectory $fixture -Environment $ChildEnvironment -Arguments (
                    @('-NoProfile', '-NonInteractive', '-File', (Join-Path $helpers $Name)) + $Arguments
                )
        }

        function Invoke-ApplyFixtureCheck {
            param([string[]]$Additional = @(), [hashtable]$ChildEnvironment = $environment, [switch]$AllowFailure)

            Invoke-ApplyFixtureScript -Name 'check.ps1' -AllowFailure:$AllowFailure -ChildEnvironment $ChildEnvironment `
                -Arguments (@('-Config', $config, '-Destination', $destination) + $Additional)
        }

        function Write-ApplyFixtureConfig {
            Write-ApplyFixtureText -Path $config -Content ($settings | ConvertTo-Json -Depth 5)
        }

        function Write-ApplyFixtureMiseInventory {
            $versions = (Invoke-ApplyFixtureChezmoi -Arguments @('execute-template', $miseTemplate)).Stdout |
                ConvertFrom-Json -AsHashtable
            $inventory = @{}
            foreach ($name in $versions.Keys) {
                $inventory[$name] = @(@{ version = $versions[$name]; active = $true; installed = $true; source = @{ path = $miseConfig } })
            }
            $inventory['npm:oh-my-devenv-fixture'] = @(@{
                version = '1.2.3'; active = $true; installed = $true; source = @{ path = $overlays.mise }
            })
            Write-ApplyFixtureText -Path (Join-Path $fixture 'mise-tools.txt') -Content ($versions.Keys -join "`n")
            Write-ApplyFixtureText -Path (Join-Path $fixture 'mise-inventory.json') -Content ($inventory | ConvertTo-Json -Depth 5)
            Write-ApplyFixtureText -Path (Join-Path $fixture 'mise-python-version') -Content $versions.python
        }

        function Assert-ApplyFixtureHealthy {
            $before = @([IO.File]::ReadAllLines($wingetLog) -ceq 'export').Count
            $report = Invoke-ApplyFixtureCheck -Additional @('-Format', 'Json')
            $report.Stderr | Should -BeNullOrEmpty
            $required = @('config.selection', 'managed.files', 'runtime.mise', 'shell.path', 'shell.profile',
                'shell.completions', 'shell.completion-probe', 'system.git-config', 'system.packages', 'system.ssh', 'system.version')
            if ($settings.data.stacks.go) { $required += 'ecosystem.go' }
            if (@(Read-UvToolManifest -Path $uvManifest -EnabledStacks @(
                Get-KnownStack | Where-Object { $settings.data.stacks[$_] }
            )).Count) { $required += 'ecosystem.uv' }
            $subjects = @{
                'system.version' = @('chezmoi:', 'git:', 'mise:', 'ssh:')
                'runtime.mise' = @('mise ls --missing:', 'mise profile commands:')
            }
            $catalog = Read-CheckCatalog -Path (Join-Path $manifestRoot 'checks.tsv')
            $null = Read-CheckReport -Document $report.Stdout -ExitCode $report.ExitCode -Catalog $catalog `
                -Required $required -RequiredSubject $subjects
            @([IO.File]::ReadAllLines($wingetLog) -ceq 'export').Count | Should -Be ($before + 1)
        }

        function Invoke-ApplyFixture {
            $before = if ([IO.File]::Exists($wingetLog)) { @([IO.File]::ReadAllLines($wingetLog) -ceq 'export').Count } else { 0 }
            $apply = Invoke-ApplyFixtureChezmoi -Arguments @('apply', '--force')
            $apply.Stdout | Should -Match 'Installing shell completions\.\.\.'
            $apply.Stdout | Should -Match 'Open PowerShell 7 \(pwsh\).*Windows Terminal opens Windows PowerShell 5\.1'
            @([IO.File]::ReadAllLines($wingetLog) -ceq 'export').Count | Should -Be ($before + 1)
            Assert-ApplyFixtureHealthy
            $apply
        }

        function Assert-ApplyFixtureCheckFailure {
            param([string]$Diagnostic, [hashtable]$ChildEnvironment = $environment)

            $failed = Invoke-ApplyFixtureCheck -AllowFailure -ChildEnvironment $ChildEnvironment
            $failed.ExitCode | Should -Not -Be 0
            # Unwrap PowerShell ConciseView 80-column exception lines so full paths match.
            $output = ($failed.Stdout + $failed.Stderr) -replace '\r?\n\s*\|\s+', ' '
            $output | Should -Match $Diagnostic
        }
    }

    BeforeEach {
        $fixture = [IO.Directory]::CreateDirectory((Join-Path $TestDrive ([guid]::NewGuid().ToString()))).FullName
        $registry = "Software\oh-my-devenv-smoke-$([guid]::NewGuid())"
        $registryKeys.Add($registry)
        $destination = Join-Path $fixture "home with spaces [test] and 'quote’"
        $profilePath = Join-Path $fixture 'redirected Documents/PowerShell/profile.ps1'
        $backupRoot = Join-Path $fixture 'first-run'
        $config = Join-Path $fixture 'chezmoi configuration.json'
        $gitConfig = Join-Path $destination '.gitconfig'
        $miseConfig = Join-Path $destination '.config/mise/config.toml'
        $profileBody = Join-Path $destination '.config/oh-my-devenv/powershell/profile.ps1'
        $statePath = Join-Path $fixture 'user-path.json'
        $seedPath = Join-Path $fixture 'process-home/.local/bin'
        $ecosystemLog = Join-Path $fixture 'phase4.log'
        $wingetLog = Join-Path $fixture 'winget.log'

        $source = [IO.Directory]::CreateDirectory((Join-Path $fixture 'source')).FullName
        $entries = @(Get-ChildItem -LiteralPath $checkout -Force | Where-Object {
            $_.Name -cmatch '^(?:\.chezmoi(?:ignore|\.toml\.tmpl|scripts|templates)$|AppData$|bootstrap$|(?:private_)?dot_)'
        } | ForEach-Object Name)
        Copy-TestCheckout -Source $checkout -Destination $source -Entries $entries
        $helpers = Join-Path $source 'bootstrap/windows'
        $manifestRoot = Join-Path $source 'bootstrap/manifests'
        $completionManifest = Join-Path $manifestRoot 'shell/completions.txt'
        $uvManifest = Join-Path $manifestRoot 'ecosystem/uv-tools.txt'
        $goManifest = Join-Path $manifestRoot 'ecosystem/go-tools.txt'
        # Keep the completion selection deterministic even on machines with extra tools on Path.
        [IO.File]::WriteAllText($completionManifest, "uv`ndlv`tgo`nruff`tpython-tools`n")
        [IO.File]::AppendAllText($uvManifest, "`nfixture-optional==1.2.3`tpython-tools`n")

        # The real Windows known folder can already contain mise shims. Redirect only the
        # shim directory in the disposable source so it cannot shadow the native stubs.
        [IO.File]::AppendAllText((Join-Path $source 'dot_config/oh-my-devenv/powershell/environment.ps1'), @'

$ohMyDevenvFixturePathEntry = ${function:Get-ManagedProfilePathEntry}
function Get-ManagedProfilePathEntry {
    param([switch]$Go, [Collections.Generic.HashSet[string]]$GoPathWarnings)
    $fixtureEntries = @(& $ohMyDevenvFixturePathEntry @PSBoundParameters)
    $fixtureEntries[0] = Join-Path $env:OH_MY_DEVENV_TEST_ECOSYSTEM 'shims'
    $fixtureEntries
}
'@ + "`n")

        $stub = Join-Path $fixture 'stub.exe'
        [IO.File]::Copy($compiledStub, $stub)
        $stubBin = [IO.Directory]::CreateDirectory((Join-Path $fixture 'stub-bin')).FullName
        foreach ($name in 'ssh', 'winget', 'oh-my-posh', 'mise', 'fzf', 'zoxide') {
            [IO.File]::Copy($stub, (Join-Path $stubBin "$name.exe"))
        }
        $runtimeBin = Join-Path $fixture 'runtime-bin'
        $uvBin = Join-Path $fixture 'uv-bin'
        $goBin = Join-Path $fixture 'ecosystem-bin'
        # Resolve installed runtime and ecosystem tools before the synthetic completion fallbacks.
        $fallbackBin = [IO.Directory]::CreateDirectory((Join-Path $fixture 'completion-fallback-bin')).FullName
        foreach ($name in 'dlv', 'ruff') { [IO.File]::Copy($stub, (Join-Path $fallbackBin "$name.exe")) }
        $probeBins = @($stubBin, $runtimeBin, $uvBin, $goBin, $fallbackBin, $PSHOME, [IO.Path]::GetDirectoryName($chezmoi))
        $privateHome = [IO.Directory]::CreateDirectory((Join-Path $fixture 'process-home')).FullName
        $environment = @{
            PATH = ($probeBins + @([IO.Path]::GetDirectoryName($git), [Environment]::SystemDirectory)) -join ';'
            HOME = $privateHome; USERPROFILE = $privateHome
            LOCALAPPDATA = Join-Path $privateHome 'AppData/Local'
            APPDATA = Join-Path $privateHome 'AppData/Roaming'
            XDG_CONFIG_HOME = $null; XDG_DATA_HOME = $null; XDG_STATE_HOME = $null; XDG_CACHE_HOME = $null
            GIT_CONFIG_GLOBAL = $gitConfig; GIT_CONFIG_NOSYSTEM = '1'
            GIT_CONFIG_COUNT = $null; GIT_CONFIG_PARAMETERS = $null
            GIT_DIR = $null; GIT_WORK_TREE = $null; GIT_INDEX_FILE = $null
            GIT_OBJECT_DIRECTORY = $null; GIT_ALTERNATE_OBJECT_DIRECTORIES = $null; GIT_COMMON_DIR = $null
            GOBIN = $null; GOPATH = $null; GOENV = 'off'
            NO_COLOR = '1'
            DOTFILES_FORCE_REINSTALL = $null
            OH_MY_DEVENV_PROFILE_LOADED = $null
            OH_MY_DEVENV_PROFILE_FIXTURE = $null
            OH_MY_DEVENV_TEST_ECOSYSTEM = $fixture
            OH_MY_DEVENV_TEST_GO_BIN = $goBin
            OH_MY_DEVENV_TEST_HOME = $destination
            OH_MY_DEVENV_TEST_WINGET_LOG = $wingetLog
            OH_MY_DEVENV_TEST_WINGET_MANIFEST = Join-Path $manifestRoot 'system/winget-packages.json'
            OH_MY_DEVENV_WINDOWS_PROBE_BIN = $probeBins -join ';'
            UV_TOOL_DIR = Join-Path $fixture 'uv-tools'
            UV_TOOL_BIN_DIR = $uvBin
        }
        $chezmoiArgs = @("--config=$config", "--source=$source", "--destination=$destination")
        $stacks = @{}
        foreach ($stack in Get-KnownStack) { $stacks[$stack] = $stack -cnotin 'agents', 'python-tools' }
        $settings = @{
            sourceDir = $source; destDir = $destination
            persistentState = Join-Path $fixture 'state.boltdb'
            cacheDir = Join-Path $fixture 'cache'
            data = @{ name = 'Windows Pester'; email = 'fixture@example.invalid'; desktopBaseline = $false; stacks = $stacks }
            scriptEnv = @{
                OH_MY_DEVENV_WINDOWS_BACKUP_ROOT = $backupRoot
                OH_MY_DEVENV_WINDOWS_PROFILE_PATH = $profilePath
                OH_MY_DEVENV_WINDOWS_PATH_REGISTRY = $registry
                OH_MY_DEVENV_WINDOWS_PATH_STATE = $statePath
                OH_MY_DEVENV_WINDOWS_PROBE_BIN = $probeBins -join ';'
            }
        }
        Write-ApplyFixtureConfig
        $rendered = Invoke-ApplyFixtureChezmoi -Arguments @(
            '--override-data', ($settings.data | ConvertTo-Json -Compress), 'execute-template',
            '--init', '--file', (Join-Path $source '.chezmoi.toml.tmpl')
        )
        $renderedConfig = Join-Path $fixture 'rendered.toml'
        [IO.File]::WriteAllText($renderedConfig, $rendered.Stdout)
        $effective = (Invoke-NativeCommand -Executable $chezmoi -Environment $environment -WorkingDirectory $fixture `
            -Arguments @("--config=$renderedConfig", "--source=$source", 'dump-config', '--format=json')).Stdout |
            ConvertFrom-Json -AsHashtable
        $settings.interpreters = $effective.interpreters
        Write-ApplyFixtureConfig

        $overlays = @{}
        foreach ($overlay in Read-LocalOverlay -Manifest (Join-Path $manifestRoot 'local-overlays.tsv')) {
            $overlays[$overlay.Id] = Join-Path $destination (Expand-LocalOverlayLocation -Location $overlay.Location)
        }
        $overlays.ssh_config = $overlays.ssh_config.Replace('*', 'oh-my-devenv-fixture')
        $oldMise = "# pre-existing mise fixture`n"
        $oldProfile = "# pre-existing profile fixture`n"
        $overlayText = @{
            gitconfig = "[ohmydevenv]`n    fixture = loaded`n"
            mise = "[tools]`n`"npm:oh-my-devenv-fixture`" = `"1.2.3`"`n"
            powershell_profile = '$env:OH_MY_DEVENV_PROFILE_FIXTURE = ''loaded''' + "`nfunction prompt { 'overlay prompt> ' }`n"
            ssh_config = "# local SSH fixture`n"
        }
        foreach ($id in $overlayText.Keys) { Write-ApplyFixtureText -Path $overlays[$id] -Content $overlayText[$id] }
        Write-ApplyFixtureText -Path $miseConfig -Content $oldMise
        Write-ApplyFixtureText -Path $profilePath -Content $oldProfile
        $localData = Join-Path $destination 'AppData/Local'
        $completionDirectory = Get-PowerShellCompletionDirectory -LocalData $localData
        $unowned = Join-Path $completionDirectory 'oh-my-devenv-user-fixture.ps1'
        $unownedText = "throw 'Loaded a user-owned completion.'"
        Write-ApplyFixtureText -Path $unowned -Content $unownedText
        $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($registry)
        try { $key.SetValue('Path', $seedPath, 'ExpandString') }
        finally { $key.Dispose() }
        Write-ApplyFixtureMiseInventory
        $uninstallBackupRoot = Join-Path $fixture 'uninstall-backups'
        $uninstallArgs = @('-Config', $config, '-Destination', $destination, '-ProfilePath', $profilePath,
            '-BackupRoot', $uninstallBackupRoot, '-RegistryPath', $registry, '-StatePath', $statePath)
    }

    AfterAll {
        foreach ($path in $registryKeys) {
            [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($path, $false)
        }
    }

    It 'refuses an alternate desktop before writing the Terminal fragment or calling WinGet' {
        $settings.data.desktopBaseline = $true
        Write-ApplyFixtureConfig
        $failed = Invoke-ApplyFixtureChezmoi -Arguments @('apply', '--force') -AllowFailure
        $failed.ExitCode | Should -Not -Be 0
        ($failed.Stdout + $failed.Stderr) | Should -Match 'LocalAppData resolves to'
        [IO.Directory]::Exists((Join-Path $destination 'AppData/Local/Microsoft/Windows Terminal')) | Should -BeFalse
        [IO.File]::Exists($wingetLog) | Should -BeFalse
        [IO.Directory]::Exists($backupRoot) | Should -BeFalse
    }

    It 'stops Hook 00 before writes when <Prerequisite> is missing' -ForEach @(
        @{ Prerequisite = 'ssh'; Diagnostic = 'ssh is missing from PATH' }
        @{ Prerequisite = 'redistributable'; Diagnostic = 'vcruntime140\.dll.*Redistributable' }
    ) {
        $preflight = Join-Path $helpers 'preflight.ps1'
        if ($Prerequisite -ceq 'ssh') {
            [IO.File]::AppendAllText($preflight, @'

function Get-PathApplication {
    param([string]$Name, [switch]$Optional)
    if ($Name -cne 'ssh' -or -not $Optional) { throw "Unexpected lookup for '$Name'." }
    $null
}
'@ + "`n")
        } else {
            $emptySystem = [IO.Directory]::CreateDirectory((Join-Path $fixture 'empty-system')).FullName
            $escaped = [Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent($emptySystem)
            [IO.File]::AppendAllText($preflight, "`n`$PSDefaultParameterValues['Confirm-WindowsPrerequisite:SystemDirectory'] = '$escaped'`n")
        }
        $sentinel = "# pre-existing Git fixture`n"
        Write-ApplyFixtureText -Path $gitConfig -Content $sentinel
        $failed = Invoke-ApplyFixtureChezmoi -Arguments @('apply', '--force') -AllowFailure
        $failed.ExitCode | Should -Not -Be 0
        ($failed.Stdout + $failed.Stderr) | Should -Match $Diagnostic
        [IO.File]::ReadAllText($gitConfig) | Should -BeExactly $sentinel
        [IO.File]::Exists($profileBody) | Should -BeFalse
        [IO.Directory]::Exists($backupRoot) | Should -BeFalse
        [IO.File]::Exists($wingetLog) | Should -BeFalse
    }

    It 'rejects Git below the fixture floor before writing, backing up, or installing' {
        $floor = '99.0'
        [IO.File]::WriteAllText((Join-Path $manifestRoot 'git-min-version.txt'), "$floor`n")
        $sentinel = "# pre-existing Git fixture`n"
        Write-ApplyFixtureText -Path $gitConfig -Content $sentinel
        $observed = (Invoke-NativeCommand -Executable $git -Environment $environment -WorkingDirectory $fixture `
            -Arguments @('--version')).Stdout.Trim()
        $diagnostic = [regex]::Escape("Found '$observed'. Git $floor or newer is required for merge.conflictstyle = zdiff3.")
        $failed = Invoke-ApplyFixtureChezmoi -Arguments @('apply', '--force') -AllowFailure
        $failed.ExitCode | Should -Not -Be 0
        ($failed.Stdout + $failed.Stderr) | Should -Match $diagnostic
        Assert-ApplyFixtureCheckFailure -Diagnostic $diagnostic
        [IO.File]::ReadAllText($gitConfig) | Should -BeExactly $sentinel
        [IO.File]::Exists($profileBody) | Should -BeFalse
        [IO.Directory]::Exists($backupRoot) | Should -BeFalse
        [IO.File]::Exists($wingetLog) | Should -BeFalse
    }

    It 'stops apply and uninstall when a managed file cannot be backed up' {
        $oldGit = "# pre-existing Git fixture`n"
        Write-ApplyFixtureText -Path $gitConfig -Content $oldGit
        $originalAcl = Get-Acl -LiteralPath $gitConfig
        $deniedAcl = Get-Acl -LiteralPath $gitConfig
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        try {
            $deniedAcl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($identity.User, 'ReadData', 'Deny'))
        } finally { $identity.Dispose() }
        Set-Acl -LiteralPath $gitConfig -AclObject $deniedAcl
        try {
            $null = Get-FileAttribute -Path $gitConfig
            $readDenied = $false
            try { $null = [IO.File]::ReadAllBytes($gitConfig) }
            catch [UnauthorizedAccessException] { $readDenied = $true }
            $readDenied | Should -BeTrue
            $apply = Invoke-ApplyFixtureChezmoi -Arguments @('apply', '--force') -AllowFailure
            $apply.ExitCode | Should -Not -Be 0
            ($apply.Stdout + $apply.Stderr) | Should -Match 'Could not back up'
            $uninstall = Invoke-ApplyFixtureScript -Name 'uninstall.ps1' -Arguments ($uninstallArgs + '-Apply') -AllowFailure
            $uninstall.ExitCode | Should -Not -Be 0
            ($uninstall.Stdout + $uninstall.Stderr) | Should -Match '(?s)Pre-uninstall backup failed.*Could not back up'
        } finally {
            Set-Acl -LiteralPath $gitConfig -AclObject $originalAcl
        }
        [IO.File]::ReadAllText($gitConfig) | Should -BeExactly $oldGit
        [IO.File]::ReadAllText($miseConfig) | Should -BeExactly $oldMise
        [IO.File]::ReadAllText($profilePath) | Should -BeExactly $oldProfile
        [IO.File]::Exists($profileBody) | Should -BeFalse
        [IO.File]::Exists($wingetLog) | Should -BeFalse

        $failedRuns = @(Get-ChildItem -LiteralPath $uninstallBackupRoot -Directory -Force)
        $failedRuns.Count | Should -Be 1
        $partialFiles = @(Get-ChildItem -LiteralPath $failedRuns[0].FullName -File -Force -Recurse)
        $partialFiles.Count | Should -Be 1
        $partialFiles[0].FullName | Should -BeExactly (Get-BackupPath -Path $miseConfig -RunDirectory $failedRuns[0].FullName)
        [IO.File]::ReadAllText($partialFiles[0].FullName) | Should -BeExactly $oldMise
        [IO.Directory]::Move($uninstallBackupRoot, (Join-Path $fixture 'failed-uninstall-backup'))

        $null = Invoke-ApplyFixtureScript -Name 'uninstall.ps1' -Arguments ($uninstallArgs + '-Apply')
        $backupRuns = @(Get-ChildItem -LiteralPath $uninstallBackupRoot -Directory -Force)
        $backupRuns.Count | Should -Be 1
        [IO.File]::ReadAllText((Get-BackupPath -Path $miseConfig -RunDirectory $backupRuns[0].FullName)) | Should -BeExactly $oldMise
        [IO.File]::ReadAllText((Get-BackupPath -Path $gitConfig -RunDirectory $backupRuns[0].FullName)) | Should -BeExactly $oldGit
        [IO.File]::Exists($miseConfig) | Should -BeFalse
        [IO.File]::Exists($gitConfig) | Should -BeFalse
    }

    It 'rejects missing or ill-typed saved choices in check and apply' {
        foreach ($invalid in $null, 'false') {
            if ($null -eq $invalid) { $settings.data.Remove('desktopBaseline') }
            else { $settings.data.desktopBaseline = $invalid }
            Write-ApplyFixtureConfig
            Assert-ApplyFixtureCheckFailure -Diagnostic 'boolean desktopBaseline'
            $failed = Invoke-ApplyFixtureChezmoi -Arguments @('apply', '--force') -AllowFailure
            $failed.ExitCode | Should -Not -Be 0
            ($failed.Stdout + $failed.Stderr) | Should -Match 'boolean desktopBaseline'
        }
        $settings.data.desktopBaseline = $false
        foreach ($stack in Get-KnownStack) {
            $saved = $settings.data.stacks[$stack]
            $settings.data.stacks.Remove($stack)
            Write-ApplyFixtureConfig
            $diagnostic = [regex]::Escape("stacks.$stack")
            Assert-ApplyFixtureCheckFailure -Diagnostic $diagnostic
            $failed = Invoke-ApplyFixtureChezmoi -Arguments @('apply', '--force') -AllowFailure
            $failed.ExitCode | Should -Not -Be 0
            ($failed.Stdout + $failed.Stderr) | Should -Match $diagnostic
            $settings.data.stacks[$stack] = $saved
        }
        [IO.File]::Exists($wingetLog) | Should -BeFalse
        [IO.File]::Exists($profileBody) | Should -BeFalse
    }

    It 'verifies installed profile, completion, Git and Path failures through check.ps1' {
        $null = Invoke-ApplyFixture
        $completion = Join-Path $completionDirectory 'uv.ps1'
        $oldCompletion = [IO.File]::ReadAllBytes($completion)
        try {
            [IO.File]::Delete($completion)
            Assert-ApplyFixtureCheckFailure -Diagnostic 'Owned PowerShell completion:'
        } finally { [IO.File]::WriteAllBytes($completion, $oldCompletion) }

        $owned = @(Invoke-PowerShellCompletion -Action list -ManifestPath $completionManifest -LocalData $localData)
        $owned.Count | Should -BeGreaterThan 0
        $savedCompletions = @{}
        try {
            foreach ($path in $owned) {
                $savedCompletions[$path] = [IO.File]::ReadAllBytes($path)
                [IO.File]::WriteAllText($path, "$(Get-PowerShellCompletionMarker)`nthrow 'Fixture completion failed.'`n")
            }
            Assert-ApplyFixtureCheckFailure -Diagnostic 'PowerShell did not complete'
        } finally {
            foreach ($path in $savedCompletions.Keys) { [IO.File]::WriteAllBytes($path, $savedCompletions[$path]) }
        }

        $before = Read-UserPath -RegistryPath $registry
        $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($registry, $true)
        try {
            $key.DeleteValue('Path', $true)
            Assert-ApplyFixtureCheckFailure -Diagnostic 'Missing directories in the user Path'
        } finally {
            $key.SetValue('Path', $before.Value, $before.Kind)
            $key.Dispose()
        }

        $otherGit = $environment.Clone()
        $otherGit.GIT_CONFIG_GLOBAL = Join-Path $fixture 'alternate.gitconfig'
        Write-ApplyFixtureText -Path $otherGit.GIT_CONFIG_GLOBAL -Content "# alternate global config`n"
        $actualGit = [regex]::Escape($otherGit.GIT_CONFIG_GLOBAL.Replace('\', '/')) -replace '/', '[\\/]'
        $expectedGit = [regex]::Escape($gitConfig)
        Assert-ApplyFixtureCheckFailure -Diagnostic "Git global config paths '$actualGit' do not include managed file '$expectedGit'" `
            -ChildEnvironment $otherGit

        $installedProfile = [IO.File]::ReadAllText($profilePath)
        $installedBody = [IO.File]::ReadAllText($profileBody)
        try {
            [IO.File]::WriteAllText($profilePath, "return`n$installedProfile")
            Assert-ApplyFixtureCheckFailure -Diagnostic 'profile body did not run'
        } finally { [IO.File]::WriteAllText($profilePath, $installedProfile) }
        try {
            $entries = $before.Value -csplit ';'
            foreach ($entry in $entries) {
                $kept = ($entries | Where-Object { $_ -cne $entry }) -join ';'
                $kept = [Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent($kept)
                $body = @'
$env:PATH = '{0};' + $env:PATH
$env:OH_MY_DEVENV_PROFILE_LOADED = '1'
'@ -f $kept
                [IO.File]::WriteAllText($profileBody, $body)
                Assert-ApplyFixtureCheckFailure -Diagnostic ("The managed profile did not add.*" + [regex]::Escape($entry))
            }
        } finally { [IO.File]::WriteAllText($profileBody, $installedBody) }

        $themeName = Get-ManagedPoshThemeName
        $themeDirectory = [IO.Path]::GetDirectoryName($profileBody)
        $theme = Join-Path $themeDirectory $themeName
        $otherThemeName = 'alternate-' + $themeName
        $otherTheme = Join-Path $themeDirectory $otherThemeName
        try {
            [IO.File]::Copy($theme, $otherTheme)
            $mutatedBody = $installedBody.Replace($themeName, $otherThemeName)
            $mutatedBody | Should -Not -BeExactly $installedBody
            [IO.File]::WriteAllText($profileBody, $mutatedBody)
            $themeDetail = [regex]::Escape("Expected '$theme', got '$otherTheme'.")
            Assert-ApplyFixtureCheckFailure -Diagnostic "(?s)Oh My Posh did not load the managed theme\..*$themeDetail"
        } finally {
            [IO.File]::WriteAllText($profileBody, $installedBody)
            [IO.File]::Delete($otherTheme)
        }
        Assert-ApplyFixtureHealthy
    }

    It 'uses saved and explicit desktop choices when the checker selects agent launchers' {
        $null = Invoke-ApplyFixture
        # The checker should reach agent selection before any desktop asset probe.
        [IO.Directory]::Delete((Join-Path $source 'AppData'), $true)
        [IO.File]::WriteAllText((Join-Path $manifestRoot 'ecosystem/agent-clis.txt'), @'
fixture-core	https://fixture.invalid/sh	https://fixture.invalid/ps1	always
fixture-ui	https://fixture.invalid/sh	https://fixture.invalid/ps1	desktop
'@ + "`n")
        Write-ApplyFixtureText -Path (Join-Path $stubBin 'fixture-core.cmd') -Content "@echo fixture core version`r`n@exit /b 0"
        Write-ApplyFixtureText -Path (Join-Path $stubBin 'fixture-ui.cmd') -Content '@exit /b 29'
        $settings.data.stacks.agents = $true
        foreach ($saved in $true, $false) {
            $settings.data.desktopBaseline = $saved
            Write-ApplyFixtureConfig
            foreach ($explicit in $false, $true) {
                $selected = if ($explicit) { -not $saved } else { $saved }
                $additional = @(if ($explicit) { "-DesktopBaseline:`$$selected" })
                $result = Invoke-ApplyFixtureCheck -Additional $additional -AllowFailure
                $result.Stdout | Should -Match 'fixture-core fixture core version'
                if ($selected) {
                    $result.ExitCode | Should -Be 29
                    $result.Stderr | Should -Match 'fixture-ui\.cmd --version.*exit 29'
                    $result.Stdout | Should -Not -Match 'Agent launchers verified'
                } else {
                    $result.ExitCode | Should -Be 0 -Because ($result.Stdout + $result.Stderr)
                    $result.Stdout | Should -Match 'Agent launchers verified \(sign-in untested\)\. Optional secrets overlay: absent'
                }
            }
        }
    }

    It 'applies, reapplies, toggles Go and Python tools, uninstalls and restores verified backups' {
        $first = Invoke-ApplyFixture
        $first.Stdout | Should -Match 'Installed PowerShell completion:'
        $installedProfile = [IO.File]::ReadAllText($profilePath)
        $installedProfile | Should -Match ([regex]::Escape($oldProfile))
        $installedProfile | Should -Not -BeExactly $oldProfile
        $overlayProbe = Join-Path $fixture 'profile-overlay-probe.ps1'
        [IO.File]::WriteAllText($overlayProbe, @'
param([string]$ProfilePath)
. $ProfilePath
[Console]::WriteLine($env:OH_MY_DEVENV_PROFILE_FIXTURE)
[Console]::Write((prompt))
'@)
        $overlay = Invoke-NativeCommand -Executable $pwsh -WorkingDirectory $fixture -Environment $environment `
            -Arguments @('-NoProfile', '-NonInteractive', '-File', $overlayProbe, $profilePath)
        ($overlay.Stdout -split '\r?\n')[0] | Should -BeExactly 'loaded'
        $overlay.Stdout | Should -Match 'overlay prompt> $'
        $snapshot = @{}
        foreach ($seed in @(@{ Path = $miseConfig; Text = $oldMise }, @{ Path = $profilePath; Text = $oldProfile })) {
            $backupRuns = @(Get-ChildItem -LiteralPath $backupRoot -Directory | Where-Object {
                $copy = Get-BackupPath -Path $seed.Path -RunDirectory $_.FullName
                [IO.File]::Exists($copy) -and [IO.File]::ReadAllText($copy) -ceq $seed.Text
            })
            $backupRuns.Count | Should -Be 1
            $snapshot[$seed.Path] = $backupRuns[0].Name
        }
        $include = Invoke-NativeCommand -Executable $git -Environment $environment -WorkingDirectory $fixture `
            -Arguments @('config', '--file', $gitConfig, '--includes', '--show-origin', '--get', 'ohmydevenv.fixture')
        $include.Stdout.TrimEnd() | Should -Match '\sloaded$'
        Assert-FixtureGitDefault -Fixture $fixture -GitExecutable $git -GitConfig $gitConfig -GitOverlay $overlays.gitconfig

        $selection = @(Get-KnownStack | Where-Object { $settings.data.stacks[$_] })
        $goTools = @(Read-GoToolManifest -Path $goManifest)
        $uvTools = @(Read-UvToolManifest -Path $uvManifest -EnabledStacks @(Get-KnownStack))
        $pythonTools = @($uvTools | Where-Object { $_.Stack -ceq 'python-tools' })
        $firstCalls = @(
            'mise install'
            $goTools | ForEach-Object { "go install $($_.Spec)" }
            $uvTools | Where-Object { -not $_.Stack -or $_.Stack -cin $selection } | ForEach-Object { "uv install $($_.Spec)" }
        )
        $callLog = [IO.File]::ReadAllText($ecosystemLog)
        $callLog.TrimEnd() | Should -BeExactly ($firstCalls -join "`n")
        foreach ($tool in $pythonTools) {
            [IO.File]::Exists((Join-Path $uvBin "$($tool.Name).exe")) | Should -BeFalse
            [IO.Directory]::Exists((Join-Path $environment.UV_TOOL_DIR $tool.Name)) | Should -BeFalse
        }
        $pathAfterApply = Read-UserPath -RegistryPath $registry
        $record = @(Read-UserPathRecord -StatePath $statePath)
        $recordKeys = @($record | ForEach-Object { ConvertTo-PathKey -Path $_ })
        $expectedKeys = @((Join-Path $fixture 'shims'), (Join-Path $privateHome 'go/bin') |
            ForEach-Object { ConvertTo-PathKey -Path $_ })
        ($recordKeys -join ';') | Should -BeExactly ($expectedKeys -join ';')
        $pathAfterApply.Value | Should -BeExactly ($seedPath + ';' + ($record -join ';'))
        $recordHash = (Get-FileHash -LiteralPath $statePath).Hash
        $goCompletion = Join-Path $completionDirectory 'dlv.ps1'
        $pythonCompletion = Join-Path $completionDirectory 'ruff.ps1'
        $coreCompletion = Join-Path $completionDirectory 'uv.ps1'
        $ownedOptions = @{ Action = 'list'; ManifestPath = $completionManifest; LocalData = $localData }
        $owned = @(Invoke-PowerShellCompletion @ownedOptions)
        $owned | Should -Contain $goCompletion
        $owned | Should -Contain $coreCompletion
        $owned | Should -Not -Contain $pythonCompletion
        $generatorLog = Join-Path $fixture 'completion-generators.log'
        $generatorCalls = [IO.File]::ReadAllText($generatorLog)
        $generatorCalls | Should -Match '(?m)^uv$'
        $completionState = foreach ($path in $owned) {
            [IO.File]::SetLastWriteTimeUtc($path, [datetime]'2020-01-01Z')
            @{ Path = $path; Time = [IO.File]::GetLastWriteTimeUtc($path); Hash = (Get-FileHash -LiteralPath $path).Hash }
        }

        [IO.File]::WriteAllText($profilePath, $oldProfile)
        [IO.File]::WriteAllText($generatorLog, '')
        $reapply = Invoke-ApplyFixture
        $reapply.Stdout | Should -Not -Match 'Syncing mise-managed|Syncing ecosystem tools|Installing agent CLIs|Installing jdx\.mise'
        [IO.File]::ReadAllText($profilePath) | Should -BeExactly $installedProfile
        [IO.File]::ReadAllText($generatorLog) | Should -BeExactly $generatorCalls
        foreach ($file in $completionState) {
            [IO.File]::GetLastWriteTimeUtc($file.Path) | Should -Be $file.Time
            (Get-FileHash -LiteralPath $file.Path).Hash | Should -BeExactly $file.Hash
        }
        [IO.File]::ReadAllText($ecosystemLog) | Should -BeExactly $callLog
        (Read-UserPath -RegistryPath $registry).Value | Should -BeExactly $pathAfterApply.Value
        (Read-UserPath -RegistryPath $registry).Kind | Should -Be $pathAfterApply.Kind
        (Get-FileHash -LiteralPath $statePath).Hash | Should -BeExactly $recordHash

        $orphaned = @{}
        foreach ($stack in 'go', 'python-tools') {
            $completion = if ($stack -ceq 'go') { $goCompletion } else { $pythonCompletion }
            $transitions = if ($stack -ceq 'go') { $false, $false, $true, $false } else { $true, $false, $false, $true, $false }
            foreach ($enabled in $transitions) {
                $changed = $settings.data.stacks[$stack] -ne $enabled
                $settings.data.stacks[$stack] = $enabled
                Write-ApplyFixtureConfig
                if ($stack -ceq 'go') { Write-ApplyFixtureMiseInventory }
                $callsBefore = [IO.File]::ReadAllLines($ecosystemLog).Length
                $expected = @(if ($changed) {
                    if ($stack -ceq 'go') { 'mise install' }
                    foreach ($tool in $uvTools) {
                        if ($tool.Stack -and -not $settings.data.stacks[$tool.Stack]) { continue }
                        if ($tool.Stack -ceq 'python-tools') {
                            $venv = Join-Path $environment.UV_TOOL_DIR "$($tool.Name)/pyvenv.cfg"
                            if ([IO.File]::Exists($venv) -and [IO.File]::ReadAllText($venv) -ceq 'version_info = 0.0.0') {
                                "uv uninstall $($tool.Name)"
                            }
                            "uv install $($tool.Spec)"
                        } elseif (-not $tool.Version) {
                            "uv install $($tool.Spec)"
                        }
                    }
                })
                $apply = Invoke-ApplyFixture
                ($apply.Stdout -match 'Syncing ecosystem tools') | Should -Be $changed
                ($apply.Stdout -match 'Syncing mise-managed') | Should -Be ($stack -ceq 'go' -and $changed)
                $calls = @([IO.File]::ReadAllLines($ecosystemLog) | Select-Object -Skip $callsBefore)
                # The first Python disable preserves stale environments. The next enable rebuilds them.
                if ($stack -ceq 'python-tools' -and $enabled) {
                    foreach ($tool in $pythonTools) {
                        Write-ApplyFixtureText -Path (Join-Path $environment.UV_TOOL_DIR "$($tool.Name)/pyvenv.cfg") `
                            -Content 'version_info = 0.0.0'
                    }
                }
                if ($stack -ceq 'go' -and $enabled) {
                    foreach ($tool in $goTools) {
                        $apply.Stdout | Should -Match ([regex]::Escape("$($tool.Spec) is already up to date"))
                    }
                }
                ($calls -join "`n") | Should -BeExactly ($expected -join "`n")
                (Test-OwnedPowerShellCompletion -Path $completion) | Should -Be $enabled
                if ($enabled) { $orphaned[$completion] = [IO.File]::ReadAllBytes($completion) }
                (Test-OwnedPowerShellCompletion -Path $coreCompletion) | Should -BeTrue
                [IO.File]::ReadAllText($unowned) | Should -BeExactly $unownedText
                foreach ($tool in $goTools) { [IO.File]::Exists((Join-Path $goBin "$($tool.Name).exe")) | Should -BeTrue }
                (Read-UserPath -RegistryPath $registry).Value | Should -BeExactly $pathAfterApply.Value
                (Get-FileHash -LiteralPath $statePath).Hash | Should -BeExactly $recordHash
            }
        }
        foreach ($tool in $uvTools | Where-Object { -not $_.Stack -or $_.Stack -ceq 'python-tools' -or $settings.data.stacks[$_.Stack] }) {
            [IO.File]::Exists((Join-Path $uvBin "$($tool.Name).exe")) | Should -BeTrue
        }
        @([IO.File]::ReadAllLines($wingetLog) -ceq 'import').Count | Should -Be 1

        $explicitCheck = Join-Path $fixture 'check-explicit-stack.ps1'
        [IO.File]::WriteAllText($explicitCheck, @'
param([string]$Checker, [string]$Config, [string]$Destination, [string]$Stacks)
$selected = ConvertFrom-Json -InputObject $Stacks -NoEnumerate
& $Checker -Config $Config -Destination $Destination -EnabledStacks $selected -DesktopBaseline:$false
exit $LASTEXITCODE
'@)
        $effectiveStacks = @(Get-KnownStack | Where-Object { $settings.data.stacks[$_] })
        $settings.data.stacks.go = $true
        try {
            Write-ApplyFixtureConfig
            $null = Invoke-NativeCommand -Executable $pwsh -WorkingDirectory $fixture -Environment $environment -Arguments @(
                '-NoProfile', '-NonInteractive', '-File', $explicitCheck, (Join-Path $helpers 'check.ps1'),
                $config, $destination, (ConvertTo-Json -InputObject $effectiveStacks -Compress)
            )
        } finally {
            $settings.data.stacks.go = $false
            Write-ApplyFixtureConfig
        }

        foreach ($path in $orphaned.Keys) { [IO.File]::WriteAllBytes($path, $orphaned[$path]) }
        $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($registry, $true)
        try { $key.SetValue('Path', "$($pathAfterApply.Value);$($record[0])", $pathAfterApply.Kind) }
        finally { $key.Dispose() }
        $preview = Invoke-ApplyFixtureScript -Name 'uninstall.ps1' -Arguments $uninstallArgs
        foreach ($entry in $record) { $preview.Stdout | Should -Match ([regex]::Escape("remove user Path entry '$entry'")) }
        [IO.File]::ReadAllText($profilePath) | Should -BeExactly $installedProfile
        (Read-UserPath -RegistryPath $registry).Value | Should -BeExactly "$($pathAfterApply.Value);$($record[0])"
        $null = Invoke-ApplyFixtureScript -Name 'uninstall.ps1' -Arguments ($uninstallArgs + '-Apply')
        (Read-UserPath -RegistryPath $registry).Value | Should -BeExactly "$seedPath;$($record[0])"
        (Read-UserPath -RegistryPath $registry).Kind | Should -Be $pathAfterApply.Kind
        [IO.File]::Exists($statePath) | Should -BeFalse
        @(Invoke-PowerShellCompletion @ownedOptions).Count | Should -Be 0
        [IO.File]::ReadAllText($unowned) | Should -BeExactly $unownedText
        [IO.File]::ReadAllText($profilePath) | Should -BeExactly $oldProfile
        [IO.File]::Exists($miseConfig) | Should -BeFalse

        # The public restore command requires HOME to equal the configured destination.
        $restoreEnvironment = $environment.Clone()
        $restoreEnvironment.HOME = $restoreEnvironment.USERPROFILE = $destination
        $restoreEnvironment.OH_MY_DEVENV_WINDOWS_PROFILE_PATH = $profilePath
        foreach ($seed in $miseConfig, $profilePath) {
            $restore = @('--config', $config, 'restore', $snapshot[$seed])
            $null = Invoke-ApplyFixtureScript -Name 'omd.ps1' -Arguments $restore -ChildEnvironment $restoreEnvironment
            [IO.File]::Exists($miseConfig) | Should -Be ($seed -ceq $profilePath)
            $null = Invoke-ApplyFixtureScript -Name 'omd.ps1' -Arguments ($restore + '--apply') -ChildEnvironment $restoreEnvironment
        }
        [IO.File]::ReadAllText($miseConfig) | Should -BeExactly $oldMise
        [IO.File]::ReadAllText($profilePath) | Should -BeExactly $oldProfile
        [IO.File]::ReadAllText((Get-BackupPath -Path $miseConfig -RunDirectory (Join-Path $backupRoot $snapshot[$miseConfig]))) |
            Should -BeExactly $oldMise
        foreach ($id in $overlayText.Keys) { [IO.File]::ReadAllText($overlays[$id]) | Should -BeExactly $overlayText[$id] }
    }
}
