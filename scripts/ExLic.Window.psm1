# The setup window (WPF, Windows only). It shows questions and progress; ExLic.Deploy.psm1 does the work in a
# background runspace and talks to the window only through the bridge in ExLic.Setup.psm1.
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'ExLic.Setup.psm1') -DisableNameChecking

$script:Worker = {
    param($Options, $ScriptRoot)
    $ErrorActionPreference = 'Stop'
    Set-Location -LiteralPath $Options.WorkingFolder
    # Modules that ExLic.Deploy loads for itself are not visible here.
    Import-Module (Join-Path $ScriptRoot 'ExLic.Setup.psm1') -DisableNameChecking
    if (-not (Get-Module ExLic.Deploy)) { Import-Module (Join-Path $ScriptRoot 'ExLic.Deploy.psm1') -DisableNameChecking }
    $failure = ''
    try { Invoke-ExLicDeployment -Options $Options } catch { $failure = $_.Exception.Message }
    $result = Get-ExLicRunResult
    if ($failure) { $result.outcome = if ($failure -match '^(Cancelled|Stopped)\b') { 'cancelled' } else { 'failed' } }
    Send-ExLicMessage $Options.Bridge (@{ type = 'result'; error = $failure } + $result)
}

function Show-ExLicSetupWindow {
    <# Returns done, cancelled, failed, or unavailable when no window can be shown. WPF needs a single-threaded apartment, so another thread is used when necessary. #>
    param([hashtable]$Options, [scriptblock]$Worker = $script:Worker, [string[]]$DeploymentSteps, [scriptblock]$OnTick)
    if ([Threading.Thread]::CurrentThread.GetApartmentState() -eq 'STA') {
        return Invoke-ExLicWindow -Options $Options -Worker $Worker -DeploymentSteps $DeploymentSteps -OnTick $OnTick
    }
    $runspace = [runspacefactory]::CreateRunspace($Host)
    $runspace.ApartmentState = 'STA'; $runspace.ThreadOptions = 'ReuseThread'
    $runspace.Open()
    $shell = [powershell]::Create()
    $shell.Runspace = $runspace
    try {
        $null = $shell.AddScript({
                param($Module, $Options, $Worker, $Steps, $OnTick)
                $ErrorActionPreference = 'Stop'
                Import-Module $Module -DisableNameChecking
                Show-ExLicSetupWindow -Options $Options -Worker ([scriptblock]::Create($Worker)) -DeploymentSteps $Steps -OnTick $(if ($OnTick) { [scriptblock]::Create($OnTick) })
            }).AddArgument((Join-Path $PSScriptRoot 'ExLic.Window.psm1')).AddArgument($Options).AddArgument("$Worker").AddArgument($DeploymentSteps).AddArgument("$OnTick")
        $shell.Invoke() | Select-Object -Last 1
    } finally { $shell.Dispose(); $runspace.Dispose() }
}

