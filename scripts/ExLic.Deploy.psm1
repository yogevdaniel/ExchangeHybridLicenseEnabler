# Shared deployment and removal logic for Deploy-ExLicEnabler.ps1 and Remove-ExLicEnabler.ps1.
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'ExLic.Setup.psm1') -DisableNameChecking
$script:Run = @{ Options = @{}; Params = @{}; Log = $null; Root = $null }

$script:GraphAppId = '00000003-0000-0000-c000-000000000000'
$script:ExchangeAppId = '00000002-0000-0ff1-ce00-000000000000'
$script:GroupsAdminRole = 'fdd7a751-b60b-444a-984c-02652fe8fa1c'
$script:ExchangeRecipientAdminRole = '31392ffb-586c-42d1-9346-e59415a2cc4e'
$script:RunbookName = 'Invoke-ExLicEngine'
$script:SetupRunbookName = 'Initialize-ExLicDeployment'
$script:AuDescription = 'Scopes the ExLic engine to its managed group only.'
$script:ScopeId = '6b0f7a52-8d0e-4a8e-9c57-7d1c3e2f9a10'
$script:AppRoles = @(
    @{ id = 'b4a1c2d3-1111-4c6e-9a01-5f2e8d7c6b01'; value = 'Reader'; displayName = 'Reader'; description = 'View status, users, activity and reports.' }
    @{ id = 'b4a1c2d3-2222-4c6e-9a01-5f2e8d7c6b02'; value = 'Operator'; displayName = 'Operator'; description = 'Choose users, run preflight and actions.' }
    @{ id = 'b4a1c2d3-3333-4c6e-9a01-5f2e8d7c6b03'; value = 'Admin'; displayName = 'Admin'; description = 'Approve deletions and change settings.' }
)
$script:EngineGraphRoles = @('User.Read.All', 'GroupMember.Read.All', 'Organization.Read.All', 'Application.Read.All')
$script:WebGraphRoles = @('User.Read.All', 'GroupMember.Read.All')
$script:MailboxPlanNames = @(
    'EXCHANGE_S_STANDARD', 'EXCHANGE_S_ENTERPRISE', 'EXCHANGE_S_DESKLESS', 'EXCHANGE_S_ESSENTIALS',
    'EXCHANGE_B_STANDARD', 'EXCHANGE_L_STANDARD', 'EXCHANGE_STANDARD_ALUMNI',
    'EXCHANGE_S_STANDARD_GOV', 'EXCHANGE_S_ENTERPRISE_GOV', 'EXCHANGE_S_DESKLESS_GOV'
)

#region Console and logging

function Write-ExLicLog {
    param([string]$Message, [ValidateSet('Info', 'Step', 'Warn', 'Error', 'Success', 'WhatIf')][string]$Level = 'Info')
    $color = @{ Info = 'Gray'; Step = 'Cyan'; Warn = 'Yellow'; Error = 'Red'; Success = 'Green'; WhatIf = 'Magenta' }[$Level]
    $prefix = if ($Level -eq 'WhatIf') { 'WhatIf: ' } elseif ($Level -eq 'Step') { "`n== " } else { '' }
    if ($script:Run.Options.Bridge) { Send-ExLicMessage $script:Run.Options.Bridge @{ type = 'log'; level = $Level; message = $Message } }
    else { Write-Host "$prefix$Message" -ForegroundColor $color }
    if ($script:Run.Log) {
        # Tokens never reach this function; redact anything that looks like a JWT anyway.
        $safe = $Message -replace 'eyJ[\w-]+\.[\w-]+\.[\w-]+', '[redacted]'
        Add-Content -LiteralPath $script:Run.Log -Value "$([datetime]::UtcNow.ToString('o')) [$Level] $safe" -WhatIf:$false
    }
}

function Test-ExLicUnattended { [bool]($script:Run.Options.Force) }

function Test-ExLicWhatIf { [bool]($script:Run.Options.WhatIf) }

function Test-ExLicWindow {
    <# The setup window runs this module in the background and answers its questions through a bridge. #>
    [bool]($script:Run.Options.Bridge)
}

function Assert-ExLicNotStopped {
    <# Closing the window stops at the next request, so cleanup in finally blocks still runs. #>
    if ((Test-ExLicWindow) -and $script:Run.Options.Bridge.Stop -and -not $script:Run.CleaningUp) {
        throw 'Stopped. Run setup again to continue from the completed steps.'
    }
}

function Confirm-ExLicStep {
    param([string]$Question)
    if (Test-ExLicWhatIf) { return $true }
    if (Test-ExLicUnattended) { return $true }
    if (Test-ExLicWindow) { return (Request-ExLicReply $script:Run.Options.Bridge @{ type = 'confirm'; message = $Question }).choice -eq 'yes' }
    $answer = Read-Host "$Question [y/N]"
    $answer -match '^(y|yes)$'
}

function Read-ExLicValue {
    <# Value from the parameter file, else prompt with default. Validates every input. #>
    param([string]$Name, [string]$Prompt, $Default, [scriptblock]$Validate, [string]$ErrorText = 'Invalid value.')
    $fromFile = $script:Run.Params[$Name]
    if ($null -ne $fromFile -and "$fromFile" -ne '') {
        if ($Validate -and -not (& $Validate "$fromFile")) { throw "Parameter '$Name': $ErrorText" }
        return $fromFile
    }
    if (Test-ExLicUnattended) {
        if ($null -eq $Default -or "$Default" -eq '') { throw "Parameter '$Name' is required for unattended runs." }
        return $Default
    }
    while ($true) {
        $suffix = if ($null -ne $Default -and "$Default" -ne '') { " [$Default]" } else { '' }
        $value = Read-Host "$Prompt$suffix"
        if (-not $value) { $value = "$Default" }
        if ($value -and (-not $Validate -or (& $Validate $value))) { return $value }
        Write-ExLicLog $ErrorText Warn
    }
}

function Select-ExLicItem {
    param([string]$Name, [string]$Title, [object[]]$Items, [scriptblock]$Label, [scriptblock]$Key, $Default)
    if (-not $Items.Count) { throw "No options available for $Title." }
    $preset = $script:Run.Params[$Name]
    if ($preset) {
        $hit = @($Items | Where-Object { (& $Key $_) -contains "$preset" })
        if (-not $hit.Count) { throw "Parameter '$Name': '$preset' was not found." }
        return $hit[0]
    }
    if (Test-ExLicUnattended) {
        if ($null -ne $Default) { return $Default }
        throw "Parameter '$Name' is required for unattended runs."
    }
    Write-Host "`n$Title"
    for ($i = 0; $i -lt $Items.Count; $i++) { Write-Host ("  {0,3}. {1}" -f ($i + 1), (& $Label $Items[$i])) }
    $defaultIndex = if ($null -ne $Default) { [array]::IndexOf($Items, $Default) + 1 } else { 1 }
    while ($true) {
        $answer = Read-Host "Choose 1-$($Items.Count) [$defaultIndex]"
        if (-not $answer) { $answer = "$defaultIndex" }
        $n = 0
        if ([int]::TryParse($answer, [ref]$n) -and $n -ge 1 -and $n -le $Items.Count) { return $Items[$n - 1] }
        Write-ExLicLog 'Invalid choice.' Warn
    }
}

#endregion

#region Modules, sign-in and REST

function Install-ExLicModules {
    $required = @{ 'Az.Accounts' = '5.0.0'; 'Microsoft.Graph.Authentication' = '2.20.0'; 'ExchangeOnlineManagement' = '3.7.2' }
    $missing = foreach ($name in $required.Keys) {
        if (-not (Get-Module -ListAvailable $name | Where-Object { $_.Version -ge [version]$required[$name] })) { $name }
    }
    if (-not $missing) { return }
    Write-ExLicLog "Missing PowerShell modules: $($missing -join ', ')" Warn
    if (Test-ExLicWhatIf) { Write-ExLicLog "Would install $($missing -join ', ') for the current user." WhatIf; throw 'Modules are required to continue.' }
    if (-not (Confirm-ExLicStep 'Install them for the current user from the PowerShell Gallery?')) { throw 'Required modules are missing.' }
    foreach ($name in $missing) { Install-Module $name -Scope CurrentUser -Repository PSGallery -MinimumVersion $required[$name] -Force -AllowClobber }
}

function Disable-ExLicWam {
    <# Browser sign-in for this process, when the Windows account window cannot be shown. #>
    if ((Get-Command Update-AzConfig -ErrorAction SilentlyContinue).Parameters.EnableLoginByWam) { Update-AzConfig -EnableLoginByWam $false -Scope Process | Out-Null }
    if ((Get-Command Set-MgGraphOption -ErrorAction SilentlyContinue).Parameters.DisableLoginByWAM) { Set-MgGraphOption -DisableLoginByWAM $true }
}

function Invoke-ExLicSignIn {
    <# Interactive sign-in. $Action receives $true when it must use a device code. #>
    param([string]$What, [scriptblock]$Action)
    $device = [bool]$script:Run.Options.UseDeviceAuthentication
    $browser = $false
    while ($true) {
        Assert-ExLicNotStopped
        Write-ExLicLog "Sign in to $What..."
        try { return & $Action $device }
        catch {
            $message = $_.Exception.Message
            if (-not $device -and $message -match 'window handle|\bWAM\b|broker') {
                if ($browser) {
                    # Recent Graph modules always use the Windows window, so a code is the only way left.
                    Write-ExLicLog 'Browser sign-in is not available either; using a code.' Warn
                    $device = $true
                } else {
                    Write-ExLicLog 'The Windows sign-in window is not available; using the browser.' Warn
                    $browser = $true
                    Disable-ExLicWam
                }
                continue
            }
            if (-not (Test-ExLicWindow)) { throw }
            Write-ExLicLog "Sign-in to $What failed: $message" Warn
            $reply = Request-ExLicReply $script:Run.Options.Bridge @{ type = 'choice'; message = "Sign-in to $What failed.`n`n$message"; choices = @('retry', 'deviceCode', 'cancel') }
            if ($reply.choice -eq 'cancel') { throw 'Cancelled.' }
            if ($reply.choice -eq 'deviceCode') { $device = $true; $script:Run.Options.UseDeviceAuthentication = $true }
        }
    }
}

function Connect-ExLicCloud {
    $o = $script:Run.Options
    # Trying again in the same window keeps the sign-in.
    if ($o.Retry -and $script:Run.Connected) { return }
    Import-Module Az.Accounts, Microsoft.Graph.Authentication
    Disable-AzContextAutosave -Scope Process | Out-Null
    # The script asks for the subscription itself, so hide the second picker that Connect-AzAccount shows.
    if ((Get-Command Update-AzConfig -ErrorAction SilentlyContinue).Parameters.LoginExperienceV2) {
        Update-AzConfig -LoginExperienceV2 Off -Scope Process | Out-Null
    }
    $az = @{}
    if ($o.TenantId) { $az.Tenant = $o.TenantId }
    $mg = @{ NoWelcome = $true; ContextScope = 'Process' }
    if ($o.TenantId) { $mg.TenantId = $o.TenantId }
    if ($o.ApplicationId) {
        Connect-AzAccount @az -ServicePrincipal -ApplicationId $o.ApplicationId -CertificateThumbprint $o.CertificateThumbprint -Scope Process -WarningAction SilentlyContinue | Out-Null
        Connect-MgGraph @mg -ClientId $o.ApplicationId -CertificateThumbprint $o.CertificateThumbprint
    } else {
        Invoke-ExLicSignIn 'Azure' {
            param($Device)
            if ($Device) { Connect-AzAccount @az -UseDeviceAuthentication -Scope Process | Out-Null }
            else { Connect-AzAccount @az -Scope Process -WarningAction SilentlyContinue | Out-Null }
        }
        $mg.TenantId = (Get-AzContext).Tenant.Id
        Invoke-ExLicSignIn 'Microsoft Graph' {
            param($Device)
            Connect-MgGraph @mg -UseDeviceCode:$Device -Scopes @(
                'Application.ReadWrite.All', 'AppRoleAssignment.ReadWrite.All', 'RoleManagement.ReadWrite.Directory',
                'Group.ReadWrite.All', 'User.Read.All', 'Organization.Read.All', 'AdministrativeUnit.ReadWrite.All',
                'LicenseAssignment.ReadWrite.All', 'DelegatedPermissionGrant.ReadWrite.All'
            )
        }
    }
    if ((Get-MgContext).TenantId -ne (Get-AzContext).Tenant.Id) { throw 'Azure and Microsoft Graph are signed in to different tenants.' }
    $script:Run.Connected = $true
}

function Get-ExLicErrorText {
    <# ARM nests the useful message (for example a quota limit) several levels deep. #>
    param($ArmError)
    if (-not $ArmError) { return }
    $ArmError.message
    foreach ($detail in @($ArmError.details)) { Get-ExLicErrorText $detail }
}

function Invoke-ExLicArm {
    param([string]$Method = 'GET', [Parameter(Mandatory)][string]$Path, $Body, [switch]$AllowNotFound)
    Assert-ExLicNotStopped
    $params = @{ Method = $Method; Path = $Path }
    if ($null -ne $Body) { $params.Payload = ($Body | ConvertTo-Json -Depth 30 -Compress) }
    $r = Invoke-AzRestMethod @params
    if ($AllowNotFound -and $r.StatusCode -eq 404) { return $null }
    if ($r.StatusCode -ge 400) {
        $msg = try { (Get-ExLicErrorText ($r.Content | ConvertFrom-Json).error) -join ' ' } catch { $r.Content }
        throw "Azure request failed ($($r.StatusCode)) $Method $($Path.Split('?')[0]): $msg"
    }
    if ($r.Content) { try { $r.Content | ConvertFrom-Json } catch { $r.Content } }
}

