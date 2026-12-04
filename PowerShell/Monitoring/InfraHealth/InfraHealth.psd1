@{
    RootModule        = 'InfraHealth.psm1'
    ModuleVersion     = '1.0.0'
    GUID              = '6f1d7c8e-3b9a-4d2e-9c51-2a7e4b0f8d13'
    Author            = 'Luis Ramirez'
    Description       = 'Unified health checks for Microsoft Azure, Azure Local and Rubrik Security Cloud with HTML dashboard and Teams/Slack alerts.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @(
        'New-HealthResult', 'Invoke-AzGraphQuery', 'Get-AzureHealthStatus', 'Get-AzureLocalHealth',
        'Get-RubrikHealth', 'Add-HealthRunbook', 'ConvertTo-HealthDashboard', 'Send-HealthNotification'
    )
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
    PrivateData       = @{
        PSData = @{
            Tags       = @('Azure', 'AzureLocal', 'AzureStackHCI', 'Rubrik', 'Monitoring', 'Health')
            ProjectUri = 'https://github.com/MiloGoodbarrel/automation-portfolio'
        }
    }
}
