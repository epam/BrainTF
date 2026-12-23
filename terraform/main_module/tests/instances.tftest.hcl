# Tests for the optional multi-instance inputs (instance_id, instance_scope, oidc_provider_arn,
# vcs_webhook_create).
#
# Every run only plans, and every provider is mocked: no AWS account, no VCS token and no
# network access are needed.
#
# Run the tests in a clean checkout or export: "terraform test" also reads terraform.tfvars and
# *.auto.tfvars of this directory, and values from those files would change the results.
#
#   cd terraform/main_module
#   terraform init -backend=false
#   terraform test
#
# Checked with Terraform 1.14.8 and 1.15.8. Terraform 1.11.0 validates these files but cannot run
# the tests of this file: its mocked AWS provider returns a value for the write-only attribute of
# the SSM parameters ("Provider produced invalid plan").
#
# instance_id, instance_scope, oidc_provider_arn and vcs_webhook_create are not set in the
# "variables" block below on purpose: their defaults are part of what the first runs check.

mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "111122223333"
    }
  }

  mock_data "aws_kms_alias" {
    defaults = {
      arn            = "arn:aws:kms:eu-central-1:111122223333:alias/kms_key_MyRepo_eu-central-1"
      target_key_arn = "arn:aws:kms:eu-central-1:111122223333:key/11111111-2222-3333-4444-555555555555"
    }
  }

  mock_data "aws_iam_policy_document" {
    defaults = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }
}

mock_provider "github" {}

mock_provider "gitlab" {}

# The scripts behind the "external" data sources are not run by the tests: the certificate
# thumbprint lookup of modules/oidc needs network access, the package preparation of the Lambda
# module needs Python. An override must name the module instance ([0]), otherwise it is ignored.
override_data {
  target          = module.oidc[0].data.external.get_thumbprint
  override_during = plan
  values = {
    result = {
      thumbprint = "0000000000000000000000000000000000000000"
    }
  }
}

override_data {
  target          = module.ai_lambda[0].module.ai_lambda_vcs[0].data.external.archive_prepare
  override_during = plan
  values = {
    result = {
      filename            = "builds/example.zip"
      build_plan          = "{}"
      build_plan_filename = "builds/example.plan.json"
      timestamp           = "0"
      was_missing         = "false"
    }
  }
}

override_data {
  target          = module.ai_lambda[0].module.process_comment_lambda_vcs[0].data.external.archive_prepare
  override_during = plan
  values = {
    result = {
      filename            = "builds/example.zip"
      build_plan          = "{}"
      build_plan_filename = "builds/example.plan.json"
      timestamp           = "0"
      was_missing         = "false"
    }
  }
}

variables {
  # Values a manual installation gets from terraform/bootstrap
  environment           = "Test"
  team                  = "Platform"
  deployed_by           = "Terraform"
  owner_mail            = "owner@example.com"
  vcs_repo_name         = "MyRepo"
  region                = "eu-central-1"
  platform_state_bucket = "example-state-bucket"

  # terraform.tfvars
  vcs_provider            = "github"
  vcs_hostname            = "github.com"
  vcs_project_path        = "example-org/my-repo"
  oidc_provider           = "token.actions.githubusercontent.com"
  ai_handler_create       = true
  artifacts_bucket_prefix = "ai-handler-artifacts-bucket"
  ai_api_base_url         = "https://ai.example.com/v1"
  llm_model               = "example-model"
  ai_temperature          = 0.1
  private_subnet_ids      = ["subnet-00000000000000001"]
  security_groups         = ["sg-00000000000000001"]

  # Not real credentials
  vcs_token = "not-a-real-token"
  ai_token  = "not-a-real-token"
  job_token = "not-a-real-token"

  # Defaults of the remaining inputs, repeated so that no other source can change them
  artifacts_path           = "artifacts"
  artifacts_retention_days = 3
  log_level                = "INFO"
  rag_enable               = false
  managed_state_bucket     = ""
  managed_state_key        = "pipeline/terraform.tfstate"
  run_tflint_analysis      = false
  run_terraform_validate   = false
  run_checkov_analysis     = false
  run_tfsec_analysis       = false
  run_trivy_analysis       = false
  run_terraform_plan       = false
  run_terraform_apply      = false
}

# ----------------------------------------------------------------------------------------------
# Primary instance (instance_id = ""): nothing may differ from a regular single installation
# ----------------------------------------------------------------------------------------------

