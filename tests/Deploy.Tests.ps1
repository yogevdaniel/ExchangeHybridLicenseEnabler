#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }

BeforeAll {
    # Pester can only mock commands that exist, so stand in for the Az cmdlets when the modules are not installed.
    $script:Stubs = @{
        'Invoke-AzRestMethod' = { param($Method, $Path, $Uri, $Payload) }
        'Get-AzContext'       = { }
        'Set-AzContext'       = { param($SubscriptionId) }
    }
    $script:Added = foreach ($name in $script:Stubs.Keys) {
        if (-not (Get-Command $name -ErrorAction SilentlyContinue)) {
            Set-Item "function:global:$name" $script:Stubs[$name]
            $name
        }
    }
    Import-Module (Join-Path $PSScriptRoot '..\scripts\ExLic.Deploy.psm1') -Force -DisableNameChecking
}

AfterAll {
    foreach ($name in $script:Added) { Remove-Item "function:global:$name" }
}

Describe 'Deployment quota handling' {
    It 'does not retry a quota error' {
        InModuleScope ExLic.Deploy {
            $script:calls = 0
            { Invoke-ExLicRetry -Attempts 3 -Seconds 0 -Action { $script:calls++; throw 'Operation cannot be completed without additional quota.' } } | Should -Throw
            $script:calls | Should -Be 1
        }
    }

    It 'reports the quota limit of a region from the nested validation error' {
        InModuleScope ExLic.Deploy {
            Mock Get-ExLicTemplate { @{} }
            Mock Invoke-AzRestMethod {
                $inner = @{ message = "Operation cannot be completed without additional quota.`nCurrent Limit (B1 App Service instances): 0" }
                [pscustomobject]@{ StatusCode = 400; Content = (@{ error = @{ message = 'not valid'; details = @(@{ message = 'Validation failed'; details = @($inner) }) } } | ConvertTo-Json -Depth 8) }
            }
            $answers = @{ subscriptionId = 's'; resourceGroup = 'rg'; namePrefix = 'exlic'; location = 'ukwest'; appServiceSku = 'B1' }
            Get-ExLicRegionProblem $answers | Should -Be 'the subscription quota for B1 App Service instances is 0.'
        }
    }
}

Describe 'D1: licensing a group that already has members' {
    BeforeAll {
        InModuleScope ExLic.Deploy {
            $script:e5 = [pscustomobject]@{ skuId = 'e5'; servicePlans = @([pscustomobject]@{ servicePlanName = 'EXCHANGE_S_ENTERPRISE'; servicePlanId = 'p1' }) }
        }
    }

    It 'applies the group type checks to a group adopted by name' {
        InModuleScope ExLic.Deploy {
            Mock Invoke-ExLicGraph { @{ value = @([pscustomobject]@{ id = 'g'; displayName = 'Mail'; securityEnabled = $true; onPremisesSyncEnabled = $true }) } }
            { New-ExLicGroupIfNeeded -Answers @{ managedGroupName = 'Mail'; namePrefix = 'exlic' } -Manifest @{} } | Should -Throw '*cloud-only*'
        }
    }

    It 'counts every member who would get a new mailbox plan' {
        InModuleScope ExLic.Deploy {
            Mock Invoke-ExLicGraph {
                if ($Path -like '*page2*') { return [pscustomobject]@{ value = @(1..30) } }
                [pscustomobject]@{ value = @(1..100); '@odata.nextLink' = 'https://graph.microsoft.com/v1.0/groups/g/members?page2' }
            }
            $group = @{ id = 'g'; assignedLicenses = @() }
            Get-ExLicGroupExposure -Group $group -Sku $script:e5 | Should -Be 130
            $group.assignedLicenses = @(@{ skuId = 'e5'; disabledPlans = @('p1') })
            Get-ExLicGroupExposure -Group $group -Sku $script:e5 | Should -Be 130
            $group.assignedLicenses = @(@{ skuId = 'e5'; disabledPlans = @() })
            Get-ExLicGroupExposure -Group $group -Sku $script:e5 | Should -Be 0
        }
    }

    It 'requires an explicit approval before licensing existing members' {
        InModuleScope ExLic.Deploy {
            Mock Write-ExLicLog {}
            $answers = @{ managedGroupName = 'Mail'; groupMembersToLicense = 3 }
            $script:Run.Options = @{ Force = $true }; $script:Run.Params = @{}
            { Confirm-ExLicGroupMembers $answers } | Should -Throw '*allowGroupWithMembers*'
            $script:Run.Params = @{ allowGroupWithMembers = $true }
            { Confirm-ExLicGroupMembers $answers } | Should -Not -Throw
            $script:Run.Options = @{}; $script:Run.Params = @{}
            Mock Read-Host { 'y' }
            { Confirm-ExLicGroupMembers $answers } | Should -Throw '*Cancelled*'
            Mock Read-Host { '3' }
            { Confirm-ExLicGroupMembers $answers } | Should -Not -Throw
        }
    }
}

