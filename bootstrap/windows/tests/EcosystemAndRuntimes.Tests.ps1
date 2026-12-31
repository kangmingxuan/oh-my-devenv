[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '',
    Justification = 'Pester shares fixture variables with the individual tests.')]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Describe 'mise install directories in the user Path' {
    BeforeAll {
        . (Join-Path $PSScriptRoot '../common.ps1')
        . (Join-Path $PSScriptRoot '../check-user-path.ps1')

        # Provide the command signature for mocks on hosts without the Windows mise helper.
        function Invoke-GlobalMise {
            param([string[]]$Arguments, [switch]$AllowFailure)
            throw "Unexpected unmocked mise command '$($Arguments -join ' ')' with AllowFailure=$AllowFailure."
        }
    }

    BeforeEach {
        $oldInstallsDir = $env:MISE_INSTALLS_DIR
        $env:MISE_INSTALLS_DIR = $null
        $dataDir = Join-Path $TestDrive 'mise-data'
        $installRoot = Join-Path $dataDir 'installs'
        $shims = Join-Path $dataDir 'shims'
        $stale = Join-Path $installRoot 'sample/1.0/bin'
        Mock Write-LogWarn {}
        Mock Write-LogDetail {}
        Mock Invoke-GlobalMise {
            @{ ExitCode = 0; Stdout = ConvertTo-Json -InputObject @{ dirs = @{ data = $dataDir } } }
        }
    }

    AfterEach {
        $env:MISE_INSTALLS_DIR = $oldInstallsDir
    }

    It 'warns once for each install entry and skips shims and directories outside the root' {
        $second = Join-Path $installRoot 'another/2.0'
        $sibling = "$installRoot-other/bin"
        $escaped = "$installRoot/../unrelated"
        $pathValue = @{ Kind = 'String'; Value = "$shims;$stale;$sibling;$escaped;$installRoot;$second;relative" }

        Write-MiseUserPathWarning -PathValue $pathValue -ShimsDirectory $shims

        Should -Invoke Write-LogWarn -Exactly -Times 2
        Should -Invoke Write-LogWarn -Exactly -Times 1 -ParameterFilter { $Message.Contains("'$stale'") }
        Should -Invoke Write-LogWarn -Exactly -Times 1 -ParameterFilter { $Message.Contains("'$second'") }
        Should -Invoke Write-LogDetail -Exactly -Times 2 -ParameterFilter { $Message -like 'Remove this entry from the user Path.*shims*' }
        Should -Invoke Invoke-GlobalMise -Exactly -Times 1 -ParameterFilter {
            ($Arguments -join ' ') -eq 'doctor --json' -and $AllowFailure
        }
    }

    It 'uses the custom install root and reports the original expandable entry' {
        $env:MISE_INSTALLS_DIR = Join-Path $TestDrive 'custom installs'
        $shims = Join-Path $env:MISE_INSTALLS_DIR 'managed-shims'
        $entry = '"%MISE_INSTALLS_DIR%/sample/1.0/bin"'
        $pathValue = @{ Kind = 'ExpandString'; Value = "$stale;$entry;$shims" }

        Write-MiseUserPathWarning -PathValue $pathValue -ShimsDirectory $shims

        Should -Invoke Invoke-GlobalMise -Exactly -Times 0
        Should -Invoke Write-LogWarn -Exactly -Times 1
        Should -Invoke Write-LogWarn -Exactly -Times 1 -ParameterFilter { $Message.Contains("'$entry'") }
    }

    It 'accepts usable JSON when mise doctor reports a diagnostic problem' {
        Mock Invoke-GlobalMise {
            @{ ExitCode = 1; Stdout = ConvertTo-Json -InputObject @{ dirs = @{ data = $dataDir }; errors = @('fixture') } }
        }

        Write-MiseUserPathWarning -PathValue @{ Kind = 'String'; Value = $stale } -ShimsDirectory $shims

        Should -Invoke Write-LogWarn -Exactly -Times 1
    }

    It 'skips the advisory when the probe returns <Output> with exit <Code>' -ForEach @(
        @{ Output = 'invalid JSON'; Code = 0 }
        @{ Output = '{}'; Code = 1 }
        @{ Output = ''; Code = 2 }
    ) {
        Mock Invoke-GlobalMise { @{ ExitCode = $Code; Stdout = $Output } }

        { Write-MiseUserPathWarning -PathValue @{ Kind = 'String'; Value = $stale } -ShimsDirectory $shims } | Should -Not -Throw

        Should -Invoke Write-LogWarn -Exactly -Times 0
        Should -Invoke Write-LogDetail -Exactly -Times 0
    }

    It 'skips the advisory when mise cannot start' {
        Mock Invoke-GlobalMise { throw 'Could not start mise.' }

        { Write-MiseUserPathWarning -PathValue @{ Kind = 'String'; Value = $stale } -ShimsDirectory $shims } | Should -Not -Throw

        Should -Invoke Write-LogWarn -Exactly -Times 0
    }
}

