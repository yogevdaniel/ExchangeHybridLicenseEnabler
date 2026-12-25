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
