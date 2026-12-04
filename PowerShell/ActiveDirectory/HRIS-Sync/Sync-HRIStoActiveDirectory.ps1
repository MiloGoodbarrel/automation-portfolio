################################################
# Author: Luis Ramirez                         #
# Created: 3-21-2019                           #
# Updated: 12-4-2026                           #
################################################
<#
.SYNOPSIS
    Synchronizes an HRIS export (Workday, ADP, BambooHR, ...) with Active Directory.

.DESCRIPTION
    - Creates accounts for active employees that are not in AD
    - Updates Title, Department, Manager and mail for existing employees
    - Separations (Status = Terminated, or a TerminationDate that has passed) are
      written to an approval report; they are only disabled when -ApproveSeparations
      is supplied (Layer 5 below)
    - Employees with an EmployeeID in AD but missing from the export are REPORTED
      for review, never disabled automatically (a partial export must not cause outages)

    5-layer safety system - an AD account is never modified if it:
      1. is listed in the exclusion list (UserPrincipalName or SamAccountName)
      2. matches a protected name prefix (svc_, svc-, admin_, SA-, DA-, template_ ...)
         Prefixes include a delimiter so "Sarah" or "Daniel" never match "SA-"/"DA-"
      3. lives outside -ManagedUserOUs
      4. has a ServicePrincipalName, adminCount=1 (protected/privileged), or no EmployeeID
      5. would be disabled without -ApproveSeparations

    Additional guards: required CSV columns are validated, duplicate EmployeeIDs abort
    the run, and if separations exceed -MaxSeparationPercent of managed accounts the
    run aborts before making ANY change (protects against truncated/garbled exports).

.PARAMETER CsvPath
    HR export. Columns: EmployeeID, FirstName, LastName, Email, Department, Title,
    Manager (manager's email), HireDate, TerminationDate, Status (Active/Terminated)

.PARAMETER ExclusionListPath
    CSV with a UserPrincipalName column (accounts never touched). See exclusion-list.csv.

.PARAMETER DepartmentMapPath
    Optional CSV: Department,TemplateAccount. New users are added to the template
    account's groups.

.PARAMETER ApproveSeparations
    Actually disable the separations listed in the approval report. Without it,
    separations are only reported.

.EXAMPLE
    .\Sync-HRIStoActiveDirectory.ps1 -CsvPath .\sample-hr-export.csv -WhatIf

.EXAMPLE
    .\Sync-HRIStoActiveDirectory.ps1 -CsvPath C:\HR\daily.csv -ExclusionListPath .\exclusion-list.csv -Verbose

.EXAMPLE
    .\Sync-HRIStoActiveDirectory.ps1 -CsvPath C:\HR\daily.csv -ApproveSeparations -MailTo it-security@company.com -SMTPServer smtp.company.com

.NOTES
    Author: Luis Ramirez
    Requires the ActiveDirectory module and rights to create, modify, disable and move users.
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory = $true)]
    [Alias("HRISExportFile")]
    [string]$CsvPath,

    [Parameter(Mandatory = $false)]
    [string]$ExclusionListPath,

    [Parameter(Mandatory = $false)]
    [Alias("DepartmentMapFile")]
    [string]$DepartmentMapPath,

    [Parameter(Mandatory = $false)]
    [string]$NewUserOU = "OU=Users,DC=contoso,DC=com",

    [Parameter(Mandatory = $false)]
    [string]$DisabledUserOU = "OU=Disabled,OU=Users,DC=contoso,DC=com",

    [Parameter(Mandatory = $false)]
    [string[]]$ManagedUserOUs,

    [Parameter(Mandatory = $false)]
    [string[]]$ProtectedPrefixes = @("svc_", "svc-", "admin_", "adm-", "test_",
        "SA-", "DA-", "GA-", "PA-", "EA-", "ADMIN-", "template_", "tmpl_"),

    [Parameter(Mandatory = $false)]
    [ValidateRange(0, 100)]
    [double]$MaxSeparationPercent = 5,

    [Parameter(Mandatory = $false)]
    [switch]$ApproveSeparations,

    [Parameter(Mandatory = $false)]
    [switch]$Force,

    [Parameter(Mandatory = $false)]
    [string]$LogPath = (Join-Path $PSScriptRoot "Logs"),

    [Parameter(Mandatory = $false)]
    [string]$MailTo,

    [Parameter(Mandatory = $false)]
    [string]$SMTPServer
)

