#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }

BeforeAll {
    $script:ModulePath = Join-Path $PSScriptRoot '..\runbooks\ExLic.Engine.psm1'
    Import-Module $script:ModulePath -Force -DisableNameChecking
    $script:SkuE5 = '11111111-1111-1111-1111-111111111111'
    $script:SkuK = '22222222-2222-2222-2222-222222222222'
    $script:Group = 'aaaaaaaa-0000-0000-0000-000000000001'

    # Resolves like Exchange does: by object ID or by the user's current UPN.
    function global:Find-FakeUser {
        param([string]$Key)
        $global:F.Users.Values | Where-Object { $_.user.id -eq $Key -or $_.user.userPrincipalName -eq $Key } | Select-Object -First 1
    }

    function New-FakeUser {
        param([string]$Id, [string]$Guid = ([guid]::NewGuid().ToString()), [hashtable]$Mailbox, [object[]]$Licenses = @())
        $global:F.Users[$Id] = @{
            onPremGuid = $Guid
            user     = [pscustomobject]@{ id = $Id; userPrincipalName = "$Id@contoso.test"; displayName = $Id; onPremisesSyncEnabled = $true; usageLocation = 'IL'; licenseAssignmentStates = $Licenses }
            mbx      = @{ recipientType = 'MailUser'; hasMailbox = $false; exchangeGuid = $Guid; previousType = 'None'; softDeleted = $false; softDeletedHolds = @(); softDeletedMailboxes = @(); litigationHold = $false; inPlaceHolds = @(); complianceTagHold = $false; delayHold = $false }
            content  = @{ hasUserContent = $false; userItems = 0; totalItems = 3; totalSize = '10 KB'; folders = @() }
            migration = $null
        }
        if ($Mailbox) { foreach ($k in $Mailbox.Keys) { $global:F.Users[$Id].mbx[$k] = $Mailbox[$k] } }
        $global:F.Users[$Id]
    }

    function Set-FakeDuplicate {
        param([string]$Id)
        $m = $global:F.Users[$Id].mbx
        $m.hasMailbox = $true; $m.recipientType = 'UserMailbox'; $m.exchangeGuid = [guid]::NewGuid().ToString()
    }

    # What Exchange does when the license removal completes: the object is a MailUser with the synced GUID again.
    function global:Disconnect-FakeMailbox {
        param([string]$Id)
        $m = $global:F.Users[$Id].mbx
        if ($m.hasMailbox) { $m.hasMailbox = $false; $m.recipientType = 'MailUser'; $m.previousType = 'UserMailbox'; $m.softDeleted = $true; $m.exchangeGuid = $global:F.Users[$Id].onPremGuid }
    }

    function Add-FakeRequest {
        param([string]$Type, [hashtable]$Payload, [string]$Role = 'Admin', [string]$By = 'admin@contoso.test', [string]$ById = "$($Role.ToLower())-oid")
        $key = '{0:D20}' -f ($global:F.Seq++)
        $request = @{ type = $Type; payload = $Payload; requestedBy = $By; requestedById = $ById; requestedByRole = $Role; status = 'Pending' }
        $row = InModuleScope ExLic.Engine -Parameters @{ k = $key; r = $request } { param($k, $r) ConvertTo-ExLicRow 'req' $k $r @{ status = 'Pending' } }
        $global:F.Tables["requests|req|$key"] = $row
        "requests|req|$key"
    }

    # Approval payload as the web app sends it: the values the Admin saw on the review card.
    function New-Approval {
        param([string]$Id, [string]$Upn = "$Id@contoso.test")
        $e = (Get-FakeState $Id).evidence
        @{ id = $Id; confirmUpn = $Upn; mailboxGuid = $e.currentGuid; userItems = $e.userItems; capturedUtc = $e.capturedUtc }
    }

    function Get-FakeResult { param($Key) InModuleScope ExLic.Engine -Parameters @{ r = $global:F.Tables[$Key] } { param($r) ConvertFrom-ExLicRow $r } }
    function Get-FakeState { param($Id) InModuleScope ExLic.Engine -Parameters @{ i = $Id } { param($i) Get-ExLicUserState $i } }
    function Invoke-Run { param($Action = 'Scheduled') InModuleScope ExLic.Engine -Parameters @{ a = $Action } { param($a) Initialize-ExLicContext -StorageAccount 'fake' -ManagedGroupId $global:F.Group; Invoke-ExLicRun -Action $a } 4>$null | Out-Null }
    function Set-FakeSettings {
        param([hashtable]$Overrides = @{}, [switch]$DefaultMode)
        InModuleScope ExLic.Engine -Parameters @{ o = $Overrides; d = [bool]$DefaultMode } {
            param($o, $d)
            $s = Get-ExLicDefaultSettings
            $s.groupId = $global:F.Group; $s.skuId = $global:F.SkuE5; $s.skuPartNumber = 'E5'; $s.webServicePrincipalId = 'websp'
            $s.setupCompletedUtc = '2026-01-01T00:00:00Z'; $s.addSchedule.timeZone = 'Asia/Jerusalem'
            if (-not $d) { $s.mode = 'Auto' }
            foreach ($k in $o.Keys) { $s[$k] = $o[$k] }
            Save-ExLicSettings $s
        }
    }
}

