# ---------------------------------------------------------------------------
# ItsaDemo! (itsademo.app): scripted browser demos recorded as MP4s.
#
# Deploys from wizeworksllc/itsademo into its own `itsademo` namespace. Shared
# with everything else: the resource group, the VNet, the private DNS zone, the
# AKS cluster, Caddy and its reserved IP. Owned outright by ItsaDemo: this
# Postgres server, this Key Vault, this storage account, and (when
# itsademo_recorder_enabled) a Container Apps environment and job for the
# managed recorder. The CI identity is in terraform/bootstrap-azure/itsademo.tf.
#
# Shape copied from kanninja.tf: its own server, so ItsaDemo's own release
# creates its application role from DATABASE-ADMIN-URL and nothing here has to
# know its schema.
#
#   itsademo.app       marketing site        -> site (itsademo namespace)
#   studio.itsademo.app API and hosted Studio -> app (app.itsademo.app 301s to it)
#   mcp.itsademo.app   MCP server            -> mcp
#
# WHAT THE APP EXPECTS, so a "tidy-up" here does not break it:
#   - Database URLs carry NO query string. platform/database.mjs rejects one and
#     turns on certificate-verified TLS itself.
#   - ITSADEMO-RENDER-TOKEN and ITSADEMO-RUNNER-TOKEN are exactly 64 lowercase
#     hex characters. dev.mjs and render-worker.mjs check that shape.
#   - The media container is `itsademo-private` (ITSADEMO_MEDIA_CONTAINER's
#     default in platform/media.mjs).
# ---------------------------------------------------------------------------

variable "itsademo_enabled" {
  description = <<-EOT
    Master switch for this file. Off leaves ItsaDemo with no database, vault or
    storage. Independent of the switch of the same name in
    terraform/bootstrap-azure, which governs the CI identity.
  EOT
  type        = bool
  default     = true
}

variable "itsademo_key_vault_name" {
  description = <<-EOT
    GLOBALLY unique (a DNS label), 3-24 characters. Its own vault, because a
    vault is the smallest scope Key Vault RBAC can grant: ItsaDemo's pipeline
    must not read another product's credentials.
    Keep in step with the variable of the same name in bootstrap-azure.
  EOT
  type        = string
  default     = "kv-itsademo-prod-cus"

  validation {
    condition     = can(regex("^[a-zA-Z][a-zA-Z0-9-]{1,22}[a-zA-Z0-9]$", var.itsademo_key_vault_name))
    error_message = "Key Vault names are 3-24 chars, start with a letter, end alphanumeric, and allow only letters, digits and hyphens."
  }
}

variable "itsademo_recorder_enabled" {
  description = <<-EOT
    Creates the managed recorder: a consumption-only Container Apps environment
    OUTSIDE our VNet and one event-driven job. OFF until the recorder image and
    the API's /v1/runner/backlog endpoint exist.

    Before turning it on:
      1. Register the resource provider once (a person runs this; this release
         has no right to):  az provider register -n Microsoft.App --wait
      2. Load GHCR-PULL-USER and GHCR-PULL-TOKEN into the ItsaDemo vault. The
         job reads them at plan time; a missing one fails the plan, not the run.
      3. Turn on itsademo_recorder_enabled in bootstrap-azure too, so the
         product's identity may update the job's image.

    Why outside the cluster: the recorder opens websites we do not control. In
    its own environment with no VNet and no managed identity it cannot reach any
    product's database, the cluster or an Azure credential.
  EOT
  type        = bool
  default     = false
}

variable "itsademo_recorder_max_executions" {
  description = <<-EOT
    The HARD CAP on concurrent recordings. KEDA never starts more executions
    than this, however many jobs are queued; the rest wait in Postgres. Each
    execution is 2 vCPU / 4 GiB for up to 15 minutes. Raise it deliberately.
  EOT
  type        = number
  default     = 2

  validation {
    condition     = var.itsademo_recorder_max_executions >= 1 && var.itsademo_recorder_max_executions <= 10
    error_message = "Keep itsademo_recorder_max_executions between 1 and 10."
  }
}

variable "itsademo_recorder_image" {
  description = <<-EOT
    The image the job is CREATED with. After that the product pipeline owns the
    image (az containerapp job update --image) and Terraform ignores it, so a
    release here never rolls the recorder back.
  EOT
  type        = string
  default     = "mcr.microsoft.com/k8se/quickstart-jobs:latest"
}

