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
        $pwsh = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
        $git = (Get-PathApplication -Name git).Source
        $homeDirectory = [IO.Directory]::CreateDirectory((Join-Path $TestDrive 'home [omd]')).FullName
        $checkout = Join-Path $TestDrive 'source checkout'
        $null = Invoke-NativeCommand -Executable $git -Arguments @('clone', '--quiet', '--shared', $source, $checkout)
        $null = Invoke-NativeCommand -Executable $git -Arguments @('-C', $checkout, 'checkout', '--quiet', '-B', 'omd-fixture', 'HEAD')
        $null = Invoke-NativeCommand -Executable $git -Arguments @('-C', $checkout, 'update-ref', 'refs/remotes/origin/omd-fixture', 'HEAD')
        $null = Invoke-NativeCommand -Executable $git -Arguments @('-C', $checkout, 'branch', '--set-upstream-to=origin/omd-fixture')
        $dispatcher = Join-Path $checkout 'bootstrap/windows/omd.ps1'
        [IO.File]::Copy((Join-Path $source 'bootstrap/windows/omd.ps1'), $dispatcher, $true)
        $launcherPath = Join-Path $source 'dot_local/bin/omd.ps1'
        $environmentHelper = Join-Path $homeDirectory '.config/oh-my-devenv/powershell/environment.ps1'
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($environmentHelper))
        [IO.File]::Copy((Join-Path $source 'dot_config/oh-my-devenv/powershell/environment.ps1'), $environmentHelper)
        $config = Join-Path $TestDrive 'chezmoi [omd] config.json'
        $backup = Join-Path $TestDrive 'first-run backups'
        $configData = @{
            sourceDir = $checkout
            destDir = $homeDirectory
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
            OH_MY_DEVENV_WINDOWS_BACKUP_ROOT = $null
            NO_COLOR = '1'
        }

        function Invoke-TestOmd {
            param([string[]]$Command = @(), [switch]$Launcher, [hashtable]$Environment = $testEnvironment)

            $invocationEnvironment = $Environment.Clone()
            $invocationEnvironment.OMD_TEST_ENTRY = if ($Launcher) { $launcherPath } else { $dispatcher }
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
            $rows = @(
                "fixture`tomd-test-exact.example`t`$HOME/.omd-fixture/fixture.env`texact`twindows"
                "ssh_config`tomd-test-ssh.example`t`$HOME/.omd-fixture/ssh/*.conf`tglob`tboth"
                "git_hooks`tomd-test-hook.example`t`$HOME/.omd-fixture/hooks/*`tglob`tboth"
                "foreign`tomd-test-foreign.example`t`$HOME/.foreign`texact`tunix"
                "link_parent`tomd-test-parent.example`t`$HOME/.omd-links/parent/overlay`texact`twindows"
                "link_leaf`tomd-test-leaf.example`t`$HOME/.omd-dangling`texact`twindows"
                "powershell_secrets`tomd-test-secrets.example`t`$HOME/.omd-secrets/local.ps1`texact`twindows"
            )
            $examples = [Collections.Generic.List[string]]::new()
            try {
                [IO.File]::Copy((Join-Path $source 'bootstrap/windows/local-overlays.ps1'), $overlayHelper, $true)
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
                & $Exercise
            } finally {
                [IO.File]::WriteAllBytes($manifest, $original)
                [IO.File]::WriteAllBytes($overlayHelper, $originalHelper)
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
            $result.Stdout | Should -Not -Match 'restore|--format'
        }
        $topic = Invoke-TestOmd -Command @('help', 'update')
        $topic.Stdout.Trim() | Should -BeExactly 'omd update'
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

    It 'preserves a joined config path when called through cmd.exe' -Skip:(-not $IsWindows) {
        $bin = [IO.Directory]::CreateDirectory((Join-Path $TestDrive 'launcher [omd] bin')).FullName
        [IO.File]::Copy($launcherPath, (Join-Path $bin 'omd.ps1'))
        [IO.File]::Copy((Join-Path $source 'dot_local/bin/omd.cmd'), (Join-Path $bin 'omd.cmd'))
        $environment = $testEnvironment.Clone()
        $environment.PATH = "$bin;$PSHOME;$env:PATH"
        $result = Invoke-NativeCommand -Executable $env:ComSpec -Arguments @('/d', '/c', 'omd', "--config=$config", 'where') `
            -Environment $environment -AllowFailure
        $result.ExitCode | Should -Be 0 -Because $result.Stderr
        $result.Stderr | Should -BeNullOrEmpty
        $result.Stdout.Replace('\', '/') | Should -Match ('(?m)^config: ' + [regex]::Escape($config.Replace('\', '/')) + '\r?$')
        $result.Stdout | Should -Match ('(?m)^backup_root: ' + [regex]::Escape($backup) + '\r?$')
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
$args
exit 0
'@)
        try {
            $forwarded = Invoke-TestOmd -Launcher -Environment $environment -Command @('--config', $config, 'fixture-command', 'two words')
            $forwarded.ExitCode | Should -Be 0 -Because $forwarded.Stderr
            $forwarded.Stdout.TrimEnd("`r", "`n") -replace '\r\n', "`n" | Should -BeExactly "--config`n$config`nfixture-command`ntwo words"
            $operand = '--literal=C:\fixture [omd]\two words'
            $forwarded = Invoke-TestOmd -Launcher -Environment $environment -Command @("--config=$config", 'fixture-command', $operand)
            $forwarded.ExitCode | Should -Be 0 -Because $forwarded.Stderr
            $forwarded.Stdout.TrimEnd("`r", "`n") -replace '\r\n', "`n" | Should -BeExactly "--config=$config`nfixture-command`n$operand"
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
        @{ Label = 'unknown'; Command = @('restore') }
        @{ Label = 'wrong case'; Command = @('Check') }
        @{ Label = 'non-ordinal lookalike'; Command = @("ch$([char]0xAD)eck") }
        @{ Label = 'flag abbreviation'; Command = @('--confi', 'file', 'where') }
        @{ Label = 'config without value'; Command = @('--config') }
        @{ Label = 'extra help token'; Command = @('--help', 'check') }
        @{ Label = 'unknown help topic'; Command = @('help', 'restore') }
        @{ Label = 'check formatting'; Command = @('check', '--format', 'json') }
        @{ Label = 'overlay case'; Command = @('overlay', 'Init', 'mise') }
        @{ Label = 'no backup alone'; Command = @('uninstall', '--no-backup') }
        @{ Label = 'no Windows rollback'; Command = @('uninstall', '--confirm', '--no-backup') }
        @{ Label = 'duplicate confirmation'; Command = @('uninstall', '--confirm', '--confirm') }
    ) {
        $result = Invoke-TestOmd -Command $Command
        $result.ExitCode | Should -Be 2 -Because $result.Stderr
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
            $arguments | Should -BeExactly "--config=$config --source=$checkout update --init"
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
param([string]$Config, [string]$Destination, [switch]$Apply)
Set-StrictMode -Version Latest
if ($Apply -and -not $PSCmdlet.ShouldProcess($Destination, 'fixture')) { exit 99 }
[pscustomobject]@{ Config = $Config; Destination = $Destination; Apply = [bool]$Apply; Confirm = [bool]$PSBoundParameters['Confirm'] } |
    ConvertTo-Json -Compress
if ($Apply -or $MyInvocation.MyCommand.Name -eq 'check.ps1') { exit 19 }
exit 0
'@)
            try {
                $result = Invoke-TestOmd -Command @('--config', $config, $delegated)
                $result.ExitCode | Should -Be $(if ($delegated -eq 'check') { 19 } else { 0 }) -Because ($result.Stderr + $result.Stdout)
                $fields = ConvertFrom-Json -InputObject $result.Stdout -AsHashtable
                $fields.Config | Should -BeExactly $config
                $fields.Destination | Should -BeExactly $homeDirectory
                $fields.Apply | Should -BeFalse
                if ($delegated -eq 'uninstall') {
                    $result = Invoke-TestOmd -Command @('--config', $config, 'uninstall', '--confirm')
                    $result.ExitCode | Should -Be 19 -Because $result.Stderr
                    $fields = ConvertFrom-Json -InputObject $result.Stdout -AsHashtable
                    $fields.Apply | Should -BeTrue
                    $fields.Confirm | Should -BeFalse
                }
            } finally { [IO.File]::WriteAllBytes($target, $original) }
        }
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

    It 'lists and initializes exact and named overlays without overwriting' {
        Invoke-TestOverlayFixture {
            $list = Invoke-TestOmd -Command @('overlay', 'list')
            $list.ExitCode | Should -Be 0 -Because $list.Stderr
            (($list.Stdout.TrimEnd() -split '\r?\n') | ForEach-Object { ($_ -split "`t")[0] }) -join ',' |
                Should -BeExactly 'id,fixture,ssh_config,git_hooks,foreign,link_parent,link_leaf,powershell_secrets'
            $list.Stdout | Should -Match 'unavailable \(unix\)'
            (Test-Path -LiteralPath (Join-Path $homeDirectory '.omd-fixture')) | Should -BeFalse
            $unknown = Invoke-TestOmd -Command @('overlay', 'init', 'unknown')
            $unknown.ExitCode | Should -Be 2
            $unknown.Stderr | Should -Match 'Windows IDs: fixture, ssh_config, git_hooks'
            foreach ($invalid in @(
                @{ Items = @('foreign') }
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
            foreach ($stem in @('first', 'second.conf')) {
                $ssh = Invoke-TestOmd -Command @('overlay', 'init', 'ssh_config', '--name', $stem)
                $ssh.ExitCode | Should -Be 0 -Because $ssh.Stderr
            }
            (Test-Path -LiteralPath (Join-Path $homeDirectory '.omd-fixture/ssh/first.conf') -PathType Leaf) | Should -BeTrue
            (Test-Path -LiteralPath (Join-Path $homeDirectory '.omd-fixture/ssh/second.conf') -PathType Leaf) | Should -BeTrue
            $hook = Invoke-TestOmd -Command @('overlay', 'init', 'git_hooks', '--name', 'pre-push')
            $hook.ExitCode | Should -Be 0 -Because $hook.Stderr
            $hook.Stdout | Should -Match '\[next\].*register'
            (Test-Path -LiteralPath (Join-Path $homeDirectory '.omd-fixture/hooks/pre-push') -PathType Leaf) | Should -BeTrue
            (Invoke-TestOmd -Command @('overlay', 'list')).Stdout | Should -Match '2 active'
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

    It 'creates Windows secrets with a protected ACL at creation' -Skip:(-not $IsWindows) {
        Invoke-TestOverlayFixture {
            $result = Invoke-TestOmd -Command @('overlay', 'init', 'powershell_secrets')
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
            (Invoke-TestOmd -Command @('overlay', 'list')).Stdout | Should -Match '(?m)^powershell_secrets.*present'
        }
    }
}
