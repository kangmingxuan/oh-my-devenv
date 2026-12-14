#Requires -Version 7.6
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

    It 'rejects unknown and Unix-only IDs' {
        foreach ($id in 'unknown.id', 'managed.omd') {
            { ConvertTo-CheckRecord -Catalog $catalog -Id $id -Status ok -Detail 'Invalid fixture' } |
                Should -Throw '*Unknown Windows check ID*'
        }
    }

    It 'rejects a duplicate ID or a row with an invalid vocabulary member' {
        foreach ($row in "system.version`tsystem`tbaseline`tboth", "system.fixture`tsystem`tbad`tboth",
            "unknown.fixture`tunknown`tbaseline`tboth", "system.fixture`tsystem`tbaseline`tbad") {
            $invalidCatalog = Join-Path $TestDrive 'invalid.tsv'
            [IO.File]::WriteAllLines($invalidCatalog, @([IO.File]::ReadAllLines($manifest)) + @($row))
            { Read-CheckCatalog -Path $invalidCatalog } | Should -Throw '*Invalid check catalog row*'
        }
    }

    Context 'checker process with stubbed commands' -Skip:(-not $IsWindows) {
        BeforeAll {
            $fixtureRoot = Join-Path $TestDrive 'checker fixture'
            $fixtureWindows = [IO.Directory]::CreateDirectory((Join-Path $fixtureRoot 'bootstrap/windows')).FullName
            $fixtureManifests = [IO.Directory]::CreateDirectory((Join-Path $fixtureRoot 'bootstrap/manifests')).FullName
            $fixtureEnvironment = [IO.Directory]::CreateDirectory((Join-Path $fixtureRoot 'dot_config/oh-my-devenv/powershell')).FullName
            $fixtureHome = [IO.Directory]::CreateDirectory((Join-Path $fixtureRoot 'destination')).FullName
            $checker = Join-Path $fixtureWindows 'check.ps1'
            foreach ($file in 'check.ps1', 'check-report.ps1', 'common.ps1') {
                [IO.File]::Copy((Join-Path $helpers $file), (Join-Path $fixtureWindows $file))
            }
            [IO.File]::Copy($manifest, (Join-Path $fixtureManifests 'checks.tsv'))
            [IO.File]::Copy((Join-Path $source 'dot_config/oh-my-devenv/powershell/environment.ps1'),
                (Join-Path $fixtureEnvironment 'environment.ps1'))
            foreach ($file in 'backup.ps1', 'profile.ps1', 'system-packages.ps1', 'desktop.ps1', 'git-version.ps1',
                'user-path.ps1', 'mise.ps1', 'check-user-path.ps1', 'ecosystem.ps1', 'completions.ps1') {
                [IO.File]::WriteAllText((Join-Path $fixtureWindows $file), '')
            }
            foreach ($file in 'init-cache.ps1', 'overlay-audit.ps1') {
                [IO.File]::WriteAllText((Join-Path $fixtureEnvironment $file), '')
            }
            [IO.File]::WriteAllText((Join-Path $fixtureWindows 'bootstrap-env.ps1'), @'
function Get-BootstrapEnvironment {}
function Read-LocalOverlay {
    if ($env:CHECK_FIXTURE_CASE -ceq 'warn') {
        @{ Id = 'fixture'; Location = 'fixture.env'; Match = 'exact'; Platform = 'windows'; Sensitivity = 'standard' }
    }
}
function Expand-LocalOverlayLocation { param($Location) $Location }
function Get-OverlayFileAudit { @{ BroadGrant = $null } }
function Test-LocalOverlayPlaceholderLine { param($Line) $Line.Contains('<fixture-value>') }
function Get-CompletionLocalData { param($Destination) $Destination }
function Get-OwnedInitCacheFile {}
function Update-HookPath {}
function Get-PathApplication { param($Name) @{ Source = $Name } }
function Assert-EnabledStack {}
function Confirm-GitVersion { 'git version fixture' }
function Resolve-RegularFile {
    param($Path)
    if ($env:CHECK_FIXTURE_CASE -cne 'error' -or $Path -notlike '*.gitconfig') { [IO.FileInfo]::new($Path) }
}
function Read-ProfileFile { @{ Content = 'fixture profile' } }
function Get-ManagedProfilePattern { 'fixture profile' }
function Confirm-MiseToolchain {}
function Get-ManagedProfilePathEntry { 'C:\fixture\shims' }
function Read-UserPath { @{ Value = 'C:\fixture\shims' } }
function Write-MiseUserPathWarning {}
function Get-MissingUserPathEntry {}
function Get-MiseProfileCommand { @{ Name = 'tool.exe'; Version = 'fixture' } }
function Confirm-EcosystemTool {}
function Invoke-PowerShellCompletion {}
function Read-CompletionManifest { @{ Name = 'fixture' } }
function Confirm-ManagedProfile {
    Write-LogOk -Name 'PowerShell profile' -Detail 'Fixture profile probe.'
    $true
}
function Test-SshConfigRead { $true }
function Confirm-WinGetPackage { Write-LogOk -Name 'WinGet' }
function Invoke-GlobalMise { @{ Stdout = 'mise fixture' } }
function Invoke-NativeCommand {
    param($Executable, $Arguments)
    if ($Arguments[0] -ceq 'var') { return @{ Stdout = Join-Path $env:CHECK_FIXTURE_HOME '.gitconfig' } }
    @{ Stdout = 'fixture version'; Stderr = '' }
}
'@)
            $fixtureConfig = Join-Path $fixtureRoot 'config.json'
            [IO.File]::WriteAllText($fixtureConfig, '{}')
            [IO.File]::WriteAllText((Join-Path $fixtureHome 'fixture.env'), 'FIXTURE=<fixture-value>')
            $pwsh = Join-Path $PSHOME 'pwsh.exe'

            function Invoke-CheckFixture {
                param([string]$Case, [string]$Format = 'Json')
                $path = if ($Case -ceq 'missing') { Join-Path $fixtureRoot 'missing.json' } else { $fixtureConfig }
                $arguments = @('-NoProfile', '-File', $checker, '-Config', $path, '-Destination', $fixtureHome,
                    '-EffectiveSelection', '["","false"]')
                if ($Case -cne 'error') {
                    $arguments += @('-ProfilePath', (Join-Path $fixtureHome 'profile.ps1'), '-RegistryPath', 'Fixture')
                }
                if ($Format) { $arguments += @('-Format', $Format) }
                Invoke-NativeCommand -Executable $pwsh -Arguments $arguments -AllowFailure -Environment @{
                    CHECK_FIXTURE_CASE = $Case; CHECK_FIXTURE_HOME = $fixtureHome; NO_COLOR = '1'
                }
            }
        }

        It 'keeps text output by default and returns one JSON report for healthy and warning cases' {
            $text = Invoke-CheckFixture -Case healthy -Format ''
            $text.ExitCode | Should -Be 0 -Because $text.Stderr
            $text.Stdout | Should -Match 'All checks passed\.'
            foreach ($case in 'healthy', 'warn') {
                $result = Invoke-CheckFixture -Case $case
                $result.ExitCode | Should -Be 0 -Because $result.Stderr
                $result.Stderr | Should -Match 'All checks passed\.'
                $result.Stdout | Should -Not -Match 'All checks passed\.|<fixture-value>'
                $report = Read-CheckReport -Document $result.Stdout -Catalog $catalog -ExitCode $result.ExitCode -Required @(
                    'config.selection', 'shell.profile', 'shell.completion-probe', 'system.version'
                )
                $overlay = $report.checks | Where-Object id -CEQ overlay.audit
                $overlay.status | Should -BeExactly $(if ($case -ceq 'warn') { 'warn' } else { 'skip' })
            }
        }

        It 'reports a missing managed file before resolving profile and registry inputs' {
            $result = Invoke-CheckFixture -Case error
            $result.ExitCode | Should -Be 1
            $result.Stderr | Should -Match 'Missing managed file'
            $report = Read-CheckReport -Document $result.Stdout -Catalog $catalog -ExitCode $result.ExitCode
            $finding = $report.checks | Where-Object status -CEQ error
            $finding.id | Should -BeExactly 'managed.files'
            $finding.detail | Should -Match '\.gitconfig'
            $finding.repair | Should -Match '^chezmoi apply '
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
        }
    }
}
