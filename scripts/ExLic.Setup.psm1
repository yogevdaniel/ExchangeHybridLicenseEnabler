# Setup values shared by every front end: schema, config file and validation. No Graph, Azure or UI code here.
$ErrorActionPreference = 'Stop'

$script:GuidPattern = '^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$'
$script:EmailPattern = '^[^@\s]+@[^@\s]+$'
# Keys of the flat parameter file used before 1.2.0 that are now First Setup values.
$script:LegacyFirstSetupKeys = 'scheduleDays', 'scheduleTime', 'timeZone', 'batchSize', 'maxPerDay', 'mode', 'observationHours', 'circuitBreakerThreshold'

function New-ExLicField {
    param([string]$Name, [string]$Type, [string]$Level, [string]$Label, [string]$Help, $Default, [hashtable]$Rules = @{})
    $field = [ordered]@{ name = $Name; type = $Type; level = $Level; label = $Label; help = $Help; default = $Default; choices = $null; pattern = $null; min = $null; max = $null; caseSensitive = $false }
    foreach ($k in $Rules.Keys) { $field[$k] = $Rules[$k] }
    [pscustomobject]$field
}

$script:Schema = @(
    New-ExLicField subscriptionId string Basic 'Azure subscription' 'Subscription ID or name.'
    New-ExLicField location string Basic 'Azure region' 'For example westeurope.' -Rules @{ pattern = '^[A-Za-z0-9 ]+$' }
    New-ExLicField skuPartNumber string Basic 'License' 'A SKU with an Exchange mailbox plan and free seats, for example SPE_E5.' -Rules @{ pattern = '^[\w-]+$' }

    New-ExLicField namePrefix string Advanced 'Name prefix' '3-15 lowercase letters, digits or hyphens, starting with a letter.' 'exlic' @{ pattern = '^[a-z][a-z0-9-]{1,13}[a-z0-9]$'; caseSensitive = $true }
    New-ExLicField resourceGroup string Advanced 'Resource group' 'New or existing; default rg-<prefix>.' -Rules @{ pattern = '^[-\w\.\(\)]{0,89}[-\w\(\)]$' }
    New-ExLicField managedGroupName string Advanced 'New managed group' 'Cloud security group that receives the license; default ExLic-<prefix>-Exchange.' -Rules @{ max = 120 }
    New-ExLicField managedGroupId string Advanced 'Existing managed group' 'Object ID of a cloud-only, assigned security group.' -Rules @{ pattern = $script:GuidPattern }
    New-ExLicField servicePlans list Advanced 'Service plans' "Plans enabled for group members, or 'all'; default the mailbox plans."
    New-ExLicField appServiceSku string Advanced 'App Service plan' 'B1, B2, S1 or P0v3.' 'B1' @{ choices = 'B1', 'B2', 'S1', 'P0v3'; caseSensitive = $true }
    New-ExLicField monitorIntervalMinutes int Advanced 'Engine interval (minutes)' '15, 30 or 60.' 30 @{ choices = 15, 30, 60 }
    New-ExLicField webAdminUpn string Advanced 'First web app Admin' 'User principal name; default the signed-in user.' -Rules @{ pattern = $script:EmailPattern }
    New-ExLicField alertEmail string Advanced 'Alert email' "Optional; 'none' turns alerts off." -Rules @{ pattern = "$($script:EmailPattern)|^none$" }

    New-ExLicField tenantId string SignIn 'Tenant' 'Tenant ID or domain.' -Rules @{ pattern = '^([0-9a-fA-F-]{36}|[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+)$' }
    New-ExLicField applicationId string SignIn 'Application ID' 'App registration used for certificate sign-in.' -Rules @{ pattern = $script:GuidPattern }
    New-ExLicField certificateThumbprint string SignIn 'Certificate thumbprint' '40 hexadecimal characters.' -Rules @{ pattern = '^[A-Fa-f0-9]{40}$' }

    New-ExLicField acceptPermissions bool Approval 'Permissions' 'Approve the permissions listed in docs/PERMISSIONS.md.'
    New-ExLicField allowGroupWithMembers bool Approval 'Group members' 'License the current members of the managed group without preflight.'
    New-ExLicField allowBroadGroupPermission bool Approval 'Broad group permission' 'Allow GroupMember.ReadWrite.All if the scoped role cannot be assigned.'
    New-ExLicField allowBroadExchangeRole bool Approval 'Broad Exchange role' 'Allow Exchange Recipient Administrator if the custom role cannot be created.'

    New-ExLicField console bool Other 'Console' 'Text setup instead of the window.'
    New-ExLicField groupPermission string Other 'Group permission' 'AdministrativeUnit (default) or GraphAppRole.' -Rules @{ choices = 'AdministrativeUnit', 'GraphAppRole' }

    New-ExLicField firstSetup.mode string FirstSetup 'Remediation mode' 'Auto, ApprovalRequired or ReportOnly.' -Rules @{ choices = 'Auto', 'ApprovalRequired', 'ReportOnly'; caseSensitive = $true }
    New-ExLicField firstSetup.scheduleEnabled bool FirstSetup 'Add on a schedule' 'true or false.'
    New-ExLicField firstSetup.scheduleDays days FirstSetup 'Days' '0 (Sunday) to 6 (Saturday).'
    New-ExLicField firstSetup.scheduleTime string FirstSetup 'Time' 'HH:mm.' -Rules @{ pattern = '^([01]\d|2[0-3]):[0-5]\d$' }
    New-ExLicField firstSetup.timeZone timeZone FirstSetup 'Time zone' 'For example Asia/Jerusalem.'
    New-ExLicField firstSetup.batchSize int FirstSetup 'Batch size' '1-1000.' -Rules @{ min = 1; max = 1000 }
    New-ExLicField firstSetup.maxPerDay int FirstSetup 'Maximum per day' '1-10000.' -Rules @{ min = 1; max = 10000 }
    New-ExLicField firstSetup.observationHours int FirstSetup 'Observation hours' '1-720.' -Rules @{ min = 1; max = 720 }
    New-ExLicField firstSetup.protectedIntervalHours int FirstSetup 'Protected check interval' '1-168.' -Rules @{ min = 1; max = 168 }
    New-ExLicField firstSetup.circuitBreakerThreshold int FirstSetup 'Circuit breaker' '0-1000.' -Rules @{ min = 0; max = 1000 }
    New-ExLicField firstSetup.remediationTimeoutHours int FirstSetup 'Cleanup timeout hours' '1-720.' -Rules @{ min = 1; max = 720 }
    New-ExLicField firstSetup.treatOrgRetentionAsHold bool FirstSetup 'Retention is a hold' 'true or false.'
    New-ExLicField firstSetup.theme string FirstSetup 'Theme' 'system, light or dark.' -Rules @{ choices = 'system', 'light', 'dark' }
    New-ExLicField firstSetup.language string FirstSetup 'Language' 'en or he.' -Rules @{ choices = 'en', 'he' }
)

