#Requires -Version 7.6

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-SecretsOverlayBroadSid {
    'S-1-1-0', 'S-1-5-11', 'S-1-5-32-545', 'S-1-5-32-546'
}

function Get-OverlayFileAudit {
    param([string]$Path, [switch]$Secrets)

    try {
        $attributes = [IO.File]::GetAttributes($Path)
    } catch [IO.FileNotFoundException], [IO.DirectoryNotFoundException] {
        return
    }
    if (($attributes -band [IO.FileAttributes]::Directory) -or
        (($attributes -band [IO.FileAttributes]::ReparsePoint) -and
            $null -ne [IO.File]::ResolveLinkTarget($Path, $false))) {
        throw "Expected a regular file at '$Path'. Move it aside before retrying."
    }
    # A reparse point with no link target can be a OneDrive placeholder.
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
