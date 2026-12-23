# ---------------------------------------------------------------------------
# Code signing for Windows programs: Azure Artifact Signing (until 2026 called
# Trusted Signing). One account for Wize Works LLC, so every product's Windows
# installer carries the same publisher. AgenticPane is the first user.
#
# Basic SKU, about 10 USD a month with 5,000 signatures. Approved by Brandon on
# 2026-12-22.
#
# Terraform owns ONLY the account. What it cannot do, a person does once in the
# portal, in this order (docs/code-signing.md in wizeworksllc/agenticpane-app):
#
#   1. Identity validation, as the ORGANIZATION Wize Works LLC. Needs the role
#      "Artifact Signing Identity Verifier" on the account, which Owner does
#      not include. Microsoft checks the company papers: a few business days.
#   2. A certificate profile, type Public Trust, from that validation:
#      named `wizeworks` (var.code_signing_profile_name).
#   3. The role "Artifact Signing Certificate Profile Signer" on THAT profile
#      for gha-agenticpane-sign-prod (terraform/bootstrap-azure/agenticpane.tf).
#      The bootstrap release cannot grant it: the role is not in
#      local.bootstrap_roles, and adding it there needs a person to apply by
#      hand (bootstrap-azure/README.md). The grant is at profile scope, so it
#      can sign and do nothing else.
#
# Not here on purpose:
#   certificate profile   needs the validation id, which exists only after step
#                         1. Adopt it here later if it is ever worth it.
#   Premium SKU           100,000 signatures a month; we make a few hundred.
# ---------------------------------------------------------------------------

variable "code_signing_enabled" {
  description = "Master switch for the Wize Works code signing account."
  type        = bool
  default     = true
}

variable "code_signing_account_name" {
  description = <<-EOT
    GLOBALLY unique, 3-24 characters, letters, digits and hyphens. Checked free
    with Microsoft.CodeSigning/checkNameAvailability on 2026-12-22. Build
    pipelines name it too (azureSignOptions.codeSigningAccountName).
  EOT
  type        = string
  default     = "wizeworks-signing"
}

variable "code_signing_profile_name" {
  description = "The certificate profile a person creates in step 2 above. Named here so the output can print it."
  type        = string
  default     = "wizeworks"
}

locals {
  code_signing_count = var.code_signing_enabled ? 1 : 0
}

# Not in the provider's automatic registrations (the "legacy" set), and the
# account cannot be created in a subscription that has not registered it.
resource "azurerm_resource_provider_registration" "code_signing" {
  count = local.code_signing_count
  name  = "Microsoft.CodeSigning"
}

resource "azurerm_trusted_signing_account" "wizeworks" {
  count               = local.code_signing_count
  name                = var.code_signing_account_name
  resource_group_name = azurerm_resource_group.main.name
  # Central US is one of the signing regions, so the account sits with the rest.
  location = azurerm_resource_group.main.location
  sku_name = "Basic"
  tags     = merge(local.tags, { product = "wizeworks" })

  depends_on = [azurerm_resource_provider_registration.code_signing]

  lifecycle {
    # The identity validation and the certificate profile live inside it.
    # Losing it means waiting days for Microsoft to check the company again.
    prevent_destroy = true
  }
}

output "code_signing" {
  description = "What a build pipeline needs to sign (azureSignOptions in electron-builder). Public names, not secrets."
  value = var.code_signing_enabled ? {
    account_id   = azurerm_trusted_signing_account.wizeworks[0].id
    account_name = azurerm_trusted_signing_account.wizeworks[0].name
    endpoint     = azurerm_trusted_signing_account.wizeworks[0].account_uri
    profile_name = var.code_signing_profile_name
  } : null
}
