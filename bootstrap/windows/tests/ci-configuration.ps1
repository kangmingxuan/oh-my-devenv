[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '',
    Justification = 'Fixture diagnostics are written to the hosted CI log.')]
param(
    [Parameter(Mandatory)][ValidateSet('unit', 'smoke', 'apply')][string]$Mode,
    [switch]$Agents
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not $IsWindows -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted') {
    throw 'Run this CI fixture on a disposable GitHub-hosted Windows runner.'
}

$helpers = Split-Path -Parent $PSScriptRoot
. (Join-Path $helpers 'common.ps1')
. (Join-Path $helpers 'preflight.ps1')
. (Join-Path $helpers 'backup.ps1')
. (Join-Path $helpers 'check-report.ps1')
. (Join-Path $helpers 'profile.ps1')
. (Join-Path $helpers 'local-overlays.ps1')
. (Join-Path $helpers 'system-packages.ps1')
. (Join-Path $helpers 'desktop.ps1')
. (Join-Path $helpers 'user-path.ps1')
. (Join-Path $helpers 'mise.ps1')
. (Join-Path $helpers 'ecosystem.ps1')
. (Join-Path $helpers 'completions.ps1')

# Isolate in-process information-stream captures from the runner's terminal.
$env:NO_COLOR = '1'
. (Join-Path $PSScriptRoot 'fixtures/output-expected.ps1')
. (Join-Path $PSScriptRoot 'fixtures/go-profile-path.ps1')
$fixtureOutput = @(Read-OutputGolden)
$drill = $env:CI_RECOVERY_DRILL -ceq 'true'

function Write-RecoveryPhase {
    param([string]$Phase)
    if ($drill) { [IO.File]::AppendAllText($env:GITHUB_OUTPUT, "$Phase=pass`n") }
}

function Invoke-FixtureJsonCheck {
    Invoke-NativeCommand -Executable $pwsh -Arguments @(
        '-NoProfile', '-NonInteractive', '-File', (Join-Path $helpers 'omd.ps1'), '--config', $config, 'check', '--format', 'json'
    ) -AllowFailure -TimeoutSeconds 300
}

function Get-PreviewInventory {
    param([string[]]$Path)

    $entries = [Collections.Generic.List[string]]::new()
    foreach ($item in Get-Item -LiteralPath $Path -Force) {
        # PowerShell writes its startup cache on every launch; it is not restore output.
        if (-not $item.PSIsContainer -and $item.Name -clike 'StartupProfileData-*' -and $item.Directory.Name -ceq 'PowerShell' -and
            $item.Directory.Parent.Name -ceq 'Microsoft') { continue }
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Unexpected link '$item'." }
        if ($item.PSIsContainer) {
            $entries.Add("directory $($item.FullName)")
            foreach ($child in Get-ChildItem -LiteralPath $item.FullName -Force) {
                $entries.AddRange([string[]]@(Get-PreviewInventory -Path $child.FullName))
            }
        } else {
            $hash = (Get-FileHash -LiteralPath $item.FullName -Algorithm SHA256).Hash
            $entries.Add("file $hash $($item.FullName)")
        }
    }
    $entries.Sort([StringComparer]::Ordinal)
    $entries
}

function Invoke-CheckedPreview {
    param([string[]]$Arguments, [hashtable]$Environment, [string[]]$Path)

    # Let PowerShell create its startup cache directories before the baseline inventory.
    $null = Invoke-NativeCommand -Executable $pwsh -Arguments @('-NoProfile', '-NonInteractive', '-Command', 'exit 0') `
        -Environment $Environment
    [string[]]$before = @(Get-PreviewInventory -Path $Path)
    $result = Invoke-NativeCommand -Executable $pwsh -Arguments $Arguments -Environment $Environment
    [string[]]$after = @(Get-PreviewInventory -Path $Path)
    if (-not [Linq.Enumerable]::SequenceEqual[string]($before, $after)) {
        Compare-Object $before $after | Select-Object -First 50 | ForEach-Object { Write-Host "$($_.SideIndicator) $($_.InputObject)" }
        throw 'Restore preview changed the destination.'
    }
    $result
}

function Get-FixtureOutputLabel {
    param([string]$Level)
    $row = $fixtureOutput | Where-Object { $_.Mode -ceq 'plain' -and $_.Level -ceq $Level }
    ($row.Bytes.TrimStart() -split ' ')[0]
}

$previewLabel = Get-FixtureOutputLabel -Level would
$okLabel = Get-FixtureOutputLabel -Level ok
$nextLabel = Get-FixtureOutputLabel -Level next
$missingLabel = Get-FixtureOutputLabel -Level missing

function Invoke-FixtureChezmoi {
    param([string[]]$Arguments, [switch]$AllowFailure, [int]$TimeoutSeconds = 0)

    Invoke-NativeCommand -Executable $chezmoi.Source -Arguments ($chezmoiArgs + $Arguments) -AllowFailure:$AllowFailure -TimeoutSeconds $TimeoutSeconds
}

function Invoke-FixtureApply {
    param([switch]$Reapply, [switch]$AfterRestore)

    if ($Mode -ceq 'smoke') { $exportsBeforeApply = Get-FixtureWinGetExportCount }
    $applyArgs = @('apply')
    if (-not ($drill -and $AfterRestore)) { $applyArgs += '--force' }
    $result = Invoke-FixtureChezmoi -Arguments $applyArgs -AllowFailure -TimeoutSeconds 900
    Write-Host $result.Stdout
    Write-Host $result.Stderr
    $script:fixtureInstallLog += $result.Stdout + $result.Stderr
    if ($result.ExitCode -ne 0) { throw "Windows fixture apply exited with code $($result.ExitCode)." }
    if ($result.Stdout -notmatch 'Installing shell completions\.\.\.') {
        throw 'The PowerShell completion hook did not run.'
    }
    if ($Reapply -and ($result.Stdout + $result.Stderr) -match '(?:Syncing mise-managed|Syncing Go tools|Syncing uv tools|Syncing ecosystem tools|Installing agent CLIs|Installing jdx.mise)') {
        throw 'Reapply ran an unchanged runtime or tool installer.'
    }
    if (-not $result.Stdout.Contains("  $nextLabel Open PowerShell 7 (pwsh)") -or
        -not $result.Stdout.Contains('Windows Terminal opens Windows PowerShell 5.1')) {
        throw 'The Windows check hook omitted its next steps.'
    }
    if ($Mode -ceq 'smoke') {
        $exportsAfterApply = Get-FixtureWinGetExportCount
        Assert-FixtureWinGetExport -Before $exportsBeforeApply -After $exportsAfterApply -Phase 'apply'
    }
    if ($AfterRestore) { Write-RecoveryPhase reapply }
    $check = Invoke-FixtureJsonCheck
    if ($check.ExitCode -ne 0) {
        Write-Host $check.Stderr
        throw "The standalone Windows check exited with code $($check.ExitCode)."
    }
    if ($Mode -ceq 'smoke') {
        Assert-FixtureWinGetExport -Before $exportsAfterApply -After (Get-FixtureWinGetExportCount) -Phase 'standalone check'
    }
    $required = @('config.selection', 'managed.files', 'runtime.mise', 'shell.path', 'shell.profile',
        'shell.completions', 'shell.completion-probe', 'system.git-config', 'system.packages', 'system.ssh', 'system.version')
    if ($fixtureConfig.data.desktopBaseline) { $required += @('desktop.packages', 'desktop.assets') }
    $enabledStacks = @(Get-KnownStack | Where-Object { $fixtureConfig.data.stacks[$_] })
    $uvTools = @(Read-UvToolManifest -Path (Join-Path $source 'bootstrap/manifests/ecosystem/uv-tools.txt') -EnabledStacks $enabledStacks)
    if ('go' -cin $enabledStacks) { $required += 'ecosystem.go' }
    if ($uvTools.Count) { $required += 'ecosystem.uv' }
    $catalog = Read-CheckCatalog -Path (Join-Path $source 'bootstrap/manifests/checks.tsv')
    $subject = @{
        'system.version' = @('chezmoi:', 'git:', 'mise:', 'ssh:')
        'runtime.mise' = @('mise ls --missing:', 'mise profile commands:')
    }
    $script:fixtureCheckReport = Read-CheckReport -Document $check.Stdout -ExitCode $check.ExitCode -Catalog $catalog `
        -Required $required -RequiredSubject $subject
    if ($AfterRestore) { Write-RecoveryPhase final }
}

function Get-FixtureApplyPhase {
    param([string]$Log, [string]$Heading)

    $boundary = '^==> (?:Installing agent CLIs|Installing shell completions|Running environment checks)\.\.\.\r?$'
    $pattern = '(?ms)^==> ' + [regex]::Escape($Heading) + "\r?\n(?<body>.*?)(?=$boundary|\z)"
    $match = [regex]::Match($Log, $pattern)
    if (-not $match.Success) { throw "First apply omitted '$Heading'." }
    $match.Groups['body'].Value
}

function Set-FixtureText {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Internal fixture setup runs only on a disposable hosted runner.')]
    param([string]$Path, [string]$Content)

    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path))
    [IO.File]::WriteAllText($Path, $Content)
}

function Assert-FixtureGoDefault {
    param(
        [string]$ReportedGoBin,
        [string]$ReportedGoPath,
        [string]$MiseInstallDirectory,
        [string]$ResolvedGoBin,
        [string]$UserGoBin
    )

    $workspace = Get-FirstGoWorkspace -PathList $ReportedGoPath
    if (-not $workspace -or -not $MiseInstallDirectory) {
        throw "Expected a Go workspace and a mise install directory. Found '$ReportedGoPath' and '$MiseInstallDirectory'."
    }
    $expected = Join-Path $workspace 'bin'
    $expectedKey = ConvertTo-PathKey $expected
    $miseKey = ConvertTo-PathKey $MiseInstallDirectory
    $actualKey = ConvertTo-PathKey $(if ($ReportedGoBin) { $ReportedGoBin } else { $expected })
    if ($actualKey -ceq $miseKey -or $actualKey.StartsWith("$miseKey/", [StringComparison]::Ordinal)) {
        throw "Go reported a bin directory under the mise install directory '$MiseInstallDirectory'. Reported '$ReportedGoBin'."
    }
    if ($actualKey -cne $expectedKey) {
        throw "Go reported GOBIN '$ReportedGoBin'. Expected an empty value or '$expected'."
    }
    if ((ConvertTo-PathKey $ResolvedGoBin) -cne $expectedKey -or (ConvertTo-PathKey $UserGoBin) -cne $expectedKey) {
        throw "Expected Go's default '$expected'. The production lookup returned '$ResolvedGoBin' and the user Path entry is '$UserGoBin'."
    }
}

function Assert-FixtureGoEnvironment {
    param([string]$GoExecutable, [string]$Directory, [string]$ProfileSource)

    $originalSettings = @{ GOENV = $env:GOENV; GOBIN = $env:GOBIN; GOPATH = $env:GOPATH }
    try {
        $env:GOENV = Join-Path $Directory 'go-fixture.env'
        $env:GOBIN = $null
        $env:GOPATH = $null
        $savedGoBin = Join-Path $Directory 'saved Go bin'
        $null = Invoke-NativeCommand -Executable $GoExecutable -Arguments @('env', '-w', "GOBIN=$savedGoBin") `
            -WorkingDirectory $Directory -Environment @{ GOROOT = $null; GOTOOLCHAIN = 'local' }
        $actual = Get-GoToolBin -GoExecutable $GoExecutable
        if ((ConvertTo-PathKey $actual) -cne (ConvertTo-PathKey $savedGoBin)) {
            throw "Go reported install directory '$actual'. Expected saved GOBIN '$savedGoBin'."
        }

        if ($IsWindows) {
            $env:GOENV = 'off'
            $workspace = Join-Path $Directory 'Go workspace'
            $second = Join-Path $Directory 'another workspace'
            $env:GOPATH = '"{0}";{1}' -f $workspace, $second
            $expected = Join-Path $workspace 'bin'
            $actual = Get-GoToolBin -GoExecutable $GoExecutable
            if ((ConvertTo-PathKey $actual) -cne (ConvertTo-PathKey $expected) -or
                (ConvertTo-PathKey (Get-DefaultGoBin)) -cne (ConvertTo-PathKey $expected)) {
                throw "Expected the Go install and profile PATH directories to use the first quoted workspace '$expected'."
            }

            $workspace = Join-Path $Directory 'Go; workspace'
            $env:GOPATH = '"{0}";{1}' -f $workspace, $second
            $bin = Join-Path $workspace 'bin'
            $diagnostic = Get-GoBinPathError -Directory $bin
            foreach ($lookup in @({ Get-GoToolBin -GoExecutable $GoExecutable }, { Get-ManagedProfilePathEntry -Go })) {
                try {
                    $null = & $lookup
                    throw "Expected the Go Path validation to reject '$bin'."
                } catch {
                    if ($_.Exception.Message -cne $diagnostic) { throw }
                }
            }
            $profileDirectory = Join-Path $Directory 'isolated-go-profile'
            $probe = Get-FixtureGoProfileState -Source $ProfileSource -Directory $profileDirectory -GoPath $env:GOPATH
            $expectedPath = (@(Get-ManagedProfilePathEntry) + $probe.InitialPath) -join ';'
            if ($probe.Path -cne $expectedPath -or $probe.Warnings.Count -ne 1 -or $probe.Warnings[0] -cne $diagnostic) {
                throw "Expected startup to warn once and skip the Go directory '$bin'."
            }
        }
    } finally {
        foreach ($name in $originalSettings.Keys) {
            $variable = "Env:$name"
            $originalValue = $originalSettings[$name]
            if ($null -eq $originalValue) {
                Remove-Item -LiteralPath $variable -ErrorAction SilentlyContinue
            } else {
                Set-Item -LiteralPath $variable -Value $originalValue
            }
        }
        foreach ($name in $originalSettings.Keys) {
            if ((Test-Path -LiteralPath "Env:$name") -ne ($null -ne $originalSettings[$name]) -or
                [Environment]::GetEnvironmentVariable($name) -cne $originalSettings[$name]) {
                throw "Could not restore environment variable '$name' after probing Go settings."
            }
        }
    }
}

function Assert-UnsafeSshAcl {
    param([string]$Path)

    $original = Get-Acl -LiteralPath $Path
    $unsafe = Get-Acl -LiteralPath $Path
    $everyone = [Security.Principal.SecurityIdentifier]::new('S-1-1-0')
    $rule = [Security.AccessControl.FileSystemAccessRule]::new($everyone, 'Write', 'Allow')
    $unsafe.AddAccessRule($rule)
    Set-Acl -LiteralPath $Path -AclObject $unsafe
    try {
        $result = Invoke-NativeCommand -Executable $ssh.Source -Arguments @('-v', '-G', 'oh-my-devenv-check.invalid') -AllowFailure
        if ($result.ExitCode -eq 0 -or $result.Stderr -notmatch 'Bad owner or permissions') {
            throw "SSH did not reject the unsafe ACL on '$Path'. Exit $($result.ExitCode).`n$($result.Stderr)"
        }
        Write-Host "SSH rejected the unsafe ACL on '$Path'."
        Write-Host $result.Stderr
        Assert-FixtureCheckFailure -Pattern 'Bad owner or permissions'
    } finally {
        Set-Acl -LiteralPath $Path -AclObject $original
    }
}

