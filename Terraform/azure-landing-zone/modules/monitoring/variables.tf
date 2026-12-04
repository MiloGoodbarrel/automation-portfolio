variable "name" {
  description = "Name stem, e.g. corp-prod."
  type        = string
}

variable "location" {
  description = "Azure region."
  type        = string
}

variable "resource_group_name" {
  description = "Resource group for monitoring resources."
  type        = string
}

variable "subscription_resource_id" {
  description = "Subscription resource ID (/subscriptions/<guid>) used as the alert scope."
  type        = string
}

variable "service_health_locations" {
  description = "Regions for Service Health alerts (include \"Global\" for non-regional services)."
  type        = list(string)
}

variable "retention_days" {
  description = "Log Analytics retention in days."
  type        = number
  default     = 90
}

variable "alert_emails" {
  description = "Email receivers for the operations action group."
  type        = list(string)
  default     = []
}

variable "alert_webhook_url" {
  description = "Optional webhook receiver URL."
  type        = string
  default     = ""
  sensitive   = true
}

variable "tags" {
  description = "Resource tags."
  type        = map(string)
  default     = {}
}
