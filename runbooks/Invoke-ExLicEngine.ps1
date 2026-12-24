# Runbook entry point. The deployment script inlines ExLic.Engine.psm1 at the marker below.
# The web app identity may start this runbook, so it only offers operational actions.
param(
    [ValidateSet('Scheduled', 'ProcessRequests', 'Preflight', 'AddBatch', 'Monitor', 'Remediate')]
    [string]$Action = 'Scheduled'
)

#__EXLIC_ENGINE__

$ErrorActionPreference = 'Stop'
$organization = Get-AutomationVariable -Name 'ExLicOrganization'
Initialize-ExLicContext -StorageAccount (Get-AutomationVariable -Name 'ExLicStorageAccount') -Organization $organization `
    -ManagedGroupId (Get-AutomationVariable -Name 'ExLicGroupId') -RunId ([string]$PSPrivateMetadata.JobId.Guid)

Connect-ExLicExchange -Organization $organization
try {
    Invoke-ExLicRun -Action $Action
} finally {
    Disconnect-ExchangeOnline -Confirm:$false -ErrorAction SilentlyContinue
}
