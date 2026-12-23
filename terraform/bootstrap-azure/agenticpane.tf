# ---------------------------------------------------------------------------
# AgenticPane's CI identities. TWO, one per repository, on purpose:
#
#   gha-agenticpane-prod        wizeworksllc/agenticpane (PUBLIC): the website.
#                               Cluster credentials only. No vault.
#   gha-agenticpane-cloud-prod  wizeworksllc/agenticpane-app (PRIVATE): the
#                               cloud (accounts and relay). Reads its own vault.
#
# A public repository gets the narrowest identity: if its workflow is ever
# abused, it can reach no account data. Shape copied from nouniq.tf and
# itsademo.tf. The cloud's vault and database are in
# terraform/envs/azure/agenticpane.tf.
#
# The site is plain files: no database, no vault, no secrets. Its images come
# from GHCR, public.
#
# THE REPOSITORY IS PUBLIC. Only the `production` GitHub Environment is trusted,
# and that environment must accept `main` alone. A pull request from a fork
# cannot get a token for it.
#
# No new role enters local.bootstrap_roles (ci.tf), so the normal release can
# apply this file.
# ---------------------------------------------------------------------------

variable "agenticpane_enabled" {
  description = "Master switch for AgenticPane's release identity."
  type        = bool
  default     = true
}

variable "agenticpane_github_repository" {
  description = "`owner/repo` whose Actions runs may assume AgenticPane's Azure identity."
  type        = string
  default     = "wizeworksllc/agenticpane"
}

variable "agenticpane_github_environment" {
  description = "GitHub Environment the deploy job binds to. Must match the workflow's `environment:`."
  type        = string
  default     = "production"
}

variable "agenticpane_github_subject_prefix" {
  description = <<-EOT
    The literal prefix of the OIDC `sub` claim. READ IT BACK from GitHub, never
    assemble it:
        gh api repos/wizeworksllc/agenticpane/actions/oidc/customization/sub
    Entra matches byte for byte; on a mismatch it reports only AADSTS700213.
  EOT
  type        = string
  default     = "repo:wizeworksllc@350084568/agenticpane@1505501696"

  validation {
    condition     = can(regex("^repo:[^:@]+@[0-9]+/[^:@]+@[0-9]+$", var.agenticpane_github_subject_prefix))
    error_message = "agenticpane_github_subject_prefix must be the value GitHub gives, with both numeric ids and no trailing colon."
  }
}

locals {
  agenticpane_count = var.agenticpane_enabled ? 1 : 0
}

resource "azuread_application" "agenticpane_gha" {
  count        = local.agenticpane_count
  display_name = "gha-agenticpane-prod"
  owners       = local.app_owners
}

resource "azuread_service_principal" "agenticpane_gha" {
  count     = local.agenticpane_count
  client_id = azuread_application.agenticpane_gha[0].client_id
  owners    = local.app_owners
}

resource "azuread_application_federated_identity_credential" "agenticpane_environment" {
  count = local.agenticpane_count

  application_id = azuread_application.agenticpane_gha[0].id
  display_name   = "github-environment-${var.agenticpane_github_environment}"
  description    = "Jobs bound to the `${var.agenticpane_github_environment}` GitHub Environment in ${var.agenticpane_github_repository}."
  audiences      = ["api://AzureADTokenExchange"]
  issuer         = "https://token.actions.githubusercontent.com"
  subject        = "${var.agenticpane_github_subject_prefix}:environment:${var.agenticpane_github_environment}"
}

resource "azurerm_role_assignment" "agenticpane_gha_aks" {
  count                = local.agenticpane_count
  scope                = "/subscriptions/${var.subscription_id}/resourceGroups/rg-${var.workload}-${var.environment}-${local.loc}/providers/Microsoft.ContainerService/managedClusters/aks-${local.suffix}"
  role_definition_name = "Azure Kubernetes Service Cluster User Role"
  principal_id         = azuread_service_principal.agenticpane_gha[0].object_id
}

output "agenticpane_github_setup" {
  description = "Repository VARIABLES (public identifiers, not secrets) to set on the agenticpane repo so it can deploy."
  value = var.agenticpane_enabled ? [
    "gh variable set AZURE_CLIENT_ID       -R ${var.agenticpane_github_repository} -b '${azuread_application.agenticpane_gha[0].client_id}'",
    "gh variable set AZURE_TENANT_ID       -R ${var.agenticpane_github_repository} -b '${data.azurerm_client_config.current.tenant_id}'",
    "gh variable set AZURE_SUBSCRIPTION_ID -R ${var.agenticpane_github_repository} -b '${var.subscription_id}'",
  ] : []
}

