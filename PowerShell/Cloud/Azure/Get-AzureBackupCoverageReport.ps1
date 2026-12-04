################################################
# Author: Luis Ramirez                         #
# Created: 12-4-2026                           #
################################################
<#
.SYNOPSIS
    Audits Azure Backup coverage across every subscription: what is NOT protected, what is
    protected but failing or stale, and which vaults/policies fall short of the standard.

.DESCRIPTION
    Uses Azure Resource Graph only (no per-vault loops), so it scales to many
    subscriptions and needs nothing more than Reader access.

    Findings (severity):
      UnprotectedVM            Critical  VM with no backup protected item (and no exemption tag)
      UnprotectedSqlVM         Critical  SQL Server VM whose databases are not protected (workload backup)
      ProtectionStopped        High      Protected item in ProtectionStopped / Paused / Error state
      LastBackupFailed         High      Most recent backup did not complete
      StaleBackup              High      Last successful backup older than -MaxBackupAgeHours
      FailedJob                High      Backup job failed in the last -JobLookbackHours
      VaultSoftDeleteDisabled  High      Recovery Services vault without soft delete
      RetentionBelowStandard   Medium    VM policy keeps daily points for fewer than -MinDailyRetentionDays
      VaultImmutabilityOff     Info      Vault immutability not enabled (recommended for ransomware resilience)
      ExemptVM                 Info      VM tagged as exempt - listed for periodic review

    Outputs (in -OutputPath): findings CSV, VM coverage CSV, HTML summary, JSON summary.
    The CSVs double as audit evidence (PCI DSS / SOC 2 backup controls).

.PARAMETER SubscriptionId
    Limit to these subscriptions (default: every subscription the identity can read).

.PARAMETER ExemptTagName
    Tag that marks a VM as intentionally not backed up (value "true"). Default BackupExempt.

.EXAMPLE
    Connect-AzAccount
    .\Get-AzureBackupCoverageReport.ps1

.EXAMPLE
    .\Get-AzureBackupCoverageReport.ps1 -SubscriptionId $prodSubs -MinDailyRetentionDays 35 -OutputPath D:\Reports\Backup

.NOTES
    Author: Luis Ramirez
    Requires Az.Accounts and Az.ResourceGraph; Reader on the target scope.
    Exit code 1 when Critical or High findings exist (for scheduled compliance checks).
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string[]]$SubscriptionId,

    [Parameter(Mandatory = $false)]
    [string]$ExemptTagName = "BackupExempt",

    [Parameter(Mandatory = $false)]
    [ValidateRange(1, 9999)]
    [int]$MinDailyRetentionDays = 30,

    [Parameter(Mandatory = $false)]
    [ValidateRange(1, 720)]
    [int]$MaxBackupAgeHours = 36,

    [Parameter(Mandatory = $false)]
    [ValidateRange(1, 720)]
    [int]$JobLookbackHours = 24,

    [Parameter(Mandatory = $false)]
    [string]$OutputPath = ".\BackupCoverage-$(Get-Date -Format 'yyyyMMdd-HHmmss')",

    [Parameter(Mandatory = $false)]
    [switch]$UseManagedIdentity
)

#region Setup

try {
    Import-Module Az.Accounts, Az.ResourceGraph -ErrorAction Stop
}
catch {
    Write-Error "Az.Accounts and Az.ResourceGraph are required: Install-Module Az.Accounts, Az.ResourceGraph"
    exit 2
}

if (-not (Get-AzContext)) {
    if ($UseManagedIdentity) { Connect-AzAccount -Identity -ErrorAction Stop | Out-Null }
    else { Write-Error "Not signed in to Azure. Run Connect-AzAccount first (or use -UseManagedIdentity)."; exit 2 }
}

if (-not (Test-Path $OutputPath)) { New-Item -ItemType Directory -Path $OutputPath -Force | Out-Null }

function Invoke-Graph {
    param([string]$Query)
    $params = @{ Query = $Query; First = 1000 }
    if ($SubscriptionId) { $params.Subscription = $SubscriptionId } else { $params.UseTenantScope = $true }
    $rows = New-Object System.Collections.Generic.List[object]
    do {
        $page = Search-AzGraph @params -ErrorAction Stop
        $data = if ($page.PSObject.Properties.Name -contains 'Data') { $page.Data } else { $page }
        foreach ($row in @($data)) { if ($null -ne $row) { $rows.Add($row) } }
        $token = if ($page.PSObject.Properties.Name -contains 'SkipToken') { $page.SkipToken } else { $null }
        $params.SkipToken = $token
    } while ($token)
    return , $rows
}

