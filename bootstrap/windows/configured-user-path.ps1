Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-ConfiguredHookUserPathTarget {
    param([Collections.IDictionary]$ScriptEnvironment, [string]$Destination, [string]$HomeDirectory)

    if ($null -eq $ScriptEnvironment) { throw 'Cannot read the Hook 15 Path target from the selected configuration.' }
    $registryKey = 'OH_MY_DEVENV_WINDOWS_PATH_REGISTRY'
    $stateKey = 'OH_MY_DEVENV_WINDOWS_PATH_STATE'
    if (-not ($ScriptEnvironment.Contains($registryKey) -or $ScriptEnvironment.Contains($stateKey))) {
        return Get-HookUserPathTarget -Destination $Destination -HomeDirectory $HomeDirectory
    }
    if ([string]::IsNullOrWhiteSpace($ScriptEnvironment[$registryKey]) -or
        [string]::IsNullOrWhiteSpace($ScriptEnvironment[$stateKey])) {
        throw "Specify both $registryKey and $stateKey in [scriptEnv] of the selected chezmoi config."
    }
    $originalRegistry = $env:OH_MY_DEVENV_WINDOWS_PATH_REGISTRY
    $originalState = $env:OH_MY_DEVENV_WINDOWS_PATH_STATE
    try {
        $env:OH_MY_DEVENV_WINDOWS_PATH_REGISTRY = $ScriptEnvironment[$registryKey]
        $env:OH_MY_DEVENV_WINDOWS_PATH_STATE = $ScriptEnvironment[$stateKey]
        Get-HookUserPathTarget -Destination $Destination -HomeDirectory $HomeDirectory
    } finally {
        $env:OH_MY_DEVENV_WINDOWS_PATH_REGISTRY = $originalRegistry
        $env:OH_MY_DEVENV_WINDOWS_PATH_STATE = $originalState
    }
}