run "primary_instance_keeps_all_names" {
  command = plan

  assert {
    condition     = output.instance_id == "" && output.instance_name == "MyRepo" && output.pipeline_variable_suffix == ""
    error_message = "The primary instance must be named after vcs_repo_name and must not use a variable suffix."
  }

  assert {
    condition     = local.artifacts_bucket == "ai-handler-artifacts-bucket-myrepo-eu-central-1"
    error_message = "Unexpected artifacts bucket name: ${local.artifacts_bucket}"
  }

  assert {
    condition     = local.oidc_role_name == "MyRepo-oidc-github-eu-central-1-role" && local.oidc_policy_name == "MyRepo-oidc-github-eu-central-1-policy"
    error_message = "Unexpected pipeline role or policy name: ${local.oidc_role_name}, ${local.oidc_policy_name}"
  }

  assert {
    condition     = output.comment_lambda_function_name == "AI_Handler_Comment_MyRepo" && output.tf_errors_lambda_function_name == "AI_Handler_TF_Errors_MyRepo"
    error_message = "Unexpected Lambda function names."
  }

  assert {
    condition     = local.iam_role_names[1] == "Terraform-AI-Handler-Role-MyRepo-eu-central-1"
    error_message = "Unexpected Lambda execution role name: ${local.iam_role_names[1]}"
  }

  assert {
    condition     = output.dynamodb_table_name == "ai-chat-history-MyRepo-eu-central-1"
    error_message = "Unexpected DynamoDB table name."
  }

  assert {
    condition = (
      output.ssm_parameter_prefix == "/MyRepo" &&
      local.webhook_secret_name == "/MyRepo/webhook_secret" &&
      local.ai_api_token_name == "/MyRepo/ai_token" &&
      local.vcs_token_name == "/MyRepo/vcs_token"
    )
    error_message = "Unexpected SSM parameter names."
  }

  assert {
    condition = local.sub_values == tolist([
      "repo:example-org/my-repo:ref:refs/heads/main",
      "repo:example-org/my-repo:pull_request",
      "repo:example-org@*/my-repo@*:ref:refs/heads/main",
      "repo:example-org@*/my-repo@*:pull_request",
    ])
    error_message = "The primary instance must trust pushes to main and pull requests, in both subject forms."
  }

  assert {
    condition     = strcontains(local.terraform_backend_params, "-backend-config=key=pipeline/terraform.tfstate ")
    error_message = "The primary instance must keep managed_state_key as it is."
  }

  assert {
    condition     = local.lambda_layer_name == "layer-myrepo-eu-central-1"
    error_message = "Unexpected Lambda layer name: ${local.lambda_layer_name}"
  }

  # The names used for the length checks must be the names the modules really use.
  assert {
    condition     = local.lambda_function_names[0] == output.comment_lambda_function_name && local.lambda_function_names[1] == output.tf_errors_lambda_function_name
    error_message = "local.lambda_function_names no longer matches the function names of modules/lambdas."
  }

  # What the modules receive from the root module, read from their outputs.
  assert {
    condition = (
      module.ai_lambda[0].layer_name == "layer-myrepo-eu-central-1" &&
      module.iam[0].lambda_exec_role_name == "Terraform-AI-Handler-Role-MyRepo-eu-central-1" &&
      module.iam[0].lambda_exec_role_name == local.iam_role_names[1] &&
      module.oidc[0].managed_state_prefix == "pipeline"
    )
    error_message = "A module of the primary instance received a changed layer name, role name or state directory."
  }

  assert {
    condition     = length(local.instance_tags) == 0
    error_message = "The primary instance must not add a tag to the default tags."
  }
}

