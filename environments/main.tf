#########################################
# Resource Group (created in initial_setup)
#########################################

data "azurerm_resource_group" "main" {
  name = local.resource_group
}

#########################################
# Storage
#########################################

module "storage" {
  source              = "../modules/storage"
  name                = "${local.resource_prefix}sta${local.environment}"
  resource_group_name = data.azurerm_resource_group.main.name
  location            = data.azurerm_resource_group.main.location
  allowed_ip_ranges   = var.allowed_ip_ranges
  vnet_subnet_ids     = [azurerm_subnet.default.id]
}

#########################################
# Container Registry
#########################################

resource "azurerm_container_registry" "main" {
  name                = "${local.resource_prefix}acr${local.environment}"
  resource_group_name = data.azurerm_resource_group.main.name
  location            = data.azurerm_resource_group.main.location
  sku                 = "Basic"
  admin_enabled       = true
}

#########################################
# Key Vault
#########################################

resource "azurerm_key_vault" "main" {
  name                       = "${local.resource_prefix}-keyvault-${local.environment}"
  location                   = local.region
  resource_group_name        = data.azurerm_resource_group.main.name
  tenant_id                  = data.azurerm_client_config.current.tenant_id
  sku_name                   = "standard"
  soft_delete_retention_days = 7
  purge_protection_enabled   = false

  network_acls {
    default_action             = "Deny"
    bypass                     = "AzureServices"
    ip_rules                   = var.allowed_ip_ranges
    virtual_network_subnet_ids = [azurerm_subnet.default.id]
  }
}

resource "azurerm_key_vault_access_policy" "terraform" {
  key_vault_id = azurerm_key_vault.main.id
  tenant_id    = data.azurerm_client_config.current.tenant_id
  object_id    = data.azurerm_client_config.current.object_id

  secret_permissions = [
    "Get",
    "List",
    "Set",
    "Delete",
    "Recover",
    "Backup",
    "Restore",
    "Purge",
  ]
}

resource "azurerm_key_vault_access_policy" "admin_group" {
  key_vault_id = azurerm_key_vault.main.id
  tenant_id    = data.azurerm_client_config.current.tenant_id
  object_id    = var.admin_group_id

  secret_permissions = [
    "Get",
    "List",
    "Set",
    "Delete",
    "Recover",
    "Backup",
    "Restore",
    "Purge",
  ]
}

resource "azurerm_key_vault_access_policy" "uai" {
  key_vault_id = azurerm_key_vault.main.id
  tenant_id    = data.azurerm_client_config.current.tenant_id
  object_id    = azurerm_user_assigned_identity.main.principal_id

  secret_permissions = [
    "Get",
    "List",
    "Set",
    "Delete",
    "Recover",
    "Backup",
    "Restore",
  ]
}

module "key_vault_secrets_sops" {
  source = "../modules/key_vault_secrets"
  # Secrets can only be written once the deploying identity has its access policy
  depends_on   = [azurerm_key_vault_access_policy.terraform]
  key_vault_id = azurerm_key_vault.main.id
  secrets      = nonsensitive(data.sops_file.secrets.data)
}

#########################################
# OpenAI
#########################################

module "openai" {
  source              = "../modules/openai"
  name                = "${local.resource_prefix}-aoai-${local.environment}"
  resource_group_name = data.azurerm_resource_group.main.name
  location            = "Germany West Central"

  model_deployments = [
    {
      name          = "gpt-5.4"
      model_name    = "gpt-5.4"
      model_version = "2026-03-05"
      sku_name      = "DataZoneStandard"
      capacity      = 670
    },
    {
      name          = "gpt-5-mini"
      model_name    = "gpt-5-mini"
      model_version = "2025-08-07"
      sku_name      = "DataZoneStandard"
      capacity      = 500
    },
    {
      name          = "text-embedding-3-large"
      model_name    = "text-embedding-3-large"
      sku_name      = "DataZoneStandard"
      model_version = "1"
      capacity      = 2000
    }
  ]
}

