# Removes what Deploy-ExLicEnabler.ps1 created. The managed group and its license are only removed after separate confirmation.
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [string]$ManifestFile,
    [string]$ResourceGroup,
    [string]$NamePrefix,
    [string]$ParameterFile,
    [string]$TenantId,
    [string]$ApplicationId,
    [string]$CertificateThumbprint,
    [switch]$UseDeviceAuthentication,
    [switch]$Force,
    [switch]$RemoveGroupLicense,
    [switch]$RemoveGroup,
    [string]$LogPath
)

if ($PSVersionTable.PSVersion -lt [version]'7.4') {
    Write-Host 'PowerShell 7.4 or later is required: winget install --id Microsoft.PowerShell --source winget' -ForegroundColor Red
    exit 1
}
if ($ApplicationId -and -not ($CertificateThumbprint -and $TenantId)) {
    throw 'App-only sign-in needs -TenantId, -ApplicationId and -CertificateThumbprint.'
}

$ErrorActionPreference = 'Stop'
$isWhatIf = [bool]$WhatIfPreference
$WhatIfPreference = $false
Import-Module (Join-Path $PSScriptRoot 'scripts\ExLic.Deploy.psm1') -Force -DisableNameChecking
$options = @{} + $PSBoundParameters
$options['WhatIf'] = $isWhatIf
$options['Root'] = $PSScriptRoot
Invoke-ExLicRemoval -Options $options