run "primary_instance_writes_unsuffixed_variables_and_no_marker" {
  command = plan

  assert {
    condition = [for variable in local.vcs_variables_scoped : variable.key] == [
      "ARTIFACTS_BUCKET",
      "OIDC_ROLE_ARN",
      "OIDC_AUDIENCE",
      "VCS_PROVIDER",
      "AWS_REGION",
      "VCS_API_ENDPOINT",
      "JOB_TOKEN",
      "AI_HANDLER_CREATE",
      "RUN_TFLINT_ANALYSIS",
      "RUN_TERRAFORM_VALIDATE",
      "RUN_CHECKOV_ANALYSIS",
      "RUN_TFSEC_ANALYSIS",
      "RUN_TRIVY_ANALYSIS",
      "RUN_TERRAFORM_PLAN",
      "RUN_TERRAFORM_APPLY",
      "TERRAFORM_BACKEND_PARAMS",
    ]
    error_message = "The primary instance must write the 15 variables and the JOB_TOKEN secret under their plain names, and no scope marker."
  }

  assert {
    condition     = [for variable in local.vcs_variables_scoped : variable.key if variable.masked] == ["JOB_TOKEN"]
    error_message = "JOB_TOKEN must be the only secret."
  }

  # The names that reach the module which writes them to the repository.
  assert {
    condition = (
      module.vcs_integration_github[0].variable_names == sort([for variable in local.vcs_variables_scoped : variable.key if !variable.masked]) &&
      length(module.vcs_integration_github[0].variable_names) == 15 &&
      module.vcs_integration_github[0].secret_names == tolist(["JOB_TOKEN"])
    )
    error_message = "The primary instance must hand the 15 plain variable names and the JOB_TOKEN secret to the VCS module."
  }
}

# The ID of a webhook is known only after an apply. The fixed value lets a plan show whether the
# webhook is planned: the module output is null only when there is none.
run "webhook_is_created_by_default" {
  command = plan

  override_resource {
    target          = module.vcs_integration_github[0].github_repository_webhook.webhook[0]
    override_during = plan
    values = {
      id = "1"
    }
  }

  assert {
    condition     = var.vcs_webhook_create == true
    error_message = "vcs_webhook_create must default to true."
  }

  assert {
    condition     = module.vcs_integration_github[0].webhook_id != null
    error_message = "An installation that does not set vcs_webhook_create must keep its webhook."
  }
}

run "webhook_switch_removes_the_webhook" {
  command = plan

  variables {
    vcs_webhook_create = false
  }

  override_resource {
    target          = module.vcs_integration_github[0].github_repository_webhook.webhook[0]
    override_during = plan
    values = {
      id = "1"
    }
  }

  assert {
    condition     = module.vcs_integration_github[0].webhook_id == null
    error_message = "No webhook may be planned when vcs_webhook_create is false."
  }
}

run "primary_instance_without_ai_handler" {
  command = plan

  variables {
    ai_handler_create = false
  }

  assert {
    condition = (
      output.artifacts_bucket_name == null &&
      output.comment_lambda_function_name == null &&
      output.comment_lambda_function_url == null &&
      output.tf_errors_lambda_function_name == null &&
      output.lambda_exec_role_arn == null &&
      output.oidc_role_arn == null &&
      output.oidc_provider_arn == null &&
      output.dynamodb_table_name == null &&
      output.ssm_parameter_prefix == null
    )
    error_message = "Outputs of resources that are not created must be null."
  }

  assert {
    condition     = length(local.vcs_variables_scoped) == 11
    error_message = "Without the AI handler 10 variables and the JOB_TOKEN secret are written."
  }
}

# ----------------------------------------------------------------------------------------------
# Additional instance: every name carries the instance ID
# ----------------------------------------------------------------------------------------------

