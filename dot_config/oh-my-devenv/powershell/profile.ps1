#Requires -Version 7.6

[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingInvokeExpression', '',
    Justification = 'Apply PowerShell initialization emitted by the installed mise, Oh My Posh, and zoxide executables.')]
param()

$ohMyDevenvGo = & {
    . (Join-Path $PSScriptRoot 'environment.ps1')
    Read-ManagedGoStack -Path (Join-Path $PSScriptRoot 'stack-go.txt')
}
$ohMyDevenvGoPathWarnings = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)

# Interactive hosts import PSReadLine before the profile runs; script hosts skip this.
# Match the Emacs line editing and menu completion of the Unix Oh My Zsh baseline. Set the edit
# mode first, because changing it resets key handlers that later initialization adds.
if (Get-Module -Name PSReadLine) {
    Set-PSReadLineOption -EditMode Emacs
    Set-PSReadLineKeyHandler -Chord Tab -Function MenuComplete
    Set-PSReadLineKeyHandler -Chord UpArrow -Function HistorySearchBackward
    Set-PSReadLineKeyHandler -Chord DownArrow -Function HistorySearchForward
    Set-PSReadLineKeyHandler -Chord Ctrl+e -BriefDescription EndOfLineOrAcceptSuggestion -ScriptBlock {
        param($key, $arg)
        $line = $null
        $cursor = 0
        [Microsoft.PowerShell.PSConsoleReadLine]::GetBufferState([ref]$line, [ref]$cursor)
        if ($null -ne $line -and $cursor -lt $line.Length) {
            [Microsoft.PowerShell.PSConsoleReadLine]::EndOfLine($key, $arg)
        } else {
            [Microsoft.PowerShell.PSConsoleReadLine]::AcceptSuggestion($key, $arg)
        }
    }
}

$ohMyDevenvInteractive = $env:OH_MY_DEVENV_PROBE_PROMPT -ceq '1' -or
    (-not [Console]::IsInputRedirected -and -not [Console]::IsOutputRedirected)
$ohMyDevenvLocalData = if ($env:OH_MY_DEVENV_PROBE_PROMPT -ceq '1' -and $env:OH_MY_DEVENV_PROBE_COMPLETION_LOCAL_DATA) {
    $env:OH_MY_DEVENV_PROBE_COMPLETION_LOCAL_DATA
} else {
    [Environment]::GetFolderPath('LocalApplicationData')
}

$ohMyDevenvMiseActivation = & {
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'

    . (Join-Path $PSScriptRoot 'environment.ps1')
    $managedPath = @(Get-ManagedProfilePathEntry -Go:$ohMyDevenvGo -GoPathWarnings $ohMyDevenvGoPathWarnings)
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $env:PATH = ($managedPath + ($env:PATH -split ';') |
        Where-Object { $_ -and $seen.Add($_) }) -join ';'
    $env:BAT_THEME = 'TwoDark'
    $mise = Get-PathApplication -Name mise -Optional
    if ($mise) {
        . (Join-Path $PSScriptRoot 'init-cache.ps1')
        $init = @{ Executable = $mise.Source; Arguments = @('activate', 'pwsh') }
        if ($ohMyDevenvInteractive) { Get-ToolInitScript @init -LocalData $ohMyDevenvLocalData }
        else { Get-NativeToolInitScript @init }
    }
}
if ($ohMyDevenvMiseActivation) {
    Invoke-Expression -Command $ohMyDevenvMiseActivation
}
Remove-Variable -Name ohMyDevenvMiseActivation