function Invoke-ExLicWindow {
    param([hashtable]$Options, [scriptblock]$Worker, [string[]]$DeploymentSteps, [scriptblock]$OnTick)
    try { Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase }
    catch { return 'unavailable' }
    if (-not $DeploymentSteps) {
        Import-Module (Join-Path $PSScriptRoot 'ExLic.Deploy.psm1') -DisableNameChecking
        $DeploymentSteps = Get-ExLicDeploymentSteps
    }
    $text = Import-PowerShellDataFile (Join-Path $PSScriptRoot 'ExLic.Window.Strings.psd1')
    $window = [System.Windows.Markup.XamlReader]::Parse((Get-Content (Join-Path $PSScriptRoot 'ExLic.Window.xaml') -Raw))
    $window.Title = $text.Title
    $ui = @{ Window = $window }
    foreach ($name in 'Rail', 'Extra', 'Extra2', 'Primary', 'Secondary', 'Heading', 'Intro', 'ValuesPage', 'BasicFields', 'AdvancedBox', 'AdvancedFields',
        'ReviewPage', 'Approve', 'MembersBox', 'MembersText', 'MembersInput', 'Summary', 'ProgressPage', 'StepList', 'Busy', 'Now', 'Elapsed', 'DetailsBox', 'Log',
        'FinishPage', 'FinishText') { $ui[$name] = $window.FindName($name) }

    $script:W = @{
        Ui = $ui; Text = $text; Options = $Options; Worker = $Worker; Steps = $DeploymentSteps; Bridge = $null; Shell = $null; Runspace = $null; Async = $null
        Screen = ''; Actions = @{}; Inputs = @{}; Buffer = [System.Text.StringBuilder]::new(); Installing = $false; Current = -1; Started = $null
        Outcome = 'cancelled'; Pending = $false; Closing = $false; Result = $null; Reading = @{}; Config = $null; LastLine = ''
    }
    $ui.AdvancedBox.Header = $text.Advanced
    $ui.DetailsBox.Header = $text.Details
    $ui.Approve.Content = $text.ReviewApprove
    [System.Windows.Automation.AutomationProperties]::SetName($ui.Summary, $text.ReviewTitle)
    [System.Windows.Automation.AutomationProperties]::SetName($ui.MembersInput, $text.ReviewMembersLabel)
    [System.Windows.Automation.AutomationProperties]::SetName($ui.Log, $text.Details.Replace('_', ''))
    [System.Windows.Automation.AutomationProperties]::SetName($ui.Busy, $text.WorkingTitle)

    foreach ($name in 'Primary', 'Secondary', 'Extra', 'Extra2') {
        $ui[$name].Add_Click({ param($Source) $script:W.Clicked = $Source.Name; $action = $script:W.Actions[$Source.Name]; if ($action) { & $action } })
    }
    $ui.Approve.Add_Click({ Update-ExLicInstallButton })
    $ui.MembersInput.Add_TextChanged({ Update-ExLicInstallButton })
    $window.Add_Closing({ param($Source, $CloseEvent) $CloseEvent.Cancel = -not (Test-ExLicWindowCanClose) })

    $timer = [System.Windows.Threading.DispatcherTimer]::new()
    $timer.Interval = [timespan]::FromMilliseconds(100)
    $script:W.OnTick = $OnTick
    $timer.Add_Tick({
            try {
                Read-ExLicWorkerMessages
                if ($script:W.OnTick) { & $script:W.OnTick $script:W }
            } catch { $script:W.Error = $_; $script:W.Closing = $true; $script:W.Ui.Window.Close() }
        })
    $window.Add_ContentRendered({ $script:W.Shown = $true })
    $timer.Start()
    try {
        Show-ExLicWelcome
        try { $null = $window.ShowDialog() }
        catch {
            if ($script:W.Shown) { throw }
            Write-Verbose $_.Exception.Message
            return 'unavailable'
        }
        if ($script:W.Error) { throw $script:W.Error }
        $script:W.Outcome
    } finally {
        $timer.Stop()
        Close-ExLicWorker
    }
}

#region Screens

function Set-ExLicScreen {
    <# Buttons: a list of @{ slot; text; action; enabled }. #>
    param([string]$Name, [int]$Step, [string]$Heading, [string]$Intro, [object[]]$Buttons)
    $w = $script:W; $ui = $w.Ui
    $w.Screen = $Name; $w.Actions = @{}
    foreach ($page in 'ValuesPage', 'ReviewPage', 'ProgressPage', 'FinishPage') { $ui[$page].Visibility = if ($page -eq "$($Name)Page") { 'Visible' } else { 'Collapsed' } }
    foreach ($slot in 'Primary', 'Secondary', 'Extra', 'Extra2') {
        $button = $Buttons | Where-Object { $_.slot -eq $slot } | Select-Object -First 1
        $ui[$slot].Visibility = if ($button) { 'Visible' } else { 'Collapsed' }
        if ($button) { $ui[$slot].Content = $button.text; $ui[$slot].IsEnabled = $button.enabled -ne $false; $w.Actions[$slot] = $button.action }
    }
    $ui.Heading.Text = $Heading
    Set-ExLicIntro $Intro
    $ui.Rail.Children.Clear()
    for ($i = 0; $i -lt $w.Text.Steps.Count; $i++) {
        $item = [System.Windows.Controls.TextBlock]::new()
        $item.Text = "$($i + 1).  $($w.Text.Steps[$i])"
        $item.Margin = '0,0,0,14'
        if ($i -eq $Step) { $item.FontWeight = 'Bold' } elseif ($i -gt $Step) { $item.Opacity = 0.7 }
        $null = $ui.Rail.Children.Add($item)
    }
    # Screen readers announce the new screen.
    $null = $ui.Heading.Focus()
}

