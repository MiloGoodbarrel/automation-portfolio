output "hub_vnet_id" {
  description = "Hub VNet ID."
  value       = azurerm_virtual_network.hub.id
}

output "hub_subnet_ids" {
  description = "Hub subnet IDs by name."
  value       = { for k, s in azurerm_subnet.hub : k => s.id }
}

output "spoke_vnet_ids" {
  description = "Spoke VNet IDs by spoke name."
  value       = { for k, v in azurerm_virtual_network.spoke : k => v.id }
}

output "spoke_subnet_ids" {
  description = "Spoke subnet IDs keyed \"spoke/subnet\"."
  value       = { for k, s in azurerm_subnet.spoke : k => s.id }
}
