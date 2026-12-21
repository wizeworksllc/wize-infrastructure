# ---------------------------------------------------------------------------
# AgenticPane's CI identity: the Azure principal wizeworksllc/agenticpane's
# GitHub Actions assume to deploy the website agenticpane.com. Shape copied
# from nouniq.tf.
#
# The site is plain files: no database, no vault, no secrets. So this identity
# gets one right, credentials for the cluster, and there is no
# terraform/envs/azure/agenticpane.tf. Images come from GHCR, public.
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
