# ---------------------------------------------------------------------------
# NounIQ's CI identity: the Azure principal wizeworksllc/nouniq's GitHub
# Actions assume to release. Shape copied from itsademo.tf.
#
# It can READ its own vault (never write), push images to its own registry, and
# get credentials for the cluster. It cannot touch another product's vault,
# registry or data.
#
# Two differences from the other products, both narrower:
#   - Only the `production` GitHub Environment is trusted, not every job on
#     main. The environment accepts main alone.
#   - The cluster role is scoped to the cluster, not to the subscription.
#
# No new role enters local.bootstrap_roles (ci.tf), so the normal release can
# apply this file.
#
# The vault, the registry and the database are in terraform/envs/nouniq, a
# separate state that a person applies. They exist already; this file only
# looks them up.
# ---------------------------------------------------------------------------

variable "nouniq_enabled" {
  description = "Master switch for NounIQ's release identity."
  type        = bool
  default     = true
}

variable "nouniq_github_repository" {
  description = "`owner/repo` whose Actions runs may assume NounIQ's Azure identity. Created 2026-12-19."
  type        = string
  default     = "wizeworksllc/nouniq"

  validation {
    condition     = can(regex("^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$", var.nouniq_github_repository))
    error_message = "nouniq_github_repository must be in `owner/repo` form."
  }
}

variable "nouniq_github_environment" {
  description = "GitHub Environment the release job binds to. Must match the workflow's `environment:`."
  type        = string
  default     = "production"
}

variable "nouniq_github_subject_prefix" {
  description = <<-EOT
    The literal prefix of the OIDC `sub` claim, READ BACK from GitHub on
    2026-12-19 rather than assembled:
        gh api repos/wizeworksllc/nouniq/actions/oidc/customization/sub
    Entra matches byte for byte; on a mismatch it reports only AADSTS700213.
    Re-read it first if that appears.
  EOT
  type        = string
  default     = "repo:wizeworksllc@350084568/nouniq@1504062068"

  validation {
    condition     = startswith(var.nouniq_github_subject_prefix, "repo:")
    error_message = "nouniq_github_subject_prefix must start with `repo:`."
  }
  validation {
    condition     = !endswith(var.nouniq_github_subject_prefix, ":")
    error_message = "nouniq_github_subject_prefix must NOT end with a colon."
  }
}

locals {
  nouniq_count = var.nouniq_enabled ? 1 : 0
  nouniq_rg    = "rg-${var.workload}-${var.environment}-${local.loc}"
}

# Created by terraform/envs/nouniq. Named, not referenced: different state.
data "azurerm_key_vault" "nouniq" {
  count               = local.nouniq_count
  name                = "kv-nouniq-prod-cus"
  resource_group_name = local.nouniq_rg
}

data "azurerm_container_registry" "nouniq" {
  count               = local.nouniq_count
  name                = "crnouniqprodcus"
  resource_group_name = local.nouniq_rg
}

resource "azuread_application" "nouniq_gha" {
  count        = local.nouniq_count
  display_name = "gha-nouniq-prod"
  owners       = local.app_owners
}

resource "azuread_service_principal" "nouniq_gha" {
  count     = local.nouniq_count
  client_id = azuread_application.nouniq_gha[0].client_id
  owners    = local.app_owners
}

resource "azuread_application_federated_identity_credential" "nouniq_environment" {
  count = local.nouniq_count

  application_id = azuread_application.nouniq_gha[0].id
  display_name   = "github-environment-${var.nouniq_github_environment}"
  description    = "Jobs bound to the `${var.nouniq_github_environment}` GitHub Environment in ${var.nouniq_github_repository}."
  audiences      = ["api://AzureADTokenExchange"]
  issuer         = "https://token.actions.githubusercontent.com"
  subject        = "${var.nouniq_github_subject_prefix}:environment:${var.nouniq_github_environment}"
}

resource "azurerm_role_assignment" "nouniq_gha_kv" {
  count                = local.nouniq_count
  scope                = data.azurerm_key_vault.nouniq[0].id
  role_definition_name = "Key Vault Secrets User"
  principal_id         = azuread_service_principal.nouniq_gha[0].object_id
}

resource "azurerm_role_assignment" "nouniq_gha_aks" {
  count                = local.nouniq_count
  scope                = "/subscriptions/${var.subscription_id}/resourceGroups/${local.nouniq_rg}/providers/Microsoft.ContainerService/managedClusters/aks-${local.suffix}"
  role_definition_name = "Azure Kubernetes Service Cluster User Role"
  principal_id         = azuread_service_principal.nouniq_gha[0].object_id
}

# Contributor on NounIQ's own registry, and nothing else, so the release can
# push its images. AcrPush is the narrower role, but it is not in
# local.bootstrap_roles, and adding it there needs a person to apply by hand
# (README.md, "When a person must apply"). The registry holds only NounIQ
# images, which the same identity can rebuild.
resource "azurerm_role_assignment" "nouniq_gha_registry" {
  count                = local.nouniq_count
  scope                = data.azurerm_container_registry.nouniq[0].id
  role_definition_name = "Contributor"
  principal_id         = azuread_service_principal.nouniq_gha[0].object_id
}

output "nouniq_github_setup" {
  description = "Repository VARIABLES (public identifiers, not secrets) to set on wizeworksllc/nouniq."
  value = var.nouniq_enabled ? [
    "gh variable set AZURE_CLIENT_ID       -R ${var.nouniq_github_repository} -b '${azuread_application.nouniq_gha[0].client_id}'",
    "gh variable set AZURE_TENANT_ID       -R ${var.nouniq_github_repository} -b '${data.azurerm_client_config.current.tenant_id}'",
    "gh variable set AZURE_SUBSCRIPTION_ID -R ${var.nouniq_github_repository} -b '${var.subscription_id}'",
  ] : []
}
