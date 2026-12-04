variable "name" {
  description = "Name stem, e.g. corp-prod."
  type        = string
}

variable "location" {
  description = "Azure region."
  type        = string
}

variable "resource_group_name" {
  description = "Resource group for the vault."
  type        = string
}

variable "storage_redundancy" {
  description = "GeoRedundant, ZoneRedundant or LocallyRedundant."
  type        = string
  default     = "GeoRedundant"
}

variable "immutability" {
  description = "Disabled, Unlocked or Locked."
  type        = string
  default     = "Unlocked"

  validation {
    condition     = contains(["Disabled", "Unlocked", "Locked"], var.immutability)
    error_message = "immutability must be Disabled, Unlocked or Locked."
  }
}

variable "backup_time_utc" {
  description = "Daily backup time (HH:MM, UTC)."
  type        = string
  default     = "23:00"
}

variable "retention" {
  description = "Retention counts: daily (days), weekly (weeks), monthly (months)."
  type = object({
    daily   = number
    weekly  = number
    monthly = number
  })
}

variable "log_analytics_workspace_id" {
  description = "Workspace for vault diagnostics and the failed-job alert."
  type        = string
}

variable "action_group_id" {
  description = "Action group notified when backup jobs fail."
  type        = string
}

variable "tags" {
  description = "Resource tags."
  type        = map(string)
  default     = {}
}
