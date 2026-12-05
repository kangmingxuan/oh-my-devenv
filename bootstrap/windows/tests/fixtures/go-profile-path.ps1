function Get-FixtureGoProfileState {
    param([string]$Source, [string]$Directory, [string]$GoPath, [string]$GoBin, [string]$Overlay = '')

    [void][IO.Directory]::CreateDirectory($Directory)
    foreach ($file in 'profile.ps1', 'environment.ps1', 'completions.ps1', 'init-cache.ps1') {
        [IO.File]::Copy((Join-Path $Source $file), (Join-Path $Directory $file), $true)
    }
    [IO.File]::WriteAllText((Join-Path $Directory 'stack-go.txt'), 'true')
    [IO.File]::WriteAllText((Join-Path $Directory 'profile.local.ps1'), $Overlay)
    $runner = Join-Path $Directory 'inspect-profile.ps1'
    [IO.File]::WriteAllText($runner, @'
$ErrorActionPreference = 'Stop'
$initialPath = $env:PATH
$warnings = @(. (Join-Path $PSScriptRoot 'profile.ps1') 3>&1 |
    Where-Object { $_ -is [Management.Automation.WarningRecord] } | ForEach-Object Message)
@{ InitialPath = $initialPath; Path = $env:PATH; Warnings = $warnings } | ConvertTo-Json -Compress
'@)
    $pwsh = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
    $environment = @{
        PATH = $Directory
        GOPATH = $GoPath
        GOBIN = $GoBin
        OH_MY_DEVENV_PROBE_PROMPT = $null
        OH_MY_DEVENV_PROBE_CACHE_LOCAL_DATA = $Directory
    }
    $result = Invoke-NativeCommand -Executable $pwsh -Arguments @('-NoProfile', '-NonInteractive', '-File', $runner) `
        -Environment $environment -WorkingDirectory $Directory -TimeoutSeconds 30
    ConvertFrom-Json -InputObject $result.Stdout -AsHashtable
}