function Set-ExLicIntro {
    param([string]$Value)
    $script:W.Ui.Intro.Text = $Value
    $script:W.Ui.Intro.Visibility = if ($Value) { 'Visible' } else { 'Collapsed' }
}

function Show-ExLicWelcome {
    $w = $script:W; $t = $w.Text
    $path = $w.Options.ConfigFile
    if (-not $path) { $path = Join-Path $w.Options.Root 'ExLic.config.json' }
    $state = $t.ConfigNone
    if (Test-Path -LiteralPath $path) {
        try {
            $loaded = Read-ExLicConfigFile $path
            $filled = @($loaded.values.Keys | Where-Object { $loaded.values[$_] -ne $false }).Count
            if ($filled) { $state = $t.ConfigLoaded -f $filled, $path }
            if ($loaded.warnings) { $state += "`n" + ($loaded.warnings -join "`n") }
        } catch { $state = $t.ConfigError -f $_.Exception.Message }
    }
    Set-ExLicScreen -Name 'Welcome' -Step 0 -Heading $t.WelcomeTitle -Intro "$($t.WelcomeText)`n`n$state" -Buttons @(
        @{ slot = 'Extra'; text = $t.LoadConfig; action = {
                $dialog = [Microsoft.Win32.OpenFileDialog]::new()
                $dialog.Filter = 'JSON|*.json'
                if ($dialog.ShowDialog($script:W.Ui.Window)) { $script:W.Options.ConfigFile = $dialog.FileName; Show-ExLicWelcome }
            }
        }
        @{ slot = 'Primary'; text = $t.SignIn; action = { Start-ExLicWorker } }
    )
}

function Show-ExLicWorking {
    $t = $script:W.Text
    if ($script:W.Installing) {
        Set-ExLicScreen -Name 'Progress' -Step 3 -Heading $t.InstallTitle -Intro $t.InstallText -Buttons @(@{ slot = 'Extra'; text = $t.OpenLog; action = { Open-ExLicLog } })
    } else { Set-ExLicScreen -Name 'Progress' -Step 0 -Heading $t.WorkingTitle -Intro $t.WorkingText -Buttons @() }
    $script:W.Ui.Now.Text = $script:W.LastLine
    Update-ExLicSteps
}

function New-ExLicFieldControl {
    param($Field, [string]$Value, [object[]]$Options, $Problem)
    $t = $script:W.Text
    $panel = [System.Windows.Controls.StackPanel]::new()
    $panel.Margin = '0,0,0,14'
    $label = [System.Windows.Controls.Label]::new()
    $label.Content = $Field.label; $label.Padding = '0,0,0,4'; $label.FontWeight = 'SemiBold'
    $choices = if ($Options) { $Options }
    elseif ($Field.type -eq 'bool') { 'true', 'false' | ForEach-Object { [pscustomobject]@{ value = $_; label = $_ } } }
    elseif ($Field.choices) { $Field.choices | ForEach-Object { [pscustomobject]@{ value = "$_"; label = "$_" } } }
    if ($choices) {
        $control = [System.Windows.Controls.ComboBox]::new()
        if ($Field.level -notin 'Basic') { $choices = @([pscustomobject]@{ value = ''; label = $t.NotSet }) + @($choices) }
        $control.DisplayMemberPath = 'label'; $control.SelectedValuePath = 'value'
        $control.ItemsSource = @($choices)
        $control.SelectedValue = $Value
        # A long list is searched by typing the start of a name.
        $control.IsTextSearchEnabled = $true
        [System.Windows.Controls.TextSearch]::SetTextPath($control, 'label')
    } else {
        $control = [System.Windows.Controls.TextBox]::new()
        $control.Text = $Value
    }
    $label.Target = $control
    $message = if ($Problem.code -eq 'Required') { $t.ChooseValue } else { $Problem.message }
    [System.Windows.Automation.AutomationProperties]::SetName($control, $Field.label)
    [System.Windows.Automation.AutomationProperties]::SetHelpText($control, "$($Field.help) $message".Trim())
    $null = $panel.Children.Add($label)
    $null = $panel.Children.Add($control)
    $help = [System.Windows.Controls.TextBlock]::new()
    $help.Text = $Field.help; $help.FontSize = 12; $help.Margin = '0,3,0,0'
    $null = $panel.Children.Add($help)
    if ($message) {
        $why = [System.Windows.Controls.TextBlock]::new()
        $why.Text = $message; $why.Margin = '0,3,0,0'; $why.FontWeight = 'SemiBold'
        if ($Problem.code -ne 'Required' -and -not [System.Windows.SystemParameters]::HighContrast) { $why.Foreground = [System.Windows.Media.Brushes]::Firebrick }
        $null = $panel.Children.Add($why)
    }
    $script:W.Inputs[$Field.name] = $control
    $panel
}

