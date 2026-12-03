Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-KnownStack {
    $path = Join-Path $PSScriptRoot '../manifests/stacks.txt'
    # Map each byte to a character without consuming a BOM or normalizing LF.
    $content = [Text.Encoding]::Latin1.GetString([IO.File]::ReadAllBytes($path))
    if ($content.Length -eq 0) { return }

    $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $prompts = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $line = 0
    $known = foreach ($row in ($content -creplace '\n\z', '').Split("`n")) {
        $line++
        $fields = $row.Split("`t")
        if ($fields.Count -ne 2) {
            throw "${path}:${line}: expected a name and a prompt separated by one TAB."
        }
        $name, $prompt = $fields
        if ($name -cnotmatch '^[a-z][a-z0-9-]*$' -or $prompt -cnotmatch '^[A-Za-z]( ?[A-Za-z0-9.+/()-])*$') {
            throw "${path}:${line}: invalid stack name or prompt."
        }
        if (-not $names.Add($name) -or -not $prompts.Add($prompt)) {
            throw "${path}:${line}: duplicate stack name or prompt."
        }
        $name
    }
    $known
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
