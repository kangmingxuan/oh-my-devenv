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

function Get-DefaultGoBin {
    $goPath = $env:GOPATH
    if (-not $goPath) {
        $goPath = Join-Path $HOME 'go'
    }
    $firstGoPath = ($goPath -split ';', 2)[0]
    Join-Path $firstGoPath 'bin'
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

function Initialize-ManagedGoEnvironment {
    if (-not $env:GOPATH) { $env:GOPATH = Join-Path $HOME 'go' }
    if (-not $env:GOBIN) { $env:GOBIN = Get-DefaultGoBin }
}

function Get-ManagedProfilePathEntry {
    param([switch]$Go)

    $localData = [Environment]::GetFolderPath('LocalApplicationData')
    if (-not $localData) {
        throw 'Windows did not resolve the LocalApplicationData known folder.'
    }
    Join-Path $localData 'mise/shims'
    Join-Path $HOME '.local/bin'
    if ($Go) {
        if ($env:GOBIN) { $env:GOBIN } else { Get-DefaultGoBin }
    }
}
