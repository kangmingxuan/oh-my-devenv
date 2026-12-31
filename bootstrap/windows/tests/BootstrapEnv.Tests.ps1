BeforeAll {
    . (Join-Path $PSScriptRoot '../bootstrap-env.ps1')
}

Describe 'Data-only bootstrap settings' {
    BeforeEach {
        $dataPath = Join-Path $TestDrive 'bootstrap.env'
        Remove-Item -LiteralPath $dataPath -ErrorAction SilentlyContinue
        $manifest = Join-Path $TestDrive 'bootstrap-env.tsv'
        [IO.File]::WriteAllText($manifest, "FIXTURE_URL`turl`tboth`nFIXTURE_PROXY`tgoproxy`tboth`nFIXTURE_UNIX`tflag`tunix`nFIXTURE_WINDOWS`tflag`twindows`n")
    }

    It 'accepts a UTF-8 BOM before the example comment, CRLF, and a final assignment without a line break' {
        $example = Get-Content -LiteralPath (Join-Path $PSScriptRoot '../../../docs/local-overlay-examples/bootstrap.env.example') -TotalCount 1
        [IO.File]::WriteAllText($dataPath, "$example`r`n`r`n `t# comment`r`nFIXTURE_URL=https://file.example.invalid:8443/a/b`r`nFIXTURE_WINDOWS=1",
            [Text.UTF8Encoding]::new($true))
        $values = Read-BootstrapEnvironment -Path $dataPath -Manifest $manifest
        $values.Count | Should -Be 2
        $values['FIXTURE_URL'] | Should -BeExactly 'https://file.example.invalid:8443/a/b'
        $values['FIXTURE_WINDOWS'] | Should -BeExactly '1'
    }

    It 'rejects invalid UTF-8 in a comment' {
        [IO.File]::WriteAllBytes($dataPath, [byte[]]@(35, 32, 255, 10))
        { Read-BootstrapEnvironment -Path $dataPath -Manifest $manifest } |
            Should -Throw '*Invalid UTF-8 in bootstrap.env*Save it as UTF-8*'
    }

    It 'accepts the literal port <Port>' -ForEach @(
        @{ Port = '1' }, @{ Port = '00080' }, @{ Port = '9999' }, @{ Port = '10000' }, @{ Port = '60000' },
        @{ Port = '65000' }, @{ Port = '65500' }, @{ Port = '65530' }, @{ Port = '65535' }
    ) {
        $url = "https://file.example.invalid:$Port"
        [IO.File]::WriteAllText($dataPath, "FIXTURE_URL=$url")
        (Read-BootstrapEnvironment -Path $dataPath -Manifest $manifest)['FIXTURE_URL'] | Should -BeExactly $url
    }

    It 'accepts the literal Go proxy list <Value>' -ForEach @(
        @{ Value = 'direct' }, @{ Value = 'off' },
        @{ Value = 'https://one.example.invalid:8443/,direct|off,https://two.example.invalid/a' }
    ) {
        [IO.File]::WriteAllText($dataPath, "FIXTURE_PROXY=$Value")
        (Read-BootstrapEnvironment -Path $dataPath -Manifest $manifest)['FIXTURE_PROXY'] | Should -BeExactly $Value
    }

    It 'rejects an invalid Go proxy list <Value>' -ForEach @(
        @{ Value = '' }, @{ Value = ',direct' }, @{ Value = 'off|' }, @{ Value = 'direct,,off' },
        @{ Value = 'direct|,off' }, @{ Value = 'direct, off' }, @{ Value = 'DIRECT' },
        @{ Value = 'direct,https://user@value-do-not-print.invalid' },
        @{ Value = 'off|https://value-do-not-print.invalid/?query' },
        @{ Value = 'https://value-do-not-print.invalid:65536,direct' },
        @{ Value = 'off,$value-do-not-print' }, @{ Value = 'direct|`value-do-not-print`' }
    ) {
        [IO.File]::WriteAllText($dataPath, "FIXTURE_PROXY=$Value")
        $message = try { Read-BootstrapEnvironment -Path $dataPath -Manifest $manifest | Out-Null; $null } catch { $_.Exception.Message }
        $message | Should -Match 'line 1 \(FIXTURE_PROXY\): expected a Go proxy list'
        $message | Should -Not -Match 'value-do-not-print'
    }

    It 'accepts an absent or empty file' {
        Remove-Item -LiteralPath $dataPath -ErrorAction SilentlyContinue
        (Read-BootstrapEnvironment -Path $dataPath -Manifest $manifest).Count | Should -Be 0
        [IO.File]::WriteAllText($dataPath, '')
        (Read-BootstrapEnvironment -Path $dataPath -Manifest $manifest).Count | Should -Be 0
    }

    It 'rejects a directory' {
        $directory = Join-Path $TestDrive 'not-a-file.env'
        [void][IO.Directory]::CreateDirectory($directory)
        { Read-BootstrapEnvironment -Path $directory -Manifest $manifest } | Should -Throw '*expected a regular file*Move it aside*'
    }

    It 'rejects a symbolic link and a dangling link' {
        $target = Join-Path $TestDrive 'settings-target'
        [IO.File]::WriteAllText($target, 'FIXTURE_WINDOWS=1')
        $null = [IO.File]::CreateSymbolicLink($dataPath, $target)
        { Read-BootstrapEnvironment -Path $dataPath -Manifest $manifest } | Should -Throw '*expected a regular file*'
        [IO.File]::Delete($target)
        { Read-BootstrapEnvironment -Path $dataPath -Manifest $manifest } | Should -Throw '*expected a regular file*'
    }

    It 'rejects <case> without exposing any values' -ForEach @(
        @{ Case = 'an unknown key'; Assignment = 'UNKNOWN=value-do-not-print'; Key = 'UNKNOWN'; Reason = 'unknown key' }
        @{ Case = 'a wrong-platform key'; Assignment = 'FIXTURE_UNIX=value-do-not-print'; Key = 'FIXTURE_UNIX'; Reason = 'key is unavailable on Windows' }
        @{ Case = 'a duplicate key'; Assignment = 'FIXTURE_WINDOWS=value-do-not-print'; Key = 'FIXTURE_WINDOWS'; Reason = 'duplicate key' }
        @{ Case = 'export'; Assignment = 'export FIXTURE_URL=value-do-not-print'; Key = 'FIXTURE_URL'; Reason = 'expected literal KEY=VALUE' }
        @{ Case = 'whitespace in the key'; Assignment = 'FIXTURE_URL =value-do-not-print'; Key = '<assignment>'; Reason = 'expected literal KEY=VALUE' }
        @{ Case = 'a malformed line'; Assignment = 'value-do-not-print'; Key = '<assignment>'; Reason = 'expected literal KEY=VALUE' }
        @{ Case = 'double quotes'; Assignment = 'FIXTURE_URL="https://value-do-not-print.invalid/"'; Key = 'FIXTURE_URL'; Reason = 'expected a literal HTTPS URL' }
        @{ Case = 'single quotes'; Assignment = "FIXTURE_URL='https://value-do-not-print.invalid/'"; Key = 'FIXTURE_URL'; Reason = 'expected a literal HTTPS URL' }
        @{ Case = 'dollar expansion'; Assignment = 'FIXTURE_URL=$value-do-not-print'; Key = 'FIXTURE_URL'; Reason = 'expected a literal HTTPS URL' }
        @{ Case = 'command expansion'; Assignment = 'FIXTURE_URL=$(value-do-not-print)'; Key = 'FIXTURE_URL'; Reason = 'expected a literal HTTPS URL' }
        @{ Case = 'backticks'; Assignment = 'FIXTURE_URL=`value-do-not-print`'; Key = 'FIXTURE_URL'; Reason = 'expected a literal HTTPS URL' }
        @{ Case = 'a NUL'; Assignment = "FIXTURE_URL=https://value-do-not-print.invalid/`0suffix"; Key = 'FIXTURE_URL'; Reason = 'expected literal KEY=VALUE' }
        @{ Case = 'HTTP'; Assignment = 'FIXTURE_URL=http://value-do-not-print.invalid'; Key = 'FIXTURE_URL'; Reason = 'expected a literal HTTPS URL' }
        @{ Case = 'userinfo'; Assignment = 'FIXTURE_URL=https://user@value-do-not-print.invalid'; Key = 'FIXTURE_URL'; Reason = 'expected a literal HTTPS URL' }
        @{ Case = 'whitespace'; Assignment = 'FIXTURE_URL=https://value-do-not-print.invalid/a b'; Key = 'FIXTURE_URL'; Reason = 'expected a literal HTTPS URL' }
        @{ Case = 'a fragment'; Assignment = 'FIXTURE_URL=https://value-do-not-print.invalid/#fragment'; Key = 'FIXTURE_URL'; Reason = 'expected a literal HTTPS URL' }
        @{ Case = 'a query'; Assignment = 'FIXTURE_URL=https://value-do-not-print.invalid/?query'; Key = 'FIXTURE_URL'; Reason = 'expected a literal HTTPS URL' }
        @{ Case = 'an empty domain label'; Assignment = 'FIXTURE_URL=https://value-do-not-print..invalid'; Key = 'FIXTURE_URL'; Reason = 'expected a literal HTTPS URL' }
        @{ Case = 'a malformed URL escape'; Assignment = 'FIXTURE_URL=https://value-do-not-print.invalid/%ZZ'; Key = 'FIXTURE_URL'; Reason = 'expected a literal HTTPS URL' }
        @{ Case = 'a missing port'; Assignment = 'FIXTURE_URL=https://value-do-not-print.invalid:'; Key = 'FIXTURE_URL'; Reason = 'expected a literal HTTPS URL' }
        @{ Case = 'port zero'; Assignment = 'FIXTURE_URL=https://value-do-not-print.invalid:0'; Key = 'FIXTURE_URL'; Reason = 'expected a literal HTTPS URL' }
        @{ Case = 'an out-of-range port'; Assignment = 'FIXTURE_URL=https://value-do-not-print.invalid:65536'; Key = 'FIXTURE_URL'; Reason = 'expected a literal HTTPS URL' }
        @{ Case = 'a signed port'; Assignment = 'FIXTURE_URL=https://value-do-not-print.invalid:+80'; Key = 'FIXTURE_URL'; Reason = 'expected a literal HTTPS URL' }
        @{ Case = 'a nondecimal port'; Assignment = 'FIXTURE_URL=https://value-do-not-print.invalid:abc'; Key = 'FIXTURE_URL'; Reason = 'expected a literal HTTPS URL' }
        @{ Case = 'an empty value'; Assignment = 'FIXTURE_URL='; Key = 'FIXTURE_URL'; Reason = 'expected a literal HTTPS URL' }
    ) {
        [IO.File]::WriteAllText($dataPath, "FIXTURE_WINDOWS=1`n$assignment`n")
        $message = try { Read-BootstrapEnvironment -Path $dataPath -Manifest $manifest | Out-Null; $null } catch { $_.Exception.Message }
        $message | Should -Match ([regex]::Escape("'$dataPath' on line 2 (${key}): $reason"))
        $message | Should -Match 'Edit the line or move the file aside before retrying\.'
        $message | Should -Not -Match 'value-do-not-print'
    }

    It 'rejects a flag value other than 1' {
        [IO.File]::WriteAllText($dataPath, 'FIXTURE_WINDOWS=0')
        { Read-BootstrapEnvironment -Path $dataPath -Manifest $manifest } | Should -Throw '*expected flag value 1*'
    }

    It 'rejects malformed or duplicate rules' -ForEach @(
        @{ Row = "BAD`tbogus`tboth" }
        @{ Row = "BAD`tflag`tbogus" }
        @{ Row = "FIXTURE_UNIX`tflag`tunix" }
        @{ Row = "BAD`tflag`tboth`textra" }
    ) {
        [IO.File]::WriteAllText($manifest, "FIXTURE_UNIX`tflag`tunix`n$row`n")
        [IO.File]::WriteAllText($dataPath, '')
        { Read-BootstrapEnvironment -Path $dataPath -Manifest $manifest } |
            Should -Throw '*Invalid or duplicate bootstrap environment rule*on line 2*'
    }

    It 'rejects a junction above valid bootstrap data before invoking the action' -Skip:(-not $IsWindows) {
        $destination = Join-Path $TestDrive 'linked-destination'
        $manifestPath = Join-Path $PSScriptRoot '../../manifests/local-overlays.tsv'
        $overlay = Get-BootstrapOverlay -Overlays @(Read-LocalOverlay -Manifest $manifestPath)
        $data = Join-Path $destination (Expand-LocalOverlayLocation -Location $overlay.Location)
        $link = Split-Path -Parent $data
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $link))
        $outside = [IO.Directory]::CreateDirectory((Join-Path $TestDrive 'bootstrap-target')).FullName
        $sentinel = Join-Path $TestDrive 'action-ran'
        $null = New-Item -ItemType Junction -Path $link -Target $outside
        try {
            [IO.File]::WriteAllText($data, '# Valid settings')
            { Invoke-WithBootstrapEnvironment -Destination $destination -Action { [IO.File]::WriteAllText($sentinel, 'ran') } } |
                Should -Throw "*regular directory at '$link'*Move it aside*"
            $sentinel | Should -Not -Exist
        } finally { [IO.Directory]::Delete($link) }
    }

    It 'validates the whole file before applying any values and restores its process settings on exit' {
        $manifests = Join-Path $PSScriptRoot '../../manifests'
        $destination = Join-Path $TestDrive 'destination'
        $overlay = Read-LocalOverlay -Manifest (Join-Path $manifests 'local-overlays.tsv') |
            Where-Object { $_.Id -ceq 'bootstrap_env' }
        $data = Join-Path $destination (Expand-LocalOverlayLocation -Location $overlay.Location)
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $data))
        $rule = [IO.File]::ReadAllLines((Join-Path $manifests 'bootstrap-env.tsv')) |
            Where-Object { $_ -cmatch '\A[A-Z_][A-Z0-9_]*\t[^\t]+\t(windows|both)\z' } | Select-Object -First 1
        $name, $kind = $rule.Split("`t", 3)[0..1]
        $fileValue = if ($kind -ceq 'flag') { '1' } else { 'https://file.example.invalid/' }
        $old = [Environment]::GetEnvironmentVariable($name, 'Process')
        try {
            Set-Item -LiteralPath "Env:$name" -Value 'process'
            [IO.File]::WriteAllText($data, "$name=$fileValue`n$name=`n")
            { Invoke-WithBootstrapEnvironment -Destination $destination -Action { throw 'Action ran' } } |
                Should -Throw '*duplicate key*'
            [Environment]::GetEnvironmentVariable($name, 'Process') | Should -BeExactly 'process'
            [IO.File]::WriteAllText($data, "$name=$fileValue`nmalformed assignment`n")
            { Invoke-WithBootstrapEnvironment -Destination $destination -Action { throw 'Action ran' } } |
                Should -Throw '*line 2*expected literal KEY=VALUE*'
            [Environment]::GetEnvironmentVariable($name, 'Process') | Should -BeExactly 'process'
            [IO.File]::WriteAllText($data, "$name=$fileValue`n")
            (Invoke-WithBootstrapEnvironment -Destination $destination -Action { [Environment]::GetEnvironmentVariable($name, 'Process') }) |
                Should -BeExactly $fileValue
            { Invoke-WithBootstrapEnvironment -Destination $destination -Action { throw 'Action failed' } } |
                Should -Throw '*Action failed*'
            [Environment]::GetEnvironmentVariable($name, 'Process') | Should -BeExactly 'process'
            Set-Item -LiteralPath "Env:$name" -Value $null
            Invoke-WithBootstrapEnvironment -Destination $destination -Action { }
            $null -eq [Environment]::GetEnvironmentVariable($name, 'Process') | Should -BeTrue
        } finally { Set-Item -LiteralPath "Env:$name" -Value $old }
    }
}

