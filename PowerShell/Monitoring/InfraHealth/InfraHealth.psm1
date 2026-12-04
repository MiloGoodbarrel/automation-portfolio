################################################
# Author: Luis Ramirez                         #
# Created: 12-4-2026                           #
################################################
<#
.SYNOPSIS
    Collectors and reporting helpers for a unified infrastructure health check
    across Microsoft Azure, Azure Local (Azure Stack HCI) and Rubrik Security Cloud.

.DESCRIPTION
    Every collector returns objects with the same shape (New-HealthResult), so the
    orchestrator can merge, sort, render and alert on them uniformly:

        Source     Azure | AzureLocal | Rubrik | Collector
        Category   ResourceHealth, Alert, ServiceHealth, Backup, Node, Storage, Cluster, SLA ...
        Name       What is affected (resource, node, object)
        Status     Healthy | Warning | Critical
        Detail     Human-readable explanation
        Runbook    Link to the runbook for this category (from config)
        Timestamp  When the condition was observed

    Azure data comes from Azure Resource Graph, so one query covers every
    subscription the identity can read (no per-subscription loops).
#>

#region Common

function New-HealthResult {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string]$Source,
        [Parameter(Mandatory)] [string]$Category,
        [Parameter(Mandatory)] [string]$Name,
        [Parameter(Mandatory)] [ValidateSet('Healthy', 'Warning', 'Critical')] [string]$Status,
        [string]$Detail = '',
        [datetime]$Timestamp = (Get-Date)
    )
    [PSCustomObject]@{
        PSTypeName = 'InfraHealth.Result'
        Source     = $Source
        Category   = $Category
        Name       = $Name
        Status     = $Status
        Detail     = $Detail
        Runbook    = $null
        Timestamp  = $Timestamp
    }
}

function Invoke-AzGraphQuery {
    <# Runs a Resource Graph query and follows paging (SkipToken). #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string]$Query,
        [string[]]$SubscriptionId
    )
    $params = @{ Query = $Query; First = 1000 }
    if ($SubscriptionId) { $params.Subscription = $SubscriptionId } else { $params.UseTenantScope = $true }

    $rows = New-Object System.Collections.Generic.List[object]
    do {
        $page = Search-AzGraph @params -ErrorAction Stop
        # Az.ResourceGraph returns a response object with .Data/.SkipToken (newer)
        # or a plain array (older versions)
        $data = if ($page.PSObject.Properties.Name -contains 'Data') { $page.Data } else { $page }
        foreach ($row in @($data)) { if ($null -ne $row) { $rows.Add($row) } }
        $token = if ($page.PSObject.Properties.Name -contains 'SkipToken') { $page.SkipToken } else { $null }
        $params.SkipToken = $token
    } while ($token)

    return $rows
}

#endregion

#region Azure