$env:OH_MY_DEVENV_POSH_CONFIG = $null
if ($env:OH_MY_DEVENV_PROBE_PROMPT -ceq '1') {
    Set-Variable -Name ohMyDevenvProbePoshSource -Scope Global -Value $null
}
$ohMyDevenvPreviousErrorAction = $ErrorActionPreference
$ohMyDevenvActivatingPosh = $false
try {
    $ohMyDevenvPoshActivation = & {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'

        # Script hosts with redirected streams do not need a prompt.
        if (-not $ohMyDevenvInteractive) { return }

        . (Join-Path $PSScriptRoot 'environment.ps1')
        $posh = Get-PathApplication -Name oh-my-posh -Optional
        if ($posh) {
            . (Join-Path $PSScriptRoot 'init-cache.ps1')
            $theme = Join-Path $PSScriptRoot 'robbyrussell.omp.json'
            if (-not (Test-Path -LiteralPath $theme -PathType Leaf)) {
                throw "Oh My Posh theme '$theme' is missing. Run chezmoi apply."
            }
            $activation = Get-NativeToolInitScript -Executable $posh.Source -Arguments @('init', 'pwsh', '--config', $theme)
            if ($env:OH_MY_DEVENV_PROBE_PROMPT -ceq '1') {
                Set-Variable -Name ohMyDevenvProbePoshSource -Scope Global -Value $posh.Source
            }
            if ([string]::IsNullOrWhiteSpace($activation)) { throw 'Oh My Posh returned an empty init script.' }
            $activation
        }
    }
    if ($ohMyDevenvPoshActivation) {
        $ohMyDevenvHadPrompt = Test-Path -LiteralPath 'Function:\prompt'
        $ohMyDevenvPreviousPrompt = if ($ohMyDevenvHadPrompt) { $Function:prompt } else { $null }
        $ohMyDevenvPreviousPoshSessionId = $env:POSH_SESSION_ID
        $ohMyDevenvPreviousPoshConfig = $env:POSH_CONFIG
        $ErrorActionPreference = 'Stop'
        $ohMyDevenvActivatingPosh = $true
        $env:POSH_SESSION_ID = $null
        $env:POSH_CONFIG = $null
        Invoke-Expression -Command $ohMyDevenvPoshActivation
        $ohMyDevenvCurrentPrompt = if (Test-Path -LiteralPath 'Function:\prompt') { $Function:prompt } else { $null }
        if (-not $env:POSH_SESSION_ID -or
            $null -eq $ohMyDevenvCurrentPrompt -or $ohMyDevenvCurrentPrompt -eq $ohMyDevenvPreviousPrompt) {
            throw 'Oh My Posh did not set the session, theme, or prompt.'
        }
        if (-not $env:POSH_CONFIG) { throw 'Oh My Posh init did not set POSH_CONFIG. Run omd check.' }
        # Capture the init script's resolved config before the local overlay can replace the prompt.
        $env:OH_MY_DEVENV_POSH_CONFIG = $env:POSH_CONFIG
    }
} catch {
    if ($ohMyDevenvActivatingPosh) {
        if ($ohMyDevenvHadPrompt) { $Function:prompt = $ohMyDevenvPreviousPrompt }
        elseif (Test-Path -LiteralPath 'Function:\prompt') { Remove-Item -LiteralPath 'Function:\prompt' -ErrorAction Ignore }
        $env:POSH_SESSION_ID = $ohMyDevenvPreviousPoshSessionId
        $env:POSH_CONFIG = $ohMyDevenvPreviousPoshConfig
    }
    $env:OH_MY_DEVENV_POSH_CONFIG = $null
    Write-Warning "Skipped Oh My Posh initialization. $($_.Exception.Message)"
} finally {
    $ErrorActionPreference = $ohMyDevenvPreviousErrorAction
    Remove-Variable -Name ohMyDevenvActivatingPosh, ohMyDevenvPoshActivation, ohMyDevenvHadPrompt,
        ohMyDevenvPreviousPrompt, ohMyDevenvCurrentPrompt, ohMyDevenvPreviousPoshSessionId,
        ohMyDevenvPreviousPoshConfig, ohMyDevenvPreviousErrorAction -ErrorAction Ignore
}