Describe 'Rendered Windows bootstrap hooks' {
    BeforeAll {
        $repository = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
        $fixture = Join-Path $TestDrive 'hooks'
        $source = Join-Path $fixture 'source'
        $destination = Join-Path $fixture 'alternate destination'
        $hookDir = Join-Path $source '.chezmoiscripts'
        $helpers = Join-Path $source 'bootstrap/windows'
        $manifests = Join-Path $source 'bootstrap/manifests'
        $miseConfigDir = Join-Path $source 'dot_config/mise'
        New-Item -ItemType Directory -Path $hookDir, $helpers, $destination, $miseConfigDir -Force | Out-Null
        Copy-Item -LiteralPath (Join-Path $repository '.chezmoitemplates') -Destination $source -Recurse
        Copy-Item -LiteralPath (Join-Path $repository 'dot_config/mise/config.toml.tmpl') -Destination $miseConfigDir
        $environmentDir = Join-Path $source 'dot_config/oh-my-devenv/powershell'
        [void][IO.Directory]::CreateDirectory($environmentDir)
        Copy-Item -LiteralPath (Join-Path $repository 'dot_config/oh-my-devenv/powershell/environment.ps1') -Destination $environmentDir
        Copy-Item -LiteralPath (Join-Path $repository 'bootstrap/manifests') -Destination (Split-Path $manifests) -Recurse
        foreach ($name in @('bootstrap-env', 'backup', 'local-overlays', 'desktop', 'stack-selection', 'ecosystem', 'mise', 'install-uv-tools', 'install-go-tools')) {
            Copy-Item -LiteralPath (Join-Path $repository "bootstrap/windows/$name.ps1") -Destination $helpers
        }
        Copy-Item -LiteralPath (Join-Path $repository '.chezmoiscripts/run_before_00-banner.ps1.tmpl') -Destination $hookDir
        [IO.File]::WriteAllLines((Join-Path $source '.chezmoiignore'), @('.config', '.config/**', 'bootstrap', 'bootstrap/**'))
        [IO.File]::WriteAllText((Join-Path $source 'dot_bootstrap-write-sentinel'), 'sentinel')

        $overlay = Read-LocalOverlay -Manifest (Join-Path $manifests 'local-overlays.tsv') |
            Where-Object { $_.Id -ceq 'bootstrap_env' }
        $data = Join-Path $destination (Expand-LocalOverlayLocation -Location $overlay.Location)
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $data))
        [IO.File]::WriteAllText((Join-Path $manifests 'bootstrap-env.tsv'),
            "DOTFILES_GITHUB_BASE_URL`turl`tboth`nUV_INDEX_URL`turl`tboth`n")

        # Stub native setup and downloads. Keep the real environment loader and URI resolver.
        @'
