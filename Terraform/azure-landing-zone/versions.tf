terraform {
  required_version = ">= 1.5"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }

  # Partial configuration - supply the rest at init time so no environment
  # details live in the repo:
  #   terraform init -backend-config=backend.hcl
  # See backend.hcl.example.
  backend "azurerm" {}
}

provider "azurerm" {
  # azurerm 4.x requires an explicit subscription (or ARM_SUBSCRIPTION_ID)
  subscription_id = var.subscription_id

  features {
    key_vault {
      purge_soft_delete_on_destroy = false
    }
    resource_group {
      prevent_deletion_if_contains_resources = true
    }
  }
}