variable "itsademo_vault_secrets_enabled" {
  description = <<-EOT
    Writes the generated secrets into the ItsaDemo vault. OFF for the FIRST
    release, ON from the second, and the order is not optional:

      This release's identity may write a vault's secrets only after
      bootstrap-azure grants it Key Vault Secrets Officer on THAT vault
      (itsademo_infra_kv). The `bootstrap` job runs after `infrastructure` and
      looks the vault up, so the vault must exist first. With this ON in the
      same release that creates the vault, every secret write is a 403, the
      infrastructure job fails, and `bootstrap` (which needs it) never runs to
      grant the role. A deadlock.

    So: release 1 creates the vault and bootstrap grants the role. Release 2
    flips this to true and writes the secrets. Release 1 shipped 2026-12-16;
    this is now true.
  EOT
  type        = bool
  default     = true
}

locals {
  itsademo_count     = var.itsademo_enabled ? 1 : 0
  itsademo_recorder  = var.itsademo_enabled && var.itsademo_vault_secrets_enabled && var.itsademo_recorder_enabled
  itsademo_rec_count = local.itsademo_recorder ? 1 : 0
}

# ---------------------------------------------------------------------------
# Network: the next free /28 after WizeLens (10.20.16.80/28). See the
# addressing table in kanninja.tf.
# ---------------------------------------------------------------------------
resource "azurerm_subnet" "itsademo_postgres" {
  count                = local.itsademo_count
  name                 = "snet-psql-itsademo"
  resource_group_name  = azurerm_resource_group.main.name
  virtual_network_name = azurerm_virtual_network.main.name
  address_prefixes     = ["10.20.16.96/28"]

  # Azure adds this itself for backups; declaring it stops Terraform removing it.
  service_endpoints = ["Microsoft.Storage"]

  delegation {
    name = "fs"
    service_delegation {
      name = "Microsoft.DBforPostgreSQL/flexibleServers"
      actions = [
        "Microsoft.Network/virtualNetworks/subnets/join/action",
      ]
    }
  }
}

# ---------------------------------------------------------------------------
# Postgres 18, private only. Migrations run in-cluster; there is no firewall
# rule to get wrong.
# ---------------------------------------------------------------------------
resource "azurerm_postgresql_flexible_server" "itsademo" {
  count               = local.itsademo_count
  name                = "psql-itsademo-${var.environment}-${local.loc}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name

  version    = var.postgres_version
  sku_name   = var.postgres_sku
  storage_mb = var.postgres_storage_mb

  administrator_login    = "itsademo_owner"
  administrator_password = random_password.itsademo_owner[0].result

  delegated_subnet_id           = azurerm_subnet.itsademo_postgres[0].id
  private_dns_zone_id           = azurerm_private_dns_zone.postgres.id
  public_network_access_enabled = false

  backup_retention_days        = 7
  geo_redundant_backup_enabled = false
  zone                         = "1"

  tags = local.tags

  depends_on = [azurerm_private_dns_zone_virtual_network_link.postgres]

  lifecycle {
    prevent_destroy = true
  }
}

resource "azurerm_postgresql_flexible_server_database" "itsademo" {
  count     = local.itsademo_count
  name      = "itsademo"
  server_id = azurerm_postgresql_flexible_server.itsademo[0].id
  collation = "en_US.utf8"
  charset   = "utf8"

  lifecycle {
    prevent_destroy = true
  }
}

# ---------------------------------------------------------------------------
# Key Vault. Terraform owns only what it generates. A person loads, once:
# RESEND-API-KEY, ITSADEMO-MAIL-FROM, GOOGLE-CLIENT-ID, GOOGLE-CLIENT-SECRET,
# GHCR-PULL-USER and GHCR-PULL-TOKEN.
# ---------------------------------------------------------------------------
resource "azurerm_key_vault" "itsademo" {
  count               = local.itsademo_count
  name                = var.itsademo_key_vault_name
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  tenant_id           = data.azurerm_client_config.current.tenant_id
  sku_name            = "standard"
  tags                = local.tags

  rbac_authorization_enabled = true
  soft_delete_retention_days = 7

  # Off before launch, like kanNINJA's: a one-way switch. Turn it on once the
  # vault carries real customer data.
  purge_protection_enabled = false

  lifecycle {
    prevent_destroy = true
  }
}

# ---------------------------------------------------------------------------
# Private recordings. Every byte goes through the API (platform/media.mjs), so
# there is NO CORS block: the browser never talks to this account.
# Shared key stays on because the API authenticates with the account key from
# the vault, like the other products.
# ---------------------------------------------------------------------------
resource "azurerm_storage_account" "itsademo" {
  count                    = local.itsademo_count
  name                     = "stitsademo${var.environment}${local.loc}"
  resource_group_name      = azurerm_resource_group.main.name
  location                 = azurerm_resource_group.main.location
  account_tier             = "Standard"
  account_replication_type = "LRS"
  account_kind             = "StorageV2"
  access_tier              = "Hot"
  tags                     = local.tags

  shared_access_key_enabled       = true
  allow_nested_items_to_be_public = false
  https_traffic_only_enabled      = true
  min_tls_version                 = "TLS1_2"

  blob_properties {
    delete_retention_policy {
      days = 7
    }
  }
}