# ---------------------------------------------------------------------------
# The cloud: wizeworksllc/agenticpane-app (PRIVATE). Created 2026-12-21.
#
# It can READ its own vault (never write) and get credentials for the cluster.
# Its images are private on GHCR; the cluster pulls them with GHCR-PULL-USER and
# GHCR-PULL-TOKEN from the vault, so no registry role is needed here.
#
# The vault is created by envs/azure, which the release applies first, so the
# data source below finds it in the same release.
# ---------------------------------------------------------------------------

variable "agenticpane_cloud_enabled" {
  description = <<-EOT
    Master switch for the cloud's release identity and its vault grants.
    Independent of the switch of the same name in terraform/envs/azure.
  EOT
  type        = bool
  default     = true
}

variable "agenticpane_cloud_github_repository" {
  description = "`owner/repo` whose Actions runs may assume the cloud's Azure identity. Private, default branch main."
  type        = string
  default     = "wizeworksllc/agenticpane-app"
}

variable "agenticpane_cloud_github_subject_prefix" {
  description = <<-EOT
    The literal prefix of the OIDC `sub` claim, READ BACK from GitHub on
    2026-12-21 rather than assembled:
        gh api repos/wizeworksllc/agenticpane-app/actions/oidc/customization/sub
    Entra matches byte for byte; on a mismatch it reports only AADSTS700213.
  EOT
  type        = string
  default     = "repo:wizeworksllc@350084568/agenticpane-app@1505526265"

  validation {
    condition     = can(regex("^repo:[^:@]+@[0-9]+/[^:@]+@[0-9]+$", var.agenticpane_cloud_github_subject_prefix))
    error_message = "agenticpane_cloud_github_subject_prefix must be the value GitHub gives, with both numeric ids and no trailing colon."
  }
}

variable "agenticpane_key_vault_name" {
  description = "The vault terraform/envs/azure/agenticpane.tf creates. Named, not referenced: different state. Keep in step."
  type        = string
  default     = "kv-agenticpane-prod-cus"
}

locals {
  agenticpane_cloud_count = var.agenticpane_cloud_enabled ? 1 : 0
  agenticpane_rg          = "rg-${var.workload}-${var.environment}-${local.loc}"
}

data "azurerm_key_vault" "agenticpane" {
  count               = local.agenticpane_cloud_count
  name                = var.agenticpane_key_vault_name
  resource_group_name = local.agenticpane_rg
}

resource "azuread_application" "agenticpane_cloud_gha" {
  count        = local.agenticpane_cloud_count
  display_name = "gha-agenticpane-cloud-prod"
  owners       = local.app_owners
}

resource "azuread_service_principal" "agenticpane_cloud_gha" {
  count     = local.agenticpane_cloud_count
  client_id = azuread_application.agenticpane_cloud_gha[0].client_id
  owners    = local.app_owners
}

# Only the `production` GitHub Environment, which must accept `main` alone.
resource "azuread_application_federated_identity_credential" "agenticpane_cloud_environment" {
  count = local.agenticpane_cloud_count

  application_id = azuread_application.agenticpane_cloud_gha[0].id
  display_name   = "github-environment-${var.agenticpane_github_environment}"
  description    = "Jobs bound to the `${var.agenticpane_github_environment}` GitHub Environment in ${var.agenticpane_cloud_github_repository}."
  audiences      = ["api://AzureADTokenExchange"]
  issuer         = "https://token.actions.githubusercontent.com"
  subject        = "${var.agenticpane_cloud_github_subject_prefix}:environment:${var.agenticpane_github_environment}"
}

resource "azurerm_role_assignment" "agenticpane_cloud_gha_kv" {
  count                = local.agenticpane_cloud_count
  scope                = data.azurerm_key_vault.agenticpane[0].id
  role_definition_name = "Key Vault Secrets User"
  principal_id         = azuread_service_principal.agenticpane_cloud_gha[0].object_id
}

resource "azurerm_role_assignment" "agenticpane_cloud_gha_aks" {
  count                = local.agenticpane_cloud_count
  scope                = "/subscriptions/${var.subscription_id}/resourceGroups/${local.agenticpane_rg}/providers/Microsoft.ContainerService/managedClusters/aks-${local.suffix}"
  role_definition_name = "Azure Kubernetes Service Cluster User Role"
  principal_id         = azuread_service_principal.agenticpane_cloud_gha[0].object_id
}

# A person loads RESEND-API-KEY and the GHCR pull token.
resource "azurerm_role_assignment" "agenticpane_operator_kv" {
  count                = local.agenticpane_cloud_count
  scope                = data.azurerm_key_vault.agenticpane[0].id
  role_definition_name = "Key Vault Secrets Officer"
  principal_id         = var.operator_object_id
}