run "additional_instance_names" {
  command = plan

  variables {
    instance_id        = "staging"
    instance_scope     = "base:staging"
    oidc_provider_arn  = "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com"
    vcs_webhook_create = false
  }

  assert {
    condition     = output.instance_id == "staging" && output.instance_name == "MyRepo-staging" && output.pipeline_variable_suffix == "__STAGING"
    error_message = "Unexpected instance name or variable suffix."
  }

  assert {
    condition     = local.artifacts_bucket == "ai-handler-artifacts-bucket-myrepo-staging-eu-central-1"
    error_message = "Unexpected artifacts bucket name: ${local.artifacts_bucket}"
  }

  assert {
    condition     = local.oidc_role_name == "MyRepo-staging-oidc-github-eu-central-1-role" && local.oidc_policy_name == "MyRepo-staging-oidc-github-eu-central-1-policy"
    error_message = "Unexpected pipeline role or policy name: ${local.oidc_role_name}, ${local.oidc_policy_name}"
  }

  assert {
    condition     = output.comment_lambda_function_name == "AI_Handler_Comment_MyRepo-staging" && output.tf_errors_lambda_function_name == "AI_Handler_TF_Errors_MyRepo-staging"
    error_message = "Unexpected Lambda function names."
  }

  assert {
    condition     = local.lambda_function_names[0] == output.comment_lambda_function_name && local.lambda_function_names[1] == output.tf_errors_lambda_function_name
    error_message = "local.lambda_function_names no longer matches the function names of modules/lambdas."
  }

  assert {
    condition     = local.lambda_layer_name == "layer-myrepo-staging-eu-central-1"
    error_message = "Unexpected Lambda layer name: ${local.lambda_layer_name}"
  }

  # The provider is mocked here, so the default tags themselves cannot be read: that versions.tf
  # merges this local into them shows only in the tags_all of a real plan.
  assert {
    condition     = length(local.instance_tags) == 1 && local.instance_tags["Instance"] == "staging"
    error_message = "An additional instance must add the Instance tag, and only that tag, to the default tags."
  }

  assert {
    condition     = local.iam_role_names[1] == "Terraform-AI-Handler-Role-MyRepo-staging-eu-central-1"
    error_message = "Unexpected Lambda execution role name: ${local.iam_role_names[1]}"
  }

  # What the modules receive from the root module, read from their outputs.
  assert {
    condition     = module.iam[0].lambda_exec_role_name == "Terraform-AI-Handler-Role-MyRepo-staging-eu-central-1"
    error_message = "The module iam must be called with the instance name: ${module.iam[0].lambda_exec_role_name}"
  }

  assert {
    condition     = module.ai_lambda[0].layer_name == "layer-myrepo-staging-eu-central-1"
    error_message = "The module lambdas must be called with the layer name of the instance: ${module.ai_lambda[0].layer_name}"
  }

  assert {
    condition     = output.dynamodb_table_name == "ai-chat-history-MyRepo-staging-eu-central-1"
    error_message = "Unexpected DynamoDB table name."
  }

  assert {
    condition = (
      output.ssm_parameter_prefix == "/MyRepo-staging" &&
      local.webhook_secret_name == "/MyRepo-staging/webhook_secret" &&
      local.ai_api_token_name == "/MyRepo-staging/ai_token" &&
      local.vcs_token_name == "/MyRepo-staging/vcs_token"
    )
    error_message = "Unexpected SSM parameter names."
  }

  # The existing provider is used: the module returns the ARN that was passed in.
  assert {
    condition     = output.oidc_provider_arn == "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com"
    error_message = "An additional instance must reuse the given IAM OIDC provider."
  }

  assert {
    condition     = module.vcs_integration_github[0].webhook_id == null
    error_message = "No webhook may be planned when vcs_webhook_create is false."
  }
}

run "additional_instance_variables_marker_and_secret" {
  command = plan

  variables {
    instance_id       = "staging"
    instance_scope    = "base:staging"
    oidc_provider_arn = "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com"
  }

  assert {
    condition = [for variable in local.vcs_variables_scoped : variable.key] == [
      "ARTIFACTS_BUCKET__STAGING",
      "OIDC_ROLE_ARN__STAGING",
      "OIDC_AUDIENCE__STAGING",
      "VCS_PROVIDER__STAGING",
      "AWS_REGION__STAGING",
      "VCS_API_ENDPOINT__STAGING",
      "JOB_TOKEN__STAGING",
      "AI_HANDLER_CREATE__STAGING",
      "RUN_TFLINT_ANALYSIS__STAGING",
      "RUN_TERRAFORM_VALIDATE__STAGING",
      "RUN_CHECKOV_ANALYSIS__STAGING",
      "RUN_TFSEC_ANALYSIS__STAGING",
      "RUN_TRIVY_ANALYSIS__STAGING",
      "RUN_TERRAFORM_PLAN__STAGING",
      "RUN_TERRAFORM_APPLY__STAGING",
      "TERRAFORM_BACKEND_PARAMS__STAGING",
      "BRAINTF_SCOPE__STAGING",
    ]
    error_message = "An additional instance must write every name with its suffix, plus the scope marker, and no plain name."
  }

  assert {
    condition     = [for variable in local.vcs_variables_scoped : variable.key if variable.masked] == ["JOB_TOKEN__STAGING"]
    error_message = "JOB_TOKEN__STAGING must be the only secret."
  }

  # The names that reach the module which writes them to the repository: no plain name among them.
  assert {
    condition = (
      module.vcs_integration_github[0].variable_names == sort([for variable in local.vcs_variables_scoped : variable.key if !variable.masked]) &&
      length(module.vcs_integration_github[0].variable_names) == 16 &&
      alltrue([for name in module.vcs_integration_github[0].variable_names : endswith(name, "__STAGING")]) &&
      module.vcs_integration_github[0].secret_names == tolist(["JOB_TOKEN__STAGING"])
    )
    error_message = "An additional instance must hand only suffixed names to the VCS module: 16 variables and the JOB_TOKEN__STAGING secret."
  }

  assert {
    condition     = [for variable in local.vcs_variables_scoped : variable.value if variable.key == "BRAINTF_SCOPE__STAGING"] == ["base:staging"]
    error_message = "The scope marker must hold instance_scope."
  }

  assert {
    condition     = [for variable in local.vcs_variables_scoped : variable.value if variable.key == "ARTIFACTS_BUCKET__STAGING"] == ["ai-handler-artifacts-bucket-myrepo-staging-eu-central-1/logs"]
    error_message = "ARTIFACTS_BUCKET must point at the bucket of the instance."
  }
}

