Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Resolve-PesterTestFile {
    param([string[]]$Path)

    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($entry in $Path) {
        $item = Get-Item -LiteralPath $entry -Force -ErrorAction Stop
        if ($item.PSProvider.Name -ne 'FileSystem') {
            throw "Pester test path '$entry' must be a file or directory."
        }
        if ($item.PSIsContainer) {
            [string[]]$files = @(Get-ChildItem -LiteralPath $item.FullName -Recurse -File -Filter '*.Tests.ps1' |
                ForEach-Object FullName)
            [Array]::Sort($files, [StringComparer]::Ordinal)
        } else {
            $files = @($item.FullName)
        }
        foreach ($file in $files) {
            $fullPath = [IO.Path]::GetFullPath($file)
            if ($seen.Add($fullPath)) { $fullPath }
        }
    }
    if ($seen.Count -eq 0) {
        throw 'No Pester test files resolved. Pass a test file or a directory containing *.Tests.ps1 to -Path.'
    }
}

function Get-PesterChildEnvironment {
    param([string]$Root, [switch]$IsolateTemp)

    $testHome = [IO.Directory]::CreateDirectory((Join-Path $Root 'home')).FullName
    $environment = @{
        NO_COLOR = '1'
        HOME = $testHome
        USERPROFILE = $testHome
        LOCALAPPDATA = [IO.Directory]::CreateDirectory((Join-Path $testHome 'AppData/Local')).FullName
        APPDATA = [IO.Directory]::CreateDirectory((Join-Path $testHome 'AppData/Roaming')).FullName
        XDG_CONFIG_HOME = $null
        XDG_DATA_HOME = $null
        XDG_STATE_HOME = $null
        XDG_CACHE_HOME = $null
        GIT_DIR = $null
        GIT_WORK_TREE = $null
        GIT_INDEX_FILE = $null
        GIT_OBJECT_DIRECTORY = $null
        GIT_ALTERNATE_OBJECT_DIRECTORIES = $null
        GIT_COMMON_DIR = $null
        GIT_CONFIG_GLOBAL = Join-Path $Root 'gitconfig'
        GIT_CONFIG_NOSYSTEM = '1'
        GIT_CONFIG_COUNT = $null
        GIT_CONFIG_PARAMETERS = $null
        GOPATH = $null
        GOBIN = $null
    }
    if ($IsolateTemp) {
        $testTemp = [IO.Directory]::CreateDirectory((Join-Path $Root 'temp')).FullName
        $environment.TEMP = $testTemp
        $environment.TMP = $testTemp
        $environment.TMPDIR = $testTemp
    }
    $environment
}

function Read-PesterChildSummary {
    param([string]$Path)

    try {
        $summary = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($Path)) -AsHashtable -NoEnumerate -ErrorAction Stop
        if ($summary -isnot [Collections.IDictionary] -or $summary['Result'] -isnot [string]) {
            throw 'Expected a summary object with a Result string.'
        }
        foreach ($key in 'PassedCount', 'FailedCount', 'SkippedCount', 'FailedBlocksCount', 'FailedContainersCount') {
            $count = $summary[$key]
            if (($count -isnot [int] -and $count -isnot [long]) -or $count -lt 0) {
                throw "Expected a non-negative integer for $key."
            }
        }
        $summary
    } catch {
        throw "Missing or invalid Pester summary at '$Path'. $($_.Exception.Message)"
    }
}

function Complete-PesterWorkerCapture {
    param([hashtable]$Worker)

    if ($Worker.CaptureClosed) { return }
    try {
        [Threading.Tasks.Task[]]$tasks = @(
            foreach ($capture in $Worker.Captures) {
                if ($capture.Copy) { $capture.Copy }
            }
        )
        if ($tasks.Count -and -not [Threading.Tasks.Task]::WaitAll($tasks, 2000)) {
            $Worker.CaptureNote = "Timed out draining output for '$($Worker.File)'. Showing the captured output."
        }
    } finally {
        $Worker.CaptureClosed = $true
        try {
            $Worker.Cancellation.Cancel()
        } finally {
            try {
                foreach ($capture in $Worker.Captures) {
                    try {
                        $capture.Pipe.Dispose()
                    } finally {
                        if ($capture.Log) { $capture.Log.Dispose() }
                    }
                }
            } finally {
                $Worker.Cancellation.Dispose()
            }
        }
    }
}

