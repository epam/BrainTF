variable "vcs_provider" {
  description = "The VCS provider (e.g., github, gitlab)"
  type        = string
}

variable "oidc_role_name" {
  description = "The name of the IAM role to create"
  type        = string
}

variable "oidc_policy_name" {
  description = "The name of the IAM policy to create"
  type        = string
}

variable "oidc_provider" {
  description = "The oidc provider"
  type        = string
}

variable "oidc_provider_arn" {
  description = "ARN of an existing IAM OIDC provider for the issuer in oidc_provider. If empty, the module creates the provider"
  type        = string
  default     = ""
}

variable "artifacts_bucket" {
  description = "The name of the S3 bucket for artifacts"
  type        = string
}

variable "managed_state_bucket" {
  description = "The name of the S3 bucket used for the managed workload Terraform state"
  type        = string
}

variable "managed_state_key" {
  description = "The S3 key of the managed workload Terraform state, with a directory prefix (for example pipeline/terraform.tfstate). The role gets object access to that directory only"
  type        = string

  validation {
    condition     = can(regex("^[^/].*/[^/]+$", var.managed_state_key))
    error_message = "managed_state_key must include a directory prefix (for example pipeline/terraform.tfstate) and must not start or end with a slash."
  }
}

variable "kms_key_arn" {
  description = "The ARN of the KMS key for encryption"
  type        = string
}

variable "client_id_list" {
  description = "List of client IDs for the OIDC provider"
  type        = list(string)
}

variable "aud_variable" {
  description = "The audience variable for the OIDC provider"
  type        = string
}

variable "sub_variable" {
  description = "The subject variable for the OIDC provider"
  type        = string
}

variable "sub_values" {
  description = "The subject values for the OIDC provider"
  type        = list(string)
}
