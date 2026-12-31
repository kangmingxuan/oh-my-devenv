function Read-ParserCase {
    param([string]$FileName, [string[]]$Columns)

    $path = Join-Path $PSScriptRoot "../../../tests/fixtures/$FileName"
    foreach ($line in [IO.File]::ReadAllLines($path)) {
        if (-not $line -or $line.StartsWith('#')) { continue }
        $fields = $line.Split("`t")
        if ($fields.Count -ne $Columns.Count -or '' -cin $fields) {
            throw "Invalid parser fixture row in '$path': $line"
        }
        $row = @{}
        for ($i = 0; $i -lt $Columns.Count; $i++) { $row.Add($Columns[$i], $fields[$i]) }
        $row
    }
}

function ConvertFrom-ParserFixtureText {
    param([string]$Text)

    $Text.Replace('\n', "`n").Replace('\t', "`t").Replace('\0000', "`0")
}