function Write-PesterWorkerOutput {
    param([hashtable]$Worker, [switch]$Interrupted)

    foreach ($capture in $Worker.Captures) {
        if (-not [IO.File]::Exists($capture.Path)) { continue }
        $output = [IO.File]::ReadAllText($capture.Path, [Text.Encoding]::UTF8)
        if (-not $output) { continue }
        $needsNewline = -not $output.EndsWith("`n")
        if ($Interrupted) {
            # A stopped PowerShell pipeline can still write to the console.
            [Console]::Write($output)
            if ($needsNewline) { [Console]::WriteLine() }
        } else {
            Write-Host -NoNewline $output
            if ($needsNewline) { Write-Host }
        }
    }
}

function Invoke-PesterTestFile {
    param(
        [string[]]$Path,
        [Parameter(Mandatory)][ValidateRange(1, [int]::MaxValue)][int]$Jobs,
        [string]$Executable,
        [string[]]$PesterArguments,
        [string]$TempRoot
    )

    $files = @(Resolve-PesterTestFile -Path $Path)
    $limit = [Math]::Min($Jobs, $files.Count)
    # Launch a fresh shell so PowerShell initializes $HOME from the fixture.
    if ($limit -eq 1) {
        $pathsFile = Join-Path $TempRoot 'test-paths.json'
        [IO.File]::WriteAllText($pathsFile, (ConvertTo-Json -InputObject $files -Compress))
        $null = Invoke-NativeCommand -Executable $Executable -Arguments ($PesterArguments + @('-PathsFile', $pathsFile)) `
            -Environment (Get-PesterChildEnvironment -Root $TempRoot) -WorkingDirectory $TempRoot -Live
        return
    }

    $timer = [Diagnostics.Stopwatch]::StartNew()
    $active = [Collections.Generic.List[hashtable]]::new()
    $failed = [Collections.Generic.List[string]]::new()
    $totals = @{
        PassedCount = 0L; FailedCount = 0L; SkippedCount = 0L
        FailedBlocksCount = 0L; FailedContainersCount = 0L
    }
    $countKeys = @($totals.Keys)
    $next = 0
    try {
        while ($next -lt $files.Count -or $active.Count -gt 0) {
            while ($next -lt $files.Count -and $active.Count -lt $limit) {
                $file = $files[$next]
                $next++
                $root = [IO.Directory]::CreateDirectory((Join-Path $TempRoot "$next")).FullName
                $pathsFile = Join-Path $root 'test-paths.json'
                $summaryPath = Join-Path $root 'summary.json'
                [IO.File]::WriteAllText($pathsFile, (ConvertTo-Json -InputObject @($file) -Compress))

                $start = [Diagnostics.ProcessStartInfo]::new($Executable)
                $start.UseShellExecute = $false
                # Keep Windows console settings and input private to each worker.
                $start.CreateNoWindow = $true
                $start.WorkingDirectory = $root
                $start.RedirectStandardInput = $true
                $start.RedirectStandardOutput = $true
                $start.RedirectStandardError = $true
                foreach ($argument in $PesterArguments + @('-PathsFile', $pathsFile, '-SummaryPath', $summaryPath)) {
                    $start.ArgumentList.Add($argument)
                }
                foreach ($entry in (Get-PesterChildEnvironment -Root $root -IsolateTemp).GetEnumerator()) {
                    if ($null -eq $entry.Value) {
                        [void]$start.Environment.Remove($entry.Key)
                    } else {
                        $start.Environment[$entry.Key] = $entry.Value
                    }
                }

                $process = [Diagnostics.Process]::new()
                $process.StartInfo = $start
                $worker = @{
                    Process = $process; Started = $false; File = $file; Index = $next; SummaryPath = $summaryPath
                    Timer = [Diagnostics.Stopwatch]::StartNew()
                    Captures = [Collections.Generic.List[hashtable]]::new()
                    Cancellation = [Threading.CancellationTokenSource]::new()
                    CaptureClosed = $false; CaptureNote = ''; StopNote = ''
                }
                $active.Add($worker)
                Write-Host "[start] [$next/$($files.Count)] $([IO.Path]::GetFileName($file))"
                $worker.Started = $process.Start()
                if (-not $worker.Started) { throw "Could not start Pester for '$file'." }
                foreach ($capture in @(
                    @{ Path = Join-Path $root 'stdout.log'; Pipe = $process.StandardOutput.BaseStream; Log = $null; Copy = $null }
                    @{ Path = Join-Path $root 'stderr.log'; Pipe = $process.StandardError.BaseStream; Log = $null; Copy = $null }
                )) {
                    $worker.Captures.Add($capture)
                }
                foreach ($capture in $worker.Captures) {
                    # Disable buffering so bytes already copied remain readable when a pipe stays open.
                    $capture.Log = [IO.FileStream]::new($capture.Path, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write,
                        [IO.FileShare]::ReadWrite, 1, [IO.FileOptions]::Asynchronous)
                    $capture.Copy = $capture.Pipe.CopyToAsync($capture.Log, $worker.Cancellation.Token)
                }
                $process.StandardInput.Close()
                $worker.ExitTask = $process.WaitForExitAsync()
            }

            # Use a bounded wait so PowerShell can process an interrupt.
            $completed = [Threading.Tasks.Task]::WaitAny([Threading.Tasks.Task[]]$active.ExitTask, 100)
            if ($completed -lt 0) { continue }

            $worker = $active[$completed]
            $active.RemoveAt($completed)
            $process = $worker.Process
            try {
                $worker.ExitTask.GetAwaiter().GetResult()
                $worker.Timer.Stop()
                Complete-PesterWorkerCapture -Worker $worker
                $problems = @(
                    if ($process.ExitCode -ne 0) { "Child exited with code $($process.ExitCode)." }
                    try {
                        $summary = Read-PesterChildSummary -Path $worker.SummaryPath
                        foreach ($key in $countKeys) {
                            $totals[$key] += $summary[$key]
                        }
                        if (($summary.PassedCount -eq 0 -and $summary.SkippedCount -eq 0) -or
                            $summary.FailedCount -gt 0 -or $summary.FailedBlocksCount -gt 0 -or
                            $summary.FailedContainersCount -gt 0 -or $summary.Result -cne 'Passed') {
                            "Pester reported $($summary.Result) with $($summary.PassedCount) passed, " +
                                "$($summary.FailedCount) failed, $($summary.SkippedCount) skipped, " +
                                "$($summary.FailedBlocksCount) failed blocks, and $($summary.FailedContainersCount) failed containers."
                        }
                    } catch {
                        $_.Exception.Message
                    }
                )
                $label = if ($problems.Count) { '[failed]' } else { '==>' }
                $seconds = '{0:F1}' -f $worker.Timer.Elapsed.TotalSeconds
                Write-Host "$label [$($worker.Index)/$($files.Count)] $([IO.Path]::GetFileName($worker.File)) (${seconds}s)"
                Write-PesterWorkerOutput -Worker $worker
                if ($worker.CaptureNote) {
                    Write-Warning $worker.CaptureNote -WarningAction Continue
                }
                if ($problems.Count) {
                    $failed.Add($worker.File)
                    foreach ($problem in $problems) { Write-Host "  $problem" }
                }
            } finally {
                Complete-PesterWorkerCapture -Worker $worker
                $process.Dispose()
            }
        }
    } finally {
        # Stop every active tree before draining or reporting any of them.
        foreach ($worker in $active) {
            $process = $worker.Process
            try {
                if ($worker.Started -and -not $process.HasExited) {
                    try { $process.Kill($true) } catch [InvalidOperationException] {
                        if (-not $process.HasExited) { throw }
                    }
                }
            } catch {
                $worker.StopNote = "Could not stop the Pester child for '$($worker.File)'. $_"
            }
        }
        foreach ($worker in $active) {
            try {
                if ($worker.Started -and -not $worker.Process.WaitForExit(2000) -and -not $worker.StopNote) {
                    $worker.StopNote = "The Pester child for '$($worker.File)' did not exit after cleanup."
                }
            } catch {
                $worker.StopNote = "Could not wait for the Pester child for '$($worker.File)'. $_"
            }
            try {
                Complete-PesterWorkerCapture -Worker $worker
            } catch {
                $worker.CaptureNote = "Could not finish capturing output for '$($worker.File)'. $_"
            }
            try {
                if ($worker.Started) {
                    [Console]::WriteLine("[interrupted] [$($worker.Index)/$($files.Count)] $([IO.Path]::GetFileName($worker.File))")
                    Write-PesterWorkerOutput -Worker $worker -Interrupted
                }
                foreach ($note in $worker.StopNote, $worker.CaptureNote) {
                    if ($note) { [Console]::Error.WriteLine($note) }
                }
            } catch {
                # Reporting during cleanup must not replace the scheduler error.
                continue
            } finally {
                $worker.Process.Dispose()
            }
        }
    }

    $elapsed = '{0:F1}' -f $timer.Elapsed.TotalSeconds
    Write-Host ("Tests Passed: $($totals.PassedCount), Failed: $($totals.FailedCount), Skipped: $($totals.SkippedCount). " +
        "Failed blocks: $($totals.FailedBlocksCount), failed containers: $($totals.FailedContainersCount), " +
        "failed files: $($failed.Count)/$($files.Count). Elapsed: ${elapsed}s.")
    if ($failed.Count) {
        Write-Host 'Failed test files:'
        foreach ($file in $failed) { Write-Host "  $file" }
        throw "Pester failed in $($failed.Count) of $($files.Count) test files."
    }
    if ($totals.PassedCount -eq 0) {
        throw 'Pester did not run any passing tests.'
    }
}