Describe 'D2: the custom Exchange role is verified on every run' {
    BeforeAll {
        $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot '..\scripts\Set-ExLicExchange.ps1'), [ref]$null, [ref]$null)
        $function = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Repair-ExLicCleanupRole' }, $true)
        if ($function) { . ([scriptblock]::Create($function.Extent.Text)) }
        # Simple functions accept the -Confirm switches the script passes.
        function Get-ManagementRoleEntry { param($Identity) foreach ($n in $global:ExLicRole.Keys) { [pscustomobject]@{ Name = $n; Parameters = $global:ExLicRole[$n] } } }
        function Set-ManagementRoleEntry { param($Identity, $Parameters) if (-not $global:ExLicRoleFrozen) { $global:ExLicRole[($Identity -split '\\')[1]] = @($Parameters) } }
        function Add-ManagementRoleEntry { param($Identity, $Parameters) $global:ExLicRole[($Identity -split '\\')[1]] = @($Parameters ?? 'Identity') }
        function Remove-ManagementRoleEntry { param($Identity) $global:ExLicRole.Remove(($Identity -split '\\')[1]) }
    }

    BeforeEach { $global:ExLicRoleFrozen = $false }

    AfterAll { Remove-Variable ExLicRole, ExLicRoleFrozen -Scope Global }

    It 'restricts a role left broad by an interrupted run' {
        $global:ExLicRole = @{ 'Set-User' = @('Identity', 'PermanentlyClearPreviousMailboxInfo', 'Confirm', 'Office', 'Verbose'); 'Set-Mailbox' = @('Identity') }
        Repair-ExLicCleanupRole -Role 'r'
        @($global:ExLicRole.Keys | Sort-Object) | Should -Be 'Expedite-Delicensing', 'Set-User'
        @($global:ExLicRole['Set-User'] | Sort-Object) | Should -Be 'Confirm', 'Identity', 'PermanentlyClearPreviousMailboxInfo'
    }

    It 'fails when the role cannot be corrected' {
        $global:ExLicRole = @{ 'Set-User' = @('Identity', 'Office'); 'Expedite-Delicensing' = @('Identity') }
        $global:ExLicRoleFrozen = $true
        { Repair-ExLicCleanupRole -Role 'r' } | Should -Throw '*does not match*'
    }
}

