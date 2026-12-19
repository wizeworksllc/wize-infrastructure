# Product-owned state allows a release without applying unrelated shared changes.
terraform {
  required_version = ">= 1.9.0"
  backend "azurerm" {
    resource_group_name  = "rg-sparx-prod-cus-tfstate"
    storage_account_name = "stsparxprodcustfstate"
    container_name       = "tfstate"
    key                  = "envs/nouniq.tfstate"
    use_azuread_auth     = true
  }
  required_providers {
    azurerm = { source = "hashicorp/azurerm", version = "~> 4.14" }
    random  = { source = "hashicorp/random", version = "~> 3.6" }
  }
}
provider "azurerm" {
  features {}
  resource_provider_registrations = "none"
}
locals {
  rg       = "rg-sparx-prod-cus"
  location = "centralus"
  tags     = { product = "nouniq", environment = "prod", managed_by = "terraform" }
}
data "azurerm_client_config" "current" {}
data "azurerm_private_dns_zone" "postgres" {
  name                = "sparx-prod-cus.private.postgres.database.azure.com"
  resource_group_name = local.rg
}
variable "kubelet_object_id" { type = string }
variable "operator_object_id" { type = string }

resource "azurerm_subnet" "postgres" {
  name                 = "snet-psql-nouniq"
  resource_group_name  = local.rg
  virtual_network_name = "vnet-sparx-prod-cus"
  address_prefixes     = ["10.20.16.112/28"]
  service_endpoints    = ["Microsoft.Storage"]
  delegation {
    name = "fs"
    service_delegation {
      name    = "Microsoft.DBforPostgreSQL/flexibleServers"
      actions = ["Microsoft.Network/virtualNetworks/subnets/join/action"]
    }
  }
}

resource "random_password" "secret" {
  for_each    = toset(["owner", "app", "auth", "signing"])
  length      = 48
  special     = false
  min_upper   = 4
  min_lower   = 4
  min_numeric = 4
}
resource "azurerm_postgresql_flexible_server" "nouniq" {
  name                          = "psql-nouniq-prod-cus"
  location                      = local.location
  resource_group_name           = local.rg
  version                       = "18"
  sku_name                      = "B_Standard_B1ms"
  storage_mb                    = 32768
  administrator_login           = "nouniq_owner"
  administrator_password        = random_password.secret["owner"].result
  delegated_subnet_id           = azurerm_subnet.postgres.id
  private_dns_zone_id           = data.azurerm_private_dns_zone.postgres.id
  public_network_access_enabled = false
  backup_retention_days         = 7
  geo_redundant_backup_enabled  = false
  zone                          = "1"
  tags                          = local.tags
  lifecycle { prevent_destroy = true }
}
resource "azurerm_postgresql_flexible_server_database" "nouniq" {
  name      = "nouniq"
  server_id = azurerm_postgresql_flexible_server.nouniq.id
  collation = "en_US.utf8"
  charset   = "utf8"
  lifecycle { prevent_destroy = true }
}
resource "azurerm_key_vault" "nouniq" {
  name                       = "kv-nouniq-prod-cus"
  location                   = local.location
  resource_group_name        = local.rg
  tenant_id                  = data.azurerm_client_config.current.tenant_id
  sku_name                   = "standard"
  rbac_authorization_enabled = true
  soft_delete_retention_days = 30
  purge_protection_enabled   = true
  tags                       = local.tags
  lifecycle { prevent_destroy = true }
}
resource "azurerm_role_assignment" "operator" {
  scope                = azurerm_key_vault.nouniq.id
  role_definition_name = "Key Vault Secrets Officer"
  principal_id         = var.operator_object_id
}
resource "azurerm_key_vault_secret" "secret" {
  for_each     = random_password.secret
  name         = "nouniq-${each.key}"
  value        = each.value.result
  key_vault_id = azurerm_key_vault.nouniq.id
  depends_on   = [azurerm_role_assignment.operator]
}
resource "azurerm_container_registry" "nouniq" {
  name                = "crnouniqprodcus"
  location            = local.location
  resource_group_name = local.rg
  sku                 = "Basic"
  admin_enabled       = false
  tags                = local.tags
}
resource "azurerm_role_assignment" "pull" {
  scope                = azurerm_container_registry.nouniq.id
  role_definition_name = "AcrPull"
  principal_id         = var.kubelet_object_id
}