function Show-ExLicValues {
    param($Message)
    $w = $script:W; $ui = $w.Ui; $t = $w.Text
    $w.Inputs = @{}
    $ui.BasicFields.Children.Clear(); $ui.AdvancedFields.Children.Clear()
    $first = $null; $openAdvanced = $false
    foreach ($field in Get-ExLicSetupSchema | Where-Object { $Message.names -contains $_.name }) {
        $problem = $Message.problems | Where-Object { $_.name -eq $field.name } | Select-Object -First 1
        $panel = New-ExLicFieldControl -Field $field -Value $Message.values[$field.name] -Options $Message.options[$field.name] -Problem $problem
        $target = if ($field.level -eq 'Advanced') { $ui.AdvancedFields } else { $ui.BasicFields }
        $null = $target.Children.Add($panel)
        if ($problem -and $field.level -eq 'Advanced') { $openAdvanced = $true }
        if (-not $first -and ($problem -or -not $Message.problems.Count)) { $first = $w.Inputs[$field.name] }
    }
    $ui.AdvancedBox.Visibility = if ($ui.AdvancedFields.Children.Count) { 'Visible' } else { 'Collapsed' }
    # Without anything above it, the section would hide the only questions.
    $ui.AdvancedBox.IsExpanded = $openAdvanced -or -not $ui.BasicFields.Children.Count
    $wrong = @($Message.problems | Where-Object { $_.code -ne 'Required' }).Count
    Set-ExLicScreen -Name 'Values' -Step 1 -Heading $t.ValuesTitle -Intro $(if ($wrong) { $t.ValuesProblems } else { $t.ValuesText }) -Buttons @(
        @{ slot = 'Primary'; text = $t.Continue; action = { Send-ExLicReply @{ values = Get-ExLicWindowValues } } }
    )
    if ($first) { $null = $first.Focus() }
}

function Get-ExLicWindowValues {
    $values = @{}
    foreach ($name in $script:W.Inputs.Keys) {
        $control = $script:W.Inputs[$name]
        $values[$name] = if ($control -is [System.Windows.Controls.ComboBox]) { "$($control.SelectedValue)" } else { $control.Text }
    }
    $values
}

function Show-ExLicReview {
    param($Message)
    $w = $script:W; $ui = $w.Ui; $t = $w.Text
    $w.Members = [int]$Message.members
    $ui.Summary.Text = $w.Buffer.ToString().Trim()
    $ui.Summary.ScrollToHome()
    if ($w.Previewed) { $ui.Summary.ScrollToEnd() } else { $ui.Approve.IsChecked = $false; $ui.MembersInput.Text = '' }
    $ui.MembersBox.Visibility = if ($w.Members) { 'Visible' } else { 'Collapsed' }
    $ui.MembersText.Text = $t.ReviewMembers -f $Message.group, $w.Members
    Set-ExLicScreen -Name 'Review' -Step 2 -Heading $t.ReviewTitle -Intro $t.ReviewText -Buttons @(
        @{ slot = 'Extra'; text = $t.Back; action = { $script:W.Previewed = $false; Send-ExLicReply @{ choice = 'back' } } }
        @{ slot = 'Secondary'; text = $t.Preview; action = {
                $script:W.Previewed = $true
                $null = $script:W.Buffer.AppendLine().AppendLine("== $($script:W.Text.PreviewTitle)")
                Send-ExLicReply @{ choice = 'preview' }
            }
        }
        @{ slot = 'Primary'; text = $t.Install; enabled = $false; action = { Start-ExLicInstall; Send-ExLicReply @{ choice = 'install' } } }
    )
    Update-ExLicInstallButton
}

