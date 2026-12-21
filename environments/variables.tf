variable "subscription_id" {
  type        = string
  description = "Azure Subscription ID"
}

variable "admin_group_id" {
  type        = string
  description = "Azure AD Group ID for Key Vault admin access"
}

variable "restapi_image_name" {
  type    = string
  default = "rest-api:1.8.1"
}

variable "frontend_image_name" {
  type    = string
  default = "kic-frontend:1.8.1"
}

variable "loader_image_name" {
  type    = string
  default = "loader:latest"
}

variable "allowed_ip_ranges" {
  type        = list(string)
  default     = []
  description = "Public IP ranges allowed through Storage and Key Vault firewalls"
}

variable "service_plan_sku" {
  type    = string
  default = "P1v3"
}

variable "search_sku" {
  type        = string
  default     = "basic"
  description = "Azure AI Search SKU. 'basic' or higher is required for the private endpoint ('free' does not support Private Link)."
}

variable "search_location" {
  type        = string
  default     = null
  description = <<-EOT
    Region of the Azure AI Search service. null = region of the resource group.
    Exists because germanywestcentral had no AI Search capacity at prod go-live (2026-12).
    The private endpoint always stays in the VNet's region. Changing this value replaces the
    service (new name, empty index): run the ingestion afterwards.
  EOT
}

variable "search_semantic_sku" {
  type        = string
  default     = null
  description = "Semantic ranking tier for Azure AI Search ('free' or 'standard'). null disables semantic search."
}

variable "frontend_password" {
  type        = string
  sensitive   = true
  description = "Basic-auth password for the frontend app"
}

variable "ingest_timer_enabled" {
  type        = bool
  default     = true
  description = "Runs the nightly ingest timer on the loader. false sets AzureWebJobs.timer_trigger.Disabled; manual ingests still work."
}

variable "debug_mode" {
  type        = bool
  default     = false
  description = "Enables DEBUG_MODE on the REST API"
}

variable "enable_socratic" {
  type        = bool
  default     = true
  description = "Enables ENABLE_SOCRATIC on the REST API"
}

variable "enable_socratic_v2" {
  type        = bool
  default     = false
  description = "Enables ENABLE_SOCRATIC_V2 on the REST API"
}

variable "frontend_enabled" {
  type        = bool
  default     = true
  description = "Deploys the Streamlit test frontend"
}

variable "frontend_auth_enabled" {
  type        = bool
  default     = false
  description = "Entra ID login in front of the frontend. Requires a working app registration (AD_APP_ID); there is none at the moment."
}

variable "frontend_ip_restriction_enabled" {
  type        = bool
  default     = true
  description = "Restricts frontend access to frontend_allowed_ips (default action Deny)"
}

variable "frontend_allowed_ips" {
  type        = list(string)
  default     = []
  description = "Initial IP allow list for the frontend. Only applied on creation: the list is in ignore_changes, so IPs added by hand in the portal survive later applies."
}

variable "langfuse_disable_signup" {
  type        = bool
  default     = false
  description = "Prod only: sets AUTH_DISABLE_SIGNUP on Langfuse. Set to true once the team accounts exist."
}

variable "github_build_repository" {
  type        = string
  default     = null
  description = "owner/repo whose main branch may push images to this ACR via GitHub OIDC (build-prod.yml). null = no build identity."
}
