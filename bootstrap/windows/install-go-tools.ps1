param([string]$ManifestPath, [string]$Destination = $HOME)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not $IsWindows) { throw 'The Go installer requires native Windows.' }

function Get-GoToolBuildTag {
    param([string]$ImportPath, [string]$TargetArchitecture)

    # Delve requires its experimental tag on Windows ARM64.
    if ($TargetArchitecture -ceq 'arm64' -and $ImportPath -ceq 'github.com/go-delve/delve/cmd/dlv') {
        'exp.winarm64'
    }
}

function Test-GoToolUpToDate {
    param(
        [string]$GoExecutable, [string]$GoVersion, [string]$Binary, [hashtable]$Tool,
        [string]$TargetArchitecture, [string]$RequiredTag
    )

    if ($Tool.Spec -cne "$($Tool.ImportPath)@$($Tool.Version)" -or -not [IO.File]::Exists($Binary)) { return $false }
    $result = Get-GoToolBuildInfo -GoExecutable $GoExecutable -Binary $Binary -AllowFailure
    if ($result.ExitCode -ne 0) { return $false }

    $buildInfo = $result.Stdout -split '\r?\n'
    if (-not $buildInfo[0].EndsWith(": $GoVersion", [StringComparison]::Ordinal)) { return $false }
    if (Get-GoToolBuildInfoProblem -Tool $Tool -BuildInfo $buildInfo) { return $false }

    $archLines = @($buildInfo | Where-Object { $_ -cmatch '^\tbuild\tGOARCH=' })
    if ($archLines.Count -ne 1 -or $archLines[0] -cne "`tbuild`tGOARCH=$TargetArchitecture") { return $false }
    if ($RequiredTag) {
        $tagLines = @($buildInfo | Where-Object { $_ -cmatch '^\tbuild\t-tags=' })
        return $tagLines.Count -eq 1 -and $RequiredTag -cin (($tagLines[0] -csplit '=', 2)[1] -csplit ',')
    }
    $true
}

function Install-GoTool {
    param([Parameter(Mandatory)][string]$ManifestPath)

    $go = Get-MiseToolExecutable -Name go
    $tools = @(Read-GoToolManifest -Path $ManifestPath)
    if (-not $tools.Count) {
        Write-LogSkip -Message 'No Go tools to install.'
        return
    }
    $goOptions = @{ Executable = $go; WorkingDirectory = "$env:SystemDrive\" }
    $localToolchain = @{ GOFLAGS = $null; GOROOT = $null; GOTOOLCHAIN = 'local' }
    $targetArchitecture = (Invoke-NativeCommand @goOptions -Arguments @('env', 'GOARCH') -Environment $localToolchain).Stdout.Trim()
    if (-not $targetArchitecture) { throw "'$go env GOARCH' reported no target architecture." }
    $goVersion = (Invoke-NativeCommand @goOptions -Arguments @('env', 'GOVERSION') -Environment $localToolchain).Stdout.Trim()
    if (-not $goVersion -or $goVersion -match '[\r\n]') { throw "'$go env GOVERSION' must report a single toolchain version." }
    $goBin = Get-GoToolBin -GoExecutable $go
    [void][IO.Directory]::CreateDirectory($goBin)
    Write-LogInfo -Message "Syncing Go tools from '$ManifestPath' into '$goBin'."
    foreach ($tool in $tools) {
        $binary = Join-Path $goBin "$($tool.Name).exe"
        $tag = Get-GoToolBuildTag -ImportPath $tool.ImportPath -TargetArchitecture $targetArchitecture
        # The same build tag controls the skip decision and the install command.
        if (Test-GoToolUpToDate -GoExecutable $go -GoVersion $goVersion -Binary $binary -Tool $tool `
                -TargetArchitecture $targetArchitecture -RequiredTag $tag) {
            Write-LogSkip -Message "$($tool.Spec) is already up to date ($goVersion)."
            continue
        }
        $arguments = @('install'; if ($tag) { "-tags=$tag" }; $tool.Spec)
        Write-LogInfo -Message "Installing $($tool.Spec)"
        # Let the resolved executable derive GOROOT from its own toolchain.
        $null = Invoke-NativeCommand @goOptions -Arguments $arguments -Environment @{ GOROOT = $null } -Live
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    . (Join-Path $PSScriptRoot 'common.ps1')
    . (Join-Path $PSScriptRoot 'mise.ps1')
    . (Join-Path $PSScriptRoot 'ecosystem.ps1')
    . (Join-Path $PSScriptRoot 'bootstrap-env.ps1')
    trap {
        Write-BootstrapFailure -Failure $_
        exit (Get-BootstrapExitCode -Failure $_)
    }
    Write-LogPhase -Message 'Syncing go tools...'
    Update-HookPath -Managed -Go
    $goManifest = $ManifestPath
    Invoke-WithBootstrapEnvironment -Destination $Destination -Action { Install-GoTool -ManifestPath $goManifest }
    Write-LogPhaseDone
}