if (Get-Module -Name PSReadLine) {
    & {
        . (Join-Path $PSScriptRoot 'environment.ps1')
        $fzf = Get-PathApplication -Name fzf -Optional
        if (-not $fzf) { return }

        $invokeFzf = {
            param([string[]]$Options, [string[]]$InputLines)

            # Keep fzf fullscreen for non-ASCII keyboard input on Windows (fzf #3799).
            $Options += '--no-height'
            $PSNativeCommandUseErrorActionPreference = $false
            $encoding = [Console]::OutputEncoding
            $OutputEncoding = [Text.UTF8Encoding]::new($false)
            $defaultCommand = $env:FZF_DEFAULT_COMMAND
            try {
                [Console]::OutputEncoding = $OutputEncoding
                if ($PSBoundParameters.ContainsKey('InputLines')) {
                    $selection = $InputLines | & $fzf.Source @Options
                } else {
                    # Use the walker with console input, regardless of the standalone fzf command.
                    $env:FZF_DEFAULT_COMMAND = $null
                    $selection = & $fzf.Source @Options
                }
                if ($LASTEXITCODE -eq 0) { return $selection }
                if ($LASTEXITCODE -notin 1, 130) {
                    throw "fzf exited with code $LASTEXITCODE."
                }
            } finally {
                [Console]::OutputEncoding = $encoding
                $env:FZF_DEFAULT_COMMAND = $defaultCommand
            }
        }.GetNewClosure()

        Set-PSReadLineKeyHandler -Chord Ctrl+r -BriefDescription FzfHistory -ScriptBlock {
            $history = [Microsoft.PowerShell.PSConsoleReadLine]::GetHistoryItems()
            $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
            $candidates = for ($i = $history.Count - 1; $i -ge 0; $i--) {
                $command = $history[$i].CommandLine
                if ($seen.Add($command)) {
                    # Keep each candidate on one line. Use its index to recover the exact command.
                    "$i`t$($command -replace '\r?\n', ' ↵ ')"
                }
            }
            if (-not $candidates) { return }

            $line = $null
            $cursor = 0
            [Microsoft.PowerShell.PSConsoleReadLine]::GetBufferState([ref]$line, [ref]$cursor)
            $options = @('--scheme=history', '--delimiter=\t', '--nth=2..', '--multi', '--highlight-line',
                '--bind=ctrl-r:toggle-sort', "--query=$($line.Substring(0, $cursor))")
            $commands = foreach ($selection in (& $invokeFzf -Options $options -InputLines $candidates)) {
                if ($selection -match '^([0-9]+)\t' -and [int]$Matches[1] -lt $history.Count) {
                    $history[[int]$Matches[1]].CommandLine
                }
            }
            if ($commands) {
                [Microsoft.PowerShell.PSConsoleReadLine]::Replace(0, $line.Length, ($commands -join "`n"))
            }
            [Microsoft.PowerShell.PSConsoleReadLine]::InvokePrompt()
        }.GetNewClosure()

        Set-PSReadLineKeyHandler -Chord Ctrl+t -BriefDescription FzfPath -ScriptBlock {
            if ((Get-Location).Provider.Name -ne 'FileSystem') { return }
            $paths = foreach ($path in (& $invokeFzf -Options @('--reverse', '--scheme=path', '--walker=file,dir,follow,hidden', '--multi'))) {
                if ($path -cmatch '^[\p{L}_./\\][\p{L}\p{N}_./\\:-]*$') { $path }
                else { "'" + [Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent($path) + "'" }
            }
            if ($paths) {
                [Microsoft.PowerShell.PSConsoleReadLine]::Insert(($paths -join ' ') + ' ')
            }
            [Microsoft.PowerShell.PSConsoleReadLine]::InvokePrompt()
        }.GetNewClosure()

        Set-PSReadLineKeyHandler -Chord Alt+c -BriefDescription FzfDirectory -ScriptBlock {
            if ((Get-Location).Provider.Name -ne 'FileSystem') { return }
            $directory = & $invokeFzf -Options @('--reverse', '--scheme=path', '--walker=dir,follow,hidden', '+m')
            if ($directory) { Set-Location -LiteralPath $directory }
            [Microsoft.PowerShell.PSConsoleReadLine]::InvokePrompt()
        }.GetNewClosure()
    }
}

$env:OH_MY_DEVENV_COMPLETIONS_LOADED = $null
if ($ohMyDevenvInteractive) {
    & {
        Set-StrictMode -Version Latest
        $syncDirectory = [EventHandler[Management.Automation.LocationChangedEventArgs]] {
            $location = Get-Location
            if ($location.Provider.Name -eq 'FileSystem' -and [IO.Directory]::Exists($location.ProviderPath)) {
                try {
                    [Environment]::CurrentDirectory = $location.ProviderPath
                } catch [IO.DirectoryNotFoundException] {
                    # The directory disappeared after the existence check.
                    return
                }
            }
        }
        # Replace only our own delegate when the profile is reloaded.
        $commands = $ExecutionContext.SessionState.InvokeCommand
        $previous = Get-Variable -Name ohMyDevenvSyncDirectory -Scope Global -ValueOnly -ErrorAction Ignore
        $others = [Delegate]::Remove($commands.LocationChangedAction, $previous)
        $commands.LocationChangedAction = [Delegate]::Combine($others, $syncDirectory)
        Set-Variable -Name ohMyDevenvSyncDirectory -Scope Global -Value $syncDirectory
        $syncDirectory.Invoke($null, $null)
    }

    & {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        . (Join-Path $PSScriptRoot 'completions.ps1')
        # The completion and init directories share a parent. An unsafe parent must not break login.
        try { Register-OwnedPowerShellCompletion -LocalData $ohMyDevenvLocalData }
        catch { Write-Warning $_.Exception.Message; return }
        $env:OH_MY_DEVENV_COMPLETIONS_LOADED = '1'
    }
}

if ($env:OH_MY_DEVENV_PROBE_PROMPT -cne '1' -and
    ($ohMyDevenvInteractive -or $env:OH_MY_DEVENV_TEST_LOAD_SECRETS -ceq '1')) {
    $ohMyDevenvLocalSecrets = Join-Path $PSScriptRoot 'secrets.local.ps1'
    $ohMyDevenvLoadSecrets = & {
        $ErrorActionPreference = 'Stop'
        try {
            . (Join-Path $PSScriptRoot 'overlay-audit.ps1')
            $audit = Get-OverlayFileAudit -Path $ohMyDevenvLocalSecrets -Secrets
            if ($null -ne $audit -and $audit.BroadGrant) { throw 'The secrets overlay has a broad access grant.' }
            $null -ne $audit
        } catch {
            Write-Warning "Skipped unsafe secrets overlay '$ohMyDevenvLocalSecrets'."
            $false
        }
    }
    if ($ohMyDevenvLoadSecrets) {
        . $ohMyDevenvLocalSecrets
    }
    Remove-Variable -Name ohMyDevenvLocalSecrets, ohMyDevenvLoadSecrets
}
$ohMyDevenvLocalProfile = Join-Path $PSScriptRoot 'profile.local.ps1'
$ohMyDevenvLoadProfile = & {
    $ErrorActionPreference = 'Stop'
    try {
        . (Join-Path $PSScriptRoot 'overlay-audit.ps1')
        $null -ne (Get-OverlayFileAudit -Path $ohMyDevenvLocalProfile -AllowSymlink)
    } catch {
        Write-Warning "Skipped unsafe profile overlay '$ohMyDevenvLocalProfile'."
        $false
    }
}
if ($ohMyDevenvLoadProfile) {
    . $ohMyDevenvLocalProfile
}
Remove-Variable -Name ohMyDevenvLocalProfile, ohMyDevenvLoadProfile
& {
    . (Join-Path $PSScriptRoot 'environment.ps1')
    $pathKeys = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($entry in ($env:PATH -split ';')) {
        [void]$pathKeys.Add((ConvertTo-PathKey -Path $entry))
    }
    $missing = @(Get-ManagedProfilePathEntry -Go:$ohMyDevenvGo -GoPathWarnings $ohMyDevenvGoPathWarnings |
        Where-Object { $pathKeys.Add((ConvertTo-PathKey -Path $_)) })
    if ($missing.Count) {
        $env:PATH = ($missing + $env:PATH) -join ';'
    }
}
if ($ohMyDevenvGoPathWarnings.Count) { Write-Warning ($ohMyDevenvGoPathWarnings -join "`n") }
Remove-Variable -Name ohMyDevenvGo, ohMyDevenvGoPathWarnings

# Wrap the final prompt so that a prompt defined by the local overlay also tracks directories.
$ohMyDevenvZoxideActivation = & {
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'

    . (Join-Path $PSScriptRoot 'environment.ps1')
    $zoxide = Get-PathApplication -Name zoxide -Optional
    if ($zoxide) {
        . (Join-Path $PSScriptRoot 'init-cache.ps1')
        $init = @{ Executable = $zoxide.Source; Arguments = @('init', 'powershell') }
        if ($ohMyDevenvInteractive) { Get-ToolInitScript @init -LocalData $ohMyDevenvLocalData }
        else { Get-NativeToolInitScript @init }
    }
}
if ($ohMyDevenvZoxideActivation) {
    # zoxide 0.10.0 leaves its guard set when another initializer replaces prompt.
    # Its active wrapper ends with a standalone call to __zoxide_hook.
    if ((Get-Variable -Name __zoxide_hooked -Scope Global -ValueOnly -ErrorAction Ignore) -eq 1 -and
        [string]$Function:prompt -cnotmatch '(?m)^\s*\$null = __zoxide_hook\s*\z') {
        Set-Variable -Name __zoxide_hooked -Scope Global -Value 0
    }
    Invoke-Expression -Command $ohMyDevenvZoxideActivation
    if (-not $env:_ZO_FZF_OPTS) {
        # Keep the zoxide 0.10.0 picker defaults with fullscreen for Windows input.
        $env:_ZO_FZF_OPTS = @(
            '--exact', '--no-sort', '--bind=ctrl-z:ignore,btab:up,tab:down', '--cycle', '--keep-right'
            '--border=sharp', '--no-height', '--info=inline', '--layout=reverse', '--tabstop=1', '--exit-0'
        ) -join ' '
    }
}
Remove-Variable -Name ohMyDevenvZoxideActivation, ohMyDevenvLocalData, ohMyDevenvInteractive
$env:OH_MY_DEVENV_PROFILE_LOADED = '1'