resource "azurerm_storage_container" "itsademo_private" {
  count                 = local.itsademo_count
  name                  = "itsademo-private"
  storage_account_id    = azurerm_storage_account.itsademo[0].id
  container_access_type = "private"
}

# ---------------------------------------------------------------------------
# Generated credentials
# ---------------------------------------------------------------------------

# Server admin. Migrations and role creation only, never the running app.
resource "random_password" "itsademo_owner" {
  count            = local.itsademo_count
  length           = 32
  special          = true
  override_special = "!#$%&*()-_=+[]{}<>:?"
}

# The application role. ALPHANUMERIC so it sits in a URL without encoding and
# survives a psql `-v` substitution unchanged.
resource "random_password" "itsademo_app" {
  count   = local.itsademo_count
  length  = 40
  special = false
}

# Better Auth signing key: 96 lowercase hex characters. ROTATING IT SIGNS
# EVERY USER OUT.
resource "random_id" "itsademo_auth_secret" {
  count       = local.itsademo_count
  byte_length = 48
}

# Worker credentials: 32 bytes, 64 lowercase hex characters each. The render
# token lets the in-cluster render worker claim exports; the runner token lets
# the managed recorder claim recordings. Either can claim across workspaces, so
# rotate by replacing the resource and redeploying both ends.
resource "random_id" "itsademo_render_token" {
  count       = local.itsademo_count
  byte_length = 32
}

resource "random_id" "itsademo_runner_token" {
  count       = local.itsademo_count
  byte_length = 32
}

locals {
  itsademo_server = var.itsademo_enabled ? azurerm_postgresql_flexible_server.itsademo[0].fqdn : ""

  itsademo_secrets = var.itsademo_enabled && var.itsademo_vault_secrets_enabled ? {
    "ITSADEMO-DATABASE-URL" = {
      value = "postgresql://itsademo_app:${random_password.itsademo_app[0].result}@${local.itsademo_server}:5432/itsademo"
      type  = "connection-string; the APPLICATION role, no query string (the app turns on verified TLS)"
    }
    "DATABASE-ADMIN-URL" = {
      value = "postgresql://itsademo_owner:${urlencode(random_password.itsademo_owner[0].result)}@${local.itsademo_server}:5432/itsademo"
      type  = "connection-string; role creation ONLY, never the running app"
    }
    "ITSADEMO-APP-PASSWORD" = {
      value = random_password.itsademo_app[0].result
      type  = "password; the db-role Job sets this on itsademo_app. Must match ITSADEMO-DATABASE-URL"
    }
    "BETTER-AUTH-SECRET" = {
      value = random_id.itsademo_auth_secret[0].hex
      type  = "key material; ROTATING THIS SIGNS EVERY USER OUT"
    }
    "ITSADEMO-RENDER-TOKEN" = {
      value = random_id.itsademo_render_token[0].hex
      type  = "bearer; API <-> render worker. 64 lowercase hex"
    }
    "ITSADEMO-RUNNER-TOKEN" = {
      value = random_id.itsademo_runner_token[0].hex
      type  = "bearer; API <-> managed recorder and its KEDA scaler. 64 lowercase hex"
    }
    "AZURE-STORAGE-ACCOUNT" = {
      value = azurerm_storage_account.itsademo[0].name
      type  = "account name; not secret, carried here so one lookup finds everything"
    }
    "AZURE-STORAGE-KEY" = {
      value = azurerm_storage_account.itsademo[0].primary_access_key
      type  = "storage key; regenerating it in the portal makes this value stale"
    }
  } : {}
}

resource "azurerm_key_vault_secret" "itsademo" {
  for_each = local.itsademo_secrets

  name         = each.key
  value        = each.value.value
  key_vault_id = azurerm_key_vault.itsademo[0].id
  content_type = each.value.type
  tags         = local.tags

  lifecycle {
    prevent_destroy = true
  }
}

