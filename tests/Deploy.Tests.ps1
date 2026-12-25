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
