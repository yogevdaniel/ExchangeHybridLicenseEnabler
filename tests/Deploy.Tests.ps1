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

Describe 'Upgrade defaults' {
    It 'offers the region of the existing resources, not of their resource group' {
        InModuleScope ExLic.Deploy {
            Mock Write-ExLicLog {}
            Mock Set-AzContext {}
            Mock Get-AzContext { @{ Tenant = @{ Id = 't' } } }
            Mock Read-ExLicValue { $Default }
            Mock Get-ExLicExistingManifest { @{ answers = @{ location = 'swedencentral' } } }
            Mock Invoke-ExLicArm {
                if ($Path -like '*/locations?*') { return @{ value = @('swedencentral', 'ukwest' | ForEach-Object { @{ name = $_; displayName = $_; metadata = @{ regionType = 'Physical' } } }) } }
                if ($Path -like '*/resourcegroups/*') { return @{ location = 'ukwest' } }
                @{ value = @(@{ subscriptionId = 's'; displayName = 's'; tenantId = 't'; state = 'Enabled' }) }
            }
            Mock Select-ExLicItem {
                if ($Name -ne 'location') { return $Items[0] }
                $script:offeredRegion = $Default.name
                throw 'stop'
            }
            { Read-ExLicAnswers -SignedIn @{} } | Should -Throw 'stop'
            $script:offeredRegion | Should -Be 'swedencentral'
        }
    }
}
