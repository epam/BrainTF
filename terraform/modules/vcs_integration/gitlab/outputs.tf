output "webhook_id" {
  description = "The ID of the created GitLab webhook"
  value       = length(gitlab_project_hook.webhook) > 0 ? gitlab_project_hook.webhook[0].id : null
}

output "variable_names" {
  description = "Names of the project variables that the module manages"
  value       = sort(keys(gitlab_project_variable.project_variables))
}
