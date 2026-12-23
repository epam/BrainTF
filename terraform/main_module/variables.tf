variable "vcs_hostname" {
  description = "The VCS hostname for the project"
  type        = string
}

variable "vcs_repo_name" {
  description = "The Project name"
  type        = string
}

variable "region" {
  description = "The AWS region for all BrainTF resources. Set it in bootstrap/terraform.tfvars: bootstrap copies it to terraform.auto.tfvars. AWS_REGION, AWS_DEFAULT_REGION and the AWS CLI profile region are not used"
  type        = string
  nullable    = false

  validation {
    condition     = can(regex("^[a-z]+(-[a-z]+)+-[0-9]+$", var.region))
    error_message = "region must be an AWS region code such as eu-central-1. An empty value is not allowed: the AWS provider would fall back to AWS_REGION or the AWS CLI profile."
  }
}

variable "environment" {
  description = "The Project environment"
  type        = string
}

variable "team" {
  description = "The owner team"
  type        = string
}

variable "deployed_by" {
  description = "The deployment method"
  type        = string
}

variable "owner_mail" {
  description = "The owner e-mail"
  type        = string
}

variable "vcs_token" {
  description = "The VCS token"
  type        = string
  sensitive   = true
  default     = ""
}

variable "ai_token" {
  description = "The AI token"
  type        = string
  sensitive   = true
  default     = ""
}

variable "vcs_provider" {
  description = "The VCS provider used for deployment (e.g., github, gitlab)"
  type        = string

  validation {
    condition     = contains(["github", "gitlab"], var.vcs_provider)
    error_message = "vcs_provider must be github or gitlab"
  }
}

variable "vcs_project_path" {
  description = "The path to the VCS project"
  type        = string
}

variable "artifacts_path" {
  description = "The path where the corrected Terraform files (artifacts) will be stored."
  type        = string
  default     = "artifacts"
}

variable "artifacts_retention_days" {
  description = "Number of days after which corrected files (S3 artifacts/ prefix) are deleted by the S3 lifecycle rule. Must be between 1 and 30."
  type        = number
  default     = 3

  validation {
    condition     = var.artifacts_retention_days >= 1 && var.artifacts_retention_days <= 30 && floor(var.artifacts_retention_days) == var.artifacts_retention_days
    error_message = "artifacts_retention_days must be a whole number of days between 1 and 30."
  }
}

variable "log_level" {
  description = "The logging level for AWS Lambda functions. Possible values: DEBUG, INFO, WARNING, ERROR, CRITICAL."
  type        = string
  default     = "INFO"

  validation {
    condition     = contains(["DEBUG", "INFO", "WARNING", "ERROR", "CRITICAL"], var.log_level)
    error_message = "Log level must be one of DEBUG, INFO, WARNING, ERROR, or CRITICAL."
  }
}

variable "ai_handler_create" {
  description = "Whether to create AI handler webhooks."
  type        = bool
  default     = false
}

variable "rag_enable" {
  description = "Whether to turn on RAG for AI handler."
  type        = bool
  default     = false
}

variable "artifacts_bucket_prefix" {
  description = "The prefix to be used for naming an artifacts bucket"
  type        = string
}

variable "platform_state_bucket" {
  description = "Name of the bootstrap (platform) state S3 bucket. Bootstrap writes it to terraform.auto.tfvars on apply; set it by hand only if bootstrap cannot be applied on this machine (value: terraform output state_bucket_name in terraform/bootstrap)."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$", var.platform_state_bucket))
    error_message = "platform_state_bucket must be a valid S3 bucket name. Run terraform apply in terraform/bootstrap to regenerate terraform.auto.tfvars."
  }
}

variable "managed_state_bucket" {
  description = "Name of an existing S3 bucket to store Terraform state for the code under WORK_DIRS (the workload managed by this pipeline). If empty, the bootstrap platform state bucket will be used with a separate prefix directory."
  type        = string
  default     = ""
}

variable "managed_state_key" {
  description = "S3 key (path) for the Terraform state file used by the managed workload (code under WORK_DIRS). Must include a directory prefix, e.g. 'pipeline/terraform.tfstate'."
  type        = string
  default     = "pipeline/terraform.tfstate"

  validation {
    condition     = can(regex("^[^/].*/.+\\.tfstate$", var.managed_state_key))
    error_message = "managed_state_key must include a directory prefix and end with .tfstate (e.g. 'pipeline/terraform.tfstate'). Leading slash is not allowed."
  }
}

variable "llm_model" {
  description = "The name or identifier of the LLM (Large Language Model) to be used"
  type        = string
}

variable "ai_temperature" {
  description = "The sampling temperature for the AI model. Must be between 0 and 2."
  type        = number

  validation {
    condition     = var.ai_temperature >= 0 && var.ai_temperature <= 2
    error_message = "AI temperature must be between 0 and 2."
  }
}

variable "ai_api_base_url" {
  description = "The API base URL for the AI service"
  type        = string
}

variable "private_subnet_ids" {
  description = "VPC Private Subnet IDs"
  type        = list(string)
}

variable "security_groups" {
  description = "Security Groups for Lambda-Git Connection"
  type        = list(string)
}