function Assert-FixtureGitValue {
    param([string]$Root, [hashtable]$Environment, [string]$ExpectedFile, [string[]]$Keys)

    $expectedOrigin = 'file:' + $ExpectedFile.Replace('\', '/')
    foreach ($key in $Keys) {
        $expected = (Invoke-NativeCommand -Executable $git.Source -Arguments @(
            'config', '--file', $ExpectedFile, '--no-includes', '--get', $key
        ) -Environment $Environment).Stdout.TrimEnd()
        $effective = (Invoke-NativeCommand -Executable $git.Source -Arguments @(
            '-C', $Root, 'config', '--null', '--show-origin', '--show-scope', '--get', $key
        ) -Environment $Environment).Stdout
        $fields = $effective -split "`0"
        $display = ($fields -join ' ').TrimEnd()
        Write-Host "Effective ${key}: $display"
        if ($fields.Count -ne 4 -or $fields[0] -cne 'global' -or
            $fields[1].Replace('\', '/') -ine $expectedOrigin -or $fields[2] -cne $expected) {
            throw "Expected global $key from '$ExpectedFile'. Got '$display'."
        }
    }
}

function Assert-FixtureGitDefault {
    $fsPolicy = Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem' `
        -Name 'LongPathsEnabled' -ErrorAction SilentlyContinue
    $longPathsEnabled = if ($null -ne $fsPolicy) { $fsPolicy.LongPathsEnabled } else { $null }
    Write-Host "Runner HKLM LongPathsEnabled: $(if ($null -eq $longPathsEnabled) { '<unset>' } else { $longPathsEnabled })"

    $gitFixtureRoot = [IO.Directory]::CreateDirectory((Join-Path $fixture 'git-defaults')).FullName
    $gitFixtureHome = [IO.Directory]::CreateDirectory((Join-Path $gitFixtureRoot 'home')).FullName
    $gitFixtureXdg = [IO.Directory]::CreateDirectory((Join-Path $gitFixtureRoot 'xdg')).FullName
    $gitSystemConfig = Join-Path $gitFixtureRoot 'system.gitconfig'
    Set-FixtureText -Path $gitSystemConfig -Content "[core]`n    autocrlf = true`n"
    $gitEnv = @{
        HOME = $gitFixtureHome
        XDG_CONFIG_HOME = $gitFixtureXdg
        GIT_CONFIG_GLOBAL = $gitConfig
        GIT_CONFIG_SYSTEM = $gitSystemConfig
        GIT_CONFIG_NOSYSTEM = $null
    }
    $portableGitKeys = @('diff.algorithm', 'fetch.prune', 'merge.conflictstyle')

    try {
        Assert-FixtureGitValue -Root $gitFixtureRoot -Environment $gitEnv -ExpectedFile $gitConfig -Keys $portableGitKeys
        $effectiveAutoCrlf = (Invoke-NativeCommand -Executable $git.Source -Arguments @(
            '-C', $gitFixtureRoot, 'config', '--show-origin', '--show-scope', '--get', 'core.autocrlf'
        ) -Environment $gitEnv).Stdout.Trim()
        $effectiveLongPaths = (Invoke-NativeCommand -Executable $git.Source -Arguments @(
            '-C', $gitFixtureRoot, 'config', '--show-origin', '--show-scope', '--get', 'core.longpaths'
        ) -Environment $gitEnv).Stdout.Trim()
        Write-Host "Effective core.autocrlf: $effectiveAutoCrlf"
        Write-Host "Effective core.longpaths: $effectiveLongPaths"
        if ($effectiveAutoCrlf -notmatch '^global\s' -or $effectiveLongPaths -notmatch '^global\s') {
            throw "Expected global scope for managed Git core defaults. Got '$effectiveAutoCrlf' and '$effectiveLongPaths'."
        }

        $eolRepo = [IO.Directory]::CreateDirectory((Join-Path $gitFixtureRoot 'eol-repo')).FullName
        $null = Invoke-NativeCommand -Executable $git.Source -Arguments @('-C', $eolRepo, 'init', '-q') -Environment $gitEnv
        $sampleFile = Join-Path $eolRepo 'sample.txt'
        [byte[]]$crlfBytes = [Text.Encoding]::ASCII.GetBytes("line1`r`nline2`r`n")
        [byte[]]$lfBytes = [Text.Encoding]::ASCII.GetBytes("line1`nline2`n")
        [IO.File]::WriteAllBytes($sampleFile, $crlfBytes)
        $null = Invoke-NativeCommand -Executable $git.Source -Arguments @('-C', $eolRepo, 'add', 'sample.txt') -Environment $gitEnv
        $null = Invoke-NativeCommand -Executable $git.Source -Arguments @('-C', $eolRepo, 'commit', '-q', '-m', 'add crlf sample') -Environment $gitEnv
        $eolInfo = (Invoke-NativeCommand -Executable $git.Source -Arguments @(
            '-C', $eolRepo, 'ls-files', '--eol', '--', 'sample.txt'
        ) -Environment $gitEnv).Stdout.Trim()
        if ($eolInfo -notmatch '^i/lf\s+w/\S+\s+attr/\s+sample\.txt$') {
            throw "Expected newly added CRLF text without attributes to be stored as LF. Got '$eolInfo'."
        }
        [IO.File]::Delete($sampleFile)
        $null = Invoke-NativeCommand -Executable $git.Source -Arguments @('-C', $eolRepo, 'checkout', '--', 'sample.txt') -Environment $gitEnv
        if (-not [Linq.Enumerable]::SequenceEqual[byte]([IO.File]::ReadAllBytes($sampleFile), $lfBytes)) {
            throw 'Expected fresh checkout of LF blob without attributes to remain LF.'
        }

        $originalOverlayBytes = [IO.File]::ReadAllBytes($gitOverlay)
        try {
            $overrides = @'

[core]
    autocrlf = true
[diff]
    algorithm = patience
[fetch]
    prune = false
[merge]
    conflictstyle = diff3
'@
            $overrideContent = [IO.File]::ReadAllText($gitOverlay) + $overrides + "`n"
            Set-FixtureText -Path $gitOverlay -Content $overrideContent
            Assert-FixtureGitValue -Root $gitFixtureRoot -Environment $gitEnv -ExpectedFile $gitOverlay -Keys $portableGitKeys
            $overriddenAutoCrlf = (Invoke-NativeCommand -Executable $git.Source -Arguments @(
                '-C', $gitFixtureRoot, 'config', '--show-origin', '--show-scope', '--get', 'core.autocrlf'
            ) -Environment $gitEnv).Stdout.Trim()
            Write-Host "Overridden core.autocrlf: $overriddenAutoCrlf"
            if ($overriddenAutoCrlf -notmatch '\strue$') {
                throw "Local Git include did not override core.autocrlf. Got '$overriddenAutoCrlf'."
            }
            [IO.File]::Delete($sampleFile)
            $null = Invoke-NativeCommand -Executable $git.Source -Arguments @('-C', $eolRepo, 'checkout', '--', 'sample.txt') -Environment $gitEnv
            if (-not [Linq.Enumerable]::SequenceEqual[byte]([IO.File]::ReadAllBytes($sampleFile), $crlfBytes)) {
                throw 'Overriding core.autocrlf in the local Git include did not affect checkout bytes.'
            }
        } finally {
            [IO.File]::WriteAllBytes($gitOverlay, $originalOverlayBytes)
        }

        $longRepo = [IO.Directory]::CreateDirectory((Join-Path $gitFixtureRoot 'long-repo')).FullName
        $null = Invoke-NativeCommand -Executable $git.Source -Arguments @('-C', $longRepo, 'init', '-q') -Environment $gitEnv
        $longSegments = @(1..7 | ForEach-Object { "seg$_-" + ('a' * 36) }) + @('deep-file.txt')
        $longRelative = $longSegments -join '/'
        $longFullPath = Join-Path $longRepo ($longSegments -join '\')
        if ($longFullPath.Length -le 260) {
            throw "Fixture path length $($longFullPath.Length) must exceed 260 characters."
        }
        $extendedLongFile = "\\?\$longFullPath"
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($extendedLongFile))
        [IO.File]::WriteAllText($extendedLongFile, "long path payload`n")
        $null = Invoke-NativeCommand -Executable $git.Source -Arguments @('-C', $longRepo, 'add', '--', $longRelative) -Environment $gitEnv
        $null = Invoke-NativeCommand -Executable $git.Source -Arguments @('-C', $longRepo, 'commit', '-q', '-m', 'add long path') -Environment $gitEnv
        $longClone = Join-Path $gitFixtureRoot 'long-clone'
        $null = Invoke-NativeCommand -Executable $git.Source -Arguments @('clone', '-q', $longRepo, $longClone) -Environment $gitEnv
        $clonedLongFile = "\\?\$longClone\$($longSegments -join '\')"
        if (-not [IO.File]::Exists($clonedLongFile)) {
            throw "Git clone did not check out the >260-character path at '$clonedLongFile'."
        }
        Write-Host "Git add and clone succeeded for $($longFullPath.Length)-character path."
    } finally {
        $extendedRoot = "\\?\$gitFixtureRoot"
        if ([IO.Directory]::Exists($extendedRoot)) {
            foreach ($file in [IO.Directory]::EnumerateFiles($extendedRoot, '*', [IO.SearchOption]::AllDirectories)) {
                $attributes = [IO.File]::GetAttributes($file)
                if (($attributes -band [IO.FileAttributes]::ReadOnly) -ne 0) {
                    [IO.File]::SetAttributes($file, [IO.FileAttributes]::Normal)
                }
            }
            [IO.Directory]::Delete($extendedRoot, $true)
        }
    }
}

function Assert-FixtureCheckFailure {
    param([string]$Pattern, [switch]$ReadSavedDesktop)

    $diagnostic = [IO.StringWriter]::new()
    $originalError = [Console]::Error
    try {
        [Console]::SetError($diagnostic)
        $desktopArgument = @{}
        if (-not $ReadSavedDesktop) { $desktopArgument.DesktopBaseline = $fixtureConfig.data.desktopBaseline }
        & (Join-Path $helpers 'check.ps1') -Destination $destination -ProfilePath $profilePath `
            -Config $config @desktopArgument -RegistryPath $pathTarget.RegistryPath `
            -ProbeFixtureBin $fixtureConfig.scriptEnv.OH_MY_DEVENV_WINDOWS_PROBE_BIN
        $exitCode = $LASTEXITCODE
        $output = $diagnostic.ToString()
    } finally {
        [Console]::SetError($originalError)
        $diagnostic.Dispose()
    }
    if ($exitCode -eq 0 -or $output -notmatch $Pattern) {
        throw "Expected the checker to fail with '$Pattern'. Exit $exitCode.`n$output"
    }
    Write-Host $output
}

function Assert-FixtureGitFloorFailure {
    $floorSource = Join-Path $fixture 'git-floor-source'
    $floorDestination = Join-Path $fixture 'git-floor-home'
    $floorConfigPath = Join-Path $fixture 'git-floor.json'
    $floorBackup = Join-Path $fixture 'git-floor-backup'
    $floorHooks = [IO.Directory]::CreateDirectory((Join-Path $floorSource '.chezmoiscripts')).FullName
    foreach ($entry in @('.chezmoiignore', '.chezmoitemplates', 'bootstrap', 'dot_config', 'dot_gitconfig.tmpl')) {
        Copy-Item -LiteralPath (Join-Path $source $entry) -Destination $floorSource -Recurse
    }
    foreach ($hook in @('run_before_00-banner.ps1.tmpl', 'run_once_before_10-bootstrap.ps1.tmpl',
        'run_onchange_after_20-install-system-packages.ps1.tmpl')) {
        Copy-Item -LiteralPath (Join-Path $source ".chezmoiscripts/$hook") -Destination $floorHooks
    }
    $minimum = '99.0'
    Set-FixtureText -Path (Join-Path $floorSource 'bootstrap/manifests/git-min-version.txt') -Content "$minimum`n"
    $floorConfig = $fixtureConfig.Clone()
    $floorConfig.persistentState = Join-Path $fixture 'git-floor-state.boltdb'
    $floorConfig.scriptEnv = $fixtureConfig.scriptEnv.Clone()
    $floorConfig.scriptEnv.OH_MY_DEVENV_WINDOWS_BACKUP_ROOT = $floorBackup
    Set-FixtureText -Path $floorConfigPath -Content ($floorConfig | ConvertTo-Json -Depth 4)

    $sentinel = "# pre-existing Git configuration`n"
    $floorGitConfig = Join-Path $floorDestination '.gitconfig'
    $newTarget = Join-Path $floorDestination '.git-floor-new'
    Set-FixtureText -Path $floorGitConfig -Content $sentinel
    Set-FixtureText -Path (Join-Path $floorSource 'dot_git-floor-new') -Content 'managed content'
    $observed = (Invoke-NativeCommand -Executable $git.Source -Arguments @('--version')).Stdout.Trim()
    $expected = [regex]::Escape("Found '$observed'. Git $minimum or newer is required for merge.conflictstyle = zdiff3.")
    $failedApply = Invoke-NativeCommand -Executable $chezmoi.Source -AllowFailure -TimeoutSeconds 60 -Arguments @(
        "--source=$floorSource", "--config=$floorConfigPath", "--destination=$floorDestination", 'apply', '--force'
    )
    if ($failedApply.ExitCode -eq 0 -or ($failedApply.Stderr + $failedApply.Stdout) -notmatch $expected) {
        throw "Expected Hook 00 to reject Git below the fixture floor.`n$($failedApply.Stderr)`n$($failedApply.Stdout)"
    }
    if (-not [IO.File]::Exists($floorGitConfig) -or [IO.File]::ReadAllText($floorGitConfig) -cne $sentinel -or
        [IO.File]::Exists($newTarget) -or [IO.Directory]::Exists($floorBackup) -or
        [IO.File]::Exists($env:OH_MY_DEVENV_TEST_WINGET_LOG)) {
        throw 'The Git preflight allowed managed writes, backup, or WinGet activity.'
    }
    $floorChecker = Join-Path $floorSource 'bootstrap/windows/check.ps1'
    $failedCheck = Invoke-NativeCommand -Executable $pwsh -AllowFailure -TimeoutSeconds 60 -Arguments @(
        '-NoLogo', '-NoProfile', '-File', $floorChecker, '-Destination', $floorDestination,
        '-Config', $floorConfigPath, '-ProfilePath', $profilePath, '-RegistryPath', $pathTarget.RegistryPath
    )
    if ($failedCheck.ExitCode -eq 0 -or ($failedCheck.Stderr + $failedCheck.Stdout) -notmatch $expected) {
        throw "Expected the direct checker to reject Git below the fixture floor.`n$($failedCheck.Stderr)`n$($failedCheck.Stdout)"
    }
    Write-Host 'Hook 00 and the direct checker rejected the synthetic Git floor.'
}

function Assert-FixturePrerequisiteFailure {
    param([ValidateSet('ssh', 'redistributable')][string]$Prerequisite)

    $root = Join-Path $fixture "missing-$Prerequisite"
    $testSource = Join-Path $root 'source'
    $testDestination = Join-Path $root 'home'
    $testHooks = [IO.Directory]::CreateDirectory((Join-Path $testSource '.chezmoiscripts')).FullName
    foreach ($entry in @('.chezmoiignore', '.chezmoitemplates', 'bootstrap', 'dot_config', 'dot_gitconfig.tmpl')) {
        Copy-Item -LiteralPath (Join-Path $source $entry) -Destination $testSource -Recurse
    }
    foreach ($hook in @('run_before_00-banner.ps1.tmpl', 'run_once_before_10-bootstrap.ps1.tmpl')) {
        Copy-Item -LiteralPath (Join-Path $source ".chezmoiscripts/$hook") -Destination $testHooks
    }
    $helper = Join-Path $testSource 'bootstrap/windows/preflight.ps1'
    if ($Prerequisite -eq 'ssh') {
        # Stub lookup in this source copy after Hook 00 has found and checked Git.
        Add-Content -LiteralPath $helper -Value @'

function Get-PathApplication {
    param([string]$Name, [switch]$Optional)
    if ($Name -cne 'ssh' -or -not $Optional) { throw "Unexpected lookup for '$Name'." }
    $null
}
'@
        $expected = 'ssh is missing from PATH.*Windows OpenSSH Client optional feature'
    } else {
        # Run the real probe against an empty directory instead of Windows System32.
        $systemDirectory = [IO.Directory]::CreateDirectory((Join-Path $root 'system')).FullName
        $escapedDirectory = $systemDirectory.Replace("'", "''")
        Add-Content -LiteralPath $helper -Value (
            "`n`$PSDefaultParameterValues['Confirm-WindowsPrerequisite:SystemDirectory'] = '$escapedDirectory'"
        )
        $architecture = [Runtime.InteropServices.RuntimeInformation]::OSArchitecture
        $expected = "vcruntime140\.dll.*Microsoft Visual C\+\+ 2015\+ Redistributable for $architecture at machine scope"
    }

    $backup = Join-Path $root 'backup'
    $testConfigPath = Join-Path $root 'chezmoi.json'
    $testData = $fixtureConfig.data.Clone()
    $testData.desktopBaseline = $false
    Set-FixtureText -Path $testConfigPath -Content (@{
        data = $testData
        interpreters = $fixtureConfig.interpreters
        persistentState = Join-Path $root 'state.boltdb'
        scriptEnv = @{ OH_MY_DEVENV_WINDOWS_BACKUP_ROOT = $backup }
    } | ConvertTo-Json -Depth 4)
    $testGitConfig = Join-Path $testDestination '.gitconfig'
    $newTarget = Join-Path $testDestination '.preflight-new'
    $sentinel = "# pre-existing Git configuration`n"
    Set-FixtureText -Path $testGitConfig -Content $sentinel
    Set-FixtureText -Path (Join-Path $testSource 'dot_preflight-new') -Content 'managed content'

    $failedApply = Invoke-NativeCommand -Executable $chezmoi.Source -AllowFailure -TimeoutSeconds 60 -Arguments @(
        "--source=$testSource", "--config=$testConfigPath", "--destination=$testDestination", 'apply', '--force'
    )
    if ($failedApply.ExitCode -eq 0 -or ($failedApply.Stderr + $failedApply.Stdout) -notmatch $expected) {
        throw "Expected Hook 00 to reject missing $Prerequisite.`n$($failedApply.Stderr)`n$($failedApply.Stdout)"
    }
    if (-not [IO.File]::Exists($testGitConfig) -or [IO.File]::ReadAllText($testGitConfig) -cne $sentinel -or
        [IO.File]::Exists($newTarget) -or [IO.Directory]::Exists($backup)) {
        throw "Hook 00 allowed managed writes or backup with missing $Prerequisite."
    }
    Write-Host "Hook 00 rejected missing $Prerequisite before managed writes or backup."
}

function Initialize-FixtureMiseInventory {
    param([hashtable]$Versions)

    $inventory = @{}
    foreach ($name in $Versions.Keys) {
        $inventory[$name] = @(@{ version = $Versions[$name]; active = $true; installed = $true; source = @{ path = $miseConfig } })
    }
    # Model an installed overlay tool whose key cannot resolve to a Windows executable in the stub.
    $inventory.Add('npm:oh-my-devenv-fixture', @(@{
        version = '1.2.3'; active = $true; installed = $true; source = @{ path = $overlayPaths['mise'] }
    }))
    Set-FixtureText -Path (Join-Path $fixture 'mise-tools.txt') -Content ($Versions.Keys -join "`n")
    Set-FixtureText -Path (Join-Path $fixture 'mise-inventory.json') -Content ($inventory | ConvertTo-Json -Depth 5)
    Set-FixtureText -Path (Join-Path $fixture 'mise-python-version') -Content $Versions.python
}

function Assert-FixtureAgentDesktopChoice {
    $probeSource = [IO.Directory]::CreateDirectory((Join-Path $fixture "agent checker's source")).FullName
    foreach ($directory in '.chezmoiignore', 'bootstrap', '.chezmoitemplates', 'dot_config') {
        Copy-Item -LiteralPath (Join-Path $source $directory) -Destination $probeSource -Recurse
    }
    $probeBin = Join-Path $fixture 'agent checker bin'
    Set-FixtureText -Path (Join-Path $probeBin 'fixture-core.cmd') -Content "@echo fixture core version`r`n@exit /b 0"
    Set-FixtureText -Path (Join-Path $probeBin 'fixture-ui.cmd') -Content '@exit /b 29'
    Set-FixtureText -Path (Join-Path $probeSource 'bootstrap/manifests/ecosystem/agent-clis.txt') -Content (@(
        "fixture-core`thttps://fixture.invalid/sh`thttps://fixture.invalid/ps1`talways"
        "fixture-ui`thttps://fixture.invalid/sh`thttps://fixture.invalid/ps1`tdesktop"
    ) -join "`n")
    # The smoke apply did not install agent completions. A launcher on Path
    # must not change the completion expectations for this desktop-only probe.
    $probeCompletionManifest = Join-Path $probeSource 'bootstrap/manifests/shell/completions.txt'
    $retainedRows = foreach ($entry in @(Read-CompletionManifest -Path $probeCompletionManifest)) {
        if ($entry.Stack -ceq 'agents') {
            Set-FixtureText -Path (Join-Path $probeBin "$($entry.Name).cmd") -Content '@exit /b 97'
        } elseif ($entry.Stack) {
            "$($entry.Name)`t$($entry.Stack)"
        } else {
            $entry.Name
        }
    }
    Set-FixtureText -Path $probeCompletionManifest -Content ($retainedRows -join "`n")
    $probeConfig = Join-Path $fixture 'agent-check.json'
    $data = $fixtureConfig.data.Clone()
    $data.stacks = $data.stacks.Clone()
    $data.stacks.agents = $true
    $arguments = @('-NoProfile', '-File', (Join-Path $probeSource 'bootstrap/windows/check.ps1'),
        '-Config', $probeConfig, '-Destination', $destination, '-ProfilePath', $profilePath,
        '-RegistryPath', $pathTarget.RegistryPath, '-ProbeFixtureBin', $fixtureConfig.scriptEnv.OH_MY_DEVENV_WINDOWS_PROBE_BIN)
    foreach ($saved in $true, $false) {
        $data.desktopBaseline = $saved
        Set-FixtureText -Path $probeConfig -Content (@{ data = $data; sourceDir = $probeSource } | ConvertTo-Json -Depth 4)
        foreach ($explicit in $false, $true) {
            $effective = if ($explicit) { -not $saved } else { $saved }
            $argsForCheck = $arguments + @(if ($explicit) { "-DesktopBaseline:`$$effective" })
            $result = Invoke-NativeCommand -Executable $pwsh -Arguments $argsForCheck -AllowFailure -Environment @{ PATH = "$probeBin;$env:PATH" }
            $readiness = 'Agent launchers verified (sign-in untested). Optional secrets overlay: absent.'
            if (-not $result.Stdout.Contains("$okLabel fixture-core fixture core version") -or
                ($effective -and ($result.ExitCode -ne 29 -or $result.Stderr -notmatch 'fixture-ui\.cmd --version.*exit 29' -or
                    $result.Stdout.Contains($readiness))) -or
                (-not $effective -and ($result.ExitCode -ne 0 -or -not $result.Stdout.Contains($readiness)))) {
                throw "Unexpected agent check for saved desktop $saved, explicit override $explicit.`n$($result.Stdout)`n$($result.Stderr)"
            }
        }
    }
}

function Initialize-FixtureStub {
    $compiler = Join-Path $env:WINDIR 'Microsoft.NET/Framework64/v4.0.30319/csc.exe'
    $stubSource = Join-Path $fixture 'stub.cs'
    $shimDirectory = Join-Path $fixture 'stub-bin'
    [void][IO.Directory]::CreateDirectory($shimDirectory)
    $shim = Join-Path $fixture 'stub.exe'
    Set-FixtureText -Path $stubSource -Content @'
using System;
using System.IO;

class Stub
{
    static int Main(string[] args)
    {
        Console.OutputEncoding = System.Text.Encoding.UTF8;
        string program = Path.GetFileNameWithoutExtension(Environment.GetCommandLineArgs()[0]);
        if (Phase4Stub.TryCompletion(program, args))
            return 0;
        if (program == "winget")
        {
            string action = null;
            if (args.Length == 7 && args[0] == "import" && args[1] == "--import-file" &&
                File.Exists(args[2]) && args[3] == "--no-upgrade" && args[4] == "--accept-package-agreements" &&
                args[5] == "--accept-source-agreements" && args[6] == "--disable-interactivity")
                action = "import";
            if (args.Length == 7 && args[0] == "export" && args[1] == "--output" &&
                args[3] == "--source" && args[4] == "winget" && args[5] == "--accept-source-agreements" &&
                args[6] == "--disable-interactivity")
            {
                File.Copy(Environment.GetEnvironmentVariable("OH_MY_DEVENV_TEST_WINGET_MANIFEST"), args[2]);
                action = "export";
            }
            if (action == null)
                return 96;
            File.AppendAllText(Environment.GetEnvironmentVariable("OH_MY_DEVENV_TEST_WINGET_LOG"), action + "\n");
            Console.WriteLine("WinGet fixture: " + action);
            return 0;
        }
        if (program == "mise" || program == "go" || program == "uv" || program == "python")
            return Phase4Stub.Run(program, args);
        if (program == "oh-my-posh")
        {
            if (args.Length != 4 || args[0] != "init" || args[1] != "pwsh" ||
                args[2] != "--config" || !File.Exists(args[3]))
                return 95;
            string configPath = Convert.ToBase64String(System.Text.Encoding.UTF8.GetBytes(args[3]));
            Console.WriteLine("$env:POSH_CONFIG = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('" + configPath + "'))");
            Console.WriteLine("$env:POSH_SESSION_ID = 'fixture'");
            Console.WriteLine("function prompt { 'Oh My Posh fixture> ' }");
            return 0;
        }
        if (program != "ssh")
            return 97;
        if (args.Length == 1 && args[0] == "-V")
        {
            Console.Error.WriteLine("OpenSSH fixture");
            return 0;
        }
        if (args.Length != 3 || args[0] != "-v" || args[1] != "-G" || !args[2].EndsWith(".invalid"))
            return 98;
        string config = Path.Combine(Environment.GetEnvironmentVariable("OH_MY_DEVENV_TEST_HOME"), ".ssh", "config");
        Console.Error.WriteLine("debug1: Reading configuration data " + config.Replace("\\", "\\\\"));
        return 0;
    }
}
'@
    $null = Invoke-NativeCommand -Executable $compiler -Arguments @(
        '/nologo', "/out:$shim", $stubSource, (Join-Path $PSScriptRoot 'Phase4Stub.cs')
    )
    foreach ($tool in @('ssh', 'winget', 'oh-my-posh', 'mise', 'gh')) {
        Copy-Item -LiteralPath $shim -Destination (Join-Path $shimDirectory "$tool.exe")
    }
    # The fresh profile probe uses persistent PATH plus these fixture entries.
    $env:OH_MY_DEVENV_TEST_PHASE4 = $fixture
    $env:OH_MY_DEVENV_TEST_GO_BIN = Join-Path $fixture 'ecosystem-bin'
    $env:UV_TOOL_BIN_DIR = Join-Path $fixture 'uv-bin'
    $fixtureConfig.scriptEnv.OH_MY_DEVENV_WINDOWS_PROBE_BIN =
        "$shimDirectory;$($env:UV_TOOL_BIN_DIR);$($env:OH_MY_DEVENV_TEST_GO_BIN);$([IO.Path]::GetDirectoryName($chezmoi.Source))"
    $env:UV_TOOL_DIR = Join-Path $fixture 'uv-tools'
    $env:OH_MY_DEVENV_TEST_HOME = $destination
    $env:OH_MY_DEVENV_TEST_WINGET_LOG = Join-Path $fixture 'winget.log'
    $env:OH_MY_DEVENV_TEST_WINGET_MANIFEST = $packageManifestPath
    $env:PATH = "$shimDirectory;$(Join-Path $fixture 'runtime-bin');$($env:UV_TOOL_BIN_DIR);$env:PATH"
}

function Get-FixtureWinGetExportCount {
    $path = $env:OH_MY_DEVENV_TEST_WINGET_LOG
    if (-not [IO.File]::Exists($path)) { return 0 }
    @([IO.File]::ReadAllLines($path) -ceq 'export').Count
}

function Assert-FixtureWinGetExport {
    param([int]$Before, [int]$After, [string]$Phase)

    if ($After - $Before -ne 1) {
        throw "Expected one WinGet inventory export during $Phase."
    }
}

function Assert-FixtureWinGetImport {
    $calls = Get-Content -LiteralPath $env:OH_MY_DEVENV_TEST_WINGET_LOG
    if (@($calls -ceq 'import').Count -ne 1) {
        throw 'Expected one WinGet import across the first apply and reapply.'
    }
}

function Get-FixtureFontState {
    param([hashtable]$Manifest, [hashtable]$Target)

    $registry = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($Target.RegistryPath)
    try {
        $valueNames = if ($null -ne $registry) { $registry.GetValueNames() }
        foreach ($face in $Manifest.Faces) {
            $file = Join-Path $Target.FontDirectory "$face.ttf"
            $copy = $null
            if ([IO.File]::Exists($file)) {
                $copy = Join-Path $fixture "$face.previous.ttf"
                [IO.File]::Copy($file, $copy)
            }
            $name = "$face (TrueType)"
            $value = $kind = $null
            if ($name -in $valueNames) {
                $value = $registry.GetValue($name, $null, 'DoNotExpandEnvironmentNames')
                $kind = $registry.GetValueKind($name)
            }
            @{ File = $file; Copy = $copy; Name = $name; Value = $value; Kind = $kind }
        }
    } finally {
        if ($null -ne $registry) { $registry.Dispose() }
    }
}

function Assert-FixtureFontState {
    param([hashtable[]]$State, [hashtable]$Target)

    if ([IO.File]::Exists($Target.StatePath)) { throw 'Uninstall kept the desktop font ownership record.' }
    $registry = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($Target.RegistryPath)
    try {
        foreach ($face in $State) {
            if ([IO.File]::Exists($face.File) -ne [bool]$face.Copy -or ($face.Copy -and
                -not [Linq.Enumerable]::SequenceEqual[byte]([IO.File]::ReadAllBytes($face.File), [IO.File]::ReadAllBytes($face.Copy)))) {
                throw "Unexpected post-uninstall font bytes or presence at '$($face.File)'."
            }
            $value = if ($registry) { $registry.GetValue($face.Name, $null, 'DoNotExpandEnvironmentNames') }
            if ($value -cne $face.Value -or ($null -ne $value -and $registry.GetValueKind($face.Name) -ne $face.Kind)) {
                throw "Unexpected post-uninstall registration '$($face.Name)'."
            }
        }
    } finally {
        if ($registry) { $registry.Dispose() }
    }
}

function Assert-FixtureCompletionUninstall {
    param([string[]]$Owned, [string]$UserFile, [byte[]]$UserBytes)

    foreach ($file in $Owned) {
        if ([IO.File]::Exists($file)) { throw "Uninstall kept owned completion '$file'." }
    }
    if (-not [Linq.Enumerable]::SequenceEqual[byte]([IO.File]::ReadAllBytes($UserFile), $UserBytes)) {
        throw "Uninstall changed the unowned completion '$UserFile'."
    }
    Write-Host 'Uninstall removed the owned completions and preserved the unowned script bytes.'
}

function Test-FixtureCompletionStartup {
    param([string]$Loader, [string]$LocalData, [string]$Executable, [string]$PromptBin, [string[]]$CompletionNames)

    $probePath = Join-Path $fixture 'completion-startup.ps1'
    $resultPath = Join-Path $fixture 'interactive-completion.json'
    Set-FixtureText -Path $probePath -Content @'
param([string]$Loader, [string]$LocalData, [string]$InteractiveResult, [string]$CompletionProbe)
$ErrorActionPreference = 'Stop'
if ($env:OH_MY_DEVENV_COMPLETION_FIXTURE) { throw 'A fixture completion ran during startup.' }
function Assert-FirstFixtureCompletion {
    $line = 'oh-my-devenv-startup-fixture '
    $results = (TabExpansion2 $line $line.Length).CompletionMatches
    if ($env:OH_MY_DEVENV_COMPLETION_FIXTURE -cne 'loaded' -or 'fixture-result' -cnotin $results.CompletionText) {
        throw 'First Tab did not load the fixture and return its completion.'
    }
}
if ($InteractiveResult) {
    $redirected = [Console]::IsInputRedirected -or [Console]::IsOutputRedirected
    $registered = $env:OH_MY_DEVENV_COMPLETIONS_LOADED -ceq '1'
    if (-not $redirected) {
        Assert-FirstFixtureCompletion
        $names = ConvertFrom-Json -InputObject $env:OH_MY_DEVENV_PROBE_COMPLETIONS -NoEnumerate
        if (-not @(& $CompletionProbe -Names $names).Count) { throw 'The interactive profile did not probe any completions.' }
    }
    @{
        Redirected = $redirected
        Registered = $registered
    } | ConvertTo-Json | Set-Content -LiteralPath $InteractiveResult
    return
}
$elapsed = [Diagnostics.Stopwatch]::StartNew()
. $Loader
Register-OwnedPowerShellCompletion -LocalData $LocalData
$elapsed.Stop()
if ($env:OH_MY_DEVENV_COMPLETION_FIXTURE) { throw 'Registration ran the fixture completion.' }
Assert-FirstFixtureCompletion
[Console]::WriteLine($elapsed.ElapsedMilliseconds)
'@
    $times = @(1..3 | ForEach-Object {
        $result = Invoke-NativeCommand -Executable $Executable -Arguments @(
            '-NoLogo', '-NoProfile', '-File', $probePath, '-Loader', $Loader, '-LocalData', $LocalData
        ) -Environment @{ OH_MY_DEVENV_COMPLETION_FIXTURE = $null } -TimeoutSeconds 30
        [int]$result.Stdout.Trim()
    } | Sort-Object)
    Write-Host "Completion registration in fresh PowerShell processes: $($times -join ', ') ms, median $($times[1]) ms."
    if ($times[1] -gt 300) {
        throw 'Median completion registration exceeded 300 ms.'
    }

    # Launch an unredirected child with its own console.
    # The child writes a result file so reading the result does not redirect its streams.
    $escapedProbe = $probePath.Replace("'", "''")
    $escapedResult = $resultPath.Replace("'", "''")
    $completionProbe = (Join-Path $helpers 'completion-probe.ps1').Replace("'", "''")
    $command = '& ''{0}'' -InteractiveResult ''{1}'' -CompletionProbe ''{2}''' -f $escapedProbe, $escapedResult, $completionProbe
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
    try {
        $environment = @{
            PATH = "$PromptBin;$env:PATH"
            OH_MY_DEVENV_COMPLETION_FIXTURE = $null
            OH_MY_DEVENV_PROBE_PROMPT = $null
            OH_MY_DEVENV_PROBE_COMPLETIONS = ConvertTo-Json -InputObject $CompletionNames -Compress
        }
        $process = Start-Process -FilePath $Executable -ArgumentList @('-NoLogo', '-EncodedCommand', $encoded) `
            -Environment $environment -WindowStyle Hidden -PassThru
    } catch {
        throw "Interactive profile completion probe could not create a hosted console. $_"
    }
    try {
        if (-not $process.WaitForExit(90000)) {
            $process.Kill($true)
            throw 'Interactive completion probe did not finish within 90 seconds.'
        }
        if ($process.ExitCode -ne 0 -or -not [IO.File]::Exists($resultPath)) {
            throw "Interactive completion probe exited with code $($process.ExitCode) or did not write its result."
        }
        $result = Get-Content -LiteralPath $resultPath -Raw | ConvertFrom-Json -AsHashtable
        if ($result.Redirected) {
            if ($result.Registered) { throw 'The profile registered completions with redirected I/O.' }
            throw 'Hosted child has redirected streams. Interactive profile startup is unverified.'
        } elseif (-not $result.Registered) {
            throw 'The interactive profile did not register the managed completions.'
        } else {
            Write-Host 'An unredirected PowerShell profile used the generated completions.'
        }
    } finally {
        $process.Dispose()
    }
}

function Restore-FixtureFontState {
    param([hashtable[]]$State, [string]$RegistryPath)

    $registry = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($RegistryPath, $true)
    try {
        foreach ($face in $State) {
            if ($face.Copy -and (-not [IO.File]::Exists($face.File) -or
                -not [Linq.Enumerable]::SequenceEqual[byte]([IO.File]::ReadAllBytes($face.File), [IO.File]::ReadAllBytes($face.Copy)))) {
                [IO.File]::Copy($face.Copy, $face.File, $true)
            } elseif (-not $face.Copy -and [IO.File]::Exists($face.File)) {
                [IO.File]::Delete($face.File)
            }
            if ($null -ne $registry) {
                if ($null -eq $face.Kind) {
                    $registry.DeleteValue($face.Name, $false)
                } else {
                    $registry.SetValue($face.Name, $face.Value, $face.Kind)
                }
            }
        }
    } finally {
        if ($null -ne $registry) { $registry.Dispose() }
    }
}

function Initialize-FixturePathSnapshot {
    if ('OhMyDevenv.FixtureRegistry' -as [type]) { return }

    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace OhMyDevenv {
    public static class FixtureRegistry {
        [DllImport("advapi32.dll", CharSet = CharSet.Unicode)]
        public static extern int RegQueryValueEx(SafeRegistryHandle key, string name, IntPtr reserved,
            out uint type, [Out] byte[] data, ref uint size);

        [DllImport("advapi32.dll", CharSet = CharSet.Unicode)]
        public static extern int RegSetValueEx(SafeRegistryHandle key, string name, uint reserved,
            uint type, byte[] data, uint size);
    }
}
'@
}

function Get-FixturePathSnapshot {
    param([string]$RegistryPath)

    Initialize-FixturePathSnapshot
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($RegistryPath)
    try {
        if ($null -eq $key) { return @{ Type = $null; Bytes = [byte[]]@() } }
        $size = $kind = [uint32]0
        $status = [OhMyDevenv.FixtureRegistry]::RegQueryValueEx($key.Handle, 'Path', [IntPtr]::Zero,
            [ref]$kind, $null, [ref]$size)
        if ($status -eq 2) { return @{ Type = $null; Bytes = [byte[]]@() } }
        if ($status -ne 0) { throw "Could not read the hosted user Path size. Win32 error $status." }
        $bytes = [byte[]]::new($size)
        $status = [OhMyDevenv.FixtureRegistry]::RegQueryValueEx($key.Handle, 'Path', [IntPtr]::Zero,
            [ref]$kind, $bytes, [ref]$size)
        if ($status -ne 0 -or $size -ne $bytes.Length) { throw "Could not snapshot the hosted user Path. Win32 error $status." }
        @{ Type = $kind; Bytes = $bytes }
    } finally {
        if ($null -ne $key) { $key.Dispose() }
    }
}

function Restore-FixturePathSnapshot {
    param([string]$RegistryPath, [hashtable]$Snapshot)

    $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($RegistryPath)
    try {
        if ($null -eq $Snapshot.Type) {
            $key.DeleteValue('Path', $false)
        } else {
            $status = [OhMyDevenv.FixtureRegistry]::RegSetValueEx($key.Handle, 'Path', 0,
                $Snapshot.Type, $Snapshot.Bytes, $Snapshot.Bytes.Length)
            if ($status -ne 0) { throw "Could not restore the hosted user Path. Win32 error $status." }
        }
    } finally {
        $key.Dispose()
    }
}

function Assert-FixturePathSnapshot {
    param([string]$RegistryPath, [hashtable]$Expected)

    $actual = Get-FixturePathSnapshot -RegistryPath $RegistryPath
    if ($actual.Type -ne $Expected.Type -or
        -not [Linq.Enumerable]::SequenceEqual[byte]($actual.Bytes, $Expected.Bytes)) {
        throw "The Path value type or raw registry bytes changed in HKCU\$RegistryPath."
    }
}

function Assert-FixturePathUnchanged {
    param([hashtable]$Expected = $afterPhase4)

    Assert-FixturePathSnapshot -RegistryPath $pathTarget.RegistryPath -Expected $Expected
    if ($recordedPath.Count) {
        if (-not [Linq.Enumerable]::SequenceEqual[byte]([IO.File]::ReadAllBytes($pathTarget.StatePath), $recordBytes)) {
            throw 'The user Path ownership record changed.'
        }
    } elseif ([IO.File]::Exists($pathTarget.StatePath)) {
        throw 'The existing user Path did not require an ownership record.'
    }
}

function Invoke-FixtureOmd {
    param([Parameter(Mandatory)][ValidateSet('cmd', 'ps1')][string]$Entry, [string[]]$Command)

    $bin = Join-Path $destination '.local/bin'
    $environment = @{
        PATH = "$bin;$PSHOME;$env:PATH"
        OH_MY_DEVENV_WINDOWS_BACKUP_ROOT = $null
    }
    $arguments = @('--config', $config) + $Command
    if ($Entry -ceq 'cmd') {
        return Invoke-NativeCommand -Executable $env:ComSpec -Arguments (@('/d', '/c', 'omd') + $arguments) `
            -Environment $environment -AllowFailure
    }
    Invoke-NativeCommand -Executable $pwsh -Arguments (@('-NoProfile', '-File', (Join-Path $bin 'omd.ps1')) + $arguments) `
        -Environment $environment -AllowFailure
}

function Assert-FixtureOmdUninstall {
    param([Parameter(Mandatory)][ValidateSet('cmd', 'ps1')][string]$Entry, [string[]]$RetainedBinEntries)

    $help = Invoke-FixtureOmd -Entry $Entry -Command @('--help')
    $invalid = Invoke-FixtureOmd -Entry $Entry -Command @('uninstall', '--confirm', '--no-backup')
    $stateBefore = (Invoke-FixtureChezmoi -Arguments @('state', 'dump')).Stdout
    $preview = Invoke-FixtureOmd -Entry $Entry -Command @('uninstall')
    $launchers = @('omd.cmd', 'omd.ps1' | ForEach-Object { Join-Path $destination ".local/bin/$_" })
    if ($help.ExitCode -ne 0 -or $help.Stderr -or $help.Stdout -cnotmatch 'omd overlay init' -or
        $invalid.ExitCode -ne 2 -or $invalid.Stderr -cnotmatch 'not supported on Windows' -or
        $preview.ExitCode -ne 0 -or $preview.Stderr -or $preview.Stdout -cnotmatch 'Uninstall preview' -or
        @($launchers | Where-Object { -not [IO.File]::Exists($_) }).Count) {
        throw "omd.$Entry did not pass help, flag rejection, and preview checks.`n$($help.Stderr)`n$($invalid.Stderr)`n$($preview.Stderr)"
    }
    if ((Invoke-FixtureChezmoi -Arguments @('state', 'dump')).Stdout -cne $stateBefore) {
        throw "omd.$Entry preview changed the chezmoi state."
    }
    $result = Invoke-FixtureOmd -Entry $Entry -Command @('uninstall', '--confirm')
    $warnLabel = Get-FixtureOutputLabel -Level warn
    $expectedWarnings = @(foreach ($entryPath in $RetainedBinEntries) {
        "  $warnLabel User Path entry '$entryPath' is non-empty and was kept on user Path. Pass -RemoveNonEmptyBinPath to remove it."
    })
    $diagnostics = @($result.Stderr.TrimEnd("`r`n") -split '\r?\n' | Where-Object { $_ })
    $restoreScript = [Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent(
        (Join-Path $source 'bootstrap/windows/omd.ps1'))
    $restoreConfig = [Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent($config)
    $recoveryHint = "pwsh -NoProfile -File '$restoreScript' --config '$restoreConfig' restore"
    if ($result.ExitCode -ne 0 -or $result.Stdout -notmatch 'Uninstall finished' -or
        -not $result.Stdout.Contains($recoveryHint, [StringComparison]::Ordinal) -or
        -not [Linq.Enumerable]::SequenceEqual[string]([string[]]$expectedWarnings, [string[]]$diagnostics) -or
        @($launchers | Where-Object { [IO.File]::Exists($_) }).Count) {
        throw "omd.$Entry did not uninstall both launchers cleanly. Exit $($result.ExitCode).`n$($result.Stderr)`n$($result.Stdout)"
    }
    $state = (Invoke-FixtureChezmoi -Arguments @('state', 'dump')).Stdout | ConvertFrom-Json -AsHashtable
    if ($state.scriptState.Count -or $state.entryState.Count) {
        throw "omd.$Entry uninstall did not reset the chezmoi script and entry state."
    }
    Write-Host "omd.$Entry propagated exit codes and uninstalled both launchers."
}

function Assert-FixturePathUninstall {
    param([hashtable]$Options, [switch]$Omd)

    Assert-FixturePathUnchanged
    $before = Read-UserPath -RegistryPath $pathTarget.RegistryPath
    if ($recordedPath.Count) {
        $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($pathTarget.RegistryPath, $true)
        try { $key.SetValue('Path', "$($before.Value);$($recordedPath[0])", $before.Kind) }
        finally { $key.Dispose() }
        $before = Read-UserPath -RegistryPath $pathTarget.RegistryPath
    }
    $beforePreview = Get-FixturePathSnapshot -RegistryPath $pathTarget.RegistryPath
    $remaining = [Collections.Generic.List[string]]::new()
    $remaining.AddRange([string[]]($before.Value -split ';'))
    # The hosted apply can install tools in the real .local\bin. Stub mode sends
    # uv tools to UV_TOOL_BIN_DIR and uses a separate uninstall destination.
    $bin = Join-Path $destination '.local\bin'
    $binKey = ConvertTo-PathKey $bin
    $retained = @()
    if ([IO.Directory]::Exists($bin) -and
        (Get-ChildItem -LiteralPath $bin -Force | Where-Object Name -NotIn @('omd.ps1', 'omd.cmd') | Select-Object -First 1)) {
        $retained = @($recordedPath | Where-Object { (ConvertTo-PathKey $_) -ceq $binKey })
    }
    if ($Mode -eq 'apply' -and $retained.Count -ne 1) {
        throw 'Hosted apply must exercise retention of exactly one recorded, non-empty .local\bin entry.'
    }
    foreach ($entry in $recordedPath) {
        if (-not $remaining.Contains($entry)) { throw "The fixture Path lacked recorded entry '$entry'." }
        if ($entry -cnotin $retained) { [void]$remaining.Remove($entry) }
    }
    $expected = $remaining -join ';'
    $previewOptions = $Options.Clone()
    $previewOptions.Remove('Apply')
    $preview = (& $uninstall @previewOptions 6>&1 | Out-String)
    if ($LASTEXITCODE -ne 0) { throw "Uninstall preview failed with exit $LASTEXITCODE." }
    foreach ($entry in $recordedPath) {
        $expectedPreview = if ($entry -cin $retained) {
            "  $previewLabel skip non-empty user Path entry '$entry' (pass -RemoveNonEmptyBinPath to remove it)."
        } else {
            "  $previewLabel remove user Path entry '$entry'."
        }
        if (-not $preview.Contains($expectedPreview)) {
            throw "Uninstall preview omitted '$entry'."
        }
    }
    Assert-FixturePathUnchanged -Expected $beforePreview
    if ($Omd) {
        Assert-FixtureOmdUninstall -Entry cmd -RetainedBinEntries $retained
    } else {
        & $uninstall @Options
        if ($LASTEXITCODE -ne 0) { throw "Uninstall failed with exit $LASTEXITCODE." }
    }
    $after = Read-UserPath -RegistryPath $pathTarget.RegistryPath
    $afterRecord = @(Read-UserPathRecord -StatePath $pathTarget.StatePath)
    if ($after.Value -cne $expected -or $after.Kind -ne $before.Kind) {
        throw 'Uninstall changed the wrong user Path entries.'
    }
    if (-not [Linq.Enumerable]::SequenceEqual[string]([string[]]$retained, [string[]]$afterRecord) -or
        [IO.File]::Exists($pathTarget.StatePath) -ne ($retained.Count -gt 0)) {
        throw 'The post-uninstall user Path ownership record does not match the retained entries.'
    }
    Write-Host 'Uninstall updated the recorded user Path entries and preserved the pre-existing entries.'
}

function Write-FixturePhase4Diagnostic {
    $pathError = $fixtureInstallLog -match '(?i)path.{0,60}(too long|length limit)|filename.{0,60}too long|(?:os error|Win32 error) 206\b'
    if ($fixtureInstallLog) {
        Write-Host "Phase 4 installer log contains a path-length error: $pathError"
    } else {
        Write-Host 'Phase 4 installer path-length errors: unavailable without an apply log.'
    }

    Update-HookPath -Managed
    $inventory = @{}
    $directories = @{}
    if (Get-PathApplication -Name mise.exe -Optional) {
        try {
            $inventory = (Invoke-GlobalMise -Arguments @('ls', '--current', '--json')).Stdout | ConvertFrom-Json -AsHashtable
        } catch { Write-Warning "Could not read the installed mise inventory. $_" }
        try {
            $doctor = Invoke-GlobalMise -Arguments @('doctor', '--json') -AllowFailure
            $directories['mise data'] = ($doctor.Stdout | ConvertFrom-Json -AsHashtable).dirs.data
        } catch { Write-Warning "Could not resolve the mise data directory. $_" }
        try {
            $uv = Get-MiseToolExecutable -Name uv
            $directories['uv tools'] = (Invoke-NativeCommand -Executable $uv -Arguments @('tool', 'dir')).Stdout.Trim()
        } catch { Write-Warning "Could not resolve the uv tools directory. $_" }
    }
    foreach ($tool in $miseVersions.Keys | Sort-Object) {
        $records = @($inventory[$tool] | Where-Object { $_ -and $_['installed'] })
        $versions = if ($records.Count) { ($records | ForEach-Object { $_['version'] }) -join ', ' } else { 'unconfirmed' }
        Write-Host "Phase 4 mise tool ${tool}: requested $($miseVersions[$tool]), installed $versions"
    }
    foreach ($name in 'mise data', 'uv tools') {
        $directory = $directories[$name]
        if (-not $directory -or -not [IO.Directory]::Exists($directory)) {
            Write-Host "Phase 4 longest $name path: unavailable"
            continue
        }
        try {
            $length = 0
            foreach ($entry in Get-ChildItem -LiteralPath $directory -Recurse -Force) {
                $length = [Math]::Max($length, $entry.FullName.Length)
            }
            Write-Host "Phase 4 longest $name path: $length characters under '$directory'"
        } catch { Write-Warning "Could not measure the $name paths. $_" }
    }
}

$source = [IO.Path]::GetFullPath((Join-Path $helpers '../..'))
$pwsh = Join-Path $PSHOME 'pwsh.exe'
$uninstall = Join-Path $helpers 'uninstall.ps1'
$chezmoi = Get-PathApplication -Name chezmoi
$git = Get-PathApplication -Name git
$fixture = [IO.Directory]::CreateTempSubdirectory('oh-my-devenv-windows-').FullName
$backupRoot = Join-Path $fixture 'backups'
$uninstallBackupRoot = Join-Path $fixture 'uninstall-backups'
$config = Join-Path $fixture 'chezmoi configuration.json'
$packageManifestPath = Join-Path $source 'bootstrap/manifests/system/winget-packages.json'
$fontManifestPath = Join-Path $source 'bootstrap/manifests/desktop/maple-mono-nf-cn.env'
$agentManifest = Join-Path $source 'bootstrap/manifests/ecosystem/agent-clis.txt'
$agentProbe = Join-Path $PSScriptRoot 'agent-acceptance.ps1'
. $agentProbe
. (Join-Path $helpers 'install-agent-clis.ps1')
$allStacks = @{}
foreach ($stack in Get-KnownStack) { $allStacks[$stack] = $true }
$fixtureStacks = $allStacks.Clone()
if ($fixtureStacks.ContainsKey('agents')) { $fixtureStacks.agents = ($Mode -eq 'apply' -and $Agents) }
$fixtureConfig = @{
    sourceDir = $source
    data = @{ name = 'Windows CI'; email = 'smoke@example.invalid'; desktopBaseline = $false; stacks = $fixtureStacks }
    persistentState = Join-Path $fixture 'state.boltdb'
    scriptEnv = @{ OH_MY_DEVENV_WINDOWS_BACKUP_ROOT = $backupRoot }
}
$originalGitGlobal = $env:GIT_CONFIG_GLOBAL
$originalPath = $env:PATH
$fontState = $null
$runnerFileState = @()
$completionFilesTouched = $false
$pathSnapshot = $null
$pathTarget = $null
$fixtureInstallLog = ''
$miseVersions = @{}
$originalToolEnvironment = @{}
foreach ($name in @('GOPATH', 'GOBIN', 'UV_TOOL_BIN_DIR', 'UV_TOOL_DIR', 'OH_MY_DEVENV_TEST_GO_BIN')) {
    $originalToolEnvironment[$name] = [Environment]::GetEnvironmentVariable($name)
}
try {
    $env:GOPATH = $null
    $env:GOBIN = $null
    Update-HookPath
    if ($Mode -eq 'smoke') {
        $fixtureSource = [IO.Directory]::CreateDirectory((Join-Path $fixture 'source')).FullName
        $sourceEntries = @(Get-ChildItem -LiteralPath $source -Force | Where-Object Name -CNE '.git')
        Copy-Item -LiteralPath $sourceEntries.FullName -Destination $fixtureSource -Recurse -Force
        $source = $fixtureSource
        $helpers = Join-Path $source 'bootstrap/windows'
        $uninstall = Join-Path $helpers 'uninstall.ps1'
        $fixtureConfig.sourceDir = $source
        $packageManifestPath = Join-Path $source 'bootstrap/manifests/system/winget-packages.json'

        $uvManifest = Join-Path $source 'bootstrap/manifests/ecosystem/uv-tools.txt'
        [IO.File]::AppendAllText($uvManifest, "`nfixture-optional==1.2.3`tpython-tools`n")

        # Use existing generator adapters for the fixture rows and keep other entries.
        $goCompletionName = 'dlv'
        $pythonCompletionName = 'ruff'
        $fixtureCompletionNames = @('uv', $goCompletionName, $pythonCompletionName)
        $completionManifest = Join-Path $source 'bootstrap/manifests/shell/completions.txt'
        $completionLines = @(
            'uv'
            "$goCompletionName`tgo"
            "$pythonCompletionName`tpython-tools"
            foreach ($entry in Read-CompletionManifest -Path $completionManifest) {
                if ($entry.Name -in $fixtureCompletionNames) { continue }
                if ($entry.Stack) { "$($entry.Name)`t$($entry.Stack)" } else { $entry.Name }
            }
        )
        [IO.File]::WriteAllLines($completionManifest, [string[]]$completionLines)
    }
    if ($Mode -ne 'apply') {
        $destination = Join-Path $fixture "home with spaces [test] and 'quote’"
        $profilePath = Join-Path $fixture 'redirected Documents/PowerShell/profile.ps1'
        $fixtureConfig.scriptEnv.OH_MY_DEVENV_WINDOWS_PROFILE_PATH = $profilePath
        $fixtureConfig.data.stacks['python-tools'] = $false
        Initialize-FixtureStub
        if ($Mode -eq 'smoke') {
            # Keep synthetic completion fallbacks behind uv-bin and ecosystem-bin
            # so profile-probe resolves real manifest installs first.
            $completionFallbackBin = [IO.Directory]::CreateDirectory((Join-Path $fixture 'completion-fallback-bin')).FullName
            foreach ($name in $goCompletionName, $pythonCompletionName) {
                [IO.File]::Copy((Join-Path $fixture 'stub.exe'), (Join-Path $completionFallbackBin "$name.exe"))
            }
            $env:PATH = "$env:PATH;$completionFallbackBin"
        }
        $pathTarget = @{
            RegistryPath = "Software/oh-my-devenv-fixture-$([Guid]::NewGuid())".Replace('/', '\')
            StatePath = Join-Path $fixture 'user-path.json'
        }
        $fixtureConfig.scriptEnv.OH_MY_DEVENV_WINDOWS_PATH_REGISTRY = $pathTarget.RegistryPath
        $fixtureConfig.scriptEnv.OH_MY_DEVENV_WINDOWS_PATH_STATE = $pathTarget.StatePath
    } else {
        $pathTarget = Get-HookUserPathTarget -Destination $HOME -HomeDirectory $HOME
        if ([IO.File]::Exists($pathTarget.StatePath)) {
            throw 'The hosted runner already has a managed user Path ownership record.'
        }
        $pathSnapshot = Get-FixturePathSnapshot -RegistryPath $pathTarget.RegistryPath
        Write-Host "Hosted image mise before apply: $((Get-PathApplication -Name mise.exe -Optional | Select-Object -ExpandProperty Source))"
        $winget = Get-WinGetApplication
        Write-Host "Hosted image: $env:ImageOS $env:ImageVersion"
        Write-Host "Hosted image WinGet path: $($winget.Source)"
        Write-Host (Invoke-NativeCommand -Executable $winget.Source -Arguments @('--version')).Stdout.Trim()
        $terminal = Test-WindowsTerminal
        Write-Host "Hosted image Windows Terminal discoverable: $terminal"
        $destination = $HOME
        $profilePath = $PROFILE.CurrentUserAllHosts
        $openSsh = Join-Path $env:WINDIR 'System32/OpenSSH'
        $env:PATH = "$openSsh;$env:PATH"
        $fixtureConfig.data.desktopBaseline = $true
        $fontManifest = Read-DesktopFontManifest -Path $fontManifestPath
        $fontTarget = Get-DesktopFontTarget -LocalData (Get-DesktopLocalData -Destination $destination)
        if ([IO.File]::Exists($fontTarget.StatePath)) {
            throw 'The hosted runner already has a desktop font ownership record.'
        }
        $fontState = Get-FixtureFontState -Manifest $fontManifest -Target $fontTarget

        # The hosted Windows Server stalls when activating the installed MSIX.
        # Keep the real registration and run its binary from a fixture directory.
        Install-WinGetPackage -ManifestPath $packageManifestPath
        $windowsPowerShell = Join-Path $env:WINDIR 'System32/WindowsPowerShell/v1.0/powershell.exe'
        $package = Invoke-NativeCommand -Executable $windowsPowerShell -Arguments @(
            '-NoProfile', '-NonInteractive', '-Command', "(Get-AppxPackage -Name 'ohmyposh.cli').InstallLocation"
        ) -TimeoutSeconds 90
        $installLocation = $package.Stdout.Trim()
        if (-not $installLocation) {
            throw 'WinGet did not register Oh My Posh for the hosted user.'
        }
        $poshBin = [IO.Directory]::CreateDirectory((Join-Path $fixture 'posh-bin')).FullName
        Copy-Item -LiteralPath (Join-Path $installLocation 'oh-my-posh.exe') -Destination $poshBin
        $fixtureConfig.scriptEnv.OH_MY_DEVENV_WINDOWS_PROBE_BIN = "$poshBin;$([IO.Path]::GetDirectoryName($chezmoi.Source))"
        Write-Host 'Hosted Oh My Posh probe uses the executable copied from the registered MSIX.'
    }
    $ssh = Get-PathApplication -Name ssh
    if ($Mode -eq 'apply' -and $ssh.Source -ne (Join-Path $openSsh 'ssh.exe')) {
        throw "Expected Windows OpenSSH at '$openSsh'. Resolved '$($ssh.Source)'."
    }
    # Both native architectures exercise an explicit system directory.
    $tempSystem = [IO.Directory]::CreateDirectory((Join-Path $fixture 'native-system')).FullName
    $runtimePath = Join-Path ([Environment]::SystemDirectory) 'vcruntime140.dll'
    Copy-Item -LiteralPath $runtimePath -Destination $tempSystem
    Confirm-WindowsPrerequisite -SystemDirectory $tempSystem
    Write-Host 'Loaded the native Visual C++ runtime from the fixture directory.'
    $fixtureConfig.destDir = $destination
    $chezmoiArgs = @(
        "--source=$source", "--config=$config", "--destination=$destination"
    )
    $renderedConfig = Join-Path $fixture 'rendered-config.toml'
    $renderConfig = Invoke-FixtureChezmoi -Arguments @(
        '--override-data', ($fixtureConfig.data | ConvertTo-Json -Compress), 'execute-template',
        '--init', '--file', (Join-Path $source '.chezmoi.toml.tmpl')
    )
    Set-FixtureText -Path $renderedConfig -Content $renderConfig.Stdout
    $effectiveConfig = Invoke-NativeCommand -Executable $chezmoi.Source -Arguments @(
        "--source=$source", "--config=$renderedConfig", 'dump-config', '--format=json'
    )
    $fixtureConfig.interpreters = (ConvertFrom-Json -InputObject $effectiveConfig.Stdout -AsHashtable).interpreters
    Assert-FixturePrerequisiteFailure -Prerequisite ssh
    Assert-FixturePrerequisiteFailure -Prerequisite redistributable
    $gitConfig = Join-Path $destination '.gitconfig'
    if ($Mode -ne 'apply') {
        $env:GIT_CONFIG_GLOBAL = $gitConfig
    }
    $overlayManifest = Join-Path $source 'bootstrap/manifests/local-overlays.tsv'
    $overlays = @(Read-LocalOverlay -Manifest $overlayManifest)
    $overlayPaths = @{}
    foreach ($overlay in $overlays) {
        $overlayPaths[$overlay.Id] = Join-Path $destination (Expand-LocalOverlayLocation -Location $overlay.Location)
    }
    $gitOverlay = $overlayPaths.gitconfig
    $miseConfig = Join-Path $destination '.config/mise/config.toml'
    $miseTools = '{{ (includeTemplate "dot_config/mise/config.toml.tmpl" . | fromToml).tools | toJson }}'
    $miseVersions = (Invoke-FixtureChezmoi -Arguments @(
        '--override-data', ($fixtureConfig.data | ConvertTo-Json -Compress), 'execute-template', $miseTools
    )).Stdout | ConvertFrom-Json -AsHashtable
    if ($Mode -ne 'apply') {
        Initialize-FixtureMiseInventory -Versions $miseVersions
    }
    $profileBody = Join-Path $destination '.config/oh-my-devenv/powershell/profile.ps1'
    $profileCompletionLoader = Join-Path $destination '.config/oh-my-devenv/powershell/completions.ps1'
    $profileOverlay = $overlayPaths.powershell_profile
    $poshThemeName = Get-ManagedPoshThemeName
    $poshTheme = Join-Path (Split-Path -Parent $profileBody) $poshThemeName
    $sshConfig = Join-Path $destination '.ssh/config'
    $sshOverlayRow = $overlays | Where-Object { $_.Id -ceq 'ssh_config' }
    if (-not $sshOverlayRow) { throw "Missing ssh_config row in '$overlayManifest'. Update the CI SSH overlay fixture." }
    $sshRelativePath = (Expand-LocalOverlayLocation -Location $sshOverlayRow.Location).Replace('*', 'oh-my-devenv-fixture')
    if ($sshRelativePath -match '[?*\[\]]' -or
        -not (Test-LocalOverlay -RelativePath $sshRelativePath -Overlays @($sshOverlayRow))) {
        throw "SSH fixture '$sshRelativePath' does not match row '$($sshOverlayRow.Id)' at '$($sshOverlayRow.Location)' in '$overlayManifest'. Update the CI SSH fixture name."
    }
    $sshOverlay = Join-Path $destination $sshRelativePath
    $terminalFragment = Join-Path $destination 'AppData/Local/Microsoft/Windows Terminal/Fragments/oh-my-devenv/desktop.json'
    $oldMise = "# pre-existing mise fixture`n"
    $oldProfile = "# pre-existing profile fixture`n"
    $overlayGoBin = [IO.Directory]::CreateDirectory((Join-Path $fixture 'overlay-go-bin')).FullName
    $overlayFirst = Join-Path $fixture 'overlay-first'
    $overlaySecond = Join-Path $fixture 'overlay-second'
    $overlayPath = ($overlayFirst, $overlaySecond, $overlayFirst) -join ';'
    $overlayContent = @'
$env:OH_MY_DEVENV_PROFILE_FIXTURE = 'loaded'
$env:GOBIN = '{0}'
$env:PATH = '{1};' + $env:PATH
function prompt {{ 'overlay prompt> ' }}
'@ -f $overlayGoBin.Replace("'", "''"), $overlayPath.Replace("'", "''")
    Set-FixtureText -Path $config -Content ($fixtureConfig | ConvertTo-Json -Depth 4)
    $completionLocalData = Get-CompletionLocalData -Destination $destination
    $completionDirectory = Get-PowerShellCompletionDirectory -LocalData $completionLocalData
    $completionManifest = Join-Path $source 'bootstrap/manifests/shell/completions.txt'
    $completionOptions = @{ ManifestPath = $completionManifest; LocalData = $completionLocalData }
    $unownedCompletion = Join-Path $completionDirectory 'oh-my-devenv-user-fixture.ps1'
    $completionProbe = Join-Path $completionDirectory 'oh-my-devenv-startup-fixture.ps1'
    if ($Mode -eq 'apply') {
        if (@(Get-OwnedPowerShellCompletion -Directory $completionDirectory).Count -or
            [IO.File]::Exists($unownedCompletion) -or [IO.File]::Exists($completionProbe)) {
            throw 'The hosted runner already has a completion fixture or ownership marker.'
        }
        $runnerFileState = @(foreach ($file in @(
            Get-ManagedFile -Executable $chezmoi.Source -Config $config -Source $source -Destination $destination
            $profilePath; $profileOverlay; $gitOverlay; $sshOverlay
        ) | Sort-Object -Unique) {
            $bytes = $acl = $null
            if ([IO.File]::Exists($file)) {
                $bytes = [IO.File]::ReadAllBytes($file)
                $acl = Get-Acl -LiteralPath $file
            }
            @{ Path = $file; Bytes = $bytes; Acl = $acl }
        })
    }
    $completionFilesTouched = $true
    Set-FixtureText -Path $unownedCompletion -Content 'throw "Loaded a user-owned completion"'
    $unownedCompletionBytes = [IO.File]::ReadAllBytes($unownedCompletion)
    Set-FixtureText -Path $miseConfig -Content $oldMise
    Set-FixtureText -Path $profilePath -Content $oldProfile
    Set-FixtureText -Path $profileOverlay -Content $overlayContent
    Set-FixtureText -Path $gitOverlay -Content "[ohmydevenv]`n    fixture = loaded`n"
    Set-FixtureText -Path $sshOverlay -Content "# local SSH fixture`n"

    Write-Host "PowerShell $($PSVersionTable.PSVersion) at $PSHOME"
    Write-Host "Effective execution policy: $(Get-ExecutionPolicy)"
    Get-ExecutionPolicy -List | Format-Table
    Write-Host (Invoke-FixtureChezmoi -Arguments @('--version')).Stdout
    $pathProbe = 'homeDir={{ .chezmoi.homeDir }}; destDir={{ .chezmoi.destDir }}'
    Write-Host (Invoke-FixtureChezmoi -Arguments @('execute-template', $pathProbe)).Stdout
    Write-Host "Git overlay: $gitOverlay"
    Write-Host "CurrentUserAllHosts profile: $profilePath"

    # Lint and Pester use the fixture environment but not its applied state, so
    # CI runs them in a separate job.
    if ($Mode -eq 'unit') {
        $renderedRoot = Join-Path $fixture 'rendered'
        $renderData = @{ desktopBaseline = $true; stacks = $allStacks } | ConvertTo-Json -Compress
        foreach ($hook in Get-ChildItem -LiteralPath (Join-Path $source '.chezmoiscripts') -Filter '*.ps1.tmpl') {
            $rendered = Invoke-FixtureChezmoi -Arguments @(
                '--override-data', $renderData, 'execute-template', '--file', $hook.FullName
            )
            Set-FixtureText -Path (Join-Path $renderedRoot $hook.BaseName) -Content $rendered.Stdout
        }
        $settings = Join-Path $helpers 'PSScriptAnalyzer.psd1'
        $allowWriteHostSettings = Import-PowerShellDataFile -LiteralPath $settings
        $allowWriteHostSettings.ExcludeRules = @($allowWriteHostSettings.ExcludeRules) + @('PSAvoidUsingWriteHost')
        $commonHelperPath = [IO.Path]::GetFullPath((Join-Path $helpers 'common.ps1'))
        $testsDirectoryPrefix = [IO.Path]::GetFullPath($PSScriptRoot) + [IO.Path]::DirectorySeparatorChar
        $findings = @(
            foreach ($helperFile in Get-ChildItem -LiteralPath $helpers -Recurse -File |
                Where-Object { $_.Extension -in '.ps1', '.psm1', '.psd1' }) {
                $fullPath = [IO.Path]::GetFullPath($helperFile.FullName)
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
            $findings | Format-List
            throw 'PSScriptAnalyzer found problems.'
        }
        Push-Location $fixture
        try { $pester = Invoke-Pester -Path $PSScriptRoot -Output Detailed -CI -PassThru }
        finally { Pop-Location }
        # Pester reports success when the test files register no tests.
        if (-not $pester -or $pester.PassedCount -eq 0) { throw 'Pester ran no passing test.' }
        return
    }

    if ($Mode -eq 'smoke') {
        Assert-FixtureGitFloorFailure

        # An alternate desktop destination must fail before writing the fragment or reaching the installer.
        $fixtureConfig.data.desktopBaseline = $true
        Set-FixtureText -Path $config -Content ($fixtureConfig | ConvertTo-Json -Depth 4)
        try {
            $failed = Invoke-FixtureChezmoi -Arguments @('apply', '--force') -AllowFailure
            if ($failed.ExitCode -eq 0 -or ($failed.Stderr + $failed.Stdout) -notmatch 'LocalAppData resolves to' -or
                [IO.File]::Exists($terminalFragment) -or [IO.File]::Exists($env:OH_MY_DEVENV_TEST_WINGET_LOG)) {
                throw "The alternate desktop destination did not stop before writes.`n$($failed.Stderr)`n$($failed.Stdout)"
            }
            Write-Host $failed.Stderr
        } finally {
            $fixtureConfig.data.desktopBaseline = $false
            Set-FixtureText -Path $config -Content ($fixtureConfig | ConvertTo-Json -Depth 4)
        }

        # The mise file sorts before Git and proves a partial backup cannot authorize deletions.
        $oldGit = "# pre-existing Git fixture`n"
        Set-FixtureText -Path $gitConfig -Content $oldGit
        $oldGitBytes = [IO.File]::ReadAllBytes($gitConfig)
        $oldMiseBytes = [IO.File]::ReadAllBytes($miseConfig)
        $oldProfileBytes = [IO.File]::ReadAllBytes($profilePath)
        $originalAcl = Get-Acl -LiteralPath $gitConfig
        $blockedAcl = Get-Acl -LiteralPath $gitConfig
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        try {
            $rule = [Security.AccessControl.FileSystemAccessRule]::new($identity.User, 'ReadData', 'Deny')
        } finally {
            $identity.Dispose()
        }
        $blockedAcl.AddAccessRule($rule)
        $uninstallOptions = @{
            Apply = $true; Config = $config; Destination = $destination
            ProfilePath = $profilePath; BackupRoot = $uninstallBackupRoot
            RegistryPath = $pathTarget.RegistryPath; StatePath = $pathTarget.StatePath
        }
        Set-Acl -LiteralPath $gitConfig -AclObject $blockedAcl
        try {
            if ($null -eq (Get-FileAttribute -Path $gitConfig)) {
                throw 'The denied-read fixture must still have readable metadata.'
            }
            try {
                $null = [IO.File]::ReadAllBytes($gitConfig)
                throw 'The fixture ACL did not deny content reads.'
            } catch [UnauthorizedAccessException] {
                Write-Host 'The fixture denies content reads and permits metadata reads.'
            }
            $failed = Invoke-FixtureChezmoi -Arguments @('apply', '--force') -AllowFailure
            if ($failed.ExitCode -eq 0 -or ($failed.Stderr + $failed.Stdout) -notmatch 'Could not back up') {
                throw "Expected a first-run copy error.`n$($failed.Stderr)`n$($failed.Stdout)"
            }
            Write-Host "First-run copy failure stopped apply with exit $($failed.ExitCode)."
            Write-Host $failed.Stderr
            $diagnostic = [IO.StringWriter]::new()
            $originalError = [Console]::Error
            try {
                [Console]::SetError($diagnostic)
                & $uninstall @uninstallOptions
                $exitCode = $LASTEXITCODE
                $output = $diagnostic.ToString()
            } finally {
                [Console]::SetError($originalError)
                $diagnostic.Dispose()
            }
            if ($exitCode -eq 0 -or $output -notlike '*Pre-uninstall backup failed*Could not back up*') {
                throw "Expected a pre-delete copy failure. Exit $exitCode.`n$output"
            }
            Write-Host $output
        } finally {
            Set-Acl -LiteralPath $gitConfig -AclObject $originalAcl
        }
        if (-not [Linq.Enumerable]::SequenceEqual[byte]([IO.File]::ReadAllBytes($miseConfig), $oldMiseBytes) -or
            -not [Linq.Enumerable]::SequenceEqual[byte]([IO.File]::ReadAllBytes($gitConfig), $oldGitBytes) -or
            -not [Linq.Enumerable]::SequenceEqual[byte]([IO.File]::ReadAllBytes($profilePath), $oldProfileBytes) -or
            [IO.File]::Exists($profileBody)) {
            throw 'The failed backups allowed changes to the destination.'
        }
        [IO.Directory]::Move($uninstallBackupRoot, (Join-Path $fixture 'failed-uninstall-backup'))
        & $uninstall @uninstallOptions
        if ($LASTEXITCODE -ne 0) { throw "Uninstall failed with exit $LASTEXITCODE." }
        $run = Get-ChildItem -LiteralPath $uninstallBackupRoot -Directory
        $miseCopy = Get-BackupPath -Path $miseConfig -RunDirectory $run.FullName
        $gitCopy = Get-BackupPath -Path $gitConfig -RunDirectory $run.FullName
        if (-not [Linq.Enumerable]::SequenceEqual[byte]([IO.File]::ReadAllBytes($miseCopy), $oldMiseBytes) -or
            -not [Linq.Enumerable]::SequenceEqual[byte]([IO.File]::ReadAllBytes($gitCopy), $oldGitBytes) -or
            [IO.File]::Exists($miseConfig) -or [IO.File]::Exists($gitConfig)) {
            throw 'Uninstall did not verify a backup and remove the pre-existing configuration.'
        }
        # Re-seed old mise content for the successful first-run backup assertion.
        Set-FixtureText -Path $miseConfig -Content $oldMise
        [IO.Directory]::Move($backupRoot, (Join-Path $fixture 'failed-backup'))
    }

    $managedPath = @(Get-ManagedProfilePathEntry -Go)
    $seedPath = Read-UserPath -RegistryPath $pathTarget.RegistryPath
    # Keep one managed directory as a user-owned entry to check ownership on uninstall.
    $preexistingPath = if ($Mode -eq 'apply') { $managedPath[0] } else { $managedPath[1] }
    $originalValue = $seedPath.Value
    if ($Mode -eq 'apply') {
        # The runner snapshot covers this temporary removal. Hook 15 must own
        # the bin entry after apply, even on an image with a pre-seeded Path.
        $binKey = ConvertTo-PathKey $managedPath[1]
        if ($null -ne $seedPath.Value) {
            $seedPath.Value = ($seedPath.Value -split ';' | Where-Object {
                (Get-UserPathEntryKey -Entry $_ -PathValue $seedPath) -cne $binKey
            }) -join ';'
        }
        $env:UV_TOOL_BIN_DIR = $managedPath[1]
        $env:UV_TOOL_DIR = Join-Path $fixture 'uv-tools'
    }
    if (@(Get-MissingUserPathEntry -PathValue $seedPath -Entries @($preexistingPath)).Count) {
        $seedPath.Value = if ($seedPath.Value) { "$($seedPath.Value);$preexistingPath" } else { $preexistingPath }
    }
    if ($seedPath.Value -cne $originalValue) {
        $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($pathTarget.RegistryPath)
        try {
            $key.SetValue('Path', $seedPath.Value, ($seedPath.Kind ?? [Microsoft.Win32.RegistryValueKind]::ExpandString))
        } finally { $key.Dispose() }
    }
    $managedMissingBeforeApply = @(Get-MissingUserPathEntry -PathValue (Read-UserPath -RegistryPath $pathTarget.RegistryPath) -Entries $managedPath)
    if ($Mode -eq 'apply' -and $managedPath[1] -cnotin $managedMissingBeforeApply) {
        throw 'The hosted fixture did not clear the user .local\bin Path entry before apply.'
    }
    if ($fixtureConfig.data.stacks.agents) {
        $agentProfiles = @(Get-FixtureAgentProfileState -ExpectedManagedText ($oldProfile + (Get-ManagedProfileLine -Destination $destination) + "`n"))
    }
    Invoke-FixtureApply
    if ($Mode -eq 'apply') {
        Update-HookPath -Managed
        $miseExecutable = (Get-PathApplication -Name mise.exe).Source
        $goDefaults = @{
            Executable = $miseExecutable
            Environment = @{
                GOBIN = $null; GOPATH = $null; GOENV = 'off'; GOROOT = $null
                GOTOOLCHAIN = 'local'; MISE_GO_SET_GOBIN = $null
            }
            WorkingDirectory = "$env:SystemDrive\"
        }
        $goBinSetting = (Invoke-NativeCommand @goDefaults -Arguments @('exec', '--', 'go', 'env', 'GOBIN')).Stdout.Trim()
        $goWorkspace = (Invoke-NativeCommand @goDefaults -Arguments @('exec', '--', 'go', 'env', 'GOPATH')).Stdout.Trim()
        $miseGoDirectory = (Invoke-NativeCommand @goDefaults -Arguments @('where', 'go')).Stdout.Trim()
        $goExecutable = Get-MiseToolExecutable -Name go
        $originalGoEnv = $env:GOENV
        try {
            $env:GOENV = 'off'
            $resolvedGoBin = Get-GoToolBin -GoExecutable $goExecutable
        } finally {
            $env:GOENV = $originalGoEnv
        }
        $userGoBin = $managedPath[-1]
        Assert-FixtureGoDefault -ReportedGoBin $goBinSetting -ReportedGoPath $goWorkspace -MiseInstallDirectory $miseGoDirectory `
            -ResolvedGoBin $resolvedGoBin -UserGoBin $userGoBin
        $userPath = Read-UserPath -RegistryPath $pathTarget.RegistryPath
        if (@(Get-MissingUserPathEntry -PathValue $userPath -Entries @($userGoBin)).Count) {
            throw "Go's default directory '$userGoBin' is missing from the persisted user Path."
        }
        Write-Host 'mise Go reported its default GOBIN and GOPATH.'
        Assert-FixtureGoEnvironment -GoExecutable $goExecutable -Directory $fixture `
            -ProfileSource (Split-Path -Parent $profileBody)
        Write-Host 'mise Go honored saved GOBIN and quoted GOPATH. Bootstrap rejected a semicolon in the Go bin directory.'
    } else {
        $fixtureGoBin = Get-GoToolBin -GoExecutable (Get-MiseToolExecutable -Name go)
        Update-HookPath -Managed -GoBin $fixtureGoBin
    }
    $installedAgents = @()
    if ($fixtureConfig.data.stacks.agents) {
        Assert-FixtureAgentProfileState -State $agentProfiles
        $userPath = Read-UserPath -RegistryPath $pathTarget.RegistryPath
        Write-Host "Agent acceptance user Path after install: $($userPath.Value)"
        Update-AgentPath -Go
        $installPhase = Get-FixtureApplyPhase -Log $fixtureInstallLog -Heading 'Installing agent CLIs...'
        $skipLabel = Get-FixtureOutputLabel -Level skip
        $desktop = $fixtureConfig.data.desktopBaseline
        $agentRows = @(Read-AgentManifest -Path $agentManifest)
        $probeEnvironment = @{ PATH = Get-ProfileProbePath -Go; OH_MY_DEVENV_PROFILE_LOADED = $null }
        foreach ($variable in Get-ChildItem Env: | Where-Object Name -Match 'TOKEN|API_KEY|CREDENTIAL|PASSWORD|^(CODEX_HOME|CLAUDE_CONFIG_DIR)$') {
            $probeEnvironment[$variable.Name] = $null
        }
        $probe = Invoke-NativeCommand -Executable $pwsh -Arguments @('-NoLogo', '-NonInteractive', '-File', $agentProbe,
            '-ManifestPath', $agentManifest, "-IncludeDesktop:`$$desktop") -Environment $probeEnvironment -TimeoutSeconds 150
        Write-Host $probe.Stdout
        Write-Host $probe.Stderr
        foreach ($agent in $agentRows) {
            $name = $agent.Name
            $decision = Get-AgentRowDecision -Row $agent -IncludeDesktop:$desktop
            $findings = @($fixtureCheckReport.checks | Where-Object {
                $_.id -ceq 'agents.cli' -and $_.detail.StartsWith("Agent CLI ${name}:", [StringComparison]::Ordinal)
            })
            if ($findings.Count -ne 1) { throw "Expected one checker record for '$name'." }
            $status = $findings[0].status
            $probed = $probe.Stdout -cmatch ('(?m)^' + [regex]::Escape("Agent CLI ${name}: ") + '\S')
            if ($decision -cne 'eligible') {
                $activity = $installPhase -csplit '\r?\n' | Where-Object { $_.Contains("Agent CLI ${name}:") }
                if ($decision -ceq 'desktop-off') {
                    if ($desktop -or $agent.Scope -cne 'desktop' -or $activity) { throw "Unexpected desktop exclusion or activity for '$name'." }
                } else {
                    $notice = "  $skipLabel Agent CLI ${name}: skipped (unsupported architecture: Windows ARM64)."
                    if ($env:RUNNER_ARCH -cne 'ARM64' -or $decision -cne 'Windows ARM64' -or
                        @($activity).Count -ne 1 -or $activity -cne $notice -or $status -cne 'skip') {
                        throw "Unexpected or unconfirmed architecture exclusion for '$name' on $env:RUNNER_ARCH."
                    }
                }
                if ($status -cne 'skip' -or $probed) { throw "An excluded '$name' was not skipped." }
                continue
            }
            if ($status -cne 'ok' -or -not $probed) { throw "Missing checker or fresh-profile evidence for '$name'." }
            $launcher = Find-AgentCli -Name $name
            if (-not $launcher) { throw "Hook 51 did not leave an agent launcher for '$name'." }
            $installedAgents += $launcher
            if ($installPhase.Contains("Agent CLI ${name}: skipped installer; launcher ")) {
                Write-Host "Agent CLI ${name}: hook 51 skipped the installer. Run cold acceptance in a disposable user profile."
                Invoke-FixtureAgentColdInstall -Name $name -Source $source -Pwsh $pwsh -IncludeDesktop:$desktop
            } elseif (-not $installPhase.Contains("Agent CLI ${name}: installed; launcher ")) {
                throw "Hook 51 did not record an install or skip for '$name'."
            }
        }
    }
    $ownedCompletions = @(Invoke-PowerShellCompletion @completionOptions -Action list)
    if (-not $ownedCompletions.Count -or $fixtureInstallLog -notmatch 'Installed PowerShell completion:') {
        throw 'The first apply did not install PowerShell completions through hook 55.'
    }
    $afterPhase4 = Get-FixturePathSnapshot -RegistryPath $pathTarget.RegistryPath
    $recordedPath = @(Read-UserPathRecord -StatePath $pathTarget.StatePath)
    if (($recordedPath -join ';') -cne ($managedMissingBeforeApply -join ';')) {
        throw 'The user Path record did not contain exactly the newly inserted entries.'
    }
    [byte[]]$recordBytes = if ($recordedPath.Count) { [IO.File]::ReadAllBytes($pathTarget.StatePath) }
    foreach ($old in @(@{ Path = $miseConfig; Text = $oldMise }, @{ Path = $profilePath; Text = $oldProfile })) {
        $backupCopies = @(Get-ChildItem -LiteralPath $backupRoot -Directory | ForEach-Object {
            $copy = Get-BackupPath -Path $old.Path -RunDirectory $_.FullName
            if ([IO.File]::Exists($copy) -and [IO.File]::ReadAllText($copy) -ceq $old.Text) {
                $copy
            }
        })
        if ($backupCopies.Count -ne 1) {
            throw "Expected one verified backup of '$($old.Path)'."
        }
    }
    $include = Invoke-NativeCommand -Executable $git.Source -Arguments @(
        'config', '--file', $gitConfig, '--includes', '--show-origin', '--get', 'ohmydevenv.fixture'
    )
    Write-Host "Git include origin and value: $($include.Stdout.Trim())"
    if ($include.Stdout.TrimEnd() -notmatch '\sloaded$') {
        throw 'Git did not load the local include.'
    }
    Assert-FixtureGitDefault

    if ($Mode -eq 'smoke') {
        $completion = $ownedCompletions[0]
        $completionBytes = [IO.File]::ReadAllBytes($completion)
        try {
            [IO.File]::Delete($completion)
            Assert-FixtureCheckFailure -Pattern ([regex]::Escape($missingLabel) + ' [^ ]+ Owned PowerShell completion:')
        } finally {
            [IO.File]::WriteAllBytes($completion, $completionBytes)
        }
        # Disable every owned completer so whichever positive probes are selected must fail.
        $savedCompletions = @{}
        try {
            foreach ($path in $ownedCompletions) {
                $savedCompletions[$path] = [IO.File]::ReadAllBytes($path)
                Set-FixtureText -Path $path -Content @'
# oh-my-devenv: generated by install-shell-completions.ps1
throw 'Fixture completion could not load.'
'@
            }
            Assert-FixtureCheckFailure -Pattern 'PowerShell did not complete'
        } finally {
            foreach ($path in $savedCompletions.Keys) { [IO.File]::WriteAllBytes($path, $savedCompletions[$path]) }
        }
        $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($pathTarget.RegistryPath, $true)
        try {
            $key.DeleteValue('Path', $true)
            Assert-FixtureCheckFailure -Pattern 'Missing directories in the user Path'
        } finally {
            $key.Dispose()
            Restore-FixturePathSnapshot -RegistryPath $pathTarget.RegistryPath -Snapshot $afterPhase4
        }

        $alternateGitConfig = Join-Path $fixture 'alternate.gitconfig'
        Set-FixtureText -Path $alternateGitConfig -Content "# alternate global config`n"
        $env:GIT_CONFIG_GLOBAL = $alternateGitConfig
        try {
            $actual = [regex]::Escape($alternateGitConfig.Replace('\', '/')) -replace '/', '[\\/]'
            $expected = [regex]::Escape($gitConfig)
            Assert-FixtureCheckFailure -Pattern "Git global config paths '$actual' do not include managed file '$expected'"
        } finally {
            $env:GIT_CONFIG_GLOBAL = $gitConfig
        }

        $installedProfile = [IO.File]::ReadAllText($profilePath)
        Set-FixtureText -Path $profilePath -Content "return`n$installedProfile"
        Assert-FixtureCheckFailure -Pattern 'profile body did not run'
        Set-FixtureText -Path $profilePath -Content $installedProfile
        $installedBody = [IO.File]::ReadAllText($profileBody)
        $originalProbePath = $env:PATH
        try {
            $probeEntries = $managedPath
            $env:PATH = ($probeEntries + $originalProbePath) -join ';'
            foreach ($missingEntry in $probeEntries) {
                $keptEntries = ($probeEntries | Where-Object { $_ -ne $missingEntry }) -join ';'
                $keptEntries = [Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent($keptEntries)
                $fixtureBody = @'
$env:PATH = '{0};' + $env:PATH
$env:OH_MY_DEVENV_PROFILE_LOADED = '1'
'@ -f $keptEntries
                Set-FixtureText -Path $profileBody -Content $fixtureBody
                $missingName = [regex]::Escape((Split-Path -Leaf $missingEntry))
                Assert-FixtureCheckFailure -Pattern "(?s)The managed profile did not add.*?[\\/]$missingName'"
            }
        } finally {
            $env:PATH = $originalProbePath
            Set-FixtureText -Path $profileBody -Content $installedBody
        }
        $alternateThemeName = "fixture-alternate-$poshThemeName"
        $alternateTheme = Join-Path (Split-Path -Parent $poshTheme) $alternateThemeName
        Copy-Item -LiteralPath $poshTheme -Destination $alternateTheme
        try {
            $mutatedBody = $installedBody.Replace($poshThemeName, $alternateThemeName)
            if ($mutatedBody -ceq $installedBody) { throw "The profile did not reference '$poshThemeName'." }
            Set-FixtureText -Path $profileBody -Content $mutatedBody
            $expectedTheme = [regex]::Escape($poshThemeName)
            Assert-FixtureCheckFailure -Pattern "(?s)Oh My Posh did not load the managed theme\..*$expectedTheme"
        } finally {
            Set-FixtureText -Path $profileBody -Content $installedBody
            [IO.File]::Delete($alternateTheme)
        }
        $generatorLog = Join-Path $fixture 'completion-generators.log'
        $generatorCalls = @(Get-Content -LiteralPath $generatorLog)
        if (-not $generatorCalls.Count) { throw 'The first apply did not call a stub completion generator.' }
        $completionSnapshot = foreach ($file in $ownedCompletions) {
            [IO.File]::SetLastWriteTimeUtc($file, [datetime]'2020-01-01Z')
            @{
                Path = $file
                Time = [IO.File]::GetLastWriteTimeUtc($file)
                Hash = (Get-FileHash -LiteralPath $file).Hash
            }
        }
        Set-FixtureText -Path $profilePath -Content $oldProfile
        [IO.File]::WriteAllText($generatorLog, '')
        Invoke-FixtureApply -Reapply
        if (((Get-Content -LiteralPath $generatorLog) -join "`n") -cne ($generatorCalls -join "`n")) {
            throw 'An unchanged apply did not call the same completion generators.'
        }
        foreach ($file in $completionSnapshot) {
            if ([IO.File]::GetLastWriteTimeUtc($file.Path) -ne $file.Time -or
                (Get-FileHash -LiteralPath $file.Path).Hash -cne $file.Hash) {
                throw "An unchanged apply rewrote '$($file.Path)'."
            }
        }
        Assert-FixtureWinGetImport
        Assert-FixturePathUnchanged
        $phase4Calls = @(Get-Content -LiteralPath (Join-Path $fixture 'phase4.log'))
        $manifestDirectory = Join-Path $source 'bootstrap/manifests/ecosystem'
        $enabledStacks = @(Get-KnownStack | Where-Object { $fixtureConfig.data.stacks[$_] })
        $uvManifest = Join-Path $manifestDirectory 'uv-tools.txt'
        $allUvTools = @(Read-UvToolManifest -Path $uvManifest -EnabledStacks @(Get-KnownStack))
        $pythonTools = @($allUvTools | Where-Object { $_.Stack -ceq 'python-tools' })
        $goTools = @(Read-GoToolManifest -Path (Join-Path $manifestDirectory 'go-tools.txt'))
        $expectedCalls = @(
            'mise install'
            $goTools | ForEach-Object { "go install $($_.Spec)" }
            $allUvTools | Where-Object { -not $_.Stack -or $_.Stack -cin $enabledStacks } | ForEach-Object { "uv install $($_.Spec)" }
        )
        if (($phase4Calls -join "`n") -cne ($expectedCalls -join "`n")) {
            throw "Unexpected stub install calls across apply and reapply: $phase4Calls"
        }
        $completionEntries = @(Read-CompletionManifest -Path $completionManifest)
        $pythonCompletionEntries = @($completionEntries | Where-Object { $_.Stack -ceq 'python-tools' })
        $pythonCompletions = @($pythonCompletionEntries | ForEach-Object { Join-Path $completionDirectory "$($_.Name).ps1" })
        foreach ($file in $pythonCompletions) {
            if ([IO.File]::Exists($file)) { throw "Clean Python-tools-off apply installed completion '$file'." }
        }
        foreach ($tool in $pythonTools) {
            if ([IO.File]::Exists((Join-Path $env:UV_TOOL_BIN_DIR "$($tool.Name).exe")) -or
                [IO.Directory]::Exists((Join-Path $env:UV_TOOL_DIR $tool.Name))) {
                throw "Clean Python-tools-off apply installed '$($tool.Name)'."
            }
        }
        # Exercise the same installer with a controlled PATH and one synthetic row.
        $availabilityName = 'uvx'
        $availabilityBin = [IO.Directory]::CreateDirectory((Join-Path $fixture 'availability-bin')).FullName
        $availabilityOptions = @{
            Action = 'install'
            ManifestPath = Join-Path $fixture 'availability-completions.txt'
            LocalData = Join-Path $fixture 'availability-data'
            EnabledStacks = @()
        }
        Set-FixtureText -Path $availabilityOptions.ManifestPath -Content $availabilityName
        $completion = Join-Path (Get-PowerShellCompletionDirectory -LocalData $availabilityOptions.LocalData) "$availabilityName.ps1"
        $executable = Join-Path $availabilityBin "$availabilityName.exe"
        $applyPath = $env:PATH
        try {
            $env:PATH = $availabilityBin
            [IO.File]::WriteAllText($generatorLog, '')
            Invoke-PowerShellCompletion @availabilityOptions
            if ([IO.File]::Exists($completion) -or [IO.File]::ReadAllText($generatorLog)) {
                throw "The installer processed '$availabilityName' without its application."
            }
            [IO.File]::Copy((Join-Path $fixture 'stub.exe'), $executable)
            Invoke-PowerShellCompletion @availabilityOptions
            if (-not (Test-OwnedPowerShellCompletion -Path $completion) -or
                @(Get-Content -LiteralPath $generatorLog).Count -ne 1 -or
                (Get-Content -LiteralPath $generatorLog) -cne $availabilityName) {
                throw "The installer did not generate the completion for newly available '$availabilityName'."
            }
            [IO.File]::Delete($executable)
            [IO.File]::WriteAllText($generatorLog, '')
            Invoke-PowerShellCompletion @availabilityOptions
            if ([IO.File]::Exists($completion) -or [IO.File]::ReadAllText($generatorLog)) {
                throw "The installer did not prune the completion and skip the generator for newly absent '$availabilityName'."
            }
        } finally {
            $env:PATH = $applyPath
        }

        $checkOptions = @{
            Config = $config; Destination = $destination; ProfilePath = $profilePath
            RegistryPath = $pathTarget.RegistryPath; ProbeFixtureBin = $fixtureConfig.scriptEnv.OH_MY_DEVENV_WINDOWS_PROBE_BIN
        }
        $goCompletions = @($completionEntries |
            Where-Object { $_.Stack -ceq 'go' } |
            ForEach-Object { Join-Path $completionDirectory "$($_.Name).ps1" } |
            Where-Object { $_ -in $ownedCompletions })
        $goFixtureCompletion = Join-Path $completionDirectory "$goCompletionName.ps1"
        if ($goFixtureCompletion -notin $goCompletions) {
            throw "The Go-on fixture did not install '$goFixtureCompletion'."
        }
        $coreCompletions = @($ownedCompletions | Where-Object { $_ -notin $goCompletions })
        $goBinaries = @($goTools | ForEach-Object { Join-Path $fixtureGoBin "$($_.Name).exe" })
        $goSkipLabel = Get-FixtureOutputLabel -Level skip
        $phase4Log = Join-Path $fixture 'phase4.log'
        foreach ($enabled in @($false, $false, $true, $false)) {
            $previous = $fixtureConfig.data.stacks.go
            $fixtureConfig.data.stacks.go = $enabled
            Set-FixtureText -Path $config -Content ($fixtureConfig | ConvertTo-Json -Depth 4)
            $versions = (Invoke-FixtureChezmoi -Arguments @('execute-template', $miseTools)).Stdout | ConvertFrom-Json -AsHashtable
            Initialize-FixtureMiseInventory -Versions $versions
            $callCount = @(Get-Content -LiteralPath $phase4Log).Count
            $logLength = $fixtureInstallLog.Length
            Invoke-FixtureApply -Reapply:($previous -eq $enabled)
            $applyLog = $fixtureInstallLog.Substring($logLength)
            if (($applyLog -match 'Syncing ecosystem tools') -ne ($previous -ne $enabled)) {
                throw 'The ecosystem hook did not follow the Go stack transition.'
            }
            $calls = @(Get-Content -LiteralPath $phase4Log | Select-Object -Skip $callCount)
            $expected = @(if ($previous -ne $enabled) {
                'mise install'
                foreach ($tool in $allUvTools) {
                    if (-not $tool.Version -and (-not $tool.Stack -or $fixtureConfig.data.stacks[$tool.Stack])) {
                        "uv install $($tool.Spec)"
                    }
                }
            })
            if (($calls -join "`n") -cne ($expected -join "`n")) {
                throw "Unexpected stub install calls with Go set to ${enabled}: $calls"
            }
            if ($enabled -and $previous -ne $enabled) {
                foreach ($tool in $goTools) {
                    if (-not $applyLog.Contains("  $goSkipLabel $($tool.Spec) is already up to date (", [StringComparison]::Ordinal)) {
                        throw "Re-enabling Go did not log a skip for '$($tool.Spec)'."
                    }
                }
            }
            foreach ($file in $goCompletions) {
                if ([IO.File]::Exists($file) -ne $enabled) { throw "Unexpected Go completion state for '$file'." }
            }
            foreach ($file in ($coreCompletions + $goBinaries)) {
                if (-not [IO.File]::Exists($file)) { throw "Go toggle removed '$file'." }
            }
            Assert-FixturePathUnchanged
            & (Join-Path $helpers 'check.ps1') @checkOptions
            if ($LASTEXITCODE -ne 0) { throw "Direct check failed with Go set to $enabled." }
            if ($enabled) {
                $orphanedGoBytes = @($goCompletions | ForEach-Object { ,([IO.File]::ReadAllBytes($_)) })
            }
        }
        $uvBinaries = @($allUvTools |
            Where-Object { -not $_.Stack -or $_.Stack -cin $enabledStacks -or $_.Stack -ceq 'python-tools' } |
            ForEach-Object { Join-Path $env:UV_TOOL_BIN_DIR "$($_.Name).exe" })
        foreach ($step in @(
            @{ Enabled = $true; Rebuild = $false }
            @{ Enabled = $false; Rebuild = $false }
            @{ Enabled = $false; Rebuild = $false }
            @{ Enabled = $true; Rebuild = $true }
        )) {
            $enabled = $step.Enabled
            $previous = $fixtureConfig.data.stacks['python-tools']
            if ($previous -and -not $enabled) {
                # An erroneous selection must now try to rebuild optional tools.
                foreach ($tool in $pythonTools) {
                    $pyvenv = Join-Path $env:UV_TOOL_DIR "$($tool.Name)/pyvenv.cfg"
                    Set-FixtureText -Path $pyvenv -Content 'version_info = 0.0.0'
                }
            }
            $fixtureConfig.data.stacks['python-tools'] = $enabled
            Set-FixtureText -Path $config -Content ($fixtureConfig | ConvertTo-Json -Depth 4)
            $callCount = @(Get-Content -LiteralPath $phase4Log).Count
            $logLength = $fixtureInstallLog.Length
            Invoke-FixtureApply -Reapply:($previous -eq $enabled)
            $applyLog = $fixtureInstallLog.Substring($logLength)
            if ($applyLog -match 'Syncing mise-managed' -or
                ($applyLog -match 'Syncing ecosystem tools') -ne ($previous -ne $enabled)) {
                throw 'The wrong install hooks ran after a Python tools choice.'
            }
            $calls = @(Get-Content -LiteralPath $phase4Log | Select-Object -Skip $callCount)
            $expected = @(if ($previous -ne $enabled) {
                foreach ($tool in $allUvTools) {
                    if ($tool.Stack -and -not $fixtureConfig.data.stacks[$tool.Stack]) { continue }
                    if ($tool.Stack -ceq 'python-tools') {
                        if ($step.Rebuild) { "uv uninstall $($tool.Name)" }
                        "uv install $($tool.Spec)"
                    } elseif (-not $tool.Version) {
                        "uv install $($tool.Spec)"
                    }
                }
            })
            if (($calls -join "`n") -cne ($expected -join "`n")) {
                throw "Unexpected stub install calls with Python tools set to ${enabled}: $calls"
            }
            foreach ($entry in $pythonCompletionEntries) {
                $file = Join-Path $completionDirectory "$($entry.Name).ps1"
                $expectedCompletion = $enabled -and ($entry.Name -ceq $pythonCompletionName -or
                    (Get-PathApplication -Name $entry.Name -Optional))
                if ([IO.File]::Exists($file) -ne $expectedCompletion) {
                    throw "Unexpected completion state for '$file' with Python tools set to $enabled."
                }
            }
            foreach ($file in $uvBinaries) {
                if (-not [IO.File]::Exists($file)) { throw "Python tools toggle removed '$file'." }
            }
            if (-not [Linq.Enumerable]::SequenceEqual[byte]([IO.File]::ReadAllBytes($unownedCompletion), $unownedCompletionBytes)) {
                throw 'Python tools toggle changed the unowned completion.'
            }
            & (Join-Path $helpers 'check.ps1') @checkOptions
            if ($LASTEXITCODE -ne 0) { throw "Direct check failed with Python tools set to $enabled." }
        }
        $effectiveStacks = @(Get-KnownStack | Where-Object { $fixtureConfig.data.stacks[$_] })
        Assert-FixtureAgentDesktopChoice
        $savedDesktop = $fixtureConfig.data.desktopBaseline
        try {
            foreach ($invalid in @($null, 'false')) {
                if ($null -eq $invalid) { $fixtureConfig.data.Remove('desktopBaseline') } else { $fixtureConfig.data.desktopBaseline = $invalid }
                Set-FixtureText -Path $config -Content ($fixtureConfig | ConvertTo-Json -Depth 4)
                Assert-FixtureCheckFailure -ReadSavedDesktop -Pattern '(?s)Desktop configuration.*boolean desktopBaseline.*chezmoi edit-config'
            }
        } finally {
            $fixtureConfig.data.desktopBaseline = $savedDesktop
            Set-FixtureText -Path $config -Content ($fixtureConfig | ConvertTo-Json -Depth 4)
        }
        foreach ($stack in Get-KnownStack) {
            $saved = $fixtureConfig.data.stacks[$stack]
            $fixtureConfig.data.stacks.Remove($stack)
            Set-FixtureText -Path $config -Content ($fixtureConfig | ConvertTo-Json -Depth 4)
            Assert-FixtureCheckFailure -Pattern "stacks\.$stack"
            $guard = Invoke-FixtureChezmoi -Arguments @('apply', '--force') -AllowFailure
            if ($guard.ExitCode -eq 0 -or $guard.Stderr -notmatch "stacks\.$stack") {
                throw "Apply accepted a missing stack choice for '$stack'."
            }
            $fixtureConfig.data.stacks[$stack] = $saved
        }
        & (Join-Path $helpers 'check.ps1') @checkOptions -EnabledStacks $effectiveStacks -DesktopBaseline:$false
        if ($LASTEXITCODE -ne 0) { throw 'Direct check did not honor the explicit stack selection.' }
        Set-FixtureText -Path $config -Content ($fixtureConfig | ConvertTo-Json -Depth 4)
        for ($i = 0; $i -lt $goCompletions.Count; $i++) {
            [IO.File]::WriteAllBytes($goCompletions[$i], $orphanedGoBytes[$i])
        }
        Assert-FixturePathUninstall -Options $uninstallOptions
        Assert-FixtureCompletionUninstall -Owned ($ownedCompletions + $pythonCompletions) -UserFile $unownedCompletion -UserBytes $unownedCompletionBytes
        return
    }

    Set-FixtureText -Path $completionProbe -Content @'
# oh-my-devenv: generated by install-shell-completions.ps1
$env:OH_MY_DEVENV_COMPLETION_FIXTURE = 'loaded'
Register-ArgumentCompleter -Native -CommandName 'oh-my-devenv-startup-fixture' -ScriptBlock { 'fixture-result' }
'@
    $completionStacks = @(Get-KnownStack | Where-Object { $fixtureConfig.data.stacks[$_] })
    $completionNames = @(Read-CompletionManifest -Path $completionManifest -EnabledStacks $completionStacks |
        ForEach-Object { $_.Name })
    Test-FixtureCompletionStartup -Loader $profileCompletionLoader -LocalData $completionLocalData -Executable $pwsh `
        -PromptBin $poshBin -CompletionNames $completionNames
    $baselineProfile = [IO.File]::ReadAllText($profilePath)
    $plainScript = Join-Path $fixture 'plain-profile-startup.ps1'
    Set-FixtureText -Path $plainScript -Content @'
$line = 'oh-my-devenv-startup-fixture '
$null = TabExpansion2 $line $line.Length
if ($env:OH_MY_DEVENV_PROFILE_LOADED -cne '1' -or $env:OH_MY_DEVENV_POSH_CONFIG -or
    $env:OH_MY_DEVENV_COMPLETIONS_LOADED -or $env:OH_MY_DEVENV_COMPLETION_FIXTURE) {
    throw 'Script startup must load the managed profile and skip Oh My Posh and completions.'
}
[Console]::WriteLine($env:OH_MY_DEVENV_PROFILE_FIXTURE)
[Console]::WriteLine((prompt))
[Console]::Write($env:PATH)
'@
    $probe = Invoke-NativeCommand -Executable $pwsh -Arguments @('-NoLogo', '-File', $plainScript) -TimeoutSeconds 90 -Environment @{
        OH_MY_DEVENV_PROFILE_LOADED = $null
        OH_MY_DEVENV_PROBE_PROMPT = $null
        OH_MY_DEVENV_COMPLETION_FIXTURE = $null
    }
    $profileOutput = $probe.Stdout -split '\r?\n', 3
    if ($profileOutput.Count -ne 3 -or $profileOutput[0] -cne 'loaded' -or $profileOutput[1] -cne 'overlay prompt> ') {
        throw "A new PowerShell process did not load the profile overlay.`n$($probe.Stderr)`n$($probe.Stdout)"
    }
    if (-not ";$($profileOutput[2])".Contains(";$overlayGoBin;$overlayPath;", [StringComparison]::Ordinal)) {
        throw 'The new PowerShell process did not prepend the overlay GOBIN and preserve its PATH order.'
    }
    Write-Host 'Plain pwsh -File loaded the managed profile and overlay and skipped Oh My Posh and completions.'
    [IO.File]::Delete($completionProbe)

    Invoke-FixtureApply -Reapply
    Assert-FixturePathUnchanged
    if ([IO.File]::ReadAllText($profilePath) -cne $baselineProfile) {
        throw 'Reapply changed the profile.'
    }
    Set-FixtureText -Path $profilePath -Content $oldProfile
    Invoke-FixtureApply -Reapply
    Write-RecoveryPhase healthy
    Assert-FixturePathUnchanged
    if ([IO.File]::ReadAllText($profilePath) -cne $baselineProfile) {
        throw 'Reapply did not repair the managed profile line.'
    }

    Assert-UnsafeSshAcl -Path $sshConfig
    Assert-UnsafeSshAcl -Path $sshOverlay
    $fragmentBytes = [IO.File]::ReadAllBytes($terminalFragment)
    try {
        [IO.File]::Delete($terminalFragment)
        Assert-FixtureCheckFailure -Pattern "Missing managed file '.*[\\/]desktop\.json'\. Run chezmoi apply\."
        Set-FixtureText -Path $terminalFragment -Content '{ "profiles": ['
        Assert-FixtureCheckFailure -Pattern 'Invalid JSON in Windows Terminal fragment'
    } finally {
        [IO.File]::WriteAllBytes($terminalFragment, $fragmentBytes)
    }

    $beforePreview = (Invoke-FixtureChezmoi -Arguments @('state', 'dump')).Stdout
    $preview = (& $uninstall -Config $config 6>&1 | Out-String)
    if ($LASTEXITCODE -ne 0) { throw "Uninstall preview failed with exit $LASTEXITCODE." }
    Write-Host $preview
    foreach ($file in $ownedCompletions) {
        if (-not $preview.Contains("  $previewLabel remove '$file'.") -or -not [IO.File]::Exists($file)) {
            throw "Uninstall preview omitted or removed PowerShell completion '$file'."
        }
    }
    foreach ($font in Get-OwnedDesktopFont @fontTarget) {
        if (($font.File -and -not $preview.Contains("  $previewLabel remove desktop font '$($font.Path)'.")) -or
            ($font.Registry -and -not $preview.Contains("value '$($font.Name)'."))) {
            throw "Uninstall preview omitted owned desktop font '$($font.Name)'."
        }
    }
    if ((Invoke-FixtureChezmoi -Arguments @('state', 'dump')).Stdout -cne $beforePreview) {
        throw 'The uninstall preview changed the chezmoi state.'
    }
    if ([IO.File]::ReadAllText($profilePath) -cne $baselineProfile -or -not [IO.File]::Exists($profileBody)) {
        throw 'The uninstall preview changed the destination.'
    }
    Assert-FixturePathUnchanged
    Update-HookPath -Managed -Go
    $enabledStacks = @(Get-KnownStack | Where-Object { $fixtureConfig.data.stacks[$_] })
    $managedMiseTools = Get-ManagedMiseTool -Chezmoi $chezmoi.Source -Config $config -EnabledStacks $enabledStacks -SourceRoot $source
    $installedTools = @(
        $installedAgents
        Get-PathApplication -Name mise.exe | ForEach-Object Source
        Get-MiseProfileCommand -ConfigPath $miseConfig -ShimsDirectory $managedPath[0] -ManagedTools $managedMiseTools |
            ForEach-Object Path
        Confirm-EcosystemTool -GoManifest (Join-Path $source 'bootstrap/manifests/ecosystem/go-tools.txt') `
            -UvManifest (Join-Path $source 'bootstrap/manifests/ecosystem/uv-tools.txt') -EnabledStacks $enabledStacks | ForEach-Object Path
    )
    $completionNames = @(Read-CompletionManifest -Path $completionManifest | ForEach-Object { $_.Name })
    foreach ($tool in $installedTools) {
        $name = [IO.Path]::GetFileNameWithoutExtension($tool)
        if ($name -in $completionNames -and (Get-PowerShellCompletionArgument -Name $name) -and
            (Join-Path $completionDirectory "$name.ps1") -notin $ownedCompletions) {
            throw "Hook 55 missed the installed tool '$tool'."
        }
    }
    $managedFiles = @(Get-ManagedFile -Executable $chezmoi.Source -Config $config -Source $source -Destination $destination)
    if (-not $managedFiles.Count) { throw 'Expected managed files before uninstall.' }
    Assert-FixturePathUninstall -Options @{ Apply = $true; Config = $config; BackupRoot = $uninstallBackupRoot } -Omd
    Assert-FixtureCompletionUninstall -Owned $ownedCompletions -UserFile $unownedCompletion -UserBytes $unownedCompletionBytes
    foreach ($target in $managedFiles) {
        if ($null -ne (Get-FileAttribute -Path $target)) {
            throw "Uninstall kept managed target '$target'."
        }
    }
    Assert-FixtureFontState -State $fontState -Target $fontTarget
    Confirm-WinGetPackage -ManifestPath @($packageManifestPath, (Join-Path $source 'bootstrap/manifests/desktop/winget-packages.json'))
    foreach ($tool in $installedTools) {
        if (-not [IO.File]::Exists($tool)) { throw "Uninstall removed the installed tool '$tool'." }
    }
    Write-Host 'Installed packages, runtimes, ecosystem tools, and any agent CLIs remained installed.'
    if ([IO.File]::ReadAllText($profilePath) -cne $oldProfile -or
        [IO.File]::ReadAllText($profileOverlay) -cne $overlayContent -or
        -not [IO.File]::Exists($gitOverlay) -or -not [IO.File]::Exists($sshOverlay) -or
        -not [IO.Directory]::Exists($backupRoot)) {
        throw 'Uninstall changed the user profile content, overlays, or backups.'
    }
    if ($drill) {
        Write-RecoveryPhase uninstall
        $check = Invoke-FixtureJsonCheck
        $catalog = Read-CheckCatalog -Path (Join-Path $source 'bootstrap/manifests/checks.tsv')
        $report = Read-CheckReport -Document $check.Stdout -ExitCode $check.ExitCode -Catalog $catalog -RequiredError managed.files
        if (-not ($report.checks | Where-Object {
            $_.id -ceq 'managed.files' -and $_.status -ceq 'error' -and $_.detail -clike 'Missing managed file *'
        })) { throw 'Expected a missing managed file after uninstall.' }
        Write-RecoveryPhase diagnosis
    }
    $beforeRestore = @(Get-ChildItem -LiteralPath $backupRoot -Directory)
    $miseSnapshot = @($beforeRestore | Where-Object {
        [IO.File]::Exists((Get-BackupPath -Path $miseConfig -RunDirectory $_.FullName))
    })
    if ($miseSnapshot.Count -ne 1) { throw 'Expected one Hook 10 snapshot with the old mise configuration.' }
    $miseBackup = Get-BackupPath -Path $miseConfig -RunDirectory $miseSnapshot[0].FullName
    [byte[]]$restoredMiseBytes = [IO.File]::ReadAllBytes($miseBackup)
    if ($drill -and -not [Linq.Enumerable]::SequenceEqual[byte]($restoredMiseBytes, [Text.Encoding]::UTF8.GetBytes($oldMise))) {
        throw 'The first-run backup no longer matches the seeded mise configuration.'
    }
    $dispatcherArgs = @('-NoProfile', '-File', (Join-Path $helpers 'omd.ps1'), '--config')
    $restoreCommand = @('restore', $miseSnapshot[0].Name)
    $restoreArgs = $dispatcherArgs + $config + $restoreCommand
    $restoreEnvironment = @{ OH_MY_DEVENV_WINDOWS_BACKUP_ROOT = $null; NO_COLOR = '1' }
    if ($drill) {
        # The logged-in profile contains locked registry hives and active caches.
        # Replay the Hook 10 snapshot in a private HOME to check every entry.
        $previewHome = Join-Path $fixture 'preview-home'
        $previewRoot = Join-Path $fixture 'preview-backups'
        $previewConfig = Join-Path $fixture 'preview.json'
        $previewSnapshot = Join-Path $previewRoot $miseSnapshot[0].Name
        $originalTree = Get-BackupPath -Path $destination -RunDirectory $miseSnapshot[0].FullName
        $previewTree = Get-BackupPath -Path $previewHome -RunDirectory $previewSnapshot
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($previewTree))
        Copy-Item -LiteralPath $originalTree -Destination $previewTree -Recurse -Force
        $previewSettings = $fixtureConfig.Clone()
        $previewSettings.destDir = $previewHome
        $previewSettings.scriptEnv = @{ OH_MY_DEVENV_WINDOWS_BACKUP_ROOT = $previewRoot }
        Set-FixtureText -Path $previewConfig -Content ($previewSettings | ConvertTo-Json -Depth 4)
        $unmanaged = @($profilePath, $profileOverlay, $gitOverlay, $sshOverlay, $unownedCompletion)
        foreach ($file in $unmanaged) {
            $relative = [IO.Path]::GetRelativePath($destination, $file)
            if ([IO.Path]::IsPathRooted($relative) -or $relative.StartsWith('..\')) {
                throw "Expected a fixture path under the hosted HOME. Found '$file'."
            }
            $copy = Join-Path $previewHome $relative
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($copy))
            [IO.File]::Copy($file, $copy)
        }
        $previewEnvironment = $restoreEnvironment.Clone()
        $previewEnvironment.USERPROFILE = $previewHome
        $previewEnvironment.HOME = $previewHome
        $previewArgs = $dispatcherArgs + $previewConfig + $restoreCommand
        $isolated = Invoke-CheckedPreview -Arguments $previewArgs -Environment $previewEnvironment -Path $previewHome
        $previewMise = Join-Path $previewHome ([IO.Path]::GetRelativePath($destination, $miseConfig))
        if (-not $isolated.Stdout.Contains("restore '$previewMise'")) { throw 'Missing isolated restore preview.' }
        $restorePreview = Invoke-CheckedPreview -Arguments $restoreArgs -Environment $restoreEnvironment -Path $unmanaged
    } else {
        $restorePreview = Invoke-NativeCommand -Executable $pwsh -Arguments $restoreArgs -Environment $restoreEnvironment
    }
    if (-not $restorePreview.Stdout.Contains("restore '$miseConfig'") -or [IO.File]::Exists($miseConfig)) {
        throw 'Retained-source restore did not preview the pre-existing config without writes.'
    }
    if ($drill) {
        foreach ($target in $managedFiles) {
            if ($null -ne (Get-FileAttribute -Path $target)) { throw "Restore preview wrote '$target'." }
        }
        if ([IO.File]::ReadAllText($profilePath) -cne $oldProfile) { throw 'Restore preview changed the profile.' }
        Write-RecoveryPhase preview
    }
    $restoration = Invoke-NativeCommand -Executable $pwsh -Arguments ($restoreArgs + '--apply') -Environment $restoreEnvironment
    if (-not $restoration.Stdout.Contains("restored '$miseConfig'") -or
        -not [Linq.Enumerable]::SequenceEqual[byte]([IO.File]::ReadAllBytes($miseConfig), $restoredMiseBytes) -or
        -not [Linq.Enumerable]::SequenceEqual[byte]([IO.File]::ReadAllBytes($miseBackup), $restoredMiseBytes)) {
        throw 'Retained-source restore did not recover the pre-existing config byte for byte.'
    }
    Write-Output 'The retained source previewed and restored the verified Hook 10 backup after uninstall.'
    Write-RecoveryPhase restore
    Invoke-FixtureApply -AfterRestore
    $restoredCopies = @(Get-ChildItem -LiteralPath $backupRoot -Directory | ForEach-Object {
        if ($_.Name -in $beforeRestore.Name) { return }
        $copy = Get-BackupPath -Path $miseConfig -RunDirectory $_.FullName
        if ([IO.File]::Exists($copy) -and
            [Linq.Enumerable]::SequenceEqual[byte]([IO.File]::ReadAllBytes($copy), $restoredMiseBytes)) {
            $copy
        }
    })
    if ($restoredCopies.Count -ne 1) {
        throw "Expected one byte-for-byte first-run backup of '$miseConfig' after uninstall."
    }
    $status = Invoke-FixtureChezmoi -Arguments @('status', '--exclude=scripts')
    if ($status.Stdout.Trim()) {
        throw "Restored destination has drift.`n$($status.Stdout)"
    }
    $binKey = ConvertTo-PathKey (Join-Path $destination '.local/bin')
    $retained = @(Read-UserPathRecord -StatePath $pathTarget.StatePath | Where-Object { (ConvertTo-PathKey $_) -ceq $binKey })
    if ($retained.Count -ne 1) { throw 'Reapply did not preserve ownership of the fixture bin Path entry.' }
    Assert-FixtureOmdUninstall -Entry ps1 -RetainedBinEntries $retained
    $finalRecord = @(Read-UserPathRecord -StatePath $pathTarget.StatePath)
    if (-not [Linq.Enumerable]::SequenceEqual[string]([string[]]$retained, [string[]]$finalRecord)) {
        throw 'omd.ps1 uninstall did not preserve the retained user Path ownership record.'
    }
} finally {
    try {
        try {
            # Retain WinGet's executable directory in this process for diagnostics.
            if ($Mode -eq 'apply') { Update-HookPath -Managed }
        } finally {
            if ($null -ne $pathSnapshot) {
                Restore-FixturePathSnapshot -RegistryPath $pathTarget.RegistryPath -Snapshot $pathSnapshot
                Assert-FixturePathSnapshot -RegistryPath $pathTarget.RegistryPath -Expected $pathSnapshot
                if ([IO.File]::Exists($pathTarget.StatePath)) { [IO.File]::Delete($pathTarget.StatePath) }
                Send-UserPathChange
            } elseif ($pathTarget -and $Mode -ne 'apply') {
                [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($pathTarget.RegistryPath, $false)
            }
        }
    } finally {
        try {
            if ($null -ne $fontState) {
                Restore-FixtureFontState -State $fontState -RegistryPath $fontTarget.RegistryPath
                if ([IO.File]::Exists($fontTarget.StatePath)) { [IO.File]::Delete($fontTarget.StatePath) }
                Assert-FixtureFontState -State $fontState -Target $fontTarget
            }
            if ($Mode -eq 'apply') { Write-FixturePhase4Diagnostic }
        } finally {
            try {
                if ($Mode -eq 'apply' -and $completionFilesTouched) {
                    foreach ($file in Get-OwnedPowerShellCompletion -Directory $completionDirectory) {
                        [IO.File]::Delete($file.FullName)
                    }
                    [IO.File]::Delete($unownedCompletion)
                    [IO.File]::Delete($completionProbe)
                }
                foreach ($file in $runnerFileState) {
                    if ($null -eq $file.Bytes) {
                        if ([IO.File]::Exists($file.Path)) { [IO.File]::Delete($file.Path) }
                    } else {
                        [IO.File]::WriteAllBytes($file.Path, $file.Bytes)
                        Set-Acl -LiteralPath $file.Path -AclObject $file.Acl
                    }
                }
            } finally {
                $env:GIT_CONFIG_GLOBAL = $originalGitGlobal
                $env:PATH = $originalPath
                foreach ($name in $originalToolEnvironment.Keys) {
                    [Environment]::SetEnvironmentVariable($name, $originalToolEnvironment[$name])
                }
                [IO.Directory]::Delete($fixture, $true)
            }
        }
    }
}
