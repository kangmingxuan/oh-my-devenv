[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '',
    Justification = 'Pester shares BeforeAll variables with the individual tests.')]
param()

Describe 'Stack inventory reader' {
    BeforeAll {
        $fixture = Join-Path $TestDrive 'bootstrap'
        $windows = (New-Item -ItemType Directory -Path (Join-Path $fixture 'windows')).FullName
        $manifests = (New-Item -ItemType Directory -Path (Join-Path $fixture 'manifests')).FullName
        $inventory = Join-Path $manifests 'stacks.txt'
        $reader = Join-Path $windows 'stack-selection.ps1'
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot '../stack-selection.ps1') -Destination $reader
        . $reader
    }

    It 'emits only the names in inventory order' {
        [IO.File]::WriteAllText($inventory, "fixture-two`tInstall fixture two`nfixture-one`tInstall fixture one`n")
        (Get-KnownStack) -join ',' | Should -BeExactly 'fixture-two,fixture-one'
    }

    It 'rejects <Label>' -ForEach @(
        @{ Label = 'a missing field'; Rows = "fixture`n" }
        @{ Label = 'an extra field'; Rows = "fixture`tInstall fixture`textra`n" }
        @{ Label = 'an invalid name'; Rows = "bad.name`tInstall fixture`n" }
        @{ Label = 'a blank prompt'; Rows = "fixture`t   `n" }
        @{ Label = 'a comma in the prompt'; Rows = "fixture`tInstall, fixture`n" }
        @{ Label = 'an equals sign in the prompt'; Rows = "fixture`tInstall=fixture`n" }
        @{ Label = 'a repeated name'; Rows = "fixture`tInstall fixture`nfixture`tOther prompt`n" }
        @{ Label = 'a repeated prompt'; Rows = "fixture`tInstall fixture`nother`tInstall fixture`n" }
    ) {
        [IO.File]::WriteAllText($inventory, $Rows)
        { Get-KnownStack } | Should -Throw '*stacks.txt*'
    }
}
