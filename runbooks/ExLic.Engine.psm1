#Requires -Version 7.4
# ExchangeHybridLicenseEnabler engine. Decision logic is kept separate from the I/O adapters so tests can fake them.
$ErrorActionPreference = 'Stop'

$script:Ctx = @{
    StorageAccount     = $null
    Organization       = $null
    ManagedGroupId     = $null
    RunId              = [guid]::NewGuid().ToString()
    Tokens             = @{}
    Skus               = $null
    OrgConfig          = $null
    MigrationUsers     = $null
    LockETag           = $null
    RunDeletions       = 0
    UserErrors         = 0
    SeenRequests       = @{}
}

# Service plans that provision a mailbox. Foundation, Analytics and Archive plans do not.
$script:MailboxPlanNames = @(
    'EXCHANGE_S_STANDARD', 'EXCHANGE_S_ENTERPRISE', 'EXCHANGE_S_DESKLESS', 'EXCHANGE_S_ESSENTIALS',
    'EXCHANGE_B_STANDARD', 'EXCHANGE_L_STANDARD', 'EXCHANGE_STANDARD_ALUMNI',
    'EXCHANGE_S_STANDARD_GOV', 'EXCHANGE_S_ENTERPRISE_GOV', 'EXCHANGE_S_DESKLESS_GOV'
)

# Folder types that exist or get system items in a mailbox nobody has used.
$script:SystemFolderTypes = @(
    'Root', 'Audits', 'CalendarLogging', 'RecoverableItemsRoot', 'RecoverableItemsVersions',
    'RecoverableItemsPurges', 'RecoverableItemsDiscoveryHolds', 'RecoverableItemsSubstrateHolds',
    'SyncIssues', 'Conflicts', 'LocalFailures', 'ServerFailures', 'Calendaring', 'RecipientCache',
    'QuickContacts', 'ImContactList', 'GalContacts', 'MyContacts', 'Companies', 'OrganizationalContacts',
    'PeopleCentricConversationBuddies', 'YammerRoot', 'YammerFeeds', 'YammerInbound', 'YammerOutbound'
)
$script:SystemFolderPaths = @(
    '/Top of Information Store', '/Audits', '/Versions', '/Purges',
    '/Calendar Logging', '/DiscoveryHolds', '/SubstrateHolds', '/Conversation Action Settings',
    '/Quick Step Settings', '/Suggested Contacts', '/Files', '/Yammer Root', '/Working Set',
    '/ExternalContacts', '/PersonMetadata', '/Social Activity Notifications'
)

#region Defaults and text

function Get-ExLicDefaultSettings {
    [ordered]@{
        mode                    = 'ApprovalRequired'
        groupId                 = $script:Ctx.ManagedGroupId
        groupName               = ''
        skuId                   = ''
        skuPartNumber           = ''
        webServicePrincipalId   = ''
        batchSize               = 10
        maxPerDay               = 50
        addSchedule             = [ordered]@{ enabled = $true; days = @(0, 1, 2, 3, 4); time = '09:00'; timeZone = 'UTC' }
        monitorIntervalMinutes  = 30
        protectedIntervalHours  = 6
        observationHours        = 72
        circuitBreakerThreshold = 3
        treatOrgRetentionAsHold = $true
        remediationTimeoutHours = 48
        theme                   = 'system'
        language                = 'en'
    }
}

$script:ReasonText = @{
    NotFound                = @('The user was not found in Entra ID.', 'Check the user principal name.')
    NotSynced               = @('The user is not synced from on-premises.', 'Only synced hybrid users can be added. Check Entra Connect scoping.')
    NoUsageLocation         = @('UsageLocation is not set.', 'Set the usage location on the user.')
    NotMailUser             = @('The user is not a MailUser in Exchange Online (current type: {0}).', 'Verify the on-premises mailbox is synced with Exchange hybrid attributes (Enable-RemoteMailbox or hybrid sync).')
    NoExchangeGuid          = @('ExchangeGuid is empty, so licensing would create a duplicate cloud mailbox.', 'Sync msExchMailboxGuid from on-premises (Exchange hybrid in Entra Connect), or set it with Set-RemoteMailbox -ExchangeGuid on-premises.')
    CloudMailboxExists      = @('An active cloud mailbox already exists.', 'Investigate the existing mailbox before licensing.')
    SoftDeletedMailbox      = @('A soft-deleted cloud mailbox exists for this user.', 'Restore or permanently remove it, then clear previous mailbox info.')
    PreviousMailbox         = @('The user has a previous cloud mailbox marker ({0}).', 'After confirming no data is needed, run Set-User -PermanentlyClearPreviousMailboxInfo (irreversible).')
    OtherExchangeSource     = @('An Exchange plan is already assigned from another source: {0}.', 'Remove the other Exchange plan assignment before adding the user.')
    NoSeat                  = @('No license seat is available for {0}.', 'Free or buy a license seat.')
    BlockedAfterRemediation = @('A duplicate mailbox was remediated for this user.', 'An Operator must clear the block after fixing the root cause.')
    CheckFailed             = @('A safety check could not be completed: {0}', 'Retry. If it persists, check engine permissions and Exchange health.')
    GuidMatchesBaseline     = @('The mailbox GUID equals the baseline GUID: the mailbox was migrated.', '')
    MigrationExists         = @('A migration or move request exists for the user.', '')
    NoBaseline              = @('There is no baseline ExchangeGuid for this user.', 'Review the mailbox before deciding.')
    AddedOutside            = @('The user was added to the group outside this application.', 'Review the mailbox before deciding.')
    Hold                    = @('A hold applies to the mailbox: {0}.', 'Never delete a mailbox on hold. Review with compliance.')
    UserContent             = @('The mailbox contains user content ({0} items).', 'Export or move the content before approving deletion.')
    Duplicate               = @('A new cloud mailbox with a different GUID and no user content was created.', '')
    RemediationTimeout      = @('Remediation did not finish in time (step {0}).', 'Check the user in Exchange Online, then approve again.')
    ApprovalRequired        = @('Remediation mode requires approval.', 'An Admin can approve the deletion in the review queue.')
    EvidenceChanged         = @('The mailbox changed after it was reviewed ({0}).', 'Review the new evidence before approving again.')
    ApprovalExpired         = @('The approval expired before the deletion could start.', 'Review the mailbox and approve again.')
    OtherPreviousMailbox    = @('Another previous cloud mailbox exists ({0}); clearing would purge it too.', 'Restore or permanently remove the other mailbox, then recheck.')
}

# A deletion must start within this time after an Admin approves it.
$script:ApprovalLifetimeHours = 24

# Circuit breaker window and caps on automatic deletions.
$script:BreakerWindowHours = 24
$script:MaxDeletionsPerRun = 5
$script:MaxDeletionsPerDay = 20

# Azure Automation stops a cloud job after three hours, so no phase may use all of it.
$script:PhaseBudgetMinutes = @{ Monitor = 60; Remediate = 45; Add = 45 }

# Failures that clear up on their own: the user stays queued and is checked again later.
$script:TemporaryReasons = @('CheckFailed', 'NoSeat')
$script:RetryAfterMinutes = 60
$script:MaxConsecutiveCheckFailures = 3

# Web requests: give up after this many attempts, and store preflight results this many per row.
$script:MaxRequestAttempts = 3
$script:ResultRowSize = 50

# The web app's Admin app role; the same ID as in scripts\ExLic.Deploy.psm1.
$script:AdminAppRoleId = 'b4a1c2d3-3333-4c6e-9a01-5f2e8d7c6b03'

function New-ExLicReason {
    param([Parameter(Mandatory)][string]$Code, [object[]]$Arguments = @())
    $text = $script:ReasonText[$Code]
    if (-not $text) { $text = @($Code, '') }
    [ordered]@{
        code      = $Code
        args      = @($Arguments | ForEach-Object { [string]$_ })
        message   = if ($Arguments.Count) { $text[0] -f $Arguments } else { $text[0] }
        fix       = $text[1]
    }
}

#endregion

#region Pure decision logic

function Get-ExLicExchangeSources {
    <# Returns the license assignments that give the user a mailbox-provisioning Exchange plan. #>
    param($User, [object[]]$Skus)
    $skuById = @{}
    foreach ($s in $Skus) { $skuById[[string]$s.skuId] = $s }
    foreach ($state in @($User.licenseAssignmentStates)) {
        if (-not $state -or $state.state -eq 'Error' -or $state.state -eq 'Disabled') { continue }
        $sku = $skuById[[string]$state.skuId]
        if (-not $sku) { continue }
        $disabled = @($state.disabledPlans | ForEach-Object { [string]$_ })
        $plans = @($sku.servicePlans | Where-Object {
                $script:MailboxPlanNames -contains $_.servicePlanName -and $disabled -notcontains [string]$_.servicePlanId
            })
        if ($plans.Count) {
            [pscustomobject]@{
                skuId         = [string]$state.skuId
                skuPartNumber = [string]$sku.skuPartNumber
                groupId       = if ($state.assignedByGroup) { [string]$state.assignedByGroup } else { $null }
                plans         = @($plans.servicePlanName)
            }
        }
    }
}

function Get-ExLicUnknownSkus {
    <# Assigned SKUs missing from the tenant's list: whether they include a mailbox plan cannot be known. #>
    param($User, [object[]]$Skus)
    $known = @($Skus | ForEach-Object { [string]$_.skuId })
    @($User.licenseAssignmentStates | Where-Object { $_ -and $_.state -notin 'Error', 'Disabled' -and $known -notcontains [string]$_.skuId } | ForEach-Object { [string]$_.skuId } | Select-Object -Unique)
}

function Format-ExLicSource {
    param($Source)
    if ($Source.groupId) { "$($Source.skuPartNumber) via group $($Source.groupId)" } else { "$($Source.skuPartNumber) assigned directly" }
}

function Test-ExLicGuid {
    param($Value)
    [bool]($Value -and ([string]$Value) -ne [guid]::Empty.ToString())
}

function Add-ExLicKnownGuid {
    <# Baselines are never discarded: any GUID the on-premises mailbox ever had identifies a migrated mailbox. #>
    param($Record, [string]$Guid)
    if ((Test-ExLicGuid $Guid) -and @($Record.baselineHistory) -notcontains $Guid) {
        $Record.baselineHistory = @(@($Record.baselineHistory | Where-Object { $_ }) + $Guid)
    }
}

function Get-ExLicKnownGuids {
    param($Record)
    @(@($Record.baselineHistory) + $Record.baselineExchangeGuid | Where-Object { Test-ExLicGuid $_ } | Select-Object -Unique)
}

function Test-ExLicPreflight {
    <# Pure evaluation of the preflight rules. $Facts comes from Get-ExLicUserFacts. #>
    param($Facts, [string]$ManagedGroupId, [string]$TargetSkuName, [int]$AvailableSeats, $State)
    $reasons = [System.Collections.Generic.List[object]]::new()
    if (-not $Facts.user) { return , @((New-ExLicReason NotFound)) }
    if ($Facts.errors.Count) { $reasons.Add((New-ExLicReason CheckFailed @($Facts.errors -join '; '))) }
    if ($State -and $State.blockReadd) { $reasons.Add((New-ExLicReason BlockedAfterRemediation)) }
    if (-not $Facts.user.onPremisesSyncEnabled) { $reasons.Add((New-ExLicReason NotSynced)) }
    if (-not $Facts.user.usageLocation) { $reasons.Add((New-ExLicReason NoUsageLocation)) }
    $mbx = $Facts.mailbox
    if ($mbx) {
        if ($mbx.hasMailbox) { $reasons.Add((New-ExLicReason CloudMailboxExists)) }
        elseif ($mbx.recipientType -ne 'MailUser') { $reasons.Add((New-ExLicReason NotMailUser @($(if ($mbx.recipientType) { $mbx.recipientType } else { 'none' })))) }
        if (-not $mbx.hasMailbox -and -not (Test-ExLicGuid $mbx.exchangeGuid)) { $reasons.Add((New-ExLicReason NoExchangeGuid)) }
        if ($mbx.softDeleted) { $reasons.Add((New-ExLicReason SoftDeletedMailbox)) }
        if ($mbx.previousType -and $mbx.previousType -ne 'None') { $reasons.Add((New-ExLicReason PreviousMailbox @($mbx.previousType))) }
    }
    $other = @($Facts.sources | Where-Object { $_.groupId -ne $ManagedGroupId })
    if ($other.Count) { $reasons.Add((New-ExLicReason OtherExchangeSource @(($other | ForEach-Object { Format-ExLicSource $_ }) -join ', '))) }
    if ($AvailableSeats -le 0 -and -not @($Facts.sources | Where-Object { $_.groupId -eq $ManagedGroupId }).Count) {
        $reasons.Add((New-ExLicReason NoSeat @($TargetSkuName)))
    }
    return , $reasons.ToArray()
}

