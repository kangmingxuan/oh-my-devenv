[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '',
    Justification = 'Pester shares the catalog prepared in BeforeAll with the test cases.')]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Describe 'Windows check report' {
    BeforeAll {
        $helpers = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
        $source = [IO.Path]::GetFullPath((Join-Path $helpers '../..'))
        . (Join-Path $helpers 'common.ps1')
        . (Join-Path $helpers 'check-report.ps1')
        $manifest = Join-Path $source 'bootstrap/manifests/checks.tsv'
        $catalog = Read-CheckCatalog -Path $manifest
    }

    It 'round trips Unicode and control characters and preserves status and repair types' {
        $detail = 'quote " and backslash \ ' + "`t`r`n$([char]1)$([char]0) 日本語"
        $repair = 'Write-Output ''日本語'''
        $findings = @(
            ConvertTo-CheckRecord -Catalog $catalog -Id system.version -Status ok -Detail $detail
            ConvertTo-CheckRecord -Catalog $catalog -Id overlay.audit -Status warn -Detail 'Synthetic warning'
            ConvertTo-CheckRecord -Catalog $catalog -Id managed.files -Status error -Detail 'Synthetic error' -Repair $repair
            ConvertTo-CheckRecord -Catalog $catalog -Id desktop.assets -Status skip -Detail 'Synthetic skip'
        )
        $document = ConvertTo-CheckReport -Checks $findings
        $document | Should -Match '\A\{"schemaVersion":1,"checks":\['
        $document | Should -Not -Match '[^\x00-\x7F]'
        $parsed = Read-CheckReport -Document $document -Catalog $catalog -ExitCode 1 -Required system.version
        $parsed.schemaVersion | Should -Be 1
        ($parsed.checks.status -join ',') | Should -BeExactly 'ok,warn,error,skip'
        $parsed.checks[0].detail | Should -BeExactly $detail
        $parsed.checks[0].repair | Should -BeNullOrEmpty
        $document | Should -Match '"repair":null'
        $parsed.checks[2].repair | Should -BeExactly $repair
        { Read-CheckReport -Document $document -Catalog $catalog -ExitCode 0 } | Should -Throw '*exit code*'
        { Read-CheckReport -Document "$document$document" -Catalog $catalog -ExitCode 1 } | Should -Throw '*'
    }

    It 'requires the exact uninstall error ID and a matching failure exit' {
        $validation = @{ Catalog = $catalog; RequiredError = 'managed.files' }
        $missing = ConvertTo-CheckRecord -Catalog $catalog -Id managed.files -Status error -Detail 'Missing managed file.'
        $document = ConvertTo-CheckReport -Checks @($missing)
        { Read-CheckReport @validation -Document $document -ExitCode 1 } | Should -Not -Throw
        { Read-CheckReport @validation -Document $document -ExitCode 0 } | Should -Throw '*exit code*'
        $other = ConvertTo-CheckRecord -Catalog $catalog -Id system.version -Status error -Detail 'Unrelated failure.'
        $warning = ConvertTo-CheckRecord -Catalog $catalog -Id managed.files -Status warn -Detail 'Only a warning.'
        $wrong = ConvertTo-CheckReport -Checks @($other, $warning)
        { Read-CheckReport @validation -Document $wrong -ExitCode 1 } | Should -Throw '*managed.files*'
        { Read-CheckReport @validation -Document '' -ExitCode 1 } | Should -Throw
    }

    It 'rejects malformed syntax, unsupported versions, and missing or duplicated healthy evidence' {
        $required = @('system.version', 'runtime.mise', 'ecosystem.go', 'ecosystem.uv')
        $subjects = @{
            'system.version' = @('chezmoi:', 'git:', 'mise:', 'ssh:')
            'runtime.mise' = @('mise ls --missing:', 'mise profile commands:')
        }
        $findings = @(
            foreach ($entry in $subjects.GetEnumerator()) {
                foreach ($subject in $entry.Value) {
                    ConvertTo-CheckRecord -Catalog $catalog -Id $entry.Key -Status ok -Detail "$subject verified."
                }
            }
            ConvertTo-CheckRecord -Catalog $catalog -Id ecosystem.uv -Status ok -Detail 'Fixture uv tools verified.'
            ConvertTo-CheckRecord -Catalog $catalog -Id ecosystem.go -Status ok -Detail 'Fixture tools verified.'
        )
        $document = ConvertTo-CheckReport -Checks $findings
        $validation = @{ Catalog = $catalog; ExitCode = 0; Required = $required; RequiredSubject = $subjects }
        { Read-CheckReport @validation -Document $document } | Should -Not -Throw
        foreach ($invalid in @("$document/* comment */", ($document -replace '\](?=[,}])', ',]'),
            ($document.Replace('"schemaVersion":1', '"schemaVersion":1.0')))) {
            { Read-CheckReport @validation -Document $invalid } | Should -Throw
        }
        $skip = ConvertTo-CheckRecord -Catalog $catalog -Id ecosystem.go -Status skip -Detail 'Synthetic skip.'
        $missingEcosystem = @($findings | Where-Object id -CNE ecosystem.go)
        $missingVersion = @($findings | Where-Object detail -CNE 'ssh: verified.')
        $missingMise = @($findings | Where-Object detail -CNE 'mise ls --missing: verified.')
        $duplicateSubject = $findings + ($findings | Where-Object detail -CEQ 'chezmoi: verified.')
        foreach ($invalid in @(
            (ConvertTo-CheckReport -Checks $missingEcosystem)
            (ConvertTo-CheckReport -Checks ($findings + $skip))
            (ConvertTo-CheckReport -Checks $missingVersion)
            (ConvertTo-CheckReport -Checks $missingMise)
            (ConvertTo-CheckReport -Checks $duplicateSubject)
        )) {
            { Read-CheckReport @validation -Document $invalid } | Should -Throw
        }
    }

    It 'rejects unknown and Unix-only IDs' {
        foreach ($id in 'unknown.id', 'managed.omd') {
            { ConvertTo-CheckRecord -Catalog $catalog -Id $id -Status ok -Detail 'Invalid fixture' } |
                Should -Throw '*Unknown Windows check ID*'
        }
    }

    Context 'The shared check catalog corpus' {
        BeforeDiscovery {
            . (Join-Path $PSScriptRoot 'fixtures/parser-cases.ps1')
            $cases = @(Read-ParserCase -FileName 'check-catalog-cases.tsv' -Columns @('CaseName', 'RowText', 'Outcome'))
            $baseline = ($cases | Where-Object { $_.Outcome -ceq 'ok' }).RowText
            foreach ($row in $cases) { $row.Baseline = $baseline }
        }

        BeforeAll {
            . (Join-Path $PSScriptRoot 'fixtures/parser-cases.ps1')
        }

        It 'derives the layer from the ID in <CaseName>' -ForEach @($cases | Where-Object { $_.Outcome -ceq 'ok' }) {
            $path = Join-Path $TestDrive 'catalog.tsv'
            [IO.File]::WriteAllText($path, (ConvertFrom-ParserFixtureText -Text $RowText))
            $entry = (Read-CheckCatalog -Path $path)['fixture.probe']
            $entry.Layer | Should -BeExactly 'fixture'
            $entry.Owner | Should -BeExactly 'team'
            $entry.Platform | Should -BeExactly 'both'
        }

        It 'rejects <CaseName>' -ForEach @($cases | Where-Object { $_.Outcome -ceq 'reject' }) {
            $path = Join-Path $TestDrive 'catalog.tsv'
            $text = ConvertFrom-ParserFixtureText -Text "$Baseline\n$RowText"
            [IO.File]::WriteAllText($path, $text)
            { Read-CheckCatalog -Path $path } | Should -Throw '*Invalid check catalog row*'
        }
    }

    Context 'checker process with stubbed commands' -Skip:(-not $IsWindows) {
        BeforeAll {
            $fixtureRoot = Join-Path $TestDrive 'checker fixture'
            $fixtureWindows = [IO.Directory]::CreateDirectory((Join-Path $fixtureRoot 'bootstrap/windows')).FullName
            $fixtureManifests = [IO.Directory]::CreateDirectory((Join-Path $fixtureRoot 'bootstrap/manifests')).FullName
            $stackInventory = Join-Path $fixtureManifests 'stacks.txt'
            $fixtureEnvironment = [IO.Directory]::CreateDirectory((Join-Path $fixtureRoot 'dot_config/oh-my-devenv/powershell')).FullName
            $fixtureHome = [IO.Directory]::CreateDirectory((Join-Path $fixtureRoot 'destination')).FullName
            $checker = Join-Path $fixtureWindows 'check.ps1'
            foreach ($file in 'check.ps1', 'check-report.ps1', 'common.ps1', 'backup.ps1', 'local-overlays.ps1', 'system-packages.ps1',
                'profile.ps1', 'user-path.ps1', 'configured-user-path.ps1', 'desktop.ps1', 'ecosystem.ps1', 'stack-selection.ps1') {
                [IO.File]::Copy((Join-Path $helpers $file), (Join-Path $fixtureWindows $file))
            }
            [IO.File]::Copy((Join-Path $helpers 'bootstrap-env.ps1'), (Join-Path $fixtureWindows 'bootstrap-env-fixture.ps1'))
            [IO.File]::Copy($manifest, (Join-Path $fixtureManifests 'checks.tsv'))
            foreach ($file in 'environment.ps1', 'overlay-audit.ps1') {
                [IO.File]::Copy((Join-Path $source "dot_config/oh-my-devenv/powershell/$file"),
                    (Join-Path $fixtureEnvironment $file))
            }
            foreach ($file in 'git-version.ps1', 'mise.ps1', 'check-user-path.ps1', 'completions.ps1') {
                [IO.File]::WriteAllText((Join-Path $fixtureWindows $file), '')
            }
            [IO.File]::WriteAllText((Join-Path $fixtureEnvironment 'init-cache.ps1'), '')
            $ecosystemDirectory = [IO.Directory]::CreateDirectory((Join-Path $fixtureManifests 'ecosystem')).FullName
            $packageFixture = @{ Sources = @(@{
                SourceDetails = @{
                    Name = 'winget'; Type = 'Microsoft.PreIndexed.Package'; Identifier = 'Microsoft.Winget.Source_8wekyb3d8bbwe'
                }
                Packages = @(@{ PackageIdentifier = 'Example.System'; Scope = 'user' })
            }) }
            $systemDirectory = [IO.Directory]::CreateDirectory((Join-Path $fixtureManifests 'system')).FullName
            $desktopDirectory = [IO.Directory]::CreateDirectory((Join-Path $fixtureManifests 'desktop')).FullName
            $systemManifest = Join-Path $systemDirectory 'winget-packages.json'
            [IO.File]::WriteAllText($systemManifest, (ConvertTo-Json -InputObject $packageFixture -Depth 6))
            $packageFixture.Sources[0].Packages[0].PackageIdentifier = 'Example.Desktop'
            [IO.File]::WriteAllText((Join-Path $desktopDirectory 'winget-packages.json'), (ConvertTo-Json -InputObject $packageFixture -Depth 6))
            [IO.File]::WriteAllText((Join-Path $fixtureWindows 'bootstrap-env.ps1'), @'
. (Join-Path $PSScriptRoot 'bootstrap-env-fixture.ps1')
function Read-LocalOverlay {
    if ($env:CHECK_FIXTURE_CASE -cne 'missing-bootstrap') {
        @{ Id = 'bootstrap_env'; Location = '$HOME/bootstrap-data/bootstrap.env'; Match = 'exact'; Platform = 'both'; Sensitivity = 'standard' }
    }
    switch -CaseSensitive ($env:CHECK_FIXTURE_CASE) {
        'profile-overlay' { @{ Id = 'fixture'; Location = '$HOME/profile.ps1'; Match = 'exact'; Platform = 'windows'; Sensitivity = 'standard' } }
        'warn' { @{ Id = 'fixture'; Location = '$HOME/fixture.env'; Match = 'exact'; Platform = 'windows'; Sensitivity = 'standard' } }
        'glob' { @{ Id = 'fixture'; Location = '$HOME/*.hook'; Match = 'glob'; Platform = 'windows'; Sensitivity = 'standard' } }
        'clean-link' { @{ Id = 'clean'; Location = '$HOME/clean.env'; Match = 'exact'; Platform = 'windows'; Sensitivity = 'standard' } }
        'dangling-link' { @{ Id = 'fixture'; Location = '$HOME/dangling.env'; Match = 'exact'; Platform = 'windows'; Sensitivity = 'standard' } }
        'directory-link' { @{ Id = 'fixture'; Location = '$HOME/links/*.env'; Match = 'glob'; Platform = 'windows'; Sensitivity = 'standard' } }
        'secret-link' { @{ Id = 'fixture'; Location = '$HOME/secret.env'; Match = 'exact'; Platform = 'windows'; Sensitivity = 'secret' } }
    }
}
function Get-CompletionLocalData { param($Destination) $Destination }
function Get-OwnedInitCacheFile {
    if ($env:CHECK_FIXTURE_CASE -ceq 'cache-conflict') { throw 'Unsafe fixture cache path: private sentinel' }
}
function Update-HookPath {
    if ($env:CHECK_FIXTURE_CASE -ceq 'managed-path') { $env:PATH = 'fixture managed Path' }
}
function Get-PathApplication {
    param($Name)
    if ($Name -ceq 'ssh' -and $env:CHECK_FIXTURE_CASE -ceq 'missing-ssh') { throw 'Unavailable executable: private sentinel' }
    if ($Name -ceq 'chezmoi' -and $env:CHECK_FIXTURE_CASE -ceq 'managed-path' -and $env:PATH -cne 'fixture managed Path') {
        throw 'Chezmoi is available on the managed Path only.'
    }
    if ($Name -ceq 'fixture-tool.exe') {
        $directory = if ($env:CHECK_FIXTURE_CASE -like '*-shadow') { 'C:\shadow' } else { 'C:\managed' }
        return @{ Source = Join-Path $directory $Name }
    }
    @{ Source = $Name }
}
function Confirm-GitVersion { 'git version fixture' }
function Read-ProfileFile {
    if ($env:CHECK_FIXTURE_CASE -ceq 'profile-line') { return @{ Content = '# original' } }
    @{ Content = 'fixture profile' }
}
function Get-ManagedProfilePattern { 'fixture profile' }
function Confirm-MiseToolchain {}
function Get-ManagedProfilePathEntry {
    if ($env:CHECK_FIXTURE_CASE -ceq 'path-invalid') { return 'relative' }
    'C:\fixture\shims'
}
function Read-UserPath {
    param($RegistryPath)
    if ($env:CHECK_FIXTURE_CASE -ceq 'script-env') {
        if ($RegistryPath -cne 'Configured') { throw 'Wrong registry target.' }
        if ($env:OH_MY_DEVENV_WINDOWS_PATH_REGISTRY -cne 'FIXTURE' -or $env:OH_MY_DEVENV_WINDOWS_PATH_STATE -or
            $env:OH_MY_DEVENV_WINDOWS_PROFILE_PATH -cne (Join-Path $env:CHECK_FIXTURE_HOME 'missing.ps1')) {
            throw 'The checker leaked Hook 15 overrides.'
        }
    }
    if ($env:CHECK_FIXTURE_CASE -ceq 'path-type') { throw 'Unsupported user Path value type.' }
    $value = if ($env:CHECK_FIXTURE_CASE -notlike 'path-*') { 'C:\fixture\shims' }
    @{ Kind = 'String'; Value = $value }
}
function Write-MiseUserPathWarning {}
function Get-ManagedMiseTool {
    param($Chezmoi, $Config, $EnabledStacks, $SourceRoot)
    if ($env:CHECK_FIXTURE_CASE -ceq 'mise-render-error') { throw 'Could not render fixture mise tools.' }
    'tool'
}
function Get-MiseProfileCommand {
    param([Parameter(Mandatory)]$ConfigPath, [Parameter(Mandatory)]$ShimsDirectory, [Parameter(Mandatory)][string[]]$ManagedTools)
    @{ Name = "$($ManagedTools[0]).exe"; Version = 'fixture' }
}
function Get-MiseToolExecutable { param($Name) $Name }
function Get-GoToolBin { 'C:\managed' }
function Get-GoToolBuildInfo {
    $version = if ($env:CHECK_FIXTURE_CASE -ceq 'go-error') { 'v0.0.1' } else { 'v1.2.3' }
    @{ Stdout = "`tpath`texample.invalid/fixture-tool`n`tmod`texample.invalid`t$version`thash" }
}
function Get-PythonVersion { '3.13.0' }
function Get-UvToolEnvironmentProblem {
    if ($env:CHECK_FIXTURE_CASE -ceq 'uv-error') { 'stale Python environment' }
}
function Get-DesktopLocalData { $env:CHECK_FIXTURE_HOME }
function Get-DesktopFontTarget { @{} }
function Read-DesktopFontManifest { @{ Family = 'Fixture' } }
function Confirm-DesktopFont {}
function Invoke-PowerShellCompletion {}
function Read-CompletionManifest { @{ Name = 'fixture' } }
function Confirm-ManagedProfile {
    Write-LogOk -Name 'PowerShell profile' -Detail 'Fixture profile probe.'
    $true
}
function Test-SshConfigRead { $true }
function Invoke-GlobalMise {
    param($Arguments)
    if ($Arguments[0] -ceq '--version') { [IO.File]::WriteAllText($env:CHECK_FIXTURE_MISE_VERSION, 'probed') }
    @{ Stdout = 'mise fixture' }
}
function Invoke-NativeCommand {
    param($Executable, $Arguments)
    if ($Executable -ceq 'uv') {
        if ($Arguments[1] -ceq 'list') { return @{ Stdout = 'fixture-tool v1.2.3' } }
        return @{ Stdout = 'C:\managed' }
    }
    if ('{{ includeTemplate "enabled-stacks" . }}' -cin $Arguments) {
        if ($env:CHECK_FIXTURE_CASE -ceq 'invalid-saved-stack') { throw 'chezmoi configuration requires a boolean stacks.fixture.' }
        return @{ Stdout = '' }
    }
    if ($Arguments[0] -ceq 'execute-template') { return @{ Stdout = $env:CHECK_FIXTURE_CONFIG } }
    if ($Executable -ceq 'chezmoi' -and 'dump-config' -cin $Arguments) {
        if ($env:CHECK_FIXTURE_CASE -ceq 'unreadable-script-env') { throw 'Cannot read scriptEnv.' }
        if ($env:CHECK_FIXTURE_CASE -cne 'script-env') { return @{ Stdout = '{}' } }
        if ("--config=$env:CHECK_FIXTURE_CONFIG" -cnotin $Arguments) { throw 'Wrong configuration.' }
        $output = & chezmoi @Arguments
        if ($LASTEXITCODE -ne 0) { throw 'Cannot dump the fixture configuration.' }
        return @{ Stdout = $output -join "`n" }
    }
    if ($Executable -ceq 'chezmoi' -and 'data' -cin $Arguments) {
        $state = $Arguments | Where-Object { $_ -clike '--persistent-state=*' }
        if (-not $state) { throw 'Missing isolated state for data.' }
        $directory = [IO.Path]::GetDirectoryName($state.Substring('--persistent-state='.Length))
        if (-not [IO.Directory]::Exists($directory)) { throw 'Missing temporary directory.' }
        [IO.File]::WriteAllText($env:CHECK_FIXTURE_STATE_LOG, $directory)
        if ($env:CHECK_FIXTURE_CASE -ceq 'unreadable') { throw 'Cannot read saved data.' }
        if ($env:CHECK_FIXTURE_CASE -cin 'invalid-saved', 'invalid-saved-desktop') { return @{ Stdout = '{"desktopBaseline":"false"}' } }
        $saved = @{ desktopBaseline = $false; stacks = @{ fixture = $env:CHECK_FIXTURE_CASE -ceq 'empty-stacks'; go = $false } }
        return @{ Stdout = ConvertTo-Json -InputObject $saved -Compress }
    }
    if ($Executable -ceq 'chezmoi' -and 'managed' -cin $Arguments) {
        if ($env:CHECK_FIXTURE_CASE -ceq 'listing-failure') { throw 'Fixture listing failure.' }
        $override = $Arguments | Where-Object { $_ -clike '--override-data=*' }
        $selection = ConvertFrom-Json -InputObject ($override -creplace '^--override-data=', '')
        if ($selection.stacks.fixture -isnot [bool] -or ($selection.stacks.fixture -ne ($env:CHECK_FIXTURE_CASE -cin 'enabled-stack', 'direct-stack')) -or
            $selection.desktopBaseline -ne ($env:CHECK_FIXTURE_CASE -cin 'desktop-package', 'desktop-on', 'profile-error', 'direct-desktop', 'fragment-invalid')) {
            throw 'The managed listing did not reflect the effective selection.'
        }
        if ($env:CHECK_FIXTURE_CASE -ceq 'empty-managed') { return @{ Stdout = '' } }
        $paths = @(
            if ($env:CHECK_FIXTURE_CASE -cin 'error', 'desktop-on', 'enabled-stack', 'empty-stacks', 'unreadable', 'invalid-saved', 'direct-stack', 'direct-desktop') {
                Join-Path $env:CHECK_FIXTURE_HOME 'absent/.gitconfig'
            }
            if ($env:CHECK_FIXTURE_CASE -ceq 'directory') { Join-Path $env:CHECK_FIXTURE_HOME 'links' }
            if ($env:CHECK_FIXTURE_CASE -ceq 'dangling') { Join-Path $env:CHECK_FIXTURE_HOME 'dangling.env' }
            Join-Path $env:CHECK_FIXTURE_HOME '.gitconfig'
            if ($env:CHECK_FIXTURE_CASE -ceq 'missing-new') { Join-Path $env:CHECK_FIXTURE_HOME 'missing/new file.txt' }
            Join-Path $env:CHECK_FIXTURE_HOME 'nested/new file.txt'
            Join-Path $env:CHECK_FIXTURE_HOME 'AppData/Local/Microsoft/Windows Terminal/Fragments/oh-my-devenv/desktop.json'
        )
        return @{ Stdout = $paths -join "`r`n" }
    }
    if ($Arguments[0] -ceq 'var') { return @{ Stdout = Join-Path $env:CHECK_FIXTURE_HOME '.gitconfig' } }
    if ($Executable -ceq 'winget.exe' -and $Arguments[0] -ceq 'export') {
        if ($env:CHECK_FIXTURE_CASE -ceq 'fragment-invalid') {
            $inventory = Get-Content -LiteralPath $env:CHECK_FIXTURE_WINGET_MANIFEST -Raw | ConvertFrom-Json -AsHashtable
            $inventory.Sources[0].Packages += @{ PackageIdentifier = 'Example.Desktop'; Scope = 'user' }
            [IO.File]::WriteAllText($Arguments[2], (ConvertTo-Json -InputObject $inventory -Depth 6))
        } else {
            [IO.File]::Copy($env:CHECK_FIXTURE_WINGET_MANIFEST, $Arguments[2])
        }
        [IO.File]::AppendAllText($env:CHECK_FIXTURE_WINGET_LOG, "export`n")
        return @{ ExitCode = 0 }
    }
    @{ Stdout = 'fixture version'; Stderr = '' }
}
'@)
            foreach ($relative in '.gitconfig', 'profile.ps1', '.ssh/config',
                'AppData/Local/Microsoft/Windows Terminal/Fragments/oh-my-devenv/desktop.json') {
                $path = Join-Path $fixtureHome $relative
                [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
                [IO.File]::WriteAllText($path, 'fixture')
            }
            [void][IO.Directory]::CreateDirectory((Join-Path $fixtureHome 'nested'))
            $null = [IO.File]::CreateSymbolicLink((Join-Path $fixtureHome 'nested/new file.txt'), (Join-Path $fixtureHome '.gitconfig'))
            $fixtureConfig = Join-Path $fixtureRoot 'config.json'
            [IO.File]::WriteAllText($fixtureConfig, '{}')
            $warningTarget = Join-Path $fixtureRoot 'warning-target'
            [IO.File]::WriteAllLines($warningTarget, @('# <comment-canary>', 'FIXTURE=<fixture-value>'))
            $null = [IO.File]::CreateSymbolicLink((Join-Path $fixtureHome 'fixture.env'), $warningTarget)
            foreach ($member in 'first hook.hook', 'first%20hook.hook') {
                $null = [IO.File]::CreateSymbolicLink((Join-Path $fixtureHome $member), $warningTarget)
            }
            $cleanTarget = Join-Path $fixtureRoot 'clean-target'
            [IO.File]::WriteAllText($cleanTarget, 'FIXTURE=value')
            $null = [IO.File]::CreateSymbolicLink((Join-Path $fixtureHome 'clean.env'), $cleanTarget)
            $null = [IO.File]::CreateSymbolicLink((Join-Path $fixtureHome 'dangling.env'), (Join-Path $fixtureRoot 'missing-target'))
            $null = [IO.File]::CreateSymbolicLink((Join-Path $fixtureHome 'secret.env'), $cleanTarget)
            $linkDirectory = [IO.Directory]::CreateDirectory((Join-Path $fixtureHome 'links')).FullName
            $folderTarget = [IO.Directory]::CreateDirectory((Join-Path $fixtureRoot 'directory-target')).FullName
            $null = [IO.Directory]::CreateSymbolicLink((Join-Path $linkDirectory 'directory.env'), $folderTarget)
            $stateLog = Join-Path $fixtureRoot 'data-state.log'
            $exportLog = Join-Path $fixtureRoot 'winget.log'
            $miseVersionProbe = Join-Path $fixtureRoot 'mise-version-probe'
            $pwsh = Join-Path $PSHOME 'pwsh.exe'

            function Invoke-CheckFixture {
                param([string]$Case, [string]$Format = 'Json', [string[]]$Additional = @())
                $path = if ($Case -ceq 'missing') { Join-Path $fixtureRoot 'missing.json' } else { $fixtureConfig }
                if ($Case -ceq 'script-env') {
                    $path = Join-Path $fixtureRoot 'custom.toml'
                    [IO.File]::WriteAllLines($path, @(
                        "persistentState = '$(Join-Path $fixtureRoot 'custom.boltdb')'"
                        '[scriptEnv]'
                        "OH_MY_DEVENV_WINDOWS_PROFILE_PATH = '$(Join-Path $fixtureHome 'profile.ps1')'"
                        "OH_MY_DEVENV_WINDOWS_PATH_REGISTRY = 'Configured'"
                        "OH_MY_DEVENV_WINDOWS_PATH_STATE = '$(Join-Path $fixtureHome 'configured.json')'"
                    ))
                }
                $goRow = if ($Case -ceq 'go-invalid') { 'invalid' } else { 'example.invalid/fixture-tool@v1.2.3' }
                $uvRow = if ($Case -ceq 'uv-invalid') { 'invalid==' } elseif ($Case -like 'uv-*' -or $Case -ceq 'tools') { 'fixture-tool==1.2.3' }
                [IO.File]::WriteAllText((Join-Path $ecosystemDirectory 'go-tools.txt'), $goRow)
                [IO.File]::WriteAllText((Join-Path $ecosystemDirectory 'uv-tools.txt'), [string]$uvRow)
                $inventory = "fixture`tFixture`ngo`tGo`n"
                if ($Case -like 'invalid-inventory*') { $inventory += "invalid row`n" }
                [IO.File]::WriteAllText($stackInventory, $inventory)
                $selection = if ($Case -cin 'desktop-package', 'desktop-on', 'profile-error', 'fragment-invalid') { '["","true"]' } else { '["","false"]' }
                if ($Case -cin 'enabled-stack', 'invalid-inventory-effective') { $selection = '["fixture","false"]' }
                if ($Case -like 'go-*' -or $Case -ceq 'tools') { $selection = '["go","false"]' }
                if ($Case -ceq 'invalid-selection') { $selection = '["",false]' }
                $arguments = @('-NoProfile', '-File', $checker, '-Destination', $fixtureHome)
                if ($Case -cin 'direct-stack', 'invalid-inventory-explicit') { $arguments += @('-EnabledStacks', 'fixture') }
                elseif ($Case -ceq 'unknown-explicit-stack') { $arguments += @('-EnabledStacks', 'invalid!stack') }
                elseif ($Case -cin 'direct-desktop', 'invalid-inventory') { $arguments += '-DesktopBaseline' }
                elseif ($Case -cnotin 'invalid-saved-desktop', 'invalid-saved-stack') { $arguments += @('-EffectiveSelection', $selection) }
                if ($Case -cne 'managed-path') { $arguments += @('-Config', $path) }
                if ($Case -cnotin 'error', 'script-env') {
                    $profileLeaf = switch -CaseSensitive ($Case) {
                        'profile-error' { 'missing.ps1' }
                        'profile-other' { 'other.ps1' }
                        'profile-conflict' { 'links' }
                        'profile-ancestor' { 'profile.ps1/child.ps1' }
                        'profile-dangling' { 'dangling.env' }
                        default { 'profile.ps1' }
                    }
                    $key = if ($Case -ceq 'path-other') { 'Other' } else { 'Fixture' }
                    $arguments += @('-ProfilePath', (Join-Path $fixtureHome $profileLeaf), '-RegistryPath', $key)
                }
                if ($Format) { $arguments += @('-Format', $Format) }
                if ($Additional) { $arguments += $Additional }
                $hookLeaf = if ($Case -ceq 'script-env') { 'missing.ps1' }
                    elseif ($Case -cin 'profile-error', 'profile-ancestor') { $profileLeaf }
                    else { 'profile.ps1' }
                Invoke-NativeCommand -Executable $pwsh -Arguments $arguments -AllowFailure -Environment @{
                    OH_MY_DEVENV_WINDOWS_PROFILE_PATH = Join-Path $fixtureHome $hookLeaf
                    OH_MY_DEVENV_WINDOWS_PATH_REGISTRY = 'FIXTURE'
                    OH_MY_DEVENV_WINDOWS_PATH_STATE = if ($Case -cne 'script-env') { Join-Path $fixtureHome 'state.json' }
                    CHECK_FIXTURE_STATE_LOG = $stateLog
                    CHECK_FIXTURE_CASE = $Case; CHECK_FIXTURE_HOME = $fixtureHome; NO_COLOR = '1'
                    CHECK_FIXTURE_CONFIG = $path; CHECK_FIXTURE_WINGET_MANIFEST = $systemManifest
                    CHECK_FIXTURE_WINGET_LOG = $exportLog
                    CHECK_FIXTURE_MISE_VERSION = $miseVersionProbe
                }
            }
        }

        It 'keeps the text progress and success summary by default' {
            $text = Invoke-CheckFixture -Case healthy -Format ''
            $text.ExitCode | Should -Be 0 -Because $text.Stderr
            $text.Stdout | Should -Match 'All checks passed\.'
        }

        It 'returns a clean JSON line and zero stderr bytes for <Case>' -ForEach @(
            @{ Case = 'healthy'; OverlayStatus = 'skip' }
            @{ Case = 'managed-path'; OverlayStatus = 'skip' }
            @{ Case = 'script-env'; OverlayStatus = 'skip' }
            @{ Case = 'unreadable-script-env'; OverlayStatus = 'skip' }
            @{ Case = 'clean-link'; OverlayStatus = 'ok' }
        ) {
            [IO.File]::Delete($miseVersionProbe)
            $result = Invoke-CheckFixture -Case $Case
            $result.ExitCode | Should -Be 0 -Because $result.Stderr
            $result.Stderr | Should -BeExactly ''
            $result.Stdout | Should -Match '\A[^\r\n]+\r?\n\z'
            $report = Read-CheckReport -Document $result.Stdout -Catalog $catalog -ExitCode $result.ExitCode -Required @(
                'config.selection', 'shell.profile', 'shell.completion-probe', 'system.version'
            )
            ($report.checks | Where-Object id -CEQ overlay.audit).status | Should -BeExactly $OverlayStatus
            @($report.checks | Where-Object status -CNotIn 'ok', 'skip').Count | Should -Be 0
            $miseVersionProbe | Should -Exist
        }

        It 'reports a warning with only its diagnostic and no private values' {
            $result = Invoke-CheckFixture -Case warn
            $result.ExitCode | Should -Be 0 -Because $result.Stderr
            $result.Stdout | Should -Match '\A[^\r\n]+\r?\n\z'
            $report = Read-CheckReport -Document $result.Stdout -Catalog $catalog -ExitCode 0
            ($report.checks | Where-Object id -CEQ overlay.audit).status | Should -BeExactly 'warn'
            $result.Stderr | Should -Match '\A  \[warn\] overlay fixture:[^\r\n]* on line 2\.\r?\n\z'
            ($result.Stdout + $result.Stderr) | Should -Not -Match '<fixture-value>|<comment-canary>'
        }

        It 'reports each selected file from the managed listing with a relative path' {
            $result = Invoke-CheckFixture -Case healthy
            $result.ExitCode | Should -Be 0 -Because $result.Stderr
            $report = Read-CheckReport -Document $result.Stdout -Catalog $catalog -ExitCode 0 -Required managed.files
            @($report.checks | Where-Object id -CEQ managed.files).detail | Should -BeExactly @(
                'Managed file .gitconfig: verified.', 'Managed file nested/new file.txt: verified.'
            )
        }

        It 'attributes managed mise tool render failures to the mise toolchain check' {
            $result = Invoke-CheckFixture -Case mise-render-error
            $result.ExitCode | Should -Be 1
            $result.Stderr | Should -Match 'Could not render fixture mise tools'
            $report = Read-CheckReport -Document $result.Stdout -Catalog $catalog -ExitCode 1 -RequiredError runtime.mise
            ($report.checks | Where-Object status -CEQ error).repair | Should -BeNullOrEmpty
        }

        It 'removes the private data state directory after <_>' -ForEach @('direct-stack', 'unreadable') {
            [IO.File]::Delete($stateLog)
            $result = Invoke-CheckFixture -Case $_
            $result.ExitCode | Should -Be 1
            [IO.Directory]::Exists([IO.File]::ReadAllText($stateLog)) | Should -BeFalse
        }

        It 'offers apply for a missing managed file' {
            $result = Invoke-CheckFixture -Case missing-new
            $result.ExitCode | Should -Be 1
            $result.Stderr | Should -Match "Missing managed file '.*new file\.txt'\. Run chezmoi apply\."
            $report = Read-CheckReport -Document $result.Stdout -Catalog $catalog -ExitCode 1 -RequiredError managed.files
            ($report.checks | Where-Object status -CEQ error).repair | Should -Match '^chezmoi apply '
        }

        It 'withholds apply for <_>' -ForEach @('listing-failure', 'empty-managed', 'directory', 'dangling') {
            $result = Invoke-CheckFixture -Case $_
            $report = Read-CheckReport -Document $result.Stdout -Catalog $catalog -ExitCode $result.ExitCode -RequiredError managed.files
            $finding = $report.checks | Where-Object status -CEQ error
            $finding.repair | Should -Be $null
            $finding.detail | Should -Not -Match '^Missing managed file '
            if ($_ -ceq 'empty-managed') { $finding.detail | Should -Match 'source.*\.chezmoiignore' }
            $text = Invoke-CheckFixture -Case $_ -Format ''
            $text.ExitCode | Should -Be 1
            ($text.Stdout + $text.Stderr) | Should -Not -Match 'chezmoi apply'
        }

        It 'rejects a regular file above a missing profile' {
            . (Join-Path $helpers 'backup.ps1')
            . (Join-Path $helpers 'local-overlays.ps1')
            . (Join-Path $helpers 'profile.ps1')
            $child = Join-Path $fixtureHome 'profile.ps1/child.ps1'
            { Resolve-ProfileFile -ProfilePath $child -Destination $fixtureHome } |
                Should -Throw '*Expected a directory at *profile.ps1*Move the conflicting entry aside*'
        }

        It 'withholds apply on a conflicting profile for <_>' -ForEach @('profile-conflict', 'profile-dangling', 'profile-ancestor') {
            $result = Invoke-CheckFixture -Case $_
            $result.ExitCode | Should -Be 1
            $report = Read-CheckReport -Document $result.Stdout -Catalog $catalog -ExitCode 1 -RequiredError shell.profile
            $finding = $report.checks | Where-Object status -CEQ error
            $finding.repair | Should -Be $null
            $finding.detail | Should -Match 'PowerShell profile.*move it aside'
            $text = Invoke-CheckFixture -Case $_ -Format ''
            $text.ExitCode | Should -Be 1
            $text.Stderr | Should -Match 'PowerShell profile.*move it aside'
            ($text.Stdout + $text.Stderr) | Should -Not -Match 'chezmoi apply'
        }

        It 'withholds apply for <Case> in both formats' -ForEach @(
            @{ Case = 'profile-overlay'; Id = 'shell.profile'; Pattern = 'Select a different profile' }
            @{ Case = 'profile-other'; Id = 'shell.profile'; Pattern = 'managed line is missing' }
            @{ Case = 'path-other'; Id = 'shell.path'; Pattern = 'Missing directories' }
            @{ Case = 'path-type'; Id = 'shell.path'; Pattern = 'Unsupported user Path' }
            @{ Case = 'path-invalid'; Id = 'shell.path'; Pattern = 'fully qualified directory' }
        ) {
            $result = Invoke-CheckFixture -Case $Case
            $report = Read-CheckReport -Document $result.Stdout -Catalog $catalog -ExitCode $result.ExitCode -RequiredError $Id
            $finding = $report.checks | Where-Object status -CEQ error
            $finding.repair | Should -Be $null
            if ($Case -ceq 'profile-overlay') {
                $finding.detail | Should -Match $Pattern
                $finding.detail | Should -Not -Match 'move it aside'
            }
            $text = Invoke-CheckFixture -Case $Case -Format ''
            $text.ExitCode | Should -Be 1
            $text.Stderr | Should -Match $Pattern
            ($text.Stdout + $text.Stderr) | Should -Not -Match 'chezmoi apply|move it aside'
        }

        It 'offers apply for a missing entry at the Hook 15 target for <Case>' -ForEach @(
            @{ Case = 'path-missing'; Id = 'shell.path' }
            @{ Case = 'profile-line'; Id = 'shell.profile' }
        ) {
            $result = Invoke-CheckFixture -Case $Case
            $report = Read-CheckReport -Document $result.Stdout -Catalog $catalog -ExitCode $result.ExitCode -RequiredError $Id
            ($report.checks | Where-Object status -CEQ error).repair | Should -Match '^chezmoi apply '
        }

        It 'reports matching repairs in both formats for <Case>' -ForEach @(
            @{ Case = 'desktop-on'; Desktop = 'true'; Stack = 'false' }
            @{ Case = 'enabled-stack'; Desktop = 'false'; Stack = 'true' }
            @{ Case = 'direct-stack'; Desktop = 'false'; Stack = 'true' }
            @{ Case = 'direct-desktop'; Desktop = 'true'; Stack = 'false' }
            @{ Case = 'empty-stacks'; Desktop = 'false'; Stack = 'false' }
            @{ Case = 'unreadable'; Desktop = 'false'; Stack = 'false' }
            @{ Case = 'invalid-saved'; Desktop = 'false'; Stack = 'false' }
            @{ Case = 'profile-error'; Desktop = 'true'; Stack = 'false' }
            @{ Case = 'fragment-invalid'; Desktop = 'true'; Stack = 'false' }
        ) {
            $id = switch ($Case) {
                'profile-error' { 'shell.profile' }
                'fragment-invalid' { 'desktop.assets' }
                default { 'managed.files' }
            }
            $result = Invoke-CheckFixture -Case $Case
            if ($Case -ceq 'fragment-invalid') { $result.Stderr | Should -Match 'Invalid JSON in Windows Terminal fragment' }
            $report = Read-CheckReport -Document $result.Stdout -Catalog $catalog -ExitCode $result.ExitCode -RequiredError $id
            $finding = $report.checks | Where-Object status -CEQ error
            $expected = '{"desktopBaseline":' + $Desktop + ',"stacks":{"fixture":' + $Stack + ',"go":false}}'
            $finding.repair | Should -Match ([regex]::Escape("'--override-data=$expected'") + '$')
            $text = Invoke-CheckFixture -Case $Case -Format ''
            $text.ExitCode | Should -Be 1
            $text.Stdout | Should -Match ([regex]::Escape($finding.repair))
        }

        It 'returns a fatal JSON diagnostic and no report for <FixtureCase>' -ForEach @(
            @{ FixtureCase = 'invalid-saved-desktop'; ExpectedExit = 1; Diagnostic = 'boolean desktopBaseline' }
            @{ FixtureCase = 'invalid-saved-stack'; ExpectedExit = 1; Diagnostic = 'boolean stacks\.fixture' }
            @{ FixtureCase = 'unknown-explicit-stack'; ExpectedExit = 2; Diagnostic = 'Unknown enabled stack.*invalid!stack' }
        ) {
            $result = Invoke-CheckFixture -Case $FixtureCase
            $result.ExitCode | Should -Be $ExpectedExit
            $result.Stdout | Should -BeExactly ''
            $result.Stderr | Should -Match $Diagnostic
        }

        It 'returns exit 2 in text mode for an unknown explicit stack' {
            $result = Invoke-CheckFixture -Case unknown-explicit-stack -Format ''
            $result.ExitCode | Should -Be 2
            $result.Stderr | Should -Match 'Unknown enabled stack.*invalid!stack'
        }

        It 'does not recommend saved apply after explicit selection construction fails' {
            $text = Invoke-CheckFixture -Case invalid-inventory -Format ''
            $text.ExitCode | Should -Be 1
            $text.Stderr | Should -Match 'stacks\.txt:3: expected a name and a prompt'
            $text.Stdout | Should -Not -Match 'chezmoi apply'
        }

        It 'returns exit 1 with no JSON report when <_> receives a malformed inventory' -ForEach @(
            'invalid-inventory-explicit', 'invalid-inventory-effective'
        ) {
            $result = Invoke-CheckFixture -Case $_
            $result.ExitCode | Should -Be 1
            $result.Stdout | Should -BeExactly ''
            $result.Stderr | Should -Match 'stacks\.txt:3: expected a name and a prompt'
            $text = Invoke-CheckFixture -Case $_ -Format ''
            $text.ExitCode | Should -Be 1
            $text.Stderr | Should -Match 'stacks\.txt:3: expected a name and a prompt'
        }

        It 'separates Go and uv findings for <Case>' -ForEach @(
            @{ Case = 'healthy'; Status = 'skip' }
            @{ Case = 'tools'; Status = 'ok' }
        ) {
            $result = Invoke-CheckFixture -Case $Case
            $result.ExitCode | Should -Be 0 -Because $result.Stderr
            $report = Read-CheckReport -Document $result.Stdout -Catalog $catalog -ExitCode 0
            foreach ($id in 'ecosystem.go', 'ecosystem.uv') {
                ($report.checks | Where-Object id -CEQ $id).status | Should -BeExactly $Status
            }
        }

        It 'reports the specific installer when <_> fails' -ForEach @('go', 'uv') {
            $result = Invoke-CheckFixture -Case "$_-error"
            $report = Read-CheckReport -Document $result.Stdout -Catalog $catalog -ExitCode $result.ExitCode -RequiredError "ecosystem.$_"
            ($report.checks | Where-Object status -CEQ error).repair | Should -Match "install-$_-tools\.ps1"
        }

        It 'withholds installer repairs for <Case>' -ForEach @(
            @{ Case = 'go-shadow'; Id = 'ecosystem.go'; Pattern = 'is shadowed' }
            @{ Case = 'uv-shadow'; Id = 'ecosystem.uv'; Pattern = 'is shadowed' }
            @{ Case = 'go-invalid'; Id = 'ecosystem.go'; Pattern = 'must pin an exact module version' }
            @{ Case = 'uv-invalid'; Id = 'ecosystem.uv'; Pattern = 'Invalid uv tool entry' }
        ) {
            $result = Invoke-CheckFixture -Case $Case
            $report = Read-CheckReport -Document $result.Stdout -Catalog $catalog -ExitCode $result.ExitCode -RequiredError $Id
            ($report.checks | Where-Object status -CEQ error).repair | Should -Be $null
            $text = Invoke-CheckFixture -Case $Case -Format ''
            $text.ExitCode | Should -Be 1
            $text.Stderr | Should -Match $Pattern
            ($text.Stdout + $text.Stderr) | Should -Not -Match 'install-(go|uv)-tools\.ps1|DOTFILES_FORCE_REINSTALL'
        }

        It 'reports a missing managed file before resolving profile and registry inputs' {
            $result = Invoke-CheckFixture -Case error
            $result.ExitCode | Should -Be 1
            $result.Stderr | Should -Match 'Missing managed file'
            $result.Stderr | Should -Match '\[failed\] Checks failed\.'
            $result.Stderr | Should -Not -Match '==>|\[(ok|info|skip|next|done)\]|All checks passed\.'
            $result.Stdout | Should -Match '\A[^\r\n]+\r?\n\z'
            $report = Read-CheckReport -Document $result.Stdout -Catalog $catalog -ExitCode $result.ExitCode
            $finding = $report.checks | Where-Object status -CEQ error
            $finding.id | Should -BeExactly 'managed.files'
            $finding.detail | Should -Match '^Missing managed file .*\.gitconfig'
            $finding.repair | Should -Not -Match 'override-data'
            (Invoke-CheckFixture -Case error -Format '').Stdout | Should -Match ([regex]::Escape($finding.repair) + '\r?\n')
            $finding.repair | Should -Match '^chezmoi apply '
        }

        It 'stops at an unsafe synthetic <Case> overlay and reports an overlay error' -ForEach @(
            @{ Case = 'dangling-link'; Leaf = 'dangling.env'; Subject = 'overlay fixture' }
            @{ Case = 'directory-link'; Leaf = 'links/directory.env'; Subject = 'overlay fixture/directory.env' }
            @{ Case = 'secret-link'; Leaf = 'secret.env'; Subject = 'overlay fixture' }
        ) {
            $path = [IO.Path]::GetFullPath((Join-Path $fixtureHome $Leaf))
            $result = Invoke-CheckFixture -Case $Case
            $result.ExitCode | Should -Be 1
            $result.Stderr | Should -Match ([regex]::Escape("[error] Expected a regular file at '$path'."))
            $report = Read-CheckReport -Document $result.Stdout -Catalog $catalog -ExitCode 1 -RequiredError overlay.audit
            @($report.checks).Count | Should -Be 1
            $report.checks[0].detail | Should -BeExactly "$($Subject): check failed. See diagnostics."
        }

        It 'requires the bootstrap_env inventory entry even when no overlays exist' {
            $result = Invoke-CheckFixture -Case missing-bootstrap
            $result.ExitCode | Should -Be 1
            $result.Stderr | Should -Match 'must define bootstrap_env as an exact Windows overlay'
            $report = Read-CheckReport -Document $result.Stdout -Catalog $catalog -ExitCode 1 -RequiredError overlay.audit
            @($report.checks).Count | Should -Be 1
        }

        It 'leaves stdout empty on usage and unavailable configuration' {
            $usage = Invoke-CheckFixture -Case healthy -Format wrong
            $usage.ExitCode | Should -Be 2
            $usage.Stdout | Should -BeNullOrEmpty
            $usage.Stderr | Should -Match 'Expected check.ps1'
            $missing = Invoke-CheckFixture -Case missing
            $missing.ExitCode | Should -Be 1
            $missing.Stdout | Should -BeNullOrEmpty
            $missing.Stderr | Should -Match 'configuration is missing'
            foreach ($misuse in @(
                (Invoke-CheckFixture -Case invalid-selection)
                (Invoke-CheckFixture -Case healthy -Additional @('-DesktopBaseline'))
            )) {
                $misuse.ExitCode | Should -Be 2
                $misuse.Stdout | Should -BeNullOrEmpty
                $misuse.Stderr | Should -Match '(Invalid effective|Use the effective) selection|Invalid effective preset selection'
            }
        }

        It 'distinguishes two glob members with a placeholder on the same line' {
            $result = Invoke-CheckFixture -Case glob
            $result.ExitCode | Should -Be 0 -Because $result.Stderr
            $report = Read-CheckReport -Document $result.Stdout -Catalog $catalog -ExitCode 0
            $warnings = @($report.checks | Where-Object id -CEQ overlay.audit)
            $warnings.Count | Should -Be 2
            $warnings.detail | Should -Contain 'overlay fixture/first%20hook.hook: unresolved placeholder on line 2.'
            $warnings.detail | Should -Contain 'overlay fixture/first%2520hook.hook: unresolved placeholder on line 2.'
            ($result.Stdout + $result.Stderr) | Should -Not -Match 'fixture-value|comment-canary'
        }

        It 'reports a missing desktop registration under its own ID after one export' {
            [IO.File]::WriteAllText($exportLog, '')
            $result = Invoke-CheckFixture -Case desktop-package
            $result.ExitCode | Should -Be 1 -Because $result.Stderr
            $report = Read-CheckReport -Document $result.Stdout -Catalog $catalog -ExitCode 1
            $findings = @($report.checks | Where-Object status -CEQ error)
            $findings.Count | Should -Be 1
            $findings[0].id | Should -BeExactly 'desktop.packages'
            $findings[0].detail | Should -Match 'Example\.Desktop'
            [IO.File]::ReadAllLines($exportLog).Count | Should -Be 1
        }

        It 'includes manual recovery for init-cache conflicts and missing OpenSSH' {
            $cases = @{
                'cache-conflict' = 'Move the reported conflicting path aside'
                'missing-ssh' = 'Windows OpenSSH client is installed'
            }
            foreach ($case in $cases.GetEnumerator()) {
                $result = Invoke-CheckFixture -Case $case.Key
                $result.ExitCode | Should -Be 1 -Because $result.Stderr
                $report = Read-CheckReport -Document $result.Stdout -Catalog $catalog -ExitCode 1
                $finding = $report.checks | Where-Object status -CEQ error
                $finding.detail | Should -Match $case.Value
                $finding.repair | Should -Be $null
                $result.Stdout | Should -Not -Match 'private sentinel'
            }
        }
    }
}
