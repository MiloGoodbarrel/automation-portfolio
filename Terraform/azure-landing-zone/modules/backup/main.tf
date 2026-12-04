############################################################
# Backup
# - Recovery Services vault: soft delete, immutability, optional cross-region restore
# - Daily enhanced (V2) VM backup policy with daily/weekly/monthly retention
# - Vault diagnostics to Log Analytics (resource-specific tables)
# - Log alert when any backup job fails
############################################################

resource "azurerm_recovery_services_vault" "this" {
  name                = "rsv-${var.name}"
  location            = var.location
  resource_group_name = var.resource_group_name
  sku                 = "Standard"

  storage_mode_type            = var.storage_redundancy
  cross_region_restore_enabled = var.storage_redundancy == "GeoRedundant"
  soft_delete_enabled          = true
  immutability                 = var.immutability

  tags = var.tags
}

resource "azurerm_backup_policy_vm" "daily" {
  name                = "pol-vm-daily-${var.retention.daily}d"
  resource_group_name = var.resource_group_name
  recovery_vault_name = azurerm_recovery_services_vault.this.name
  policy_type         = "V2"
  timezone            = "UTC"

  instant_restore_retention_days = 5

  backup {
    frequency = "Daily"
    time      = var.backup_time_utc
  }

  retention_daily {
    count = var.retention.daily
  }

  retention_weekly {
    count    = var.retention.weekly
    weekdays = ["Sunday"]
  }

  retention_monthly {
    count    = var.retention.monthly
    weekdays = ["Sunday"]
    weeks    = ["First"]
  }
}

# Resource-specific ("Dedicated") tables are required for the AddonAzureBackup* queries
resource "azurerm_monitor_diagnostic_setting" "vault" {
  name                           = "diag-to-law"
  target_resource_id             = azurerm_recovery_services_vault.this.id
  log_analytics_workspace_id     = var.log_analytics_workspace_id
  log_analytics_destination_type = "Dedicated"

  dynamic "enabled_log" {
    for_each = toset([
      "CoreAzureBackup",
      "AddonAzureBackupJobs",
      "AddonAzureBackupAlerts",
      "AddonAzureBackupPolicy",
      "AddonAzureBackupStorage",
      "AddonAzureBackupProtectedInstance",
    ])
    content {
      category = enabled_log.value
    }
  }
}

resource "azurerm_monitor_scheduled_query_rules_alert_v2" "backup_failed" {
  name                 = "alert-${var.name}-backup-job-failed"
  resource_group_name  = var.resource_group_name
  location             = var.location
  description          = "One or more Azure Backup jobs failed in the last hour."
  severity             = 1
  scopes               = [var.log_analytics_workspace_id]
  evaluation_frequency = "PT1H"
  window_duration      = "PT1H"

  # The AddonAzureBackupJobs table only exists after the first job reports in,
  # so skip creation-time query validation.
  skip_query_validation   = true
  auto_mitigation_enabled = true

  criteria {
    query                   = <<-KQL
      AddonAzureBackupJobs
      | where JobOperation == "Backup" and JobStatus == "Failed"
      | summarize FailedJobs = count() by BackupItemUniqueId, JobFailureCode
    KQL
    time_aggregation_method = "Count"
    operator                = "GreaterThan"
    threshold               = 0

    failing_periods {
      minimum_failing_periods_to_trigger_alert = 1
      number_of_evaluation_periods             = 1
    }
  }

  action {
    action_groups = [var.action_group_id]
  }

  tags = var.tags
}