run "additional_instance_trust_and_state_key" {
  command = plan

  variables {
    instance_id       = "staging"
    instance_scope    = "base:staging"
    oidc_provider_arn = "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com"
  }

  assert {
    condition = local.sub_values == tolist([
      "repo:example-org/my-repo:ref:refs/heads/staging",
      "repo:example-org/my-repo:pull_request",
      "repo:example-org@*/my-repo@*:ref:refs/heads/staging",
      "repo:example-org@*/my-repo@*:pull_request",
    ])
    error_message = "An additional instance must trust its scope branch and pull requests, and not main."
  }

  assert {
    condition     = local.managed_state_key == "pipeline-staging/terraform.tfstate"
    error_message = "Unexpected state key of the managed workload: ${local.managed_state_key}"
  }

  assert {
    condition     = strcontains(local.terraform_backend_params, "-backend-config=key=pipeline-staging/terraform.tfstate ")
    error_message = "TERRAFORM_BACKEND_PARAMS must use the state key of the instance."
  }

  # The directory that the pipeline role of the instance gets access to.
  assert {
    condition     = module.oidc[0].managed_state_prefix == "pipeline-staging"
    error_message = "The pipeline role of an additional instance must get the state directory of the instance: ${module.oidc[0].managed_state_prefix}"
  }
}

run "additional_instance_with_head_scope_and_nested_state_key" {
  command = plan

  variables {
    instance_id       = "feature-1"
    instance_scope    = "head:feature/JIRA-1_new.thing"
    oidc_provider_arn = "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com"
    managed_state_key = "workloads/network/terraform.tfstate"
  }

  assert {
    condition     = output.instance_name == "MyRepo-feature-1" && output.pipeline_variable_suffix == "__FEATURE_1"
    error_message = "Hyphens of instance_id must become underscores in the variable suffix."
  }

  assert {
    condition     = local.sub_values[0] == "repo:example-org/my-repo:ref:refs/heads/feature/JIRA-1_new.thing"
    error_message = "The trusted branch must be the branch of instance_scope."
  }

  assert {
    condition     = local.managed_state_key == "workloads/network-feature-1/terraform.tfstate"
    error_message = "Unexpected state key of the managed workload: ${local.managed_state_key}"
  }

  assert {
    condition     = [for variable in local.vcs_variables_scoped : variable.value if variable.key == "BRAINTF_SCOPE__FEATURE_1"] == ["head:feature/JIRA-1_new.thing"]
    error_message = "The scope marker must hold instance_scope."
  }
}

# The state key is split as text at its last slash and is never cleaned like a file path.
run "additional_instance_state_key_is_split_as_text" {
  command = plan

  variables {
    instance_id       = "s1"
    instance_scope    = "base:staging"
    oidc_provider_arn = "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com"
    managed_state_key = "./a/../b/terraform.tfstate"
  }

  assert {
    condition     = local.managed_state_key == "./a/../b-s1/terraform.tfstate"
    error_message = "Unexpected state key of the managed workload: ${local.managed_state_key}"
  }
}

run "additional_instance_without_ai_handler" {
  command = plan

  variables {
    ai_handler_create = false
    instance_id       = "staging"
    instance_scope    = "base:staging"
    oidc_provider_arn = "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com"
  }

  assert {
    condition     = length(local.vcs_variables_scoped) == 12 && alltrue([for variable in local.vcs_variables_scoped : endswith(variable.key, "__STAGING")])
    error_message = "Without the AI handler an additional instance writes 10 variables, the secret and the marker, all with the suffix."
  }
}

