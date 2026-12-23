# Tests for the webhook switch and the variable handling of modules/vcs_integration/github.
#
# Every run only plans, and the GitHub provider is mocked: no token and no network access are
# needed.
#
# Run the tests in a clean checkout or export: "terraform test" also reads terraform.tfvars and
# *.auto.tfvars of this directory, and values from those files would change the results.
#
#   cd terraform/main_module
#   terraform init -backend=false
#   terraform test

mock_provider "github" {}

variables {
  function_url   = "https://example.lambda-url.eu-central-1.on.aws/"
  webhook_secret = "not-a-real-secret"
  vcs_variables = [
    { key = "RUN_TERRAFORM_PLAN__STAGING", value = "true", masked = false },
    { key = "BRAINTF_SCOPE__STAGING", value = "base:staging", masked = false },
    { key = "JOB_TOKEN__STAGING", value = "not-a-real-token", masked = true },
  ]
}

run "github_webhook_is_created_by_default" {
  command = plan

  module {
    source = "../modules/vcs_integration/github"
  }

  variables {
    vcs_project_path  = "example-org/my-repo"
    ai_handler_create = true
  }

  assert {
    condition     = length(github_repository_webhook.webhook) == 1
    error_message = "The webhook must be created by default."
  }

  assert {
    condition     = github_repository_webhook.webhook[0].repository == "my-repo" && github_repository_webhook.webhook[0].events == toset(["issue_comment"])
    error_message = "The webhook must not change."
  }
}

run "github_webhook_switch" {
  command = plan

  module {
    source = "../modules/vcs_integration/github"
  }

  variables {
    vcs_project_path  = "example-org/my-repo"
    ai_handler_create = true
    webhook_create    = false
  }

  assert {
    condition     = length(github_repository_webhook.webhook) == 0
    error_message = "No webhook may be created when webhook_create is false."
  }

  assert {
    condition     = output.webhook_id == null
    error_message = "webhook_id must be null without a webhook."
  }
}

run "github_no_webhook_without_ai_handler" {
  command = plan

  module {
    source = "../modules/vcs_integration/github"
  }

  variables {
    vcs_project_path  = "example-org/my-repo"
    ai_handler_create = false
    webhook_create    = true
  }

  assert {
    condition     = length(github_repository_webhook.webhook) == 0
    error_message = "No webhook may be created when ai_handler_create is false."
  }
}

run "github_variables_and_secrets_keep_the_given_names" {
  command = plan

  module {
    source = "../modules/vcs_integration/github"
  }

  variables {
    vcs_project_path  = "example-org/my-repo"
    ai_handler_create = true
    webhook_create    = false
  }

  assert {
    condition     = sort(keys(github_actions_variable.variables)) == tolist(["BRAINTF_SCOPE__STAGING", "RUN_TERRAFORM_PLAN__STAGING"])
    error_message = "Every variable that is not masked must become a repository variable under its own name."
  }

  assert {
    condition     = github_actions_variable.variables["BRAINTF_SCOPE__STAGING"].variable_name == "BRAINTF_SCOPE__STAGING" && github_actions_variable.variables["BRAINTF_SCOPE__STAGING"].value == "base:staging"
    error_message = "Unexpected name or value of a repository variable."
  }

  assert {
    condition     = length(github_actions_secret.secrets) == 1 && github_actions_secret.secrets["JOB_TOKEN__STAGING"].secret_name == "JOB_TOKEN__STAGING"
    error_message = "Every masked variable must become a repository secret under its own name."
  }
}