function Update-HookPath { param([switch]$Managed, [switch]$Go) }
function Write-StartupBanner { param([string]$Platform) }
function Write-LogPhase { param([string]$Message) }
function Write-LogPhaseDone {}
function Write-BootstrapFailure { param($Failure) [Console]::Error.WriteLine($Failure.Exception.Message) }
function Get-BootstrapExitCode { param($Failure) return 1 }
'@ | Set-Content -LiteralPath (Join-Path $helpers 'common.ps1')
        'function Confirm-GitVersion {}' | Set-Content -LiteralPath (Join-Path $helpers 'git-version.ps1')
        'function Confirm-WindowsPrerequisite {}' | Set-Content -LiteralPath (Join-Path $helpers 'preflight.ps1')
        'function Install-WinGetPackage { param([string]$ManifestPath) }' |
            Set-Content -LiteralPath (Join-Path $helpers 'system-packages.ps1')
        @'

function Get-DesktopLocalData { param([string]$Destination) Join-Path $Destination 'AppData/Local' }
function Install-DesktopFont {
    param([hashtable]$Manifest, [string]$FontDirectory, [string]$RegistryPath, [string]$StatePath)
    (Get-DesktopFontDownloadUri -DefaultUri $Manifest.Url).AbsoluteUri
}
'@ | Add-Content -LiteralPath (Join-Path $helpers 'desktop.ps1')
        @'