Describe 'Engine scenarios' {
    BeforeEach {
        $global:F = @{
            Users = @{}; Members = [System.Collections.Generic.HashSet[string]]::new(); Tables = @{}; Seq = 1
            Now = [datetime]::new(2026, 12, 27, 8, 0, 0, [DateTimeKind]::Utc); Cleared = [System.Collections.Generic.List[string]]::new()
            Removed = [System.Collections.Generic.List[string]]::new(); Added = [System.Collections.Generic.List[string]]::new()
            Group = $script:Group; SkuE5 = $script:SkuE5; SkuK = $script:SkuK; OrgHolds = @(); Delayed = $false; FailClear = $false
        }

        Mock -ModuleName ExLic.Engine Get-ExLicNow { $global:F.Now }
        Mock -ModuleName ExLic.Engine Get-ExLicEntity {
            $row = $global:F.Tables["$Table|$PartitionKey|$RowKey"]
            if ($row) { $copy = $row.Clone(); $copy.etag = 'e'; $copy }
        }
        Mock -ModuleName ExLic.Engine Get-ExLicEntities {
            $rows = @($global:F.Tables.GetEnumerator() | Where-Object { $_.Key.StartsWith("$Table|") } | ForEach-Object { $_.Value.Clone() })
            if ($Filter -match "status eq '(\w+)'") { $s = $Matches[1]; $rows = @($rows | Where-Object { $_.status -eq $s }) }
            $rows
        }
        Mock -ModuleName ExLic.Engine Set-ExLicEntity {
            $key = "$Table|$($Entity.PartitionKey)|$($Entity.RowKey)"
            if ($InsertOnly -and $global:F.Tables.ContainsKey($key)) { throw 'exists' }
            $global:F.Tables[$key] = $Entity.Clone(); 'e'
        }
        Mock -ModuleName ExLic.Engine Get-ExLicSkus {
            $plans = { param($name, $id) [pscustomobject]@{ servicePlanName = $name; servicePlanId = $id } }
            @(
                [pscustomobject]@{ skuId = $global:F.SkuE5; skuPartNumber = 'E5'; consumedUnits = [int]$global:F.Consumed; prepaidUnits = @{ enabled = 25; warning = 0 }; servicePlans = @((& $plans 'EXCHANGE_S_ENTERPRISE' 'p1'), (& $plans 'EXCHANGE_ANALYTICS' 'p2')) }
                [pscustomobject]@{ skuId = $global:F.SkuK; skuPartNumber = 'KIOSK'; consumedUnits = 0; prepaidUnits = @{ enabled = 5; warning = 0 }; servicePlans = @(& $plans 'EXCHANGE_S_DESKLESS' 'p3') }
            )
        }
        Mock -ModuleName ExLic.Engine Get-ExLicDirectoryUser {
            $u = $global:F.Users[$Id]; if (-not $u) { return $null }
            $copy = $u.user.PSObject.Copy()
            if ($global:F.Members.Contains($Id)) {
                $copy.licenseAssignmentStates = @($copy.licenseAssignmentStates) + [pscustomobject]@{ skuId = $global:F.SkuE5; assignedByGroup = $global:F.Group; disabledPlans = @(); state = 'Active' }
            }
            $copy
        }
        Mock -ModuleName ExLic.Engine Get-ExLicGroupMembers { foreach ($id in @($global:F.Members)) { $global:F.Users[$id].user } }
        Mock -ModuleName ExLic.Engine Add-ExLicGroupMember { $null = $global:F.Members.Add($UserId); $global:F.Added.Add($UserId) }
        Mock -ModuleName ExLic.Engine Remove-ExLicGroupMember {
            if ($global:F.FailRemove) { throw 'simulated Graph failure' }
            if ($global:F.Members.Remove($UserId)) {
                $global:F.Removed.Add($UserId)
                if (-not $global:F.SlowDelicense) { Disconnect-FakeMailbox $UserId }
            }
        }
        Mock -ModuleName ExLic.Engine Get-ExLicMailboxState {
            $u = Find-FakeUser $(if ($PesterBoundParameters.ContainsKey('Identity')) { $Identity } else { $ObjectId })
            if (-not $u) {
                return [pscustomobject]@{ found = $false; identity = ''; recipientType = ''; hasMailbox = $false; exchangeGuid = ''; previousType = ''; softDeleted = $false; softDeletedHolds = @(); softDeletedMailboxes = @(); litigationHold = $false; inPlaceHolds = @(); complianceTagHold = $false; delayHold = $false }
            }
            $state = $u.mbx.Clone(); $state.found = $true; $state.identity = $u.user.id
            [pscustomobject]$state
        }
        Mock -ModuleName ExLic.Engine Get-ExLicMailboxContent { [pscustomobject](Find-FakeUser $Identity).content }
        Mock -ModuleName ExLic.Engine Get-ExLicMigration { (Find-FakeUser $(if ($PesterBoundParameters.ContainsKey('Upn')) { $Upn } else { $Identity })).migration }
        Mock -ModuleName ExLic.Engine Get-ExLicOrgConfig { [pscustomobject]@{ holds = $global:F.OrgHolds; delayedDelicensing = $global:F.Delayed } }
        Mock -ModuleName ExLic.Engine Clear-ExLicPreviousMailbox {
            if ($global:F.FailClear) { throw 'simulated interruption' }
            $u = Find-FakeUser $(if ($PesterBoundParameters.ContainsKey('Identity')) { $Identity } else { $ObjectId })
            $global:F.Cleared.Add($u.user.userPrincipalName)
            $u.mbx.previousType = 'None'; $u.mbx.softDeleted = $false
        }
        Set-FakeSettings
        Mock -ModuleName ExLic.Engine Get-ExLicAppRoleAssignments {
            [pscustomobject]@{ appRoleId = 'b4a1c2d3-3333-4c6e-9a01-5f2e8d7c6b03'; principalId = 'admin-oid'; principalType = 'User' }
            [pscustomobject]@{ appRoleId = 'b4a1c2d3-3333-4c6e-9a01-5f2e8d7c6b03'; principalId = 'admins-group'; principalType = 'Group' }
        }
        Mock -ModuleName ExLic.Engine Get-ExLicDirectGroups { if ($UserId -eq 'member-oid') { 'admins-group' } }
    }

    It 'O1: a new installation waits for approval, and reports waiting reviews to Azure Monitor' {
        Set-FakeSettings -DefaultMode
        $null = New-FakeUser -Id 'fresh'
        Add-FakeRequest -Type Queue -Payload @{ ids = @('fresh') } | Out-Null
        Invoke-Run AddBatch
        Set-FakeDuplicate 'fresh'
        $global:F.Now = $global:F.Now.AddMinutes(30)
        $records = InModuleScope ExLic.Engine { Initialize-ExLicContext -StorageAccount 'fake' -ManagedGroupId $global:F.Group; Invoke-ExLicRun -Action Scheduled 4>&1 }
        $global:F.Removed | Should -BeNullOrEmpty
        (Get-FakeState 'fresh').state | Should -Be 'NeedsReview'
        @($records | Where-Object { $_ -is [System.Management.Automation.VerboseRecord] -and $_.Message -like 'STATUS *"needsReview":1*' }).Count | Should -Be 1
    }

    It 'N4: a new installation is not completed and remembers prefilled values' {
        $global:F.Tables.Clear()
        InModuleScope ExLic.Engine { Initialize-ExLicSettings -Json '{"groupId":"g","skuId":"s","mode":"Auto","addSchedule":{"days":[1]}}' } | Out-Null
        $s = InModuleScope ExLic.Engine { Get-ExLicSettings }
        $s.setupCompletedUtc | Should -BeExactly ''
        $s.setupPrefilled | Should -Be 'mode', 'addSchedule.days'
        $s.addSchedule.time | Should -Be '09:00'
        $s.addSchedule.timeZone | Should -Be 'UTC'
    }

    It 'N4: an upgrade from before First Setup is completed, and a reset is not' {
        Set-FakeSettings @{ batchSize = 7 }
        InModuleScope ExLic.Engine {
            $s = Get-ExLicSettings; $s.Remove('setupCompletedUtc'); Save-ExLicSettings $s
            Initialize-ExLicSettings -Json '{"groupId":"g"}'
        } | Out-Null
        $s = InModuleScope ExLic.Engine { Get-ExLicSettings }
        $s.setupCompletedUtc | Should -Not -BeNullOrEmpty
        $s.batchSize | Should -Be 7
        InModuleScope ExLic.Engine { Initialize-ExLicSettings -Json '{"groupId":"g"}' -Reset } | Out-Null
        $s = InModuleScope ExLic.Engine { Get-ExLicSettings }
        $s.setupCompletedUtc | Should -BeExactly ''
        $s.batchSize | Should -Be 10
    }

    It 'N4: nothing is added, queued, approved or deleted before First Setup, even if the web app is bypassed' {
        foreach ($id in 'a', 'b') { $null = New-FakeUser -Id $id }
        Add-FakeRequest -Type Queue -Payload @{ ids = @('a') } | Out-Null
        Invoke-Run ProcessRequests
        $null = $global:F.Members.Add('b'); Set-FakeDuplicate 'b'
        Set-FakeSettings @{ setupCompletedUtc = ''; mode = 'Auto' }
        $queue = Add-FakeRequest -Type Queue -Payload @{ ids = @('b') } -Role Operator
        Invoke-Run
        Invoke-Run AddBatch
        $global:F.Added | Should -BeNullOrEmpty
        $global:F.Removed | Should -BeNullOrEmpty
        (Get-FakeResult $queue).status | Should -Be 'Failed'
        (Get-FakeState 'b').classification | Should -Not -BeNullOrEmpty
        (Get-FakeState 'a').state | Should -Be 'Queued'
    }

    It 'N4: an Admin completes First Setup once, saving settings and completion together' {
        Set-FakeSettings @{ setupCompletedUtc = '' }
        $operator = Add-FakeRequest -Type CompleteSetup -Payload @{ mode = 'ReportOnly' } -Role Operator
        $admin = Add-FakeRequest -Type CompleteSetup -Payload @{ mode = 'ReportOnly'; batchSize = 3 }
        $again = Add-FakeRequest -Type CompleteSetup -Payload @{ mode = 'Auto' }
        Invoke-Run ProcessRequests
        (Get-FakeResult $operator).status | Should -Be 'Failed'
        (Get-FakeResult $admin).status | Should -Be 'Done'
        (Get-FakeResult $again).status | Should -Be 'Failed'
        $s = InModuleScope ExLic.Engine { Get-ExLicSettings }
        $s.setupCompletedBy | Should -Be 'admin@contoso.test'
        $s.mode | Should -Be 'ReportOnly'
        $s.batchSize | Should -Be 3
    }

    It 'S3: copies every audit event to the job stream that goes to Log Analytics' {
        $records = InModuleScope ExLic.Engine { Write-ExLicAudit -Action 'Probe' -Target @{ id = '1'; upn = 'a@contoso.test' } 4>&1 }
        @($records | Where-Object { $_ -is [System.Management.Automation.VerboseRecord] -and $_.Message -like 'AUDIT *"action":"Probe"*' }).Count | Should -Be 1
    }

    It 'S2: refuses an Admin action when the requester is not an app Admin' {
        $req = Add-FakeRequest -Type Resume -Payload @{} -Role Admin -ById 'someone-else'
        Invoke-Run ProcessRequests
        (Get-FakeResult $req).status | Should -Be 'Failed'
        (Get-FakeResult $req).result.error | Should -Match 'Admin'
    }

    It 'S2: accepts an Admin assigned through a group' {
        $req = Add-FakeRequest -Type Resume -Payload @{} -Role Admin -ById 'member-oid'
        Invoke-Run ProcessRequests
        (Get-FakeResult $req).status | Should -Be 'Done'
    }

    It '1. adds a healthy hybrid user and marks it Protected after the observation window' {
        $null = New-FakeUser -Id 'healthy'
        Add-FakeRequest -Type Queue -Payload @{ ids = @('healthy') } -Role Operator | Out-Null
        Invoke-Run AddBatch
        $global:F.Added | Should -Contain 'healthy'
        (Get-FakeState 'healthy').baselineExchangeGuid | Should -Be $global:F.Users.healthy.mbx.exchangeGuid
        $global:F.Now = $global:F.Now.AddHours(73)
        Invoke-Run Monitor
        (Get-FakeState 'healthy').state | Should -Be 'Protected'
    }

    It '2. blocks a user with an empty ExchangeGuid and does not add it' {
        $null = New-FakeUser -Id 'nogu' -Guid ([guid]::Empty.ToString())
        Add-FakeRequest -Type Queue -Payload @{ ids = @('nogu') } | Out-Null
        Invoke-Run AddBatch
        $global:F.Added | Should -BeNullOrEmpty
        $s = Get-FakeState 'nogu'
        $s.state | Should -Be 'Blocked'
        $s.reasons.code | Should -Contain 'NoExchangeGuid'
    }

    It 'marks a user that fails a preview preflight as Blocked and counts the prevented duplicate' {
        $null = New-FakeUser -Id 'nogu' -Guid ([guid]::Empty.ToString())
        Add-FakeRequest -Type Preflight -Payload @{ ids = @('nogu') } -Role Operator | Out-Null
        Invoke-Run ProcessRequests
        (Get-FakeState 'nogu').state | Should -Be 'Blocked'
        (InModuleScope ExLic.Engine { Get-ExLicStatus }).counters.prevented | Should -Be 1
    }

    It '3. blocks a user with a previous cloud mailbox' {
        $null = New-FakeUser -Id 'prev' -Mailbox @{ previousType = 'UserMailbox'; softDeleted = $true }
        Add-FakeRequest -Type Queue -Payload @{ ids = @('prev') } | Out-Null
        Invoke-Run AddBatch
        $s = Get-FakeState 'prev'
        $s.state | Should -Be 'Blocked'
        $s.reasons.code | Should -Contain 'PreviousMailbox'
        $s.reasons.code | Should -Contain 'SoftDeletedMailbox'
    }

    Context 'members with a cloud mailbox' {
        BeforeEach {
            foreach ($id in 'dup', 'mail', 'hold', 'mig') { $null = New-FakeUser -Id $id }
            Add-FakeRequest -Type Queue -Payload @{ ids = @('dup', 'mail', 'hold', 'mig') } | Out-Null
            Invoke-Run AddBatch
            $global:F.Now = $global:F.Now.AddMinutes(30)
        }

        It '4. remediates an empty duplicate, clears previous info and blocks re-adding' {
            Set-FakeDuplicate 'dup'
            Invoke-Run
            $s = Get-FakeState 'dup'
            $s.state | Should -Be 'Remediated'
            $s.blockReadd | Should -BeTrue
            $global:F.Removed | Should -Be @('dup')
            $global:F.Cleared | Should -Be @('dup@contoso.test')
            $actions = @($global:F.Tables.Keys | Where-Object { $_ -like 'audit|*' } | ForEach-Object { $global:F.Tables[$_] } | Where-Object { $_.targetUpn -eq 'dup@contoso.test' }).action
            foreach ($a in 'ClassifiedDuplicate', 'EvidenceRecorded', 'RemovedFromGroup', 'ClearedPreviousMailboxInfo', 'Remediated') { $actions | Should -Contain $a }
        }

        It '5. never deletes a duplicate that contains mail' {
            Set-FakeDuplicate 'mail'
            $global:F.Users.mail.content = @{ hasUserContent = $true; userItems = 4; totalItems = 9; totalSize = '1 MB'; folders = @('/Inbox=4') }
            Invoke-Run
            (Get-FakeState 'mail').state | Should -Be 'NeedsReview'
            $global:F.Removed | Should -BeNullOrEmpty
        }

        It '6. sends a mailbox on hold to review and refuses approval' {
            Set-FakeDuplicate 'hold'
            $global:F.Users.hold.mbx.litigationHold = $true
            Invoke-Run
            (Get-FakeState 'hold').state | Should -Be 'NeedsReview'
            $req = Add-FakeRequest -Type Approve -Payload (New-Approval 'hold')
            Invoke-Run
            (Get-FakeResult $req).status | Should -Be 'Failed'
            $global:F.Removed | Should -BeNullOrEmpty
            $global:F.Cleared | Should -BeNullOrEmpty
        }

        It '7. never deletes a migrated mailbox (<case>)' -ForEach @(
            @{ case = 'same GUID'; guidSame = $true; migration = $null }
            @{ case = 'migration user'; guidSame = $false; migration = 'MigrationUser:Synced' }
        ) {
            $baseline = (Get-FakeState 'mig').baselineExchangeGuid
            Set-FakeDuplicate 'mig'
            if ($guidSame) { $global:F.Users.mig.mbx.exchangeGuid = $baseline }
            $global:F.Users.mig.migration = $migration
            $global:F.Users.mig.content = @{ hasUserContent = $true; userItems = 100; totalItems = 120; totalSize = '1 GB'; folders = @() }
            Invoke-Run
            (Get-FakeState 'mig').state | Should -Be 'Migrated'
            $global:F.Removed | Should -Not -Contain 'mig'
        }

        It '8. stops when an Exchange plan also comes from elsewhere and leaves it untouched' {
            $global:F.Users.dup.user.licenseAssignmentStates = @([pscustomobject]@{ skuId = $global:F.SkuK; assignedByGroup = $null; disabledPlans = @(); state = 'Active' })
            Set-FakeDuplicate 'dup'
            Invoke-Run
            $s = Get-FakeState 'dup'
            $s.state | Should -Be 'NeedsReview'
            $s.reasons.code | Should -Contain 'OtherExchangeSource'
            $global:F.Users.dup.user.licenseAssignmentStates.Count | Should -Be 1
            $global:F.Cleared | Should -BeNullOrEmpty
        }

        It '10. resumes an interrupted remediation without repeating completed steps' {
            Set-FakeDuplicate 'dup'
            $global:F.FailClear = $true
            Invoke-Run
            (Get-FakeState 'dup').remediationStep | Should -Be 'ClearPreviousInfo'
            $global:F.FailClear = $false
            $global:F.Now = $global:F.Now.AddMinutes(30)
            Invoke-Run
            (Get-FakeState 'dup').state | Should -Be 'Remediated'
            $global:F.Removed | Should -Be @('dup')
            $global:F.Cleared.Count | Should -Be 1
        }

        It 'approves a reviewed deletion only when the typed UPN matches' {
            Set-FakeDuplicate 'mail'
            $global:F.Users.mail.content.hasUserContent = $true
            Invoke-Run
            $bad = Add-FakeRequest -Type Approve -Payload (New-Approval 'mail' -Upn 'other@contoso.test')
            Invoke-Run
            (Get-FakeResult $bad).status | Should -Be 'Failed'
            $global:F.Removed | Should -BeNullOrEmpty
            Add-FakeRequest -Type Approve -Payload (New-Approval 'mail') | Out-Null
            Invoke-Run
            (Get-FakeState 'mail').state | Should -Be 'Remediated'
        }

        It 'E5: refuses an approval when mail arrived after the Admin reviewed an empty mailbox' {
            Set-FakeSettings @{ mode = 'ApprovalRequired' }
            Set-FakeDuplicate 'dup'
            Invoke-Run
            $approval = New-Approval 'dup'
            $global:F.Users.dup.content = @{ hasUserContent = $true; userItems = 5000; totalItems = 5003; totalSize = '2 GB'; folders = @('/Inbox=5000') }
            $req = Add-FakeRequest -Type Approve -Payload $approval
            Invoke-Run
            (Get-FakeResult $req).status | Should -Be 'Failed'
            (Get-FakeResult $req).result.error | Should -Match 'changed after it was reviewed'
            $global:F.Removed | Should -BeNullOrEmpty
            $s = Get-FakeState 'dup'
            $s.state | Should -Be 'NeedsReview'
            $s.evidence.userItems | Should -Be 5000
        }

        It 'E5: refuses an approval for a different mailbox than the one reviewed' {
            Set-FakeSettings @{ mode = 'ApprovalRequired' }
            Set-FakeDuplicate 'dup'
            Invoke-Run
            $approval = New-Approval 'dup'
            Set-FakeDuplicate 'dup'
            $req = Add-FakeRequest -Type Approve -Payload $approval
            Invoke-Run
            (Get-FakeResult $req).status | Should -Be 'Failed'
            $global:F.Removed | Should -BeNullOrEmpty
        }

        It 'E5: re-checks the reviewed values before removing from the group' {
            Set-FakeSettings @{ mode = 'ApprovalRequired' }
            Set-FakeDuplicate 'dup'
            Invoke-Run
            $approval = New-Approval 'dup'
            $global:F.ContentCalls = 0
            Mock -ModuleName ExLic.Engine Get-ExLicMailboxContent {
                $global:F.ContentCalls++
                if ($global:F.ContentCalls -gt 1) { [pscustomobject]@{ hasUserContent = $true; userItems = 12; totalItems = 15; totalSize = '1 MB'; folders = @() } }
                else { [pscustomobject](Find-FakeUser $Identity).content }
            }
            Add-FakeRequest -Type Approve -Payload $approval | Out-Null
            Invoke-Run
            $global:F.Removed | Should -BeNullOrEmpty
            (Get-FakeState 'dup').state | Should -Be 'NeedsReview'
        }

        It 'E5: an approval that could not start within 24 hours expires' {
            Set-FakeSettings @{ mode = 'ApprovalRequired' }
            Set-FakeDuplicate 'dup'
            Invoke-Run
            $global:F.FailRemove = $true
            Add-FakeRequest -Type Approve -Payload (New-Approval 'dup') | Out-Null
            Invoke-Run
            $global:F.FailRemove = $false
            $global:F.Now = $global:F.Now.AddHours(25)
            Invoke-Run
            $global:F.Removed | Should -BeNullOrEmpty
            $s = Get-FakeState 'dup'
            $s.state | Should -Be 'NeedsReview'
            $s.reasons.code | Should -Contain 'ApprovalExpired'
        }

        It 'E1: a renamed user whose old address was reused never affects the other person' {
            Set-FakeDuplicate 'dup'
            $global:F.FailClear = $true
            Invoke-Run
            $global:F.FailClear = $false
            $global:F.Users.dup.user.userPrincipalName = 'renamed@contoso.test'
            (New-FakeUser -Id 'other' -Mailbox @{ previousType = 'UserMailbox' }).user.userPrincipalName = 'dup@contoso.test'
            $global:F.Now = $global:F.Now.AddMinutes(30)
            Invoke-Run
            $global:F.Users.other.mbx.previousType | Should -Be 'UserMailbox'
            $global:F.Users.dup.mbx.previousType | Should -Be 'None'
            (Get-FakeState 'dup').upn | Should -Be 'renamed@contoso.test'
        }

        It 'E1: a renamed user is cleaned up, not reported as done while the mailbox remains' {
            Set-FakeDuplicate 'dup'
            $global:F.FailClear = $true
            Invoke-Run
            $global:F.FailClear = $false
            $global:F.Users.dup.user.userPrincipalName = 'renamed@contoso.test'
            $global:F.Now = $global:F.Now.AddMinutes(30)
            Invoke-Run
            $global:F.Users.dup.mbx.previousType | Should -Be 'None'
            (Get-FakeState 'dup').state | Should -Be 'Remediated'
        }

        It 'E2: a migrated mailbox stays protected after it leaves the group and is re-added outside the app' {
            $baseline = (Get-FakeState 'mig').baselineExchangeGuid
            Set-FakeDuplicate 'mig'; $global:F.Users.mig.mbx.exchangeGuid = $baseline
            Invoke-Run
            $null = $global:F.Members.Remove('mig')
            Invoke-Run; Invoke-Run
            (Get-FakeState 'mig').state | Should -Be 'Removed'
            $null = $global:F.Members.Add('mig')
            Invoke-Run
            (Get-FakeState 'mig').state | Should -Be 'Migrated'
            $req = Add-FakeRequest -Type Approve -Payload @{ id = 'mig'; confirmUpn = 'mig@contoso.test' }
            Invoke-Run
            (Get-FakeResult $req).status | Should -Be 'Failed'
            $global:F.Removed | Should -BeNullOrEmpty
        }

        It 'E2: an earlier baseline still identifies a migrated mailbox after the user is queued again' {
            $first = (Get-FakeState 'mig').baselineExchangeGuid
            $null = $global:F.Members.Remove('mig')
            Invoke-Run; Invoke-Run
            $global:F.Users.mig.mbx.exchangeGuid = [guid]::NewGuid().ToString()
            Add-FakeRequest -Type Queue -Payload @{ ids = @('mig') } | Out-Null
            Invoke-Run AddBatch
            Set-FakeDuplicate 'mig'; $global:F.Users.mig.mbx.exchangeGuid = $first
            Invoke-Run
            (Get-FakeState 'mig').state | Should -Be 'Migrated'
        }

        It 'E2: one missing membership read does not remove the user or drop the baseline' {
            $baseline = (Get-FakeState 'dup').baselineExchangeGuid
            $null = $global:F.Members.Remove('dup')
            Invoke-Run
            $null = $global:F.Members.Add('dup')
            Invoke-Run
            $s = Get-FakeState 'dup'
            $s.state | Should -Be 'Added'
            $s.source | Should -Be 'App'
            $s.baselineExchangeGuid | Should -Be $baseline
        }

        It 'E6: does not purge mail that arrives while the license is being removed' {
            $global:F.SlowDelicense = $true
            Set-FakeDuplicate 'dup'
            Invoke-Run
            $global:F.Users.dup.content = @{ hasUserContent = $true; userItems = 7; totalItems = 9; totalSize = '1 MB'; folders = @('/Inbox=7') }
            Invoke-Run
            (Get-FakeState 'dup').state | Should -Be 'NeedsReview'
            Disconnect-FakeMailbox 'dup'
            Invoke-Run
            $global:F.Cleared | Should -BeNullOrEmpty
        }

        It 'E6: stops when a hold is placed while the license is being removed' {
            $global:F.SlowDelicense = $true
            Set-FakeDuplicate 'dup'
            Invoke-Run
            $global:F.Users.dup.mbx.litigationHold = $true
            Invoke-Run
            (Get-FakeState 'dup').state | Should -Be 'NeedsReview'
            (Get-FakeState 'dup').reasons.code | Should -Contain 'Hold'
        }

        It 'E6: never removes a user who has another soft-deleted mailbox, and records it' {
            Set-FakeDuplicate 'dup'
            $old = [guid]::NewGuid().ToString()
            $global:F.Users.dup.mbx.softDeleted = $true
            $global:F.Users.dup.mbx.softDeletedMailboxes = @(@{ exchangeGuid = $old; holds = @() })
            Invoke-Run
            $global:F.Removed | Should -BeNullOrEmpty
            $s = Get-FakeState 'dup'
            $s.reasons.code | Should -Contain 'OtherPreviousMailbox'
            $s.evidence.softDeleted.exchangeGuid | Should -Contain $old
        }

        It 'E6: clears only the reviewed mailbox when another one shows up after removal' {
            $global:F.SlowDelicense = $true
            Set-FakeDuplicate 'dup'
            Invoke-Run
            Disconnect-FakeMailbox 'dup'
            $global:F.Users.dup.mbx.softDeletedMailboxes = @(@{ exchangeGuid = [guid]::NewGuid().ToString(); holds = @() })
            Invoke-Run
            $global:F.Cleared | Should -BeNullOrEmpty
            (Get-FakeState 'dup').state | Should -Be 'NeedsReview'
        }

        It 'E7: a failed mailbox read never changes the state of a user in review' {
            Set-FakeDuplicate 'mail'
            $global:F.Users.mail.content.hasUserContent = $true
            Invoke-Run
            Mock -ModuleName ExLic.Engine Get-ExLicMailboxState { throw 'throttled' }
            Invoke-Run
            (Get-FakeState 'mail').state | Should -Be 'NeedsReview'
            @($global:F.Tables.Values).action | Should -Not -Contain 'MailboxNoLongerPresent'
        }

        It 'E7: a user that Exchange cannot find is never marked Protected' {
            $global:F.Users.dup.user.userPrincipalName = 'gone@contoso.test'
            Mock -ModuleName ExLic.Engine Get-ExLicMailboxState { [pscustomobject]@{ found = $false; hasMailbox = $false; recipientType = ''; exchangeGuid = ''; softDeletedMailboxes = @() } }
            $global:F.Now = $global:F.Now.AddHours(73)
            Invoke-Run
            (Get-FakeState 'dup').state | Should -Be 'Added'
        }

        It 'E7: a MailUser with another GUID than the baseline is not Protected' {
            $global:F.Users.dup.mbx.exchangeGuid = [guid]::NewGuid().ToString()
            $global:F.Now = $global:F.Now.AddHours(73)
            Invoke-Run
            (Get-FakeState 'dup').state | Should -Be 'Added'
        }

        It 'E7: cleanup is not reported done until Exchange shows the MailUser again' {
            Set-FakeDuplicate 'dup'
            $global:F.FailClear = $true
            Invoke-Run
            $global:F.FailClear = $false
            Mock -ModuleName ExLic.Engine Get-ExLicMailboxState { [pscustomobject]@{ found = $false; hasMailbox = $false; recipientType = ''; exchangeGuid = ''; previousType = ''; softDeletedMailboxes = @() } }
            Invoke-Run
            (Get-FakeState 'dup').state | Should -Be 'Remediating'
        }

        It 'E12: reads migration and organization hold data fresh before a deletion' {
            Set-FakeDuplicate 'dup'
            Invoke-Run
            Should -Invoke -ModuleName ExLic.Engine Get-ExLicMigration -ParameterFilter { $Fresh }
            Should -Invoke -ModuleName ExLic.Engine Get-ExLicOrgConfig -ParameterFilter { $Fresh }
        }

        It 'takes no action in <mode> mode' -ForEach @(@{ mode = 'ReportOnly'; state = 'Duplicate' }, @{ mode = 'ApprovalRequired'; state = 'NeedsReview' }) {
            Set-FakeSettings @{ mode = $mode }
            Set-FakeDuplicate 'dup'
            Invoke-Run
            (Get-FakeState 'dup').state | Should -Be $state
            $global:F.Removed | Should -BeNullOrEmpty
        }

        It 'treats a failed safety check as uncertain' {
            Set-FakeDuplicate 'dup'
            Mock -ModuleName ExLic.Engine Get-ExLicMigration { throw 'throttled' }
            Invoke-Run
            (Get-FakeState 'dup').state | Should -Be 'NeedsReview'
            $global:F.Removed | Should -BeNullOrEmpty
        }
    }

    It '9. detects a user added outside the app and never deletes automatically' {
        $null = New-FakeUser -Id 'outside'
        $null = $global:F.Members.Add('outside')
        Invoke-Run
        (Get-FakeState 'outside').source | Should -Be 'Outside'
        Set-FakeDuplicate 'outside'
        $global:F.Now = $global:F.Now.AddMinutes(30)
        Invoke-Run
        (Get-FakeState 'outside').state | Should -Be 'NeedsReview'
        $global:F.Removed | Should -BeNullOrEmpty
    }

    It '11. trips the circuit breaker and pauses additions and deletions' {
        $ids = 'a', 'b', 'c', 'd', 'e'
        foreach ($id in $ids) { $null = New-FakeUser -Id $id }
        Add-FakeRequest -Type Queue -Payload @{ ids = $ids } | Out-Null
        Invoke-Run AddBatch
        foreach ($id in $ids) { Set-FakeDuplicate $id }
        $null = New-FakeUser -Id 'late'
        Add-FakeRequest -Type Queue -Payload @{ ids = @('late') } | Out-Null
        $global:F.Now = $global:F.Now.AddMinutes(30)
        Invoke-Run
        Invoke-Run AddBatch
        $global:F.Removed | Should -BeNullOrEmpty
        $global:F.Added | Should -Not -Contain 'late'
        (InModuleScope ExLic.Engine { Get-ExLicStatus }).paused | Should -BeTrue
        Add-FakeRequest -Type Resume -Payload @{} | Out-Null
        Invoke-Run
        $global:F.Removed.Count | Should -Be 5
    }

    It 'E3: a tripped breaker survives a job that dies before saving the run status' {
        $ids = 'a', 'b', 'c', 'd', 'e'
        foreach ($id in $ids) { $null = New-FakeUser -Id $id }
        Add-FakeRequest -Type Queue -Payload @{ ids = $ids } | Out-Null
        Invoke-Run AddBatch
        foreach ($id in $ids) { Set-FakeDuplicate $id }
        $global:F.Killed = $true
        Mock -ModuleName ExLic.Engine Invoke-ExLicRemediation { } -ParameterFilter { $global:F.Killed }
        Mock -ModuleName ExLic.Engine Update-ExLicStatus { } -ParameterFilter { $global:F.Killed }
        Invoke-Run Monitor
        $global:F.Killed = $false
        Invoke-Run
        $global:F.Removed | Should -BeNullOrEmpty
        (InModuleScope ExLic.Engine { Get-ExLicStatus }).paused | Should -BeTrue
    }

    It 'E3: counts additions of a killed job toward the daily maximum' {
        Set-FakeSettings @{ batchSize = 2; maxPerDay = 2 }
        $ids = 'a', 'b', 'c', 'd'
        foreach ($id in $ids) { $null = New-FakeUser -Id $id }
        Add-FakeRequest -Type Queue -Payload @{ ids = $ids } | Out-Null
        $global:F.Killed = $true
        Mock -ModuleName ExLic.Engine Update-ExLicStatus { } -ParameterFilter { $global:F.Killed }
        Invoke-Run AddBatch
        $global:F.Killed = $false
        Invoke-Run AddBatch
        $global:F.Added.Count | Should -Be 2
    }

    Context 'circuit breaker and deletion caps' {
        BeforeEach {
            $script:ids = 'a', 'b', 'c', 'd', 'e', 'f', 'g'
            foreach ($id in $script:ids) { $null = New-FakeUser -Id $id }
            Add-FakeRequest -Type Queue -Payload @{ ids = $script:ids } | Out-Null
            Invoke-Run AddBatch
            $global:F.Now = $global:F.Now.AddMinutes(30)
        }

        It 'E4: counts new mailboxes that already hold mail' {
            foreach ($id in 'a', 'b', 'c', 'd') { Set-FakeDuplicate $id; $global:F.Users[$id].content.hasUserContent = $true }
            Invoke-Run
            (InModuleScope ExLic.Engine { Get-ExLicStatus }).paused | Should -BeTrue
        }

        It 'E4: counts duplicates across runs within 24 hours' {
            foreach ($id in 'a', 'b', 'c') { Set-FakeDuplicate $id }
            Invoke-Run
            $global:F.Removed.Count | Should -Be 3
            $global:F.Now = $global:F.Now.AddMinutes(30)
            foreach ($id in 'd', 'e', 'f') { Set-FakeDuplicate $id }
            Invoke-Run
            $global:F.Removed.Count | Should -Be 3
            (InModuleScope ExLic.Engine { Get-ExLicStatus }).paused | Should -BeTrue
        }

        It 'E4: forgets detections older than 24 hours' {
            foreach ($id in 'a', 'b', 'c') { Set-FakeDuplicate $id }
            Invoke-Run
            $global:F.Now = $global:F.Now.AddHours(25)
            Set-FakeDuplicate 'd'
            Invoke-Run
            (InModuleScope ExLic.Engine { Get-ExLicStatus }).paused | Should -BeFalse
            $global:F.Removed.Count | Should -Be 4
        }

        It 'E4: pauses instead of deleting a backlog when the mode changes to Auto' {
            Set-FakeSettings @{ mode = 'ReportOnly' }
            foreach ($id in 'a', 'b', 'c', 'd', 'e') { Set-FakeDuplicate $id }
            Invoke-Run
            Add-FakeRequest -Type Resume -Payload @{} | Out-Null
            Invoke-Run
            $global:F.Now = $global:F.Now.AddHours(25)
            Add-FakeRequest -Type Settings -Payload @{ mode = 'Auto' } | Out-Null
            Invoke-Run
            $global:F.Removed | Should -BeNullOrEmpty
            (InModuleScope ExLic.Engine { Get-ExLicStatus }).paused | Should -BeTrue
        }

        It 'E4: deletes at most 5 per run' {
            Set-FakeSettings @{ circuitBreakerThreshold = 100 }
            foreach ($id in $script:ids) { Set-FakeDuplicate $id }
            Invoke-Run
            $global:F.Removed.Count | Should -Be 5
            $global:F.Now = $global:F.Now.AddMinutes(30)
            Invoke-Run
            $global:F.Removed.Count | Should -Be 7
        }

        It 'E4: stops after 20 automatic deletions in 24 hours' {
            InModuleScope ExLic.Engine {
                $status = Get-ExLicStatus
                $status.deletions = @(1..20 | ForEach-Object { $global:F.Now.AddHours(-1).ToString('o') })
                Save-ExLicStatus $status
            }
            Set-FakeDuplicate 'a'
            Invoke-Run
            $global:F.Removed | Should -BeNullOrEmpty
            $global:F.Now = $global:F.Now.AddHours(24)
            Invoke-Run
            $global:F.Removed | Should -Be @('a')
        }
    }

    It '12. rejects Admin requests from non-Admins inside the engine as well' {
        $null = New-FakeUser -Id 'x'
        $req = Add-FakeRequest -Type Settings -Payload @{ mode = 'ReportOnly' } -Role Operator
        Invoke-Run
        (Get-FakeResult $req).status | Should -Be 'Failed'
        (InModuleScope ExLic.Engine { Get-ExLicSettings }).mode | Should -Be 'Auto'
    }

    It 'replaces a stored Windows time zone ID on upgrade and keeps other settings' {
        Set-FakeSettings @{ batchSize = 7; addSchedule = @{ enabled = $true; days = @(0); time = '09:00'; timeZone = 'Israel Standard Time' } }
        InModuleScope ExLic.Engine { Initialize-ExLicSettings -Json '{"batchSize":10,"addSchedule":{"enabled":true,"days":[0],"time":"09:00","timeZone":"Asia/Jerusalem"}}' } | Out-Null
        $s = InModuleScope ExLic.Engine { Get-ExLicSettings }
        $s.addSchedule.timeZone | Should -Be 'Asia/Jerusalem'
        $s.batchSize | Should -Be 7
    }

    It 'E8: an Exchange outage keeps users queued instead of blocking them' {
        $ids = 'a', 'b', 'c', 'd', 'e'
        foreach ($id in $ids) { $null = New-FakeUser -Id $id }
        Add-FakeRequest -Type Queue -Payload @{ ids = $ids } | Out-Null
        Mock -ModuleName ExLic.Engine Get-ExLicMailboxState { throw 'throttled' }
        Invoke-Run AddBatch
        foreach ($id in $ids) { (Get-FakeState $id).state | Should -Be 'Queued' }
        Should -Invoke -ModuleName ExLic.Engine Get-ExLicMailboxState -Times 3 -Exactly
    }

    It 'E8: running out of seats stops the batch and keeps the others queued' {
        $ids = 'a', 'b', 'c', 'd', 'e'
        foreach ($id in $ids) { $null = New-FakeUser -Id $id }
        Add-FakeRequest -Type Queue -Payload @{ ids = $ids } | Out-Null
        $global:F.Consumed = 23
        Invoke-Run AddBatch
        $global:F.Added.Count | Should -Be 2
        @($ids | Where-Object { (Get-FakeState $_).state -eq 'Queued' }).Count | Should -Be 3
    }

    It 'E9: one failing user does not stop the others, and the run reports partial success' {
        foreach ($id in 'a', 'b') { $null = New-FakeUser -Id $id }
        Add-FakeRequest -Type Queue -Payload @{ ids = 'a', 'b' } | Out-Null
        Invoke-Run AddBatch
        Set-FakeDuplicate 'b'
        $global:F.Now = $global:F.Now.AddMinutes(30)
        Mock -ModuleName ExLic.Engine Get-ExLicDirectoryUser { throw 'Graph failure for a' } -ParameterFilter { $Id -eq 'a' }
        Invoke-Run
        (Get-FakeState 'b').state | Should -Be 'Remediated'
        (Get-FakeState 'a').lastError | Should -Match 'Graph failure'
        (InModuleScope ExLic.Engine { Get-ExLicStatus }).lastRunResult | Should -Be 'PartialSuccess'
    }

    It 'E9: a failing add does not lose the rest of the day''s batch' {
        foreach ($id in 'a', 'b') { $null = New-FakeUser -Id $id }
        Add-FakeRequest -Type Queue -Payload @{ ids = 'a', 'b' } | Out-Null
        Mock -ModuleName ExLic.Engine Add-ExLicGroupMember { throw 'boom' } -ParameterFilter { $UserId -eq 'a' }
        Invoke-Run
        $global:F.Added | Should -Contain 'b'
        $status = InModuleScope ExLic.Engine { Get-ExLicStatus }
        $status.lastBatchDate | Should -Be '2026-12-27'
        $status.addedToday | Should -Be 1
    }

    It 'E10: a user re-added after an approved cleanup is monitored again' {
        $null = New-FakeUser -Id 'back'
        Add-FakeRequest -Type Queue -Payload @{ ids = @('back') } | Out-Null
        Invoke-Run AddBatch
        Set-FakeDuplicate 'back'
        $global:F.Users.back.content = @{ hasUserContent = $true; userItems = 2; totalItems = 5; totalSize = '1 MB'; folders = @() }
        $global:F.Now = $global:F.Now.AddMinutes(30)
        Invoke-Run
        Add-FakeRequest -Type Approve -Payload (New-Approval 'back') | Out-Null
        Invoke-Run
        (Get-FakeState 'back').state | Should -Be 'Remediated'
        (Get-FakeState 'back').approvedBy | Should -BeNullOrEmpty

        Add-FakeRequest -Type ClearBlock -Payload @{ ids = @('back') } | Out-Null
        Add-FakeRequest -Type Queue -Payload @{ ids = @('back') } | Out-Null
        Invoke-Run AddBatch
        Set-FakeDuplicate 'back'
        $global:F.Now = $global:F.Now.AddHours(25)
        Invoke-Run Monitor
        (Get-FakeState 'back').state | Should -Be 'NeedsReview'
    }

    It 'E10: repairs rows that kept a stale approval' {
        $null = New-FakeUser -Id 'old'
        $null = $global:F.Members.Add('old')
        InModuleScope ExLic.Engine {
            Save-ExLicUserState @{ id = 'old'; upn = 'old@contoso.test'; state = 'Added'; source = 'App'; approvedBy = 'admin@contoso.test'; remediationStep = ''; classification = ''; reasons = @() }
        }
        Set-FakeDuplicate 'old'
        Invoke-Run Monitor
        $s = Get-FakeState 'old'
        $s.state | Should -Be 'NeedsReview'
        $s.classification | Should -Be 'Uncertain'
        $s.approvedBy | Should -BeNullOrEmpty
    }

    It 'E14: a run that spends its time stops, and the next one starts with the users it did not reach' {
        foreach ($id in 'a', 'b', 'c') { $null = New-FakeUser -Id $id }
        Add-FakeRequest -Type Queue -Payload @{ ids = @('a', 'b', 'c') } | Out-Null
        Invoke-Run AddBatch
        Mock -ModuleName ExLic.Engine Update-ExLicLock { $global:F.Now = $global:F.Now.AddMinutes(35) }
        Invoke-Run Monitor
        $status = InModuleScope ExLic.Engine { Get-ExLicStatus }
        $status.unchecked | Should -Be 1
        $status.alerts.code | Should -Contain 'Unchecked'
        $left = 'a', 'b', 'c' | Where-Object { -not (Get-FakeState $_).lastCheckedUtc }
        @($left).Count | Should -Be 1
        Invoke-Run Monitor
        (Get-FakeState $left).lastCheckedUtc | Should -Not -BeNullOrEmpty
    }

    It 'E15: a kept mailbox can return to review, and leaves the list when the user leaves the group' {
        $null = New-FakeUser -Id 'keep'
        Add-FakeRequest -Type Queue -Payload @{ ids = @('keep') } | Out-Null
        Invoke-Run AddBatch
        Set-FakeDuplicate 'keep'
        $global:F.Users.keep.content = @{ hasUserContent = $true; userItems = 2; totalItems = 5; totalSize = '1 MB'; folders = @() }
        Invoke-Run
        Add-FakeRequest -Type Reject -Payload @{ id = 'keep'; note = '' } | Out-Null
        Invoke-Run
        (Get-FakeState 'keep').state | Should -Be 'Kept'
        $operator = Add-FakeRequest -Type Reopen -Payload @{ id = 'keep' } -Role Operator
        Invoke-Run ProcessRequests
        (Get-FakeResult $operator).status | Should -Be 'Failed'
        Add-FakeRequest -Type Reopen -Payload @{ id = 'keep' } | Out-Null
        Invoke-Run
        (Get-FakeState 'keep').state | Should -Be 'NeedsReview'
        Add-FakeRequest -Type Reject -Payload @{ id = 'keep'; note = '' } | Out-Null
        Invoke-Run
        $null = $global:F.Members.Remove('keep')
        Invoke-Run
        (Get-FakeState 'keep').state | Should -Be 'Kept' -Because 'one missing read is not enough'
        Invoke-Run
        (Get-FakeState 'keep').state | Should -Be 'Removed'
    }

    It 'E16: in ReportOnly a duplicate raises an alert, stays in place and can be approved' {
        Set-FakeSettings @{ mode = 'ReportOnly' }
        $null = New-FakeUser -Id 'rep'
        Add-FakeRequest -Type Queue -Payload @{ ids = @('rep') } | Out-Null
        Invoke-Run AddBatch
        Set-FakeDuplicate 'rep'
        Invoke-Run
        Invoke-Run
        (Get-FakeState 'rep').state | Should -Be 'Duplicate'
        $global:F.Removed | Should -BeNullOrEmpty
        (InModuleScope ExLic.Engine { Get-ExLicStatus }).alerts.code | Should -Contain 'DuplicatesFound'
        $req = Add-FakeRequest -Type Approve -Payload (New-Approval 'rep')
        Invoke-Run
        (Get-FakeResult $req).status | Should -Be 'Done'
        (Get-FakeState 'rep').state | Should -Be 'Remediated'
    }

    It 'E17: setup waits for the engine lock and never rewrites an existing status' {
        InModuleScope ExLic.Engine {
            Save-ExLicStatus @{ paused = $true; pauseReason = 'x'; counters = @{ prevented = 0; remediated = 0 } }
            Mock Enter-ExLicLock { $false }
            { Initialize-ExLicSettings -Json '{"groupId":"g"}' } | Should -Throw '*still active*'
            Mock Enter-ExLicLock { $true }
            Mock Save-ExLicStatus { }
            Initialize-ExLicSettings -Json '{"groupId":"g"}' | Out-Null
            Mock Invoke-ExLicGraph { throw 'x' }
            (Test-ExLicHealth).storage | Should -Be 'ok'
            Should -Invoke Save-ExLicStatus -Times 0
        }
    }

    It 'finishes the cleanup of a user without on-premises Exchange attributes, who returns to the type User' {
        $null = New-FakeUser -Id 'plain' -Guid ''
        $null = $global:F.Members.Add('plain')
        Set-FakeDuplicate 'plain'
        Invoke-Run
        $global:F.SlowDelicense = $true
        Add-FakeRequest -Type Approve -Payload (New-Approval 'plain') | Out-Null
        Invoke-Run
        Disconnect-FakeMailbox 'plain'
        $global:F.Users.plain.mbx.recipientType = 'User'
        $global:F.Now = $global:F.Now.AddMinutes(30)
        Invoke-Run
        $global:F.Cleared | Should -Be 'plain@contoso.test'
        (Get-FakeState 'plain').state | Should -Be 'Remediated'
    }

    It 'E13: another license source is found before the user is removed from the group' {
        $null = New-FakeUser -Id 'two'
        Add-FakeRequest -Type Queue -Payload @{ ids = @('two') } | Out-Null
        Invoke-Run AddBatch
        $global:F.Users.two.user.licenseAssignmentStates = @([pscustomobject]@{ skuId = $global:F.SkuK; assignedByGroup = $null; disabledPlans = @(); state = 'Active' })
        Set-FakeDuplicate 'two'
        $global:F.Now = $global:F.Now.AddMinutes(30)
        Invoke-Run
        $s = Get-FakeState 'two'
        $s.state | Should -Be 'NeedsReview'
        $s.reasons.code | Should -Contain 'OtherExchangeSource'
        $global:F.Removed | Should -BeNullOrEmpty
        (InModuleScope ExLic.Engine { Get-ExLicStatus }).deletions | Should -BeNullOrEmpty
    }

    It 'E13: an approval is refused while another license source remains' {
        $null = New-FakeUser -Id 'two'
        Add-FakeRequest -Type Queue -Payload @{ ids = @('two') } | Out-Null
        Invoke-Run AddBatch
        Set-FakeDuplicate 'two'
        $global:F.Users.two.content = @{ hasUserContent = $true; userItems = 2; totalItems = 5; totalSize = '1 MB'; folders = @() }
        $global:F.Now = $global:F.Now.AddMinutes(30)
        Invoke-Run
        $global:F.Users.two.user.licenseAssignmentStates = @([pscustomobject]@{ skuId = $global:F.SkuK; assignedByGroup = $null; disabledPlans = @(); state = 'Active' })
        $req = Add-FakeRequest -Type Approve -Payload (New-Approval 'two')
        Invoke-Run
        (Get-FakeResult $req).status | Should -Be 'Failed'
        (Get-FakeResult $req).result.error | Should -Match 'KIOSK'
        $global:F.Removed | Should -BeNullOrEmpty
    }

    It 'E11: a large preflight result is stored in separate rows' {
        $ids = 1..60 | ForEach-Object { "u$_" }
        foreach ($id in $ids) { $null = New-FakeUser -Id $id }
        $req = Add-FakeRequest -Type Preflight -Payload @{ ids = $ids } -Role Operator
        Invoke-Run ProcessRequests
        $r = Get-FakeResult $req
        $r.status | Should -Be 'Done'
        $r.result.itemChunks | Should -Be 2
        $key = ($req -split '\|')[2]
        @(0..1 | ForEach-Object { (Get-FakeResult "requests|res|$key-$_").items }).Count | Should -Be 60
    }

    It 'E11: a result that cannot be saved does not fail the run' {
        $null = New-FakeUser -Id 'a'
        $req = Add-FakeRequest -Type Preflight -Payload @{ ids = @('a') } -Role Operator
        Mock -ModuleName ExLic.Engine Set-ExLicEntity { throw 'EntityTooLarge' } -ParameterFilter { $Table -eq 'requests' -and $Entity.status -eq 'Done' }
        Invoke-Run ProcessRequests
        $r = Get-FakeResult $req
        $r.status | Should -Be 'Failed'
        $r.result.error | Should -Match 'EntityTooLarge'
    }

    It 'E11: a request that never completes is marked Failed after 3 attempts' {
        $null = New-FakeUser -Id 'a'
        $req = Add-FakeRequest -Type Queue -Payload @{ ids = @('a') } -Role Operator
        $global:F.FailResultSave = $true
        Mock -ModuleName ExLic.Engine Set-ExLicEntity { throw 'storage down' } -ParameterFilter { $global:F.FailResultSave -and $Table -eq 'requests' -and $Entity.status -ne 'Pending' }
        1..3 | ForEach-Object { Invoke-Run ProcessRequests }
        (Get-FakeResult $req).attempts | Should -Be 3
        $global:F.FailResultSave = $false
        Invoke-Run ProcessRequests
        $r = Get-FakeResult $req
        $r.status | Should -Be 'Failed'
        $r.result.error | Should -Match '3 attempts'
    }

    It 'respects batch size and the daily maximum' {
        Set-FakeSettings @{ batchSize = 2; maxPerDay = 3 }
        $ids = 'a', 'b', 'c', 'd', 'e'
        foreach ($id in $ids) { $null = New-FakeUser -Id $id }
        Add-FakeRequest -Type Queue -Payload @{ ids = $ids } | Out-Null
        Invoke-Run AddBatch
        $global:F.Added.Count | Should -Be 2
        Invoke-Run AddBatch
        $global:F.Added.Count | Should -Be 3
        Invoke-Run AddBatch
        $global:F.Added.Count | Should -Be 3
    }
}