$findings = New-Object System.Collections.Generic.List[object]
function Add-Finding {
    param([string]$Category, [string]$Severity, [string]$Resource, [string]$ResourceGroup,
          [string]$Subscription, [string]$Detail, [string]$ResourceId = '')
    $findings.Add([PSCustomObject]@{
        Severity = $Severity; Category = $Category; Resource = $Resource; ResourceGroup = $ResourceGroup
        Subscription = $Subscription; Detail = $Detail; ResourceId = $ResourceId
    })
}

$now = (Get-Date).ToUniversalTime()
Write-Host "Azure Backup coverage report - $(Get-Date -Format 'yyyy-MM-dd HH:mm')" -ForegroundColor Cyan

#endregion

#region Collect

Write-Host "Querying Azure Resource Graph..."

$vms = Invoke-Graph @"
resources
| where type =~ 'microsoft.compute/virtualmachines'
| project id = tolower(id), name, resourceGroup, subscriptionId, location,
          exempt = tolower(tostring(tags['$ExemptTagName'])),
          powerState = tostring(properties.extended.instanceView.powerState.displayStatus)
"@

$protectedItems = Invoke-Graph @"
recoveryservicesresources
| where type =~ 'microsoft.recoveryservices/vaults/backupfabrics/protectioncontainers/protecteditems'
| extend p = properties
| extend policyId = tolower(tostring(p.policyId))
| project source = tolower(tostring(p.sourceResourceId)), friendlyName = tostring(p.friendlyName),
          workload = tostring(p.workloadType), policyId,
          policyName = coalesce(tostring(p.policyName), tostring(split(policyId, '/')[array_length(split(policyId, '/')) - 1])),
          protectionState = tostring(p.protectionState), lastBackupStatus = tostring(p.lastBackupStatus),
          lastBackupTime = todatetime(p.lastBackupTime), vault = tostring(split(id, '/')[8]),
          resourceGroup, subscriptionId
"@

$sqlVms = Invoke-Graph @"
resources
| where type =~ 'microsoft.sqlvirtualmachine/sqlvirtualmachines'
| project vmId = tolower(tostring(properties.virtualMachineResourceId)), name, resourceGroup, subscriptionId
"@

$failedJobs = Invoke-Graph @"
recoveryservicesresources
| where type =~ 'microsoft.recoveryservices/vaults/backupjobs'
| extend p = properties
| where tostring(p.status) == 'Failed' and todatetime(p.startTime) > ago($($JobLookbackHours)h)
| project item = tostring(p.entityFriendlyName), operation = tostring(p.operation),
          workload = tostring(p.backupManagementType), started = todatetime(p.startTime),
          vault = tostring(split(id, '/')[8]), resourceGroup, subscriptionId
"@

$vmPolicies = Invoke-Graph @"
recoveryservicesresources
| where type =~ 'microsoft.recoveryservices/vaults/backuppolicies'
| extend p = properties
| where tostring(p.backupManagementType) =~ 'AzureIaasVM'
| project policyId = tolower(id), name, vault = tostring(split(id, '/')[8]),
          dailyDays = toint(p.retentionPolicy.dailySchedule.retentionDuration['count']),
          resourceGroup, subscriptionId
"@

$vaults = Invoke-Graph @"
resources
| where type =~ 'microsoft.recoveryservices/vaults'
| project id, name, resourceGroup, subscriptionId,
          softDelete = tostring(properties.securitySettings.softDeleteSettings.softDeleteState),
          immutability = tostring(properties.securitySettings.immutabilitySettings.state),
          redundancy = tostring(properties.redundancySettings.standardTierStorageRedundancy)
"@

Write-Host ("  VMs: {0} | protected items: {1} | SQL VMs: {2} | vaults: {3} | failed jobs ({4}h): {5}" -f
    $vms.Count, $protectedItems.Count, $sqlVms.Count, $vaults.Count, $JobLookbackHours, $failedJobs.Count)

#endregion

#region Analyse

# Index protected items by source resource (VM-level and SQL workload items both point at the VM)
$vmItems = @{}
$sqlItems = @{}
foreach ($item in $protectedItems) {
    if (-not $item.source) { continue }
    if ($item.workload -eq 'VM') { $vmItems[$item.source] = $item }
    elseif ($item.workload -match 'SQL') { $sqlItems[$item.source] = $true }
}

