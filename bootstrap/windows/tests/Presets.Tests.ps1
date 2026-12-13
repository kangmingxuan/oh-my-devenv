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
        $expectedError = switch ($Invalid) {
            { $_ -in 'CR', 'NUL' } { "${presetPath}: NUL or CR is not allowed." }
            { $_ -in 'blank', 'duplicate', 'width', 'id' } { "${presetPath}: invalid or duplicate preset or wrong column count." }
            'boolean' { "${presetPath}: invalid boolean in fixture." }
        }
        try { Get-PresetAnswer 'invalid-preset'; throw 'Expected invalid data to fail.' }
        catch { $_.Exception.Message | Should -BeExactly $expectedError }
    }
}

Describe 'Bootstrap installer argument validation' {
    BeforeAll { $installer = Join-Path $PSScriptRoot '../../install.ps1' }
    It 'rejects invalid arguments before preflight' -ForEach @(
        @{ Arguments = @('-Unknown') }, @{ Arguments = @('-Preset') },
        @{ Arguments = @('-Branch', 'bad..branch') }, @{ Arguments = @('-Repo', 'https://user@example.com/repo') },
        @{ Arguments = @('-DryRun', '-DryRun') }, @{ Arguments = @('-Help', '-Unknown') },
        @{ Arguments = @('-Repo', 'git@example.invalid:../evil.git') },
        @{ Arguments = @('-Repo', "https://example.invalid/repo`n") }
    ) {
        & pwsh -NoProfile -File $installer @Arguments 2>&1 | Out-Null
        $LASTEXITCODE | Should -Be 2
    }
    It 'does not echo rejected URL credentials' {
        $output = & pwsh -NoProfile -File $installer -Repo 'https://user:secret@example.invalid/repo' 2>&1 | Out-String
        $LASTEXITCODE | Should -Be 2
        $output | Should -Not -Match 'secret'
    }
}

Describe 'Bootstrap installer with a disposable checkout' {
    BeforeAll {
        $installer = Join-Path $PSScriptRoot '../../install.ps1'
        $repository = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
        $fixture = Join-Path $TestDrive 'installer'
        $bin = Join-Path $fixture 'bin'
        $homeDir = Join-Path $fixture 'home'
        $remote = Join-Path $fixture 'remote.git'
        $initLog = Join-Path $fixture 'init.log'
        New-Item -ItemType Directory -Path $bin, $homeDir -Force | Out-Null
        & git clone --bare --quiet $repository $remote
        if ($LASTEXITCODE -ne 0) { throw 'Could not create the bare Git fixture.' }
        & git "--git-dir=$remote" update-ref refs/heads/stable HEAD
        if ($LASTEXITCODE -ne 0) { throw 'Could not create the fixture branch.' }
        @'
@echo off
if "%1"=="source-path" (
  echo %BOOTSTRAP_TEST_HOME%\.local\share\chezmoi
  exit /b 0
)
if "%1"=="execute-template" (
  echo %BOOTSTRAP_TEST_HOME%\.config\chezmoi\chezmoi.toml
  exit /b 0
)
if "%1"=="init" (
  echo %* > "%BOOTSTRAP_TEST_LOG%"
  exit /b 0
)
exit /b 1
'@ | Set-Content -LiteralPath (Join-Path $bin 'chezmoi.cmd') -Encoding Ascii
        '@exit /b 0' | Set-Content -LiteralPath (Join-Path $bin 'winget.cmd') -Encoding Ascii
        '@exit /b 0' | Set-Content -LiteralPath (Join-Path $bin 'ssh.cmd') -Encoding Ascii
        $originalPath = $env:Path
        $originalAllow = $env:OH_MY_DEVENV_TEST_ALLOW_LOCAL_REPO
        $originalTestHome = $env:BOOTSTRAP_TEST_HOME
        $originalTestLog = $env:BOOTSTRAP_TEST_LOG
        $env:Path = "$bin$([IO.Path]::PathSeparator)$originalPath"
        $env:OH_MY_DEVENV_TEST_ALLOW_LOCAL_REPO = '1'
        $env:BOOTSTRAP_TEST_HOME = $homeDir
        $env:BOOTSTRAP_TEST_LOG = $initLog
        $table = Join-Path $repository 'bootstrap/manifests/presets.tsv'
        $firstPreset = @([IO.File]::ReadAllLines($table) | Where-Object { $_ -and -not $_.StartsWith('#') } | Select-Object -Skip 1)[0].Split("`t")[0]
    }
    AfterAll {
        $env:Path = $originalPath
        $env:OH_MY_DEVENV_TEST_ALLOW_LOCAL_REPO = $originalAllow
        $env:BOOTSTRAP_TEST_HOME = $originalTestHome
        $env:BOOTSTRAP_TEST_LOG = $originalTestLog
    }
    It 'previews without writing to the fixture home' {
        & pwsh -NoProfile -File $installer -Repo $remote -Preset $firstPreset -DryRun 2>&1 | Out-Null
        $LASTEXITCODE | Should -Be 0
        @(Get-ChildItem -LiteralPath $homeDir -Force).Count | Should -Be 0
        Test-Path -LiteralPath $initLog | Should -BeFalse
    }
    It 'clones and passes answers to init, then refuses an existing config' {
        # Choose a non-desktop row so this test does not depend on the CI host's desktop.
        $rows = @([IO.File]::ReadAllLines($table) | Where-Object { $_ -and -not $_.StartsWith('#') } | Select-Object -Skip 1)
        $headless = @($rows | Where-Object { $_.Split("`t")[1] -ceq 'false' })[0].Split("`t")[0]
        & pwsh -NoProfile -File $installer -Repo $remote -Preset $headless -Name Fixture -Email fixture@example.invalid 2>&1 | Out-Null
        $LASTEXITCODE | Should -Be 0
        $initArguments = [IO.File]::ReadAllText($initLog)
        $initArguments | Should -Match '--promptBool.*--apply'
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
        [IO.File]::WriteAllText($config, 'sentinel')
        $output = & pwsh -NoProfile -File $installer -Repo $remote -Preset $headless 2>&1 | Out-String
        $LASTEXITCODE | Should -Be 1
        $output | Should -Match 'seeds first-time initialization only'
        [IO.File]::ReadAllText($config) | Should -BeExactly 'sentinel'
        $output = & pwsh -NoProfile -File $installer -Repo (Join-Path $fixture 'other.git') 2>&1 | Out-String
        $LASTEXITCODE | Should -Be 1
        $output | Should -Match 'different origin'
    }
}
