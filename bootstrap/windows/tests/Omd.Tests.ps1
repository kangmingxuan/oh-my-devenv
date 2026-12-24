#Requires -Version 7.6
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '',
    Justification = 'Pester shares the BeforeAll HOME snapshot with AfterEach.')]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Describe 'omd' {
    BeforeAll {
        $pesterHome = $HOME
        $source = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
        . (Join-Path $source 'bootstrap/windows/common.ps1')
        . (Join-Path $source 'bootstrap/windows/stack-selection.ps1')
        $pwsh = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
        $git = (Get-PathApplication -Name git).Source
        $homeDirectory = [IO.Directory]::CreateDirectory((Join-Path $TestDrive 'home [omd]')).FullName
        $checkout = Join-Path $TestDrive 'source checkout'
        $null = Invoke-NativeCommand -Executable $git -Arguments @('clone', '--quiet', '--shared', $source, $checkout)
        $null = Invoke-NativeCommand -Executable $git -Arguments @('-C', $checkout, 'checkout', '--quiet', '-B', 'omd-fixture', 'HEAD')
        $null = Invoke-NativeCommand -Executable $git -Arguments @('-C', $checkout, 'update-ref', 'refs/remotes/origin/omd-fixture', 'HEAD')
        $null = Invoke-NativeCommand -Executable $git -Arguments @('-C', $checkout, 'branch', '--set-upstream-to=origin/omd-fixture')
        $counterpartRelative = 'bootstrap/manifests/local-overlay-counterparts.tsv'
        $counterpartPath = Join-Path $checkout $counterpartRelative
        [IO.File]::Copy((Join-Path $source $counterpartRelative), $counterpartPath, $true)
        $dispatcher = Join-Path $checkout 'bootstrap/windows/omd.ps1'
        [IO.File]::Copy((Join-Path $source 'bootstrap/windows/omd.ps1'), $dispatcher, $true)
        [IO.File]::Copy((Join-Path $source 'bootstrap/windows/overlay-import.ps1'), (Join-Path $checkout 'bootstrap/windows/overlay-import.ps1'), $true)
        [IO.File]::Copy((Join-Path $source 'bootstrap/windows/backup.ps1'), (Join-Path $checkout 'bootstrap/windows/backup.ps1'), $true)
        [IO.File]::Copy((Join-Path $source 'bootstrap/windows/common.ps1'), (Join-Path $checkout 'bootstrap/windows/common.ps1'), $true)
        [IO.File]::Copy((Join-Path $source '.chezmoitemplates/check-selection'), (Join-Path $checkout '.chezmoitemplates/check-selection'), $true)
        # Test update's dirty check on other tracked files while using the worktree dispatcher.
        $null = Invoke-NativeCommand -Executable $git -Arguments @(
            '-C', $checkout, 'update-index', '--assume-unchanged', 'bootstrap/windows/omd.ps1',
            'bootstrap/windows/overlay-import.ps1', 'bootstrap/windows/backup.ps1', 'bootstrap/windows/common.ps1')
        $launcherPath = Join-Path $source 'dot_local/bin/omd.ps1'
        $environmentHelper = Join-Path $homeDirectory '.config/oh-my-devenv/powershell/environment.ps1'
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($environmentHelper))
        [IO.File]::Copy((Join-Path $source 'dot_config/oh-my-devenv/powershell/environment.ps1'), $environmentHelper)
        $configHome = Join-Path $TestDrive 'config [omd] home'
        $configDirectory = [IO.Directory]::CreateDirectory((Join-Path $configHome 'chezmoi')).FullName
        $config = Join-Path $configDirectory 'chezmoi.json'
        $backup = Join-Path $TestDrive 'first-run backups'
        $stacks = @{}
        foreach ($stack in Get-KnownStack) { $stacks[$stack] = $false }
        $configData = @{
            sourceDir = $checkout
            destDir = $homeDirectory
            data = @{ desktopBaseline = $false; stacks = $stacks }
            scriptEnv = @{ OH_MY_DEVENV_WINDOWS_BACKUP_ROOT = $backup }
        }
        [IO.File]::WriteAllText($config, (ConvertTo-Json -InputObject $configData -Compress))
        $runner = Join-Path $TestDrive 'run-core.ps1'
        [IO.File]::WriteAllText($runner, @'
Set-StrictMode -Version Latest
$fixtureHome = if ($IsWindows) { $env:USERPROFILE } else { $env:HOME }
if ($HOME -cne $fixtureHome) { throw "Expected fixture HOME '$fixtureHome', got '$HOME'." }
$command = ConvertFrom-Json -InputObject $env:OMD_TEST_ARGUMENTS -NoEnumerate
$callerPath = $env:PATH
$env:OMD_TEST_CALLER_PID = [string]$PID
if ($env:OMD_TEST_PROFILE) {
    $PROFILE = [pscustomobject]@{
        CurrentUserCurrentHost = Join-Path ([IO.Path]::GetDirectoryName($env:OMD_TEST_PROFILE)) 'Microsoft.PowerShell_profile.ps1'
        CurrentUserAllHosts = $env:OMD_TEST_PROFILE
    }
}
& $env:OMD_TEST_ENTRY @command
$status = $LASTEXITCODE
if ($env:OMD_TEST_LAUNCHER -ceq '1' -and $env:PATH -cne $callerPath) {
    [Console]::Error.WriteLine('omd changed the caller Path.')
    exit 97
}
exit $status
'@)
        $testEnvironment = @{
            HOME = $homeDirectory
            USERPROFILE = $homeDirectory
            OMD_TEST_PROFILE = $null
            OH_MY_DEVENV_WINDOWS_BACKUP_ROOT = $null
            NO_COLOR = '1'
        }

        function Invoke-TestOmd {
            param(
                [string[]]$Command = @(),
                [switch]$Launcher,
                [hashtable]$Environment = $testEnvironment,
                [string]$DispatcherPath = $dispatcher
            )

            $invocationEnvironment = $Environment.Clone()
            $invocationEnvironment.OMD_TEST_ENTRY = if ($Launcher) { $launcherPath } else { $DispatcherPath }
            $invocationEnvironment.OMD_TEST_LAUNCHER = if ($Launcher) { '1' } else { $null }
            $invocationEnvironment.OMD_TEST_ARGUMENTS = ConvertTo-Json -InputObject $Command -Compress
            Invoke-NativeCommand -Executable $pwsh -Arguments @('-NoProfile', '-File', $runner) `
                -Environment $invocationEnvironment -AllowFailure
        }

        function Invoke-TestOmdGit {
            param([string[]]$Command)

            Invoke-NativeCommand -Executable $git -Arguments (@('-C', $checkout) + $Command)
        }

        function Invoke-TestOverlayFixture {
            param([scriptblock]$Exercise)

            $manifest = Join-Path $checkout 'bootstrap/manifests/local-overlays.tsv'
            $original = [IO.File]::ReadAllBytes($manifest)
            $overlayHelper = Join-Path $checkout 'bootstrap/windows/local-overlays.ps1'
            $originalHelper = [IO.File]::ReadAllBytes($overlayHelper)
            $auditRelative = 'dot_config/oh-my-devenv/powershell/overlay-audit.ps1'
            $auditHelper = Join-Path $checkout $auditRelative
            $originalAudit = [IO.File]::ReadAllBytes($auditHelper)
            $rows = @(
                "fixture`tomd-test-exact.example`t`$HOME/.omd-fixture/fixture.env`texact`twindows`tstandard"
                "ssh_config`tomd-test-ssh.example`t`$HOME/.omd-fixture/ssh/*.conf`tglob`tboth`tstandard"
                "git_hooks`tomd-test-hook.example`t`$HOME/.omd-fixture/hooks/*`tglob`tboth`tstandard"
                "foreign`tomd-test-foreign.example`t`$HOME/.foreign`texact`tunix`tstandard"
                "link_parent`tomd-test-parent.example`t`$HOME/.omd-links/parent/overlay`texact`twindows`tstandard"
                "link_leaf`tomd-test-leaf.example`t`$HOME/.omd-dangling`texact`twindows`tstandard"
                "netrc`tomd-test-secrets.example`t`$HOME/.omd-secrets/local.ps1`texact`twindows`tsecret"
                "secretary`tomd-test-public.example`t`$HOME/.omd-fixture/public`texact`tboth`tstandard"
                "overlap`tomd-test-overlap.example`t`$HOME/.omd-fixture/fixture.env/child`texact`tboth`tstandard"
            )
            $examples = [Collections.Generic.List[string]]::new()
            try {
                [IO.File]::Copy((Join-Path $source 'bootstrap/windows/local-overlays.ps1'), $overlayHelper, $true)
                [IO.File]::Copy((Join-Path $source $auditRelative), $auditHelper, $true)
                foreach ($row in $rows) {
                    $name = ($row -split "`t")[1]
                    $example = Join-Path $checkout "docs/local-overlay-examples/$name"
                    if ([IO.File]::Exists($example)) { throw "Synthetic example path already exists: '$example'." }
                    $content = switch ($name) {
                        'omd-test-exact.example' { 'FIXTURE=<T> <foo.bar>' }
                        'omd-test-secrets.example' { '$env:FIXTURE_TOKEN = ''<fixture-token>''' }
                        default { '# fixture overlay' }
                    }
                    [IO.File]::WriteAllText($example, $content)
                    $examples.Add($example)
                }
                [IO.File]::WriteAllLines($manifest, $rows)
                [IO.File]::WriteAllText($counterpartPath, "unix_id`twindows_id`nforeign`tfixture`n")
                & $Exercise
            } finally {
                [IO.File]::WriteAllBytes($manifest, $original)
                [IO.File]::Copy((Join-Path $source $counterpartRelative), $counterpartPath, $true)
                [IO.File]::WriteAllBytes($overlayHelper, $originalHelper)
                [IO.File]::WriteAllBytes($auditHelper, $originalAudit)
                foreach ($example in $examples) { [IO.File]::Delete($example) }
            }
        }
    }

    AfterEach {
        # HOME is AllScope. A local assignment can change the value seen by later tests.
        $HOME | Should -BeExactly $pesterHome -Because 'omd fixtures must preserve HOME in the Pester process'
    }

    It 'prints help through both script entry points' {
        foreach ($launcherFlag in @($true, $false)) {
            $result = Invoke-TestOmd -Launcher:$launcherFlag -Command @('--config', $config, '--help')
            $result.ExitCode | Should -Be 0
            $result.Stdout | Should -Match 'omd overlay init'
            $result.Stdout | Should -Match 'omd restore'
            $result.Stdout | Should -Match 'omd doctor'
            $result.Stdout | Should -Match 'omd check \[--format json\]'
            $result.Stdout | Should -Match 'omd uninstall \[--confirm\]'
            $result.Stdout | Should -Not -Match '--no-backup'
        }
        $topic = Invoke-TestOmd -Command @('help', 'update')
        $topic.Stdout.Trim() | Should -BeExactly 'omd update'
        $uninstallTopic = Invoke-TestOmd -Command @('help', 'uninstall')
        $uninstallTopic.ExitCode | Should -Be 0
        $uninstallTopic.Stdout.Trim() | Should -BeExactly 'omd uninstall [--confirm]'
        foreach ($command in @(@{ Args = @('help', 'restore') }, @{ Args = @('restore', '-h') })) {
            $result = Invoke-TestOmd -Command $command.Args
            $result.ExitCode | Should -Be 0
            $result.Stdout.Trim() | Should -BeExactly 'omd restore [<timestamp>] [--apply]'
        }
    }

    It 'prints only the checkout skill without checking or changing the destination' {
        $skill = Join-Path $checkout '.agents/skills/devenv-doctor/SKILL.md'
        $checker = Join-Path $checkout 'bootstrap/windows/check.ps1'
        $bytes = [IO.File]::ReadAllBytes($skill)
        # PowerShell writes its startup cache on every launch; it is not doctor output.
        $inventory = {
            Get-ChildItem -LiteralPath $homeDirectory -Force -Recurse -File |
                Where-Object { -not ($_.Name -clike 'StartupProfileData-*' -and $_.Directory.Name -ceq 'PowerShell') } |
                Get-FileHash
        }
        $before = & $inventory
        [IO.File]::Move($checker, "$checker.saved")
        try {
            $topic = Invoke-TestOmd -Command @('help', 'doctor')
            $topic.Stdout.Trim() | Should -BeExactly 'omd doctor'
            $result = Invoke-TestOmd -Launcher -Command @('--config', $config, 'doctor')
            $result.ExitCode | Should -Be 0
            $result.Stderr | Should -BeNullOrEmpty
            [Linq.Enumerable]::SequenceEqual[byte]([Text.Encoding]::UTF8.GetBytes($result.Stdout), $bytes) | Should -BeTrue
            $invalid = Invoke-TestOmd -Command @('doctor', '--format', 'json')
            $invalid.ExitCode | Should -Be 2
            $invalid.Stdout | Should -BeNullOrEmpty
            [IO.File]::Delete($skill)
            $missing = Invoke-TestOmd -Command @('doctor')
            $missing.ExitCode | Should -Be 1
            $missing.Stdout | Should -BeNullOrEmpty
            $missing.Stderr | Should -Match 'SKILL.md'
            $after = & $inventory
            Compare-Object @($before) @($after) -Property Path, Hash | Should -BeNullOrEmpty
        } finally {
            [IO.File]::WriteAllBytes($skill, $bytes)
            [IO.File]::Move("$checker.saved", $checker)
        }
    }

    It 'rejects a symbolic link to a readable doctor skill' {
        $skill = Join-Path $checkout '.agents/skills/devenv-doctor/SKILL.md'
        [IO.File]::Move($skill, "$skill.saved")
        try {
            try {
                $null = [IO.File]::CreateSymbolicLink($skill, "$skill.saved")
            } catch [UnauthorizedAccessException], [PlatformNotSupportedException], [IO.IOException] {
                Set-ItResult -Skipped -Because "Cannot create a file symbolic link on this host. $_"
                return
            }
            $result = Invoke-TestOmd -Command @('doctor')
            $result.ExitCode | Should -Be 1
            $result.Stdout | Should -BeNullOrEmpty
            $result.Stderr | Should -Match 'regular skill file.*SKILL\.md'
        } finally {
            [IO.File]::Delete($skill)
            [IO.File]::Move("$skill.saved", $skill)
        }
    }

    It 'fails closed for a source without a dispatcher' {
        $emptySource = [IO.Directory]::CreateDirectory((Join-Path $TestDrive 'missing checkout')).FullName
        $emptyConfig = Join-Path $TestDrive 'missing config.json'
        [IO.File]::WriteAllText($emptyConfig, (@{ sourceDir = $emptySource } | ConvertTo-Json -Compress))
        $result = Invoke-TestOmd -Launcher -Command @("--config=$emptyConfig", 'where')
        $result.ExitCode | Should -Be 1
        $result.Stderr | Should -Match ([regex]::Escape($emptySource))
        (Invoke-TestOmd -Launcher -Command @("--config=$emptyConfig", '-h')).ExitCode | Should -Be 0
    }

    It 'prints usage with no launcher arguments and dispatcher help with one' {
        $environment = $testEnvironment.Clone()
        $environment.XDG_CONFIG_HOME = $configHome
        $bare = Invoke-TestOmd -Launcher -Environment $environment
        $bare.ExitCode | Should -Be 2 -Because $bare.Stderr
        $bare.Stderr | Should -Match 'Usage: omd'
        $help = Invoke-TestOmd -Launcher -Environment $environment -Command @('--help')
        $help.ExitCode | Should -Be 0 -Because $help.Stderr
        $help.Stderr | Should -BeNullOrEmpty
        $help.Stdout | Should -Match 'omd overlay init'
    }

    It 'requires a regular managed environment helper' {
        $saved = "$environmentHelper.saved"
        [IO.File]::Move($environmentHelper, $saved)
        try {
            $missing = Invoke-TestOmd -Launcher -Command @('--config', $config, 'where')
            $missing.ExitCode | Should -Be 1
            $missing.Stderr | Should -Match ([regex]::Escape($environmentHelper))
            $missing.Stderr | Should -Match 'chezmoi apply'
            [void][IO.Directory]::CreateDirectory($environmentHelper)
            $directory = Invoke-TestOmd -Launcher -Command @('--config', $config, 'where')
            $directory.ExitCode | Should -Be 1
            $directory.Stderr | Should -Match ([regex]::Escape($environmentHelper))
        } finally {
            if ([IO.Directory]::Exists($environmentHelper)) { [IO.Directory]::Delete($environmentHelper) }
            [IO.File]::Move($saved, $environmentHelper)
        }
    }

    It 'forwards bare, single, and joined config arguments through cmd.exe' -Skip:(-not $IsWindows) {
        $bin = [IO.Directory]::CreateDirectory((Join-Path $TestDrive 'launcher [omd] bin')).FullName
        [IO.File]::Copy($launcherPath, (Join-Path $bin 'omd.ps1'))
        [IO.File]::Copy((Join-Path $source 'dot_local/bin/omd.cmd'), (Join-Path $bin 'omd.cmd'))
        $environment = $testEnvironment.Clone()
        $environment.XDG_CONFIG_HOME = $configHome
        $environment.PATH = "$bin;$PSHOME;$env:PATH"
        $cmdArguments = @('/d', '/c', 'omd')
        $bare = Invoke-NativeCommand -Executable $env:ComSpec -Arguments $cmdArguments `
            -Environment $environment -AllowFailure
        $bare.ExitCode | Should -Be 2 -Because $bare.Stderr
        $bare.Stderr | Should -Match 'Usage: omd'
        foreach ($command in @(@('where'), @("--config=$config", 'where'))) {
            $result = Invoke-NativeCommand -Executable $env:ComSpec -Arguments ($cmdArguments + $command) `
                -Environment $environment -AllowFailure
            $result.ExitCode | Should -Be 0 -Because $result.Stderr
            $result.Stderr | Should -BeNullOrEmpty
            $result.Stdout.Replace('\', '/') | Should -Match ('(?m)^config: ' + [regex]::Escape($config.Replace('\', '/')) + '\r?$')
            $result.Stdout | Should -Match ('(?m)^backup_root: ' + [regex]::Escape($backup) + '\r?$')
        }
    }

    It 'forwards a dispatcher-only verb and preserves the caller Path on success and failure' {
        $sentinel = [IO.Directory]::CreateDirectory((Join-Path $TestDrive 'sentinel path')).FullName
        $environment = $testEnvironment.Clone()
        $environment.PATH = "$sentinel$([IO.Path]::PathSeparator)$env:PATH"
        $emptySource = [IO.Directory]::CreateDirectory((Join-Path $TestDrive 'invalid future checkout')).FullName
        $emptyConfig = Join-Path $TestDrive 'invalid future config.json'
        [IO.File]::WriteAllText($emptyConfig, (@{ sourceDir = $emptySource } | ConvertTo-Json -Compress))
        $originalDispatcher = [IO.File]::ReadAllBytes($dispatcher)
        [IO.File]::WriteAllText($dispatcher, @'
if ($PID -eq [int]$env:OMD_TEST_CALLER_PID) { throw 'Expected the dispatcher to run in a separate process.' }
ConvertTo-Json -InputObject $args -Compress
exit 0
'@)
        try {
            $command = @('--config', $config, 'fixture-command', 'two words')
            $forwarded = Invoke-TestOmd -Launcher -Environment $environment -Command $command
            $forwarded.ExitCode | Should -Be 0 -Because $forwarded.Stderr
            $forwarded.Stdout.TrimEnd("`r", "`n") | Should -BeExactly (ConvertTo-Json -InputObject $command -Compress)
            $command = @("--config=$config", 'fixture-command', '--literal=C:\fixture [omd]\two words', 'say "hello"', '')
            $forwarded = Invoke-TestOmd -Launcher -Environment $environment -Command $command
            $forwarded.ExitCode | Should -Be 0 -Because $forwarded.Stderr
            $forwarded.Stdout.TrimEnd("`r", "`n") | Should -BeExactly (ConvertTo-Json -InputObject $command -Compress)
            $failure = Invoke-TestOmd -Launcher -Environment $environment -Command @('--config', $emptyConfig, 'where')
            $failure.ExitCode | Should -Be 1 -Because $failure.Stderr
            $failure.Stderr | Should -Match ([regex]::Escape($emptySource))
        } finally {
            [IO.File]::WriteAllBytes($dispatcher, $originalDispatcher)
        }
    }

    It 'relays dispatcher diagnostics and exit codes after source resolution' {
        $originalDispatcher = [IO.File]::ReadAllBytes($dispatcher)
        try {
            foreach ($failure in @(
                @{ Code = "throw 'fixture dispatcher exploded'"; ExitCode = 1; Message = 'fixture dispatcher exploded' }
                @{ Code = "[Console]::Error.WriteLine('fixture dispatcher failed'); exit 17"; ExitCode = 17; Message = 'fixture dispatcher failed' }
            )) {
                [IO.File]::WriteAllText($dispatcher, $failure.Code)
                $result = Invoke-TestOmd -Launcher -Command @("--config=$config", 'fixture-command')
                $result.ExitCode | Should -Be $failure.ExitCode -Because $result.Stderr
                $result.Stderr | Should -Match $failure.Message
                $result.Stderr | Should -Not -Match 'Cannot use oh-my-devenv source'
            }
        } finally {
            [IO.File]::WriteAllBytes($dispatcher, $originalDispatcher)
        }
    }

    It 'returns 2 for invalid argument vector <Label>' -ForEach @(
        @{ Label = 'bare'; Command = @() }
        @{ Label = 'unknown'; Command = @('recover') }
        @{ Label = 'wrong case'; Command = @('Check') }
        @{ Label = 'non-ordinal lookalike'; Command = @("ch$([char]0xAD)eck") }
        @{ Label = 'flag abbreviation'; Command = @('--confi', 'file', 'where') }
        @{ Label = 'config without value'; Command = @('--config') }
        @{ Label = 'extra help token'; Command = @('--help', 'check') }
        @{ Label = 'unknown help topic'; Command = @('help', 'recover') }
        @{ Label = 'check format missing'; Command = @('check', '--format') }
        @{ Label = 'check format unknown'; Command = @('check', '--format', 'text') }
        @{ Label = 'check extra operand'; Command = @('check', '--format', 'json', 'extra') }
        @{ Label = 'overlay case'; Command = @('overlay', 'Init', 'mise') }
        @{ Label = 'duplicate confirmation'; Command = @('uninstall', '--confirm', '--confirm') }
    ) {
        $result = Invoke-TestOmd -Command $Command
        $result.ExitCode | Should -Be 2 -Because $result.Stderr
        $result.Stderr | Should -Match 'Usage: omd'
    }

    It 'explains that Windows uninstall rejects --no-backup (<Label>)' -ForEach @(
        @{ Label = 'without confirm'; Command = @('uninstall', '--no-backup') }
        @{ Label = 'with confirm'; Command = @('uninstall', '--confirm', '--no-backup') }
        @{ Label = 'before confirm'; Command = @('uninstall', '--no-backup', '--confirm') }
    ) {
        $result = Invoke-TestOmd -Command $Command
        $result.ExitCode | Should -Be 2 -Because $result.Stderr
        $result.Stderr | Should -Match 'not supported on Windows'
        $result.Stderr | Should -Not -Match 'requires --confirm'
        $result.Stderr | Should -Match 'Usage: omd'
    }

    It 'reports the bound location, branch, revision, and backup root' {
        $result = Invoke-TestOmd -Command @("--config=$config", 'where')
        $result.ExitCode | Should -Be 0 -Because $result.Stderr
        $expectedBranch = (Invoke-TestOmdGit -Command @('symbolic-ref', '--short', 'HEAD')).Stdout.Trim()
        $sha = (Invoke-TestOmdGit -Command @('rev-parse', '--short', 'HEAD')).Stdout.Trim()
        $rows = $result.Stdout.TrimEnd() -split '\r?\n'
        ($rows | ForEach-Object { ($_ -split ': ', 2)[0] }) -join ',' |
            Should -BeExactly 'source,config,config_exists,destination,backup_root,branch,revision'
        ConvertTo-PathKey ($rows[0].Substring('source: '.Length)) | Should -BeExactly (ConvertTo-PathKey $checkout)
        ConvertTo-PathKey ($rows[1].Substring('config: '.Length)) | Should -BeExactly (ConvertTo-PathKey $config)
        $rows[2] | Should -BeExactly 'config_exists: true'
        ConvertTo-PathKey ($rows[3].Substring('destination: '.Length)) | Should -BeExactly (ConvertTo-PathKey $homeDirectory)
        ConvertTo-PathKey ($rows[4].Substring('backup_root: '.Length)) | Should -BeExactly (ConvertTo-PathKey $backup)
        $rows | Should -Contain "branch: $expectedBranch"
        $rows[-1] | Should -Match $sha
    }

    It 'reports the selected alternate destination backup root from scriptEnv' {
        $alternate = [IO.Directory]::CreateDirectory((Join-Path $TestDrive 'alternate where destination')).FullName
        $alternateConfig = Join-Path $TestDrive 'alternate where config.json'
        $alternateBackup = Join-Path $TestDrive 'alternate first-run backups'
        $configData = @{
            sourceDir = $checkout
            destDir = $alternate
            scriptEnv = @{ OH_MY_DEVENV_WINDOWS_BACKUP_ROOT = $alternateBackup }
        }
        [IO.File]::WriteAllText($alternateConfig, (ConvertTo-Json -InputObject $configData -Compress))
        $result = Invoke-TestOmd -Launcher -Command @("--config=$alternateConfig", 'where')
        $result.ExitCode | Should -Be 0 -Because $result.Stderr
        $result.Stdout | Should -Match ('(?m)^backup_root: ' + [regex]::Escape($alternateBackup) + '\r?$')
    }

    It 'guards update and delegates once with the bound source and config' {
        $branch = (Invoke-TestOmdGit -Command @('symbolic-ref', '--short', 'HEAD')).Stdout.Trim()
        $readme = Join-Path $checkout 'README.md'
        $original = [IO.File]::ReadAllBytes($readme)
        $stubBin = [IO.Directory]::CreateDirectory((Join-Path $homeDirectory '.local/bin')).FullName
        $log = Join-Path $TestDrive 'update call'
        $environment = $testEnvironment.Clone()
        $environment.OMD_TEST_LOG = $log
        $stub = if ($IsWindows) {
            $path = Join-Path $stubBin 'chezmoi.cmd'
            [IO.File]::WriteAllText($path, "@echo off`r`necho %* > `"%OMD_TEST_LOG%`"`r`nexit /b 17`r`n")
            $path
        } else {
            $path = Join-Path $stubBin 'chezmoi'
            [IO.File]::WriteAllText($path, @'
#!/bin/sh
printf '%s\n' "$@" > "$OMD_TEST_LOG"
exit 17
'@)
            [IO.File]::SetUnixFileMode($path, 'UserRead, UserWrite, UserExecute')
            $path
        }
        try {
            [IO.File]::AppendAllText($readme, "`n")
            $dirty = Invoke-TestOmd -Command @('update') -Environment $environment
            $dirty.ExitCode | Should -Be 1
            $dirty.Stderr | Should -Match 'tracked changes.*release-channels'
            [IO.File]::WriteAllBytes($readme, $original)
            $null = Invoke-TestOmdGit -Command @('checkout', '--quiet', '--detach')
            $detached = Invoke-TestOmd -Command @('update') -Environment $environment
            $detached.ExitCode | Should -Be 1
            $detached.Stderr | Should -Match 'Switch.*release channel'
            $null = Invoke-TestOmdGit -Command @('checkout', '--quiet', $branch)
            $null = Invoke-TestOmdGit -Command @('branch', '--unset-upstream')
            $noUpstream = Invoke-TestOmd -Command @('update') -Environment $environment
            $noUpstream.ExitCode | Should -Be 1
            $noUpstream.Stderr | Should -Match 'Set the upstream'
            $log | Should -Not -Exist
            $null = Invoke-TestOmdGit -Command @('branch', "--set-upstream-to=origin/$branch")
            $clean = Invoke-TestOmd -Command @('--config', $config, 'update') -Environment $environment
            $clean.ExitCode | Should -Be 17 -Because $clean.Stderr
            $clean.Stdout | Should -Match ('Updating ' + [regex]::Escape("$branch from origin/$branch"))
            $arguments = [IO.File]::ReadAllText($log).TrimEnd().Replace('"', '').Replace([Environment]::NewLine, ' ')
            $arguments | Should -BeExactly "--config=$config --source=$checkout update"
        } finally {
            [IO.File]::WriteAllBytes($readme, $original)
            [IO.File]::Delete($stub)
        }
    }

    It 'forwards check and uninstall parameters and statuses' {
        foreach ($delegated in @('check', 'uninstall')) {
            $target = Join-Path $checkout "bootstrap/windows/$delegated.ps1"
            $original = [IO.File]::ReadAllBytes($target)
            [IO.File]::WriteAllText($target, @'
[CmdletBinding(SupportsShouldProcess)]
param([string]$Config, [string]$Destination, [switch]$Apply, [string]$Format, [string]$EffectiveSelection)
Set-StrictMode -Version Latest
if ($Apply -and -not $PSCmdlet.ShouldProcess($Destination, 'fixture')) { exit 99 }
[pscustomobject]@{ Config = $Config; Destination = $Destination; Apply = [bool]$Apply; Confirm = [bool]$PSBoundParameters['Confirm']
    Format = $Format; EffectiveSelection = $EffectiveSelection } |
    ConvertTo-Json -Compress
if ($Apply -or ($MyInvocation.MyCommand.Name -eq 'check.ps1' -and $Format -cne 'Json')) { exit 19 }
exit 0
'@)
            try {
                $result = Invoke-TestOmd -Command @('--config', $config, $delegated)
                $result.ExitCode | Should -Be $(if ($delegated -eq 'check') { 19 } else { 0 }) -Because ($result.Stderr + $result.Stdout)
                $fields = ConvertFrom-Json -InputObject $result.Stdout -AsHashtable
                # check forwards chezmoi's rendered configFile and destDir, as Hook 60 does;
                # chezmoi renders Windows paths with forward slashes, so compare full paths.
                [IO.Path]::GetFullPath($fields.Config) | Should -BeExactly ([IO.Path]::GetFullPath($config))
                [IO.Path]::GetFullPath($fields.Destination) | Should -BeExactly ([IO.Path]::GetFullPath($homeDirectory))
                $fields.Apply | Should -BeFalse
                if ($delegated -eq 'check') {
                    foreach ($launcherFlag in $false, $true) {
                        $formatted = Invoke-TestOmd -Launcher:$launcherFlag -Command @('--config', $config, 'check', '--format', 'json')
                        $formatted.ExitCode | Should -Be 0 -Because $formatted.Stderr
                        $formatted.Stderr | Should -BeExactly ''
                        $formattedFields = ConvertFrom-Json -InputObject $formatted.Stdout -AsHashtable
                        $formattedFields.Format | Should -BeExactly 'Json'
                        $formattedFields.Config | Should -BeExactly $fields.Config
                        $formattedFields.EffectiveSelection | Should -BeExactly $fields.EffectiveSelection
                    }
                } else {
                    $result = Invoke-TestOmd -Command @('--config', $config, 'uninstall', '--confirm')
                    $result.ExitCode | Should -Be 19 -Because $result.Stderr
                    $fields = ConvertFrom-Json -InputObject $result.Stdout -AsHashtable
                    $fields.Apply | Should -BeTrue
                    $fields.Confirm | Should -BeFalse
                }
            } finally { [IO.File]::WriteAllBytes($target, $original) }
        }
    }

    It 'passes the same effective selections and script environment as Hook 60' -Skip:(-not $IsWindows) {
        $paritySource = Join-Path $TestDrive 'parity source'
        $parityHelpers = Join-Path $paritySource 'bootstrap/windows'
        $parityHome = Join-Path $TestDrive 'parity destination'
        foreach ($directory in @($parityHelpers, $parityHome, (Join-Path $paritySource 'bootstrap/manifests'),
            (Join-Path $paritySource 'dot_config/oh-my-devenv/powershell'))) {
            [void][IO.Directory]::CreateDirectory($directory)
        }
        Copy-Item -LiteralPath (Join-Path $source '.chezmoitemplates') -Destination $paritySource -Recurse
        foreach ($helper in 'common.ps1', 'user-path.ps1') {
            [IO.File]::Copy((Join-Path $source "bootstrap/windows/$helper"), (Join-Path $parityHelpers $helper))
        }
        foreach ($relative in 'bootstrap/manifests/stacks.txt', 'dot_config/oh-my-devenv/powershell/environment.ps1') {
            [IO.File]::Copy((Join-Path $source $relative), (Join-Path $paritySource $relative))
        }
        [IO.File]::Copy((Join-Path $source '.chezmoiscripts/run_after_60-check.ps1.tmpl'),
            (Join-Path $paritySource 'run_after_60-check.ps1.tmpl'))
        $parityConfig = Join-Path $TestDrive 'check parity.json'
        $fixtureScriptEnv = @{
            OH_MY_DEVENV_WINDOWS_PROFILE_PATH = 'C:\fixture path\profile.ps1'
            OH_MY_DEVENV_WINDOWS_PATH_REGISTRY = 'Software\fixture check'
            OH_MY_DEVENV_WINDOWS_PATH_STATE = 'C:\fixture path\state.json'
            OH_MY_DEVENV_WINDOWS_PROBE_BIN = 'C:\fixture probe'
            CHECK_FIXTURE_EMPTY = ''
            CHECK_FIXTURE_DATE = '2026-12-14T09:00:00Z'
            Keys = 'fixture keys'
            Count = 'fixture count'
            Values = 'fixture values'
            CHECK_FIXTURE_VALUE = "quoted '"" 日本語`nsecond line"
        }
        [IO.File]::WriteAllText($parityConfig, (ConvertTo-Json -Depth 5 -InputObject @{
            sourceDir = $checkout
            destDir = $parityHome
            persistentState = Join-Path $TestDrive 'parity.boltdb'
            data = @{ desktopBaseline = $false; stacks = $stacks }
            scriptEnv = $fixtureScriptEnv
            interpreters = @{ ps1 = @{ command = $pwsh; args = @('-NoProfile', '-NonInteractive', '-File') } }
        }))
        $target = Join-Path $checkout 'bootstrap/windows/check.ps1'
        $original = [IO.File]::ReadAllBytes($target)
        $stub = @'
param([string]$Config, [string]$Destination, [string]$EffectiveSelection, [string]$ProfilePath,
    [string]$RegistryPath, [string]$ProbeFixtureBin, [string[]]$EnabledStacks, [switch]$DesktopBaseline)
$bound = ($PSBoundParameters.Keys | Sort-Object) -join ','
. (Join-Path $PSScriptRoot 'common.ps1')
. (Join-Path $PSScriptRoot 'user-path.ps1')
[ordered]@{
    bound = $bound
    destination = $Destination
    config = $Config
    choices = $EffectiveSelection
    profile = Get-HookProfilePath -Destination $Destination -HomeDirectory $HOME
    registry = (Get-HookUserPathTarget -Destination $Destination -HomeDirectory $HOME).RegistryPath
    probeBin = $env:OH_MY_DEVENV_WINDOWS_PROBE_BIN
    empty = $env:CHECK_FIXTURE_EMPTY
    fixture = $env:CHECK_FIXTURE_VALUE
    date = $env:CHECK_FIXTURE_DATE
    keys = $env:Keys
    count = $env:Count
    values = $env:Values
    path = $env:PATH
    exitCode = 19
} | ConvertTo-Json -Compress
exit 19
'@
        [IO.File]::WriteAllText((Join-Path $parityHelpers 'check.ps1'), $stub)
        [IO.File]::WriteAllText($target, $stub)
        $managedChezMoi = Join-Path ([IO.Directory]::CreateDirectory((Join-Path $homeDirectory '.local/bin')).FullName) 'chezmoi.exe'
        try {
            $environment = $testEnvironment.Clone()
            foreach ($entry in $fixtureScriptEnv.GetEnumerator()) { $environment[$entry.Key] = 'inherited' }
            $chezmoi = (Get-PathApplication -Name chezmoi).Source
            [IO.File]::Copy($chezmoi, $managedChezMoi, $true)
            $environment['PATH'] = Join-Path $TestDrive 'empty caller path'
            $hook = Invoke-NativeCommand -Executable $chezmoi -Environment $environment -AllowFailure -Arguments @(
                "--config=$parityConfig", "--source=$paritySource", 'apply', '--include=scripts'
            )
            $direct = Invoke-TestOmd -Command @('--config', $parityConfig, 'check') -Environment $environment
            $hook.ExitCode | Should -Be 1
            $hook.Stderr | Should -Match 'exit status 19'
            $direct.ExitCode | Should -Be 19 -Because $direct.Stderr
            $direct.Stdout.Trim() | Should -BeExactly $hook.Stdout.Trim()
            $inputs = ConvertFrom-Json -InputObject $direct.Stdout -AsHashtable -DateKind String
            $inputs.bound | Should -BeExactly 'Config,Destination,EffectiveSelection'
            $inputs.profile | Should -BeExactly $fixtureScriptEnv.OH_MY_DEVENV_WINDOWS_PROFILE_PATH
            $inputs.registry | Should -BeExactly $fixtureScriptEnv.OH_MY_DEVENV_WINDOWS_PATH_REGISTRY
            $inputs.probeBin | Should -BeExactly $fixtureScriptEnv.OH_MY_DEVENV_WINDOWS_PROBE_BIN
            $inputs.fixture | Should -BeExactly $fixtureScriptEnv.CHECK_FIXTURE_VALUE
            $inputs['empty'] | Should -BeNullOrEmpty
            $inputs['date'] | Should -BeExactly $fixtureScriptEnv['CHECK_FIXTURE_DATE']
            foreach ($name in 'Keys', 'Count', 'Values') {
                $inputs[$name.ToLowerInvariant()] | Should -BeExactly $fixtureScriptEnv[$name]
            }
            $inputs['path'] | Should -Not -Match ([regex]::Escape([IO.Path]::GetDirectoryName($managedChezMoi)))
        } finally {
            [IO.File]::WriteAllBytes($target, $original)
            [IO.File]::Delete($managedChezMoi)
        }
    }

    It 'prints targeted edit-config recovery for invalid saved selection in text mode' {
        $invalidConfig = Join-Path $TestDrive 'invalid desktop config.json'
        [IO.File]::WriteAllText($invalidConfig, (ConvertTo-Json -Depth 4 -InputObject @{
            sourceDir = $checkout; destDir = $homeDirectory
            data = @{ desktopBaseline = 'invalid'; stacks = $stacks }
        }))
        $text = Invoke-TestOmd -Command @('--config', $invalidConfig, 'check')
        $text.ExitCode | Should -Be 1
        $text.Stderr | Should -Match 'boolean desktopBaseline'
        ($text.Stdout + $text.Stderr) | Should -Match 'Checks failed\.'
        ($text.Stdout + $text.Stderr) | Should -Match ("chezmoi edit-config .*" + [regex]::Escape("--source=$checkout") + ".*" + [regex]::Escape("--config=$invalidConfig"))
        ($text.Stdout + $text.Stderr) | Should -Match ("chezmoi apply .*" + [regex]::Escape("--source=$checkout") + ".*" + [regex]::Escape("--config=$invalidConfig"))
        $json = Invoke-TestOmd -Command @('--config', $invalidConfig, 'check', '--format', 'json')
        $json.ExitCode | Should -Be 1
        $json.Stdout | Should -BeNullOrEmpty
        $json.Stderr | Should -Match 'boolean desktopBaseline'
    }

    It 'rejects preview and confirmation for an alternate configured destination before delegation' {
        $alternate = [IO.Directory]::CreateDirectory((Join-Path $TestDrive 'alternate destination')).FullName
        $alternateConfig = Join-Path $TestDrive 'alternate uninstall.json'
        [IO.File]::WriteAllText($alternateConfig, (@{ sourceDir = $checkout; destDir = $alternate } | ConvertTo-Json -Compress))
        $delegate = Join-Path $checkout 'bootstrap/windows/uninstall.ps1'
        $original = [IO.File]::ReadAllBytes($delegate)
        $marker = Join-Path $TestDrive 'uninstall delegate called'
        $environment = $testEnvironment.Clone()
        $environment.OMD_TEST_UNINSTALL_MARKER = $marker
        [IO.File]::WriteAllText($delegate, '[IO.File]::WriteAllText($env:OMD_TEST_UNINSTALL_MARKER, ''called'')')
        try {
            foreach ($apply in @($false, $true)) {
                $command = @('--config', $alternateConfig, 'uninstall')
                if ($apply) { $command += '--confirm' }
                $result = Invoke-TestOmd -Command $command -Environment $environment
                $result.ExitCode | Should -Be 1
                $diagnostic = $result.Stderr.Replace('\', '/')
                $diagnostic | Should -Match ([regex]::Escape($alternate.Replace('\', '/')))
                $diagnostic | Should -Match ([regex]::Escape($homeDirectory.Replace('\', '/')))
                $diagnostic | Should -Match 'uninstall\.ps1.*-Destination.*-ProfilePath.*-Config.*-BackupRoot.*-RegistryPath.*-StatePath'
                $marker | Should -Not -Exist
            }
        } finally { [IO.File]::WriteAllBytes($delegate, $original) }
    }

    It 'validates the real counterpart pairs and lists Windows hints in manifest order' {
        . (Join-Path $source 'bootstrap/windows/local-overlays.ps1')
        $manifest = Join-Path $checkout 'bootstrap/manifests/local-overlays.tsv'
        $original = [IO.File]::ReadAllBytes($manifest)
        try {
            [IO.File]::Copy((Join-Path $source 'bootstrap/manifests/local-overlays.tsv'), $manifest, $true)
            $slots = @(Read-LocalOverlay -Manifest $manifest)
            $unixIds = @($slots | Where-Object Platform -CEQ unix | ForEach-Object { $_.Id })
            $windowsIds = @($slots | Where-Object Platform -CEQ windows | ForEach-Object { $_.Id })
            $rows = [IO.File]::ReadAllLines($counterpartPath)
            $rows.Count | Should -BeGreaterThan 1
            $rows[0] | Should -BeExactly "unix_id`twindows_id"
            $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
            $expected = @{}
            foreach ($row in $rows[1..($rows.Count - 1)]) {
                $fields = $row.Split([char]9)
                $fields.Count | Should -Be 2
                $seen.Add($row) | Should -BeTrue
                ($fields[0] -cin $unixIds) | Should -BeTrue
                ($fields[1] -cin $windowsIds) | Should -BeTrue
                if (-not $expected.ContainsKey($fields[0])) { $expected[$fields[0]] = @() }
                $expected[$fields[0]] += $fields[1]
            }
            $list = Invoke-TestOmd -Command @('overlay', 'list')
            $list.ExitCode | Should -Be 0 -Because $list.Stderr
            foreach ($id in $unixIds) {
                $state = 'unavailable (unix)'
                if ($expected[$id]) { $state += ". Try $($expected[$id] -join ', ')." }
                $list.Stdout | Should -Match "(?m)^$id\t.*\t$([regex]::Escape($state))\r?$"
            }
        } finally { [IO.File]::WriteAllBytes($manifest, $original) }
    }

    It 'rejects invalid counterparts before listing or writing overlays' {
        Invoke-TestOverlayFixture {
            foreach ($row in "unknown`tfixture", "foreign`tforeign", "foreign`tssh_config", "fixture`tforeign",
                "foreign`tfixture", "foreign`tfixture`t", "foreign`tfixture`r", '') {
                [IO.File]::WriteAllText($counterpartPath, "unix_id`twindows_id`nforeign`tfixture`n$row`n")
                $list = Invoke-TestOmd -Command @('overlay', 'list')
                $list.ExitCode | Should -Be 1
                $list.Stderr | Should -Match 'local-overlay-counterparts\.tsv'
                $list.Stdout | Should -BeNullOrEmpty
                (Invoke-TestOmd -Command @('overlay', 'init', 'fixture')).ExitCode | Should -Be 1
                (Join-Path $homeDirectory '.omd-fixture') | Should -Not -Exist
            }
        }
    }

    It 'suggests only available Windows counterparts without accepting Unix IDs' {
        Invoke-TestOverlayFixture {
            $inventory = Join-Path $checkout 'bootstrap/manifests/local-overlays.tsv'
            $rows = foreach ($id in 'secrets', 'zshrc', 'bashrc', 'env', 'powershell_secrets', 'powershell_profile') {
                $platform = if ($id.StartsWith('powershell_')) { 'windows' } else { 'unix' }
                "$id`t$id.example`t`$HOME/.$id`texact`t$platform`tstandard"
            }
            [IO.File]::AppendAllLines($inventory, [string[]]$rows)
            [IO.File]::WriteAllText($counterpartPath, (@(
                "unix_id`twindows_id"
                "secrets`tpowershell_secrets"
                "zshrc`tpowershell_profile"
                "bashrc`tpowershell_profile"
                "env`tpowershell_profile"
            ) -join "`n"))
            $list = Invoke-TestOmd -Command @('overlay', 'list')
            $list.ExitCode | Should -Be 0 -Because $list.Stderr
            $list.Stdout | Should -Match '(?m)^foreign\t.*\tunavailable \(unix\)\r?$'
            foreach ($id in 'secrets', 'zshrc', 'bashrc', 'env') {
                $hint = if ($id -ceq 'secrets') { 'powershell_secrets' } else { 'powershell_profile' }
                $list.Stdout | Should -Match "(?m)^$id\t.*unavailable \(unix\)\. Try $hint\."
                $result = Invoke-TestOmd -Command @('overlay', 'init', $id)
                $result.ExitCode | Should -Be 2
                $result.Stderr | Should -Match 'Usage: omd'
                $result.Stderr | Should -Match "Try $hint\."
                (Join-Path $homeDirectory ".$id") | Should -Not -Exist
            }
        }
    }

    It 'lists and initializes exact and named overlays without overwriting' {
        Invoke-TestOverlayFixture {
            $list = Invoke-TestOmd -Command @('overlay', 'list')
            $list.ExitCode | Should -Be 0 -Because $list.Stderr
            (($list.Stdout.TrimEnd() -split '\r?\n') | ForEach-Object { ($_ -split "`t")[0] }) -join ',' |
                Should -BeExactly 'id,fixture,ssh_config,git_hooks,foreign,link_parent,link_leaf,netrc,secretary,overlap'
            $list.Stdout | Should -Match 'unavailable \(unix\)'
            (Test-Path -LiteralPath (Join-Path $homeDirectory '.omd-fixture')) | Should -BeFalse
            $unknown = Invoke-TestOmd -Command @('overlay', 'init', 'unknown')
            $unknown.ExitCode | Should -Be 2
            $unknown.Stderr | Should -Match 'Windows IDs: fixture, ssh_config, git_hooks'
            $foreign = Invoke-TestOmd -Command @('overlay', 'init', 'foreign')
            $foreign.ExitCode | Should -Be 2
            $foreign.Stderr | Should -Match 'Try fixture\.'
            foreach ($invalid in @(
                @{ Items = @('fixture', '--name', 'stem') }
                @{ Items = @('ssh_config') }
                @{ Items = @('ssh_config', '--Name', 'stem') }
                @{ Items = @('ssh_config', '--name', '..\escape') }
                @{ Items = @('git_hooks', '--name', 'NUL.txt') }
            )) {
                (Invoke-TestOmd -Command (@('overlay', 'init') + $invalid.Items)).ExitCode | Should -Be 2
            }
            $exact = Invoke-TestOmd -Command @('overlay', 'init', 'fixture')
            $exact.ExitCode | Should -Be 0 -Because $exact.Stderr
            $target = Join-Path $homeDirectory '.omd-fixture/fixture.env'
            [IO.File]::ReadAllText($target) | Should -BeExactly 'FIXTURE=<T> <foo.bar>'
            $exact.Stdout | Should -Not -Match 'Edit the placeholders'
            [IO.File]::WriteAllText($target, 'existing')
            (Invoke-TestOmd -Command @('overlay', 'init', 'fixture')).ExitCode | Should -Be 1
            [IO.File]::ReadAllText($target) | Should -BeExactly 'existing'
            foreach ($stem in @('first', 'second.conf', 'third.CONF')) {
                $ssh = Invoke-TestOmd -Command @('overlay', 'init', 'ssh_config', '--name', $stem)
                $ssh.ExitCode | Should -Be 0 -Because $ssh.Stderr
            }
            (Test-Path -LiteralPath (Join-Path $homeDirectory '.omd-fixture/ssh/first.conf') -PathType Leaf) | Should -BeTrue
            (Test-Path -LiteralPath (Join-Path $homeDirectory '.omd-fixture/ssh/second.conf') -PathType Leaf) | Should -BeTrue
            (Test-Path -LiteralPath (Join-Path $homeDirectory '.omd-fixture/ssh/third.CONF.conf') -PathType Leaf) | Should -BeTrue
            $hook = Invoke-TestOmd -Command @('overlay', 'init', 'git_hooks', '--name', 'pre-push')
            $hook.ExitCode | Should -Be 0 -Because $hook.Stderr
            $hook.Stdout | Should -Match '\[next\] Review the hook and register it in your local Git config\.'
            (Test-Path -LiteralPath (Join-Path $homeDirectory '.omd-fixture/hooks/pre-push') -PathType Leaf) | Should -BeTrue
            (Invoke-TestOmd -Command @('overlay', 'list')).Stdout | Should -Match '3 active'
        }
    }

    It 'uses the selected configuration Path targets for uninstall preview and apply' -Skip:(-not $IsWindows) {
        . (Join-Path $source 'bootstrap/windows/user-path.ps1')
        $uninstallFixture = [IO.Directory]::CreateDirectory((Join-Path $TestDrive 'selected uninstall')).FullName
        $uninstallHome = [IO.Directory]::CreateDirectory((Join-Path $uninstallFixture 'home')).FullName
        $uninstallSource = Join-Path $uninstallFixture 'source'
        $null = Invoke-NativeCommand -Executable $git -Arguments @('clone', '--quiet', '--shared', $source, $uninstallSource)
        $uninstallHelpers = Join-Path $uninstallSource 'bootstrap/windows'
        foreach ($name in 'omd.ps1', 'uninstall.ps1', 'configured-user-path.ps1') {
            [IO.File]::Copy((Join-Path $source "bootstrap/windows/$name"), (Join-Path $uninstallHelpers $name), $true)
        }
        # Windows resolves this known folder independently of the fixture HOME.
        [IO.File]::AppendAllText((Join-Path $uninstallHelpers 'completions.ps1'), @'

function Get-CompletionLocalData {
    param([string]$Destination)
    Join-Path $Destination 'AppData/Local'
}
'@)
        $configuredRegistry = "Software\oh-my-devenv-omd-tests-$([Guid]::NewGuid())"
        $unrelatedRegistry = "Software\oh-my-devenv-omd-tests-$([Guid]::NewGuid())"
        $configuredRecord = Join-Path $uninstallFixture 'configured-path.json'
        $unrelatedRecord = Join-Path $uninstallFixture 'unrelated-path.json'
        $configuredEntry = Join-Path $uninstallHome 'configured-bin'
        $unrelatedEntry = Join-Path $uninstallHome 'unrelated-bin'
        $userEntry = Join-Path $uninstallHome 'user-bin'
        $uninstallConfig = Join-Path $uninstallFixture 'selected.config.json'
        $configData = @{
            sourceDir = $uninstallSource
            destDir = $uninstallHome
            persistentState = Join-Path $uninstallFixture 'state.boltdb'
            data = @{ name = 'Fixture'; email = 'fixture@example.invalid'; desktopBaseline = $false; stacks = $stacks }
            scriptEnv = @{
                OH_MY_DEVENV_WINDOWS_PROFILE_PATH = Join-Path $uninstallHome 'profile.ps1'
                OH_MY_DEVENV_WINDOWS_BACKUP_ROOT = Join-Path $uninstallFixture 'first-run-backups'
                OH_MY_DEVENV_WINDOWS_PATH_REGISTRY = $configuredRegistry
            }
        }
        $uninstallEnvironment = $testEnvironment.Clone()
        $uninstallEnvironment['HOME'] = $uninstallHome
        $uninstallEnvironment['USERPROFILE'] = $uninstallHome
        $uninstallEnvironment['OH_MY_DEVENV_WINDOWS_PATH_REGISTRY'] = $unrelatedRegistry
        $uninstallEnvironment['OH_MY_DEVENV_WINDOWS_PATH_STATE'] = $unrelatedRecord
        $invocation = @{
            DispatcherPath = Join-Path $uninstallHelpers 'omd.ps1'
            Environment = $uninstallEnvironment
        }
        $uninstallCommand = @('--config', $uninstallConfig, 'uninstall')
        try {
            foreach ($target in @(
                @{ Registry = $configuredRegistry; Record = $configuredRecord; Entry = $configuredEntry }
                @{ Registry = $unrelatedRegistry; Record = $unrelatedRecord; Entry = $unrelatedEntry }
            )) {
                $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($target['Registry'])
                try { $key.SetValue('Path', "$($target['Entry']);$userEntry") } finally { $key.Dispose() }
                [IO.File]::WriteAllText($target['Record'], (ConvertTo-Json -InputObject @($target['Entry']) -Compress))
            }
            $configuredBytes = [IO.File]::ReadAllText($configuredRecord)
            $unrelatedBytes = [IO.File]::ReadAllText($unrelatedRecord)
            $missing = Invoke-NativeCommand -Executable $pwsh -Arguments @(
                '-NoProfile', '-File', (Join-Path $uninstallHelpers 'uninstall.ps1'), '-Config', $uninstallConfig
            ) -Environment $uninstallEnvironment -AllowFailure
            $missing.ExitCode | Should -Be 1
            $missing.Stderr | Should -Match ([regex]::Escape("Cannot read the chezmoi configuration at '$uninstallConfig'."))

            [IO.File]::WriteAllText($uninstallConfig, (ConvertTo-Json -InputObject $configData -Depth 4))
            $partialEnvironment = $uninstallEnvironment.Clone()
            $partialEnvironment['OH_MY_DEVENV_WINDOWS_PATH_REGISTRY'] = $null
            $partialEnvironment['OH_MY_DEVENV_WINDOWS_PATH_STATE'] = $null
            $partial = Invoke-TestOmd -DispatcherPath $invocation.DispatcherPath -Environment $partialEnvironment `
                -Command ($uninstallCommand + '--confirm')
            $partial.ExitCode | Should -Be 1
            $partial.Stderr | Should -Match 'Specify both OH_MY_DEVENV_WINDOWS_PATH_REGISTRY and OH_MY_DEVENV_WINDOWS_PATH_STATE for a Path fixture\.'

            $mixedEnvironment = $uninstallEnvironment.Clone()
            $mixedEnvironment['OH_MY_DEVENV_WINDOWS_PATH_STATE'] = $configuredRecord
            $mixed = Invoke-TestOmd -DispatcherPath $invocation.DispatcherPath -Environment $mixedEnvironment -Command $uninstallCommand
            $mixed.ExitCode | Should -Be 0 -Because $mixed.Stderr
            $mixed.Stdout | Should -Match ([regex]::Escape("user Path entry '$configuredEntry'"))
            $mixed.Stdout | Should -Match ([regex]::Escape("user Path record '$configuredRecord'"))

            $configData['scriptEnv']['OH_MY_DEVENV_WINDOWS_PATH_STATE'] = $configuredRecord
            [IO.File]::WriteAllText($uninstallConfig, (ConvertTo-Json -InputObject $configData -Depth 4))
            $preview = Invoke-TestOmd @invocation -Command $uninstallCommand
            $preview.ExitCode | Should -Be 0 -Because $preview.Stderr
            $preview.Stdout | Should -Match ([regex]::Escape("user Path entry '$configuredEntry'"))
            $preview.Stdout | Should -Match ([regex]::Escape("user Path record '$configuredRecord'"))
            $preview.Stdout | Should -Not -Match ([regex]::Escape($unrelatedEntry))
            (Read-UserPath -RegistryPath $configuredRegistry).Value | Should -BeExactly "$configuredEntry;$userEntry"
            (Read-UserPath -RegistryPath $unrelatedRegistry).Value | Should -BeExactly "$unrelatedEntry;$userEntry"
            [IO.File]::ReadAllText($configuredRecord) | Should -BeExactly $configuredBytes
            [IO.File]::ReadAllText($unrelatedRecord) | Should -BeExactly $unrelatedBytes

            $apply = Invoke-TestOmd @invocation -Command ($uninstallCommand + '--confirm')
            $apply.ExitCode | Should -Be 0 -Because $apply.Stderr
            (Read-UserPath -RegistryPath $configuredRegistry).Value | Should -BeExactly $userEntry
            $configuredRecord | Should -Not -Exist
            (Read-UserPath -RegistryPath $unrelatedRegistry).Value | Should -BeExactly "$unrelatedEntry;$userEntry"
            [IO.File]::ReadAllText($unrelatedRecord) | Should -BeExactly $unrelatedBytes
        } finally {
            foreach ($keyPath in $configuredRegistry, $unrelatedRegistry) {
                [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($keyPath, $false)
            }
        }
    }

    It 'validates the full local pack before filling missing overlays' {
        Invoke-TestOverlayFixture {
            $pack = [IO.Directory]::CreateDirectory((Join-Path $TestDrive 'local pack')).FullName
            $localHome = [IO.Directory]::CreateDirectory((Join-Path $TestDrive 'local home')).FullName
            $environment = @{ HOME = $localHome; USERPROFILE = $localHome; NO_COLOR = '1' }
            $ssh = [IO.Directory]::CreateDirectory((Join-Path $pack 'ssh_config')).FullName
            [IO.File]::WriteAllText((Join-Path $pack 'fixture'), 'replacement')
            [IO.File]::WriteAllText((Join-Path $pack 'secretary'), 'public')
            [IO.File]::WriteAllText((Join-Path $ssh 'team.conf'), 'team')
            $command = @('overlay', 'import', $pack)
            $target = Join-Path $localHome '.omd-fixture'
            $preview = Invoke-TestOmd -Command $command -Environment $environment
            $preview.ExitCode | Should -Be 0 -Because $preview.Stderr
            $preview.Stdout | Should -Match 'executable configuration'
            $preview.Stdout | Should -Match 'create\s+ssh_config/team.conf'
            [IO.Directory]::Exists($target) | Should -BeFalse
            $command += '--apply'
            foreach ($bad in 'netrc', 'overlap', 'foreign', 'unknown', 'ssh_config/bad', 'ssh_config/a..b.conf') {
                $path = Join-Path $pack $bad
                [IO.File]::WriteAllText($path, 'invalid')
                $result = Invoke-TestOmd -Command $command -Environment $environment
                $result.ExitCode | Should -Be 1
                $result.Stderr | Should -Match 'reject'
                if ($bad -eq 'netrc') { $result.Stderr | Should -Match 'secret manager' }
                if ($bad -eq 'overlap') { $result.Stderr | Should -Match 'overlapping target' }
                [IO.Directory]::Exists($target) | Should -BeFalse
                [IO.File]::Delete($path)
            }
            $link = Join-Path $ssh 'link.conf'
            $null = [IO.File]::CreateSymbolicLink($link, (Join-Path $pack 'fixture'))
            (Invoke-TestOmd -Command $command -Environment $environment).ExitCode | Should -Be 1
            [IO.File]::Delete($link)
            $outside = [IO.Directory]::CreateDirectory((Join-Path $TestDrive 'outside')).FullName
            $null = [IO.Directory]::CreateSymbolicLink($target, $outside)
            try {
                (Invoke-TestOmd -Command $command -Environment $environment).ExitCode | Should -Be 1
                [IO.Directory]::GetFileSystemEntries($outside).Count | Should -Be 0
            } finally { [IO.Directory]::Delete($target) }
            $null = [IO.Directory]::CreateDirectory($target)
            $existing = Join-Path $target 'fixture.env'
            [IO.File]::WriteAllText($existing, 'operator')
            $result = Invoke-TestOmd -Command $command -Environment $environment
            $result.ExitCode | Should -Be 0 -Because $result.Stderr
            $result.Stdout | Should -Match 'conflict-skip\s+fixture'
            [IO.File]::ReadAllText($existing) | Should -BeExactly 'operator'
            [IO.File]::ReadAllText((Join-Path $target 'public')) | Should -BeExactly 'public'
            [IO.File]::ReadAllText((Join-Path $target 'ssh/team.conf')) | Should -BeExactly 'team'
        }
    }

    It 'passes only explicit proxy and CA settings to isolated pack Git' {
        $stub = Join-Path $TestDrive 'git-stub.ps1'
        [IO.File]::WriteAllText($stub, @'
Get-ChildItem Env: | ForEach-Object { "$($_.Name)=$($_.Value)" }
$args
'@)
        $helper = Join-Path $source 'bootstrap/windows/overlay-import.ps1'
        $probe = Join-Path $TestDrive 'probe.ps1'
        # Use pwsh as the Git executable so the stub can inspect its real child environment.
        $scriptText = [IO.File]::ReadAllText($helper).Replace('(Get-PathApplication -Name git).Source', '$env:OMD_PWSH').
            Replace('$start.WorkingDirectory = $scratch', @'
$start.WorkingDirectory = $scratch
foreach ($arg in '-NoProfile', '-File', $env:OMD_STUB) { $start.ArgumentList.Add($arg) }
'@)
        [IO.File]::WriteAllText($probe, $scriptText + @'

$scratch = $PSScriptRoot
Invoke-OmdPackGit -Arguments @('probe')
'@)
        $environment = $testEnvironment.Clone()
        $environment.OMD_PWSH = $pwsh
        $environment.OMD_STUB = $stub
        $allowed = 'HTTPS_PROXY', 'ALL_PROXY', 'NO_PROXY', 'SSL_CERT_FILE', 'SSL_CERT_DIR', 'CURL_CA_BUNDLE'
        foreach ($key in $allowed) { $environment[$key] = "fixture $key" }
        foreach ($key in 'GIT_SSL_NO_VERIFY', 'GIT_ASKPASS', 'SSH_ASKPASS', 'GIT_SSH_COMMAND', 'GIT_CONFIG_COUNT',
            'GIT_CONFIG_GLOBAL', 'GIT_CREDENTIAL_HELPER', 'LD_LIBRARY_PATH') { $environment[$key] = 'blocked' }
        foreach ($ca in '', 'GIT_SSL_CAINFO', 'GIT_SSL_CAPATH') {
            $environment.GIT_SSL_CAINFO = ''
            $environment.GIT_SSL_CAPATH = ''
            if ($ca) { $environment[$ca] = 'fixture CA' }
            $result = Invoke-NativeCommand -Executable $pwsh -Arguments @('-NoProfile', '-File', $probe) -Environment $environment
            $lines = $result.Stdout -split '\r?\n'
            foreach ($key in $allowed) { $lines | Should -Contain "$key=fixture $key" }
            $lines | Should -Contain 'GIT_CONFIG_NOSYSTEM=1'
            $lines | Should -Contain "GIT_CONFIG_GLOBAL=$(Join-Path $TestDrive 'empty-config')"
            $lines | Should -Contain "core.hooksPath=$(Join-Path $TestDrive 'no-hooks')"
            $lines | Should -Contain 'probe'
            $result.Stdout | Should -Not -Match '=blocked|GIT_SSL_CA(INFO|PATH)=\r?\n'
            if ($ca) { $lines | Should -Contain "$ca=fixture CA" }
            if ($IsWindows -and -not $ca) { $lines | Should -Contain 'http.sslBackend=schannel' }
            else { $lines | Should -Not -Contain 'http.sslBackend=schannel' }
        }
    }

    It 'pins Git HEAD, preserves raw blobs and reports a late conflict' {
        Invoke-TestOverlayFixture {
            $remote = Join-Path $TestDrive 'remote'
            $remoteHome = [IO.Directory]::CreateDirectory((Join-Path $TestDrive 'remote home')).FullName
            $environment = @{ HOME = $remoteHome; USERPROFILE = $remoteHome; NO_COLOR = '1' }
            $null = Invoke-NativeCommand -Executable $git -Arguments @('init', '-q', $remote)
            $bytes = [byte[]]@(0, 10, 13, 255)
            [IO.File]::WriteAllBytes((Join-Path $remote 'fixture'), $bytes)
            $commitArgs = @('-C', $remote, '-c', 'user.email=test@example.invalid', '-c', 'user.name=Fixture', 'commit', '-qm', 'fixture')
            $null = Invoke-NativeCommand -Executable $git -Arguments @('-C', $remote, 'add', '.')
            $null = Invoke-NativeCommand -Executable $git -Arguments $commitArgs
            $head = (Invoke-NativeCommand -Executable $git -Arguments @('-C', $remote, 'rev-parse', 'HEAD')).Stdout.Trim()
            $helper = Join-Path $checkout 'bootstrap/windows/overlay-import.ps1'
            $original = [IO.File]::ReadAllText($helper)
            $command = @('overlay', 'import', 'https://example.invalid/team.git')
            $target = Join-Path $remoteHome '.omd-fixture'
            foreach ($bad in 'http://example.invalid/team', 'file:///fixture', 'git@example.invalid:team',
                'https://user:pass@example.invalid/team', 'https://example.invalid/team?q', 'https://example.invalid/team#ref',
                'https://example.invalid/bad%zz') {
                $result = Invoke-TestOmd -Command @('overlay', 'import', $bad, '--apply') -Environment $environment
                $result.ExitCode | Should -Be 2
                $result.Stderr | Should -Match 'credential-free HTTPS Git URL'
            }
            foreach ($url in 'https://example.invalid/team%20space/repo.git', 'https://[2001:db8::1]:8443/team') {
                $result = Invoke-TestOmd -Command @('overlay', 'import', $url, '--apply') -Environment $environment
                $result.ExitCode | Should -Be 2
                $result.Stderr | Should -Match 'Remote apply requires --commit'
            }
            # Replace the transport only in the fixture copy. Simulate another
            # process creating the second target after preflight.
            $patched = $original.Replace("['GIT_ALLOW_PROTOCOL'] = 'https'", "['GIT_ALLOW_PROTOCOL'] = 'file'").
                Replace('$pack, ''repo''', '$env:OMD_PACK_URI, ''repo''').
                Replace('try { Write-OmdPlannedFile -Entry $item }', @'
try {
    if ($item.Id -eq 'git_hooks') {
        $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($item.Target))
        [IO.File]::WriteAllText($item.Target, 'raced')
    }
    Write-OmdPlannedFile -Entry $item
}
'@)
            $patched | Should -Match "GIT_ALLOW_PROTOCOL'\] = 'file'"
            $patched | Should -Match 'OMD_PACK_URI'
            $environment.OMD_PACK_URI = [Uri]::new($remote).AbsoluteUri
            try {
                [IO.File]::WriteAllText($helper, $patched)
                (Invoke-TestOmd -Command ($command + '--apply') -Environment $environment).ExitCode | Should -Be 2
                (Invoke-TestOmd -Command ($command + @('--apply', '--commit', '123')) -Environment $environment).ExitCode | Should -Be 2
                $preview = Invoke-TestOmd -Command $command -Environment $environment
                $preview.ExitCode | Should -Be 0 -Because $preview.Stderr
                $preview.Stdout | Should -Match "HEAD $head"
                [IO.Directory]::Exists($target) | Should -BeFalse
                $null = [IO.Directory]::CreateDirectory((Join-Path $remote 'git_hooks'))
                [IO.File]::WriteAllText((Join-Path $remote 'git_hooks/second'), 'second')
                $null = Invoke-NativeCommand -Executable $git -Arguments @('-C', $remote, 'add', '.')
                $null = Invoke-NativeCommand -Executable $git -Arguments $commitArgs
                $apply = $command + @('--apply', '--commit')
                $result = Invoke-TestOmd -Command ($apply + $head) -Environment $environment
                $result.ExitCode | Should -Be 1
                $result.Stderr | Should -Match 'Preview again'
                [IO.Directory]::Exists($target) | Should -BeFalse
                $head = (Invoke-NativeCommand -Executable $git -Arguments @('-C', $remote, 'rev-parse', 'HEAD')).Stdout.Trim()
                # A failure after creating the first snapshot must not reject the next blob.
                $broken = $patched.Replace('[pscustomobject]@{ Path = $path; Kind = $kind; Source = $oid }', @'
if ($path -eq 'fixture') { $oid = '0' * 40 }
[pscustomobject]@{ Path = $path; Kind = $kind; Source = $oid }
'@)
                [IO.File]::WriteAllText($helper, $broken)
                $partial = Invoke-TestOmd -Command $command -Environment $environment
                $partial.ExitCode | Should -Be 1
                $partial.Stderr | Should -Match 'reject\s+fixture'
                $partial.Stdout | Should -Match 'create\s+git_hooks/second'
                [IO.File]::WriteAllText($helper, $patched)
                $result = Invoke-TestOmd -Command ($apply + $head) -Environment $environment
                $result.ExitCode | Should -Be 1 -Because $result.Stderr
                $result.Stdout | Should -Match 'created\s+fixture'
                $result.Stderr | Should -Match 'Earlier files remain'
                [IO.File]::ReadAllBytes((Join-Path $target 'fixture.env')) | Should -Be $bytes
                [IO.File]::ReadAllText((Join-Path $target 'hooks/second')) | Should -BeExactly 'raced'
                (Invoke-TestOmd -Command ($apply + $head) -Environment $environment).ExitCode | Should -Be 0
            } finally { [IO.File]::WriteAllText($helper, $original) }
        }
    }


    It 'refuses a linked ancestor and a dangling link' {
        Invoke-TestOverlayFixture {
            $elsewhere = [IO.Directory]::CreateDirectory((Join-Path $TestDrive 'link destination')).FullName
            $gitParent = Join-Path $homeDirectory '.omd-links/parent'
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($gitParent))
            if ($IsWindows) {
                $null = New-Item -ItemType Junction -Path $gitParent -Target $elsewhere
            } else {
                $null = [IO.Directory]::CreateSymbolicLink($gitParent, $elsewhere)
            }
            try {
                $result = Invoke-TestOmd -Command @('overlay', 'init', 'link_parent')
                $result.ExitCode | Should -Be 1 -Because $result.Stderr
                $result.Stderr | Should -Match 'non-linked directory'
                @(Get-ChildItem -LiteralPath $elsewhere).Count | Should -Be 0
                (Invoke-TestOmd -Command @('overlay', 'list')).Stdout | Should -Match '(?m)^link_parent.*\tunsafe\r?$'
            } finally { [IO.Directory]::Delete($gitParent) }
            $target = Join-Path $homeDirectory '.omd-dangling'
            $missing = Join-Path $elsewhere 'never-created'
            $null = [IO.File]::CreateSymbolicLink($target, $missing)
            try {
                (Invoke-TestOmd -Command @('overlay', 'init', 'link_leaf')).ExitCode | Should -Be 1
                $missing | Should -Not -Exist
                (Invoke-TestOmd -Command @('overlay', 'list')).Stdout | Should -Match '(?m)^link_leaf.*unsafe'
            } finally { [IO.File]::Delete($target) }
        }
    }

    It 'lists file links only for standard overlays and refuses writes to them' {
        Invoke-TestOverlayFixture {
            $manifest = Join-Path $checkout 'bootstrap/manifests/local-overlays.tsv'
            [IO.File]::AppendAllLines($manifest, [string[]]@(
                "bootstrap_env`tbootstrap.env.example`t`$HOME/.omd-fixture/bootstrap.env`texact`tboth`tstandard"
            ))
            $linkedHome = [IO.Directory]::CreateDirectory((Join-Path $TestDrive 'linked overlay home')).FullName
            $environment = @{ HOME = $linkedHome; USERPROFILE = $linkedHome; NO_COLOR = '1' }
            $target = Join-Path $TestDrive 'linked overlay target'
            [IO.File]::WriteAllText($target, 'operator value')
            $exact = Join-Path $linkedHome '.omd-fixture/fixture.env'
            $glob = Join-Path $linkedHome '.omd-fixture/ssh/linked.conf'
            $bootstrap = Join-Path $linkedHome '.omd-fixture/bootstrap.env'
            $secret = Join-Path $linkedHome '.omd-secrets/local.ps1'
            foreach ($link in $exact, $glob, $bootstrap, $secret) {
                [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($link))
                $null = [IO.File]::CreateSymbolicLink($link, $target)
            }
            $directoryLink = Join-Path $linkedHome '.omd-dangling'
            $null = [IO.Directory]::CreateSymbolicLink($directoryLink, $linkedHome)
            try {
                $result = Invoke-TestOmd -Command @('overlay', 'list') -Environment $environment
                $result.ExitCode | Should -Be 0 -Because $result.Stderr
                $result.Stdout | Should -Match '(?m)^fixture\t.*\tpresent\r?$'
                $result.Stdout | Should -Match '(?m)^ssh_config\t.*\t1 active\r?$'
                foreach ($id in 'bootstrap_env', 'netrc', 'link_leaf') {
                    $result.Stdout | Should -Match "(?m)^$id\t.*\tunsafe\r?$"
                }
                $pack = [IO.Directory]::CreateDirectory((Join-Path $TestDrive 'linked overlay pack')).FullName
                [IO.File]::WriteAllText((Join-Path $pack 'fixture'), 'replacement')
                foreach ($command in @(
                    @{ Arguments = @('overlay', 'init', 'fixture') }
                    @{ Arguments = @('overlay', 'init', 'ssh_config', '--name', 'linked') }
                    @{ Arguments = @('overlay', 'import', $pack, '--apply') }
                )) {
                    (Invoke-TestOmd -Command $command.Arguments -Environment $environment).ExitCode | Should -Be 1
                }
                [IO.File]::ReadAllText($target) | Should -BeExactly 'operator value'
                foreach ($link in $exact, $glob) {
                    [IO.File]::ResolveLinkTarget($link, $false).FullName | Should -BeExactly $target
                }
            } finally {
                [IO.Directory]::Delete($directoryLink)
                foreach ($link in $exact, $glob, $bootstrap, $secret) { [IO.File]::Delete($link) }
            }
        }
    }

    It 'creates Windows secrets with a protected ACL at creation' -Skip:(-not $IsWindows) {
        Invoke-TestOverlayFixture {
            $result = Invoke-TestOmd -Command @('overlay', 'init', 'netrc')
            $result.ExitCode | Should -Be 0 -Because $result.Stderr
            $result.Stdout | Should -Match '\[next\].*placeholders'
            $secrets = Join-Path $homeDirectory '.omd-secrets/local.ps1'
            $acl = Get-Acl -LiteralPath $secrets
            $acl.AreAccessRulesProtected | Should -BeTrue
            $rules = $acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])
            $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
            try { $user = $identity.User.Value } finally { $identity.Dispose() }
            $expected = @('S-1-5-18', 'S-1-5-32-544', $user | Sort-Object -Unique)
            $rules.Count | Should -Be $expected.Count
            foreach ($rule in $rules) {
                $expected | Should -Contain $rule.IdentityReference.Value
                $rule.IsInherited | Should -BeFalse
                $rule.AccessControlType | Should -Be 'Allow'
                if ($rule.IdentityReference.Value -in @('S-1-5-18', 'S-1-5-32-544')) {
                    $rule.FileSystemRights | Should -Be ([Security.AccessControl.FileSystemRights]::FullControl)
                } else {
                    ($rule.FileSystemRights -band [Security.AccessControl.FileSystemRights]::Modify) |
                        Should -Be ([Security.AccessControl.FileSystemRights]::Modify)
                }
            }
            (Invoke-TestOmd -Command @('overlay', 'list')).Stdout | Should -Match '(?m)^netrc.*present'
        }
    }

    Context 'first-run restore' {
        BeforeAll {
            . (Join-Path $source 'bootstrap/windows/backup.ps1')
            . (Join-Path $source 'bootstrap/windows/local-overlays.ps1')
            . (Join-Path $source 'bootstrap/windows/stack-selection.ps1')
            $syntax = [Management.Automation.Language.Parser]::ParseFile($dispatcher, [ref]$null, [ref]$null)
            foreach ($name in @('Get-OmdRestorePlan', 'Get-OmdMissingDirectory')) {
                $definition = $syntax.Find({
                    param($node)
                    $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq $name
                }, $false)
                . ([scriptblock]::Create($definition.Extent.Text))
            }

            function Write-TestSnapshotFile {
                param([string]$Stamp, [string]$Target, [string]$Content)

                $path = Get-BackupPath -Path $Target -RunDirectory (Join-Path $restoreBackup $Stamp)
                $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
                [IO.File]::WriteAllText($path, $Content)
                $path
            }

            function Get-TestRecoveryCommandArgument {
                param([string]$Output)

                $marker = 'pwsh -NoProfile -File '
                $line = @($Output -split '\r?\n' | Where-Object { $_.Contains($marker) })
                $line.Count | Should -Be 1
                $errors = $null
                $parsed = [Management.Automation.Language.Parser]::ParseInput(
                    $line[0].Substring($line[0].IndexOf($marker, [StringComparison]::Ordinal)), [ref]$null, [ref]$errors)
                $errors | Should -BeNullOrEmpty
                $parsed.EndBlock.Statements.Count | Should -Be 1
                $parsed.EndBlock.Statements[0].PipelineElements.Count | Should -Be 1
                foreach ($element in $parsed.EndBlock.Statements[0].PipelineElements[0].CommandElements) {
                    if ($element -is [Management.Automation.Language.CommandParameterAst]) { $element.Extent.Text }
                    else { $element.Value }
                }
            }
        }

        BeforeEach {
            $restoreFixture = [IO.Directory]::CreateDirectory((Join-Path $TestDrive ([Guid]::NewGuid().ToString('N')))).FullName
            $restoreHome = [IO.Directory]::CreateDirectory((Join-Path $restoreFixture 'home [restore]')).FullName
            $restoreBackup = Join-Path $restoreFixture 'backup'
            $redirectedProfile = Join-Path $restoreFixture 'redirected Documents/PowerShell/profile.ps1'
            $restoreEnvironment = $testEnvironment.Clone()
            $restoreEnvironment.HOME = $restoreHome
            $restoreEnvironment.USERPROFILE = $restoreHome
            $restoreEnvironment.XDG_CONFIG_HOME = Join-Path $restoreFixture 'xdg config'
            $restoreEnvironment.APPDATA = Join-Path $restoreFixture 'roaming data'
            $restoreEnvironment.OMD_TEST_PROFILE = $redirectedProfile
            $restoreEnvironment.OH_MY_DEVENV_WINDOWS_PROFILE_PATH = $null
            $restoreEnvironment.OH_MY_DEVENV_WINDOWS_BACKUP_ROOT = $restoreBackup
            Set-Variable -Name firstStamp -Value '20260101T000000123Z-12345678-abcd-1234-ABCD-123456789abc'
            Set-Variable -Name secondStamp -Value '20260102T000000123Z-12345678-abcd-1234-abcd-123456789abc'
        }

        It 'rejects traversal and other invalid restore argument vectors' {
            foreach ($invalid in @(
                @{ Args = @('restore', '../20260101T000000Z') }
                @{ Args = @('restore', $firstStamp, $secondStamp) }
                @{ Args = @('restore', '--apply', '--apply') }
                @{ Args = @('restore', '--Apply') }
                @{ Args = @('restore', "$firstStamp`n") }
                @{ Args = @('restore', '-h', '--apply') }
            )) {
                (Invoke-TestOmd -Command $invalid.Args -Environment $restoreEnvironment).ExitCode | Should -Be 2
            }
        }

        It 'reports no backups and rejects an alternate chezmoi destination' {
            $preview = Invoke-TestOmd -Command @('restore') -Environment $restoreEnvironment
            $preview.ExitCode | Should -Be 0 -Because $preview.Stderr
            $preview.Stdout | Should -Match 'No first-run backups'
            (Invoke-TestOmd -Command @('restore', '--apply') -Environment $restoreEnvironment).ExitCode | Should -Be 1
            (Invoke-TestOmd -Command @('restore', $firstStamp) -Environment $restoreEnvironment).ExitCode | Should -Be 1
            $result = Invoke-TestOmd -Command @('--config', $config, 'restore', '--apply') -Environment $restoreEnvironment
            $result.ExitCode | Should -Be 1
            $result.Stderr | Should -Match 'differs from HOME'
            [IO.Directory]::Exists($restoreBackup) | Should -BeFalse
        }

        It 'reads the backup root from the selected configuration with no shell override' {
            $restoreConfig = Join-Path $restoreFixture 'config [restore].json'
            [IO.File]::WriteAllText($restoreConfig, (ConvertTo-Json -Compress -InputObject @{
                destDir = $restoreHome
                sourceDir = $checkout
                scriptEnv = @{ OH_MY_DEVENV_WINDOWS_BACKUP_ROOT = $restoreBackup }
            }))
            $restoreEnvironment.OH_MY_DEVENV_WINDOWS_BACKUP_ROOT = $null
            $result = Invoke-TestOmd -Command @("--config=$restoreConfig", 'restore') -Environment $restoreEnvironment
            $result.ExitCode | Should -Be 0 -Because $result.Stderr
            $result.Stdout.TrimEnd() | Should -BeExactly "No first-run backups found at '$restoreBackup'."
        }

        It 'restores a HOME file when the profile path is on a UNC share' -Skip:(-not $IsWindows) {
            $restoreEnvironment.OH_MY_DEVENV_WINDOWS_PROFILE_PATH = '\\fixture.invalid\Profiles\profile.ps1'
            $target = Join-Path $restoreHome 'missing'
            $null = Write-TestSnapshotFile -Stamp $firstStamp -Target $target -Content 'pre-baseline'
            $result = Invoke-TestOmd -Command @('restore', $firstStamp, '--apply') -Environment $restoreEnvironment
            $result.ExitCode | Should -Be 0 -Because $result.Stderr
            [IO.File]::ReadAllText($target) | Should -BeExactly 'pre-baseline'
        }

        It 'previews and fills holes while preserving identical files, conflicts, and the backup' -Skip:(-not $IsWindows) {
            $missing = Join-Path $restoreHome 'nested/missing'
            $same = Join-Path $restoreHome 'same'
            $different = Join-Path $restoreHome 'different'
            $content = "old file, CRLF and a NUL`r`n$([char]0)"
            $copy = Write-TestSnapshotFile -Stamp $firstStamp -Target $missing -Content $content
            $null = Write-TestSnapshotFile -Stamp $firstStamp -Target $same -Content 'same'
            $conflict = Write-TestSnapshotFile -Stamp $firstStamp -Target $different -Content 'old'
            [IO.File]::WriteAllText($same, 'same')
            [IO.File]::WriteAllText($different, 'current')
            $lastWrite = [IO.File]::GetLastWriteTimeUtc($same)
            $backupHash = (Get-FileHash -LiteralPath $copy).Hash
            $preview = Invoke-TestOmd -Command @('restore') -Environment $restoreEnvironment
            $preview.ExitCode | Should -Be 0 -Because $preview.Stderr
            $preview.Stdout | Should -Match 'restore=1 unchanged=1 conflict=1'
            $preview.Stdout | Should -Match "restore $firstStamp --apply"
            [IO.Directory]::Exists([IO.Path]::GetDirectoryName($missing)) | Should -BeFalse
            $applied = Invoke-TestOmd -Command @('restore', '--apply') -Environment $restoreEnvironment
            $applied.ExitCode | Should -Be 1
            $applied.Stderr | Should -BeNullOrEmpty
            $applied.Stdout | Should -Match 'restored=1 unchanged=1 conflict=1'
            $applied.Stdout | Should -Match ([regex]::Escape("conflict '$different'"))
            [IO.File]::ReadAllText($missing) | Should -BeExactly $content
            (Get-FileHash -LiteralPath $missing).Hash | Should -BeExactly $backupHash
            (Get-FileHash -LiteralPath $copy).Hash | Should -BeExactly $backupHash
            [IO.File]::GetLastWriteTimeUtc($same) | Should -Be $lastWrite
            [IO.File]::ReadAllText($different) | Should -BeExactly 'current'
            [IO.File]::ReadAllText($conflict) | Should -BeExactly 'old'
        }

        It 'lists the two snapshot types, requires selection, and restores the redirected all-hosts profile' -Skip:(-not $IsWindows) {
            $regular = Join-Path $restoreHome 'config'
            $null = Write-TestSnapshotFile -Stamp $secondStamp -Target $redirectedProfile -Content '# old profile'
            $null = Write-TestSnapshotFile -Stamp $firstStamp -Target $regular -Content '# old config'
            $listing = Invoke-TestOmd -Command @('restore') -Environment $restoreEnvironment
            $listing.ExitCode | Should -Be 0 -Because $listing.Stderr
            $lines = $listing.Stdout -split '\r?\n'
            $lines[0] | Should -BeExactly "$firstStamp (1 files)"
            $lines[1] | Should -BeExactly "$secondStamp (1 files, profile-only)"
            $refused = Invoke-TestOmd -Command @('restore', '--apply') -Environment $restoreEnvironment
            $refused.ExitCode | Should -Be 2
            $refused.Stdout | Should -Match 'explicit timestamp'
            [IO.File]::Exists($regular) | Should -BeFalse
            [IO.Directory]::Exists([IO.Path]::GetDirectoryName($redirectedProfile)) | Should -BeFalse
            $applied = Invoke-TestOmd -Command @('restore', '--apply', $secondStamp) -Environment $restoreEnvironment
            $applied.ExitCode | Should -Be 0 -Because $applied.Stderr
            [IO.File]::ReadAllText($redirectedProfile) | Should -BeExactly '# old profile'
            [IO.File]::Exists($regular) | Should -BeFalse
        }

        It 'uses the hook override for profile-only listings and outside-HOME restore' -Skip:(-not $IsWindows) {
            $override = Join-Path $restoreFixture 'custom profile/overridden.ps1'
            $restoreEnvironment.OH_MY_DEVENV_WINDOWS_PROFILE_PATH = $override
            $null = Write-TestSnapshotFile -Stamp $firstStamp -Target $redirectedProfile -Content '# unselected default'
            $null = Write-TestSnapshotFile -Stamp $secondStamp -Target $override -Content '# selected override'
            $listing = Invoke-TestOmd -Command @('restore') -Environment $restoreEnvironment
            $listing.ExitCode | Should -Be 0 -Because $listing.Stderr
            $lines = $listing.Stdout -split '\r?\n'
            $lines[0] | Should -BeExactly "$firstStamp (1 files)"
            $lines[1] | Should -BeExactly "$secondStamp (1 files, profile-only)"
            $refused = Invoke-TestOmd -Command @('restore', $firstStamp, '--apply') -Environment $restoreEnvironment
            $refused.ExitCode | Should -Be 1
            $refused.Stderr | Should -Match 'outside HOME'
            [IO.File]::Exists($redirectedProfile) | Should -BeFalse
            $applied = Invoke-TestOmd -Command @('restore', $secondStamp, '--apply') -Environment $restoreEnvironment
            $applied.ExitCode | Should -Be 0 -Because $applied.Stderr
            [IO.File]::ReadAllText($override) | Should -BeExactly '# selected override'
        }

        It 'rejects a planned file that is also a required directory in <Order> order' -Skip:(-not $IsWindows) -ForEach @(
            @{ Order = 'file-first'; Targets = @('A', 'a/child') }
            @{ Order = 'directory-first'; Targets = @('a/child', 'A') }
        ) {
            $backupFile = Join-Path $restoreFixture 'safe backup'
            [IO.File]::WriteAllText($backupFile, 'old')
            $files = @(foreach ($relative in $Targets) {
                @{ Source = $backupFile; Target = Join-Path $restoreHome $relative }
            })
            $parameters = @{ Files = $files; HomePath = $restoreHome; ProfilePath = $redirectedProfile
                BackupRoot = $restoreBackup; Inventory = @() }
            { $null = @(Get-OmdRestorePlan @parameters) } | Should -Throw '*is also a required directory*'
            [IO.Directory]::GetFileSystemEntries($restoreHome).Length | Should -Be 0
        }

        It 'completes uninstall when first-run backup enumeration is <Access>' -Skip:(-not $IsWindows) -ForEach @(
            @{ Access = 'allowed'; Denied = $false }
            @{ Access = 'denied'; Denied = $true }
        ) {
            $quotedSource = Join-Path $restoreFixture "source $([char]0x2019)$([char]0x201c) checkout"
            $null = Invoke-NativeCommand -Executable $git -Arguments @('clone', '--quiet', '--shared', $source, $quotedSource)
            $quotedHelpers = Join-Path $quotedSource 'bootstrap/windows'
            foreach ($name in @('omd.ps1', 'uninstall.ps1', 'backup.ps1', 'configured-user-path.ps1')) {
                [IO.File]::Copy((Join-Path $source "bootstrap/windows/$name"), (Join-Path $quotedHelpers $name), $true)
            }
            # The same-HOME path normally uses the real LocalAppData known folder.
            # Redirect that lookup in the disposable checkout.
            [IO.File]::AppendAllText((Join-Path $quotedHelpers 'completions.ps1'), @'

function Get-CompletionLocalData {
    param([string]$Destination)
    Join-Path $Destination 'AppData/Local'
}
'@)
            $quotedDispatcher = Join-Path $quotedHelpers 'omd.ps1'
            $quotedConfig = Join-Path $restoreFixture "config $([char]0x2019)$([char]0x201c) file.json"
            $stacks = @{}
            foreach ($stack in Get-KnownStack) { $stacks[$stack] = $false }
            [IO.File]::WriteAllText($quotedConfig, (ConvertTo-Json -Depth 4 -InputObject @{
                destDir = $restoreHome; sourceDir = $quotedSource
                persistentState = Join-Path $restoreFixture 'chezmoi-state.boltdb'
                data = @{ name = 'Fixture'; email = 'fixture@example.invalid'; desktopBaseline = $false; stacks = $stacks }
                scriptEnv = @{ OH_MY_DEVENV_WINDOWS_BACKUP_ROOT = $restoreBackup }
            }))
            $managed = @(Get-ManagedFile -Executable (Get-PathApplication -Name chezmoi).Source -Config $quotedConfig -Source $quotedSource -Destination $restoreHome)[0]
            $null = Write-TestSnapshotFile -Stamp $firstStamp -Target $managed -Content 'pre-baseline'
            $restoreEnvironment.OH_MY_DEVENV_WINDOWS_BACKUP_ROOT = $null
            $preview = Invoke-TestOmd -Command @('--config', $quotedConfig, 'restore') -Environment $restoreEnvironment `
                -DispatcherPath $quotedDispatcher
            $preview.ExitCode | Should -Be 0 -Because $preview.Stderr
            $previewArgs = @('pwsh', '-NoProfile', '-File', $quotedDispatcher, '--config', $quotedConfig, 'restore', $firstStamp, '--apply')
            (Get-TestRecoveryCommandArgument -Output $preview.Stdout) -join '|' | Should -BeExactly ($previewArgs -join '|')

            $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($managed))
            [IO.File]::WriteAllText($managed, 'managed file')
            $rollback = Join-Path $restoreFixture 'uninstall backup'
            $registry = "Software\oh-my-devenv-restore-tests-$([Guid]::NewGuid())"
            $wrapper = Join-Path $restoreFixture 'run-uninstall.ps1'
            [IO.File]::WriteAllText($wrapper, @'
param([string]$Script, [string]$Config, [string]$Rollback, [string]$Registry)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$options = @{
    Config = $Config; Destination = $HOME; BackupRoot = $Rollback; RegistryPath = $Registry
    StatePath = Join-Path $HOME 'user-path-fixture.json'
}
$PROFILE = [pscustomobject]@{ CurrentUserAllHosts = $env:OMD_TEST_PROFILE }
if ($env:OMD_PREVIEW_PROFILE) {
    if ($env:OMD_PREVIEW_PROFILE -eq 'explicit') { $options.ProfilePath = $env:OMD_TEST_PROFILE }
    & $Script @options
    exit $LASTEXITCODE
}
$options.ProfilePath = $env:OMD_TEST_PROFILE
& $Script @options -Apply -Confirm:$false
exit $LASTEXITCODE
'@)
            $argument = @('-NoProfile', '-File', $wrapper, (Join-Path $quotedHelpers 'uninstall.ps1'), $quotedConfig, $rollback, $registry)
            $custom = Join-Path $restoreFixture 'custom profile.ps1'
            foreach ($choice in 'default', 'custom', 'scriptEnv', 'explicit') {
                $previewEnv = $restoreEnvironment.Clone()
                $previewEnv.OMD_PREVIEW_PROFILE = $choice
                if ($choice -ne 'default') { $previewEnv.OH_MY_DEVENV_WINDOWS_PROFILE_PATH = $custom }
                $previewArgs = $argument.Clone()
                $expected = $redirectedProfile
                if ($choice -eq 'custom') { $expected = $custom }
                if ($choice -eq 'scriptEnv') {
                    $expected = Join-Path $restoreFixture 'configured profile.ps1'
                    $configured = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($quotedConfig)) -AsHashtable
                    $configured.scriptEnv.OH_MY_DEVENV_WINDOWS_PROFILE_PATH = $expected
                    $previewArgs[4] = Join-Path $restoreFixture 'preview.json'
                    [IO.File]::WriteAllText($previewArgs[4], (ConvertTo-Json -Depth 4 -InputObject $configured))
                }
                $preview = Invoke-NativeCommand -Executable $pwsh -Arguments $previewArgs -Environment $previewEnv
                $preview.Stdout.Contains("the managed line from '$expected'") | Should -BeTrue
            }
            $originalAcl = Get-Acl -LiteralPath $restoreBackup
            try {
                if ($Denied) {
                    $restrictedAcl = Get-Acl -LiteralPath $restoreBackup
                    $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User
                    $restrictedAcl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($sid, 'ListDirectory', 'Deny'))
                    Set-Acl -LiteralPath $restoreBackup -AclObject $restrictedAcl
                    (((Get-FileAttribute -Path $restoreBackup) -band [IO.FileAttributes]::Directory) -ne 0) | Should -BeTrue
                    { [IO.Directory]::GetDirectories($restoreBackup) } | Should -Throw
                }
                $result = Invoke-NativeCommand -Executable $pwsh -Arguments $argument -Environment $restoreEnvironment -AllowFailure
                $result.ExitCode | Should -Be 0 -Because $result.Stderr
                $result.Stdout | Should -Match 'Uninstall finished'
                (Test-Path -LiteralPath $managed) | Should -BeFalse
                $backedUp = @([IO.Directory]::GetDirectories($rollback))
                $backedUp.Count | Should -Be 1
                [IO.File]::ReadAllText((Get-BackupPath -Path $managed -RunDirectory $backedUp[0])) | Should -BeExactly 'managed file'
                if ($Denied) {
                    $result.Stderr | Should -Match 'Could not check first-run recovery availability'
                    $result.Stdout | Should -Not -Match 'pwsh -NoProfile -File'
                } else {
                    $hintArgs = @('pwsh', '-NoProfile', '-File', $quotedDispatcher, '--config', $quotedConfig, 'restore')
                    (Get-TestRecoveryCommandArgument -Output $result.Stdout) -join '|' | Should -BeExactly ($hintArgs -join '|')
                }
            } finally {
                if ($Denied) { Set-Acl -LiteralPath $restoreBackup -AclObject $originalAcl }
                [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($registry, $false)
            }
        }

        It 'rejects a snapshot containing <Label> before writing any target' -Skip:(-not $IsWindows) -ForEach @(
            @{ Label = 'a non-profile outside HOME'; Kind = 'outside'; Diagnostic = 'outside HOME' }
            @{ Label = 'the unselected current-host profile'; Kind = 'profile-sibling'; Diagnostic = 'outside HOME' }
            @{ Label = 'an overlay for Unix'; Kind = 'overlay'; Diagnostic = 'user-owned overlay' }
            @{ Label = 'a child below a Unix overlay'; Kind = 'overlay-parent'; Diagnostic = 'user-owned overlay' }
            @{ Label = 'a child below a matching overlay glob'; Kind = 'overlay-glob'; Diagnostic = 'user-owned overlay' }
            @{ Label = 'a snapshot junction'; Kind = 'snapshot'; Diagnostic = 'Unsafe snapshot entry' }
            @{ Label = 'a target ancestor junction'; Kind = 'ancestor'; Diagnostic = 'non-linked directory' }
            @{ Label = 'a backup-root junction'; Kind = 'root'; Diagnostic = 'non-linked directory' }
            @{ Label = 'an unexpected snapshot layout'; Kind = 'layout'; Diagnostic = 'Unexpected snapshot entry' }
        ) {
            $valid = Join-Path $restoreHome 'valid/missing'
            $null = Write-TestSnapshotFile -Stamp $firstStamp -Target $valid -Content 'valid'
            $outside = Join-Path $restoreFixture 'outside'
            $null = [IO.Directory]::CreateDirectory($outside)
            $snapshot = Join-Path $restoreBackup $firstStamp
            $sibling = Join-Path ([IO.Path]::GetDirectoryName($redirectedProfile)) 'Microsoft.PowerShell_profile.ps1'
            $protected = switch ($Kind) {
                { $_ -cin @('overlay', 'overlay-parent') } { Join-Path $restoreHome '.foreign' }
                'overlay-glob' { Join-Path $restoreHome '.omd-fixture/ssh/protected.conf' }
            }
            $exercise = {
                switch ($Kind) {
                    outside {
                        $null = Write-TestSnapshotFile -Stamp $firstStamp -Target (Join-Path $outside 'profile.ps1') -Content 'unsafe'
                    }
                    'profile-sibling' {
                        $null = Write-TestSnapshotFile -Stamp $firstStamp -Target $sibling -Content 'unsafe'
                    }
                    { $_.StartsWith('overlay', [StringComparison]::Ordinal) } {
                        $target = if ($Kind -ceq 'overlay') { $protected } else { Join-Path $protected 'child' }
                        $null = Write-TestSnapshotFile -Stamp $firstStamp -Target $target -Content 'unsafe'
                        $preview = Invoke-TestOmd -Command @('restore', $firstStamp) -Environment $restoreEnvironment
                        $preview.ExitCode | Should -Be 1
                        $preview.Stderr | Should -Match $Diagnostic
                    }
                    snapshot {
                        $null = New-Item -ItemType Junction -Path (Join-Path $snapshot 'junction') -Target $outside
                    }
                    ancestor {
                        $link = Join-Path $restoreHome 'link'
                        $null = New-Item -ItemType Junction -Path $link -Target $outside
                        $null = Write-TestSnapshotFile -Stamp $firstStamp -Target (Join-Path $link 'missing') -Content 'unsafe'
                    }
                    root {
                        $saved = Join-Path $restoreFixture 'saved backup'
                        [IO.Directory]::Move($restoreBackup, $saved)
                        $null = New-Item -ItemType Junction -Path $restoreBackup -Target $saved
                    }
                    layout {
                        [IO.File]::WriteAllText((Join-Path $snapshot 'unexpected'), 'unsafe')
                    }
                }
                $result = Invoke-TestOmd -Command @('restore', $firstStamp, '--apply') -Environment $restoreEnvironment
                $result.ExitCode | Should -Be 1
                $result.Stderr | Should -Match $Diagnostic
                [IO.Directory]::Exists([IO.Path]::GetDirectoryName($valid)) | Should -BeFalse
                [IO.Directory]::GetFileSystemEntries($outside).Length | Should -Be 0
                [IO.Directory]::Exists([IO.Path]::GetDirectoryName($sibling)) | Should -BeFalse
                if ($protected) { (Test-Path -LiteralPath $protected) | Should -BeFalse }
            }
            if ($protected) { Invoke-TestOverlayFixture -Exercise $exercise }
            else { & $exercise }
        }
    }

}