function Get-ExLicSetupSchema { $script:Schema }

function Get-ExLicSetupField {
    param([string]$Name)
    $script:Schema | Where-Object name -eq $Name
}

function Test-ExLicEmpty {
    <# Empty means "not filled in". 0 and false are real values. #>
    param($Value)
    $null -eq $Value -or ($Value -is [string] -and $Value.Trim() -eq '') -or ($Value -is [System.Collections.ICollection] -and $Value.Count -eq 0)
}

function ConvertTo-ExLicList {
    param($Value)
    if ($Value -is [string]) { $Value -split '\s*,\s*' | Where-Object { $_ -ne '' } } else { @($Value) }
}

function ConvertTo-ExLicIanaTimeZone {
    <# Windows reports Windows time zone IDs, but the web app only accepts IANA names. #>
    param([string]$Id)
    $iana = $null
    if ([TimeZoneInfo]::TryConvertWindowsIdToIanaId($Id, [ref]$iana)) { return $iana }
    $Id
}

function Test-ExLicSetupValue {
    <# Returns why a value is not acceptable, or nothing. #>
    param($Field, $Value)
    switch ($Field.type) {
        'bool' { if ($Value -isnot [bool]) { return 'Use true or false.' } }
        'int' {
            $n = 0
            if ($Value -is [bool] -or -not [int]::TryParse("$Value", [ref]$n)) { return 'Use a whole number.' }
            if ($Field.choices -and $Field.choices -notcontains $n) { return "Use one of: $($Field.choices -join ', ')." }
            if ($null -ne $Field.min -and ($n -lt $Field.min -or $n -gt $Field.max)) { return "Use a number from $($Field.min) to $($Field.max)." }
        }
        'list' { if (@(ConvertTo-ExLicList $Value | Where-Object { $_ -isnot [string] }).Count) { return 'Use a list of names.' } }
        'days' {
            foreach ($d in ConvertTo-ExLicList $Value) {
                $n = 0
                if ($d -is [bool] -or -not [int]::TryParse("$d", [ref]$n) -or $n -lt 0 -or $n -gt 6) { return 'Use day numbers from 0 (Sunday) to 6 (Saturday).' }
            }
        }
        'timeZone' { try { $null = [TimeZoneInfo]::FindSystemTimeZoneById("$Value") } catch { return 'Unknown time zone; use a name such as Asia/Jerusalem.' } }
        default {
            if ($Value -isnot [string]) { return 'Use text.' }
            if ($Field.choices) {
                $ok = if ($Field.caseSensitive) { $Field.choices -ccontains $Value } else { $Field.choices -contains $Value }
                if (-not $ok) { return "Use one of: $($Field.choices -join ', ')." }
            }
            if ($Field.pattern) {
                $ok = if ($Field.caseSensitive) { $Value -cmatch $Field.pattern } else { $Value -match $Field.pattern }
                if (-not $ok) { return "Not valid. $($Field.help)" }
            }
            if ($Field.max -and $Value.Length -gt $Field.max) { return "Use at most $($Field.max) characters." }
        }
    }
}