function Install-UvTool {
    param([string]$ManifestPath, [string[]]$EnabledStacks)
    & (Join-Path $PSHOME 'pwsh.exe') -NoProfile -NonInteractive -Command '$env:UV_INDEX_URL'
    if ($LASTEXITCODE -ne 0) { throw "uv fixture child exited with code $LASTEXITCODE." }
}
'@ | Set-Content -LiteralPath (Join-Path $helpers 'install-uv-tools.ps1')

        $stacks = @{}
        foreach ($line in [IO.File]::ReadLines((Join-Path $manifests 'stacks.txt'))) {
            if ($line -cmatch '^([a-z][a-z0-9-]*)\t') { $stacks[$Matches[1]] = $false }
        }
        $config = Join-Path $fixture 'chezmoi.json'
        @{
            data = @{ desktopBaseline = $false; stacks = $stacks }
            interpreters = @{ ps1 = @{ command = (Join-Path $PSHOME 'pwsh.exe'); args = @('-NoProfile', '-NonInteractive', '-File') } }
        } |
            ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $config
        $chezmoi = (Get-Command chezmoi -CommandType Application | Select-Object -First 1).Source
        $chezmoiArgs = @("--config=$config", "--source=$source", "--destination=$destination",
            "--persistent-state=$(Join-Path $fixture 'state.boltdb')", "--cache=$(Join-Path $fixture 'cache')")

        function Invoke-RenderedBootstrapHook {
            param([string]$Template)
            $overrideData = '{"desktopBaseline":true}'
            $rendered = & $chezmoi @chezmoiArgs --override-data $overrideData execute-template --file (Join-Path $repository ".chezmoiscripts/$Template.tmpl")
            if ($LASTEXITCODE -ne 0) { throw "Rendering $Template failed with exit code $LASTEXITCODE." }
            $hook = Join-Path $fixture $Template
            [IO.File]::WriteAllLines($hook, [string[]]$rendered)
            & (Join-Path $PSHOME 'pwsh.exe') -NoProfile -NonInteractive -File $hook
            if ($LASTEXITCODE -ne 0) { throw "$Template exited with code $LASTEXITCODE." }
        }
    }

    It 'rejects a malformed file in Hook 00 before chezmoi writes a managed file' {
        $sentinel = Join-Path $destination '.bootstrap-write-sentinel'
        [IO.File]::WriteAllText($data, 'malformed assignment')
        $output = & $chezmoi @chezmoiArgs apply --force 2>&1 | Out-String
        $LASTEXITCODE | Should -Not -Be 0
        $output | Should -Match ([regex]::Escape("'$data' on line 1"))
        Test-Path -LiteralPath $sentinel | Should -BeFalse
        [IO.File]::WriteAllText($data, '# Valid settings')
        & $chezmoi @chezmoiArgs apply --force 2>&1 | Out-Null
        $LASTEXITCODE | Should -Be 0
        [IO.File]::ReadAllText($sentinel) | Should -BeExactly 'sentinel'
    }

    It 'passes the file mirror to the font URI resolver in Hook 22' {
        $fileBase = 'https://file.example.invalid:8443/github'
        [IO.File]::WriteAllText($data, "DOTFILES_GITHUB_BASE_URL=$fileBase///")
        $oldBase = $env:DOTFILES_GITHUB_BASE_URL
        $oldOverride = $env:DOTFILES_MAPLE_MONO_URL
        try {
            $env:DOTFILES_GITHUB_BASE_URL = 'https://process.example.invalid'
            $env:DOTFILES_MAPLE_MONO_URL = $null
            . (Join-Path $repository 'bootstrap/windows/desktop.ps1')
            $font = Read-DesktopFontManifest -Path (Join-Path $manifests 'desktop/maple-mono-nf-cn.env')
            (Invoke-RenderedBootstrapHook 'run_onchange_after_22-install-desktop-assets.ps1') |
                Should -BeExactly ($fileBase + $font.Url.AbsolutePath)
        } finally {
            $env:DOTFILES_GITHUB_BASE_URL = $oldBase
            $env:DOTFILES_MAPLE_MONO_URL = $oldOverride
        }
    }

    It 'passes the file index to the uv child process in Hook 50' {
        $fileIndex = 'https://file.example.invalid:8443/simple'
        [IO.File]::WriteAllText($data, "UV_INDEX_URL=$fileIndex")
        $old = $env:UV_INDEX_URL
        try {
            $env:UV_INDEX_URL = 'https://process.example.invalid/simple'
            (Invoke-RenderedBootstrapHook 'run_onchange_after_50-sync-ecosystem-tools.ps1') | Should -BeExactly $fileIndex
        } finally { $env:UV_INDEX_URL = $old }
    }
}

