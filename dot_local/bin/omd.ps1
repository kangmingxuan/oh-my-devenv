#Requires -Version 7.6
if ($MyInvocation.InvocationName -eq '.') {
    throw 'Run omd as a command. Do not dot-source the launcher.'
}

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$PSNativeCommandArgumentPassing = 'Standard'

$usage = 'Usage: omd [--config <path>] <command> (see omd --help)'
$arguments = [string[]]$args
$offset = 0
$configOption = @()
if ($arguments.Count) {
    $first = [string]$arguments[0]
    if ($first.Equals('--config', [StringComparison]::Ordinal)) {
        if ($arguments.Count -lt 2 -or -not $arguments[1] -or $arguments[1].StartsWith('--', [StringComparison]::Ordinal)) {
            [Console]::Error.WriteLine($usage)
            exit 2
        }
        $configOption = @("--config=$($arguments[1])")
        $offset = 2
    } elseif ($first.StartsWith('--config=', [StringComparison]::Ordinal)) {
        if ($first.Length -eq '--config='.Length) {
            [Console]::Error.WriteLine($usage)
            exit 2
        }
        $configOption = @($first)
        $offset = 1
    }
}
if ($arguments.Count -le $offset -or -not $arguments[$offset]) {
    [Console]::Error.WriteLine($usage)
    exit 2
}

$source = $null
$dispatcher = $null
$originalPath = $env:PATH
try {
    try {
        $environmentHelper = Join-Path $HOME '.config/oh-my-devenv/powershell/environment.ps1'
        $hasHelper = [IO.File]::Exists($environmentHelper)
        if ($hasHelper) {
            . $environmentHelper
            $managedPath = @(Get-ManagedProfilePathEntry)
        } else {
            $managedPath = @(
                $localData = [Environment]::GetFolderPath('LocalApplicationData')
                if ($localData) { Join-Path $localData 'mise/shims' }
                Join-Path $HOME '.local/bin'
            )
        }
        $currentPath = @(
            $env:PATH
            [Environment]::GetEnvironmentVariable('Path', 'Machine')
            [Environment]::GetEnvironmentVariable('Path', 'User')
        )
        $env:PATH = (($managedPath + ($currentPath -split [IO.Path]::PathSeparator)) |
            Where-Object { $_ } | Select-Object -Unique) -join [IO.Path]::PathSeparator
        $chezmoi = if ($hasHelper) {
            Get-PathApplication -Name chezmoi -Optional
        } else {
            Get-Command -Name chezmoi -CommandType Application -TotalCount 1 -ErrorAction SilentlyContinue
        }
        if ($chezmoi) {
            $source = & $chezmoi.Source @configOption source-path 2>$null
            if ($LASTEXITCODE -ne 0 -or $source -isnot [string] -or -not $source) {
                throw 'Could not resolve the chezmoi source.'
            }
            $source = [IO.Path]::GetFullPath($source)
            $manifest = Join-Path $source 'bootstrap/manifests/local-overlays.tsv'
            $dispatcher = Join-Path $source 'bootstrap/windows/omd.ps1'
            foreach ($path in @($manifest, $dispatcher)) {
                $attributes = [IO.File]::GetAttributes($path)
                if ($attributes -band ([IO.FileAttributes]::Directory -bor [IO.FileAttributes]::ReparsePoint)) {
                    throw "Expected a regular file at '$path'."
                }
            }
        }
    } catch {
        $dispatcher = $null
    }
    if ($dispatcher) {
        $pwsh = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
        # Skip the executable and four host arguments. The console host splits options at colons.
        $invokeDispatcher = @'
$ErrorActionPreference = 'Stop'
$entry, $forward = [Environment]::GetCommandLineArgs() | Select-Object -Skip 5
& $entry @forward
exit $LASTEXITCODE
'@
        & $pwsh -NoLogo -NoProfile -CommandWithArgs $invokeDispatcher $dispatcher @arguments
        exit $LASTEXITCODE
    }
} finally {
    $env:PATH = $originalPath
}
if ($arguments.Count -eq $offset + 1 -and [Array]::IndexOf(@('--help', '-h'), $arguments[$offset]) -ge 0) {
    'Usage: omd [--config <path>] <command>'
    'Initialize the oh-my-devenv source with chezmoi to see command help.'
    exit 0
}
if (-not $source) { $source = 'unresolved' }
[Console]::Error.WriteLine("Cannot use oh-my-devenv source at '$source'. Check chezmoi on Path and run chezmoi init for this configuration.")
exit 1
