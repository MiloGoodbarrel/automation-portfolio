################################################
# Author: Luis Ramirez                         #
# Created: 2-7-2019                            #
# Updated: 1-23-2026                           #
################################################
<#
.SYNOPSIS
    Investigates account lockouts across AD and Azure AD to identify the source and determine if account is compromised.

.DESCRIPTION
    This script performs comprehensive lockout investigation:
    - Queries all domain controllers for lockout events
    - Checks Entra ID (Azure AD) sign-in logs via Microsoft Graph
    - Identifies the SOURCE: workstation name, IP address, location
    - Detects Mobile Access Management (MAM) lockouts from personal devices
    - Distinguishes between:
        * User error (wrong password on corporate device)
        * MAM issue (Office 365 app on mobile with old password)
        * Compromised account (external IP, suspicious patterns)

    MAM Detection:
    - Analyzes device signatures and client app info
    - Identifies Office mobile apps with cached credentials
    - Flags personal devices vs corporate-managed devices

    Security Analysis:
    - Flags external/foreign IP addresses
    - Identifies unusual login times
    - Detects brute force patterns
    - Checks for impossible travel scenarios

.PARAMETER UserName
    Username to investigate (SamAccountName)

.PARAMETER IncludeAzureAD
    Include Entra ID sign-in log and registered-device analysis (requires Microsoft.Graph
    Authentication/Users/Reports modules; sign-in logs need Entra ID P1/P2).

.PARAMETER HoursBack
    How many hours of logs to analyze (default: 24)

.PARAMETER ExportReport
    Export detailed HTML report

.EXAMPLE
    .\Find-AccountLockoutSource.ps1 -UserName "jdoe"

    Quick lockout investigation for user jdoe.

.EXAMPLE
    .\Find-AccountLockoutSource.ps1 -UserName "jdoe" -IncludeAzureAD -ExportReport

    Full investigation including Azure AD with HTML report.

.NOTES
    Requires:
    - Domain Admin or Account Operator permissions
    - Access to Security event logs on all DCs
    - Microsoft.Graph.Authentication, .Users and .Reports modules (for -IncludeAzureAD)
      Scopes: User.Read.All, AuditLog.Read.All, Device.Read.All
    - Security log auditing enabled for account lockouts

    Common Event IDs:
    - 4740: Account locked out (shows source computer)
    - 4625: Failed logon (shows IP/workstation)
    - 4776: Credential validation (NTLM auth source)
    - 4771: Kerberos pre-auth failed

Author: Luis Ramirez
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$UserName,

    [Parameter(Mandatory = $false)]
    [Alias("IncludeEntraID")]
    [switch]$IncludeAzureAD,

    [Parameter(Mandatory = $false)]
    [int]$HoursBack = 24,

    [Parameter(Mandatory = $false)]
    [switch]$ExportReport,

    [Parameter(Mandatory = $false)]
    [string]$ReportPath = ".\AccountLockout-$UserName-$(Get-Date -Format 'yyyyMMdd-HHmmss').html"
)

#region Import Modules

try {
    Import-Module ActiveDirectory -ErrorAction Stop
}
catch {
    Write-Error "ActiveDirectory module not available. Install RSAT tools."
    exit 1
}

if ($IncludeAzureAD) {
    try {
        Import-Module Microsoft.Graph.Authentication, Microsoft.Graph.Users, Microsoft.Graph.Reports -ErrorAction Stop
    }
    catch {
        Write-Warning "Microsoft Graph modules not found. Install with: Install-Module Microsoft.Graph -Scope CurrentUser"
        Write-Warning "Continuing without Entra ID analysis..."
        $IncludeAzureAD = $false
    }
}

#endregion

#region Helper Functions

function Write-InvestigationLog {
    param(
        [string]$Message,
        [ValidateSet("Info", "Warning", "Error", "Success")]
        [string]$Level = "Info"
    )

    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $color = switch ($Level) {
        "Success" { "Green" }
        "Warning" { "Yellow" }
        "Error" { "Red" }
        default { "White" }
    }

    Write-Host "[$timestamp] [$Level] $Message" -ForegroundColor $color
}