# Lets the release write the generated secrets (agenticpane_vault_secrets_enabled).
resource "azurerm_role_assignment" "agenticpane_infra_kv" {
  count                = local.agenticpane_cloud_count
  scope                = data.azurerm_key_vault.agenticpane[0].id
  role_definition_name = "Key Vault Secrets Officer"
  principal_id         = azuread_service_principal.infra.object_id
}

output "agenticpane_cloud_github_setup" {
  description = "Repository VARIABLES (public identifiers, not secrets) to set on wizeworksllc/agenticpane-app."
  value = var.agenticpane_cloud_enabled ? [
    "gh variable set AZURE_CLIENT_ID       -R ${var.agenticpane_cloud_github_repository} -b '${azuread_application.agenticpane_cloud_gha[0].client_id}'",
    "gh variable set AZURE_TENANT_ID       -R ${var.agenticpane_cloud_github_repository} -b '${data.azurerm_client_config.current.tenant_id}'",
    "gh variable set AZURE_SUBSCRIPTION_ID -R ${var.agenticpane_cloud_github_repository} -b '${var.subscription_id}'",
    "gh variable set AZURE_KEY_VAULT_NAME  -R ${var.agenticpane_cloud_github_repository} -b '${var.agenticpane_key_vault_name}'",
  ] : []
}

# ---------------------------------------------------------------------------
# Signing: the Windows installer of the desktop app, built in
# wizeworksllc/agenticpane-app (PUBLIC since 2026-12-22) by its `release`
# workflow. Added 2026-12-22.
#
# Its own identity, so a signing job holds no vault or cluster rights, and the
# cloud's deploy job holds no signing rights. Only the `release` GitHub
# Environment can assume it, and that environment must accept `main` alone, so
# a pull request from a fork cannot sign anything.
#
# It has NO role from this file. Its one role, "Artifact Signing Certificate
# Profile Signer" on the `wizeworks` certificate profile, is granted by a person
# (terraform/envs/azure/codesigning.tf, step 3): the role is not in
# local.bootstrap_roles. So the workflow logs in with allow-no-subscriptions.
# ---------------------------------------------------------------------------

variable "agenticpane_sign_enabled" {
  description = "Master switch for the identity that signs the AgenticPane desktop installer."
  type        = bool
  default     = true
}

variable "agenticpane_sign_github_environment" {
  description = "GitHub Environment the signing job binds to. Must match the release workflow's `environment:`."
  type        = string
  default     = "release"
}

locals {
  agenticpane_sign_count = var.agenticpane_sign_enabled ? 1 : 0
}

resource "azuread_application" "agenticpane_sign_gha" {
  count        = local.agenticpane_sign_count
  display_name = "gha-agenticpane-sign-prod"
  owners       = local.app_owners
}

resource "azuread_service_principal" "agenticpane_sign_gha" {
  count     = local.agenticpane_sign_count
  client_id = azuread_application.agenticpane_sign_gha[0].client_id
  owners    = local.app_owners
}

resource "azuread_application_federated_identity_credential" "agenticpane_sign_environment" {
  count = local.agenticpane_sign_count

  application_id = azuread_application.agenticpane_sign_gha[0].id
  display_name   = "github-environment-${var.agenticpane_sign_github_environment}"
  description    = "Jobs bound to the `${var.agenticpane_sign_github_environment}` GitHub Environment in ${var.agenticpane_cloud_github_repository}."
  audiences      = ["api://AzureADTokenExchange"]
  issuer         = "https://token.actions.githubusercontent.com"
  subject        = "${var.agenticpane_cloud_github_subject_prefix}:environment:${var.agenticpane_sign_github_environment}"
}

output "agenticpane_sign_setup" {
  description = "The signing identity, for the role grant in codesigning.tf step 3 and the SIGN_CLIENT_ID variable on wizeworksllc/agenticpane-app."
  value = var.agenticpane_sign_enabled ? {
    client_id = azuread_application.agenticpane_sign_gha[0].client_id
    object_id = azuread_service_principal.agenticpane_sign_gha[0].object_id
  } : null
}

# Lets the `release` workflow upload installers to the private `downloads`
# container (terraform/envs/azure/agenticpane.tf, "Downloads"). Only that
# container: it cannot read the vault, the database or anything else.
# The scope is written out, not looked up, so a pull request plans before the
# container exists.
resource "azurerm_role_assignment" "agenticpane_sign_downloads" {
  count                = local.agenticpane_sign_count
  scope                = "/subscriptions/${var.subscription_id}/resourceGroups/${local.agenticpane_rg}/providers/Microsoft.Storage/storageAccounts/stagenticpane${var.environment}${local.loc}/blobServices/default/containers/downloads"
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = azuread_service_principal.agenticpane_sign_gha[0].object_id
}