# The longest instance_id that fits: the bucket name has exactly 63 characters.
run "instance_id_at_the_length_limit" {
  command = plan

  variables {
    instance_id       = "a23456789012345"
    instance_scope    = "base:staging"
    oidc_provider_arn = "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com"
  }

  assert {
    condition     = length(local.artifacts_bucket) == 63
    error_message = "Expected a bucket name of exactly 63 characters, got ${length(local.artifacts_bucket)}."
  }
}

# ----------------------------------------------------------------------------------------------
# GitLab: instances are not supported, the webhook switch is
# ----------------------------------------------------------------------------------------------

run "gitlab_primary_instance" {
  command = plan

  variables {
    vcs_provider       = "gitlab"
    vcs_hostname       = "gitlab.example.com"
    vcs_project_path   = "example-group/my-repo"
    oidc_provider      = "gitlab.example.com"
    vcs_webhook_create = false
  }

  assert {
    condition     = local.oidc_role_name == "MyRepo-oidc-gitlab-eu-central-1-role"
    error_message = "Unexpected pipeline role name: ${local.oidc_role_name}"
  }

  assert {
    condition     = local.sub_values == tolist(["project_path:example-group/my-repo:ref_type:branch:ref:*"])
    error_message = "The GitLab trust must not change."
  }

  assert {
    condition     = module.vcs_integration_gitlab[0].webhook_id == null
    error_message = "No webhook may be planned when vcs_webhook_create is false."
  }

  assert {
    condition = (
      module.vcs_integration_gitlab[0].variable_names == sort([for variable in local.vcs_variables_scoped : variable.key]) &&
      length(module.vcs_integration_gitlab[0].variable_names) == 16 &&
      !anytrue([for name in module.vcs_integration_gitlab[0].variable_names : strcontains(name, "__")])
    )
    error_message = "The GitLab installation must hand the 16 plain names to the VCS module."
  }
}

# ----------------------------------------------------------------------------------------------
# Validation: every rule rejects what it should
# ----------------------------------------------------------------------------------------------

run "rejects_instance_id_with_upper_case" {
  command = plan

  variables {
    instance_id       = "Staging"
    instance_scope    = "base:staging"
    oidc_provider_arn = "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com"
  }

  expect_failures = [var.instance_id]
}

run "rejects_instance_id_with_underscore" {
  command = plan

  variables {
    instance_id       = "my_instance"
    instance_scope    = "base:staging"
    oidc_provider_arn = "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com"
  }

  expect_failures = [var.instance_id]
}

run "rejects_instance_id_with_leading_hyphen" {
  command = plan

  variables {
    instance_id       = "-staging"
    instance_scope    = "base:staging"
    oidc_provider_arn = "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com"
  }

  expect_failures = [var.instance_id]
}

run "rejects_instance_id_with_trailing_hyphen" {
  command = plan

  variables {
    instance_id       = "staging-"
    instance_scope    = "base:staging"
    oidc_provider_arn = "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com"
  }

  expect_failures = [var.instance_id]
}

run "rejects_instance_id_with_gitlab" {
  command = plan

  variables {
    vcs_provider      = "gitlab"
    vcs_hostname      = "gitlab.example.com"
    vcs_project_path  = "example-group/my-repo"
    oidc_provider     = "gitlab.example.com"
    instance_id       = "staging"
    instance_scope    = "base:staging"
    oidc_provider_arn = "arn:aws:iam::111122223333:oidc-provider/gitlab.example.com"
  }

  expect_failures = [var.instance_id]
}

run "rejects_instance_id_without_scope" {
  command = plan

  variables {
    instance_id       = "staging"
    oidc_provider_arn = "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com"
  }

  expect_failures = [var.instance_id]
}

run "rejects_instance_id_without_oidc_provider_arn" {
  command = plan

  variables {
    instance_id    = "staging"
    instance_scope = "base:staging"
  }

  expect_failures = [var.instance_id]
}

run "rejects_scope_for_the_primary_instance" {
  command = plan

  variables {
    instance_scope = "base:staging"
  }

  expect_failures = [var.instance_id]
}

run "rejects_scope_without_prefix" {
  command = plan

  variables {
    instance_id       = "staging"
    instance_scope    = "staging"
    oidc_provider_arn = "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com"
  }

  expect_failures = [var.instance_scope]
}