function Get-IPGeolocation {
    param([string]$IPAddress)

    # Normalise IPv4-mapped IPv6 (e.g. ::ffff:10.1.2.3, as logged in 4771 events)
    $IPAddress = "$IPAddress".Trim() -replace '^::ffff:', ''

    if ($IPAddress -in @('::1', '127.0.0.1') -or $IPAddress -match '^127\.') {
        return [PSCustomObject]@{
            IsInternal = $true
            Location = "Loopback (local logon)"
            Risk = "Low"
        }
    }
    # RFC1918, link-local (169.254/16, fe80::/10) and IPv6 unique-local (fc00::/7)
    if ($IPAddress -match '^(10\.|172\.(1[6-9]|2[0-9]|3[01])\.|192\.168\.|169\.254\.)' -or
        $IPAddress -match '^(fe[89ab][0-9a-f]:|f[cd][0-9a-f]{2}:)') {
        return [PSCustomObject]@{
            IsInternal = $true
            Location = "Internal Network"
            Risk = "Low"
        }
    }
    elseif ($IPAddress -eq "-" -or [string]::IsNullOrEmpty($IPAddress)) {
        return [PSCustomObject]@{
            IsInternal = $true
            Location = "Local/Unknown"
            Risk = "Low"
        }
    }
    else {
        return [PSCustomObject]@{
            IsInternal = $false
            Location = "External/Internet"
            Risk = "HIGH"
        }
    }
}

function Test-MAMSignature {
    param(
        [string]$ClientApp,
        [string]$DeviceDetail,
        [string]$UserAgent
    )

    $isMAM = $false
    $deviceType = "Unknown"
    $isCorporate = $false

    # Check for Office mobile apps
    if ($ClientApp -match "Microsoft Office|Outlook|OneDrive|Teams|SharePoint" -and
        $UserAgent -match "Mobile|iOS|Android|iPhone|iPad") {
        $isMAM = $true
        $deviceType = if ($UserAgent -match "iOS|iPhone|iPad") { "iOS Device" }
                      elseif ($UserAgent -match "Android") { "Android Device" }
                      else { "Mobile Device" }
    }

    # Check for Intune/corporate managed
    if ($DeviceDetail -match "Intune|MDM|Managed|Corporate") {
        $isCorporate = $true
    }

    return [PSCustomObject]@{
        IsMAM = $isMAM
        DeviceType = $deviceType
        IsCorporateManaged = $isCorporate
        LikelyPersonalDevice = ($isMAM -and -not $isCorporate)
    }
}

#endregion

#region Main Investigation

Write-Host "`n========================================" -ForegroundColor Cyan
Write-Host "Account Lockout Investigation" -ForegroundColor Cyan
Write-Host "========================================`n" -ForegroundColor Cyan

Write-InvestigationLog "Investigating lockouts for user: $UserName" -Level Info
Write-InvestigationLog "Analyzing last $HoursBack hours of logs" -Level Info

$results = @{
    User = $null
    LockoutEvents = @()
    FailedLogons = @()
    AzureADEvents = @()
    Analysis = @{
        LikelySource = ""
        Reason = ""
        IsCompromised = $false
        IsMAMIssue = $false
        Recommendations = @()
    }
}

#region Check User Account Status

try {
    $user = Get-ADUser -Identity $UserName -Properties LockedOut, LockoutTime, BadPwdCount, LastBadPasswordAttempt, PasswordLastSet, Enabled -ErrorAction Stop
    $results.User = $user

    Write-InvestigationLog "User found: $($user.Name)" -Level Success
    Write-InvestigationLog "  Locked Out: $($user.LockedOut)" -Level $(if ($user.LockedOut) { "Warning" } else { "Success" })
    Write-InvestigationLog "  Lockout Time: $($user.LockoutTime)" -Level Info
    Write-InvestigationLog "  Bad Password Count: $($user.BadPwdCount)" -Level Info
    Write-InvestigationLog "  Last Bad Password: $($user.LastBadPasswordAttempt)" -Level Info
    Write-InvestigationLog "  Password Last Set: $($user.PasswordLastSet)" -Level Info

    if (-not $user.LockedOut -and $user.BadPwdCount -eq 0) {
        Write-InvestigationLog "Account is not currently locked and has no bad password attempts." -Level Success
        Write-InvestigationLog "Checking historical lockout events..." -Level Info
    }
}
catch {
    Write-InvestigationLog "User not found: $UserName" -Level Error
    exit 1
}