Describe 'Go repair bootstrap settings' -Skip:(-not $IsWindows) {
    It 'forwards the overlay GOPROXY to go install while clearing GOROOT' {
        $helpers = Join-Path $PSScriptRoot '..'
        . (Join-Path $helpers 'common.ps1')
        $fixture = [IO.Directory]::CreateDirectory((Join-Path $TestDrive 'go repair')).FullName
        $bin = [IO.Directory]::CreateDirectory((Join-Path $fixture 'bin')).FullName
        $destination = Join-Path $fixture 'destination'
        $overlay = Read-LocalOverlay -Manifest (Join-Path $helpers '../manifests/local-overlays.tsv') |
            Where-Object { $_.Id -ceq 'bootstrap_env' }
        $data = Join-Path $destination (Expand-LocalOverlayLocation -Location $overlay.Location)
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $data))
        $proxy = 'https://go.example.invalid/proxy,direct'
        [IO.File]::WriteAllText($data, "GOPROXY=$proxy`n")
        $manifest = Join-Path $fixture 'go-tools.txt'
        $spec = 'example.invalid/tools/fixture-go@v1.2.3'
        [IO.File]::WriteAllText($manifest, "$spec`n")

        $stubSource = Join-Path $bin 'go-proxy.cs'
        $stub = Join-Path $bin 'mise.exe'
        [IO.File]::WriteAllText($stubSource, @'
using System;
using System.IO;

class GoProxyStub {
    static int Main(string[] args) {
        string executable = Environment.GetCommandLineArgs()[0];
        if (Path.GetFileNameWithoutExtension(executable) == "mise") {
            if (String.Join("|", args) != "which|go") return 91;
            Console.WriteLine(Path.Combine(Path.GetDirectoryName(Path.GetFullPath(executable)), "go.exe"));
            return 0;
        }
        switch (String.Join("|", args)) {
            case "env|GOARCH": Console.WriteLine("amd64"); return 0;
            case "env|GOVERSION": Console.WriteLine("go1.24.0"); return 0;
            case "env|GOBIN": Console.WriteLine(Environment.GetEnvironmentVariable("GOBIN")); return 0;
            case "install|example.invalid/tools/fixture-go@v1.2.3":
                File.AppendAllText(Environment.GetEnvironmentVariable("FIXTURE_GO_PROXY_LOG"),
                    (Environment.GetEnvironmentVariable("GOPROXY") ?? "<unset>") + "|" +
                    (Environment.GetEnvironmentVariable("GOROOT") ?? "<unset>") + "\n");
                return 0;
        }
        return 92;
    }
}
'@)
        $compiler = Join-Path $env:WINDIR 'Microsoft.NET/Framework64/v4.0.30319/csc.exe'
        $null = Invoke-NativeCommand -Executable $compiler -Arguments @('/nologo', "/out:$stub", $stubSource)
        Copy-Item -LiteralPath $stub -Destination (Join-Path $bin 'go.exe')
        $log = Join-Path $fixture 'go-install.log'
        $environment = @{
            PATH = "$bin;$env:PATH"
            USERPROFILE = $destination
            GOBIN = Join-Path $fixture 'go-bin'
            GOPROXY = 'off'
            GOROOT = Join-Path $fixture 'foreign-go'
            FIXTURE_GO_PROXY_LOG = $log
        }
        $result = Invoke-NativeCommand -Executable (Join-Path $PSHOME 'pwsh.exe') -TimeoutSeconds 30 -Environment $environment -Arguments @(
            '-NoProfile', '-NonInteractive', '-File', (Join-Path $helpers 'install-go-tools.ps1')
            '-Destination', $destination, '-ManifestPath', $manifest
        )
        $result.ExitCode | Should -Be 0
        $result.Stdout | Should -Match ([regex]::Escape("Installing $spec"))
        [IO.File]::ReadAllText($log) | Should -BeExactly "$proxy|<unset>`n"
    }
}