function Invoke-ExLicGraph {
    param([string]$Method = 'GET', [Parameter(Mandatory)][string]$Path, $Body, [switch]$AllowNotFound)
    Assert-ExLicNotStopped
    $params = @{ Method = $Method; Uri = "https://graph.microsoft.com/v1.0/$Path"; OutputType = 'PSObject' }
    if ($null -ne $Body) { $params.Body = ($Body | ConvertTo-Json -Depth 20 -Compress); $params.ContentType = 'application/json' }
    try { Invoke-MgGraphRequest @params }
    catch {
        $failure = $_
        if ($AllowNotFound -and "$($failure.Exception.Message)" -match '404|NotFound') { return $null }
        $detail = $failure.Exception.Message
        if ("$($failure.ErrorDetails.Message)" -match '(?s)\{"error".*\}') {
            $parsed = $Matches[0] | ConvertFrom-Json -ErrorAction SilentlyContinue
            if ($parsed.error.message) { $detail = "$($parsed.error.code): $($parsed.error.message)" }
        }
        throw "Microsoft Graph $Method $($Path.Split('?')[0]) failed: $detail"
    }
}

function Invoke-ExLicRetry {
    <# Retries with backoff while Entra, Azure RBAC or Exchange changes propagate. #>
    param([scriptblock]$Action, [string]$What = 'operation', [int]$Attempts = 8, [int]$Seconds = 10)
    for ($i = 1; ; $i++) {
        try { return & $Action }
        catch {
            # Quota limits do not fix themselves by waiting.
            if ($i -ge $Attempts -or $_.Exception.Message -match 'quota|^Stopped\.') { throw }
            Write-ExLicLog "Waiting for $What to propagate (attempt $i of $Attempts): $($_.Exception.Message)" Warn
            Start-Sleep -Seconds ([math]::Min(120, $Seconds * $i))
        }
    }
}

#endregion

#region Prerequisites

function Test-ExLicAction {
    param([object[]]$Permissions, [string]$Action)
    foreach ($p in $Permissions) {
        $allowed = @($p.actions | Where-Object { $Action -like $_ }).Count
        $denied = @($p.notActions | Where-Object { $Action -like $_ }).Count
        if ($allowed -and -not $denied) { return $true }
    }
    $false
}

function Get-ExLicSignedIn {
    $ctx = Get-MgContext
    if ($ctx.AuthType.ToString() -eq 'AppOnly') {
        $sp = Invoke-ExLicGraph -Path "servicePrincipals(appId='$($ctx.ClientId)')?`$select=id,displayName"
        $roles = (Invoke-ExLicGraph -Path "servicePrincipals/$($sp.id)/transitiveMemberOf/microsoft.graph.directoryRole?`$select=roleTemplateId,displayName").value
        return [pscustomobject]@{ name = $sp.displayName; id = $sp.id; upn = $null; appOnly = $true; roles = @($roles) }
    }
    $me = Invoke-ExLicGraph -Path 'me?$select=id,userPrincipalName,displayName'
    $roles = (Invoke-ExLicGraph -Path 'me/transitiveMemberOf/microsoft.graph.directoryRole?$select=roleTemplateId,displayName').value
    [pscustomobject]@{ name = $me.userPrincipalName; id = $me.id; upn = $me.userPrincipalName; appOnly = $false; roles = @($roles) }
}

function Assert-ExLicDirectoryRoles {
    param($SignedIn)
    $have = @($SignedIn.roles.roleTemplateId)
    if ($have -contains '62e90394-69f5-4237-9190-012177145e10') { return }
    $needed = [ordered]@{
        'Privileged Role Administrator' = @('e8611ab8-c189-46e8-94e1-60213ab1f814')
        'Exchange Administrator'        = @('29232cdf-9323-42fd-ade2-1d097af3e4de')
        'Cloud Application Administrator or Application Administrator' = @('158c047a-c907-4556-b7ef-446551a6b5f7', '9b895d92-2cd3-44c7-9d02-a6ac2d5ea5c3')
        'Groups Administrator'          = @('fdd7a751-b60b-444a-984c-02652fe8fa1c')
        'License Administrator'         = @('4d6ac14f-3453-41d0-bef9-a3e0c569773a')
    }
    $missing = foreach ($k in $needed.Keys) { if (-not ($needed[$k] | Where-Object { $have -contains $_ })) { $k } }
    if ($missing) { throw "The signed-in account lacks required directory roles: $($missing -join '; '). Global Administrator also works. Activate PIM roles if needed." }
}

function Assert-ExLicAzureRoles {
    param([string]$Scope)
    $p = (Invoke-ExLicArm -Path "$Scope/providers/Microsoft.Authorization/permissions?api-version=2022-04-01").value
    foreach ($action in 'Microsoft.Resources/deployments/write', 'Microsoft.Authorization/roleAssignments/write', 'Microsoft.Storage/storageAccounts/write', 'Microsoft.Web/sites/write', 'Microsoft.Automation/automationAccounts/write') {
        if (-not (Test-ExLicAction -Permissions $p -Action $action)) {
            throw "The account is missing '$action' on $Scope. Owner (or Contributor plus User Access Administrator) is required."
        }
    }
}

#endregion

#region Questions: the console front end of ExLic.Setup.psm1

function Get-ExLicExistingManifest {
    param([string]$SubscriptionId, [string]$ResourceGroup, [string]$Prefix)
    $path = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroup/providers/Microsoft.Automation/automationAccounts/$Prefix-aa/variables/ExLicManifest?api-version=2023-11-01"
    $v = Invoke-ExLicArm -Path $path -AllowNotFound
    if ($v -and $v.properties.value) { return ($v.properties.value | ConvertFrom-Json | ConvertFrom-Json -AsHashtable) }
    $null
}

function Get-ExLicDiscoveredManifest {
    <# Rebuilds a manifest from ownership markers when a deployment failed before saving one. #>
    param([string]$SubscriptionId, [string]$ResourceGroup, [string]$Prefix)
    $rgPath = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroup"
    $rg = Invoke-ExLicArm -Path "$rgPath`?api-version=2021-04-01" -AllowNotFound
    $m = @{ subscriptionId = $SubscriptionId; resourceGroup = $ResourceGroup; answers = @{ namePrefix = $Prefix }; directoryRoleAssignmentIds = @()
        createdResourceGroup = [bool]($rg -and $rg.tags.'exlic-deployment' -eq $Prefix); resources = @{} }
    if ($rg) {
        foreach ($r in (Invoke-ExLicArm -Path "$rgPath/resources?api-version=2021-04-01").value | Where-Object { $_.tags.'exlic-deployment' -eq $Prefix }) {
            switch ($r.type) {
                'Microsoft.Storage/storageAccounts' { $m.resources.storageAccountName = $r.name }
                'Microsoft.Web/sites' { $m.resources.webAppName = $r.name }
                'Microsoft.Automation/automationAccounts' { $m.resources.automationAccountName = $r.name; $m.engineServicePrincipalId = $r.identity.principalId }
            }
        }
    }
    $app = @((Invoke-ExLicGraph -Path "applications?`$filter=tags/any(t:t eq '$(Get-ExLicAppTag $Prefix $SubscriptionId)')").value) | Select-Object -First 1
    if ($app) { $m.createdApplication = $true; $m.appObjectId = $app.id }
    $au = @((Invoke-ExLicGraph -Path "directory/administrativeUnits?`$filter=displayName eq 'ExLic-$Prefix'").value) | Select-Object -First 1
    if ($au -and $au.description -eq $script:AuDescription) {
        $m.createdAdministrativeUnit = $true; $m.administrativeUnitId = $au.id
        $m.directoryRoleAssignmentIds = @((Invoke-ExLicGraph -Path "roleManagement/directory/roleAssignments?`$filter=directoryScopeId eq '/administrativeUnits/$($au.id)'").value.id | Where-Object { $_ })
    }
    $group = @((Invoke-ExLicGraph -Path "groups?`$filter=startswith(displayName,'ExLic') or startswith(displayName,'$Prefix')&`$select=id,description,assignedLicenses").value |
            Where-Object { "$($_.description)".Contains((Get-ExLicGroupMarker $Prefix)) }) | Select-Object -First 1
    if ($group) {
        $m.createdGroup = $true; $m.groupId = $group.id
        if ($group.assignedLicenses) { $m.addedGroupLicense = $true; $m.licenseSkuId = $group.assignedLicenses[0].skuId }
    }
    if (-not ($rg -or $app -or $au -or $group)) { return $null }
    $m.exchange = @{ roleGroup = "ExLic-$Prefix-engine" }
    $m
}

function Get-ExLicExchangeAdminAssignment {
    param([string]$PrincipalId)
    (Invoke-ExLicGraph -Path "roleManagement/directory/roleAssignments?`$filter=principalId eq '$PrincipalId'").value |
        Where-Object { $_.roleDefinitionId -eq $script:ExchangeRecipientAdminRole } | Select-Object -First 1
}

function Get-ExLicTenantContext {
    param($SignedIn)
    $tenantId = (Get-AzContext).Tenant.Id
    $rank = { param($names) if ($names -match '^EXCHANGE_S_ENTERPRISE') { 0 } elseif ($names -match '^EXCHANGE_S_STANDARD') { 1 } elseif ($names -match 'DESKLESS') { 3 } else { 2 } }
    $skus = foreach ($s in (Invoke-ExLicGraph -Path 'subscribedSkus').value) {
        $userPlans = @($s.servicePlans | Where-Object { $_.appliesTo -eq 'User' } | ForEach-Object { $_.servicePlanName } | Sort-Object)
        $mailbox = @($userPlans | Where-Object { $script:MailboxPlanNames -contains $_ })
        if (-not $mailbox.Count) { continue }
        [pscustomobject]@{ skuId = $s.skuId; skuPartNumber = $s.skuPartNumber; free = $s.prepaidUnits.enabled - $s.consumedUnits; total = $s.prepaidUnits.enabled
            userPlans = $userPlans; mailboxPlans = $mailbox; rank = (& $rank $mailbox); sku = $s }
    }
    @{
        signedInUpn   = $SignedIn.upn
        subscriptions = @((Invoke-ExLicArm -Path '/subscriptions?api-version=2022-12-01').value | Where-Object { $_.tenantId -eq $tenantId -and $_.state -eq 'Enabled' })
        # Full mailbox plans with free seats come first, so a list default is not a Kiosk plan.
        skus          = @($skus | Sort-Object rank, @{ Expression = 'free'; Descending = $true })
    }
}

function Find-ExLicDeployment {
    <# Resource groups holding resources tagged by a deployment with this prefix. #>
    param([string]$SubscriptionId, [string]$Prefix)
    $filter = [uri]::EscapeDataString("tagName eq 'exlic-deployment' and tagValue eq '$Prefix'")
    @((Invoke-ExLicArm -Path "/subscriptions/$SubscriptionId/resources?`$filter=$filter&api-version=2021-04-01").value |
            ForEach-Object { if ("$($_.id)" -match '/resourceGroups/([^/]+)/') { $Matches[1] } } | Sort-Object -Unique)
}

function Find-ExLicOption {
    <# The list item whose property matches the given value, if any. #>
    param([object[]]$Items, [string]$Value, [string[]]$Properties)
    if (-not $Value) { return }
    $Items | Where-Object { $item = $_; @($Properties | Where-Object { $item.$_ -eq $Value }).Count } | Select-Object -First 1
}

function Get-ExLicPreviousAnswers {
    <# The saved answers of an existing deployment with this prefix, found by its resource tags when needed. #>
    param([System.Collections.IDictionary]$Provided, $Tenant)
    $none = @{ answers = [ordered]@{}; found = $false }
    $prefix = $Provided['namePrefix'] ?? 'exlic'
    if ($prefix -cnotmatch (Get-ExLicSetupField 'namePrefix').pattern) { return $none }
    $subscription = Find-ExLicOption $Tenant.subscriptions $Provided['subscriptionId'] 'subscriptionId', 'displayName'
    if (-not $Provided['subscriptionId']) {
        $holders = @($Tenant.subscriptions)
        if ($holders.Count -gt 1) { $holders = @($holders | Where-Object { @(Find-ExLicDeployment $_.subscriptionId $prefix).Count }) }
        if ($holders.Count -eq 1) { $subscription = $holders[0] }
    }
    if (-not $subscription) { return $none }
    $id = $subscription.subscriptionId
    $rg = $Provided['resourceGroup']
    if (-not $rg) {
        $found = @(Find-ExLicDeployment $id $prefix)
        $rg = if ($found.Count -eq 1) { $found[0] } else { "rg-$prefix" }
    }
    $manifest = Get-ExLicExistingManifest $id $rg $prefix
    if (-not $manifest) { $none.answers.subscriptionId = $id; return $none }
    $saved = ConvertTo-ExLicSavedAnswers $manifest.answers
    $saved['subscriptionId'] = $id; $saved['resourceGroup'] = $rg; $saved['namePrefix'] = $prefix
    if ($manifest.groupId) { $saved['managedGroupId'] = $manifest.groupId; $saved.Remove('managedGroupName') }
    @{ answers = $saved; found = $true; skuId = $manifest.answers.skuId }
}

