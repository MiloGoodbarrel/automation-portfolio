<#
Copyright (c) 2018-2026 Luis Ramirez. All rights reserved.
GitHub: https://github.com/MiloGoodbarrel/automation-portfolio

.SYNOPSIS
Report MFA registration status for users.

.DESCRIPTION
Uses Microsoft Graph Reports to list user MFA registration details.

.PARAMETER Connect
Connect to Microsoft Graph before running.

.EXAMPLE
.
Get-EntraMFARegistrationReport.ps1

.NOTES
Author: Luis Ramirez
Requires Microsoft.Graph.Reports with AuditLog.Read.All and Reports.Read.All,
and an Entra ID P1/P2 license (userRegistrationDetails is a premium report).

Author: Luis Ramirez
#>
#Requires -Modules Microsoft.Graph.Authentication, Microsoft.Graph.Reports

[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [switch]$Connect
)

if ($Connect) {
    Connect-MgGraph -Scopes "AuditLog.Read.All", "Reports.Read.All"
}

Get-MgReportAuthenticationMethodsUserRegistrationDetail -All | Select-Object `
    UserDisplayName,
    UserPrincipalName,
    IsMfaRegistered,
    IsMfaCapable,
    IsPasswordlessCapable,
    IsSsprCapable,
    IsSsprEnabled,
    DefaultMfaMethod,
    MethodsRegistered,
    LastUpdatedDateTime
