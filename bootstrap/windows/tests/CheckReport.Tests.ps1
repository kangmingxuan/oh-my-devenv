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
        $required = @('system.version', 'runtime.mise', 'ecosystem.tools')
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
            ConvertTo-CheckRecord -Catalog $catalog -Id ecosystem.tools -Status ok -Detail 'Fixture tools verified.'
        )
        $document = ConvertTo-CheckReport -Checks $findings
        $validation = @{ Catalog = $catalog; ExitCode = 0; Required = $required; RequiredSubject = $subjects }
        { Read-CheckReport @validation -Document $document } | Should -Not -Throw
        foreach ($invalid in @("$document/* comment */", ($document -replace '\](?=[,}])', ',]'),
            ($document.Replace('"schemaVersion":1', '"schemaVersion":1.0')))) {
            { Read-CheckReport @validation -Document $invalid } | Should -Throw
        }
        $skip = ConvertTo-CheckRecord -Catalog $catalog -Id ecosystem.tools -Status skip -Detail 'Synthetic skip.'
        $missingEcosystem = @($findings | Where-Object id -CNE ecosystem.tools)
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

    It 'derives the layer from the ID and rejects duplicate, unknown or malformed rows' {
        $path = Join-Path $TestDrive 'catalog.tsv'
        $rows = [string[]]@("layers`tfixture", "owners`tteam", "fixture.probe`tteam`tboth")
        [IO.File]::WriteAllLines($path, $rows)
        $entry = (Read-CheckCatalog -Path $path)['fixture.probe']
        $entry.Layer | Should -BeExactly 'fixture'
        $entry.Owner | Should -BeExactly 'team'
        $entry.Platform | Should -BeExactly 'both'
        foreach ($row in "fixture.probe`tteam`tboth", "fixture.other`tunknown`tboth",
            "unknown.probe`tteam`tboth", "fixture`tteam`tboth", "fixture.other`tteam`tinvalid",
            "fixture.other`tteam", "fixture.other`tfixture`tteam`tboth") {
            [IO.File]::WriteAllLines($path, [string[]]($rows + $row))
            { Read-CheckCatalog -Path $path } | Should -Throw '*Invalid check catalog row*'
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
            foreach ($file in 'check.ps1', 'check-report.ps1', 'common.ps1', 'local-overlays.ps1', 'system-packages.ps1') {
                [IO.File]::Copy((Join-Path $helpers $file), (Join-Path $fixtureWindows $file))
            }
            [IO.File]::Copy((Join-Path $helpers 'bootstrap-env.ps1'), (Join-Path $fixtureWindows 'bootstrap-env-fixture.ps1'))
            [IO.File]::Copy($manifest, (Join-Path $fixtureManifests 'checks.tsv'))
            foreach ($file in 'environment.ps1', 'overlay-audit.ps1') {
                [IO.File]::Copy((Join-Path $source "dot_config/oh-my-devenv/powershell/$file"),
                    (Join-Path $fixtureEnvironment $file))
            }
            foreach ($file in 'backup.ps1', 'profile.ps1', 'desktop.ps1', 'git-version.ps1',
                'user-path.ps1', 'mise.ps1', 'check-user-path.ps1', 'ecosystem.ps1', 'completions.ps1') {
                [IO.File]::WriteAllText((Join-Path $fixtureWindows $file), '')
            }
            [IO.File]::WriteAllText((Join-Path $fixtureEnvironment 'init-cache.ps1'), '')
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
    @{ Source = $Name }
}
function Get-FileAttribute {
    param([string]$Path)
    try { [IO.File]::GetAttributes($Path) } catch [IO.FileNotFoundException], [IO.DirectoryNotFoundException] { $null }
}
function Assert-EnabledStack {}
function Get-KnownStack { 'fixture' }
function Confirm-GitVersion { 'git version fixture' }
function Resolve-RegularFile {
    param($Path)
    if ($env:CHECK_FIXTURE_CASE -ceq 'missing-new' -and $Path -like '*new file.txt') { return }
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
function Invoke-GlobalMise {
    param($Arguments)
    if ($Arguments[0] -ceq '--version') { [IO.File]::WriteAllText($env:CHECK_FIXTURE_MISE_VERSION, 'probed') }
    @{ Stdout = 'mise fixture' }
}
function Invoke-NativeCommand {
    param($Executable, $Arguments)
    if ($Arguments[0] -ceq 'execute-template') { return @{ Stdout = $env:CHECK_FIXTURE_CONFIG } }
    if ($Executable -ceq 'chezmoi' -and 'managed' -cin $Arguments) {
        $override = $Arguments | Where-Object { $_ -clike '--override-data=*' }
        $selection = ConvertFrom-Json -InputObject ($override -creplace '^--override-data=', '')
        if ($selection.stacks.fixture -isnot [bool] -or $selection.stacks.fixture -or
            $selection.desktopBaseline -ne ($env:CHECK_FIXTURE_CASE -ceq 'desktop-package')) {
            throw 'The managed listing did not reflect the effective selection.'
        }
        if ($env:CHECK_FIXTURE_CASE -ceq 'empty-managed') { return @{ Stdout = '' } }
        $paths = @(
            Join-Path $env:CHECK_FIXTURE_HOME '.gitconfig'
            Join-Path $env:CHECK_FIXTURE_HOME 'nested/new file.txt'
            Join-Path $env:CHECK_FIXTURE_HOME 'AppData/Local/Microsoft/Windows Terminal/Fragments/oh-my-devenv/desktop.json'
        )
        return @{ Stdout = $paths -join "`r`n" }
    }
    if ($Arguments[0] -ceq 'var') { return @{ Stdout = Join-Path $env:CHECK_FIXTURE_HOME '.gitconfig' } }
    if ($Executable -ceq 'winget.exe' -and $Arguments[0] -ceq 'export') {
        [IO.File]::Copy($env:CHECK_FIXTURE_WINGET_MANIFEST, $Arguments[2])
        [IO.File]::AppendAllText($env:CHECK_FIXTURE_WINGET_LOG, "export`n")
        return @{ ExitCode = 0 }
    }
    @{ Stdout = 'fixture version'; Stderr = '' }
}
'@)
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
            $exportLog = Join-Path $fixtureRoot 'winget.log'
            $miseVersionProbe = Join-Path $fixtureRoot 'mise-version-probe'
            $pwsh = Join-Path $PSHOME 'pwsh.exe'

            function Invoke-CheckFixture {
                param([string]$Case, [string]$Format = 'Json', [string[]]$Additional)
                $path = if ($Case -ceq 'missing') { Join-Path $fixtureRoot 'missing.json' } else { $fixtureConfig }
                $selection = if ($Case -ceq 'desktop-package') { '["","true"]' } else { '["","false"]' }
                if ($Case -ceq 'invalid-selection') { $selection = '["",false]' }
                $arguments = @('-NoProfile', '-File', $checker, '-Destination', $fixtureHome, '-EffectiveSelection', $selection)
                if ($Case -cne 'managed-path') { $arguments += @('-Config', $path) }
                if ($Case -cne 'error') {
                    $arguments += @('-ProfilePath', (Join-Path $fixtureHome 'profile.ps1'), '-RegistryPath', 'Fixture')
                }
                if ($Format) { $arguments += @('-Format', $Format) }
                $arguments += $Additional
                Invoke-NativeCommand -Executable $pwsh -Arguments $arguments -AllowFailure -Environment @{
                    CHECK_FIXTURE_CASE = $Case; CHECK_FIXTURE_HOME = $fixtureHome; NO_COLOR = '1'
                    CHECK_FIXTURE_CONFIG = $fixtureConfig; CHECK_FIXTURE_WINGET_MANIFEST = $systemManifest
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

        It 'fails managed.files for <Case>' -ForEach @(
            @{ Case = 'missing-new'; Pattern = "Missing managed file '.*new file\.txt'\. Run chezmoi apply\." }
            @{ Case = 'empty-managed'; Pattern = 'No managed files' }
        ) {
            $result = Invoke-CheckFixture -Case $Case
            $result.ExitCode | Should -Be 1
            $result.Stderr | Should -Match $Pattern
            $null = Read-CheckReport -Document $result.Stdout -Catalog $catalog -ExitCode 1 -RequiredError managed.files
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
            $finding.detail | Should -Match '\.gitconfig'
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
