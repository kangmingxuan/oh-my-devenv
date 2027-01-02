[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '',
    Justification = 'Pester shares fixture variables with the individual tests.')]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

BeforeAll {
    . (Join-Path $PSScriptRoot '../common.ps1')
    . (Join-Path $PSScriptRoot 'TestRunner.ps1')
    $pwsh = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
    $pesterPath = Join-Path (Get-Module -Name Pester).ModuleBase 'Pester.psd1'
    $child = Join-Path $PSScriptRoot 'Invoke-PesterChild.ps1'
}

Describe 'Pester file resolution' {
    It 'expands directories in ordinal order and keeps the first occurrence of each full path' {
        $directory = [IO.Directory]::CreateDirectory((Join-Path $TestDrive 'nested')).FullName
        $first = Join-Path $TestDrive 'a.Tests.ps1'
        $second = Join-Path $directory 'b.Tests.ps1'
        $third = Join-Path $TestDrive 'z.Tests.ps1'
        $explicit = Join-Path $TestDrive 'explicit.ps1'
        foreach ($file in $first, $second, $third, $explicit) { [IO.File]::WriteAllText($file, '') }

        $result = @(Resolve-PesterTestFile -Path @($explicit, $directory, $TestDrive, (Join-Path $directory '../z.Tests.ps1')))
        ($result -join '|') | Should -BeExactly (@($explicit, $second, $first, $third) -join '|')
    }

    It 'rejects an empty selection or a directory without test files' {
        $empty = [IO.Directory]::CreateDirectory((Join-Path $TestDrive 'empty')).FullName
        { Resolve-PesterTestFile -Path @($empty) } | Should -Throw '*No Pester test files resolved*'
        { Resolve-PesterTestFile -Path @() } | Should -Throw '*No Pester test files resolved*'
    }
}

