[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '',
    Justification = 'Send installer usage and status directly to process stdout for shell callers.')]
param()

# The entire installer must parse in Windows PowerShell 5.1.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Exit-Usage([string]$Message) {
    [Console]::Error.WriteLine($Message)
    exit 2
}
function Invoke-Checked([string]$Executable, [string[]]$Arguments) {
    & $Executable @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$Executable failed with exit code $LASTEXITCODE." }
}
function Get-BootstrapPath {
    # Match Get-HookPath before the checkout is available.
    $parts = @(
        $env:Path
        [Environment]::GetEnvironmentVariable('Path', 'Machine')
        [Environment]::GetEnvironmentVariable('Path', 'User')
    )
    $entries = $parts -split [IO.Path]::PathSeparator | Where-Object { $_ } | Select-Object -Unique
    $entries -join [IO.Path]::PathSeparator
}
function Find-PowerShell76([version]$MinimumVersion) {
    $directories = @(
        $env:Path -split [IO.Path]::PathSeparator
        if ($env:ProgramW6432) { Join-Path $env:ProgramW6432 'PowerShell/7' }
        if ($env:ProgramFiles) { Join-Path $env:ProgramFiles 'PowerShell/7' }
        if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'Microsoft/WindowsApps' }
    )
    $probe = @"
