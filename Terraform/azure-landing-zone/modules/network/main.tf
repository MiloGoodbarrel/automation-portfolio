############################################################
# Hub-and-spoke network
# - Hub VNet with GatewaySubnet, AzureBastionSubnet and a shared-services subnet
# - One VNet per spoke, peered both ways with the hub
# - One NSG per spoke subnet: inbound from the Internet denied explicitly,
#   intra-VNet and Azure Load Balancer traffic allowed by Azure defaults
############################################################

locals {
  # Hub subnets carved from the hub address space (/22 -> /26, /26, /24)
  hub_subnets = {
    GatewaySubnet      = cidrsubnet(var.hub_address_space, 4, 0)
    AzureBastionSubnet = cidrsubnet(var.hub_address_space, 4, 1)
    shared             = cidrsubnet(var.hub_address_space, 2, 1)
  }

  # Flatten spoke subnets: "app/web" => { spoke = "app", name = "web", cidr = ... }
  spoke_subnets = merge([
    for spoke, cfg in var.spokes : {
      for subnet, cidr in cfg.subnets : "${spoke}/${subnet}" => {
        spoke = spoke
        name  = subnet
        cidr  = cidr
      }
    }
  ]...)
}

resource "azurerm_virtual_network" "hub" {
  name                = "vnet-${var.name}-hub"
  location            = var.location
  resource_group_name = var.resource_group_name
  address_space       = [var.hub_address_space]
  tags                = var.tags
}

resource "azurerm_subnet" "hub" {
  for_each = local.hub_subnets

  name                 = each.key
  resource_group_name  = var.resource_group_name
  virtual_network_name = azurerm_virtual_network.hub.name
  address_prefixes     = [each.value]
}

resource "azurerm_virtual_network" "spoke" {
  for_each = var.spokes

  name                = "vnet-${var.name}-${each.key}"
  location            = var.location
  resource_group_name = var.resource_group_name
  address_space       = [each.value.address_space]
  tags                = var.tags
}

resource "azurerm_subnet" "spoke" {
  for_each = local.spoke_subnets

  name                 = "snet-${each.value.name}"
  resource_group_name  = var.resource_group_name
  virtual_network_name = azurerm_virtual_network.spoke[each.value.spoke].name
  address_prefixes     = [each.value.cidr]
}

resource "azurerm_network_security_group" "spoke" {
  for_each = local.spoke_subnets

  name                = "nsg-${var.name}-${each.value.spoke}-${each.value.name}"
  location            = var.location
  resource_group_name = var.resource_group_name
  tags                = var.tags

  security_rule {
    name                       = "Deny-Internet-Inbound"
    priority                   = 4000
    direction                  = "Inbound"
    access                     = "Deny"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "Internet"
    destination_address_prefix = "*"
  }
}

resource "azurerm_subnet_network_security_group_association" "spoke" {
  for_each = local.spoke_subnets

  subnet_id                 = azurerm_subnet.spoke[each.key].id
  network_security_group_id = azurerm_network_security_group.spoke[each.key].id
}

resource "azurerm_virtual_network_peering" "hub_to_spoke" {
  for_each = var.spokes

  name                         = "peer-hub-to-${each.key}"
  resource_group_name          = var.resource_group_name
  virtual_network_name         = azurerm_virtual_network.hub.name
  remote_virtual_network_id    = azurerm_virtual_network.spoke[each.key].id
  allow_virtual_network_access = true
  allow_forwarded_traffic      = true
  allow_gateway_transit        = var.use_hub_gateway
}

resource "azurerm_virtual_network_peering" "spoke_to_hub" {
  for_each = var.spokes

  name                         = "peer-${each.key}-to-hub"
  resource_group_name          = var.resource_group_name
  virtual_network_name         = azurerm_virtual_network.spoke[each.key].name
  remote_virtual_network_id    = azurerm_virtual_network.hub.id
  allow_virtual_network_access = true
  allow_forwarded_traffic      = true
  use_remote_gateways          = var.use_hub_gateway
}
