output "function_url" {
  description = "Lambda function to be triggered if PR Comment is updated"
  value       = aws_lambda_function_url.webhook_url_vcs[0].function_url
}

output "comment_lambda_function_name" {
  description = "Name of the Lambda function that processes PR/MR comments"
  value       = try(module.process_comment_lambda_vcs[0].lambda_function_name, null)
}

output "tf_errors_lambda_function_name" {
  description = "Name of the Lambda function that handles Terraform errors"
  value       = try(module.ai_lambda_vcs[0].lambda_function_name, null)
}

output "layer_name" {
  description = "Name of the Lambda layer"
  value       = try(aws_lambda_layer_version.layer[0].layer_name, null)
}