module "key_vault_llms" {
  source = "../modules/key_vault_secrets"
  # Secrets can only be written once the deploying identity has its access policy
  depends_on   = [azurerm_key_vault_access_policy.terraform]
  key_vault_id = azurerm_key_vault.main.id
  secrets = {
    AZURE_OPENAI_URL                 = module.openai.endpoint
    AZURE_OPENAI_API_KEY             = module.openai.primary_access_key
    AZURE_OPENAI_GPT4_DEPLOYMENT     = module.openai.deployments["gpt-5.4"].name
    AZURE_OPENAI_GPT4_MODEL          = module.openai.deployments["gpt-5.4"].model_name
    AZURE_FALLBACK_MODEL             = module.openai.deployments["gpt-5.4"].model_name
    AZURE_FALLBACK_DEPLOYMENT        = module.openai.deployments["gpt-5.4"].name
    AZURE_MINI_MODEL                 = module.openai.deployments["gpt-5-mini"].model_name
    AZURE_MINI_DEPLOYMENT            = module.openai.deployments["gpt-5-mini"].name
    AZURE_OPENAI_EMBEDDER_DEPLOYMENT = module.openai.deployments["text-embedding-3-large"].name
    AZURE_OPENAI_EMBEDDER_MODEL      = module.openai.deployments["text-embedding-3-large"].model_name
  }
}

#########################################
# Monitoring
#########################################

module "monitoring" {
  source              = "../modules/monitoring"
  log_analytics_name  = "${local.resource_prefix}-log-${local.environment}"
  app_insights_name   = "ai-${local.environment}"
  resource_group_name = data.azurerm_resource_group.main.name
  location            = data.azurerm_resource_group.main.location
}

#########################################
# Azure AI Search
#########################################

locals {
  search_location = coalesce(var.search_location, data.azurerm_resource_group.main.location)
  # Outside the RG's region the region goes into the name (kic-search-prod-westeurope). Moving the
  # service back then yields a different name, so Azure's global name reservation of the deleted
  # service can't block the new one. In the RG's region the name stays kic-search-<env>.
  search_name_suffix = local.search_location == data.azurerm_resource_group.main.location ? "" : "-${local.search_location}"
}

module "ai_search" {
  source              = "../modules/ai_search"
  name                = "${local.resource_prefix}-search-${local.environment}${local.search_name_suffix}"
  resource_group_name = data.azurerm_resource_group.main.name
  location            = local.search_location

  private_endpoint_location = azurerm_virtual_network.main.location

  sku                 = var.search_sku
  semantic_search_sku = var.search_semantic_sku

  # RBAC-only: no API keys. Apps authenticate via managed identity, developers via `az login`.
  local_authentication_enabled = false

  # Apps reach the service privately through the endpoint in the VNet. Developers reach it over
  # the public endpoint, restricted to allowed_ip_ranges (a valid Entra token is still required).
  public_network_access_enabled = true
  allowed_ips                   = var.allowed_ip_ranges

  vnet_id                    = azurerm_virtual_network.main.id
  private_endpoint_subnet_id = azurerm_subnet.private_endpoints.id
}

module "key_vault_ai_search" {
  source = "../modules/key_vault_secrets"
  # Secrets can only be written once the deploying identity has its access policy
  depends_on   = [azurerm_key_vault_access_policy.terraform]
  key_vault_id = azurerm_key_vault.main.id
  secrets = {
    AZURE_SEARCH_ENDPOINT = module.ai_search.endpoint
  }
}

#########################################
# PostgreSQL + Langfuse
#########################################

resource "random_password" "postgres" {
  length           = 32
  special          = true
  override_special = "$-_.+!*'()"
}

module "key_vault_postgres" {
  source = "../modules/key_vault_secrets"
  # Secrets can only be written once the deploying identity has its access policy
  depends_on   = [azurerm_key_vault_access_policy.terraform]
  key_vault_id = azurerm_key_vault.main.id
  secrets = {
    POSTGRES_PASSWORD = random_password.postgres.result
  }
}

