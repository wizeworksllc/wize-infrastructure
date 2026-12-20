# ---------------------------------------------------------------------------
# NounIQ: its own Postgres server, Key Vault and image registry.
#
# The first release (2026-12-18) made these from a separate root,
# terraform/envs/nouniq, which a person applied by hand. That root is gone. The
# import blocks at the end ADOPT the live resources, so this release manages
# NounIQ like every other product. Nothing is created again.
#
# The release identity and the role grants are in
# terraform/bootstrap-azure/nouniq.tf.
#
# THE FOUR SECRETS ARE NOT HERE: nouniq-owner, nouniq-app, nouniq-auth and
# nouniq-signing live only in the vault, as TOKEN-MASTER-KEY does for
# RocketEase. Terraform can adopt a generated password only by making a new
# one, and a new nouniq-signing signs every user out. So the server ignores
# changes to its admin password. To rotate nouniq-owner, set the new value on
# the server AND in the vault, then release NounIQ. For nouniq-app and
# nouniq-auth the vault is enough: the migration Job sets them.
#
# DEPENDS ON jotacular.tf for `data.azurerm_client_config.current`.
# ---------------------------------------------------------------------------

variable "nouniq_enabled" {
  description = <<-EOT
    Master switch. Independent of the switch of the same name in
    terraform/bootstrap-azure: separate states, applied by different principals.
  EOT
  type        = bool
  default     = true
}

locals {
  nouniq_count = var.nouniq_enabled ? 1 : 0
  nouniq_tags  = { product = "nouniq", environment = "prod", managed_by = "terraform" }
}

# 10.20.16.112/28. The next product takes 10.20.16.128/28. NounIQ's own
# NetworkPolicy (deploy/base.yaml in its repository) names this range.
resource "azurerm_subnet" "nouniq_postgres" {
  count                = local.nouniq_count
  name                 = "snet-psql-nouniq"
  resource_group_name  = azurerm_resource_group.main.name
  virtual_network_name = azurerm_virtual_network.main.name
  address_prefixes     = ["10.20.16.112/28"]

  # Azure adds this for backups. Undeclared, the next apply would remove it.
  service_endpoints = ["Microsoft.Storage"]

  delegation {
    name = "fs"
    service_delegation {
      name    = "Microsoft.DBforPostgreSQL/flexibleServers"
      actions = ["Microsoft.Network/virtualNetworks/subnets/join/action"]
    }
  }
}

resource "azurerm_postgresql_flexible_server" "nouniq" {
  count               = local.nouniq_count
  name                = "psql-nouniq-${var.environment}-${local.loc}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name

  version    = var.postgres_version
  sku_name   = var.postgres_sku
  storage_mb = var.postgres_storage_mb

  administrator_login = "nouniq_owner"

  delegated_subnet_id           = azurerm_subnet.nouniq_postgres[0].id
  private_dns_zone_id           = azurerm_private_dns_zone.postgres.id
  public_network_access_enabled = false

  backup_retention_days        = 7
  geo_redundant_backup_enabled = false
  zone                         = "1"

  tags = local.nouniq_tags

  depends_on = [azurerm_private_dns_zone_virtual_network_link.postgres]

  lifecycle {
    # Losing this is losing NounIQ's data.
    prevent_destroy = true
    ignore_changes  = [administrator_password]
  }
}

resource "azurerm_postgresql_flexible_server_database" "nouniq" {
  count     = local.nouniq_count
  name      = "nouniq"
  server_id = azurerm_postgresql_flexible_server.nouniq[0].id
  collation = "en_US.utf8"
  charset   = "utf8"

  lifecycle {
    prevent_destroy = true
  }
}

resource "azurerm_key_vault" "nouniq" {
  count                      = local.nouniq_count
  name                       = "kv-nouniq-${var.environment}-${local.loc}"
  location                   = azurerm_resource_group.main.location
  resource_group_name        = azurerm_resource_group.main.name
  tenant_id                  = data.azurerm_client_config.current.tenant_id
  sku_name                   = "standard"
  rbac_authorization_enabled = true
  soft_delete_retention_days = 30
  purge_protection_enabled   = true
  tags                       = local.nouniq_tags

  lifecycle {
    prevent_destroy = true
  }
}

resource "azurerm_container_registry" "nouniq" {
  count               = local.nouniq_count
  name                = "crnouniq${var.environment}${local.loc}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  sku                 = "Basic"
  admin_enabled       = false
  tags                = local.nouniq_tags
}

# ---------------------------------------------------------------------------
# Adoption. Each id is the live resource. Safe to delete once applied.
# ---------------------------------------------------------------------------
locals {
  nouniq_group_id = "/subscriptions/${var.subscription_id}/resourceGroups/rg-sparx-prod-cus/providers"
}

import {
  to = azurerm_subnet.nouniq_postgres[0]
  id = "${local.nouniq_group_id}/Microsoft.Network/virtualNetworks/vnet-sparx-prod-cus/subnets/snet-psql-nouniq"
}

import {
  to = azurerm_postgresql_flexible_server.nouniq[0]
  id = "${local.nouniq_group_id}/Microsoft.DBforPostgreSQL/flexibleServers/psql-nouniq-prod-cus"
}

import {
  to = azurerm_postgresql_flexible_server_database.nouniq[0]
  id = "${local.nouniq_group_id}/Microsoft.DBforPostgreSQL/flexibleServers/psql-nouniq-prod-cus/databases/nouniq"
}

import {
  to = azurerm_key_vault.nouniq[0]
  id = "${local.nouniq_group_id}/Microsoft.KeyVault/vaults/kv-nouniq-prod-cus"
}

import {
  to = azurerm_container_registry.nouniq[0]
  id = "${local.nouniq_group_id}/Microsoft.ContainerRegistry/registries/crnouniqprodcus"
}