$coverage = foreach ($vm in $vms) {
    $item = $vmItems[$vm.id]
    $isExempt = $vm.exempt -eq 'true'

    if (-not $item) {
        if ($isExempt) {
            Add-Finding ExemptVM Info $vm.name $vm.resourceGroup $vm.subscriptionId "Tagged $ExemptTagName=true - confirm the exemption is still valid" $vm.id
        }
        else {
            Add-Finding UnprotectedVM Critical $vm.name $vm.resourceGroup $vm.subscriptionId "No Azure Backup protection ($($vm.powerState))" $vm.id
        }
    }

    [PSCustomObject]@{
        VM             = $vm.name
        ResourceGroup  = $vm.resourceGroup
        Subscription   = $vm.subscriptionId
        Location       = $vm.location
        PowerState     = $vm.powerState
        Protected      = [bool]$item
        Exempt         = $isExempt
        Vault          = if ($item) { $item.vault } else { '' }
        Policy         = if ($item) { $item.policyName } else { '' }
        LastBackup     = if ($item) { $item.lastBackupTime } else { $null }
        LastStatus     = if ($item) { $item.lastBackupStatus } else { '' }
    }
}

foreach ($sql in $sqlVms) {
    if (-not $sqlItems.ContainsKey($sql.vmId)) {
        Add-Finding UnprotectedSqlVM Critical $sql.name $sql.resourceGroup $sql.subscriptionId `
            "SQL Server VM has no SQL workload backup (VM-level backup alone does not give point-in-time database restore)" $sql.vmId
    }
}

$policyById = @{}
foreach ($pol in $vmPolicies) { $policyById[$pol.policyId] = $pol }

foreach ($item in $protectedItems) {
    $name = if ($item.friendlyName) { $item.friendlyName } else { ($item.source -split '/')[-1] }

    if ($item.protectionState -match 'Stopped|Paused|Error') {
        Add-Finding ProtectionStopped High $name $item.resourceGroup $item.subscriptionId "Protection state: $($item.protectionState) (vault $($item.vault))" $item.source
        continue
    }
    if ($item.lastBackupStatus -and $item.lastBackupStatus -notin @('Completed', 'Healthy', 'CompletedWithWarnings')) {
        Add-Finding LastBackupFailed High $name $item.resourceGroup $item.subscriptionId "Last backup status: $($item.lastBackupStatus) (vault $($item.vault))" $item.source
    }
    if ($item.workload -eq 'VM') {
        if (-not $item.lastBackupTime) {
            Add-Finding StaleBackup High $name $item.resourceGroup $item.subscriptionId "No successful backup recorded yet (vault $($item.vault))" $item.source
        }
        elseif (($now - ([datetime]$item.lastBackupTime).ToUniversalTime()).TotalHours -gt $MaxBackupAgeHours) {
            Add-Finding StaleBackup High $name $item.resourceGroup $item.subscriptionId "Last backup $($item.lastBackupTime) is older than $MaxBackupAgeHours h" $item.source
        }

        $pol = $policyById[$item.policyId]
        if ($pol -and $pol.dailyDays -and $pol.dailyDays -lt $MinDailyRetentionDays) {
            Add-Finding RetentionBelowStandard Medium $name $item.resourceGroup $item.subscriptionId `
                "Policy '$($pol.name)' keeps daily points $($pol.dailyDays) days (standard $MinDailyRetentionDays)" $item.source
        }
    }
}

foreach ($job in $failedJobs) {
    Add-Finding FailedJob High $job.item $job.resourceGroup $job.subscriptionId "$($job.operation) ($($job.workload)) failed at $($job.started) in vault $($job.vault)"
}

foreach ($v in $vaults) {
    if ($v.softDelete -and $v.softDelete -notmatch 'Enabled|AlwaysON') {
        Add-Finding VaultSoftDeleteDisabled High $v.name $v.resourceGroup $v.subscriptionId "Soft delete state: $($v.softDelete)" $v.id
    }
    if ($v.immutability -notmatch 'Unlocked|Locked') {
        Add-Finding VaultImmutabilityOff Info $v.name $v.resourceGroup $v.subscriptionId "Immutability: $(if ($v.immutability) { $v.immutability } else { 'not configured' }); redundancy: $($v.redundancy)" $v.id
    }
}

#endregion

#region Report

$coverage = @($coverage)
$inScope = @($coverage | Where-Object { -not $_.Exempt })
$protectedCount = @($inScope | Where-Object Protected).Count
$coveragePct = if ($inScope.Count) { [math]::Round(100 * $protectedCount / $inScope.Count, 1) } else { 100 }