# ---------------------------------------------------------------------------
# Managed recorder (OFF by default; see itsademo_recorder_enabled)
#
# THE QUEUE IS POSTGRES. The API's jobs table already has claims and leases.
# This adds only a wake-up and a cap: KEDA's metrics-api scaler polls
# /v1/runner/backlog (queued, unclaimed managed jobs) with the runner token and
# starts up to max_executions executions. Each execution claims one job over
# HTTPS with the same token, records, uploads and exits. A spare execution that
# finds nothing to claim exits at once.
#
# Container Apps jobs accept any ScaledJob-compatible KEDA scaler as a custom
# rule (learn.microsoft.com/azure/container-apps/scale-app). metrics-api is one,
# but no Microsoft page names it explicitly: confirm the first execution starts
# before relying on it. The fallback is an Azure Storage queue rule.
#
# replica_retry_limit = 0: a failed recording is NEVER retried automatically.
# A recording can have side effects on the site it visits.
# ---------------------------------------------------------------------------
data "azurerm_key_vault_secret" "itsademo_ghcr_user" {
  count        = local.itsademo_rec_count
  name         = "GHCR-PULL-USER"
  key_vault_id = azurerm_key_vault.itsademo[0].id
}

data "azurerm_key_vault_secret" "itsademo_ghcr_token" {
  count        = local.itsademo_rec_count
  name         = "GHCR-PULL-TOKEN"
  key_vault_id = azurerm_key_vault.itsademo[0].id
}

# Consumption only (no workload profile): it costs nothing while no execution
# runs. Not VNet-integrated, on purpose. No Log Analytics workspace: the
# recorder reports to the API, and container logs could hold page content.
resource "azurerm_container_app_environment" "itsademo" {
  count               = local.itsademo_rec_count
  name                = "cae-itsademo-${var.environment}-${local.loc}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  tags                = local.tags
}

resource "azurerm_container_app_job" "itsademo_record" {
  count                        = local.itsademo_rec_count
  name                         = "caj-itsademo-record"
  location                     = azurerm_resource_group.main.location
  resource_group_name          = azurerm_resource_group.main.name
  container_app_environment_id = azurerm_container_app_environment.itsademo[0].id
  tags                         = local.tags

  replica_timeout_in_seconds = 900
  replica_retry_limit        = 0

  # No `identity` block: the recorder holds no Azure credential at all.

  secret {
    name  = "runner-token"
    value = random_id.itsademo_runner_token[0].hex
  }

  secret {
    name  = "ghcr-token"
    value = data.azurerm_key_vault_secret.itsademo_ghcr_token[0].value
  }

  registry {
    server               = "ghcr.io"
    username             = data.azurerm_key_vault_secret.itsademo_ghcr_user[0].value
    password_secret_name = "ghcr-token"
  }

  event_trigger_config {
    parallelism              = 1
    replica_completion_count = 1

    scale {
      min_executions              = 0
      max_executions              = var.itsademo_recorder_max_executions
      polling_interval_in_seconds = 15

      rules {
        name             = "backlog"
        custom_rule_type = "metrics-api"
        metadata = {
          url           = "https://studio.itsademo.app/v1/runner/backlog"
          valueLocation = "backlog"
          targetValue   = "1"
          authMode      = "bearer"
        }
        authentication {
          secret_name       = "runner-token"
          trigger_parameter = "token"
        }
      }
    }
  }

  template {
    container {
      name   = "record"
      image  = var.itsademo_recorder_image
      cpu    = 2
      memory = "4Gi"

      env {
        name  = "ITSADEMO_API_ORIGIN"
        value = "https://studio.itsademo.app"
      }
      env {
        name        = "ITSADEMO_RUNNER_TOKEN"
        secret_name = "runner-token"
      }
    }
  }

  lifecycle {
    # The product pipeline sets the image after each build.
    ignore_changes = [template[0].container[0].image]
  }
}

# ---------------------------------------------------------------------------
# Outputs
# ---------------------------------------------------------------------------

output "itsademo_key_vault_name" {
  description = "Vault holding ItsaDemo's secrets. Set as AZURE_KEY_VAULT_NAME on the itsademo repo."
  value       = var.itsademo_enabled ? azurerm_key_vault.itsademo[0].name : null
}

output "itsademo_postgres_fqdn" {
  description = "Private FQDN of ItsaDemo's Postgres server. Resolvable only from inside the VNet."
  value       = var.itsademo_enabled ? azurerm_postgresql_flexible_server.itsademo[0].fqdn : null
}

output "itsademo_storage_account" {
  description = "Blob account holding private recordings."
  value       = var.itsademo_enabled ? azurerm_storage_account.itsademo[0].name : null
}

output "itsademo_recorder_job" {
  description = "Container Apps job for the managed recorder. Null until itsademo_recorder_enabled."
  value       = local.itsademo_recorder ? azurerm_container_app_job.itsademo_record[0].name : null
}

output "itsademo_owner_password" {
  description = "Server admin password, for incident use only. The release reads DATABASE-ADMIN-URL instead."
  value       = var.itsademo_enabled ? random_password.itsademo_owner[0].result : null
  sensitive   = true
}