function Get-ExLicClassification {
    <#
      Classifies a group member that has a cloud mailbox. Migration evidence wins over everything else,
      and anything uncertain is never deleted automatically.
    #>
    param($Facts, [string[]]$BaselineGuid, [bool]$AddedOutside, [bool]$TreatOrgRetentionAsHold = $true)
    $mbx = $Facts.mailbox
    if (-not $mbx -or $mbx.found -eq $false) { return [pscustomobject]@{ classification = 'Unknown'; reasons = @() } }
    if (-not $mbx.hasMailbox) { return [pscustomobject]@{ classification = 'NoMailbox'; reasons = @() } }
    $known = @($BaselineGuid | Where-Object { Test-ExLicGuid $_ })
    if ($known -contains [string]$mbx.exchangeGuid) {
        return [pscustomobject]@{ classification = 'Migrated'; reasons = @((New-ExLicReason GuidMatchesBaseline)) }
    }
    if ($Facts.migration) {
        return [pscustomobject]@{ classification = 'Migrated'; reasons = @((New-ExLicReason MigrationExists)) }
    }
    $reasons = @()
    if ($Facts.errors.Count) { $reasons += New-ExLicReason CheckFailed @($Facts.errors -join '; ') }
    if (-not $known.Count) { $reasons += New-ExLicReason NoBaseline }
    if ($AddedOutside) { $reasons += New-ExLicReason AddedOutside }
    $others = @(Get-ExLicOtherMailboxes -Mailbox $mbx -Expected $mbx.exchangeGuid)
    if ($others.Count -or "$($mbx.previousType)" -like '*Mailbox') {
        $reasons += New-ExLicReason OtherPreviousMailbox @($(if ($others.Count) { $others -join ', ' } else { "$($mbx.previousType)" }))
    }
    $holds = @(Get-ExLicHolds -Mailbox $mbx -OrgHolds $Facts.orgHolds -TreatOrgRetentionAsHold $TreatOrgRetentionAsHold)
    if ($holds.Count) { $reasons += New-ExLicReason Hold @($holds -join ', ') }
    if (-not $Facts.content) { $reasons += New-ExLicReason CheckFailed @('mailbox content was not evaluated') }
    elseif ($Facts.content.hasUserContent) { $reasons += New-ExLicReason UserContent @($Facts.content.userItems) }
    if ($reasons.Count) { return [pscustomobject]@{ classification = 'Uncertain'; reasons = $reasons } }
    [pscustomobject]@{ classification = 'Duplicate'; reasons = @((New-ExLicReason Duplicate)) }
}

function Test-ExLicExpectedMailUser {
    <# A positive identification: a MailUser carrying the on-premises GUID recorded when the user was added. #>
    param($Mailbox, $Record)
    if ($Mailbox.found -eq $false -or $Mailbox.recipientType -ne 'MailUser') { return $false }
    if (-not (Test-ExLicGuid $Record.baselineExchangeGuid)) { return (Test-ExLicGuid $Mailbox.exchangeGuid) }
    [string]$Mailbox.exchangeGuid -eq [string]$Record.baselineExchangeGuid
}

function Get-ExLicOtherMailboxes {
    <# GUIDs of soft-deleted mailboxes other than the expected one. Clearing the previous mailbox purges them all. #>
    param($Mailbox, [string]$Expected)
    @($Mailbox.softDeletedMailboxes | Where-Object { $_ -and [string]$_.exchangeGuid -ne $Expected } | ForEach-Object { [string]$_.exchangeGuid })
}

function Get-ExLicHolds {
    param($Mailbox, [string[]]$OrgHolds = @(), [bool]$TreatOrgRetentionAsHold = $true)
    if (-not $Mailbox) { return }
    if ($Mailbox.litigationHold) { 'LitigationHold' }
    foreach ($h in @($Mailbox.inPlaceHolds)) { if ($h -and -not ([string]$h).StartsWith('-')) { "InPlaceHold:$h" } }
    if ($Mailbox.complianceTagHold) { 'ComplianceTagHold' }
    if ($Mailbox.delayHold) { 'DelayHold' }
    if ($TreatOrgRetentionAsHold) {
        $excluded = @($Mailbox.inPlaceHolds | Where-Object { ([string]$_).StartsWith('-mbx') } | ForEach-Object { ([string]$_).Substring(1).Split(':')[0] })
        foreach ($h in @($OrgHolds)) {
            if ($h -and ([string]$h).StartsWith('mbx')) {
                $id = ([string]$h).Split(':')[0]
                if ($excluded -notcontains $id) { "OrgRetention:$id" }
            }
        }
    }
}

function Get-ExLicContentSummary {
    <# Decides whether a mailbox holds anything beyond what Exchange creates by default. #>
    param([object[]]$Folders)
    $userItems = 0
    $details = [System.Collections.Generic.List[string]]::new()
    $size = [long]0
    foreach ($f in @($Folders)) {
        if (-not $f) { continue }
        # New mailboxes hold hidden system items (for example one in Calendar), so only visible items count.
        $count = if ($null -ne $f.VisibleItemsInFolder) { [int]$f.VisibleItemsInFolder } else { [int]$f.ItemsInFolder }
        $path = [string]$f.FolderPath
        if ($count -le 0) { continue }
        if ($script:SystemFolderTypes -contains [string]$f.FolderType) { continue }
        if ($script:SystemFolderPaths | Where-Object { $path -eq $_ -or $path.StartsWith("$_/") }) { continue }
        $userItems += $count
        $details.Add("$path=$count")
        if ($f.FolderSize -match '\(([\d,]+) bytes\)') { $size += [long]($Matches[1] -replace ',') }
    }
    [pscustomobject]@{ hasUserContent = ($userItems -gt 0); userItems = $userItems; userBytes = $size; folders = $details.ToArray() }
}

function Test-ExLicBatchDue {
    param($Settings, [datetime]$NowUtc, [string]$LastBatchDate)
    $schedule = $Settings.addSchedule
    if (-not $schedule.enabled) { return $false }
    $tz = [TimeZoneInfo]::FindSystemTimeZoneById($schedule.timeZone)
    $local = [TimeZoneInfo]::ConvertTimeFromUtc($NowUtc, $tz)
    if (@($schedule.days | ForEach-Object { [int]$_ }) -notcontains [int]$local.DayOfWeek) { return $false }
    $start = $local.Date.Add([TimeSpan]::Parse($schedule.time))
    if ($local -lt $start) { return $false }
    return $LastBatchDate -ne $local.ToString('yyyy-MM-dd')
}

function Get-ExLicLocalDate {
    param($Settings, [datetime]$NowUtc)
    $tz = [TimeZoneInfo]::FindSystemTimeZoneById($Settings.addSchedule.timeZone)
    [TimeZoneInfo]::ConvertTimeFromUtc($NowUtc, $tz).ToString('yyyy-MM-dd')
}

function Test-ExLicUserDue {
    <# New users are checked on every run, settled users on the regular interval. #>
    param($State, $Settings, [datetime]$NowUtc)
    if ($State.state -in 'Added', 'Duplicate', 'NeedsReview') { return $true }
    if (-not $State.lastCheckedUtc) { return $true }
    return ($NowUtc - ([datetime]$State.lastCheckedUtc).ToUniversalTime()).TotalHours -ge [double]$Settings.protectedIntervalHours
}

function Test-ExLicSettings {
    param($Settings)
    $errors = @()
    if ($Settings.mode -notin 'Auto', 'ApprovalRequired', 'ReportOnly') { $errors += 'mode' }
    if ([int]$Settings.batchSize -lt 1 -or [int]$Settings.batchSize -gt 1000) { $errors += 'batchSize' }
    if ([int]$Settings.maxPerDay -lt 1 -or [int]$Settings.maxPerDay -gt 10000) { $errors += 'maxPerDay' }
    if ([int]$Settings.observationHours -lt 1 -or [int]$Settings.observationHours -gt 720) { $errors += 'observationHours' }
    if ([int]$Settings.protectedIntervalHours -lt 1 -or [int]$Settings.protectedIntervalHours -gt 168) { $errors += 'protectedIntervalHours' }
    if ([int]$Settings.circuitBreakerThreshold -lt 0 -or [int]$Settings.circuitBreakerThreshold -gt 1000) { $errors += 'circuitBreakerThreshold' }
    if ([int]$Settings.remediationTimeoutHours -lt 1 -or [int]$Settings.remediationTimeoutHours -gt 720) { $errors += 'remediationTimeoutHours' }
    if ($Settings.addSchedule.time -notmatch '^([01]\d|2[0-3]):[0-5]\d$') { $errors += 'addSchedule.time' }
    if (@($Settings.addSchedule.days | Where-Object { [int]$_ -lt 0 -or [int]$_ -gt 6 }).Count) { $errors += 'addSchedule.days' }
    try { $null = [TimeZoneInfo]::FindSystemTimeZoneById([string]$Settings.addSchedule.timeZone) } catch { $errors += 'addSchedule.timeZone' }
    if ($Settings.theme -notin 'system', 'light', 'dark') { $errors += 'theme' }
    if ($Settings.language -notin 'en', 'he') { $errors += 'language' }
    return , $errors
}

#endregion

#region REST and token adapters

function Get-ExLicAccessToken {
    param([Parameter(Mandatory)][string]$Resource)
    $cached = $script:Ctx.Tokens[$Resource]
    if ($cached -and $cached.expires -gt [datetime]::UtcNow.AddMinutes(5)) { return $cached.token }
    if (-not $env:IDENTITY_ENDPOINT) { throw 'No managed identity endpoint is available.' }
    $uri = "$($env:IDENTITY_ENDPOINT)?resource=$([uri]::EscapeDataString($Resource))&api-version=2019-08-01"
    try { $r = Invoke-RestMethod -Uri $uri -Headers @{ 'X-IDENTITY-HEADER' = $env:IDENTITY_HEADER; Metadata = 'True' } }
    catch { throw "Token acquisition failed: $($_.Exception.Message)" }
    $script:Ctx.Tokens[$Resource] = @{ token = $r.access_token; expires = Get-ExLicTokenExpiry $r }
    $r.access_token
}

function Get-ExLicTokenExpiry {
    param($Response)
    $seconds = [long]0
    if ([long]::TryParse("$($Response.expires_on)", [ref]$seconds) -and $seconds -gt 0) { return [DateTimeOffset]::FromUnixTimeSeconds($seconds).UtcDateTime }
    [datetime]::UtcNow.AddMinutes(45)
}

function Get-ExLicRetryDelay {
    <# What the service asks for in Retry-After (at most two minutes), otherwise exponential backoff. #>
    param($Response, [int]$Attempt)
    $after = $Response.Headers.RetryAfter
    $seconds = if ($after.Delta) { $after.Delta.TotalSeconds } elseif ($after.Date) { ($after.Date.UtcDateTime - [datetime]::UtcNow).TotalSeconds } else { 0 }
    if ($seconds -gt 0) { return [int][math]::Min(120, [math]::Ceiling($seconds)) }
    [int][math]::Min(60, [math]::Pow(2, $Attempt))
}

function Invoke-ExLicWebRequest {
    <# Invoke-WebRequest with bounded retry for throttling and transient failures. #>
    param([string]$Method, [string]$Uri, [hashtable]$Headers, $Body)
    for ($attempt = 1; ; $attempt++) {
        try {
            $params = @{ Method = $Method; Uri = $Uri; Headers = $Headers; SkipHttpErrorCheck = $false }
            if ($null -ne $Body) { $params.Body = $Body; $params.ContentType = 'application/json;charset=utf-8' }
            return Invoke-WebRequest @params
        } catch {
            $status = [int]($_.Exception.Response.StatusCode ?? 0)
            if ($attempt -ge 5 -or -not ($status -eq 429 -or $status -ge 500 -or $status -eq 0)) { throw }
            Start-Sleep -Seconds (Get-ExLicRetryDelay $_.Exception.Response $attempt)
        }
    }
}

function Invoke-ExLicGraph {
    param([string]$Method = 'GET', [Parameter(Mandatory)][string]$Path, $Body)
    $uri = if ($Path -like 'https://*') { $Path } else { "https://graph.microsoft.com/v1.0/$Path" }
    $headers = @{ Authorization = "Bearer $(Get-ExLicAccessToken 'https://graph.microsoft.com/')" }
    $json = if ($null -ne $Body) { $Body | ConvertTo-Json -Depth 10 -Compress } else { $null }
    $r = Invoke-ExLicWebRequest -Method $Method -Uri $uri -Headers $headers -Body $json
    if ($r.Content) { $r.Content | ConvertFrom-Json }
}

#endregion

#region Table storage

function Get-ExLicTableHeaders {
    @{
        Authorization        = "Bearer $(Get-ExLicAccessToken 'https://storage.azure.com/')"
        'x-ms-version'       = '2020-12-06'
        'x-ms-date'          = [datetime]::UtcNow.ToString('R')
        Accept               = 'application/json;odata=nometadata'
        DataServiceVersion   = '3.0;NetFx'
        MaxDataServiceVersion = '3.0;NetFx'
    }
}

function Get-ExLicTableUri {
    param([string]$Table, [string]$PartitionKey, [string]$RowKey)
    $base = "https://$($script:Ctx.StorageAccount).table.core.windows.net/$Table"
    if (-not $PartitionKey) { return $base }
    "$base(PartitionKey='$([uri]::EscapeDataString($PartitionKey.Replace("'", "''")))',RowKey='$([uri]::EscapeDataString($RowKey.Replace("'", "''")))')"
}

function Get-ExLicEntity {
    param([string]$Table, [string]$PartitionKey, [string]$RowKey)
    try {
        $r = Invoke-ExLicWebRequest -Method GET -Uri (Get-ExLicTableUri $Table $PartitionKey $RowKey) -Headers (Get-ExLicTableHeaders)
    } catch {
        if ([int]($_.Exception.Response.StatusCode ?? 0) -eq 404) { return $null }
        throw
    }
    $entity = $r.Content | ConvertFrom-Json -AsHashtable
    $entity['etag'] = [string]($r.Headers['ETag'] | Select-Object -First 1)
    $entity
}

function Get-ExLicEntities {
    param([string]$Table, [string]$Filter)
    $next = ''
    do {
        $uri = "$(Get-ExLicTableUri $Table)()"
        $query = @()
        if ($Filter) { $query += '$filter=' + [uri]::EscapeDataString($Filter) }
        if ($next) { $query += $next }
        if ($query) { $uri += '?' + ($query -join '&') }
        $r = Invoke-ExLicWebRequest -Method GET -Uri $uri -Headers (Get-ExLicTableHeaders)
        ($r.Content | ConvertFrom-Json -AsHashtable).value
        $pk = [string]($r.Headers['x-ms-continuation-NextPartitionKey'] | Select-Object -First 1)
        $rk = [string]($r.Headers['x-ms-continuation-NextRowKey'] | Select-Object -First 1)
        $next = if ($pk) { "NextPartitionKey=$([uri]::EscapeDataString($pk))" + $(if ($rk) { "&NextRowKey=$([uri]::EscapeDataString($rk))" }) } else { '' }
    } while ($next)
}

