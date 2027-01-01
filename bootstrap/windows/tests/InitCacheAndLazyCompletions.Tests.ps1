[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '',
    Justification = 'Pester shares BeforeEach variables with the individual tests.')]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

BeforeAll {
    $helpers = Join-Path $PSScriptRoot '..'
    . (Join-Path $helpers 'common.ps1')
}

Describe 'PowerShell init cache' -Skip:(-not $IsWindows) {
    BeforeAll {
        . (Join-Path $PSScriptRoot '../../../dot_config/oh-my-devenv/powershell/init-cache.ps1')
    }
    BeforeEach {
        $caseRoot = Join-Path $TestDrive ([guid]::NewGuid())
        $localData = Join-Path $caseRoot 'local data'
        $bin = [IO.Directory]::CreateDirectory((Join-Path $caseRoot 'bin')).FullName
        $generator = Join-Path $bin 'zoxide.cmd'
        $calls = Join-Path $bin 'calls'
        $output = Join-Path $bin 'body.txt'
        $options = @{ Executable = $generator; Arguments = @('init', 'powershell'); LocalData = $localData }
        $directory = Get-InitCacheDirectory $localData
        $target = Join-Path $directory 'zoxide.ps1'
        [IO.File]::WriteAllText($generator, "@echo off`r`necho call>>`"%~dp0calls`"`r`ntype `"%~dp0body.txt`"`r`n")
        [IO.File]::WriteAllText($output, "# fixture`r`n'generated'")
    }

    It 'reuses an LF UTF-8 cache entry until the generator or its arguments change' {
        foreach ($load in 1..2) {
            $global:LASTEXITCODE = 7
            (& ([scriptblock]::Create((Get-ToolInitScript @options)))) | Should -BeExactly 'generated'
            $LASTEXITCODE | Should -Be 0
        }
        [IO.File]::ReadAllLines($calls).Count | Should -Be 1
        $bytes = [IO.File]::ReadAllBytes($target)
        $bytes[0] | Should -Be 35
        $bytes | Should -Not -Contain 13
        [IO.File]::ReadAllLines($target)[0] | Should -BeExactly (Get-InitCacheMarker)
        [IO.File]::SetLastWriteTimeUtc($generator, [datetime]'2020-01-02Z')
        $null = Get-ToolInitScript @options
        $options.Arguments += '--fixture'
        $null = Get-ToolInitScript @options
        $before = [IO.File]::GetLastWriteTimeUtc($generator)
        [IO.File]::AppendAllText($generator, "rem longer`r`n")
        [IO.File]::SetLastWriteTimeUtc($generator, $before)
        $null = Get-ToolInitScript @options
        [IO.File]::ReadAllLines($calls).Count | Should -Be 4
    }

    It 'requires an identifiable target for an opaque zero-byte reparse point' {
        $file = [IO.FileInfo]::new((Join-Path $bin 'tool.exe'))
        [IO.File]::WriteAllBytes($file.FullName, [byte[]]::new(0))
        $file | Add-Member -NotePropertyName Attributes -NotePropertyValue ($file.Attributes -bor [IO.FileAttributes]::ReparsePoint) -Force
        { Get-InitFileIdentity $file } | Should -Throw '*Cannot identify the target*'
        [IO.File]::WriteAllBytes($file.FullName, [byte[]]::new(8))
        $file.Refresh()
        $ticks = $file.LastWriteTimeUtc.Ticks
        @(Get-InitFileIdentity $file) | Should -Be @($file.FullName, $ticks, $file.FullName, $ticks, 8)
    }

    It 'regenerates once after the WinGet link target <Change>' -ForEach @(
        @{ Change = 'changes in place' }, @{ Change = 'moves to an identically sized and dated file' }
    ) {
        $aliasDirectory = [IO.Directory]::CreateDirectory((Join-Path $caseRoot 'links')).FullName
        $link = Join-Path $aliasDirectory 'zoxide.cmd'
        [IO.File]::Copy($output, (Join-Path $aliasDirectory 'body.txt'))
        $null = [IO.File]::CreateSymbolicLink($link, $generator)
        $linkTicks = [IO.FileInfo]::new($link).LastWriteTimeUtc.Ticks
        $options.Executable = $link
        $null = Get-ToolInitScript @options
        $first = (Read-InitCacheEntry $target).Key
        if ($Change -eq 'changes in place') {
            [IO.File]::AppendAllText($generator, "rem updated`r`n")
            [IO.File]::SetLastWriteTimeUtc($generator, [datetime]'2020-01-02Z')
        } else {
            $other = Join-Path $bin 'replacement.cmd'
            [IO.File]::Copy($generator, $other)
            [IO.File]::SetLastWriteTimeUtc($other, [IO.File]::GetLastWriteTimeUtc($generator))
            [IO.File]::Delete($link)
            $null = [IO.File]::CreateSymbolicLink($link, $other)
            [IO.File]::SetLastWriteTimeUtc($link, [datetime]::new($linkTicks, [DateTimeKind]::Utc))
        }
        [IO.FileInfo]::new($link).LastWriteTimeUtc.Ticks | Should -Be $linkTicks
        $null = Get-ToolInitScript @options
        (Read-InitCacheEntry $target).Key | Should -Not -Be $first
        $null = Get-ToolInitScript @options
        [IO.File]::ReadAllLines((Join-Path $aliasDirectory 'calls')).Count | Should -Be 2
    }

    It 'preserves the Windows launch error and console encoding for an invalid executable' {
        $broken = Join-Path $bin 'bad.exe'
        [IO.File]::WriteAllBytes($broken, [byte[]]::new(0))
        $encoding = [Console]::OutputEncoding
        try {
            [Console]::OutputEncoding = [Text.Encoding]::ASCII
            $failure = try { Get-NativeToolInitScript -Executable $broken } catch { $_ }
            $failure.Exception.InnerException | Should -BeOfType ([ComponentModel.Win32Exception])
            $failure.Exception.Message | Should -BeExactly "Could not start '$broken': $($failure.Exception.InnerException.Message)"
            $failure.Exception.Message | Should -Not -Match 'StandardOutputEncoding'
            [Console]::OutputEncoding.CodePage | Should -Be ([Text.Encoding]::ASCII.CodePage)
        } finally { [Console]::OutputEncoding = $encoding }
    }

    It 'decodes executable output as UTF-8 and preserves LF, the working directory, and exit status' {
        $pwsh = Join-Path $PSHOME 'pwsh.exe'
        $encoding = [Console]::OutputEncoding
        $hadLastExitCode = $null -ne (Get-Variable -Name LASTEXITCODE -Scope Global -ErrorAction Ignore)
        $previousLastExitCode = if ($hadLastExitCode) { $global:LASTEXITCODE }
        Push-Location -LiteralPath $bin
        try {
            [Console]::OutputEncoding = [Text.Encoding]::ASCII
            $command = {
                [Console]::OutputEncoding = [Text.Encoding]::UTF8
                [Console]::Error.WriteLine('  avertissement é  ')
                [Console]::Write("café`r`n$([Environment]::CurrentDirectory)`r`n`r`n")
            }
            $global:LASTEXITCODE = 7
            $body = Get-NativeToolInitScript $pwsh @('-NoProfile', '-Command', $command.ToString()) -WarningVariable warnings
            $body | Should -BeExactly "café`n$bin`n"
            $warnings.Count | Should -Be 1
            $warnings[0].Message | Should -BeExactly 'avertissement é'
            $LASTEXITCODE | Should -Be 0
            [Console]::OutputEncoding.CodePage | Should -Be ([Text.Encoding]::ASCII.CodePage)

            $command = '[Console]::OutputEncoding = [Text.Encoding]::UTF8; [Console]::Error.WriteLine("  café  "); exit 23'
            $arguments = @('-NoProfile', '-Command', $command)
            $failure = try { Get-NativeToolInitScript $pwsh $arguments } catch { $_ }
            $failure.Exception.Message | Should -BeExactly "pwsh $arguments exited with code 23.`ncafé"
            $LASTEXITCODE | Should -Be 23
            [Console]::OutputEncoding.CodePage | Should -Be ([Text.Encoding]::ASCII.CodePage)
        } finally {
            if ($hadLastExitCode) { $global:LASTEXITCODE = $previousLastExitCode }
            else { Remove-Variable -Name LASTEXITCODE -Scope Global -ErrorAction Ignore }
            Pop-Location
            [Console]::OutputEncoding = $encoding
        }
    }

    It 'decodes native UTF-8 output and restores the host encoding after success or failure' {
        $encoding = [Console]::OutputEncoding
        try {
            [Console]::OutputEncoding = [Text.Encoding]::ASCII
            [IO.File]::WriteAllText($output, "'café'")
            Get-ToolInitScript @options | Should -BeExactly "'café'"
            [Console]::OutputEncoding.CodePage | Should -Be ([Text.Encoding]::ASCII.CodePage)
            [IO.File]::AppendAllText($generator, "exit /b 7`r`n")
            { Get-ToolInitScript @options } | Should -Throw '*code 7*'
            [Console]::OutputEncoding.CodePage | Should -Be ([Text.Encoding]::ASCII.CodePage)
        } finally { [Console]::OutputEncoding = $encoding }
    }

    It 'preserves <Case> and runs only fresh output' -ForEach @(
        @{ Case = 'marker suffix' }, @{ Case = 'BOM before marker' }, @{ Case = 'unmarked file' }, @{ Case = 'damaged body' },
        @{ Case = 'invalid syntax' }, @{ Case = 'directory at target' }, @{ Case = 'file link' }, @{ Case = 'directory link' }
    ) {
        $null = Get-ToolInitScript @options
        $text = [IO.File]::ReadAllText($target)
        $outside = [IO.Directory]::CreateDirectory((Join-Path $caseRoot 'unowned')).FullName
        $unsafe = "throw 'unexpected cached command'"
        switch ($Case) {
            'marker suffix' { [IO.File]::WriteAllText($target, "$(Get-InitCacheMarker) extra`n$unsafe") }
            'BOM before marker' { [IO.File]::WriteAllText($target, $text, [Text.UTF8Encoding]::new($true)) }
            'unmarked file' { [IO.File]::WriteAllText($target, $unsafe) }
            'damaged body' { [IO.File]::AppendAllText($target, "`n$unsafe") }
            'invalid syntax' {
                $invalid = '@{'
                $key = (Read-InitCacheEntry $target).Key
                [IO.File]::WriteAllText($target, "$(Get-InitCacheMarker)`n# fingerprint: $key $(Get-InitCacheHash $invalid)`n$invalid")
            }
            'directory at target' { [IO.File]::Delete($target); [void][IO.Directory]::CreateDirectory($target) }
            'file link' {
                [IO.File]::WriteAllText((Join-Path $outside 'target'), $unsafe)
                [IO.File]::Delete($target)
                $null = [IO.File]::CreateSymbolicLink($target, (Join-Path $outside 'target'))
            }
            'directory link' {
                [IO.File]::Delete($target)
                [IO.Directory]::Delete($directory)
                $null = [IO.Directory]::CreateSymbolicLink($directory, $outside)
                [IO.File]::WriteAllText($target, $unsafe)
            }
        }
        if ([IO.File]::Exists($target)) { $text = [IO.File]::ReadAllText($target) }
        $script = Get-ToolInitScript @options -WarningVariable warning -WarningAction SilentlyContinue
        (& ([scriptblock]::Create($script))) | Should -BeExactly 'generated'
        $warning | Should -Not -BeNullOrEmpty
        [IO.File]::ReadAllLines($calls).Count | Should -Be 2
        if ($Case -eq 'directory at target') { [IO.Directory]::Exists($target) | Should -BeTrue }
        else { [IO.File]::ReadAllText($target) | Should -BeExactly $text }
    }

    It 'does not publish empty, invalid, or failed generator output' {
        [IO.File]::WriteAllText($output, ' ')
        Get-ToolInitScript @options | Should -BeNullOrEmpty
        [IO.File]::WriteAllText($output, '@{')
        { Get-ToolInitScript @options } | Should -Throw
        [IO.File]::AppendAllText($generator, "exit /b 7`r`n")
        { Get-ToolInitScript @options } | Should -Throw '*code 7*'
        $target | Should -Not -Exist
    }

    It 'keeps a session-specific mise prelude in memory' {
        Mock Get-MiseInitContext { 'fixture PATH' }
        $options.Executable = Join-Path $bin 'mise.cmd'
        [IO.File]::Copy($generator, $options.Executable)
        [IO.File]::WriteAllText($output, '${Env:__MISE_ENV_CACHE_KEY} = ''fixture''')
        foreach ($load in 1..2) {
            Get-ToolInitScript @options | Should -Match '__MISE_ENV_CACHE_KEY'
        }
        [IO.File]::ReadAllLines($calls).Count | Should -Be 2
        (Join-Path $directory 'mise.ps1') | Should -Not -Exist
    }

    Context 'mise configuration' {
        BeforeEach {
            $savedEnvironment = @{}
            foreach ($entry in Get-ChildItem Env: | Where-Object Name -Match '^(__)?MISE_|^XDG_CONFIG_HOME$|^PATH$') {
                $savedEnvironment[$entry.Name] = $entry.Value
                if ($entry.Name -ine 'PATH') { Remove-Item -LiteralPath "Env:$($entry.Name)" }
            }
            $env:XDG_CONFIG_HOME = Join-Path $caseRoot 'config'
            $env:MISE_CONFIG_DIR = Join-Path $env:XDG_CONFIG_HOME 'mise'
            $options.Executable = Join-Path $bin 'mise.cmd'
            $options.Arguments = 'activate', 'pwsh'
            [IO.File]::Copy($generator, $options.Executable)
            $target = Join-Path $directory 'mise.ps1'
            Push-Location -LiteralPath $caseRoot
        }
        AfterEach {
            Pop-Location
            Get-ChildItem Env: | Where-Object Name -Match '^(__)?MISE_|^XDG_CONFIG_HOME$' | Remove-Item
            foreach ($name in $savedEnvironment.Keys) { [Environment]::SetEnvironmentVariable($name, $savedEnvironment[$name]) }
        }

        It 'reuses mise with a custom installs directory and Bash executable <BashPath>' -ForEach @(
            @{ BashPath = 'C:/Program Files/Git/bin/bash.exe' }, @{ BashPath = 'bash.exe' }
        ) {
            $env:MISE_INSTALLS_DIR = 'C:\.mise-installs'
            $env:MISE_BASH_PATH = $BashPath
            foreach ($load in 1..2) { Get-ToolInitScript @options | Should -Match 'generated' }
            $target | Should -Exist
            [IO.File]::ReadAllLines($calls).Count | Should -Be 1
        }

        It 'regenerates once for each distinct state of <Variable>' -ForEach @(
            @{ Variable = 'MISE_INSTALLS_DIR'; First = 'relative-installs'; Second = 'other-installs' }
            @{ Variable = 'mise_bash_path'; First = 'bash.exe'; Second = 'C:/Program Files/Git/bin/bash.exe' }
            @{ Variable = 'MISE_DATA_DIR'; First = 'data'; Second = 'other-data' }
            @{ Variable = 'MISE_STATE_DIR'; First = 'state'; Second = 'other-state' }
            @{ Variable = 'MISE_CACHE_DIR'; First = 'cache'; Second = 'other-cache' }
            @{ Variable = 'MISE_CONFIG_DIR'; First = 'config-a'; Second = 'config-b' }
            @{ Variable = 'MISE_OFFLINE'; First = 'true'; Second = 'false' }
            @{ Variable = 'MISE_GITHUB_ATTESTATIONS'; First = 'true'; Second = 'false' }
            @{ Variable = 'MISE_AQUA_GITHUB_ATTESTATIONS'; First = 'true'; Second = 'false' }
        ) {
            if ($Variable -eq 'MISE_CONFIG_DIR') {
                $First = Join-Path $caseRoot $First
                $Second = Join-Path $caseRoot $Second
            }
            $keys = foreach ($value in $First, $Second, '', $null) {
                if ($null -eq $value) { Remove-Item -LiteralPath "Env:$Variable" }
                else { [Environment]::SetEnvironmentVariable($Variable, $value) }
                foreach ($load in 1..2) { $null = Get-ToolInitScript @options }
                (Read-InitCacheEntry $target).Key
            }
            @($keys | Sort-Object -Unique).Count | Should -Be 4
            [IO.File]::ReadAllLines($calls).Count | Should -Be 4
        }

        It 'invalidates an eligible entry after a PATH change or an equal-size global TOML edit with unchanged mtime' {
            [void][IO.Directory]::CreateDirectory($env:MISE_CONFIG_DIR)
            $config = Join-Path $env:MISE_CONFIG_DIR 'config.toml'
            [IO.File]::WriteAllText($config, '# alpha')
            $original = Get-Item -LiteralPath $config
            $null = Get-ToolInitScript @options
            $null = Get-ToolInitScript @options
            [IO.File]::ReadAllLines($calls).Count | Should -Be 1
            $env:PATH += ';fixture'
            $null = Get-ToolInitScript @options
            [IO.File]::ReadAllLines($calls).Count | Should -Be 2
            [IO.File]::WriteAllText($config, '# bravo')
            [IO.File]::SetLastWriteTimeUtc($config, $original.LastWriteTimeUtc)
            $changed = Get-Item -LiteralPath $config
            $changed.Length | Should -Be $original.Length
            $changed.LastWriteTimeUtc.Ticks | Should -Be $original.LastWriteTimeUtc.Ticks
            $null = Get-ToolInitScript @options
            $null = Get-ToolInitScript @options
            [IO.File]::ReadAllLines($calls).Count | Should -Be 3
        }

        It 'bypasses an absent and a valid mise entry for <Case>' -ForEach @(
            @{ Case = 'inherited session'; Variable = '__MISE_SESSION'; Value = 'inherited' }
            @{ Case = 'environment selection'; Variable = 'MISE_ENV'; Value = 'fixture' }
            @{ Case = 'shell selection'; Variable = 'MISE_SHELL'; Value = 'pwsh' }
            @{ Case = 'command-not-found setting'; Variable = 'MISE_NOT_FOUND_AUTO_INSTALL'; Value = 'false' }
            @{ Case = 'session encryption'; Variable = 'MISE_ENV_CACHE'; Value = 'true' }
            @{ Case = 'custom shims'; Variable = 'MISE_SHIMS_DIR'; Value = 'custom-shims' }
            @{ Case = 'unknown mise setting'; Variable = 'MISE_FIXTURE_UNKNOWN'; Value = '' }
            @{ Case = 'project mise.toml'; Variable = $null; Value = '[settings]' }
            @{ Case = 'relative XDG_CONFIG_HOME'; Variable = 'XDG_CONFIG_HOME'; Value = '~/.config' }
            @{ Case = 'relative MISE_CONFIG_DIR'; Variable = 'MISE_CONFIG_DIR'; Value = 'relative' }
            @{ Case = 'drive-relative MISE_CONFIG_DIR'; Variable = 'MISE_CONFIG_DIR'; Value = 'C:config' }
        ) {
            $null = Get-ToolInitScript @options
            $seed = [IO.File]::ReadAllBytes($target)
            [IO.File]::Delete($target)
            if ($Variable) { [Environment]::SetEnvironmentVariable($Variable, $Value) }
            else { [IO.File]::WriteAllText((Join-Path $caseRoot 'mise.toml'), $Value) }
            [IO.File]::WriteAllText($output, "'fresh'")
            foreach ($seeded in $false, $true) {
                if ($seeded) { [IO.File]::WriteAllBytes($target, $seed) }
                $before = [IO.File]::ReadAllLines($calls).Count
                foreach ($load in 1..2) { Get-ToolInitScript @options | Should -BeExactly "'fresh'" }
                [IO.File]::ReadAllLines($calls).Count | Should -Be ($before + 2)
                [IO.File]::Exists($target) | Should -Be $seeded
                if ($seeded) { [Linq.Enumerable]::SequenceEqual[byte]($seed, [IO.File]::ReadAllBytes($target)) | Should -BeTrue }
            }
        }
    }

    It 'uses the default global config for empty <Variable> outside the home directory' -ForEach @(
        @{ Variable = 'XDG_CONFIG_HOME' }
        @{ Variable = 'MISE_CONFIG_DIR' }
    ) {
        $fixtureHome = Join-Path $caseRoot 'home'
        $config = [IO.Directory]::CreateDirectory((Join-Path $fixtureHome '.config/mise'))
        [IO.File]::WriteAllText((Join-Path $config 'config.toml'), '[settings]')
        [IO.File]::Copy($generator, (Join-Path $bin 'mise.cmd'))
        $runner = Join-Path $caseRoot 'mise-override.ps1'
        [IO.File]::WriteAllText($runner, @'
param($Helper, $Variable)
$ErrorActionPreference = 'Stop'
. $Helper
Get-ChildItem Env: | Where-Object Name -Match '^(__)?MISE_|^XDG_CONFIG_HOME$' | Remove-Item
[Environment]::SetEnvironmentVariable($Variable, '')
$options = @{ Executable = Join-Path $PSScriptRoot 'bin/mise.cmd'; Arguments = 'activate', 'pwsh'; LocalData = Join-Path $PSScriptRoot 'local data' }
$null = Get-ToolInitScript @options
$null = Get-ToolInitScript @options
[IO.File]::AppendAllText((Join-Path $HOME '.config/mise/config.toml'), "`n# changed")
$null = Get-ToolInitScript @options
'@)
        $helper = Join-Path $PSScriptRoot '../../../dot_config/oh-my-devenv/powershell/init-cache.ps1'
        $null = Invoke-NativeCommand -Executable (Join-Path $PSHOME 'pwsh.exe') -WorkingDirectory $caseRoot `
            -Arguments @('-NoProfile', '-File', $runner, $helper, $Variable) -Environment @{ USERPROFILE = $fixtureHome }
        [IO.File]::ReadAllLines($calls).Count | Should -Be 2
        [IO.File]::Exists((Join-Path $directory 'mise.ps1')) | Should -BeTrue
    }

    It 'uses the generator when a cache reader cannot open the file' {
        $null = Get-ToolInitScript @options
        $before = [IO.File]::ReadAllText($target)
        $lock = [IO.File]::Open($target, 'Open', 'Read', 'None')
        try { (Get-ToolInitScript @options -WarningAction SilentlyContinue) | Should -Match 'generated' }
        finally { $lock.Dispose() }
        [IO.File]::ReadAllText($target) | Should -BeExactly $before
        [IO.File]::ReadAllLines($calls).Count | Should -Be 2
    }
}

Describe 'Lazy native completions' {
    BeforeEach {
        $source = Join-Path $PSScriptRoot '../../../dot_config/oh-my-devenv/powershell'
        foreach ($file in 'profile.ps1', 'completions.ps1', 'init-cache.ps1', 'overlay-audit.ps1') {
            [IO.File]::Copy((Join-Path $source $file), (Join-Path $TestDrive $file), $true)
        }
        [IO.File]::WriteAllText((Join-Path $TestDrive 'environment.ps1'), @'
function Read-ManagedGoStack { param([string]$Path) $false }
function Get-ManagedProfilePathEntry { param([switch]$Go) }
function ConvertTo-PathKey { param([string]$Path) $Path }
function Get-PathApplication { param([string]$Name, [switch]$Optional) }
'@)
        . (Join-Path $source 'completions.ps1')
        $directory = [IO.Directory]::CreateDirectory((Get-PowerShellCompletionDirectory $TestDrive)).FullName
        $header = (Get-PowerShellCompletionMarker) + "`n"
        $runner = Join-Path $TestDrive 'run.ps1'
        $child = @{
            Executable = (Get-Process -Id $PID).Path
            Arguments = @('-NoProfile', '-File', $runner)
            Environment = @{
                OH_MY_DEVENV_PROBE_PROMPT = '1'
                OH_MY_DEVENV_PROBE_COMPLETION_LOCAL_DATA = $TestDrive
            }
            TimeoutSeconds = 30
        }
    }

    It 'loads once on the first Tab, retains helpers, and reads the updated script on profile reload' {
        $completion = Join-Path $directory 'fixturecmd.ps1'
        [IO.File]::WriteAllText($completion, $header + @'
$null = @{}.MissingProperty # Upstream scripts can depend on the default strict mode.
$global:fixtureLoads++
$fixtureSubcommand = 'original'
function Get-FixtureSubcommand { $fixtureSubcommand }
Register-ArgumentCompleter -Native -CommandName fixturecmd -ScriptBlock {
    param($word, $ast, $cursor)
    $tip = "$word|$($ast.Extent.StartScriptPosition.GetFullScript())|$cursor"
    [Management.Automation.CompletionResult]::new((Get-FixtureSubcommand), 'fixture', 'ParameterValue', $tip)
}
'@)
        [IO.File]::WriteAllText($runner, @'
param($Completion)
$ErrorActionPreference = 'Stop'
$global:fixtureLoads = 0
$cases = @(
    @{ Line = 'fixturecmd '; Word = ''; Cursor = 11 }
    @{ Line = '  echo hi; fixturecmd ''two words'' sub tail'; Word = 'sub'; Cursor = 37 }
    @{ Line = 'fixturecmd.exe sub'; Word = 'sub'; Cursor = 18 }
)
foreach ($case in $cases) {
    $before = $global:fixtureLoads
    . (Join-Path $PSScriptRoot 'profile.ps1')
    if ($env:OH_MY_DEVENV_COMPLETIONS_LOADED -cne '1' -or $global:fixtureLoads -ne $before) { throw 'Expected lazy registration.' }
    $expected = if ($before -eq 0) { 'original' } else { 'updated' }
    foreach ($press in 1..2) {
        $result = (TabExpansion2 $case.Line $case.Cursor).CompletionMatches
        $tip = "$($case.Word)|$($case.Line)|$($case.Cursor)"
        if ($result.Count -ne 1 -or $result[0].CompletionText -cne $expected -or $result[0].ResultType -ne 'ParameterValue' -or
            $result[0].ToolTip -cne $tip -or $global:fixtureLoads -ne ($before + 1)) { throw "Incorrect Tab $press for '$tip'." }
    }
    $null = @{}.MissingProperty # The profile and the first Tab must preserve the caller's strict mode.
    [IO.File]::WriteAllText($Completion, [IO.File]::ReadAllText($Completion).Replace("'original'", "'updated'"))
}
'@)
        $child.Arguments += $completion
        (Invoke-NativeCommand @child).Stderr | Should -BeNullOrEmpty
    }

    It 'preserves both suppressed and ordinary filename completion on the first and second Tab' {
        [IO.File]::WriteAllText((Join-Path $directory 'fixturecmd.ps1'), $header + @'
Register-ArgumentCompleter -CommandName fixturecmd -ScriptBlock {
    param($word)
    $global:fixtureCalls++
    if (-not $word) { '' } # Cobra emits an empty string to suppress filename completion.
}
'@)
        $working = [IO.Directory]::CreateDirectory((Join-Path $TestDrive 'files')).FullName
        [IO.File]::WriteAllText((Join-Path $working 'alpha.txt'), '')
        $child.WorkingDirectory = $working
        [IO.File]::WriteAllText($runner, @'
$ErrorActionPreference = 'Stop'
foreach ($word in '', 'alpha') {
    . (Join-Path $PSScriptRoot 'profile.ps1')
    $global:fixtureCalls = 0
    $line = "fixturecmd $word"
    foreach ($press in 1..2) {
        $result = TabExpansion2 $line $line.Length -ErrorAction SilentlyContinue
        $items = @(if ($result) { $result.CompletionMatches })
        if ($global:fixtureCalls -ne $press) { throw "Fixture completer missed Tab $press." }
        if ($word) {
            if ($items.Count -ne 1 -or $items[0].ResultType -ne 'ProviderItem' -or $items[0].ListItemText -cne 'alpha.txt') {
                throw "Expected alpha.txt on Tab $press."
            }
        } elseif ($items.Count) { throw "Suppressed Tab $press returned '$($items.CompletionText)'." }
    }
}
'@)
        (Invoke-NativeCommand @child).Stderr | Should -BeNullOrEmpty
    }

    It 'disarms a loader before a script requests nested completion without registering a replacement' {
        [IO.File]::WriteAllText((Join-Path $directory 'fixturecmd.ps1'), $header + @'
$global:fixtureLoads++
if ($global:fixtureLoads -gt 1) { throw 'Re-entered the same completion script.' }
$null = TabExpansion2 'fixturecmd ' 11
'@)
        [IO.File]::WriteAllText($runner, @'
$global:fixtureLoads = 0
. (Join-Path $PSScriptRoot 'profile.ps1')
foreach ($press in 1..2) {
    $null = TabExpansion2 'fixturecmd ' 11
    if ($global:fixtureLoads -ne 1) { throw "Unexpected load count after Tab $press." }
}
'@)
        (Invoke-NativeCommand @child).Stderr | Should -BeNullOrEmpty
    }

    It 'skips a file that loses its ownership marker before first Tab' {
        $completion = Join-Path $directory 'fixturecmd.ps1'
        [IO.File]::WriteAllText($completion, $header + '# owned')
        [IO.File]::WriteAllText($runner, @'
param($Completion)
. (Join-Path $PSScriptRoot 'profile.ps1')
[IO.File]::WriteAllText($Completion, '$global:fixtureLoaded = $true')
$null = TabExpansion2 'fixturecmd ' 11
if ($global:fixtureLoaded) { throw 'Loaded an unowned script.' }
'@)
        $child.Arguments += $completion
        (Invoke-NativeCommand @child).Stderr | Should -BeNullOrEmpty
    }

    It 'skips completion registration in a redirected script host' {
        $child.Environment.OH_MY_DEVENV_PROBE_PROMPT = $null
        [IO.File]::AppendAllText((Join-Path $TestDrive 'completions.ps1'), "`nthrow 'Redirected profile invoked the loader.'")
        [IO.File]::WriteAllText($runner, @'
$ErrorActionPreference = 'Stop'
if (-not [Console]::IsOutputRedirected) { throw 'Expected redirected output.' }
. (Join-Path $PSScriptRoot 'profile.ps1')
if ($env:OH_MY_DEVENV_COMPLETIONS_LOADED) { throw 'Redirected profile registered completions.' }
'@)
        (Invoke-NativeCommand @child).Stderr | Should -BeNullOrEmpty
    }
}