resource "azurerm_postgresql_flexible_server" "main" {
  lifecycle {
    # see https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs/resources/postgresql_flexible_server
    ignore_changes = [high_availability[0].standby_availability_zone, zone]
  }

  name                          = "${local.resource_prefix}-postgres-${local.environment}"
  resource_group_name           = data.azurerm_resource_group.main.name
  location                      = data.azurerm_resource_group.main.location
  administrator_login           = "postgres"
  administrator_password        = module.key_vault_postgres.secrets.POSTGRES_PASSWORD
  create_mode                   = "Default"
  storage_mb                    = 32768
  storage_tier                  = "P4"
  sku_name                      = "B_Standard_B1ms"
  version                       = 16
  public_network_access_enabled = false

  authentication {
    password_auth_enabled = true
  }

  delegated_subnet_id = azurerm_subnet.postgres.id
  private_dns_zone_id = azurerm_private_dns_zone.postgres.id
}

resource "azurerm_postgresql_flexible_server_database" "langfuse" {
  name      = "langfuse"
  server_id = azurerm_postgresql_flexible_server.main.id
  collation = "en_US.utf8"
  charset   = "utf8"
}

# Prod gets random NextAuth secret / salt. Dev keeps its existing static
# values: changing SALT there would invalidate the existing Langfuse API keys.
resource "random_password" "langfuse_nextauth_secret" {
  count   = local.environment == "prod" ? 1 : 0
  length  = 48
  special = false
}

resource "random_password" "langfuse_salt" {
  count   = local.environment == "prod" ? 1 : 0
  length  = 48
  special = false
}

resource "azurerm_linux_web_app" "langfuse" {
  resource_group_name             = data.azurerm_resource_group.main.name
  name                            = "${local.resource_prefix}-langfuse-${local.environment}"
  location                        = local.region
  service_plan_id                 = azurerm_service_plan.main.id
  https_only                      = true
  client_affinity_enabled         = false
  virtual_network_subnet_id       = azurerm_subnet.default.id
  public_network_access_enabled   = true
  key_vault_reference_identity_id = azurerm_user_assigned_identity.main.id

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.main.id]
  }

  site_config {
    always_on                                     = true
    container_registry_use_managed_identity       = true
    container_registry_managed_identity_client_id = azurerm_user_assigned_identity.main.client_id
    application_stack {
      docker_image_name   = "langfuse:2"
      docker_registry_url = "https://${azurerm_container_registry.main.login_server}"
    }
    ftps_state = "FtpsOnly"
  }

  app_settings = merge({
    DATABASE_HOST                 = azurerm_postgresql_flexible_server.main.fqdn
    DATABASE_NAME                 = azurerm_postgresql_flexible_server_database.langfuse.name
    DATABASE_PASSWORD             = "@Microsoft.KeyVault(VaultName=${azurerm_key_vault.main.name};SecretName=POSTGRES-PASSWORD)"
    DATABASE_USERNAME             = azurerm_postgresql_flexible_server.main.administrator_login
    NEXTAUTH_SECRET               = local.environment == "prod" ? random_password.langfuse_nextauth_secret[0].result : "mysecret"
    SALT                          = local.environment == "prod" ? random_password.langfuse_salt[0].result : "mysalt"
    NEXTAUTH_URL                  = "https://${local.resource_prefix}-langfuse-${local.environment}.azurewebsites.net"
    TELEMETRY_ENABLED             = false
    LANGFUSE_DEFAULT_PROJECT_ID   = local.resource_prefix
    LANGFUSE_DEFAULT_PROJECT_ROLE = "ADMIN"
    AUTH_AZURE_AD_CLIENT_ID       = data.sops_file.secrets.data["AD_APP_ID"]
    AUTH_AZURE_AD_CLIENT_SECRET   = data.sops_file.secrets.data["AD_APP_SECRET_LANGFUSE"]
    AUTH_AZURE_AD_TENANT_ID       = data.azurerm_client_config.current.tenant_id
    # Email/password login stays enabled: there is no working Entra app
    # registration, so Azure AD login alone would lock everyone out.
    AUTH_DISABLE_USERNAME_PASSWORD   = false
    AUTH_AZURE_ALLOW_ACCOUNT_LINKING = true
    PORT                             = 80
    }, local.environment == "prod" ? {
    # Langfuse is publicly reachable and new users join the default project
    # as ADMIN, so prod closes sign-up once the team accounts exist.
    AUTH_DISABLE_SIGNUP = tostring(var.langfuse_disable_signup)
  } : {})

  logs {
    detailed_error_messages = false
    failed_request_tracing  = false
    application_logs {
      file_system_level = "Warning"
    }
    http_logs {
      file_system {
        retention_in_days = 1
        retention_in_mb   = 25
      }
    }
  }
}

