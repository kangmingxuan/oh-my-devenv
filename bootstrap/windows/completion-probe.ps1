param([string[]]$Names)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '../../dot_config/oh-my-devenv/powershell/environment.ps1')

# A subcommand with a stable completion gives each of these probes a positive result to check.
$subcommands = @{ chezmoi = 'apply'; uv = 'tool' }
foreach ($name in $Names) {
    if (-not $subcommands.ContainsKey($name) -or -not (Get-PathApplication -Name $name -Optional)) { continue }
    $line = "$name "
    $expected = $subcommands[$name]
    $completions = (TabExpansion2 -inputScript $line -cursorColumn $line.Length).CompletionMatches
    # Check a subcommand so fallback file completions cannot pass the probe.
    if (-not ($completions | Where-Object {
            ($_.CompletionText -split '\s+', 2)[0] -ceq $expected -and
                $_.ResultType -notin 'ProviderItem', 'ProviderContainer'
        })) {
        throw "PowerShell did not complete '$line' with '$expected'. Run chezmoi apply."
    }
    $name
}
