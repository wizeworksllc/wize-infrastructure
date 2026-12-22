# ---------------------------------------------------------------------------
# AgenticPane cloud (app.agenticpane.com): accounts and the relay that lets a
# browser control the desktop app. Its own Postgres server and Key Vault.
#
# Deploys from wizeworksllc/agenticpane-app (PRIVATE) into the `agenticpane`
# namespace, next to the website. The website (wizeworksllc/agenticpane, public)
# has no database and no vault, and its identity cannot read this vault: the
# two repositories have two identities (terraform/bootstrap-azure/agenticpane.tf).
#
#   agenticpane.com       website, plain files -> site  (agenticpane namespace)
#   app.agenticpane.com   accounts, relay, web -> cloud (agenticpane namespace)
#
# Shape copied from itsademo.tf: its own server, so the product's own release
# creates its application role from DATABASE-ADMIN-URL.
#
# WHAT THE APP EXPECTS, so a "tidy-up" here does not break it:
#   - DATABASE_URL has NO query string. apps/cloud turns on certificate-verified
#     TLS itself for any host that is not on the computer.
#   - The app migrates at boot (Better Auth tables and its own `computer`
#     table), so its role needs CREATE on `public` of its own database. The
#     db-role Job in the product repository grants exactly that.
#   - BETTER-AUTH-SECRET is at least 32 characters. Rotating it signs every
#     person out and every computer off the relay.
#
# WHAT IS DELIBERATELY ABSENT:
#   azure.extensions   No CREATE EXTENSION anywhere (Better Auth's tables and
#                      apps/cloud/src/db.ts, checked 2026-12-21).
#   storage account    Nothing to store: the relay passes encrypted bytes and
#                      keeps none.
#   registry           Images come from GHCR (private), pulled with a token
#                      that a person loads into this vault.
#
# A person loads, once: RESEND-API-KEY, GHCR-PULL-USER, GHCR-PULL-TOKEN.
# ---------------------------------------------------------------------------

variable "agenticpane_cloud_enabled" {
  description = <<-EOT
    Master switch for this file. Off leaves the AgenticPane cloud with no
    database or vault. Independent of the switch of the same name in
    terraform/bootstrap-azure, which governs the CI identity and its grants.
  EOT
  type        = bool
  default     = true
}

variable "agenticpane_key_vault_name" {
  description = <<-EOT
    GLOBALLY unique (a DNS label), 3-24 characters. Keep in step with the
    variable of the same name in terraform/bootstrap-azure/agenticpane.tf.
  EOT
  type        = string
  default     = "kv-agenticpane-prod-cus"

  validation {
    condition     = can(regex("^[a-zA-Z][a-zA-Z0-9-]{1,22}[a-zA-Z0-9]$", var.agenticpane_key_vault_name))
    error_message = "Key Vault names are 3-24 chars, start with a letter, end alphanumeric, and allow only letters, digits and hyphens."
  }
}

