Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-KnownStack {
    [IO.File]::ReadAllLines((Join-Path $PSScriptRoot '../manifests/stacks.txt'))
}

function Assert-EnabledStack {
    param([string[]]$EnabledStacks)

    $known = @(Get-KnownStack)
    foreach ($stack in $EnabledStacks) {
        if ($stack -cnotin $known) { throw "Unknown enabled stack: '$stack'." }
    }
}

function Get-ConfiguredStack {
    param([string]$Chezmoi, [string]$Config)

    $source = Join-Path $PSScriptRoot '../..'
    $arguments = @(
        if ($Config) { "--config=$Config" }
        '--source', $source, 'execute-template', '{{ includeTemplate "enabled-stacks" . }}'
    )
    $data = Invoke-NativeCommand -Executable $Chezmoi -Arguments $arguments
    $data.Stdout.Trim().Split(' ', [StringSplitOptions]::RemoveEmptyEntries)
}
