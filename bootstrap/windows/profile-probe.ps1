[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '',
    Justification = 'Writes the internal probe success marker directly to stdout rather than user-facing status output.')]
param(
    [Parameter(Mandatory)][string]$SuccessMarker,
    [Parameter(Mandatory)][string]$ExpectedPoshConfig,
    [string]$ExpectedOmdBin,
    [string]$FixtureProfilePath,
    [switch]$Go
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ($FixtureProfilePath) {
    . $FixtureProfilePath
}
if ($env:OH_MY_DEVENV_PROFILE_LOADED -cne '1') {
    throw 'The managed PowerShell profile body did not run to completion.'
}

. (Join-Path $PSScriptRoot '../../dot_config/oh-my-devenv/powershell/environment.ps1')
$entries = @($env:PATH -split [IO.Path]::PathSeparator | ForEach-Object { ConvertTo-PathKey -Path $_ })
foreach ($entry in Get-ManagedProfilePathEntry -Go:$Go) {
    if ((ConvertTo-PathKey -Path $entry) -cnotin $entries) {
        throw "The managed profile did not add '$entry' to PATH."
    }
}
if (-not $env:OH_MY_DEVENV_POSH_CONFIG -or
    (ConvertTo-PathKey -Path $env:OH_MY_DEVENV_POSH_CONFIG) -cne (ConvertTo-PathKey -Path $ExpectedPoshConfig)) {
    . (Join-Path $PSScriptRoot 'common.ps1')
    . (Join-Path $PSScriptRoot 'profile.ps1')
    $capturedSource = Get-Variable -Name ohMyDevenvProbePoshSource -Scope Global -ValueOnly -ErrorAction Ignore
    throw (Get-PoshProbeFailureMessage -ExpectedPoshConfig $ExpectedPoshConfig `
        -ActualPoshConfig $env:OH_MY_DEVENV_POSH_CONFIG -ResolvedPoshSource $capturedSource)
}
if ($env:OH_MY_DEVENV_PROBE_COMMANDS) {
    $commands = ConvertFrom-Json -InputObject $env:OH_MY_DEVENV_PROBE_COMMANDS -AsHashtable
    foreach ($command in $commands) {
        $name = [IO.Path]::GetFileNameWithoutExtension($command.Name)
        $resolved = Get-Command -Name $name -TotalCount 1 -ErrorAction SilentlyContinue
        if ($null -eq $resolved) { throw "The managed profile did not resolve '$name'." }
        if ($resolved.CommandType -ne 'Application') {
            throw "The managed profile resolved '$name' as $($resolved.CommandType). Expected application '$($command.Path)'."
        }
        $expected = @($command.Path, $command['Shim'] | Where-Object { $_ } |
            ForEach-Object { ConvertTo-PathKey -Path $_ })
        if ((ConvertTo-PathKey -Path $resolved.Source) -cnotin $expected) {
            throw "The managed profile resolved '$name' to '$($resolved.Source)'. Expected '$($command.Path)'."
        }
    }
}
if ($ExpectedOmdBin) {
    $launcher = Get-Command -Name omd -TotalCount 1 -ErrorAction SilentlyContinue
    $scriptPath = Join-Path $ExpectedOmdBin 'omd.ps1'
    if (-not $launcher -or $launcher.CommandType -ne 'ExternalScript' -or
        (ConvertTo-PathKey $launcher.Source) -cne (ConvertTo-PathKey $scriptPath)) {
        throw "The managed profile did not resolve omd as the PowerShell script '$scriptPath'."
    }
    $application = Get-PathApplication -Name omd -Optional
    $cmdPath = Join-Path $ExpectedOmdBin 'omd.cmd'
    if (-not $application -or (ConvertTo-PathKey $application.Source) -cne (ConvertTo-PathKey $cmdPath)) {
        throw "The managed profile did not resolve omd as the application '$cmdPath'."
    }
}
if ($env:OH_MY_DEVENV_COMPLETIONS_LOADED -cne '1') {
    throw 'The managed PowerShell profile did not register owned completions. Run chezmoi apply.'
}
$completionNames = ConvertFrom-Json -InputObject $env:OH_MY_DEVENV_PROBE_COMPLETIONS -NoEnumerate
$probed = @(& (Join-Path $PSScriptRoot 'completion-probe.ps1') -Names $completionNames)
if ($probed.Count) { [Console]::WriteLine("`n$SuccessMarker completions") }
[Console]::WriteLine("`n$SuccessMarker")