#region Setup

$runStamp = Get-Date -Format 'yyyyMMdd-HHmmss'
if (-not (Test-Path $LogPath)) { New-Item -ItemType Directory -Path $LogPath -Force | Out-Null }
$logFile = Join-Path $LogPath "HRIS-AD-Sync-$runStamp.log"
$actionsFile = Join-Path $LogPath "HRIS-AD-Sync-$runStamp-actions.csv"
$approvalFile = Join-Path $LogPath "HRIS-AD-Sync-$runStamp-separations-pending.csv"
$reviewFile = Join-Path $LogPath "HRIS-AD-Sync-$runStamp-missing-from-export.csv"
$actions = New-Object System.Collections.Generic.List[object]

function Write-Log {
    param([string]$Message, [ValidateSet('Info', 'Warning', 'Error', 'Success')][string]$Level = 'Info')
    $line = "[{0}] [{1}] {2}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message
    $color = @{ Info = 'Gray'; Warning = 'Yellow'; Error = 'Red'; Success = 'Green' }[$Level]
    Write-Host $line -ForegroundColor $color
    Add-Content -Path $logFile -Value $line
}

function Add-Action {
    param([string]$Type, [string]$EmployeeID, [string]$Account, [string]$Detail, [string]$Result)
    $actions.Add([PSCustomObject]@{
        Time = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'; Action = $Type; EmployeeID = $EmployeeID
        Account = $Account; Detail = $Detail; Result = $Result
    })
}

function New-RandomPassword {
    param([int]$Length = 20)
    $chars = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789!@#$%^&*-_=+'
    $bytes = New-Object byte[] ($Length * 4)
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
    $pw = -join (0..($Length - 1) | ForEach-Object { $chars[[BitConverter]::ToUInt32($bytes, $_ * 4) % $chars.Length] })
    # Guarantee complexity classes regardless of the random draw
    ConvertTo-SecureString ($pw + 'aA1!') -AsPlainText -Force
}

function New-UniqueSamAccountName {
    param([string]$FirstName, [string]$LastName)
    $base = ("{0}{1}" -f $FirstName.Trim().Substring(0, 1), $LastName.Trim()).ToLowerInvariant() -replace '[^a-z0-9]', ''
    if ($base.Length -gt 18) { $base = $base.Substring(0, 18) }   # sAMAccountName max 20 chars
    $candidate = $base
    $n = 1
    while (Get-ADUser -Filter "SamAccountName -eq '$candidate'" -ErrorAction SilentlyContinue) {
        $candidate = "$base$n"
        $n++
    }
    return $candidate
}

function Get-ProtectionReason {
    param($User)
    $upn = "$($User.UserPrincipalName)".ToLowerInvariant()
    $sam = "$($User.SamAccountName)".ToLowerInvariant()

    if ($excludedNames.Contains($upn) -or $excludedNames.Contains($sam)) { return "Layer 1: exclusion list" }
    foreach ($prefix in $ProtectedPrefixes) {
        if ($sam.StartsWith($prefix.ToLowerInvariant())) { return "Layer 2: protected prefix '$prefix'" }
    }
    $inManagedOU = $false
    foreach ($ou in $ManagedUserOUs) {
        if ($User.DistinguishedName -like "*,$ou") { $inManagedOU = $true; break }
    }
    if (-not $inManagedOU) { return "Layer 3: outside managed OUs" }
    if ($User.ServicePrincipalName.Count -gt 0) { return "Layer 4: has ServicePrincipalName" }
    if ($User.adminCount -eq 1) { return "Layer 4: adminCount=1 (privileged)" }
    if (-not $User.EmployeeID) { return "Layer 4: no EmployeeID" }
    return $null
}

Write-Log "========== HRIS to Active Directory Sync Started ==========" -Level Info
Write-Log "CSV: $CsvPath | WhatIf: $([bool]$WhatIfPreference) | ApproveSeparations: $ApproveSeparations"

try { Import-Module ActiveDirectory -ErrorAction Stop }
catch { Write-Log "ActiveDirectory module not available: $_" -Level Error; exit 1 }

if (-not $ManagedUserOUs) { $ManagedUserOUs = @($NewUserOU) }
$domain = Get-ADDomain

#endregion

#region Load and validate input

