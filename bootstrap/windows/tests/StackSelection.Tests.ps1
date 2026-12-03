[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '',
    Justification = 'Pester shares BeforeAll variables with the individual tests.')]
param()

Describe 'Stack inventory reader' {
    BeforeDiscovery {
        $casesPath = Join-Path $PSScriptRoot '../../tests/fixtures/stack-inventory/cases.tsv'
        $cases = Import-Csv -LiteralPath $casesPath -Delimiter "`t" -Header Fixture, Expected | ForEach-Object {
            @{ Fixture = $_.Fixture; Expected = $_.Expected }
        }
    }

    BeforeAll {
        $fixtureRoot = Join-Path $PSScriptRoot '../../tests/fixtures/stack-inventory'
        $bootstrap = Join-Path $TestDrive 'bootstrap'
        $windows = (New-Item -ItemType Directory -Path (Join-Path $bootstrap 'windows')).FullName
        $manifests = (New-Item -ItemType Directory -Path (Join-Path $bootstrap 'manifests')).FullName
        $inventory = Join-Path $manifests 'stacks.txt'
        $reader = Join-Path $windows 'stack-selection.ps1'
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot '../stack-selection.ps1') -Destination $reader
        . $reader
    }

    It 'checks <Fixture>' -ForEach $cases {
        Copy-Item -LiteralPath (Join-Path $fixtureRoot $Fixture) -Destination $inventory
        if ($Expected -eq '-') {
            { Get-KnownStack } | Should -Throw '*stacks.txt*'
        } else {
            "[$((Get-KnownStack) -join ',')]" | Should -BeExactly $Expected
        }
    }
}