Describe 'D3: broader permissions need consent and are withdrawn' {
    BeforeEach {
        InModuleScope ExLic.Deploy { $script:Run.Options = @{ Force = $true }; $script:Run.Params = @{} }
    }

    It 'does not grant GroupMember.ReadWrite.All without consent' {
        InModuleScope ExLic.Deploy {
            Mock Write-ExLicLog {}
            Mock Invoke-ExLicRetry { & $Action }
            Mock Set-ExLicAppRole {}
            Mock Invoke-ExLicGraph {
                if ($Method -eq 'POST' -and $Path -like 'roleManagement*') { throw 'Insufficient license' }
                if ($Path -like 'directory/administrativeUnits[?]*') { return @{ value = @(@{ id = 'au'; description = $script:AuDescription }) } }
                if ($Path -like '*/members[?]*') { return @{ value = @(@{ id = 'g' }) } }
                @{ value = @() }
            }
            { Set-ExLicGroupPermission -Answers @{ namePrefix = 'exlic' } -Manifest @{} -PrincipalId 'e' -GroupId 'g' } | Should -Throw '*allowBroadGroupPermission*'
            Should -Invoke Set-ExLicAppRole -Times 0
        }
    }

    It 'moves the administrative unit to a new group and withdraws the broad permission' {
        InModuleScope ExLic.Deploy {
            Mock Write-ExLicLog {}
            Mock Invoke-ExLicRetry { & $Action }
            $script:deleted = [System.Collections.Generic.List[string]]::new()
            Mock Invoke-ExLicGraph {
                if ($Method -eq 'DELETE') { $script:deleted.Add($Path); return }
                if ($Path -like 'directory/administrativeUnits[?]*') { return @{ value = @(@{ id = 'au'; description = $script:AuDescription }) } }
                if ($Path -like 'directory/administrativeUnits/au/members[?]*') { return @{ value = @(@{ id = 'old' }) } }
                if ($Path -like 'servicePrincipals(appId=*') { return @{ id = 'graph'; appRoles = @(@{ id = 'r'; value = 'GroupMember.ReadWrite.All' }) } }
                if ($Path -like '*/appRoleAssignments') { return @{ value = @(@{ id = 'a1'; appRoleId = 'r'; resourceId = 'graph' }) } }
                if ($Method -eq 'POST') { return @{ id = 'ra' } }
                @{ value = @() }
            }
            $manifest = @{ groupPermission = 'GraphAppRole'; previousGroupId = 'old' }
            Set-ExLicGroupPermission -Answers @{ namePrefix = 'exlic' } -Manifest $manifest -PrincipalId 'e' -GroupId 'new'
            $manifest.groupPermission | Should -Be 'AdministrativeUnit'
            $script:deleted | Should -Contain 'directory/administrativeUnits/au/members/old/$ref'
            $script:deleted | Should -Contain 'servicePrincipals/e/appRoleAssignments/a1'
        }
    }

    It 'leaves other objects in the administrative unit alone' {
        InModuleScope ExLic.Deploy {
            Mock Write-ExLicLog {}
            Mock Invoke-ExLicRetry { & $Action }
            $script:deleted = [System.Collections.Generic.List[string]]::new()
            Mock Invoke-ExLicGraph {
                if ($Method -eq 'DELETE') { $script:deleted.Add($Path); return }
                if ($Path -like 'directory/administrativeUnits[?]*') { return @{ value = @(@{ id = 'au'; description = $script:AuDescription }) } }
                if ($Path -like 'directory/administrativeUnits/au/members[?]*') { return @{ value = @(@{ id = 'someone-elses-group' }) } }
                @{ value = @() }
            }
            { Set-ExLicGroupPermission -Answers @{ namePrefix = 'exlic' } -Manifest @{ previousGroupId = 'old' } -PrincipalId 'e' -GroupId 'new' } | Should -Throw '*allowBroadGroupPermission*'
            $script:deleted | Should -BeNullOrEmpty
        }
    }

    It 'does not grant Exchange Recipient Administrator without consent' {
        InModuleScope ExLic.Deploy {
            Mock Write-ExLicLog {}
            Mock Invoke-ExLicRetry { & $Action }
            Mock Invoke-ExLicExchangeSetup { throw 'Exchange setup failed (rbac): no access' }
            Mock Invoke-ExLicGraph { throw 'must not be called' }
            { Set-ExLicExchangePermission -Prefix 'exlic' -Manifest @{} -EngineId 'e' -EngineAppId 'a' } | Should -Throw '*allowBroadExchangeRole*'
        }
    }

    It 'does not carry removal bookkeeping over to a new group' {
        InModuleScope ExLic.Deploy {
            Mock Write-ExLicLog {}
            $manifest = @{ groupId = 'old'; createdGroup = $true; addedGroupLicense = $true; licenseSkuId = 'e5' }
            Set-ExLicManagedGroup -Answers @{ managedGroupId = 'new' } -Manifest $manifest | Should -Be 'new'
            $manifest.createdGroup | Should -BeFalse
            $manifest.addedGroupLicense | Should -BeFalse
        }
    }
}

Describe 'S1: the setup runbook exists only while deploying' {
    It 'is removed even when a deployment step fails' {
        InModuleScope ExLic.Deploy {
            Mock Publish-ExLicRunbook {}
            $script:deleted = $null
            Mock Invoke-ExLicArm { if ($Method -eq 'DELETE') { $script:deleted = $Path } }
            { Invoke-ExLicWithSetupRunbook -AutomationId '/aa' -Action { throw 'health check failed' } } | Should -Throw '*health check failed*'
            $script:deleted | Should -BeLike '/aa/runbooks/Initialize-ExLicDeployment*'
        }
    }
}

