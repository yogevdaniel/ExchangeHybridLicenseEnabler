#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }

BeforeAll {
    $script:Root = Split-Path $PSScriptRoot -Parent
    Import-Module (Join-Path $script:Root 'scripts\ExLic.Setup.psm1') -Force -DisableNameChecking
    function New-ConfigFile {
        param([string]$Text)
        $path = Join-Path $TestDrive "$([guid]::NewGuid().ToString('N')).json"
        Set-Content -LiteralPath $path -Value $Text
        $path
    }
    function New-TenantContext {
        @{
            subscriptions = @([pscustomobject]@{ subscriptionId = 'sub1'; displayName = 'Lab' })
            locations     = @([pscustomobject]@{ name = 'westeurope'; displayName = 'West Europe' })
            skus          = @([pscustomobject]@{ skuId = 'e5id'; skuPartNumber = 'SPE_E5'; free = 3; userPlans = @('EXCHANGE_S_ENTERPRISE', 'TEAMS1'); mailboxPlans = @('EXCHANGE_S_ENTERPRISE') })
            signedInUpn   = 'admin@contoso.com'
        }
    }
}

Describe 'N1: release package' {
    It 'ships the config template and every script module' {
        $root = Split-Path $PSScriptRoot -Parent
        $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'scripts\New-ExLicRelease.ps1'), [ref]$null, [ref]$null)
        $assignment = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and "$($n.Left)" -eq '$items' }, $true)
        $items = @($assignment.Right.FindAll({ param($n) $n -is [System.Management.Automation.Language.StringConstantExpressionAst] }, $true).Value) -replace '\\', '/'
        $items | Should -Contain 'ExLic.config.json'
        foreach ($script in Get-ChildItem (Join-Path $root 'scripts') -File | Where-Object Name -ne 'New-ExLicRelease.ps1') {
            $items | Should -Contain "scripts/$($script.Name)"
        }
    }
}