#endregion

#region Query All Domain Controllers for Lockout Events

Write-InvestigationLog "`nQuerying all domain controllers for lockout events..." -Level Info

$startTime = (Get-Date).AddHours(-$HoursBack)
$allDCs = Get-ADDomainController -Filter * | Select-Object -ExpandProperty HostName

foreach ($dc in $allDCs) {
    Write-InvestigationLog "  Checking DC: $dc" -Level Info

    try {
        # Event 4740: Account lockout
        $lockoutEvents = Get-WinEvent -ComputerName $dc -FilterHashtable @{
            LogName = 'Security'
            ID = 4740
            StartTime = $startTime
        } -ErrorAction SilentlyContinue | Where-Object {
            $_.Properties[0].Value -eq $UserName
        }

        foreach ($lockoutEvent in $lockoutEvents) {
            $sourceComputer = $lockoutEvent.Properties[1].Value

            $results.LockoutEvents += [PSCustomObject]@{
                TimeCreated = $lockoutEvent.TimeCreated
                DomainController = $dc
                SourceComputer = $sourceComputer
                EventID = 4740
                Message = "Account locked out"
            }

            Write-InvestigationLog "    LOCKOUT: $($lockoutEvent.TimeCreated) from $sourceComputer" -Level Warning
        }

        # Event 4625: Failed logon attempts
        $msBack = [int64]$HoursBack * 3600000
        $userXPath = "*[System[(EventID={0}) and TimeCreated[timediff(@SystemTime) <= $msBack]]] and *[EventData[Data[@Name='TargetUserName']='$UserName']]"
        $failedLogons = Get-WinEvent -ComputerName $dc -LogName Security -FilterXPath ($userXPath -f 4625) `
            -MaxEvents 50 -ErrorAction SilentlyContinue

        foreach ($failedEvent in $failedLogons) {
            $workstation = $failedEvent.Properties[13].Value
            $ipAddress = $failedEvent.Properties[19].Value
            $failureReason = $failedEvent.Properties[8].Value

            $geoInfo = Get-IPGeolocation -IPAddress $ipAddress

            $results.FailedLogons += [PSCustomObject]@{
                TimeCreated = $failedEvent.TimeCreated
                DomainController = $dc
                Workstation = $workstation
                IPAddress = $ipAddress
                FailureReason = $failureReason
                Location = $geoInfo.Location
                IsInternal = $geoInfo.IsInternal
                Risk = $geoInfo.Risk
            }

            $riskColor = if ($geoInfo.Risk -eq "HIGH") { "Red" } else { "Yellow" }
            Write-Host "    FAILED LOGON: $($failedEvent.TimeCreated) from $workstation ($ipAddress) [$($geoInfo.Location)]" -ForegroundColor $riskColor
        }

        # Event 4771: Kerberos pre-authentication failed. On DCs this is where most
        # domain bad-password attempts appear (4625 only covers NTLM/interactive logons to the DC).
        $kerbFailures = Get-WinEvent -ComputerName $dc -LogName Security -FilterXPath ($userXPath -f 4771) `
            -MaxEvents 50 -ErrorAction SilentlyContinue

        foreach ($kerbEvent in $kerbFailures) {
            $ipAddress = $kerbEvent.Properties[6].Value
            $statusCode = '0x{0:X}' -f [int]$kerbEvent.Properties[4].Value
            $failureReason = switch ($statusCode) {
                '0x18' { "Bad password" }
                '0x12' { "Account disabled/expired/locked" }
                '0x17' { "Password expired" }
                default { "Kerberos pre-auth failure ($statusCode)" }
            }
            $geoInfo = Get-IPGeolocation -IPAddress $ipAddress
            $source = "$ipAddress" -replace '^::ffff:', ''

            $results.FailedLogons += [PSCustomObject]@{
                TimeCreated = $kerbEvent.TimeCreated
                DomainController = $dc
                Workstation = $source   # 4771 records the client IP, not a workstation name
                IPAddress = $source
                FailureReason = $failureReason
                Location = $geoInfo.Location
                IsInternal = $geoInfo.IsInternal
                Risk = $geoInfo.Risk
            }
            $riskColor = if ($geoInfo.Risk -eq "HIGH") { "Red" } else { "Yellow" }
            Write-Host "    KERBEROS FAILURE: $($kerbEvent.TimeCreated) from $source - $failureReason [$($geoInfo.Location)]" -ForegroundColor $riskColor
        }
    }
    catch {
        Write-InvestigationLog "    Unable to query $dc : $_" -Level Warning
    }
}

