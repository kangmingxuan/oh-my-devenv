[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '',
    Justification = 'Pester shares BeforeEach variables with the individual tests.')]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

BeforeAll {
    $helpers = Join-Path $PSScriptRoot '..'
    . (Join-Path $helpers 'common.ps1')
    . (Join-Path $helpers 'git-version.ps1')
    . (Join-Path $helpers 'preflight.ps1')
    . (Join-Path $helpers 'backup.ps1')
    . (Join-Path $helpers 'profile.ps1')
    . (Join-Path $helpers 'local-overlays.ps1')
    . (Join-Path $helpers '../../dot_config/oh-my-devenv/powershell/overlay-audit.ps1')
    . (Join-Path $PSScriptRoot 'fixtures/go-profile-path.ps1')
}

Describe 'Local overlay symlinks' {
    It 'allows only standard overlays other than bootstrap_env' {
        Test-LocalOverlayAllowsSymlink -Id fixture -Sensitivity standard | Should -BeTrue
        Test-LocalOverlayAllowsSymlink -Id fixture -Sensitivity secret | Should -BeFalse
        Test-LocalOverlayAllowsSymlink -Id bootstrap_env -Sensitivity standard | Should -BeFalse
    }

    It 'preserves the DOS or UNC syntax in extended Windows link paths' -ForEach @(
        @{ LinkPath = 'C:\overlay\slot'; Extended = '\\?\C:\overlay\slot' }
        @{ LinkPath = '\\server\share\overlay\slot'; Extended = '\\?\UNC\server\share\overlay\slot' }
        @{ LinkPath = '\\?\C:\overlay\slot'; Extended = '\\?\C:\overlay\slot' }
        @{ LinkPath = '\\?\UNC\server\share\overlay\slot'; Extended = '\\?\UNC\server\share\overlay\slot' }
        @{ LinkPath = '\\.\C:\overlay\slot'; Extended = '\\?\C:\overlay\slot' }
    ) {
        ConvertTo-OverlayExtendedPath -FullPath $LinkPath | Should -BeExactly $Extended
    }

    It 'accepts a non-link directory reparse point for read-only overlay inspection' {
        $cloud = [IO.Directory]::CreateDirectory((Join-Path $TestDrive 'cloud/subdir')).Parent.FullName
        Mock Get-FileAttribute {
            try { [IO.File]::GetAttributes($Path) }
            catch [IO.FileNotFoundException], [IO.DirectoryNotFoundException] { $null }
        }
        Mock Get-FileAttribute { [IO.FileAttributes]::Directory -bor [IO.FileAttributes]::ReparsePoint } -ParameterFilter { $Path -eq $cloud }
        Test-LocalOverlayParent -Destination $TestDrive -RelativePath 'cloud/subdir/overlay' | Should -BeTrue
    }

    It 'stops the parent walk at a missing directory' {
        $missing = Join-Path $TestDrive 'missing-parent'
        $deeper = Join-Path $missing 'subdir'
        Mock Get-FileAttribute {
            try { [IO.File]::GetAttributes($Path) }
            catch [IO.FileNotFoundException], [IO.DirectoryNotFoundException] { $null }
        }
        Mock Get-FileAttribute { throw 'Inspected below a missing parent.' } -ParameterFilter { $Path -eq $deeper }
        Test-LocalOverlayParent -Destination $TestDrive -RelativePath 'missing-parent/subdir/overlay' | Should -BeFalse
    }

    It 'rejects a junction before inspecting children' -Skip:(-not $IsWindows) {
        $outside = [IO.Directory]::CreateDirectory((Join-Path $TestDrive 'junction-target')).FullName
        $link = Join-Path $TestDrive 'junction-parent'
        $deeper = Join-Path $link 'subdir'
        $null = New-Item -ItemType Junction -Path $link -Target $outside
        try {
            Mock Get-FileAttribute {
                try { [IO.File]::GetAttributes($Path) }
                catch [IO.FileNotFoundException], [IO.DirectoryNotFoundException] { $null }
            }
            Mock Get-FileAttribute { throw 'Inspected below a linked parent.' } -ParameterFilter { $Path -eq $deeper }
            { Test-LocalOverlayParent -Destination $TestDrive -RelativePath 'junction-parent/subdir/overlay' } |
                Should -Throw '*Expected a regular directory*'
        } finally { [IO.Directory]::Delete($link) }
    }

    It 'accepts a file link chain only with AllowSymlink and without Secrets' {
        $target = Join-Path $TestDrive 'target'
        $middle = Join-Path $TestDrive 'middle'
        $link = Join-Path $TestDrive 'link'
        [IO.File]::WriteAllText($target, 'fixture')
        $null = [IO.File]::CreateSymbolicLink($middle, $target)
        $null = [IO.File]::CreateSymbolicLink($link, $middle)
        Get-OverlayFileAudit -Path $link -AllowSymlink | Should -Not -BeNullOrEmpty
        { Get-OverlayFileAudit -Path $link } | Should -Throw '*Expected a regular file*'
        { Get-OverlayFileAudit -Path $link -AllowSymlink -Secrets } | Should -Throw '*Expected a regular file*'
    }

    It 'rejects dangling links, directory links, and cycles even with AllowSymlink' {
        $dangling = Join-Path $TestDrive 'dangling'
        $directory = Join-Path $TestDrive 'directory-link'
        $cycle = Join-Path $TestDrive 'cycle'
        $folder = [IO.Directory]::CreateDirectory((Join-Path $TestDrive 'folder')).FullName
        $null = [IO.File]::CreateSymbolicLink($dangling, (Join-Path $TestDrive 'missing'))
        $null = [IO.Directory]::CreateSymbolicLink($directory, $folder)
        $null = [IO.File]::CreateSymbolicLink($cycle, $cycle)
        foreach ($link in $dangling, $directory, $cycle) {
            { Get-OverlayFileAudit -Path $link -AllowSymlink } | Should -Throw '*Expected a regular file*'
        }
    }
}

Describe 'Windows prerequisites' {
    It 'rejects missing ssh and names the Windows optional feature' {
        Mock Get-PathApplication { $null }
        { Confirm-WindowsPrerequisite -SystemDirectory $TestDrive } |
            Should -Throw '*ssh is missing from PATH*Windows OpenSSH Client optional feature*'
        Should -Invoke Get-PathApplication -Times 1 -Exactly -ParameterFilter { $Name -eq 'ssh' -and $Optional }
    }

    It 'rejects a missing machine-wide Visual C++ redistributable' {
        Mock Get-PathApplication { @{ Source = 'fixture-ssh.exe' } }
        $architecture = [Runtime.InteropServices.RuntimeInformation]::OSArchitecture
        { Confirm-WindowsPrerequisite -SystemDirectory $TestDrive } |
            Should -Throw "*Missing '*vcruntime140.dll*Microsoft Visual C++ 2015+ Redistributable for $architecture at machine scope*"
    }

    It 'rejects PowerShell running under emulation' {
        Mock Get-PathApplication { @{ Source = 'fixture-ssh.exe' } }
        { Confirm-WindowsPrerequisite -SystemDirectory $TestDrive -OSArchitecture Arm64 -ProcessArchitecture X64 } |
            Should -Throw '*Use native Arm64 PowerShell (pwsh)*'
    }

    It 'rejects a Visual C++ runtime file that cannot be loaded' {
        Mock Get-PathApplication { @{ Source = 'fixture-ssh.exe' } }
        $architecture = [Runtime.InteropServices.RuntimeInformation]::OSArchitecture
        $tempSystem = [IO.Directory]::CreateDirectory((Join-Path $TestDrive 'corrupt-system')).FullName
        [IO.File]::WriteAllText((Join-Path $tempSystem 'vcruntime140.dll'), 'fixture')
        { Confirm-WindowsPrerequisite -SystemDirectory $tempSystem } |
            Should -Throw "*Could not load '*vcruntime140.dll*repair or install*Redistributable for $architecture at machine scope*"
    }

    It 'loads the native Visual C++ runtime from the supplied system directory' -Skip:(-not $IsWindows) {
        Mock Get-PathApplication { @{ Source = 'fixture-ssh.exe' } }
        $tempSystem = [IO.Directory]::CreateDirectory((Join-Path $TestDrive 'native-system')).FullName
        $runtimePath = Join-Path ([Environment]::SystemDirectory) 'vcruntime140.dll'
        Copy-Item -LiteralPath $runtimePath -Destination $tempSystem
        { Confirm-WindowsPrerequisite -SystemDirectory $tempSystem } | Should -Not -Throw
    }
}

Describe 'Banner version' {
    It 'resolves tag, ahead dirty state, shallow sha, and skips non-git roots' {
        $git = (Get-PathApplication -Name git).Source
        $repo = Join-Path $TestDrive 'repo'
        $shallow = Join-Path $TestDrive 'shallow'
        $gitKeys = @(
            'GIT_CONFIG', 'GIT_DIR', 'GIT_WORK_TREE', 'GIT_INDEX_FILE', 'GIT_COMMON_DIR',
            'GIT_OBJECT_DIRECTORY', 'GIT_ALTERNATE_OBJECT_DIRECTORIES',
            'GIT_CONFIG_NOSYSTEM', 'GIT_CONFIG_GLOBAL'
        )
        $savedEnv = @{}
        foreach ($key in $gitKeys) {
            $item = Get-Item -LiteralPath "Env:$key" -ErrorAction SilentlyContinue
            $savedEnv[$key] = if ($item) { $item.Value } else { $null }
            Remove-Item -LiteralPath "Env:$key" -ErrorAction SilentlyContinue
        }
        try {
            $env:GIT_CONFIG_NOSYSTEM = '1'
            $env:GIT_CONFIG_GLOBAL = Join-Path $TestDrive 'empty.gitconfig'
            $invokeGit = {
                param([string[]]$GitArgs)
                (Invoke-NativeCommand -Executable $git -Arguments $GitArgs).Stdout.Trim()
            }

            $null = & $invokeGit @('init', '-q', $repo)
            $null = & $invokeGit @('-C', $repo, 'config', 'user.name', 'Fixture')
            $null = & $invokeGit @('-C', $repo, 'config', 'user.email', 'fixture@example.invalid')
            Set-Content -LiteralPath (Join-Path $repo 'file') -Value 'a'
            $null = & $invokeGit @('-C', $repo, 'add', 'file')
            $null = & $invokeGit @('-C', $repo, 'commit', '-qm', 'init')
            $null = & $invokeGit @('-C', $repo, 'tag', '-a', 'v1.2.3', '-m', 'release')
            Get-BannerVersion -RepositoryRoot $repo | Should -BeExactly 'v1.2.3'

            $null = & $invokeGit @('-C', $repo, 'commit', '--allow-empty', '-qm', 'ahead')
            $null = & $invokeGit @('-C', $repo, 'tag', '-a', 'other-tag', '-m', 'non-release')
            Set-Content -LiteralPath (Join-Path $repo 'file') -Value 'b'
            $sha = & $invokeGit @('-C', $repo, 'rev-parse', '--short', 'HEAD')
            Get-BannerVersion -RepositoryRoot $repo | Should -BeExactly "v1.2.3-1-g$sha-dirty"

            $null = & $invokeGit @('clone', '-q', '--no-local', '--depth', '1', '--no-tags', $repo, $shallow)
            Get-BannerVersion -RepositoryRoot $shallow | Should -BeExactly $sha

            $nested = Join-Path $repo 'subdir'
            $null = New-Item -ItemType Directory -Path $nested -Force
            Get-BannerVersion -RepositoryRoot $nested | Should -BeNullOrEmpty
        } finally {
            foreach ($key in $gitKeys) {
                if ($null -eq $savedEnv[$key]) {
                    Remove-Item -LiteralPath "Env:$key" -ErrorAction SilentlyContinue
                } else {
                    Set-Item -LiteralPath "Env:$key" -Value $savedEnv[$key]
                }
            }
        }
    }

    It 'keeps the Windows release-tag selector aligned with Unix startup-banner.sh' {
        $root = Join-Path $PSScriptRoot '../../..'
        $unix = [regex]::Match([IO.File]::ReadAllText((Join-Path $root 'bootstrap/scripts/startup-banner.sh')), "--match '([^']+)'")
        $windows = [regex]::Match([IO.File]::ReadAllText((Join-Path $root 'bootstrap/windows/common.ps1')), "'--match', '([^']+)'")
        $unix.Success | Should -BeTrue
        $windows.Success | Should -BeTrue
        $windows.Groups[1].Value | Should -BeExactly $unix.Groups[1].Value
    }

    It 'returns nothing when git is absent' {
        $null = New-Item -ItemType Directory -Path (Join-Path $TestDrive '.git') -Force
        Mock Get-PathApplication { $null }
        Get-BannerVersion -RepositoryRoot $TestDrive | Should -BeNullOrEmpty
    }
}

Describe 'Git version floor' {
    BeforeEach {
        $gitMinimumPath = Join-Path $TestDrive 'git-minimum.txt'
        [IO.File]::WriteAllText($gitMinimumPath, "2.35`n")
        Mock Get-PathApplication { @{ Source = 'fixture-git.exe' } }
    }

    It 'accepts Git <Version>' -ForEach @(
        @{ Version = '2.35' }, @{ Version = '2.35.0' }, @{ Version = '2.47.0' },
        @{ Version = '2.39.5 (Apple Git-154)' }, @{ Version = '2.54.0.windows.1' },
        @{ Version = '2.43.0-1ubuntu7' }, @{ Version = '3.0' }
    ) {
        Mock Invoke-NativeCommand { @{ Stdout = "git version $Version`r`n" } }
        Confirm-GitVersion -ManifestPath $gitMinimumPath | Should -BeExactly "git version $Version"
        Should -Invoke Invoke-NativeCommand -Times 1 -Exactly -ParameterFilter {
            $Executable -ceq 'fixture-git.exe' -and $Arguments.Count -eq 1 -and $Arguments[0] -ceq '--version'
        }
    }

    It 'rejects Git <Version> with the observed and required versions' -ForEach @(
        @{ Version = '2.34.1' }, @{ Version = '2.9.0' }, @{ Version = '1.9.5' }
    ) {
        Mock Invoke-NativeCommand { @{ Stdout = "git version $Version`r`n" } }
        { Confirm-GitVersion -ManifestPath $gitMinimumPath } |
            Should -Throw "*Found 'git version $Version'. Git 2.35 or newer is required for merge.conflictstyle = zdiff3.*"
    }

    It 'checks patch versions numerically when the owner specifies a patch' {
        [IO.File]::WriteAllText($gitMinimumPath, "3.1.10`n")
        Mock Invoke-NativeCommand { @{ Stdout = 'git version 3.1.9' } }
        { Confirm-GitVersion -ManifestPath $gitMinimumPath } | Should -Throw '*Git 3.1.10 or newer*'
    }

    It 'reads the repository owner when no manifest override is given' {
        $ownerPath = Join-Path $PSScriptRoot '../../manifests/git-min-version.txt'
        $minimum = [IO.File]::ReadAllText($ownerPath).TrimEnd("`r`n")
        Mock Invoke-NativeCommand { @{ Stdout = "git version $minimum" } }
        Confirm-GitVersion | Should -BeExactly "git version $minimum"
    }

    It 'rejects malformed Git output' {
        Mock Invoke-NativeCommand { @{ Stdout = 'git version 2.35oops' } }
        { Confirm-GitVersion -ManifestPath $gitMinimumPath } |
            Should -Throw "*Could not parse 'git --version' output 'git version 2.35oops'.*"
    }

    It 'reports a failed native version probe and preserves its exit code' {
        Mock Invoke-NativeCommand {
            throw (ConvertTo-NativeCommandException -Message 'fixture Git failed' -Result @{
                ExitCode = 29; Stdout = ''; Stderr = 'fixture Git diagnostic'
            })
        }
        $failure = $null
        try { $null = Confirm-GitVersion -ManifestPath $gitMinimumPath } catch { $failure = $_ }
        $failure | Should -Not -BeNullOrEmpty
        $failure.Exception.Message | Should -Match "^Could not run 'git --version'\. Git 2\.35 or newer"
        $failure.Exception.InnerException.Message | Should -Match 'fixture Git diagnostic'
        $failure.Exception.InnerException.Data['NativeExitCode'] | Should -Be 29
        Get-BootstrapExitCode -Failure $failure | Should -Be 29
    }

    It 'reports a missing Git application' {
        Mock Get-PathApplication { $null }
        { Confirm-GitVersion -ManifestPath $gitMinimumPath } |
            Should -Throw '*Git was not found on PATH. Git 2.35 or newer*'
    }

    It 'rejects an invalid owner file with <Case>' -ForEach @(
        @{ Case = 'no data'; Content = '' },
        @{ Case = 'a missing component'; Content = '2' },
        @{ Case = 'an inline comment'; Content = '2.35 # comment' },
        @{ Case = 'a blank line'; Content = "2.35`n`n" },
        @{ Case = 'a NUL byte'; Content = "2.35`0`n" },
        @{ Case = 'two versions'; Content = "2.35`n3.0`n" }
    ) {
        [IO.File]::WriteAllText($gitMinimumPath, $Content)
        { Confirm-GitVersion -ManifestPath $gitMinimumPath } |
            Should -Throw "*Invalid Git minimum version manifest '$gitMinimumPath'.*"
    }

    It 'reports a missing owner file' {
        $missingOwnerPath = Join-Path $TestDrive 'missing-git-minimum.txt'
        { Confirm-GitVersion -ManifestPath $missingOwnerPath } |
            Should -Throw "*Invalid Git minimum version manifest '$missingOwnerPath'.*"
    }
}

