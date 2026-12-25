# Deploys ExchangeHybridLicenseEnabler. Kept parseable by Windows PowerShell 5.1 so it can explain the version requirement.
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Alias('ParameterFile')]
    [string]$ConfigFile,
    [switch]$Console,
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

$ErrorActionPreference = 'Stop'
# -WhatIf is handled by the module; the preference must not skip sign-in cmdlets and silently reuse a saved context.
$isWhatIf = [bool]$WhatIfPreference
$WhatIfPreference = $false
Import-Module (Join-Path $PSScriptRoot 'scripts\ExLic.Deploy.psm1') -Force -DisableNameChecking
$options = @{} + $PSBoundParameters
$options['WhatIf'] = $isWhatIf
$options['Root'] = $PSScriptRoot

Import-Module (Join-Path $PSScriptRoot 'scripts\ExLic.Setup.psm1') -DisableNameChecking
$configPath = if ($ConfigFile) { $ConfigFile } else { Join-Path $PSScriptRoot 'ExLic.config.json' }
# A broken file is reported by setup itself, where it can be fixed and read again.
$configConsole = try { (Read-ExLicConfigFile $configPath).values['console'] } catch { $null }
$frontEnd = Select-ExLicFrontEnd -Force:$Force -Console:$Console -ConfigConsole $configConsole -Desktop (Test-ExLicDesktop)
if ($frontEnd.reason) { Write-Host $frontEnd.reason }
if ($frontEnd.window) {
    Import-Module (Join-Path $PSScriptRoot 'scripts\ExLic.Window.psm1') -DisableNameChecking
    $outcome = Show-ExLicSetupWindow -Options $options
    if ($outcome -ne 'unavailable') { exit $(if ($outcome -eq 'done') { 0 } else { 1 }) }
    Write-Host 'The setup window could not be opened, so setup continues in the console.'
}
Invoke-ExLicDeployment -Options $options
