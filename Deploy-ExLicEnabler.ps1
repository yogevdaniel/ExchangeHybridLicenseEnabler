# Deploys ExchangeHybridLicenseEnabler. Kept parseable by Windows PowerShell 5.1 so it can explain the version requirement.
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [string]$ParameterFile,
    [string]$TenantId,
    [string]$ApplicationId,
    [string]$CertificateThumbprint,
    [switch]$UseDeviceAuthentication,
    [switch]$Force,
    [switch]$ResetSettings,
    [string]$LogPath
)

if ($PSVersionTable.PSVersion -lt [version]'7.4') {
    Write-Host 'PowerShell 7.4 or later is required.' -ForegroundColor Red
    Write-Host 'Install it with:  winget install --id Microsoft.PowerShell --source winget'
    Write-Host 'Then run this script again with pwsh.'
    exit 1
}
if ($ApplicationId -and -not ($CertificateThumbprint -and $TenantId)) {
    throw 'App-only sign-in needs -TenantId, -ApplicationId and -CertificateThumbprint.'
}

$ErrorActionPreference = 'Stop'
# -WhatIf is handled by the module; the preference must not skip sign-in cmdlets and silently reuse a saved context.
$isWhatIf = [bool]$WhatIfPreference
$WhatIfPreference = $false
Import-Module (Join-Path $PSScriptRoot 'scripts\ExLic.Deploy.psm1') -Force -DisableNameChecking
$options = @{} + $PSBoundParameters
$options['WhatIf'] = $isWhatIf
$options['Root'] = $PSScriptRoot
Invoke-ExLicDeployment -Options $options