function Get-ExLicClosestName {
    param([string]$Name, [string[]]$Candidates)
    $best = $null; $score = [int]::MaxValue
    foreach ($candidate in $Candidates) {
        $a = $Name.ToLowerInvariant(); $b = $candidate.ToLowerInvariant()
        $row = @(0..$b.Length)
        for ($i = 1; $i -le $a.Length; $i++) {
            $diagonal = $row[0]; $row[0] = $i
            for ($j = 1; $j -le $b.Length; $j++) {
                $next = [math]::Min([math]::Min($row[$j] + 1, $row[$j - 1] + 1), $diagonal + [int]($a[$i - 1] -ne $b[$j - 1]))
                $diagonal = $row[$j]; $row[$j] = $next
            }
        }
        if ($row[$b.Length] -lt $score) { $score = $row[$b.Length]; $best = $candidate }
    }
    $best
}

function Read-ExLicConfigFile {
    <# Flattens the file to name/value pairs (firstSetup.x), leaving out empty values. #>
    param([string]$Path)
    try { $data = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable }
    catch {
        $line = if ($_.Exception.Message -match 'line (\d+)') { " at line $($Matches[1])" } else { '' }
        throw "$Path is not valid JSON$($line): $($_.Exception.Message)"
    }
    if ($data -isnot [System.Collections.IDictionary]) { throw "$Path must contain a JSON object." }

    $names = @($script:Schema.name)
    $values = [ordered]@{}
    $warnings = @()
    $entries = foreach ($key in $data.Keys) {
        if ($key -eq 'firstSetup') {
            if (Test-ExLicEmpty $data[$key]) { continue }
            if ($data[$key] -isnot [System.Collections.IDictionary]) { throw "$($Path): firstSetup must be an object." }
            foreach ($sub in $data[$key].Keys) { @{ name = "firstSetup.$sub"; value = $data[$key][$sub]; legacy = $false } }
        } else {
            $legacy = $script:LegacyFirstSetupKeys -contains $key
            @{ name = $(if ($legacy) { "firstSetup.$key" } else { $key }); value = $data[$key]; legacy = $legacy }
        }
    }
    foreach ($entry in @($entries | Sort-Object { $_.legacy })) {
        $name = $names | Where-Object { $_ -eq $entry.name } | Select-Object -First 1
        if (-not $name) {
            $warnings += "Unknown setting '$($entry.name)'. Did you mean '$(Get-ExLicClosestName $entry.name $names)'?"
            continue
        }
        if ((Test-ExLicEmpty $entry.value) -or $values.Contains($name)) { continue }
        $values[$name] = $entry.value
    }
    @{ values = $values; warnings = $warnings }
}