function Get-AzureHealthStatus {
    <#
    .SYNOPSIS
        Azure resource health, fired alerts, active Service Health events and failed backup jobs.
    .NOTES
        Requires Az.Accounts and Az.ResourceGraph and an existing Connect-AzAccount session
        (Reader at the scopes you want covered).
    #>
    [CmdletBinding()]
    param(
        [string[]]$SubscriptionId,
        [int]$BackupLookbackHours = 24
    )

    $results = New-Object System.Collections.Generic.List[object]

    # --- Resource health: anything not Available ---
    $q = @"
healthresources
| where type =~ 'microsoft.resourcehealth/availabilitystatuses'
| extend state = tostring(properties.availabilityState)
| where state != 'Available'
| extend resourceId = coalesce(tostring(properties.targetResourceId), tostring(split(id, '/providers/Microsoft.ResourceHealth/')[0]))
| project resourceId, state, reason = tostring(properties.reasonType), summary = tostring(properties.summary)
"@
    foreach ($r in Invoke-AzGraphQuery -Query $q -SubscriptionId $SubscriptionId) {
        $status = if ($r.state -eq 'Unavailable') { 'Critical' } else { 'Warning' }
        $results.Add((New-HealthResult -Source Azure -Category ResourceHealth -Name ($r.resourceId -split '/')[-1] `
            -Status $status -Detail "$($r.state): $($r.summary) [$($r.reason)] $($r.resourceId)"))
    }

    # --- Azure Monitor alerts currently fired ---
    $q = @"
alertsmanagementresources
| where type =~ 'microsoft.alertsmanagement/alerts'
| extend e = properties.essentials
| where tostring(e.monitorCondition) == 'Fired' and tostring(e.alertState) != 'Closed'
| project rule = tostring(e.alertRule), severity = tostring(e.severity),
          target = tostring(e.targetResource), started = todatetime(e.startDateTime)
"@
    foreach ($a in Invoke-AzGraphQuery -Query $q -SubscriptionId $SubscriptionId) {
        $status = if ($a.severity -in 'Sev0', 'Sev1') { 'Critical' } else { 'Warning' }
        $results.Add((New-HealthResult -Source Azure -Category Alert -Name (($a.rule -split '/')[-1]) `
            -Status $status -Detail "$($a.severity) fired $($a.started) on $(($a.target -split '/')[-1])"))
    }

    # --- Active Service Health events (platform incidents, maintenance, advisories) ---
    $q = @"
servicehealthresources
| where type =~ 'microsoft.resourcehealth/events'
| extend p = properties
| where tostring(p.Status) == 'Active'
| project title = tostring(p.Title), eventType = tostring(p.EventType), trackingId = name,
          impactStart = todatetime(p.ImpactStartTime)
"@
    foreach ($e in Invoke-AzGraphQuery -Query $q -SubscriptionId $SubscriptionId) {
        $status = if ($e.eventType -eq 'ServiceIssue') { 'Critical' } else { 'Warning' }
        $results.Add((New-HealthResult -Source Azure -Category ServiceHealth -Name $e.trackingId `
            -Status $status -Detail "$($e.eventType): $($e.title) (since $($e.impactStart))"))
    }

    # --- Failed Azure Backup jobs ---
    $q = @"
recoveryservicesresources
| where type =~ 'microsoft.recoveryservices/vaults/backupjobs'
| where tostring(properties.status) == 'Failed'
| where todatetime(properties.startTime) > ago($($BackupLookbackHours)h)
| project item = tostring(properties.entityFriendlyName), operation = tostring(properties.operation),
          vault = tostring(split(id, '/')[8]), started = todatetime(properties.startTime)
"@
    foreach ($j in Invoke-AzGraphQuery -Query $q -SubscriptionId $SubscriptionId) {
        $results.Add((New-HealthResult -Source Azure -Category Backup -Name $j.item -Status Critical `
            -Detail "$($j.operation) job failed at $($j.started) (vault $($j.vault))"))
    }

    if ($results.Count -eq 0) {
        $results.Add((New-HealthResult -Source Azure -Category Summary -Name 'Azure' -Status Healthy `
            -Detail 'No unhealthy resources, fired alerts, active service events or failed backups'))
    }
    return $results
}

#endregion

#region Azure Local

function Get-AzureLocalHealth {
    <#
    .SYNOPSIS
        Azure Local (Azure Stack HCI) health: on-prem cluster/storage state over WinRM and
        Azure Arc registration/connectivity via Resource Graph.
    .PARAMETER ClusterName
        Cluster names (or any node FQDN) reachable with PowerShell remoting.
    .PARAMETER IncludeAzureRegistration
        Also check each cluster's Azure resource (status, connectivity, last sync).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string[]]$ClusterName,
        [pscredential]$Credential,
        [switch]$IncludeAzureRegistration,
        [string[]]$SubscriptionId
    )

    $results = New-Object System.Collections.Generic.List[object]

    $probe = {
        Import-Module FailoverClusters, Storage -ErrorAction Stop
        [PSCustomObject]@{
            Cluster       = (Get-Cluster).Name
            Nodes         = @(Get-ClusterNode | Select-Object Name, State)
            CSVs          = @(Get-ClusterSharedVolume | Select-Object Name, State)
            Pools         = @(Get-StoragePool -IsPrimordial $false | Select-Object FriendlyName, HealthStatus, OperationalStatus)
            VirtualDisks  = @(Get-VirtualDisk | Select-Object FriendlyName, HealthStatus, OperationalStatus)
            BadDisks      = @(Get-PhysicalDisk | Where-Object HealthStatus -ne 'Healthy' |
                                Select-Object FriendlyName, SerialNumber, HealthStatus, OperationalStatus)
            Faults        = @(Get-HealthFault -ErrorAction SilentlyContinue |
                                Select-Object FaultingObjectDescription, PerceivedSeverity, Reason, RecommendedActions)
        }
    }

    foreach ($cluster in $ClusterName) {
        try {
            $icm = @{ ComputerName = $cluster; ScriptBlock = $probe; ErrorAction = 'Stop' }
            if ($Credential) { $icm.Credential = $Credential }
            $s = Invoke-Command @icm
            $c = $s.Cluster

            foreach ($n in $s.Nodes) {
                $state = "$($n.State)"
                $status = switch ($state) { 'Up' { 'Healthy' } 'Paused' { 'Warning' } default { 'Critical' } }
                $results.Add((New-HealthResult -Source AzureLocal -Category Node -Name "$c/$($n.Name)" -Status $status -Detail "Node state: $state"))
            }
            foreach ($v in $s.CSVs) {
                $status = if ("$($v.State)" -eq 'Online') { 'Healthy' } else { 'Critical' }
                $results.Add((New-HealthResult -Source AzureLocal -Category Storage -Name "$c/$($v.Name)" -Status $status -Detail "CSV state: $($v.State)"))
            }
            foreach ($p in @($s.Pools) + @($s.VirtualDisks)) {
                $health = "$($p.HealthStatus)"
                $status = switch ($health) { 'Healthy' { 'Healthy' } 'Warning' { 'Warning' } default { 'Critical' } }
                $results.Add((New-HealthResult -Source AzureLocal -Category Storage -Name "$c/$($p.FriendlyName)" -Status $status `
                    -Detail "Health: $health; Operational: $($p.OperationalStatus -join ', ')"))
            }
            foreach ($d in $s.BadDisks) {
                $results.Add((New-HealthResult -Source AzureLocal -Category Disk -Name "$c/$($d.FriendlyName)" -Status Critical `
                    -Detail "Physical disk $($d.SerialNumber): $($d.HealthStatus) / $($d.OperationalStatus -join ', ')"))
            }
            foreach ($f in $s.Faults) {
                $status = if ("$($f.PerceivedSeverity)" -match 'Critical|Fatal|Major') { 'Critical' } else { 'Warning' }
                $results.Add((New-HealthResult -Source AzureLocal -Category HealthFault -Name "$c/$($f.FaultingObjectDescription)" -Status $status `
                    -Detail "$($f.Reason) - $(@($f.RecommendedActions) -join '; ')"))
            }
        }
        catch {
            $results.Add((New-HealthResult -Source AzureLocal -Category Cluster -Name $cluster -Status Critical `
                -Detail "Unable to query cluster: $($_.Exception.Message)"))
        }
    }

    if ($IncludeAzureRegistration) {
        $q = @"
resources
| where type =~ 'microsoft.azurestackhci/clusters'
| project name, status = tostring(properties.status), connectivity = tostring(properties.connectivityStatus),
          lastSync = todatetime(properties.lastSyncTimestamp)
"@
        foreach ($r in Invoke-AzGraphQuery -Query $q -SubscriptionId $SubscriptionId) {
            $stale = $r.lastSync -and ((Get-Date).ToUniversalTime() - [datetime]$r.lastSync).TotalHours -gt 24
            $status = if ($r.connectivity -eq 'Disconnected' -or $r.status -match 'Error|Expired') { 'Critical' }
                      elseif ($stale -or $r.connectivity -ne 'Connected') { 'Warning' }
                      else { 'Healthy' }
            $results.Add((New-HealthResult -Source AzureLocal -Category AzureRegistration -Name $r.name -Status $status `
                -Detail "Status: $($r.status); Connectivity: $($r.connectivity); Last sync: $($r.lastSync)"))
        }
    }

    return $results
}

