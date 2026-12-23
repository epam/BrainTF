output "oidc_role_arn" {
  description = "The oidc role arn"
  value       = aws_iam_role.vcs_oidc_role.arn
}

output "oidc_provider_arn" {
  description = "ARN of the IAM OIDC provider trusted by the role: the provider created by the module, or the one passed in"
  value       = local.oidc_provider_arn
}

output "managed_state_prefix" {
  description = "Directory of the state bucket in which the pipeline role can read and write objects"
  value       = local.managed_state_prefix
}
