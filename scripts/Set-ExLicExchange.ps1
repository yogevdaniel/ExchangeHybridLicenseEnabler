# Child process used by the deploy and remove scripts for Exchange Online RBAC.
param(
    [Parameter(Mandatory)][ValidateSet('Install', 'Remove')][string]$Mode,
    [Parameter(Mandatory)][string]$Prefix,
    [Parameter(Mandatory)][string]$Organization,
    [string]$AppId,
    [string]$ObjectId,
    [string]$AuthAppId,
    [string]$CertificateThumbprint,
    [switch]$Device,
    [Parameter(Mandatory)][string]$ResultFile
)
$ErrorActionPreference = 'Stop'
$result = @{}
$stage = 'connect'
try {
    # An old PowerShellGet 1.x in the user's modules creates $PSHOME\Scripts when elevated, which fails for Store installs.
    foreach ($name in 'PackageManagement', 'PowerShellGet') {
        $inBox = Join-Path $PSHOME "Modules\$name"
        if (Test-Path $inBox) { Import-Module $inBox }
    }
    Import-Module ExchangeOnlineManagement
    if ($AuthAppId) { Connect-ExchangeOnline -AppId $AuthAppId -CertificateThumbprint $CertificateThumbprint -Organization $Organization -ShowBanner:$false }
    elseif ($Device) { Connect-ExchangeOnline -Device -ShowBanner:$false }
    else { Connect-ExchangeOnline -ShowBanner:$false }
    $stage = 'rbac'

    $group = "ExLic-$Prefix-engine"
    $role = "ExLic-$Prefix-Cleanup"
    $sp = Get-ServicePrincipal | Where-Object { $_.ObjectId -eq $ObjectId }

    if ($Mode -eq 'Install') {
        if ((Get-OrganizationConfig).IsDehydrated) { Enable-OrganizationCustomization; Start-Sleep 60 }
        if (-not $sp) {
            $sp = New-ServicePrincipal -AppId $AppId -ObjectId $ObjectId -DisplayName "ExLic-$Prefix-engine"
            Write-Output 'Registered the engine identity in Exchange Online.'
        }
        if (-not (Get-ManagementRole -Identity $role -ErrorAction SilentlyContinue)) {
            New-ManagementRole -Name $role -Parent 'Mail Recipients' -EnabledCmdlets 'Set-User', 'Expedite-Delicensing' | Out-Null
            Set-ManagementRoleEntry -Identity "$role\Set-User" -Parameters 'Identity', 'PermanentlyClearPreviousMailboxInfo', 'Confirm'
            Write-Output "Created role $role."
        }
        $roles = 'View-Only Recipients', 'View-Only Configuration', $role
        if (-not (Get-RoleGroup -Identity $group -ErrorAction SilentlyContinue)) {
            New-RoleGroup -Name $group -Roles $roles -Description 'ExchangeHybridLicenseEnabler engine (least privilege).' | Out-Null
            Write-Output "Created role group $group."
        }
        $members = @(Get-RoleGroupMember -Identity $group)
        if (-not ($members | Where-Object { $_.Name -eq $sp.Name -or $_.Name -eq $ObjectId -or $_.ExchangeObjectId -eq $sp.ExchangeObjectId })) {
            Add-RoleGroupMember -Identity $group -Member $sp.Identity
            Write-Output 'Added the engine identity to the role group.'
        }
        $result = @{ servicePrincipalObjectId = $ObjectId; role = $role; roleGroup = $group }
    } else {
        if (Get-RoleGroup -Identity $group -ErrorAction SilentlyContinue) { Remove-RoleGroup -Identity $group -Confirm:$false -BypassSecurityGroupManagerCheck; Write-Output "Removed role group $group." }
        if (Get-ManagementRole -Identity $role -ErrorAction SilentlyContinue) { Remove-ManagementRole -Identity $role -Confirm:$false; Write-Output "Removed role $role." }
        if ($sp) { Remove-ServicePrincipal -Identity $sp.Identity -Confirm:$false; Write-Output 'Removed the Exchange service principal.' }
        $result = @{ removed = $true }
    }
    $result | ConvertTo-Json | Set-Content -LiteralPath $ResultFile
    Disconnect-ExchangeOnline -Confirm:$false | Out-Null
    exit 0
} catch {
    @{ error = $_.Exception.Message; stage = $stage } | ConvertTo-Json | Set-Content -LiteralPath $ResultFile
    Write-Output "ERROR: $($_.Exception.Message)"
    Write-Output $_.ScriptStackTrace
    exit 1
}