#endregion

#region Rubrik Security Cloud

# Default GraphQL queries. RSC's schema evolves - if a field is rejected, adjust the
# query in the config file (rubrik.queries.*) after testing it in the RSC API Playground.
$script:DefaultRubrikQueries = @{
    clusters   = 'query { clusterConnection { nodes { id name status } } }'
    failedJobs = @'
query FailedActivities($since: DateTime) {
  activitySeriesConnection(first: 200, filters: { lastActivityStatus: [Failure], lastUpdatedTimeGt: $since }) {
    nodes { objectName objectType lastActivityType lastActivityStatus clusterName lastUpdated }
  }
}
'@
    compliance = @'
query OutOfCompliance {
  snappableConnection(first: 200, filter: { complianceStatus: [OUT_OF_COMPLIANCE] }) {
    nodes { name objectType complianceStatus slaDomain { name } lastSnapshot }
  }
}
'@
}

function Get-RubrikHealth {
    <#
    .SYNOPSIS
        Rubrik Security Cloud: cluster connectivity, failed backup activities and SLA compliance.
    .PARAMETER Url
        RSC URL, e.g. https://contoso.my.rubrik.com
    .PARAMETER ServiceAccount
        PSCredential: UserName = service-account client ID, Password = client secret.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string]$Url,
        [Parameter(Mandatory)] [pscredential]$ServiceAccount,
        [int]$LookbackHours = 24,
        [hashtable]$Queries
    )

    $Url = $Url.TrimEnd('/')
    $q = $script:DefaultRubrikQueries.Clone()
    if ($Queries) { foreach ($k in $Queries.Keys) { $q[$k] = $Queries[$k] } }
    $results = New-Object System.Collections.Generic.List[object]

    $tokenBody = @{
        client_id     = $ServiceAccount.UserName
        client_secret = $ServiceAccount.GetNetworkCredential().Password
    } | ConvertTo-Json
    $token = (Invoke-RestMethod -Method Post -Uri "$Url/api/client_token" -Body $tokenBody -ContentType 'application/json' -ErrorAction Stop).access_token
    $headers = @{ Authorization = "Bearer $token" }

    $gql = {
        param([string]$Query, [hashtable]$Variables = @{})
        $body = @{ query = $Query; variables = $Variables } | ConvertTo-Json -Depth 10
        $resp = Invoke-RestMethod -Method Post -Uri "$Url/api/graphql" -Headers $headers -Body $body -ContentType 'application/json' -ErrorAction Stop
        if ($resp.PSObject.Properties.Name -contains 'errors' -and $resp.errors) {
            throw "GraphQL error: $(($resp.errors | ForEach-Object { $_.message }) -join '; ')"
        }
        $resp.data
    }

    # Each section is isolated so one schema mismatch does not hide the others
    try {
        foreach ($c in (& $gql $q.clusters).clusterConnection.nodes) {
            $status = if ("$($c.status)" -match '^Connected$') { 'Healthy' } else { 'Critical' }
            $results.Add((New-HealthResult -Source Rubrik -Category Cluster -Name $c.name -Status $status -Detail "Cluster status: $($c.status)"))
        }
    }
    catch { $results.Add((New-HealthResult -Source Rubrik -Category Cluster -Name 'clusters' -Status Warning -Detail "Query failed: $($_.Exception.Message)")) }

    try {
        $since = (Get-Date).ToUniversalTime().AddHours(-$LookbackHours).ToString('o')
        foreach ($a in (& $gql $q.failedJobs @{ since = $since }).activitySeriesConnection.nodes) {
            $results.Add((New-HealthResult -Source Rubrik -Category Backup -Name $a.objectName -Status Critical `
                -Detail "$($a.lastActivityType) $($a.lastActivityStatus) on $($a.clusterName) at $($a.lastUpdated) ($($a.objectType))"))
        }
    }
    catch { $results.Add((New-HealthResult -Source Rubrik -Category Backup -Name 'failedJobs' -Status Warning -Detail "Query failed: $($_.Exception.Message)")) }

    try {
        foreach ($o in (& $gql $q.compliance).snappableConnection.nodes) {
            $results.Add((New-HealthResult -Source Rubrik -Category SLA -Name $o.name -Status Warning `
                -Detail "Out of compliance with SLA '$($o.slaDomain.name)'; last snapshot $($o.lastSnapshot) ($($o.objectType))"))
        }
    }
    catch { $results.Add((New-HealthResult -Source Rubrik -Category SLA -Name 'compliance' -Status Warning -Detail "Query failed: $($_.Exception.Message)")) }

    if (-not ($results | Where-Object Status -ne 'Healthy')) {
        $results.Add((New-HealthResult -Source Rubrik -Category Summary -Name 'Rubrik' -Status Healthy -Detail 'Clusters connected, no failed jobs, all objects in compliance'))
    }
    return $results
}