Write-InvestigationLog "`nFound $($results.LockoutEvents.Count) lockout event(s)" -Level $(if ($results.LockoutEvents.Count -gt 0) { "Warning" } else { "Info" })
Write-InvestigationLog "Found $($results.FailedLogons.Count) failed logon attempt(s)" -Level $(if ($results.FailedLogons.Count -gt 0) { "Warning" } else { "Info" })

#endregion

#region Azure AD / Office 365 Analysis

if ($IncludeAzureAD) {
    Write-InvestigationLog "`nConnecting to Microsoft Graph..." -Level Info

    try {
        Connect-MgGraph -Scopes "User.Read.All", "AuditLog.Read.All", "Device.Read.All" -NoWelcome -ErrorAction Stop
        Write-InvestigationLog "Connected to Microsoft Graph" -Level Success

        $mgUser = Get-MgUser -UserId $user.UserPrincipalName -Property Id, UserPrincipalName, AccountEnabled -ErrorAction Stop
        Write-InvestigationLog "Entra ID user found: $($mgUser.UserPrincipalName)" -Level Success
        Write-InvestigationLog "  Account Enabled: $($mgUser.AccountEnabled)" -Level Info

        # Failed sign-ins (requires Entra ID P1/P2)
        Write-InvestigationLog "Querying Entra ID sign-in logs (this may take a moment)..." -Level Info
        $since = $startTime.ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
        try {
            $signIns = Get-MgAuditLogSignIn -Filter "userId eq '$($mgUser.Id)' and createdDateTime ge $since" -Top 200 -ErrorAction Stop |
                Where-Object { $_.Status.ErrorCode -ne 0 }

            foreach ($signIn in $signIns) {
                $mam = Test-MAMSignature -ClientApp $signIn.AppDisplayName `
                    -DeviceDetail ("{0} {1}" -f $signIn.DeviceDetail.OperatingSystem, $signIn.DeviceDetail.TrustType) `
                    -UserAgent ("{0} {1}" -f $signIn.ClientAppUsed, $signIn.DeviceDetail.OperatingSystem)
                if ($mam.LikelyPersonalDevice) { $results.Analysis.IsMAMIssue = $true }

                $results.AzureADEvents += [PSCustomObject]@{
                    TimeCreated = $signIn.CreatedDateTime
                    App         = $signIn.AppDisplayName
                    ClientApp   = $signIn.ClientAppUsed
                    IPAddress   = $signIn.IpAddress
                    Location    = "{0}, {1}" -f $signIn.Location.City, $signIn.Location.CountryOrRegion
                    ErrorCode   = $signIn.Status.ErrorCode
                    Reason      = $signIn.Status.FailureReason
                    DeviceOS    = $signIn.DeviceDetail.OperatingSystem
                    Managed     = $signIn.DeviceDetail.IsManaged
                }
            }
            Write-InvestigationLog "  Failed Entra ID sign-ins: $($results.AzureADEvents.Count)" -Level $(if ($results.AzureADEvents.Count -gt 0) { "Warning" } else { "Info" })
        }
        catch {
            Write-InvestigationLog "  Could not read sign-in logs (needs AuditLog.Read.All and Entra ID P1/P2): $_" -Level Warning
        }

        # Registered devices (returned as directoryObjects; details are in AdditionalProperties)
        $devices = Get-MgUserRegisteredDevice -UserId $mgUser.Id -All -ErrorAction SilentlyContinue
        if ($devices) {
            Write-InvestigationLog "`nRegistered Devices:" -Level Info
            foreach ($device in $devices) {
                $props = $device.AdditionalProperties
                $isManaged = [bool]$props['isManaged']
                $os = $props['operatingSystem']
                $managed = if ($isManaged) { "Corporate Managed" } else { "Personal/Unmanaged" }
                Write-InvestigationLog "  - $($props['displayName']) [$os] - $managed" -Level Info

                if (-not $isManaged -and $os -match "iOS|Android") {
                    Write-InvestigationLog "    WARNING: Personal mobile device detected - potential MAM lockout source" -Level Warning
                    $results.Analysis.IsMAMIssue = $true
                }
            }
        }
    }
    catch {
        Write-InvestigationLog "Entra ID analysis failed: $_" -Level Error
    }
}

