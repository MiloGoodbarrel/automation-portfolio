variable "subscription_id" {
  description = "Target Azure subscription ID."
  type        = string
}

variable "location" {
  description = "Primary Azure region."
  type        = string
  default     = "westus3"
}

variable "environment" {
  description = "Environment name (prod, staging, dev)."
  type        = string
  default     = "prod"
}

variable "name_prefix" {
  description = "Short organisation/workload prefix used in resource names (lowercase letters/digits)."
  type        = string
  default     = "corp"

  validation {
    condition     = can(regex("^[a-z0-9]{2,8}$", var.name_prefix))
    error_message = "name_prefix must be 2-8 lowercase letters or digits."
  }
}

variable "tags" {
  description = "Tags applied to every resource. Owner and CostCenter are enforced by policy on resource groups."
  type        = map(string)
  default = {
    Owner      = "Infrastructure"
    CostCenter = "IT"
    ManagedBy  = "Terraform"
  }
}

# ---------------- Networking ----------------

variable "hub_address_space" {
  description = "Address space of the hub VNet."
  type        = string
  default     = "10.100.0.0/22"
}

variable "spokes" {
  description = "Spoke VNets keyed by name. Each spoke is peered to the hub and gets an NSG per subnet."
  type = map(object({
    address_space = string
    subnets       = map(string) # subnet name => CIDR
  }))
  default = {
    app = {
      address_space = "10.101.0.0/22"
      subnets = {
        web = "10.101.0.0/24"
        app = "10.101.1.0/24"
      }
    }
    data = {
      address_space = "10.102.0.0/22"
      subnets = {
        sql = "10.102.0.0/24"
      }
    }
  }
}

variable "use_hub_gateway" {
  description = "Set true once a VPN/ExpressRoute gateway exists in the hub's GatewaySubnet so spokes use it."
  type        = bool
  default     = false
}

# ---------------- Monitoring ----------------

variable "log_retention_days" {
  description = "Log Analytics retention in days."
  type        = number
  default     = 90
}

variable "alert_emails" {
  description = "Email addresses for the operations action group."
  type        = list(string)
  default     = []
}

variable "alert_webhook_url" {
  description = "Optional webhook (Teams workflow, Slack, ServiceNow) for alerts. Leave empty to skip."
  type        = string
  default     = ""
  sensitive   = true
}

# ---------------- Backup ----------------

variable "backup_time_utc" {
  description = "Daily VM backup start time (HH:MM, UTC)."
  type        = string
  default     = "23:00"
}

variable "backup_retention" {
  description = "VM backup retention: daily days, weekly weeks, monthly months."
  type = object({
    daily   = number
    weekly  = number
    monthly = number
  })
  default = {
    daily   = 30
    weekly  = 12
    monthly = 12
  }
}

variable "backup_storage_redundancy" {
  description = "Recovery Services vault storage: GeoRedundant (enables cross-region restore), ZoneRedundant or LocallyRedundant."
  type        = string
  default     = "GeoRedundant"

  validation {
    condition     = contains(["GeoRedundant", "ZoneRedundant", "LocallyRedundant"], var.backup_storage_redundancy)
    error_message = "backup_storage_redundancy must be GeoRedundant, ZoneRedundant or LocallyRedundant."
  }
}

variable "backup_immutability" {
  description = "Vault immutability: Disabled, Unlocked (can be disabled later) or Locked (irreversible)."
  type        = string
  default     = "Unlocked"
}

# ---------------- Key Vault ----------------

variable "key_vault_allowed_ips" {
  description = "Public IPs/CIDRs allowed to reach Key Vault (network ACL default is Deny)."
  type        = list(string)
  default     = []
}

# ---------------- Policy ----------------

variable "enable_policy_assignments" {
  description = "Assign baseline Azure Policies at subscription scope (requires Resource Policy Contributor or Owner)."
  type        = bool
  default     = true
}

variable "allowed_locations" {
  description = "Regions permitted by the Allowed locations policy."
  type        = list(string)
  default     = ["westus3", "westus2", "global"]
}
