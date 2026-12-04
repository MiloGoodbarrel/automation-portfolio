@{
    # CI fails on Error-severity findings only. Warnings are reported but not blocking
    # yet, so the existing scripts can be cleaned up incrementally.
    Severity     = @('Error', 'Warning')

    ExcludeRules = @(
        # Interactive console scripts intentionally use coloured Write-Host output
        'PSAvoidUsingWriteHost',
        # Script-level helper names (Write-Log, Set-RequestField, ...) are not exported cmdlets
        'PSUseApprovedVerbs',
        'PSUseShouldProcessForStateChangingFunctions',
        'PSUseSingularNouns',
        # Remote helper functions take a SecureString password plus a user name for
        # services/tasks/app pools, which require them separately (not a PSCredential)
        'PSAvoidUsingUsernameAndPasswordParams'
    )
}
