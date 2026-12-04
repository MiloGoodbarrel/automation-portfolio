################################################
# Author: Luis Ramirez                         #
# Created: 12-4-2026                           #
################################################
<#
.SYNOPSIS
    Runs the unified infrastructure health check (Azure, Azure Local, Rubrik), publishes an
    HTML dashboard and alerts Teams/Slack when anything is Warning or Critical.

.DESCRIPTION
    Each enabled collector runs independently; if a collector itself fails (expired
    secret, API change, cluster unreachable) that becomes a Critical "Collector" result,
    so a broken monitor is never mistaken for a healthy estate.

    Outputs (in -OutputPath):
        health-dashboard.html   - latest dashboard (self-contained, safe to host/email)
        health-<timestamp>.json - full results for trending / ingestion
        health-<timestamp>.csv  - same, for Excel

    Exit codes: 0 = all healthy, 1 = warnings, 2 = critical (for schedulers/monitoring).

.PARAMETER ConfigPath
    JSON config (see infra-health-config.example.json). Secrets are referenced by name and
    resolved from SecretManagement (Get-Secret) or environment variables - never stored in it.

.PARAMETER NotifyAlways
    Send the notification even when everything is healthy (daily "all clear").

.EXAMPLE
    .\Invoke-InfrastructureHealthCheck.ps1 -ConfigPath .\infra-health-config.json

.EXAMPLE
    # Scheduled every 15 minutes on a management server / Azure Automation hybrid worker
    .\Invoke-InfrastructureHealthCheck.ps1 -ConfigPath D:\Monitoring\infra-health-config.json -OutputPath D:\Monitoring\www

.NOTES
    Author: Luis Ramirez
    Modules: Az.Accounts, Az.ResourceGraph (Azure / Azure Local registration),
             FailoverClusters + Storage on the Azure Local nodes (queried remotely),
             Microsoft.PowerShell.SecretManagement (recommended for secrets).
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory = $true)]
    [ValidateScript({ Test-Path $_ })]
    [string]$ConfigPath,

    [Parameter(Mandatory = $false)]
    [string]$OutputPath = (Join-Path $PSScriptRoot 'output'),

    [Parameter(Mandatory = $false)]
    [switch]$NotifyAlways
)

Import-Module (Join-Path $PSScriptRoot 'InfraHealth\InfraHealth.psd1') -Force

function Resolve-ConfigSecret {
    <# A config value of { "secretName": "x" } or { "env": "X" } is resolved at runtime. #>
    param($Reference)
    if ($null -eq $Reference) { return $null }
    if ($Reference -is [string]) { return $Reference }
    if ($Reference.PSObject.Properties.Name -contains 'secretName') {
        return Get-Secret -Name $Reference.secretName -AsPlainText -ErrorAction Stop
    }
    if ($Reference.PSObject.Properties.Name -contains 'env') {
        $value = [Environment]::GetEnvironmentVariable($Reference.env)
        if (-not $value) { throw "Environment variable $($Reference.env) is not set" }
        return $value
    }
    throw "Unsupported secret reference: $($Reference | ConvertTo-Json -Compress)"
}

