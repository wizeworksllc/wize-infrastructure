# ---------------------------------------------------------------------------
# ItsaDemo!'s CI identity: the Azure principal wizeworksllc/itsademo's GitHub
# Actions assume to deploy. Shape copied from kanninja.tf.
#
# It can READ its own vault (Secrets User, never write), get AKS user
# credentials, and, once the managed recorder exists, update that one
# Container Apps job. It cannot touch any other product's vault or data.
#
# No new role enters local.bootstrap_roles (ci.tf): every role granted here is
# already in that list, so this file applies from the normal release.
# ---------------------------------------------------------------------------

variable "itsademo_enabled" {
  description = <<-EOT
    Master switch. Independent of the switch of the same name in
    terraform/envs/azure: separate states, applied by different principals.
  EOT
  type        = bool
  default     = true
}

variable "itsademo_github_repository" {
  description = "`owner/repo` whose Actions runs may assume ItsaDemo's Azure identity. Created 2026-12-16."
  type        = string
  default     = "wizeworksllc/itsademo"

  validation {
    condition     = can(regex("^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$", var.itsademo_github_repository))
    error_message = "itsademo_github_repository must be in `owner/repo` form."
  }
}

variable "itsademo_github_branches" {
  description = "Branches whose pushes may assume the identity. One federated credential each."
  type        = set(string)
  default     = ["main"]
}

variable "itsademo_github_environment" {
  description = "GitHub Environment the deploy job binds to. Must match the workflow's `environment:`."
  type        = string
  default     = "production"
}

variable "itsademo_github_subject_prefix" {
  description = <<-EOT
    The literal prefix of the OIDC `sub` claim, READ BACK from GitHub on
    2026-12-16 rather than assembled:
        gh api repos/wizeworksllc/itsademo/actions/oidc/customization/sub
    It uses the newer id-qualified form. Entra matches byte for byte; on a
    mismatch it reports only AADSTS700213. Re-read it first if that appears.
  EOT
  type        = string
  default     = "repo:wizeworksllc@350084568/itsademo@1499843857"

  validation {
    condition     = startswith(var.itsademo_github_subject_prefix, "repo:")
    error_message = "itsademo_github_subject_prefix must start with `repo:`."
  }
  validation {
    condition     = !endswith(var.itsademo_github_subject_prefix, ":")
    error_message = "itsademo_github_subject_prefix must NOT end with a colon."
  }
}

variable "itsademo_key_vault_name" {
  description = "The vault terraform/envs/azure/itsademo.tf creates. Named, not referenced: different state. Keep in step."
  type        = string
  default     = "kv-itsademo-prod-cus"
}

variable "itsademo_recorder_enabled" {
  description = <<-EOT
    Grants the deploy identity Contributor on the recorder's Container Apps job
    ONLY (not its environment or resource group), so the pipeline can set the
    job's image. Turn on together with, or after, the variable of the same name
    in envs/azure: the job must exist before a role can be scoped to it. The
    release applies envs/azure first, so flipping both in one change works.
  EOT
  type        = bool
  default     = false
}

locals {
  itsademo_count = var.itsademo_enabled ? 1 : 0
  itsademo_repo  = var.itsademo_github_repository
  itsademo_rg    = "rg-${var.workload}-${var.environment}-${local.loc}"
}

data "azurerm_key_vault" "itsademo" {
  count               = local.itsademo_count
  name                = var.itsademo_key_vault_name
  resource_group_name = local.itsademo_rg
}

resource "azuread_application" "itsademo_gha" {
  count        = local.itsademo_count
  display_name = "gha-itsademo-prod"
  owners       = local.app_owners
}

resource "azuread_service_principal" "itsademo_gha" {
  count     = local.itsademo_count
  client_id = azuread_application.itsademo_gha[0].client_id
  owners    = local.app_owners
}

resource "azuread_application_federated_identity_credential" "itsademo_branch" {
  for_each = var.itsademo_enabled ? var.itsademo_github_branches : toset([])

  application_id = azuread_application.itsademo_gha[0].id
  display_name   = "github-${each.value}"
  description    = "Pushes to ${each.value} in ${local.itsademo_repo}."
  audiences      = ["api://AzureADTokenExchange"]
  issuer         = "https://token.actions.githubusercontent.com"
  subject        = "${var.itsademo_github_subject_prefix}:ref:refs/heads/${each.value}"
}

resource "azuread_application_federated_identity_credential" "itsademo_environment" {
  count = local.itsademo_count

  application_id = azuread_application.itsademo_gha[0].id
  display_name   = "github-environment-${var.itsademo_github_environment}"
  description    = "Jobs bound to the `${var.itsademo_github_environment}` GitHub Environment in ${local.itsademo_repo}."
  audiences      = ["api://AzureADTokenExchange"]
  issuer         = "https://token.actions.githubusercontent.com"
  subject        = "${var.itsademo_github_subject_prefix}:environment:${var.itsademo_github_environment}"
}

resource "azurerm_role_assignment" "itsademo_gha_kv" {
  count                = local.itsademo_count
  scope                = data.azurerm_key_vault.itsademo[0].id
  role_definition_name = "Key Vault Secrets User"
  principal_id         = azuread_service_principal.itsademo_gha[0].object_id
}

resource "azurerm_role_assignment" "itsademo_gha_aks" {
  count                = local.itsademo_count
  scope                = "/subscriptions/${var.subscription_id}"
  role_definition_name = "Azure Kubernetes Service Cluster User Role"
  principal_id         = azuread_service_principal.itsademo_gha[0].object_id
}

resource "azurerm_role_assignment" "itsademo_operator_kv" {
  count                = local.itsademo_count
  scope                = data.azurerm_key_vault.itsademo[0].id
  role_definition_name = "Key Vault Secrets Officer"
  principal_id         = var.operator_object_id
}

resource "azurerm_role_assignment" "itsademo_infra_kv" {
  count                = local.itsademo_count
  scope                = data.azurerm_key_vault.itsademo[0].id
  role_definition_name = "Key Vault Secrets Officer"
  principal_id         = azuread_service_principal.infra.object_id
}

# Scoped to the job resource alone. Contributor there lets the pipeline run
# `az containerapp job update --image`; it grants nothing on the environment,
# the resource group or any other product.
resource "azurerm_role_assignment" "itsademo_gha_recorder" {
  count                = var.itsademo_enabled && var.itsademo_recorder_enabled ? 1 : 0
  scope                = "/subscriptions/${var.subscription_id}/resourceGroups/${local.itsademo_rg}/providers/Microsoft.App/jobs/caj-itsademo-record"
  role_definition_name = "Contributor"
  principal_id         = azuread_service_principal.itsademo_gha[0].object_id
}

output "itsademo_github_setup" {
  description = "Repository VARIABLES (public identifiers, not secrets) to set on wizeworksllc/itsademo."
  value = var.itsademo_enabled ? [
    "gh variable set AZURE_CLIENT_ID       -R ${local.itsademo_repo} -b '${azuread_application.itsademo_gha[0].client_id}'",
    "gh variable set AZURE_TENANT_ID       -R ${local.itsademo_repo} -b '${data.azurerm_client_config.current.tenant_id}'",
    "gh variable set AZURE_SUBSCRIPTION_ID -R ${local.itsademo_repo} -b '${var.subscription_id}'",
    "gh variable set AZURE_KEY_VAULT_NAME  -R ${local.itsademo_repo} -b '${var.itsademo_key_vault_name}'",
  ] : []
}