#endregion

#region Reporting

function Add-HealthRunbook {
    <# Attaches runbook URLs. Map keys are "Source/Category", "Source/*" or "*". #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, ValueFromPipeline)] $Result,
        [hashtable]$RunbookMap = @{}
    )
    process {
        foreach ($key in @("$($Result.Source)/$($Result.Category)", "$($Result.Source)/*", '*')) {
            if ($RunbookMap.ContainsKey($key)) { $Result.Runbook = $RunbookMap[$key]; break }
        }
        $Result
    }
}

function ConvertTo-HealthDashboard {
    <# Self-contained HTML dashboard (no external assets - safe to email or host). #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [object[]]$Results,
        [string]$Title = 'Infrastructure Health'
    )
    $enc = { param($s) [System.Net.WebUtility]::HtmlEncode("$s") }
    $rank = @{ Critical = 0; Warning = 1; Healthy = 2 }
    $sorted = $Results | Sort-Object { $rank[$_.Status] }, Source, Category, Name

    $tiles = foreach ($group in ($Results | Group-Object Source | Sort-Object Name)) {
        $crit = @($group.Group | Where-Object Status -eq 'Critical').Count
        $warn = @($group.Group | Where-Object Status -eq 'Warning').Count
        $cls = if ($crit) { 'critical' } elseif ($warn) { 'warning' } else { 'healthy' }
        $label = if ($crit) { "$crit critical" } elseif ($warn) { "$warn warning" } else { 'Healthy' }
        "<div class='tile $cls'><div class='src'>$(& $enc $group.Name)</div><div class='val'>$label</div></div>"
    }

    $rows = foreach ($r in $sorted) {
        $runbook = if ($r.Runbook) { "<a href='$(& $enc $r.Runbook)'>Runbook</a>" } else { '' }
        "<tr class='$($r.Status.ToLower())'><td>$($r.Status)</td><td>$(& $enc $r.Source)</td><td>$(& $enc $r.Category)</td>" +
        "<td>$(& $enc $r.Name)</td><td>$(& $enc $r.Detail)</td><td>$runbook</td></tr>"
    }

    @"