function Invoke-Collector {
    param([string]$Name, [scriptblock]$Script)
    try {
        Write-Verbose "Running collector: $Name"
        & $Script
    }
    catch {
        New-HealthResult -Source Collector -Category $Name -Name "$Name collector" -Status Critical `
            -Detail "Collector failed - health of this platform is UNKNOWN: $($_.Exception.Message)"
    }
}

$config = Get-Content -Path $ConfigPath -Raw | ConvertFrom-Json
if (-not (Test-Path $OutputPath)) { New-Item -ItemType Directory -Path $OutputPath -Force | Out-Null }

$results = New-Object System.Collections.Generic.List[object]
$subscriptions = @()
$azureConnected = $false

# ---------- Azure sign-in (shared by Azure + Azure Local registration checks) ----------
$needsAzure = ($config.azure -and $config.azure.enabled) -or
              ($config.azureLocal -and $config.azureLocal.enabled -and $config.azureLocal.checkAzureRegistration)
if ($needsAzure) {
    $subscriptions = @($config.azure.subscriptionIds | Where-Object { $_ })
    $results.AddRange(@(Invoke-Collector -Name 'AzureSignIn' -Script {
        Import-Module Az.Accounts, Az.ResourceGraph -ErrorAction Stop
        if (-not (Get-AzContext)) {
            if ($config.azure.useManagedIdentity) { Connect-AzAccount -Identity -ErrorAction Stop | Out-Null }
            else { throw "No Azure context. Run Connect-AzAccount, or set azure.useManagedIdentity in the config." }
        }
        $script:azureConnected = $true
    }))
}

# ---------- Collectors ----------
if ($config.azure -and $config.azure.enabled -and $azureConnected) {
    $results.AddRange(@(Invoke-Collector -Name 'Azure' -Script {
        Get-AzureHealthStatus -SubscriptionId $subscriptions -BackupLookbackHours ([int]($config.azure.backupLookbackHours | ForEach-Object { if ($_) { $_ } else { 24 } }))
    }))
}

if ($config.azureLocal -and $config.azureLocal.enabled) {
    $results.AddRange(@(Invoke-Collector -Name 'AzureLocal' -Script {
        $params = @{ ClusterName = @($config.azureLocal.clusters) }
        if ($config.azureLocal.checkAzureRegistration -and $azureConnected) {
            $params.IncludeAzureRegistration = $true
            $params.SubscriptionId = $subscriptions
        }
        Get-AzureLocalHealth @params
    }))
}

if ($config.rubrik -and $config.rubrik.enabled) {
    $results.AddRange(@(Invoke-Collector -Name 'Rubrik' -Script {
        $secret = ConvertTo-SecureString (Resolve-ConfigSecret $config.rubrik.clientSecret) -AsPlainText -Force
        $cred = New-Object System.Management.Automation.PSCredential ($config.rubrik.clientId, $secret)
        $queries = @{}
        if ($config.rubrik.queries) {
            foreach ($p in $config.rubrik.queries.PSObject.Properties) { $queries[$p.Name] = $p.Value }
        }
        Get-RubrikHealth -Url $config.rubrik.url -ServiceAccount $cred -Queries $queries `
            -LookbackHours ([int]($config.rubrik.lookbackHours | ForEach-Object { if ($_) { $_ } else { 24 } }))
    }))
}

if ($results.Count -eq 0) {
    Write-Error "No collectors are enabled in $ConfigPath"
    exit 2
}

# ---------- Runbooks, outputs ----------
$runbooks = @{}
if ($config.runbooks) { foreach ($p in $config.runbooks.PSObject.Properties) { $runbooks[$p.Name] = $p.Value } }
$final = @($results | Add-HealthRunbook -RunbookMap $runbooks)

$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$dashboard = Join-Path $OutputPath 'health-dashboard.html'
ConvertTo-HealthDashboard -Results $final -Title ($config.title | ForEach-Object { if ($_) { $_ } else { 'Infrastructure Health' } }) |
    Set-Content -Path $dashboard -Encoding UTF8
$final | ConvertTo-Json -Depth 4 | Set-Content -Path (Join-Path $OutputPath "health-$stamp.json") -Encoding UTF8
$final | Export-Csv -Path (Join-Path $OutputPath "health-$stamp.csv") -NoTypeInformation

# Keep 30 days of history
Get-ChildItem -Path $OutputPath -Filter 'health-2*' | Where-Object LastWriteTime -lt (Get-Date).AddDays(-30) | Remove-Item -Force

$critical = @($final | Where-Object Status -eq 'Critical').Count
$warning = @($final | Where-Object Status -eq 'Warning').Count
Write-Host ("Health check: {0} critical, {1} warning, {2} healthy - {3}" -f $critical, $warning,
    @($final | Where-Object Status -eq 'Healthy').Count, $dashboard) -ForegroundColor $(if ($critical) { 'Red' } elseif ($warning) { 'Yellow' } else { 'Green' })

# ---------- Notify ----------
if ($config.notification -and $config.notification.webhookUrl -and ($critical -or $warning -or $NotifyAlways)) {
    try {
        Send-HealthNotification -Results $final -WebhookUrl (Resolve-ConfigSecret $config.notification.webhookUrl) `
            -Type ($config.notification.type | ForEach-Object { if ($_) { $_ } else { 'Teams' } }) `
            -DashboardUrl $config.notification.dashboardUrl
    }
    catch {
        Write-Warning "Notification failed: $($_.Exception.Message)"
    }
}

if ($critical) { exit 2 } elseif ($warning) { exit 1 } else { exit 0 }
