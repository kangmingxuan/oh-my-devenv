[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '',
    Justification = 'Pester shares fixture variables between setup and tests.')]
param()

Describe 'Bootstrap preset reader' {
    BeforeAll {
        $bootstrap = Join-Path $TestDrive 'bootstrap'
        $windows = (New-Item -ItemType Directory -Path (Join-Path $bootstrap 'windows')).FullName
        $manifests = (New-Item -ItemType Directory -Path (Join-Path $bootstrap 'manifests')).FullName
        $source = Join-Path $PSScriptRoot '../..'
        Copy-Item (Join-Path $source 'windows/stack-selection.ps1') $windows
        Copy-Item (Join-Path $source 'windows/presets.ps1') $windows
        $stackPath = Join-Path $manifests 'stacks.txt'
        $presetPath = Join-Path $manifests 'presets.tsv'
        Copy-Item (Join-Path $source 'manifests/stacks.txt') $stackPath
        Copy-Item (Join-Path $source 'manifests/presets.tsv') $presetPath
        . (Join-Path $windows 'stack-selection.ps1')
        . (Join-Path $windows 'presets.ps1')
    }
    BeforeEach {
        Copy-Item (Join-Path $source 'manifests/stacks.txt') $stackPath -Force
        Copy-Item (Join-Path $source 'manifests/presets.tsv') $presetPath -Force
    }
    It 'produces answers for every manifest preset and exact stack prompts' {
        $rows = @([IO.File]::ReadAllLines($presetPath) | Where-Object { $_ -and -not $_.StartsWith('#') } | Select-Object -Skip 1)
        $stackPrompts = @([IO.File]::ReadAllLines($stackPath) | ForEach-Object { $_.Split("`t")[1] })
        foreach ($row in $rows) {
            $fields = $row.Split("`t")
            $expected = @("Install desktop baseline=$($fields[1])")
            for ($i = 0; $i -lt $stackPrompts.Count; $i++) { $expected += "$($stackPrompts[$i])=$($fields[$i + 2])" }
            Get-PresetAnswer $fields[0] | Should -BeExactly ($expected -join ',')
        }
    }
    It 'preserves each value of a mixed synthetic preset' {
        $names = @('fixture-go', 'fixture-node', 'fixture-other')
        $prompts = @('Install fixture Go', 'Install fixture Node', 'Install fixture other')
        $stackRows = for ($i = 0; $i -lt $names.Count; $i++) { "$($names[$i])`t$($prompts[$i])" }
        [IO.File]::WriteAllText($stackPath, (($stackRows -join "`n") + "`n"))
        [IO.File]::WriteAllText($presetPath, "preset`tdesktopBaseline`t$($names -join "`t")`nfixture`ttrue`tfalse`ttrue`tfalse`n")
        Get-PresetAnswer 'fixture' | Should -BeExactly 'Install desktop baseline=true,Install fixture Go=false,Install fixture Node=true,Install fixture other=false'
    }
    It 'produces only the desktop answer for an empty stack inventory' {
        [IO.File]::WriteAllText($stackPath, '')
        [IO.File]::WriteAllText($presetPath, "preset`tdesktopBaseline`nfixture`tfalse`n")
        Get-PresetAnswer 'fixture' | Should -BeExactly 'Install desktop baseline=false'
    }
    It 'rejects an unknown preset' {
        { Get-PresetAnswer 'invalid-preset' } | Should -Throw '*Unknown preset*Valid presets*'
    }
    It 'matches the desktop prompt in the init template' {
        $template = [IO.File]::ReadAllText((Join-Path $source '../.chezmoi.toml.tmpl'))
        $match = [regex]::Match($template, '\$desktopPrompt := "([^"]+)"')
        $match.Success | Should -BeTrue
        $row = @([IO.File]::ReadAllLines($presetPath) | Where-Object { $_ -and -not $_.StartsWith('#') } | Select-Object -Skip 1)[0]
        (Get-PresetAnswer ($row.Split("`t")[0])).Split('=')[0] | Should -BeExactly $match.Groups[1].Value
    }
    It 'rejects <Drift> inventory drift' -ForEach @(
        @{ Drift = 'added' }, @{ Drift = 'removed' }, @{ Drift = 'reordered' }
    ) {
        $rows = @([IO.File]::ReadAllLines($stackPath))
        switch ($Drift) {
            'added' { $rows += "fixture-stack`tInstall fixture stack" }
            'removed' { $rows = $rows[0..($rows.Count - 2)] }
            'reordered' { $rows = @($rows[1], $rows[0]) + $rows[2..($rows.Count - 1)] }
        }
        [IO.File]::WriteAllText($stackPath, (($rows -join "`n") + "`n"))
        { Get-PresetAnswer 'invalid-preset' } | Should -Throw '*header*'
    }
    It 'rejects <Invalid> data' -ForEach @(
        @{ Invalid = 'CR' }, @{ Invalid = 'NUL' }, @{ Invalid = 'blank' },
        @{ Invalid = 'duplicate' }, @{ Invalid = 'boolean' },
        @{ Invalid = 'width' }, @{ Invalid = 'id' }
    ) {
        $firstRow = @([IO.File]::ReadAllLines($presetPath) | Where-Object { $_ -and -not $_.StartsWith('#') } | Select-Object -Skip 1)[0]
        $suffix = switch ($Invalid) {
            'CR' { "`r`n" }
            'NUL' { "`0" }
            'blank' { "`n" }
            'duplicate' { "$firstRow`n" }
            'boolean' { ($firstRow -creplace '^[^\t]+\t(true|false)', "fixture`tmaybe") + "`n" }
            'width' { "fixture`tfalse`n" }
            'id' { ($firstRow -creplace '^[^\t]+', 'INVALID') + "`n" }
        }
        [IO.File]::AppendAllText($presetPath, $Suffix)
        $manifestSuffix = "*$([IO.Path]::DirectorySeparatorChar)$([IO.Path]::GetFileName($presetPath))"
        $expectedError = switch ($Invalid) {
            { $_ -in 'CR', 'NUL' } { "${manifestSuffix}: NUL or CR is not allowed." }
            { $_ -in 'blank', 'duplicate', 'width', 'id' } { "${manifestSuffix}: invalid or duplicate preset or wrong column count." }
            'boolean' { "${manifestSuffix}: invalid boolean in fixture." }
        }
        try { Get-PresetAnswer 'invalid-preset'; throw 'Expected invalid data to fail.' }
        catch { $_.Exception.Message | Should -BeLikeExactly $expectedError }
    }
}

Describe 'Bootstrap inventory references' {
    BeforeAll {
        $root = Join-Path $PSScriptRoot '../../..'
        $windows = Join-Path $root 'bootstrap/windows'
        $manifests = Join-Path $root 'bootstrap/manifests'
        . (Join-Path $windows 'local-overlays.ps1')
    }

    It 'uses the manifest Git package and scope before checkout and in both READMEs' {
        $installer = [IO.File]::ReadAllText((Join-Path $root 'bootstrap/install.ps1'))
        $gitBranch = 'if \(\$tool -eq ''git''\) \{ '
        $package = [regex]::Match($installer, ('\$package = ' + $gitBranch + '''([^'']+)'''))
        $scope = [regex]::Match($installer, ($gitBranch + '\$installArgs \+= @\(''--scope'', ''([^'']+)''\)'))
        $package.Success | Should -BeTrue
        $scope.Success | Should -BeTrue
        $installer.Contains('''--id'', $package,') | Should -BeTrue
        $manifest = Get-Content -LiteralPath (Join-Path $manifests 'system/winget-packages.json') -Raw | ConvertFrom-Json
        $git = @($manifest.Sources[0].Packages | Where-Object { $_.PackageIdentifier -ceq $package.Groups[1].Value })
        $git.Count | Should -Be 1
        $scope.Groups[1].Value | Should -BeExactly $git[0].Scope
        $command = "winget install --id $($git[0].PackageIdentifier) --exact --source winget --scope $($git[0].Scope)"
        foreach ($readme in 'README.md', 'README.zh.md') {
            $lines = [IO.File]::ReadAllLines((Join-Path $root $readme))
            ($lines -ccontains $command) | Should -BeTrue -Because "$readme must match the WinGet manifest"
        }
    }

    It 'references existing Windows overlay slots in both adapters and the bootstrap loader' {
        $overlays = Read-LocalOverlay -Manifest (Join-Path $manifests 'local-overlays.tsv')
        $ids = [string[]]@($overlays | Where-Object { $_.Platform -cin 'both', 'windows' } | ForEach-Object { $_.Id })
        $sites = @{
            'omd.ps1' = '\$Id -ceq ''([^'']+)'''
            'local-overlays.ps1' = '\$Id -cne ''([^'']+)'''
            'bootstrap-env.ps1' = 'Where-Object Id -CEQ ''([^'']+)'''
        }
        foreach ($site in $sites.Keys) {
            $text = [IO.File]::ReadAllText((Join-Path $windows $site))
            $references = [regex]::Matches($text, $sites[$site])
            $references.Count | Should -BeGreaterThan 0
            foreach ($reference in $references) {
                $id = $reference.Groups[1].Value
                ($ids -ccontains $id) | Should -BeTrue -Because "$site references overlay '$id'"
            }
        }
    }
}

Describe 'Bootstrap installer argument validation' {
    BeforeAll { $installer = Join-Path $PSScriptRoot '../../install.ps1' }
    It 'rejects <Arguments> before preflight' -ForEach @(
        @{ Arguments = @('-Unknown'); Diagnostic = 'Unknown option.' }
        @{ Arguments = @('-Preset'); Diagnostic = 'Missing or invalid value for -Preset' }
        @{ Arguments = @('-Branch', 'bad..branch'); Diagnostic = 'Invalid branch: bad..branch' }
        @{ Arguments = @('-Repo', 'https://user@example.com/repo'); Diagnostic = 'Invalid repository URL.' }
        @{ Arguments = @('-Branch', 'HEAD'); Diagnostic = 'Invalid branch: HEAD' }
        @{ Arguments = @('-Branch', '/fixture'); Diagnostic = 'Invalid branch: /fixture' }
        @{ Arguments = @('-DryRun', '-DryRun'); Diagnostic = 'Duplicate option: -DryRun' }
        @{ Arguments = @('-Help', '-Unknown'); Diagnostic = 'Unknown option.' }
        @{ Arguments = @('-Repo', 'git@example.invalid:../evil.git'); Diagnostic = 'Invalid repository path.' }
        @{ Arguments = @('-Repo', "https://example.invalid/repo`n"); Diagnostic = 'Invalid repository URL.' }
    ) {
        $output = & pwsh -NoProfile -NonInteractive -File $installer @Arguments 2>&1 | Out-String
        $LASTEXITCODE | Should -Be 2
        $output | Should -Match ([regex]::Escape($Diagnostic))
    }
    It 'rejects <Character> in <Option> before preflight' -ForEach @(
        @{ Option = '-Name'; Character = 'a comma'; Value = 'one,two' }
        @{ Option = '-Name'; Character = 'a line break'; Value = "one`ntwo" }
        @{ Option = '-Email'; Character = 'a comma'; Value = 'one,two' }
        @{ Option = '-Email'; Character = 'a line break'; Value = "one`ntwo" }
    ) {
        $output = & pwsh -NoProfile -NonInteractive -File $installer $Option $Value 2>&1 | Out-String
        $LASTEXITCODE | Should -Be 2
        $output | Should -Match 'Name and email cannot contain commas or line breaks\.'
        $output | Should -Not -Match 'Missing bootstrap tools'
    }
    It 'does not echo rejected URL credentials' {
        $output = & pwsh -NoProfile -File $installer -Repo 'https://user:secret@example.invalid/repo' 2>&1 | Out-String
        $LASTEXITCODE | Should -Be 2
        $output | Should -Not -Match 'secret'
    }
}

Describe 'Bootstrap from Windows PowerShell' {
    BeforeAll {
        . (Join-Path $PSScriptRoot '../common.ps1')
        $installer = Join-Path $PSScriptRoot '../../install.ps1'
        $legacyShell = Join-Path $env:SystemRoot 'System32/WindowsPowerShell/v1.0/powershell.exe'
        $fixture = (New-Item -ItemType Directory -Path (Join-Path $TestDrive 'legacy')).FullName
        $wingetStub = Join-Path $fixture 'winget.cmd'
        $wingetLog = Join-Path $fixture 'winget.log'
        $chezmoiStub = Join-Path $fixture 'chezmoi.cmd'
        $isolated = @{
            PATH = $fixture
            ProgramFiles = $fixture
            ProgramW6432 = $fixture
            LOCALAPPDATA = $fixture
            PSModulePath = $null
        }

        function Invoke-LegacyInstaller([string[]]$InstallerArguments = @()) {
            $arguments = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $installer)
            Invoke-NativeCommand -Executable $legacyShell -Arguments ($arguments + $InstallerArguments) `
                -AllowFailure -Environment $isolated
        }
    }
    AfterEach {
        Remove-Item -LiteralPath $wingetStub, $wingetLog, $chezmoiStub -ErrorAction SilentlyContinue
    }
    It 'parses the entire ASCII installer and shows help without prerequisites' {
        $content = [Text.Encoding]::GetEncoding(28591).GetString([IO.File]::ReadAllBytes($installer))
        $content | Should -Not -Match '[^\x00-\x7F]'
        $result = Invoke-LegacyInstaller '-hElP'
        $result.ExitCode | Should -Be 0
        $result.Stdout | Should -Match 'Usage: bootstrap/install.ps1'
    }
    It 'explains how to get WinGet when no supported pwsh is available' {
        $result = Invoke-LegacyInstaller '-DryRun'
        $result.ExitCode | Should -Be 1
        $result.Stderr | Should -Match 'WinGet is required to install PowerShell'
    }
    It 'previews PowerShell installation without invoking WinGet' {
        '@echo called > "%~dp0winget.log"' | Set-Content -LiteralPath $wingetStub -Encoding Ascii
        $result = Invoke-LegacyInstaller @('-dRyRuN', '-Branch', 'fixture-branch')
        $result.ExitCode | Should -Be 0
        $result.Stdout | Should -Match 'Platform: Windows; package manager: winget'
        $result.Stdout | Should -Match 'Missing bootstrap tools: pwsh'
        $result.Stdout | Should -Match 'Branch: fixture-branch'
        $result.Stdout | Should -Match 'Planned: winget install --id Microsoft.PowerShell --exact --source winget'
        $result.Stdout | Should -Match 're-run installer under pwsh'
        Test-Path -LiteralPath $wingetLog | Should -BeFalse
    }
    It 'stops when WinGet cannot install PowerShell' {
        @'
@echo off
echo %*>"%~dp0winget.log"
exit /b 42
'@ | Set-Content -LiteralPath $wingetStub -Encoding Ascii
        $result = Invoke-LegacyInstaller
        $result.ExitCode | Should -Be 1
        $result.Stderr | Should -Match 'failed with exit code 42'
        (Get-Content -LiteralPath $wingetLog) | Should -BeExactly 'install --id Microsoft.PowerShell --exact --source winget --accept-package-agreements --accept-source-agreements --disable-interactivity'
    }
    It 'rejects a preset with saved choices before WinGet in <Mode> mode' -ForEach @(
        @{ Mode = 'install'; ModeArguments = @() }, @{ Mode = 'preview'; ModeArguments = @('-DryRun') }
    ) {
        '@echo called > "%~dp0winget.log"' | Set-Content -LiteralPath $wingetStub -Encoding Ascii
        '@echo %~dp0chezmoi.toml' | Set-Content -LiteralPath $chezmoiStub -Encoding Ascii
        $config = Join-Path $fixture 'chezmoi.toml'
        [IO.File]::WriteAllText($config, '[data]')
        $result = Invoke-LegacyInstaller (@('-Preset', 'fixture') + $ModeArguments)
        $result.ExitCode | Should -Be 1
        $result.Stderr | Should -MatchExactly "'-Preset' seeds first-time initialization only"
        Test-Path -LiteralPath $wingetLog | Should -BeFalse
        [IO.File]::ReadAllText($config) | Should -BeExactly '[data]'
    }
    It 'stops before WinGet when chezmoi cannot resolve the configuration' {
        '@echo called > "%~dp0winget.log"' | Set-Content -LiteralPath $wingetStub -Encoding Ascii
        '@exit /b 42' | Set-Content -LiteralPath $chezmoiStub -Encoding Ascii
        $result = Invoke-LegacyInstaller @('-Preset', 'fixture')
        $result.ExitCode | Should -Be 1
        $result.Stderr | Should -Match 'Could not resolve chezmoi configuration'
        Test-Path -LiteralPath $wingetLog | Should -BeFalse
    }
    It 'prepends pwsh discovered under ProgramFiles and hands off with zero arguments' {
        $programFiles = (New-Item -ItemType Directory -Path (Join-Path $fixture 'Program Files')).FullName
        $powerShellRoot = (New-Item -ItemType Directory -Path (Join-Path $programFiles 'PowerShell')).FullName
        $pwshDirectory = Join-Path $powerShellRoot '7'
        $null = New-Item -ItemType Junction -Path $pwshDirectory -Target $PSHOME
        $pathLog = Join-Path $fixture 'path.log'
        '@exit /b 0' | Set-Content -LiteralPath $wingetStub, (Join-Path $fixture 'git.cmd'), (Join-Path $fixture 'ssh.cmd') -Encoding Ascii
        @'
@echo off
set Path > "%~dp0path.log"
exit /b 42
'@ | Set-Content -LiteralPath $chezmoiStub -Encoding Ascii
        try {
            $environment = $isolated.Clone()
            $environment.ProgramFiles = $programFiles
            $result = Invoke-NativeCommand -Executable $legacyShell -AllowFailure -Environment $environment -Arguments @(
                '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $installer
            )
            $result.ExitCode | Should -Be 1
            $result.Stderr | Should -Match 'Could not resolve chezmoi source'
            $record = Get-Content -LiteralPath $pathLog | Where-Object { $_ -match '^Path=' }
            $entries = ($record -ireplace '^Path=', '') -split [IO.Path]::PathSeparator
            $entries[0] | Should -Be $PSHOME
            $entries[1] | Should -Be $fixture
        } finally {
            Remove-Item -LiteralPath $pwshDirectory, (Join-Path $fixture 'git.cmd'), (Join-Path $fixture 'ssh.cmd')
        }
    }
}

Describe 'Bootstrap installer with a disposable checkout' {
    BeforeAll {
        . (Join-Path $PSScriptRoot '../common.ps1')
        $installer = Join-Path $PSScriptRoot '../../install.ps1'
        $legacyShell = Join-Path $env:SystemRoot 'System32/WindowsPowerShell/v1.0/powershell.exe'
        $repository = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
        $fixture = Join-Path $TestDrive 'installer'
        $bin = Join-Path $fixture 'bin'
        $homeDir = Join-Path $fixture 'home'
        $destination = Join-Path $fixture 'alternate destination'
        $snapshot = Join-Path $fixture 'snapshot'
        $remote = Join-Path $fixture 'remote.git'
        $initLog = Join-Path $fixture 'init.log'
        $branch = 'fixture-bootstrap'
        $headless = 'fixture-headless'
        $desktop = 'fixture-desktop'
        New-Item -ItemType Directory -Path $bin, $homeDir -Force | Out-Null
        & git clone --quiet $repository $snapshot
        if ($LASTEXITCODE -ne 0) { throw 'Could not create the source fixture.' }
        & git -C $snapshot switch -q -c $branch
        if ($LASTEXITCODE -ne 0) { throw 'Could not create the fixture branch.' }
        $table = Join-Path $snapshot 'bootstrap/manifests/presets.tsv'
        $header = Get-Content -LiteralPath $table | Where-Object { $_.StartsWith("preset`t") } | Select-Object -First 1
        $answers = "`tfalse" * ($header.Split("`t").Count - 1)
        $desktopAnswers = "`ttrue" + ("`tfalse" * ($header.Split("`t").Count - 2))
        [IO.File]::WriteAllText($table, "$header`n$headless$answers`n$desktop$desktopAnswers`n")
        & git -C $snapshot add -- bootstrap/manifests/presets.tsv
        if ($LASTEXITCODE -ne 0) { throw 'Could not stage the fixture preset.' }
        & git -C $snapshot -c 'user.name=Smoke Fixture' -c user.email=fixture@example.invalid -c commit.gpgsign=false -c core.hooksPath=NUL commit -qm 'test: seed a headless fixture preset'
        if ($LASTEXITCODE -ne 0) { throw 'Could not commit the fixture preset.' }
        & git clone --bare --quiet $snapshot $remote
        if ($LASTEXITCODE -ne 0) { throw 'Could not create the bare Git fixture.' }
        @'
@echo off
rem cmd splits an unquoted --source=value at the equals sign.
set desktop=
if "%~1"=="--source" if "%~3"=="execute-template" set desktop=1
if "%~2"=="execute-template" set desktop=1
if defined desktop (
  >>"%BOOTSTRAP_TEST_LOG%.desktop" echo %*
  echo false
  exit /b 0
)
if "%1"=="source-path" (
  echo %BOOTSTRAP_TEST_HOME%\.local\share\chezmoi
  exit /b 0
)
if "%1"=="execute-template" (
  if "%~2"=="{{ .chezmoi.destDir }}" (
    echo %BOOTSTRAP_TEST_DESTINATION%
    exit /b 0
  )
  echo %BOOTSTRAP_TEST_HOME%\.config\chezmoi\chezmoi.toml
  exit /b 0
)
if "%1"=="init" (
  >>"%BOOTSTRAP_TEST_LOG%" echo %*
  if defined BOOTSTRAP_TEST_CHILD_EXIT (exit /b %BOOTSTRAP_TEST_CHILD_EXIT%) else (exit /b 0)
)
if "%1"=="apply" (
  >>"%BOOTSTRAP_TEST_LOG%" echo %*
  if defined BOOTSTRAP_TEST_CHILD_EXIT (exit /b %BOOTSTRAP_TEST_CHILD_EXIT%) else (exit /b 0)
)
exit /b 1
'@ | Set-Content -LiteralPath (Join-Path $bin 'chezmoi.cmd') -Encoding Ascii
        '@exit /b 0' | Set-Content -LiteralPath (Join-Path $bin 'winget.cmd') -Encoding Ascii
        '@exit /b 0' | Set-Content -LiteralPath (Join-Path $bin 'ssh.cmd') -Encoding Ascii
        $originalPath = $env:Path
        $originalAllow = $env:OH_MY_DEVENV_TEST_ALLOW_LOCAL_REPO
        $originalTestHome = $env:BOOTSTRAP_TEST_HOME
        $originalTestLog = $env:BOOTSTRAP_TEST_LOG
        $originalDestination = $env:BOOTSTRAP_TEST_DESTINATION
        $env:Path = "$bin$([IO.Path]::PathSeparator)$originalPath"
        $env:OH_MY_DEVENV_TEST_ALLOW_LOCAL_REPO = '1'
        $env:BOOTSTRAP_TEST_HOME = $homeDir
        $env:BOOTSTRAP_TEST_LOG = $initLog
        $env:BOOTSTRAP_TEST_DESTINATION = $destination
    }
    BeforeEach {
        Remove-Item -LiteralPath $initLog -ErrorAction SilentlyContinue
    }
    AfterAll {
        $env:Path = $originalPath
        $env:OH_MY_DEVENV_TEST_ALLOW_LOCAL_REPO = $originalAllow
        $env:BOOTSTRAP_TEST_HOME = $originalTestHome
        $env:BOOTSTRAP_TEST_LOG = $originalTestLog
        $env:BOOTSTRAP_TEST_DESTINATION = $originalDestination
    }
    It 'previews from <Shell> without writing to the fixture home' -ForEach @(
        @{ Shell = 'pwsh' }, @{ Shell = 'Windows PowerShell' }
    ) {
        $executable = if ($Shell -eq 'pwsh') { 'pwsh' } else { $legacyShell }
        $output = & $executable -NoProfile -NonInteractive -File $installer -Repo $remote -Branch $branch -Preset $headless -DryRun 2>&1 | Out-String
        $LASTEXITCODE | Should -Be 0
        $output | Should -Match ([regex]::Escape("Repository: $remote"))
        $output | Should -Match ([regex]::Escape("Branch: $branch"))
        $output | Should -Match ([regex]::Escape("Preset ${headless}:"))
        @(Get-ChildItem -LiteralPath $homeDir -Force).Count | Should -Be 0
        Test-Path -LiteralPath $initLog | Should -BeFalse
    }
    It 'preserves the child exit status and diagnostic when Windows PowerShell redirects stderr' {
        $driver = Join-Path $fixture 'capture-installer.ps1'
        @'
param([string]$Installer, [string]$Repo, [string]$Branch)

& $Installer -Repo $Repo -Branch $Branch -Preset fixture-unknown 2>&1
exit $LASTEXITCODE
'@ | Set-Content -LiteralPath $driver -Encoding Ascii

        $previousHome = $env:BOOTSTRAP_TEST_HOME
        try {
            $env:BOOTSTRAP_TEST_HOME = Join-Path $fixture 'handoff-failure-home'
            $arguments = @(
                '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $driver
                '-Installer', $installer, '-Repo', $remote, '-Branch', $branch
            )
            $output = & $legacyShell @arguments 2>&1 | Out-String
            $LASTEXITCODE | Should -Be 2
            $output | Should -Match "Unknown preset 'fixture-unknown'"
            Test-Path -LiteralPath $initLog | Should -BeFalse
        } finally {
            $env:BOOTSTRAP_TEST_HOME = $previousHome
        }
    }
    It 'passes quotes and backslashes from Windows PowerShell to chezmoi init' {
        $quotedBin = (New-Item -ItemType Directory -Path (Join-Path $fixture 'quoted bin')).FullName
        $driver = Join-Path $fixture 'quoted-installer.ps1'
        @'
param([string]$Installer, [string]$Repo, [string]$Branch, [string]$Preset, [string]$Bin)

$ErrorActionPreference = 'Stop'
# An executable records the actual argument values that reach a native chezmoi.
Add-Type -Language CSharp -OutputType ConsoleApplication -OutputAssembly (Join-Path $Bin 'chezmoi.exe') -TypeDefinition @"
using System;
using System.IO;

public static class ChezmoiFixture {
    public static int Main(string[] args) {
        string home = Environment.GetEnvironmentVariable("BOOTSTRAP_TEST_HOME");
        if (args[0] == "source-path") {
            Console.WriteLine(Path.Combine(home, @".local\share\chezmoi"));
        } else if (args[0] == "execute-template") {
            switch (args[1]) {
                case "{{ .chezmoi.configFile }}":
                    Console.WriteLine(Path.Combine(home, @".config\chezmoi\chezmoi.toml"));
                    break;
                case "{{ .chezmoi.destDir }}":
                    Console.WriteLine(home);
                    break;
                default:
                    return 1;
            }
        } else if (args[0] == "init") {
            File.WriteAllLines(Environment.GetEnvironmentVariable("BOOTSTRAP_TEST_LOG"), args);
        } else {
            return 1;
        }
        return 0;
    }
}
"@
& $Installer -Repo $Repo -Branch $Branch -Preset $Preset -Name 'Alice "QA" Smith \' -Email fixture@example.invalid
exit $LASTEXITCODE
'@ | Set-Content -LiteralPath $driver -Encoding Ascii

        $result = Invoke-NativeCommand -Executable $legacyShell -AllowFailure -Environment @{
            PATH = "$PSHOME;$quotedBin;$env:Path"
            PSModulePath = $null
            BOOTSTRAP_TEST_HOME = Join-Path $fixture 'quoted home'
        } -Arguments @(
            '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $driver
            '-Installer', $installer, '-Repo', $remote, '-Branch', $branch, '-Preset', $headless, '-Bin', $quotedBin
        )
        $result.ExitCode | Should -Be 0 -Because $result.Stderr
        $initArguments = [IO.File]::ReadAllLines($initLog)
        $initArguments[0] | Should -BeExactly 'init'
        $promptIndex = [Array]::IndexOf($initArguments, '--promptString')
        $promptIndex | Should -BeGreaterThan 0
        $initArguments[$promptIndex + 1] | Should -BeExactly 'Git author name=Alice "QA" Smith \,Git author email address=fixture@example.invalid'
    }
    It 'preserves session tools when WinGet adds a missing prerequisite' {
        $portable = (New-Item -ItemType Directory -Path (Join-Path $fixture 'portable')).FullName
        '@exit /b 0' | Set-Content -LiteralPath (Join-Path $portable 'git.cmd') -Encoding Ascii
        '@exit /b 0' | Set-Content -LiteralPath (Join-Path $portable 'ssh.cmd') -Encoding Ascii
        @'
@echo off
copy /y "%~dp0chezmoi.stub" "%~dp0chezmoi.cmd" > nul
exit /b %errorlevel%
'@ | Set-Content -LiteralPath (Join-Path $portable 'winget.cmd') -Encoding Ascii
        @'
@echo off
set Path > "%~dp0path.log"
exit /b 42
'@ | Set-Content -LiteralPath (Join-Path $portable 'chezmoi.stub') -Encoding Ascii
        $isolated = @{
            Path = "$PSHOME;$portable;$portable;$env:SystemRoot\System32"
            HOME = $homeDir
            USERPROFILE = $homeDir
            XDG_DATA_HOME = Join-Path $homeDir '.local/share'
            XDG_CONFIG_HOME = Join-Path $homeDir '.config'
            XDG_CACHE_HOME = Join-Path $homeDir '.cache'
        }
        $saved = @{}
        try {
            foreach ($key in $isolated.Keys) {
                $saved[$key] = [Environment]::GetEnvironmentVariable($key, 'Process')
                [Environment]::SetEnvironmentVariable($key, $isolated[$key], 'Process')
            }
            $expectedPath = & {
                . (Join-Path $repository 'bootstrap/windows/common.ps1')
                (Get-HookPath) -join [IO.Path]::PathSeparator
            }
            $output = & (Join-Path $PSHOME 'pwsh.exe') -NoProfile -File $installer -Repo (Join-Path $fixture 'missing.git') -Branch $branch 2>&1 | Out-String
            $LASTEXITCODE | Should -Be 1
            $output | Should -Match 'Could not resolve chezmoi source'
            $pathRecord = Get-Content -LiteralPath (Join-Path $portable 'path.log') | Where-Object { $_ -match '^Path=' }
            ($pathRecord -ireplace '^Path=', '') | Should -BeExactly $expectedPath
        } finally {
            foreach ($key in $saved.Keys) { [Environment]::SetEnvironmentVariable($key, $saved[$key], 'Process') }
        }
    }
    It 'rejects the desktop preset when the checkout reports an unsupported platform' {
        $previousHome = $env:BOOTSTRAP_TEST_HOME
        try {
            $env:BOOTSTRAP_TEST_HOME = Join-Path $fixture 'unsupported-desktop-home'
            $output = & pwsh -NoProfile -NonInteractive -File $installer -Repo $remote -Branch $branch -Preset $desktop 2>&1 | Out-String
            $LASTEXITCODE | Should -Be 1
            $output | Should -Match "This preset needs a supported desktop platform\. Headless presets: $headless\."
            [IO.File]::ReadAllText("$initLog.desktop") | Should -Match 'execute-template.*desktop-platform-supported'
            $initLog | Should -Not -Exist
        } finally {
            $env:BOOTSTRAP_TEST_HOME = $previousHome
            Remove-Item -LiteralPath "$initLog.desktop" -ErrorAction SilentlyContinue
        }
    }

    It 'refuses a checkout with <Fault> before init or apply' -ForEach @(
        @{ Fault = 'tracked changes' }, @{ Fault = 'only an untracked file' }, @{ Fault = 'a different attached branch' }
    ) {
        $previousHome = $env:BOOTSTRAP_TEST_HOME
        try {
            $env:BOOTSTRAP_TEST_HOME = Join-Path $fixture ([guid]::NewGuid())
            $checkout = Join-Path $env:BOOTSTRAP_TEST_HOME '.local/share/chezmoi'
            [void][IO.Directory]::CreateDirectory((Split-Path -Parent $checkout))
            & git clone --quiet --branch $branch -- $remote $checkout
            $LASTEXITCODE | Should -Be 0
            switch ($Fault) {
                'tracked changes' {
                    [IO.File]::AppendAllText((Join-Path $checkout 'bootstrap/manifests/presets.tsv'), '# changed fixture')
                }
                'only an untracked file' { [IO.File]::WriteAllText((Join-Path $checkout 'fixture-untracked.txt'), 'new file') }
                'a different attached branch' {
                    & git -C $checkout switch --quiet -c fixture-other
                    $LASTEXITCODE | Should -Be 0
                }
            }
            $output = & pwsh -NoProfile -NonInteractive -File $installer -Repo $remote -Branch $branch 2>&1 | Out-String
            $LASTEXITCODE | Should -Be 1
            $output | Should -Match 'has a different origin, branch, or uncommitted changes\.'
            $initLog | Should -Not -Exist
        } finally { $env:BOOTSTRAP_TEST_HOME = $previousHome }
    }

    It 'reports a delegated chezmoi <Command> failure with its exit code' -ForEach @(
        @{ Command = 'init' }, @{ Command = 'apply' }
    ) {
        $previousHome = $env:BOOTSTRAP_TEST_HOME
        $previousExit = $env:BOOTSTRAP_TEST_CHILD_EXIT
        try {
            $env:BOOTSTRAP_TEST_HOME = Join-Path $fixture "$Command-failure-home"
            $env:BOOTSTRAP_TEST_CHILD_EXIT = '37'
            if ($Command -ceq 'apply') {
                $config = Join-Path $env:BOOTSTRAP_TEST_HOME '.config/chezmoi/chezmoi.toml'
                [void][IO.Directory]::CreateDirectory((Split-Path -Parent $config))
                [IO.File]::WriteAllText($config, '# fixture config')
            }
            $output = & pwsh -NoProfile -NonInteractive -File $installer -Repo $remote -Branch $branch 2>&1 | Out-String
            $LASTEXITCODE | Should -Be 1
            $output | Should -Match 'chezmoi failed with exit code 37\.'
            $calls = [IO.File]::ReadAllLines($initLog)
            $calls.Count | Should -Be 1
            $calls[0] | Should -Match "^$Command .*--source="
        } finally {
            $env:BOOTSTRAP_TEST_HOME = $previousHome
            $env:BOOTSTRAP_TEST_CHILD_EXIT = $previousExit
        }
    }

    It 'clones for init, preserves existing config on apply, and refuses a preset with saved choices' {
        . (Join-Path $repository 'bootstrap/windows/local-overlays.ps1')
        $overlay = Read-LocalOverlay -Manifest (Join-Path $repository 'bootstrap/manifests/local-overlays.tsv') |
            Where-Object { $_.Id -ceq 'bootstrap_env' }
        $data = Join-Path $destination (Expand-LocalOverlayLocation -Location $overlay.Location)
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $data))
        [IO.File]::WriteAllText($data, 'malformed assignment')
        try {
            $output = & pwsh -NoProfile -File $installer -Repo $remote -Branch $branch -Preset $headless 2>&1 | Out-String
            $LASTEXITCODE | Should -Be 1
            $output | Should -Match ([regex]::Escape("'$data' on line 1"))
            Test-Path -LiteralPath $initLog | Should -BeFalse
        } finally { Remove-Item -LiteralPath $data }
        Remove-Item -LiteralPath $initLog -ErrorAction SilentlyContinue
        & pwsh -NoProfile -File $installer -Repo $remote -Branch $branch -Preset $headless -Name Fixture -Email fixture@example.invalid 2>&1 | Out-Null
        $LASTEXITCODE | Should -Be 0
        $initCalls = [IO.File]::ReadAllLines($initLog)
        $initCalls.Count | Should -Be 1
        $initArguments = $initCalls[0]
        $initArguments | Should -Match '^init '
        $initArguments | Should -Match '--promptBool.* --apply$'
        $checkout = Join-Path $homeDir '.local/share/chezmoi'
        . (Join-Path $checkout 'bootstrap/windows/stack-selection.ps1')
        . (Join-Path $checkout 'bootstrap/windows/presets.ps1')
        $expectedAnswers = Get-PresetAnswer -Name $headless
        $initArguments.Contains($expectedAnswers) | Should -BeTrue
        $template = [IO.File]::ReadAllText((Join-Path $repository '.chezmoi.toml.tmpl'))
        $promptKeys = @([regex]::Matches($template, 'promptStringOnce\s+\.\s+"[^"]+"\s+"([^"]+)"') |
            ForEach-Object { $_.Groups[1].Value })
        $promptKeys.Count | Should -BeGreaterThan 0
        foreach ($promptKey in $promptKeys) {
            $initArguments.Contains("$promptKey=") | Should -BeTrue
        }
        $config = Join-Path $homeDir '.config/chezmoi/chezmoi.toml'
        New-Item -ItemType Directory -Path (Split-Path $config) -Force | Out-Null
        $savedConfig = "[scriptEnv]`nFIXTURE_KEEP = 'sentinel'`n"
        [IO.File]::WriteAllText($config, $savedConfig)
        Remove-Item -LiteralPath $initLog
        $output = & pwsh -NoProfile -File $installer -Repo $remote -Branch $branch -Preset $headless 2>&1 | Out-String
        $LASTEXITCODE | Should -Be 1
        $output | Should -MatchExactly "'-Preset' seeds first-time initialization only"
        Test-Path -LiteralPath $initLog | Should -BeFalse
        $preview = & pwsh -NoProfile -File $installer -Repo $remote -Branch $branch -DryRun 2>&1 | Out-String
        $LASTEXITCODE | Should -Be 0
        $preview | Should -Match 'Planned: chezmoi apply'
        Test-Path -LiteralPath $initLog | Should -BeFalse
        & pwsh -NoProfile -File $installer -Repo $remote -Branch $branch -Name 'Ignored on apply' 2>&1 | Out-Null
        $LASTEXITCODE | Should -Be 0
        $applyCalls = [IO.File]::ReadAllLines($initLog)
        $applyCalls.Count | Should -Be 1
        $applyCalls[0].Replace('"', '') | Should -BeExactly "apply --source=$checkout"
        [IO.File]::ReadAllText($config) | Should -BeExactly $savedConfig
        $output = & pwsh -NoProfile -File $installer -Repo (Join-Path $fixture 'other.git') -Branch $branch 2>&1 | Out-String
        $LASTEXITCODE | Should -Be 1
        $output | Should -Match 'different origin'
    }
}
