# Deployment-only runbook (seed settings, health check). Deployment deletes it afterwards, because the web
# app identity can start any published runbook in the Automation account.
param(
    [ValidateSet('Initialize', 'HealthCheck')]
    [string]$Action = 'HealthCheck',
    [string]$SettingsBase64 = '',
    [string]$ResetSettings = 'False'
)

#__EXLIC_ENGINE__

$ErrorActionPreference = 'Stop'
$organization = Get-AutomationVariable -Name 'ExLicOrganization'
Initialize-ExLicContext -StorageAccount (Get-AutomationVariable -Name 'ExLicStorageAccount') -Organization $organization `
    -ManagedGroupId (Get-AutomationVariable -Name 'ExLicGroupId') -RunId ([string]$PSPrivateMetadata.JobId.Guid)

if ($Action -eq 'Initialize') {
    $json = if ($SettingsBase64) { [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($SettingsBase64)) } else { '' }
    Initialize-ExLicSettings -Json $json -Reset:($ResetSettings -eq 'True')
    return
}

Connect-ExLicExchange -Organization $organization
try {
    "HEALTH $(Test-ExLicHealth | ConvertTo-Json -Compress)"
} finally {
    Disconnect-ExchangeOnline -Confirm:$false -ErrorAction SilentlyContinue
}
