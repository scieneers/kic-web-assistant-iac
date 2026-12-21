#########################################
# GitHub Actions build identity (prod)
#########################################
# build-prod.yml in the app repo logs in with OIDC (no stored secret) and
# pushes images to this environment's ACR. Only created when
# github_build_repository is set (prod.tfvars); dev keeps its ACR admin login.

locals {
  github_build_enabled = var.github_build_repository != null
}

resource "azurerm_user_assigned_identity" "github_build" {
  count               = local.github_build_enabled ? 1 : 0
  name                = "${local.resource_prefix}-uai-github-build-${local.environment}"
  resource_group_name = data.azurerm_resource_group.main.name
  location            = data.azurerm_resource_group.main.location
}

# Push only, on this ACR only.
resource "azurerm_role_assignment" "github_build_acr_push" {
  count                = local.github_build_enabled ? 1 : 0
  scope                = azurerm_container_registry.main.id
  role_definition_name = "AcrPush"
  principal_id         = azurerm_user_assigned_identity.github_build[0].principal_id
}

# Only workflow runs on the main branch of the given repo get a token.
resource "azurerm_federated_identity_credential" "github_build_main" {
  count                     = local.github_build_enabled ? 1 : 0
  name                      = "github-${replace(var.github_build_repository, "/", "-")}-main"
  user_assigned_identity_id = azurerm_user_assigned_identity.github_build[0].id
  audience                  = ["api://AzureADTokenExchange"]
  issuer                    = "https://token.actions.githubusercontent.com"
  subject                   = "repo:${var.github_build_repository}:ref:refs/heads/main"
}

output "github_build_client_id" {
  description = "client-id for azure/login in build-prod.yml"
  value       = local.github_build_enabled ? azurerm_user_assigned_identity.github_build[0].client_id : null
}