module "key_vault_langfuse" {
  source = "../modules/key_vault_secrets"
  # Secrets can only be written once the deploying identity has its access policy
  depends_on   = [azurerm_key_vault_access_policy.terraform]
  key_vault_id = azurerm_key_vault.main.id
  secrets = {
    LANGFUSE_HOST = "https://${azurerm_linux_web_app.langfuse.name}.azurewebsites.net"
  }
}

#########################################
# App Service Plan
#########################################

resource "azurerm_service_plan" "main" {
  name                = "${local.resource_prefix}asp${local.environment}"
  resource_group_name = data.azurerm_resource_group.main.name
  location            = data.azurerm_resource_group.main.location
  os_type             = "Linux"
  sku_name            = var.service_plan_sku

  # Do not scale this plan beyond a single instance: restapi runs a Redis
  # sidecar (deployed out-of-band, see scripts/deploy-sidecar.sh) that is
  # per-instance and non-persistent. Scaling out would give each instance
  # its own isolated, inconsistent Redis state.
}

#########################################
# REST API
#########################################

resource "random_password" "restapi_key_moodle" {
  length           = 32
  special          = true
  override_special = "$-_.+!*()"
}

resource "random_password" "restapi_key_scieneers" {
  length           = 32
  special          = true
  override_special = "$-_.+!*()"
}

resource "random_password" "restapi_key_drupal" {
  length           = 32
  special          = true
  override_special = "$-_.+!*()"
}

module "key_vault_restapi" {
  source = "../modules/key_vault_secrets"
  # Secrets can only be written once the deploying identity has its access policy
  depends_on   = [azurerm_key_vault_access_policy.terraform]
  key_vault_id = azurerm_key_vault.main.id
  secrets = {
    REST_API_KEYS = "['moodle-${random_password.restapi_key_moodle.result}', 'scieneers-${random_password.restapi_key_scieneers.result}', 'drupal-${random_password.restapi_key_drupal.result}']"
    # The app only accepts DEV or PRODUCTION (src/env.py validate_ENVIRONMENT).
    ENVIRONMENT = local.environment == "prod" ? "PRODUCTION" : "DEV"
  }
}

