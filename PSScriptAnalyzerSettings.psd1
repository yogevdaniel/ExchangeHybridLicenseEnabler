@{
    ExcludeRules = @(
        # Unattended engine internals; the interactive deploy/remove scripts implement -WhatIf.
        'PSUseShouldProcessForStateChangingFunctions',
        'PSUseSingularNouns',
        'PSAvoidUsingPositionalParameters',
        # False positive for parameters used inside script blocks.
        'PSReviewUnusedParameter',
        # Interactive console scripts.
        'PSAvoidUsingWriteHost',
        'PSProvideCommentHelp',
        # Test fakes share state through a global.
        'PSAvoidGlobalVars'
    )
}
