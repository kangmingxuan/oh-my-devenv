[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '',
    Justification = 'Pester shares BeforeEach variables with the individual tests.')]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

BeforeAll {
    $helpers = Join-Path $PSScriptRoot '..'
    . (Join-Path $helpers 'common.ps1')
    . (Join-Path $helpers 'backup.ps1')
    . (Join-Path $helpers 'profile.ps1')
    . (Join-Path $helpers 'local-overlays.ps1')
    . (Join-Path $PSScriptRoot 'fixtures/go-profile-path.ps1')
}

Describe 'Verified profile replacement' {
    It 'preserves an edit made after the profile was read' {
        $path = Join-Path $TestDrive 'edited.ps1'
        $backup = Join-Path $TestDrive 'edited-backup.ps1'
        [IO.File]::WriteAllText($path, 'concurrent edit')
        $original = [Text.Encoding]::UTF8.GetBytes('original')
        $replacement = [Text.Encoding]::UTF8.GetBytes('replacement')
        { Write-ProfileReplacement -Path $path -Original $original -Bytes $replacement -BackupPath $backup } |
            Should -Throw '*original profile changed*'
        [IO.File]::ReadAllText($path) | Should -BeExactly 'concurrent edit'
        @(Get-ChildItem -LiteralPath $TestDrive -Filter '.oh-my-devenv-*.tmp' -Force).Count | Should -Be 0
    }

    It 'leaves the profile intact when staging cannot create the sibling file' {
        $path = Join-Path $TestDrive 'locked.ps1'
        $backup = Join-Path $TestDrive 'locked-backup.ps1'
        [IO.File]::WriteAllText($path, 'original')
        $original = [IO.File]::ReadAllBytes($path)
        $replacement = [Text.Encoding]::UTF8.GetBytes('replacement')
        $guid = New-Guid
        Mock New-Guid { $guid }
        $stagingPath = Join-Path $TestDrive ".oh-my-devenv-$guid.tmp"
        [IO.File]::WriteAllText($stagingPath, 'occupied')
        { Write-ProfileReplacement -Path $path -Original $original -Bytes $replacement -BackupPath $backup } |
            Should -Throw
        [IO.File]::ReadAllText($path) | Should -BeExactly 'original'
        [IO.File]::ReadAllText($stagingPath) | Should -BeExactly 'occupied'
    }

    It 'retains the staged profile and reports recovery paths if replacement fails' -Skip:(-not $IsWindows) {
        $path = Join-Path $TestDrive 'replace-failure.ps1'
        $backup = Join-Path $TestDrive 'replace-failure-backup.ps1'
        $original = [Text.Encoding]::UTF8.GetBytes('original')
        $replacement = [Text.Encoding]::UTF8.GetBytes('replacement')
        [IO.File]::WriteAllBytes($path, $original)
        [IO.File]::WriteAllBytes($backup, $original)
        $guid = New-Guid
        Mock New-Guid { $guid }
        $staged = Join-Path $TestDrive ".oh-my-devenv-$guid.tmp"

        # Let the verification read the profile but deny the delete access File.Replace needs.
        $reader = [IO.File]::Open($path, 'Open', 'Read', 'Read')
        try {
            { Write-ProfileReplacement -Path $path -Original $original -Bytes $replacement -BackupPath $backup } |
                Should -Throw "*profile '$path'. Staged profile: '$staged'. Pre-uninstall backup: '$backup'.*"
        } finally {
            $reader.Dispose()
        }
        [IO.File]::ReadAllText($staged) | Should -BeExactly 'replacement'
        [IO.File]::ReadAllText($backup) | Should -BeExactly 'original'
    }
}

Describe 'Get-PoshProbeFailureMessage' {
    BeforeEach {
        $expected = Join-Path $TestDrive 'managed.omp.json'
        $selectedSource = Join-Path $TestDrive 'selected Oh My Posh.EXE'
        [IO.File]::WriteAllBytes($selectedSource, [byte[]]::new(0))
    }

    It 'reports a wrong theme without querying the version' {
        Mock Invoke-NativeCommand { throw 'Unexpected native command.' }
        $actual = Join-Path $TestDrive 'alternate.omp.json'
        $message = Get-PoshProbeFailureMessage -ExpectedPoshConfig $expected -ActualPoshConfig $actual -ResolvedPoshSource $selectedSource
        $message | Should -BeExactly ("Oh My Posh did not load the managed theme.`n" +
            "Expected '$expected', got '$actual'. Check the managed theme and profile, then run chezmoi apply.")
        Should -Invoke Invoke-NativeCommand -Times 0 -Exactly
    }

    It 'omits executable details when init did not capture a source' {
        Mock Invoke-NativeCommand { throw 'Unexpected native command.' }
        $message = Get-PoshProbeFailureMessage -ExpectedPoshConfig $expected
        $message | Should -Match ([regex]::Escape("Expected '$expected'."))
        $message | Should -Not -Match 'Init executable'
        ($message -split '\n') | Should -Contain "Init did not run. If no startup warning appears and 'Get-Command oh-my-posh' finds nothing, oh-my-posh is not on the Machine or User PATH: install it or rerun 'chezmoi apply'."
        $message | Should -Match 'CURSOR_AGENT'
        Should -Invoke Invoke-NativeCommand -Times 0 -Exactly
    }

    It 'reports observed version <ExpectedVersion> and gives recovery guidance' -ForEach @(
        @{ ExpectedVersion = '29.22.0' }
        @{ ExpectedVersion = '33.4.4' }
    ) {
        Mock Invoke-NativeCommand { @{ Stdout = " $ExpectedVersion`r`n"; Stderr = 'private version stderr'; ExitCode = 0 } }
        $message = Get-PoshProbeFailureMessage -ExpectedPoshConfig $expected -ResolvedPoshSource $selectedSource
        $message | Should -Match ([regex]::Escape("Init executable '$selectedSource' (version $ExpectedVersion)."))
        $message | Should -Match 'v29\.22\.1'
        $message | Should -Match 'Get-Command oh-my-posh -All -CommandType Application'
        $message | Should -Match ([regex]::Escape('"winget upgrade --id ''<package-id>'' --exact"'))
        $message | Should -Match 'omd check'
        $message | Should -Not -Match 'outdated|private version stderr'
        Should -Invoke Invoke-NativeCommand -Times 1 -Exactly -ParameterFilter {
            $Executable -ceq $selectedSource -and ($Arguments -join ' ') -ceq '--version' -and
                $CloseStandardInput -and $AllowFailure -and $TimeoutSeconds -eq 3
        }
    }

    It 'reports version unavailable for <Case>' -ForEach @(
        @{ Case = 'a launch exception'; Failure = [ComponentModel.Win32Exception]::new('private launch error'); ExitCode = 0; Output = '' }
        @{ Case = 'a timeout'; Failure = 'private timeout error'; ExitCode = 0; Output = '' }
        @{ Case = 'a failed exit'; Failure = $null; ExitCode = 1; Output = '33.4.4' }
        @{ Case = 'multiline output'; Failure = $null; ExitCode = 0; Output = "33.4.4`nprivate output" }
        @{ Case = 'empty output'; Failure = $null; ExitCode = 0; Output = "`r`n" }
        @{ Case = 'garbage output'; Failure = $null; ExitCode = 0; Output = 'private output' }
        @{ Case = 'a control character'; Failure = $null; ExitCode = 0; Output = "33.4.`t4" }
        @{ Case = 'oversized output'; Failure = $null; ExitCode = 0; Output = ('33.4.4-' + 'x' * 58) }
    ) {
        Mock Invoke-NativeCommand {
            if ($Failure) { throw $Failure }
            @{ Stdout = $Output; Stderr = 'private version stderr'; ExitCode = $ExitCode }
        }
        $message = Get-PoshProbeFailureMessage -ExpectedPoshConfig $expected -ResolvedPoshSource $selectedSource
        $message | Should -Match ([regex]::Escape("Init executable '$selectedSource' (version unavailable)."))
        $message | Should -Not -Match 'outdated|private (?:launch|timeout|output|version)'
        Should -Invoke Invoke-NativeCommand -Times 1 -Exactly
    }

    It 'reports version unavailable without running <Kind> sources' -ForEach @(
        @{ Kind = 'script'; FileName = 'fixture.ps1'; Rooted = $true; Exists = $true }
        @{ Kind = 'relative'; FileName = 'fixture.exe'; Rooted = $false; Exists = $false }
        @{ Kind = 'missing'; FileName = 'missing.exe'; Rooted = $true; Exists = $false }
    ) {
        Mock Invoke-NativeCommand { throw 'Unexpected native command.' }
        $source = if ($Rooted) { Join-Path $TestDrive $FileName } else { $FileName }
        if ($Exists) { [IO.File]::WriteAllText($source, '') }
        $message = Get-PoshProbeFailureMessage -ExpectedPoshConfig $expected -ResolvedPoshSource $source
        $message | Should -Match ([regex]::Escape("Init executable '$source' (version unavailable)."))
        Should -Invoke Invoke-NativeCommand -Times 0 -Exactly
    }
}