$sevOrder = @{ Critical = 0; High = 1; Medium = 2; Info = 3 }
$sortedFindings = @($findings | Sort-Object { $sevOrder[$_.Severity] }, Category, Resource)
$counts = [ordered]@{}
foreach ($s in 'Critical', 'High', 'Medium', 'Info') { $counts[$s] = @($findings | Where-Object Severity -eq $s).Count }

$sortedFindings | Export-Csv -Path (Join-Path $OutputPath 'backup-findings.csv') -NoTypeInformation
$coverage | Sort-Object Protected, Subscription, VM | Export-Csv -Path (Join-Path $OutputPath 'vm-backup-coverage.csv') -NoTypeInformation

$summary = [ordered]@{
    GeneratedUtc        = $now.ToString('o')
    VMs                 = $coverage.Count
    VMsExempt           = $coverage.Count - $inScope.Count
    VMsProtected        = $protectedCount
    VMCoveragePercent   = $coveragePct
    SqlVMs              = $sqlVms.Count
    Vaults              = $vaults.Count
    FailedJobs          = $failedJobs.Count
    Findings            = $counts
    Standards           = [ordered]@{ MinDailyRetentionDays = $MinDailyRetentionDays; MaxBackupAgeHours = $MaxBackupAgeHours }
}
$summary | ConvertTo-Json -Depth 4 | Set-Content -Path (Join-Path $OutputPath 'summary.json') -Encoding UTF8

$enc = { param($s) [System.Net.WebUtility]::HtmlEncode("$s") }
$rows = foreach ($f in $sortedFindings) {
    "<tr class='$($f.Severity.ToLower())'><td>$($f.Severity)</td><td>$(& $enc $f.Category)</td><td>$(& $enc $f.Resource)</td>" +
    "<td>$(& $enc $f.ResourceGroup)</td><td>$(& $enc $f.Detail)</td></tr>"
}
$html = @"
<!DOCTYPE html><html><head><meta charset="utf-8"><title>Azure Backup Coverage</title>
<style>
 body{font-family:Segoe UI,Arial,sans-serif;margin:24px;color:#222}
 .kpis{display:flex;gap:12px;flex-wrap:wrap;margin:16px 0}
 .kpi{background:#f3f5f8;border-radius:8px;padding:12px 16px;min-width:140px}
 .kpi b{display:block;font-size:22px}
 table{border-collapse:collapse;width:100%;font-size:14px}
 th,td{border-bottom:1px solid #ddd;padding:7px;text-align:left;vertical-align:top}
 tr.critical td:first-child{color:#c62828;font-weight:600} tr.high td:first-child{color:#d84315;font-weight:600}
 tr.medium td:first-child{color:#ef8f00} tr.info td:first-child{color:#607d8b}
</style></head><body>
<h1>Azure Backup Coverage</h1>
<p>Generated $(Get-Date -Format 'yyyy-MM-dd HH:mm') &middot; standards: daily retention &ge; $MinDailyRetentionDays days, last backup &le; $MaxBackupAgeHours h</p>
<div class="kpis">
 <div class="kpi"><b>$coveragePct%</b>VM coverage ($protectedCount/$($inScope.Count))</div>
 <div class="kpi"><b>$($counts.Critical)</b>Critical</div>
 <div class="kpi"><b>$($counts.High)</b>High</div>
 <div class="kpi"><b>$($counts.Medium)</b>Medium</div>
 <div class="kpi"><b>$($failedJobs.Count)</b>Failed jobs ($JobLookbackHours h)</div>
 <div class="kpi"><b>$($vaults.Count)</b>Vaults</div>
</div>
<table><tr><th>Severity</th><th>Finding</th><th>Resource</th><th>Resource group</th><th>Detail</th></tr>
$($rows -join "`n")
</table></body></html>
"@
$html | Set-Content -Path (Join-Path $OutputPath 'backup-coverage.html') -Encoding UTF8

Write-Host ""
Write-Host ("VM coverage: {0}% ({1} of {2} in scope, {3} exempt)" -f $coveragePct, $protectedCount, $inScope.Count, ($coverage.Count - $inScope.Count)) -ForegroundColor Cyan
foreach ($s in $counts.Keys) {
    $color = @{ Critical = 'Red'; High = 'Red'; Medium = 'Yellow'; Info = 'Gray' }[$s]
    Write-Host ("  {0,-8} {1}" -f $s, $counts[$s]) -ForegroundColor $color
}
Write-Host "Reports written to $((Resolve-Path $OutputPath).ProviderPath)" -ForegroundColor Green

if ($counts.Critical -or $counts.High) { exit 1 }
exit 0

#endregion
