// ExchangeHybridLicenseEnabler infrastructure. Runbook content, schedules, Entra and Exchange objects
// are created by Deploy-ExLicEnabler.ps1, which calls this template.
@description('Lowercase prefix for resource names.')
@minLength(3)
@maxLength(15)
param namePrefix string

param location string = resourceGroup().location

@description('Client ID of the web app Entra registration.')
param webClientId string

@description('Initial onmicrosoft.com domain used by Exchange app-only connections.')
param organization string

@description('Object ID of the managed group.')
param groupId string

@allowed(['B1', 'B2', 'S1', 'P0v3'])
param appServiceSku string = 'B1'

param exchangeModuleVersion string = '3.9.2'

var tags = { 'exlic-deployment': namePrefix }
var suffix = uniqueString(resourceGroup().id, namePrefix)
var storageName = take('${take(replace(namePrefix, '-', ''), 9)}st${suffix}', 24)
var runbookName = 'Invoke-ExLicEngine'
var tableNames = ['config', 'users', 'requests', 'audit', 'metrics', 'locks']

var roles = {
  tableContributor: '0a9a7e1f-b9d0-4cc4-a60d-0319b160aaa3'
  tableReader: '76199698-9eea-4c19-bc75-cec21354c6b6'
  automationJobOperator: '4fe576fe-1146-4730-92eb-48519fa6bf9f'
  automationRunbookOperator: '5fb5aef8-1081-4b8e-bb16-9d5d0385bab5'
}

resource storage 'Microsoft.Storage/storageAccounts@2023-05-01' = {
  name: storageName
  location: location
  tags: tags
  kind: 'StorageV2'
  sku: { name: 'Standard_LRS' }
  properties: {
    allowSharedKeyAccess: false
    allowBlobPublicAccess: false
    defaultToOAuthAuthentication: true
    minimumTlsVersion: 'TLS1_2'
    supportsHttpsTrafficOnly: true
    // Governance policies commonly force public access off, and Automation cloud jobs cannot use private
    // endpoints. A network security perimeter admits only identities from this subscription.
    publicNetworkAccess: 'SecuredByPerimeter'
  }
}

resource perimeter 'Microsoft.Network/networkSecurityPerimeters@2025-05-01' = {
  name: '${namePrefix}-nsp'
  location: location
  tags: tags
}

resource perimeterProfile 'Microsoft.Network/networkSecurityPerimeters/profiles@2025-05-01' = {
  parent: perimeter
  name: 'storage'
}

resource perimeterInbound 'Microsoft.Network/networkSecurityPerimeters/profiles/accessRules@2025-05-01' = {
  parent: perimeterProfile
  name: 'subscription-identities'
  properties: {
    direction: 'Inbound'
    subscriptions: [{ id: subscription().id }]
  }
}

resource perimeterStorage 'Microsoft.Network/networkSecurityPerimeters/resourceAssociations@2025-05-01' = {
  parent: perimeter
  name: 'state-storage'
  properties: {
    privateLinkResource: { id: storage.id }
    profile: { id: perimeterProfile.id }
    accessMode: 'Enforced'
  }
  dependsOn: [perimeterInbound]
}

resource tableService 'Microsoft.Storage/storageAccounts/tableServices@2023-05-01' = {
  parent: storage
  name: 'default'
}

resource tables 'Microsoft.Storage/storageAccounts/tableServices/tables@2023-05-01' = [for t in tableNames: {
  parent: tableService
  name: t
}]

resource requestsTable 'Microsoft.Storage/storageAccounts/tableServices/tables@2023-05-01' existing = {
  parent: tableService
  name: 'requests'
}

resource workspace 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: '${namePrefix}-law'
  location: location
  tags: tags
  properties: {
    sku: { name: 'PerGB2018' }
    retentionInDays: 90
  }
}

resource insights 'Microsoft.Insights/components@2020-02-02' = {
  name: '${namePrefix}-ai'
  location: location
  tags: tags
  kind: 'web'
  properties: {
    Application_Type: 'web'
    WorkspaceResourceId: workspace.id
  }
}

resource automation 'Microsoft.Automation/automationAccounts@2024-10-23' = {
  name: '${namePrefix}-aa'
  location: location
  tags: tags
  identity: { type: 'SystemAssigned' }
  properties: {
    sku: { name: 'Basic' }
    disableLocalAuth: true
    publicNetworkAccess: true
  }
}

resource runtime 'Microsoft.Automation/automationAccounts/runtimeEnvironments@2024-10-23' = {
  parent: automation
  name: 'ExLic-PS74'
  location: location
  tags: tags
  properties: {
    runtime: { language: 'PowerShell', version: '7.4' }
    description: 'ExLic engine runtime with a pinned Exchange Online module.'
  }
}

resource exchangeModule 'Microsoft.Automation/automationAccounts/runtimeEnvironments/packages@2024-10-23' = {
  parent: runtime
  name: 'ExchangeOnlineManagement'
  properties: {
    contentLink: {
      uri: 'https://www.powershellgallery.com/api/v2/package/ExchangeOnlineManagement/${exchangeModuleVersion}'
      version: exchangeModuleVersion
    }
  }
}

