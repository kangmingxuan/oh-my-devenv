#Requires -Version 7.6

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-SecretsOverlayBroadSid {
    'S-1-1-0', 'S-1-5-11', 'S-1-5-32-545', 'S-1-5-32-546'
}

function ConvertTo-OverlayExtendedPath {
    param([string]$FullPath)

    if ($FullPath.StartsWith('\\?\', [StringComparison]::Ordinal)) { return $FullPath }
    if ($FullPath.StartsWith('\\.\', [StringComparison]::Ordinal)) { return '\\?\' + $FullPath.Substring(4) }
    if ($FullPath.StartsWith('\\', [StringComparison]::Ordinal)) { return '\\?\UNC\' + $FullPath.Substring(2) }
    '\\?\' + $FullPath
}

function Get-OverlayFileAudit {
    param([string]$Path, [switch]$Secrets, [switch]$AllowSymlink)

    try {
        # Check from HOME down before probing the leaf. Alternate checker
        # destinations have their own parent walk rooted at the destination.
        $parent = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($HOME))
        $relative = [IO.Path]::GetRelativePath($parent, $Path)
        if (-not [IO.Path]::IsPathRooted($relative) -and $relative -notmatch '^\.\.([\\/]|$)') {
            foreach ($segment in $relative -split '[\\/]') {
                $attributes = [IO.File]::GetAttributes($parent)
                if (-not ($attributes -band [IO.FileAttributes]::Directory) -or
                    (($attributes -band [IO.FileAttributes]::ReparsePoint) -and
                        $null -ne [IO.Directory]::ResolveLinkTarget($parent, $false))) {
                    throw "Expected a regular directory at '$parent'. Move it aside before retrying."
                }
                $parent = [IO.Path]::Combine($parent, $segment)
            }
        }
        $attributes = [IO.File]::GetAttributes($Path)
    } catch [IO.FileNotFoundException], [IO.DirectoryNotFoundException] {
        return
    }
    $regularFileError = "Expected a regular file at '$Path'. Move it aside before retrying."
    $nonFileAttributes = [IO.FileAttributes]::Directory -bor [IO.FileAttributes]::Device
    if ($attributes -band $nonFileAttributes) { throw $regularFileError }

    # A reparse point with no link target can be a OneDrive placeholder.
    if ($attributes -band [IO.FileAttributes]::ReparsePoint) {
        try {
            if ($null -ne [IO.File]::ResolveLinkTarget($Path, $false)) {
                if ($Secrets -or -not $AllowSymlink) { throw $regularFileError }
                # .NET keeps the final path's extended prefix when the link path has one.
                $linkPath = if ($IsWindows) { ConvertTo-OverlayExtendedPath -FullPath ([IO.Path]::GetFullPath($Path)) }
                else { $Path }
                $target = [IO.File]::ResolveLinkTarget($linkPath, $true)
                $targetAttributes = [IO.File]::GetAttributes($target.FullName)
                if (($targetAttributes -band $nonFileAttributes) -or
                    (($targetAttributes -band [IO.FileAttributes]::ReparsePoint) -and
                        $null -ne [IO.File]::ResolveLinkTarget($target.FullName, $false))) {
                    throw $regularFileError
                }
            }
        } catch {
            throw $regularFileError
        }
    }
    $broadGrant = if ($Secrets) {
        $broadSids = @(Get-SecretsOverlayBroadSid)
        $acl = Get-Acl -LiteralPath $Path
        foreach ($rule in $acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])) {
            if ($rule.AccessControlType -eq 'Allow' -and $rule.IdentityReference.Value -cin $broadSids) {
                $rule.IdentityReference.Value
                break
            }
        }
    }
    @{ BroadGrant = $broadGrant }
}
