variable "name" {
  description = "Name stem, e.g. corp-prod."
  type        = string
}

variable "location" {
  description = "Azure region."
  type        = string
}

variable "resource_group_name" {
  description = "Resource group for network resources."
  type        = string
}

variable "hub_address_space" {
  description = "Hub VNet CIDR (a /22 or larger is expected)."
  type        = string
}

variable "spokes" {
  description = "Spoke VNets: name => { address_space, subnets = { name => cidr } }."
  type = map(object({
    address_space = string
    subnets       = map(string)
  }))
}

variable "use_hub_gateway" {
  description = "Enable gateway transit from the hub to spokes."
  type        = bool
  default     = false
}

variable "tags" {
  description = "Resource tags."
  type        = map(string)
  default     = {}
}