if (`$PSVersionTable.PSVersion -ge [version]'$MinimumVersion' -and
    [Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture -eq
    [Runtime.InteropServices.RuntimeInformation]::OSArchitecture) { exit 0 }
exit 1
"@
    foreach ($directory in ($directories | Where-Object { $_ } | Select-Object -Unique)) {
        try {
            $candidate = Join-Path ($directory.Trim('"')) 'pwsh.exe'
            if (-not (Test-Path -LiteralPath $candidate -PathType Leaf)) { continue }
            $candidate = (Get-Item -LiteralPath $candidate -Force).FullName
            & $candidate -NoLogo -NoProfile -Command $probe *> $null
            if ($LASTEXITCODE -eq 0) { return $candidate }
        } catch { continue }
    }
}
function Get-ChezmoiConfigFile {
    $configFile = (& chezmoi execute-template '{{ .chezmoi.configFile }}')
    if ($LASTEXITCODE -ne 0) { throw 'Could not resolve chezmoi configuration.' }
    $configFile
}
function Assert-NoPresetConfig([string]$Preset, [string]$ConfigFile) {
    if ($Preset -and (Get-Item -LiteralPath $ConfigFile -Force -ErrorAction SilentlyContinue)) {
        throw "Existing chezmoi configuration found at $ConfigFile. '-Preset' seeds first-time initialization only. Use 'chezmoi edit-config' and 'chezmoi apply' to change saved choices."
    }
}
function Assert-Checkout([string]$SourceDir, [string]$Repo, [string]$Branch) {
    $item = Get-Item -LiteralPath $SourceDir -Force -ErrorAction Stop
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Source checkout is a link: $SourceDir. Inspect it before retrying." }
    $root = (& git -C $SourceDir rev-parse --show-toplevel); if ($LASTEXITCODE -ne 0) { throw "Not a Git checkout: $SourceDir. Inspect or move it before retrying." }
    $origin = (& git -C $SourceDir remote get-url origin); if ($LASTEXITCODE -ne 0) { throw "Cannot read origin in $SourceDir." }
    $currentBranch = (& git -C $SourceDir symbolic-ref --quiet --short HEAD); if ($LASTEXITCODE -ne 0) { throw "No current branch in $SourceDir." }
    $previousLocks = $env:GIT_OPTIONAL_LOCKS
    try {
        $env:GIT_OPTIONAL_LOCKS = '0'
        $status = (& git -c core.fsmonitor=false -C $SourceDir status --porcelain --untracked-files=all)
        if ($LASTEXITCODE -ne 0) { throw "Cannot read status in $SourceDir." }
    } finally { $env:GIT_OPTIONAL_LOCKS = $previousLocks }
    if ([IO.Path]::GetFullPath($root) -ine [IO.Path]::GetFullPath($SourceDir) -or ($origin -creplace '\.git$', '') -cne ($Repo -creplace '\.git$', '') -or $currentBranch -cne $Branch -or $status) {
        throw "Checkout $SourceDir has a different origin, branch, or uncommitted changes. Inspect it before retrying."
    }
}
# Keep these defaults in sync with bootstrap/install.sh.
$branch = 'stable'
$repo = 'https://github.com/kangmingxuan/oh-my-devenv.git'
$preset = ''; $name = ''; $email = ''; $dryRun = $false; $showHelp = $false
$seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
for ($i = 0; $i -lt $args.Count; $i++) {
    $option = $args[$i]
    if (-not $seen.Add($option)) { Exit-Usage "Duplicate option: $option" }
    switch -Regex ($option) {
        '^-(Preset|Branch|Repo|Name|Email)$' {
            if (++$i -ge $args.Count -or -not $args[$i] -or $args[$i].StartsWith('-')) { Exit-Usage "Missing or invalid value for $option" }
            switch ($option) {
                '-Preset' { $preset = $args[$i] }
                '-Branch' { $branch = $args[$i] }
                '-Repo' { $repo = $args[$i] }
                '-Name' { $name = $args[$i] }
                '-Email' { $email = $args[$i] }
            }
        }
        '^-DryRun$' { $dryRun = $true }
        '^-Help$' { $showHelp = $true }
        default { Exit-Usage 'Unknown option.' }
    }
}
if ($branch -ceq 'HEAD' -or $branch -match '[\s\p{Cc}~^:?*\[\\]' -or $branch.Contains('..') -or
    $branch -match '(^\.|^/|/\.|/$|//|@\{|\.lock(/|$)|\.$)') { Exit-Usage "Invalid branch: $branch" }
$https = '\Ahttps://[A-Za-z0-9.-]+(/[A-Za-z0-9_~.-]+)+/?\z'
$ssh = '\Agit@[A-Za-z0-9.-]+:[A-Za-z0-9_~.-]+/[A-Za-z0-9_~.-]+\.git\z'
if ($repo -notmatch $https -and $repo -notmatch $ssh -and
    -not ($env:OH_MY_DEVENV_TEST_ALLOW_LOCAL_REPO -eq '1' -and [IO.Path]::IsPathRooted($repo) -and $repo -notmatch '\p{Cc}')) { Exit-Usage 'Invalid repository URL.' }
if ($repo -match '(^|/|:)\.\.?(/|\z)' -or $repo -match '\Agit@[^:]+:\.') { Exit-Usage 'Invalid repository path.' }
if ($name -match '[,\r\n]' -or $email -match '[,\r\n]') { Exit-Usage 'Name and email cannot contain commas or line breaks.' }
if ($showHelp) {
    [Console]::WriteLine('Usage: bootstrap/install.ps1 [-Preset NAME] [-Branch BRANCH] [-Repo URL] [-Name NAME] [-Email EMAIL] [-DryRun] [-Help]')
    exit 0
}
try {
    if ($PSVersionTable.PSVersion -lt [version]'7.6') {
        $minimumPowerShell = [version]'7.6'
        $pwshPath = Find-PowerShell76 $minimumPowerShell
        if (-not $pwshPath) {
            if ($preset -and (Get-Command chezmoi -CommandType Application -ErrorAction SilentlyContinue)) {
                Assert-NoPresetConfig $preset (Get-ChezmoiConfigFile)
            }
            $winget = Get-Command winget -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
            if (-not $winget) { throw 'WinGet is required to install PowerShell. Install App Installer from Microsoft Store and open a new terminal.' }
            $installArgs = @('install', '--id', 'Microsoft.PowerShell', '--exact', '--source', 'winget')
            if ($dryRun) {
                [Console]::WriteLine('Platform: Windows; package manager: winget')
                [Console]::WriteLine("Missing bootstrap tools: pwsh (>= $minimumPowerShell)")
                [Console]::WriteLine("Repository: $repo`nBranch: $branch")
                [Console]::WriteLine("Planned: winget $($installArgs -join ' ')")
                [Console]::WriteLine("Planned after PowerShell $minimumPowerShell+ installation: re-run installer under pwsh to install missing git/chezmoi and run chezmoi init/apply")
                exit 0
            }
        }
        if (-not $PSCommandPath) { throw 'Save bootstrap/install.ps1 to a file and run it with -File to continue under PowerShell.' }
        if (-not $pwshPath) {
            Invoke-Checked $winget.Source ($installArgs + @('--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity'))
            $env:Path = Get-BootstrapPath
            $pwshPath = Find-PowerShell76 $minimumPowerShell
            if (-not $pwshPath) { throw 'PowerShell 7.6 or later was not found after WinGet completed. Open a new PowerShell 7 terminal and retry.' }
        }
        $pwshDirectory = Split-Path -Parent $pwshPath
        $firstPathEntry = ([string]$env:Path -split [IO.Path]::PathSeparator, 2)[0]
        if ($firstPathEntry -ine $pwshDirectory) {
            $env:Path = (@($pwshDirectory, $env:Path) | Where-Object { $_ }) -join [IO.Path]::PathSeparator
        }
        # Encode the original argument array to bypass legacy native argument quoting.
        $payload = ConvertTo-Json -InputObject @{ Script = $PSCommandPath; Args = @($args) } -Compress
        $payloadBase64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($payload))
        $handoff = @"