Describe 'Pester process execution' {
    BeforeEach {
        $caseRoot = [IO.Directory]::CreateDirectory((Join-Path $TestDrive ([guid]::NewGuid().ToString('N').Substring(0, 8)))).FullName
        $fixture = [IO.Directory]::CreateDirectory((Join-Path $caseRoot 'tests')).FullName
        $runRoot = [IO.Directory]::CreateDirectory((Join-Path $caseRoot 'run')).FullName
        $options = @{
            Executable = $pwsh
            PesterArguments = @('-NoProfile', '-NonInteractive', '-File', $child, '-ModulePath', $pesterPath, '-CI')
            TempRoot = $runRoot
        }
    }

    It 'rejects zero jobs before starting a child' {
        $file = Join-Path $fixture 'unused.Tests.ps1'
        [IO.File]::WriteAllText($file, '')
        { Invoke-PesterTestFile @options -Path $file -Jobs 0 } | Should -Throw -ErrorId 'ParameterArgumentValidationError,Invoke-PesterTestFile'
        [IO.Directory]::GetFileSystemEntries($runRoot) | Should -BeNullOrEmpty
    }

    It 'requires Jobs when called without the entry point' {
        $command = @'
$ErrorActionPreference = 'Stop'
. $env:OMD_TEST_RUNNER_PATH
try {
    Invoke-PesterTestFile
} catch [Management.Automation.ParameterBindingException] {
    if ($_.FullyQualifiedErrorId -eq 'MissingMandatoryParameter,Invoke-PesterTestFile') { exit 0 }
    throw
}
throw 'Expected a mandatory parameter binding error for Jobs.'
'@
        $environment = Get-PesterChildEnvironment -Root $runRoot -IsolateTemp
        $environment.OMD_TEST_RUNNER_PATH = Join-Path $PSScriptRoot 'TestRunner.ps1'
        $null = Invoke-NativeCommand -Executable $pwsh -Arguments @('-NoProfile', '-NonInteractive', '-Command', $command) `
            -Environment $environment -WorkingDirectory $runRoot -CloseStandardInput -TimeoutSeconds 30
    }

    It 'runs <Count> files in one live child when Jobs is <Jobs>' -ForEach @(
        @{ Count = 2; Jobs = 1 }
        @{ Count = 1; Jobs = 4 }
    ) {
        $tests = foreach ($index in 1..$Count) {
            $file = Join-Path $fixture "$index [literal].Tests.ps1"
            [IO.File]::WriteAllText($file, @'
Describe 'Single process fixture' {
    It 'records its PID' {
        [IO.File]::WriteAllText("$PSCommandPath.pid", "$PID")
        $HOME | Should -Be $env:HOME
    }
}
'@)
            $file
        }
        Invoke-PesterTestFile @options -Path $tests -Jobs $Jobs

        $pids = @($tests | ForEach-Object { [IO.File]::ReadAllText("$_.pid") })
        @($pids | Select-Object -Unique).Count | Should -Be 1
        [IO.File]::Exists((Join-Path $runRoot 'testResults.xml')) | Should -BeTrue
        [IO.Directory]::Exists((Join-Path $runRoot '1')) | Should -BeFalse
    }

    It 'releases a worker slot when a descendant keeps the output pipes open' {
        $fakeChild = Join-Path $caseRoot 'pipe-child.ps1'
        [IO.File]::WriteAllText($fakeChild, @'
param($PathsFile, $SummaryPath, [switch]$Sleeper)

$ErrorActionPreference = 'Stop'
$ready = Join-Path $PSScriptRoot 'sleeper.pid'
if ($Sleeper) {
    [Console]::Out.Write('inherited stdout')
    [Console]::Error.Write('inherited stderr')
    [IO.File]::WriteAllText($ready, "$PID")
    Start-Sleep -Seconds 60
    [IO.File]::WriteAllText((Join-Path $PSScriptRoot 'sleeper.finished'), '')
    exit 0
}
if ((ConvertFrom-Json ([IO.File]::ReadAllText($PathsFile)) -NoEnumerate)[0].EndsWith('pipes.Tests.ps1')) {
    $start = [Diagnostics.ProcessStartInfo]::new((Get-Process -Id $PID).Path)
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    # Set up standard handles explicitly so Windows passes the worker's output pipes through.
    $start.RedirectStandardInput = $true
    foreach ($argument in '-NoProfile', '-NonInteractive', '-File', $PSCommandPath, '-Sleeper') {
        $start.ArgumentList.Add($argument)
    }
    $sleeperProcess = [Diagnostics.Process]::Start($start)
    try {
        $sleeperProcess.StandardInput.Close()
        $timer = [Diagnostics.Stopwatch]::StartNew()
        while (-not [IO.File]::Exists($ready)) {
            if ($timer.Elapsed.TotalSeconds -gt 15) {
                $sleeperProcess.Kill($true)
                throw 'Sleeper did not start.'
            }
            Start-Sleep -Milliseconds 50
        }
    } finally {
        $sleeperProcess.Dispose()
    }
}
$summary = @{
    PassedCount = 1; FailedCount = 0; SkippedCount = 0
    FailedBlocksCount = 0; FailedContainersCount = 0; Result = 'Passed'
}
[IO.File]::WriteAllText($SummaryPath, ($summary | ConvertTo-Json -Compress))
'@)
        $options.PesterArguments = @('-NoProfile', '-NonInteractive', '-File', $fakeChild)
        $tests = foreach ($name in 'pipes', 'other') {
            $file = Join-Path $fixture "$name.Tests.ps1"
            [IO.File]::WriteAllText($file, '')
            $file
        }
        $ready = Join-Path $caseRoot 'sleeper.pid'
        try {
            $log = Invoke-PesterTestFile @options -Path $tests -Jobs 2 3>&1 6>&1 | Out-String
            [IO.File]::Exists($ready) | Should -BeTrue
            [IO.File]::Exists((Join-Path $caseRoot 'sleeper.finished')) | Should -BeFalse
            $log | Should -Match 'Timed out draining output.*pipes\.Tests\.ps1'
            $log | Should -Match 'inherited stdout'
            $log | Should -Match 'inherited stderr'
            foreach ($name in 'stdout.log', 'stderr.log') {
                $logPath = Join-Path $runRoot "1/$name"
                [IO.File]::Exists($logPath) | Should -BeTrue
                [IO.File]::Delete($logPath)
                [IO.File]::Exists($logPath) | Should -BeFalse
            }
            [IO.File]::Exists((Join-Path $caseRoot 'sleeper.finished')) | Should -BeFalse
        } finally {
            # Windows can remove the worker directory after the sleeper exits.
            if ([IO.File]::Exists($ready)) {
                $process = Get-Process -Id ([int][IO.File]::ReadAllText($ready)) -ErrorAction SilentlyContinue
                if ($process) {
                    try {
                        if (-not $process.HasExited) { $process.Kill($true) }
                        if (-not $process.WaitForExit(5000)) { throw 'Sleeper did not exit during cleanup.' }
                    } finally {
                        $process.Dispose()
                    }
                }
            }
            [IO.Directory]::Delete($runRoot, $true)
        }
    }

    It 'accepts a passing file and a skipped-only file with <Jobs> jobs' -ForEach @(@{ Jobs = 1 }, @{ Jobs = 2 }) {
        $pass = Join-Path $fixture 'pass.Tests.ps1'
        $skip = Join-Path $fixture 'skip.Tests.ps1'
        [IO.File]::WriteAllText($pass, "Describe 'pass' { It 'passes' { 1 | Should -Be 1 } }")
        [IO.File]::WriteAllText($skip, "Describe 'skip' { It 'skips' -Skip {} }")

        $log = Invoke-PesterTestFile @options -Path @($pass, $skip) -Jobs $Jobs 6>&1 | Out-String
        if ($Jobs -eq 2) { $log | Should -Match 'Tests Passed: 1, Failed: 0, Skipped: 1' }
    }

    It 'rejects an all-skipped suite with <Jobs> jobs' -ForEach @(@{ Jobs = 1 }, @{ Jobs = 2 }) {
        $tests = foreach ($name in 'first', 'second') {
            $file = Join-Path $fixture "$name.Tests.ps1"
            [IO.File]::WriteAllText($file, "Describe 'skip' { It 'skips' -Skip {} }")
            $file
        }
        $expected = if ($Jobs -eq 1) { '*exited with code 1*' } else { '*Pester did not run any passing tests*' }
        { Invoke-PesterTestFile @options -Path $tests -Jobs $Jobs } | Should -Throw $expected
    }

    It 'runs the next file as soon as a slot frees and prints each log as a block' {
        $tests = foreach ($label in 'A', 'B', 'C') {
            $file = Join-Path $fixture "$label.Tests.ps1"
            [IO.File]::WriteAllText($file, @'
Describe 'Parallel process fixture' {
    It 'runs in a private environment and coordinates through the test fixture' {
        $name = [IO.Path]::GetFileName($PSCommandPath).Substring(0, 1)
        $working = [Environment]::CurrentDirectory
        $HOME | Should -Be (Join-Path $working 'home')
        $env:USERPROFILE | Should -Be $HOME
        $env:APPDATA | Should -Be (Join-Path $HOME 'AppData/Roaming')
        $env:LOCALAPPDATA | Should -Be (Join-Path $HOME 'AppData/Local')
        $env:TEMP | Should -Be (Join-Path $working 'temp')
        $env:TMP | Should -Be $env:TEMP
        [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath()) | Should -Be $env:TEMP
        $env:GIT_CONFIG_GLOBAL | Should -Be (Join-Path $working 'gitconfig')
        $env:GIT_CONFIG_NOSYSTEM | Should -BeExactly '1'
        $env:NO_COLOR | Should -BeExactly '1'
        $env:GIT_DIR | Should -BeNullOrEmpty
        $env:XDG_CONFIG_HOME | Should -BeNullOrEmpty
        $env:GOPATH | Should -BeNullOrEmpty

        $start = [Diagnostics.Stopwatch]::StartNew()
        $marker = Join-Path $PSScriptRoot "$name.ready"
        [IO.File]::WriteAllText($marker, "$PID")
        $dependency = switch ($name) {
            A { 'C' }
            B { 'A' }
            C { 'B' }
        }
        $dependencyMarker = Join-Path $PSScriptRoot "$dependency.ready"
        while (-not [IO.File]::Exists($dependencyMarker)) {
            if ($start.Elapsed.TotalSeconds -ge 20) { throw "$name timed out waiting for $dependency." }
            Start-Sleep -Milliseconds 50
        }
        if ($name -eq 'C') {
            Get-Process -Id ([int][IO.File]::ReadAllText($dependencyMarker)) -ErrorAction SilentlyContinue |
                Should -BeNullOrEmpty
        }
        [Console]::Out.WriteLine("stdout-$name-$('x' * 131072)")
        [Console]::Error.WriteLine("stderr-$name-café-$('y' * 131072)")
    }
    It 'counts skipped cases' -Skip {}
}
'@)
            $file
        }
        $log = Invoke-PesterTestFile @options -Path $tests -Jobs 2 6>&1 | Out-String

        $log | Should -Match '(?s)\[start\] \[1/3\] A\.Tests\.ps1.*?\[start\] \[2/3\] B\.Tests\.ps1.*?==> \[2/3\] B\.Tests\.ps1.*?\[start\] \[3/3\] C\.Tests\.ps1'
        $log | Should -Match '(?s)==> \[2/3\] B\.Tests\.ps1.*?stdout-B-.*?stderr-B-café-.*?==> \['
        foreach ($label in 'A', 'B', 'C') {
            $log | Should -Match "(?s)$label\.Tests\.ps1 \([^\r\n]+\)\r?\n(?:(?!==> \[).)*stdout-$label-(?:(?!==> \[).)*stderr-$label-café-"
        }
        $log | Should -Match 'Tests Passed: 3, Failed: 0, Skipped: 3\. Failed blocks: 0, failed containers: 0, failed files: 0/3\. Elapsed:'
        foreach ($index in 1..3) {
            [IO.File]::Exists((Join-Path $runRoot "$index/testResults.xml")) | Should -BeTrue
            [IO.File]::Exists((Join-Path $runRoot "$index/summary.json")) | Should -BeTrue
        }
    }

    It 'counts a failed Pester block even when every test assertion passes' {
        $pass = Join-Path $fixture 'pass.Tests.ps1'
        $fail = Join-Path $fixture 'block.Tests.ps1'
        [IO.File]::WriteAllText($pass, "Describe 'pass' { It 'passes' { 1 | Should -Be 1 } }")
        [IO.File]::WriteAllText($fail, @'
Describe 'failing teardown' {
    It 'passes' { 1 | Should -Be 1 }
    AfterAll { throw 'Fixture teardown failed.' }
}
'@)
        $messages = [Collections.Generic.List[string]]::new()
        {
            Invoke-PesterTestFile @options -Path @($fail, $pass) -Jobs 2 6>&1 |
                ForEach-Object { $messages.Add("$_") }
        } | Should -Throw '*Pester failed in 1 of 2 test files*'
        $log = $messages -join "`n"
        $log | Should -Match '\[failed\] \[1/2\] block\.Tests\.ps1'
        $log | Should -Match 'Tests Passed: 2, Failed: 0, Skipped: 0\. Failed blocks: 1, failed containers: 0, failed files: 1/2\.'
    }

    It 'reports a <Case> Pester file and still runs every selected file' -ForEach @(
        @{ Case = 'failing'; Content = "Describe 'fail' { It 'fails' { 1 | Should -Be 2 } }"; Failed = 1 }
        @{ Case = 'zero-test'; Content = ''; Failed = 0 }
    ) {
        $pass = Join-Path $fixture 'pass.Tests.ps1'
        $fail = Join-Path $fixture 'fail.Tests.ps1'
        [IO.File]::WriteAllText($pass, "Describe 'pass' { It 'passes' { 1 | Should -Be 1 } }")
        [IO.File]::WriteAllText($fail, $Content)
        $messages = [Collections.Generic.List[string]]::new()
        {
            Invoke-PesterTestFile @options -Path @($fail, $pass) -Jobs 2 6>&1 |
                ForEach-Object { $messages.Add("$_") }
        } | Should -Throw '*Pester failed in 1 of 2 test files*'
        $log = $messages -join "`n"
        $log | Should -Match '\[failed\] \[1/2\] fail\.Tests\.ps1'
        $log | Should -Match "Tests Passed: 1, Failed: $Failed, Skipped: 0"
        $log | Should -Match 'Child exited with code 1'
        $log | Should -Match ([regex]::Escape($fail))
    }

    It 'rejects missing, malformed, and unsuccessful summaries and a nonzero exit with a passing summary' {
        $fakeChild = Join-Path $caseRoot 'fake-child.ps1'
        [IO.File]::WriteAllText($fakeChild, @'
param($PathsFile, $SummaryPath)

$file = (ConvertFrom-Json ([IO.File]::ReadAllText($PathsFile)) -NoEnumerate)[0]
$summary = @{
    PassedCount = 1; FailedCount = 0; SkippedCount = 0
    FailedBlocksCount = 0; FailedContainersCount = 0; Result = 'Passed'
}
switch ([IO.Path]::GetFileName($file)) {
    'missing.Tests.ps1' { exit 0 }
    'invalid.Tests.ps1' { $summary.PassedCount = '1' }
    'empty.Tests.ps1' { $summary.PassedCount = 0 }
    'failed.Tests.ps1' { $summary.FailedCount = 1 }
    'result.Tests.ps1' { $summary.Result = 'Failed' }
    'block.Tests.ps1' { $summary.FailedBlocksCount = 1 }
    'container.Tests.ps1' { $summary.FailedContainersCount = 1 }
}
[IO.File]::WriteAllText($SummaryPath, ($summary | ConvertTo-Json -Compress))
if ($file.EndsWith('exit.Tests.ps1')) { exit 17 }
'@)
        $options.PesterArguments = @('-NoProfile', '-NonInteractive', '-File', $fakeChild)
        $tests = foreach ($name in 'missing', 'invalid', 'empty', 'failed', 'result', 'block', 'container', 'exit', 'pass') {
            $file = Join-Path $fixture "$name.Tests.ps1"
            [IO.File]::WriteAllText($file, '')
            $file
        }

        $messages = [Collections.Generic.List[string]]::new()
        {
            Invoke-PesterTestFile @options -Path $tests -Jobs 2 6>&1 | ForEach-Object { $messages.Add("$_") }
        } | Should -Throw '*Pester failed in 8 of 9 test files*'
        $log = $messages -join "`n"
        $log | Should -Match 'Missing or invalid Pester summary.*1[/\\]summary.json'
        $log | Should -Match 'Expected a non-negative integer for PassedCount'
        $log | Should -Match 'Child exited with code 17'
        $log | Should -Match 'Failed blocks: 1, failed containers: 1, failed files: 8/9\.'
        $log | Should -Match '==> \[9/9\] pass\.Tests\.ps1'
    }

    It 'prints partial output and terminates the active process tree if reporting another worker fails' {
        $fakeChild = Join-Path $caseRoot 'tree-child.ps1'
        [IO.File]::WriteAllText($fakeChild, @'
param($PathsFile, $SummaryPath, [switch]$Grandchild)

$ErrorActionPreference = 'Stop'
$grandchildMarker = Join-Path $PSScriptRoot 'grandchild.pid'
if ($Grandchild) {
    [IO.File]::WriteAllText($grandchildMarker, "$PID")
    Start-Sleep -Seconds 60
    exit 0
}
$file = (ConvertFrom-Json ([IO.File]::ReadAllText($PathsFile)) -NoEnumerate)[0]
if ($file.EndsWith('long.Tests.ps1')) {
    [IO.File]::WriteAllText((Join-Path $PSScriptRoot 'worker.pid'), "$PID")
    [Console]::Out.Write('partial worker stdout')
    [Console]::Error.Write('partial worker stderr')
    $start = [Diagnostics.ProcessStartInfo]::new((Get-Process -Id $PID).Path)
    $start.UseShellExecute = $false
    foreach ($argument in '-NoProfile', '-NonInteractive', '-File', $PSCommandPath, '-Grandchild') {
        $start.ArgumentList.Add($argument)
    }
    $child = [Diagnostics.Process]::Start($start)
    try { $child.WaitForExit() } finally { $child.Dispose() }
    exit 0
}
$timer = [Diagnostics.Stopwatch]::StartNew()
while (-not [IO.File]::Exists($grandchildMarker)) {
    if ($timer.Elapsed.TotalSeconds -gt 20) { throw 'Grandchild did not start.' }
    Start-Sleep -Milliseconds 50
}
$summary = @{
    PassedCount = 1; FailedCount = 0; SkippedCount = 0
    FailedBlocksCount = 0; FailedContainersCount = 0; Result = 'Passed'
}
[IO.File]::WriteAllText($SummaryPath, ($summary | ConvertTo-Json -Compress))
'@)
        $options.PesterArguments = @('-NoProfile', '-NonInteractive', '-File', $fakeChild)
        $tests = foreach ($name in 'long', 'short') {
            $file = Join-Path $fixture "$name.Tests.ps1"
            [IO.File]::WriteAllText($file, '')
            $file
        }
        Mock Write-Host {}
        Mock Write-Host { throw 'Stopped while reporting short worker.' } -ParameterFilter {
            $Object -like '==>*short.Tests.ps1*'
        }
        $console = [Console]::Out
        $output = [IO.StringWriter]::new()
        try {
            [Console]::SetOut($output)
            { Invoke-PesterTestFile @options -Path $tests -Jobs 2 } | Should -Throw '*Stopped while reporting short worker*'
        } finally {
            [Console]::SetOut($console)
            $output.Dispose()
        }

        foreach ($name in 'worker.pid', 'grandchild.pid') {
            $childId = [int][IO.File]::ReadAllText((Join-Path $caseRoot $name))
            $process = Get-Process -Id $childId -ErrorAction SilentlyContinue
            if ($process) {
                try { $process.WaitForExit(5000) | Should -BeTrue } finally { $process.Dispose() }
            }
        }
        $log = $output.ToString()
        $log | Should -Match '(?s)\[interrupted\] \[1/2\] long\.Tests\.ps1.*partial worker stdout.*partial worker stderr'
        $log | Should -Not -Match '\[interrupted\].*short\.Tests\.ps1'
    }
}
