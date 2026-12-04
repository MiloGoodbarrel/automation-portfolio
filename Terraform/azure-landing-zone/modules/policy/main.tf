############################################################
# Baseline Azure Policy assignments (built-in definitions, looked up by
# display name so no GUIDs are hard-coded):
# - Allowed locations                       (Deny)
# - Require a tag on resource groups        (Deny, one assignment per tag)
# - Azure Backup should be enabled for VMs  (AuditIfNotExists - feeds compliance reporting)
############################################################

data "azurerm_policy_definition" "allowed_locations" {
  display_name = "Allowed locations"
}

data "azurerm_policy_definition" "require_rg_tag" {
  display_name = "Require a tag on resource groups"
}

data "azurerm_policy_definition" "vm_backup" {
  display_name = "Azure Backup should be enabled for Virtual Machines"
}

resource "azurerm_subscription_policy_assignment" "allowed_locations" {
  name                 = "allowed-locations"
  display_name         = "Allowed locations"
  subscription_id      = var.subscription_resource_id
  policy_definition_id = data.azurerm_policy_definition.allowed_locations.id

  parameters = jsonencode({
    listOfAllowedLocations = { value = var.allowed_locations }
  })
}

resource "azurerm_subscription_policy_assignment" "require_rg_tag" {
  for_each = toset(var.required_tags)

  name                 = "require-rg-tag-${lower(each.value)}"
  display_name         = "Require tag '${each.value}' on resource groups"
  subscription_id      = var.subscription_resource_id
  policy_definition_id = data.azurerm_policy_definition.require_rg_tag.id

  parameters = jsonencode({
    tagName = { value = each.value }
  })
}

resource "azurerm_subscription_policy_assignment" "vm_backup" {
  name                 = "audit-vm-backup"
  display_name         = "Audit VMs without Azure Backup"
  subscription_id      = var.subscription_resource_id
  policy_definition_id = data.azurerm_policy_definition.vm_backup.id
}
