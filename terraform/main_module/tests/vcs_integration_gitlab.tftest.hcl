# Tests for the webhook switch and the variable handling of modules/vcs_integration/gitlab.
#
# Every run only plans, and the GitLab provider is mocked: no token and no network access are
# needed.
#
# Run the tests in a clean checkout or export: "terraform test" also reads terraform.tfvars and
# *.auto.tfvars of this directory, and values from those files would change the results.
#
#   cd terraform/main_module
#   terraform init -backend=false
#   terraform test

mock_provider "gitlab" {}

variables {
  function_url   = "https://example.lambda-url.eu-central-1.on.aws/"
  webhook_secret = "not-a-real-secret"
  vcs_variables = [
    { key = "RUN_TERRAFORM_PLAN__STAGING", value = "true", masked = false },
    { key = "BRAINTF_SCOPE__STAGING", value = "base:staging", masked = false },
    { key = "JOB_TOKEN__STAGING", value = "not-a-real-token", masked = true },
  ]
}

run "gitlab_webhook_is_created_by_default" {
  command = plan

  module {
    source = "../modules/vcs_integration/gitlab"
  }

  variables {
    vcs_project_path  = "example-group/my-repo"
    ai_handler_create = true
  }

  assert {
    condition     = length(gitlab_project_hook.webhook) == 1
    error_message = "The webhook must be created by default."
  }

  assert {
    condition     = gitlab_project_hook.webhook[0].note_events == true
    error_message = "The webhook must not change."
  }
}

run "gitlab_webhook_switch" {
  command = plan

  module {
    source = "../modules/vcs_integration/gitlab"
  }

  variables {
    vcs_project_path  = "example-group/my-repo"
    ai_handler_create = true
    webhook_create    = false
  }

  assert {
    condition     = length(gitlab_project_hook.webhook) == 0
    error_message = "No webhook may be created when webhook_create is false."
  }

  assert {
    condition     = output.webhook_id == null
    error_message = "webhook_id must be null without a webhook."
  }

  assert {
    condition     = length(gitlab_project_variable.project_variables) == 3
    error_message = "The project variables must not depend on the webhook switch."
  }
}