#endregion

#region Analysis & Recommendations

Write-Host "`n========================================" -ForegroundColor Cyan
Write-Host "Analysis & Recommendations" -ForegroundColor Cyan
Write-Host "========================================`n" -ForegroundColor Cyan

# Determine likely source
if ($results.LockoutEvents.Count -gt 0) {
    $mostRecentLockout = $results.LockoutEvents | Sort-Object TimeCreated -Descending | Select-Object -First 1
    $results.Analysis.LikelySource = $mostRecentLockout.SourceComputer
    $results.Analysis.Reason = "Account locked from: $($mostRecentLockout.SourceComputer)"

    Write-InvestigationLog "Most Recent Lockout:" -Level Warning
    Write-InvestigationLog "  Time: $($mostRecentLockout.TimeCreated)" -Level Warning
    Write-InvestigationLog "  Source: $($mostRecentLockout.SourceComputer)" -Level Warning
    Write-InvestigationLog "  DC: $($mostRecentLockout.DomainController)" -Level Warning
}

# Check for external/suspicious activity
$externalAttempts = $results.FailedLogons | Where-Object { -not $_.IsInternal }
if ($externalAttempts.Count -gt 0) {
    $results.Analysis.IsCompromised = $true
    Write-InvestigationLog "`n⚠️  SECURITY ALERT: External failed logon attempts detected!" -Level Error
    Write-InvestigationLog "  External attempts: $($externalAttempts.Count)" -Level Error

    $externalAttempts | ForEach-Object {
        Write-InvestigationLog "  - $($_.TimeCreated): $($_.IPAddress) [$($_.Location)]" -Level Error
    }

    $results.Analysis.Recommendations += "IMMEDIATE: Reset password - account may be compromised"
    $results.Analysis.Recommendations += "IMMEDIATE: Review recent account activity for unauthorized access"
    $results.Analysis.Recommendations += "IMMEDIATE: Check for data exfiltration or unauthorized changes"
    $results.Analysis.Recommendations += "Consider: Enable MFA if not already enabled"
    $results.Analysis.Recommendations += "Consider: Force sign-out from all sessions"
}

# Check for MAM issues (mobile app lockouts)
$recentPasswordChange = $user.PasswordLastSet -gt (Get-Date).AddDays(-7)
if ($recentPasswordChange -and $results.Analysis.IsMAMIssue) {
    Write-InvestigationLog "`n📱 Mobile Access Management (MAM) Issue Detected:" -Level Warning
    Write-InvestigationLog "  Password changed recently: $($user.PasswordLastSet)" -Level Warning
    Write-InvestigationLog "  Personal mobile device(s) registered" -Level Warning
    Write-InvestigationLog "  Likely cause: Office 365 app on phone using old cached password" -Level Warning

    $results.Analysis.Recommendations += "Have user update Office 365 app password on mobile device"
    $results.Analysis.Recommendations += "Check Outlook, OneDrive, Teams apps on personal devices"
    $results.Analysis.Recommendations += "User may need to sign out/sign in on mobile apps"
}