Describe 'Windows ecosystem and runtime helpers' -Skip:(-not $IsWindows) {
    BeforeAll {
        $helpers = Join-Path $PSScriptRoot '..'
        . (Join-Path $helpers 'common.ps1')
        . (Join-Path $helpers 'system-packages.ps1')
        . (Join-Path $helpers 'user-path.ps1')
        . (Join-Path $helpers 'mise.ps1')
        . (Join-Path $helpers 'ecosystem.ps1')
        . (Join-Path $helpers 'install-go-tools.ps1')
        . (Join-Path $helpers 'install-uv-tools.ps1')
    }

    Context 'Completion generator commands' {
        BeforeAll {
            . (Join-Path $helpers 'completions.ps1')
        }

        It 'uses the native <Name> completion arguments' -ForEach @(
            @{ Name = 'gh'; Expected = @('completion', '-s', 'powershell') }
            @{ Name = 'codex'; Expected = @('completion', 'powershell') }
        ) {
            @(Get-PowerShellCompletionArgument -Name $Name) | Should -BeExactly $Expected
        }
    }

    Context 'Shared manifest parsing' {
        BeforeEach {
            $manifest = Join-Path $TestDrive 'tools.txt'
        }

        It 'omits blank lines and comments and preserves remaining entry text' {
            [IO.File]::WriteAllText($manifest, "# comment`r`n`t `r`nalpha # inline`r`nbeta`r`n")
            @(Read-EcosystemManifest -Path $manifest) | Should -BeExactly @('alpha', 'beta')
        }

        It 'reads Go <Spec> as <Name> at <Version>' -ForEach @(
            @{ Spec = 'example.com/foo/v2@v2.1.0'; Name = 'foo'; Version = 'v2.1.0' }
            @{ Spec = 'example.com/foo/v12@v12.1.0'; Name = 'foo'; Version = 'v12.1.0' }
            @{ Spec = 'example.com/foo/cmd/tool@v1.2.3'; Name = 'tool'; Version = 'v1.2.3' }
            @{ Spec = 'example.com/foo/v1@v1.2.3'; Name = 'v1'; Version = 'v1.2.3' }
            @{ Spec = 'example.com/foo/v2tool@v1.2.3'; Name = 'v2tool'; Version = 'v1.2.3' }
            @{ Spec = 'example.com/tool@v1.2.3-rc.1'; Name = 'tool'; Version = 'v1.2.3-rc.1' }
            @{ Spec = 'example.com/tool@v0.0.0-20240101000000-abcdef123456'; Name = 'tool'; Version = 'v0.0.0-20240101000000-abcdef123456' }
        ) {
            [IO.File]::WriteAllText($manifest, $Spec)
            $tool = Read-GoToolManifest -Path $manifest
            $tool.Name | Should -BeExactly $Name
            $tool.Version | Should -BeExactly $Version
            $tool.ImportPath | Should -BeExactly ($Spec -csplit '@')[0]
        }

        It 'rejects a Go entry that is not pinned: <_>' -ForEach @(
            'example.com/tool@latest', 'example.com/tool', 'example.com/tool@v1.2', 'example.com/tool@1.2.3'
        ) {
            [IO.File]::WriteAllText($manifest, $_)
            { Read-GoToolManifest -Path $manifest } | Should -Throw '*must pin an exact module version*'
        }

        It 'validates <Case> uv requirement <Requirement>' -ForEach @(
            foreach ($row in Get-Content -LiteralPath (Join-Path $PSScriptRoot '../../tests/fixtures/uv-tool-requirements.tsv')) {
                $kind, $entry = $row -csplit "`t", 2
                @{ Case = $kind; Requirement = $entry }
            }
        ) {
            if ($Case -ceq 'valid') {
                [IO.File]::WriteAllText($manifest, "core==1.0`r`n `t `r`n$Requirement`tpython-tools # fixture`r`n")
                $off = @(Read-UvToolManifest -Path $manifest -EnabledStacks @())
                $on = @(Read-UvToolManifest -Path $manifest -EnabledStacks @('python-tools'))
                $off.Count | Should -Be 1
                $off[0].Spec | Should -BeExactly 'core==1.0'
                $on.Spec | Should -BeExactly @('core==1.0', $Requirement)
                $name, $version = $Requirement -csplit '==', 2
                $on[1].Name | Should -BeExactly $name
                $on[1].Version | Should -BeExactly $version
            } else {
                [IO.File]::WriteAllLines($manifest, @('core==1.0', "$Requirement`tpython-tools"))
                { Read-UvToolManifest -Path $manifest -EnabledStacks @() } | Should -Throw '*Invalid uv tool entry*'
            }
        }

        It 'derives a name for every shared entry' {
            $root = Join-Path $helpers '../manifests/ecosystem'
            foreach ($tool in Read-GoToolManifest -Path (Join-Path $root 'go-tools.txt')) {
                $tool.Name | Should -Not -BeNullOrEmpty
            }
            foreach ($tool in Read-UvToolManifest -Path (Join-Path $root 'uv-tools.txt') -EnabledStacks @(Get-KnownStack)) {
                $tool.Name | Should -Not -BeNullOrEmpty
            }
        }
    }

    Context 'WinGet mise bootstrap' {
        BeforeEach {
            Mock Get-PathApplication { @{ Source = 'mise.exe' } }
            Mock Get-WinGetApplication { @{ Source = 'winget.exe' } }
            Mock Update-HookPath {}
            Mock Invoke-NativeCommand { @{ ExitCode = 0; Stdout = 'fixture'; Stderr = '' } }
        }

        It 'uses an existing mise without invoking WinGet' {
            Install-Mise
            Should -Invoke Get-WinGetApplication -Times 0 -Exactly
            Should -Invoke Invoke-NativeCommand -Times 1 -Exactly -ParameterFilter {
                $Executable -eq 'mise.exe' -and ($Arguments -join ' ') -ceq '--version' -and
                $WorkingDirectory -eq "$env:SystemDrive\"
            }
        }

        It 'installs per user and refreshes PATH before validating mise' {
            Mock Get-PathApplication {} -ParameterFilter { $Optional }
            Install-Mise
            Should -Invoke Invoke-NativeCommand -Times 1 -Exactly -ParameterFilter {
                $Executable -eq 'winget.exe' -and ($Arguments -join ' ') -ceq
                    'install --id jdx.mise --exact --source winget --scope user --accept-package-agreements --accept-source-agreements --disable-interactivity'
            }
            Should -Invoke Update-HookPath -Times 1 -Exactly -ParameterFilter { $Managed }
            Should -Invoke Invoke-NativeCommand -Times 1 -Exactly -ParameterFilter { $Executable -eq 'mise.exe' }
        }

        It 'stops on a WinGet install failure' {
            Mock Get-PathApplication {} -ParameterFilter { $Optional }
            Mock Invoke-NativeCommand { @{ ExitCode = 42; Stdout = ''; Stderr = 'blocked by fixture policy' } } -ParameterFilter {
                $Executable -eq 'winget.exe'
            }
            { Install-Mise } | Should -Throw '*jdx.mise failed (exit 42)*VC++ 2015+ Redistributable*blocked by fixture policy*'
            Should -Invoke Update-HookPath -Times 0 -Exactly
            Should -Invoke Invoke-NativeCommand -Times 0 -Exactly -ParameterFilter { $Executable -eq 'mise.exe' }
        }

        It 'rejects missing mise tools based on stdout' {
            Mock Invoke-NativeCommand { @{ Stdout = 'fixture-tool 1.2.3'; Stderr = '' } } -ParameterFilter {
                $Arguments[0] -eq 'ls'
            }
            { Confirm-MiseToolchain } | Should -Throw '*Missing mise tools*fixture-tool 1.2.3*'
        }
    }

    Context 'Ecosystem installer decisions' {
        BeforeDiscovery {
            . (Join-Path $PSScriptRoot 'fixtures/parser-cases.ps1')
            $goCases = @(Read-ParserCase -FileName 'go-tools-manifest-cases.tsv' -Columns @('CaseName', 'SpecText', 'Outcome'))
        }

        BeforeAll {
            . (Join-Path $PSScriptRoot 'fixtures/parser-cases.ps1')
        }

        BeforeEach {
            $manifest = Join-Path $TestDrive 'tools.txt'
            $venv = Join-Path $TestDrive 'fixture/Scripts'
            [void][IO.Directory]::CreateDirectory($venv)
            [IO.File]::WriteAllText((Join-Path $venv '../pyvenv.cfg'), "version_info = 3.13.4`n")
            $oldForce = $env:DOTFILES_FORCE_REINSTALL
            $env:DOTFILES_FORCE_REINSTALL = $null
            $expectedGoBin = Join-Path $TestDrive 'go-bin'
            Mock Get-MiseToolExecutable { "managed-$Name.exe" }
            Mock Invoke-NativeCommand {
                $stdout = switch ($Arguments -join ' ') {
                    'tool list' { "fixture v1.2.3`n- fixture" }
                    'tool dir' { $TestDrive }
                    'env GOARCH' { "amd64`n" }
                    'env GOVERSION' { "go1.99.0`r`n" }
                    'env GOBIN' { "$expectedGoBin`n" }
                    default { '' }
                }
                @{ ExitCode = 0; Stdout = $stdout; Stderr = '' }
            }
            Mock Invoke-NativeCommand {
                @{ ExitCode = 0; Stdout = "3.13.4`n"; Stderr = '' }
            } -ParameterFilter { $Executable -like '*python.exe' }
        }

        AfterEach {
            $env:DOTFILES_FORCE_REINSTALL = $oldForce
        }

        It 'installs missing Go binaries and queries the toolchain version once' {
            [IO.File]::WriteAllLines($manifest, @('example.com/first@v1.2.3', 'example.com/second@v2.3.4'))
            Install-GoTool -ManifestPath $manifest
            Should -Invoke Invoke-NativeCommand -Times 2 -Exactly -ParameterFilter {
                $Executable -eq 'managed-go.exe' -and $Arguments[0] -eq 'install'
            }
            Should -Invoke Invoke-NativeCommand -Times 1 -Exactly -ParameterFilter {
                $Executable -ceq 'managed-go.exe' -and ($Arguments -join ' ') -ceq 'env GOVERSION' -and
                $Environment.GOTOOLCHAIN -ceq 'local' -and $WorkingDirectory -ceq "$env:SystemDrive\"
            }
            Should -Invoke Invoke-NativeCommand -Times 1 -Exactly -ParameterFilter {
                $Executable -ceq 'managed-go.exe' -and ($Arguments -join ' ') -ceq 'env GOBIN' -and
                $Environment.GOTOOLCHAIN -ceq 'local'
            }
            Should -Invoke Invoke-NativeCommand -Times 0 -Exactly -ParameterFilter { $Arguments[0] -ceq 'version' }
            [IO.Directory]::Exists($expectedGoBin) | Should -BeTrue
        }

        It 'makes the Go install decision for <Kind> build info' -ForEach @(
            @{ Kind = 'matching'; GoVersion = 'go1.99.0'; Version = 'v1.2.3'; ExitCode = 0; Installs = 0 }
            @{ Kind = 'old toolchain'; GoVersion = 'go1.98.0'; Version = 'v1.2.3'; ExitCode = 0; Installs = 1 }
            @{ Kind = 'old module'; GoVersion = 'go1.99.0'; Version = 'v1.2.2'; ExitCode = 0; Installs = 1 }
            @{ Kind = 'unreadable'; GoVersion = 'go1.99.0'; Version = 'v1.2.3'; ExitCode = 1; Installs = 1 }
        ) {
            [IO.File]::WriteAllText($manifest, 'example.com/module/cmd/fixture@v1.2.3')
            [void][IO.Directory]::CreateDirectory($expectedGoBin)
            $binary = Join-Path $expectedGoBin 'fixture.exe'
            [IO.File]::WriteAllText($binary, '')
            $buildInfo = @(
                "${binary}: $GoVersion"
                "`tpath`texample.com/module/cmd/fixture"
                "`tmod`texample.com/module`t$Version`th1:fixture"
                "`tbuild`tGOARCH=amd64"
            ) -join "`r`n"
            Mock Write-LogSkip {}
            Mock Invoke-NativeCommand {
                @{ ExitCode = $ExitCode; Stdout = $buildInfo }
            } -ParameterFilter { $Arguments[0] -ceq 'version' }

            Install-GoTool -ManifestPath $manifest

            Should -Invoke Invoke-NativeCommand -Times 1 -Exactly -ParameterFilter {
                $Executable -ceq 'managed-go.exe' -and $Arguments.Count -eq 3 -and
                $Arguments[0] -ceq 'version' -and $Arguments[1] -ceq '-m' -and $Arguments[2] -ceq $binary -and
                $Environment.GOTOOLCHAIN -ceq 'local' -and $AllowFailure
            }
            Should -Invoke Invoke-NativeCommand -Times $Installs -Exactly -ParameterFilter { $Arguments[0] -ceq 'install' }
            Should -Invoke Write-LogSkip -Times (1 - $Installs) -Exactly -ParameterFilter {
                $Message -ceq 'example.com/module/cmd/fixture@v1.2.3 is already up to date (go1.99.0).'
            }
        }

        It 'rejects <Kind> GOVERSION before installing tools' -ForEach @(
            @{ Kind = 'empty'; Output = "`r`n" }
            @{ Kind = 'multiline'; Output = "go1.99.0`r`nother`r`n" }
        ) {
            [IO.File]::WriteAllText($manifest, 'example.com/fixture@v1.2.3')
            Mock Invoke-NativeCommand { @{ Stdout = $Output } } -ParameterFilter {
                ($Arguments -join ' ') -ceq 'env GOVERSION'
            }
            { Install-GoTool -ManifestPath $manifest } | Should -Throw '*env GOVERSION*'
            Should -Invoke Invoke-NativeCommand -Times 0 -Exactly -ParameterFilter { $Arguments[0] -ceq 'install' }
        }

        It 'makes the ARM64 Delve install decision for <Kind> tags and architecture' -ForEach @(
            @{ Kind = 'matching'; Tags = 'other,exp.winarm64'; BinaryArch = 'arm64'; Installs = 0 }
            @{ Kind = 'missing'; Tags = ''; BinaryArch = 'arm64'; Installs = 1 }
            @{ Kind = 'different'; Tags = 'exp.winarm64.other'; BinaryArch = 'arm64'; Installs = 1 }
            @{ Kind = 'wrong architecture'; Tags = 'exp.winarm64'; BinaryArch = 'amd64'; Installs = 1 }
        ) {
            [IO.File]::WriteAllText($manifest, 'github.com/go-delve/delve/cmd/dlv@v1.2.3')
            [void][IO.Directory]::CreateDirectory($expectedGoBin)
            $binary = Join-Path $expectedGoBin 'dlv.exe'
            [IO.File]::WriteAllText($binary, '')
            $buildInfo = @(
                "${binary}: go1.99.0"
                "`tpath`tgithub.com/go-delve/delve/cmd/dlv"
                "`tmod`tgithub.com/go-delve/delve`tv1.2.3"
                if ($Tags) { "`tbuild`t-tags=$Tags" }
                "`tbuild`tGOARCH=$BinaryArch"
            ) -join "`r`n"
            Mock Invoke-NativeCommand { @{ Stdout = "arm64`r`n" } } -ParameterFilter {
                ($Arguments -join ' ') -ceq 'env GOARCH'
            }
            Mock Invoke-NativeCommand {
                @{ ExitCode = 0; Stdout = $buildInfo }
            } -ParameterFilter { $Arguments[0] -ceq 'version' }

            Install-GoTool -ManifestPath $manifest

            Should -Invoke Invoke-NativeCommand -Times $Installs -Exactly -ParameterFilter {
                $Arguments[0] -ceq 'install'
            }
            Should -Invoke Invoke-NativeCommand -Times $Installs -Exactly -ParameterFilter {
                ($Arguments -join ' ') -ceq 'install -tags=exp.winarm64 github.com/go-delve/delve/cmd/dlv@v1.2.3'
            }
        }

        It 'uses the quoted first workspace reported by Go when GOBIN is empty' {
            $first = Join-Path $TestDrive 'first workspace'
            $second = Join-Path $TestDrive 'second workspace'
            Mock Invoke-NativeCommand { @{ Stdout = "`n" } } -ParameterFilter {
                $Executable -ceq 'managed-go.exe' -and ($Arguments -join ' ') -ceq 'env GOBIN'
            }
            Mock Invoke-NativeCommand { @{ Stdout = ('"{0}";{1}' -f $first, $second) + "`n" } } -ParameterFilter {
                $Executable -ceq 'managed-go.exe' -and ($Arguments -join ' ') -ceq 'env GOPATH'
            }
            Get-GoToolBin -GoExecutable 'managed-go.exe' | Should -BeExactly (Join-Path $first 'bin')
            Should -Invoke Invoke-NativeCommand -Times 1 -Exactly -ParameterFilter {
                ($Arguments -join ' ') -ceq 'env GOPATH' -and $Environment.ContainsKey('GOFLAGS') -and $null -eq $Environment.GOFLAGS
            }
        }

        It 'rejects <Setting> with a semicolon before creating the Go bin or installing tools' -ForEach @(
            @{ Setting = 'GOBIN'; UseGoBin = $true }
            @{ Setting = 'GOPATH'; UseGoBin = $false }
        ) {
            $workspace = Join-Path $TestDrive 'first; workspace'
            $directory = Join-Path $workspace 'bin'
            [IO.File]::WriteAllText($manifest, 'example.com/fixture@v1.2.3')
            Mock Invoke-NativeCommand {
                @{ Stdout = if ($UseGoBin) { "$directory`n" } else { "`n" } }
            } -ParameterFilter { ($Arguments -join ' ') -ceq 'env GOBIN' }
            Mock Invoke-NativeCommand {
                @{ Stdout = '"{0}";{1}' -f $workspace, (Join-Path $TestDrive 'another workspace') }
            } -ParameterFilter { ($Arguments -join ' ') -ceq 'env GOPATH' }
            $failure = "*'$directory' contains a semicolon. Set GOBIN or the first GOPATH workspace*"
            { Install-GoTool -ManifestPath $manifest } | Should -Throw $failure
            [IO.Directory]::Exists($directory) | Should -BeFalse
            Should -Invoke Invoke-NativeCommand -Times 0 -Exactly -ParameterFilter { $Arguments[0] -ceq 'install' }
        }

        It 'rejects an empty first Go workspace without selecting a later entry' {
            $second = Join-Path $TestDrive 'second workspace'
            Mock Invoke-NativeCommand { @{ Stdout = "`n" } } -ParameterFilter {
                ($Arguments -join ' ') -ceq 'env GOBIN'
            }
            Mock Invoke-NativeCommand { @{ Stdout = ";$second`n" } } -ParameterFilter {
                ($Arguments -join ' ') -ceq 'env GOPATH'
            }
            { Get-GoToolBin -GoExecutable 'managed-go.exe' } | Should -Throw '*did not report a valid workspace*'
        }

        It 'stops before installing when Go cannot report its install directory' {
            [IO.File]::WriteAllText($manifest, 'example.com/fixture@v1.2.3')
            Mock Invoke-NativeCommand { throw 'fixture go env exit 29' } -ParameterFilter {
                ($Arguments -join ' ') -ceq 'env GOBIN'
            }
            { Install-GoTool -ManifestPath $manifest } | Should -Throw '*fixture go env exit 29*'
            Should -Invoke Invoke-NativeCommand -Times 0 -Exactly -ParameterFilter { $Arguments[0] -ceq 'install' }
        }

        It 'clears GOROOT for Go and preserves GOFLAGS for the install' {
            [IO.File]::WriteAllText($manifest, 'example.com/fixture@v1.2.3')
            $oldGoRoot = $env:GOROOT
            $oldGoFlags = $env:GOFLAGS
            $staleGoRoot = Join-Path $TestDrive 'old-go'
            $env:GOROOT = $staleGoRoot
            $env:GOFLAGS = '-json'
            try {
                Install-GoTool -ManifestPath $manifest
                Should -Invoke Invoke-NativeCommand -Times 3 -Exactly -ParameterFilter {
                    $Executable -ceq 'managed-go.exe' -and $Arguments[0] -ceq 'env' -and
                    $Environment.ContainsKey('GOROOT') -and $null -eq $Environment.GOROOT -and
                    $Environment.ContainsKey('GOFLAGS') -and $null -eq $Environment.GOFLAGS
                }
                Should -Invoke Invoke-NativeCommand -Times 1 -Exactly -ParameterFilter {
                    $Executable -ceq 'managed-go.exe' -and $Arguments[0] -ceq 'install' -and
                    $Environment.ContainsKey('GOROOT') -and $null -eq $Environment.GOROOT -and
                    -not $Environment.ContainsKey('GOFLAGS')
                }
                $env:GOFLAGS | Should -BeExactly '-json'
                $env:GOROOT | Should -BeExactly $staleGoRoot
            } finally {
                $env:GOROOT = $oldGoRoot
                $env:GOFLAGS = $oldGoFlags
            }
        }

        It 'rejects <CaseName> before installing or checking tools' -ForEach @($goCases | Where-Object { $_.Outcome -ceq 'reject' }) {
            $spec = ConvertFrom-ParserFixtureText -Text $SpecText
            [IO.File]::WriteAllLines($manifest, @('example.com/first@v1.2.3', $spec))
            $expected = "*tools.txt*must pin an exact module version*$spec*"
            { Install-GoTool -ManifestPath $manifest } | Should -Throw $expected
            { Confirm-EcosystemTool -GoManifest $manifest -EnabledStacks @() } | Should -Throw $expected
            Should -Invoke Invoke-NativeCommand -Times 0 -Exactly
        }

        It 'parses the Go specs and binary names in <CaseName>' -ForEach @($goCases | Where-Object { $_.Outcome -cne 'reject' }) {
            $text = ConvertFrom-ParserFixtureText -Text $SpecText
            [IO.File]::WriteAllText($manifest, $text)
            $tools = @(Read-GoToolManifest -Path $manifest)
            $expectedSpecs = @($text.Split("`n") | ForEach-Object { ($_ -creplace '#.*$').TrimEnd() })
            ($tools.Spec -join "`n") | Should -BeExactly ($expectedSpecs -join "`n")
            ($tools.Name -join ',') | Should -BeExactly $Outcome
        }

        It 'passes a commented Go pin to the installer without trailing whitespace' -ForEach @($goCases | Where-Object { $_.CaseName -ceq 'commented-pin' }) {
            [IO.File]::WriteAllText($manifest, (ConvertFrom-ParserFixtureText -Text $SpecText))
            $expectedSpec = ($SpecText -creplace '#.*$').TrimEnd()
            Install-GoTool -ManifestPath $manifest
            Should -Invoke Invoke-NativeCommand -Times 1 -Exactly -ParameterFilter {
                $Executable -eq 'managed-go.exe' -and $Arguments[0] -ceq 'install' -and
                $Arguments[-1] -ceq $expectedSpec
            }
        }

        It 'builds <Spec> for GOARCH <Arch> with <Expected>' -ForEach @(
            @{ Arch = 'arm64'; Spec = 'github.com/go-delve/delve/cmd/dlv@v1.27.2'; Expected = @('install', '-tags=exp.winarm64', 'github.com/go-delve/delve/cmd/dlv@v1.27.2') }
            @{ Arch = 'arm64'; Spec = 'example.com/tool@v1.2.3'; Expected = @('install', 'example.com/tool@v1.2.3') }
            @{ Arch = 'amd64'; Spec = 'github.com/go-delve/delve/cmd/dlv@v1.27.2'; Expected = @('install', 'github.com/go-delve/delve/cmd/dlv@v1.27.2') }
        ) {
            [IO.File]::WriteAllText($manifest, $Spec)
            $script:fixtureGoArch = $Arch
            $script:fixtureGoInstall = $Expected
            Mock Invoke-NativeCommand {
                @{ ExitCode = 0; Stdout = "$script:fixtureGoArch`n"; Stderr = '' }
            } -ParameterFilter { $Executable -eq 'managed-go.exe' -and ($Arguments -join ' ') -ceq 'env GOARCH' }
            Install-GoTool -ManifestPath $manifest
            Should -Invoke Invoke-NativeCommand -Times 1 -Exactly -ParameterFilter {
                $Executable -eq 'managed-go.exe' -and $Arguments.Count -eq $script:fixtureGoInstall.Count -and
                -not (Compare-Object -ReferenceObject $script:fixtureGoInstall -DifferenceObject $Arguments -SyncWindow 0 -CaseSensitive)
            }
        }

        It 'rejects <Kind> in a disabled uv row before installing or rebuilding tools' -ForEach @(
            @{ Kind = 'an extra column'; Row = "optional==1.0`tpython-tools`textra"; Diagnostic = 'TAB-separated stack' }
            @{ Kind = 'an empty owner'; Row = "optional==1.0`t"; Diagnostic = 'Unknown uv tool stack' }
            @{ Kind = 'an unknown owner'; Row = "optional==1.0`tunknown"; Diagnostic = 'Unknown uv tool stack' }
            @{ Kind = 'a duplicate tool'; Row = "FIXTURE==1.0`tpython-tools"; Diagnostic = 'Duplicate uv tool' }
            @{ Kind = 'an invalid requirement'; Row = "optional==`tpython-tools"; Diagnostic = 'Invalid uv tool entry' }
        ) {
            [IO.File]::WriteAllLines($manifest, @('fixture==1.2.3', $Row))
            $env:DOTFILES_FORCE_REINSTALL = '1'
            { Install-UvTool -ManifestPath $manifest -EnabledStacks @() } | Should -Throw "*$Diagnostic*"
            Should -Invoke Invoke-NativeCommand -Times 0 -Exactly
        }

        It 'skips an exact uv pin on the selected Python' {
            [IO.File]::WriteAllText($manifest, 'fixture==1.2.3  # pinned for the fixture')
            Install-UvTool -ManifestPath $manifest -EnabledStacks @()
            Should -Invoke Invoke-NativeCommand -Times 1 -Exactly -ParameterFilter {
                $Executable -like '*fixture*Scripts*python.exe'
            }
            Should -Invoke Invoke-NativeCommand -Times 0 -Exactly -ParameterFilter { $Arguments[1] -in 'install', 'uninstall' }
        }

        It 'rebuilds the uv environment if it was <Reason>' -ForEach @(
            @{ Reason = 'forced' }, @{ Reason = 'built on another Python' }, @{ Reason = 'missing its interpreter' }
        ) {
            [IO.File]::WriteAllText($manifest, 'fixture==1.2.3')
            if ($Reason -eq 'forced') {
                $env:DOTFILES_FORCE_REINSTALL = '1'
            } elseif ($Reason -eq 'built on another Python') {
                [IO.File]::WriteAllText((Join-Path $TestDrive 'fixture/pyvenv.cfg'), "version_info = 3.12.8`n")
            } else {
                Mock Invoke-NativeCommand { throw 'fixture interpreter missing' } -ParameterFilter { $Executable -like '*Scripts*python.exe' }
            }
            Install-UvTool -ManifestPath $manifest -EnabledStacks @()
            Should -Invoke Invoke-NativeCommand -Times 1 -Exactly -ParameterFilter {
                ($Arguments -join ' ') -ceq 'tool uninstall fixture'
            }
            Should -Invoke Invoke-NativeCommand -Times 1 -Exactly -ParameterFilter {
                ($Arguments -join ' ') -ceq 'tool install --python managed-python.exe fixture==1.2.3'
            }
        }

        It 'uses normal uv install for a different pin without uninstalling a healthy environment' {
            [IO.File]::WriteAllText($manifest, 'fixture==2.0.0  # pinned for the fixture')
            Install-UvTool -ManifestPath $manifest -EnabledStacks @()
            Should -Invoke Invoke-NativeCommand -Times 0 -Exactly -ParameterFilter { $Arguments[1] -eq 'uninstall' }
            Should -Invoke Invoke-NativeCommand -Times 1 -Exactly -ParameterFilter {
                ($Arguments -join ' ') -ceq 'tool install --python managed-python.exe fixture==2.0.0'
            }
        }

        It 'checks a commented uv pin against the installed version' {
            [IO.File]::WriteAllText($manifest, 'fixture==1.2.3  # pinned for the fixture')
            Mock Confirm-ToolBinary { Join-Path $TestDrive 'fixture.exe' }
            Mock Invoke-NativeCommand { @{ Stdout = $TestDrive } } -ParameterFilter { ($Arguments -join ' ') -ceq 'tool dir --bin' }
            $commands = @(Confirm-EcosystemTool -UvManifest $manifest -EnabledStacks @())
            $commands.Count | Should -Be 1
            $commands[0].Path | Should -BeExactly (Join-Path $TestDrive 'fixture.exe')

            Mock Invoke-NativeCommand {
                @{ ExitCode = 0; Stdout = "fixture v2.0.0`n- fixture"; Stderr = '' }
            } -ParameterFilter { ($Arguments -join ' ') -ceq 'tool list' }
            { Confirm-EcosystemTool -UvManifest $manifest -EnabledStacks @() } |
                Should -Throw "*has version '2.0.0'. Expected 'fixture==1.2.3'.*"
        }

        It 'checks the Go command package path independently of the module and version' {
            $uvManifest = Join-Path $TestDrive 'empty-uv.txt'
            [IO.File]::WriteAllText($uvManifest, '')
            [IO.File]::WriteAllText($manifest, 'example.com/module/cmd/tool@v1.2.3')
            Mock Update-HookPath {}
            Mock Confirm-ToolBinary { Join-Path $Directory 'tool.exe' }
            $buildPath = 'example.com/module/cmd/tool'
            Mock Invoke-NativeCommand {
                @{ Stdout = "`tpath`t$buildPath`n`tmod`texample.com/module`tv1.2.3" }
            } -ParameterFilter { $Arguments[0] -ceq 'version' }

            $commands = @(Confirm-EcosystemTool -GoManifest $manifest -UvManifest $uvManifest -EnabledStacks @('go'))
            $commands.Count | Should -Be 1
            $commands[0].Path | Should -BeExactly (Join-Path $expectedGoBin 'tool.exe')
            Should -Invoke Update-HookPath -Times 1 -Exactly -ParameterFilter { $Managed -and $GoBin -ceq $expectedGoBin }
            Should -Invoke Invoke-NativeCommand -Times 1 -Exactly -ParameterFilter {
                $Executable -eq 'managed-go.exe' -and ($Arguments -join ' ') -like 'version -m *' -and
                $Environment -and $Environment.ContainsKey('GOROOT') -and $null -eq $Environment.GOROOT
            }
            $buildPath = 'example.com/module/cmd/another-tool'
            { Confirm-EcosystemTool -GoManifest $manifest -UvManifest $uvManifest -EnabledStacks @('go') } |
                Should -Throw "*command path 'example.com/module/cmd/tool'*"
        }
    }

    Context 'Managed mise tool selection' {
        It 'renders the managed tool keys with all stacks enabled=<Enabled>' -ForEach @(
            @{ Enabled = $false }
            @{ Enabled = $true }
        ) {
            $source = Join-Path $helpers '../..'
            $config = Join-Path $TestDrive 'chezmoi.json'
            $saved = @{}
            $effective = @{}
            $enabledStacks = @(foreach ($stack in Get-KnownStack) {
                $saved[$stack] = -not $Enabled
                $effective[$stack] = $Enabled
                if ($Enabled) { $stack }
            })
            # The config path is a file, so a render cannot open state beneath it.
            $fixtureConfig = @{
                data = @{ stacks = $saved }
                persistentState = Join-Path $config 'state.boltdb'
            }
            [IO.File]::WriteAllText($config, (ConvertTo-Json -InputObject $fixtureConfig -Depth 4))
            $expectedConfig = Join-Path $TestDrive 'chezmoi-expected.json'
            $expectedData = @{ data = @{ stacks = $effective } }
            [IO.File]::WriteAllText($expectedConfig, (ConvertTo-Json -InputObject $expectedData -Depth 4))
            $chezmoi = (Get-PathApplication -Name chezmoi).Source
            $rendered = Invoke-NativeCommand -Executable $chezmoi -Arguments @(
                "--config=$expectedConfig", '--source', $source, '--persistent-state=', 'execute-template',
                '{{ (includeTemplate "dot_config/mise/config.toml.tmpl" . | fromToml).tools | toJson }}'
            )
            $expectedTools = ($rendered.Stdout | ConvertFrom-Json -AsHashtable).Keys

            $tools = Get-ManagedMiseTool -Chezmoi $chezmoi -Config $config -EnabledStacks $enabledStacks -SourceRoot $source
            @($tools | Sort-Object -CaseSensitive) | Should -BeExactly @($expectedTools | Sort-Object -CaseSensitive)
        }

        It 'rejects an empty rendered managed tool list' {
            Mock Invoke-NativeCommand { @{ Stdout = '[]' } }

            { Get-ManagedMiseTool -Chezmoi 'chezmoi.exe' -EnabledStacks @() } |
                Should -Throw '*did not render any managed mise tools*'
        }
    }

    Context 'mise profile commands' {
        BeforeEach {
            $config = Join-Path $TestDrive 'mise/config.toml'
            $local = Join-Path $TestDrive 'mise/config.local.toml'
            $shims = Join-Path $TestDrive 'shims'
            Mock Invoke-GlobalMise { @{ Stdout = ConvertTo-Json -InputObject $inventory -Depth 5 } }
        }

        It 'probes active managed tools in the managed config and local overlay' {
            $other = Join-Path $TestDrive 'project/mise.toml'
            $inventory = @{
                node = @(
                    @{ active = $false; version = '22.0.0'; source = @{ path = $config } }
                    @{ active = $true; version = '22.14.0'; source = @{ path = $local } }
                )
                go = @(@{ active = $true; version = '1.2.3'; source = @{ path = $config } })
                'project-tool' = @(@{ active = $true; version = '1.2.3'; source = @{ path = $other } })
                'inactive-tool' = @(@{ active = $false; version = '1.2.3'; source = @{ path = $config } })
            }
            foreach ($name in 'rust', 'ripgrep', 'aqua:herdrdev/herdr', 'npm:typescript') {
                $inventory[$name] = @(@{ active = $true; version = '1.2.3'; source = @{ path = $local } })
            }
            $paths = @{
                go = Join-Path $TestDrive 'installs/go/1.2.3/bin/go.exe'
                node = Join-Path $TestDrive 'installs/node/22.14.0/bin/node.exe'
            }
            Mock Get-MiseToolExecutable { $paths[$Name] }

            $commands = @(Get-MiseProfileCommand -ConfigPath $config -ShimsDirectory $shims `
                -ManagedTools @('go', 'node', 'project-tool', 'inactive-tool') | Sort-Object { $_.Name })
            $commands.Count | Should -Be 2
            $commands[0].Name | Should -BeExactly 'go.exe'
            $commands[0].Version | Should -BeExactly '1.2.3'
            $commands[0].Path | Should -BeExactly $paths.go
            $commands[0].Shim | Should -BeExactly (Join-Path $shims 'go.exe')
            $commands[1].Name | Should -BeExactly 'node.exe'
            $commands[1].Version | Should -BeExactly '22.14.0'
            $commands[1].Path | Should -BeExactly $paths.node
            $commands[1].Shim | Should -BeExactly (Join-Path $shims 'node.exe')
            Should -Invoke Get-MiseToolExecutable -Times 2 -Exactly
            Should -Invoke Get-MiseToolExecutable -Times 1 -Exactly -ParameterFilter { $Name -ceq 'go' }
            Should -Invoke Get-MiseToolExecutable -Times 1 -Exactly -ParameterFilter { $Name -ceq 'node' }
        }

        It 'rejects an inventory with only active overlay-only tools' {
            $inventory = @{ rust = @(@{ active = $true; version = '1.2.3'; source = @{ path = $local } }) }
            Mock Get-MiseToolExecutable { throw 'Unexpected executable lookup.' }

            { Get-MiseProfileCommand -ConfigPath $config -ShimsDirectory $shims -ManagedTools @('node') } |
                Should -Throw '*mise reported no active tools from managed config*'
            Should -Invoke Get-MiseToolExecutable -Times 0 -Exactly
        }
    }

    Context 'Persistent user Path ownership' {
        BeforeEach {
            $state = Join-Path $TestDrive 'config/user-path.json'
            if ([IO.File]::Exists($state)) { [IO.File]::Delete($state) }
            $registry = "Software\oh-my-devenv-test-$([Guid]::NewGuid())"
            $target = @{ RegistryPath = $registry; StatePath = $state }
            $entries = @('C:\Example\mise\shims', 'C:\Example\local\bin', 'C:\Example\go\bin')
            Mock Send-UserPathChange {}
        }

        AfterEach {
            [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($registry, $false)
        }

        It 'retains unexpanded data and type, prevents duplicates, and removes only recorded entries' {
            $oldFixture = $env:OH_MY_DEVENV_PATH_TEST_HOME
            $env:OH_MY_DEVENV_PATH_TEST_HOME = 'c:\EXAMPLE'
            try {
                $original = '%OH_MY_DEVENV_PATH_TEST_HOME%/local/bin/;C:\other;C:\other;'
                $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($registry)
                try { $key.SetValue('Path', $original, 'ExpandString') }
                finally { $key.Dispose() }

                Add-ManagedUserPath @target -Entries ($entries + $entries[0].ToUpperInvariant())
                $after = Read-UserPath -RegistryPath $registry
                $after.Kind | Should -Be 'ExpandString'
                $after.Value | Should -BeExactly "$original;$($entries[0]);$($entries[2])"
                @(Read-UserPathRecord -StatePath $state) | Should -BeExactly @($entries[0], $entries[2])
                @(Get-MissingUserPathEntry -PathValue $after -Entries $entries).Count | Should -Be 0
                $bytes = [IO.File]::ReadAllBytes($state)
                Add-ManagedUserPath @target -Entries $entries
                [Linq.Enumerable]::SequenceEqual[byte]($bytes, [IO.File]::ReadAllBytes($state)) | Should -BeTrue
                (Read-UserPath -RegistryPath $registry).Value | Should -BeExactly $after.Value
                $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($registry, $true)
                try { $key.SetValue('Path', "$($after.Value);$($entries[0])", $after.Kind) }
                finally { $key.Dispose() }
                (Get-UserPathRemoval @target).Entries | Should -BeExactly @($entries[0], $entries[2])
                Remove-ManagedUserPath @target
                $final = Read-UserPath -RegistryPath $registry
                $final.Value | Should -BeExactly "$original;$($entries[0])"
                $final.Kind | Should -Be 'ExpandString'
                [IO.File]::Exists($state) | Should -BeFalse
                Should -Invoke Send-UserPathChange -Times 2 -Exactly
            } finally {
                $env:OH_MY_DEVENV_PATH_TEST_HOME = $oldFixture
            }
        }

        It 'preserves the record and user Path on <Case>' -ForEach @(
            @{ Case = 'duplicate entries'; Duplicate = $true }
            @{ Case = 'a single empty string'; Duplicate = $false }
        ) {
            $original = "$($entries[0]);$($entries[0])"
            $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($registry)
            try { $key.SetValue('Path', $original, 'String') }
            finally { $key.Dispose() }
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($state))
            $json = if ($Duplicate) { ConvertTo-Json -InputObject @($entries[0], $entries[0]) } else { '[""]' }
            [IO.File]::WriteAllText($state, $json)
            $bytes = [IO.File]::ReadAllBytes($state)
            foreach ($action in { Add-ManagedUserPath @target -Entries $entries }, { Remove-ManagedUserPath @target }) {
                $action | Should -Throw '*Invalid managed user Path record*user-path.json*Repair*'
                [Linq.Enumerable]::SequenceEqual[byte]($bytes, [IO.File]::ReadAllBytes($state)) | Should -BeTrue
                (Read-UserPath -RegistryPath $registry).Value | Should -BeExactly $original
            }
            Should -Invoke Send-UserPathChange -Times 0 -Exactly
        }

        It 'records ownership before a registry write fails and finishes the change on retry' {
            $original = "C:\other;$($entries[0])"
            $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($registry)
            try { $key.SetValue('Path', $original, 'String') }
            finally { $key.Dispose() }
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($state))
            [IO.File]::WriteAllText($state, (ConvertTo-Json -InputObject @($entries[0]) -Compress))

            # The .NET registry API rejects a subkey segment longer than 255 characters.
            $blockedRegistry = "$registry\$([string]::new('x', 256))"
            # Pester 6 does not fall through unmatched ParameterFilter mocks to the real command.
            Mock Read-UserPath { Read-UserPath @PesterBoundParameters }
            Mock Read-UserPath { @{ Kind = 'String'; Value = $original } } -ParameterFilter {
                $RegistryPath -ceq $blockedRegistry
            }
            { Add-ManagedUserPath -RegistryPath $blockedRegistry -StatePath $state -Entries $entries } |
                Should -Throw '*255*'
            (Read-UserPath -RegistryPath $registry).Value | Should -BeExactly $original
            @(Read-UserPathRecord -StatePath $state) | Should -BeExactly $entries
            Should -Invoke Send-UserPathChange -Times 0 -Exactly

            Add-ManagedUserPath @target -Entries $entries
            @(Read-UserPathRecord -StatePath $state) | Should -BeExactly $entries
            (Read-UserPath -RegistryPath $registry).Value | Should -BeExactly ("C:\other;" + ($entries -join ';'))
            Remove-ManagedUserPath @target
            (Read-UserPath -RegistryPath $registry).Value | Should -BeExactly 'C:\other'
        }

        It 'handles <State> Path and retains the type of an existing empty value' -ForEach @(
            @{ State = 'absent'; InitialType = $null; FinalType = 'ExpandString' }
            @{ State = 'empty'; InitialType = 'String'; FinalType = 'String' }
        ) {
            if ($InitialType) {
                $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($registry)
                try { $key.SetValue('Path', '', $InitialType) }
                finally { $key.Dispose() }
            }
            (Read-UserPath -RegistryPath $registry).Kind | Should -Be $InitialType
            Add-ManagedUserPath @target -Entries $entries
            $after = Read-UserPath -RegistryPath $registry
            $after.Value | Should -BeExactly ($entries -join ';')
            $after.Kind | Should -Be $FinalType
            Remove-ManagedUserPath @target
            $final = Read-UserPath -RegistryPath $registry
            ($final.Value -ceq '') | Should -BeTrue
            $final.Kind | Should -Be $FinalType
        }

        It 'does not write a record or notify when all entries pre-exist' {
            $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($registry)
            try { $key.SetValue('Path', ($entries -join ';'), 'String') }
            finally { $key.Dispose() }
            Add-ManagedUserPath @target -Entries $entries
            Remove-ManagedUserPath @target
            [IO.File]::Exists($state) | Should -BeFalse
            (Read-UserPath -RegistryPath $registry).Value | Should -BeExactly ($entries -join ';')
            Should -Invoke Send-UserPathChange -Times 0 -Exactly
        }

        It 'leaves a renamed Path entry outside the removal plan' {
            Add-ManagedUserPath @target -Entries @($entries[0])
            $replacement = $entries[0].ToUpperInvariant()
            $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($registry, $true)
            try { $key.SetValue('Path', $replacement, 'String') }
            finally { $key.Dispose() }

            (Get-UserPathRemoval @target).Entries.Count | Should -Be 0
            Remove-ManagedUserPath @target
            (Read-UserPath -RegistryPath $registry).Value | Should -BeExactly $replacement
            [IO.File]::Exists($state) | Should -BeFalse
            Should -Invoke Send-UserPathChange -Times 1 -Exactly
        }
    }
}

Describe 'Standalone Windows ecosystem repair commands' -Skip:(-not $IsWindows) {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot 'TestHarness.psm1') -Force
        $source = Join-Path $TestDrive 'repair-source'
        $sourceHelpers = Join-Path $PSScriptRoot '..'
        $helpers = [IO.Directory]::CreateDirectory((Join-Path $source 'bootstrap/windows')).FullName
        $manifests = [IO.Directory]::CreateDirectory((Join-Path $source 'bootstrap/manifests')).FullName
        $profileHelpers = [IO.Directory]::CreateDirectory((Join-Path $source 'dot_config/oh-my-devenv/powershell')).FullName
        Copy-Item -LiteralPath (Join-Path $sourceHelpers '../../dot_config/oh-my-devenv/powershell/environment.ps1') -Destination $profileHelpers
        foreach ($name in 'common', 'backup', 'local-overlays', 'bootstrap-env', 'mise', 'stack-selection', 'ecosystem', 'install-go-tools', 'install-uv-tools') {
            Copy-Item -LiteralPath (Join-Path $sourceHelpers "$name.ps1") -Destination $helpers
        }
        foreach ($name in 'bootstrap-env', 'local-overlays') {
            Copy-Item -LiteralPath (Join-Path $sourceHelpers "../manifests/$name.tsv") -Destination $manifests
        }
        [IO.File]::WriteAllText((Join-Path $manifests 'stacks.txt'), "fixture-on`tInstall fixture tools`n")
        . (Join-Path $helpers 'common.ps1')
        $bin = [IO.Directory]::CreateDirectory((Join-Path $TestDrive 'repair bin')).FullName
        $stub = Join-Path $bin 'mise.exe'
        New-TestStubExecutable -OutputPath $stub -SourceCode @'
using System;
using System.IO;

class RepairStub {
    static int Main(string[] args) {
        string executable = Environment.GetCommandLineArgs()[0];
        string name = Path.GetFileNameWithoutExtension(executable);
        string bin = Path.GetDirectoryName(Path.GetFullPath(executable));
        string input = String.Join("|", args);
        File.AppendAllText(Environment.GetEnvironmentVariable("FIXTURE_REPAIR_CALLS"), name + "|" + input + "\n");
        switch (name) {
            case "mise":
                if (args.Length != 2 || args[0] != "which") return 91;
                if (args[1] != "go" && args[1] != "uv" && args[1] != "python") return 91;
                Console.WriteLine(Path.Combine(bin, args[1] + ".exe"));
                return 0;
            case "go":
                switch (input) {
                    case "env|GOARCH": Console.WriteLine("amd64"); return 0;
                    case "env|GOVERSION": Console.WriteLine("go1.24.0"); return 0;
                    case "env|GOBIN": Console.WriteLine(Environment.GetEnvironmentVariable("GOBIN")); return 0;
                    case "install|example.invalid/tools/fixture-go@v1.2.3": return 0;
                }
                break;
            case "python":
                if (args.Length == 2 && args[0] == "-c") { Console.WriteLine("3.14.0"); return 0; }
                break;
            case "uv":
                if (input == "tool|list") return 0;
                if (input == "tool|dir") { Console.WriteLine(Environment.GetEnvironmentVariable("FIXTURE_UV_DIR")); return 0; }
                if (args.Length == 5 && args[0] == "tool" && args[1] == "install" && args[2] == "--python"
                    && args[3] == Path.Combine(bin, "python.exe")) return 0;
                break;
            case "chezmoi":
                string config = Environment.GetEnvironmentVariable("FIXTURE_REPAIR_CONFIG");
                if (args.Length == 5 && args[0] == "--config=" + config && File.Exists(config)
                    && args[1] == "--source" && args[3] == "execute-template"
                    && args[4] == "{{ includeTemplate \"enabled-stacks\" . }}") {
                    Console.WriteLine(Environment.GetEnvironmentVariable("FIXTURE_REPAIR_STACK"));
                    return 0;
                }
                break;
        }
        return 92;
    }
}
'@
        foreach ($name in 'go', 'uv', 'python', 'chezmoi') {
            Copy-Item -LiteralPath $stub -Destination (Join-Path $bin "$name.exe")
        }
        $options = @{ Executable = Join-Path $PSHOME 'pwsh.exe'; TimeoutSeconds = 30 }
    }

    BeforeEach {
        $fixture = [IO.Directory]::CreateDirectory((Join-Path $TestDrive ([guid]::NewGuid()))).FullName
        $destination = [IO.Directory]::CreateDirectory((Join-Path $fixture 'destination')).FullName
        $config = Join-Path $fixture 'chezmoi config.json'
        $stacks = @{ 'fixture-on' = $true }
        [IO.File]::WriteAllText($config, (ConvertTo-Json -InputObject @{ data = @{ stacks = $stacks } } -Depth 4))
        $calls = Join-Path $fixture 'calls'
        $environment = @{
            PATH = "$bin;$env:PATH"
            USERPROFILE = $destination
            GOBIN = Join-Path $fixture 'go bin'
            FIXTURE_UV_DIR = Join-Path $fixture 'uv tools'
            FIXTURE_REPAIR_CALLS = $calls
            FIXTURE_REPAIR_CONFIG = $config
            FIXTURE_REPAIR_STACK = 'fixture-on'
        }
    }

    It 'runs the Go repair command as a standalone script' {
        $manifest = Join-Path $fixture 'go-tools.txt'
        [IO.File]::WriteAllText($manifest, "example.invalid/tools/fixture-go@v1.2.3`n")
        $result = Invoke-NativeCommand @options -Environment $environment -Arguments @(
            '-NoProfile', '-NonInteractive', '-File', (Join-Path $helpers 'install-go-tools.ps1')
            '-Destination', $destination, '-ManifestPath', $manifest
        )
        $result.ExitCode | Should -Be 0
        $result.Stdout | Should -Match 'Installing example\.invalid/tools/fixture-go@v1\.2\.3'
        [IO.File]::ReadAllText($calls) | Should -BeExactly (
            "mise|which|go`ngo|env|GOARCH`ngo|env|GOVERSION`ngo|env|GOBIN`ngo|install|example.invalid/tools/fixture-go@v1.2.3`n"
        )
    }

    It 'runs standalone uv repair (<Selection>)' -ForEach @(
        @{ Selection = 'explicit stack selection' }, @{ Selection = 'configured stack selection' }
        @{ Selection = 'when chezmoi reports no enabled stack' }
    ) {
        $manifest = Join-Path $fixture 'uv-tools.txt'
        [IO.File]::WriteAllText($manifest, "fixture-always==1.2.3`nfixture-selected==2.3.4`tfixture-on`n")
        $arguments = @(
            '-NoProfile', '-NonInteractive', '-File', (Join-Path $helpers 'install-uv-tools.ps1')
            '-Destination', $destination, '-ManifestPath', $manifest, '-Config', $config
        )
        if ($Selection -ceq 'explicit stack selection') { $arguments += @('-EnabledStacks', 'fixture-on') }
        if ($Selection -ceq 'when chezmoi reports no enabled stack') {
            $stacks['fixture-on'] = $false
            [IO.File]::WriteAllText($config, (ConvertTo-Json -InputObject @{ data = @{ stacks = $stacks } } -Depth 4))
            $environment.FIXTURE_REPAIR_STACK = $null
        }
        $result = Invoke-NativeCommand @options -Environment $environment -Arguments $arguments
        $result.ExitCode | Should -Be 0
        $result.Stdout | Should -Match 'Installing fixture-always==1\.2\.3'
        $lines = [IO.File]::ReadAllLines($calls)
        $lookup = @($lines | Where-Object { $_.StartsWith('chezmoi|') })
        if ($Selection -cne 'explicit stack selection') {
            $lookup.Count | Should -Be 1
            $lookup[0] | Should -Match ([regex]::Escape("chezmoi|--config=$config|--source|"))
        } else {
            $lookup.Count | Should -Be 0
        }
        $installs = @($lines | Where-Object { $_.StartsWith('uv|tool|install|') })
        $python = Join-Path $bin 'python.exe'
        $expected = "uv|tool|install|--python|$python|fixture-always==1.2.3"
        if ($Selection -cne 'when chezmoi reports no enabled stack') {
            $expected += "`nuv|tool|install|--python|$python|fixture-selected==2.3.4"
        }
        ($installs -join "`n") | Should -BeExactly $expected
    }

    It 'reports the missing <Tool> manifest without running an installer' -ForEach @(
        @{ Tool = 'go' }, @{ Tool = 'uv' }
    ) {
        $manifest = Join-Path $fixture "missing-$Tool.txt"
        $arguments = @(
            '-NoProfile', '-NonInteractive', '-File', (Join-Path $helpers "install-$Tool-tools.ps1")
            '-Destination', $destination, '-ManifestPath', $manifest
        )
        if ($Tool -ceq 'uv') { $arguments += @('-EnabledStacks', 'fixture-on') }
        $failed = Invoke-NativeCommand @options -Environment $environment -Arguments $arguments -AllowFailure
        $failed.ExitCode | Should -Be 1
        $failed.Stderr | Should -Match ([regex]::Escape($manifest))
        if ($Tool -ceq 'go') {
            [IO.File]::ReadAllText($calls) | Should -BeExactly "mise|which|go`n"
        } else {
            $calls | Should -Not -Exist
        }
    }
}
