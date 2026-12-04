output "hub_vnet_id" {
  description = "Hub VNet ID."
  value       = module.network.hub_vnet_id
}

output "spoke_subnet_ids" {
  description = "Spoke subnet IDs keyed \"spoke/subnet\" - place workloads here."
  value       = module.network.spoke_subnet_ids
}

output "log_analytics_workspace_id" {
  description = "Central Log Analytics workspace (also used by the PowerShell health checks)."
  value       = module.monitoring.log_analytics_workspace_id
}

output "action_group_id" {
  description = "Operations action group for additional alert rules."
  value       = module.monitoring.action_group_id
}

output "recovery_vault_name" {
  description = "Recovery Services vault name."
  value       = module.backup.vault_name
}

output "vm_backup_policy_id" {
  description = "Daily VM backup policy ID - pass to azurerm_backup_protected_vm."
  value       = module.backup.vm_policy_id
}

output "key_vault_uri" {
  description = "Key Vault URI."
  value       = module.keyvault.key_vault_uri
}
