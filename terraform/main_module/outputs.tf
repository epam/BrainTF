output "instance_id" {
  description = "Identifier of this BrainTF instance. Empty for the primary instance"
  value       = var.instance_id
}

output "instance_name" {
  description = "Name used in the resource names of this instance: vcs_repo_name for the primary instance, <vcs_repo_name>-<instance_id> for an additional instance"
  value       = local.instance_name

  # AWS limits for the names that contain the instance ID. They are checked from the real values,
  # so that an ID that is too long fails the plan with a clear message. The checks live here
  # because a variable validation cannot use values that are derived from the variable itself.
  precondition {
    condition     = local.is_primary || !var.ai_handler_create || length(local.artifacts_bucket) <= 63
    error_message = "instance_id is too long: the artifacts bucket name \"${local.artifacts_bucket}\" would have ${length(local.artifacts_bucket)} characters, S3 allows 63."
  }

  precondition {
    condition     = local.is_primary || !var.ai_handler_create || alltrue([for name in local.iam_role_names : length(name) <= 64])
    error_message = "instance_id is too long: an IAM role name would have more than 64 characters (${join(", ", [for name in local.iam_role_names : "${name}: ${length(name)}"])})."
  }

  precondition {
    condition     = local.is_primary || !var.ai_handler_create || alltrue([for name in local.lambda_function_names : length(name) <= 64])
    error_message = "instance_id is too long: a Lambda function name would have more than 64 characters (${join(", ", [for name in local.lambda_function_names : "${name}: ${length(name)}"])})."
  }
}

output "pipeline_variable_suffix" {
  description = "Suffix of the pipeline variable and secret names of this instance. Empty for the primary instance"
  value       = local.pipeline_variable_suffix
}

output "artifacts_bucket_name" {
  description = "Name of the S3 bucket for logs and corrected files. Null when ai_handler_create is false"
  value       = try(module.artifacts_bucket[0].artifacts_bucket_name, null)
}

output "comment_lambda_function_name" {
  description = "Name of the Lambda function that processes pull request (merge request) comments. Null when ai_handler_create is false"
  value       = try(module.ai_lambda[0].comment_lambda_function_name, null)
}

output "comment_lambda_function_url" {
  description = "Function URL of the comment Lambda, the target of the repository webhook. Null when ai_handler_create is false"
  value       = try(module.ai_lambda[0].function_url, null)
}

output "tf_errors_lambda_function_name" {
  description = "Name of the Lambda function that handles Terraform errors. Null when ai_handler_create is false"
  value       = try(module.ai_lambda[0].tf_errors_lambda_function_name, null)
}

output "lambda_exec_role_arn" {
  description = "ARN of the execution role of the Lambda functions. Null when ai_handler_create is false"
  value       = try(module.iam[0].lambda_exec_role_arn, null)
}

output "oidc_role_arn" {
  description = "ARN of the IAM role assumed by the pipeline. Null when ai_handler_create is false"
  value       = try(module.oidc[0].oidc_role_arn, null)
}

output "oidc_provider_arn" {
  description = "ARN of the IAM OIDC provider trusted by the pipeline role. Pass it as oidc_provider_arn to additional instances. Null when ai_handler_create is false"
  value       = try(module.oidc[0].oidc_provider_arn, null)
}

output "dynamodb_table_name" {
  description = "Name of the DynamoDB table with the chat history. Null when ai_handler_create is false"
  value       = var.ai_handler_create ? local.ai_dynamodb_table_name : null
}

output "ssm_parameter_prefix" {
  description = "Path prefix of the SSM parameters of this instance (webhook_secret, ai_token, vcs_token). Null when ai_handler_create is false"
  value       = var.ai_handler_create ? "/${local.instance_name}" : null
}
