[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ModulePath,
    [Parameter(Mandatory)][string]$PathsFile,
    [string]$AnalyzerModulePath,
    [string]$SummaryPath,
    [switch]$CI
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ($SummaryPath) {
    [Console]::OutputEncoding = [Text.Encoding]::UTF8
}
if ($AnalyzerModulePath) {
    Import-Module -Name $AnalyzerModulePath -Force
}
Import-Module -Name $ModulePath -Force
[string[]]$testPaths = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($PathsFile)) -NoEnumerate
$configuration = New-PesterConfiguration
# Pester interprets Run.Path as a wildcard pattern, even for existing files.
$configuration.Run.Path = @($testPaths | ForEach-Object { [WildcardPattern]::Escape($_) })
$configuration.Run.PassThru = $true
$configuration.Run.Exit = $false
$configuration.Output.Verbosity = 'Detailed'
if ($CI) {
    $configuration.TestResult.Enabled = $true
}
$pester = Invoke-Pester -Configuration $configuration
if ($SummaryPath -and $pester) {
    $summary = @{
        PassedCount = $pester.PassedCount
        FailedCount = $pester.FailedCount
        SkippedCount = $pester.SkippedCount
        FailedBlocksCount = $pester.FailedBlocksCount
        FailedContainersCount = $pester.FailedContainersCount
        Result = [string]$pester.Result
    }
    [IO.File]::WriteAllText($SummaryPath, ($summary | ConvertTo-Json -Compress))
}
if (-not $pester -or ($pester.PassedCount -eq 0 -and (-not $SummaryPath -or $pester.SkippedCount -eq 0)) -or
    $pester.FailedCount -gt 0 -or
    $pester.FailedBlocksCount -gt 0 -or $pester.FailedContainersCount -gt 0 -or
    $pester.Result -ne 'Passed') {
    if ($SummaryPath) {
        throw 'Pester did not complete successfully with at least one passing or skipped test.'
    }
    throw 'Pester did not complete successfully with at least one passing test.'
}
