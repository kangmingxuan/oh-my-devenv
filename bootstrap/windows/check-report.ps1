Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Read-CheckCatalog {
    param([string]$Path)

    $lines = [IO.File]::ReadAllLines($Path)
    if ($lines.Count -lt 3) { throw 'Expected a check catalog with layers, owners and IDs.' }
    $labels = @('layers', 'owners')
    $vocabulary = @{}
    for ($i = 0; $i -lt $labels.Count; $i++) {
        $label = $labels[$i]
        $fields = $lines[$i].Split("`t")
        if ($fields.Count -lt 2 -or $fields[0] -cne $label) { throw "Expected the '$label' check catalog header." }
        $members = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($member in $fields[1..($fields.Count - 1)]) {
            if ($member -cnotmatch '\A[a-z][a-z0-9-]*\z' -or -not $members.Add($member)) {
                throw "Invalid vocabulary in the '$label' check catalog header."
            }
        }
        $vocabulary[$label] = $members
    }
    $catalog = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
    for ($i = 2; $i -lt $lines.Count; $i++) {
        $fields = $lines[$i].Split("`t")
        $id, $layer, $owner, $platform = $fields
        if ($fields.Count -ne 4 -or $id -cnotmatch '\A[a-z][a-z0-9-]*\.[a-z][a-z0-9-]*\z' -or
            -not $vocabulary.layers.Contains($layer) -or -not $id.StartsWith("$layer.", [StringComparison]::Ordinal) -or
            -not $vocabulary.owners.Contains($owner) -or $platform -cnotin 'both', 'unix', 'windows' -or
            -not $catalog.TryAdd($id, @{ Layer = $layer; Owner = $owner; Platform = $platform })) {
            throw "Invalid check catalog row $($i + 1)."
        }
    }
    ,$catalog
}

function ConvertTo-CheckRecord {
    param([object]$Catalog, [string]$Id, [string]$Status, [string]$Detail, [object]$Repair)

    if (-not $Catalog.ContainsKey($Id) -or $Catalog[$Id].Platform -cnotin 'both', 'windows') {
        throw "Unknown Windows check ID: $Id"
    }
    if ($Status -cnotin 'ok', 'warn', 'error', 'skip') { throw "Invalid check status: $Status" }
    if ($null -ne $Repair -and ($Repair -isnot [string] -or -not $Repair)) { throw 'Invalid check repair.' }
    [ordered]@{
        id = $Id
        layer = $Catalog[$Id].Layer
        owner = $Catalog[$Id].Owner
        status = $Status
        detail = $Detail
        repair = $Repair
    }
}

function ConvertTo-CheckReport {
    param([object[]]$Checks)

    # ASCII JSON preserves Unicode across Windows console code pages.
    ConvertTo-Json -InputObject @{ schemaVersion = 1; checks = @($Checks) } -Depth 4 -Compress -EscapeHandling EscapeNonAscii
}

function Read-CheckReport {
    param([string]$Document, [object]$Catalog, [int]$ExitCode, [string[]]$Required,
        [hashtable]$RequiredSubject = @{}, [string]$RequiredError)

    [System.Text.Json.JsonDocument]::Parse($Document).Dispose()
    $report = ConvertFrom-Json -InputObject $Document -AsHashtable -NoEnumerate -DateKind String
    if ($report -isnot [Collections.IDictionary] -or $report.Count -ne 2 -or
        $report['schemaVersion'] -isnot [long] -or $report['schemaVersion'] -ne 1 -or
        $report['checks'] -isnot [array] -or -not $report['checks'].Count) {
        throw 'Invalid environment check report envelope.'
    }
    $verified = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $seenSubjects = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $verifiedSubjects = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $hasError = $false
    foreach ($record in $report['checks']) {
        if ($record -isnot [Collections.IDictionary] -or $record.Count -ne 6 -or
            $record['id'] -isnot [string] -or $record['layer'] -isnot [string] -or $record['owner'] -isnot [string] -or
            $record['status'] -isnot [string] -or $record['status'] -cnotin 'ok', 'warn', 'error', 'skip' -or
            $record['detail'] -isnot [string] -or -not $record['detail'] -or -not $record.Contains('repair') -or
            ($null -ne $record['repair'] -and ($record['repair'] -isnot [string] -or -not $record['repair']))) {
            throw 'Invalid environment check record.'
        }
        $id = $record['id']
        if (-not $Catalog.ContainsKey($id) -or $Catalog[$id].Platform -cnotin 'both', 'windows' -or
            $record['layer'] -cne $Catalog[$id].Layer -or $record['owner'] -cne $Catalog[$id].Owner) {
            throw 'The check record does not match the Windows check catalog.'
        }
        if ($id -cin $Required -and $record['status'] -ceq 'skip') {
            throw "The report skipped a required '$id' check."
        }
        if ($RequiredSubject.ContainsKey($id)) {
            $subject = [regex]::Match($record['detail'], '\A[a-z][a-z0-9 .-]*:').Value
            if (-not $subject -or -not $seenSubjects.Add("$id $subject")) {
                throw "The report contains a missing or duplicate subject for '$id'."
            }
            if ($record['status'] -ceq 'ok') { [void]$verifiedSubjects.Add("$id $subject") }
        }
        if ($record['status'] -ceq 'error') { $hasError = $true }
        if ($record['status'] -ceq 'ok') { [void]$verified.Add($id) }
    }
    if ($ExitCode -ne [int]$hasError) { throw 'Check records do not match the checker exit code.' }
    if ($RequiredError -and -not @($report.checks | Where-Object {
        $_.id -ceq $RequiredError -and $_.status -ceq 'error'
    }).Count) {
        throw "The report omitted the required '$RequiredError' error."
    }
    foreach ($id in $Required) {
        if (-not $verified.Contains($id)) { throw "The report omitted a successful '$id' check." }
    }
    foreach ($entry in $RequiredSubject.GetEnumerator()) {
        foreach ($subject in $entry.Value) {
            if (-not $verifiedSubjects.Contains("$($entry.Key) $subject")) {
                throw "The report omitted successful evidence for '$($entry.Key) $subject'."
            }
        }
    }
    $report
}
