output "webhook_id" {
  description = "The ID of the created GitHub webhook"
  value       = length(github_repository_webhook.webhook) > 0 ? github_repository_webhook.webhook[0].id : null
}

output "variable_names" {
  description = "Names of the repository variables that the module manages"
  value       = sort(keys(github_actions_variable.variables))
}

output "secret_names" {
  description = "Names of the repository secrets that the module manages"
  value       = sort(keys(github_actions_secret.secrets))
}