function Update-ExLicInstallButton {
    $w = $script:W
    if ($w.Screen -ne 'Review') { return }
    $w.Ui.Primary.IsEnabled = $w.Ui.Approve.IsChecked -and (-not $w.Members -or $w.Ui.MembersInput.Text.Trim() -eq "$($w.Members)")
}

function Show-ExLicQuestion {
    <# A question in the middle of the work. Shown as a screen, so it is not lost behind other windows. #>
    param($Message)
    $t = $script:W.Text
    $choices = if ($Message.type -eq 'confirm') { 'no', 'yes' } else { $Message.choices }
    $label = @{ yes = $t.Yes; no = $t.No } + $t.choices
    # The primary button also answers the Enter key, so it is never the one that grants something.
    $slots = @{ no = 'Primary'; yes = 'Secondary'; retry = 'Primary'; cancel = 'Secondary'; deviceCode = 'Extra'; continueWithoutFile = 'Extra' }
    $script:W.Choices = @{}
    $buttons = foreach ($choice in $choices) {
        $script:W.Choices[$slots[$choice]] = $choice
        @{ slot = $slots[$choice]; text = $label[$choice]; action = { Send-ExLicReply @{ choice = $script:W.Choices[$script:W.Clicked] } } }
    }
    $step = if ($script:W.Installing) { 3 } else { 0 }
    Set-ExLicScreen -Name 'Question' -Step $step -Heading $script:W.Ui.Heading.Text -Intro $Message.message -Buttons $buttons
    $null = $script:W.Ui.Window.Activate()
}

function Show-ExLicFinish {
    param($Message)
    $w = $script:W; $t = $w.Text
    $w.Result = $Message; $w.Outcome = $Message.outcome; $w.Pending = $false
    $preview = $Message.outcome -eq 'done' -and -not $Message.webUrl
    $close = @{ slot = 'Secondary'; text = $t.Close; action = { $script:W.Ui.Window.Close() } }
    $log = @{ slot = 'Extra'; text = $t.OpenLog; action = { Open-ExLicLog } }
    if ($Message.outcome -eq 'failed') {
        $w.Ui.FinishText.Text = $Message.error
        Set-ExLicScreen -Name 'Finish' -Step 4 -Heading $t.FailedTitle -Intro $t.FailedText -Buttons @($log, $close, @{ slot = 'Primary'; text = $t.Retry; action = { Start-ExLicWorker -Retry } })
    } elseif ($Message.outcome -eq 'cancelled') {
        $w.Ui.FinishText.Text = ''
        Set-ExLicScreen -Name 'Finish' -Step 4 -Heading $t.CancelledTitle -Intro $t.CancelledText -Buttons @($log, $close)
    } elseif ($preview) {
        $w.Ui.FinishText.Text = $w.Buffer.ToString().Trim()
        Set-ExLicScreen -Name 'Finish' -Step 4 -Heading $t.PreviewDoneTitle -Intro $t.PreviewDoneText -Buttons @($log, $close)
    } else {
        $w.Ui.FinishText.Text = $w.Buffer.ToString().Trim()
        Set-ExLicScreen -Name 'Finish' -Step 4 -Heading $t.DoneTitle -Intro $t.DoneText -Buttons @(
            $log
            @{ slot = 'Extra2'; text = $t.SaveConfig; action = { Save-ExLicWindowConfig } }
            $close
            @{ slot = 'Primary'; text = $t.OpenWebApp; action = { Start-Process $script:W.Result.webUrl } }
        )
    }
    $null = $w.Ui.Window.Activate()
}