`$payload = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('$payloadBase64')) | ConvertFrom-Json -DateKind String
`$installerArguments = @(`$payload.Args)
& `$payload.Script @installerArguments
exit `$LASTEXITCODE
"@
        $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($handoff))
        # Let Windows PowerShell forward native stderr and then return the child status.
        $ErrorActionPreference = 'Continue'
        & $pwshPath -NoLogo -NoProfile -EncodedCommand $encoded
        exit $LASTEXITCODE
    }
    if (Get-Command git -CommandType Application -ErrorAction SilentlyContinue) {
        & git check-ref-format --branch $branch *> $null
        if ($LASTEXITCODE -ne 0) { Exit-Usage "Invalid branch: $branch" }
    }
    $winget = Get-Command winget -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    $sshCommand = Get-Command ssh -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $winget) { throw 'WinGet is required. Install App Installer from Microsoft Store and open a new terminal.' }
    if (-not $sshCommand) { throw 'OpenSSH is required on PATH. Install the Windows OpenSSH Client and open a new terminal.' }
    $missing = @('git', 'chezmoi' | Where-Object { -not (Get-Command $_ -CommandType Application -ErrorAction SilentlyContinue) })
    [Console]::WriteLine("Platform: Windows; package manager: winget`nMissing bootstrap tools: $($missing -join ', ')`nRepository: $repo`nBranch: $branch")
    if ($dryRun) {
        $configFile = $null
        if (Get-Command chezmoi -CommandType Application -ErrorAction SilentlyContinue) {
            $sourceDir = (& chezmoi source-path); if ($LASTEXITCODE -ne 0) { throw 'Could not resolve chezmoi source.' }
            $configFile = Get-ChezmoiConfigFile
            Assert-NoPresetConfig $preset $configFile
            [Console]::WriteLine("Source directory: $sourceDir")
            if (Get-Item -LiteralPath $sourceDir -Force -ErrorAction SilentlyContinue) {
                if (-not (Get-Command git -CommandType Application -ErrorAction SilentlyContinue)) { throw 'Git is required to verify the existing checkout.' }
                Assert-Checkout -SourceDir $sourceDir -Repo $repo -Branch $branch
            }
            if ($preset) { [Console]::WriteLine("Preset ${preset}: resolved from $sourceDir/bootstrap/manifests/presets.tsv on run") }
        } else {
            [Console]::WriteLine('Source directory: resolved by chezmoi after installation')
            if ($preset) { [Console]::WriteLine("Preset ${preset}: resolved after checkout") }
        }
        if ($configFile -and (Get-Item -LiteralPath $configFile -Force -ErrorAction SilentlyContinue)) {
            [Console]::WriteLine('Planned: chezmoi apply --source=<sourceDir>')
        } else {
            [Console]::WriteLine('Planned for first install: chezmoi init --source=<sourceDir> [--promptBool answers] [--promptString identity] --apply')
            if (-not $configFile) { [Console]::WriteLine('With an existing config: chezmoi apply --source=<sourceDir>') }
        }
        exit 0
    }
    if ($preset -and (Get-Command chezmoi -CommandType Application -ErrorAction SilentlyContinue)) {
        Assert-NoPresetConfig $preset (Get-ChezmoiConfigFile)
    }
    foreach ($tool in $missing) {
        $package = if ($tool -eq 'git') { 'Git.Git' } else { 'twpayne.chezmoi' }
        $installArgs = @('install', '--id', $package, '--exact', '--source', 'winget', '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity')
        if ($tool -eq 'git') { $installArgs += @('--scope', 'user') }
        Invoke-Checked $winget.Source $installArgs
    }
    if ($missing.Count) { $env:Path = Get-BootstrapPath }
    foreach ($tool in @('git', 'chezmoi')) { if (-not (Get-Command $tool -CommandType Application -ErrorAction SilentlyContinue)) { throw "$tool was not found on PATH after installation. Open a new terminal and retry." } }
    & git check-ref-format --branch $branch *> $null
    if ($LASTEXITCODE -ne 0) { Exit-Usage "Invalid branch: $branch" }
    $sourceDir = (& chezmoi source-path); if ($LASTEXITCODE -ne 0) { throw 'Could not resolve chezmoi source.' }
    $configFile = Get-ChezmoiConfigFile
    Assert-NoPresetConfig $preset $configFile
    if (-not (Get-Item -LiteralPath $sourceDir -Force -ErrorAction SilentlyContinue)) {
        [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($sourceDir)) | Out-Null
        Invoke-Checked 'git' @('clone', '--branch', $branch, '--', $repo, $sourceDir)
    }
    Assert-Checkout -SourceDir $sourceDir -Repo $repo -Branch $branch
    . (Join-Path $sourceDir 'bootstrap/windows/common.ps1')
    . (Join-Path $sourceDir 'bootstrap/windows/git-version.ps1')
    Confirm-GitVersion -ManifestPath (Join-Path $sourceDir 'bootstrap/manifests/git-min-version.txt') | Out-Null
    if (Get-Item -LiteralPath $configFile -Force -ErrorAction SilentlyContinue) {
        Invoke-Checked 'chezmoi' @('apply', "--source=$sourceDir")
        exit 0
    }
    $destination = (& chezmoi execute-template '{{ .chezmoi.destDir }}')
    if ($LASTEXITCODE -ne 0 -or -not $destination) { throw 'Could not resolve chezmoi destination.' }
    . (Join-Path $sourceDir 'bootstrap/windows/bootstrap-env.ps1')
    $null = Get-BootstrapEnvironment -Destination $destination
    $initArgs = @('init', "--source=$sourceDir")
    if ($preset) {
        . (Join-Path $sourceDir 'bootstrap/windows/stack-selection.ps1')
        . (Join-Path $sourceDir 'bootstrap/windows/presets.ps1')
        try { $answers = Get-PresetAnswer $preset } catch {
            if ($_.Exception.Message.StartsWith('Unknown preset ')) { [Console]::Error.WriteLine($_.Exception.Message); exit 2 }
            throw
        }
        if ($answers.Split(',')[0].EndsWith('=true', [StringComparison]::Ordinal)) {
            $supported = (& chezmoi "--source=$sourceDir" execute-template '{{ includeTemplate "desktop-platform-supported" . }}')
            if ($LASTEXITCODE -ne 0 -or $supported -cne 'true') {
                $rows = [IO.File]::ReadAllLines((Join-Path $sourceDir 'bootstrap/manifests/presets.tsv'))
                $headless = @($rows | Where-Object { -not $_.StartsWith('#') } | ForEach-Object { $fields = $_.Split("`t"); if ($fields[1] -ceq 'false') { $fields[0] } })
                if (-not $headless.Count) { $headless = @('none') }
                throw "This preset needs a supported desktop platform. Headless presets: $($headless -join ', ')."
            }
        }
        $initArgs += @('--promptBool', $answers)
    }
    $strings = @()
    if ($name) { $strings += "Git author name=$name" }
    if ($email) { $strings += "Git author email address=$email" }
    if ($strings.Count) { $initArgs += @('--promptString', ($strings -join ',')) }
    if ([Console]::IsInputRedirected -and $preset -and $name -and $email) { $initArgs += '--no-tty' }
    $initArgs += '--apply'
    Invoke-Checked 'chezmoi' $initArgs
} catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    if ($_.Exception.Message.StartsWith('Unknown preset ')) { exit 2 }
    exit 1
}
