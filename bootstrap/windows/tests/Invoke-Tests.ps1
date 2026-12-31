#Requires -Version 7.6
[CmdletBinding()]
param(
    [string[]]$Path = @($PSScriptRoot),
    [switch]$SkipLint,
    [switch]$SkipPester,
    [switch]$CI
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not $IsWindows) {
    throw 'Run the Windows tests in PowerShell on native Windows.'
}

$helpers = Split-Path -Parent $PSScriptRoot
$source = [IO.Path]::GetFullPath((Join-Path $helpers '../..'))
. (Join-Path $helpers 'common.ps1')
. (Join-Path $helpers 'stack-selection.ps1')

if (-not $SkipLint -or -not $SkipPester) {
    $chezmoi = Get-PathApplication -Name chezmoi -Optional
    if (-not $chezmoi) {
        throw 'Install chezmoi using the manual Windows steps in README.md and make it available on PATH.'
    }
}

Write-Host "PowerShell $($PSVersionTable.PSVersion) at $PSHOME"
Write-Host "Effective execution policy: $(Get-ExecutionPolicy)"

$tempRoot = [IO.Directory]::CreateTempSubdirectory('oh-my-devenv-win-tests-')
try {
    if (-not $SkipLint) {
        if (-not (Get-Module -ListAvailable -Name PSScriptAnalyzer)) {
            throw 'Install PSScriptAnalyzer with Install-Module -Name PSScriptAnalyzer -Scope CurrentUser. The Windows CI module pins are in .github/workflows/ci.yml.'
        }

        $config = Join-Path $tempRoot.FullName 'chezmoi.json'
        [IO.File]::WriteAllText($config, '{}')
        $renderedRoot = [IO.Directory]::CreateDirectory((Join-Path $tempRoot.FullName 'rendered')).FullName
        $destination = [IO.Directory]::CreateDirectory((Join-Path $tempRoot.FullName 'destination')).FullName
        $state = Join-Path $tempRoot.FullName 'state.boltdb'
        $cache = Join-Path $tempRoot.FullName 'cache'
        $stacks = @{}
        foreach ($stack in Get-KnownStack) { $stacks[$stack] = $true }
        $renderData = @{ desktopBaseline = $true; stacks = $stacks } | ConvertTo-Json -Compress
        $renderArgs = @(
            "--config=$config", "--persistent-state=$state", "--cache=$cache",
            "--source=$source", "--destination=$destination", '--override-data', $renderData,
            'execute-template', '--file'
        )
        foreach ($hook in Get-ChildItem -LiteralPath (Join-Path $source '.chezmoiscripts') -File -Filter '*.ps1.tmpl') {
            $rendered = Invoke-NativeCommand -Executable $chezmoi.Source -Arguments ($renderArgs + $hook.FullName)
            [IO.File]::WriteAllText((Join-Path $renderedRoot $hook.BaseName), $rendered.Stdout)
        }

        $settings = Join-Path $helpers 'PSScriptAnalyzer.psd1'
        $allowWriteHostSettings = Import-PowerShellDataFile -LiteralPath $settings
        $allowWriteHostSettings.ExcludeRules = @($allowWriteHostSettings.ExcludeRules) + @('PSAvoidUsingWriteHost')
        $commonHelperPath = [IO.Path]::GetFullPath((Join-Path $helpers 'common.ps1'))
        $testsDirectoryPrefix = [IO.Path]::GetFullPath($PSScriptRoot) + [IO.Path]::DirectorySeparatorChar
        $findings = @(
            foreach ($helperFile in Get-ChildItem -LiteralPath $helpers -Recurse -File |
                Where-Object { $_.Extension -in '.ps1', '.psm1', '.psd1' }) {
                $fullPath = $helperFile.FullName
                if ($fullPath.Equals($commonHelperPath, [StringComparison]::OrdinalIgnoreCase) -or
                    $fullPath.StartsWith($testsDirectoryPrefix, [StringComparison]::OrdinalIgnoreCase)) {
                    Invoke-ScriptAnalyzer -Settings $allowWriteHostSettings -Path $fullPath
                } else {
                    Invoke-ScriptAnalyzer -Settings $settings -Path $fullPath
                }
            }
            Invoke-ScriptAnalyzer -Settings $settings -Path $renderedRoot -Recurse
            Invoke-ScriptAnalyzer -Settings $settings -Path (Join-Path $source 'bootstrap/install.ps1')
            Invoke-ScriptAnalyzer -Settings $settings -Path (Join-Path $source 'dot_config/oh-my-devenv/powershell') -Recurse
            Invoke-ScriptAnalyzer -Settings $settings -Path (Join-Path $source 'dot_local/bin/omd.ps1')
        )
        if ($findings.Count) {
            $findings | Format-List | Out-Host
            throw 'PSScriptAnalyzer found problems.'
        }
    }

    if (-not $SkipPester) {
        $minimumPesterVersion = [version]'6.0'
        $pesterModule = @(Get-Module -Name Pester |
            Where-Object { $_.Version -ge $minimumPesterVersion } |
            Sort-Object -Property Version -Descending |
            Select-Object -First 1)
        if (-not $pesterModule.Count) {
            $pesterModule = @(Get-Module -ListAvailable -Name Pester |
                Where-Object { $_.Version -ge $minimumPesterVersion } |
                Sort-Object -Property Version -Descending |
                Select-Object -First 1)
        }
        if (-not $pesterModule.Count) {
            throw "Install Pester $minimumPesterVersion or later with Install-Module -Name Pester -Scope CurrentUser. The Windows CI module pins are in .github/workflows/ci.yml."
        }
        $pesterManifest = Join-Path $pesterModule[0].ModuleBase 'Pester.psd1'
        $pesterModulePath = if ([IO.File]::Exists($pesterManifest)) { $pesterManifest } else { $pesterModule[0].Path }

        $analyzerModule = @(Get-Module -Name PSScriptAnalyzer |
            Sort-Object -Property Version -Descending |
            Select-Object -First 1)
        $analyzerModulePath = ''
        if ($analyzerModule.Count) {
            $analyzerManifest = Join-Path $analyzerModule[0].ModuleBase 'PSScriptAnalyzer.psd1'
            $analyzerModulePath = if ([IO.File]::Exists($analyzerManifest)) { $analyzerManifest } else { $analyzerModule[0].Path }
        }

        $testPaths = @($Path | ForEach-Object { (Resolve-Path -LiteralPath $_).ProviderPath })
        $pathsFile = Join-Path $tempRoot.FullName 'test-paths.json'
        [IO.File]::WriteAllText($pathsFile, (ConvertTo-Json -InputObject $testPaths -Compress))
        $testHome = [IO.Directory]::CreateDirectory((Join-Path $tempRoot.FullName 'home')).FullName
        $testLocalData = [IO.Directory]::CreateDirectory((Join-Path $testHome 'AppData/Local')).FullName
        $testRoamingData = [IO.Directory]::CreateDirectory((Join-Path $testHome 'AppData/Roaming')).FullName
        $environment = @{
            NO_COLOR = '1'
            HOME = $testHome
            USERPROFILE = $testHome
            LOCALAPPDATA = $testLocalData
            APPDATA = $testRoamingData
            XDG_CONFIG_HOME = $null
            XDG_DATA_HOME = $null
            XDG_STATE_HOME = $null
            XDG_CACHE_HOME = $null
            GIT_DIR = $null
            GIT_WORK_TREE = $null
            GIT_INDEX_FILE = $null
            GIT_OBJECT_DIRECTORY = $null
            GIT_ALTERNATE_OBJECT_DIRECTORIES = $null
            GIT_COMMON_DIR = $null
            GIT_CONFIG_GLOBAL = Join-Path $tempRoot.FullName 'gitconfig'
            GIT_CONFIG_NOSYSTEM = '1'
            GIT_CONFIG_COUNT = $null
            GIT_CONFIG_PARAMETERS = $null
            GOPATH = $null
            GOBIN = $null
        }
        # Launch Pester in a fresh pwsh process so $HOME initializes from the
        # isolated USERPROFILE and matches child processes spawned by the tests.
        $pesterRunner = Join-Path $tempRoot.FullName 'run-pester.ps1'
        [IO.File]::WriteAllText($pesterRunner, @'
param(
    [Parameter(Mandatory)][string]$ModulePath,
    [Parameter(Mandatory)][string]$PathsFile,
    [string]$AnalyzerModulePath,
    [switch]$CI
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ($AnalyzerModulePath) {
    Import-Module -Name $AnalyzerModulePath -Force
}
Import-Module -Name $ModulePath -Force
[string[]]$testPaths = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($PathsFile)) -NoEnumerate
$configuration = New-PesterConfiguration
$configuration.Run.Path = $testPaths
$configuration.Run.PassThru = $true
$configuration.Run.Exit = $false
$configuration.Output.Verbosity = 'Detailed'
if ($CI) {
    $configuration.TestResult.Enabled = $true
}
$pester = Invoke-Pester -Configuration $configuration
if (-not $pester -or $pester.PassedCount -eq 0 -or $pester.FailedCount -gt 0 -or
    $pester.FailedBlocksCount -gt 0 -or $pester.FailedContainersCount -gt 0 -or
    $pester.Result -ne 'Passed') {
    throw 'Pester did not complete successfully with at least one passing test.'
}
'@)
        $pesterArguments = @(
            '-NoProfile', '-NonInteractive', '-File', $pesterRunner,
            '-ModulePath', $pesterModulePath, '-PathsFile', $pathsFile
        )
        if ($analyzerModulePath) {
            $pesterArguments += @('-AnalyzerModulePath', $analyzerModulePath)
        }
        if ($CI) {
            $pesterArguments += '-CI'
        }
        $null = Invoke-NativeCommand -Executable (Join-Path $PSHOME 'pwsh.exe') -Arguments $pesterArguments `
            -Environment $environment -WorkingDirectory $tempRoot.FullName -Live
    }
} finally {
    try {
        $tempRoot.Delete($true)
    } catch {
        Write-Warning -Message "Could not remove temporary test directory '$($tempRoot.FullName)'. $_" -WarningAction Continue
    }
}