function Set-ExLicEntity {
    <# Upsert by default. -InsertOnly fails on existing rows, -ETag performs an optimistic update. #>
    param([string]$Table, [hashtable]$Entity, [string]$ETag, [switch]$InsertOnly)
    $headers = Get-ExLicTableHeaders
    $body = $Entity | ConvertTo-Json -Depth 5 -Compress
    if ($InsertOnly) {
        $headers['Prefer'] = 'return-no-content'
        $r = Invoke-ExLicWebRequest -Method POST -Uri (Get-ExLicTableUri $Table) -Headers $headers -Body $body
    } else {
        if ($ETag) { $headers['If-Match'] = $ETag }
        $r = Invoke-ExLicWebRequest -Method PUT -Uri (Get-ExLicTableUri $Table $Entity.PartitionKey $Entity.RowKey) -Headers $headers -Body $body
    }
    [string]($r.Headers['ETag'] | Select-Object -First 1)
}

function ConvertTo-ExLicRow {
    <# Stores an object as JSON, split into chunks because a table string property is limited to 64 KB. #>
    param([string]$PartitionKey, [string]$RowKey, $Data, [hashtable]$Columns = @{})
    $row = @{ PartitionKey = $PartitionKey; RowKey = $RowKey }
    foreach ($k in $Columns.Keys) { $row[$k] = $Columns[$k] }
    $json = $Data | ConvertTo-Json -Depth 12 -Compress
    $size = 30000
    $i = 0
    for ($offset = 0; $offset -lt $json.Length; $offset += $size) {
        $name = if ($i) { "data$i" } else { 'data' }
        $row[$name] = $json.Substring($offset, [math]::Min($size, $json.Length - $offset))
        $i++
    }
    $row
}

function ConvertFrom-ExLicRow {
    param($Row)
    if (-not $Row) { return $null }
    $json = [string]$Row['data']
    for ($i = 1; $Row["data$i"]; $i++) { $json += $Row["data$i"] }
    if (-not $json) { return $null }
    $json | ConvertFrom-Json -AsHashtable
}

#endregion

#region State repository

function Get-ExLicSettings {
    $stored = ConvertFrom-ExLicRow (Get-ExLicEntity 'config' 'config' 'settings')
    $settings = Get-ExLicDefaultSettings
    if ($stored) { foreach ($k in $stored.Keys) { $settings[$k] = $stored[$k] } }
    $settings
}

function Save-ExLicSettings {
    param($Settings)
    $null = Set-ExLicEntity 'config' (ConvertTo-ExLicRow 'config' 'settings' $Settings)
}

function Get-ExLicStatus {
    $s = ConvertFrom-ExLicRow (Get-ExLicEntity 'config' 'config' 'status')
    if (-not $s) { $s = @{ paused = $false; alerts = @(); counters = @{ prevented = 0; remediated = 0 } } }
    if (-not $s.counters) { $s.counters = @{ prevented = 0; remediated = 0 } }
    $s
}

function Save-ExLicStatus {
    param($Status)
    $null = Set-ExLicEntity 'config' (ConvertTo-ExLicRow 'config' 'status' $Status)
}

function Repair-ExLicUserState {
    <# An approval belongs to one cleanup. Earlier versions kept it afterwards, which stopped monitoring. #>
    param($Record)
    if ($Record -and $Record.approvedBy -and -not $Record.remediationStep -and $Record.state -ne 'Duplicate') { Clear-ExLicApproval $Record }
    $Record
}

function Clear-ExLicApproval {
    param($Record)
    $Record.approvedBy = ''; $Record.approval = $null
}

function Get-ExLicUserState {
    param([string]$Id)
    Repair-ExLicUserState (ConvertFrom-ExLicRow (Get-ExLicEntity 'users' 'user' $Id))
}

function Get-ExLicUserStates {
    @(Get-ExLicEntities 'users' "PartitionKey eq 'user'") | ForEach-Object { Repair-ExLicUserState (ConvertFrom-ExLicRow $_) } | Where-Object { $_ }
}

function Save-ExLicUserState {
    param([Parameter(Mandatory)]$State)
    $State['updatedUtc'] = (Get-ExLicNow).ToString('o')
    $columns = @{ state = [string]$State.state; upn = [string]$State.upn }
    $null = Set-ExLicEntity 'users' (ConvertTo-ExLicRow 'user' $State.id $State $columns)
}

function Get-ExLicNow { [datetime]::UtcNow }

function Write-ExLicAudit {
    param(
        [Parameter(Mandatory)][string]$Action, $Target, [string]$Result = 'Success', [string]$Details = '',
        $Before, $After, [string]$Actor = 'engine', [string]$ActorType = 'engine'
    )
    $now = Get-ExLicNow
    $ticks = 9999999999999 - [DateTimeOffset]::new($now, [TimeSpan]::Zero).ToUnixTimeMilliseconds()
    $trim = { param($v) if ($null -eq $v) { '' } else { $s = if ($v -is [string]) { $v } else { $v | ConvertTo-Json -Depth 8 -Compress }; if ($s.Length -gt 30000) { $s.Substring(0, 30000) } else { $s } } }
    $entity = @{
        PartitionKey = $now.ToString('yyyy-MM')
        RowKey       = '{0:D13}-{1}' -f $ticks, [guid]::NewGuid().ToString('N').Substring(0, 8)
        timeUtc      = $now.ToString('o')
        actor        = $Actor
        actorType    = $ActorType
        action       = $Action
        targetId     = [string]$Target.id
        targetUpn    = [string]$Target.upn
        result       = $Result
        details      = & $trim $Details
        before       = & $trim $Before
        after        = & $trim $After
        runId        = $script:Ctx.RunId
    }
    # Copied to the job's verbose stream, which diagnostic settings send to Log Analytics, where the engine
    # identity cannot change it. -Verbose limits the stream to these lines.
    $copy = [ordered]@{}
    foreach ($k in 'timeUtc', 'actor', 'actorType', 'action', 'targetId', 'targetUpn', 'result', 'details', 'before', 'after', 'runId') {
        $v = [string]$entity[$k]
        $copy[$k] = if ($v.Length -gt 4000) { $v.Substring(0, 4000) } else { $v }
    }
    Write-Verbose "AUDIT $($copy | ConvertTo-Json -Compress)" -Verbose
    try { $null = Set-ExLicEntity 'audit' $entity -InsertOnly }
    catch {
        # The key is unique, so a conflict means an earlier attempt was stored and only its response was lost.
        if ([int]($_.Exception.Response.StatusCode ?? 0) -ne 409) { throw }
    }
}

function Enter-ExLicLock {
    <# A lease row prevents two jobs from changing state at the same time. A killed job's lease expires. #>
    param([int]$TtlMinutes = 15, [int]$WaitSeconds = 1000)
    $deadline = (Get-ExLicNow).AddSeconds($WaitSeconds)
    while ($true) {
        $row = @{ PartitionKey = 'lock'; RowKey = 'engine'; owner = $script:Ctx.RunId; expiresUtc = (Get-ExLicNow).AddMinutes($TtlMinutes).ToString('o') }
        $current = Get-ExLicEntity 'locks' 'lock' 'engine'
        try {
            if (-not $current) {
                $script:Ctx.LockETag = Set-ExLicEntity 'locks' $row -InsertOnly
                return $true
            }
            if (-not $current.owner -or $current.owner -eq $script:Ctx.RunId -or ([datetime]$current.expiresUtc).ToUniversalTime() -lt (Get-ExLicNow)) {
                $script:Ctx.LockETag = Set-ExLicEntity 'locks' $row -ETag $current.etag
                return $true
            }
        } catch {
            if ([int]($_.Exception.Response.StatusCode ?? 0) -notin 409, 412) { throw }
        }
        if ((Get-ExLicNow) -ge $deadline) { return $false }
        Start-Sleep -Seconds 20
    }
}

function Update-ExLicLock {
    param([int]$TtlMinutes = 15)
    $current = Get-ExLicEntity 'locks' 'lock' 'engine'
    if (-not $current -or $current.owner -ne $script:Ctx.RunId) { throw 'The engine lock was lost; stopping to avoid overlapping runs.' }
    try { $null = Set-ExLicEntity 'locks' @{ PartitionKey = 'lock'; RowKey = 'engine'; owner = $script:Ctx.RunId; expiresUtc = (Get-ExLicNow).AddMinutes($TtlMinutes).ToString('o') } -ETag $current.etag }
    catch {
        # The renewal may have been stored although its response was lost.
        if ([int]($_.Exception.Response.StatusCode ?? 0) -ne 412 -or (Get-ExLicEntity 'locks' 'lock' 'engine').owner -ne $script:Ctx.RunId) { throw }
    }
}

function Exit-ExLicLock {
    $current = Get-ExLicEntity 'locks' 'lock' 'engine'
    if ($current -and $current.owner -eq $script:Ctx.RunId) {
        $null = Set-ExLicEntity 'locks' @{ PartitionKey = 'lock'; RowKey = 'engine'; owner = ''; expiresUtc = (Get-ExLicNow).ToString('o') } -ETag $current.etag
    }
}

#endregion

#region Directory adapters

function Get-ExLicDirectoryUser {
    param([Parameter(Mandatory)][string]$Id)
    $select = 'id,userPrincipalName,displayName,onPremisesSyncEnabled,usageLocation,accountEnabled,licenseAssignmentStates'
    try { Invoke-ExLicGraph -Path "users/$([uri]::EscapeDataString($Id))?`$select=$select" }
    catch { if ([int]($_.Exception.Response.StatusCode ?? 0) -eq 404) { $null } else { throw } }
}

function Get-ExLicSkus {
    if (-not $script:Ctx.Skus) { $script:Ctx.Skus = @((Invoke-ExLicGraph -Path 'subscribedSkus').value) }
    $script:Ctx.Skus
}

function Get-ExLicGroupMembers {
    param([string]$GroupId)
    Get-ExLicGraphPages "groups/$GroupId/members/microsoft.graph.user?`$select=id,userPrincipalName,displayName&`$top=999"
}

function Get-ExLicGraphPages {
    param([string]$Path)
    while ($Path) {
        $r = Invoke-ExLicGraph -Path $Path
        $r.value
        $Path = $r.'@odata.nextLink'
    }
}

function Get-ExLicAppRoleAssignments {
    <# Who holds which app role of the web app (needs Application.Read.All). #>
    param([string]$ResourceId)
    Get-ExLicGraphPages "servicePrincipals/$ResourceId/appRoleAssignedTo?`$top=999"
}

function Get-ExLicDirectGroups {
    param([string]$UserId)
    Get-ExLicGraphPages "users/$UserId/memberOf/microsoft.graph.group?`$select=id&`$top=999" | ForEach-Object { $_.id }
}

function Test-ExLicAppAdmin {
    <# The web identity can write any request row, so the role in the row is not trusted for Admin actions. #>
    param([string]$UserId, $Settings)
    if (-not $UserId) { return $false }
    if (-not $Settings.webServicePrincipalId) { throw 'Admin actions cannot be verified; run Deploy-ExLicEnabler.ps1 again.' }
    $admins = @(Get-ExLicAppRoleAssignments $Settings.webServicePrincipalId | Where-Object { $_.appRoleId -eq $script:AdminAppRoleId })
    if (@($admins | Where-Object { $_.principalId -eq $UserId }).Count) { return $true }
    $groups = @($admins | Where-Object principalType -eq 'Group' | ForEach-Object { $_.principalId })
    if (-not $groups.Count) { return $false }
    # Entra gives a group's app role to its direct members only.
    @(Get-ExLicDirectGroups $UserId | Where-Object { $groups -contains $_ }).Count -gt 0
}

function Test-ExLicGroupMember {
    param([string]$GroupId, [string]$UserId)
    [bool](@(Get-ExLicGroupMembers $GroupId) | Where-Object { $_.id -eq $UserId })
}

function Add-ExLicGroupMember {
    param([string]$GroupId, [string]$UserId)
    try {
        $null = Invoke-ExLicGraph -Method POST -Path "groups/$GroupId/members/`$ref" -Body @{ '@odata.id' = "https://graph.microsoft.com/v1.0/directoryObjects/$UserId" }
    } catch {
        if ($_.ErrorDetails.Message -notmatch 'already exist') { throw }
    }
}

function Remove-ExLicGroupMember {
    param([string]$GroupId, [string]$UserId)
    try { $null = Invoke-ExLicGraph -Method DELETE -Path "groups/$GroupId/members/$UserId/`$ref" }
    catch { if ([int]($_.Exception.Response.StatusCode ?? 0) -ne 404) { throw } }
}

#endregion

#region Exchange adapters

function Connect-ExLicExchange {
    param([string]$Organization)
    Import-Module ExchangeOnlineManagement
    Connect-ExchangeOnline -ManagedIdentity -Organization $Organization -ShowBanner:$false -CommandName @(
        'Get-Recipient', 'Get-User', 'Get-Mailbox', 'Get-MailUser', 'Get-MailboxStatistics', 'Get-MailboxFolderStatistics',
        'Get-MigrationUser', 'Get-MoveRequest', 'Get-OrganizationConfig', 'Get-PendingDelicenseUser', 'Expedite-Delicensing', 'Set-User'
    )
}

function Invoke-ExLicExo {
    <# Runs an Exchange cmdlet and returns $null only when Exchange says the object does not exist; other errors propagate. #>
    param([scriptblock]$Command)
    try { & $Command }
    catch {
        $text = "$($_.Exception.Message) $($_.FullyQualifiedErrorId)"
        if ($text -match "ManagementObjectNotFoundException|couldn't be performed because object '[^']*' couldn't be found|No such request exists in the specified index|Couldn't find a move request") { $null }
        else { throw }
    }
}