<!DOCTYPE html>
<html><head><meta charset="utf-8"><title>$(& $enc $Title)</title>
<style>
 body{font-family:Segoe UI,Arial,sans-serif;margin:24px;color:#222}
 .tiles{display:flex;gap:12px;flex-wrap:wrap;margin:16px 0}
 .tile{padding:14px 18px;border-radius:8px;min-width:160px;color:#fff}
 .tile .src{font-size:13px;opacity:.9}.tile .val{font-size:20px;font-weight:600}
 .tile.healthy{background:#2e7d32}.tile.warning{background:#ef8f00}.tile.critical{background:#c62828}
 table{border-collapse:collapse;width:100%;font-size:14px}
 th,td{border-bottom:1px solid #ddd;padding:8px;text-align:left;vertical-align:top}
 tr.critical td:first-child{color:#c62828;font-weight:600} tr.warning td:first-child{color:#ef8f00;font-weight:600}
 tr.healthy td:first-child{color:#2e7d32}
</style></head><body>
<h1>$(& $enc $Title)</h1>
<p>Generated $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') on $env:COMPUTERNAME</p>
<div class="tiles">$($tiles -join '')</div>
<table><tr><th>Status</th><th>Source</th><th>Category</th><th>Name</th><th>Detail</th><th></th></tr>
$($rows -join "`n")
</table></body></html>
"@
}

function Send-HealthNotification {
    <#
    .SYNOPSIS
        Posts a summary to a Teams Workflows webhook (Adaptive Card) or Slack incoming webhook.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)] [object[]]$Results,
        [Parameter(Mandatory)] [string]$WebhookUrl,
        [ValidateSet('Teams', 'Slack')] [string]$Type = 'Teams',
        [string]$DashboardUrl,
        [int]$MaxItems = 15
    )
    $problems = @($Results | Where-Object Status -ne 'Healthy' | Sort-Object { if ($_.Status -eq 'Critical') { 0 } else { 1 } })
    $crit = @($problems | Where-Object Status -eq 'Critical').Count
    $warn = $problems.Count - $crit
    $headline = "Infrastructure health: $crit critical, $warn warning"
    $lines = $problems | Select-Object -First $MaxItems | ForEach-Object { "[$($_.Status)] $($_.Source)/$($_.Category) - $($_.Name): $($_.Detail)" }
    if ($problems.Count -gt $MaxItems) { $lines += "... and $($problems.Count - $MaxItems) more" }

    if ($Type -eq 'Slack') {
        $text = "*$headline*`n" + ($lines -join "`n")
        if ($DashboardUrl) { $text += "`n<$DashboardUrl|Open dashboard>" }
        $payload = @{ text = $text }
    }
    else {
        $body = @(@{ type = 'TextBlock'; text = $headline; weight = 'Bolder'; size = 'Medium'; wrap = $true })
        $body += $lines | ForEach-Object { @{ type = 'TextBlock'; text = $_; wrap = $true; spacing = 'Small' } }
        $card = @{ type = 'AdaptiveCard'; version = '1.4'; '$schema' = 'http://adaptivecards.io/schemas/adaptive-card.json'; body = $body }
        if ($DashboardUrl) { $card.actions = @(@{ type = 'Action.OpenUrl'; title = 'Open dashboard'; url = $DashboardUrl }) }
        $payload = @{ type = 'message'; attachments = @(@{ contentType = 'application/vnd.microsoft.card.adaptive'; content = $card }) }
    }

    if ($PSCmdlet.ShouldProcess($Type, 'Send health notification')) {
        Invoke-RestMethod -Method Post -Uri $WebhookUrl -Body ($payload | ConvertTo-Json -Depth 10) -ContentType 'application/json' -ErrorAction Stop | Out-Null
    }
}

#endregion

Export-ModuleMember -Function New-HealthResult, Invoke-AzGraphQuery, Get-AzureHealthStatus, Get-AzureLocalHealth,
    Get-RubrikHealth, Add-HealthRunbook, ConvertTo-HealthDashboard, Send-HealthNotification
