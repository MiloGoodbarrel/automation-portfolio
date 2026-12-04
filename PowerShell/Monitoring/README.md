# Unified Infrastructure Health Monitoring

One scheduled check that answers "is anything broken?" across **Microsoft Azure**,
**Azure Local (Azure Stack HCI)** and **Rubrik Security Cloud**. It publishes a single
dashboard, sends one Teams/Slack alert, and links every finding to its runbook so
whoever picks up the alert knows what to do next.

```
Monitoring/
├── Invoke-InfrastructureHealthCheck.ps1   # orchestrator: run collectors, dashboard, alert, exit code
├── infra-health-config.example.json       # copy to infra-health-config.json (git-ignored)
└── InfraHealth/                           # module
    ├── InfraHealth.psd1
    └── InfraHealth.psm1
```

## What is checked

| Source | Checks | How |
|--------|--------|-----|
| Azure | Resources not *Available* (Resource Health); Azure Monitor alerts currently fired; active Service Health incidents/maintenance; failed Azure Backup jobs | Azure Resource Graph - one query covers every subscription the identity can read |
| Azure Local | Cluster node state; CSV state; storage pool and virtual disk health; unhealthy physical disks; Health Service faults; Azure Arc registration, connectivity and last sync | PowerShell remoting to the cluster + Resource Graph |
| Rubrik | Cluster connectivity; failed backup/archival activities; objects out of SLA compliance | Rubrik Security Cloud GraphQL API (service account) |

Every finding has the same shape (`Source, Category, Name, Status, Detail, Runbook`),
so adding a platform only means writing one collector function.

**Monitoring the monitor:** if a collector fails (expired secret, API change,
unreachable cluster), it is reported as **Critical** with "health of this platform is
UNKNOWN" - a broken check is never shown as green.

## Outputs

- `health-dashboard.html` - self-contained dashboard (status tiles per source, findings
  sorted by severity, runbook links); host it on an intranet share/web server
- `health-<timestamp>.json` / `.csv` - full results for trending (30 days kept)
- Teams Workflows (Adaptive Card) or Slack message when anything is Warning/Critical
- Exit code `0` healthy, `1` warning, `2` critical - usable by any scheduler or monitor

## Setup

```powershell
Install-Module Az.Accounts, Az.ResourceGraph, Microsoft.PowerShell.SecretManagement, Microsoft.PowerShell.SecretStore -Scope CurrentUser

# Secrets are referenced by name in the config, never stored in it
Set-Secret -Name RubrikServiceAccountSecret -Secret (Read-Host -AsSecureString)
Set-Secret -Name InfraHealthTeamsWebhook    -Secret 'https://...'

Copy-Item .\infra-health-config.example.json .\infra-health-config.json   # then edit
Connect-AzAccount            # or set "useManagedIdentity": true on an Azure VM / Arc server
.\Invoke-InfrastructureHealthCheck.ps1 -ConfigPath .\infra-health-config.json
```

Schedule it (Task Scheduler, Azure Automation Hybrid Worker) every 10-15 minutes.

### Permissions

- **Azure:** *Reader* on the subscriptions/management group to be covered
- **Azure Local:** an account that can remote into the cluster nodes and read cluster/storage state
- **Rubrik:** an RSC service account with a read-only role

### Rubrik GraphQL schema

The default queries live in `$script:DefaultRubrikQueries` in the module. RSC's schema
changes over time; if a query is rejected, that section reports a Warning with the
GraphQL error, and the other sections still run. Test an adjusted query in the RSC API
Playground and put it in the config under `rubrik.queries` (`clusters`, `failedJobs`,
`compliance`) - no code change needed.

## Related

- `Terraform/azure-landing-zone` creates the Log Analytics workspace, action group and
  backup-failure alert that complement this check.
- `PowerShell/Cloud/Azure/Get-AzureBackupCoverageReport.ps1` answers the follow-up
  question: *what isn't being backed up at all?*