run "rejects_scope_with_unknown_prefix" {
  command = plan

  variables {
    instance_id       = "staging"
    instance_scope    = "target:staging"
    oidc_provider_arn = "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com"
  }

  expect_failures = [var.instance_scope]
}

run "rejects_scope_with_wildcard" {
  command = plan

  variables {
    instance_id       = "staging"
    instance_scope    = "head:feature/*"
    oidc_provider_arn = "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com"
  }

  expect_failures = [var.instance_scope]
}

run "rejects_scope_with_empty_branch" {
  command = plan

  variables {
    instance_id       = "staging"
    instance_scope    = "base:"
    oidc_provider_arn = "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com"
  }

  expect_failures = [var.instance_scope]
}

run "rejects_scope_base_main" {
  command = plan

  variables {
    instance_id       = "staging"
    instance_scope    = "base:main"
    oidc_provider_arn = "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com"
  }

  expect_failures = [var.instance_scope]
}

run "rejects_scope_head_main" {
  command = plan

  variables {
    instance_id       = "staging"
    instance_scope    = "head:main"
    oidc_provider_arn = "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com"
  }

  expect_failures = [var.instance_scope]
}

run "rejects_oidc_provider_arn_that_is_not_a_provider_arn" {
  command = plan

  variables {
    oidc_provider_arn = "arn:aws:iam::111122223333:role/token.actions.githubusercontent.com"
  }

  expect_failures = [var.oidc_provider_arn]
}

run "rejects_oidc_provider_arn_of_another_issuer" {
  command = plan

  variables {
    oidc_provider_arn = "arn:aws:iam::111122223333:oidc-provider/gitlab.com"
  }

  expect_failures = [var.oidc_provider_arn]
}

# The AWS provider checks some of these lengths itself and would fail the run with its own error.
# The modules that create the named resources are therefore replaced in the next two runs, so
# that only the checks of this module remain.

# One character more than in "instance_id_at_the_length_limit": the bucket name would have 64 characters.
run "rejects_instance_id_that_makes_the_bucket_name_too_long" {
  command = plan

  variables {
    instance_id       = "a234567890123456"
    instance_scope    = "base:staging"
    oidc_provider_arn = "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com"
  }

  override_module {
    target = module.artifacts_bucket[0]
    outputs = {
      artifacts_bucket_name = "replaced-by-the-test"
      artifacts_bucket_arn  = "arn:aws:s3:::replaced-by-the-test"
    }
  }

  override_module {
    target = module.ai_lambda[0]
    outputs = {
      function_url                   = "https://replaced-by-the-test.example.com/"
      comment_lambda_function_name   = "replaced-by-the-test"
      tf_errors_lambda_function_name = "replaced-by-the-test"
    }
  }

  expect_failures = [output.instance_name]
}

# With a short bucket prefix the IAM role name is the first name to reach its limit:
# "Terraform-AI-Handler-Role-MyRepo-<19 characters>-eu-central-1" has 65 characters.
run "rejects_instance_id_that_makes_a_role_name_too_long" {
  command = plan

  variables {
    artifacts_bucket_prefix = "a"
    instance_id             = "a234567890123456789"
    instance_scope          = "base:staging"
    oidc_provider_arn       = "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com"
  }

  override_module {
    target = module.iam[0]
    outputs = {
      lambda_exec_role_arn = "arn:aws:iam::111122223333:role/replaced-by-the-test"
    }
  }

  expect_failures = [output.instance_name]
}

# One character less: every name fits.
run "accepts_instance_id_at_the_role_name_limit" {
  command = plan

  variables {
    artifacts_bucket_prefix = "a"
    instance_id             = "a23456789012345678"
    instance_scope          = "base:staging"
    oidc_provider_arn       = "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com"
  }

  assert {
    condition     = length(local.iam_role_names[1]) == 64
    error_message = "Expected a role name of exactly 64 characters, got ${length(local.iam_role_names[1])}."
  }
}

# The same ID is accepted when no AWS resource is created.
run "accepts_long_instance_id_without_ai_handler" {
  command = plan

  variables {
    ai_handler_create = false
    instance_id       = "a234567890123456"
    instance_scope    = "base:staging"
    oidc_provider_arn = "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com"
  }

  assert {
    condition     = output.instance_name == "MyRepo-a234567890123456"
    error_message = "The length limits apply only when the AWS resources are created."
  }
}