Describe 'N2: setup questions' {
    BeforeAll {
        $global:N2 = @{}
        Mock -ModuleName ExLic.Deploy Write-ExLicLog {}
        Mock -ModuleName ExLic.Deploy Get-AzContext { @{ Tenant = @{ Id = 't' } } }
        Mock -ModuleName ExLic.Deploy Get-ExLicExistingManifest { $global:N2.manifest }
        Mock -ModuleName ExLic.Deploy Invoke-ExLicArm {
            if ($Path -like '/subscriptions[?]*') { return @{ value = $global:N2.subscriptions } }
            if ($Path -like '*/locations[?]*') { return @{ value = @('westeurope', 'swedencentral' | ForEach-Object { @{ name = $_; displayName = $_; metadata = @{ regionType = 'Physical' } } }) } }
            if ($Path -like '*/resourcegroups/*') { return @{ location = 'westeurope' } }
            @{ value = @() }
        }
        Mock -ModuleName ExLic.Deploy Invoke-ExLicGraph {
            if ($Path -eq 'subscribedSkus') {
                return @{ value = @('SPE_E5', 'SPE_E3' | ForEach-Object { @{ skuId = $_; skuPartNumber = $_; consumedUnits = 0; prepaidUnits = @{ enabled = 3 }; servicePlans = @(@{ servicePlanName = 'EXCHANGE_S_ENTERPRISE'; appliesTo = 'User' }) } }) }
            }
            if ($Path -like 'users/*') { return @{ id = 'u' } }
            @{ value = @() }
        }
        # A question loop that never settles fails instead of hanging.
        Mock -ModuleName ExLic.Deploy Select-ExLicItem { $global:N2.asked += @($Title); if ($global:N2.asked.Count -gt 20) { throw 'asked too often' }; $Items[0] }
        Mock -ModuleName ExLic.Deploy Read-Host { $global:N2.asked += @($Prompt); if ($global:N2.asked.Count -gt 20) { throw 'asked too often' }; '' }
        function Get-Answers {
            param([hashtable]$Provided, $Manifest, [int]$Subscriptions = 2, [switch]$Force)
            $global:N2.asked = @(); $global:N2.manifest = $Manifest
            $global:N2.subscriptions = @(1..$Subscriptions | ForEach-Object { @{ subscriptionId = "s$_"; displayName = "Sub $_"; tenantId = 't'; state = 'Enabled' } })
            InModuleScope ExLic.Deploy -Parameters @{ p = $Provided; f = [bool]$Force } {
                param($p, $f)
                $script:Run.Options = @{ Force = $f }; $script:Run.Params = $p
                (Get-ExLicDeploymentAnswers -SignedIn @{ upn = 'admin@contoso.com' } -Provided $p).answers
            }
        }
    }

    AfterAll { Remove-Variable N2 -Scope Global }

    It 'asks a fresh console install only for subscription, region, license and advanced options' {
        $answers = Get-Answers @{}
        $global:N2.asked | Should -Be 'Azure subscription', 'Azure region', 'License (with a mailbox plan)', 'Change advanced options? [y/N]'
        $answers.resourceGroup | Should -Be 'rg-exlic'
        $answers.webAdminUpn | Should -Be 'admin@contoso.com'
    }

    It 'asks nothing with a complete config' {
        $null = Get-Answers @{ subscriptionId = 's1'; location = 'westeurope'; skuPartNumber = 'SPE_E5'; acceptPermissions = $true }
        $global:N2.asked | Should -BeNullOrEmpty
    }

    It 'asks again only for the failing value' {
        $null = Get-Answers @{ subscriptionId = 's1'; location = 'mars'; skuPartNumber = 'SPE_E5'; acceptPermissions = $true }
        $global:N2.asked | Should -Be 'Azure region'
    }

    It 'reuses the saved answers on upgrade, including the region of the existing resources' {
        $manifest = @{ answers = @{ location = 'swedencentral'; skuPartNumber = 'SPE_E5'; skuId = 'SPE_E5'; webAdminUpn = 'a@contoso.com' } }
        $answers = Get-Answers @{} -Manifest $manifest -Subscriptions 1
        $global:N2.asked | Should -BeNullOrEmpty
        $answers.location | Should -Be 'swedencentral'
    }

    It 'stops an unattended run with every problem listed and asks nothing' {
        { Get-Answers @{ subscriptionId = 's1'; location = 'mars' } -Force } | Should -Throw '*3 problem*'
        $global:N2.asked | Should -BeNullOrEmpty
    }
}