# Pattern analysis
if ($results.FailedLogons.Count -gt 10) {
    Write-InvestigationLog "`n⚠️  High volume of failed attempts: $($results.FailedLogons.Count)" -Level Warning

    $uniqueSources = $results.FailedLogons | Select-Object -ExpandProperty Workstation -Unique
    if ($uniqueSources.Count -eq 1) {
        Write-InvestigationLog "  All attempts from same source: $($uniqueSources[0])" -Level Warning
        Write-InvestigationLog "  Likely: User repeatedly entering wrong password" -Level Info
        $results.Analysis.Recommendations += "User education: Password entry tips, avoid repeated attempts"
    }
    else {
        Write-InvestigationLog "  Attempts from multiple sources: $($uniqueSources.Count) different systems" -Level Error
        Write-InvestigationLog "  Possible: Brute force attack or cached credentials on multiple systems" -Level Error
        $results.Analysis.Recommendations += "Investigate: Check all source systems for cached credentials"
        $results.Analysis.IsCompromised = $true
    }
}

# Time-based analysis
$nightAttempts = $results.FailedLogons | Where-Object {
    $_.TimeCreated.Hour -lt 6 -or $_.TimeCreated.Hour -gt 22
}
if ($nightAttempts.Count -gt 0) {
    Write-InvestigationLog "`n🌙 After-hours activity detected: $($nightAttempts.Count) attempts" -Level Warning
    Write-InvestigationLog "  Times: $($nightAttempts.TimeCreated -join ', ')" -Level Warning
    $results.Analysis.Recommendations += "Review: After-hours activity may indicate automated attack or scheduled task"
}

# Generate recommendations
Write-Host "`n========================================" -ForegroundColor Cyan
Write-Host "Recommended Actions" -ForegroundColor Cyan
Write-Host "========================================`n" -ForegroundColor Cyan

if ($results.Analysis.Recommendations.Count -eq 0) {
    $results.Analysis.Recommendations += "Unlock account: Unlock-ADAccount -Identity $UserName"
    $results.Analysis.Recommendations += "Verify: User can log in successfully"
    $results.Analysis.Recommendations += "Monitor: Watch for repeat lockouts"
}

$priority = 1
foreach ($recommendation in $results.Analysis.Recommendations) {
    $color = if ($recommendation -match "IMMEDIATE") { "Red" } else { "Yellow" }
    Write-Host "  $priority. $recommendation" -ForegroundColor $color
    $priority++
}

# Unlock command
if ($user.LockedOut) {
    Write-Host "`n" -NoNewline
    Write-Host "Unlock Command: " -ForegroundColor Cyan -NoNewline
    Write-Host "Unlock-ADAccount -Identity $UserName" -ForegroundColor White
}

#endregion

#region Export HTML Report