if (-not (Test-Path $CsvPath)) { Write-Log "HR export not found: $CsvPath" -Level Error; exit 1 }
$hrRows = @(Import-Csv -Path $CsvPath)
if ($hrRows.Count -eq 0) { Write-Log "HR export is empty - aborting" -Level Error; exit 1 }

$requiredColumns = 'EmployeeID', 'FirstName', 'LastName', 'Email', 'Department', 'Title', 'Manager', 'TerminationDate', 'Status'
$missingColumns = $requiredColumns | Where-Object { $hrRows[0].PSObject.Properties.Name -notcontains $_ }
if ($missingColumns) { Write-Log "HR export is missing columns: $($missingColumns -join ', ')" -Level Error; exit 1 }

$duplicates = $hrRows | Group-Object EmployeeID | Where-Object { $_.Count -gt 1 -or -not $_.Name }
if ($duplicates) {
    Write-Log "HR export has blank or duplicate EmployeeIDs ($(@($duplicates).Count)) - aborting" -Level Error
    exit 1
}
Write-Log "Loaded $($hrRows.Count) HR records" -Level Success

$excludedNames = New-Object 'System.Collections.Generic.HashSet[string]'
if ($ExclusionListPath) {
    if (-not (Test-Path $ExclusionListPath)) { Write-Log "Exclusion list not found: $ExclusionListPath" -Level Error; exit 1 }
    $exclusionCount = 0
    foreach ($row in Import-Csv $ExclusionListPath) {
        $name = "$($row.UserPrincipalName)".Trim().ToLowerInvariant()
        if ($name) {
            [void]$excludedNames.Add($name)                 # UPN
            [void]$excludedNames.Add(($name -split '@')[0]) # and the matching sAMAccountName
            $exclusionCount++
        }
    }
    Write-Log "Loaded $exclusionCount exclusion list entries"
}

$templates = @{}
if ($DepartmentMapPath) {
    foreach ($row in Import-Csv $DepartmentMapPath) { $templates[$row.Department] = $row.TemplateAccount }
    Write-Log "Loaded $($templates.Count) department template mappings"
}

$today = (Get-Date).Date
$isSeparated = {
    param($row)
    if ($row.Status -match '^(Terminated|Inactive|Separated)$') { return $true }
    $term = [datetime]::MinValue
    return ($row.TerminationDate -and [datetime]::TryParse($row.TerminationDate, [ref]$term) -and $term.Date -le $today)
}

#endregion

#region Read AD

$adUsers = @(Get-ADUser -Filter * -Properties EmployeeID, Title, Department, Manager, mail, Enabled,
    ServicePrincipalName, adminCount, DistinguishedName, UserPrincipalName)
$adByEmployeeID = @{}
foreach ($u in $adUsers) {
    if ($u.EmployeeID) { $adByEmployeeID[$u.EmployeeID] = $u }
}
Write-Log "Found $($adUsers.Count) AD users ($($adByEmployeeID.Count) with EmployeeID)"

$managerCache = @{}
function Resolve-Manager {
    param([string]$Email)
    if (-not $Email) { return $null }
    if (-not $managerCache.ContainsKey($Email)) {
        $safe = $Email -replace "'", "''"
        $managerCache[$Email] = Get-ADUser -Filter "mail -eq '$safe' -or UserPrincipalName -eq '$safe'" -ErrorAction SilentlyContinue |
            Select-Object -First 1
    }
    return $managerCache[$Email]
}

#endregion

#region Plan

$toCreate = @(); $toUpdate = @(); $toSeparate = @(); $skipped = 0

foreach ($row in $hrRows) {
    $adUser = $adByEmployeeID[$row.EmployeeID]
    $separated = & $isSeparated $row

    if (-not $adUser) {
        if (-not $separated) { $toCreate += $row }
        continue
    }

    $reason = Get-ProtectionReason $adUser
    if ($reason) {
        Write-Verbose "Skipping $($adUser.SamAccountName): $reason"
        $skipped++
        continue
    }

    if ($separated) {
        if ($adUser.Enabled) { $toSeparate += [PSCustomObject]@{ Row = $row; User = $adUser } }
    }
    else {
        $toUpdate += [PSCustomObject]@{ Row = $row; User = $adUser }
    }
}

# Enabled, managed accounts with an EmployeeID that HR no longer sends: report only
$hrIds = New-Object 'System.Collections.Generic.HashSet[string]' (, [string[]]@($hrRows.EmployeeID))
$missing = @($adByEmployeeID.Values | Where-Object {
    $_.Enabled -and -not $hrIds.Contains($_.EmployeeID) -and -not (Get-ProtectionReason $_)
})