function Merge-ExLicSetupAnswers {
    <# Earlier sources win. A source that names the managed group (by name or ID) hides the other in later ones. #>
    param([object[]]$Sources)
    $result = [ordered]@{}
    foreach ($source in $Sources) {
        if (-not $source) { continue }
        $hasGroup = $result.Contains('managedGroupName') -or $result.Contains('managedGroupId')
        foreach ($k in @($source.Keys)) {
            if ((Test-ExLicEmpty $source[$k]) -or $result.Contains($k)) { continue }
            if ($hasGroup -and $k -in 'managedGroupName', 'managedGroupId') { continue }
            $result[$k] = $source[$k]
        }
    }
    $result
}

function ConvertTo-ExLicSavedAnswers {
    <# The answers of an existing deployment that setup still uses. Operational settings live in the web app. #>
    param($Answers)
    $saved = [ordered]@{}
    foreach ($field in $script:Schema | Where-Object { $_.level -in 'Basic', 'Advanced' }) {
        if (-not (Test-ExLicEmpty $Answers.($field.name))) { $saved[$field.name] = $Answers.($field.name) }
    }
    if ($saved.Contains('managedGroupId')) { $saved.Remove('managedGroupName') }
    $saved
}

function Set-ExLicSetupDefaults {
    <# Fills defaults and single obvious choices; returns the names chosen automatically. #>
    param([System.Collections.IDictionary]$Answers, [System.Collections.IDictionary]$Context)
    $auto = @()
    foreach ($field in $script:Schema | Where-Object { $_.level -eq 'Advanced' -and $null -ne $_.default }) {
        if (Test-ExLicEmpty $Answers[$field.name]) { $Answers[$field.name] = $field.default }
    }
    if (-not $Answers['resourceGroup']) { $Answers['resourceGroup'] = "rg-$($Answers['namePrefix'])" }
    if (-not $Answers['managedGroupId'] -and -not $Answers['managedGroupName']) { $Answers['managedGroupName'] = "ExLic-$($Answers['namePrefix'])-Exchange" }
    if (-not $Answers['webAdminUpn'] -and $Context['signedInUpn']) { $Answers['webAdminUpn'] = $Context['signedInUpn'] }
    $subscriptions = @($Context['subscriptions'] | Where-Object { $_ })
    if (-not $Answers['subscriptionId'] -and $subscriptions.Count -eq 1) { $Answers['subscriptionId'] = $subscriptions[0].subscriptionId; $auto += 'subscriptionId' }
    $fitting = @($Context['skus'] | Where-Object { $_ -and $_.free -gt 0 })
    if (-not $Answers['skuPartNumber'] -and $fitting.Count -eq 1) { $Answers['skuPartNumber'] = $fitting[0].skuPartNumber; $auto += 'skuPartNumber' }
    $sku = $Context['skus'] | Where-Object { $_ -and ($_.skuPartNumber -eq $Answers['skuPartNumber'] -or $_.skuId -eq $Answers['skuPartNumber']) } | Select-Object -First 1
    if ($sku -and (Test-ExLicEmpty $Answers['servicePlans'])) { $Answers['servicePlans'] = @($sku.mailboxPlans) }
    $auto
}

