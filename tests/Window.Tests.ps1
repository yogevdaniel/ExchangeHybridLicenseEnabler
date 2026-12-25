#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
# Drives the real setup window with a stand-in for the deployment. Set EXLIC_SHOTS to a folder to save a picture of every screen.

BeforeDiscovery { $script:NoWindow = -not $IsWindows }

BeforeAll {
    $script:Root = Split-Path $PSScriptRoot -Parent
    if ($IsWindows) { Import-Module (Join-Path $script:Root 'scripts/ExLic.Window.psm1') -Force -DisableNameChecking }

    # Runs instead of Invoke-ExLicDeployment, in the background runspace. Uses the same messages.
    $script:FakeWorker = {
        param($Options, $ScriptRoot)
        Import-Module (Join-Path $ScriptRoot 'ExLic.Setup.psm1') -DisableNameChecking
        $b = $Options.Bridge; $r = $Options.Record
        $log = { param($Text, $Level = 'Info') Send-ExLicMessage $b @{ type = 'log'; level = $Level; message = $Text } }
        $r.Runs = [int]$r.Runs + 1
        try {
            & $log 'ExchangeHybridLicenseEnabler deploy. Log: C:\exlic.log'
            if ($Options.Scenario -eq 'full') {
                if (-not $Options.Retry) {
                    $names = @(Get-ExLicSetupSchema | Where-Object level -in 'Basic', 'Advanced' | ForEach-Object name)
                    $question = @{
                        type = 'values'; names = $names
                        values = @{ subscriptionId = ''; location = 'westeurope'; skuPartNumber = ''; namePrefix = 'Bad_Prefix'; appServiceSku = 'B1'; monitorIntervalMinutes = '30'; managedGroupName = 'ExLic-exlic-Exchange' }
                        options = @{
                            subscriptionId = @([pscustomobject]@{ value = 's1'; label = 'Lab (s1)' }, [pscustomobject]@{ value = 's2'; label = 'Production (s2)' })
                            location = @([pscustomobject]@{ value = 'westeurope'; label = 'West Europe (westeurope)' })
                            skuPartNumber = @([pscustomobject]@{ value = 'SPE_E5'; label = 'SPE_E5: 25 of 100 seats free' })
                        }
                        problems = @(@{ name = 'subscriptionId'; code = 'Required'; message = 'A value is required.' }, @{ name = 'namePrefix'; code = 'Invalid'; message = 'Not valid. 3-15 lowercase letters, digits or hyphens, starting with a letter.' })
                    }
                    $r.Values = (Request-ExLicReply $b $question).values
                    & $log 'Deployment summary' 'Step'
                    & $log 'Tenant: Contoso (demo)'
                    & $log "Permissions granted:`n  Engine identity: Graph User.Read.All, GroupMember.Read.All"
                    $r.First = (Request-ExLicReply $b @{ type = 'review'; members = 4; group = 'Pilot' }).choice
                    & $log 'No changes will be made.' 'WhatIf'
                    $r.Second = (Request-ExLicReply $b @{ type = 'review'; members = 4; group = 'Pilot' }).choice
                }
                & $log 'Resource providers and resource group' 'Step'
                & $log 'Region westeurope has capacity.' 'Success'
                & $log 'Permissions for the managed identities' 'Step'
                if (-not $Options.Retry) {
                    $r.Broad = (Request-ExLicReply $b @{ type = 'confirm'; message = "Scoped role assignment failed. The alternative lets the engine change the members of any group.`n`nGrant it anyway?" }).choice
                    Start-Sleep -Milliseconds 700
                    throw 'Cancelled by policy? No: the group license could not be assigned.'
                }
                & $log 'Health check' 'Step'
                & $log '  storage: ok' 'Success'
                Send-ExLicMessage $b @{ type = 'result'; error = ''; outcome = 'done'; webUrl = 'https://exlic.example'; config = '{}'; suggestedName = 'x.json' }
                return
            }
            # Scenario "close": waits in a step until the window asks to stop.
            & $log 'Azure resources' 'Step'
            while (-not $b.Stop) { Start-Sleep -Milliseconds 50 }
            $r.Stopped = $true
            throw 'Stopped. Run setup again to continue from the completed steps.'
        } catch {
            $why = $_.Exception.Message
            Send-ExLicMessage $b @{ type = 'result'; error = $why; outcome = $(if ($why -match '^(Cancelled\.|Stopped)') { 'cancelled' } else { 'failed' }); webUrl = '' }
        }
    }

    # Runs in the window's thread ten times a second and plays the person. $args[0] is the window state.
    $script:Person = {
        $w = $args[0]; $ui = $w.Ui; $r = $w.Options.Record
        $r.Ticks = [int]$r.Ticks + 1
        if ($r.Ticks -gt 600) { throw "The window did not finish; last screen: $($w.Screen)" }
        if (-not $w.Shown -or $r.Ticks % 4) { return }
        $press = { param($Name) $ui[$Name].RaiseEvent([System.Windows.RoutedEventArgs]::new([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent)) }
        $shot = {
            param($Name)
            if ($r.Shots -contains $Name) { return }
            $r.Shots = @($r.Shots) + $Name
            if (-not $env:EXLIC_SHOTS) { return }
            $content = $ui.Window.Content
            $bitmap = [System.Windows.Media.Imaging.RenderTargetBitmap]::new([int]$content.ActualWidth, [int]$content.ActualHeight, 96, 96, [System.Windows.Media.PixelFormats]::Pbgra32)
            $visual = [System.Windows.Media.DrawingVisual]::new()
            $context = $visual.RenderOpen()
            $size = [System.Windows.Rect]::new(0, 0, $content.ActualWidth, $content.ActualHeight)
            $context.DrawRectangle([System.Windows.Media.Brushes]::White, $null, $size)
            $context.DrawRectangle([System.Windows.Media.VisualBrush]::new($content), $null, $size)
            $context.Close()
            $bitmap.Render($visual)
            $encoder = [System.Windows.Media.Imaging.PngBitmapEncoder]::new()
            $encoder.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
            $file = [IO.File]::Create((Join-Path $env:EXLIC_SHOTS "$Name.png"))
            $encoder.Save($file); $file.Close()
        }
        switch ($w.Screen) {
            'Welcome' { & $shot '1-welcome'; & $press 'Primary' }
            'Values' {
                & $shot '2-settings'
                $r.AdvancedOpen = $ui.AdvancedBox.IsExpanded
                $r.Names = @($w.Inputs.Keys)
                $r.Focused = [System.Windows.Input.Keyboard]::FocusedElement -eq $w.Inputs.subscriptionId -or $w.Inputs.subscriptionId.IsKeyboardFocusWithin
                $w.Inputs.subscriptionId.SelectedValue = 's2'
                $w.Inputs.skuPartNumber.SelectedValue = 'SPE_E5'
                $w.Inputs.namePrefix.Text = 'good'
                & $press 'Primary'
            }
            'Review' {
                if (-not $w.Previewed) {
                    & $shot '3-permissions'
                    $r.InstallAtFirst = $ui.Primary.IsEnabled
                    $ui.Approve.IsChecked = $true; $ui.Approve.RaiseEvent([System.Windows.RoutedEventArgs]::new([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent))
                    $r.InstallWithoutCount = $ui.Primary.IsEnabled
                    $ui.MembersInput.Text = '4'
                    $r.InstallReady = $ui.Primary.IsEnabled
                    & $press 'Secondary'
                } else {
                    & $shot '4-preview'
                    $r.PreviewText = $ui.Summary.Text
                    $r.StillReady = $ui.Primary.IsEnabled
                    & $press 'Primary'
                }
            }
            'Question' { & $shot '5-question'; $r.Question = $ui.Intro.Text; $r.EnterKey = $w.Choices.Primary; & $press 'Secondary' }
            'Progress' {
                if ($w.Installing) {
                    & $shot '6-installing'
                    $r.StepNames = @($ui.StepList.Children | ForEach-Object { [System.Windows.Automation.AutomationProperties]::GetName($_) })
                    if ($w.Options.Scenario -eq 'close' -and -not $w.Closing) {
                        $w.ConfirmStop = { $true }
                        $ui.Window.Close()
                    }
                }
            }
            'Finish' {
                if ($w.Outcome -eq 'failed') { & $shot '7-failed'; $r.Failure = $ui.FinishText.Text; & $press 'Primary' }
                else { & $shot '8-finished'; $r.Finish = $ui.FinishText.Text; & $press 'Secondary' }
            }
        }
    }

    function Invoke-TestWindow {
        param([string]$Scenario)
        $record = [hashtable]::Synchronized(@{ Shots = @() })
        $options = @{ Root = $script:Root; Scenario = $Scenario; Record = $record; ConfigFile = (Join-Path $script:Root 'ExLic.config.json') }
        $outcome = Show-ExLicSetupWindow -Options $options -Worker $script:FakeWorker -OnTick $script:Person -DeploymentSteps 'Resource providers and resource group', 'Azure resources', 'Permissions for the managed identities', 'Health check'
        @{ outcome = $outcome; record = $record }
    }
}

Describe 'N3: setup window' -Skip:$script:NoWindow {
    It 'takes a person from the settings through a failure and a retry to the end' {
        $run = Invoke-TestWindow 'full'
        $r = $run.record
        $run.outcome | Should -Be 'done'
        $r.Values.subscriptionId | Should -Be 's2'
        $r.Values.namePrefix | Should -Be 'good'
        $r.Values.location | Should -Be 'westeurope'
        $r.AdvancedOpen | Should -BeTrue -Because 'an advanced value has a problem'
        $r.Names | Should -Contain 'alertEmail'
        $r.InstallAtFirst | Should -BeFalse
        $r.InstallWithoutCount | Should -BeFalse
        $r.InstallReady | Should -BeTrue
        $r.First | Should -Be 'preview'
        $r.PreviewText | Should -Match 'Permissions granted'
        $r.PreviewText | Should -Match 'No changes will be made'
        $r.StillReady | Should -BeTrue
        $r.Second | Should -Be 'install'
        $r.Broad | Should -Be 'yes'
        $r.Question | Should -Match 'Grant it anyway'
        $r.EnterKey | Should -Be 'no'
        $r.Failure | Should -Match 'could not be assigned'
        $r.StepNames | Should -Contain 'Resource providers and resource group, done'
        $r.Finish | Should -Match 'storage: ok'
        $r.Runs | Should -Be 2
    }

    It 'runs the real deployment module in the background and reports a cancelled setup' {
        $config = Join-Path $TestDrive 'broken.json'
        Set-Content -LiteralPath $config -Value "{`n  `"location`": oops`n}"
        $record = [hashtable]::Synchronized(@{ Shots = @() })
        $options = @{ Root = $script:Root; Record = $record; ConfigFile = $config; LogPath = (Join-Path $TestDrive 'setup.log') }
        Show-ExLicSetupWindow -Options $options -OnTick $script:Person | Should -Be 'cancelled'
        $record.Question | Should -Match 'line 2'
        Get-Content (Join-Path $TestDrive 'setup.log') -Raw | Should -Match 'not valid JSON'
    }

    It 'stops at a safe point when it is closed during the installation' {
        $run = Invoke-TestWindow 'close'
        $run.outcome | Should -Be 'cancelled'
        $run.record.Stopped | Should -BeTrue
        $run.record.Runs | Should -Be 1
    }
}