$managedEnabled = @($adByEmployeeID.Values | Where-Object { $_.Enabled -and -not (Get-ProtectionReason $_) }).Count
$separationPercent = if ($managedEnabled -gt 0) { [math]::Round(100 * $toSeparate.Count / $managedEnabled, 2) } else { 0 }

Write-Log "Plan: create $($toCreate.Count), review updates $($toUpdate.Count), separations $($toSeparate.Count) ($separationPercent% of $managedEnabled managed), missing-from-export $($missing.Count), protected/skipped $skipped"

if ($separationPercent -gt $MaxSeparationPercent -and -not $Force) {
    Write-Log "ABORTING: separations ($separationPercent%) exceed -MaxSeparationPercent $MaxSeparationPercent. Check the export; rerun with -Force if this is expected. No changes were made." -Level Error
    exit 2
}

#endregion

#region Create new hires

foreach ($row in $toCreate) {
    try {
        $sam = New-UniqueSamAccountName -FirstName $row.FirstName -LastName $row.LastName
        $upn = if ($row.Email -and $row.Email -like "*@$($domain.DNSRoot)") { $row.Email } else { "$sam@$($domain.DNSRoot)" }
        $params = @{
            Name                  = "$($row.FirstName) $($row.LastName)"
            DisplayName           = "$($row.FirstName) $($row.LastName)"
            GivenName             = $row.FirstName
            Surname               = $row.LastName
            SamAccountName        = $sam
            UserPrincipalName     = $upn
            EmailAddress          = $row.Email
            Title                 = $row.Title
            Department            = $row.Department
            EmployeeID            = $row.EmployeeID
            Path                  = $NewUserOU
            AccountPassword       = New-RandomPassword
            Enabled               = $true
            ChangePasswordAtLogon = $true
        }
        $manager = Resolve-Manager $row.Manager
        if ($manager) { $params.Manager = $manager.DistinguishedName }

        if ($PSCmdlet.ShouldProcess("$($params.Name) ($($row.EmployeeID))", "Create AD user $sam")) {
            New-ADUser @params -ErrorAction Stop
            Write-Log "Created $sam for $($params.Name) ($($row.EmployeeID))" -Level Success

            $template = $templates[$row.Department]
            if ($template) {
                $groups = (Get-ADUser -Identity $template -Properties MemberOf -ErrorAction Stop).MemberOf
                foreach ($g in $groups) { Add-ADGroupMember -Identity $g -Members $sam -ErrorAction Continue }
                Write-Log "  Added $sam to $(@($groups).Count) group(s) from template $template"
            }
            Add-Action Create $row.EmployeeID $sam "Template: $template" Success
        }
    }
    catch {
        Write-Log "Failed to create $($row.FirstName) $($row.LastName) ($($row.EmployeeID)): $_" -Level Error
        Add-Action Create $row.EmployeeID '' "$_" Failed
    }
}

#endregion

#region Update attributes

$updatedCount = 0
foreach ($item in $toUpdate) {
    $row = $item.Row; $user = $item.User
    $replace = @{}
    if ($row.Title -and $row.Title -ne $user.Title) { $replace.title = $row.Title }
    if ($row.Department -and $row.Department -ne $user.Department) { $replace.department = $row.Department }
    if ($row.Email -and $row.Email -ne $user.mail) { $replace.mail = $row.Email }
    $manager = Resolve-Manager $row.Manager
    if ($manager -and $manager.DistinguishedName -ne $user.Manager) { $replace.manager = $manager.DistinguishedName }

    if ($replace.Count -eq 0) { continue }
    $detail = ($replace.Keys | Sort-Object) -join ', '
    try {
        if ($PSCmdlet.ShouldProcess($user.SamAccountName, "Update $detail")) {
            Set-ADUser -Identity $user.DistinguishedName -Replace $replace -ErrorAction Stop
            $updatedCount++
            Add-Action Update $row.EmployeeID $user.SamAccountName $detail Success
        }
    }
    catch {
        Write-Log "Failed to update $($user.SamAccountName): $_" -Level Error
        Add-Action Update $row.EmployeeID $user.SamAccountName "$_" Failed
    }
}
Write-Log "Updated attributes on $updatedCount user(s)" -Level Success

#endregion