function Test-ExLicSetupAnswers {
    <# Every problem at once. With -Context, also the checks that need the tenant. #>
    param([System.Collections.IDictionary]$Answers, [System.Collections.IDictionary]$Context)
    $problems = [System.Collections.Generic.List[object]]::new()
    $add = { param($n, $code, $message) $problems.Add([pscustomobject]@{ name = $n; code = $code; message = $message }) }
    $failed = @{}
    foreach ($field in $script:Schema) {
        if (Test-ExLicEmpty $Answers[$field.name]) { continue }
        $message = Test-ExLicSetupValue $field $Answers[$field.name]
        if ($message) { & $add $field.name 'Invalid' $message; $failed[$field.name] = $true }
    }
    if ($Answers['managedGroupName'] -and $Answers['managedGroupId']) { & $add 'managedGroupName' 'Conflict' 'Set managedGroupName or managedGroupId, not both.' }
    if ($Answers['applicationId'] -or $Answers['certificateThumbprint']) {
        foreach ($n in 'tenantId', 'applicationId', 'certificateThumbprint') {
            if (-not $Answers[$n]) { & $add $n 'Required' 'Certificate sign-in needs tenantId, applicationId and certificateThumbprint.' }
        }
    }
    if (-not $Context) { return $problems.ToArray() }

    $usable = { param($n) -not $failed[$n] -and -not (Test-ExLicEmpty $Answers[$n]) }
    foreach ($n in 'subscriptionId', 'location', 'skuPartNumber', 'webAdminUpn') {
        if (Test-ExLicEmpty $Answers[$n]) { & $add $n 'Required' 'A value is required.' }
    }
    if ((& $usable 'subscriptionId') -and $Context.Contains('subscriptions') -and
        -not ($Context['subscriptions'] | Where-Object { $_.subscriptionId -eq $Answers['subscriptionId'] -or $_.displayName -eq $Answers['subscriptionId'] })) {
        & $add 'subscriptionId' 'NotFound' 'No enabled subscription of this tenant has this ID or name.'
    }
    if ((& $usable 'location') -and $Context['locations'] -and -not ($Context['locations'] | Where-Object { $_.name -eq $Answers['location'] -or $_.displayName -eq $Answers['location'] })) {
        & $add 'location' 'NotFound' 'Not a region of this subscription.'
    }
    if ($Context['resourceGroupState'] -eq 'Deleting') { & $add 'resourceGroup' 'Unusable' 'The resource group is being deleted.' }
    if ($Context['prefixConflict']) { & $add 'namePrefix' 'InUse' $Context['prefixConflict'] }
    if ((& $usable 'skuPartNumber') -and $Context.Contains('skus')) {
        $sku = $Context['skus'] | Where-Object { $_.skuPartNumber -eq $Answers['skuPartNumber'] -or $_.skuId -eq $Answers['skuPartNumber'] } | Select-Object -First 1
        if (-not $sku) { & $add 'skuPartNumber' 'NotFound' 'Not a license with an Exchange mailbox plan in this tenant.' }
        elseif ($sku.free -le 0 -and $sku.skuId -ne $Context['assignedSkuId']) { & $add 'skuPartNumber' 'NoSeats' "$($sku.skuPartNumber) has no free seats." }
        elseif ((& $usable 'servicePlans') -and "$($Answers['servicePlans'])" -ne 'all') {
            $plans = @(ConvertTo-ExLicList $Answers['servicePlans'])
            $unknown = @($plans | Where-Object { $sku.userPlans -notcontains $_ })
            if ($unknown.Count) { & $add 'servicePlans' 'NotFound' "Not in $($sku.skuPartNumber): $($unknown -join ', ')." }
            elseif (-not @($plans | Where-Object { $sku.mailboxPlans -contains $_ }).Count) { & $add 'servicePlans' 'NoMailbox' 'Include at least one mailbox plan.' }
        }
    }
    if ($Context['groupError']) { & $add $(if ($Answers['managedGroupId']) { 'managedGroupId' } else { 'managedGroupName' }) 'Unusable' $Context['groupError'] }
    if ($Context['adminFound'] -eq $false -and (& $usable 'webAdminUpn')) { & $add 'webAdminUpn' 'NotFound' 'No user with this name in the tenant.' }
    if ($Context['unattended'] -and -not $Context['preview']) {
        if ($Answers['acceptPermissions'] -ne $true) { & $add 'acceptPermissions' 'Approval' 'Read docs/PERMISSIONS.md and set acceptPermissions to true.' }
        if ($Context['exposure'] -and $Answers['allowGroupWithMembers'] -ne $true) {
            & $add 'allowGroupWithMembers' 'Approval' "The managed group has $($Context['exposure']) member(s) who would get a mailbox plan without preflight."
        }
    }
    $problems.ToArray()
}