resource storageVariable 'Microsoft.Automation/automationAccounts/variables@2023-11-01' = {
  parent: automation
  name: 'ExLicStorageAccount'
  properties: { value: '"${storage.name}"', isEncrypted: false }
}

resource organizationVariable 'Microsoft.Automation/automationAccounts/variables@2023-11-01' = {
  parent: automation
  name: 'ExLicOrganization'
  properties: { value: '"${organization}"', isEncrypted: false }
}

resource groupVariable 'Microsoft.Automation/automationAccounts/variables@2023-11-01' = {
  parent: automation
  name: 'ExLicGroupId'
  properties: { value: '"${groupId}"', isEncrypted: false }
}

resource plan 'Microsoft.Web/serverfarms@2024-04-01' = {
  name: '${namePrefix}-plan'
  location: location
  tags: tags
  kind: 'linux'
  sku: { name: appServiceSku }
  properties: { reserved: true }
}

resource web 'Microsoft.Web/sites@2024-04-01' = {
  name: '${namePrefix}-web-${take(suffix, 6)}'
  location: location
  tags: tags
  identity: { type: 'SystemAssigned' }
  properties: {
    serverFarmId: plan.id
    httpsOnly: true
    siteConfig: {
      linuxFxVersion: 'NODE|24-lts'
      appCommandLine: 'node server.js'
      alwaysOn: true
      ftpsState: 'Disabled'
      minTlsVersion: '1.2'
      http20Enabled: true
      appSettings: [
        { name: 'TENANT_ID', value: subscription().tenantId }
        { name: 'CLIENT_ID', value: webClientId }
        { name: 'STORAGE_ACCOUNT', value: storage.name }
        { name: 'AUTOMATION_ACCOUNT_ID', value: automation.id }
        { name: 'RUNBOOK_NAME', value: runbookName }
        { name: 'APPLICATIONINSIGHTS_CONNECTION_STRING', value: insights.properties.ConnectionString }
        { name: 'ApplicationInsightsAgent_EXTENSION_VERSION', value: '~3' }
        { name: 'SCM_DO_BUILD_DURING_DEPLOYMENT', value: 'false' }
        { name: 'WEBSITE_RUN_FROM_PACKAGE', value: '1' }
      ]
    }
  }
}

resource scmAuth 'Microsoft.Web/sites/basicPublishingCredentialsPolicies@2024-04-01' = {
  parent: web
  name: 'scm'
  properties: { allow: false }
}

resource ftpAuth 'Microsoft.Web/sites/basicPublishingCredentialsPolicies@2024-04-01' = {
  parent: web
  name: 'ftp'
  properties: { allow: false }
}

resource automationDiagnostics 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  scope: automation
  name: 'exlic'
  properties: {
    workspaceId: workspace.id
    logs: [
      { category: 'JobLogs', enabled: true }
      { category: 'JobStreams', enabled: true }
      { category: 'AuditEvent', enabled: true }
    ]
  }
}

resource webDiagnostics 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  scope: web
  name: 'exlic'
  properties: {
    workspaceId: workspace.id
    logs: [
      { category: 'AppServiceHTTPLogs', enabled: true }
      { category: 'AppServiceConsoleLogs', enabled: true }
    ]
  }
}

resource engineTables 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: storage
  name: guid(storage.id, automation.id, roles.tableContributor)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roles.tableContributor)
    principalId: automation.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

resource webTableRead 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: storage
  name: guid(storage.id, web.id, roles.tableReader)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roles.tableReader)
    principalId: web.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

resource webRequestsWrite 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: requestsTable
  name: guid(storage.id, web.id, roles.tableContributor, 'requests')
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roles.tableContributor)
    principalId: web.identity.principalId
    principalType: 'ServicePrincipal'
  }
  dependsOn: [tables]
}

resource webJobOperator 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: automation
  name: guid(automation.id, web.id, roles.automationJobOperator)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roles.automationJobOperator)
    principalId: web.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

resource runbook 'Microsoft.Automation/automationAccounts/runbooks@2024-10-23' = {
  parent: automation
  name: runbookName
  location: location
  tags: tags
  properties: {
    runbookType: 'PowerShell'
    runtimeEnvironment: runtime.name
    logProgress: false
    // The engine writes only its audit copy to the verbose stream; diagnostic settings send it to Log Analytics.
    logVerbose: true
    description: 'ExchangeHybridLicenseEnabler engine.'
  }
}

resource setupRunbook 'Microsoft.Automation/automationAccounts/runbooks@2024-10-23' = {
  parent: automation
  name: 'Initialize-ExLicDeployment'
  location: location
  tags: tags
  properties: {
    runbookType: 'PowerShell'
    runtimeEnvironment: runtime.name
    logProgress: false
    logVerbose: true
    description: 'Deployment-only: seeds settings and runs health checks.'
  }
}

resource webRunbookOperator 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: runbook
  name: guid(runbook.id, web.id, roles.automationRunbookOperator)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roles.automationRunbookOperator)
    principalId: web.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

output storageAccountName string = storage.name
output automationAccountName string = automation.name
output automationPrincipalId string = automation.identity.principalId
output webAppName string = web.name
output webPrincipalId string = web.identity.principalId
output webUrl string = 'https://${web.properties.defaultHostName}'
output runbookName string = runbookName
