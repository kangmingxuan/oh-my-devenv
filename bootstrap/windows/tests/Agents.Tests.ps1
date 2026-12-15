[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '',
    Justification = 'Pester shares BeforeEach variables with the individual tests.')]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

BeforeAll {
    $bootstrap = Join-Path $PSScriptRoot '..'
    . (Join-Path $bootstrap 'common.ps1')
    . (Join-Path $bootstrap 'install-agent-clis.ps1')
    . (Join-Path $bootstrap 'stack-selection.ps1')
    . (Join-Path $PSScriptRoot 'agent-acceptance.ps1')

    function New-FixtureAgentManifest {
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
            Justification = 'Writes only a manifest in the temporary Pester drive.')]
        param([string[]]$Rows)
        $file = Join-Path $TestDrive 'agents.txt'
        [IO.File]::WriteAllLines($file, $Rows)
        $file
    }

    function Get-FixtureAgentRow {
        param([string]$Name = 'fixture-core', [string]$Scope = 'always')
        "$Name`thttps://installer.invalid/sh`thttps://installer.invalid/ps1`t$Scope"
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

    It 'replays successful version stderr in text mode and drops it in JSON mode' {
        Mock Invoke-NativeCommand { @{ ExitCode = 0; Stdout = "fixture 1.0`r`n"; Stderr = "fixture notice`r`n" } }
        Mock Write-LogStderr {}
        Get-AgentCliVersion -Launcher 'fixture-agent' | Should -BeExactly 'fixture 1.0'
        Should -Invoke Write-LogStderr -Times 1 -Exactly -ParameterFilter { $Message -ceq 'fixture notice' }
        Get-AgentCliVersion -Launcher 'fixture-agent' -SuppressSuccessStderr | Should -BeExactly 'fixture 1.0'
        Should -Invoke Write-LogStderr -Times 1 -Exactly
    }

    It 'preserves version failure details in both modes' {
        Mock Invoke-NativeCommand { @{ ExitCode = 29; Stdout = ''; Stderr = "fixture failure`r`n" } }
        foreach ($suppress in $false, $true) {
            { Get-AgentCliVersion -Launcher 'fixture-agent' -SuppressSuccessStderr:$suppress } |
                Should -Throw '*exit 29*fixture failure*'
        }
    }

    It 'validates <Kind> before installing any row' -ForEach @(
        @{ Kind = 'an extra column'; Row = "other`thttps://installer.invalid/a`thttps://installer.invalid/b`tdesktop`textra" }
        @{ Kind = 'a partial row'; Row = "other`thttps://installer.invalid/a`thttps://installer.invalid/b" }
        @{ Kind = 'an empty scope'; Row = "other`thttps://installer.invalid/a`thttps://installer.invalid/b`t" }
        @{ Kind = 'an unknown scope'; Row = "other`thttps://installer.invalid/a`thttps://installer.invalid/b`tother" }
        @{ Kind = 'mixed case scope'; Row = "other`thttps://installer.invalid/a`thttps://installer.invalid/b`tDesktop" }
        @{ Kind = 'a case-insensitive duplicate'; Row = "FIXTURE-CORE`thttps://installer.invalid/a`thttps://installer.invalid/b`tdesktop" }
        @{ Kind = 'an insecure Unix URL'; Row = "other`thttp://installer.invalid/a`thttps://installer.invalid/b`tdesktop" }
        @{ Kind = 'an insecure Windows URL'; Row = "other`thttps://installer.invalid/a`thttp://installer.invalid/b`tdesktop" }
        @{ Kind = 'an invalid command'; Row = "--other`thttps://installer.invalid/a`thttps://installer.invalid/b`tdesktop" }
    ) {
        $manifest = New-FixtureAgentManifest -Rows @((Get-FixtureAgentRow), $Row)
        { Install-AgentCli -IncludeDesktop:$false -ManifestPath $manifest } | Should -Throw '*agent manifest*'
        { Confirm-AgentCli -IncludeDesktop:$false -ManifestPath $manifest } | Should -Throw '*agent manifest*'
        Should -Invoke Find-AgentCli -Times 0 -Exactly
        Should -Invoke Invoke-WebRequest -Times 0 -Exactly
    }

    It 'requires an explicit, correctly bound desktop switch' {
        $manifest = New-FixtureAgentManifest -Rows (Get-FixtureAgentRow)
        foreach ($command in 'Install-AgentCli', 'Confirm-AgentCli') {
            { & $command -ManifestPath $manifest } | Should -Throw '*Specify -IncludeDesktop*'
            { & $command -ManifestPath $manifest -IncludeDesktop $false } | Should -Throw '*positional parameter*'
        }
        $helper = Join-Path $bootstrap 'install-agent-clis.ps1'
        $diagnostic = & pwsh -NoProfile -File $helper -ManifestPath $manifest 2>&1
        $LASTEXITCODE | Should -Not -Be 0
        ($diagnostic -join ' ') | Should -Match 'Specify -IncludeDesktop'
        { & $helper -ManifestPath $manifest -IncludeDesktop $false } | Should -Throw '*positional parameter*'
        Should -Invoke Find-AgentCli -Times 0 -Exactly
    }

    It 'reads ordered rows and evaluates scope before looking up applications' {
        $manifest = New-FixtureAgentManifest -Rows @('# fixture', " $(Get-FixtureAgentRow) # inline", '', (Get-FixtureAgentRow fixture-ui desktop))
        $rows = @(Read-AgentManifest -Path $manifest)
        ($rows.Name -join ',') | Should -BeExactly 'fixture-core,fixture-ui'
        ($rows.Scope -join ',') | Should -BeExactly 'always,desktop'
        Mock Find-AgentCli { 'fixture.cmd' }
        Install-AgentCli -ManifestPath $manifest -IncludeDesktop:$false
        Should -Invoke Find-AgentCli -Times 0 -Exactly -ParameterFilter { $Name -ceq 'fixture-ui' }
        Install-AgentCli -ManifestPath $manifest -IncludeDesktop:$true
        Should -Invoke Find-AgentCli -Times 1 -Exactly -ParameterFilter { $Name -ceq 'fixture-ui' }
    }

    It 'skips both selected Herdr launchers on native ARM64 before lookup' {
        Mock Get-AgentHostArchitecture { [Runtime.InteropServices.Architecture]::Arm64 }
        Mock Write-LogSkip {}
        Mock Find-AgentCli { (Get-Command pwsh -CommandType Application | Select-Object -First 1).Source }
        $manifest = New-FixtureAgentManifest -Rows @((Get-FixtureAgentRow herdr-core), (Get-FixtureAgentRow herdr-app desktop), (Get-FixtureAgentRow))
        Install-AgentCli -ManifestPath $manifest -IncludeDesktop:$true
        Confirm-AgentCli -ManifestPath $manifest -IncludeDesktop:$true
        foreach ($name in 'herdr-core', 'herdr-app') {
            $expected = "Agent CLI ${name}: skipped (unsupported architecture: Windows ARM64)."
            Should -Invoke Write-LogSkip -Times 2 -Exactly -ParameterFilter { $Message -ceq $expected }
        }
        Should -Invoke Find-AgentCli -Times 0 -Exactly -ParameterFilter { $Name -clike 'herdr-*' }
        Should -Invoke Invoke-WebRequest -Times 0 -Exactly
        Should -Invoke Find-AgentCli -Times 2 -Exactly -ParameterFilter { $Name -ceq 'fixture-core' }
        Mock Get-AgentHostArchitecture { [Runtime.InteropServices.Architecture]::X64 }
        Install-AgentCli -ManifestPath $manifest -IncludeDesktop:$true
        Should -Invoke Find-AgentCli -Times 2 -Exactly -ParameterFilter { $Name -clike 'herdr-*' }
    }

    It 'skips a present launcher' {
        Mock Find-AgentCli { 'fixture-core.cmd' }
        Install-AgentCli -IncludeDesktop:$false -ManifestPath (New-FixtureAgentManifest -Rows (Get-FixtureAgentRow))
        Should -Invoke Invoke-WebRequest -Times 0 -Exactly
    }

    It 'reports only the always-selected Herdr skip on ARM64 with desktop off' {
        Mock Get-AgentHostArchitecture { [Runtime.InteropServices.Architecture]::Arm64 }
        Mock Write-LogSkip {}
        $manifest = New-FixtureAgentManifest -Rows @((Get-FixtureAgentRow herdr-core), (Get-FixtureAgentRow herdr-app desktop))
        Install-AgentCli -ManifestPath $manifest -IncludeDesktop:$false
        Confirm-AgentCli -ManifestPath $manifest -IncludeDesktop:$false
        Should -Invoke Write-LogSkip -Times 2 -Exactly
        Should -Invoke Write-LogSkip -Times 2 -Exactly -ParameterFilter {
            $Message -ceq 'Agent CLI herdr-core: skipped (unsupported architecture: Windows ARM64).'
        }
        Should -Invoke Find-AgentCli -Times 0 -Exactly
    }

    It 'refreshes Path after install and removes the script' {
        $marker = Join-Path $TestDrive 'installed'
        Mock Find-AgentCli { if ([IO.File]::Exists($marker)) { 'fixture-core.exe' } }
        Mock Invoke-AgentInstaller {
            param($Path)
            [IO.Path]::GetExtension($Path) | Should -BeExactly '.ps1'
            [IO.File]::Exists($Path) | Should -BeTrue
            [IO.File]::WriteAllText($marker, $Path)
        }
        Install-AgentCli -IncludeDesktop:$false -ManifestPath (New-FixtureAgentManifest -Rows (Get-FixtureAgentRow))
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
        { Install-AgentCli -IncludeDesktop:$false -ManifestPath (New-FixtureAgentManifest -Rows (Get-FixtureAgentRow)) } |
            Should -Throw '*Could not download*stub network failure*'
        [IO.File]::Exists([IO.File]::ReadAllText($downloadPath)) | Should -BeFalse
        Should -Invoke Invoke-AgentInstaller -Times 0 -Exactly
    }

    It 'fails if a successful installer does not expose its launcher' {
        { Install-AgentCli -IncludeDesktop:$false -ManifestPath (New-FixtureAgentManifest -Rows (Get-FixtureAgentRow)) } |
            Should -Throw '*did not put fixture-core on Path*'
    }

    It 'links the Windows Path repair when agy is still missing after install' {
        $manifest = New-FixtureAgentManifest -Rows ((Get-FixtureAgentRow).Replace('fixture-core', 'agy'))
        { Install-AgentCli -IncludeDesktop:$false -ManifestPath $manifest } |
            Should -Throw '*did not put agy on Path.*https://antigravity.google/docs/cli/troubleshooting#configure-your-shell-path*'
        Should -Invoke Invoke-AgentInstaller -Times 1 -Exactly -ParameterFilter { $Name -ceq 'agy' }
    }

    It 'prints a runnable repair command for desktop <Desktop>' -ForEach @(@{ Desktop = $false }, @{ Desktop = $true }) {
        Mock Write-LogNext {}
        $manifest = New-FixtureAgentManifest -Rows (Get-FixtureAgentRow)
        $directoryName = "O'Brien $Desktop " + [char]0x2019
        $directory = [IO.Directory]::CreateDirectory((Join-Path $TestDrive $directoryName)).FullName
        $target = Join-Path $directory 'agents.txt'
        [IO.File]::Copy($manifest, $target)
        $manifest = Join-Path -Path $directory -ChildPath '..' -AdditionalChildPath $directoryName, 'agents.txt'
        $helperPath = [Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent([IO.Path]::GetFullPath((Join-Path $bootstrap 'install-agent-clis.ps1')))
        $manifestArgument = [Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent($target)
        $repair = "Run & '$helperPath' -ManifestPath '$manifestArgument' -IncludeDesktop:`$$($Desktop.ToString().ToLowerInvariant()) to install missing agent CLIs."

        { Confirm-AgentCli -IncludeDesktop:$Desktop -ManifestPath $manifest } | Should -Throw '*fixture-core*not found*'
        Should -Invoke Write-LogNext -Times 1 -Exactly -ParameterFilter { $Message -ceq $repair }
    }

    It 'keeps an earlier installation and removes the temporary file after a later failure' {
        $marker = Join-Path $TestDrive 'first-installed'
        $tempLog = Join-Path $TestDrive 'installer-paths'
        Mock Find-AgentCli { if ($Name -eq 'fixture-core' -and [IO.File]::Exists($marker)) { 'fixture-core.exe' } }
        Mock Invoke-AgentInstaller {
            param($Name, $Path)
            [IO.File]::Exists($Path) | Should -BeTrue
            [IO.File]::AppendAllLines($tempLog, [string[]]@($Path))
            if ($Name -eq 'second-agent') { throw 'stub exit 29' }
            [IO.File]::WriteAllText($marker, 'installed')
        }
        $manifest = New-FixtureAgentManifest -Rows @((Get-FixtureAgentRow), (Get-FixtureAgentRow).Replace('fixture-core', 'second-agent'))
        { Install-AgentCli -IncludeDesktop:$false -ManifestPath $manifest } | Should -Throw '*stub exit 29*'
        [IO.File]::ReadAllText($marker) | Should -BeExactly 'installed'
        $paths = [IO.File]::ReadAllLines($tempLog)
        $paths.Count | Should -Be 2
        foreach ($path in $paths) { [IO.File]::Exists($path) | Should -BeFalse }
        $second = Join-Path $TestDrive 'second-installed'
        Mock Find-AgentCli { if ($Name -ceq 'fixture-core' -or [IO.File]::Exists($second)) { 'installed.exe' } }
        Mock Invoke-AgentInstaller { [IO.File]::WriteAllText($second, $Name) }
        Install-AgentCli -ManifestPath $manifest -IncludeDesktop:$true
        [IO.File]::ReadAllText($second) | Should -BeExactly 'second-agent'
        Should -Invoke Invoke-AgentInstaller -Times 1 -Exactly -ParameterFilter { $Name -ceq 'fixture-core' }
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
        { Invoke-AgentInstaller -Name fixture-core -Path $path } | Should -Throw '*exit 29*'
        $env:CODEX_NON_INTERACTIVE | Should -BeExactly $before
    }

    It 'passes skip-aliases to the agy wrapper' {
        $path = Join-Path $TestDrive 'agy.ps1'
        [IO.File]::WriteAllText($path, 'if ($args.Count -ne 1 -or $args[0] -cne ''--skip-aliases'') { exit 92 }')
        Invoke-AgentInstaller -Name agy -Path $path
    }
}

Describe 'Windows agent acceptance selection' {
    BeforeEach {
        $inventory = New-FixtureAgentManifest -Rows @((Get-FixtureAgentRow fixture-core), (Get-FixtureAgentRow herdr-core), (Get-FixtureAgentRow herdr-app desktop))
        $rows = @(Read-AgentManifest -Path $inventory)
        Mock Get-AgentHostArchitecture { [Runtime.InteropServices.Architecture]::X64 }
    }

    It 'refreshes the masked Path between the cold prerequisite and the app' {
        $calls = [Collections.Generic.List[string]]::new()
        Mock Find-AgentCli { if ($Name -ceq 'herdr-core' -and $calls.Contains('refresh')) { 'fixture-core.exe' } }
        Mock Invoke-AgentDownload { $calls.Add($Name) }
        Mock Update-FixtureColdPath { $calls.Add('refresh') }
        Invoke-FixtureColdAgentRow -Rows $rows -Name herdr-app -IncludeDesktop:$true -ManagedPath @('fixture-bin') -MaskedMachinePath 'masked-bin'
        ($calls -join ',') | Should -BeExactly 'herdr-core,refresh,herdr-app,refresh'
        Should -Invoke Update-FixtureColdPath -Times 2 -Exactly -ParameterFilter { $MaskedMachinePath -ceq 'masked-bin' }
    }

    It 'rejects a cold exclusion before lookup or download and reuses an existing core' {
        Mock Find-AgentCli { if ($Name -ceq 'herdr-core') { 'already-installed.exe' } }
        Mock Invoke-AgentDownload {}
        Mock Update-FixtureColdPath {}
        { Invoke-FixtureColdAgentRow -Rows $rows -Name herdr-app -IncludeDesktop:$false } | Should -Throw '*excluded*'
        Mock Get-AgentHostArchitecture { [Runtime.InteropServices.Architecture]::Arm64 }
        { Invoke-FixtureColdAgentRow -Rows $rows -Name herdr-core -IncludeDesktop:$true } | Should -Throw '*excluded*'
        Should -Invoke Find-AgentCli -Times 0 -Exactly
        Should -Invoke Invoke-AgentDownload -Times 0 -Exactly
        Mock Get-AgentHostArchitecture { [Runtime.InteropServices.Architecture]::X64 }
        Invoke-FixtureColdAgentRow -Rows $rows -Name herdr-app -IncludeDesktop:$true
        Should -Invoke Invoke-AgentDownload -Times 1 -Exactly
        Should -Invoke Invoke-AgentDownload -Times 1 -Exactly -ParameterFilter { $Name -ceq 'herdr-app' }
    }

    It 'probes only selected applications through the fresh profile' {
        $original = $env:OH_MY_DEVENV_PROFILE_LOADED
        try {
            $env:OH_MY_DEVENV_PROFILE_LOADED = '1'
            Mock Get-Command { [pscustomobject]@{ CommandType = 'Application'; Source = "fixture/$Name.exe" } } -ParameterFilter {
                $Name -cin 'fixture-core', 'herdr-core', 'herdr-app'
            }
            Mock Write-FixtureAgentVersion {}
            Confirm-FixtureFreshAgent -Rows $rows -IncludeDesktop:$false
            Should -Invoke Write-FixtureAgentVersion -Times 0 -Exactly -ParameterFilter { $Name -ceq 'herdr-app' }
            Confirm-FixtureFreshAgent -Rows $rows -IncludeDesktop:$true
            Should -Invoke Write-FixtureAgentVersion -Times 1 -Exactly -ParameterFilter { $Name -ceq 'herdr-app' }
        } finally { $env:OH_MY_DEVENV_PROFILE_LOADED = $original }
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
            param([string]$Hook, [hashtable]$Stacks, [string]$SourceRoot = $source, [bool]$Desktop = $false)
            $path = Join-Path $SourceRoot ".chezmoiscripts/$($hooks[$Hook]).ps1.tmpl"
            if (-not [IO.File]::Exists($path)) { throw "Missing hook template '$path'." }
            $data = @{ chezmoi = @{ os = 'windows' }; desktopBaseline = $Desktop; stacks = $Stacks } | ConvertTo-Json -Compress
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

    It 'renders the desktop selection into hook 51 and the checker' {
        foreach ($desktop in $false, $true, $true, $false) {
            $flag = '$' + $desktop.ToString().ToLowerInvariant()
            (Get-FixtureHookRender -Hook '51' -Stacks $stacks -Desktop $desktop).Contains("-IncludeDesktop:$flag") | Should -BeTrue
            $hook = Get-FixtureHookRender -Hook '60' -Stacks $stacks -Desktop $desktop
            $argument = [regex]::Match($hook, "-EffectiveSelection '([^']+)'")
            $argument.Success | Should -BeTrue
            $selection = ConvertFrom-Json -InputObject $argument.Groups[1].Value -NoEnumerate
            $selection.Count | Should -Be 2
            $selection[1] | Should -BeExactly $desktop.ToString().ToLowerInvariant()
        }
        $stacks.agents = $false
        Get-FixtureHookRender -Hook '51' -Stacks $stacks -Desktop $true | Should -BeNullOrEmpty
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

    It 'captures a <_> launcher with a space in its path' -ForEach '.cmd', '.bat' {
        $launcher = Join-Path $TestDrive "agent launcher$_"
        [IO.File]::WriteAllText($launcher, "@echo fixture %1`r`n@exit /b 0`r`n")
        Get-AgentCliVersion -Launcher $launcher | Should -BeExactly 'fixture --version'
        [IO.File]::WriteAllText($launcher, "@echo batch error 1>&2`r`n@exit /b 29`r`n")
        { Get-AgentCliVersion -Launcher $launcher } | Should -Throw '*exit 29*batch error*'
    }

    It 'waits for GUI launchers in a fresh pwsh and checks their own exit code after a console success' {
        $compiler = Join-Path $env:WINDIR 'Microsoft.NET/Framework64/v4.0.30319/csc.exe'
        $source = Join-Path $TestDrive 'version.cs'
        [IO.File]::WriteAllText($source, @'
using System;
using System.IO;
using System.Text;

class VersionStub {
    static int Main(string[] args) {
        if (args.Length != 1 || args[0] != "--version" || Console.OpenStandardInput().ReadByte() != -1)
            return 98;
        bool fail = File.Exists(Environment.GetCommandLineArgs()[0] + ".fail");
        using (var writer = new StreamWriter(fail ? Console.OpenStandardError() : Console.OpenStandardOutput(), new UTF8Encoding(false)))
            writer.WriteLine(fail ? "fixture failure" : "fixture \u03b2 1.0");
        return fail ? 29 : 0;
    }
}
'@)
        foreach ($target in 'exe', 'winexe') {
            $launcher = Join-Path $TestDrive "fixture-$target.exe"
            $null = Invoke-NativeCommand -Executable $compiler -Arguments @('/nologo', "/target:$target", "/out:$launcher", $source)
        }
        $gui = Join-Path $TestDrive 'fixture-winexe.exe'
        $console = Join-Path $TestDrive 'fixture-exe.exe'
        $runner = Join-Path $TestDrive 'version.ps1'
        [IO.File]::WriteAllText($runner, @'
param($Helpers, $Gui)
. (Join-Path $Helpers 'common.ps1')
. (Join-Path $Helpers 'install-agent-clis.ps1')
. (Join-Path $Helpers 'tests/agent-acceptance.ps1')
if (Test-Path variable:LASTEXITCODE) { throw 'Expected an unset LASTEXITCODE.' }
Write-FixtureAgentVersion -Name fixture-winexe -Launcher $Gui
'@)
        $probe = Invoke-NativeCommand -Executable (Join-Path $PSHOME 'pwsh.exe') -Arguments @('-NoProfile', '-File', $runner, $bootstrap, $gui) -TimeoutSeconds 30
        $probe.Stderr | Should -BeNullOrEmpty
        $probe.Stdout | Should -Match '(?m)^Agent CLI fixture-winexe: fixture β 1\.0\r?$'

        $manifest = New-FixtureAgentManifest -Rows @((Get-FixtureAgentRow fixture-exe), (Get-FixtureAgentRow fixture-winexe))
        Mock Find-AgentCli { $console } -ParameterFilter { $Name -ceq 'fixture-exe' }
        Mock Find-AgentCli { $gui } -ParameterFilter { $Name -ceq 'fixture-winexe' }
        [IO.File]::WriteAllText("$gui.fail", '')
        { Confirm-AgentCli -ManifestPath $manifest -IncludeDesktop:$false } | Should -Throw '*fixture-winexe.exe --version*exit 29*fixture failure*'
    }

    It 'checks an application written by a stub installer to the fixture registry and preserves its entry on uninstall' {
        $registry = "Software\oh-my-devenv-agent-fixture-$([Guid]::NewGuid())"
        $record = Join-Path $TestDrive 'path-record.json'
        $fixtureBin = [IO.Directory]::CreateDirectory((Join-Path $TestDrive 'vendor bin')).FullName
        $launcher = Join-Path $fixtureBin 'fixture-core.cmd'
        $scriptShim = Join-Path $fixtureBin 'fixture-core.ps1'
        [IO.File]::WriteAllText($scriptShim, 'exit 99')
        $manifest = New-FixtureAgentManifest -Rows (Get-FixtureAgentRow)
        $originalPath = $env:PATH
        $originalRegistry = $env:OH_MY_DEVENV_WINDOWS_PATH_REGISTRY
        $env:OH_MY_DEVENV_WINDOWS_PATH_REGISTRY = $registry
        try {
            $managed = Join-Path $TestDrive 'managed'
            Add-ManagedUserPath -Entries @($managed) -RegistryPath $registry -StatePath $record -Notify {}
            $env:PATH = "$fixtureBin;$originalPath"
            Find-AgentCli -Name fixture-core | Should -BeNullOrEmpty
            { Confirm-AgentCli -IncludeDesktop:$false -ManifestPath $manifest } | Should -Throw '*fixture-core*not found*'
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
            Install-AgentCli -IncludeDesktop:$false -ManifestPath $manifest
            Should -Invoke Invoke-WebRequest -Times 1 -Exactly
            Find-AgentCli -Name fixture-core | Should -BeExactly $launcher
            Confirm-AgentCli -IncludeDesktop:$false -ManifestPath $manifest
            [IO.File]::WriteAllText($launcher, '@exit /b 29')
            { Confirm-AgentCli -IncludeDesktop:$false -ManifestPath $manifest } | Should -Throw "*$launcher --version*exit 29*"

            (Get-UserPathRemoval -RegistryPath $registry -StatePath $record).Entries | Should -BeExactly @($managed)
            Remove-ManagedUserPath -RegistryPath $registry -StatePath $record -Notify {}
            (Read-UserPath -RegistryPath $registry).Value | Should -BeExactly $fixtureBin
            [IO.File]::Exists($record) | Should -BeFalse
            [IO.File]::Exists($launcher) | Should -BeTrue
        } finally {
            $env:PATH = $originalPath
            $env:OH_MY_DEVENV_WINDOWS_PATH_REGISTRY = $originalRegistry
            [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($registry, $false)
        }
    }
}