Describe 'Exchange adapters' {
    BeforeAll {
        function global:Get-User { param($Identity, $Filter) }
        function global:Get-Recipient { param($Identity) }
        function global:Get-Mailbox { param($Identity, $Filter, [switch]$SoftDeletedMailbox) }
        function global:Get-MailUser { param($Identity) }
        # -Confirm lands in $args; declaring it crashes PSScriptAnalyzer 1.25.
        function global:Set-User { param($Identity, [switch]$PermanentlyClearPreviousMailboxInfo) }
        function global:Get-MigrationUser { param($ResultSize) }
        function global:Get-MoveRequest { param($Identity) }
    }
    AfterAll {
        foreach ($name in 'Get-User', 'Get-Recipient', 'Get-Mailbox', 'Get-MailUser', 'Set-User', 'Get-MigrationUser', 'Get-MoveRequest') { Remove-Item "function:global:$name" }
    }

    It 'E12: finds a migration by any proxy address or by mailbox GUID, not only the UPN' {
        InModuleScope ExLic.Engine {
            Initialize-ExLicContext
            Mock Get-MigrationUser {
                [pscustomobject]@{ Identity = 'old.name@contoso.com'; Status = 'Synced' }
                [pscustomobject]@{ Identity = 'x@contoso.com'; MailboxGuid = '0f000000-0000-0000-0000-000000000001'; Status = 'Syncing' }
            }
            Mock Get-MoveRequest {}
            Get-ExLicMigration -Identity 'g' -Addresses 'new@contoso.com', 'old.name@contoso.com' | Should -Be 'MigrationUser:Synced'
            Get-ExLicMigration -Identity 'g' -Addresses 'other@contoso.com' -Guids '0f000000-0000-0000-0000-000000000001' | Should -Be 'MigrationUser:Syncing'
            Get-ExLicMigration -Identity 'g' -Addresses 'other@contoso.com' | Should -BeNullOrEmpty
            Should -Invoke Get-MigrationUser -Times 1 -Exactly
            $null = Get-ExLicMigration -Identity 'g' -Addresses 'other@contoso.com' -Fresh
            Should -Invoke Get-MigrationUser -Times 2 -Exactly
        }
    }

    It 'E12: collects every proxy address of the user' {
        InModuleScope ExLic.Engine {
            Mock Get-User { [pscustomobject]@{ Guid = 'g'; ExternalDirectoryObjectId = 'obj-1'; UserPrincipalName = 'upn@contoso.com' } }
            Mock Get-Recipient { [pscustomobject]@{ RecipientTypeDetails = 'MailUser'; ExchangeGuid = [guid]::NewGuid(); PrimarySmtpAddress = 'primary@contoso.com'; EmailAddresses = @('SMTP:primary@contoso.com', 'smtp:alias@contoso.com', 'X500:/o=org') } }
            Mock Get-Mailbox {}
            (Get-ExLicMailboxState -ObjectId 'obj-1').addresses | Sort-Object | Should -Be @('alias@contoso.com', 'primary@contoso.com', 'upn@contoso.com')
        }
    }

    It 'E1: clears the previous mailbox only on the object with this Entra ID' {
        InModuleScope ExLic.Engine {
            Mock Get-User { [pscustomobject]@{ Guid = 'exo-guid'; ExternalDirectoryObjectId = 'obj-1' } }
            Mock Set-User {}
            Clear-ExLicPreviousMailbox -ObjectId 'obj-1'
            Should -Invoke Get-User -ParameterFilter { $Filter -eq "ExternalDirectoryObjectId -eq 'obj-1'" }
            Should -Invoke Set-User -ParameterFilter { $Identity -eq 'exo-guid' } -Times 1 -Exactly
        }
    }

    It 'E1: refuses to clear when Exchange returns another object' {
        InModuleScope ExLic.Engine {
            Mock Get-User { [pscustomobject]@{ Guid = 'g'; ExternalDirectoryObjectId = 'someone-else' } }
            Mock Set-User {}
            { Clear-ExLicPreviousMailbox -ObjectId 'obj-1' } | Should -Throw '*different ExternalDirectoryObjectId*'
            Should -Invoke Set-User -Times 0 -Exactly
        }
    }
}

