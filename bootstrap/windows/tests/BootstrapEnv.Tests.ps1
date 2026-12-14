BeforeAll {
    . (Join-Path $PSScriptRoot '../bootstrap-env.ps1')
}

Describe 'Data-only bootstrap settings' {
    BeforeEach {
        $dataPath = Join-Path $TestDrive 'bootstrap.env'
        Remove-Item -LiteralPath $dataPath -ErrorAction SilentlyContinue
        $manifest = Join-Path $TestDrive 'bootstrap-env.tsv'
        [IO.File]::WriteAllText($manifest, "FIXTURE_URL`turl`tboth`nFIXTURE_UNIX`tflag`tunix`nFIXTURE_WINDOWS`tflag`twindows`n")
    }

    It 'accepts CRLF, comments, blank lines, and a final assignment without a line break' {
        [IO.File]::WriteAllText($dataPath, "`r`n `t# comment`r`nFIXTURE_URL=https://file.example.invalid/a/b`r`nFIXTURE_WINDOWS=1")
        $values = Read-BootstrapEnvironment -Path $dataPath -Manifest $manifest
        $values.Count | Should -Be 2
        $values['FIXTURE_URL'] | Should -BeExactly 'https://file.example.invalid/a/b'
        $values['FIXTURE_WINDOWS'] | Should -BeExactly '1'
    }

    It 'accepts an absent or empty file' {
        Remove-Item -LiteralPath $dataPath -ErrorAction SilentlyContinue
        (Read-BootstrapEnvironment -Path $dataPath -Manifest $manifest).Count | Should -Be 0
        [IO.File]::WriteAllText($dataPath, '')
        (Read-BootstrapEnvironment -Path $dataPath -Manifest $manifest).Count | Should -Be 0
    }

    It 'rejects a directory' {
        $directory = Join-Path $TestDrive 'not-a-file.env'
        [void][IO.Directory]::CreateDirectory($directory)
        { Read-BootstrapEnvironment -Path $directory -Manifest $manifest } | Should -Throw '*expected a regular file*Move it aside*'
    }

    It 'rejects a symbolic link and a dangling link' {
        $target = Join-Path $TestDrive 'settings-target'
        [IO.File]::WriteAllText($target, 'FIXTURE_WINDOWS=1')
        $null = [IO.File]::CreateSymbolicLink($dataPath, $target)
        { Read-BootstrapEnvironment -Path $dataPath -Manifest $manifest } | Should -Throw '*expected a regular file*'
        [IO.File]::Delete($target)
        { Read-BootstrapEnvironment -Path $dataPath -Manifest $manifest } | Should -Throw '*expected a regular file*'
    }

    It 'rejects <case> without applying or exposing any values' -ForEach @(
        @{ Case = 'an unknown key'; Assignment = 'UNKNOWN=value-do-not-print'; Key = 'UNKNOWN'; Reason = 'unknown key' }
        @{ Case = 'a wrong-platform key'; Assignment = 'FIXTURE_UNIX=value-do-not-print'; Key = 'FIXTURE_UNIX'; Reason = 'key is unavailable on Windows' }
        @{ Case = 'a duplicate key'; Assignment = 'FIXTURE_WINDOWS=value-do-not-print'; Key = 'FIXTURE_WINDOWS'; Reason = 'duplicate key' }
        @{ Case = 'export'; Assignment = 'export FIXTURE_URL=value-do-not-print'; Key = 'FIXTURE_URL'; Reason = 'expected literal KEY=VALUE' }
        @{ Case = 'whitespace in the key'; Assignment = 'FIXTURE_URL =value-do-not-print'; Key = '<assignment>'; Reason = 'expected literal KEY=VALUE' }
        @{ Case = 'a malformed line'; Assignment = 'value-do-not-print'; Key = '<assignment>'; Reason = 'expected literal KEY=VALUE' }
        @{ Case = 'double quotes'; Assignment = 'FIXTURE_URL="https://value-do-not-print.invalid/"'; Key = 'FIXTURE_URL'; Reason = 'expected a literal HTTPS URL' }
        @{ Case = 'single quotes'; Assignment = "FIXTURE_URL='https://value-do-not-print.invalid/'"; Key = 'FIXTURE_URL'; Reason = 'expected a literal HTTPS URL' }
        @{ Case = 'dollar expansion'; Assignment = 'FIXTURE_URL=$value-do-not-print'; Key = 'FIXTURE_URL'; Reason = 'expected a literal HTTPS URL' }
        @{ Case = 'command expansion'; Assignment = 'FIXTURE_URL=$(value-do-not-print)'; Key = 'FIXTURE_URL'; Reason = 'expected a literal HTTPS URL' }
        @{ Case = 'backticks'; Assignment = 'FIXTURE_URL=`value-do-not-print`'; Key = 'FIXTURE_URL'; Reason = 'expected a literal HTTPS URL' }
        @{ Case = 'a NUL'; Assignment = "FIXTURE_URL=https://value-do-not-print.invalid/`0suffix"; Key = 'FIXTURE_URL'; Reason = 'expected literal KEY=VALUE' }
        @{ Case = 'HTTP'; Assignment = 'FIXTURE_URL=http://value-do-not-print.invalid'; Key = 'FIXTURE_URL'; Reason = 'expected a literal HTTPS URL' }
        @{ Case = 'userinfo'; Assignment = 'FIXTURE_URL=https://user@value-do-not-print.invalid'; Key = 'FIXTURE_URL'; Reason = 'expected a literal HTTPS URL' }
        @{ Case = 'whitespace'; Assignment = 'FIXTURE_URL=https://value-do-not-print.invalid/a b'; Key = 'FIXTURE_URL'; Reason = 'expected a literal HTTPS URL' }
        @{ Case = 'a fragment'; Assignment = 'FIXTURE_URL=https://value-do-not-print.invalid/#fragment'; Key = 'FIXTURE_URL'; Reason = 'expected a literal HTTPS URL' }
        @{ Case = 'a query'; Assignment = 'FIXTURE_URL=https://value-do-not-print.invalid/?query'; Key = 'FIXTURE_URL'; Reason = 'expected a literal HTTPS URL' }
        @{ Case = 'an empty domain label'; Assignment = 'FIXTURE_URL=https://value-do-not-print..invalid'; Key = 'FIXTURE_URL'; Reason = 'expected a literal HTTPS URL' }
        @{ Case = 'a malformed URL escape'; Assignment = 'FIXTURE_URL=https://value-do-not-print.invalid/%ZZ'; Key = 'FIXTURE_URL'; Reason = 'expected a literal HTTPS URL' }
        @{ Case = 'an empty value'; Assignment = 'FIXTURE_URL='; Key = 'FIXTURE_URL'; Reason = 'expected a literal HTTPS URL' }
    ) {
        $old = $env:FIXTURE_WINDOWS
        try {
            $env:FIXTURE_WINDOWS = 'process'
            [IO.File]::WriteAllText($dataPath, "FIXTURE_WINDOWS=1`n$assignment`n")
            $message = try { Read-BootstrapEnvironment -Path $dataPath -Manifest $manifest | Out-Null; $null } catch { $_.Exception.Message }
            $message | Should -Match ([regex]::Escape("'$dataPath' on line 2 (${key}): $reason"))
            $message | Should -Match 'Edit the line or move the file aside before retrying\.'
            $message | Should -Not -Match 'value-do-not-print'
            $env:FIXTURE_WINDOWS | Should -BeExactly 'process'
        } finally { $env:FIXTURE_WINDOWS = $old }
    }

    It 'rejects a flag value other than 1' {
        [IO.File]::WriteAllText($dataPath, 'FIXTURE_WINDOWS=0')
        { Read-BootstrapEnvironment -Path $dataPath -Manifest $manifest } | Should -Throw '*expected flag value 1*'
    }

    It 'rejects malformed or duplicate rules' -ForEach @(
        @{ Row = "BAD`tbogus`tboth" }
        @{ Row = "BAD`tflag`tbogus" }
        @{ Row = "FIXTURE_UNIX`tflag`tunix" }
        @{ Row = "BAD`tflag`tboth`textra" }
    ) {
        [IO.File]::WriteAllText($manifest, "FIXTURE_UNIX`tflag`tunix`n$row`n")
        [IO.File]::WriteAllText($dataPath, '')
        { Read-BootstrapEnvironment -Path $dataPath -Manifest $manifest } |
            Should -Throw '*Invalid or duplicate bootstrap environment rule*on line 2*'
    }

    It 'validates before running the action and restores its process settings on exit' {
        $manifests = Join-Path $PSScriptRoot '../../manifests'
        $destination = Join-Path $TestDrive 'destination'
        $overlay = Read-LocalOverlay -Manifest (Join-Path $manifests 'local-overlays.tsv') |
            Where-Object { $_.Id -ceq 'bootstrap_env' }
        $data = Join-Path $destination (Expand-LocalOverlayLocation -Location $overlay.Location)
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $data))
        $rule = [IO.File]::ReadAllLines((Join-Path $manifests 'bootstrap-env.tsv')) |
            Where-Object { $_ -cmatch '\A[A-Z_][A-Z0-9_]*\t(url|flag)\t(windows|both)\z' } | Select-Object -First 1
        $name, $kind = $rule.Split("`t", 3)[0..1]
        $fileValue = if ($kind -ceq 'flag') { '1' } else { 'https://file.example.invalid/' }
        $old = [Environment]::GetEnvironmentVariable($name, 'Process')
        try {
            Set-Item -LiteralPath "Env:$name" -Value 'process'
            [IO.File]::WriteAllText($data, "$name=$fileValue`n$name=`n")
            { Invoke-WithBootstrapEnvironment -Destination $destination -Action { throw 'Action ran' } } |
                Should -Throw '*duplicate key*'
            [Environment]::GetEnvironmentVariable($name, 'Process') | Should -BeExactly 'process'
            [IO.File]::WriteAllText($data, "$name=$fileValue`n")
            (Invoke-WithBootstrapEnvironment -Destination $destination -Action { [Environment]::GetEnvironmentVariable($name, 'Process') }) |
                Should -BeExactly $fileValue
            { Invoke-WithBootstrapEnvironment -Destination $destination -Action { throw 'Action failed' } } |
                Should -Throw '*Action failed*'
            [Environment]::GetEnvironmentVariable($name, 'Process') | Should -BeExactly 'process'
            Set-Item -LiteralPath "Env:$name" -Value $null
            Invoke-WithBootstrapEnvironment -Destination $destination -Action { }
            $null -eq [Environment]::GetEnvironmentVariable($name, 'Process') | Should -BeTrue
        } finally { Set-Item -LiteralPath "Env:$name" -Value $old }
    }
}