Describe 'N3: questions answered in the setup window' {
    BeforeEach {
        InModuleScope ExLic.Deploy {
            $script:Run.Log = $null
            $script:Run.CleaningUp = $false
            $script:Run.Options = @{ Bridge = New-ExLicBridge }
            $script:bridge = $script:Run.Options.Bridge
            $script:next = { $m = $null; $null = $script:bridge.Messages.TryDequeue([ref]$m); $m }
            Mock Read-Host { throw 'The console must not be used.' }
            Mock Write-Host { throw 'The console must not be used.' }
        }
    }
    AfterEach { InModuleScope ExLic.Deploy { $script:Run.Options = @{} } }

    It 'offers lists for the main values and keeps untouched defaults out of the answers' {
        InModuleScope ExLic.Deploy {
            $context = @{
                subscriptions = @([pscustomobject]@{ subscriptionId = 's1'; displayName = 'Lab' }, [pscustomobject]@{ subscriptionId = 's2'; displayName = 'Prod' })
                locations     = @([pscustomobject]@{ name = 'westeurope'; displayName = 'West Europe' }, [pscustomobject]@{ name = 'swedencentral'; displayName = 'Sweden Central' })
                skus          = @([pscustomobject]@{ skuId = 'e5'; skuPartNumber = 'SPE_E5'; free = 3; total = 9 })
            }
            $provided = [ordered]@{ subscriptionId = 'Lab' }
            $answers = [ordered]@{ subscriptionId = 'Lab'; skuPartNumber = 'SPE_E5'; namePrefix = 'exlic'; managedGroupName = 'ExLic-exlic-Exchange' }
            $script:bridge.Replies.Add(@{ values = @{ subscriptionId = 's1'; location = 'westeurope'; skuPartNumber = 'SPE_E5'; namePrefix = 'exlic'; managedGroupName = 'ExLic-exlic-Exchange'; managedGroupId = '00000000-0000-0000-0000-000000000001' } })
            Read-ExLicSetupValues -Problems @([pscustomobject]@{ name = 'location'; code = 'Required'; message = 'x' }) -Provided $provided -Context $context -Answers $answers
            $message = & $script:next
            $message.type | Should -Be 'values'
            $message.values.subscriptionId | Should -Be 's1'
            $message.values.location | Should -Be 'westeurope'
            $message.options.location.Count | Should -Be 2
            $message.names | Should -Contain 'alertEmail'
            $message.names | Should -Not -Contain 'firstSetup.mode'
            @($provided.Keys | Sort-Object) | Should -Be 'location', 'managedGroupId', 'subscriptionId'
        }
    }

    It 'asks only for the failing values before sign-in' {
        InModuleScope ExLic.Deploy {
            $provided = [ordered]@{ namePrefix = 'BAD'; location = 'westeurope'; 'firstSetup.batchSize' = 0 }
            $script:bridge.Replies.Add(@{ values = @{ namePrefix = 'good'; 'firstSetup.batchSize' = '' } })
            Read-ExLicSetupValues -Problems (Test-ExLicSetupAnswers $provided) -Provided $provided -Context @{}
            (& $script:next).names | Should -Be 'namePrefix', 'firstSetup.batchSize'
            @($provided.Keys) | Should -Be 'namePrefix', 'location'
            $provided.namePrefix | Should -Be 'good'
        }
    }

    It 'needs an approval, shows the members to license, and can preview or go back' {
        InModuleScope ExLic.Deploy {
            $answers = @{ groupMembersToLicense = 4; managedGroupName = 'g' }
            $provided = @{}
            $script:previews = 0
            $script:bridge.Replies.Add(@{ choice = 'preview' })
            $script:bridge.Replies.Add(@{ choice = 'back' })
            Approve-ExLicDeployment $answers $provided { $script:previews++ } | Should -Be 'back'
            $script:previews | Should -Be 1
            (& $script:next).members | Should -Be 4
            $provided.Count | Should -Be 0
            $script:bridge.Replies.Add(@{ choice = 'install' })
            Approve-ExLicDeployment $answers $provided { } | Should -Be 'install'
            $provided.acceptPermissions | Should -BeTrue
            Approve-ExLicDeployment $answers $provided { } | Should -Be 'install' -Because 'a retry does not ask again'
        }
    }

    It 'does not skip the member warning when only the permissions are approved' {
        InModuleScope ExLic.Deploy {
            $script:bridge.Replies.Add(@{ choice = 'cancel' })
            Approve-ExLicDeployment @{ groupMembersToLicense = 4; managedGroupName = 'g' } @{ acceptPermissions = $true } { } | Should -Be 'cancel'
        }
    }

    It 'stops at the next request, is not taken for a failed permission, and still cleans up' {
        InModuleScope ExLic.Deploy {
            Mock Invoke-AzRestMethod { [pscustomobject]@{ StatusCode = 200; Content = '' } }
            Mock Publish-ExLicRunbook { }
            $script:bridge.Stop = $true
            { Invoke-ExLicArm -Path '/x' } | Should -Throw 'Stopped.*'
            { Confirm-ExLicBroadPermission -Name 'allowBroadGroupPermission' -What 'Scoped role failed.' } | Should -Throw 'Cancelled.'
            { Invoke-ExLicWithSetupRunbook -AutomationId '/a' -Action { Invoke-ExLicArm -Path '/x' } } | Should -Throw 'Stopped.*'
            Should -Invoke Invoke-AzRestMethod -Times 1 -Exactly -ParameterFilter { $Method -eq 'DELETE' }
        }
    }

    It 'offers a device code when sign-in fails, and the browser when the Windows window is missing' {
        InModuleScope ExLic.Deploy {
            Mock Disable-ExLicWam { }
            $script:used = @()
            $script:bridge.Replies.Add(@{ choice = 'deviceCode' })
            Invoke-ExLicSignIn 'Azure' {
                param($Device)
                $script:used += $Device
                if ($script:used.Count -eq 1) { throw 'A window handle must be configured.' }
                if ($script:used.Count -eq 2) { throw 'AADSTS50058' }
            }
            $script:used | Should -Be $false, $false, $true
            Should -Invoke Disable-ExLicWam -Times 1 -Exactly
            # The Graph module can ignore the browser setting.
            $script:Run.Options.UseDeviceAuthentication = $false
            $script:used = @()
            Invoke-ExLicSignIn 'Microsoft Graph' { param($Device) $script:used += $Device; if (-not $Device) { throw 'A window handle must be configured.' } }
            $script:used | Should -Be $false, $false, $true
        }
    }

    It 'announces every deployment step that the window lists' {
        $source = Get-Content (Join-Path $PSScriptRoot '../scripts/ExLic.Deploy.psm1') -Raw
        $position = -1
        foreach ($step in Get-ExLicDeploymentSteps) {
            $index = $source.IndexOf("Write-ExLicLog '$step' Step")
            $index | Should -BeGreaterThan $position -Because $step
            $position = $index
        }
    }
}