function Save-ExLicWindowConfig {
    $w = $script:W
    $dialog = [Microsoft.Win32.SaveFileDialog]::new()
    $dialog.Filter = 'JSON|*.json'; $dialog.FileName = $w.Result.suggestedName
    if (-not $dialog.ShowDialog($w.Ui.Window)) { return }
    Set-Content -LiteralPath $dialog.FileName -Value $w.Result.config
    Set-ExLicIntro "$($w.Text.DoneText)`n`n$($w.Text.Saved -f $dialog.FileName)"
}

function Open-ExLicLog {
    if ($script:W.LogPath -and (Test-Path -LiteralPath $script:W.LogPath)) { Start-Process notepad.exe -ArgumentList "`"$($script:W.LogPath)`"" }
}

#endregion

#region Progress

function Start-ExLicInstall {
    $script:W.Installing = $true; $script:W.Current = -1
    $null = $script:W.Buffer.Clear()
    $script:W.Started = Get-Date
}

function Update-ExLicSteps {
    $w = $script:W; $t = $w.Text
    $w.Ui.StepList.Children.Clear()
    if (-not $w.Installing) { return }
    for ($i = 0; $i -lt $w.Steps.Count; $i++) {
        $state, $mark = if ($i -lt $w.Current) { $t.StepDone, [char]0x2713 } elseif ($i -eq $w.Current) { $t.StepRunning, [char]0x25B6 } else { $t.StepWaiting, [char]0x2022 }
        $line = [System.Windows.Controls.TextBlock]::new()
        $line.Text = "$mark  $($w.Steps[$i])"
        $line.Margin = '0,0,0,3'
        if ($i -eq $w.Current) { $line.FontWeight = 'SemiBold' } elseif ($i -gt $w.Current) { $line.Opacity = 0.7 }
        [System.Windows.Automation.AutomationProperties]::SetName($line, "$($w.Steps[$i]), $state")
        $null = $w.Ui.StepList.Children.Add($line)
    }
}

function Add-ExLicWindowLog {
    param($Message)
    $w = $script:W; $line = "$($Message.message)".Trim("`n")
    if ($Message.level -eq 'Step') {
        $index = [array]::IndexOf($w.Steps, $line)
        if ($index -ge 0) {
            # With every value and approval in the config file there is no review screen, so the first step starts the installation.
            if (-not $w.Installing) { Start-ExLicInstall; $w.Current = $index; Show-ExLicWorking }
            $w.Current = $index; Update-ExLicSteps
        }
        # The review screen shows the summary and the last screen the health check; each starts with its own step.
        if ($line -in 'Deployment summary', 'Health check') { $null = $w.Buffer.Clear(); $w.Previewed = $false }
        else { $null = $w.Buffer.AppendLine("== $line") }
    } else { $null = $w.Buffer.AppendLine($line) }
    if ($line -match 'Log: (.+)$' -and -not $w.LogPath) { $w.LogPath = $Matches[1].Trim() }
    $w.Ui.Log.AppendText("$line`r`n")
    $w.Ui.Log.ScrollToEnd()
    if ($line.Trim()) { $w.LastLine = ($line -split "`n")[0].Trim(); $w.Ui.Now.Text = $w.LastLine }
}

function Read-ExLicWorkerMessages {
    $w = $script:W
    if ($w.Started -and $w.Screen -eq 'Progress') { $w.Ui.Elapsed.Text = $w.Text.Elapsed -f ((Get-Date) - $w.Started).ToString('hh\:mm\:ss') }
    if (-not $w.Bridge) { return }
    # Sign-in codes and module notices arrive on these streams.
    foreach ($stream in 'Warning', 'Information') {
        $records = $w.Shell.Streams.$stream
        while ($w.Reading[$stream] -lt $records.Count) {
            $record = $records[$w.Reading[$stream]]; $w.Reading[$stream]++
            Add-ExLicWindowLog @{ level = 'Info'; message = "$(if ($stream -eq 'Warning') { $record.Message } else { $record.MessageData })" }
        }
    }
    $message = $null
    while ($w.Bridge.Messages.TryDequeue([ref]$message)) {
        switch ($message.type) {
            'log' { Add-ExLicWindowLog $message }
            'values' { $w.Pending = $true; Show-ExLicValues $message }
            'review' { $w.Pending = $true; Show-ExLicReview $message }
            { $_ -in 'confirm', 'choice' } { $w.Pending = $true; Show-ExLicQuestion $message }
            'result' {
                Complete-ExLicWorker
                if ($w.Closing) { $w.Outcome = $message.outcome; $w.Ui.Window.Close() } else { Show-ExLicFinish $message }
                return
            }
        }
    }
    if ($w.Async -and $w.Async.IsCompleted) {
        # The worker always reports a result, so this is a failure outside the deployment.
        $reason = "$(@($w.Shell.Streams.Error)[-1])"
        Complete-ExLicWorker
        Show-ExLicFinish @{ outcome = 'failed'; error = $reason; webUrl = '' }
    }
}

function Send-ExLicReply {
    param([hashtable]$Reply)
    $script:W.Pending = $false
    Show-ExLicWorking
    $script:W.Bridge.Replies.Add($Reply)
}

#endregion

#region Worker

function Start-ExLicWorker {
    <# Trying again keeps the runspace, and with it the sign-in and the answers. #>
    param([switch]$Retry)
    $w = $script:W
    if (-not $w.Runspace) {
        $w.Runspace = [runspacefactory]::CreateRunspace()
        $w.Runspace.ApartmentState = 'STA'; $w.Runspace.ThreadOptions = 'ReuseThread'
        $w.Runspace.Open()
    }
    $w.Bridge = New-ExLicBridge
    $w.Installing = $false; $w.Current = -1; $w.Started = Get-Date
    $w.Reading = @{ Warning = 0; Information = 0 }
    $null = $w.Buffer.Clear()
    $options = @{} + $w.Options
    $options.Bridge = $w.Bridge; $options.Retry = [bool]$Retry; $options.WorkingFolder = (Get-Location).ProviderPath
    $w.Shell = [powershell]::Create()
    $w.Shell.Runspace = $w.Runspace
    $null = $w.Shell.AddScript("$($w.Worker)").AddArgument($options).AddArgument($PSScriptRoot)
    $w.Async = $w.Shell.BeginInvoke()
    Show-ExLicWorking
}

function Complete-ExLicWorker {
    $w = $script:W
    if (-not $w.Shell) { return }
    try { $null = $w.Shell.EndInvoke($w.Async) } catch { Write-Verbose $_.Exception.Message }
    $w.Shell.Dispose()
    $w.Shell = $null; $w.Async = $null; $w.Bridge = $null
}

function Close-ExLicWorker {
    if (-not $script:W) { return }
    if ($script:W.Shell) { $script:W.Bridge.Stop = $true; $script:W.Bridge.Replies.Add(@{ stop = $true }) }
    Complete-ExLicWorker
    if ($script:W.Runspace) { $script:W.Runspace.Dispose() }
}

function Test-ExLicWindowCanClose {
    <# While something runs, closing asks first and then stops at a safe point. #>
    $w = $script:W; $t = $w.Text
    if ($w.Error -or -not $w.Bridge) { return $true }
    if ($w.Closing) { return $false }
    if ($w.Installing) {
        $answer = if ($w.ConfirmStop) { & $w.ConfirmStop } else { [System.Windows.MessageBox]::Show($w.Ui.Window, $t.StopText, $t.StopTitle, 'YesNo', 'Warning', 'No') -eq 'Yes' }
        if (-not $answer) { return $false }
        # It may have finished while the question was open.
        if (-not $w.Bridge) { return $true }
    }
    $w.Closing = $true
    $w.Bridge.Stop = $true
    if ($w.Pending) { $w.Bridge.Replies.Add(@{ stop = $true }) }
    Set-ExLicScreen -Name 'Progress' -Step 3 -Heading $w.Ui.Heading.Text -Intro $t.Stopping -Buttons @()
    $false
}

#endregion

Export-ModuleMember -Function Show-ExLicSetupWindow