resource "azurerm_linux_web_app" "restapi" {
  name                            = "kic-restapi-${local.environment}"
  resource_group_name             = data.azurerm_resource_group.main.name
  location                        = data.azurerm_resource_group.main.location
  service_plan_id                 = azurerm_service_plan.main.id
  virtual_network_subnet_id       = azurerm_subnet.default.id
  key_vault_reference_identity_id = azurerm_user_assigned_identity.main.id

  app_settings = {
    KEY_VAULT_NAME                        = azurerm_key_vault.main.name
    AZURE_CLIENT_ID                       = azurerm_user_assigned_identity.main.client_id
    WEBSITES_ENABLE_APP_SERVICE_STORAGE   = false
    APPLICATIONINSIGHTS_CONNECTION_STRING = module.monitoring.app_insights_connection_string
    LANGFUSE_PUBLIC_KEY                   = "@Microsoft.KeyVault(VaultName=${azurerm_key_vault.main.name};SecretName=LANGFUSE-PUBLIC-KEY)"
    LANGFUSE_SECRET_KEY                   = "@Microsoft.KeyVault(VaultName=${azurerm_key_vault.main.name};SecretName=LANGFUSE-SECRET-KEY)"
    LANGFUSE_HOST                         = "@Microsoft.KeyVault(VaultName=${azurerm_key_vault.main.name};SecretName=LANGFUSE-HOST)"
    AZURE_SEARCH_ENDPOINT                 = "@Microsoft.KeyVault(VaultName=${azurerm_key_vault.main.name};SecretName=AZURE-SEARCH-ENDPOINT)"
    AZURE_SEARCH_INDEX                    = "kic-content"
    ENVIRONMENT                           = "@Microsoft.KeyVault(VaultName=${azurerm_key_vault.main.name};SecretName=ENVIRONMENT)"
    DEBUG_MODE                            = tostring(var.debug_mode)
    ENABLE_SOCRATIC                       = tostring(var.enable_socratic)
    ENABLE_SOCRATIC_V2                    = tostring(var.enable_socratic_v2)
    # Redis sidecar deployed out-of-band via scripts/deploy-sidecar.sh
    # (Terraform's azurerm provider does not support App Service sidecar
    # containers yet: hashicorp/terraform-provider-azurerm#25167). Sidecars
    # share the app's network namespace, so it's reachable via loopback.
    # Use the literal IP, not "localhost": with vnet_route_all_enabled,
    # hostname resolution inside the container is not guaranteed to resolve
    # "localhost" the same way (missing /etc/hosts entry, IPv6 ::1
    # preference, etc.), and this loopback call should never touch the VNet.
    REDIS_URL = "redis://127.0.0.1:6379"
  }

  site_config {
    vnet_route_all_enabled                        = true
    container_registry_use_managed_identity       = true
    container_registry_managed_identity_client_id = azurerm_user_assigned_identity.main.client_id
    application_stack {
      docker_image_name   = "nginxdemos/hello:latest"
      docker_registry_url = "https://index.docker.io"
    }
  }

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.main.id]
  }

  https_only = true

  lifecycle {
    # This app was converted to App Service's sitecontainers/sidecar model
    # (`az webapp sitecontainers convert --mode sitecontainers`) so the Redis
    # sidecar (see scripts/deploy-sidecar.sh) actually gets scheduled — the
    # azurerm provider still only knows the classic single-container model
    # and would flip `linuxFxVersion` back from "SITECONTAINERS" to
    # "DOCKER|..." on the next apply if it were allowed to manage
    # site_config at all, breaking the sidecar again. Ignore the whole
    # block, not just the docker_image_name/docker_registry_url fields.
    ignore_changes = [
      site_config,
      tags,
      sticky_settings,
    ]
  }
}

#########################################
# Frontend (Streamlit test frontend)
#########################################