variable "job_token" {
  description = "Git Notes token used for GitLab integration"
  type        = string
}

variable "oidc_provider" {
  description = "OIDC identity provider domain (issuer). Used to construct IAM trust policy condition keys (e.g. <provider>:aud, <provider>:sub) and the OIDC provider URL. Use 'token.actions.githubusercontent.com' for GitHub or 'gitlab.com' for GitLab."
  type        = string
}

variable "run_tflint_analysis" {
  description = "Enable or disable the TFLint analysis stage. Default is false."
  type        = bool
  default     = false
}

variable "run_terraform_validate" {
  description = "Enable or disable the Terraform validate stage. Default is false."
  type        = bool
  default     = false
}

variable "run_checkov_analysis" {
  description = "Enable or disable the Checkov analysis stage. Default is false."
  type        = bool
  default     = false
}

variable "run_tfsec_analysis" {
  description = "Enable or disable the TFSec analysis stage. Default is false."
  type        = bool
  default     = false
}

variable "run_trivy_analysis" {
  description = "Enable or disable the Trivy analysis stage. Default is false."
  type        = bool
  default     = false
}

variable "run_terraform_plan" {
  description = "Enable or disable the Terraform plan stage. Default is false."
  type        = bool
  default     = false
}

variable "run_terraform_apply" {
  description = "Enable or disable the Terraform apply stage. Default is false."
  type        = bool
  default     = false
}

# ======================= Several instances in one repository (optional) =======================

variable "instance_id" {
  description = "Identifier of an additional BrainTF instance that shares the repository and the AWS account with other instances. Leave empty (default) for the primary instance, which is a regular single installation. When set, the ID becomes part of every resource name and of every pipeline variable name, and instance_scope and oidc_provider_arn are required. GitHub only. See docs/multiple_instances.md."
  type        = string
  default     = ""
  nullable    = false

  validation {
    condition     = var.instance_id == "" || can(regex("^[a-z0-9]([a-z0-9-]*[a-z0-9])?$", var.instance_id))
    error_message = "instance_id may contain lowercase letters, digits and hyphens only, and must start and end with a letter or digit."
  }

  validation {
    condition     = var.instance_id == "" || var.vcs_provider == "github"
    error_message = "instance_id is supported with vcs_provider = \"github\" only. Leave it empty for GitLab."
  }

  validation {
    condition     = var.instance_id == "" || var.instance_scope != ""
    error_message = "instance_scope is required when instance_id is set."
  }

  validation {
    condition     = var.instance_id != "" || var.instance_scope == ""
    error_message = "instance_scope must be empty for the primary instance (instance_id = \"\")."
  }

  validation {
    condition     = var.instance_id == "" || var.oidc_provider_arn != ""
    error_message = "oidc_provider_arn is required when instance_id is set: an additional instance reuses the IAM OIDC provider of the primary instance."
  }
}

variable "instance_scope" {
  description = "The pull requests an additional instance serves: \"base:<branch>\" for pull requests into the branch, or \"head:<branch>\" for pull requests from the branch. Required when instance_id is set and must be empty otherwise. The branch must not be main, which always belongs to the primary instance. See docs/multiple_instances.md."
  type        = string
  default     = ""
  nullable    = false

  validation {
    condition     = var.instance_scope == "" || can(regex("^(base|head):[A-Za-z0-9][A-Za-z0-9._/-]*$", var.instance_scope))
    error_message = "instance_scope must be \"base:<branch>\" or \"head:<branch>\". The branch name may contain letters, digits, '.', '_', '/' and '-', and must start with a letter or digit."
  }

  validation {
    condition     = !contains(["base:main", "head:main"], var.instance_scope)
    error_message = "instance_scope must not name the main branch: main always belongs to the primary instance."
  }
}

variable "oidc_provider_arn" {
  description = "ARN of an existing IAM OIDC identity provider for the issuer set in oidc_provider. Leave empty (default) to create the provider. An AWS account can hold only one provider per issuer: set this input for every additional instance (the value is the oidc_provider_arn output of the primary instance) and when the account already had the provider before BrainTF was installed. Do not set it for an instance that created the provider itself: Terraform would then delete the provider."
  type        = string
  default     = ""
  nullable    = false

  validation {
    condition     = var.oidc_provider_arn == "" || can(regex("^arn:aws[a-z-]*:iam::[0-9]{12}:oidc-provider/.+$", var.oidc_provider_arn))
    error_message = "oidc_provider_arn must be the ARN of an IAM OIDC provider, for example arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com."
  }

  validation {
    condition     = var.oidc_provider_arn == "" || endswith(var.oidc_provider_arn, ":oidc-provider/${var.oidc_provider}")
    error_message = "oidc_provider_arn must name the provider of the issuer set in oidc_provider (the ARN must end with \":oidc-provider/<oidc_provider>\")."
  }
}

variable "vcs_webhook_create" {
  description = "Whether to create the repository webhook that sends pull request (merge request) comments to the comment Lambda. Set it to false when the comments reach the Lambda in another way, for example when several instances share one repository and only one webhook may answer. Has no effect when ai_handler_create is false."
  type        = bool
  default     = true
  nullable    = false
}
