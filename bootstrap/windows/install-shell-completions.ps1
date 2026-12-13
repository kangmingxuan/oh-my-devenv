param(
    [Parameter(Mandatory)][ValidateSet('install', 'check', 'list')][string]$Action,
    [Parameter(Mandatory)][ValidateSet('windows')][string]$Platform,
    [Parameter(Mandatory)][string]$ManifestPath,
    [string]$Destination = $HOME,
    [string[]]$EnabledStacks
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'common.ps1')
trap {
    Write-BootstrapFailure -Failure $_
    exit (Get-BootstrapExitCode -Failure $_)
}

if (-not $IsWindows) { throw 'The shell completion installer requires native Windows.' }
if ($PSVersionTable.PSVersion -lt [version]'7.6') { throw 'PowerShell 7.6 or later is required.' }

. (Join-Path $PSScriptRoot 'completions.ps1')

$options = @{ Action = $Action; ManifestPath = $ManifestPath; LocalData = Get-CompletionLocalData -Destination $Destination }
if ($PSBoundParameters.ContainsKey('EnabledStacks')) {
    $options.EnabledStacks = $EnabledStacks
    if ($Action -ne 'list') {
        Update-HookPath -Managed
        if ('agents' -cin $EnabledStacks) {
            . (Join-Path $PSScriptRoot 'user-path.ps1')
            . (Join-Path $PSScriptRoot 'install-agent-clis.ps1')
            Update-AgentPath -Go:('go' -cin $EnabledStacks)
        }
        if ('go' -cin $EnabledStacks) {
            . (Join-Path $PSScriptRoot 'mise.ps1')
            . (Join-Path $PSScriptRoot 'ecosystem.ps1')
            $go = Get-MiseToolExecutable -Name go
            Update-HookPath -Managed -GoBin (Get-GoToolBin -GoExecutable $go)
        }
    }
}
if ($Action -eq 'install') { Write-LogPhase -Message 'Installing shell completions...' }
Invoke-PowerShellCompletion @options
if ($Action -eq 'install') { Write-LogPhaseDone }
exit 0
