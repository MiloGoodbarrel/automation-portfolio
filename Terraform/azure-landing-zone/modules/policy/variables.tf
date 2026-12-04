variable "subscription_resource_id" {
  description = "Subscription resource ID (/subscriptions/<guid>)."
  type        = string
}

variable "allowed_locations" {
  description = "Regions allowed by policy."
  type        = list(string)
}

variable "required_tags" {
  description = "Tags every resource group must carry."
  type        = list(string)
  default     = ["Owner", "CostCenter"]
}
