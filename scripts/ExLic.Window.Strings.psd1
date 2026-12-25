# All text of the setup window. Field labels and help come from the schema in ExLic.Setup.psm1.
@{
    Title               = 'Exchange Hybrid License Enabler setup'
    Steps               = @('Welcome', 'Settings', 'Permissions', 'Install', 'Finish')

    WelcomeTitle        = 'Welcome'
    WelcomeText         = "This installs the web app and the engine that license hybrid users gradually, without creating duplicate cloud mailboxes.`n`nYou need an administrator account for Microsoft Entra ID, Exchange Online and an Azure subscription. You will sign in up to three times. How the app works day to day is set later, in the web app."
    ConfigNone          = 'No values are filled in the configuration file. You will be asked for them.'
    ConfigLoaded        = '{0} value(s) will be used from {1}.'
    ConfigError         = 'The configuration file cannot be used: {0}'
    LoadConfig          = '_Load configuration file...'
    SignIn              = '_Sign in'

    ValuesTitle         = 'Settings'
    ValuesText          = 'Check the values and continue. Everything else has a recommended default.'
    ValuesProblems      = 'Some values need attention. The reason is shown under each one.'
    Advanced            = '_Advanced options'
    ChooseValue         = 'Choose a value.'
    NotSet              = '(not set)'
    Continue            = '_Continue'

    ReviewTitle         = 'Permissions and summary'
    ReviewText          = 'Read what will be created and which permissions will be granted.'
    ReviewApprove       = 'I _approve granting these permissions'
    ReviewMembers       = "Group '{0}' already has {1} member(s). Installing gives all of them a mailbox license at once, without preflight. Type {1} to accept this."
    ReviewMembersLabel  = 'Number of members to license'
    PreviewTitle        = 'Preview: what would change'
    Preview             = '_Preview'
    Install             = '_Install'
    Back                = '_Back'

    InstallTitle        = 'Installing'
    InstallText         = 'This usually takes 15 to 30 minutes. You can keep working; leave this window and the PowerShell window open.'
    WorkingTitle        = 'Working'
    WorkingText         = 'Complete the sign-in windows that open. They can appear behind this window.'
    Elapsed             = 'Elapsed: {0}'
    Details             = '_Details'
    OpenLog             = 'Open _log'
    StepWaiting         = 'waiting'
    StepRunning         = 'running'
    StepDone            = 'done'

    DoneTitle           = 'Installation complete'
    DoneText            = 'One step is left: open the web app and complete First Setup. Until then, nothing is added or deleted.'
    PreviewDoneTitle    = 'Preview complete'
    PreviewDoneText     = 'Nothing was changed.'
    CancelledTitle      = 'Cancelled'
    CancelledText       = 'Nothing more will be changed.'
    FailedTitle         = 'Setup stopped'
    FailedText          = 'Fix the problem and try again. Completed steps are reused.'
    OpenWebApp          = '_Open the web app'
    SaveConfig          = 'Save _values to a file...'
    Saved               = 'Saved to {0}. Approvals are not saved.'
    Retry               = '_Try again'
    Close               = '_Close'

    Yes                 = '_Yes'
    No                  = '_No'
    choices             = @{
        retry               = '_Try again'
        deviceCode          = '_Use a code instead'
        cancel              = '_Cancel'
        continueWithoutFile = 'Continue _without the file'
    }
    StopTitle           = 'Stop the installation?'
    StopText            = 'Setup stops after the current request. Running it again continues from the completed steps.'
    Stop                = '_Stop'
    KeepGoing           = '_Keep going'
    Stopping            = 'Stopping after the current request...'
}
