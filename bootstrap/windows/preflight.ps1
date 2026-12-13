Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Confirm-WindowsPrerequisite {
    [CmdletBinding()]
    param(
        [string]$SystemDirectory = [Environment]::SystemDirectory,
        [Runtime.InteropServices.Architecture]$OSArchitecture = [Runtime.InteropServices.RuntimeInformation]::OSArchitecture,
        [Runtime.InteropServices.Architecture]$ProcessArchitecture = [Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture
    )

    if (-not (Get-PathApplication -Name ssh -Optional)) {
        throw 'ssh is missing from PATH. Enable the Windows OpenSSH Client optional feature or add an existing OpenSSH client to PATH.'
    }

    if ($ProcessArchitecture -ne $OSArchitecture) {
        throw "Use native $OSArchitecture PowerShell (pwsh) to apply the Windows baseline."
    }

    # A native process sees the machine-wide System32 for its architecture.
    $runtimePath = Join-Path $SystemDirectory 'vcruntime140.dll'
    if (-not [IO.File]::Exists($runtimePath)) {
        throw "Missing '$runtimePath'. Ask the device administrator to install the Microsoft Visual C++ 2015+ Redistributable for $OSArchitecture at machine scope."
    }

    $handle = [IntPtr]::Zero
    try {
        if (-not [Runtime.InteropServices.NativeLibrary]::TryLoad($runtimePath, [ref]$handle)) {
            throw "Could not load '$runtimePath'. Ask the device administrator to repair or install the Microsoft Visual C++ 2015+ Redistributable for $OSArchitecture at machine scope."
        }
    } finally {
        if ($handle -ne [IntPtr]::Zero) {
            [Runtime.InteropServices.NativeLibrary]::Free($handle)
        }
    }
}