resource "azurerm_linux_web_app" "frontend" {
  count                     = var.frontend_enabled ? 1 : 0
  name                      = "kic-frontend-${local.environment}"
  resource_group_name       = data.azurerm_resource_group.main.name
  location                  = data.azurerm_resource_group.main.location
  service_plan_id           = azurerm_service_plan.main.id
  virtual_network_subnet_id = azurerm_subnet.default.id

  app_settings = {
    KEY_VAULT_NAME                      = azurerm_key_vault.main.name
    AZURE_CLIENT_ID                     = azurerm_user_assigned_identity.main.client_id
    WEBSITES_ENABLE_APP_SERVICE_STORAGE = false
    FRONTEND_PASSWORD                   = var.frontend_password
    REST_API_URL                        = "https://${azurerm_linux_web_app.restapi.default_hostname}/"
    # The frontend reads the course/module tree straight from AI Search; without this it falls back
    # to the code default "aichat" (an old index that only exists on dev).
    AZURE_SEARCH_INDEX = "kic-content"
  }

  site_config {
    vnet_route_all_enabled                        = true
    container_registry_use_managed_identity       = true
    container_registry_managed_identity_client_id = azurerm_user_assigned_identity.main.client_id
    ip_restriction_default_action                 = var.frontend_ip_restriction_enabled ? "Deny" : "Allow"

    # Initial allow list only: ip_restriction is in ignore_changes below, so
    # tester IPs added by hand in the portal are kept on later applies.
    dynamic "ip_restriction" {
      for_each = var.frontend_ip_restriction_enabled ? var.frontend_allowed_ips : []
      content {
        ip_address = "${ip_restriction.value}/32"
        action     = "Allow"
        priority   = 300
        name       = "allowed-ip-${ip_restriction.key}"
      }
    }

    application_stack {
      docker_image_name   = "nginxdemos/hello:latest"
      docker_registry_url = "https://index.docker.io"
    }
  }

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.main.id]
  }

  https_only = true

  lifecycle {
    ignore_changes = [
      site_config[0].application_stack[0].docker_image_name,
      site_config[0].application_stack[0].docker_registry_url,
      site_config[0].ip_restriction,
      tags,
      sticky_settings,
    ]
  }

  auth_settings_v2 {
    auth_enabled           = var.frontend_auth_enabled
    default_provider       = "aad"
    runtime_version        = "~1"
    unauthenticated_action = "RedirectToLoginPage"
    active_directory_v2 {
      client_id                   = data.sops_file.secrets.data["AD_APP_ID"]
      login_parameters            = {}
      tenant_auth_endpoint        = "https://login.microsoftonline.com/${data.azurerm_client_config.current.tenant_id}"
      www_authentication_disabled = false
    }
    login {
      token_store_enabled = true
    }
  }
}

#########################################
# Loader Function App (dev + prod)
#########################################

resource "azurerm_linux_function_app" "loader" {
  name                            = "${local.resource_prefix}-dataloader-${local.environment}"
  resource_group_name             = data.azurerm_resource_group.main.name
  location                        = data.azurerm_resource_group.main.location
  storage_account_name            = module.storage.name
  service_plan_id                 = azurerm_service_plan.main.id
  storage_uses_managed_identity   = true
  functions_extension_version     = "~4"
  virtual_network_subnet_id       = azurerm_subnet.default.id
  key_vault_reference_identity_id = azurerm_user_assigned_identity.main.id

  app_settings = merge({
    ENVIRONMENT                         = local.environment == "prod" ? "PRODUCTION" : "DEV"
    KEY_VAULT_NAME                      = azurerm_key_vault.main.name
    AZURE_CLIENT_ID                     = azurerm_user_assigned_identity.main.client_id
    FUNCTIONS_WORKER_RUNTIME            = "python"
    WEBSITES_ENABLE_APP_SERVICE_STORAGE = "false"
    AzureWebJobsFeatureFlags            = "EnableWorkerIndexing"
    AzureWebJobsStorage__clientId       = azurerm_user_assigned_identity.main.client_id
    AZURE_SEARCH_ENDPOINT               = "@Microsoft.KeyVault(VaultName=${azurerm_key_vault.main.name};SecretName=AZURE-SEARCH-ENDPOINT)"
    AZURE_SEARCH_INDEX                  = "kic-content"
    AUDIO_TRANSCRIPTION_ENABLED         = "false"
    },
    # Turns off only the nightly timer; manual_trigger / start_ingest keep working.
    var.ingest_timer_enabled ? {} : { "AzureWebJobs.timer_trigger.Disabled" = "true" },
  )

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.main.id]
  }

  site_config {
    always_on                                     = true
    container_registry_use_managed_identity       = true
    container_registry_managed_identity_client_id = azurerm_user_assigned_identity.main.client_id
    vnet_route_all_enabled                        = true
    # Set here, not in app_settings: the provider moves the app setting into
    # this field on read, so every plan showed a diff and every apply
    # restarted the loader (aborting a running ingest).
    application_insights_connection_string = module.monitoring.app_insights_connection_string
    application_stack {
      docker {
        image_name   = "nginxdemos/hello"
        image_tag    = "latest"
        registry_url = "https://index.docker.io"
      }
    }
  }

  https_only = true

  lifecycle {
    ignore_changes = [
      site_config[0].application_stack[0].docker,
      tags,
      sticky_settings,
    ]
  }
}