#region Separations (Layer 5)

$disabledCount = 0
if ($toSeparate.Count -gt 0) {
    $toSeparate | ForEach-Object {
        [PSCustomObject]@{
            EmployeeID      = $_.Row.EmployeeID
            SamAccountName  = $_.User.SamAccountName
            Name            = $_.User.Name
            TerminationDate = $_.Row.TerminationDate
            Status          = $_.Row.Status
        }
    } | Export-Csv -Path $approvalFile -NoTypeInformation

    if (-not $ApproveSeparations) {
        Write-Log "$($toSeparate.Count) separation(s) pending approval - see $approvalFile (rerun with -ApproveSeparations to disable)" -Level Warning
        foreach ($s in $toSeparate) { Add-Action SeparationPending $s.Row.EmployeeID $s.User.SamAccountName $s.Row.TerminationDate Pending }
    }
    else {
        foreach ($s in $toSeparate) {
            $user = $s.User
            try {
                if ($PSCmdlet.ShouldProcess($user.SamAccountName, "Disable and move to $DisabledUserOU")) {
                    $groups = (Get-ADUser -Identity $user.DistinguishedName -Properties MemberOf).MemberOf
                    Disable-ADAccount -Identity $user.DistinguishedName -ErrorAction Stop
                    Set-ADUser -Identity $user.DistinguishedName -Description "Separated: $(Get-Date -Format 'yyyy-MM-dd')" `
                        -Replace @{ extensionAttribute2 = (Get-Date -Format 'yyyy-MM-dd') } -ErrorAction Stop
                    Move-ADObject -Identity $user.DistinguishedName -TargetPath $DisabledUserOU -ErrorAction Stop
                    $disabledCount++
                    Write-Log "Disabled $($user.SamAccountName) ($($s.Row.EmployeeID))" -Level Success
                    Add-Action Disable $s.Row.EmployeeID $user.SamAccountName ("Groups: " + (@($groups) -join '; ')) Success
                }
            }
            catch {
                Write-Log "Failed to disable $($user.SamAccountName): $_" -Level Error
                Add-Action Disable $s.Row.EmployeeID $user.SamAccountName "$_" Failed
            }
        }
    }
}

if ($missing.Count -gt 0) {
    $missing | Select-Object SamAccountName, EmployeeID, Name, DistinguishedName | Export-Csv -Path $reviewFile -NoTypeInformation
    Write-Log "$($missing.Count) enabled account(s) have EmployeeIDs not present in the export - review $reviewFile (not disabled)" -Level Warning
}

#endregion

#region Summary

$actions | Export-Csv -Path $actionsFile -NoTypeInformation
$summary = @"
========== HRIS to AD Sync Summary ==========
Mode:                 $(if ($WhatIfPreference) { 'WHATIF (no changes)' } else { 'LIVE' })
HR records:           $($hrRows.Count)
Created:              $(@($actions | Where-Object { $_.Action -eq 'Create' -and $_.Result -eq 'Success' }).Count) of $($toCreate.Count)
Attribute updates:    $updatedCount
Separations:          $($toSeparate.Count) ($disabledCount disabled$(if (-not $ApproveSeparations -and $toSeparate.Count) { ', pending approval' }))
Missing from export:  $($missing.Count) (review only)
Protected/skipped:    $skipped
Failures:             $(@($actions | Where-Object Result -eq 'Failed').Count)
Log:                  $logFile
Actions:              $actionsFile
=============================================
"@
Write-Host $summary -ForegroundColor Cyan
Add-Content -Path $logFile -Value $summary

if ($MailTo -and $SMTPServer -and -not $WhatIfPreference) {
    try {
        $attachments = @($actionsFile, $approvalFile, $reviewFile) | Where-Object { Test-Path $_ }
        Send-MailMessage -To $MailTo -From "hris-sync@$($domain.DNSRoot)" -Subject "HRIS to AD Sync - $(Get-Date -Format 'yyyy-MM-dd')" `
            -Body $summary -Attachments $attachments -SmtpServer $SMTPServer -ErrorAction Stop
        Write-Log "Report emailed to $MailTo"
    }
    catch { Write-Log "Failed to send report: $_" -Level Warning }
}

Write-Log "========== HRIS to Active Directory Sync Completed ==========" -Level Success
if (@($actions | Where-Object Result -eq 'Failed').Count -gt 0) { exit 1 }

#endregion
