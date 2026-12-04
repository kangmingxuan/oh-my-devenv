Set-StrictMode -Version Latest

function Get-PathApplication {
    param([string]$Name, [switch]$Optional)

    $application = Get-Command -Name $Name -CommandType Application -TotalCount 1 -ErrorAction SilentlyContinue
    if ($null -eq $application -and -not $Optional) {
        throw "Application '$Name' was not found on PATH."
    }
    $application
}

function ConvertTo-PathKey {
    param([string]$Path)

    ($Path.Trim('"') -replace '[\\/]+', '/').TrimEnd('/').ToUpperInvariant()
}

function Test-PathEntryHasSeparator {
    param([string]$Entry)

    $Entry.Contains(';')
}

function Get-GoBinPathError {
    param([string]$Directory)

    if (Test-PathEntryHasSeparator -Entry $Directory) {
        "Go bin directory '$Directory' contains a semicolon. Set GOBIN or the first GOPATH workspace to a directory without semicolons."
    }
}

function Get-FirstGoWorkspace {
    param([string]$PathList)

    # Go's Windows filepath.SplitList keeps empty entries and strips quotes after splitting.
    $quoted = $false
    $end = $PathList.Length
    for ($i = 0; $i -lt $PathList.Length; $i++) {
        if ($PathList[$i] -ceq '"') {
            $quoted = -not $quoted
        } elseif (-not $quoted -and $PathList[$i] -ceq ';') {
            $end = $i
            break
        }
    }
    $PathList.Substring(0, $end).Replace('"', '')
}

function Get-DefaultGoBin {
    $goPath = $env:GOPATH
    if (-not $goPath) {
        $goPath = Join-Path $HOME 'go'
    }
    $workspace = Get-FirstGoWorkspace -PathList $goPath
    if ($workspace) { Join-Path $workspace 'bin' }
}

function Read-ManagedGoStack {
    param([string]$Path)

    if ([IO.File]::Exists($Path)) {
        switch -CaseSensitive ([IO.File]::ReadAllText($Path).TrimEnd("`r", "`n")) {
            'true' { return $true }
            'false' { return $false }
        }
    }
    throw "Go stack data '$Path' is missing or invalid. Run chezmoi apply."
}

function Get-ManagedProfilePathEntry {
    param([switch]$Go, [Collections.Generic.HashSet[string]]$GoPathWarnings)

    $goBin = if ($Go) {
        if ($env:GOBIN) { $env:GOBIN } else { Get-DefaultGoBin }
    }
    $pathError = Get-GoBinPathError -Directory $goBin
    if ($pathError) {
        if ($null -eq $GoPathWarnings) { throw $pathError }
        [void]$GoPathWarnings.Add($pathError)
        $goBin = $null
    }

    $localData = [Environment]::GetFolderPath('LocalApplicationData')
    if (-not $localData) {
        throw 'Windows did not resolve the LocalApplicationData known folder.'
    }
    Join-Path $localData 'mise/shims'
    Join-Path $HOME '.local/bin'
    if ($goBin) { $goBin }
}