function ConvertTo-ExLicFirstSetupSettings {
    <# Engine settings from the optional firstSetup values; only filled values are included. #>
    param([System.Collections.IDictionary]$Answers)
    $settings = [ordered]@{}
    foreach ($name in 'mode', 'batchSize', 'maxPerDay', 'observationHours', 'protectedIntervalHours', 'circuitBreakerThreshold', 'remediationTimeoutHours', 'treatOrgRetentionAsHold', 'theme', 'language') {
        $value = $Answers["firstSetup.$name"]
        if (-not (Test-ExLicEmpty $value)) { $settings[$name] = if ((Get-ExLicSetupField "firstSetup.$name").type -eq 'int') { [int]$value } else { $value } }
    }
    $schedule = [ordered]@{}
    if (-not (Test-ExLicEmpty $Answers['firstSetup.scheduleEnabled'])) { $schedule.enabled = $Answers['firstSetup.scheduleEnabled'] }
    if (-not (Test-ExLicEmpty $Answers['firstSetup.scheduleDays'])) { $schedule.days = @(ConvertTo-ExLicList $Answers['firstSetup.scheduleDays'] | ForEach-Object { [int]$_ } | Sort-Object -Unique) }
    if ($Answers['firstSetup.scheduleTime']) { $schedule.time = $Answers['firstSetup.scheduleTime'] }
    if ($Answers['firstSetup.timeZone']) { $schedule.timeZone = ConvertTo-ExLicIanaTimeZone $Answers['firstSetup.timeZone'] }
    if ($schedule.Count) { $settings.addSchedule = $schedule }
    $settings
}

function ConvertTo-ExLicConfigText {
    <# Answers as a config file. Approvals are never saved as given. #>
    param([System.Collections.IDictionary]$Answers)
    $config = [ordered]@{}
    $firstSetup = [ordered]@{}
    foreach ($field in $script:Schema) {
        if ($field.level -eq 'Approval' -or (Test-ExLicEmpty $Answers[$field.name])) { continue }
        if ($field.level -eq 'FirstSetup') { $firstSetup[$field.name.Substring('firstSetup.'.Length)] = $Answers[$field.name] }
        else { $config[$field.name] = $Answers[$field.name] }
    }
    foreach ($name in 'acceptPermissions', 'allowGroupWithMembers', 'allowBroadGroupPermission', 'allowBroadExchangeRole') { $config[$name] = $false }
    if ($firstSetup.Count) { $config.firstSetup = $firstSetup }
    $config | ConvertTo-Json -Depth 5
}

#region Front end choice and bridge to the setup window

function Select-ExLicFrontEnd {
    <# Window by default. Returns the reason only when it is worth telling the person. #>
    param([switch]$Force, [switch]$Console, $ConfigConsole, [bool]$Desktop)
    if ($Force -or $Console -or $ConfigConsole -eq $true) { return @{ window = $false; reason = '' } }
    if (-not $Desktop) { return @{ window = $false; reason = 'No desktop is available, so setup continues in the console.' } }
    @{ window = $true; reason = '' }
}

function Test-ExLicDesktop {
    if (-not $IsWindows -or -not [Environment]::UserInteractive -or $env:SSH_CONNECTION -or $Host.Name -eq 'ServerRemoteHost') { return $false }
    # Missing on Server Core.
    try { Add-Type -AssemblyName PresentationFramework -ErrorAction Stop; $true } catch { $false }
}

function New-ExLicBridge {
    <# Connects the deployment, which runs in the background, with the window: messages one way, replies the other. #>
    [hashtable]::Synchronized(@{
            Messages = [System.Collections.Concurrent.ConcurrentQueue[object]]::new()
            Replies  = [System.Collections.Concurrent.BlockingCollection[object]]::new()
            Stop     = $false
        })
}

function Send-ExLicMessage {
    param($Bridge, [hashtable]$Message)
    $Bridge.Messages.Enqueue($Message)
}

function Request-ExLicReply {
    <# Waits for the person. Closing the window answers every question with "stop". #>
    param($Bridge, [hashtable]$Message)
    if ($Bridge.Stop) { throw 'Cancelled.' }
    $Bridge.Messages.Enqueue($Message)
    $reply = $Bridge.Replies.Take()
    if ($reply.stop) { $Bridge.Stop = $true; throw 'Cancelled.' }
    $reply
}

#endregion

Export-ModuleMember -Function Select-ExLicFrontEnd, Test-ExLicDesktop, New-ExLicBridge, Send-ExLicMessage, Request-ExLicReply, Get-ExLicSetupSchema, Get-ExLicSetupField, Test-ExLicEmpty, ConvertTo-ExLicList, ConvertTo-ExLicIanaTimeZone,
    Test-ExLicSetupValue, Read-ExLicConfigFile, Merge-ExLicSetupAnswers, ConvertTo-ExLicSavedAnswers, Set-ExLicSetupDefaults,
    Test-ExLicSetupAnswers, ConvertTo-ExLicFirstSetupSettings, ConvertTo-ExLicConfigText
