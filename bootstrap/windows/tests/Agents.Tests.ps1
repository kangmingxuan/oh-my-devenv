BeforeAll {
    $bootstrap = Join-Path $PSScriptRoot '..'
    . (Join-Path $bootstrap 'common.ps1')
    . (Join-Path $bootstrap 'install-agent-clis.ps1')

    function New-FixtureAgentManifest {
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
            Justification = 'Writes only a manifest in the temporary Pester drive.')]
        param([string[]]$Rows)
        $file = Join-Path $TestDrive 'agents.txt'
        [IO.File]::WriteAllLines($file, $Rows)
        $file
    }

    function Get-FixtureAgentRow {
        "fixture-agent`thttps://installer.invalid/sh`thttps://installer.invalid/ps1"
    }
}

Describe 'Agent CLI helpers' {
    BeforeEach {
        Mock Update-AgentPath {}
        Mock Find-AgentCli {}
        Mock Invoke-WebRequest {}
        Mock Invoke-AgentInstaller {}
    }

    It 'validates <Kind> before installing any row' -ForEach @(
        @{ Kind = 'an extra column'; Row = "other`thttps://installer.invalid/a`thttps://installer.invalid/b`textra" }
        @{ Kind = 'a case-insensitive duplicate'; Row = "FIXTURE-AGENT`thttps://installer.invalid/a`thttps://installer.invalid/b" }
        @{ Kind = 'a non-HTTPS URL'; Row = "other`thttp://installer.invalid/a`thttps://installer.invalid/b" }
        @{ Kind = 'an invalid command'; Row = "--other`thttps://installer.invalid/a`thttps://installer.invalid/b" }
    ) {
        $manifest = New-FixtureAgentManifest -Rows @((Get-FixtureAgentRow), $Row)
        { Install-AgentCli -ManifestPath $manifest } | Should -Throw '*agent manifest*'
        Should -Invoke Invoke-WebRequest -Times 0 -Exactly
    }

    It 'skips a present launcher' {
        Mock Find-AgentCli { 'fixture-agent.cmd' }
        Install-AgentCli -ManifestPath (New-FixtureAgentManifest -Rows (Get-FixtureAgentRow))
        Should -Invoke Invoke-WebRequest -Times 0 -Exactly
    }

    It 'refreshes Path after install and removes the script' {
        $marker = Join-Path $TestDrive 'installed'
        Mock Find-AgentCli { if ([IO.File]::Exists($marker)) { 'fixture-agent.exe' } }
        Mock Invoke-AgentInstaller {
            param($Path)
            [IO.Path]::GetExtension($Path) | Should -BeExactly '.ps1'
            [IO.File]::WriteAllText($marker, $Path)
        }
        Install-AgentCli -ManifestPath (New-FixtureAgentManifest -Rows (Get-FixtureAgentRow))
        Should -Invoke Update-AgentPath -Times 2 -Exactly
        Should -Invoke Invoke-WebRequest -Times 1 -Exactly
        [IO.File]::Exists([IO.File]::ReadAllText($marker)) | Should -BeFalse
    }

    It 'cleans up if the download fails' {
        $downloadPath = Join-Path $TestDrive 'download-path'
        Mock Invoke-WebRequest {
            param($OutFile)
            [IO.File]::WriteAllText($downloadPath, $OutFile)
            [IO.File]::WriteAllText($OutFile, 'partial download')
            throw 'stub network failure'
        }
        { Install-AgentCli -ManifestPath (New-FixtureAgentManifest -Rows (Get-FixtureAgentRow)) } |
            Should -Throw '*Could not download*stub network failure*'
        [IO.File]::Exists([IO.File]::ReadAllText($downloadPath)) | Should -BeFalse
        Should -Invoke Invoke-AgentInstaller -Times 0 -Exactly
    }

    It 'fails if a successful installer does not expose its launcher' {
        { Install-AgentCli -ManifestPath (New-FixtureAgentManifest -Rows (Get-FixtureAgentRow)) } |
            Should -Throw '*did not put fixture-agent on Path*'
    }

    It 'links the Windows Path repair when agy is still missing after install' {
        $manifest = New-FixtureAgentManifest -Rows ((Get-FixtureAgentRow).Replace('fixture-agent', 'agy'))
        { Install-AgentCli -ManifestPath $manifest } |
            Should -Throw '*did not put agy on Path.*https://antigravity.google/docs/cli/troubleshooting#configure-your-shell-path*'
        Should -Invoke Invoke-AgentInstaller -Times 1 -Exactly -ParameterFilter { $Name -ceq 'agy' }
    }

    It 'prints a repair command with the helper and manifest paths for a missing launcher' {
        Mock Write-LogNext {}
        $manifest = New-FixtureAgentManifest -Rows (Get-FixtureAgentRow)
        $helperPath = [IO.Path]::GetFullPath((Join-Path $bootstrap 'install-agent-clis.ps1')).Replace("'", "''")
        $manifestArgument = $manifest.Replace("'", "''")
        $repair = "Run & '$helperPath' '$manifestArgument' to install missing agent CLIs."

        { Confirm-AgentCli -ManifestPath $manifest } | Should -Throw '*fixture-agent*not found*'
        Should -Invoke Write-LogNext -Times 1 -Exactly -ParameterFilter { $Message -ceq $repair }
    }

    It 'keeps an earlier installation and removes the temporary file after a later failure' {
        $marker = Join-Path $TestDrive 'first-installed'
        $tempLog = Join-Path $TestDrive 'installer-paths'
        Mock Find-AgentCli { if ($Name -eq 'fixture-agent' -and [IO.File]::Exists($marker)) { 'fixture-agent.exe' } }
        Mock Invoke-AgentInstaller {
            param($Name, $Path)
            [IO.File]::AppendAllLines($tempLog, [string[]]@($Path))
            if ($Name -eq 'second-agent') { throw 'stub exit 29' }
            [IO.File]::WriteAllText($marker, 'installed')
        }
        $manifest = New-FixtureAgentManifest -Rows @((Get-FixtureAgentRow), (Get-FixtureAgentRow).Replace('fixture-agent', 'second-agent'))
        { Install-AgentCli -ManifestPath $manifest } | Should -Throw '*stub exit 29*'
        [IO.File]::ReadAllText($marker) | Should -BeExactly 'installed'
        $paths = [IO.File]::ReadAllLines($tempLog)
        $paths.Count | Should -Be 2
        foreach ($path in $paths) { [IO.File]::Exists($path) | Should -BeFalse }
    }
}