variable "agenticpane_vault_secrets_enabled" {
  description = <<-EOT
    Writes the generated secrets into the AgenticPane vault. OFF for the FIRST
    release, ON from the second, for the reason written on
    itsademo_vault_secrets_enabled: this release may write a vault only after
    bootstrap-azure grants it Key Vault Secrets Officer on THAT vault, and the
    `bootstrap` job runs after `infrastructure`. On in the release that creates
    the vault, every write is a 403 and `bootstrap` never runs. A deadlock.

    Release 1 (PR #38) shipped 2026-12-21: the vault exists and bootstrap
    granted the role. So this is now true.
  EOT
  type        = bool
  default     = true
}

locals {
  agenticpane_count = var.agenticpane_cloud_enabled ? 1 : 0
  agenticpane_tags  = merge(local.tags, { product = "agenticpane" })
}

# ---------------------------------------------------------------------------
# Network: 10.20.16.128/28, the next free block after NounIQ (10.20.16.112/28).
# The next product takes 10.20.16.144/28.
# ---------------------------------------------------------------------------
resource "azurerm_subnet" "agenticpane_postgres" {
  count                = local.agenticpane_count
  name                 = "snet-psql-agenticpane"
  resource_group_name  = azurerm_resource_group.main.name
  virtual_network_name = azurerm_virtual_network.main.name
  address_prefixes     = ["10.20.16.128/28"]

  # Azure adds this itself for backups; declaring it stops Terraform removing it.
  service_endpoints = ["Microsoft.Storage"]

  delegation {
    name = "fs"
    service_delegation {
      name    = "Microsoft.DBforPostgreSQL/flexibleServers"
      actions = ["Microsoft.Network/virtualNetworks/subnets/join/action"]
    }
  }
}

# Private only. The role Job and the app both run in the cluster.
resource "azurerm_postgresql_flexible_server" "agenticpane" {
  count               = local.agenticpane_count
  name                = "psql-agenticpane-${var.environment}-${local.loc}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name

  version    = var.postgres_version
  sku_name   = var.postgres_sku
  storage_mb = var.postgres_storage_mb

  administrator_login    = "agenticpane_owner"
  administrator_password = random_password.agenticpane_owner[0].result

  delegated_subnet_id           = azurerm_subnet.agenticpane_postgres[0].id
  private_dns_zone_id           = azurerm_private_dns_zone.postgres.id
  public_network_access_enabled = false

  backup_retention_days        = 7
  geo_redundant_backup_enabled = false
  zone                         = "1"

  tags = local.agenticpane_tags

  depends_on = [azurerm_private_dns_zone_virtual_network_link.postgres]

  lifecycle {
    # Losing this is losing every AgenticPane account.
    prevent_destroy = true
  }
}

resource "azurerm_postgresql_flexible_server_database" "agenticpane" {
  count     = local.agenticpane_count
  name      = "agenticpane"
  server_id = azurerm_postgresql_flexible_server.agenticpane[0].id
  collation = "en_US.utf8"
  charset   = "utf8"

  lifecycle {
    prevent_destroy = true
  }
}

# ---------------------------------------------------------------------------
# Key Vault. Terraform owns only what it generates.
# ---------------------------------------------------------------------------
resource "azurerm_key_vault" "agenticpane" {
  count               = local.agenticpane_count
  name                = var.agenticpane_key_vault_name
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  tenant_id           = data.azurerm_client_config.current.tenant_id
  sku_name            = "standard"
  tags                = local.agenticpane_tags

  rbac_authorization_enabled = true
  soft_delete_retention_days = 7

  # Off before launch, like ItsaDemo's: a one-way switch. Turn it on once the
  # vault carries real accounts.
  purge_protection_enabled = false

  lifecycle {
    prevent_destroy = true
  }
}

# ---------------------------------------------------------------------------
# Generated credentials
# ---------------------------------------------------------------------------

# Server admin. Role creation only, never the running app.
resource "random_password" "agenticpane_owner" {
  count            = local.agenticpane_count
  length           = 32
  special          = true
  override_special = "!#$%&*()-_=+[]{}<>:?"
}

# The application role. ALPHANUMERIC so it sits in a URL without encoding and
# survives a psql `-v` substitution unchanged.
resource "random_password" "agenticpane_app" {
  count   = local.agenticpane_count
  length  = 40
  special = false
}

# Better Auth signing key: 96 lowercase hex characters. ROTATING IT SIGNS
# EVERY PERSON OUT AND EVERY COMPUTER OFF THE RELAY.
resource "random_id" "agenticpane_auth_secret" {
  count       = local.agenticpane_count
  byte_length = 48
}

locals {
  agenticpane_server = var.agenticpane_cloud_enabled ? azurerm_postgresql_flexible_server.agenticpane[0].fqdn : ""

  agenticpane_secrets = var.agenticpane_cloud_enabled && var.agenticpane_vault_secrets_enabled ? {
    "AGENTICPANE-DATABASE-URL" = {
      value = "postgresql://agenticpane_app:${random_password.agenticpane_app[0].result}@${local.agenticpane_server}:5432/agenticpane"
      type  = "connection-string; the APPLICATION role, no query string (the app turns on verified TLS)"
    }
    "DATABASE-ADMIN-URL" = {
      value = "postgresql://agenticpane_owner:${urlencode(random_password.agenticpane_owner[0].result)}@${local.agenticpane_server}:5432/agenticpane"
      type  = "connection-string; role creation ONLY, never the running app"
    }
    "AGENTICPANE-APP-PASSWORD" = {
      value = random_password.agenticpane_app[0].result
      type  = "password; the db-role Job sets this on agenticpane_app. Must match AGENTICPANE-DATABASE-URL"
    }
    "BETTER-AUTH-SECRET" = {
      value = random_id.agenticpane_auth_secret[0].hex
      type  = "key material; ROTATING THIS SIGNS EVERY PERSON OUT"
    }
  } : {}
}

resource "azurerm_key_vault_secret" "agenticpane" {
  for_each = local.agenticpane_secrets

  name         = each.key
  value        = each.value.value
  key_vault_id = azurerm_key_vault.agenticpane[0].id
  content_type = each.value.type
  tags         = local.agenticpane_tags

  lifecycle {
    prevent_destroy = true
  }
}