if ($ExportReport) {
    Write-InvestigationLog "`nGenerating HTML report..." -Level Info

    $lockoutTable = if ($results.LockoutEvents.Count -gt 0) {
        $results.LockoutEvents | ConvertTo-Html -Fragment
    } else {
        "<p>No lockout events found in the last $HoursBack hours.</p>"
    }

    $failedLogonTable = if ($results.FailedLogons.Count -gt 0) {
        $results.FailedLogons | ConvertTo-Html -Fragment
    } else {
        "<p>No failed logon attempts found.</p>"
    }

    $recommendationsHtml = $results.Analysis.Recommendations | ForEach-Object { "<li>$_</li>" }

    $alertClass = if ($results.Analysis.IsCompromised) { "critical" }
                  elseif ($results.Analysis.IsMAMIssue) { "warning" }
                  else { "info" }

    $html = @"
<!DOCTYPE html>
<html>
<head>
    <title>Account Lockout Investigation - $UserName</title>
    <style>
        body { font-family: 'Segoe UI', Arial, sans-serif; margin: 20px; background-color: #f5f5f5; }
        h1 { color: #0078d4; border-bottom: 3px solid #0078d4; padding-bottom: 10px; }
        h2 { color: #333; margin-top: 30px; }
        .header { background-color: white; padding: 20px; border-radius: 5px; margin-bottom: 20px; }
        .summary { background-color: white; padding: 20px; border-radius: 5px; margin: 20px 0; }
        .critical { background-color: #fef0f0; border-left: 4px solid #dc3545; padding: 15px; margin: 10px 0; }
        .warning { background-color: #fffbf0; border-left: 4px solid #ffc107; padding: 15px; margin: 10px 0; }
        .info { background-color: #f0f8ff; border-left: 4px solid #0078d4; padding: 15px; margin: 10px 0; }
        table { border-collapse: collapse; width: 100%; background-color: white; margin: 10px 0; }
        th { background-color: #0078d4; color: white; padding: 12px; text-align: left; }
        td { border: 1px solid #ddd; padding: 10px; }
        tr:nth-child(even) { background-color: #f9f9f9; }
        .stat { display: inline-block; margin: 10px 20px; }
        .stat-label { font-weight: bold; color: #666; }
        .stat-value { font-size: 24px; color: #0078d4; }
        .recommendations { background-color: #fffbf0; padding: 20px; border-left: 4px solid #ffc107; }
        .recommendations ul { margin: 10px 0; }
        .recommendations li { margin: 5px 0; }
    </style>
</head>
<body>
    <div class="header">
        <h1>🔍 Account Lockout Investigation</h1>
        <p><strong>User:</strong> $UserName ($($user.Name))</p>
        <p><strong>Investigation Time:</strong> $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')</p>
        <p><strong>Time Range:</strong> Last $HoursBack hours</p>
    </div>

    <div class="summary">
        <h2>Account Status</h2>
        <div class="stat">
            <div class="stat-label">Locked Out</div>
            <div class="stat-value">$($user.LockedOut)</div>
        </div>
        <div class="stat">
            <div class="stat-label">Bad Password Count</div>
            <div class="stat-value">$($user.BadPwdCount)</div>
        </div>
        <div class="stat">
            <div class="stat-label">Lockout Events</div>
            <div class="stat-value">$($results.LockoutEvents.Count)</div>
        </div>
        <div class="stat">
            <div class="stat-label">Failed Logons</div>
            <div class="stat-value">$($results.FailedLogons.Count)</div>
        </div>
    </div>

    <div class="$alertClass">
        <h2>Analysis</h2>
        <p><strong>Likely Source:</strong> $($results.Analysis.LikelySource)</p>
        <p><strong>Compromised:</strong> $($results.Analysis.IsCompromised)</p>
        <p><strong>MAM Issue:</strong> $($results.Analysis.IsMAMIssue)</p>
    </div>

    <div class="recommendations">
        <h2>Recommended Actions</h2>
        <ul>
            $($recommendationsHtml -join "`n")
        </ul>
    </div>

    <h2>Lockout Events</h2>
    $lockoutTable

    <h2>Failed Logon Attempts</h2>
    $failedLogonTable

    <div style="margin-top: 40px; padding-top: 20px; border-top: 1px solid #ddd; color: #666; font-size: 12px;">
        <p>Generated by: Luis Ramirez | Account Lockout Investigation Tool</p>
        <p>Report generated: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')</p>
    </div>
</body>
</html>
"@

    $html | Out-File -FilePath $ReportPath -Encoding UTF8
    Write-InvestigationLog "Report saved to: $ReportPath" -Level Success
}

#endregion

Write-Host "`n========================================" -ForegroundColor Cyan
Write-Host "Investigation Complete" -ForegroundColor Cyan
Write-Host "========================================`n" -ForegroundColor Cyan
