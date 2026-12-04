################################################
# Author: Luis Ramirez                         #
# Created: 12-4-2026                           #
################################################
#
# Azure landing zone (single subscription)
#
#   rg-<prefix>-<env>-network     hub-and-spoke VNets, peering, NSGs
#   rg-<prefix>-<env>-management  Log Analytics, action group, platform alerts,
#                                 Recovery Services vault + VM backup policy,
#                                 Key Vault
#   subscription                  baseline Azure Policy assignments
#
# Built for brownfield adoption: existing workloads move into the spokes, VMs
# are protected with module.backup.vm_policy_id, and everything reports to one
# Log Analytics workspace that the PowerShell health checks also query.
#

data "azurerm_subscription" "current" {}

locals {
  name = "${var.name_prefix}-${var.environment}"
  tags = merge(var.tags, { Environment = var.environment })
}

resource "azurerm_resource_group" "network" {
  name     = "rg-${local.name}-network"
  location = var.location
  tags     = local.tags
}

resource "azurerm_resource_group" "management" {
  name     = "rg-${local.name}-management"
  location = var.location
  tags     = local.tags
}

module "network" {
  source = "./modules/network"

  name                = local.name
  location            = var.location
  resource_group_name = azurerm_resource_group.network.name
  hub_address_space   = var.hub_address_space
  spokes              = var.spokes
  use_hub_gateway     = var.use_hub_gateway
  tags                = local.tags
}

module "monitoring" {
  source = "./modules/monitoring"

  name                     = local.name
  location                 = var.location
  resource_group_name      = azurerm_resource_group.management.name
  subscription_resource_id = data.azurerm_subscription.current.id
  service_health_locations = ["Global", var.location]
  retention_days           = var.log_retention_days
  alert_emails             = var.alert_emails
  alert_webhook_url        = var.alert_webhook_url
  tags                     = local.tags
}

module "backup" {
  source = "./modules/backup"

  name                       = local.name
  location                   = var.location
  resource_group_name        = azurerm_resource_group.management.name
  storage_redundancy         = var.backup_storage_redundancy
  immutability               = var.backup_immutability
  backup_time_utc            = var.backup_time_utc
  retention                  = var.backup_retention
  log_analytics_workspace_id = module.monitoring.log_analytics_workspace_id
  action_group_id            = module.monitoring.action_group_id
  tags                       = local.tags
}

module "keyvault" {
  source = "./modules/keyvault"

  name                       = local.name
  location                   = var.location
  resource_group_name        = azurerm_resource_group.management.name
  allowed_ips                = var.key_vault_allowed_ips
  log_analytics_workspace_id = module.monitoring.log_analytics_workspace_id
  tags                       = local.tags
}

module "policy" {
  source = "./modules/policy"
  count  = var.enable_policy_assignments ? 1 : 0

  subscription_resource_id = data.azurerm_subscription.current.id
  allowed_locations        = var.allowed_locations
  required_tags            = ["Owner", "CostCenter"]
}
