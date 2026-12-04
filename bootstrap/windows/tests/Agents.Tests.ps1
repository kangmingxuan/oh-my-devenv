BeforeAll {
    $bootstrap = Join-Path $PSScriptRoot '..'
    . (Join-Path $bootstrap 'common.ps1')
    . (Join-Path $bootstrap 'install-agent-clis.ps1')
    . (Join-Path $bootstrap 'stack-selection.ps1')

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
        Mock Invoke-WebRequest {
            param($OutFile)
            [IO.File]::WriteAllText($OutFile, '# fixture installer')
        }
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
            [IO.File]::Exists($Path) | Should -BeTrue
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
            [IO.File]::Exists($Path) | Should -BeTrue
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
            param([string]$Hook, [hashtable]$Stacks, [string]$SourceRoot = $source)
            $path = Join-Path $SourceRoot ".chezmoiscripts/$($hooks[$Hook]).ps1.tmpl"
            if (-not [IO.File]::Exists($path)) { throw "Missing hook template '$path'." }
            $data = @{ chezmoi = @{ os = 'windows' }; desktopBaseline = $false; stacks = $Stacks } | ConvertTo-Json -Compress
            $render = & $chezmoi "--source=$SourceRoot" "--config=$config" --override-data $data execute-template --file $path
            if ($LASTEXITCODE -ne 0) { throw "Hook $Hook fixture could not render." }
            $render -join "`n"
        }

        function Get-FixtureStackArgument {
            param([string]$Render)
            if ($Render -cnotmatch "(?m)^[ \t]*(?:-Action install -Platform windows )?-EnabledStacks @\('([a-z -]*)'\.Split\(") {
                throw 'The installer stack argument is missing.'
            }
            $Matches[1]
        }
    }

    BeforeEach {
        $repo = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
        $source = [IO.Directory]::CreateDirectory((Join-Path $TestDrive ([Guid]::NewGuid().ToString()))).FullName
        foreach ($directory in '.chezmoiscripts', '.chezmoitemplates', 'bootstrap', 'dot_config') {
            Copy-Item -LiteralPath (Join-Path $repo $directory) -Destination $source -Recurse
        }
        $manifests = Join-Path $source 'bootstrap/manifests'
        $stacks = @{ go = $true; node = $true; 'python-tools' = $true; agents = $true }
        $stackRows = @($stacks.Keys | Sort-Object | ForEach-Object { "$_`tInstall fixture $_" })
        [IO.File]::WriteAllText((Join-Path $manifests 'stacks.txt'), ($stackRows -join "`n") + "`n")
        [IO.File]::WriteAllText((Join-Path $manifests 'ecosystem/agent-clis.txt'), "$(Get-FixtureAgentRow)`n")
        [IO.File]::WriteAllText((Join-Path $source 'dot_config/mise/config.toml.tmpl'), @'
[tools]
uv = "1.2.3"
{{- if eq (includeTemplate "stack-enabled" (dict "data" . "name" "go")) "true" }}
go = "1.2.3"
{{- end }}
{{- if eq (includeTemplate "stack-enabled" (dict "data" . "name" "node")) "true" }}
node = "1.2.3"
{{- end }}
'@)
        [IO.File]::WriteAllLines((Join-Path $manifests 'ecosystem/uv-tools.txt'), @(
            'fixture-core==1.2.3'
            "fixture-python==1.2.3`tpython-tools"
        ))
        [IO.File]::WriteAllText((Join-Path $manifests 'ecosystem/go-tools.txt'), "example.invalid/fixture/tool@v1.2.3`n")
        # The ownerless tool may come from GOBIN, so Go still affects lookup.
        [IO.File]::WriteAllLines((Join-Path $manifests 'shell/completions.txt'), @(
            'tool'
            "fixture-python`tpython-tools"
        ))
        $config = Join-Path $source 'fixture.toml'
        [IO.File]::WriteAllText($config, '')
        $before = @{}
        foreach ($hook in $hooks.Keys) { $before[$hook] = Get-FixtureHookRender -Hook $hook -Stacks $stacks }
    }

    It 'renders every Windows transition hook with the real inventory' {
        $realStacks = @{}
        foreach ($stack in Get-KnownStack) { $realStacks[$stack] = $true }
        foreach ($hook in $hooks.Keys) {
            Get-FixtureHookRender -Hook $hook -Stacks $realStacks -SourceRoot $repo | Should -Not -BeNullOrEmpty
        }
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
    ) {
        [IO.File]::AppendAllText((Join-Path $source $Path), "`n$Row`n")
        $changed = @($hooks.Keys | Where-Object {
            (Get-FixtureHookRender -Hook $_ -Stacks $stacks) -cne $before[$_]
        })
        ($changed -join ',') | Should -BeExactly $Expected
    }

    It 'changes only hook 50 when a selected <Stack> pin changes' -ForEach @(
        @{ Stack = 'go'; Manifest = 'ecosystem/go-tools.txt'; Pin = 'tool@v1.2.3' }
        @{ Stack = 'python-tools'; Manifest = 'ecosystem/uv-tools.txt'; Pin = 'fixture-python==1.2.3' }
    ) {
        $file = Join-Path $manifests $Manifest
        $original = [IO.File]::ReadAllText($file)
        $updated = $original.Replace($Pin, $Pin.Replace('1.2.3', '1.2.4'))
        $updated | Should -Not -BeExactly $original
        [IO.File]::WriteAllText($file, $updated)

        $after = @{}
        foreach ($hook in $hooks.Keys) { $after[$hook] = Get-FixtureHookRender -Hook $hook -Stacks $stacks }
        $changed = @($hooks.Keys | Where-Object { $after[$_] -cne $before[$_] })
        ($changed -join ',') | Should -BeExactly '50'

        $stacks[$Stack] = $false
        $disabledAfter = Get-FixtureHookRender -Hook '50' -Stacks $stacks
        [IO.File]::WriteAllText($file, $original)
        $disabledBefore = Get-FixtureHookRender -Hook '50' -Stacks $stacks
        $disabledAfter | Should -BeExactly $disabledBefore
    }

    It 'passes Go for completion lookup even without a Go-owned row' {
        (Get-FixtureStackArgument $before['50']) | Should -BeExactly 'python-tools'
        (Get-FixtureStackArgument $before['55']) | Should -BeExactly 'go python-tools'
        $stacks.go = $false
        $goOff = Get-FixtureHookRender -Hook '55' -Stacks $stacks
        (Get-FixtureStackArgument $goOff) | Should -BeExactly 'python-tools'
    }

    It 'scopes the installer arguments when Node owns a row in <Manifest>' -ForEach @(
        @{
            Manifest = 'ecosystem/uv-tools.txt'; Row = "fixture-node==1.2.3`tnode"; ExpectedHooks = '40,50,60'
            UvStacks = 'node python-tools'; CompletionStacks = 'go python-tools'
        }
        @{
            Manifest = 'shell/completions.txt'; Row = "fixture-node`tnode"; ExpectedHooks = '40,55,60'
            UvStacks = 'python-tools'; CompletionStacks = 'go node python-tools'
        }
    ) {
        [IO.File]::AppendAllText((Join-Path $manifests $Manifest), "`n$Row`n")
        $nodeOn = @{}
        foreach ($hook in $hooks.Keys) { $nodeOn[$hook] = Get-FixtureHookRender -Hook $hook -Stacks $stacks }
        (Get-FixtureStackArgument $nodeOn['50']) | Should -BeExactly $UvStacks
        (Get-FixtureStackArgument $nodeOn['55']) | Should -BeExactly $CompletionStacks

        $stacks.node = $false
        $changed = @($hooks.Keys | Where-Object {
            (Get-FixtureHookRender -Hook $_ -Stacks $stacks) -cne $nodeOn[$_]
        })
        ($changed -join ',') | Should -BeExactly $ExpectedHooks
        (Get-FixtureStackArgument (Get-FixtureHookRender -Hook '50' -Stacks $stacks)) | Should -BeExactly 'python-tools'
        (Get-FixtureStackArgument (Get-FixtureHookRender -Hook '55' -Stacks $stacks)) | Should -BeExactly 'go python-tools'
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