Describe 'N1-N3: a whole installation against a simulated tenant' {
    BeforeEach {
        InModuleScope ExLic.Deploy -Parameters @{ drive = "$TestDrive"; root = (Split-Path $PSScriptRoot -Parent) } {
            param($drive, $root)
            $script:drive = $drive; $script:root = $root
            $script:calls = [System.Collections.Generic.List[string]]::new()
            $script:Run.Connected = $false; $script:Run.Provided = $null; $script:Run.CleaningUp = $false
            $script:failLicense = $false; $script:badRegions = @()
            function script:Start-TestRun {
                param([hashtable]$Options = @{}, [string]$Config = '{}')
                $file = Join-Path $script:drive "c$([guid]::NewGuid().ToString('N')).json"
                Set-Content -LiteralPath $file -Value $Config
                Invoke-ExLicDeployment -Options (@{ Root = $script:root; ConfigFile = $file; LogPath = (Join-Path $script:drive 'run.log') } + $Options)
            }
            Mock Write-Host { }
            Mock Start-Sleep { }
            Mock Get-Location { $script:drive }
            Mock Install-ExLicModules { }
            Mock Connect-ExLicCloud { $script:calls.Add('connect') }
            Mock Get-AzContext { @{ Tenant = @{ Id = 't' }; Subscription = @{ Id = 's1' } } }
            Mock Set-AzContext { }
            Mock Get-ExLicSignedIn { [pscustomobject]@{ name = 'admin@contoso.com'; id = 'admin'; upn = 'admin@contoso.com'; roles = @([pscustomobject]@{ roleTemplateId = '62e90394-69f5-4237-9190-012177145e10' }) } }
            Mock Get-ExLicRegionProblem { if ($script:badRegions -contains $Answers.location) { 'no quota' } }
            Mock Publish-ExLicRunbook { $script:calls.Add("publish $Name") }
            Mock Publish-ExLicWebApp { $script:calls.Add('webapp') }
            Mock Invoke-ExLicRunbookJob {
                $script:calls.Add("job $($Parameters.Action)")
                if ($Parameters.SettingsBase64) { $script:settings = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Parameters.SettingsBase64)) | ConvertFrom-Json }
                'HEALTH {"storage":"ok","graph":"ok","exchange":"ok"}'
            }
            Mock Invoke-RestMethod { @{ status = 'ok' } }
            Mock Invoke-ExLicExchangeSetup { @{ roleGroup = 'g' } }
            Mock Invoke-ExLicTemplate {
                $script:calls.Add('template')
                @{ automationAccountName = 'exlic-aa'; automationPrincipalId = 'engine-sp'; webPrincipalId = 'web-sp'; webAppName = 'exlic-web'; webUrl = 'https://exlic.example'; storageAccountName = 'st' }
            }
            Mock Invoke-ExLicArm {
                $verb = if ($Method) { $Method } else { 'GET' }
                $script:calls.Add("ARM $verb $($Path.Split('?')[0])")
                switch -Regex ("$verb $Path") {
                    '^GET /subscriptions\?' { return @{ value = @([pscustomobject]@{ subscriptionId = 's1'; displayName = 'Lab'; tenantId = 't'; state = 'Enabled' }) } }
                    '^GET .*/locations' { return @{ value = @('westeurope', 'swedencentral' | ForEach-Object { [pscustomobject]@{ name = $_; displayName = $_; metadata = @{ regionType = 'Physical' } } }) } }
                    '^GET .*/permissions' { return @{ value = @(@{ actions = @('*'); notActions = @() }) } }
                    '^GET .*/providers/Microsoft\.\w+\?' { return @{ registrationState = 'Registered' } }
                    '^GET .*/(resources|jobSchedules|schedules)\?' { return @{ value = @() } }
                }
            }
            Mock Invoke-ExLicGraph {
                $verb = if ($Method) { $Method } else { 'GET' }
                if ($verb -ne 'GET') { $script:calls.Add("Graph $verb $($Path.Split('?')[0])") }
                switch -Regex ("$verb $Path") {
                    '^GET organization' { return @{ value = @(@{ displayName = 'Contoso'; verifiedDomains = @([pscustomobject]@{ name = 'contoso.onmicrosoft.com'; isInitial = $true }) }) } }
                    '^GET subscribedSkus' { return @{ value = @([pscustomobject]@{ skuId = 'e5'; skuPartNumber = 'SPE_E5'; consumedUnits = 1; prepaidUnits = @{ enabled = 9 }; servicePlans = @([pscustomobject]@{ servicePlanName = 'EXCHANGE_S_ENTERPRISE'; servicePlanId = 'p1'; appliesTo = 'User' }, [pscustomobject]@{ servicePlanName = 'TEAMS1'; servicePlanId = 'p2'; appliesTo = 'User' }) }) } }
                    '^GET servicePrincipals\(appId' { return [pscustomobject]@{ id = 'resource'; appRoles = @('User.Read.All', 'GroupMember.Read.All', 'Organization.Read.All', 'Application.Read.All', 'Exchange.ManageAsApp', 'GroupMember.ReadWrite.All' | ForEach-Object { [pscustomobject]@{ id = "role-$_"; value = $_; allowedMemberTypes = @('Application') } }) } }
                    '^GET servicePrincipals/(engine-sp|web-sp)\?' { return [pscustomobject]@{ id = $Matches[1]; appId = "app-$($Matches[1])" } }
                    '^GET users/' { return [pscustomobject]@{ id = 'admin' } }
                    '^GET groups/[^/]+\?.*assignedLicenses' { return [pscustomobject]@{ id = 'new-group'; assignedLicenses = @() } }
                    '^GET ' { return [pscustomobject]@{ value = @() } }
                    '^POST groups/.*assignLicense' { if ($script:failLicense) { $script:failLicense = $false; throw 'quota: license service is busy' }; return }
                    '^POST groups$' { return [pscustomobject]@{ id = 'new-group' } }
                    '^POST ' { return [pscustomobject]@{ id = 'created'; appId = 'web-app' } }
                }
            }
        }
    }
    AfterEach { InModuleScope ExLic.Deploy { $script:Run.Options = @{}; $script:Run.Params = @{} } }

    It 'finishes unattended from a complete config file, without a question' {
        InModuleScope ExLic.Deploy {
            Mock Read-Host { throw 'No question expected.' }
            Start-TestRun -Options @{ Force = $true } -Config '{ "location": "westeurope", "acceptPermissions": true, "firstSetup": { "batchSize": 3 } }'
            (Get-ExLicRunResult).outcome | Should -Be 'done'
            (Get-ExLicRunResult).webUrl | Should -Be 'https://exlic.example'
            $script:settings.groupId | Should -Be 'new-group'
            $script:settings.batchSize | Should -Be 3
            $script:settings.webServicePrincipalId | Should -Not -BeNullOrEmpty
            $order = $script:calls -join "`n"
            $order | Should -Match '(?s)template.*publish Invoke-ExLicEngine.*publish Initialize-ExLicDeployment.*job Initialize.*webapp.*job HealthCheck.*ARM DELETE .*Initialize-ExLicDeployment'
            Get-Content (Join-Path $script:drive 'exlic-manifest-exlic.json') -Raw | Should -Match '"groupId": "new-group"'
        }
    }

    It 'changes nothing unattended when an approval is missing' {
        InModuleScope ExLic.Deploy {
            { Start-TestRun -Options @{ Force = $true } -Config '{ "location": "westeurope" }' } | Should -Throw '*1 problem*'
            @($script:calls | Where-Object { $_ -match '(PUT|POST|PATCH|DELETE) ' -or $_ -eq 'template' }) | Should -BeNullOrEmpty
        }
    }

    It 'installs through the window, asks again for a region without quota, and continues after a failure' {
        InModuleScope ExLic.Deploy {
            Mock Read-Host { throw 'The console must not be used.' }
            $bridge = New-ExLicBridge
            $script:badRegions = @('westeurope')
            $script:failLicense = $true
            $bridge.Replies.Add(@{ values = @{ location = 'westeurope'; alertEmail = 'ops@contoso.com' } })
            $bridge.Replies.Add(@{ choice = 'back' })
            $bridge.Replies.Add(@{ values = @{ location = 'westeurope'; appServiceSku = 'B2' } })
            $bridge.Replies.Add(@{ choice = 'preview' })
            $bridge.Replies.Add(@{ choice = 'install' })
            $bridge.Replies.Add(@{ values = @{ location = 'swedencentral' } })
            { Start-TestRun -Options @{ Bridge = $bridge } } | Should -Throw '*license service is busy*'
            $script:Run.Params['alertEmail'] | Should -Be 'ops@contoso.com'
            $script:Run.Params['appServiceSku'] | Should -Be 'B2'
            $messages = @($bridge.Messages.ToArray())
            @($messages | Where-Object type -eq 'values').Count | Should -Be 3
            @($messages | Where-Object type -eq 'values')[2].names | Should -Be 'location'
            $bridge.Replies.Count | Should -Be 0

            $again = New-ExLicBridge
            Start-TestRun -Options @{ Bridge = $again; Retry = $true }
            (Get-ExLicRunResult).outcome | Should -Be 'done'
            @($again.Messages.ToArray() | Where-Object type -ne 'log') | Should -BeNullOrEmpty -Because 'everything was answered before'
            $steps = @($again.Messages.ToArray() | Where-Object level -eq 'Step' | ForEach-Object message)
            foreach ($step in Get-ExLicDeploymentSteps) { $steps | Should -Contain $step }
            $saved = (Get-ExLicRunResult).config | ConvertFrom-Json
            $saved.location | Should -Be 'swedencentral'
            $saved.acceptPermissions | Should -BeFalse
        }
    }

    It 'reports a cancelled review without changing anything' {
        InModuleScope ExLic.Deploy {
            $bridge = New-ExLicBridge
            $bridge.Replies.Add(@{ values = @{ location = 'westeurope' } })
            $bridge.Replies.Add(@{ stop = $true })
            { Start-TestRun -Options @{ Bridge = $bridge } } | Should -Throw 'Cancelled.'
            @($script:calls | Where-Object { $_ -match '(PUT|POST|PATCH|DELETE) ' }) | Should -BeNullOrEmpty
        }
    }
}
