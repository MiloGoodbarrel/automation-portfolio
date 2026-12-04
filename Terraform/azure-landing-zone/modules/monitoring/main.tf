############################################################
# Central monitoring
# - Log Analytics workspace (diagnostics target for vault, Key Vault, etc.)
# - Operations action group (email + optional webhook)
# - Subscription-wide Service Health and Resource Health alerts
############################################################

resource "azurerm_log_analytics_workspace" "this" {
  name                = "log-${var.name}"
  location            = var.location
  resource_group_name = var.resource_group_name
  sku                 = "PerGB2018"
  retention_in_days   = var.retention_days
  tags                = var.tags
}

resource "azurerm_monitor_action_group" "ops" {
  name                = "ag-${var.name}-ops"
  resource_group_name = var.resource_group_name
  short_name          = substr("ops${replace(var.name, "-", "")}", 0, 12)
  tags                = var.tags

  dynamic "email_receiver" {
    for_each = toset(var.alert_emails)
    content {
      name                    = "email-${replace(email_receiver.value, "@", "-at-")}"
      email_address           = email_receiver.value
      use_common_alert_schema = true
    }
  }

  dynamic "webhook_receiver" {
    for_each = var.alert_webhook_url == "" ? [] : [var.alert_webhook_url]
    content {
      name                    = "webhook"
      service_uri             = webhook_receiver.value
      use_common_alert_schema = true
    }
  }
}

# Azure platform incidents / maintenance affecting our regions
resource "azurerm_monitor_activity_log_alert" "service_health" {
  name                = "alert-${var.name}-service-health"
  resource_group_name = var.resource_group_name
  location            = "global"
  scopes              = [var.subscription_resource_id]
  description         = "Azure Service Health incidents, maintenance and advisories in our regions."
  tags                = var.tags

  criteria {
    category = "ServiceHealth"
    service_health {
      events    = ["Incident", "Maintenance", "Security"]
      locations = var.service_health_locations
    }
  }

  action {
    action_group_id = azurerm_monitor_action_group.ops.id
  }
}

# Any resource in the subscription becoming Degraded/Unavailable
resource "azurerm_monitor_activity_log_alert" "resource_health" {
  name                = "alert-${var.name}-resource-health"
  resource_group_name = var.resource_group_name
  location            = "global"
  scopes              = [var.subscription_resource_id]
  description         = "A resource changed to Degraded or Unavailable (platform-initiated)."
  tags                = var.tags

  criteria {
    category = "ResourceHealth"
    resource_health {
      current  = ["Degraded", "Unavailable"]
      previous = ["Available"]
      reason   = ["PlatformInitiated", "Unknown"]
    }
  }

  action {
    action_group_id = azurerm_monitor_action_group.ops.id
  }
}