Describe 'PowerShell version floor' {
    BeforeAll {
        $root = Join-Path $PSScriptRoot '../../..'
        $sites = @(
            '.chezmoiscripts/run_before_00-banner.ps1.tmpl'
            '.github/workflows/ci.yml'
            'bootstrap/windows/check.ps1'
            'bootstrap/windows/install-agent-clis.ps1'
            'bootstrap/windows/install-shell-completions.ps1'
            'bootstrap/windows/uninstall.ps1'
            'bootstrap/install.ps1'
        )
        $directiveSites = @('dot_local/bin/omd.ps1', 'bootstrap/windows/omd.ps1', 'bootstrap/windows/tests/Omd.Tests.ps1')
        $guard = '\$PSVersionTable\.PSVersion\s+-lt\s+\[version\]\s*[''"](?<floor>\d+(?:\.\d+)+)[''"]'
        $message = '\bPowerShell (?<floor>\d+(?:\.\d+)*) or later\b'
        $directive = '(?im)^[ \t]*#Requires[ \t]+-Version[ \t]+(?<floor>\d+(?:\.\d+)+)[ \t]*(?:\r?$|#)'
        $owner = [regex]::Match([IO.File]::ReadAllText((Join-Path $root $sites[0])), $guard)
        if (-not $owner.Success) { throw "Missing PowerShell version guard in '$($sites[0])'." }
        $floor = $owner.Groups['floor'].Value

        function Assert-FixturePowerShellFloor {
            param([string]$Content, [string]$Site, [switch]$RequirePair, [switch]$RequireDirective)

            $guards = [regex]::Matches($Content, $guard)
            $diagnostics = [regex]::Matches($Content, $message)
            $directives = [regex]::Matches($Content, $directive)
            if ($RequirePair -and ($guards.Count -ne 1 -or $diagnostics.Count -ne 1)) {
                throw "Expected one recognizable PowerShell guard and diagnostic in '$Site'."
            }
            if ($RequireDirective -and $directives.Count -ne 1) {
                throw "Expected one recognizable #Requires -Version directive in '$Site'."
            }
            foreach ($copy in $directives) {
                if ($copy.Groups['floor'].Value -cne $floor) {
                    throw "The #Requires -Version directive in '$Site' must require $floor."
                }
            }
            foreach ($copy in $guards) {
                if ($copy.Groups['floor'].Value -cne $floor) {
                    throw "The PowerShell guard in '$Site' must require $floor."
                }
            }
            foreach ($copy in $diagnostics) {
                if ($copy.Groups['floor'].Value -cne $floor) {
                    throw "The PowerShell diagnostic in '$Site' must name $floor."
                }
            }
        }
    }

    It 'keeps executable checks and their messages aligned with the Windows banner' {
        foreach ($site in $sites) {
            Assert-FixturePowerShellFloor -Content ([IO.File]::ReadAllText((Join-Path $root $site))) -Site $site -RequirePair
        }
        foreach ($site in $directiveSites) {
            Assert-FixturePowerShellFloor -Content ([IO.File]::ReadAllText((Join-Path $root $site))) -Site $site -RequireDirective
        }
        $directories = '.chezmoiscripts', 'bootstrap/windows', '.github/workflows', 'dot_config/oh-my-devenv/powershell'
        $paths = $directories | ForEach-Object { Join-Path $root $_ }
        foreach ($file in Get-ChildItem -LiteralPath $paths -Recurse -File -Include '*.ps1', '*.ps1.tmpl', '*.yml', '*.yaml') {
            $site = [IO.Path]::GetRelativePath($root, $file.FullName).Replace('\', '/')
            if ($site.StartsWith('bootstrap/windows/tests/', [StringComparison]::OrdinalIgnoreCase) -or
                $site -cin ($sites + $directiveSites)) {
                continue
            }
            Assert-FixturePowerShellFloor -Content ([IO.File]::ReadAllText($file.FullName)) -Site $site
        }
    }

    It 'rejects a missing required version directive' {
        $site = $directiveSites[0]
        $content = [IO.File]::ReadAllText((Join-Path $root $site))
        $mutant = [regex]::Replace($content, $directive, '')
        { Assert-FixturePowerShellFloor -Content $mutant -Site $site -RequireDirective } | Should -Throw '*#Requires -Version directive*'
    }

    It 'rejects a whole-number diagnostic that disagrees with an unchanged guard' {
        $site = 'bootstrap/windows/check.ps1'
        $content = [IO.File]::ReadAllText((Join-Path $root $site))
        $mutant = [regex]::Replace($content, $message, 'PowerShell 8 or later')
        { Assert-FixturePowerShellFloor -Content $mutant -Site $site -RequirePair } | Should -Throw '*PowerShell diagnostic*'
    }
}

Describe 'First-run backup' {
    It 'maps local paths with spaces, Unicode, and literal brackets on both drives' {
        $first = Get-BackupPath -Path 'C:/Users/é 中/[test]/.gitconfig' -RunDirectory $TestDrive
        $second = Get-BackupPath -Path 'd:\Users\é 中\[test]\.gitconfig' -RunDirectory $TestDrive
        $first | Should -BeExactly (Join-Path $TestDrive 'drives/C/Users/é 中/[test]/.gitconfig')
        $second | Should -BeExactly (Join-Path $TestDrive 'drives/D/Users/é 中/[test]/.gitconfig')
    }

    It 'rejects <path>' -ForEach @(
        @{ Path = 'C:/../escape' }
        @{ Path = 'C:/x/./file' }
        @{ Path = 'C:drive-relative' }
        @{ Path = '//server/share/config' }
        @{ Path = '\\?\C:\users\config' }
        @{ Path = 'C:/x/aux.txt' }
        @{ Path = 'C:/x/file:stream' }
        @{ Path = 'C:/x//file' }
    ) {
        { Get-BackupPath -Path $path -RunDirectory $TestDrive } | Should -Throw
    }

    It 'copies literal regular files and preserves their last-write time' {
        $source = Join-Path $TestDrive '[source].txt'
        $destination = Join-Path $TestDrive 'new/[copy].txt'
        [IO.File]::WriteAllText($source, 'original')
        [IO.File]::SetLastWriteTimeUtc($source, [datetime]'2020-08-13T12:00:00Z')
        Copy-VerifiedFile -Source $source -Destination $destination
        [IO.File]::ReadAllText($destination) | Should -BeExactly 'original'
        [IO.File]::GetLastWriteTimeUtc($destination) | Should -Be ([IO.File]::GetLastWriteTimeUtc($source))
        { Copy-VerifiedFile -Source $source -Destination $destination } | Should -Throw '*already exists*'
    }

    It 'fails when the backup directory cannot be written' {
        $source = Join-Path $TestDrive 'existing-file'
        [IO.File]::WriteAllText($source, 'original')
        { Copy-VerifiedFile -Source $source -Destination (Join-Path $source 'child') } |
            Should -Throw '*Could not back up*'
    }

    It 'propagates metadata access failures instead of skipping the file' {
        Mock Get-FileAttribute { throw [UnauthorizedAccessException]::new('Fixture denied read') }
        { Backup-ExistingFile -Paths @('C:/existing') -BackupRoot $TestDrive } |
            Should -Throw '*Fixture denied read*'
    }

    It 'rejects a junction at or above the backup root before copying' -Skip:(-not $IsWindows) {
        $source = Join-Path $TestDrive 'backup-source'
        [IO.File]::WriteAllText($source, 'original')
        $outside = [IO.Directory]::CreateDirectory((Join-Path $TestDrive 'backup-target')).FullName
        $link = Join-Path $TestDrive 'backup-link'
        $null = New-Item -ItemType Junction -Path $link -Target $outside
        try {
            foreach ($root in @($link, (Join-Path $link 'nested'))) {
                { Backup-ExistingFile -Paths @($source) -BackupRoot $root } |
                    Should -Throw "*non-linked directory at '$link'*Move it aside*"
            }
            [IO.Directory]::GetFileSystemEntries($outside).Length | Should -Be 0
            [IO.File]::ReadAllText($source) | Should -BeExactly 'original'
        } finally { [IO.Directory]::Delete($link) }
    }

    It 'allocates a distinct run directory for each backup' -Skip:(-not $IsWindows) {
        $root = Join-Path $TestDrive 'backups [literal]'
        $first = New-BackupRun -BackupRoot $root
        $second = New-BackupRun -BackupRoot $root
        $first | Should -Not -Be $second
        [IO.Directory]::Exists($first) | Should -BeTrue
        [IO.Directory]::Exists($second) | Should -BeTrue
    }

    It 'rejects a run directory collision' -Skip:(-not $IsWindows) {
        $date = Get-Date -AsUTC
        $guid = New-Guid
        Mock Get-Date { $date }
        Mock New-Guid { $guid }
        $root = Join-Path $TestDrive 'collision'
        $null = New-BackupRun -BackupRoot $root
        { New-BackupRun -BackupRoot $root } | Should -Throw
        $source = Join-Path $TestDrive 'collision-source'
        [IO.File]::WriteAllText($source, 'original')
        { Backup-ExistingFile -Paths @($source) -BackupRoot $root } | Should -Throw '*Could not publish first-run snapshot*'
        [IO.Directory]::GetDirectories($root).Length | Should -Be 1
        [IO.Directory]::GetFileSystemEntries([IO.Directory]::GetDirectories($root)[0]).Length | Should -Be 0
    }

    It 'warns about failed cleanup without replacing the copy error' -Skip:(-not $IsWindows) {
        $source = Join-Path $TestDrive 'cleanup-source'
        [IO.File]::WriteAllText($source, 'original')
        $fixtureStaging = [IO.Directory]::CreateDirectory((Join-Path $TestDrive 'cleanup-staging')).FullName
        Mock New-BackupRun { $fixtureStaging }
        Mock Copy-VerifiedFile {
            # Simulate staging disappearing before the cleanup attempt.
            [IO.Directory]::Delete($fixtureStaging)
            throw 'Fixture copy failure'
        }
        Mock Write-Warning {}
        { Backup-ExistingFile -Paths @($source) -BackupRoot $TestDrive } | Should -Throw '*Fixture copy failure*'
        Should -Invoke Write-Warning -Times 1 -Exactly -ParameterFilter { $Message.Contains($fixtureStaging) }
        [IO.File]::ReadAllText($source) | Should -BeExactly 'original'
    }

    It 'removes the entire staging directory when a second copy fails' -Skip:(-not $IsWindows) {
        $root = Join-Path $TestDrive 'failed-backup'
        $first = Join-Path $TestDrive 'first-original'
        $second = Join-Path $TestDrive 'second-original'
        [IO.File]::WriteAllText($first, 'first')
        [IO.File]::WriteAllText($second, 'second')
        Mock Copy-Item { [IO.File]::Copy($LiteralPath, $Destination) }
        Mock Copy-Item { throw 'Second copy failed' } -ParameterFilter { $LiteralPath -eq $second }
        { Backup-ExistingFile -Paths @($first, $second) -BackupRoot $root } |
            Should -Throw '*Second copy failed*'
        [IO.Directory]::GetFileSystemEntries($root).Length | Should -Be 0
        [IO.File]::ReadAllText($first) | Should -BeExactly 'first'
        [IO.File]::ReadAllText($second) | Should -BeExactly 'second'
    }

    It 'copies a file link, skips a dangling link, and rejects a directory link' -Skip:(-not $IsWindows) {
        $real = Join-Path $TestDrive 'file'
        $link = Join-Path $TestDrive '[link]'
        $dangling = Join-Path $TestDrive 'dangling'
        $directoryLink = Join-Path $TestDrive 'directory-link'
        $root = Join-Path $TestDrive 'backups'
        [IO.File]::WriteAllText($real, 'target')
        $null = [IO.File]::CreateSymbolicLink($link, $real)
        $null = [IO.File]::CreateSymbolicLink($dangling, (Join-Path $TestDrive 'missing'))
        $empty = [IO.Directory]::CreateTempSubdirectory('oh-my-devenv-link-target-').FullName
        try {
            $null = [IO.Directory]::CreateSymbolicLink($directoryLink, $empty)
            Backup-ExistingFile -Paths @($link, $dangling) -BackupRoot $root
            $run = Get-ChildItem -LiteralPath $root -Directory
            $copy = Get-BackupPath -Path $link -RunDirectory $run.FullName
            [IO.File]::ReadAllText($copy) | Should -BeExactly 'target'
            [IO.FileInfo]::new($copy).LinkTarget | Should -BeNullOrEmpty
            (Get-BackupPath -Path $dangling -RunDirectory $run.FullName) | Should -Not -Exist
            { Backup-ExistingFile -Paths @($directoryLink) -BackupRoot $root } | Should -Throw '*found a directory*'
        } finally {
            if ([IO.Directory]::Exists($directoryLink)) {
                [IO.Directory]::Delete($directoryLink)
            }
            [IO.Directory]::Delete($empty)
        }
    }

    It 'does not create a run directory without existing files' -Skip:(-not $IsWindows) {
        $root = Join-Path $TestDrive 'empty-backups'
        Backup-ExistingFile -Paths @() -BackupRoot $root
        Backup-ExistingFile -Paths @((Join-Path $TestDrive 'missing')) -BackupRoot $root
        $root | Should -Not -Exist
    }

    It 'accepts a non-link reparse point file and still rejects a non-link reparse point directory' {
        $placeholderFile = Join-Path $TestDrive 'cloud-profile.ps1'
        $placeholderDir = Join-Path $TestDrive 'cloud-dir'
        $linkToPlaceholder = Join-Path $TestDrive 'link-to-cloud-profile.ps1'
        [IO.File]::WriteAllText($placeholderFile, '# cloud placeholder')
        [void][IO.Directory]::CreateDirectory($placeholderDir)
        $null = [IO.File]::CreateSymbolicLink($linkToPlaceholder, $placeholderFile)
        Mock Get-FileAttribute {
            if ($Path -eq $placeholderFile) {
                return [IO.FileAttributes]::Archive -bor [IO.FileAttributes]::ReparsePoint
            }
            if ($Path -eq $placeholderDir) {
                return [IO.FileAttributes]::Directory -bor [IO.FileAttributes]::ReparsePoint
            }
            try { [IO.File]::GetAttributes($Path) }
            catch [IO.FileNotFoundException], [IO.DirectoryNotFoundException] { $null }
        }

        $resolved = Resolve-ProfileFile -ProfilePath $placeholderFile -Destination $TestDrive
        $resolved.FullName | Should -BeExactly ([IO.FileInfo]::new($placeholderFile).FullName)
        $resolvedLink = Resolve-ProfileFile -ProfilePath $linkToPlaceholder -Destination $TestDrive
        $resolvedLink.FullName | Should -BeExactly ([IO.FileInfo]::new($placeholderFile).FullName)
        { Resolve-RegularFile -Path $placeholderDir } | Should -Throw '*found a directory*'
    }
}

Describe 'Application and SSH diagnostics' {
    It 'uses the first application on PATH and executes it' {
        $first = [IO.Directory]::CreateDirectory((Join-Path $TestDrive 'first')).FullName
        $second = [IO.Directory]::CreateDirectory((Join-Path $TestDrive 'second')).FullName
        $name = 'oh-my-devenv-test-command'
        if ($IsWindows) {
            $firstFile = Join-Path $first "$name.exe"
            $secondFile = Join-Path $second "$name.exe"
            $system = Join-Path $env:WINDIR 'System32'
            [IO.File]::Copy((Join-Path $system 'cmd.exe'), $firstFile)
            [IO.File]::Copy((Join-Path $system 'whoami.exe'), $secondFile)
            $arguments = @('/d', '/c', 'echo first')
        } else {
            $firstFile = Join-Path $first $name
            $secondFile = Join-Path $second $name
            [IO.File]::WriteAllText($firstFile, "#!/bin/sh`necho first`n")
            [IO.File]::WriteAllText($secondFile, "#!/bin/sh`necho second`n")
            $mode = [IO.UnixFileMode]::UserRead -bor [IO.UnixFileMode]::UserExecute
            [IO.File]::SetUnixFileMode($firstFile, $mode)
            [IO.File]::SetUnixFileMode($secondFile, $mode)
            $arguments = @('test')
        }
        $originalPath = $env:PATH
        try {
            $env:PATH = ($first, $second, $originalPath) -join [IO.Path]::PathSeparator
            (Get-PathApplication -Name $name).Source | Should -BeExactly $firstFile
            $result = Invoke-NativeCommand -Executable (Get-PathApplication -Name $name).Source -Arguments $arguments
            $result.Stdout.Trim() | Should -BeExactly 'first'
            $env:PATH = ($second, $first, $originalPath) -join [IO.Path]::PathSeparator
            (Get-PathApplication -Name $name).Source | Should -BeExactly $secondFile
        } finally {
            $env:PATH = $originalPath
        }
    }

    It 'matches the doubled-backslash diagnostic and rejects another user path' {
        $diagnostic = 'debug1: Reading configuration data c:\\USERS\\Alice/.ssh/config'
        Test-SshConfigRead -Diagnostic $diagnostic -Path 'C:/Users/alice/.ssh/config' | Should -BeTrue
        Test-SshConfigRead -Diagnostic $diagnostic -Path 'C:/Users/other/.ssh/config' | Should -BeFalse
    }
}

Describe 'Uninstall platform boundary' {
    It 'rejects Unix before trying to list targets' -Skip:$IsWindows {
        $uninstall = Join-Path $helpers 'uninstall.ps1'
        $result = Invoke-NativeCommand -Executable (Join-Path $PSHOME 'pwsh') -Arguments @(
            '-NoProfile', '-File', $uninstall, '-Apply', '-Destination', $TestDrive
        ) -AllowFailure -TimeoutSeconds 30
        $result.ExitCode | Should -Be 1
        $result.Stderr | Should -Match 'requires a Windows host'
    }
}

Describe 'Verified profile replacement' {
    It 'preserves an edit made after the profile was read' {
        $path = Join-Path $TestDrive 'edited.ps1'
        $backup = Join-Path $TestDrive 'edited-backup.ps1'
        [IO.File]::WriteAllText($path, 'concurrent edit')
        $original = [Text.Encoding]::UTF8.GetBytes('original')
        $replacement = [Text.Encoding]::UTF8.GetBytes('replacement')
        { Write-ProfileReplacement -Path $path -Original $original -Bytes $replacement -BackupPath $backup } |
            Should -Throw '*original profile changed*'
        [IO.File]::ReadAllText($path) | Should -BeExactly 'concurrent edit'
        @(Get-ChildItem -LiteralPath $TestDrive -Filter '.oh-my-devenv-*.tmp' -Force).Count | Should -Be 0
    }

    It 'leaves the profile intact when staging cannot create the sibling file' {
        $path = Join-Path $TestDrive 'locked.ps1'
        $backup = Join-Path $TestDrive 'locked-backup.ps1'
        [IO.File]::WriteAllText($path, 'original')
        $original = [IO.File]::ReadAllBytes($path)
        $replacement = [Text.Encoding]::UTF8.GetBytes('replacement')
        $guid = New-Guid
        Mock New-Guid { $guid }
        $stagingPath = Join-Path $TestDrive ".oh-my-devenv-$guid.tmp"
        [IO.File]::WriteAllText($stagingPath, 'occupied')
        { Write-ProfileReplacement -Path $path -Original $original -Bytes $replacement -BackupPath $backup } |
            Should -Throw
        [IO.File]::ReadAllText($path) | Should -BeExactly 'original'
        [IO.File]::ReadAllText($stagingPath) | Should -BeExactly 'occupied'
    }

    It 'retains the staged profile and reports recovery paths if replacement fails' -Skip:(-not $IsWindows) {
        $path = Join-Path $TestDrive 'replace-failure.ps1'
        $backup = Join-Path $TestDrive 'replace-failure-backup.ps1'
        $original = [Text.Encoding]::UTF8.GetBytes('original')
        $replacement = [Text.Encoding]::UTF8.GetBytes('replacement')
        [IO.File]::WriteAllBytes($path, $original)
        [IO.File]::WriteAllBytes($backup, $original)
        $guid = New-Guid
        Mock New-Guid { $guid }
        $staged = Join-Path $TestDrive ".oh-my-devenv-$guid.tmp"

        # Let the verification read the profile but deny the delete access File.Replace needs.
        $reader = [IO.File]::Open($path, 'Open', 'Read', 'Read')
        try {
            { Write-ProfileReplacement -Path $path -Original $original -Bytes $replacement -BackupPath $backup } |
                Should -Throw "*profile '$path'. Staged profile: '$staged'. Pre-uninstall backup: '$backup'.*"
        } finally {
            $reader.Dispose()
        }
        [IO.File]::ReadAllText($staged) | Should -BeExactly 'replacement'
        [IO.File]::ReadAllText($backup) | Should -BeExactly 'original'
    }
}

Describe 'Go binary directory' {
    It 'parses the first Windows Go workspace in <PathList>' -ForEach @(
        @{ PathList = '"C:\Go Work";D:\Other'; Expected = 'C:\Go Work' }
        @{ PathList = '"C:\Go;Work";D:\Other'; Expected = 'C:\Go;Work' }
        @{ PathList = 'C:\Go;D:\Other'; Expected = 'C:\Go' }
        @{ PathList = 'C:\Go'; Expected = 'C:\Go' }
        @{ PathList = ';D:\Other'; Expected = '' }
        @{ PathList = '"";D:\Other'; Expected = '' }
    ) {
        Get-FirstGoWorkspace -PathList $PathList | Should -BeExactly $Expected
    }

    It 'reads profile stack data and adds the Go path only when enabled' -ForEach @(
        @{ Text = "true`n"; Enabled = $true }
        @{ Text = "false`r`n"; Enabled = $false }
    ) {
        $stackPath = Join-Path $TestDrive 'stack-go.txt'
        [IO.File]::WriteAllText($stackPath, $Text)
        $go = Read-ManagedGoStack -Path $stackPath
        $go | Should -Be $Enabled
        $originalGoBin = $env:GOBIN
        try {
            $env:GOBIN = Join-Path $TestDrive 'go-bin'
            $entries = @(Get-ManagedProfilePathEntry -Go:$go)
            $coreEntries = @(Get-ManagedProfilePathEntry)
            $entries.Count | Should -Be ($coreEntries.Count + [int]$Enabled)
            ($env:GOBIN -in $entries) | Should -Be $Enabled
        } finally {
            $env:GOBIN = $originalGoBin
        }
    }

    It 'rejects missing or malformed profile stack data' {
        $stackPath = Join-Path $TestDrive 'malformed-stack-go.txt'
        { Read-ManagedGoStack -Path $stackPath } | Should -Throw '*Run chezmoi apply*'
        foreach ($invalid in @('', 'TRUE', '0', ' true', "true`nfalse")) {
            [IO.File]::WriteAllText($stackPath, $invalid)
            { Read-ManagedGoStack -Path $stackPath } | Should -Throw '*Run chezmoi apply*'
        }
    }

    It 'uses the quoted first Windows GOPATH entry and skips an empty first entry' {
        $first = Join-Path $TestDrive 'first Go workspace'
        $second = Join-Path $TestDrive 'second Go workspace'
        $originalGoPath = $env:GOPATH
        $originalGoBin = $env:GOBIN
        try {
            $env:GOPATH = '"{0}";{1}' -f $first, $second
            $env:GOBIN = $null
            Get-DefaultGoBin | Should -BeExactly (Join-Path $first 'bin')
            $env:GOPATH = ";$second"
            Get-DefaultGoBin | Should -BeNullOrEmpty
        } finally {
            $env:GOPATH = $originalGoPath
            $env:GOBIN = $originalGoBin
        }
    }
}

Describe 'Get-PoshProbeFailureMessage' {
    BeforeEach {
        $expected = Join-Path $TestDrive 'managed.omp.json'
        $selectedSource = Join-Path $TestDrive 'selected Oh My Posh.EXE'
        [IO.File]::WriteAllBytes($selectedSource, [byte[]]::new(0))
    }

    It 'reports a wrong theme without querying the version' {
        Mock Invoke-NativeCommand { throw 'Unexpected native command.' }
        $actual = Join-Path $TestDrive 'alternate.omp.json'
        $message = Get-PoshProbeFailureMessage -ExpectedPoshConfig $expected -ActualPoshConfig $actual -ResolvedPoshSource $selectedSource
        $message | Should -BeExactly ("Oh My Posh did not load the managed theme.`n" +
            "Expected '$expected', got '$actual'. Check the managed theme and profile, then run chezmoi apply.")
        Should -Invoke Invoke-NativeCommand -Times 0 -Exactly
    }

    It 'omits executable details when init did not capture a source' {
        Mock Invoke-NativeCommand { throw 'Unexpected native command.' }
        $message = Get-PoshProbeFailureMessage -ExpectedPoshConfig $expected
        $message | Should -Match ([regex]::Escape("Expected '$expected'."))
        $message | Should -Not -Match 'Init executable'
        ($message -split '\n') | Should -Contain "Init did not run. If no startup warning appears and 'Get-Command oh-my-posh' finds nothing, oh-my-posh is not on the Machine or User PATH: install it or rerun 'chezmoi apply'."
        $message | Should -Match 'CURSOR_AGENT'
        Should -Invoke Invoke-NativeCommand -Times 0 -Exactly
    }

    It 'reports observed version <ExpectedVersion> and gives recovery guidance' -ForEach @(
        @{ ExpectedVersion = '29.22.0' }
        @{ ExpectedVersion = '33.4.4' }
    ) {
        Mock Invoke-NativeCommand { @{ Stdout = " $ExpectedVersion`r`n"; Stderr = 'private version stderr'; ExitCode = 0 } }
        $message = Get-PoshProbeFailureMessage -ExpectedPoshConfig $expected -ResolvedPoshSource $selectedSource
        $message | Should -Match ([regex]::Escape("Init executable '$selectedSource' (version $ExpectedVersion)."))
        $message | Should -Match 'v29\.22\.1'
        $message | Should -Match 'Get-Command oh-my-posh -All -CommandType Application'
        $message | Should -Match ([regex]::Escape('"winget upgrade --id ''<package-id>'' --exact"'))
        $message | Should -Match 'omd check'
        $message | Should -Not -Match 'outdated|private version stderr'
        Should -Invoke Invoke-NativeCommand -Times 1 -Exactly -ParameterFilter {
            $Executable -ceq $selectedSource -and ($Arguments -join ' ') -ceq '--version' -and
                $CloseStandardInput -and $AllowFailure -and $TimeoutSeconds -eq 3
        }
    }

    It 'reports version unavailable for <Case>' -ForEach @(
        @{ Case = 'a launch exception'; Failure = [ComponentModel.Win32Exception]::new('private launch error'); ExitCode = 0; Output = '' }
        @{ Case = 'a timeout'; Failure = 'private timeout error'; ExitCode = 0; Output = '' }
        @{ Case = 'a failed exit'; Failure = $null; ExitCode = 1; Output = '33.4.4' }
        @{ Case = 'multiline output'; Failure = $null; ExitCode = 0; Output = "33.4.4`nprivate output" }
        @{ Case = 'empty output'; Failure = $null; ExitCode = 0; Output = "`r`n" }
        @{ Case = 'garbage output'; Failure = $null; ExitCode = 0; Output = 'private output' }
        @{ Case = 'a control character'; Failure = $null; ExitCode = 0; Output = "33.4.`t4" }
        @{ Case = 'oversized output'; Failure = $null; ExitCode = 0; Output = ('33.4.4-' + 'x' * 58) }
    ) {
        Mock Invoke-NativeCommand {
            if ($Failure) { throw $Failure }
            @{ Stdout = $Output; Stderr = 'private version stderr'; ExitCode = $ExitCode }
        }
        $message = Get-PoshProbeFailureMessage -ExpectedPoshConfig $expected -ResolvedPoshSource $selectedSource
        $message | Should -Match ([regex]::Escape("Init executable '$selectedSource' (version unavailable)."))
        $message | Should -Not -Match 'outdated|private (?:launch|timeout|output|version)'
        Should -Invoke Invoke-NativeCommand -Times 1 -Exactly
    }

    It 'reports version unavailable without running <Kind> sources' -ForEach @(
        @{ Kind = 'script'; FileName = 'fixture.ps1'; Rooted = $true; Exists = $true }
        @{ Kind = 'relative'; FileName = 'fixture.exe'; Rooted = $false; Exists = $false }
        @{ Kind = 'missing'; FileName = 'missing.exe'; Rooted = $true; Exists = $false }
    ) {
        Mock Invoke-NativeCommand { throw 'Unexpected native command.' }
        $source = if ($Rooted) { Join-Path $TestDrive $FileName } else { $FileName }
        if ($Exists) { [IO.File]::WriteAllText($source, '') }
        $message = Get-PoshProbeFailureMessage -ExpectedPoshConfig $expected -ResolvedPoshSource $source
        $message | Should -Match ([regex]::Escape("Init executable '$source' (version unavailable)."))
        Should -Invoke Invoke-NativeCommand -Times 0 -Exactly
    }
}

Describe 'Fresh profile probe' {
    Context 'Oh My Posh startup failures' -Skip:(-not $IsWindows) {
        BeforeAll {
            $source = Join-Path $PSScriptRoot '../../../dot_config/oh-my-devenv/powershell'
            $destination = Join-Path $TestDrive 'broken prompt'
            $directory = [IO.Directory]::CreateDirectory((Join-Path $destination '.config/oh-my-devenv/powershell')).FullName
            foreach ($file in @('profile.ps1', 'environment.ps1', 'init-cache.ps1', 'completions.ps1', 'overlay-audit.ps1', (Get-ManagedPoshThemeName))) {
                [IO.File]::Copy((Join-Path $source $file), (Join-Path $directory $file))
            }
            $body = Join-Path $directory 'profile.ps1'
            $managedTheme = Join-Path $directory (Get-ManagedPoshThemeName)
            $localData = Join-Path $destination 'local data'
            $broken = Join-Path $directory 'oh-my-posh.exe'
            $scriptSource = Join-Path $directory 'oh-my-posh.ps1'
            [IO.File]::WriteAllBytes($broken, [byte[]]::new(0))
            [IO.File]::WriteAllText((Join-Path $directory 'stack-go.txt'), 'false')
            [IO.File]::AppendAllText((Join-Path $directory 'environment.ps1'), @'

function Get-PathApplication {
    param([string]$Name, [switch]$Optional)
    switch ($Name) {
        'oh-my-posh' {
            $tool = if ($env:PROFILE_FIXTURE_POSH_FAILURE -eq 'launch') { 'oh-my-posh.exe' } else { 'oh-my-posh.ps1' }
            @{ Source = Join-Path $PSScriptRoot $tool }
        }
        'zoxide' { if ($env:PROFILE_FIXTURE_NO_PROMPT -ne '1') { @{ Source = Join-Path $PSScriptRoot 'zoxide.ps1' } } }
    }
}
'@)
            [IO.File]::WriteAllText($scriptSource, @'
$global:LASTEXITCODE = 0
$global:fixturePoshCalls = 1 + [int](Get-Variable -Name fixturePoshCalls -Scope Global -ValueOnly -ErrorAction Ignore)
if ($env:PROFILE_FIXTURE_POSH_FAILURE -eq 'empty') { return }
if ($env:PROFILE_FIXTURE_POSH_FAILURE -eq 'early') { 'Write-Error "fixture activation failed"' }
if ($env:PROFILE_FIXTURE_POSH_FAILURE -ne 'missing-session') { '$env:POSH_SESSION_ID = "fixture"' }
if ($env:PROFILE_FIXTURE_POSH_FAILURE -ne 'missing-config') {
    $theme = [Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent($args[-1])
    "`$env:POSH_CONFIG = '$theme'"
}
if ($env:PROFILE_FIXTURE_POSH_FAILURE -eq 'deleted') {
    'Remove-Item -LiteralPath Function:\prompt'
} else {
    'function prompt { "partial prompt" }'
    if ($env:PROFILE_FIXTURE_POSH_FAILURE -in 'early', 'late') { 'throw "late fixture failure"' }
}
'@)
            [IO.File]::WriteAllText((Join-Path $directory 'profile.local.ps1'), '$env:PATH = "fixture-overlay-bin"')
            [IO.File]::WriteAllText((Join-Path $directory 'zoxide.ps1'), @'
$global:LASTEXITCODE = 0
'$fixtureZoxidePrompt = $Function:prompt'
'function prompt { "zoxide[$(& $fixtureZoxidePrompt)]" }'
'@)
        }

        It 'preserves prompt and session state and finishes the profile after <Failure> failure with prior prompt=<HadPrompt>' -ForEach @(
            @{ Failure = 'launch'; HadPrompt = $true; InheritedTheme = 'other' }
            @{ Failure = 'empty'; HadPrompt = $true; InheritedTheme = 'other' }
            @{ Failure = 'early'; HadPrompt = $true; InheritedTheme = 'other' }
            @{ Failure = 'late'; HadPrompt = $true; InheritedTheme = 'other' }
            @{ Failure = 'late'; HadPrompt = $false; InheritedTheme = 'absent' }
            @{ Failure = 'deleted'; HadPrompt = $true; InheritedTheme = 'other' }
            @{ Failure = 'missing-config'; HadPrompt = $true; InheritedTheme = 'other' }
            @{ Failure = 'missing-config'; HadPrompt = $true; InheritedTheme = 'managed' }
            @{ Failure = 'missing-config'; HadPrompt = $false; InheritedTheme = 'absent' }
            @{ Failure = 'missing-session'; HadPrompt = $true; InheritedTheme = 'managed' }
        ) {
            $previousTheme = switch ($InheritedTheme) {
                'other' { 'previous-theme' }
                'managed' { $managedTheme }
            }
            $command = {
                Set-StrictMode -Version Latest
                $ErrorActionPreference = 'Continue'
                Set-Variable -Name fixturePoshCalls -Scope Global -Value 0
                Set-Variable -Name ohMyDevenvProbePoshSource -Scope Global -Value 'stale-source.exe'
                if ($env:PROFILE_FIXTURE_NO_PROMPT -eq '1') { Remove-Item -LiteralPath 'Function:\prompt' }
                else { function prompt { 'prior' } }
                . $env:FIXTURE_PROFILE
                $hasPrompt = Test-Path -LiteralPath 'Function:\prompt'
                @{
                    Config = $env:OH_MY_DEVENV_POSH_CONFIG
                    Loaded = $env:OH_MY_DEVENV_PROFILE_LOADED
                    Completions = $env:OH_MY_DEVENV_COMPLETIONS_LOADED
                    Path = $env:PATH
                    HasPrompt = $hasPrompt
                    Prompt = if ($hasPrompt) { prompt }
                    Session = $env:POSH_SESSION_ID
                    Theme = $env:POSH_CONFIG
                    PoshCalls = Get-Variable -Name fixturePoshCalls -Scope Global -ValueOnly
                    Source = Get-Variable -Name ohMyDevenvProbePoshSource -Scope Global -ValueOnly -ErrorAction Ignore
                    ErrorAction = $ErrorActionPreference.ToString()
                } | ConvertTo-Json -Compress
            }
            $result = Invoke-NativeCommand -Executable (Join-Path $PSHOME 'pwsh.exe') -Arguments @('-NoProfile', '-Command', $command.ToString()) -Environment @{
                FIXTURE_PROFILE = $body
                PROFILE_FIXTURE_POSH_FAILURE = $Failure
                PROFILE_FIXTURE_NO_PROMPT = if (-not $HadPrompt) { '1' }
                POSH_SESSION_ID = if ($HadPrompt) { 'previous-session' }
                POSH_CONFIG = $previousTheme
                OH_MY_DEVENV_PROBE_PROMPT = '1'
                OH_MY_DEVENV_PROBE_COMPLETION_LOCAL_DATA = $localData
                OH_MY_DEVENV_POSH_CONFIG = 'inherited-theme'
                OH_MY_DEVENV_PROFILE_LOADED = $null
                OH_MY_DEVENV_COMPLETIONS_LOADED = $null
            }
            $result.Stderr | Should -BeNullOrEmpty
            $reason = switch ($Failure) {
                'launch' { "Could not start '$broken': " }
                'empty' { 'Oh My Posh returned an empty init script.' }
                'early' { 'fixture activation failed' }
                'late' { 'late fixture failure' }
                'deleted' { 'Oh My Posh did not set the session, theme, or prompt.' }
                'missing-session' { 'Oh My Posh did not set the session, theme, or prompt.' }
                'missing-config' { 'Oh My Posh init did not set POSH_CONFIG. Run omd check.' }
            }
            $result.Stdout | Should -Match ([regex]::Escape("WARNING: Skipped Oh My Posh initialization. $reason"))
            $result.Stdout | Should -Not -Match 'StandardOutputEncoding'
            $state = ConvertFrom-Json -InputObject ($result.Stdout.TrimEnd() -split '\r?\n')[-1]
            $state.Config | Should -Be $null
            $state.Loaded | Should -BeExactly '1'
            $state.Completions | Should -BeExactly '1'
            $state.Path | Should -BeExactly ((@(Get-ManagedProfilePathEntry) + 'fixture-overlay-bin') -join ';')
            $state.HasPrompt | Should -Be $HadPrompt
            if ($Failure -eq 'launch') {
                $state.Source | Should -Be $null
                $state.PoshCalls | Should -Be 0
            } else {
                $state.Source | Should -BeExactly $scriptSource
                $state.PoshCalls | Should -Be 1
            }
            if ($HadPrompt) {
                $state.Prompt | Should -BeExactly 'zoxide[prior]'
                $state.Session | Should -BeExactly 'previous-session'
                $state.Theme | Should -BeExactly $previousTheme
            } else {
                $state.Session | Should -Be $null
                $state.Theme | Should -Be $null
            }
            $state.ErrorAction | Should -BeExactly 'Continue'
        }

        It 'reports the probe exit code, missing theme, and <Mode> warning to the checker' -ForEach @(
            @{ Mode = 'launch' }
            @{ Mode = 'deleted' }
            @{ Mode = 'missing-config' }
        ) {
            $previousMode = $env:PROFILE_FIXTURE_POSH_FAILURE
            $failure = try {
                $env:PROFILE_FIXTURE_POSH_FAILURE = $Mode
                Confirm-ManagedProfile -ProfilePath $body -Destination $destination -CompletionLocalData $localData
            } catch {
                $_
            } finally { $env:PROFILE_FIXTURE_POSH_FAILURE = $previousMode }
            $failure.Exception.InnerException.Data['NativeExitCode'] | Should -Be 1
            $failure.Exception.Message | Should -Match 'Oh My Posh did not load the managed theme'
            $reason = switch ($Mode) {
                'launch' { [regex]::Escape("Could not start '$broken': ") + '\S' }
                'deleted' { [regex]::Escape('Oh My Posh did not set the session, theme, or prompt.') }
                'missing-config' { [regex]::Escape('Oh My Posh init did not set POSH_CONFIG. Run omd check.') }
            }
            $failure.Exception.Message | Should -Match ([regex]::Escape('WARNING: Skipped Oh My Posh initialization. ') + $reason)
            $normalizedMessage = ($failure.Exception.Message -replace '\x1b\[[0-9;]*[A-Za-z]', '') -replace '\s*\r?\n\s*\|\s*', ' '
            $normalizedMessage | Should -Match 'v29\.22\.1'
            $normalizedMessage | Should -Match 'Get-Command oh-my-posh -All -CommandType Application'
            $normalizedMessage | Should -Match ([regex]::Escape('"winget upgrade --id ''<package-id>'' --exact"'))
            if ($Mode -eq 'launch') {
                $normalizedMessage | Should -Not -Match 'Init executable'
            } else {
                $normalizedMessage | Should -Match ([regex]::Escape("Init executable '$scriptSource' (version unavailable)."))
            }
            $failure.Exception.Message | Should -Not -Match 'StandardOutputEncoding'
        }

        It 'runs init once and avoids a probe variable in interactive <Mode> startup' -ForEach @(
            @{ Mode = 'success'; ExpectedWarning = $null }
            @{ Mode = 'missing-config'; ExpectedWarning = 'Oh My Posh init did not set POSH_CONFIG. Run omd check.' }
        ) {
            # Simulate an interactive console in the redirected child. Keep cache and overlay access in the fixture.
            $profileText = [IO.File]::ReadAllText($body)
            $consoleCheck = '(-not [Console]::IsInputRedirected -and -not [Console]::IsOutputRedirected)'
            $localDataLookup = "[Environment]::GetFolderPath('LocalApplicationData')"
            $profileText.Contains($consoleCheck) | Should -BeTrue
            $profileText.Contains($localDataLookup) | Should -BeTrue
            $interactiveBody = Join-Path $directory 'interactive-profile.ps1'
            [IO.File]::WriteAllText($interactiveBody, $profileText.Replace($consoleCheck, '$true').
                Replace($localDataLookup, '$env:OH_MY_DEVENV_PROBE_COMPLETION_LOCAL_DATA'))
            $command = {
                Set-StrictMode -Version Latest
                $ErrorActionPreference = 'Stop'
                Set-Variable -Name fixturePoshCalls -Scope Global -Value 0
                . $env:FIXTURE_PROFILE
                @{
                    ProbeSourceExists = [bool](Get-Variable -Name ohMyDevenvProbePoshSource -Scope Global -ErrorAction Ignore)
                    PoshCalls = Get-Variable -Name fixturePoshCalls -Scope Global -ValueOnly
                    Config = $env:OH_MY_DEVENV_POSH_CONFIG
                } | ConvertTo-Json -Compress
            }
            $result = Invoke-NativeCommand -Executable (Join-Path $PSHOME 'pwsh.exe') -Arguments @('-NoProfile', '-Command', $command.ToString()) -Environment @{
                FIXTURE_PROFILE = $interactiveBody
                PROFILE_FIXTURE_POSH_FAILURE = $Mode
                PROFILE_FIXTURE_NO_PROMPT = $null
                OH_MY_DEVENV_PROBE_PROMPT = $null
                OH_MY_DEVENV_PROBE_COMPLETION_LOCAL_DATA = $localData
                POSH_SESSION_ID = $null
                POSH_CONFIG = $null
            }
            $result.Stderr | Should -BeNullOrEmpty
            $state = ConvertFrom-Json -InputObject ($result.Stdout.TrimEnd() -split '\r?\n')[-1]
            $state.ProbeSourceExists | Should -BeFalse
            $state.PoshCalls | Should -Be 1
            if ($ExpectedWarning) {
                $result.Stdout | Should -Match ([regex]::Escape("WARNING: Skipped Oh My Posh initialization. $ExpectedWarning"))
                $state.Config | Should -BeNullOrEmpty
            } else {
                $result.Stdout | Should -Not -Match 'Skipped Oh My Posh initialization'
                $state.Config | Should -BeExactly $managedTheme
            }
        }
    }

    It 'checks secrets startup with test load <Load>, probe <Probe>, and broad write grant <Unsafe>' -ForEach @(
        @{ Load = '1'; Probe = $null; Unsafe = $false; Expected = 'loaded' }
        @{ Load = '1'; Probe = '1'; Unsafe = $false; Expected = 'skipped' }
        @{ Load = $null; Probe = $null; Unsafe = $false; Expected = 'skipped' }
        if ($IsWindows) { @{ Load = '1'; Probe = $null; Unsafe = $true; Expected = 'skipped' } }
    ) {
        $source = Join-Path $PSScriptRoot '../../../dot_config/oh-my-devenv/powershell'
        $directory = [IO.Directory]::CreateDirectory((Join-Path $TestDrive 'secrets-startup')).FullName
        foreach ($file in 'profile.ps1', 'completions.ps1', 'overlay-audit.ps1') {
            [IO.File]::Copy((Join-Path $source $file), (Join-Path $directory $file), $true)
        }
        [IO.File]::WriteAllText((Join-Path $directory 'environment.ps1'), @'
function Read-ManagedGoStack { param([string]$Path) $false }
function Get-ManagedProfilePathEntry { param([switch]$Go) }
function ConvertTo-PathKey { param([string]$Path) $Path.ToUpperInvariant() }
function Get-PathApplication { param([string]$Name, [switch]$Optional) }
'@)
        $secretsPath = Join-Path $directory 'secrets.local.ps1'
        [IO.File]::WriteAllText($secretsPath, '$env:FIXTURE_SECRETS = ''loaded''')
        [IO.File]::WriteAllText((Join-Path $directory 'profile.local.ps1'), '[Console]::Write(($env:FIXTURE_SECRETS ?? ''skipped''))')
        $runner = Join-Path $directory 'check-secrets-startup.ps1'
        [IO.File]::WriteAllText($runner, @'
$ErrorActionPreference = 'Stop'
if (-not $IsWindows) {
    # Only the ACL provider is stubbed. Windows runs the native permission cases.
    function Get-Acl {
        param([string]$LiteralPath)
        $acl = [pscustomobject]@{}
        Add-Member -InputObject $acl -MemberType ScriptMethod -Name GetAccessRules -Value { @() }
        $acl
    }
}
. (Join-Path $PSScriptRoot 'profile.ps1') 3>&1 | ForEach-Object {
    if ($_ -is [Management.Automation.WarningRecord]) { [Console]::Error.WriteLine($_.Message) }
}
'@)
        $pwsh = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
        $originalAcl = $null
        try {
            if ($IsWindows) {
                $originalAcl = Get-Acl -LiteralPath $secretsPath
                $acl = Get-Acl -LiteralPath $secretsPath
                $acl.SetAccessRuleProtection($true, $false)
                $userSid = [Security.Principal.WindowsIdentity]::GetCurrent().User
                $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($userSid, 'FullControl', 'Allow'))
                if ($Unsafe) {
                    $usersSid = [Security.Principal.SecurityIdentifier]::new('S-1-5-32-545')
                    $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($usersSid, 'Write', 'Allow'))
                }
                Set-Acl -LiteralPath $secretsPath -AclObject $acl
            }
            $result = Invoke-NativeCommand -Executable $pwsh -Arguments @('-NoProfile', '-File', $runner) -CloseStandardInput -Environment @{
                FIXTURE_SECRETS = $null
                OH_MY_DEVENV_TEST_LOAD_SECRETS = $Load
                OH_MY_DEVENV_PROBE_PROMPT = $Probe
                OH_MY_DEVENV_PROBE_COMPLETION_LOCAL_DATA = $directory
            }
            $result.Stdout | Should -BeExactly $Expected
            if ($Unsafe) {
                $result.Stderr.TrimEnd() | Should -BeExactly "Skipped unsafe secrets overlay '$secretsPath'."
            } else {
                $result.Stderr | Should -BeNullOrEmpty
            }
            if ($IsWindows -and $Expected -eq 'loaded') {
                $fixtureHome = [IO.Directory]::CreateDirectory((Join-Path $TestDrive 'profile-home')).FullName
                $link = Join-Path $fixtureHome 'linked-config'
                $null = New-Item -ItemType Junction -Path $link -Target $directory
                try {
                    $linkedRunner = Join-Path $link 'check-secrets-startup.ps1'
                    $result = Invoke-NativeCommand -Executable $pwsh -Arguments @('-NoProfile', '-File', $linkedRunner) -CloseStandardInput -Environment @{
                        USERPROFILE = $fixtureHome
                        FIXTURE_SECRETS = $null
                        OH_MY_DEVENV_TEST_LOAD_SECRETS = '1'
                        OH_MY_DEVENV_PROBE_PROMPT = $null
                        OH_MY_DEVENV_PROBE_COMPLETION_LOCAL_DATA = $directory
                    }
                    $result.Stdout | Should -BeNullOrEmpty
                    $result.Stderr | Should -Match 'Skipped unsafe secrets overlay .*secrets\.local\.ps1'
                    $result.Stderr | Should -Match 'Skipped unsafe profile overlay .*profile\.local\.ps1'
                } finally { [IO.Directory]::Delete($link) }
            }
        } finally {
            if ($null -ne $originalAcl) {
                Set-Acl -LiteralPath $secretsPath -AclObject $originalAcl
            }
        }
    }

    It 'skips a Go directory with a semicolon from <Setting> and warns once' -ForEach @(
        @{ Setting = 'quoted GOPATH'; SetByOverlay = $false }
        @{ Setting = 'overlay GOBIN'; SetByOverlay = $true }
    ) {
        $source = Join-Path $PSScriptRoot '../../../dot_config/oh-my-devenv/powershell'
        $directory = Join-Path $TestDrive 'isolated profile'
        $workspace = Join-Path $TestDrive 'first; Go workspace'
        $badBin = Join-Path $workspace 'bin'
        $other = Join-Path $TestDrive 'another workspace'
        $safe = Join-Path $TestDrive 'safe Go bin'
        $settings = @{ Source = $source; Directory = $directory; GoPath = ('"{0}";{1}' -f $workspace, $other) }
        $expectedPath = @(Get-ManagedProfilePathEntry)
        if ($SetByOverlay) {
            $settings.GoBin = $safe
            $settings.Overlay = '$env:GOBIN = ''{0}''' -f $badBin.Replace("'", "''")
            $expectedPath += $safe
        }
        $probe = Get-FixtureGoProfileState @settings
        $probe.Path | Should -BeExactly (($expectedPath + $probe.InitialPath) -join ';')
        $probe.Warnings.Count | Should -Be 1
        $probe.Warnings[0] | Should -Match ([regex]::Escape($badBin))
        $probe.Warnings[0] | Should -Match 'Set GOBIN or the first GOPATH workspace'
    }

    It 'reports generated completions only when the child ran a probe' {
        $profilePath = Join-Path $TestDrive 'profile.ps1'
        $directory = Join-Path $TestDrive '.config/oh-my-devenv/powershell'
        [void][IO.Directory]::CreateDirectory($directory)
        [IO.File]::WriteAllText((Join-Path $directory 'stack-go.txt'), 'false')
        Mock Get-ProfileProbePath { '' }
        Mock Write-LogOk {}
        Mock Invoke-NativeCommand {
            $marker = $Arguments[[array]::IndexOf($Arguments, '-SuccessMarker') + 1]
            @{ Stdout = "$marker completions`n$marker`n" }
        }
        Confirm-ManagedProfile -ProfilePath $profilePath -Destination $TestDrive
        Should -Invoke Write-LogOk -Times 1 -Exactly -ParameterFilter {
            $Detail -ceq 'Loaded managed settings, PATH, Oh My Posh, and generated completions.'
        }

        Mock Invoke-NativeCommand {
            $marker = $Arguments[[array]::IndexOf($Arguments, '-SuccessMarker') + 1]
            @{ Stdout = "$marker`n" }
        }
        Confirm-ManagedProfile -ProfilePath $profilePath -Destination $TestDrive
        Should -Invoke Write-LogOk -Times 1 -Exactly -ParameterFilter {
            $Detail -ceq 'Loaded managed settings, PATH, and Oh My Posh.'
        }
    }

    It 'rejects <statement> before reaching the managed line' -ForEach @(
        @{ Statement = 'return'; Expected = '*did not run to completion*' }
        @{ Statement = '[Environment]::Exit(0)'; Expected = '*did not report the profile probe success marker*' }
    ) {
        Mock Get-ProfileProbePath { $env:PATH }
        $profilePath = Join-Path $TestDrive 'return-early.ps1'
        $body = Join-Path $TestDrive '.config/oh-my-devenv/powershell/profile.ps1'
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $body))
        [IO.File]::WriteAllText($body, "throw 'The fixture profile body ran.'")
        [IO.File]::WriteAllText((Join-Path (Split-Path -Parent $body) 'stack-go.txt'), 'false')
        $line = Get-ManagedProfileLine -Destination $TestDrive
        [IO.File]::WriteAllText($profilePath, "$statement`n$line`n")
        { Confirm-ManagedProfile -ProfilePath $profilePath -Destination $TestDrive } | Should -Throw $expected

        [IO.File]::WriteAllText($profilePath, "$line`n")
        { Confirm-ManagedProfile -ProfilePath $profilePath -Destination $TestDrive } | Should -Throw '*fixture profile body ran*'
    }

    It 'builds the probe Path from persistent entries without inheriting the hook process Path' {
        $processOnly = Join-Path $TestDrive 'process-only'
        $fixtureBin = Join-Path $TestDrive 'probe-bin'
        $separator = [IO.Path]::PathSeparator
        $persistent = @(
            [Environment]::GetEnvironmentVariable('Path', 'Machine')
            [Environment]::GetEnvironmentVariable('Path', 'User')
        ) -split $separator | Where-Object { $_ }
        $expected = @($persistent | Select-Object -Unique)
        if ($expected.Count) {
            $managed = $expected[0]
            Mock Get-ManagedProfilePathEntry { $managed.ToUpperInvariant() }
            $managedKey = ConvertTo-PathKey -Path $managed
            $expected = @($expected | Where-Object { (ConvertTo-PathKey -Path $_) -cne $managedKey })
        } else {
            Mock Get-ManagedProfilePathEntry {}
        }
        $originalPath = $env:PATH
        try {
            $env:PATH = $processOnly
            Get-ProfileProbePath | Should -BeExactly ($expected -join $separator)
            Get-ProfileProbePath -FixtureBin $fixtureBin |
                Should -BeExactly ((@($fixtureBin) + $expected) -join $separator)
        } finally {
            $env:PATH = $originalPath
        }
    }

    It 'restores enabled managed entries after mise activation with Go set to <Enabled>' -ForEach @(
        @{ Enabled = $true; Expected = 'fixture-shims;fixture-local-bin;fixture-go-bin;activation-left-this-entry' }
        @{ Enabled = $false; Expected = 'fixture-shims;fixture-local-bin;activation-left-this-entry' }
    ) {
        $body = Join-Path $TestDrive 'profile.ps1'
        $source = Join-Path $PSScriptRoot '../../../dot_config/oh-my-devenv/powershell/profile.ps1'
        [IO.File]::Copy($source, $body, $true)
        [IO.File]::Copy((Join-Path (Split-Path $source) 'init-cache.ps1'), (Join-Path $TestDrive 'init-cache.ps1'), $true)
        [IO.File]::Copy((Join-Path (Split-Path $source) 'overlay-audit.ps1'), (Join-Path $TestDrive 'overlay-audit.ps1'), $true)
        [IO.File]::WriteAllText((Join-Path $TestDrive 'environment.ps1'), @'
function Read-ManagedGoStack { param([string]$Path) [bool]::Parse([IO.File]::ReadAllText($Path)) }
function Get-ManagedProfilePathEntry {
    param([switch]$Go)
    'fixture-shims'
    'fixture-local-bin'
    if ($Go) { 'fixture-go-bin' }
}
function ConvertTo-PathKey { param([string]$Path) $Path.ToUpperInvariant() }
function Get-PathApplication {
    param([string]$Name, [switch]$Optional)
    if ($Name -in 'mise', 'zoxide') { @{ Source = Join-Path $PSScriptRoot "$Name.ps1" } }
}
'@)
        [IO.File]::AppendAllText((Join-Path $TestDrive 'init-cache.ps1'), "`nfunction Get-ToolInitScript { throw 'Redirected host accessed the cache.' }")
        [IO.File]::WriteAllText((Join-Path $TestDrive 'zoxide.ps1'), "`$global:LASTEXITCODE = 0`n'# fixture'")
        [IO.File]::WriteAllText((Join-Path $TestDrive 'stack-go.txt'), $Enabled.ToString())
        [IO.File]::WriteAllText((Join-Path $TestDrive 'mise.ps1'), @'
$global:LASTEXITCODE = 0
'$env:PATH = "activation-left-this-entry"'
'@)
        $runner = Join-Path $TestDrive 'run-profile.ps1'
        [IO.File]::WriteAllText($runner, @'
. (Join-Path $PSScriptRoot 'profile.ps1')
if ($env:GOBIN -or $env:GOPATH) { throw 'The managed profile exported Go defaults.' }
[Console]::Write($env:PATH)
'@)
        $pwsh = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
        $result = Invoke-NativeCommand -Executable $pwsh -Arguments @('-NoProfile', '-File', $runner) `
            -Environment @{ GOBIN = $null; GOPATH = $null; OH_MY_DEVENV_PROBE_PROMPT = $null }
        $result.Stdout | Should -BeExactly $Expected
    }

    It 'syncs the process directory only for interactive profile loads (probe=<Probe>)' -ForEach @(
        @{ Probe = '1' }
        @{ Probe = $null }
    ) {
        $source = Join-Path $PSScriptRoot '../../../dot_config/oh-my-devenv/powershell'
        foreach ($file in 'profile.ps1', 'completions.ps1', 'init-cache.ps1', 'overlay-audit.ps1') {
            [IO.File]::Copy((Join-Path $source $file), (Join-Path $TestDrive $file), $true)
        }
        [IO.File]::WriteAllText((Join-Path $TestDrive 'environment.ps1'), @'
function Read-ManagedGoStack { param([string]$Path) $false }
function Get-ManagedProfilePathEntry { param([switch]$Go) }
function ConvertTo-PathKey { param([string]$Path) $Path.ToUpperInvariant() }
function Get-PathApplication { param([string]$Name, [switch]$Optional) }
'@)
        $runner = Join-Path $TestDrive 'run-directory-profile.ps1'
        [IO.File]::WriteAllText($runner, @'
$ErrorActionPreference = 'Stop'
if (-not [Console]::IsOutputRedirected) { throw 'Expected redirected output.' }
$initial = [IO.Directory]::CreateDirectory((Join-Path $PSScriptRoot 'initial')).FullName
$next = [IO.Directory]::CreateDirectory((Join-Path $PSScriptRoot 'next [dir]')).FullName
$null = New-PSDrive -Name Fixture -PSProvider FileSystem -Root $PSScriptRoot
$commands = $ExecutionContext.SessionState.InvokeCommand
$global:fixtureLocationChanges = 0
$commands.LocationChangedAction = { $global:fixtureLocationChanges++ }
$existing = $commands.LocationChangedAction
$probeEnabled = $env:OH_MY_DEVENV_PROBE_PROMPT -ceq '1'
foreach ($load in 1..3) {
    Set-Location -LiteralPath $initial
    [Environment]::CurrentDirectory = $PSScriptRoot
    . (Join-Path $PSScriptRoot 'profile.ps1')
    $null = @{}.MissingProperty # Fails if the profile enabled strict mode in this scope.
    $handlers = $commands.LocationChangedAction.GetInvocationList()
    if ($handlers.Count -ne (1 + [int]$probeEnabled) -or $existing -notin $handlers) {
        throw "Unexpected location handlers after profile load $load."
    }
    $expected = if ($probeEnabled) { $initial } else { $PSScriptRoot }
    if ([Environment]::CurrentDirectory -ne $expected) { throw 'Wrong initial process directory.' }
    $before = $global:fixtureLocationChanges
    Set-Location -LiteralPath Env:\
    if ([Environment]::CurrentDirectory -ne $expected) { throw 'Env: changed the process directory.' }
    Set-Location -LiteralPath 'Fixture:\next [dir]'
    $expected = if ($probeEnabled) { $next } else { $PSScriptRoot }
    if ([Environment]::CurrentDirectory -ne $expected) { throw 'Wrong process directory after Set-Location.' }
    if ($global:fixtureLocationChanges -ne ($before + 2)) { throw 'Existing handler missed a location change.' }
}
$removed = [IO.Directory]::CreateDirectory((Join-Path $PSScriptRoot 'removed')).FullName
Set-Location -LiteralPath $removed
[Environment]::CurrentDirectory = $PSScriptRoot
[IO.Directory]::Delete($removed)
. (Join-Path $PSScriptRoot 'profile.ps1')
if ([Environment]::CurrentDirectory -ne $PSScriptRoot) { throw 'Profile used a removed directory.' }
'@)
        $pwsh = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
        $result = Invoke-NativeCommand -Executable $pwsh -Arguments @('-NoProfile', '-File', $runner) -Environment @{
            OH_MY_DEVENV_PROBE_PROMPT = $Probe
            OH_MY_DEVENV_PROBE_COMPLETION_LOCAL_DATA = $TestDrive
        }
        $result.Stderr | Should -BeNullOrEmpty
    }

    It 'applies the profile PSReadLine settings only when PSReadLine is loaded' -ForEach @(
        @{ Import = $true }
        @{ Import = $false }
    ) {
        $source = Join-Path $PSScriptRoot '../../../dot_config/oh-my-devenv/powershell/profile.ps1'
        # Read the configured values from the profile so the test follows configuration changes.
        $ast = [Management.Automation.Language.Parser]::ParseFile((Resolve-Path $source), [ref]$null, [ref]$null)
        $block = $ast.Find({
            $args[0] -is [Management.Automation.Language.IfStatementAst] -and
                $args[0].Clauses[0].Item1.Extent.Text -ceq 'Get-Module -Name PSReadLine'
        }, $true)
        $commands = $block.Clauses[0].Item2.FindAll({ $args[0] -is [Management.Automation.Language.CommandAst] }, $true)
        $bindings = [ordered]@{}
        foreach ($command in $commands) {
            $elements = $command.CommandElements
            $values = @{}
            for ($i = 1; $i -lt $elements.Count - 1; $i += 2) {
                $value = $elements[$i + 1]
                if ($value -is [Management.Automation.Language.StringConstantExpressionAst]) {
                    $values[$elements[$i].ParameterName] = $value.Value
                }
            }
            if ($command.GetCommandName() -ceq 'Set-PSReadLineOption') { $editMode = $values.EditMode }
            if ($command.GetCommandName() -ceq 'Set-PSReadLineKeyHandler') {
                $bindings.Add($values['Chord'], ($values['Function'] ?? $values['BriefDescription']))
            }
        }
        $editMode | Should -Not -BeNullOrEmpty
        $bindings.Count | Should -BeGreaterThan 0
        $chords = "'" + ($bindings.Keys -join "', '") + "'"
        # Start from another edit mode so the assertion holds whatever the host default is.
        $startMode = if ($editMode -eq 'Windows') { 'Emacs' } else { 'Windows' }
        $expected = if ($Import) { "loaded $editMode $($bindings.Values -join ' ')" } else { 'not-loaded' }

        $body = Join-Path $TestDrive 'profile.ps1'
        [IO.File]::Copy($source, $body, $true)
        [IO.File]::Copy((Join-Path (Split-Path $source) 'init-cache.ps1'), (Join-Path $TestDrive 'init-cache.ps1'), $true)
        [IO.File]::Copy((Join-Path (Split-Path $source) 'overlay-audit.ps1'), (Join-Path $TestDrive 'overlay-audit.ps1'), $true)
        [IO.File]::WriteAllText((Join-Path $TestDrive 'environment.ps1'), @'
function Read-ManagedGoStack { param([string]$Path) $false }
function Get-ManagedProfilePathEntry { param([switch]$Go) }
function ConvertTo-PathKey { param([string]$Path) $Path.ToUpperInvariant() }
function Get-PathApplication { param([string]$Name, [switch]$Optional) }
'@)
        $runner = Join-Path $TestDrive 'run-psreadline-profile.ps1'
        $importLine = if ($Import) { "Import-Module PSReadLine; Set-PSReadLineOption -EditMode $startMode" } else { '' }
        [IO.File]::WriteAllText($runner, @"
Set-StrictMode -Version Latest
`$ErrorActionPreference = 'Stop'
$importLine
. (Join-Path `$PSScriptRoot 'profile.ps1')
if (Get-Module -Name PSReadLine) {
    `$handlers = foreach (`$key in @($chords)) { (Get-PSReadLineKeyHandler -Chord `$key).Function }
    [Console]::Write("loaded `$((Get-PSReadLineOption).EditMode) `$(`$handlers -join ' ')")
} else {
    [Console]::Write('not-loaded')
}
"@)
        $pwsh = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
        $result = Invoke-NativeCommand -Executable $pwsh -Arguments @('-NoProfile', '-File', $runner)
        $result.Stdout | Should -BeExactly $expected
    }

    It 'dispatches Ctrl+E to <Action> when the cursor is <Position>' -ForEach @(
        @{ Position = 'inside the line'; Buffer = 'Get-Item'; Cursor = 3; Action = 'EndOfLine' }
        @{ Position = 'at a newline'; Buffer = "Get-Item`nGet-Date"; Cursor = 8; Action = 'EndOfLine' }
        @{ Position = 'at the end of the buffer'; Buffer = 'Get-Item'; Cursor = 8; Action = 'AcceptSuggestion' }
        @{ Position = 'in an empty buffer'; Buffer = ''; Cursor = 0; Action = 'AcceptSuggestion' }
    ) {
        $source = Join-Path $PSScriptRoot '../../../dot_config/oh-my-devenv/powershell/profile.ps1'
        $ast = [Management.Automation.Language.Parser]::ParseFile((Resolve-Path $source), [ref]$null, [ref]$null)
        $command = $ast.Find({
            param($node)
            $node -is [Management.Automation.Language.CommandAst] -and
                $node.GetCommandName() -ceq 'Set-PSReadLineKeyHandler' -and
                $node.CommandElements[1].ParameterName -ceq 'Chord' -and
                $node.CommandElements[2].Value -ceq 'Ctrl+e'
        }, $true)
        $handler = $command.Find({ $args[0] -is [Management.Automation.Language.ScriptBlockExpressionAst] }, $false)
        $handlerText = $handler.ScriptBlock.Extent.Text

        # Substitute the console calls so the real handler can run with redirected streams.
        $readLine = [pscustomobject]@{ Buffer = $Buffer; Cursor = $Cursor }
        $readLine | Add-Member -MemberType ScriptMethod -Name GetBufferState -Value {
            param([ref]$line, [ref]$cursor)
            $line.Value = $this.Buffer
            $cursor.Value = $this.Cursor
        }
        $readLine | Add-Member -MemberType ScriptMethod -Name EndOfLine -Value { 'EndOfLine' }
        $readLine | Add-Member -MemberType ScriptMethod -Name AcceptSuggestion -Value { 'AcceptSuggestion' }
        $body = $handlerText.Substring(1, $handlerText.Length - 2).Replace('[Microsoft.PowerShell.PSConsoleReadLine]::', '$readLine.')
        $calls = @(& ([scriptblock]::Create($body)))
        $calls.Count | Should -Be 1
        $calls[0] | Should -BeExactly $Action
    }

    It 'loads optional shell tools <Loads> time(s) with PSReadLine=<ReadLine>, fzf=<Fzf>, zoxide=<Zoxide>, overlay init=<OverlayInit>, zi options=<OptionsCase>' -ForEach @(
        @{ Loads = 1; ReadLine = $true; Fzf = $true; Zoxide = $true; OverlayInit = $false; OptionsCase = 'unset'; ZoxideOptions = $null }
        @{ Loads = 1; ReadLine = $false; Fzf = $true; Zoxide = $true; OverlayInit = $false; OptionsCase = 'unset'; ZoxideOptions = $null }
        @{ Loads = 1; ReadLine = $true; Fzf = $false; Zoxide = $false; OverlayInit = $false; OptionsCase = 'unset'; ZoxideOptions = $null }
        @{ Loads = 1; ReadLine = $true; Fzf = $true; Zoxide = $false; OverlayInit = $false; OptionsCase = 'unset'; ZoxideOptions = $null }
        @{ Loads = 1; ReadLine = $true; Fzf = $false; Zoxide = $true; OverlayInit = $false; OptionsCase = 'empty'; ZoxideOptions = '' }
        @{ Loads = 1; ReadLine = $true; Fzf = $false; Zoxide = $true; OverlayInit = $false; OptionsCase = 'custom'; ZoxideOptions = '--height=60% --exact' }
        @{ Loads = 2; ReadLine = $true; Fzf = $false; Zoxide = $true; OverlayInit = $false; OptionsCase = 'unset'; ZoxideOptions = $null }
        @{ Loads = 2; ReadLine = $true; Fzf = $false; Zoxide = $true; OverlayInit = $true; OptionsCase = 'unset'; ZoxideOptions = $null }
    ) {
        $source = Join-Path $PSScriptRoot '../../../dot_config/oh-my-devenv/powershell'
        $directory = [IO.Directory]::CreateDirectory((Join-Path $TestDrive 'optional-shell-tools')).FullName
        $themes = @(Get-ChildItem -LiteralPath $source -Filter '*.omp.json' -File)
        $themes.Count | Should -Be 1
        $theme = $themes[0].Name
        foreach ($file in @('profile.ps1', $theme, 'completions.ps1', 'init-cache.ps1', 'overlay-audit.ps1')) {
            [IO.File]::Copy((Join-Path $source $file), (Join-Path $directory $file), $true)
        }
        $profileAst = [Management.Automation.Language.Parser]::ParseFile((Join-Path $source 'profile.ps1'), [ref]$null, [ref]$null)
        $fzfBindings = @($profileAst.FindAll({
            param($node)
            $node -is [Management.Automation.Language.CommandAst] -and
                $node.GetCommandName() -eq 'Set-PSReadLineKeyHandler' -and
                $node.Extent.Text -match '\s-BriefDescription\s+[''"]?Fzf\w+'
        }, $true))
        $fzfBindings.Count | Should -BeGreaterThan 0
        [IO.File]::WriteAllText((Join-Path $directory 'environment.ps1'), @'
function Read-ManagedGoStack { param([string]$Path) $false }
function Get-ManagedProfilePathEntry { param([switch]$Go) 'fixture-managed-bin' }
function ConvertTo-PathKey { param([string]$Path) $Path.ToUpperInvariant() }
function Get-PathApplication {
    param([string]$Name, [switch]$Optional)
    if ($Name -eq 'oh-my-posh' -or
        ($Name -eq 'fzf' -and $env:PROFILE_FIXTURE_FZF -eq 'True') -or
        ($Name -eq 'zoxide' -and $env:PROFILE_FIXTURE_ZOXIDE -eq 'True')) {
        @{ Source = Join-Path $PSScriptRoot "$Name.ps1" }
    }
}
'@)
        [IO.File]::WriteAllText((Join-Path $directory 'oh-my-posh.ps1'), @'
param($Init, $Shell, $ConfigFlag, $Theme)
$global:fixturePoshCalls++
$global:LASTEXITCODE = 0
"`$env:POSH_CONFIG = '$Theme'"
'$env:POSH_SESSION_ID = "fixture"'
'function prompt { "posh> " }'
'@)
        [IO.File]::WriteAllText((Join-Path $directory 'zoxide.ps1'), @'
$global:fixtureZoxideCalls++
if (($args -join ' ') -cne 'init powershell') { throw 'Unexpected zoxide arguments.' }
if ($env:PATH -ceq 'fixture-overlay-bin') { throw 'zoxide resolved before managed PATH restoration.' }
$global:LASTEXITCODE = 0
{
    $global:fixtureZoxideInitCount++
    function global:__zoxide_hook {
        $global:fixtureTrackedDirectory = $PWD.Path
        $global:fixtureTrackCount++
    }
    $global:__zoxide_hooked = Get-Variable -Name __zoxide_hooked -ValueOnly -ErrorAction Ignore
    if ($global:__zoxide_hooked -ne 1) {
        $global:__zoxide_hooked = 1
        $global:__zoxide_prompt_old = $Function:prompt
        function global:prompt {
            if ($null -ne $__zoxide_prompt_old) {
                & $__zoxide_prompt_old
            }
            $null = __zoxide_hook
        }
    }
    Set-Alias -Scope Global -Name z -Value Write-Output
    Set-Alias -Scope Global -Name zi -Value Write-Output
}.ToString()
'@)
        [IO.File]::WriteAllText((Join-Path $directory 'fzf.ps1'), "throw 'fzf must start only after a key press.'")
        [IO.File]::WriteAllText((Join-Path $directory 'profile.local.ps1'), @'
$fixturePromptBeforeOverlay = prompt
$fixtureConfigBeforeOverlay = $env:OH_MY_DEVENV_POSH_CONFIG
function prompt { 'overlay> ' }
if ($env:PROFILE_FIXTURE_OVERLAY_INIT -eq 'True') {
    $fixtureActivation = & (Join-Path $PSScriptRoot 'zoxide.ps1') init powershell
    Invoke-Expression -Command $fixtureActivation
}
$env:PATH = 'fixture-overlay-bin'
'@)
        $runner = Join-Path $directory 'run-optional-profile.ps1'
        [IO.File]::WriteAllText($runner, @'
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ($env:PROFILE_FIXTURE_READLINE -eq 'True') {
    Import-Module PSReadLine
    Set-PSReadLineOption -EditMode Windows
}
$global:fixturePoshCalls = 0
$global:fixtureZoxideCalls = 0
$global:fixtureZoxideInitCount = 0
$global:fixtureTrackedDirectory = $null
$global:fixtureTrackCount = 0
$ziOptionsBeforeProfile = $env:_ZO_FZF_OPTS
$prompts = @(
    for ($load = 1; $load -le [int]$env:PROFILE_FIXTURE_LOADS; $load++) {
        . (Join-Path $PSScriptRoot 'profile.ps1')
        Set-Location -LiteralPath (Join-Path $PSScriptRoot "tracking-target-$load")
        $previousTrackCount = $global:fixtureTrackCount
        $text = prompt
        @{
            Text = $text
            TrackCount = $global:fixtureTrackCount - $previousTrackCount
            TrackedDirectory = $global:fixtureTrackedDirectory
        }
    }
)
$readLineLoaded = [bool](Get-Module -Name PSReadLine)
@{
    ReadLine = $readLineLoaded
    Fzf = if ($readLineLoaded) { @(Get-PSReadLineKeyHandler -Bound | Where-Object Function -Like 'Fzf*').Count } else { 0 }
    Z = [bool](Get-Alias -Name z -ErrorAction SilentlyContinue)
    Zi = [bool](Get-Alias -Name zi -ErrorAction SilentlyContinue)
    ZiOptionsBeforeProfile = $ziOptionsBeforeProfile
    ZiOptions = $env:_ZO_FZF_OPTS
    PromptBeforeOverlay = $fixturePromptBeforeOverlay
    ConfigBeforeOverlay = $fixtureConfigBeforeOverlay
    Prompts = $prompts
    PoshCalls = $global:fixturePoshCalls
    ZoxideCalls = $global:fixtureZoxideCalls
    InitCount = $global:fixtureZoxideInitCount
    Loaded = $env:OH_MY_DEVENV_PROFILE_LOADED
} | ConvertTo-Json -Depth 3 -Compress
'@)
        $localData = Join-Path $directory ([guid]::NewGuid())
        $targets = @(
            foreach ($load in 1..$Loads) {
                [IO.Directory]::CreateDirectory((Join-Path $directory "tracking-target-$load")).FullName
            }
        )
        $pwsh = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
        $result = Invoke-NativeCommand -Executable $pwsh -Arguments @('-NoProfile', '-File', $runner) -Environment @{
            PROFILE_FIXTURE_LOADS = $Loads.ToString()
            PROFILE_FIXTURE_READLINE = $ReadLine.ToString()
            PROFILE_FIXTURE_FZF = $Fzf.ToString()
            PROFILE_FIXTURE_ZOXIDE = $Zoxide.ToString()
            PROFILE_FIXTURE_OVERLAY_INIT = $OverlayInit.ToString()
            _ZO_FZF_OPTS = $ZoxideOptions
            OH_MY_DEVENV_PROBE_PROMPT = '1'
            OH_MY_DEVENV_PROBE_COMPLETION_LOCAL_DATA = $localData
            OH_MY_DEVENV_PROFILE_LOADED = $null
        }
        $result.Stderr | Should -BeNullOrEmpty
        $state = ConvertFrom-Json -InputObject $result.Stdout
        $state.ReadLine | Should -Be $ReadLine
        $state.Fzf | Should -Be $(if ($ReadLine -and $Fzf) { $fzfBindings.Count } else { 0 })
        $state.Z | Should -Be $Zoxide
        $state.Zi | Should -Be $Zoxide
        [object]::Equals($state.ZiOptionsBeforeProfile, $ZoxideOptions) | Should -BeTrue
        if ($Zoxide -and [string]::IsNullOrEmpty($ZoxideOptions)) {
            $state.ZiOptions -split ' ' | Should -Contain '--no-height'
            $state.ZiOptions | Should -Not -Match '(?:^|\s)--height(?:[=\s]|$)'
        } else {
            $state.ZiOptions | Should -BeExactly $ZoxideOptions
        }
        $state.PromptBeforeOverlay | Should -BeExactly 'posh> '
        $state.ConfigBeforeOverlay | Should -BeExactly (Join-Path $directory $theme)
        $state.PoshCalls | Should -Be $Loads
        $state.ZoxideCalls | Should -Be ([int]$Zoxide + $Loads * [int]$OverlayInit)
        . (Join-Path $source 'init-cache.ps1')
        $cache = Get-InitCacheDirectory -LocalData $localData
        (Join-Path $cache 'oh-my-posh.ps1') | Should -Not -Exist
        [IO.File]::Exists((Join-Path $cache 'zoxide.ps1')) | Should -Be $Zoxide
        $state.InitCount | Should -Be ($Loads * ([int]$Zoxide + [int]$OverlayInit))
        $state.Prompts.Count | Should -Be $Loads
        for ($i = 0; $i -lt $Loads; $i++) {
            $state.Prompts[$i].Text | Should -BeExactly 'overlay> '
            $state.Prompts[$i].TrackCount | Should -Be ([int]$Zoxide)
            $state.Prompts[$i].TrackedDirectory | Should -Be $(if ($Zoxide) { $targets[$i] })
        }
        $state.Loaded | Should -BeExactly '1'
    }

    It 'rejects a function that shadows the expected application when invoked by its bare name' {
        $probe = Join-Path $PSScriptRoot '../profile-probe.ps1'
        $fixtureProfile = Join-Path $TestDrive 'shadowing-profile.ps1'
        [IO.File]::WriteAllText($fixtureProfile, @'
. $env:OH_MY_DEVENV_TEST_PROFILE_ENV
$env:PATH = (@(Get-ManagedProfilePathEntry) + $PSHOME) -join [IO.Path]::PathSeparator
$env:OH_MY_DEVENV_PROFILE_LOADED = '1'
$env:OH_MY_DEVENV_POSH_CONFIG = 'fixture-theme'
function pwsh { 'shadowed' }
'@)
        $binary = if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' }
        $pwsh = Join-Path $PSHOME $binary
        $environment = @{
            OH_MY_DEVENV_TEST_PROFILE_ENV = Join-Path $PSScriptRoot '../../../dot_config/oh-my-devenv/powershell/environment.ps1'
            OH_MY_DEVENV_PROBE_COMMANDS = ConvertTo-Json -InputObject @(@{ Name = $binary; Path = $pwsh }) -Compress
        }
        {
            Invoke-NativeCommand -Executable $pwsh -Arguments @(
                '-NoProfile', '-File', $probe, '-SuccessMarker', 'fixture-success',
                '-ExpectedPoshConfig', 'fixture-theme', '-FixtureProfilePath', $fixtureProfile
            ) -Environment $environment
        } | Should -Throw "*'pwsh'*Function*"
    }

    It 'collects machine PATH entries absent from the process and user PATH' -Skip:(-not $IsWindows) {
        $machine = [Environment]::GetEnvironmentVariable('Path', 'Machine') -split ';'
        $user = [Environment]::GetEnvironmentVariable('Path', 'User') -split ';'
        $machineOnly = @($machine | Where-Object { $_ -and $_ -notin $user })
        $machineOnly.Count | Should -BeGreaterThan 0

        $originalPath = $env:PATH
        try {
            $env:PATH = $TestDrive
            $collected = @(Get-HookPath)
            foreach ($entry in $machineOnly) {
                $collected | Should -Contain $entry
            }
        } finally {
            $env:PATH = $originalPath
        }
    }
}

Describe 'PowerShell init cache' -Skip:(-not $IsWindows) {
    BeforeAll {
        . (Join-Path $PSScriptRoot '../../../dot_config/oh-my-devenv/powershell/init-cache.ps1')
    }
    BeforeEach {
        $caseRoot = Join-Path $TestDrive ([guid]::NewGuid())
        $localData = Join-Path $caseRoot 'local data'
        $bin = [IO.Directory]::CreateDirectory((Join-Path $caseRoot 'bin')).FullName
        $generator = Join-Path $bin 'zoxide.cmd'
        $calls = Join-Path $bin 'calls'
        $output = Join-Path $bin 'body.txt'
        $options = @{ Executable = $generator; Arguments = @('init', 'powershell'); LocalData = $localData }
        $directory = Get-InitCacheDirectory $localData
        $target = Join-Path $directory 'zoxide.ps1'
        [IO.File]::WriteAllText($generator, "@echo off`r`necho call>>`"%~dp0calls`"`r`ntype `"%~dp0body.txt`"`r`n")
        [IO.File]::WriteAllText($output, "# fixture`r`n'generated'")
    }

    It 'reuses an LF UTF-8 cache entry until the generator or its arguments change' {
        foreach ($load in 1..2) {
            $global:LASTEXITCODE = 7
            (& ([scriptblock]::Create((Get-ToolInitScript @options)))) | Should -BeExactly 'generated'
            $LASTEXITCODE | Should -Be 0
        }
        [IO.File]::ReadAllLines($calls).Count | Should -Be 1
        $bytes = [IO.File]::ReadAllBytes($target)
        $bytes[0] | Should -Be 35
        $bytes | Should -Not -Contain 13
        [IO.File]::ReadAllLines($target)[0] | Should -BeExactly (Get-InitCacheMarker)
        [IO.File]::SetLastWriteTimeUtc($generator, [datetime]'2020-01-02Z')
        $null = Get-ToolInitScript @options
        $options.Arguments += '--fixture'
        $null = Get-ToolInitScript @options
        $before = [IO.File]::GetLastWriteTimeUtc($generator)
        [IO.File]::AppendAllText($generator, "rem longer`r`n")
        [IO.File]::SetLastWriteTimeUtc($generator, $before)
        $null = Get-ToolInitScript @options
        [IO.File]::ReadAllLines($calls).Count | Should -Be 4
    }

    It 'requires an identifiable target for an opaque zero-byte reparse point' {
        $file = [IO.FileInfo]::new((Join-Path $bin 'tool.exe'))
        [IO.File]::WriteAllBytes($file.FullName, [byte[]]::new(0))
        $file | Add-Member -NotePropertyName Attributes -NotePropertyValue ($file.Attributes -bor [IO.FileAttributes]::ReparsePoint) -Force
        { Get-InitFileIdentity $file } | Should -Throw '*Cannot identify the target*'
        [IO.File]::WriteAllBytes($file.FullName, [byte[]]::new(8))
        $file.Refresh()
        $ticks = $file.LastWriteTimeUtc.Ticks
        @(Get-InitFileIdentity $file) | Should -Be @($file.FullName, $ticks, $file.FullName, $ticks, 8)
    }

    It 'regenerates once after the WinGet link target <Change>' -ForEach @(
        @{ Change = 'changes in place' }, @{ Change = 'moves to an identically sized and dated file' }
    ) {
        $aliasDirectory = [IO.Directory]::CreateDirectory((Join-Path $caseRoot 'links')).FullName
        $link = Join-Path $aliasDirectory 'zoxide.cmd'
        [IO.File]::Copy($output, (Join-Path $aliasDirectory 'body.txt'))
        $null = [IO.File]::CreateSymbolicLink($link, $generator)
        $linkTicks = [IO.FileInfo]::new($link).LastWriteTimeUtc.Ticks
        $options.Executable = $link
        $null = Get-ToolInitScript @options
        $first = (Read-InitCacheEntry $target).Key
        if ($Change -eq 'changes in place') {
            [IO.File]::AppendAllText($generator, "rem updated`r`n")
            [IO.File]::SetLastWriteTimeUtc($generator, [datetime]'2020-01-02Z')
        } else {
            $other = Join-Path $bin 'replacement.cmd'
            [IO.File]::Copy($generator, $other)
            [IO.File]::SetLastWriteTimeUtc($other, [IO.File]::GetLastWriteTimeUtc($generator))
            [IO.File]::Delete($link)
            $null = [IO.File]::CreateSymbolicLink($link, $other)
            [IO.File]::SetLastWriteTimeUtc($link, [datetime]::new($linkTicks, [DateTimeKind]::Utc))
        }
        [IO.FileInfo]::new($link).LastWriteTimeUtc.Ticks | Should -Be $linkTicks
        $null = Get-ToolInitScript @options
        (Read-InitCacheEntry $target).Key | Should -Not -Be $first
        $null = Get-ToolInitScript @options
        [IO.File]::ReadAllLines((Join-Path $aliasDirectory 'calls')).Count | Should -Be 2
    }

    It 'preserves the Windows launch error and console encoding for an invalid executable' {
        $broken = Join-Path $bin 'bad.exe'
        [IO.File]::WriteAllBytes($broken, [byte[]]::new(0))
        $encoding = [Console]::OutputEncoding.CodePage
        $failure = try { Get-NativeToolInitScript -Executable $broken } catch { $_ }
        $failure.Exception.InnerException | Should -BeOfType ([ComponentModel.Win32Exception])
        $failure.Exception.Message | Should -BeExactly "Could not start '$broken': $($failure.Exception.InnerException.Message)"
        $failure.Exception.Message | Should -Not -Match 'StandardOutputEncoding'
        [Console]::OutputEncoding.CodePage | Should -Be $encoding
    }

    It 'decodes executable output as UTF-8 and preserves LF, the working directory, and exit status' {
        $pwsh = Join-Path $PSHOME 'pwsh.exe'
        $encoding = [Console]::OutputEncoding
        $hadLastExitCode = $null -ne (Get-Variable -Name LASTEXITCODE -Scope Global -ErrorAction Ignore)
        $previousLastExitCode = if ($hadLastExitCode) { $global:LASTEXITCODE }
        Push-Location -LiteralPath $bin
        try {
            [Console]::OutputEncoding = [Text.Encoding]::ASCII
            $command = {
                [Console]::OutputEncoding = [Text.Encoding]::UTF8
                [Console]::Error.WriteLine('  avertissement é  ')
                [Console]::Write("café`r`n$([Environment]::CurrentDirectory)`r`n`r`n")
            }
            $global:LASTEXITCODE = 7
            $body = Get-NativeToolInitScript $pwsh @('-NoProfile', '-Command', $command.ToString()) -WarningVariable warnings
            $body | Should -BeExactly "café`n$bin`n"
            $warnings.Count | Should -Be 1
            $warnings[0].Message | Should -BeExactly 'avertissement é'
            $LASTEXITCODE | Should -Be 0
            [Console]::OutputEncoding.CodePage | Should -Be ([Text.Encoding]::ASCII.CodePage)

            $command = '[Console]::OutputEncoding = [Text.Encoding]::UTF8; [Console]::Error.WriteLine("  café  "); exit 23'
            $arguments = @('-NoProfile', '-Command', $command)
            $failure = try { Get-NativeToolInitScript $pwsh $arguments } catch { $_ }
            $failure.Exception.Message | Should -BeExactly "pwsh $arguments exited with code 23.`ncafé"
            $LASTEXITCODE | Should -Be 23
            [Console]::OutputEncoding.CodePage | Should -Be ([Text.Encoding]::ASCII.CodePage)
        } finally {
            if ($hadLastExitCode) { $global:LASTEXITCODE = $previousLastExitCode }
            else { Remove-Variable -Name LASTEXITCODE -Scope Global -ErrorAction Ignore }
            Pop-Location
            [Console]::OutputEncoding = $encoding
        }
    }

    It 'decodes native UTF-8 output and restores the host encoding after success or failure' {
        $encoding = [Console]::OutputEncoding
        try {
            [Console]::OutputEncoding = [Text.Encoding]::ASCII
            [IO.File]::WriteAllText($output, "'café'")
            Get-ToolInitScript @options | Should -BeExactly "'café'"
            [Console]::OutputEncoding.CodePage | Should -Be ([Text.Encoding]::ASCII.CodePage)
            [IO.File]::AppendAllText($generator, "exit /b 7`r`n")
            { Get-ToolInitScript @options } | Should -Throw '*code 7*'
            [Console]::OutputEncoding.CodePage | Should -Be ([Text.Encoding]::ASCII.CodePage)
        } finally { [Console]::OutputEncoding = $encoding }
    }

    It 'preserves <Case> and runs only fresh output' -ForEach @(
        @{ Case = 'marker suffix' }, @{ Case = 'BOM before marker' }, @{ Case = 'unmarked file' }, @{ Case = 'damaged body' },
        @{ Case = 'invalid syntax' }, @{ Case = 'directory at target' }, @{ Case = 'file link' }, @{ Case = 'directory link' }
    ) {
        $null = Get-ToolInitScript @options
        $text = [IO.File]::ReadAllText($target)
        $outside = [IO.Directory]::CreateDirectory((Join-Path $caseRoot 'unowned')).FullName
        $unsafe = "throw 'unexpected cached command'"
        switch ($Case) {
            'marker suffix' { [IO.File]::WriteAllText($target, "$(Get-InitCacheMarker) extra`n$unsafe") }
            'BOM before marker' { [IO.File]::WriteAllText($target, $text, [Text.UTF8Encoding]::new($true)) }
            'unmarked file' { [IO.File]::WriteAllText($target, $unsafe) }
            'damaged body' { [IO.File]::AppendAllText($target, "`n$unsafe") }
            'invalid syntax' {
                $invalid = '@{'
                $key = (Read-InitCacheEntry $target).Key
                [IO.File]::WriteAllText($target, "$(Get-InitCacheMarker)`n# fingerprint: $key $(Get-InitCacheHash $invalid)`n$invalid")
            }
            'directory at target' { [IO.File]::Delete($target); [void][IO.Directory]::CreateDirectory($target) }
            'file link' {
                [IO.File]::WriteAllText((Join-Path $outside 'target'), $unsafe)
                [IO.File]::Delete($target)
                $null = [IO.File]::CreateSymbolicLink($target, (Join-Path $outside 'target'))
            }
            'directory link' {
                [IO.File]::Delete($target)
                [IO.Directory]::Delete($directory)
                $null = [IO.Directory]::CreateSymbolicLink($directory, $outside)
                [IO.File]::WriteAllText($target, $unsafe)
            }
        }
        if ([IO.File]::Exists($target)) { $text = [IO.File]::ReadAllText($target) }
        $script = Get-ToolInitScript @options -WarningVariable warning -WarningAction SilentlyContinue
        (& ([scriptblock]::Create($script))) | Should -BeExactly 'generated'
        $warning | Should -Not -BeNullOrEmpty
        [IO.File]::ReadAllLines($calls).Count | Should -Be 2
        if ($Case -eq 'directory at target') { [IO.Directory]::Exists($target) | Should -BeTrue }
        else { [IO.File]::ReadAllText($target) | Should -BeExactly $text }
    }

    It 'does not publish empty, invalid, or failed generator output' {
        [IO.File]::WriteAllText($output, ' ')
        Get-ToolInitScript @options | Should -BeNullOrEmpty
        [IO.File]::WriteAllText($output, '@{')
        { Get-ToolInitScript @options } | Should -Throw
        [IO.File]::AppendAllText($generator, "exit /b 7`r`n")
        { Get-ToolInitScript @options } | Should -Throw '*code 7*'
        $target | Should -Not -Exist
    }

    It 'keeps a session-specific mise prelude in memory' {
        Mock Get-MiseInitContext { 'fixture PATH' }
        $options.Executable = Join-Path $bin 'mise.cmd'
        [IO.File]::Copy($generator, $options.Executable)
        [IO.File]::WriteAllText($output, '${Env:__MISE_ENV_CACHE_KEY} = ''fixture''')
        foreach ($load in 1..2) {
            Get-ToolInitScript @options | Should -Match '__MISE_ENV_CACHE_KEY'
        }
        [IO.File]::ReadAllLines($calls).Count | Should -Be 2
        (Join-Path $directory 'mise.ps1') | Should -Not -Exist
    }

    Context 'mise configuration' {
        BeforeEach {
            $savedEnvironment = @{}
            foreach ($entry in Get-ChildItem Env: | Where-Object Name -Match '^(__)?MISE_|^XDG_CONFIG_HOME$|^PATH$') {
                $savedEnvironment[$entry.Name] = $entry.Value
                if ($entry.Name -ine 'PATH') { Remove-Item -LiteralPath "Env:$($entry.Name)" }
            }
            $env:XDG_CONFIG_HOME = Join-Path $caseRoot 'config'
            $env:MISE_CONFIG_DIR = Join-Path $env:XDG_CONFIG_HOME 'mise'
            $options.Executable = Join-Path $bin 'mise.cmd'
            $options.Arguments = 'activate', 'pwsh'
            [IO.File]::Copy($generator, $options.Executable)
            $target = Join-Path $directory 'mise.ps1'
            Push-Location -LiteralPath $caseRoot
        }
        AfterEach {
            Pop-Location
            Get-ChildItem Env: | Where-Object Name -Match '^(__)?MISE_|^XDG_CONFIG_HOME$' | Remove-Item
            foreach ($name in $savedEnvironment.Keys) { [Environment]::SetEnvironmentVariable($name, $savedEnvironment[$name]) }
        }

        It 'reuses mise with a custom installs directory and Bash executable <BashPath>' -ForEach @(
            @{ BashPath = 'C:/Program Files/Git/bin/bash.exe' }, @{ BashPath = 'bash.exe' }
        ) {
            $env:MISE_INSTALLS_DIR = 'C:\.mise-installs'
            $env:MISE_BASH_PATH = $BashPath
            foreach ($load in 1..2) { Get-ToolInitScript @options | Should -Match 'generated' }
            $target | Should -Exist
            [IO.File]::ReadAllLines($calls).Count | Should -Be 1
        }

        It 'regenerates once for each distinct state of <Variable>' -ForEach @(
            @{ Variable = 'MISE_INSTALLS_DIR'; First = 'relative-installs'; Second = 'other-installs' }
            @{ Variable = 'mise_bash_path'; First = 'bash.exe'; Second = 'C:/Program Files/Git/bin/bash.exe' }
            @{ Variable = 'MISE_DATA_DIR'; First = 'data'; Second = 'other-data' }
            @{ Variable = 'MISE_STATE_DIR'; First = 'state'; Second = 'other-state' }
            @{ Variable = 'MISE_CACHE_DIR'; First = 'cache'; Second = 'other-cache' }
            @{ Variable = 'MISE_CONFIG_DIR'; First = 'config-a'; Second = 'config-b' }
            @{ Variable = 'MISE_OFFLINE'; First = 'true'; Second = 'false' }
            @{ Variable = 'MISE_GITHUB_ATTESTATIONS'; First = 'true'; Second = 'false' }
            @{ Variable = 'MISE_AQUA_GITHUB_ATTESTATIONS'; First = 'true'; Second = 'false' }
        ) {
            if ($Variable -eq 'MISE_CONFIG_DIR') {
                $First = Join-Path $caseRoot $First
                $Second = Join-Path $caseRoot $Second
            }
            $keys = foreach ($value in $First, $Second, '', $null) {
                if ($null -eq $value) { Remove-Item -LiteralPath "Env:$Variable" }
                else { [Environment]::SetEnvironmentVariable($Variable, $value) }
                foreach ($load in 1..2) { $null = Get-ToolInitScript @options }
                (Read-InitCacheEntry $target).Key
            }
            @($keys | Sort-Object -Unique).Count | Should -Be 4
            [IO.File]::ReadAllLines($calls).Count | Should -Be 4
        }

        It 'invalidates an eligible entry after a PATH change or an equal-size global TOML edit with unchanged mtime' {
            [void][IO.Directory]::CreateDirectory($env:MISE_CONFIG_DIR)
            $config = Join-Path $env:MISE_CONFIG_DIR 'config.toml'
            [IO.File]::WriteAllText($config, '# alpha')
            $original = Get-Item -LiteralPath $config
            $null = Get-ToolInitScript @options
            $null = Get-ToolInitScript @options
            [IO.File]::ReadAllLines($calls).Count | Should -Be 1
            $env:PATH += ';fixture'
            $null = Get-ToolInitScript @options
            [IO.File]::ReadAllLines($calls).Count | Should -Be 2
            [IO.File]::WriteAllText($config, '# bravo')
            [IO.File]::SetLastWriteTimeUtc($config, $original.LastWriteTimeUtc)
            $changed = Get-Item -LiteralPath $config
            $changed.Length | Should -Be $original.Length
            $changed.LastWriteTimeUtc.Ticks | Should -Be $original.LastWriteTimeUtc.Ticks
            $null = Get-ToolInitScript @options
            $null = Get-ToolInitScript @options
            [IO.File]::ReadAllLines($calls).Count | Should -Be 3
        }

        It 'bypasses an absent and a valid mise entry for <Case>' -ForEach @(
            @{ Case = 'inherited session'; Variable = '__MISE_SESSION'; Value = 'inherited' }
            @{ Case = 'environment selection'; Variable = 'MISE_ENV'; Value = 'fixture' }
            @{ Case = 'shell selection'; Variable = 'MISE_SHELL'; Value = 'pwsh' }
            @{ Case = 'command-not-found setting'; Variable = 'MISE_NOT_FOUND_AUTO_INSTALL'; Value = 'false' }
            @{ Case = 'session encryption'; Variable = 'MISE_ENV_CACHE'; Value = 'true' }
            @{ Case = 'custom shims'; Variable = 'MISE_SHIMS_DIR'; Value = 'custom-shims' }
            @{ Case = 'unknown mise setting'; Variable = 'MISE_FIXTURE_UNKNOWN'; Value = '' }
            @{ Case = 'project mise.toml'; Variable = $null; Value = '[settings]' }
            @{ Case = 'relative XDG_CONFIG_HOME'; Variable = 'XDG_CONFIG_HOME'; Value = '~/.config' }
            @{ Case = 'relative MISE_CONFIG_DIR'; Variable = 'MISE_CONFIG_DIR'; Value = 'relative' }
            @{ Case = 'drive-relative MISE_CONFIG_DIR'; Variable = 'MISE_CONFIG_DIR'; Value = 'C:config' }
        ) {
            $null = Get-ToolInitScript @options
            $seed = [IO.File]::ReadAllBytes($target)
            [IO.File]::Delete($target)
            if ($Variable) { [Environment]::SetEnvironmentVariable($Variable, $Value) }
            else { [IO.File]::WriteAllText((Join-Path $caseRoot 'mise.toml'), $Value) }
            [IO.File]::WriteAllText($output, "'fresh'")
            foreach ($seeded in $false, $true) {
                if ($seeded) { [IO.File]::WriteAllBytes($target, $seed) }
                $before = [IO.File]::ReadAllLines($calls).Count
                foreach ($load in 1..2) { Get-ToolInitScript @options | Should -BeExactly "'fresh'" }
                [IO.File]::ReadAllLines($calls).Count | Should -Be ($before + 2)
                [IO.File]::Exists($target) | Should -Be $seeded
                if ($seeded) { [Linq.Enumerable]::SequenceEqual[byte]($seed, [IO.File]::ReadAllBytes($target)) | Should -BeTrue }
            }
        }
    }

    It 'uses the default global config for empty <Variable> outside the home directory' -ForEach @(
        @{ Variable = 'XDG_CONFIG_HOME' }
        @{ Variable = 'MISE_CONFIG_DIR' }
    ) {
        $fixtureHome = Join-Path $caseRoot 'home'
        $config = [IO.Directory]::CreateDirectory((Join-Path $fixtureHome '.config/mise'))
        [IO.File]::WriteAllText((Join-Path $config 'config.toml'), '[settings]')
        [IO.File]::Copy($generator, (Join-Path $bin 'mise.cmd'))
        $runner = Join-Path $caseRoot 'mise-override.ps1'
        [IO.File]::WriteAllText($runner, @'
param($Helper, $Variable)
$ErrorActionPreference = 'Stop'
. $Helper
Get-ChildItem Env: | Where-Object Name -Match '^(__)?MISE_|^XDG_CONFIG_HOME$' | Remove-Item
[Environment]::SetEnvironmentVariable($Variable, '')
$options = @{ Executable = Join-Path $PSScriptRoot 'bin/mise.cmd'; Arguments = 'activate', 'pwsh'; LocalData = Join-Path $PSScriptRoot 'local data' }
$null = Get-ToolInitScript @options
$null = Get-ToolInitScript @options
[IO.File]::AppendAllText((Join-Path $HOME '.config/mise/config.toml'), "`n# changed")
$null = Get-ToolInitScript @options
'@)
        $helper = Join-Path $PSScriptRoot '../../../dot_config/oh-my-devenv/powershell/init-cache.ps1'
        $null = Invoke-NativeCommand -Executable (Join-Path $PSHOME 'pwsh.exe') -WorkingDirectory $caseRoot `
            -Arguments @('-NoProfile', '-File', $runner, $helper, $Variable) -Environment @{ USERPROFILE = $fixtureHome }
        [IO.File]::ReadAllLines($calls).Count | Should -Be 2
        [IO.File]::Exists((Join-Path $directory 'mise.ps1')) | Should -BeTrue
    }

    It 'uses the generator when a cache reader cannot open the file' {
        $null = Get-ToolInitScript @options
        $before = [IO.File]::ReadAllText($target)
        $lock = [IO.File]::Open($target, 'Open', 'Read', 'None')
        try { (Get-ToolInitScript @options -WarningAction SilentlyContinue) | Should -Match 'generated' }
        finally { $lock.Dispose() }
        [IO.File]::ReadAllText($target) | Should -BeExactly $before
        [IO.File]::ReadAllLines($calls).Count | Should -Be 2
    }
}

Describe 'Managed file listing' {
    BeforeEach {
        $listing = @{
            Executable = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
            Config = Join-Path $TestDrive 'test.toml'
            Source = $TestDrive
            Destination = $TestDrive
        }
    }

    It 'uses the caller arguments, requests plain output, ignores stderr, and deletes private state' {
        Mock Invoke-NativeCommand {
            $Arguments[0] | Should -BeExactly "--config=$($listing.Config)"
            $Arguments[1] | Should -BeExactly "--source=$($listing.Source)"
            $Arguments[2] | Should -BeExactly "--destination=$($listing.Destination)"
            $Arguments | Should -Contain '--format='
            $state = $Arguments[3] -replace '^--persistent-state=', ''
            $script:listingStateParent = Split-Path -Parent $state
            $script:listingStateParent | Should -Exist
            @{ Stdout = "C:/Users/é [smoke]/file`r`n"; Stderr = 'not a path'; ExitCode = 0 }
        }
        @(Get-ManagedFile @listing) | Should -Be @('C:/Users/é [smoke]/file')
        $script:listingStateParent | Should -Not -Exist
    }

    It 'handles an empty listing' {
        Mock Invoke-NativeCommand { @{ Stdout = ''; Stderr = 'status'; ExitCode = 0 } }
        @(Get-ManagedFile @listing).Count | Should -Be 0
    }

    It 'propagates listing errors and cleans up private state' {
        Mock Invoke-NativeCommand {
            $script:listingStateParent = Split-Path -Parent ($Arguments[3] -replace '^--persistent-state=', '')
            throw 'fixture failed with exit 42'
        }
        { Get-ManagedFile @listing } | Should -Throw '*fixture failed with exit 42*'
        $script:listingStateParent | Should -Not -Exist
    }

    It 'separates native stdout and stderr and checks the exit status' {
        $process = @{
            Executable = $listing.Executable
            Arguments = @('-NoProfile', '-Command', "[Console]::Out.Write('file'); [Console]::Error.Write('error'); exit 42")
        }
        $result = Invoke-NativeCommand @process -AllowFailure
        $result.Stdout | Should -BeExactly 'file'
        $result.Stderr | Should -BeExactly 'error'
        $result.ExitCode | Should -Be 42
        { Invoke-NativeCommand @process } | Should -Throw '*code 42*'
    }

    It 'reports a native child timeout' {
        $arguments = @('-NoProfile', '-Command', 'Start-Sleep -Seconds 10')
        { Invoke-NativeCommand -Executable $listing.Executable -Arguments $arguments -TimeoutSeconds 1 } |
            Should -Throw '*did not finish within 1 seconds*'
    }

    It 'applies collision-safe environment entries and removes null overrides' {
        $original = $env:OMD_TEST_REMOVE
        $env:OMD_TEST_REMOVE = 'inherited'
        try {
            $command = '[Console]::WriteLine((@{ keys = $env:Keys; count = $env:Count; values = $env:Values; date = $env:OMD_TEST_DATE; removed = $env:OMD_TEST_REMOVE } | ConvertTo-Json -Compress))'
            $overrides = @{
                Keys = 'key'; Count = 'count'; Values = 'value'
                OMD_TEST_DATE = '2026-12-14T09:00:00Z'; OMD_TEST_REMOVE = $null
            }
            $result = Invoke-NativeCommand -Executable $listing.Executable -Arguments @('-NoProfile', '-Command', $command) -Environment $overrides
            $child = ConvertFrom-Json -InputObject $result.Stdout -AsHashtable -DateKind String
            $child['keys'] | Should -BeExactly 'key'
            $child['count'] | Should -BeExactly 'count'
            $child['values'] | Should -BeExactly 'value'
            $child['date'] | Should -BeExactly '2026-12-14T09:00:00Z'
            $child['removed'] | Should -Be $null
        } finally {
            $env:OMD_TEST_REMOVE = $original
        }
    }
}

Describe 'Lazy native completions' {
    BeforeEach {
        $source = Join-Path $PSScriptRoot '../../../dot_config/oh-my-devenv/powershell'
        foreach ($file in 'profile.ps1', 'completions.ps1', 'init-cache.ps1', 'overlay-audit.ps1') {
            [IO.File]::Copy((Join-Path $source $file), (Join-Path $TestDrive $file), $true)
        }
        [IO.File]::WriteAllText((Join-Path $TestDrive 'environment.ps1'), @'
function Read-ManagedGoStack { param([string]$Path) $false }
function Get-ManagedProfilePathEntry { param([switch]$Go) }
function ConvertTo-PathKey { param([string]$Path) $Path }
function Get-PathApplication { param([string]$Name, [switch]$Optional) }
'@)
        . (Join-Path $source 'completions.ps1')
        $directory = [IO.Directory]::CreateDirectory((Get-PowerShellCompletionDirectory $TestDrive)).FullName
        $header = (Get-PowerShellCompletionMarker) + "`n"
        $runner = Join-Path $TestDrive 'run.ps1'
        $child = @{
            Executable = (Get-Process -Id $PID).Path
            Arguments = @('-NoProfile', '-File', $runner)
            Environment = @{
                OH_MY_DEVENV_PROBE_PROMPT = '1'
                OH_MY_DEVENV_PROBE_COMPLETION_LOCAL_DATA = $TestDrive
            }
            TimeoutSeconds = 30
        }
    }

    It 'loads once on the first Tab, retains helpers, and reads the updated script on profile reload' {
        $completion = Join-Path $directory 'fixturecmd.ps1'
        [IO.File]::WriteAllText($completion, $header + @'
$null = @{}.MissingProperty # Upstream scripts can depend on the default strict mode.
$global:fixtureLoads++
$fixtureSubcommand = 'original'
function Get-FixtureSubcommand { $fixtureSubcommand }
Register-ArgumentCompleter -Native -CommandName fixturecmd -ScriptBlock {
    param($word, $ast, $cursor)
    $tip = "$word|$($ast.Extent.StartScriptPosition.GetFullScript())|$cursor"
    [Management.Automation.CompletionResult]::new((Get-FixtureSubcommand), 'fixture', 'ParameterValue', $tip)
}
'@)
        [IO.File]::WriteAllText($runner, @'
param($Completion)
$ErrorActionPreference = 'Stop'
$global:fixtureLoads = 0
$cases = @(
    @{ Line = 'fixturecmd '; Word = ''; Cursor = 11 }
    @{ Line = '  echo hi; fixturecmd ''two words'' sub tail'; Word = 'sub'; Cursor = 37 }
    @{ Line = 'fixturecmd.exe sub'; Word = 'sub'; Cursor = 18 }
)
foreach ($case in $cases) {
    $before = $global:fixtureLoads
    . (Join-Path $PSScriptRoot 'profile.ps1')
    if ($env:OH_MY_DEVENV_COMPLETIONS_LOADED -cne '1' -or $global:fixtureLoads -ne $before) { throw 'Expected lazy registration.' }
    $expected = if ($before -eq 0) { 'original' } else { 'updated' }
    foreach ($press in 1..2) {
        $result = (TabExpansion2 $case.Line $case.Cursor).CompletionMatches
        $tip = "$($case.Word)|$($case.Line)|$($case.Cursor)"
        if ($result.Count -ne 1 -or $result[0].CompletionText -cne $expected -or $result[0].ResultType -ne 'ParameterValue' -or
            $result[0].ToolTip -cne $tip -or $global:fixtureLoads -ne ($before + 1)) { throw "Incorrect Tab $press for '$tip'." }
    }
    $null = @{}.MissingProperty # The profile and the first Tab must preserve the caller's strict mode.
    [IO.File]::WriteAllText($Completion, [IO.File]::ReadAllText($Completion).Replace("'original'", "'updated'"))
}
'@)
        $child.Arguments += $completion
        (Invoke-NativeCommand @child).Stderr | Should -BeNullOrEmpty
    }

    It 'preserves both suppressed and ordinary filename completion on the first and second Tab' {
        [IO.File]::WriteAllText((Join-Path $directory 'fixturecmd.ps1'), $header + @'
Register-ArgumentCompleter -CommandName fixturecmd -ScriptBlock {
    param($word)
    $global:fixtureCalls++
    if (-not $word) { '' } # Cobra emits an empty string to suppress filename completion.
}
'@)
        $working = [IO.Directory]::CreateDirectory((Join-Path $TestDrive 'files')).FullName
        [IO.File]::WriteAllText((Join-Path $working 'alpha.txt'), '')
        $child.WorkingDirectory = $working
        [IO.File]::WriteAllText($runner, @'
$ErrorActionPreference = 'Stop'
foreach ($word in '', 'alpha') {
    . (Join-Path $PSScriptRoot 'profile.ps1')
    $global:fixtureCalls = 0
    $line = "fixturecmd $word"
    foreach ($press in 1..2) {
        $result = TabExpansion2 $line $line.Length -ErrorAction SilentlyContinue
        $items = @(if ($result) { $result.CompletionMatches })
        if ($global:fixtureCalls -ne $press) { throw "Fixture completer missed Tab $press." }
        if ($word) {
            if ($items.Count -ne 1 -or $items[0].ResultType -ne 'ProviderItem' -or $items[0].ListItemText -cne 'alpha.txt') {
                throw "Expected alpha.txt on Tab $press."
            }
        } elseif ($items.Count) { throw "Suppressed Tab $press returned '$($items.CompletionText)'." }
    }
}
'@)
        (Invoke-NativeCommand @child).Stderr | Should -BeNullOrEmpty
    }

    It 'disarms a loader before a script requests nested completion without registering a replacement' {
        [IO.File]::WriteAllText((Join-Path $directory 'fixturecmd.ps1'), $header + @'
$global:fixtureLoads++
if ($global:fixtureLoads -gt 1) { throw 'Re-entered the same completion script.' }
$null = TabExpansion2 'fixturecmd ' 11
'@)
        [IO.File]::WriteAllText($runner, @'
$global:fixtureLoads = 0
. (Join-Path $PSScriptRoot 'profile.ps1')
foreach ($press in 1..2) {
    $null = TabExpansion2 'fixturecmd ' 11
    if ($global:fixtureLoads -ne 1) { throw "Unexpected load count after Tab $press." }
}
'@)
        (Invoke-NativeCommand @child).Stderr | Should -BeNullOrEmpty
    }

    It 'skips a file that loses its ownership marker before first Tab' {
        $completion = Join-Path $directory 'fixturecmd.ps1'
        [IO.File]::WriteAllText($completion, $header + '# owned')
        [IO.File]::WriteAllText($runner, @'
param($Completion)
. (Join-Path $PSScriptRoot 'profile.ps1')
[IO.File]::WriteAllText($Completion, '$global:fixtureLoaded = $true')
$null = TabExpansion2 'fixturecmd ' 11
if ($global:fixtureLoaded) { throw 'Loaded an unowned script.' }
'@)
        $child.Arguments += $completion
        (Invoke-NativeCommand @child).Stderr | Should -BeNullOrEmpty
    }

    It 'skips completion registration in a redirected script host' {
        $child.Environment.OH_MY_DEVENV_PROBE_PROMPT = $null
        [IO.File]::AppendAllText((Join-Path $TestDrive 'completions.ps1'), "`nthrow 'Redirected profile invoked the loader.'")
        [IO.File]::WriteAllText($runner, @'
$ErrorActionPreference = 'Stop'
if (-not [Console]::IsOutputRedirected) { throw 'Expected redirected output.' }
. (Join-Path $PSScriptRoot 'profile.ps1')
if ($env:OH_MY_DEVENV_COMPLETIONS_LOADED) { throw 'Redirected profile registered completions.' }
'@)
        (Invoke-NativeCommand @child).Stderr | Should -BeNullOrEmpty
    }
}

Describe 'Windows profile and backup boundaries' -Skip:(-not $IsWindows) {
    BeforeEach {
        $homeRoot = [IO.Directory]::CreateDirectory((Join-Path $TestDrive (New-Guid).ToString())).FullName
        $documents = [IO.Directory]::CreateDirectory((Join-Path $homeRoot 'redirected Documents')).FullName
        $profileFile = Join-Path $documents 'profile.ps1'
        $root = Join-Path $homeRoot 'backups'
        $settings = @{ ProfilePath = $profileFile; Destination = $homeRoot; BackupRoot = $root }
    }

    It 'protects an overlay before creation, through a junction, and through a profile link' {
        $slot = Join-Path $homeRoot 'overlays/private.ps1'
        Mock Read-LocalOverlay { @{ Location = '$HOME/overlays/private.ps1'; Match = 'exact'; Platform = 'windows' } }
        $settings.ProfilePath = $slot
        { Add-ManagedProfileLine @settings } | Should -Throw '*user-owned overlay*'
        (Join-Path $homeRoot 'overlays') | Should -Not -Exist
        $parent = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($slot)).FullName
        $alias = Join-Path $documents 'nested'
        $null = New-Item -ItemType Junction -Path $alias -Target $parent
        try {
            $settings.ProfilePath = Join-Path $alias 'private.ps1'
            { Add-ManagedProfileLine @settings } | Should -Throw '*user-owned overlay*'
            $slot | Should -Not -Exist
            [IO.File]::WriteAllText($slot, '# private')
            $null = [IO.File]::CreateSymbolicLink($profileFile, $slot)
            $settings.ProfilePath = $profileFile
            { Add-ManagedProfileLine @settings } | Should -Throw '*user-owned overlay*'
            { Remove-ManagedProfileLine -ProfilePath $profileFile -Destination $homeRoot -BackupPath 'unused' } |
                Should -Throw '*user-owned overlay*'
            [IO.File]::ReadAllText($slot) | Should -BeExactly '# private'
            $root | Should -Not -Exist
        } finally {
            [IO.File]::Delete($profileFile)
            [IO.Directory]::Delete($alias)
        }
    }

    It 'rejects a profile targeted by a user-owned overlay symlink' {
        Mock Read-LocalOverlay { @{ Location = '$HOME/overlays/profile.local.ps1'; Match = 'exact'; Platform = 'windows' } }
        $directory = [IO.Directory]::CreateDirectory((Join-Path $homeRoot 'overlays')).FullName
        $slot = Join-Path $directory 'profile.local.ps1'
        [IO.File]::WriteAllText($profileFile, '# original')
        $null = [IO.File]::CreateSymbolicLink($slot, $profileFile)
        try {
            { Add-ManagedProfileLine @settings } | Should -Throw '*user-owned overlay*'
            [IO.File]::ReadAllText($profileFile) | Should -BeExactly '# original'
            $root | Should -Not -Exist
        } finally { [IO.File]::Delete($slot) }
    }

    It 'returns the canonical profile path through a Documents junction' {
        [IO.File]::WriteAllText($profileFile, '# original')
        $alias = Join-Path $homeRoot 'Documents'
        $null = New-Item -ItemType Junction -Path $alias -Target $documents
        try {
            $resolved = Resolve-ProfileFile -ProfilePath (Join-Path $alias 'profile.ps1') -Destination $homeRoot
            $resolved.FullName | Should -Be $profileFile
        } finally { [IO.Directory]::Delete($alias) }
    }

    It 'does not publish or retain a partial profile backup' {
        [IO.File]::WriteAllText($profileFile, '# original')
        Mock Copy-Item {
            [IO.File]::WriteAllText($Destination, 'partial')
            throw 'Injected profile copy failure'
        }
        { Add-ManagedProfileLine @settings } | Should -Throw '*Injected profile copy failure*'
        [IO.Directory]::GetFileSystemEntries($root).Length | Should -Be 0
        [IO.File]::ReadAllText($profileFile) | Should -BeExactly '# original'
        [IO.File]::Delete($profileFile)
        { Backup-ExistingFile -Paths @($profileFile) -BackupRoot $root -BeforeProfileEdit } |
            Should -Throw '*profile no longer exists*'
    }

    It 'keeps the <_> snapshot private below a permissive parent' -ForEach @('profile', 'uninstall', 'first-run') {
        [void][IO.Directory]::CreateDirectory($root)
        $parentAcl = Get-Acl -LiteralPath $root
        $everyone = [Security.Principal.SecurityIdentifier]::new('S-1-1-0')
        $parentAcl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
            $everyone, 'Read', 'ContainerInherit, ObjectInherit', 'None', 'Allow'))
        Set-Acl -LiteralPath $root -AclObject $parentAcl
        [IO.File]::WriteAllText($profileFile, '# original')
        if ($_ -ceq 'profile') {
            Add-ManagedProfileLine @settings
            [IO.File]::ReadAllText($profileFile) | Should -Match '# oh-my-devenv'
        } else {
            Backup-ExistingFile -Paths @($profileFile) -BackupRoot $root -BeforeUninstall:($_ -ceq 'uninstall')
        }
        $runs = [IO.Directory]::GetDirectories($root)
        $runs.Length | Should -Be 1
        [IO.Path]::GetFileName($runs[0]) | Should -Not -Match '^\.staging-'
        $acl = Get-Acl -LiteralPath $runs[0]
        $acl.AreAccessRulesProtected | Should -BeTrue
        $rules = $acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])
        $rules.Count | Should -Be 1
        $rules[0].IsInherited | Should -BeFalse
        $rules[0].IdentityReference.Value | Should -Be ([Security.Principal.WindowsIdentity]::GetCurrent().User.Value)
        $rules[0].AccessControlType | Should -Be ([Security.AccessControl.AccessControlType]::Allow)
        $rules[0].FileSystemRights | Should -Be ([Security.AccessControl.FileSystemRights]::FullControl)
        $backup = Get-BackupPath -Path $profileFile -RunDirectory $runs[0]
        [IO.File]::ReadAllText($backup) | Should -BeExactly '# original'
    }
}

Describe 'Profile line' {
    BeforeEach {
        $profileFile = Join-Path $TestDrive 'redirected Documents/profile.ps1'
        $settings = @{
            ProfilePath = $profileFile
            Destination = Join-Path $TestDrive "home with ’ and ' apostrophes [test]"
            BackupRoot = Join-Path $TestDrive 'backups'
        }
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $profileFile))
        [IO.File]::Delete($profileFile)

        # The backup mapper has separate native drive tests.
        Mock Backup-ExistingFile {
            Copy-VerifiedFile -Source $Paths[0] -Destination (Join-Path $TestDrive 'backup.ps1')
            $TestDrive
        }
        Mock Get-BackupPath { Join-Path $TestDrive 'backup.ps1' }
        [IO.File]::Delete((Join-Path $TestDrive 'backup.ps1'))
    }

    It 'creates a missing profile and the line can run with a missing body' {
        Add-ManagedProfileLine @settings
        $line = Get-ManagedProfileLine -Destination $settings.Destination
        [IO.File]::ReadAllText($profileFile).TrimEnd() | Should -BeExactly $line
        { & ([scriptblock]::Create($line)) } | Should -Not -Throw
    }

    It 'safely quotes literal Windows paths in the dot-source line' {
        $body = Join-Path $settings.Destination '.config/oh-my-devenv/powershell/profile.ps1'
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $body))
        [IO.File]::WriteAllText($body, "'loaded'")
        $line = Get-ManagedProfileLine -Destination $settings.Destination
        & ([scriptblock]::Create($line)) | Should -BeExactly 'loaded'
        [IO.File]::Delete($body)
    }

    It 'keeps original bytes and removes only the line for <name>' -ForEach @(
        @{ Name = 'UTF-8'; Encoding = [Text.UTF8Encoding]::new($false); Ending = '' }
        @{ Name = 'UTF-8 BOM'; Encoding = [Text.UTF8Encoding]::new($true); Ending = "`r`n" }
        @{ Name = 'UTF-16 LE'; Encoding = [Text.UnicodeEncoding]::new($false, $true); Ending = "`n" }
        @{ Name = 'UTF-16 BE'; Encoding = [Text.UnicodeEncoding]::new($true, $true); Ending = "`r" }
    ) {
        $initial = $encoding.GetPreamble() + $encoding.GetBytes("# café 中$ending")
        [IO.File]::WriteAllBytes($profileFile, $initial)
        Add-ManagedProfileLine @settings
        $backup = [IO.File]::ReadAllBytes((Join-Path $TestDrive 'backup.ps1'))
        [Convert]::ToHexString($backup) | Should -BeExactly ([Convert]::ToHexString($initial))
        $after = [IO.File]::ReadAllBytes($profileFile)
        [Convert]::ToHexString($after, 0, $initial.Length) | Should -BeExactly ([Convert]::ToHexString($initial))

        Add-ManagedProfileLine @settings
        [Convert]::ToHexString([IO.File]::ReadAllBytes($profileFile)) | Should -BeExactly ([Convert]::ToHexString($after))
        Remove-ManagedProfileLine -ProfilePath $profileFile -Destination $settings.Destination `
            -BackupPath (Join-Path $TestDrive 'backup.ps1')
        $kept = "# café 中$ending"
        if (-not $ending) {
            $kept += [Environment]::NewLine
        }
        $expected = $encoding.GetPreamble() + $encoding.GetBytes($kept)
        [Convert]::ToHexString([IO.File]::ReadAllBytes($profileFile)) | Should -BeExactly ([Convert]::ToHexString($expected))
    }

    It 'fails on invalid UTF-8 without changing bytes' {
        [IO.File]::WriteAllBytes($profileFile, [byte[]]@(0xc3, 0x28))
        { Add-ManagedProfileLine @settings } | Should -Throw '*Invalid profile encoding*'
        [Convert]::ToHexString([IO.File]::ReadAllBytes($profileFile)) | Should -BeExactly 'C328'
    }

    It 'leaves the profile untouched when its backup fails' {
        [IO.File]::WriteAllText($profileFile, '# existing')
        Mock Copy-VerifiedFile { throw 'Fixture copy error' }
        { Add-ManagedProfileLine @settings } | Should -Throw '*Fixture copy error*'
        [IO.File]::ReadAllText($profileFile) | Should -BeExactly '# existing'
    }

    It 'reports the backup and preserves original content when append fails' -Skip:(-not $IsWindows) {
        [IO.File]::WriteAllText($profileFile, '# existing')
        $lock = [IO.File]::Open($profileFile, 'Open', 'Read', 'Read')
        try {
            { Add-ManagedProfileLine @settings } | Should -Throw '*Pre-edit backup*'
            [IO.File]::ReadAllText((Join-Path $TestDrive 'backup.ps1')) | Should -BeExactly '# existing'
        } finally {
            $lock.Dispose()
        }
        [IO.File]::ReadAllText($profileFile) | Should -BeExactly '# existing'
    }
}

Describe 'Shared local overlay manifest' {
    BeforeEach {
        $manifest = Join-Path $TestDrive 'local-overlays.tsv'
    }

    It 'reads the canonical manifest' {
        $canonical = Join-Path $PSScriptRoot '../../manifests/local-overlays.tsv'
        $overlays = @(Read-LocalOverlay -Manifest $canonical)
        $overlays.Count | Should -BeGreaterThan 0
        foreach ($overlay in $overlays) {
            $overlay.Id | Should -Not -BeNullOrEmpty
            $overlay.Example | Should -Match '\.example$'
            $overlay.Sensitivity | Should -BeIn @('standard', 'secret')
            $overlay.Platform | Should -BeIn @('unix', 'windows', 'both')
            $fixturePath = (Expand-LocalOverlayLocation -Location $overlay.Location).Replace('*', 'smoke')
            Test-LocalOverlay -RelativePath $fixturePath -Overlays $overlays | Should -BeTrue
        }
    }

    It 'rejects a managed file and a near miss for an exact overlay' {
        $row = 'fixture', 'fixture.example', '$HOME/.config/fixture/local.ps1', 'exact', 'windows', 'standard'
        [IO.File]::WriteAllText($manifest, ($row -join [char]9))
        $overlays = @(Read-LocalOverlay -Manifest $manifest)
        Test-LocalOverlay -RelativePath '.config/fixture/profile.ps1' -Overlays $overlays | Should -BeFalse
        Test-LocalOverlay -RelativePath '.config/fixture/local.ps1.bak' -Overlays $overlays | Should -BeFalse
    }

    It 'protects the destination-relative path for <Location>' -ForEach @(
        @{ Location = '$HOME/.fixture/profile.ps1'; RelativePath = '.fixture/profile.ps1' }
        @{ Location = '$XDG_CONFIG_HOME/fixture/local.ps1'; RelativePath = '.config/fixture/local.ps1' }
    ) {
        $row = 'fixture', 'fixture.example', $Location, 'exact', 'unix', 'standard'
        [IO.File]::WriteAllText($manifest, ($row -join [char]9))
        $overlays = @(Read-LocalOverlay -Manifest $manifest)
        Expand-LocalOverlayLocation -Location $overlays[0].Location | Should -BeExactly $RelativePath
        Test-LocalOverlay -RelativePath $RelativePath -Overlays $overlays | Should -BeTrue
    }

    It 'rejects a missing manifest' {
        { Read-LocalOverlay -Manifest (Join-Path $TestDrive 'missing.tsv') } | Should -Throw
    }

    It 'rejects <Fields>' -ForEach @(
        @{ Fields = @('exact', 'both'); Expected = '*Expected six overlay fields*' }
        @{ Fields = @('exact', 'both', 'Secret'); Expected = '*Invalid overlay*' }
        @{ Fields = @('invalid', 'both', 'standard'); Expected = '*Invalid overlay*' }
        @{ Fields = @('exact', 'Windows', 'standard'); Expected = '*Invalid overlay*' }
    ) {
        $row = @('broken', 'broken.example', '$HOME/.broken') + $Fields
        [IO.File]::WriteAllText($manifest, ($row -join [char]9))
        { Read-LocalOverlay -Manifest $manifest } | Should -Throw $Expected
    }

    It 'rejects duplicate IDs, examples, and locations' -ForEach @(
        @{ Row = @('first', 'second.example', '$HOME/.second', 'exact', 'both', 'standard') }
        @{ Row = @('second', 'first.example', '$HOME/.second', 'exact', 'both', 'standard') }
        @{ Row = @('second', 'second.example', '$HOME/.first', 'exact', 'both', 'standard') }
    ) {
        $first = 'first', 'first.example', '$HOME/.first', 'exact', 'unix', 'standard' -join [char]9
        [IO.File]::WriteAllLines($manifest, @($first, ($row -join "`t")))
        { Read-LocalOverlay -Manifest $manifest } | Should -Throw '*Duplicate overlay*'
    }

    It 'releases the manifest for immediate rewrite after successful and failed parsing' {
        $row = 'first', 'first.example', '$HOME/.first', 'exact', 'windows', 'standard' -join [char]9
        [IO.File]::WriteAllLines($manifest, @($row))
        @(Read-LocalOverlay -Manifest $manifest).Count | Should -Be 1
        [IO.File]::WriteAllLines($manifest, @($row, $row))
        { Read-LocalOverlay -Manifest $manifest } | Should -Throw '*Duplicate overlay*'

        # Request exclusive access so a leaked reader also fails this test on Unix.
        $writer = [IO.File]::Open($manifest, 'Open', 'Write', 'None')
        $writer.Dispose()
        [IO.File]::WriteAllLines($manifest, @($row))
        @(Read-LocalOverlay -Manifest $manifest).Count | Should -Be 1
    }
}