Describe 'Fresh profile probe' {
    Context 'Oh My Posh startup failures' -Skip:(-not $IsWindows) {
        BeforeAll {
            $source = Join-Path $PSScriptRoot '../../../dot_config/oh-my-devenv/powershell'
            $destination = Join-Path $TestDrive 'broken prompt'
            $directory = [IO.Directory]::CreateDirectory((Join-Path $destination '.config/oh-my-devenv/powershell')).FullName
            foreach ($file in @('profile.ps1', 'environment.ps1', 'init-cache.ps1', 'completions.ps1', 'overlay-audit.ps1', (Get-ManagedPoshThemeName))) {
                [IO.File]::Copy((Join-Path $source $file), (Join-Path $directory $file))
            }
            $body = Join-Path $directory 'profile.ps1'
            $managedTheme = Join-Path $directory (Get-ManagedPoshThemeName)
            $localData = Join-Path $destination 'local data'
            $broken = Join-Path $directory 'oh-my-posh.exe'
            $scriptSource = Join-Path $directory 'oh-my-posh.ps1'
            [IO.File]::WriteAllBytes($broken, [byte[]]::new(0))
            [IO.File]::WriteAllText((Join-Path $directory 'stack-go.txt'), 'false')
            [IO.File]::AppendAllText((Join-Path $directory 'environment.ps1'), @'

function Get-PathApplication {
    param([string]$Name, [switch]$Optional)
    switch ($Name) {
        'oh-my-posh' {
            $tool = if ($env:PROFILE_FIXTURE_POSH_FAILURE -eq 'launch') { 'oh-my-posh.exe' } else { 'oh-my-posh.ps1' }
            @{ Source = Join-Path $PSScriptRoot $tool }
        }
        'zoxide' { if ($env:PROFILE_FIXTURE_NO_PROMPT -ne '1') { @{ Source = Join-Path $PSScriptRoot 'zoxide.ps1' } } }
    }
}
'@)
            [IO.File]::WriteAllText($scriptSource, @'
$global:LASTEXITCODE = 0
$global:fixturePoshCalls = 1 + [int](Get-Variable -Name fixturePoshCalls -Scope Global -ValueOnly -ErrorAction Ignore)
if ($env:PROFILE_FIXTURE_POSH_FAILURE -eq 'empty') { return }
if ($env:PROFILE_FIXTURE_POSH_FAILURE -eq 'early') { 'Write-Error "fixture activation failed"' }
if ($env:PROFILE_FIXTURE_POSH_FAILURE -ne 'missing-session') { '$env:POSH_SESSION_ID = "fixture"' }
if ($env:PROFILE_FIXTURE_POSH_FAILURE -ne 'missing-config') {
    $theme = [Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent($args[-1])
    "`$env:POSH_CONFIG = '$theme'"
}
if ($env:PROFILE_FIXTURE_POSH_FAILURE -eq 'deleted') {
    'Remove-Item -LiteralPath Function:\prompt'
} else {
    'function prompt { "partial prompt" }'
    if ($env:PROFILE_FIXTURE_POSH_FAILURE -in 'early', 'late') { 'throw "late fixture failure"' }
}
'@)
            [IO.File]::WriteAllText((Join-Path $directory 'profile.local.ps1'), '$env:PATH = "fixture-overlay-bin"')
            [IO.File]::WriteAllText((Join-Path $directory 'zoxide.ps1'), @'
$global:LASTEXITCODE = 0
'$fixtureZoxidePrompt = $Function:prompt'
'function prompt { "zoxide[$(& $fixtureZoxidePrompt)]" }'
'@)
        }

        It 'preserves prompt and session state and finishes the profile after <Failure> failure with prior prompt=<HadPrompt>' -ForEach @(
            @{ Failure = 'launch'; HadPrompt = $true; InheritedTheme = 'other' }
            @{ Failure = 'empty'; HadPrompt = $true; InheritedTheme = 'other' }
            @{ Failure = 'early'; HadPrompt = $true; InheritedTheme = 'other' }
            @{ Failure = 'late'; HadPrompt = $true; InheritedTheme = 'other' }
            @{ Failure = 'late'; HadPrompt = $false; InheritedTheme = 'absent' }
            @{ Failure = 'deleted'; HadPrompt = $true; InheritedTheme = 'other' }
            @{ Failure = 'missing-config'; HadPrompt = $true; InheritedTheme = 'other' }
            @{ Failure = 'missing-config'; HadPrompt = $true; InheritedTheme = 'managed' }
            @{ Failure = 'missing-config'; HadPrompt = $false; InheritedTheme = 'absent' }
            @{ Failure = 'missing-session'; HadPrompt = $true; InheritedTheme = 'managed' }
        ) {
            $previousTheme = switch ($InheritedTheme) {
                'other' { 'previous-theme' }
                'managed' { $managedTheme }
            }
            $command = {
                Set-StrictMode -Version Latest
                $ErrorActionPreference = 'Continue'
                Set-Variable -Name fixturePoshCalls -Scope Global -Value 0
                Set-Variable -Name ohMyDevenvProbePoshSource -Scope Global -Value 'stale-source.exe'
                if ($env:PROFILE_FIXTURE_NO_PROMPT -eq '1') { Remove-Item -LiteralPath 'Function:\prompt' }
                else { function prompt { 'prior' } }
                . $env:FIXTURE_PROFILE
                $hasPrompt = Test-Path -LiteralPath 'Function:\prompt'
                @{
                    Config = $env:OH_MY_DEVENV_POSH_CONFIG
                    Loaded = $env:OH_MY_DEVENV_PROFILE_LOADED
                    Completions = $env:OH_MY_DEVENV_COMPLETIONS_LOADED
                    Path = $env:PATH
                    HasPrompt = $hasPrompt
                    Prompt = if ($hasPrompt) { prompt }
                    Session = $env:POSH_SESSION_ID
                    Theme = $env:POSH_CONFIG
                    PoshCalls = Get-Variable -Name fixturePoshCalls -Scope Global -ValueOnly
                    Source = Get-Variable -Name ohMyDevenvProbePoshSource -Scope Global -ValueOnly -ErrorAction Ignore
                    ErrorAction = $ErrorActionPreference.ToString()
                } | ConvertTo-Json -Compress
            }
            $result = Invoke-NativeCommand -Executable (Join-Path $PSHOME 'pwsh.exe') -Arguments @('-NoProfile', '-Command', $command.ToString()) -Environment @{
                FIXTURE_PROFILE = $body
                PROFILE_FIXTURE_POSH_FAILURE = $Failure
                PROFILE_FIXTURE_NO_PROMPT = if (-not $HadPrompt) { '1' }
                POSH_SESSION_ID = if ($HadPrompt) { 'previous-session' }
                POSH_CONFIG = $previousTheme
                OH_MY_DEVENV_PROBE_PROMPT = '1'
                OH_MY_DEVENV_PROBE_COMPLETION_LOCAL_DATA = $localData
                OH_MY_DEVENV_POSH_CONFIG = 'inherited-theme'
                OH_MY_DEVENV_PROFILE_LOADED = $null
                OH_MY_DEVENV_COMPLETIONS_LOADED = $null
            }
            $result.Stderr | Should -BeNullOrEmpty
            $reason = switch ($Failure) {
                'launch' { "Could not start '$broken': " }
                'empty' { 'Oh My Posh returned an empty init script.' }
                'early' { 'fixture activation failed' }
                'late' { 'late fixture failure' }
                'deleted' { 'Oh My Posh did not set the session, theme, or prompt.' }
                'missing-session' { 'Oh My Posh did not set the session, theme, or prompt.' }
                'missing-config' { 'Oh My Posh init did not set POSH_CONFIG. Run omd check.' }
            }
            $result.Stdout | Should -Match ([regex]::Escape("WARNING: Skipped Oh My Posh initialization. $reason"))
            $result.Stdout | Should -Not -Match 'StandardOutputEncoding'
            $state = ConvertFrom-Json -InputObject ($result.Stdout.TrimEnd() -split '\r?\n')[-1]
            $state.Config | Should -Be $null
            $state.Loaded | Should -BeExactly '1'
            $state.Completions | Should -BeExactly '1'
            $state.Path | Should -BeExactly ((@(Get-ManagedProfilePathEntry) + 'fixture-overlay-bin') -join ';')
            $state.HasPrompt | Should -Be $HadPrompt
            if ($Failure -eq 'launch') {
                $state.Source | Should -Be $null
                $state.PoshCalls | Should -Be 0
            } else {
                $state.Source | Should -BeExactly $scriptSource
                $state.PoshCalls | Should -Be 1
            }
            if ($HadPrompt) {
                $state.Prompt | Should -BeExactly 'zoxide[prior]'
                $state.Session | Should -BeExactly 'previous-session'
                $state.Theme | Should -BeExactly $previousTheme
            } else {
                $state.Session | Should -Be $null
                $state.Theme | Should -Be $null
            }
            $state.ErrorAction | Should -BeExactly 'Continue'
        }

        It 'reports the probe exit code, missing theme, and <Mode> warning to the checker' -ForEach @(
            @{ Mode = 'launch' }
            @{ Mode = 'deleted' }
            @{ Mode = 'missing-config' }
        ) {
            $previousMode = $env:PROFILE_FIXTURE_POSH_FAILURE
            $failure = try {
                $env:PROFILE_FIXTURE_POSH_FAILURE = $Mode
                Confirm-ManagedProfile -ProfilePath $body -Destination $destination -CompletionLocalData $localData
            } catch {
                $_
            } finally { $env:PROFILE_FIXTURE_POSH_FAILURE = $previousMode }
            $failure.Exception.InnerException.Data['NativeExitCode'] | Should -Be 1
            $failure.Exception.Message | Should -Match 'Oh My Posh did not load the managed theme'
            $reason = switch ($Mode) {
                'launch' { [regex]::Escape("Could not start '$broken': ") + '\S' }
                'deleted' { [regex]::Escape('Oh My Posh did not set the session, theme, or prompt.') }
                'missing-config' { [regex]::Escape('Oh My Posh init did not set POSH_CONFIG. Run omd check.') }
            }
            $failure.Exception.Message | Should -Match ([regex]::Escape('WARNING: Skipped Oh My Posh initialization. ') + $reason)
            $normalizedMessage = ($failure.Exception.Message -replace '\x1b\[[0-9;]*[A-Za-z]', '') -replace '\s*\r?\n\s*\|\s*', ' '
            $normalizedMessage | Should -Match 'v29\.22\.1'
            $normalizedMessage | Should -Match 'Get-Command oh-my-posh -All -CommandType Application'
            $normalizedMessage | Should -Match ([regex]::Escape('"winget upgrade --id ''<package-id>'' --exact"'))
            if ($Mode -eq 'launch') {
                $normalizedMessage | Should -Not -Match 'Init executable'
            } else {
                $normalizedMessage | Should -Match ([regex]::Escape("Init executable '$scriptSource' (version unavailable)."))
            }
            $failure.Exception.Message | Should -Not -Match 'StandardOutputEncoding'
        }

        It 'runs init once and avoids a probe variable in interactive <Mode> startup' -ForEach @(
            @{ Mode = 'success'; ExpectedWarning = $null }
            @{ Mode = 'missing-config'; ExpectedWarning = 'Oh My Posh init did not set POSH_CONFIG. Run omd check.' }
        ) {
            # Simulate an interactive console in the redirected child. Keep cache and overlay access in the fixture.
            $profileText = [IO.File]::ReadAllText($body)
            $consoleCheck = '(-not [Console]::IsInputRedirected -and -not [Console]::IsOutputRedirected)'
            $localDataLookup = "[Environment]::GetFolderPath('LocalApplicationData')"
            $profileText.Contains($consoleCheck) | Should -BeTrue
            $profileText.Contains($localDataLookup) | Should -BeTrue
            $interactiveBody = Join-Path $directory 'interactive-profile.ps1'
            [IO.File]::WriteAllText($interactiveBody, $profileText.Replace($consoleCheck, '$true').
                Replace($localDataLookup, '$env:OH_MY_DEVENV_PROBE_COMPLETION_LOCAL_DATA'))
            $command = {
                Set-StrictMode -Version Latest
                $ErrorActionPreference = 'Stop'
                Set-Variable -Name fixturePoshCalls -Scope Global -Value 0
                . $env:FIXTURE_PROFILE
                @{
                    ProbeSourceExists = [bool](Get-Variable -Name ohMyDevenvProbePoshSource -Scope Global -ErrorAction Ignore)
                    PoshCalls = Get-Variable -Name fixturePoshCalls -Scope Global -ValueOnly
                    Config = $env:OH_MY_DEVENV_POSH_CONFIG
                } | ConvertTo-Json -Compress
            }
            $result = Invoke-NativeCommand -Executable (Join-Path $PSHOME 'pwsh.exe') -Arguments @('-NoProfile', '-Command', $command.ToString()) -Environment @{
                FIXTURE_PROFILE = $interactiveBody
                PROFILE_FIXTURE_POSH_FAILURE = $Mode
                PROFILE_FIXTURE_NO_PROMPT = $null
                OH_MY_DEVENV_PROBE_PROMPT = $null
                OH_MY_DEVENV_PROBE_COMPLETION_LOCAL_DATA = $localData
                POSH_SESSION_ID = $null
                POSH_CONFIG = $null
            }
            $result.Stderr | Should -BeNullOrEmpty
            $state = ConvertFrom-Json -InputObject ($result.Stdout.TrimEnd() -split '\r?\n')[-1]
            $state.ProbeSourceExists | Should -BeFalse
            $state.PoshCalls | Should -Be 1
            if ($ExpectedWarning) {
                $result.Stdout | Should -Match ([regex]::Escape("WARNING: Skipped Oh My Posh initialization. $ExpectedWarning"))
                $state.Config | Should -BeNullOrEmpty
            } else {
                $result.Stdout | Should -Not -Match 'Skipped Oh My Posh initialization'
                $state.Config | Should -BeExactly $managedTheme
            }
        }
    }

    It 'checks secrets startup with test load <Load>, probe <Probe>, and broad write grant <Unsafe>' -ForEach @(
        @{ Load = '1'; Probe = $null; Unsafe = $false; Expected = 'loaded' }
        @{ Load = '1'; Probe = '1'; Unsafe = $false; Expected = 'skipped' }
        @{ Load = $null; Probe = $null; Unsafe = $false; Expected = 'skipped' }
        if ($IsWindows) { @{ Load = '1'; Probe = $null; Unsafe = $true; Expected = 'skipped' } }
    ) {
        $source = Join-Path $PSScriptRoot '../../../dot_config/oh-my-devenv/powershell'
        $directory = [IO.Directory]::CreateDirectory((Join-Path $TestDrive 'secrets-startup')).FullName
        foreach ($file in 'profile.ps1', 'completions.ps1', 'overlay-audit.ps1') {
            [IO.File]::Copy((Join-Path $source $file), (Join-Path $directory $file), $true)
        }
        [IO.File]::WriteAllText((Join-Path $directory 'environment.ps1'), @'
function Read-ManagedGoStack { param([string]$Path) $false }
function Get-ManagedProfilePathEntry { param([switch]$Go) }
function ConvertTo-PathKey { param([string]$Path) $Path.ToUpperInvariant() }
function Get-PathApplication { param([string]$Name, [switch]$Optional) }
'@)
        $secretsPath = Join-Path $directory 'secrets.local.ps1'
        [IO.File]::WriteAllText($secretsPath, '$env:FIXTURE_SECRETS = ''loaded''')
        [IO.File]::WriteAllText((Join-Path $directory 'profile.local.ps1'), '[Console]::Write(($env:FIXTURE_SECRETS ?? ''skipped''))')
        $runner = Join-Path $directory 'check-secrets-startup.ps1'
        [IO.File]::WriteAllText($runner, @'
$ErrorActionPreference = 'Stop'
if (-not $IsWindows) {
    # Only the ACL provider is stubbed. Windows runs the native permission cases.
    function Get-Acl {
        param([string]$LiteralPath)
        $acl = [pscustomobject]@{}
        Add-Member -InputObject $acl -MemberType ScriptMethod -Name GetAccessRules -Value { @() }
        $acl
    }
}
. (Join-Path $PSScriptRoot 'profile.ps1') 3>&1 | ForEach-Object {
    if ($_ -is [Management.Automation.WarningRecord]) { [Console]::Error.WriteLine($_.Message) }
}
'@)
        $pwsh = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
        $originalAcl = $null
        try {
            if ($IsWindows) {
                $originalAcl = Get-Acl -LiteralPath $secretsPath
                $acl = Get-Acl -LiteralPath $secretsPath
                $acl.SetAccessRuleProtection($true, $false)
                $userSid = [Security.Principal.WindowsIdentity]::GetCurrent().User
                $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($userSid, 'FullControl', 'Allow'))
                if ($Unsafe) {
                    $usersSid = [Security.Principal.SecurityIdentifier]::new('S-1-5-32-545')
                    $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($usersSid, 'Write', 'Allow'))
                }
                Set-Acl -LiteralPath $secretsPath -AclObject $acl
            }
            $result = Invoke-NativeCommand -Executable $pwsh -Arguments @('-NoProfile', '-File', $runner) -CloseStandardInput -Environment @{
                FIXTURE_SECRETS = $null
                OH_MY_DEVENV_TEST_LOAD_SECRETS = $Load
                OH_MY_DEVENV_PROBE_PROMPT = $Probe
                OH_MY_DEVENV_PROBE_COMPLETION_LOCAL_DATA = $directory
            }
            $result.Stdout | Should -BeExactly $Expected
            if ($Unsafe) {
                $result.Stderr.TrimEnd() | Should -BeExactly "Skipped unsafe secrets overlay '$secretsPath'."
            } else {
                $result.Stderr | Should -BeNullOrEmpty
            }
            if ($IsWindows -and $Expected -eq 'loaded') {
                $fixtureHome = [IO.Directory]::CreateDirectory((Join-Path $TestDrive 'profile-home')).FullName
                $link = Join-Path $fixtureHome 'linked-config'
                $null = New-Item -ItemType Junction -Path $link -Target $directory
                try {
                    $linkedRunner = Join-Path $link 'check-secrets-startup.ps1'
                    $result = Invoke-NativeCommand -Executable $pwsh -Arguments @('-NoProfile', '-File', $linkedRunner) -CloseStandardInput -Environment @{
                        USERPROFILE = $fixtureHome
                        FIXTURE_SECRETS = $null
                        OH_MY_DEVENV_TEST_LOAD_SECRETS = '1'
                        OH_MY_DEVENV_PROBE_PROMPT = $null
                        OH_MY_DEVENV_PROBE_COMPLETION_LOCAL_DATA = $directory
                    }
                    $result.Stdout | Should -BeNullOrEmpty
                    $result.Stderr | Should -Match 'Skipped unsafe secrets overlay .*secrets\.local\.ps1'
                    $result.Stderr | Should -Match 'Skipped unsafe profile overlay .*profile\.local\.ps1'
                } finally { [IO.Directory]::Delete($link) }
            }
        } finally {
            if ($null -ne $originalAcl) {
                Set-Acl -LiteralPath $secretsPath -AclObject $originalAcl
            }
        }
    }

    It 'skips a Go directory with a semicolon from <Setting> and warns once' -ForEach @(
        @{ Setting = 'quoted GOPATH'; SetByOverlay = $false }
        @{ Setting = 'overlay GOBIN'; SetByOverlay = $true }
    ) {
        $source = Join-Path $PSScriptRoot '../../../dot_config/oh-my-devenv/powershell'
        $directory = Join-Path $TestDrive 'isolated profile'
        $workspace = Join-Path $TestDrive 'first; Go workspace'
        $badBin = Join-Path $workspace 'bin'
        $other = Join-Path $TestDrive 'another workspace'
        $safe = Join-Path $TestDrive 'safe Go bin'
        $settings = @{ Source = $source; Directory = $directory; GoPath = ('"{0}";{1}' -f $workspace, $other) }
        $expectedPath = @(Get-ManagedProfilePathEntry)
        if ($SetByOverlay) {
            $settings.GoBin = $safe
            $settings.Overlay = '$env:GOBIN = ''{0}''' -f $badBin.Replace("'", "''")
            $expectedPath += $safe
        }
        $probe = Get-FixtureGoProfileState @settings
        $probe.Path | Should -BeExactly (($expectedPath + $probe.InitialPath) -join ';')
        $probe.Warnings.Count | Should -Be 1
        $probe.Warnings[0] | Should -Match ([regex]::Escape($badBin))
        $probe.Warnings[0] | Should -Match 'Set GOBIN or the first GOPATH workspace'
    }

    It 'reports generated completions only when the child ran a probe' {
        $profilePath = Join-Path $TestDrive 'profile.ps1'
        $directory = Join-Path $TestDrive '.config/oh-my-devenv/powershell'
        [void][IO.Directory]::CreateDirectory($directory)
        [IO.File]::WriteAllText((Join-Path $directory 'stack-go.txt'), 'false')
        Mock Get-ProfileProbePath { '' }
        Mock Write-LogOk {}
        Mock Invoke-NativeCommand {
            $marker = $Arguments[[array]::IndexOf($Arguments, '-SuccessMarker') + 1]
            @{ Stdout = "$marker completions`n$marker`n" }
        }
        Confirm-ManagedProfile -ProfilePath $profilePath -Destination $TestDrive
        Should -Invoke Write-LogOk -Times 1 -Exactly -ParameterFilter {
            $Detail -ceq 'Loaded managed settings, PATH, Oh My Posh, and generated completions.'
        }

        Mock Invoke-NativeCommand {
            $marker = $Arguments[[array]::IndexOf($Arguments, '-SuccessMarker') + 1]
            @{ Stdout = "$marker`n" }
        }
        Confirm-ManagedProfile -ProfilePath $profilePath -Destination $TestDrive
        Should -Invoke Write-LogOk -Times 1 -Exactly -ParameterFilter {
            $Detail -ceq 'Loaded managed settings, PATH, and Oh My Posh.'
        }
    }

    It 'rejects <statement> before reaching the managed line' -ForEach @(
        @{ Statement = 'return'; Expected = '*did not run to completion*' }
        @{ Statement = '[Environment]::Exit(0)'; Expected = '*did not report the profile probe success marker*' }
    ) {
        Mock Get-ProfileProbePath { $env:PATH }
        $profilePath = Join-Path $TestDrive 'return-early.ps1'
        $body = Join-Path $TestDrive '.config/oh-my-devenv/powershell/profile.ps1'
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $body))
        [IO.File]::WriteAllText($body, "throw 'The fixture profile body ran.'")
        [IO.File]::WriteAllText((Join-Path (Split-Path -Parent $body) 'stack-go.txt'), 'false')
        $line = Get-ManagedProfileLine -Destination $TestDrive
        [IO.File]::WriteAllText($profilePath, "$statement`n$line`n")
        { Confirm-ManagedProfile -ProfilePath $profilePath -Destination $TestDrive } | Should -Throw $expected

        [IO.File]::WriteAllText($profilePath, "$line`n")
        { Confirm-ManagedProfile -ProfilePath $profilePath -Destination $TestDrive } | Should -Throw '*fixture profile body ran*'
    }

    It 'builds the probe Path from persistent entries without inheriting the hook process Path' {
        $processOnly = Join-Path $TestDrive 'process-only'
        $fixtureBin = Join-Path $TestDrive 'probe-bin'
        $separator = [IO.Path]::PathSeparator
        $persistent = @(
            [Environment]::GetEnvironmentVariable('Path', 'Machine')
            [Environment]::GetEnvironmentVariable('Path', 'User')
        ) -split $separator | Where-Object { $_ }
        $expected = @($persistent | Select-Object -Unique)
        if ($expected.Count) {
            $managed = $expected[0]
            Mock Get-ManagedProfilePathEntry { $managed.ToUpperInvariant() }
            $managedKey = ConvertTo-PathKey -Path $managed
            $expected = @($expected | Where-Object { (ConvertTo-PathKey -Path $_) -cne $managedKey })
        } else {
            Mock Get-ManagedProfilePathEntry {}
        }
        $originalPath = $env:PATH
        try {
            $env:PATH = $processOnly
            Get-ProfileProbePath | Should -BeExactly ($expected -join $separator)
            Get-ProfileProbePath -FixtureBin $fixtureBin |
                Should -BeExactly ((@($fixtureBin) + $expected) -join $separator)
        } finally {
            $env:PATH = $originalPath
        }
    }

    It 'restores enabled managed entries after mise activation with Go set to <Enabled>' -ForEach @(
        @{ Enabled = $true; Expected = 'fixture-shims;fixture-local-bin;fixture-go-bin;activation-left-this-entry' }
        @{ Enabled = $false; Expected = 'fixture-shims;fixture-local-bin;activation-left-this-entry' }
    ) {
        $body = Join-Path $TestDrive 'profile.ps1'
        $source = Join-Path $PSScriptRoot '../../../dot_config/oh-my-devenv/powershell/profile.ps1'
        [IO.File]::Copy($source, $body, $true)
        [IO.File]::Copy((Join-Path (Split-Path $source) 'init-cache.ps1'), (Join-Path $TestDrive 'init-cache.ps1'), $true)
        [IO.File]::Copy((Join-Path (Split-Path $source) 'overlay-audit.ps1'), (Join-Path $TestDrive 'overlay-audit.ps1'), $true)
        [IO.File]::WriteAllText((Join-Path $TestDrive 'environment.ps1'), @'
function Read-ManagedGoStack { param([string]$Path) [bool]::Parse([IO.File]::ReadAllText($Path)) }
function Get-ManagedProfilePathEntry {
    param([switch]$Go)
    'fixture-shims'
    'fixture-local-bin'
    if ($Go) { 'fixture-go-bin' }
}
function ConvertTo-PathKey { param([string]$Path) $Path.ToUpperInvariant() }
function Get-PathApplication {
    param([string]$Name, [switch]$Optional)
    if ($Name -in 'mise', 'zoxide') { @{ Source = Join-Path $PSScriptRoot "$Name.ps1" } }
}
'@)
        [IO.File]::AppendAllText((Join-Path $TestDrive 'init-cache.ps1'), "`nfunction Get-ToolInitScript { throw 'Redirected host accessed the cache.' }")
        [IO.File]::WriteAllText((Join-Path $TestDrive 'zoxide.ps1'), "`$global:LASTEXITCODE = 0`n'# fixture'")
        [IO.File]::WriteAllText((Join-Path $TestDrive 'stack-go.txt'), $Enabled.ToString())
        [IO.File]::WriteAllText((Join-Path $TestDrive 'mise.ps1'), @'
$global:LASTEXITCODE = 0
'$env:PATH = "activation-left-this-entry"'
'@)
        $runner = Join-Path $TestDrive 'run-profile.ps1'
        [IO.File]::WriteAllText($runner, @'
. (Join-Path $PSScriptRoot 'profile.ps1')
if ($env:GOBIN -or $env:GOPATH) { throw 'The managed profile exported Go defaults.' }
[Console]::Write($env:PATH)
'@)
        $pwsh = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
        $result = Invoke-NativeCommand -Executable $pwsh -Arguments @('-NoProfile', '-File', $runner) `
            -Environment @{ GOBIN = $null; GOPATH = $null; OH_MY_DEVENV_PROBE_PROMPT = $null }
        $result.Stdout | Should -BeExactly $Expected
    }

    It 'syncs the process directory only for interactive profile loads (probe=<Probe>)' -ForEach @(
        @{ Probe = '1' }
        @{ Probe = $null }
    ) {
        $source = Join-Path $PSScriptRoot '../../../dot_config/oh-my-devenv/powershell'
        foreach ($file in 'profile.ps1', 'completions.ps1', 'init-cache.ps1', 'overlay-audit.ps1') {
            [IO.File]::Copy((Join-Path $source $file), (Join-Path $TestDrive $file), $true)
        }
        [IO.File]::WriteAllText((Join-Path $TestDrive 'environment.ps1'), @'
function Read-ManagedGoStack { param([string]$Path) $false }
function Get-ManagedProfilePathEntry { param([switch]$Go) }
function ConvertTo-PathKey { param([string]$Path) $Path.ToUpperInvariant() }
function Get-PathApplication { param([string]$Name, [switch]$Optional) }
'@)
        $runner = Join-Path $TestDrive 'run-directory-profile.ps1'
        [IO.File]::WriteAllText($runner, @'
$ErrorActionPreference = 'Stop'
if (-not [Console]::IsOutputRedirected) { throw 'Expected redirected output.' }
$initial = [IO.Directory]::CreateDirectory((Join-Path $PSScriptRoot 'initial')).FullName
$next = [IO.Directory]::CreateDirectory((Join-Path $PSScriptRoot 'next [dir]')).FullName
$null = New-PSDrive -Name Fixture -PSProvider FileSystem -Root $PSScriptRoot
$commands = $ExecutionContext.SessionState.InvokeCommand
$global:fixtureLocationChanges = 0
$commands.LocationChangedAction = { $global:fixtureLocationChanges++ }
$existing = $commands.LocationChangedAction
$probeEnabled = $env:OH_MY_DEVENV_PROBE_PROMPT -ceq '1'
foreach ($load in 1..3) {
    Set-Location -LiteralPath $initial
    [Environment]::CurrentDirectory = $PSScriptRoot
    . (Join-Path $PSScriptRoot 'profile.ps1')
    $null = @{}.MissingProperty # Fails if the profile enabled strict mode in this scope.
    $handlers = $commands.LocationChangedAction.GetInvocationList()
    if ($handlers.Count -ne (1 + [int]$probeEnabled) -or $existing -notin $handlers) {
        throw "Unexpected location handlers after profile load $load."
    }
    $expected = if ($probeEnabled) { $initial } else { $PSScriptRoot }
    if ([Environment]::CurrentDirectory -ne $expected) { throw 'Wrong initial process directory.' }
    $before = $global:fixtureLocationChanges
    Set-Location -LiteralPath Env:\
    if ([Environment]::CurrentDirectory -ne $expected) { throw 'Env: changed the process directory.' }
    Set-Location -LiteralPath 'Fixture:\next [dir]'
    $expected = if ($probeEnabled) { $next } else { $PSScriptRoot }
    if ([Environment]::CurrentDirectory -ne $expected) { throw 'Wrong process directory after Set-Location.' }
    if ($global:fixtureLocationChanges -ne ($before + 2)) { throw 'Existing handler missed a location change.' }
}
$removed = [IO.Directory]::CreateDirectory((Join-Path $PSScriptRoot 'removed')).FullName
Set-Location -LiteralPath $removed
[Environment]::CurrentDirectory = $PSScriptRoot
[IO.Directory]::Delete($removed)
. (Join-Path $PSScriptRoot 'profile.ps1')
if ([Environment]::CurrentDirectory -ne $PSScriptRoot) { throw 'Profile used a removed directory.' }
'@)
        $pwsh = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
        $result = Invoke-NativeCommand -Executable $pwsh -Arguments @('-NoProfile', '-File', $runner) -Environment @{
            OH_MY_DEVENV_PROBE_PROMPT = $Probe
            OH_MY_DEVENV_PROBE_COMPLETION_LOCAL_DATA = $TestDrive
        }
        $result.Stderr | Should -BeNullOrEmpty
    }

    It 'applies the profile PSReadLine settings only when PSReadLine is loaded' -ForEach @(
        @{ Import = $true }
        @{ Import = $false }
    ) {
        $source = Join-Path $PSScriptRoot '../../../dot_config/oh-my-devenv/powershell/profile.ps1'
        # Read the configured values from the profile so the test follows configuration changes.
        $ast = [Management.Automation.Language.Parser]::ParseFile((Resolve-Path $source), [ref]$null, [ref]$null)
        $block = $ast.Find({
            $args[0] -is [Management.Automation.Language.IfStatementAst] -and
                $args[0].Clauses[0].Item1.Extent.Text -ceq 'Get-Module -Name PSReadLine'
        }, $true)
        $commands = $block.Clauses[0].Item2.FindAll({ $args[0] -is [Management.Automation.Language.CommandAst] }, $true)
        $bindings = [ordered]@{}
        foreach ($command in $commands) {
            $elements = $command.CommandElements
            $values = @{}
            for ($i = 1; $i -lt $elements.Count - 1; $i += 2) {
                $value = $elements[$i + 1]
                if ($value -is [Management.Automation.Language.StringConstantExpressionAst]) {
                    $values[$elements[$i].ParameterName] = $value.Value
                }
            }
            if ($command.GetCommandName() -ceq 'Set-PSReadLineOption') { $editMode = $values.EditMode }
            if ($command.GetCommandName() -ceq 'Set-PSReadLineKeyHandler') {
                $bindings.Add($values['Chord'], ($values['Function'] ?? $values['BriefDescription']))
            }
        }
        $editMode | Should -Not -BeNullOrEmpty
        $bindings.Count | Should -BeGreaterThan 0
        $chords = "'" + ($bindings.Keys -join "', '") + "'"
        # Start from another edit mode so the assertion holds whatever the host default is.
        $startMode = if ($editMode -eq 'Windows') { 'Emacs' } else { 'Windows' }
        $expected = if ($Import) { "loaded $editMode $($bindings.Values -join ' ')" } else { 'not-loaded' }

        $body = Join-Path $TestDrive 'profile.ps1'
        [IO.File]::Copy($source, $body, $true)
        [IO.File]::Copy((Join-Path (Split-Path $source) 'init-cache.ps1'), (Join-Path $TestDrive 'init-cache.ps1'), $true)
        [IO.File]::Copy((Join-Path (Split-Path $source) 'overlay-audit.ps1'), (Join-Path $TestDrive 'overlay-audit.ps1'), $true)
        [IO.File]::WriteAllText((Join-Path $TestDrive 'environment.ps1'), @'
function Read-ManagedGoStack { param([string]$Path) $false }
function Get-ManagedProfilePathEntry { param([switch]$Go) }
function ConvertTo-PathKey { param([string]$Path) $Path.ToUpperInvariant() }
function Get-PathApplication { param([string]$Name, [switch]$Optional) }
'@)
        $runner = Join-Path $TestDrive 'run-psreadline-profile.ps1'
        $importLine = if ($Import) { "Import-Module PSReadLine; Set-PSReadLineOption -EditMode $startMode" } else { '' }
        [IO.File]::WriteAllText($runner, @"
Set-StrictMode -Version Latest
`$ErrorActionPreference = 'Stop'
$importLine
. (Join-Path `$PSScriptRoot 'profile.ps1')
if (Get-Module -Name PSReadLine) {
    `$handlers = foreach (`$key in @($chords)) { (Get-PSReadLineKeyHandler -Chord `$key).Function }
    [Console]::Write("loaded `$((Get-PSReadLineOption).EditMode) `$(`$handlers -join ' ')")
} else {
    [Console]::Write('not-loaded')
}
"@)
        $pwsh = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
        $result = Invoke-NativeCommand -Executable $pwsh -Arguments @('-NoProfile', '-File', $runner)
        $result.Stdout | Should -BeExactly $expected
    }

    It 'dispatches Ctrl+E to <Action> when the cursor is <Position>' -ForEach @(
        @{ Position = 'inside the line'; Buffer = 'Get-Item'; Cursor = 3; Action = 'EndOfLine' }
        @{ Position = 'at a newline'; Buffer = "Get-Item`nGet-Date"; Cursor = 8; Action = 'EndOfLine' }
        @{ Position = 'at the end of the buffer'; Buffer = 'Get-Item'; Cursor = 8; Action = 'AcceptSuggestion' }
        @{ Position = 'in an empty buffer'; Buffer = ''; Cursor = 0; Action = 'AcceptSuggestion' }
    ) {
        $source = Join-Path $PSScriptRoot '../../../dot_config/oh-my-devenv/powershell/profile.ps1'
        $ast = [Management.Automation.Language.Parser]::ParseFile((Resolve-Path $source), [ref]$null, [ref]$null)
        $command = $ast.Find({
            param($node)
            $node -is [Management.Automation.Language.CommandAst] -and
                $node.GetCommandName() -ceq 'Set-PSReadLineKeyHandler' -and
                $node.CommandElements[1].ParameterName -ceq 'Chord' -and
                $node.CommandElements[2].Value -ceq 'Ctrl+e'
        }, $true)
        $handler = $command.Find({ $args[0] -is [Management.Automation.Language.ScriptBlockExpressionAst] }, $false)
        $handlerText = $handler.ScriptBlock.Extent.Text

        # Substitute the console calls so the real handler can run with redirected streams.
        $readLine = [pscustomobject]@{ Buffer = $Buffer; Cursor = $Cursor }
        $readLine | Add-Member -MemberType ScriptMethod -Name GetBufferState -Value {
            param([ref]$line, [ref]$cursor)
            $line.Value = $this.Buffer
            $cursor.Value = $this.Cursor
        }
        $readLine | Add-Member -MemberType ScriptMethod -Name EndOfLine -Value { 'EndOfLine' }
        $readLine | Add-Member -MemberType ScriptMethod -Name AcceptSuggestion -Value { 'AcceptSuggestion' }
        $body = $handlerText.Substring(1, $handlerText.Length - 2).Replace('[Microsoft.PowerShell.PSConsoleReadLine]::', '$readLine.')
        $calls = @(& ([scriptblock]::Create($body)))
        $calls.Count | Should -Be 1
        $calls[0] | Should -BeExactly $Action
    }

    It 'loads optional shell tools <Loads> time(s) with PSReadLine=<ReadLine>, fzf=<Fzf>, zoxide=<Zoxide>, overlay init=<OverlayInit>, zi options=<OptionsCase>' -ForEach @(
        @{ Loads = 1; ReadLine = $true; Fzf = $true; Zoxide = $true; OverlayInit = $false; OptionsCase = 'unset'; ZoxideOptions = $null }
        @{ Loads = 1; ReadLine = $false; Fzf = $true; Zoxide = $true; OverlayInit = $false; OptionsCase = 'unset'; ZoxideOptions = $null }
        @{ Loads = 1; ReadLine = $true; Fzf = $false; Zoxide = $false; OverlayInit = $false; OptionsCase = 'unset'; ZoxideOptions = $null }
        @{ Loads = 1; ReadLine = $true; Fzf = $true; Zoxide = $false; OverlayInit = $false; OptionsCase = 'unset'; ZoxideOptions = $null }
        @{ Loads = 1; ReadLine = $true; Fzf = $false; Zoxide = $true; OverlayInit = $false; OptionsCase = 'empty'; ZoxideOptions = '' }
        @{ Loads = 1; ReadLine = $true; Fzf = $false; Zoxide = $true; OverlayInit = $false; OptionsCase = 'custom'; ZoxideOptions = '--height=60% --exact' }
        @{ Loads = 2; ReadLine = $true; Fzf = $false; Zoxide = $true; OverlayInit = $false; OptionsCase = 'unset'; ZoxideOptions = $null }
        @{ Loads = 2; ReadLine = $true; Fzf = $false; Zoxide = $true; OverlayInit = $true; OptionsCase = 'unset'; ZoxideOptions = $null }
    ) {
        $source = Join-Path $PSScriptRoot '../../../dot_config/oh-my-devenv/powershell'
        $directory = [IO.Directory]::CreateDirectory((Join-Path $TestDrive 'optional-shell-tools')).FullName
        $themes = @(Get-ChildItem -LiteralPath $source -Filter '*.omp.json' -File)
        $themes.Count | Should -Be 1
        $theme = $themes[0].Name
        foreach ($file in @('profile.ps1', $theme, 'completions.ps1', 'init-cache.ps1', 'overlay-audit.ps1')) {
            [IO.File]::Copy((Join-Path $source $file), (Join-Path $directory $file), $true)
        }
        $profileAst = [Management.Automation.Language.Parser]::ParseFile((Join-Path $source 'profile.ps1'), [ref]$null, [ref]$null)
        $fzfBindings = @($profileAst.FindAll({
            param($node)
            $node -is [Management.Automation.Language.CommandAst] -and
                $node.GetCommandName() -eq 'Set-PSReadLineKeyHandler' -and
                $node.Extent.Text -match '\s-BriefDescription\s+[''"]?Fzf\w+'
        }, $true))
        $fzfBindings.Count | Should -BeGreaterThan 0
        [IO.File]::WriteAllText((Join-Path $directory 'environment.ps1'), @'
function Read-ManagedGoStack { param([string]$Path) $false }
function Get-ManagedProfilePathEntry { param([switch]$Go) 'fixture-managed-bin' }
function ConvertTo-PathKey { param([string]$Path) $Path.ToUpperInvariant() }
function Get-PathApplication {
    param([string]$Name, [switch]$Optional)
    if ($Name -eq 'oh-my-posh' -or
        ($Name -eq 'fzf' -and $env:PROFILE_FIXTURE_FZF -eq 'True') -or
        ($Name -eq 'zoxide' -and $env:PROFILE_FIXTURE_ZOXIDE -eq 'True')) {
        @{ Source = Join-Path $PSScriptRoot "$Name.ps1" }
    }
}
'@)
        [IO.File]::WriteAllText((Join-Path $directory 'oh-my-posh.ps1'), @'
param($Init, $Shell, $ConfigFlag, $Theme)
$global:fixturePoshCalls++
$global:LASTEXITCODE = 0
"`$env:POSH_CONFIG = '$Theme'"
'$env:POSH_SESSION_ID = "fixture"'
'function prompt { "posh> " }'
'@)
        [IO.File]::WriteAllText((Join-Path $directory 'zoxide.ps1'), @'
$global:fixtureZoxideCalls++
if (($args -join ' ') -cne 'init powershell') { throw 'Unexpected zoxide arguments.' }
if ($env:PATH -ceq 'fixture-overlay-bin') { throw 'zoxide resolved before managed PATH restoration.' }
$global:LASTEXITCODE = 0
{
    $global:fixtureZoxideInitCount++
    function global:__zoxide_hook {
        $global:fixtureTrackedDirectory = $PWD.Path
        $global:fixtureTrackCount++
    }
    $global:__zoxide_hooked = Get-Variable -Name __zoxide_hooked -ValueOnly -ErrorAction Ignore
    if ($global:__zoxide_hooked -ne 1) {
        $global:__zoxide_hooked = 1
        $global:__zoxide_prompt_old = $Function:prompt
        function global:prompt {
            if ($null -ne $__zoxide_prompt_old) {
                & $__zoxide_prompt_old
            }
            $null = __zoxide_hook
        }
    }
    Set-Alias -Scope Global -Name z -Value Write-Output
    Set-Alias -Scope Global -Name zi -Value Write-Output
}.ToString()
'@)
        [IO.File]::WriteAllText((Join-Path $directory 'fzf.ps1'), "throw 'fzf must start only after a key press.'")
        [IO.File]::WriteAllText((Join-Path $directory 'profile.local.ps1'), @'
$fixturePromptBeforeOverlay = prompt
$fixtureConfigBeforeOverlay = $env:OH_MY_DEVENV_POSH_CONFIG
function prompt { 'overlay> ' }
if ($env:PROFILE_FIXTURE_OVERLAY_INIT -eq 'True') {
    $fixtureActivation = & (Join-Path $PSScriptRoot 'zoxide.ps1') init powershell
    Invoke-Expression -Command $fixtureActivation
}
$env:PATH = 'fixture-overlay-bin'
'@)
        $runner = Join-Path $directory 'run-optional-profile.ps1'
        [IO.File]::WriteAllText($runner, @'
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ($env:PROFILE_FIXTURE_READLINE -eq 'True') {
    Import-Module PSReadLine
    Set-PSReadLineOption -EditMode Windows
}
$global:fixturePoshCalls = 0
$global:fixtureZoxideCalls = 0
$global:fixtureZoxideInitCount = 0
$global:fixtureTrackedDirectory = $null
$global:fixtureTrackCount = 0
$ziOptionsBeforeProfile = $env:_ZO_FZF_OPTS
$prompts = @(
    for ($load = 1; $load -le [int]$env:PROFILE_FIXTURE_LOADS; $load++) {
        . (Join-Path $PSScriptRoot 'profile.ps1')
        Set-Location -LiteralPath (Join-Path $PSScriptRoot "tracking-target-$load")
        $previousTrackCount = $global:fixtureTrackCount
        $text = prompt
        @{
            Text = $text
            TrackCount = $global:fixtureTrackCount - $previousTrackCount
            TrackedDirectory = $global:fixtureTrackedDirectory
        }
    }
)
$readLineLoaded = [bool](Get-Module -Name PSReadLine)
@{
    ReadLine = $readLineLoaded
    Fzf = if ($readLineLoaded) { @(Get-PSReadLineKeyHandler -Bound | Where-Object Function -Like 'Fzf*').Count } else { 0 }
    Z = [bool](Get-Alias -Name z -ErrorAction SilentlyContinue)
    Zi = [bool](Get-Alias -Name zi -ErrorAction SilentlyContinue)
    ZiOptionsBeforeProfile = $ziOptionsBeforeProfile
    ZiOptions = $env:_ZO_FZF_OPTS
    PromptBeforeOverlay = $fixturePromptBeforeOverlay
    ConfigBeforeOverlay = $fixtureConfigBeforeOverlay
    Prompts = $prompts
    PoshCalls = $global:fixturePoshCalls
    ZoxideCalls = $global:fixtureZoxideCalls
    InitCount = $global:fixtureZoxideInitCount
    Loaded = $env:OH_MY_DEVENV_PROFILE_LOADED
} | ConvertTo-Json -Depth 3 -Compress
'@)
        $localData = Join-Path $directory ([guid]::NewGuid())
        $targets = @(
            foreach ($load in 1..$Loads) {
                [IO.Directory]::CreateDirectory((Join-Path $directory "tracking-target-$load")).FullName
            }
        )
        $pwsh = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
        $result = Invoke-NativeCommand -Executable $pwsh -Arguments @('-NoProfile', '-File', $runner) -Environment @{
            PROFILE_FIXTURE_LOADS = $Loads.ToString()
            PROFILE_FIXTURE_READLINE = $ReadLine.ToString()
            PROFILE_FIXTURE_FZF = $Fzf.ToString()
            PROFILE_FIXTURE_ZOXIDE = $Zoxide.ToString()
            PROFILE_FIXTURE_OVERLAY_INIT = $OverlayInit.ToString()
            _ZO_FZF_OPTS = $ZoxideOptions
            OH_MY_DEVENV_PROBE_PROMPT = '1'
            OH_MY_DEVENV_PROBE_COMPLETION_LOCAL_DATA = $localData
            OH_MY_DEVENV_PROFILE_LOADED = $null
        }
        $result.Stderr | Should -BeNullOrEmpty
        $state = ConvertFrom-Json -InputObject $result.Stdout
        $state.ReadLine | Should -Be $ReadLine
        $state.Fzf | Should -Be $(if ($ReadLine -and $Fzf) { $fzfBindings.Count } else { 0 })
        $state.Z | Should -Be $Zoxide
        $state.Zi | Should -Be $Zoxide
        [object]::Equals($state.ZiOptionsBeforeProfile, $ZoxideOptions) | Should -BeTrue
        if ($Zoxide -and [string]::IsNullOrEmpty($ZoxideOptions)) {
            $state.ZiOptions -split ' ' | Should -Contain '--no-height'
            $state.ZiOptions | Should -Not -Match '(?:^|\s)--height(?:[=\s]|$)'
        } else {
            $state.ZiOptions | Should -BeExactly $ZoxideOptions
        }
        $state.PromptBeforeOverlay | Should -BeExactly 'posh> '
        $state.ConfigBeforeOverlay | Should -BeExactly (Join-Path $directory $theme)
        $state.PoshCalls | Should -Be $Loads
        $state.ZoxideCalls | Should -Be ([int]$Zoxide + $Loads * [int]$OverlayInit)
        . (Join-Path $source 'init-cache.ps1')
        $cache = Get-InitCacheDirectory -LocalData $localData
        (Join-Path $cache 'oh-my-posh.ps1') | Should -Not -Exist
        [IO.File]::Exists((Join-Path $cache 'zoxide.ps1')) | Should -Be $Zoxide
        $state.InitCount | Should -Be ($Loads * ([int]$Zoxide + [int]$OverlayInit))
        $state.Prompts.Count | Should -Be $Loads
        for ($i = 0; $i -lt $Loads; $i++) {
            $state.Prompts[$i].Text | Should -BeExactly 'overlay> '
            $state.Prompts[$i].TrackCount | Should -Be ([int]$Zoxide)
            $state.Prompts[$i].TrackedDirectory | Should -Be $(if ($Zoxide) { $targets[$i] })
        }
        $state.Loaded | Should -BeExactly '1'
    }

    It 'rejects a function that shadows the expected application when invoked by its bare name' {
        $probe = Join-Path $PSScriptRoot '../profile-probe.ps1'
        $fixtureProfile = Join-Path $TestDrive 'shadowing-profile.ps1'
        [IO.File]::WriteAllText($fixtureProfile, @'
. $env:OH_MY_DEVENV_TEST_PROFILE_ENV
$env:PATH = (@(Get-ManagedProfilePathEntry) + $PSHOME) -join [IO.Path]::PathSeparator
$env:OH_MY_DEVENV_PROFILE_LOADED = '1'
$env:OH_MY_DEVENV_POSH_CONFIG = 'fixture-theme'
function pwsh { 'shadowed' }
'@)
        $binary = if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' }
        $pwsh = Join-Path $PSHOME $binary
        $environment = @{
            OH_MY_DEVENV_TEST_PROFILE_ENV = Join-Path $PSScriptRoot '../../../dot_config/oh-my-devenv/powershell/environment.ps1'
            OH_MY_DEVENV_PROBE_COMMANDS = ConvertTo-Json -InputObject @(@{ Name = $binary; Path = $pwsh }) -Compress
        }
        {
            Invoke-NativeCommand -Executable $pwsh -Arguments @(
                '-NoProfile', '-File', $probe, '-SuccessMarker', 'fixture-success',
                '-ExpectedPoshConfig', 'fixture-theme', '-FixtureProfilePath', $fixtureProfile
            ) -Environment $environment
        } | Should -Throw "*'pwsh'*Function*"
    }

    It 'collects machine PATH entries absent from the process and user PATH' -Skip:(-not $IsWindows) {
        $machine = [Environment]::GetEnvironmentVariable('Path', 'Machine') -split ';'
        $user = [Environment]::GetEnvironmentVariable('Path', 'User') -split ';'
        $machineOnly = @($machine | Where-Object { $_ -and $_ -notin $user })
        $machineOnly.Count | Should -BeGreaterThan 0

        $originalPath = $env:PATH
        try {
            $env:PATH = $TestDrive
            $collected = @(Get-HookPath)
            foreach ($entry in $machineOnly) {
                $collected | Should -Contain $entry
            }
        } finally {
            $env:PATH = $originalPath
        }
    }
}

Describe 'Windows profile and backup boundaries' -Skip:(-not $IsWindows) {
    BeforeEach {
        $homeRoot = [IO.Directory]::CreateDirectory((Join-Path $TestDrive (New-Guid).ToString())).FullName
        $documents = [IO.Directory]::CreateDirectory((Join-Path $homeRoot 'redirected Documents')).FullName
        $profileFile = Join-Path $documents 'profile.ps1'
        $root = Join-Path $homeRoot 'backups'
        $settings = @{ ProfilePath = $profileFile; Destination = $homeRoot; BackupRoot = $root }
    }

    It 'protects an overlay before creation, through a junction, and through a profile link' {
        $slot = Join-Path $homeRoot 'overlays/private.ps1'
        Mock Read-LocalOverlay { @{ Location = '$HOME/overlays/private.ps1'; Match = 'exact'; Platform = 'windows' } }
        $settings.ProfilePath = $slot
        { Add-ManagedProfileLine @settings } | Should -Throw '*user-owned overlay*'
        (Join-Path $homeRoot 'overlays') | Should -Not -Exist
        $parent = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($slot)).FullName
        $alias = Join-Path $documents 'nested'
        $null = New-Item -ItemType Junction -Path $alias -Target $parent
        try {
            $settings.ProfilePath = Join-Path $alias 'private.ps1'
            { Add-ManagedProfileLine @settings } | Should -Throw '*user-owned overlay*'
            $slot | Should -Not -Exist
            [IO.File]::WriteAllText($slot, '# private')
            $null = [IO.File]::CreateSymbolicLink($profileFile, $slot)
            $settings.ProfilePath = $profileFile
            { Add-ManagedProfileLine @settings } | Should -Throw '*user-owned overlay*'
            { Remove-ManagedProfileLine -ProfilePath $profileFile -Destination $homeRoot -BackupPath 'unused' } |
                Should -Throw '*user-owned overlay*'
            [IO.File]::ReadAllText($slot) | Should -BeExactly '# private'
            $root | Should -Not -Exist
        } finally {
            [IO.File]::Delete($profileFile)
            [IO.Directory]::Delete($alias)
        }
    }

    It 'rejects a profile targeted by a user-owned overlay symlink' {
        Mock Read-LocalOverlay { @{ Location = '$HOME/overlays/profile.local.ps1'; Match = 'exact'; Platform = 'windows' } }
        $directory = [IO.Directory]::CreateDirectory((Join-Path $homeRoot 'overlays')).FullName
        $slot = Join-Path $directory 'profile.local.ps1'
        [IO.File]::WriteAllText($profileFile, '# original')
        $null = [IO.File]::CreateSymbolicLink($slot, $profileFile)
        try {
            { Add-ManagedProfileLine @settings } | Should -Throw '*user-owned overlay*'
            [IO.File]::ReadAllText($profileFile) | Should -BeExactly '# original'
            $root | Should -Not -Exist
        } finally { [IO.File]::Delete($slot) }
    }

    It 'returns the canonical profile path through a Documents junction' {
        [IO.File]::WriteAllText($profileFile, '# original')
        $alias = Join-Path $homeRoot 'Documents'
        $null = New-Item -ItemType Junction -Path $alias -Target $documents
        try {
            $resolved = Resolve-ProfileFile -ProfilePath (Join-Path $alias 'profile.ps1') -Destination $homeRoot
            $resolved.FullName | Should -Be $profileFile
        } finally { [IO.Directory]::Delete($alias) }
    }

    It 'does not publish or retain a partial profile backup' {
        [IO.File]::WriteAllText($profileFile, '# original')
        Mock Copy-Item {
            [IO.File]::WriteAllText($Destination, 'partial')
            throw 'Injected profile copy failure'
        }
        { Add-ManagedProfileLine @settings } | Should -Throw '*Injected profile copy failure*'
        [IO.Directory]::GetFileSystemEntries($root).Length | Should -Be 0
        [IO.File]::ReadAllText($profileFile) | Should -BeExactly '# original'
        [IO.File]::Delete($profileFile)
        { Backup-ExistingFile -Paths @($profileFile) -BackupRoot $root -BeforeProfileEdit } |
            Should -Throw '*profile no longer exists*'
    }

    It 'keeps the <_> snapshot private below a permissive parent' -ForEach @('profile', 'uninstall', 'first-run') {
        [void][IO.Directory]::CreateDirectory($root)
        $parentAcl = Get-Acl -LiteralPath $root
        $everyone = [Security.Principal.SecurityIdentifier]::new('S-1-1-0')
        $parentAcl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
            $everyone, 'Read', 'ContainerInherit, ObjectInherit', 'None', 'Allow'))
        Set-Acl -LiteralPath $root -AclObject $parentAcl
        [IO.File]::WriteAllText($profileFile, '# original')
        if ($_ -ceq 'profile') {
            Add-ManagedProfileLine @settings
            [IO.File]::ReadAllText($profileFile) | Should -Match '# oh-my-devenv'
        } else {
            Backup-ExistingFile -Paths @($profileFile) -BackupRoot $root -BeforeUninstall:($_ -ceq 'uninstall')
        }
        $runs = [IO.Directory]::GetDirectories($root)
        $runs.Length | Should -Be 1
        [IO.Path]::GetFileName($runs[0]) | Should -Not -Match '^\.staging-'
        $acl = Get-Acl -LiteralPath $runs[0]
        $acl.AreAccessRulesProtected | Should -BeTrue
        $rules = $acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])
        $rules.Count | Should -Be 1
        $rules[0].IsInherited | Should -BeFalse
        $rules[0].IdentityReference.Value | Should -Be ([Security.Principal.WindowsIdentity]::GetCurrent().User.Value)
        $rules[0].AccessControlType | Should -Be ([Security.AccessControl.AccessControlType]::Allow)
        $rules[0].FileSystemRights | Should -Be ([Security.AccessControl.FileSystemRights]::FullControl)
        $backup = Get-BackupPath -Path $profileFile -RunDirectory $runs[0]
        [IO.File]::ReadAllText($backup) | Should -BeExactly '# original'
    }
}

Describe 'Profile line' {
    BeforeEach {
        $profileFile = Join-Path $TestDrive 'redirected Documents/profile.ps1'
        $settings = @{
            ProfilePath = $profileFile
            Destination = Join-Path $TestDrive "home with ’ and ' apostrophes [test]"
            BackupRoot = Join-Path $TestDrive 'backups'
        }
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $profileFile))
        [IO.File]::Delete($profileFile)

        # The backup mapper has separate native drive tests.
        Mock Backup-ExistingFile {
            Copy-VerifiedFile -Source $Paths[0] -Destination (Join-Path $TestDrive 'backup.ps1')
            $TestDrive
        }
        Mock Get-BackupPath { Join-Path $TestDrive 'backup.ps1' }
        [IO.File]::Delete((Join-Path $TestDrive 'backup.ps1'))
    }

    It 'creates a missing profile and the line can run with a missing body' {
        Add-ManagedProfileLine @settings
        $line = Get-ManagedProfileLine -Destination $settings.Destination
        [IO.File]::ReadAllText($profileFile).TrimEnd() | Should -BeExactly $line
        { & ([scriptblock]::Create($line)) } | Should -Not -Throw
    }

    It 'safely quotes literal Windows paths in the dot-source line' {
        $body = Join-Path $settings.Destination '.config/oh-my-devenv/powershell/profile.ps1'
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $body))
        [IO.File]::WriteAllText($body, "'loaded'")
        $line = Get-ManagedProfileLine -Destination $settings.Destination
        & ([scriptblock]::Create($line)) | Should -BeExactly 'loaded'
        [IO.File]::Delete($body)
    }

    It 'keeps original bytes and removes only the line for <name>' -ForEach @(
        @{ Name = 'UTF-8'; Encoding = [Text.UTF8Encoding]::new($false); Ending = '' }
        @{ Name = 'UTF-8 BOM'; Encoding = [Text.UTF8Encoding]::new($true); Ending = "`r`n" }
        @{ Name = 'UTF-16 LE'; Encoding = [Text.UnicodeEncoding]::new($false, $true); Ending = "`n" }
        @{ Name = 'UTF-16 BE'; Encoding = [Text.UnicodeEncoding]::new($true, $true); Ending = "`r" }
    ) {
        $initial = $encoding.GetPreamble() + $encoding.GetBytes("# café 中$ending")
        [IO.File]::WriteAllBytes($profileFile, $initial)
        Add-ManagedProfileLine @settings
        $backup = [IO.File]::ReadAllBytes((Join-Path $TestDrive 'backup.ps1'))
        [Convert]::ToHexString($backup) | Should -BeExactly ([Convert]::ToHexString($initial))
        $after = [IO.File]::ReadAllBytes($profileFile)
        [Convert]::ToHexString($after, 0, $initial.Length) | Should -BeExactly ([Convert]::ToHexString($initial))

        Add-ManagedProfileLine @settings
        [Convert]::ToHexString([IO.File]::ReadAllBytes($profileFile)) | Should -BeExactly ([Convert]::ToHexString($after))
        Remove-ManagedProfileLine -ProfilePath $profileFile -Destination $settings.Destination `
            -BackupPath (Join-Path $TestDrive 'backup.ps1')
        $kept = "# café 中$ending"
        if (-not $ending) {
            $kept += [Environment]::NewLine
        }
        $expected = $encoding.GetPreamble() + $encoding.GetBytes($kept)
        [Convert]::ToHexString([IO.File]::ReadAllBytes($profileFile)) | Should -BeExactly ([Convert]::ToHexString($expected))
    }

    It 'fails on invalid UTF-8 without changing bytes' {
        [IO.File]::WriteAllBytes($profileFile, [byte[]]@(0xc3, 0x28))
        { Add-ManagedProfileLine @settings } | Should -Throw '*Invalid profile encoding*'
        [Convert]::ToHexString([IO.File]::ReadAllBytes($profileFile)) | Should -BeExactly 'C328'
    }

    It 'leaves the profile untouched when its backup fails' {
        [IO.File]::WriteAllText($profileFile, '# existing')
        Mock Copy-VerifiedFile { throw 'Fixture copy error' }
        { Add-ManagedProfileLine @settings } | Should -Throw '*Fixture copy error*'
        [IO.File]::ReadAllText($profileFile) | Should -BeExactly '# existing'
    }

    It 'reports the backup and preserves original content when append fails' -Skip:(-not $IsWindows) {
        [IO.File]::WriteAllText($profileFile, '# existing')
        $lock = [IO.File]::Open($profileFile, 'Open', 'Read', 'Read')
        try {
            { Add-ManagedProfileLine @settings } | Should -Throw '*Pre-edit backup*'
            [IO.File]::ReadAllText((Join-Path $TestDrive 'backup.ps1')) | Should -BeExactly '# existing'
        } finally {
            $lock.Dispose()
        }
        [IO.File]::ReadAllText($profileFile) | Should -BeExactly '# existing'
    }
}