Describe 'Agent installer child' {
    It 'sees EOF and a child-only Codex setting and returns its exit code' {
        $path = Join-Path $TestDrive 'installer.ps1'
        [IO.File]::WriteAllText($path, @'
if ($env:CODEX_NON_INTERACTIVE -ne '1' -or [Console]::Read() -ne -1) { exit 91 }
exit 29
'@)
        $before = $env:CODEX_NON_INTERACTIVE
        { Invoke-AgentInstaller -Name fixture-agent -Path $path } | Should -Throw '*exit 29*'
        $env:CODEX_NON_INTERACTIVE | Should -BeExactly $before
    }

    It 'passes skip-aliases to the agy wrapper' {
        $path = Join-Path $TestDrive 'agy.ps1'
        [IO.File]::WriteAllText($path, 'if ($args.Count -ne 1 -or $args[0] -cne ''--skip-aliases'') { exit 92 }')
        Invoke-AgentInstaller -Name agy -Path $path
    }
}

Describe 'Windows agent hook transitions' {
    BeforeAll {
        $chezmoi = (Get-Command -Name chezmoi -CommandType Application | Select-Object -First 1).Source
        $hooks = [ordered]@{
            '40' = 'run_onchange_after_40-install-runtimes'
            '50' = 'run_onchange_after_50-sync-ecosystem-tools'
            '51' = 'run_onchange_after_51-install-agent-clis'
            '55' = 'run_after_55-install-shell-completions'
            '60' = 'run_after_60-check'
        }

        function Get-FixtureHookRender {
            param([string]$Hook, [hashtable]$Stacks)
            $path = Join-Path $source ".chezmoiscripts/$($hooks[$Hook]).ps1.tmpl"
            if (-not [IO.File]::Exists($path)) { return '' }
            $data = @{ chezmoi = @{ os = 'windows' }; desktopBaseline = $false; stacks = $Stacks } | ConvertTo-Json -Compress
            $render = & $chezmoi "--source=$source" "--config=$config" --override-data $data execute-template --file $path
            if ($LASTEXITCODE -ne 0) { throw "Hook $Hook fixture could not render." }
            $render -join "`n"
        }
    }

    BeforeEach {
        $repo = Join-Path $PSScriptRoot '../../..'
        $source = [IO.Directory]::CreateDirectory((Join-Path $TestDrive ([Guid]::NewGuid().ToString()))).FullName
        foreach ($directory in '.chezmoiscripts', '.chezmoitemplates', 'bootstrap', 'dot_config') {
            Copy-Item -LiteralPath (Join-Path $repo $directory) -Destination $source -Recurse
        }
        $config = Join-Path $source 'fixture.toml'
        [IO.File]::WriteAllText($config, '')
        $stacks = @{ go = $true; node = $true; 'python-tools' = $true; agents = $true }
        $before = @{}
        foreach ($hook in $hooks.Keys) { $before[$hook] = Get-FixtureHookRender -Hook $hook -Stacks $stacks }
    }

    It 'changes only the agent install hook and checker wrapper when agents is toggled' {
        $stacks.agents = $false
        $changed = @($hooks.Keys | Where-Object {
            (Get-FixtureHookRender -Hook $_ -Stacks $stacks) -cne $before[$_]
        })
        ($changed -join ',') | Should -BeExactly '51,60'
        $before['51'] | Should -Match 'Update-AgentPath -Go:\$true'
        $before['51'] | Should -Match 'Install-AgentCli'
        Get-FixtureHookRender -Hook '51' -Stacks $stacks | Should -BeNullOrEmpty
    }

    It 'changes only the runtime hook and checker wrapper when Node is toggled' {
        $stacks.node = $false
        $changed = @($hooks.Keys | Where-Object {
            (Get-FixtureHookRender -Hook $_ -Stacks $stacks) -cne $before[$_]
        })
        ($changed -join ',') | Should -BeExactly '40,60'
    }

    It 'changes only <Expected> when <Path> is edited' -ForEach @(
        @{ Path = 'bootstrap/manifests/ecosystem/agent-clis.txt'; Row = '# fixture edit'; Expected = '51' }
        @{ Path = 'bootstrap/windows/install-agent-clis.ps1'; Row = '# fixture edit'; Expected = '51' }
        @{ Path = 'bootstrap/manifests/ecosystem/go-tools.txt'; Row = '# fixture edit'; Expected = '50,55' }
        @{ Path = 'bootstrap/manifests/ecosystem/uv-tools.txt'; Row = 'fixture-package==1.2.3'; Expected = '50,55' }
    ) {
        [IO.File]::AppendAllText((Join-Path $source $Path), "`n$Row`n")
        $changed = @($hooks.Keys | Where-Object {
            (Get-FixtureHookRender -Hook $_ -Stacks $stacks) -cne $before[$_]
        })
        ($changed -join ',') | Should -BeExactly $Expected
    }
}

Describe 'Agent launchers and redirected User Path on Windows' -Skip:(-not $IsWindows) {
    BeforeAll {
        . (Join-Path $bootstrap 'user-path.ps1')
    }

    It 'checks an application written by a stub installer to the fixture registry and preserves its entry on uninstall' {
        $registry = "Software\oh-my-devenv-agent-fixture-$([Guid]::NewGuid())"
        $record = Join-Path $TestDrive 'path-record.json'
        $fixtureBin = [IO.Directory]::CreateDirectory((Join-Path $TestDrive 'vendor bin')).FullName
        $launcher = Join-Path $fixtureBin 'fixture-agent.cmd'
        $scriptShim = Join-Path $fixtureBin 'fixture-agent.ps1'
        [IO.File]::WriteAllText($scriptShim, 'exit 99')
        $manifest = New-FixtureAgentManifest -Rows (Get-FixtureAgentRow)
        $originalPath = $env:PATH
        $originalRegistry = $env:OH_MY_DEVENV_WINDOWS_PATH_REGISTRY
        $env:OH_MY_DEVENV_WINDOWS_PATH_REGISTRY = $registry
        try {
            $managed = Join-Path $TestDrive 'managed'
            Add-ManagedUserPath -Entries @($managed) -RegistryPath $registry -StatePath $record -Notify {}
            $env:PATH = "$fixtureBin;$originalPath"
            Find-AgentCli -Name fixture-agent | Should -BeNullOrEmpty
            { Confirm-AgentCli -ManifestPath $manifest } | Should -Throw '*fixture-agent*not found*'
            $env:PATH = $originalPath

            # Bind the rendered script before the installer introduces its own launcher variable.
            $installerText = @'
$ErrorActionPreference = 'Stop'
if ([Console]::Read() -ne -1 -or $env:CODEX_NON_INTERACTIVE -cne '1') { exit 98 }
$launcher = '__LAUNCHER__'
[IO.File]::WriteAllText($launcher, '@echo fixture version' + [Environment]::NewLine + '@exit /b 0')
$key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($env:OH_MY_DEVENV_WINDOWS_PATH_REGISTRY, $true)
try { $key.SetValue('Path', $key.GetValue('Path') + ';' + [IO.Path]::GetDirectoryName($launcher)) }
finally { $key.Dispose() }
'@
            $installerText = $installerText.Replace('__LAUNCHER__', $launcher.Replace("'", "''"))
            Mock Invoke-WebRequest -MockWith ({
                param($OutFile)
                [IO.File]::WriteAllText($OutFile, $installerText)
            }.GetNewClosure())
            Install-AgentCli -ManifestPath $manifest
            Should -Invoke Invoke-WebRequest -Times 1 -Exactly
            Find-AgentCli -Name fixture-agent | Should -BeExactly $launcher
            Confirm-AgentCli -ManifestPath $manifest
            [IO.File]::WriteAllText($launcher, '@exit /b 29')
            { Confirm-AgentCli -ManifestPath $manifest } | Should -Throw "*$launcher --version*exit 29*"

            Remove-ManagedUserPath -RegistryPath $registry -StatePath $record -Notify {}
            (Read-UserPath -RegistryPath $registry).Value | Should -BeExactly $fixtureBin
            [IO.File]::Exists($launcher) | Should -BeTrue
        } finally {
            $env:PATH = $originalPath
            $env:OH_MY_DEVENV_WINDOWS_PATH_REGISTRY = $originalRegistry
            [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($registry, $false)
        }
    }
}
