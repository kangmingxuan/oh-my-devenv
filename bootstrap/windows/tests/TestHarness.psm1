Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '../common.ps1')

function New-TestStubExecutable {
    <#
    .SYNOPSIS
    Compiles a C# test stub executable into a disposable output path.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Test fixtures compile executables inside disposable directories.')]
    [CmdletBinding(DefaultParameterSetName = 'Code')]
    param(
        [Parameter(Mandatory)][string]$OutputPath,
        [Parameter(Mandatory, ParameterSetName = 'Code')][string]$SourceCode,
        [Parameter(Mandatory, ParameterSetName = 'File')][string]$SourcePath,
        [string[]]$AdditionalSourcePath = @(),
        [ValidateSet('exe', 'winexe')][string]$Target = 'exe'
    )

    $compiler = Join-Path $env:WINDIR 'Microsoft.NET/Framework64/v4.0.30319/csc.exe'
    if (-not [IO.File]::Exists($compiler)) {
        throw "Missing Windows .NET Framework C# compiler at '$compiler'."
    }

    $sourceDirectory = $null
    try {
        if ($PSCmdlet.ParameterSetName -eq 'Code') {
            $sourceDirectory = [IO.Directory]::CreateTempSubdirectory('oh-my-devenv-stub-')
            $SourcePath = Join-Path $sourceDirectory.FullName 'stub.cs'
            [IO.File]::WriteAllText($SourcePath, $SourceCode)
        }

        $arguments = @('/nologo', "/target:$Target", "/out:$OutputPath", $SourcePath) + $AdditionalSourcePath
        $null = Invoke-NativeCommand -Executable $compiler -Arguments $arguments
    } finally {
        if ($sourceDirectory) { $sourceDirectory.Delete($true) }
    }
}

function Copy-TestCheckout {
    <#
    .SYNOPSIS
    Copies selected repository entries into a disposable test checkout directory.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$Destination,
        [Parameter(Mandatory)][string[]]$Entries
    )

    foreach ($entry in $Entries) {
        Copy-Item -LiteralPath (Join-Path $Source $entry) -Destination $Destination -Recurse
    }
}

Export-ModuleMember -Function New-TestStubExecutable, Copy-TestCheckout