function Get-ExLicPrefixConflict {
    <# Admin units, role groups and app names are tenant wide, so a prefix belongs to one deployment. #>
    param([string]$SubscriptionId, [string]$Prefix, [string]$ResourceGroup)
    $apps = @((Invoke-ExLicGraph -Path "applications?`$filter=displayName eq 'ExLic-$Prefix-web'&`$select=id,tags").value | Where-Object { $_ })
    if (-not $apps.Count) { return }
    if (-not ($apps | Where-Object { $_.tags -contains (Get-ExLicAppTag $Prefix $SubscriptionId) })) {
        return "Another deployment in this tenant already uses the name prefix '$Prefix'."
    }
    $elsewhere = @(Find-ExLicDeployment $SubscriptionId $Prefix | Where-Object { $_ -ne $ResourceGroup })
    if ($elsewhere.Count) { "'$Prefix' is already deployed in resource group $($elsewhere -join ', ')." }
}

function Get-ExLicAnswerContext {
    <# The tenant facts that depend on the answers. Invalid values are left to the validator. #>
    param([System.Collections.IDictionary]$Answers, $Tenant, $Previous)
    $valid = { param($name) $Answers[$name] -and -not (Test-ExLicSetupValue (Get-ExLicSetupField $name) $Answers[$name]) }
    $c = @{ assignedSkuId = $Previous.skuId }
    $subscription = Find-ExLicOption $Tenant.subscriptions $Answers['subscriptionId'] 'subscriptionId', 'displayName'
    if ($subscription) {
        $id = $subscription.subscriptionId
        $c.locations = @((Invoke-ExLicArm -Path "/subscriptions/$id/locations?api-version=2022-12-01").value | Where-Object { $_.metadata.regionType -eq 'Physical' } | Sort-Object displayName)
        if (& $valid 'resourceGroup') {
            $rg = Invoke-ExLicArm -Path "/subscriptions/$id/resourcegroups/$($Answers['resourceGroup'])?api-version=2021-04-01" -AllowNotFound
            $c.resourceGroupExists = [bool]$rg; $c.resourceGroupLocation = $rg.location; $c.resourceGroupState = $rg.properties.provisioningState
        }
        if (& $valid 'namePrefix') { $c.prefixConflict = Get-ExLicPrefixConflict $id $Answers['namePrefix'] $Answers['resourceGroup'] }
    }
    try {
        $c.group = if (& $valid 'managedGroupId') { Find-ExLicGroup -Id $Answers['managedGroupId'] }
        elseif (& $valid 'managedGroupName') { Find-ExLicGroup -Name $Answers['managedGroupName'] }
    } catch { $c.groupError = $_.Exception.Message }
    $sku = Find-ExLicOption $Tenant.skus $Answers['skuPartNumber'] 'skuPartNumber', 'skuId'
    if ($c.group -and $sku) { $c.exposure = Get-ExLicGroupExposure -Group $c.group -Sku $sku.sku }
    if (& $valid 'webAdminUpn') { $c.adminFound = [bool](Invoke-ExLicGraph -Path "users/$([uri]::EscapeDataString($Answers['webAdminUpn']))?`$select=id" -AllowNotFound) }
    $c
}

function Write-ExLicSetupProblems {
    param([object[]]$Problems)
    Write-ExLicLog "$($Problems.Count) value(s) need attention:" Warn
    foreach ($p in $Problems) { Write-ExLicLog "  $($p.name): $($p.message)" Warn }
}

