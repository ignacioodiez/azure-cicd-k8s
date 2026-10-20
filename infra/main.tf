terraform {
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
  }
}

provider "azurerm" {
  features {}
resource_provider_registrations = "none"

}

variable "location" {
  type    = string
  default = "polandcentral"
}

resource "azurerm_resource_group" "main" {
  name     = "rg-cicd-demo"
  location = var.location
}