Describe 'N1: config file' {
    It 'loads the shipped template without problems or values beyond the safe defaults' {
        $loaded = Read-ExLicConfigFile (Join-Path $script:Root 'ExLic.config.json')
        $loaded.warnings | Should -BeNullOrEmpty
        @($loaded.values.Keys | Where-Object { $loaded.values[$_] -ne $false }) | Should -BeNullOrEmpty
        Test-ExLicSetupAnswers $loaded.values | Should -BeNullOrEmpty
    }

    It 'reads comments and firstSetup, and keeps 0 and false as values' {
        $loaded = Read-ExLicConfigFile (New-ConfigFile @'
{
  // comment
  "location": "westeurope", // trailing comment
  "acceptPermissions": false,
  "servicePlans": [],
  "firstSetup": { "circuitBreakerThreshold": 0, "scheduleEnabled": false, "mode": "" }
}
'@)
        $loaded.values['location'] | Should -Be 'westeurope'
        $loaded.values['firstSetup.circuitBreakerThreshold'] | Should -Be 0
        $loaded.values['firstSetup.scheduleEnabled'] | Should -Be $false
        $loaded.values.Contains('acceptPermissions') | Should -BeTrue
        $loaded.values.Contains('servicePlans') | Should -BeFalse
        $loaded.values.Contains('firstSetup.mode') | Should -BeFalse
    }

    It 'maps the operational keys of the old flat parameter file to firstSetup' {
        $loaded = Read-ExLicConfigFile (New-ConfigFile '{ "mode": "Auto", "batchSize": 5, "timeZone": "Asia/Jerusalem", "skuPartNumber": "SPE_E5" }')
        $loaded.values['firstSetup.mode'] | Should -Be 'Auto'
        $loaded.values['firstSetup.batchSize'] | Should -Be 5
        $loaded.values['skuPartNumber'] | Should -Be 'SPE_E5'
        $loaded.warnings | Should -BeNullOrEmpty
    }

    It 'warns about an unknown key with the closest name' {
        (Read-ExLicConfigFile (New-ConfigFile '{ "locaton": "x" }')).warnings | Should -BeLike "*'locaton'*'location'*"
    }

    It 'reports the line of broken JSON' {
        { Read-ExLicConfigFile (New-ConfigFile "{`n  `"location`": `"a`",`n  `"namePrefix`": oops`n}") } | Should -Throw '*line 3*'
    }

    It 'applies command line, then file, then saved answers' {
        $merged = Merge-ExLicSetupAnswers @(
            @{ location = 'cli' }
            @{ location = 'file'; namePrefix = 'file'; managedGroupName = 'g' }
            @{ location = 'saved'; namePrefix = 'saved'; resourceGroup = 'rg'; managedGroupId = 'saved-id' }
        )
        $merged['location'] | Should -Be 'cli'
        $merged['namePrefix'] | Should -Be 'file'
        $merged['resourceGroup'] | Should -Be 'rg'
        $merged.Contains('managedGroupId') | Should -BeFalse
    }
}

Describe 'N1: validation' {
    It 'reports every problem at once, including wrong types' {
        $problems = Test-ExLicSetupAnswers ([ordered]@{
                namePrefix = 'Bad_Prefix'; monitorIntervalMinutes = 45; acceptPermissions = 'yes'
                managedGroupName = 'g'; managedGroupId = '00000000-0000-0000-0000-000000000001'
                applicationId = '00000000-0000-0000-0000-000000000002'
                'firstSetup.batchSize' = 0; 'firstSetup.timeZone' = 'Nowhere/City'; 'firstSetup.scheduleDays' = @(1, 9)
            })
        $names = $problems.name | Sort-Object -Unique
        foreach ($n in 'namePrefix', 'monitorIntervalMinutes', 'acceptPermissions', 'managedGroupName', 'tenantId', 'certificateThumbprint', 'firstSetup.batchSize', 'firstSetup.timeZone', 'firstSetup.scheduleDays') {
            $names | Should -Contain $n
        }
    }

    It 'checks the values against the tenant' {
        $context = New-TenantContext
        $context.adminFound = $false
        $context.prefixConflict = 'Prefix used.'
        $problems = Test-ExLicSetupAnswers @{ subscriptionId = 'other'; location = 'mars'; skuPartNumber = 'SPE_E5'; servicePlans = 'TEAMS1'; webAdminUpn = 'x@contoso.com'; namePrefix = 'exlic' } -Context $context
        @($problems.name | Sort-Object) | Should -Be 'location', 'namePrefix', 'servicePlans', 'subscriptionId', 'webAdminUpn'
    }

    It 'accepts a full SKU without free seats only when it is already assigned' {
        $context = New-TenantContext
        $context.skus[0].free = 0
        $answers = @{ subscriptionId = 'sub1'; location = 'westeurope'; skuPartNumber = 'SPE_E5'; webAdminUpn = 'a@contoso.com' }
        (Test-ExLicSetupAnswers $answers -Context $context).name | Should -Be 'skuPartNumber'
        $context.assignedSkuId = 'e5id'
        Test-ExLicSetupAnswers $answers -Context $context | Should -BeNullOrEmpty
    }

    It 'requires explicit approvals in unattended runs' {
        $context = New-TenantContext
        $context.unattended = $true
        $context.exposure = 2
        $answers = @{ subscriptionId = 'sub1'; location = 'westeurope'; skuPartNumber = 'SPE_E5'; webAdminUpn = 'a@contoso.com' }
        @((Test-ExLicSetupAnswers $answers -Context $context).name) | Should -Be 'acceptPermissions', 'allowGroupWithMembers'
    }
}

Describe 'N2: defaults' {
    It 'chooses the only subscription and suitable SKU and fills advanced values' {
        $answers = [ordered]@{ location = 'westeurope' }
        $auto = Set-ExLicSetupDefaults -Answers $answers -Context (New-TenantContext)
        $auto | Should -Be 'subscriptionId', 'skuPartNumber'
        $answers.resourceGroup | Should -Be 'rg-exlic'
        $answers.managedGroupName | Should -Be 'ExLic-exlic-Exchange'
        $answers.webAdminUpn | Should -Be 'admin@contoso.com'
        $answers.servicePlans | Should -Be 'EXCHANGE_S_ENTERPRISE'
    }

    It 'sends only filled firstSetup values to the engine' {
        $settings = ConvertTo-ExLicFirstSetupSettings @{ 'firstSetup.batchSize' = '5'; 'firstSetup.scheduleDays' = '1,0'; 'firstSetup.scheduleEnabled' = $false }
        $settings.Keys | Should -Be 'batchSize', 'addSchedule'
        $settings.batchSize | Should -Be 5
        $settings.addSchedule.days | Should -Be 0, 1
        $settings.addSchedule.Keys | Should -Be 'enabled', 'days'
    }

    It 'never saves approvals as given' {
        $saved = ConvertTo-ExLicConfigText @{ location = 'westeurope'; acceptPermissions = $true; allowGroupWithMembers = $true } | ConvertFrom-Json
        $saved.acceptPermissions | Should -BeFalse
        $saved.allowGroupWithMembers | Should -BeFalse
        $saved.location | Should -Be 'westeurope'
    }
}

Describe 'N3: choice of front end' {
    It 'opens the window by default, and the console when asked or when no desktop is available' {
        (Select-ExLicFrontEnd -Desktop $true).window | Should -BeTrue
        (Select-ExLicFrontEnd -Desktop $true -ConfigConsole $false).window | Should -BeTrue
        (Select-ExLicFrontEnd -Desktop $true -Console).window | Should -BeFalse
        (Select-ExLicFrontEnd -Desktop $true -Force).window | Should -BeFalse
        (Select-ExLicFrontEnd -Desktop $true -ConfigConsole $true).window | Should -BeFalse
        $none = Select-ExLicFrontEnd -Desktop $false
        $none.window | Should -BeFalse
        $none.reason | Should -Not -BeNullOrEmpty
    }

    It 'keeps the entry script readable by Windows PowerShell 5.1' {
        $errors = $null
        $null = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $script:Root 'Deploy-ExLicEnabler.ps1'), [ref]$null, [ref]$errors)
        $errors | Should -BeNullOrEmpty
        Get-Content (Join-Path $script:Root 'Deploy-ExLicEnabler.ps1') -Raw | Should -Not -Match '\?\?|\?\.|&&|\|\|'
    }

    It 'stops every question once the window is closing' {
        $bridge = New-ExLicBridge
        $bridge.Replies.Add(@{ stop = $true })
        { Request-ExLicReply $bridge @{ type = 'confirm' } } | Should -Throw 'Cancelled.'
        { Request-ExLicReply $bridge @{ type = 'confirm' } } | Should -Throw 'Cancelled.'
        $bridge.Messages.Count | Should -Be 1
    }
}

Describe 'D6: release script' {
    It 'refuses a version other than the one in package.json' {
        { & (Join-Path $script:Root 'scripts/New-ExLicRelease.ps1') -Version 0.0.1 -SkipChecks } | Should -Throw '*package.json*'
    }
}
