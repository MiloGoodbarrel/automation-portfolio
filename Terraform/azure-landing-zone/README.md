# Azure Landing Zone (Terraform)

A single-subscription Azure foundation for brownfield adoption: hub-and-spoke
networking, central monitoring, backup, Key Vault and baseline policy, built from
small modules.

```
azure-landing-zone/
├── main.tf / variables.tf / outputs.tf / versions.tf
├── terraform.tfvars.example
├── backend.hcl.example         # remote state (azurerm backend, partial config)
└── modules/
    ├── network/      # hub VNet (Gateway, Bastion, shared subnets), spokes, peering, NSGs
    ├── monitoring/   # Log Analytics, action group, Service Health + Resource Health alerts
    ├── backup/       # Recovery Services vault, enhanced VM policy, diagnostics, failed-job alert
    ├── keyvault/     # RBAC Key Vault, purge protection, firewall, audit logs
    └── policy/       # Allowed locations, required RG tags, audit VMs without backup
```

## What it builds

| Area | Resources | Notes |
|------|-----------|-------|
| Network | Hub VNet + one VNet per spoke, two-way peering, NSG per spoke subnet | Spokes are a map variable - add one and `apply`. Gateway transit is a toggle for when a VPN/ExpressRoute gateway exists |
| Monitoring | Log Analytics workspace, operations action group | Email + optional webhook (Teams workflow, Slack, ServiceNow) |
| Platform alerts | Service Health (incident/maintenance/security) and Resource Health (Degraded/Unavailable) | Subscription scope |
| Backup | Recovery Services vault (soft delete, immutability, GRS + cross-region restore), daily V2 VM policy with daily/weekly/monthly retention | Vault logs go to resource-specific tables; a log alert fires on any failed backup job |
| Secrets | Key Vault with RBAC, purge protection, default-deny firewall | Deployer gets *Key Vault Administrator*; audit events to Log Analytics |
| Governance | Allowed locations, `Owner`/`CostCenter` tags on resource groups, audit VMs without backup | Built-in definitions looked up by display name; can be disabled |

## Usage

```bash
cd Terraform/azure-landing-zone
cp terraform.tfvars.example terraform.tfvars      # git-ignored
cp backend.hcl.example backend.hcl                # git-ignored
az login
terraform init -backend-config=backend.hcl
terraform plan -out tfplan
terraform apply tfplan
```

Protect a VM with the policy this stack creates:

```hcl
resource "azurerm_backup_protected_vm" "app01" {
  resource_group_name = "rg-corp-prod-management"
  recovery_vault_name = "rsv-corp-prod"
  source_vm_id        = azurerm_linux_virtual_machine.app01.id
  backup_policy_id    = "<vm_backup_policy_id output>"
}
```

## Requirements

- Terraform 1.5+, AzureRM provider 4.x
- *Contributor* on the subscription, plus *User Access Administrator* (Key Vault role
  assignment) and *Resource Policy Contributor* (policy assignments - or set
  `enable_policy_assignments = false`)

## Design notes

- **Immutability** defaults to `Unlocked` so it can be reviewed before being made
  permanent; `Locked` cannot be undone.
- **Failed-backup alert** skips query validation because the `AddonAzureBackupJobs`
  table only appears after the first job reports.
- **Resource-group deletion** is blocked while resources exist
  (`prevent_deletion_if_contains_resources`), and Key Vault purge protection is on.
- Companion scripts: `PowerShell/Cloud/Azure/Get-AzureBackupCoverageReport.ps1`
  (finds unprotected or failing workloads) and `PowerShell/Monitoring/InfraHealth`
  (health dashboard across Azure, Azure Local and Rubrik).