function Get-ExLicOrgConfig {
    param([switch]$Fresh)
    if ($Fresh -or -not $script:Ctx.OrgConfig) {
        $o = Get-OrganizationConfig -ErrorAction Stop
        $script:Ctx.OrgConfig = [pscustomobject]@{
            holds                = @($o.InPlaceHolds)
            delayedDelicensing   = ([string]($o.DelayedDelicensingEnabledState ?? $o.DelayedDelicensingEnabled)) -match '^(True|Enabled)'
        }
    }
    $script:Ctx.OrgConfig
}

function ConvertTo-ExLicMailbox {
    param($Mailbox)
    [pscustomobject]@{
        exchangeGuid      = [string]$Mailbox.ExchangeGuid
        litigationHold    = [bool]$Mailbox.LitigationHoldEnabled
        inPlaceHolds      = @($Mailbox.InPlaceHolds | ForEach-Object { [string]$_ })
        complianceTagHold = [bool]$Mailbox.ComplianceTagHoldApplied
        delayHold         = [bool]($Mailbox.DelayHoldApplied -or $Mailbox.DelayReleaseHoldApplied)
    }
}

function Get-ExLicExchangeUser {
    <# Looks the user up by the immutable Entra object ID, so a rename or a reused address never redirects a change. #>
    param([Parameter(Mandatory)][string]$ObjectId)
    $users = @(Invoke-ExLicExo { Get-User -Filter "ExternalDirectoryObjectId -eq '$($ObjectId.Replace("'", "''"))'" -ErrorAction Stop } | Where-Object { $_ })
    if (-not $users.Count) { return $null }
    if ($users.Count -gt 1) { throw "Exchange returned more than one object for $ObjectId." }
    if ([string]$users[0].ExternalDirectoryObjectId -ne $ObjectId) { throw "Exchange returned an object with a different ExternalDirectoryObjectId than $ObjectId." }
    $users[0]
}

function Get-ExLicMailboxState {
    <# Normalized Exchange Online view of a user. identity is the Exchange GUID of the directory object. #>
    param([Parameter(Mandatory)][string]$ObjectId)
    $user = Get-ExLicExchangeUser $ObjectId
    $identity = [string]$user.Guid
    $recipient = if ($user) { Invoke-ExLicExo { Get-Recipient -Identity $identity -ErrorAction Stop } }
    $type = [string]($recipient.RecipientTypeDetails ?? $user.RecipientTypeDetails)
    $hasMailbox = $type -like '*Mailbox' -and $type -notlike 'Remote*'
    $addresses = @($user.UserPrincipalName, $recipient.PrimarySmtpAddress) +
        @($recipient.EmailAddresses | Where-Object { "$_" -match '^smtp:' } | ForEach-Object { "$_" -replace '^smtp:' })
    $state = [ordered]@{
        found             = [bool]$user
        identity          = $identity
        addresses         = @($addresses | Where-Object { $_ } | ForEach-Object { "$_".ToLowerInvariant() } | Select-Object -Unique)
        recipientType     = $type
        hasMailbox        = $hasMailbox
        exchangeGuid      = [string]$recipient.ExchangeGuid
        previousType      = [string]$user.PreviousRecipientTypeDetails
        softDeleted       = $false
        softDeletedHolds  = @()
        softDeletedMailboxes = @()
        litigationHold    = $false
        inPlaceHolds      = @()
        complianceTagHold = $false
        delayHold         = $false
    }
    if ($hasMailbox) {
        $m = ConvertTo-ExLicMailbox (Get-Mailbox -Identity $identity -ErrorAction Stop)
        foreach ($p in $m.PSObject.Properties) { $state[$p.Name] = $p.Value }
    } elseif ($type -eq 'MailUser' -and -not (Test-ExLicGuid $state.exchangeGuid)) {
        $mu = Invoke-ExLicExo { Get-MailUser -Identity $identity -ErrorAction Stop }
        $state.exchangeGuid = [string]$mu.ExchangeGuid
    }
    $soft = @(Invoke-ExLicExo { Get-Mailbox -SoftDeletedMailbox -Filter "ExternalDirectoryObjectId -eq '$($ObjectId.Replace("'", "''"))'" -ErrorAction Stop } | Where-Object { $_ })
    if ($soft.Count) {
        $state.softDeleted = $true
        $state.softDeletedMailboxes = @($soft | ForEach-Object {
                $sm = ConvertTo-ExLicMailbox $_
                [pscustomobject]@{ exchangeGuid = $sm.exchangeGuid; holds = @(Get-ExLicHolds -Mailbox $sm -TreatOrgRetentionAsHold $false) }
            })
        $state.softDeletedHolds = @($state.softDeletedMailboxes | ForEach-Object { $_.holds })
    }
    [pscustomobject]$state
}

function Get-ExLicMailboxContent {
    param([Parameter(Mandatory)][string]$Identity)
    $folders = @(Get-MailboxFolderStatistics -Identity $Identity -ErrorAction Stop)
    $recoverable = @(Get-MailboxFolderStatistics -Identity $Identity -FolderScope RecoverableItems -ErrorAction Stop)
    $seen = @{}
    $all = foreach ($f in @($folders) + @($recoverable)) {
        $key = [string]$f.FolderPath
        if (-not $seen[$key]) { $seen[$key] = $true; $f }
    }
    $summary = Get-ExLicContentSummary -Folders $all
    $stats = Invoke-ExLicExo { Get-MailboxStatistics -Identity $Identity -ErrorAction Stop }
    $summary | Add-Member totalItems ([int]$stats.ItemCount) -PassThru | Add-Member totalSize ([string]$stats.TotalItemSize) -PassThru
}

function Get-ExLicMigration {
    <# Matches migration users by any proxy address or mailbox GUID. -Fresh re-reads the list before destructive steps. #>
    param([string]$Identity, [string[]]$Addresses, [string[]]$Guids, [switch]$Fresh)
    if ($Fresh -or $null -eq $script:Ctx.MigrationUsers) {
        $script:Ctx.MigrationUsers = @(Get-MigrationUser -ResultSize Unlimited -ErrorAction Stop)
    }
    $guids = @($Guids | Where-Object { Test-ExLicGuid $_ })
    $hit = $script:Ctx.MigrationUsers | Where-Object {
        $keys = @($_.Identity, $_.EmailAddress, $_.MailboxEmailAddress | ForEach-Object { "$_" -replace '^smtp:' } | Where-Object { $_ })
        $ids = @($_.MailboxGuid, $_.ExchangeGuid | ForEach-Object { "$_" } | Where-Object { $_ })
        @($keys | Where-Object { $Addresses -contains $_ }).Count -or @($ids | Where-Object { $guids -contains $_ }).Count
    } | Select-Object -First 1
    if ($hit) { return "MigrationUser:$($hit.Status)" }
    $move = Invoke-ExLicExo { Get-MoveRequest -Identity $Identity -ErrorAction Stop }
    if ($move) { return "MoveRequest:$($move.Status)" }
    $null
}

function Clear-ExLicPreviousMailbox {
    param([Parameter(Mandatory)][string]$ObjectId)
    $user = Get-ExLicExchangeUser $ObjectId
    if (-not $user) { throw "User $ObjectId was not found in Exchange Online." }
    Set-User -Identity ([string]$user.Guid) -PermanentlyClearPreviousMailboxInfo -Confirm:$false -ErrorAction Stop
}

function Get-ExLicPendingDelicense {
    param([Parameter(Mandatory)][string]$ObjectId)
    $user = Get-ExLicExchangeUser $ObjectId
    if (-not $user) { throw "User $ObjectId was not found in Exchange Online." }
    Invoke-ExLicExo { Get-PendingDelicenseUser -Identity ([string]$user.Guid) -ErrorAction Stop }
}

function Start-ExLicExpediteDelicensing {
    param([Parameter(Mandatory)][string]$ObjectId)
    $user = Get-ExLicExchangeUser $ObjectId
    if (-not $user) { throw "User $ObjectId was not found in Exchange Online." }
    Expedite-Delicensing -Identity ([string]$user.Guid) -ErrorAction Stop | Out-Null
}

#endregion

#region Facts

function Get-ExLicUserFacts {
    <# Collects everything needed for decisions. Failed checks are recorded, never ignored. #>
    param([Parameter(Mandatory)][string]$Id, [switch]$IncludeContent, [switch]$Fresh)
    $facts = [pscustomobject]@{ user = $null; sources = @(); mailbox = $null; migration = $null; content = $null; orgHolds = @(); errors = @() }
    $facts.user = Get-ExLicDirectoryUser -Id $Id
    if (-not $facts.user) { return $facts }
    $upn = [string]$facts.user.userPrincipalName
    $facts.sources = @(Get-ExLicExchangeSources -User $facts.user -Skus (Get-ExLicSkus))
    $unknown = @(Get-ExLicUnknownSkus -User $facts.user -Skus (Get-ExLicSkus))
    if ($unknown.Count) { $facts.errors += "license: the tenant has no details for SKU $($unknown -join ', ')" }
    try { $facts.mailbox = Get-ExLicMailboxState -ObjectId $facts.user.id }
    catch { $facts.errors += "mailbox state: $($_.Exception.Message)" }
    if ($facts.mailbox -and $facts.mailbox.hasMailbox) {
        try {
            $facts.migration = Get-ExLicMigration -Identity $facts.mailbox.identity -Addresses (@($upn) + @($facts.mailbox.addresses)) -Guids $facts.mailbox.exchangeGuid -Fresh:$Fresh
        } catch { $facts.errors += "migration status: $($_.Exception.Message)" }
        try { $facts.orgHolds = @((Get-ExLicOrgConfig -Fresh:$Fresh).holds) } catch { $facts.errors += "organization holds: $($_.Exception.Message)" }
        if ($IncludeContent) {
            try { $facts.content = Get-ExLicMailboxContent -Identity $facts.mailbox.identity } catch { $facts.errors += "content: $($_.Exception.Message)" }
        }
    }
    $facts
}

function Get-ExLicSeats {
    param([string]$SkuId)
    $sku = Get-ExLicSkus | Where-Object { [string]$_.skuId -eq $SkuId }
    if (-not $sku) { return 0 }
    [int]$sku.prepaidUnits.enabled + [int]$sku.prepaidUnits.warning - [int]$sku.consumedUnits
}

function New-ExLicUserRecord {
    param($User, [string]$State, [string]$Source = 'App')
    @{
        id = [string]$User.id; upn = [string]($User.userPrincipalName ?? $User.upn); displayName = [string]$User.displayName
        state = $State; source = $Source; reasons = @(); baselineExchangeGuid = ''; exchangeGuid = ''; recipientType = ''
        classification = ''; evidence = $null; remediationStep = ''; blockReadd = $false; approvedBy = ''
    }
}

function Invoke-ExLicPreflightCheck {
    param([string]$Id, $Settings, $State, [int]$SeatOffset = 0)
    $facts = Get-ExLicUserFacts -Id $Id
    $seats = (Get-ExLicSeats $Settings.skuId) - $SeatOffset
    $reasons = Test-ExLicPreflight -Facts $facts -ManagedGroupId $Settings.groupId -TargetSkuName $Settings.skuPartNumber -AvailableSeats $seats -State $State
    [pscustomobject]@{
        id = [string]($facts.user.id ?? $Id); upn = [string]$facts.user.userPrincipalName; displayName = [string]$facts.user.displayName
        passed = ($reasons.Count -eq 0); reasons = @($reasons); exchangeGuid = [string]$facts.mailbox.exchangeGuid
        recipientType = [string]$facts.mailbox.recipientType
    }
}

#endregion

function Test-ExLicBudgetSpent {
    param([string]$Phase, [datetime]$StartedUtc)
    ((Get-ExLicNow) - $StartedUtc).TotalMinutes -ge $script:PhaseBudgetMinutes[$Phase]
}

#region Circuit breaker

function Get-ExLicRecentTimes {
    param([object[]]$Times, [datetime]$Since)
    @($Times | Where-Object { $_ -and ([datetime]$_).ToUniversalTime() -gt $Since })
}

function Suspend-ExLicChanges {
    <# Saved at once, so a job that dies later cannot lose the pause. #>
    param($Status, [string]$Reason)
    $Status.paused = $true; $Status.pauseReason = $Reason; $Status.pausedUtc = (Get-ExLicNow).ToString('o')
    Save-ExLicStatus $Status
    Write-ExLicAudit -Action 'CircuitBreakerTripped' -Target @{} -Details $Reason
}

function Test-ExLicBreaker {
    <# Derived from the saved user rows: new cloud mailboxes of any content within the window, since the last resume. #>
    param($Settings, $Status, [object[]]$Records)
    if ($Status.paused) { return }
    if ($null -eq $Records) { $Records = @(Get-ExLicUserStates) }
    $since = (Get-ExLicNow).AddHours(-$script:BreakerWindowHours)
    if ($Status.breakerResetUtc -and ([datetime]$Status.breakerResetUtc).ToUniversalTime() -gt $since) { $since = ([datetime]$Status.breakerResetUtc).ToUniversalTime() }
    $count = @($Records | ForEach-Object { Get-ExLicRecentTimes $_.detections $since }).Count
    if ($count -le [int]$Settings.circuitBreakerThreshold) { return }
    Suspend-ExLicChanges $Status "$count new cloud mailboxes appeared within $($script:BreakerWindowHours) hours (threshold $($Settings.circuitBreakerThreshold))."
}

#endregion

function Write-ExLicUserError {
    <# Records an error on one user so the run can continue with the others; global failures stop the run. #>
    param($Record, $ErrorRecord, [string]$During)
    if ("$($ErrorRecord.Exception.Message)" -match 'Token acquisition failed|No managed identity endpoint|engine lock was lost') { throw $ErrorRecord }
    $script:Ctx.UserErrors++
    if ($Record.transient) { Write-Warning "$During failed for $($Record.upn): $($ErrorRecord.Exception.Message)"; return }
    $Record.lastError = "$($During): $($ErrorRecord.Exception.Message)"
    try {
        Save-ExLicUserState $Record
        Write-ExLicAudit -Action 'UserError' -Target $Record -Result 'Failed' -Details $Record.lastError
    } catch { Write-Warning "Could not record the error for $($Record.upn): $($_.Exception.Message)" }
}

#region Additions

function Test-ExLicTemporaryFailure {
    param([object[]]$Reasons)
    $Reasons.Count -gt 0 -and -not @($Reasons | Where-Object { $script:TemporaryReasons -notcontains $_.code }).Count
}

function Set-ExLicDeferred {
    param($Record, [object[]]$Reasons)
    $Record.reasons = @($Reasons); $Record.retryAfterUtc = (Get-ExLicNow).AddMinutes($script:RetryAfterMinutes).ToString('o')
    Save-ExLicUserState $Record
    Write-ExLicAudit -Action 'PreflightDeferred' -Target $Record -Result 'Skipped' -Details (($Reasons.message) -join ' ')
}

function Invoke-ExLicAddBatch {
    param($Settings, $Status, [switch]$Force)
    $now = Get-ExLicNow
    if (-not $Settings.setupCompletedUtc) { Write-Output 'Additions wait for First Setup in the web app.'; return }
    Test-ExLicBreaker -Settings $Settings -Status $Status
    if ($Status.paused) { Write-Output 'Additions are paused by the circuit breaker.'; return }
    if (-not $Force -and -not (Test-ExLicBatchDue -Settings $Settings -NowUtc $now -LastBatchDate $Status.lastBatchDate)) { return }
    $today = Get-ExLicLocalDate -Settings $Settings -NowUtc $now
    if ($Status.addedDate -ne $today) { $Status.addedDate = $today; $Status.addedToday = 0 }
    $allowed = [math]::Min([int]$Settings.batchSize, [int]$Settings.maxPerDay - [int]$Status.addedToday)
    $queued = @()
    if ($allowed -gt 0) {
        $queued = @(Get-ExLicUserStates | Where-Object { $_.state -eq 'Queued' -and (-not $_.retryAfterUtc -or ([datetime]$_.retryAfterUtc).ToUniversalTime() -le $now) } | Sort-Object { $_.queuedUtc })
    }
    $added = 0
    $failures = 0
    foreach ($record in $queued) {
        if ($added -ge $allowed -or (Test-ExLicBudgetSpent 'Add' $now)) { break }
        Update-ExLicLock
        try {
            # Preflight runs again right before the add; the newly added users have not consumed seats yet.
            $check = Invoke-ExLicPreflightCheck -Id $record.id -Settings $Settings -State $record -SeatOffset $added
            if ($check.upn) { $record.upn = $check.upn }
            if (-not $check.passed -and (Test-ExLicTemporaryFailure $check.reasons)) {
                Set-ExLicDeferred -Record $record -Reasons $check.reasons
                if ($check.reasons.code -contains 'NoSeat' -or ++$failures -ge $script:MaxConsecutiveCheckFailures) { break }
                continue
            }
            $failures = 0
            if (-not $check.passed) {
                $before = $record.state
                $record.state = 'Blocked'; $record.reasons = @($check.reasons)
                Add-ExLicPreventedCount -Status $Status -Record $record
                Save-ExLicUserState $record
                Write-ExLicAudit -Action 'PreflightBlocked' -Target $record -Before @{ state = $before } -After @{ state = 'Blocked' } -Details (($check.reasons.message) -join ' ')
                continue
            }
            # Persist the baseline before the change so an interrupted run never loses it.
            Add-ExLicKnownGuid $record $record.baselineExchangeGuid
            Add-ExLicKnownGuid $record $check.exchangeGuid
            $record.baselineExchangeGuid = $check.exchangeGuid
            $record.exchangeGuid = $check.exchangeGuid
            $record.recipientType = $check.recipientType
            $record.classification = ''; $record.detectedGuid = ''; $record.retryAfterUtc = ''
            Save-ExLicUserState $record
            # Count the seat before the change, so a job that dies afterwards cannot exceed the daily maximum.
            $Status.addedToday = [int]$Status.addedToday + 1
            Save-ExLicStatus $Status
            try { Add-ExLicGroupMember -GroupId $Settings.groupId -UserId $record.id }
            catch { $Status.addedToday = [int]$Status.addedToday - 1; Save-ExLicStatus $Status; throw }
            $record.state = 'Added'; $record.addedUtc = (Get-ExLicNow).ToString('o'); $record.reasons = @()
            Save-ExLicUserState $record
            Write-ExLicAudit -Action 'AddedToGroup' -Target $record -After @{ state = 'Added'; baselineExchangeGuid = $check.exchangeGuid; groupId = $Settings.groupId }
            $added++
        } catch {
            Write-ExLicUserError -Record $record -ErrorRecord $_ -During 'Add'
        }
    }
    # Recorded after the batch, so a run that stops early does not lose the day's batch.
    if (-not $Force) { $Status.lastBatchDate = $today }
    Write-Output "Added $added user(s) to the managed group."
}

function Add-ExLicPreventedCount {
    param($Status, $Record)
    $codes = @($Record.reasons | ForEach-Object { $_.code })
    if (-not $Record.countedPrevented -and ($codes | Where-Object { $_ -in 'NoExchangeGuid', 'PreviousMailbox', 'SoftDeletedMailbox', 'NotMailUser' })) {
        $Record.countedPrevented = $true
        $Status.counters.prevented = [int]$Status.counters.prevented + 1
    }
}

#endregion

#region Monitoring

function Invoke-ExLicMonitor {
    <# Phase 1: detect and classify every due member. Nothing destructive happens here. #>
    param($Settings, $Status, [string[]]$OnlyIds)
    $now = Get-ExLicNow
    $members = @(Get-ExLicGroupMembers $Settings.groupId)
    $memberIds = @{}
    foreach ($m in $members) { $memberIds[[string]$m.id] = $m }
    $records = @{}
    foreach ($r in @(Get-ExLicUserStates)) { $records[$r.id] = $r }

    # Members that left the group outside this application. A single missing read can be a delayed
    # Graph response, so two consecutive full runs must agree.
    foreach ($r in @($records.Values)) {
        if ($memberIds[$r.id]) {
            if ($r.missingReads) { $r.missingReads = 0; Save-ExLicUserState $r }
            continue
        }
        if ($OnlyIds -or $r.state -notin 'Added', 'Protected', 'Migrated', 'Duplicate', 'NeedsReview', 'Kept' -or $r.remediationStep -or $r.removedByEngine) { continue }
        $r.missingReads = [int]$r.missingReads + 1
        if ($r.missingReads -lt 2) { Save-ExLicUserState $r; continue }
        $before = $r.state
        $r.state = 'Removed'; $r.missingReads = 0; Save-ExLicUserState $r
        Write-ExLicAudit -Action 'RemovedFromGroupExternally' -Target $r -Before @{ state = $before } -After @{ state = 'Removed' }
    }

    # Longest unchecked first, so a run that ends early continues where it stopped.
    $ordered = @($members | Sort-Object -Stable { $c = $records[[string]$_.id].lastCheckedUtc; if ($c) { ([datetime]$c).ToUniversalTime() } else { [datetime]::MinValue } })
    if (-not $OnlyIds) { $Status.unchecked = 0 }
    for ($i = 0; $i -lt $ordered.Count; $i++) {
        if (Test-ExLicBudgetSpent 'Monitor' $now) {
            $left = $ordered.Count - $i
            if (-not $OnlyIds) { $Status.unchecked = $left }
            Write-Output "Monitoring stopped after $($script:PhaseBudgetMinutes.Monitor) minutes; $left member(s) are left for the next run."
            break
        }
        $m = $ordered[$i]
        try {
            Update-ExLicMember -Member $m -Records $records -Settings $Settings -Status $Status -OnlyIds $OnlyIds -Now $now
        } catch {
            $failed = $records[[string]$m.id] ?? @{ id = [string]$m.id; upn = [string]$m.userPrincipalName; transient = $true }
            Write-ExLicUserError -Record $failed -ErrorRecord $_ -During 'Check'
        }
    }

    Test-ExLicBreaker -Settings $Settings -Status $Status -Records @($records.Values)
}

function Update-ExLicMember {
    <# Detects and classifies one group member. #>
    param($Member, [hashtable]$Records, $Settings, $Status, [string[]]$OnlyIds, [datetime]$Now)
    $record = $Records[[string]$Member.id]
    if ($record -and $Member.userPrincipalName -and $record.upn -ne $Member.userPrincipalName) {
        $record.upn = [string]$Member.userPrincipalName; Save-ExLicUserState $record
    }
    if (-not $record -or $record.state -in 'Queued', 'Blocked', 'Removed', 'Remediated') {
        # A queued user with a saved baseline was added by a run that stopped before recording it.
        $source = if ($record -and $record.state -eq 'Queued' -and $record.baselineExchangeGuid) { 'App' } else { 'Outside' }
        $previous = $record.state
        if (-not $record) { $record = New-ExLicUserRecord -User $Member -State 'Added' -Source $source; $Records[[string]$Member.id] = $record }
        $record.state = 'Added'; $record.source = $source; $record.addedUtc = $Now.ToString('o'); $record.removedByEngine = $false
        $record.classification = ''; $record.detectedGuid = ''
        if ($source -eq 'Outside') {
            $record.reasons = @((New-ExLicReason AddedOutside))
            Write-ExLicAudit -Action 'DetectedOutsideAddition' -Target $record -Before @{ state = $previous } -After @{ state = 'Added'; source = $source }
        } else {
            $record.reasons = @()
            Write-ExLicAudit -Action 'AddedToGroup' -Target $record -Before @{ state = $previous } -After @{ state = 'Added'; recovered = $true }
        }
        Save-ExLicUserState $record
    }
    # A pending or running cleanup is left to the remediation phase.
    if ($record.remediationStep -or ($record.approvedBy -and $record.state -eq 'Duplicate') -or $record.state -eq 'Kept') { return }
    if ($OnlyIds -and $OnlyIds -notcontains $record.id) { return }
    if (-not $OnlyIds -and -not (Test-ExLicUserDue -State $record -Settings $Settings -NowUtc $Now)) { return }
    Update-ExLicLock

    $facts = Get-ExLicUserFacts -Id $record.id -IncludeContent
    if (-not $facts.mailbox.found) {
        # Unknown: Exchange could not be read, so nothing changes and the next run checks again.
        $record.lastError = if ($facts.errors.Count) { $facts.errors -join '; ' } else { 'The user was not found in Exchange Online.' }
        Save-ExLicUserState $record
        return
    }
    $record.lastError = ''
    $record.lastCheckedUtc = (Get-ExLicNow).ToString('o')
    $record.recipientType = [string]$facts.mailbox.recipientType
    $record.exchangeGuid = [string]$facts.mailbox.exchangeGuid
    if (-not $facts.mailbox.hasMailbox -and $facts.mailbox.recipientType -eq 'MailUser') { Add-ExLicKnownGuid $record $facts.mailbox.exchangeGuid }
    $result = Get-ExLicClassification -Facts $facts -BaselineGuid (Get-ExLicKnownGuids $record) -AddedOutside ($record.source -eq 'Outside') -TreatOrgRetentionAsHold $Settings.treatOrgRetentionAsHold
    $before = @{ state = $record.state; classification = $record.classification }

    switch ($result.classification) {
        'NoMailbox' {
            $record.detectedGuid = ''
            if ($record.state -in 'Duplicate', 'NeedsReview') {
                $record.state = 'Added'; $record.classification = ''; $record.reasons = @()
                Write-ExLicAudit -Action 'MailboxNoLongerPresent' -Target $record -Before $before -After @{ state = 'Added' }
            }
            if ($record.state -eq 'Added' -and $record.addedUtc -and $facts.errors.Count -eq 0 -and
                (Test-ExLicExpectedMailUser -Mailbox $facts.mailbox -Record $record) -and
                ($Now - ([datetime]$record.addedUtc).ToUniversalTime()).TotalHours -ge [double]$Settings.observationHours) {
                $record.state = 'Protected'; $record.protectedUtc = $Now.ToString('o'); $record.reasons = @()
                Write-ExLicAudit -Action 'Protected' -Target $record -Before $before -After @{ state = 'Protected' }
            }
        }
        'Migrated' {
            if ($record.state -ne 'Migrated') {
                $record.state = 'Migrated'; $record.classification = 'Migrated'; $record.reasons = @($result.reasons)
                Write-ExLicAudit -Action 'ClassifiedMigrated' -Target $record -Before $before -After @{ state = 'Migrated'; exchangeGuid = $record.exchangeGuid } -Details ($result.reasons.message -join ' ')
            }
        }
        default {
            $record.evidence = New-ExLicEvidence -Facts $facts -Record $record
            $record.reasons = @($result.reasons)
            $isNew = $record.classification -ne $result.classification
            # A new cloud mailbox, whatever its content, counts toward the circuit breaker.
            $guid = [string]$facts.mailbox.exchangeGuid
            $newMailbox = if ($record.detectedGuid) { $record.detectedGuid -ne $guid } else { $record.classification -notin 'Duplicate', 'Uncertain' }
            if ($newMailbox) {
                $record.detectedUtc = $Now.ToString('o')
                $record.detections = @(Get-ExLicRecentTimes $record.detections $Now.AddHours(-2 * $script:BreakerWindowHours)) + $record.detectedUtc
            }
            $record.detectedGuid = $guid
            $record.classification = $result.classification
            $other = Get-ExLicOtherSourceReason -Sources $facts.sources -Settings $Settings
            if ($other) { $record.reasons += $other }
            if ($result.classification -eq 'Duplicate' -and -not $other) {
                if ($Settings.mode -eq 'ApprovalRequired') {
                    $record.state = 'NeedsReview'; $record.reasons += New-ExLicReason ApprovalRequired
                } else {
                    $record.state = 'Duplicate'
                }
            } else {
                $record.state = 'NeedsReview'
            }
            if ($isNew) {
                Write-ExLicAudit -Action "Classified$($result.classification)" -Target $record -Before $before -After @{ state = $record.state; evidence = $record.evidence } -Details ($result.reasons.message -join ' ')
            }
            # Saved before the breaker runs, so the detection survives a job that dies here.
            Save-ExLicUserState $record
            if ($newMailbox) { Test-ExLicBreaker -Settings $Settings -Status $Status -Records @($Records.Values) }
        }
    }
    Save-ExLicUserState $record
}

function New-ExLicEvidence {
    param($Facts, $Record)
    $mbx = $Facts.mailbox
    [ordered]@{
        capturedUtc    = (Get-ExLicNow).ToString('o')
        baselineGuid   = [string]$Record.baselineExchangeGuid
        currentGuid    = [string]$mbx.exchangeGuid
        itemCount      = $Facts.content.totalItems
        userItems      = $Facts.content.userItems
        size           = $Facts.content.totalSize
        folders        = @($Facts.content.folders)
        holds          = @(Get-ExLicHolds -Mailbox $mbx -OrgHolds $Facts.orgHolds)
        softDeleted    = @($mbx.softDeletedMailboxes | Where-Object { $_ })
        licenseSources = @($Facts.sources | ForEach-Object { Format-ExLicSource $_ })
        migration      = $Facts.migration
        errors         = @($Facts.errors)
    }
}

#endregion

#region Remediation

function Set-ExLicNeedsReview {
    param($Record, $Reason)
    $before = @{ state = $Record.state; step = $Record.remediationStep }
    $Record.state = 'NeedsReview'; $Record.reasons = @($Reason); $Record.remediationStep = ''; Clear-ExLicApproval $Record
    Save-ExLicUserState $Record
    Write-ExLicAudit -Action 'RemediationStopped' -Target $Record -Result 'Skipped' -Before $before -After @{ state = 'NeedsReview' } -Details $Reason.message
}

function Get-ExLicOtherSourceReason {
    <# With a second Exchange plan the mailbox would survive the group removal, so nothing is changed. #>
    param([object[]]$Sources, $Settings)
    $other = @($Sources | Where-Object { $_ -and $_.groupId -ne $Settings.groupId })
    if ($other.Count) { New-ExLicReason OtherExchangeSource @(($other | ForEach-Object { Format-ExLicSource $_ }) -join ', ') }
}

function Test-ExLicRemediationSafety {
    <# Re-checked immediately before every destructive step. Approval never overrides a hold or a migration. #>
    param($Facts, $Record, $Settings)
    if ($Facts.errors.Count) { return New-ExLicReason CheckFailed @($Facts.errors -join '; ') }
    # Once evidence is recorded, only that mailbox may be removed or cleared.
    $reviewed = if ($Record.remediationStep -and $Record.remediationStep -ne 'Evidence') { [string]$Record.evidence.currentGuid }
    $expected = if ($Record.approval) { [string]$Record.approval.mailboxGuid } elseif ($reviewed) { $reviewed } else { [string]$Facts.mailbox.exchangeGuid }
    $others = @(Get-ExLicOtherMailboxes -Mailbox $Facts.mailbox -Expected $expected)
    if ($others.Count) { return New-ExLicReason OtherPreviousMailbox @($others -join ', ') }
    if (-not $Facts.mailbox.hasMailbox) { return $null }
    if ($reviewed -and [string]$Facts.mailbox.exchangeGuid -ne $reviewed) { return New-ExLicReason EvidenceChanged @('a different mailbox GUID') }
    $result = Get-ExLicClassification -Facts $Facts -BaselineGuid (Get-ExLicKnownGuids $Record) -AddedOutside ($Record.source -eq 'Outside') -TreatOrgRetentionAsHold $Settings.treatOrgRetentionAsHold
    if ($result.classification -eq 'Migrated') { return $result.reasons[0] }
    $hold = @($result.reasons | Where-Object { $_.code -eq 'Hold' })
    if ($hold.Count) { return $hold[0] }
    $other = Get-ExLicOtherSourceReason -Sources $Facts.sources -Settings $Settings
    if ($other) { return $other }
    if (-not $Record.approvedBy) {
        if ($result.classification -ne 'Duplicate') { return $result.reasons[0] }
        return $null
    }
    # An approval covers only what the Admin saw.
    $seen = $Record.approval
    if (-not $seen) { return New-ExLicReason ApprovalExpired }
    if ([string]$Facts.mailbox.exchangeGuid -ne $seen.mailboxGuid) { return New-ExLicReason EvidenceChanged @('a different mailbox GUID') }
    if (-not $Facts.content -or [int]$Facts.content.userItems -gt [int]$seen.userItems) {
        return New-ExLicReason EvidenceChanged @("user items: $($Facts.content.userItems), reviewed: $($seen.userItems)")
    }
    $null
}

function Test-ExLicWaitingMailbox {
    <# The mailbox can stay live for hours while the license is removed, so every check runs again until it is gone. #>
    param($Record, $Settings)
    $facts = Get-ExLicUserFacts -Id $Record.id -IncludeContent -Fresh
    if ($facts.errors.Count) { return $false }
    # A user deleted from Entra continues to the step logic, which sends it to review.
    if ($facts.user -and -not $facts.mailbox.found) { return $false }
    if (-not $facts.mailbox.hasMailbox) { return $true }
    $problem = Test-ExLicRemediationSafety -Facts $facts -Record $Record -Settings $Settings
    if (-not $problem) { return $true }
    $Record.evidence = New-ExLicEvidence -Facts $facts -Record $Record
    Set-ExLicNeedsReview $Record $problem
    $false
}

function Invoke-ExLicRemediationStep {
    <# Runs one step. Returns $true to continue with the next step, $false to wait for a later run. #>
    param($Record, $Settings, $Status)
    $step = $Record.remediationStep
    if ($step -in 'VerifyNoOtherPlan', 'Delicensing', 'WaitForMailUser' -and -not (Test-ExLicWaitingMailbox -Record $Record -Settings $Settings)) { return $false }
    switch ($step) {
        'Evidence' {
            $facts = Get-ExLicUserFacts -Id $Record.id -IncludeContent -Fresh
            if ($facts.user -and -not $facts.mailbox.found) { return $false }
            $problem = Test-ExLicRemediationSafety -Facts $facts -Record $Record -Settings $Settings
            if ($problem) { Set-ExLicNeedsReview $Record $problem; return $false }
            if ($facts.mailbox.hasMailbox) { $Record.evidence = New-ExLicEvidence -Facts $facts -Record $Record }
            $Record.remediationStep = 'RemoveFromGroup'
            Save-ExLicUserState $Record
            Write-ExLicAudit -Action 'EvidenceRecorded' -Target $Record -After $Record.evidence
        }
        'RemoveFromGroup' {
            $facts = Get-ExLicUserFacts -Id $Record.id -IncludeContent -Fresh
            if ($facts.user -and -not $facts.mailbox.found) { return $false }
            $problem = Test-ExLicRemediationSafety -Facts $facts -Record $Record -Settings $Settings
            if ($problem) { Set-ExLicNeedsReview $Record $problem; return $false }
            Remove-ExLicGroupMember -GroupId $Settings.groupId -UserId $Record.id
            $Record.removedByEngine = $true
            $Record.remediationStep = 'VerifyNoOtherPlan'
            Save-ExLicUserState $Record
            Write-ExLicAudit -Action 'RemovedFromGroup' -Target $Record -Before @{ member = $true } -After @{ member = $false }
        }
        'VerifyNoOtherPlan' {
            $user = Get-ExLicDirectoryUser -Id $Record.id
            if (-not $user) { Set-ExLicNeedsReview $Record (New-ExLicReason NotFound); return $false }
            $sources = @(Get-ExLicExchangeSources -User $user -Skus (Get-ExLicSkus))
            $other = Get-ExLicOtherSourceReason -Sources $sources -Settings $Settings
            if ($other) { Set-ExLicNeedsReview $Record $other; return $false }
            if ($sources.Count) { return $false }
            $Record.remediationStep = 'Delicensing'
            Save-ExLicUserState $Record
        }
        'Delicensing' {
            if ((Get-ExLicOrgConfig).delayedDelicensing) {
                if (Get-ExLicPendingDelicense -ObjectId $Record.id) {
                    if (-not $Record.expedited) {
                        Start-ExLicExpediteDelicensing -ObjectId $Record.id
                        $Record.expedited = $true
                        Save-ExLicUserState $Record
                        Write-ExLicAudit -Action 'ExpeditedDelicensing' -Target $Record
                    }
                    return $false
                }
            }
            $Record.remediationStep = 'WaitForMailUser'
            Save-ExLicUserState $Record
        }
        'WaitForMailUser' {
            $mbx = Get-ExLicMailboxState -ObjectId $Record.id
            if (-not $mbx.found -or $mbx.hasMailbox) { return $false }
            if (@($mbx.softDeletedHolds).Count) { Set-ExLicNeedsReview $Record (New-ExLicReason Hold @($mbx.softDeletedHolds -join ', ')); return $false }
            $Record.remediationStep = 'ClearPreviousInfo'
            Save-ExLicUserState $Record
        }
        'ClearPreviousInfo' {
            $mbx = Get-ExLicMailboxState -ObjectId $Record.id
            if (-not $mbx.found) { return $false }
            if ($mbx.hasMailbox) { $Record.remediationStep = 'WaitForMailUser'; Save-ExLicUserState $Record; return $false }
            if (@($mbx.softDeletedHolds).Count) { Set-ExLicNeedsReview $Record (New-ExLicReason Hold @($mbx.softDeletedHolds -join ', ')); return $false }
            if (-not $Record.evidence.currentGuid) { Set-ExLicNeedsReview $Record (New-ExLicReason CheckFailed @('there is no recorded evidence for this cleanup')); return $false }
            $others = @(Get-ExLicOtherMailboxes -Mailbox $mbx -Expected ([string]$Record.evidence.currentGuid))
            if ($others.Count) { Set-ExLicNeedsReview $Record (New-ExLicReason OtherPreviousMailbox @($others -join ', ')); return $false }
            $migration = Get-ExLicMigration -Identity $mbx.identity -Addresses (@($Record.upn) + @($mbx.addresses)) -Guids (@(Get-ExLicKnownGuids $Record) + $Record.evidence.currentGuid) -Fresh
            if ($migration) { Set-ExLicNeedsReview $Record (New-ExLicReason MigrationExists); return $false }
            if (($mbx.previousType -and $mbx.previousType -ne 'None') -or $mbx.softDeleted) {
                Clear-ExLicPreviousMailbox -ObjectId $Record.id
                Write-ExLicAudit -Action 'ClearedPreviousMailboxInfo' -Target $Record -Before @{ previousType = $mbx.previousType } -After @{ previousType = 'None' }
            }
            $Record.remediationStep = 'Verify'
            Save-ExLicUserState $Record
        }
        'Verify' {
            $mbx = Get-ExLicMailboxState -ObjectId $Record.id
            if (-not $mbx.found -or $mbx.hasMailbox -or ($mbx.previousType -and $mbx.previousType -ne 'None')) { return $false }
            # Without a recorded baseline, the user returns to MailUser, or to User when no Exchange attributes are synced.
            $restored = if (Test-ExLicGuid $Record.baselineExchangeGuid) { Test-ExLicExpectedMailUser -Mailbox $mbx -Record $Record }
            else { $mbx.recipientType -in 'MailUser', 'User' -and [string]$mbx.exchangeGuid -ne [string]$Record.evidence.currentGuid }
            if (-not $restored) { return $false }
            $Record.remediationStep = ''; $Record.state = 'Remediated'; $Record.blockReadd = $true; Clear-ExLicApproval $Record
            $Record.remediatedUtc = (Get-ExLicNow).ToString('o'); $Record.exchangeGuid = $mbx.exchangeGuid; $Record.recipientType = $mbx.recipientType
            $Record.reasons = @((New-ExLicReason BlockedAfterRemediation))
            Save-ExLicUserState $Record
            $Status.counters.remediated = [int]$Status.counters.remediated + 1
            Write-ExLicAudit -Action 'Remediated' -Target $Record -Before $Record.evidence -After @{ recipientType = $mbx.recipientType; exchangeGuid = $mbx.exchangeGuid }
            return $false
        }
        default { Set-ExLicNeedsReview $Record (New-ExLicReason CheckFailed @("unknown step $step")); return $false }
    }
    $true
}

function Invoke-ExLicRemediation {
    <# Phase 2: start or resume the state machine for duplicates and approved deletions. #>
    param($Settings, $Status)
    if (-not $Settings.setupCompletedUtc) { return }
    $all = @(Get-ExLicUserStates)
    Test-ExLicBreaker -Settings $Settings -Status $Status -Records $all
    $records = @($all | Where-Object { $_.remediationStep -or $_.state -eq 'Duplicate' })
    $started = Get-ExLicNow
    foreach ($record in $records) {
        if (Test-ExLicBudgetSpent 'Remediate' $started) { Write-Output 'Cleanup continues in the next run.'; break }
        $approved = [bool]$record.approvedBy
        if ($approved -and $record.remediationStep -in $null, '', 'Evidence', 'RemoveFromGroup') {
            $approvedUtc = $record.approval.approvedUtc
            if (-not $approvedUtc -or ((Get-ExLicNow) - ([datetime]$approvedUtc).ToUniversalTime()).TotalHours -gt $script:ApprovalLifetimeHours) {
                Set-ExLicNeedsReview $record (New-ExLicReason ApprovalExpired)
                continue
            }
        }
        if (-not $approved -and ($Settings.mode -ne 'Auto' -or $Status.paused)) { continue }
        if (-not $approved -and -not $record.remediationStep) {
            # Caps on automatic deletions; the rest of a backlog waits for a later run.
            $today = @(Get-ExLicRecentTimes $Status.deletions (Get-ExLicNow).AddHours(-24))
            if ($script:Ctx.RunDeletions -ge $script:MaxDeletionsPerRun -or $today.Count -ge $script:MaxDeletionsPerDay) { continue }
            $Status.deletions = @($today) + (Get-ExLicNow).ToString('o')
            $script:Ctx.RunDeletions++
            Save-ExLicStatus $Status
        }
        Update-ExLicLock
        try {
            $current = Get-ExLicDirectoryUser -Id $record.id
            if ($current) { $record.upn = [string]$current.userPrincipalName }
            if (-not $record.remediationStep) {
                $record.remediationStep = 'Evidence'; $record.state = 'Remediating'
                $record.remediationStartedUtc = (Get-ExLicNow).ToString('o'); $record.expedited = $false
                Save-ExLicUserState $record
                Write-ExLicAudit -Action 'RemediationStarted' -Target $record -After @{ approvedBy = $record.approvedBy; mode = $Settings.mode }
            }
            $elapsed = ((Get-ExLicNow) - ([datetime]$record.remediationStartedUtc).ToUniversalTime()).TotalHours
            if ($elapsed -gt [double]$Settings.remediationTimeoutHours) {
                Set-ExLicNeedsReview $record (New-ExLicReason RemediationTimeout @($record.remediationStep))
                continue
            }
            while (Invoke-ExLicRemediationStep -Record $record -Settings $Settings -Status $Status) { Update-ExLicLock }
        } catch {
            Write-ExLicAudit -Action 'RemediationError' -Target $record -Result 'Failed' -Details "$($record.remediationStep): $($_.Exception.Message)"
            Write-Warning "Remediation of $($record.upn) failed at $($record.remediationStep): $($_.Exception.Message)"
            if ("$($_.Exception.Message)" -match 'Token acquisition failed|engine lock was lost') { throw }
            $script:Ctx.UserErrors++
        }
    }
}

#endregion

#region Requests from the web app

function Set-ExLicWebSettings {
    <# Validates what the web app sent and saves it, with the completion of First Setup, in one write. #>
    param($Changes, $Settings, $Status, [hashtable]$Completion = @{})
    $new = [ordered]@{}
    foreach ($k in $Settings.Keys) { $new[$k] = $Settings[$k] }
    foreach ($k in 'mode', 'batchSize', 'maxPerDay', 'addSchedule', 'protectedIntervalHours', 'observationHours', 'circuitBreakerThreshold', 'treatOrgRetentionAsHold', 'remediationTimeoutHours', 'theme', 'language') {
        if ($Changes.Keys -contains $k) { $new[$k] = $Changes[$k] }
    }
    foreach ($k in $Completion.Keys) { $new[$k] = $Completion[$k] }
    $invalid = Test-ExLicSettings $new
    if ($invalid.Count) { throw "Invalid settings: $($invalid -join ', ')" }
    $autoStarts = $new.mode -eq 'Auto' -and ($Settings.mode -ne 'Auto' -or $Completion.Count)
    Save-ExLicSettings $new
    foreach ($k in @($new.Keys)) { $Settings[$k] = $new[$k] }
    if ($autoStarts -and -not $Status.paused) {
        # Switching to Auto must not silently delete a backlog larger than the breaker allows.
        $backlog = @(Get-ExLicUserStates | Where-Object { $_.classification -eq 'Duplicate' -and $_.state -in 'Duplicate', 'NeedsReview' -and -not $_.approvedBy })
        if ($backlog.Count -gt [int]$new.circuitBreakerThreshold) {
            Suspend-ExLicChanges $Status "$($backlog.Count) duplicate mailboxes were waiting when the mode changed to Auto. Review them, then resume to delete them."
        }
    }
}

function Test-ExLicReviewable {
    <# A duplicate that nobody approved yet can be decided by an Admin in every mode, ReportOnly included. #>
    param($Record)
    [bool]($Record -and ($Record.state -eq 'NeedsReview' -or ($Record.state -eq 'Duplicate' -and -not $Record.approvedBy)))
}

function Invoke-ExLicRequest {
    param($Request, $Settings, $Status)
    $p = $Request.payload
    $actor = @{ Actor = [string]$Request.requestedBy; ActorType = 'user' }
    $adminOnly = @('Approve', 'Reject', 'Reopen', 'Settings', 'Resume', 'CompleteSetup')
    if ($Request.type -in $adminOnly -and ($Request.requestedByRole -ne 'Admin' -or -not (Test-ExLicAppAdmin -UserId $Request.requestedById -Settings $Settings))) { throw 'Only an Admin can perform this action.' }
    if ($Request.requestedByRole -notin 'Admin', 'Operator') { throw 'The requester has no permission for this action.' }
    if ($Request.type -in 'Queue', 'Approve' -and -not $Settings.setupCompletedUtc) { throw 'An Admin must complete First Setup in the web app first.' }

    switch ($Request.type) {
        'Preflight' {
            $items = @()
            $offset = 0
            foreach ($id in @($p.ids)) {
                Update-ExLicLock
                $state = Get-ExLicUserState $id
                $check = Invoke-ExLicPreflightCheck -Id $id -Settings $Settings -State $state -SeatOffset $offset
                if ($check.passed) { $offset++ }
                $items += $check
                # A failed user is marked Blocked so it shows up with its reason; users already in the rollout keep their state.
                if (-not $check.passed -and -not (Test-ExLicTemporaryFailure $check.reasons) -and $check.upn -and (-not $state -or $state.state -in 'Queued', 'Blocked', 'Removed')) {
                    if (-not $state) { $state = New-ExLicUserRecord -User ([pscustomobject]@{ id = $check.id; userPrincipalName = $check.upn; displayName = $check.displayName }) -State 'Blocked' }
                    $before = $state.state
                    $state.state = 'Blocked'; $state.reasons = @($check.reasons); $state.exchangeGuid = $check.exchangeGuid; $state.recipientType = $check.recipientType
                    Add-ExLicPreventedCount -Status $Status -Record $state
                    Save-ExLicUserState $state
                    Write-ExLicAudit -Action 'PreflightBlocked' -Target $state -Before @{ state = $before } -After @{ state = 'Blocked' } -Details ($check.reasons.message -join ' ') @actor
                } elseif ($check.passed -and $state.state -eq 'Blocked') {
                    $state.state = 'Removed'; $state.reasons = @()
                    Save-ExLicUserState $state
                }
            }
            Write-ExLicAudit -Action 'PreflightPreview' -Target @{} -Details "$($items.Count) user(s), $(@($items | Where-Object passed).Count) passed" @actor
            return @{ items = $items }
        }
        'Queue' {
            $queued = 0; $skipped = @()
            foreach ($id in @($p.ids)) {
                $record = Get-ExLicUserState $id
                if ($record -and ($record.blockReadd -or $record.state -notin 'Blocked', 'Removed', 'Queued')) { $skipped += $record.upn; continue }
                if (-not $record) {
                    $user = Get-ExLicDirectoryUser -Id $id
                    if (-not $user) { $skipped += $id; continue }
                    $record = New-ExLicUserRecord -User $user -State 'Queued'
                }
                $before = $record.state
                $record.state = 'Queued'; $record.source = 'App'; $record.queuedUtc = (Get-ExLicNow).ToString('o'); $record.reasons = @(); $record.retryAfterUtc = ''
                Add-ExLicKnownGuid $record $record.baselineExchangeGuid
                $record.baselineExchangeGuid = ''; $record.removedByEngine = $false; $record.remediationStartedUtc = ''
                Clear-ExLicApproval $record
                Save-ExLicUserState $record
                Write-ExLicAudit -Action 'Queued' -Target $record -Before @{ state = $before } -After @{ state = 'Queued' } @actor
                $queued++
            }
            return @{ queued = $queued; skipped = $skipped }
        }
        'Dequeue' {
            foreach ($id in @($p.ids)) {
                $record = Get-ExLicUserState $id
                if (-not $record -or $record.state -notin 'Queued', 'Blocked') { continue }
                $before = $record.state
                $record.state = 'Removed'; Save-ExLicUserState $record
                Write-ExLicAudit -Action 'Dequeued' -Target $record -Before @{ state = $before } -After @{ state = 'Removed' } @actor
            }
            return @{ ok = $true }
        }
        'ClearBlock' {
            foreach ($id in @($p.ids)) {
                $record = Get-ExLicUserState $id
                if (-not $record -or $record.state -notin 'Remediated', 'Blocked') { continue }
                $before = @{ state = $record.state; blockReadd = $record.blockReadd }
                $record.blockReadd = $false; $record.state = 'Removed'; $record.reasons = @(); $record.classification = ''
                Clear-ExLicApproval $record
                Save-ExLicUserState $record
                Write-ExLicAudit -Action 'BlockCleared' -Target $record -Before $before -After @{ state = 'Removed'; blockReadd = $false } @actor
            }
            return @{ ok = $true }
        }
        'Recheck' {
            Invoke-ExLicMonitor -Settings $Settings -Status $Status -OnlyIds @($p.ids)
            return @{ ok = $true }
        }
        'Approve' {
            $record = Get-ExLicUserState $p.id
            if (-not (Test-ExLicReviewable $record)) { throw 'The user is not waiting for review.' }
            if (-not (Test-ExLicGuid $p.mailboxGuid)) { throw 'The approval does not include the reviewed evidence. Recheck the user, reload the page and approve again.' }
            $facts = Get-ExLicUserFacts -Id $record.id -IncludeContent -Fresh
            if ($facts.user -and -not $facts.mailbox.found) { throw 'Exchange Online could not be read for this user. Try again later.' }
            if ($facts.user) { $record.upn = [string]$facts.user.userPrincipalName }
            if ([string]$p.confirmUpn -ne $record.upn) { Save-ExLicUserState $record; throw 'The typed user principal name does not match.' }
            $before = $record.state
            $record.approvedBy = [string]$Request.requestedBy
            $record.approval = @{ mailboxGuid = [string]$p.mailboxGuid; userItems = [int]$p.userItems; capturedUtc = [string]$p.capturedUtc; approvedUtc = (Get-ExLicNow).ToString('o') }
            $problem = Test-ExLicRemediationSafety -Facts $facts -Record $record -Settings $Settings
            if ($problem) {
                $record.approvedBy = ''; $record.approval = $null
                if ($problem.code -eq 'EvidenceChanged') {
                    # Show the Admin what the mailbox looks like now.
                    $record.evidence = New-ExLicEvidence -Facts $facts -Record $record
                    $record.reasons = @($problem)
                    Save-ExLicUserState $record
                }
                Write-ExLicAudit -Action 'ApprovalRefused' -Target $record -Result 'Denied' -Details $problem.message @actor
                throw "Deletion refused: $($problem.message)"
            }
            if ($facts.mailbox.hasMailbox) {
                $record.state = 'Duplicate'
            } elseif ($record.removedByEngine) {
                # Finish an interrupted cleanup of a mailbox that is already disconnected.
                $record.state = 'Remediating'; $record.remediationStep = 'VerifyNoOtherPlan'
                $record.remediationStartedUtc = (Get-ExLicNow).ToString('o')
            } else {
                throw 'There is no cloud mailbox to delete.'
            }
            Save-ExLicUserState $record
            Write-ExLicAudit -Action 'DeletionApproved' -Target $record -Before @{ state = $before } -After @{ state = $record.state } -Details "Confirmed by typing $($p.confirmUpn)" @actor
            return @{ ok = $true }
        }
        'Reject' {
            $record = Get-ExLicUserState $p.id
            if (-not (Test-ExLicReviewable $record)) { throw 'The user is not waiting for review.' }
            $before = $record.state
            $record.state = 'Kept'; $record.approvedBy = ''
            Save-ExLicUserState $record
            Write-ExLicAudit -Action 'MailboxKept' -Target $record -Before @{ state = $before } -After @{ state = 'Kept' } -Details ([string]$p.note) @actor
            return @{ ok = $true }
        }
        'Reopen' {
            # The next monitoring run refreshes the evidence and reasons.
            $record = Get-ExLicUserState $p.id
            if (-not $record -or $record.state -ne 'Kept') { throw 'The mailbox is not marked as kept.' }
            $record.state = 'NeedsReview'
            Save-ExLicUserState $record
            Write-ExLicAudit -Action 'ReturnedToReview' -Target $record -Before @{ state = 'Kept' } -After @{ state = 'NeedsReview' } @actor
            return @{ ok = $true }
        }
        'Settings' {
            Set-ExLicWebSettings -Changes $p -Settings $Settings -Status $Status
            Write-ExLicAudit -Action 'SettingsChanged' -Target @{} -Before $p.previous -After $p @actor
            return @{ ok = $true }
        }
        'CompleteSetup' {
            if ($Settings.setupCompletedUtc) { throw 'First Setup is already completed.' }
            $completion = @{ setupCompletedUtc = (Get-ExLicNow).ToString('o'); setupCompletedBy = [string]$Request.requestedBy }
            Set-ExLicWebSettings -Changes $p -Settings $Settings -Status $Status -Completion $completion
            Write-ExLicAudit -Action 'SetupCompleted' -Target @{} -After $p @actor
            return @{ ok = $true }
        }
        'Resume' {
            $before = @{ paused = $Status.paused; reason = $Status.pauseReason }
            $Status.paused = $false; $Status.pauseReason = ''
            $Status.breakerResetUtc = (Get-ExLicNow).ToString('o')
            Save-ExLicStatus $Status
            Write-ExLicAudit -Action 'CircuitBreakerReset' -Target @{} -Before $before -After @{ paused = $false } @actor
            return @{ ok = $true }
        }
        default { throw "Unknown request type $($Request.type)." }
    }
}

function Save-ExLicRequest {
    param([string]$RowKey, $Request)
    $null = Set-ExLicEntity 'requests' (ConvertTo-ExLicRow 'req' $RowKey $Request @{ status = $Request.status })
}

function Save-ExLicRequestResult {
    <# A large preflight result does not fit in one table entity, so its items are stored in separate rows. #>
    param([string]$RowKey, $Request)
    if ($Request.result -is [System.Collections.IDictionary] -and $Request.result.Contains('items')) {
        $items = @($Request.result.items)
        $chunks = [math]::Ceiling($items.Count / $script:ResultRowSize)
        for ($i = 0; $i -lt $chunks; $i++) {
            $part = @($items | Select-Object -Skip ($i * $script:ResultRowSize) -First $script:ResultRowSize)
            $null = Set-ExLicEntity 'requests' (ConvertTo-ExLicRow 'res' "$RowKey-$i" @{ items = $part })
        }
        $Request.result = @{ itemChunks = [int]$chunks }
    }
    Save-ExLicRequest -RowKey $RowKey -Request $Request
}

function Invoke-ExLicPendingRequests {
    param($Settings, $Status)
    $rows = @(Get-ExLicEntities 'requests' "PartitionKey eq 'req' and status eq 'Pending'" | Where-Object { -not $script:Ctx.SeenRequests[$_.RowKey] })
    foreach ($row in ($rows | Sort-Object { $_.RowKey })) {
        $script:Ctx.SeenRequests[$row.RowKey] = $true
        $request = ConvertFrom-ExLicRow $row
        Update-ExLicLock
        # Counted before processing, so a job that dies partway cannot repeat a request forever.
        $request.attempts = [int]$request.attempts + 1
        try {
            if ($request.attempts -gt $script:MaxRequestAttempts) { throw "The request did not complete after $($script:MaxRequestAttempts) attempts." }
            Save-ExLicRequest -RowKey $row.RowKey -Request $request
            $result = Invoke-ExLicRequest -Request $request -Settings $Settings -Status $Status
            $outcome = 'Done'
        } catch {
            $result = @{ error = $_.Exception.Message }
            $outcome = 'Failed'
            Write-ExLicAudit -Action "Request$($request.type)" -Target @{ id = $request.payload.id } -Result 'Failed' -Details $_.Exception.Message -Actor ([string]$request.requestedBy) -ActorType 'user'
        }
        $request.status = $outcome
        $request.completedUtc = (Get-ExLicNow).ToString('o')
        $request.result = $result
        $request.runId = $script:Ctx.RunId
        try { Save-ExLicRequestResult -RowKey $row.RowKey -Request $request }
        catch {
            Write-Warning "The result of request $($row.RowKey) could not be saved: $($_.Exception.Message)"
            $request.status = 'Failed'; $request.result = @{ error = "The result could not be saved: $($_.Exception.Message)" }
            try { Save-ExLicRequest -RowKey $row.RowKey -Request $request }
            catch { Write-Warning "Request $($row.RowKey) stays pending: $($_.Exception.Message)" }
        }
    }
    $rows.Count
}

#endregion

#region Status

function Update-ExLicStatus {
    param($Settings, $Status, [string]$Action, [string]$Outcome, [string]$ErrorText)
    $now = Get-ExLicNow
    $records = @(Get-ExLicUserStates)
    $counts = @{}
    foreach ($r in $records) { $counts[$r.state] = 1 + [int]$counts[$r.state] }
    $alerts = @()
    if ($Status.paused) { $alerts += @{ severity = 'error'; code = 'Paused'; args = @($Status.pauseReason) } }
    if ($counts['NeedsReview']) { $alerts += @{ severity = 'warning'; code = 'NeedsReview'; args = @([string]$counts['NeedsReview']) } }
    $reported = if ($Settings.mode -eq 'Auto') { 0 } else { @($records | Where-Object { $_.state -eq 'Duplicate' -and -not $_.approvedBy }).Count }
    if ($reported) { $alerts += @{ severity = 'warning'; code = 'DuplicatesFound'; args = @([string]$reported) } }
    if ($Status.unchecked) { $alerts += @{ severity = 'warning'; code = 'Unchecked'; args = @([string]$Status.unchecked) } }
    $outside = @($records | Where-Object { $_.source -eq 'Outside' -and $_.state -eq 'Added' }).Count
    if ($outside) { $alerts += @{ severity = 'warning'; code = 'AddedOutside'; args = @([string]$outside) } }
    if ($Outcome -eq 'Failed') { $alerts += @{ severity = 'error'; code = 'RunFailed'; args = @($ErrorText) } }
    if ($Outcome -eq 'PartialSuccess') { $alerts += @{ severity = 'warning'; code = 'UserErrors'; args = @([string]$script:Ctx.UserErrors) } }
    $interval = [int]$Settings.monitorIntervalMinutes
    $next = $now.Date.AddHours($now.Hour).AddMinutes([math]::Floor($now.Minute / $interval + 1) * $interval)
    $Status.counts = $counts
    $Status.alerts = $alerts
    $Status.lastRunUtc = $now.ToString('o')
    $Status.lastRunAction = $Action
    $Status.lastRunResult = $Outcome
    $Status.nextRunUtc = $next.ToString('o')
    Save-ExLicStatus $Status
    # Read by the Azure Monitor alerts through Log Analytics.
    Write-Verbose "STATUS $([ordered]@{ paused = [bool]$Status.paused; needsReview = [int]$counts['NeedsReview'] + $reported; result = $Outcome } | ConvertTo-Json -Compress)" -Verbose
    $day = $now.ToString('yyyy-MM-dd')
    $metrics = @{
        date = $day
        added = @($records | Where-Object { $_.addedUtc }).Count
        protected = [int]$counts['Protected']
        blocked = [int]$counts['Blocked']
        needsReview = [int]$counts['NeedsReview']
        remediated = [int]$Status.counters.remediated
        prevented = [int]$Status.counters.prevented
    }
    $null = Set-ExLicEntity 'metrics' (ConvertTo-ExLicRow 'metrics' $day $metrics)
}

#endregion

function Invoke-ExLicRun {
    <# One engine run. Every action first handles pending web requests. #>
    param([ValidateSet('Scheduled', 'ProcessRequests', 'Preflight', 'AddBatch', 'Monitor', 'Remediate')][string]$Action = 'Scheduled')
    if (-not (Enter-ExLicLock)) { Write-Warning 'Another run holds the lock; nothing was done.'; return }
    $script:Ctx.RunDeletions = 0
    $script:Ctx.UserErrors = 0
    $script:Ctx.SeenRequests = @{}
    $settings = $null; $status = $null
    try {
        $settings = Get-ExLicSettings
        $status = Get-ExLicStatus
        $handled = Invoke-ExLicPendingRequests -Settings $settings -Status $status
        Write-Output "Processed $handled request(s)."
        switch ($Action) {
            'Scheduled' {
                Invoke-ExLicMonitor -Settings $settings -Status $status
                Invoke-ExLicRemediation -Settings $settings -Status $status
                Invoke-ExLicAddBatch -Settings $settings -Status $status
            }
            'Monitor' { Invoke-ExLicMonitor -Settings $settings -Status $status; Invoke-ExLicRemediation -Settings $settings -Status $status }
            'Remediate' { Invoke-ExLicRemediation -Settings $settings -Status $status }
            'AddBatch' { Invoke-ExLicAddBatch -Settings $settings -Status $status -Force }
            'ProcessRequests' { Invoke-ExLicRemediation -Settings $settings -Status $status }
            'Preflight' {
                $ids = @(Get-ExLicUserStates | Where-Object { $_.state -eq 'Queued' } | ForEach-Object { $_.id })
                foreach ($id in $ids) {
                    $record = Get-ExLicUserState $id
                    $check = Invoke-ExLicPreflightCheck -Id $id -Settings $settings -State $record
                    if (-not $check.passed -and (Test-ExLicTemporaryFailure $check.reasons)) {
                        Set-ExLicDeferred -Record $record -Reasons $check.reasons
                    } elseif (-not $check.passed) {
                        $record.state = 'Blocked'; $record.reasons = @($check.reasons)
                        Add-ExLicPreventedCount -Status $status -Record $record
                        Save-ExLicUserState $record
                        Write-ExLicAudit -Action 'PreflightBlocked' -Target $record -After @{ state = 'Blocked' } -Details ($check.reasons.message -join ' ')
                    }
                }
            }
        }
        # Requests that arrived while this run was busy.
        $null = Invoke-ExLicPendingRequests -Settings $settings -Status $status
        Update-ExLicStatus -Settings $settings -Status $status -Action $Action -Outcome $(if ($script:Ctx.UserErrors) { 'PartialSuccess' } else { 'Success' })
    } catch {
        if ($settings -and $status) { Update-ExLicStatus -Settings $settings -Status $status -Action $Action -Outcome 'Failed' -ErrorText $_.Exception.Message }
        throw
    } finally {
        Exit-ExLicLock
    }
}

function Initialize-ExLicSettings {
    <# Seeds settings on first deployment. A redeploy keeps what Admins changed, except deployment-owned keys. #>
    param([string]$Json, [switch]$Reset)
    # An engine run saves the same rows, so setup waits for it instead of overwriting its changes.
    if (-not (Enter-ExLicLock)) { throw 'An engine run is still active. Try again in a few minutes.' }
    try { Update-ExLicDeploymentSettings -Json $Json -Reset:$Reset } finally { Exit-ExLicLock }
}

function Update-ExLicDeploymentSettings {
    param([string]$Json, [switch]$Reset)
    $provided = if ($Json) { $Json | ConvertFrom-Json -AsHashtable } else { @{} }
    $existing = ConvertFrom-ExLicRow (Get-ExLicEntity 'config' 'config' 'settings')
    $settings = if ($Reset) { Get-ExLicDefaultSettings } else { Get-ExLicSettings }
    $owned = @('groupId', 'groupName', 'skuId', 'skuPartNumber', 'monitorIntervalMinutes', 'webServicePrincipalId')
    foreach ($k in $provided.Keys) {
        if (-not $existing -or $Reset -or $owned -contains $k) {
            # A schedule may be given only in part, such as just the days.
            if ($k -eq 'addSchedule') { foreach ($s in @($provided.addSchedule.Keys)) { $settings.addSchedule[$s] = $provided.addSchedule[$s] } }
            else { $settings[$k] = $provided[$k] }
        }
    }
    # Earlier versions could store a Windows time zone ID, which the web app rejects.
    if ("$($settings.addSchedule.timeZone)" -match '\s') {
        $iana = $null
        if ($provided.addSchedule.timeZone) { $settings.addSchedule.timeZone = $provided.addSchedule.timeZone }
        elseif ([TimeZoneInfo]::TryConvertWindowsIdToIanaId([string]$settings.addSchedule.timeZone, [ref]$iana)) { $settings.addSchedule.timeZone = $iana }
    }
    if (-not $existing -or $Reset) {
        # An Admin confirms the settings in the web app before anything is added or deleted.
        $settings.setupCompletedUtc = ''; $settings.setupCompletedBy = ''
        $settings.setupPrefilled = @(foreach ($k in $provided.Keys | Where-Object { $owned -notcontains $_ }) {
                if ($k -eq 'addSchedule') { foreach ($s in @($provided.addSchedule.Keys)) { "addSchedule.$s" } } else { $k }
            })
    } elseif (@($existing.Keys) -notcontains 'setupCompletedUtc') {
        # Deployments made before First Setup existed keep running.
        $settings.setupCompletedUtc = (Get-ExLicNow).ToString('o'); $settings.setupCompletedBy = 'upgrade'
    }
    $invalid = Test-ExLicSettings $settings
    if ($invalid.Count) { throw "Invalid settings: $($invalid -join ', ')" }
    Save-ExLicSettings $settings
    if (-not $existing) { Save-ExLicStatus (Get-ExLicStatus) }
    Write-ExLicAudit -Action $(if ($existing) { 'DeploymentUpdated' } else { 'DeploymentInitialized' }) -Target @{} -Before $existing -After $settings -Actor 'deployment' -ActorType 'system'
    Write-Output "Settings saved (mode=$($settings.mode), group=$($settings.groupId))."
}

function Test-ExLicHealth {
    $results = [ordered]@{}
    $checks = [ordered]@{
        # Its own row: an engine run may be saving the status, such as a circuit breaker trip.
        storage  = {
            $null = Get-ExLicStatus
            $null = Set-ExLicEntity 'config' (ConvertTo-ExLicRow 'config' 'health' @{ checkedUtc = (Get-ExLicNow).ToString('o') })
            'ok'
        }
        graph    = {
            $s = Get-ExLicSettings
            $g = Invoke-ExLicGraph -Path "groups/$($s.groupId)?`$select=id,displayName,assignedLicenses"
            if (-not @($g.assignedLicenses | Where-Object { $_.skuId -eq $s.skuId }).Count) { throw 'The managed group does not have the selected license assigned.' }
            $null = Get-ExLicSkus
            $null = @(Get-ExLicGroupMembers $s.groupId)
            $null = @(Get-ExLicAppRoleAssignments $s.webServicePrincipalId)
            'ok'
        }
        exchange = {
            $null = Get-ExLicOrgConfig
            $null = Invoke-ExLicExo { Get-Recipient -Identity 'exlic-health-probe' -ErrorAction Stop }
            $null = @(Get-MigrationUser -ResultSize 1 -ErrorAction Stop)
            'ok'
        }
    }
    foreach ($name in $checks.Keys) {
        try { $results[$name] = & $checks[$name] } catch { $results[$name] = "failed: $($_.Exception.Message)" }
    }
    $results
}

function Initialize-ExLicContext {
    param([string]$StorageAccount, [string]$Organization, [string]$ManagedGroupId, [string]$RunId)
    $script:Ctx.StorageAccount = $StorageAccount
    $script:Ctx.Organization = $Organization
    $script:Ctx.ManagedGroupId = $ManagedGroupId
    if ($RunId) { $script:Ctx.RunId = $RunId }
    $script:Ctx.Skus = $null; $script:Ctx.OrgConfig = $null; $script:Ctx.MigrationUsers = $null
}