function Read-ExLicSetupValues {
    <# Asks again only for the values with problems. An empty answer takes the default. #>
    param([object[]]$Problems, [System.Collections.IDictionary]$Provided, $Context, [System.Collections.IDictionary]$Answers)
    if (Test-ExLicWindow) { Edit-ExLicWindowValues -Problems $Problems -Provided $Provided -Context $Context -Answers $Answers; return }
    $names = @($Problems.name | Select-Object -Unique)
    # The lists of other values depend on the subscription, so it is settled first.
    if ($names -contains 'subscriptionId') { $names = @('subscriptionId') }
    foreach ($name in $names) {
        $field = Get-ExLicSetupField $name
        $prefix = $Provided['namePrefix'] ?? 'exlic'
        if ($name -eq 'subscriptionId' -and $Context.subscriptions) {
            $Provided[$name] = (Select-ExLicItem -Name '_' -Title $field.label -Items $Context.subscriptions -Label { param($s) "$($s.displayName) ($($s.subscriptionId))" } -Key { param($s) $s.subscriptionId }).subscriptionId
        } elseif ($name -eq 'location' -and $Context.locations) {
            $default = Find-ExLicOption $Context.locations ($Context.resourceGroupLocation ?? 'westeurope') 'name'
            $Provided[$name] = (Select-ExLicItem -Name '_' -Title $field.label -Items $Context.locations -Default $default -Label { param($l) "$($l.displayName) ($($l.name))" } -Key { param($l) $l.name }).name
        } elseif ($name -eq 'skuPartNumber' -and $Context.skus) {
            $Provided[$name] = (Select-ExLicItem -Name '_' -Title 'License (with a mailbox plan)' -Items $Context.skus -Key { param($s) $s.skuPartNumber } `
                    -Label { param($s) "$($s.skuPartNumber): $($s.free) of $($s.total) seats free; $($s.mailboxPlans -join ', ')" }).skuPartNumber
        } elseif ($name -in 'managedGroupName', 'managedGroupId') {
            $conflict = $Problems | Where-Object { $_.name -eq $name -and $_.code -eq 'Conflict' }
            $value = Read-Host $(if ($conflict) { 'New group name, or Enter to keep the group ID' } else { "New group name, or the object ID of an existing group [ExLic-$prefix-Exchange]" })
            if ($conflict -and -not $value) { $Provided.Remove('managedGroupName'); continue }
            $Provided.Remove('managedGroupName'); $Provided.Remove('managedGroupId')
            if ($value -match (Get-ExLicSetupField 'managedGroupId').pattern) { $Provided['managedGroupId'] = $value }
            else { $Provided['managedGroupName'] = if ($value) { $value } else { "ExLic-$prefix-Exchange" } }
        } else {
            $default = switch ($name) {
                'resourceGroup' { "rg-$prefix" }
                'webAdminUpn' { $Context.signedInUpn }
                'servicePlans' { (Find-ExLicOption $Context.skus $Provided['skuPartNumber'] 'skuPartNumber', 'skuId').mailboxPlans -join ',' }
                default { $field.default }
            }
            $shown = if ("$default") { " [$default]" } else { '' }
            $value = Read-Host "$($field.label) ($($field.help))$shown"
            if (-not $value) { $value = $default }
            if (Test-ExLicEmpty $value) { $Provided.Remove($name) } else { $Provided[$name] = $value }
        }
    }
}

function Edit-ExLicWindowValues {
    <# Shows the settings screen. Only what the person changed becomes a given value; the rest keeps following the defaults. #>
    param([object[]]$Problems, [System.Collections.IDictionary]$Provided, $Context, [System.Collections.IDictionary]$Answers)
    if (-not $Answers) { $Answers = $Provided }
    $names = @()
    # During the installation only the value that failed can still change.
    if ($Context.subscriptions -and $Problems.code -notcontains 'Capacity') { $names = @(Get-ExLicSetupSchema | Where-Object level -in 'Basic', 'Advanced' | ForEach-Object name) }
    $names += @($Problems | ForEach-Object name | Where-Object { $names -notcontains $_ } | Select-Object -Unique)
    # The regions depend on the subscription, so it is settled first.
    if ($Context.subscriptions -and -not $Context.locations) { $names = @($names | Where-Object { $_ -ne 'location' }) }
    $option = { param($Value, $Label) [pscustomobject]@{ value = "$Value"; label = "$Label" } }
    $options = @{}
    if ($Context.subscriptions) { $options.subscriptionId = @($Context.subscriptions | ForEach-Object { & $option $_.subscriptionId "$($_.displayName) ($($_.subscriptionId))" }) }
    if ($Context.locations) { $options.location = @($Context.locations | ForEach-Object { & $option $_.name "$($_.displayName) ($($_.name))" }) }
    if ($Context.skus) { $options.skuPartNumber = @($Context.skus | ForEach-Object { & $option $_.skuPartNumber "$($_.skuPartNumber): $($_.free) of $($_.total) seats free" }) }
    $values = @{}
    foreach ($name in $names) { $values[$name] = @($Answers[$name]) -join ', ' }
    # Lists are chosen by value, but a config file may use the display name.
    $subscription = Find-ExLicOption $Context.subscriptions $values.subscriptionId 'subscriptionId', 'displayName'
    if ($subscription) { $values.subscriptionId = $subscription.subscriptionId }
    $location = Find-ExLicOption $Context.locations $values.location 'name', 'displayName'
    $sku = Find-ExLicOption $Context.skus $values.skuPartNumber 'skuPartNumber', 'skuId'
    if ($sku) { $values.skuPartNumber = $sku.skuPartNumber }
    if ($location) { $values.location = $location.name }
    elseif ($Context.locations -and -not $values.location) { $values.location = (Find-ExLicOption $Context.locations ($Context.resourceGroupLocation ?? 'westeurope') 'name').name }

    $reply = Request-ExLicReply $script:Run.Options.Bridge @{ type = 'values'; names = $names; values = $values; options = $options
        problems = @($Problems | Where-Object { $_ } | ForEach-Object { @{ name = $_.name; code = $_.code; message = $(if ($_.message) { $_.message } else { 'Choose another value.' }) } }) }
    Set-ExLicEditedValues -Provided $Provided -Shown $values -Edited $reply.values -Failed @($Problems.name)
}

function Set-ExLicEditedValues {
    param([System.Collections.IDictionary]$Provided, $Shown, $Edited, [string[]]$Failed)
    $changed = @($Edited.Keys | Where-Object { "$($Edited[$_])" -ne "$($Shown[$_])" })
    foreach ($name in @($Edited.Keys | Where-Object { $changed -contains $_ -or $Failed -contains $_ -or $_ -eq 'location' })) {
        $value = "$($Edited[$name])".Trim()
        $type = (Get-ExLicSetupField $name).type
        if (-not $value) { $Provided.Remove($name) }
        elseif ($type -eq 'bool') { $Provided[$name] = $value -eq 'true' }
        else { $Provided[$name] = $value }
    }
    # The group is chosen by name or by ID; the one just filled in wins.
    if ($changed -contains 'managedGroupId' -and $Provided['managedGroupId']) { $Provided.Remove('managedGroupName') }
    elseif ($changed -contains 'managedGroupName' -and $Provided['managedGroupName']) { $Provided.Remove('managedGroupId') }
}

function Read-ExLicAdvancedValues {
    param([System.Collections.IDictionary]$Answers, [System.Collections.IDictionary]$Provided)
    foreach ($field in Get-ExLicSetupSchema | Where-Object { $_.level -eq 'Advanced' -and $_.name -ne 'managedGroupId' }) {
        $current = @($Answers[$field.name]) -join ','
        $value = Read-Host "$($field.label) ($($field.help)) [$current]"
        if (-not $value) { continue }
        if ($field.name -eq 'managedGroupName') {
            $Provided.Remove('managedGroupName'); $Provided.Remove('managedGroupId')
            if ($value -match (Get-ExLicSetupField 'managedGroupId').pattern) { $Provided['managedGroupId'] = $value; continue }
        }
        $Provided[$field.name] = $value
    }
}

function Import-ExLicSetupValues {
    <# Command line over config file. Format problems are corrected before signing in. #>
    param([hashtable]$Options)
    if ($Options.Retry -and $script:Run.Provided) { return $script:Run.Provided }
    $path = $Options.ConfigFile
    if (-not $path) {
        $default = Join-Path $Options.Root 'ExLic.config.json'
        if (Test-Path -LiteralPath $default) { $path = $default }
    }
    $config = [ordered]@{}
    while ($path) {
        try {
            $loaded = Read-ExLicConfigFile $path
            foreach ($w in $loaded.warnings) { Write-ExLicLog "$($path): $w" Warn }
            $config = $loaded.values
            Write-ExLicLog "Configuration file: $path"
            break
        } catch {
            if (Test-ExLicUnattended) { throw }
            Write-ExLicLog $_.Exception.Message Error
            $choice = if (Test-ExLicWindow) {
                $reply = Request-ExLicReply $script:Run.Options.Bridge @{ type = 'choice'; message = "$($_.Exception.Message)`n`nFix the file and try again, or continue without it."; choices = @('retry', 'continueWithoutFile', 'cancel') }
                @{ retry = ''; continueWithoutFile = 'c'; cancel = 'q' }[$reply.choice]
            } else { Read-Host 'Fix the file and press Enter to retry, C to continue without it, or Q to cancel' }
            if ($choice -match '^q') { throw 'Cancelled.' }
            if ($choice -match '^c') { break }
        }
    }
    $commandLine = @{}
    foreach ($name in 'tenantId', 'applicationId', 'certificateThumbprint') { if ($Options[$name]) { $commandLine[$name] = $Options[$name] } }
    if ($Options.Console) { $commandLine.console = $true }
    $provided = Merge-ExLicSetupAnswers @($commandLine, $config)
    while ($true) {
        $problems = @(Test-ExLicSetupAnswers $provided)
        if (-not $problems.Count) { break }
        if (Test-ExLicUnattended) {
            # Sign-in values must be right to continue; the rest is reported with the tenant checks.
            if (-not ($problems.name | Where-Object { $_ -in 'tenantId', 'applicationId', 'certificateThumbprint' })) { break }
            Write-ExLicSetupProblems $problems
            throw "Setup cannot continue: $($problems.Count) problem(s) listed above."
        }
        Write-ExLicSetupProblems $problems
        Read-ExLicSetupValues -Problems $problems -Provided $provided -Context @{}
    }
    $provided
}

function Resolve-ExLicAnswers {
    param([System.Collections.IDictionary]$Answers, $Context)
    $sku = Find-ExLicOption $Context.skus $Answers['skuPartNumber'] 'skuPartNumber', 'skuId'
    $plans = if ("$($Answers['servicePlans'])" -eq 'all') { $sku.userPlans } else { @(ConvertTo-ExLicList $Answers['servicePlans']) }
    $a = [ordered]@{
        subscriptionId         = (Find-ExLicOption $Context.subscriptions $Answers['subscriptionId'] 'subscriptionId', 'displayName').subscriptionId
        namePrefix             = $Answers['namePrefix']
        resourceGroup          = $Answers['resourceGroup']
        resourceGroupExists    = [bool]$Context.resourceGroupExists
        location               = (Find-ExLicOption $Context.locations $Answers['location'] 'name', 'displayName').name
        managedGroupName       = $Answers['managedGroupName']
        skuId                  = $sku.skuId
        skuPartNumber          = $sku.skuPartNumber
        servicePlans           = @($plans)
        appServiceSku          = $Answers['appServiceSku']
        monitorIntervalMinutes = [int]$Answers['monitorIntervalMinutes']
        webAdminUpn            = $Answers['webAdminUpn']
        alertEmail             = if ($Answers['alertEmail'] -eq 'none') { '' } else { [string]$Answers['alertEmail'] }
        groupMembersToLicense  = [int]$Context.exposure
    }
    if ($Answers['managedGroupId']) { $a.managedGroupId = $Context.group.id; $a.managedGroupName = $Context.group.displayName }
    if (($a.servicePlans -match 'DESKLESS') -and -not ($a.servicePlans -match '^EXCHANGE_S_(ENTERPRISE|STANDARD)')) {
        Write-ExLicLog 'This is Exchange Online Kiosk (2 GB mailbox). Choose another license if that is not intended.' Warn
    }
    $a
}

function Get-ExLicDeploymentAnswers {
    <# Repeats until every value is valid, asking only for what is missing or wrong. #>
    param($SignedIn, [System.Collections.IDictionary]$Provided, [switch]$Edit)
    $tenant = Get-ExLicTenantContext -SignedIn $SignedIn
    if (-not @($tenant.subscriptions).Count) { throw 'The account has no enabled Azure subscription in this tenant.' }
    if (-not @($tenant.skus).Count) { throw 'The tenant has no license with an Exchange mailbox plan.' }
    $askAdvanced = -not (Test-ExLicUnattended)
    while ($true) {
        $previous = Get-ExLicPreviousAnswers -Provided $Provided -Tenant $tenant
        $answers = Merge-ExLicSetupAnswers @($Provided, $previous.answers)
        $auto = @(Set-ExLicSetupDefaults -Answers $answers -Context $tenant)
        $context = $tenant + (Get-ExLicAnswerContext -Answers $answers -Tenant $tenant -Previous $previous)
        $context.unattended = Test-ExLicUnattended
        $context.preview = Test-ExLicWhatIf
        $problems = @(Test-ExLicSetupAnswers $answers -Context $context)
        if ($problems.Count) {
            Write-ExLicSetupProblems $problems
            if (Test-ExLicUnattended) { throw "Setup cannot continue: $($problems.Count) problem(s) listed above." }
            Read-ExLicSetupValues -Problems $problems -Provided $Provided -Context $context -Answers $answers
            if (Test-ExLicWindow) { $askAdvanced = $false; $Edit = $false }
            continue
        }
        if ($Edit -or ($askAdvanced -and -not $previous.found -and $answers['acceptPermissions'] -ne $true)) {
            $askAdvanced = $false; $Edit = $false
            if (Test-ExLicWindow) { Edit-ExLicWindowValues -Problems @() -Provided $Provided -Context $context -Answers $answers; continue }
            if ((Read-Host 'Change advanced options? [y/N]') -match '^(y|yes)$') { Read-ExLicAdvancedValues -Answers $answers -Provided $Provided; continue }
        }
        if ($previous.found) { Write-ExLicLog 'Existing deployment found; its choices are reused (upgrade).' Success }
        return @{ answers = Resolve-ExLicAnswers $answers $context; context = $context; auto = $auto }
    }
}

function Show-ExLicSummary {
    param($Answers, $SignedIn, [string[]]$Auto, $FirstSetup)
    Write-ExLicLog 'Deployment summary' Step
    $org = (Invoke-ExLicGraph -Path 'organization?$select=displayName').value[0]
    Write-ExLicLog "Tenant: $($org.displayName) ($((Get-AzContext).Tenant.Id)), signed in as $($SignedIn.name)"
    foreach ($k in $Answers.Keys) {
        $note = if ($Auto -contains $k) { '  (the only choice)' } else { '' }
        Write-ExLicLog ("  {0,-24} {1}{2}" -f $k, ($Answers[$k] -join ', '), $note)
    }
    Write-ExLicLog 'Operational settings (mode, schedule, batch sizes, safety limits) are managed in the web app.'
    foreach ($k in $FirstSetup.Keys) { Write-ExLicLog ("  prefilled {0,-14} {1}" -f $k, $(if ($k -eq 'addSchedule') { $FirstSetup[$k] | ConvertTo-Json -Compress } else { $FirstSetup[$k] })) }
    Write-ExLicLog @"

Resources created: resource group (if new), storage account (no shared keys), Log Analytics, Application Insights,
Automation account + PowerShell 7.4 runtime + runbook + schedules, App Service plan + web app, web app registration,
administrative unit, Exchange role group.

Permissions granted:
  Engine identity: Graph $($script:EngineGraphRoles -join ', '); Exchange.ManageAsApp;
                   Groups Administrator scoped to an administrative unit holding only the managed group;
                   Exchange roles View-Only Recipients, View-Only Configuration and a custom role limited to
                   Set-User -PermanentlyClearPreviousMailboxInfo and Expedite-Delicensing;
                   Storage Table Data Contributor on the storage account.
  Web identity:    Graph $($script:WebGraphRoles -join ', ') (read only); Storage Table Data Reader, Table Data
                   Contributor on the 'requests' table only; Automation Job Operator and Runbook Operator.
  Web app users:   app roles Reader, Operator, Admin (assignment required). $($Answers.webAdminUpn) becomes Admin.
  License:         $($Answers.skuPartNumber) is assigned to the managed group.

If the scoped group role or the custom Exchange role cannot be created, setup stops unless you approve the
broader alternative: GroupMember.ReadWrite.All (all groups) or Exchange Recipient Administrator (all recipients).
"@
}

#endregion

#region Directory objects

function Set-ExLicAppRole {
    param([string]$PrincipalId, [string]$ResourceAppId, [string[]]$Roles)
    $resource = Invoke-ExLicGraph -Path "servicePrincipals(appId='$ResourceAppId')?`$select=id,appRoles"
    $existing = @((Invoke-ExLicGraph -Path "servicePrincipals/$PrincipalId/appRoleAssignments").value)
    foreach ($value in $Roles) {
        $role = $resource.appRoles | Where-Object { $_.value -eq $value -and $_.allowedMemberTypes -contains 'Application' }
        if (-not $role) { throw "App role $value not found." }
        if ($existing | Where-Object { $_.appRoleId -eq $role.id -and $_.resourceId -eq $resource.id }) { continue }
        Invoke-ExLicRetry -What "permission $value" {
            Invoke-ExLicGraph -Method POST -Path "servicePrincipals/$PrincipalId/appRoleAssignments" -Body @{ principalId = $PrincipalId; resourceId = $resource.id; appRoleId = $role.id }
        } | Out-Null
        Write-ExLicLog "Granted $value"
    }
}

function Get-ExLicGroupMarker { param([string]$Prefix) "Managed by ExchangeHybridLicenseEnabler ($Prefix)." }

function Get-ExLicAppTag { param([string]$Prefix, [string]$SubscriptionId) "exlic:$Prefix`:$SubscriptionId" }

function Get-ExLicGroupMemberCount {
    param([string]$GroupId)
    $path = "groups/$GroupId/members?`$select=id&`$top=999"
    $count = 0
    while ($path) {
        $page = Invoke-ExLicGraph -Path $path
        $count += @($page.value | Where-Object { $_ }).Count
        $path = "$($page.'@odata.nextLink')" -replace '^https://graph\.microsoft\.com/v1\.0/', ''
    }
    $count
}

function Find-ExLicGroup {
    <# A group chosen by ID and one adopted by name must pass the same checks. #>
    param([string]$Id, [string]$Name)
    $select = '$select=id,displayName,description,securityEnabled,mailEnabled,onPremisesSyncEnabled,membershipRule,isAssignableToRole,assignedLicenses'
    if ($Id) { $g = Invoke-ExLicGraph -Path "groups/$Id`?$select" }
    else {
        $filter = [uri]::EscapeDataString($Name.Replace("'", "''"))
        $hit = @((Invoke-ExLicGraph -Path "groups?`$filter=displayName eq '$filter'&$select").value | Where-Object { $_ })
        if ($hit.Count -gt 1) { throw "More than one group is named '$Name'; pass managedGroupId instead." }
        if (-not $hit.Count) { return }
        $g = $hit[0]
    }
    if (-not $g.securityEnabled -or $g.mailEnabled -or $g.onPremisesSyncEnabled -or $g.membershipRule -or $g.isAssignableToRole) {
        throw "Group '$($g.displayName)' must be a cloud-only, assigned-membership security group that is not role-assignable."
    }
    $g
}

function Get-ExLicGroupExposure {
    <# Members who would get a mailbox plan, without preflight, the moment the license is assigned to the group. #>
    param($Group, $Sku)
    $mailboxPlans = @($Sku.servicePlans | Where-Object { $script:MailboxPlanNames -contains $_.servicePlanName } | ForEach-Object { "$($_.servicePlanId)" })
    $assigned = @($Group.assignedLicenses | Where-Object { $_.skuId -eq $Sku.skuId })
    if ($assigned.Count -and @($mailboxPlans | Where-Object { @($assigned[0].disabledPlans) -notcontains $_ }).Count) { return 0 }
    Get-ExLicGroupMemberCount $Group.id
}

function Confirm-ExLicGroupMembers {
    param($Answers)
    $count = [int]$Answers.groupMembersToLicense
    if (-not $count -or "$($script:Run.Params['allowGroupWithMembers'])" -eq 'True') { return }
    $what = "Group '$($Answers.managedGroupName)' has $count member(s). Assigning the license gives all of them a mailbox plan at once, without preflight."
    if (Test-ExLicUnattended) { throw "$what Use an empty group, or set allowGroupWithMembers to true in the config file." }
    Write-ExLicLog $what Warn
    if ((Read-Host "Type $count to license all $count member(s), or press Enter to cancel") -ne "$count") { throw 'Cancelled: the managed group has members.' }
}

function Approve-ExLicDeployment {
    <# Returns install, back or cancel. #>
    param($Answers, [System.Collections.IDictionary]$Provided, [scriptblock]$Preview)
    if (-not (Test-ExLicWindow)) {
        Confirm-ExLicGroupMembers $Answers
        if ($Provided['acceptPermissions'] -eq $true -or (Confirm-ExLicStep 'Approve these permissions and deploy?')) { return 'install' }
        return 'cancel'
    }
    $members = if ($Provided['allowGroupWithMembers'] -eq $true) { 0 } else { [int]$Answers.groupMembersToLicense }
    if ($Provided['acceptPermissions'] -eq $true -and -not $members) { return 'install' }
    while ($true) {
        $reply = Request-ExLicReply $script:Run.Options.Bridge @{ type = 'review'; members = $members; group = $Answers.managedGroupName }
        if ($reply.choice -ne 'preview') { break }
        & $Preview | Out-Null
    }
    if ($reply.choice -eq 'install') {
        # Remembered for this window only, so trying again after a failure does not ask twice.
        $Provided['acceptPermissions'] = $true
        if ($members) { $Provided['allowGroupWithMembers'] = $true }
    }
    $reply.choice
}

function New-ExLicGroupIfNeeded {
    param($Answers, $Manifest)
    if ($Answers.managedGroupId) { return $Answers.managedGroupId }
    $name = $Answers.managedGroupName
    $hit = Find-ExLicGroup -Name $name
    if ($hit) {
        if ("$($hit.description)".Contains((Get-ExLicGroupMarker $Answers.namePrefix))) { $Manifest.createdGroup = $true }
        return $hit.id
    }
    $g = Invoke-ExLicGraph -Method POST -Path 'groups' -Body @{
        displayName = $name; mailEnabled = $false; securityEnabled = $true
        mailNickname = ('exlic-' + [guid]::NewGuid().ToString('N').Substring(0, 10))
        description = "$(Get-ExLicGroupMarker $Answers.namePrefix) Members receive an Exchange license."
    }
    $Manifest.createdGroup = $true
    Write-ExLicLog "Created group $name" Success
    $g.id
}

function Set-ExLicManagedGroup {
    <# On a group change, the removal bookkeeping must describe the new group, not the old one. #>
    param($Answers, $Manifest)
    $previous = $Manifest.groupId
    $createdBefore = $Manifest.createdGroup
    $Manifest.createdGroup = $false
    $groupId = New-ExLicGroupIfNeeded -Answers $Answers -Manifest $Manifest
    if ($previous -and $previous -ne $groupId) {
        $Manifest.previousGroupId = $previous
        $Manifest.addedGroupLicense = $false
        $Manifest.Remove('licenseSkuId')
        Write-ExLicLog "The managed group changed. The previous group $previous keeps its license and members, and the engine no longer manages it." Warn
    } elseif ($createdBefore) { $Manifest.createdGroup = $true }
    $Manifest.groupId = $groupId
    $groupId
}

function Set-ExLicWebApplication {
    param($Answers, $Manifest)
    $name = "ExLic-$($Answers.namePrefix)-web"
    $tag = Get-ExLicAppTag $Answers.namePrefix $Answers.subscriptionId
    $app = @((Invoke-ExLicGraph -Path "applications?`$filter=tags/any(t:t eq '$tag')").value) | Select-Object -First 1
    if ($app) { $Manifest.createdApplication = $true }
    $appRoles = @($script:AppRoles | ForEach-Object { @{ id = $_.id; value = $_.value; displayName = $_.displayName; description = $_.description; isEnabled = $true; allowedMemberTypes = @('User') } })
    $scope = @{ id = $script:ScopeId; value = 'access_as_user'; type = 'User'; isEnabled = $true
        adminConsentDisplayName = 'Access ExLic web API'; adminConsentDescription = 'Access the ExLic web API as the signed-in user.'
        userConsentDisplayName = 'Access ExLic web API'; userConsentDescription = 'Access the ExLic web API on your behalf.' }
    if (-not $app) {
        $app = Invoke-ExLicGraph -Method POST -Path 'applications' -Body @{
            displayName = $name; signInAudience = 'AzureADMyOrg'; tags = @($tag); appRoles = $appRoles
            api = @{ requestedAccessTokenVersion = 2; oauth2PermissionScopes = @($scope) }
        }
        $Manifest.createdApplication = $true
        Write-ExLicLog "Created app registration $name" Success
    }
    $Manifest.appObjectId = $app.id; $Manifest.appId = $app.appId
    Invoke-ExLicRetry -What 'app registration' {
        Invoke-ExLicGraph -Method PATCH -Path "applications/$($app.id)" -Body @{ identifierUris = @("api://$($app.appId)") }
        Invoke-ExLicGraph -Method PATCH -Path "applications/$($app.id)" -Body @{ api = @{ requestedAccessTokenVersion = 2; oauth2PermissionScopes = @($scope); preAuthorizedApplications = @(@{ appId = $app.appId; delegatedPermissionIds = @($script:ScopeId) }) } }
    } | Out-Null
    $sp = Invoke-ExLicRetry -What 'service principal' {
        $found = @((Invoke-ExLicGraph -Path "servicePrincipals?`$filter=appId eq '$($app.appId)'").value) | Select-Object -First 1
        if (-not $found) { $found = Invoke-ExLicGraph -Method POST -Path 'servicePrincipals' -Body @{ appId = $app.appId; appRoleAssignmentRequired = $true; tags = @('WindowsAzureActiveDirectoryIntegratedApp') } }
        $found
    }
    $Manifest.appServicePrincipalId = $sp.id
    $admin = Invoke-ExLicGraph -Path "users/$([uri]::EscapeDataString($Answers.webAdminUpn))?`$select=id,userPrincipalName"
    $adminRole = ($script:AppRoles | Where-Object value -eq 'Admin').id
    Invoke-ExLicRetry -What 'admin role assignment' {
        $current = @((Invoke-ExLicGraph -Path "servicePrincipals/$($sp.id)/appRoleAssignedTo").value)
        if (-not ($current | Where-Object { $_.principalId -eq $admin.id -and $_.appRoleId -eq $adminRole })) {
            Invoke-ExLicGraph -Method POST -Path "servicePrincipals/$($sp.id)/appRoleAssignedTo" -Body @{ principalId = $admin.id; resourceId = $sp.id; appRoleId = $adminRole }
        }
    } | Out-Null
    # Sign-in scopes only, so users are not blocked by a restricted user-consent policy.
    $graph = Invoke-ExLicGraph -Path "servicePrincipals(appId='$($script:GraphAppId)')?`$select=id"
    Invoke-ExLicRetry -What 'sign-in consent' {
        $grants = @((Invoke-ExLicGraph -Path "oauth2PermissionGrants?`$filter=clientId eq '$($sp.id)'").value)
        if (-not ($grants | Where-Object resourceId -eq $graph.id)) {
            Invoke-ExLicGraph -Method POST -Path 'oauth2PermissionGrants' -Body @{ clientId = $sp.id; consentType = 'AllPrincipals'; resourceId = $graph.id; scope = 'openid profile offline_access' }
        }
    } | Out-Null
    $app.appId
}

function Confirm-ExLicBroadPermission {
    <# A fallback grants more than documented, so it needs its own approval even in unattended runs. #>
    param([string]$Name, [string]$What)
    if ("$($script:Run.Params[$Name])" -eq 'True') { Write-ExLicLog "$What Approved by $Name." Warn; return }
    if (Test-ExLicUnattended) { throw "$What To approve it, set $Name to true in the config file." }
    Write-ExLicLog $What Warn
    $granted = if (Test-ExLicWindow) { Confirm-ExLicStep "$What`n`nGrant it anyway?" } else { (Read-Host 'Grant it anyway? [y/N]') -match '^(y|yes)$' }
    if (-not $granted) { throw "Cancelled: $Name was not approved." }
}

function Remove-ExLicAppRole {
    param([string]$PrincipalId, [string]$ResourceAppId, [string]$Role)
    $resource = Invoke-ExLicGraph -Path "servicePrincipals(appId='$ResourceAppId')?`$select=id,appRoles"
    $roleId = ($resource.appRoles | Where-Object { $_.value -eq $Role }).id
    $assigned = @((Invoke-ExLicGraph -Path "servicePrincipals/$PrincipalId/appRoleAssignments").value |
            Where-Object { $_.appRoleId -eq $roleId -and $_.resourceId -eq $resource.id })
    foreach ($a in $assigned) {
        Invoke-ExLicGraph -Method DELETE -Path "servicePrincipals/$PrincipalId/appRoleAssignments/$($a.id)"
        Write-ExLicLog "Removed $Role" Success
    }
}

function Set-ExLicGroupPermission {
    <# Preferred: Groups Administrator limited to an administrative unit that contains only the managed group. #>
    param($Answers, $Manifest, [string]$PrincipalId, [string]$GroupId)
    if ($script:Run.Params['groupPermission'] -ne 'GraphAppRole') {
        $scoped = $false
        try {
            $auName = "ExLic-$($Answers.namePrefix)"
            $au = @((Invoke-ExLicGraph -Path "directory/administrativeUnits?`$filter=displayName eq '$auName'").value) | Select-Object -First 1
            if ($au -and $au.description -eq $script:AuDescription) { $Manifest.createdAdministrativeUnit = $true }
            if (-not $au) {
                $au = Invoke-ExLicGraph -Method POST -Path 'directory/administrativeUnits' -Body @{ displayName = $auName; description = $script:AuDescription }
                $Manifest.createdAdministrativeUnit = $true
            }
            $Manifest.administrativeUnitId = $au.id
            Invoke-ExLicRetry -What 'administrative unit membership' {
                $members = @((Invoke-ExLicGraph -Path "directory/administrativeUnits/$($au.id)/members?`$select=id").value | Where-Object { $_ })
                $others = @($members | Where-Object { $_.id -ne $GroupId })
                # Only this deployment's previous group may be moved out; anything else belongs to someone else.
                if (@($others | Where-Object { $au.description -ne $script:AuDescription -or $_.id -ne $Manifest.previousGroupId }).Count) { throw "Administrative unit $auName contains other objects." }
                foreach ($o in $others) {
                    Invoke-ExLicGraph -Method DELETE -Path "directory/administrativeUnits/$($au.id)/members/$($o.id)/`$ref"
                    Write-ExLicLog "Removed the previous managed group $($o.id) from administrative unit $auName."
                }
                if ($members.Count -eq $others.Count) { Invoke-ExLicGraph -Method POST -Path "directory/administrativeUnits/$($au.id)/members/`$ref" -Body @{ '@odata.id' = "https://graph.microsoft.com/v1.0/groups/$GroupId" } }
            } | Out-Null
            Invoke-ExLicRetry -What 'scoped role assignment' {
                $existing = @((Invoke-ExLicGraph -Path "roleManagement/directory/roleAssignments?`$filter=principalId eq '$PrincipalId'").value)
                $hit = $existing | Where-Object { $_.roleDefinitionId -eq $script:GroupsAdminRole -and $_.directoryScopeId -eq "/administrativeUnits/$($au.id)" }
                if (-not $hit) { $hit = Invoke-ExLicGraph -Method POST -Path 'roleManagement/directory/roleAssignments' -Body @{ principalId = $PrincipalId; roleDefinitionId = $script:GroupsAdminRole; directoryScopeId = "/administrativeUnits/$($au.id)" } }
                $Manifest.directoryRoleAssignmentIds = @($Manifest.directoryRoleAssignmentIds) + @($hit.id) | Where-Object { $_ } | Select-Object -Unique
            } | Out-Null
            $scoped = $true
        } catch {
            $what = "Scoped role assignment failed ($($_.Exception.Message)). The alternative, GroupMember.ReadWrite.All, lets the engine change the members of any group."
            # An upgrade that already holds it grants nothing new.
            if ($Manifest.groupPermission -eq 'GraphAppRole') { Write-ExLicLog $what Warn } else { Confirm-ExLicBroadPermission -Name 'allowBroadGroupPermission' -What $what }
        }
        if ($scoped) {
            Remove-ExLicAppRole -PrincipalId $PrincipalId -ResourceAppId $script:GraphAppId -Role 'GroupMember.ReadWrite.All'
            $Manifest.groupPermission = 'AdministrativeUnit'
            Write-ExLicLog 'Engine may manage members of the managed group only (scoped Groups Administrator).' Success
            return
        }
    }
    Set-ExLicAppRole -PrincipalId $PrincipalId -ResourceAppId $script:GraphAppId -Roles @('GroupMember.ReadWrite.All')
    $Manifest.groupPermission = 'GraphAppRole'
}

function Set-ExLicExchangePermission {
    param([string]$Prefix, $Manifest, [string]$EngineId, [string]$EngineAppId)
    $hadFallback = $Manifest.exchange.fallback
    try {
        $Manifest.exchange = Invoke-ExLicRetry -What 'Exchange service principal' -Attempts 4 -Seconds 30 {
            Invoke-ExLicExchangeSetup -Mode Install -Prefix $Prefix -AppId $EngineAppId -ObjectId $EngineId
        }
    } catch {
        # A sign-in or local client problem, or a role that cannot be restricted, is not solved by broader rights.
        if ($_.Exception.Message -match 'documented permissions' -or (-not $hadFallback -and $_.Exception.Message -match 'failed \(connect\)|Access to the path')) { throw }
        $what = "Custom Exchange role group failed ($($_.Exception.Message)). The alternative, Exchange Recipient Administrator, can manage every recipient in the organization."
        if ($hadFallback) { Write-ExLicLog $what Warn } else { Confirm-ExLicBroadPermission -Name 'allowBroadExchangeRole' -What $what }
        $hit = Get-ExLicExchangeAdminAssignment -PrincipalId $EngineId
        if (-not $hit) { $hit = Invoke-ExLicGraph -Method POST -Path 'roleManagement/directory/roleAssignments' -Body @{ principalId = $EngineId; roleDefinitionId = $script:ExchangeRecipientAdminRole; directoryScopeId = '/' } }
        $Manifest.directoryRoleAssignmentIds = @($Manifest.directoryRoleAssignmentIds) + @($hit.id) | Select-Object -Unique
        $Manifest.exchange = @{ fallback = 'ExchangeRecipientAdministrator' }
    }
    if ($hadFallback -and -not $Manifest.exchange.fallback) {
        # The least-privilege role group works now, so withdraw the broader role granted earlier.
        $old = Get-ExLicExchangeAdminAssignment -PrincipalId $EngineId
        if ($old) {
            $null = Invoke-ExLicGraph -Method DELETE -Path "roleManagement/directory/roleAssignments/$($old.id)"
            $Manifest.directoryRoleAssignmentIds = @($Manifest.directoryRoleAssignmentIds | Where-Object { $_ -ne $old.id })
            Write-ExLicLog 'Removed the Exchange Recipient Administrator fallback role.' Success
        }
    }
}

function Invoke-ExLicExchangeSetup {
    <# Runs in a child process: Exchange and Azure modules load conflicting authentication libraries. #>
    param([ValidateSet('Install', 'Remove')][string]$Mode, [string]$Prefix, [string]$AppId, [string]$ObjectId)
    $o = $script:Run.Options
    $result = Join-Path ([IO.Path]::GetTempPath()) "exlic-exo-$([guid]::NewGuid().ToString('N')).json"
    $org = (Invoke-ExLicGraph -Path 'organization?$select=verifiedDomains').value[0].verifiedDomains | Where-Object isInitial | Select-Object -ExpandProperty name
    $arguments = @('-NoProfile', '-File', (Join-Path $script:Run.Root 'scripts\Set-ExLicExchange.ps1'),
        '-Mode', $Mode, '-Prefix', $Prefix, '-Organization', $org, '-ResultFile', $result)
    if ($AppId) { $arguments += @('-AppId', $AppId, '-ObjectId', $ObjectId) }
    if ($o.ApplicationId) { $arguments += @('-AuthAppId', $o.ApplicationId, '-CertificateThumbprint', $o.CertificateThumbprint) }
    elseif ($o.UseDeviceAuthentication) { $arguments += '-Device' }
    $pwsh = (Get-Process -Id $PID).Path
    & $pwsh @arguments | ForEach-Object { Write-ExLicLog "  $_" }
    $code = $LASTEXITCODE
    $data = if (Test-Path $result) { Get-Content $result -Raw | ConvertFrom-Json -AsHashtable } else { @{} }
    Remove-Item $result -ErrorAction SilentlyContinue
    if ($code -ne 0) { throw "Exchange setup failed ($($data.stage)): $($data.error)" }
    $data
}

#endregion

#region Azure resources

function Get-ExLicAlertResources {
    <# The optional Azure Monitor resources from infra/main.bicep. #>
    param([string]$Prefix)
    foreach ($rule in 'job-failed', 'no-successful-run', 'breaker-tripped', 'reviews-waiting') { , @("Microsoft.Insights/scheduledQueryRules/$Prefix-$rule", '2023-12-01') }
    , @("Microsoft.Insights/actionGroups/$Prefix-alerts", '2023-01-01')
}

function Get-ExLicTemplate {
    $bicep = Get-Command bicep -ErrorAction SilentlyContinue
    if ($bicep) {
        $json = & $bicep.Source build (Join-Path $script:Run.Root 'infra\main.bicep') --stdout
        if ($LASTEXITCODE -eq 0) { return ($json | Out-String | ConvertFrom-Json -AsHashtable) }
    }
    Get-Content (Join-Path $script:Run.Root 'infra\main.json') -Raw | ConvertFrom-Json -AsHashtable
}

function New-ExLicDeploymentBody {
    param([hashtable]$Parameters)
    $body = @{ properties = @{ mode = 'Incremental'; template = (Get-ExLicTemplate); parameters = @{} } }
    foreach ($k in $Parameters.Keys) { $body.properties.parameters[$k] = @{ value = $Parameters[$k] } }
    $body
}

function Get-ExLicRegionProblem {
    <# ARM validation only, creates nothing. Returns why the region cannot host the resources, otherwise $null. #>
    param($Answers)
    $body = New-ExLicDeploymentBody @{
        namePrefix = $Answers.namePrefix; location = $Answers.location; appServiceSku = $Answers.appServiceSku
        webClientId = [guid]::Empty.ToString(); organization = 'example.onmicrosoft.com'; groupId = [guid]::Empty.ToString()
    }
    $path = "/subscriptions/$($Answers.subscriptionId)/resourcegroups/$($Answers.resourceGroup)/providers/Microsoft.Resources/deployments/exlic-validate/validate?api-version=2022-09-01"
    try { $null = Invoke-ExLicArm -Method POST -Path $path -Body $body }
    catch {
        $message = $_.Exception.Message
        if ($message -match 'quota|SkuNotAvailable|LocationNotAvailable|not available (in|for) (the )?location|already exists in location|InvalidResourceLocation') {
            if ($message -match 'Current Limit \(([^)]+)\): (\d+)') { return "the subscription quota for $($Matches[1]) is $($Matches[2])." }
            return $message
        }
        # Anything else is reported by the deployment itself.
    }
    $null
}

function Invoke-ExLicTemplate {
    param($Answers, [hashtable]$Parameters, [switch]$Preview)
    $rgPath = "/subscriptions/$($Answers.subscriptionId)/resourcegroups/$($Answers.resourceGroup)"
    $body = New-ExLicDeploymentBody $Parameters
    if ($Preview) {
        $r = Invoke-AzRestMethod -Method POST -Path "$rgPath/providers/Microsoft.Resources/deployments/exlic-whatif/whatIf?api-version=2022-09-01" -Payload ($body | ConvertTo-Json -Depth 40 -Compress)
        if ($r.StatusCode -eq 202) {
            $location = $r.Headers.Location.AbsoluteUri
            do { Start-Sleep 5; $r = Invoke-AzRestMethod -Uri $location -Method GET } while ($r.StatusCode -eq 202)
        }
        $changes = ($r.Content | ConvertFrom-Json).properties.changes
        foreach ($c in $changes) { Write-ExLicLog "$($c.changeType): $($c.resourceId -replace '.*/providers/', '')" WhatIf }
        return
    }
    $name = "exlic-$([datetime]::UtcNow.ToString('yyyyMMddHHmmss'))"
    Invoke-ExLicRetry -What 'deployment prerequisites' -Attempts 3 -Seconds 30 {
        $null = Invoke-ExLicArm -Method PUT -Path "$rgPath/providers/Microsoft.Resources/deployments/$name`?api-version=2022-09-01" -Body $body
        do {
            Start-Sleep 10
            $d = Invoke-ExLicArm -Path "$rgPath/providers/Microsoft.Resources/deployments/$name`?api-version=2022-09-01"
        } while ($d.properties.provisioningState -in 'Accepted', 'Running')
        if ($d.properties.provisioningState -ne 'Succeeded') {
            $ops = (Invoke-ExLicArm -Path "$rgPath/providers/Microsoft.Resources/deployments/$name/operations?api-version=2022-09-01").value
            $errors = @($ops | Where-Object { $_.properties.provisioningState -eq 'Failed' } | ForEach-Object { "$($_.properties.targetResource.resourceType): $($_.properties.statusMessage.error.message)" })
            throw "Deployment failed: $($errors -join ' | ') $($d.properties.error.message)"
        }
        $outputs = @{}
        foreach ($p in $d.properties.outputs.PSObject.Properties) { $outputs[$p.Name] = $p.Value.value }
        $outputs
    }
}

function Get-ExLicRunbookContent {
    param([string]$Name = $script:RunbookName)
    $entry = Get-Content (Join-Path $script:Run.Root "runbooks\$Name.ps1") -Raw
    $module = Get-Content (Join-Path $script:Run.Root 'runbooks\ExLic.Engine.psm1') -Raw
    $entry.Replace('#__EXLIC_ENGINE__', $module)
}

function Publish-ExLicRunbook {
    param([string]$AutomationId, [string]$Name)
    $runbook = "$AutomationId/runbooks/$Name"
    Invoke-ExLicRetry -What 'runtime module' -Attempts 30 -Seconds 10 {
        $p = Invoke-ExLicArm -Path "$AutomationId/runtimeEnvironments/ExLic-PS74/packages/ExchangeOnlineManagement?api-version=2024-10-23"
        if ($p.properties.provisioningState -ne 'Succeeded') { throw "Exchange module state: $($p.properties.provisioningState) $($p.properties.error.message)" }
    } | Out-Null
    $token = (Get-AzAccessToken -ResourceUrl 'https://management.azure.com/' -WarningAction SilentlyContinue).Token
    Invoke-RestMethod -Method PUT -Uri "https://management.azure.com$runbook/draft/content?api-version=2023-11-01" -Authentication Bearer -Token $token -Body ([Text.Encoding]::UTF8.GetBytes((Get-ExLicRunbookContent -Name $Name))) -ContentType 'text/powershell' | Out-Null
    Start-Sleep 5
    Invoke-ExLicRetry -What 'runbook draft' { Invoke-ExLicArm -Method POST -Path "$runbook/publish?api-version=2023-11-01" } | Out-Null
    Invoke-ExLicRetry -What 'runbook publish' {
        $r = Invoke-ExLicArm -Path "$runbook`?api-version=2023-11-01"
        if ($r.properties.state -ne 'Published') { throw "Runbook state: $($r.properties.state)" }
    } | Out-Null
    Write-ExLicLog "Runbook $Name published." Success
}

function Invoke-ExLicWithSetupRunbook {
    <# The web identity can start any runbook in the account, so the setup runbook exists only while deploying. #>
    param([string]$AutomationId, [scriptblock]$Action)
    $done = $false
    try {
        Publish-ExLicRunbook -AutomationId $AutomationId -Name $script:SetupRunbookName
        & $Action
        $done = $true
    } finally {
        $script:Run.CleaningUp = $true
        try {
            $null = Invoke-ExLicArm -Method DELETE -Path "$AutomationId/runbooks/$($script:SetupRunbookName)?api-version=2023-11-01" -AllowNotFound
        } catch {
            Write-ExLicLog "Delete the runbook $($script:SetupRunbookName) from the Automation account: $($_.Exception.Message)" Error
            if ($done) { throw }
        } finally { $script:Run.CleaningUp = $false }
    }
}

function Set-ExLicSchedules {
    param([string]$AutomationId, [int]$IntervalMinutes)
    $links = @((Invoke-ExLicArm -Path "$AutomationId/jobSchedules?api-version=2023-11-01").value | Where-Object { $_.properties.runbook.name -eq $script:RunbookName })
    $existing = @((Invoke-ExLicArm -Path "$AutomationId/schedules?api-version=2023-11-01").value | Where-Object { $_.name -like 'ExLic-*' })
    $wanted = 0..([int](60 / $IntervalMinutes) - 1) | ForEach-Object { 'ExLic-hourly-{0:D2}' -f ($_ * $IntervalMinutes) }
    foreach ($s in $existing | Where-Object { $wanted -notcontains $_.name }) {
        $null = Invoke-ExLicArm -Method DELETE -Path "$AutomationId/schedules/$($s.name)?api-version=2023-11-01"
    }
    foreach ($name in $wanted) {
        $minute = [int]$name.Substring($name.Length - 2)
        if (-not ($existing | Where-Object name -eq $name)) {
            $now = [datetime]::UtcNow
            $start = $now.Date.AddHours($now.Hour).AddMinutes($minute)
            while ($start -lt $now.AddMinutes(10)) { $start = $start.AddHours(1) }
            $null = Invoke-ExLicArm -Method PUT -Path "$AutomationId/schedules/$name`?api-version=2023-11-01" -Body @{
                name = $name; properties = @{ frequency = 'Hour'; interval = 1; startTime = $start.ToString("yyyy-MM-ddTHH:mm:ss+00:00"); timeZone = 'UTC'; description = 'ExLic engine run' }
            }
        }
        if (-not ($links | Where-Object { $_.properties.schedule.name -eq $name })) {
            $null = Invoke-ExLicArm -Method PUT -Path "$AutomationId/jobSchedules/$([guid]::NewGuid())?api-version=2023-11-01" -Body @{
                properties = @{ schedule = @{ name = $name }; runbook = @{ name = $script:RunbookName }; parameters = @{ Action = 'Scheduled' } }
            }
        }
    }
    Write-ExLicLog "Engine scheduled every $IntervalMinutes minutes." Success
}

function Invoke-ExLicRunbookJob {
    param([string]$AutomationId, [hashtable]$Parameters, [int]$TimeoutMinutes = 20)
    $jobId = [guid]::NewGuid().ToString()
    $job = "$AutomationId/jobs/$jobId"
    $null = Invoke-ExLicArm -Method PUT -Path "$job`?api-version=2023-11-01" -Body @{ properties = @{ runbook = @{ name = $script:SetupRunbookName }; parameters = $Parameters } }
    $deadline = (Get-Date).AddMinutes($TimeoutMinutes)
    do {
        Start-Sleep 10
        $status = (Invoke-ExLicArm -Path "$job`?api-version=2023-11-01").properties.status
    } while ($status -notin 'Completed', 'Failed', 'Stopped', 'Suspended' -and (Get-Date) -lt $deadline)
    $output = Invoke-AzRestMethod -Method GET -Path "$job/output?api-version=2023-11-01"
    if ($status -ne 'Completed') {
        $exception = (Invoke-ExLicArm -Path "$job`?api-version=2023-11-01").properties.exception
        throw "Runbook job $($Parameters.Action) ended with status $status. $exception $($output.Content)"
    }
    [string]$output.Content
}

function Publish-ExLicWebApp {
    param([string]$SiteName)
    $zip = Join-Path ([IO.Path]::GetTempPath()) "exlic-web-$([guid]::NewGuid().ToString('N')).zip"
    Compress-Archive -Path (Join-Path $script:Run.Root 'webapp\dist\*') -DestinationPath $zip -Force
    try {
        $token = (Get-AzAccessToken -ResourceUrl 'https://management.azure.com/' -WarningAction SilentlyContinue).Token
        Invoke-ExLicRetry -What 'web app deployment endpoint' -Attempts 6 -Seconds 20 {
            Invoke-RestMethod -Method POST -Uri "https://$SiteName.scm.azurewebsites.net/api/zipdeploy?isAsync=true" -Authentication Bearer -Token $token -InFile $zip -ContentType 'application/zip' -TimeoutSec 600
        } | Out-Null
        $deadline = (Get-Date).AddMinutes(10)
        do {
            Start-Sleep 10
            $d = try { Invoke-RestMethod -Uri "https://$SiteName.scm.azurewebsites.net/api/deployments/latest" -Authentication Bearer -Token $token } catch { $null }
        } while ((-not $d -or $d.status -notin 3, 4) -and (Get-Date) -lt $deadline)
        if ($d.status -ne 4) { throw "Web app deployment did not succeed: $($d.status_text)" }
        Write-ExLicLog 'Web app deployed.' Success
    } finally { Remove-Item $zip -ErrorAction SilentlyContinue }
}

function Save-ExLicManifest {
    param([string]$AutomationId, $Manifest, [string]$Folder)
    $json = $Manifest | ConvertTo-Json -Depth 10 -Compress
    $null = Invoke-ExLicArm -Method PUT -Path "$AutomationId/variables/ExLicManifest?api-version=2023-11-01" -Body @{ name = 'ExLicManifest'; properties = @{ value = ($json | ConvertTo-Json); isEncrypted = $false; description = 'What the deployment created; used by upgrade and removal.' } }
    $file = Join-Path $Folder "exlic-manifest-$($Manifest.answers.namePrefix).json"
    $Manifest | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $file
    Write-ExLicLog "Manifest saved to $file"
}

#endregion

function Initialize-ExLicRun {
    param([hashtable]$Options, [string]$Kind)
    $script:Run.Options = $Options
    $script:Run.Root = $Options.Root
    $script:Run.Params = @{}
    $script:Run.Outcome = 'done'; $script:Run.WebUrl = ''; $script:Run.ConfigText = ''
    if ($Options.ParameterFile) {
        $p = Get-Content -LiteralPath $Options.ParameterFile -Raw | ConvertFrom-Json -AsHashtable
        foreach ($k in $p.Keys) { $script:Run.Params[$k] = if ($p[$k] -is [array]) { $p[$k] -join ',' } else { $p[$k] } }
    }
    $script:Run.Log = if ($Options.LogPath) { $Options.LogPath } else { Join-Path (Get-Location) "exlic-$Kind-$(Get-Date -Format 'yyyyMMdd-HHmmss').log" }
    Write-ExLicLog "ExchangeHybridLicenseEnabler $Kind. Log: $($script:Run.Log)"
}

function Show-ExLicPreview {
    param($Answers)
    Write-ExLicLog 'No changes will be made.' WhatIf
    if (-not $Answers.managedGroupId) { Write-ExLicLog "Create group $($Answers.managedGroupName) and assign $($Answers.skuPartNumber)" WhatIf }
    if ($Answers.groupMembersToLicense) { Write-ExLicLog "Stop unless approved: $($Answers.groupMembersToLicense) member(s) of $($Answers.managedGroupName) would be licensed without preflight" WhatIf }
    Write-ExLicLog "Create or update app registration ExLic-$($Answers.namePrefix)-web, administrative unit, Exchange role group, runbook, schedules and web app" WhatIf
    if ($Answers.resourceGroupExists) {
        $empty = [guid]::Empty.ToString()
        Invoke-ExLicTemplate -Answers $Answers -Preview -Parameters @{
            namePrefix = $Answers.namePrefix; webClientId = $empty; organization = 'example.onmicrosoft.com'; groupId = $empty
            appServiceSku = $Answers.appServiceSku; location = $Answers.location; alertEmail = [string]$Answers.alertEmail; monitorIntervalMinutes = [int]$Answers.monitorIntervalMinutes
        }
    } else { Write-ExLicLog "Create resource group $($Answers.resourceGroup) and deploy infra/main.bicep" WhatIf }
}

# The steps after approval, in order; the setup window shows their progress.
$script:DeploymentSteps = @(
    'Resource providers and resource group', 'Region capacity check', 'Managed group and web app registration', 'Azure resources',
    'Permissions for the managed identities', 'Exchange Online permissions', 'Group license', 'Runbooks, schedules and settings', 'Web app', 'Health check'
)

function Get-ExLicDeploymentSteps { $script:DeploymentSteps }

function Get-ExLicRunResult {
    <# What the setup window shows on its last screen. #>
    @{ outcome = $script:Run.Outcome; webUrl = $script:Run.WebUrl; log = $script:Run.Log; config = $script:Run.ConfigText; suggestedName = $script:Run.ConfigName }
}

function Invoke-ExLicDeployment {
    param([hashtable]$Options)
    Initialize-ExLicRun -Options $Options -Kind 'deploy'
    try {
        Write-ExLicLog 'Configuration' Step
        $provided = Import-ExLicSetupValues $Options
        $script:Run.Params = $provided
        $script:Run.Provided = $provided
        foreach ($pair in @(('TenantId', 'tenantId'), ('ApplicationId', 'applicationId'), ('CertificateThumbprint', 'certificateThumbprint'))) {
            if ($provided[$pair[1]]) { $script:Run.Options[$pair[0]] = $provided[$pair[1]] }
        }

        Write-ExLicLog 'Checking prerequisites' Step
        Install-ExLicModules
        Connect-ExLicCloud
        $signedIn = Get-ExLicSignedIn
        $org = (Invoke-ExLicGraph -Path 'organization?$select=displayName,verifiedDomains').value[0]
        Write-ExLicLog "Tenant: $($org.displayName) ($((Get-AzContext).Tenant.Id)). Account: $($signedIn.name)." Success
        Assert-ExLicDirectoryRoles $signedIn

        $decision = 'back'
        for ($edit = $false; $decision -eq 'back'; $edit = $true) {
            $setup = Get-ExLicDeploymentAnswers -SignedIn $signedIn -Provided $provided -Edit:$edit
            $answers = $setup.answers
            $firstSetup = ConvertTo-ExLicFirstSetupSettings $provided
            Set-AzContext -SubscriptionId $answers.subscriptionId -WarningAction SilentlyContinue | Out-Null
            $subScope = "/subscriptions/$($answers.subscriptionId)"
            Assert-ExLicAzureRoles -Scope $(if ($answers.resourceGroupExists) { "$subScope/resourceGroups/$($answers.resourceGroup)" } else { $subScope })
            Show-ExLicSummary -Answers $answers -SignedIn $signedIn -Auto $setup.auto -FirstSetup $firstSetup
            $rgPath = "$subScope/resourcegroups/$($answers.resourceGroup)"
            if (Test-ExLicWhatIf) { Show-ExLicPreview $answers; return }
            if ($Options.ResetSettings) { Write-ExLicLog 'Settings are reset: additions and cleanup pause until an Admin completes First Setup in the web app.' Warn }
            $decision = Approve-ExLicDeployment -Answers $answers -Provided $provided -Preview { Show-ExLicPreview $answers }
        }
        if ($decision -ne 'install') { Write-ExLicLog 'Cancelled.' Warn; $script:Run.Outcome = 'cancelled'; return }

        $manifest = Get-ExLicExistingManifest $answers.subscriptionId $answers.resourceGroup $answers.namePrefix
        if (-not $manifest) { $manifest = @{ version = 1; createdUtc = [datetime]::UtcNow.ToString('o'); createdResourceGroup = $false; createdGroup = $false; createdApplication = $false; createdAdministrativeUnit = $false; directoryRoleAssignmentIds = @(); addedGroupLicense = $false } }

        Write-ExLicLog 'Resource providers and resource group' Step
        foreach ($ns in 'Microsoft.Storage', 'Microsoft.Network', 'Microsoft.Web', 'Microsoft.Automation', 'Microsoft.OperationalInsights', 'Microsoft.Insights') {
            $p = Invoke-ExLicArm -Path "$subScope/providers/$ns`?api-version=2022-09-01"
            if ($p.registrationState -ne 'Registered') { $null = Invoke-ExLicArm -Method POST -Path "$subScope/providers/$ns/register?api-version=2022-09-01" }
        }
        if (-not $answers.resourceGroupExists) {
            $null = Invoke-ExLicArm -Method PUT -Path "$rgPath`?api-version=2021-04-01" -Body @{ location = $answers.location; tags = @{ 'exlic-deployment' = $answers.namePrefix } }
            $manifest.createdResourceGroup = $true
        } else {
            # A tag we set ourselves means an earlier (possibly failed) run created this resource group.
            $rg = Invoke-ExLicArm -Path "$rgPath`?api-version=2021-04-01"
            if ($rg.tags.'exlic-deployment' -eq $answers.namePrefix) { $manifest.createdResourceGroup = $true }
        }

        Write-ExLicLog 'Region capacity check' Step
        for ($problem = Get-ExLicRegionProblem $answers; $problem; $problem = Get-ExLicRegionProblem $answers) {
            Write-ExLicLog "Region $($answers.location) cannot host this deployment: $problem" Warn
            if (Test-ExLicUnattended) { throw 'Choose another region (location), or request a quota increase.' }
            $provided.Remove('location')
            Read-ExLicSetupValues -Problems @([pscustomobject]@{ name = 'location'; code = 'Capacity' }) -Provided $provided -Context $setup.context
            $answers.location = (Find-ExLicOption $setup.context.locations $provided['location'] 'name', 'displayName').name ?? $provided['location']
        }
        Write-ExLicLog "Region $($answers.location) has capacity." Success

        Write-ExLicLog 'Managed group and web app registration' Step
        $groupId = Set-ExLicManagedGroup -Answers $answers -Manifest $manifest
        $answers.managedGroupId = $groupId
        $webClientId = Set-ExLicWebApplication -Answers $answers -Manifest $manifest
        $initialDomain = ($org.verifiedDomains | Where-Object isInitial).name

        Write-ExLicLog 'Azure resources' Step
        $outputs = Invoke-ExLicTemplate -Answers $answers -Parameters @{
            namePrefix = $answers.namePrefix; location = $answers.location; webClientId = $webClientId
            organization = $initialDomain; groupId = $groupId; appServiceSku = $answers.appServiceSku
            alertEmail = [string]$answers.alertEmail; monitorIntervalMinutes = [int]$answers.monitorIntervalMinutes
        }
        if (-not $answers.alertEmail) {
            # Incremental deployment keeps alerts created earlier, so remove them when they are turned off.
            foreach ($item in Get-ExLicAlertResources $answers.namePrefix) {
                $null = Invoke-ExLicArm -Method DELETE -Path "$rgPath/providers/$($item[0])?api-version=$($item[1])" -AllowNotFound
            }
        }
        $automationId = "$subScope/resourceGroups/$($answers.resourceGroup)/providers/Microsoft.Automation/automationAccounts/$($outputs.automationAccountName)"
        $manifest.subscriptionId = $answers.subscriptionId
        $manifest.resourceGroup = $answers.resourceGroup
        $manifest.resources = $outputs
        $manifest.answers = $answers
        Save-ExLicManifest -AutomationId $automationId -Manifest $manifest -Folder (Get-Location)
        Invoke-ExLicRetry -What 'redirect URI' {
            Invoke-ExLicGraph -Method PATCH -Path "applications/$($manifest.appObjectId)" -Body @{ spa = @{ redirectUris = @($outputs.webUrl, "$($outputs.webUrl)/", "$($outputs.webUrl)/redirect.html") } }
        } | Out-Null

        Write-ExLicLog 'Permissions for the managed identities' Step
        $engineSp = Invoke-ExLicRetry -What 'engine identity' { Invoke-ExLicGraph -Path "servicePrincipals/$($outputs.automationPrincipalId)?`$select=id,appId" }
        $webSp = Invoke-ExLicRetry -What 'web identity' { Invoke-ExLicGraph -Path "servicePrincipals/$($outputs.webPrincipalId)?`$select=id,appId" }
        $manifest.engineServicePrincipalId = $engineSp.id; $manifest.engineAppId = $engineSp.appId; $manifest.webPrincipalId = $webSp.id
        Set-ExLicAppRole -PrincipalId $engineSp.id -ResourceAppId $script:GraphAppId -Roles $script:EngineGraphRoles
        Set-ExLicAppRole -PrincipalId $engineSp.id -ResourceAppId $script:ExchangeAppId -Roles @('Exchange.ManageAsApp')
        Set-ExLicAppRole -PrincipalId $webSp.id -ResourceAppId $script:GraphAppId -Roles $script:WebGraphRoles
        Set-ExLicGroupPermission -Answers $answers -Manifest $manifest -PrincipalId $engineSp.id -GroupId $groupId

        Write-ExLicLog 'Exchange Online permissions' Step
        Set-ExLicExchangePermission -Prefix $answers.namePrefix -Manifest $manifest -EngineId $engineSp.id -EngineAppId $engineSp.appId

        Write-ExLicLog 'Group license' Step
        $sku = (Invoke-ExLicGraph -Path 'subscribedSkus').value | Where-Object skuId -eq $answers.skuId
        $disabled = @($sku.servicePlans | Where-Object { $_.appliesTo -eq 'User' -and $answers.servicePlans -notcontains $_.servicePlanName } | ForEach-Object { $_.servicePlanId })
        $current = @((Invoke-ExLicGraph -Path "groups/$groupId`?`$select=assignedLicenses").assignedLicenses)
        $assigned = $current | Where-Object skuId -eq $answers.skuId
        $samePlans = $assigned -and ((@($assigned.disabledPlans | Sort-Object) -join ',') -eq (@($disabled | Sort-Object) -join ','))
        if (-not $samePlans) {
            Invoke-ExLicRetry -What 'group license' {
                Invoke-ExLicGraph -Method POST -Path "groups/$groupId/assignLicense" -Body @{ addLicenses = @(@{ skuId = $answers.skuId; disabledPlans = $disabled }); removeLicenses = @() }
            } | Out-Null
            if (-not $assigned) { $manifest.addedGroupLicense = $true; $manifest.licenseSkuId = $answers.skuId }
            Write-ExLicLog "Assigned $($answers.skuPartNumber) to the group." Success
        }
        Save-ExLicManifest -AutomationId $automationId -Manifest $manifest -Folder (Get-Location)

        Write-ExLicLog 'Runbooks, schedules and settings' Step
        Publish-ExLicRunbook -AutomationId $automationId -Name $script:RunbookName
        Invoke-ExLicWithSetupRunbook -AutomationId $automationId -Action {
            $settings = @{
                groupId = $groupId; groupName = $answers.managedGroupName; skuId = $answers.skuId; skuPartNumber = $answers.skuPartNumber
                webServicePrincipalId = $manifest.appServicePrincipalId; monitorIntervalMinutes = $answers.monitorIntervalMinutes
            }
            foreach ($k in $firstSetup.Keys) { $settings[$k] = $firstSetup[$k] }
            $settingsB64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($settings | ConvertTo-Json -Depth 5 -Compress)))
            Invoke-ExLicRetry -What 'storage permissions' -Attempts 5 -Seconds 30 {
                Invoke-ExLicRunbookJob -AutomationId $automationId -Parameters @{ Action = 'Initialize'; SettingsBase64 = $settingsB64; ResetSettings = "$([bool]$Options.ResetSettings)" }
            } | ForEach-Object { Write-ExLicLog $_.Trim() }
            Set-ExLicSchedules -AutomationId $automationId -IntervalMinutes $answers.monitorIntervalMinutes

            Write-ExLicLog 'Web app' Step
            Publish-ExLicWebApp -SiteName $outputs.webAppName
            Save-ExLicManifest -AutomationId $automationId -Manifest $manifest -Folder (Get-Location)

            Write-ExLicLog 'Health check' Step
            Test-ExLicDeploymentHealth -AutomationId $automationId -WebUrl $outputs.webUrl
        }
        Write-ExLicLog "`nDeployment complete. Web app: $($outputs.webUrl)" Success
        Write-ExLicLog 'On a new installation (or after -ResetSettings), an Admin opens the web app and completes First Setup; until then nothing is added or deleted.'
        $script:Run.Outcome = 'done'; $script:Run.WebUrl = $outputs.webUrl
        $configText = ConvertTo-ExLicConfigText (Merge-ExLicSetupAnswers @($answers, $provided))
        $script:Run.ConfigText = $configText; $script:Run.ConfigName = "ExLic.config.$($answers.namePrefix).json"
        if (-not (Test-ExLicUnattended) -and -not (Test-ExLicWindow) -and (Read-Host 'Save these answers to a config file for next time? [y/N]') -match '^(y|yes)$') {
            $path = Join-Path (Get-Location) $script:Run.ConfigName
            $configText | Set-Content -LiteralPath $path
            Write-ExLicLog "Saved $path (approvals are not saved). Use it with -ConfigFile." Success
        }
    } catch {
        Write-ExLicLog $_.Exception.Message Error
        if ($_.Exception.Message -match 'quota') { Write-ExLicLog 'Run the script again and choose another region, or request a quota increase.' Warn }
        Write-ExLicLog "Fix the problem and run the script again; completed steps are reused. Log: $($script:Run.Log)" Warn
        throw
    }
}

function Test-ExLicDeploymentHealth {
    param([string]$AutomationId, [string]$WebUrl)
    $health = Invoke-ExLicRetry -What 'permissions (Exchange can take up to an hour)' -Attempts 12 -Seconds 30 {
        $output = Invoke-ExLicRunbookJob -AutomationId $AutomationId -Parameters @{ Action = 'HealthCheck' }
        $line = @($output -split "`n" | Where-Object { $_ -like 'HEALTH *' }) | Select-Object -Last 1
        if (-not $line) { throw "No health result: $output" }
        $result = $line.Substring(7) | ConvertFrom-Json -AsHashtable
        $bad = @($result.Keys | Where-Object { $result[$_] -ne 'ok' })
        if ($bad.Count) { throw (($bad | ForEach-Object { "$_ $($result[$_])" }) -join '; ') }
        $result
    }
    foreach ($k in $health.Keys) { Write-ExLicLog "  $k`: ok" Success }
    Invoke-ExLicRetry -What 'web app start' -Attempts 10 -Seconds 15 {
        $r = Invoke-RestMethod -Uri "$WebUrl/api/health" -TimeoutSec 60
        if ($r.status -ne 'ok') { throw "Web app health: $($r.status)" }
    } | Out-Null
    Write-ExLicLog '  web app: ok' Success
}

function Invoke-ExLicRemoval {
    param([hashtable]$Options)
    Initialize-ExLicRun -Options $Options -Kind 'remove'
    Install-ExLicModules
    Connect-ExLicCloud
    $signedIn = Get-ExLicSignedIn
    Write-ExLicLog "Tenant $((Get-AzContext).Tenant.Id), account $($signedIn.name)." Success
    Assert-ExLicDirectoryRoles $signedIn

    $manifest = $null
    if ($Options.ManifestFile) { $manifest = Get-Content -LiteralPath $Options.ManifestFile -Raw | ConvertFrom-Json -AsHashtable }
    else {
        $subscriptionId = Read-ExLicValue -Name 'subscriptionId' -Prompt 'Subscription ID' -Default (Get-AzContext).Subscription.Id -Validate { param($v) [guid]::TryParse($v, [ref][guid]::Empty) }
        $rg = Read-ExLicValue -Name 'resourceGroup' -Prompt 'Resource group of the deployment' -Default $Options.ResourceGroup
        $prefix = Read-ExLicValue -Name 'namePrefix' -Prompt 'Name prefix of the deployment' -Default $Options.NamePrefix
        Set-AzContext -SubscriptionId $subscriptionId -WarningAction SilentlyContinue | Out-Null
        $manifest = Get-ExLicExistingManifest $subscriptionId $rg $prefix
        if (-not $manifest) {
            Write-ExLicLog 'No saved manifest; discovering resources by their ownership markers.' Warn
            $manifest = Get-ExLicDiscoveredManifest $subscriptionId $rg $prefix
        }
        if (-not $manifest) { throw 'Nothing from this deployment was found.' }
    }
    Set-AzContext -SubscriptionId $manifest.subscriptionId -WarningAction SilentlyContinue | Out-Null
    $prefix = $manifest.answers.namePrefix
    $rgPath = "/subscriptions/$($manifest.subscriptionId)/resourceGroups/$($manifest.resourceGroup)"

    Write-ExLicLog 'The following will be removed' Step
    Write-ExLicLog "  Azure: $(if ($manifest.createdResourceGroup) { "resource group $($manifest.resourceGroup)" } else { "ExLic resources in $($manifest.resourceGroup) (the group existed before)" })"
    Write-ExLicLog "  Entra: app registration ExLic-$prefix-web, scoped role assignment, administrative unit (if created)"
    Write-ExLicLog "  Exchange: role group, custom role and service principal of the engine"
    if (-not (Test-ExLicWhatIf) -and -not (Confirm-ExLicStep 'Continue?')) { return }

    # License and group removal is asked separately: it removes users' licenses and possibly their mailboxes.
    $removeLicense = [bool]$Options.RemoveGroupLicense
    $removeGroup = [bool]$Options.RemoveGroup
    if ($manifest.addedGroupLicense -or $manifest.createdGroup) {
        $group = Invoke-ExLicGraph -Path "groups/$($manifest.groupId)?`$select=id" -AllowNotFound
        $memberCount = if ($group) { Get-ExLicGroupMemberCount $manifest.groupId } else { 0 }
        Write-ExLicLog "WARNING: the managed group has $memberCount member(s). Removing its license or deleting it removes their Exchange licenses." Warn
        if (-not (Test-ExLicUnattended) -and -not (Test-ExLicWhatIf)) {
            if ($manifest.addedGroupLicense -and -not $removeLicense) { $removeLicense = (Read-Host 'Remove the license assignment from the group? Type REMOVE to confirm') -ceq 'REMOVE' }
            if ($manifest.createdGroup -and -not $removeGroup) { $removeGroup = (Read-Host 'Delete the group created by the deployment? Type DELETE to confirm') -ceq 'DELETE' }
        }
    }

    $step = {
        param([string]$What, [scriptblock]$Action)
        if (Test-ExLicWhatIf) { Write-ExLicLog $What WhatIf; return }
        try { & $Action | Out-Null; Write-ExLicLog "Removed: $What" Success }
        catch { Write-ExLicLog "Could not remove $What`: $($_.Exception.Message)" Error; $script:Run.Failed = $true }
    }
    $script:Run.Failed = $false

    if ($manifest.exchange -and -not $manifest.exchange.fallback) {
        & $step 'Exchange role group, role and service principal' { Invoke-ExLicExchangeSetup -Mode Remove -Prefix $prefix -ObjectId $manifest.engineServicePrincipalId -AppId $manifest.engineAppId }
    }
    foreach ($id in @($manifest.directoryRoleAssignmentIds | Where-Object { $_ })) {
        & $step "directory role assignment $id" { Invoke-ExLicGraph -Method DELETE -Path "roleManagement/directory/roleAssignments/$id" -AllowNotFound }
    }
    foreach ($principal in @($manifest.engineServicePrincipalId, $manifest.webPrincipalId | Where-Object { $_ })) {
        foreach ($assignment in @((Invoke-ExLicGraph -Path "servicePrincipals/$principal/appRoleAssignments" -AllowNotFound).value | Where-Object { $_ })) {
            & $step "app permission $($assignment.appRoleId) of $($assignment.principalDisplayName)" { Invoke-ExLicGraph -Method DELETE -Path "servicePrincipals/$principal/appRoleAssignments/$($assignment.id)" -AllowNotFound }
        }
    }
    if ($manifest.createdAdministrativeUnit -and $manifest.administrativeUnitId) {
        & $step 'administrative unit' { Invoke-ExLicGraph -Method DELETE -Path "directory/administrativeUnits/$($manifest.administrativeUnitId)" -AllowNotFound }
    }
    if ($removeLicense -and $manifest.addedGroupLicense) {
        & $step 'group license assignment' {
            Invoke-ExLicGraph -Method POST -Path "groups/$($manifest.groupId)/assignLicense" -Body @{ addLicenses = @(); removeLicenses = @($manifest.licenseSkuId) }
            Invoke-ExLicRetry -What 'license removal' -Attempts 10 -Seconds 15 {
                $g = Invoke-ExLicGraph -Path "groups/$($manifest.groupId)?`$select=assignedLicenses"
                if (@($g.assignedLicenses).Count) { throw 'still assigned' }
            }
        }
    }
    if ($removeGroup -and $manifest.createdGroup) {
        & $step 'managed group' { Invoke-ExLicRetry -What 'group license removal' -Attempts 10 -Seconds 30 { Invoke-ExLicGraph -Method DELETE -Path "groups/$($manifest.groupId)" -AllowNotFound } }
    }
    if ($manifest.createdApplication -and $manifest.appObjectId) {
        & $step 'web app registration' {
            Invoke-ExLicGraph -Method DELETE -Path "applications/$($manifest.appObjectId)" -AllowNotFound
            # Purge from the recycle bin once the soft-deleted object shows up there.
            Invoke-ExLicRetry -What 'deleted app registration' -Attempts 8 -Seconds 5 {
                Invoke-ExLicGraph -Method DELETE -Path "directory/deletedItems/$($manifest.appObjectId)"
            }
            if ($manifest.appServicePrincipalId) { Invoke-ExLicGraph -Method DELETE -Path "directory/deletedItems/$($manifest.appServicePrincipalId)" -AllowNotFound }
        }
    }

    if ($manifest.createdResourceGroup) {
        & $step "resource group $($manifest.resourceGroup)" {
            Invoke-ExLicArm -Method DELETE -Path "$rgPath`?api-version=2021-04-01" -AllowNotFound
            $deadline = (Get-Date).AddMinutes(20)
            while ((Invoke-ExLicArm -Path "$rgPath`?api-version=2021-04-01" -AllowNotFound) -and (Get-Date) -lt $deadline) { Start-Sleep 15 }
        }
    } else {
        $r = $manifest.resources
        $scopes = @(
            "$rgPath/providers/Microsoft.Storage/storageAccounts/$($r.storageAccountName)"
            "$rgPath/providers/Microsoft.Automation/automationAccounts/$($r.automationAccountName)"
        )
        foreach ($scope in $scopes) {
            foreach ($ra in @((Invoke-ExLicArm -Path "$scope/providers/Microsoft.Authorization/roleAssignments?api-version=2022-04-01&`$filter=atScope()" -AllowNotFound).value | Where-Object { $_.properties.principalId -in $manifest.engineServicePrincipalId, $manifest.webPrincipalId })) {
                & $step "role assignment $($ra.name)" { Invoke-ExLicArm -Method DELETE -Path "$($ra.id)?api-version=2022-04-01" }
            }
        }
        $resources = @(Get-ExLicAlertResources $prefix) + @(
            @("Microsoft.Web/sites/$($r.webAppName)", '2024-04-01'),
            @("Microsoft.Web/serverfarms/$prefix-plan", '2024-04-01'),
            @("Microsoft.Automation/automationAccounts/$($r.automationAccountName)", '2023-11-01'),
            @("Microsoft.Storage/storageAccounts/$($r.storageAccountName)", '2023-05-01'),
            @("Microsoft.Network/networkSecurityPerimeters/$prefix-nsp", '2025-05-01'),
            @("Microsoft.Insights/components/$prefix-ai", '2020-02-02'),
            @("Microsoft.OperationalInsights/workspaces/$prefix-law", '2023-09-01')
        )
        foreach ($item in $resources) {
            & $step $item[0] { Invoke-ExLicArm -Method DELETE -Path "$rgPath/providers/$($item[0])?api-version=$($item[1])$(if ($item[0] -like '*workspaces/*') { '&force=true' })" -AllowNotFound }
        }
    }
    $file = Join-Path (Get-Location) "exlic-manifest-$prefix.json"
    if (-not (Test-ExLicWhatIf) -and -not $script:Run.Failed -and (Test-Path $file)) { Remove-Item $file }
    if ($script:Run.Failed) { throw 'Removal finished with errors; see the log and run again.' }
    Write-ExLicLog 'Removal complete.' Success
}

Export-ModuleMember -Function Invoke-ExLicDeployment, Invoke-ExLicRemoval, Test-ExLicAction, Get-ExLicRunbookContent, Initialize-ExLicRun, Get-ExLicDeploymentSteps, Get-ExLicRunResult
