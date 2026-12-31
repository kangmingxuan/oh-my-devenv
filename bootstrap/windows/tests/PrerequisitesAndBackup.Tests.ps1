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
        $directiveSites = @(
            'dot_local/bin/omd.ps1'
            'bootstrap/windows/omd.ps1'
            'bootstrap/windows/tests/Omd.Tests.ps1'
            'bootstrap/windows/tests/Invoke-Tests.ps1'
        )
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