Describe 'Decision functions' {
    It 'E18: honours Retry-After and the lifetime of the token' {
        InModuleScope ExLic.Engine {
            $response = [System.Net.Http.HttpResponseMessage]::new(429)
            Get-ExLicRetryDelay $response 2 | Should -Be 4
            $response.Headers.RetryAfter = [System.Net.Http.Headers.RetryConditionHeaderValue]::new([timespan]::FromSeconds(17))
            Get-ExLicRetryDelay $response 2 | Should -Be 17
            $response.Headers.RetryAfter = [System.Net.Http.Headers.RetryConditionHeaderValue]::new([timespan]::FromHours(1))
            Get-ExLicRetryDelay $response 2 | Should -Be 120
            Get-ExLicRetryDelay $null 9 | Should -Be 60
            Get-ExLicTokenExpiry @{ expires_on = '1798200000' } | Should -Be ([DateTimeOffset]::FromUnixTimeSeconds(1798200000).UtcDateTime)
            (Get-ExLicTokenExpiry @{ }) | Should -BeGreaterThan ([datetime]::UtcNow.AddMinutes(40))
        }
    }

    It 'E18: an audit row stored by a retried request is not an error' {
        InModuleScope ExLic.Engine {
            Mock Set-ExLicEntity { throw [Microsoft.PowerShell.Commands.HttpResponseException]::new('conflict', [System.Net.Http.HttpResponseMessage]::new(409)) }
            { Write-ExLicAudit -Action 'Probe' 4>$null } | Should -Not -Throw
            Mock Set-ExLicEntity { throw [Microsoft.PowerShell.Commands.HttpResponseException]::new('forbidden', [System.Net.Http.HttpResponseMessage]::new(403)) }
            { Write-ExLicAudit -Action 'Probe' 4>$null } | Should -Throw
        }
    }

    It 'D5: a license the tenant list does not contain is a failed check, not a missing one' {
        InModuleScope ExLic.Engine {
            Mock Get-ExLicSkus { [pscustomobject]@{ skuId = 'known'; servicePlans = @() } }
            Mock Get-ExLicMailboxState { @{ hasMailbox = $false } }
            Mock Get-ExLicDirectoryUser { [pscustomobject]@{ id = 'u'; userPrincipalName = 'u'; licenseAssignmentStates = @(@{ skuId = 'known'; state = 'Active' }, @{ skuId = 'gone'; state = 'Active' }, @{ skuId = 'old'; state = 'Disabled' }) } }
            (Get-ExLicUserFacts -Id 'u').errors | Should -Be 'license: the tenant has no details for SKU gone'
        }
    }

    It 'D5: setup and engine use the same list of mailbox plans' {
        Import-Module (Join-Path $PSScriptRoot '..\scripts\ExLic.Deploy.psm1') -DisableNameChecking
        $engine = InModuleScope ExLic.Engine { $script:MailboxPlanNames }
        $deploy = InModuleScope ExLic.Deploy { $script:MailboxPlanNames }
        $deploy | Should -Be $engine
    }

    It 'treats Exchange "<message>" as not found, but propagates other failures' -ForEach @(
        @{ message = "The operation couldn't be performed because object 'x' couldn't be found on 'y'." }
        @{ message = '||No such request exists in the specified index.' }
    ) {
        InModuleScope ExLic.Engine -Parameters @{ m = $message } {
            param($m)
            Invoke-ExLicExo { throw $m } | Should -BeNullOrEmpty
            { Invoke-ExLicExo { throw 'The request was throttled.' } } | Should -Throw
        }
    }

    It 'E7: a transport error is not treated as a missing object' {
        InModuleScope ExLic.Engine {
            { Invoke-ExLicExo { throw 'The remote server returned an error: (404) Not Found.' } } | Should -Throw
            { Invoke-ExLicExo { throw 'The term was not found.' } } | Should -Throw
            Invoke-ExLicExo { throw '|Microsoft.Exchange.Configuration.Tasks.ManagementObjectNotFoundException|x' } | Should -BeNullOrEmpty
        }
    }

    It 'ignores disabled and non-mailbox service plans' {
        InModuleScope ExLic.Engine {
            $skus = @([pscustomobject]@{ skuId = 's'; skuPartNumber = 'S'; servicePlans = @(
                        [pscustomobject]@{ servicePlanName = 'EXCHANGE_S_ENTERPRISE'; servicePlanId = 'e' },
                        [pscustomobject]@{ servicePlanName = 'EXCHANGE_S_FOUNDATION'; servicePlanId = 'f' }) })
            $user = [pscustomobject]@{ licenseAssignmentStates = @([pscustomobject]@{ skuId = 's'; assignedByGroup = $null; disabledPlans = @('e'); state = 'Active' }) }
            @(Get-ExLicExchangeSources -User $user -Skus $skus).Count | Should -Be 0
        }
    }

    It 'treats only default system folders as empty' {
        InModuleScope ExLic.Engine {
            $folder = { param($p, $t, $n) [pscustomobject]@{ FolderPath = $p; FolderType = $t; ItemsInFolder = $n; FolderSize = '1 KB (1,024 bytes)' } }
            (Get-ExLicContentSummary @((& $folder '/Audits' 'Audits' 3), (& $folder '/Inbox' 'Inbox' 0))).hasUserContent | Should -BeFalse
            (Get-ExLicContentSummary @(& $folder '/Calendar' 'Calendar' 1)).hasUserContent | Should -BeTrue
            (Get-ExLicContentSummary @(& $folder '/Recoverable Items/Deletions' 'RecoverableItemsDeletions' 1)).hasUserContent | Should -BeTrue
            (Get-ExLicContentSummary @(& $folder '/Projects' 'User Created' 2)).userItems | Should -Be 2
        }
    }

    It 'treats org-wide retention as a hold unless the mailbox is excluded' {
        InModuleScope ExLic.Engine {
            $m = [pscustomobject]@{ inPlaceHolds = @() }
            @(Get-ExLicHolds -Mailbox $m -OrgHolds @('mbxabc:1')) | Should -Be @('OrgRetention:mbxabc')
            $excluded = [pscustomobject]@{ inPlaceHolds = @('-mbxabc') }
            @(Get-ExLicHolds -Mailbox $excluded -OrgHolds @('mbxabc:1')).Count | Should -Be 0
        }
    }

    It 'is due once per scheduled day after the start time' {
        InModuleScope ExLic.Engine {
            $s = Get-ExLicDefaultSettings
            $s.addSchedule.timeZone = 'Asia/Jerusalem'
            $sunday = [datetime]::new(2026, 12, 27, 7, 30, 0, [DateTimeKind]::Utc)
            Test-ExLicBatchDue -Settings $s -NowUtc $sunday | Should -BeTrue
            Test-ExLicBatchDue -Settings $s -NowUtc $sunday -LastBatchDate '2026-12-27' | Should -BeFalse
            Test-ExLicBatchDue -Settings $s -NowUtc $sunday.AddHours(-1) | Should -BeFalse
            Test-ExLicBatchDue -Settings $s -NowUtc ([datetime]::new(2026, 12, 25, 12, 0, 0, [DateTimeKind]::Utc)) | Should -BeFalse
        }
    }
}
