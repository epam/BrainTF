# Tests for the pipeline role of modules/oidc: the OIDC provider switch and the trust policy.
#
# Every run only plans. The AWS provider is the real one, because it renders the policy documents
# itself; it gets dummy credentials, every remote check is switched off and its endpoints point
# at a closed local port. No AWS account and no network access are needed.
#
# Run the tests in a clean checkout or export: "terraform test" also reads terraform.tfvars and
# *.auto.tfvars of this directory, and values from those files would change the results.
#
#   cd terraform/main_module
#   terraform init -backend=false
#   terraform test

provider "aws" {
  region                      = "eu-central-1"
  access_key                  = "not-a-real-key"
  secret_key                  = "not-a-real-key"
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = true
  skip_region_validation      = true

  # Nothing may leave the machine, even by mistake
  endpoints {
    iam = "http://127.0.0.1:1"
    sts = "http://127.0.0.1:1"
  }
}

variables {
  vcs_provider         = "github"
  oidc_role_name       = "MyRepo-oidc-github-eu-central-1-role"
  oidc_policy_name     = "MyRepo-oidc-github-eu-central-1-policy"
  oidc_provider        = "token.actions.githubusercontent.com"
  artifacts_bucket     = "example-artifacts-bucket"
  managed_state_bucket = "example-state-bucket"
  managed_state_key    = "pipeline/terraform.tfstate"
  kms_key_arn          = "arn:aws:kms:eu-central-1:111122223333:key/11111111-2222-3333-4444-555555555555"
  client_id_list       = ["sts.amazonaws.com"]
  aud_variable         = "token.actions.githubusercontent.com:aud"
  sub_variable         = "token.actions.githubusercontent.com:sub"
  sub_values           = ["repo:example-org/my-repo:ref:refs/heads/main", "repo:example-org/my-repo:pull_request"]
}

run "creates_the_provider_by_default" {
  command = plan

  module {
    source = "../modules/oidc"
  }

  # The thumbprint script needs network access: it is not run.
  override_data {
    target          = data.external.get_thumbprint[0]
    override_during = plan
    values = {
      result = {
        thumbprint = "0000000000000000000000000000000000000000"
      }
    }
  }

  # The ARNs are known only after an apply: fixed values let the policy documents render in a plan.
  override_resource {
    target          = aws_iam_openid_connect_provider.vcs_oidc_provider[0]
    override_during = plan
    values = {
      arn = "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com"
    }
  }

  override_resource {
    target          = aws_iam_role.vcs_oidc_role
    override_during = plan
    values = {
      arn = "arn:aws:iam::111122223333:role/MyRepo-oidc-github-eu-central-1-role"
    }
  }

  assert {
    condition     = length(aws_iam_openid_connect_provider.vcs_oidc_provider) == 1
    error_message = "The provider must be created when oidc_provider_arn is empty."
  }

  assert {
    condition     = aws_iam_openid_connect_provider.vcs_oidc_provider[0].url == "https://token.actions.githubusercontent.com" && aws_iam_openid_connect_provider.vcs_oidc_provider[0].thumbprint_list == tolist(["0000000000000000000000000000000000000000"])
    error_message = "Unexpected provider URL or thumbprint."
  }

  assert {
    condition     = jsondecode(data.aws_iam_policy_document.vcs_assume_role_policy.json).Statement[0].Principal.Federated == "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com"
    error_message = "The role must trust the provider created by the module."
  }

  assert {
    condition     = output.oidc_provider_arn == "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com"
    error_message = "The module must return the ARN of the provider it created."
  }
}

run "reuses_an_existing_provider" {
  command = plan

  module {
    source = "../modules/oidc"
  }

  variables {
    oidc_provider_arn = "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com"
    oidc_role_name    = "MyRepo-staging-oidc-github-eu-central-1-role"
    oidc_policy_name  = "MyRepo-staging-oidc-github-eu-central-1-policy"
    managed_state_key = "pipeline-staging/terraform.tfstate"
    sub_values = [
      "repo:example-org/my-repo:ref:refs/heads/staging",
      "repo:example-org/my-repo:pull_request",
      "repo:example-org@*/my-repo@*:ref:refs/heads/staging",
      "repo:example-org@*/my-repo@*:pull_request",
    ]
  }

  override_resource {
    target          = aws_iam_role.vcs_oidc_role
    override_during = plan
    values = {
      arn = "arn:aws:iam::111122223333:role/MyRepo-staging-oidc-github-eu-central-1-role"
    }
  }

  assert {
    condition     = length(aws_iam_openid_connect_provider.vcs_oidc_provider) == 0 && length(data.external.get_thumbprint) == 0
    error_message = "No provider may be created and the thumbprint script must not run when oidc_provider_arn is set."
  }

  assert {
    condition     = output.oidc_provider_arn == "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com"
    error_message = "The module must return the ARN that was passed in."
  }

  assert {
    condition     = jsondecode(aws_iam_role.vcs_oidc_role.assume_role_policy).Statement[0].Principal.Federated == "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com"
    error_message = "The role must trust the given provider."
  }

  assert {
    condition     = jsondecode(aws_iam_role.vcs_oidc_role.assume_role_policy).Statement[0].Action == "sts:AssumeRoleWithWebIdentity"
    error_message = "The role must be assumable with a web identity only."
  }

  assert {
    condition     = jsondecode(aws_iam_role.vcs_oidc_role.assume_role_policy).Statement[0].Condition.StringEquals["token.actions.githubusercontent.com:aud"] == "sts.amazonaws.com"
    error_message = "The audience condition must be kept."
  }

  assert {
    condition = jsondecode(aws_iam_role.vcs_oidc_role.assume_role_policy).Statement[0].Condition.StringLike["token.actions.githubusercontent.com:sub"] == [
      "repo:example-org/my-repo:ref:refs/heads/staging",
      "repo:example-org/my-repo:pull_request",
      "repo:example-org@*/my-repo@*:ref:refs/heads/staging",
      "repo:example-org@*/my-repo@*:pull_request",
    ]
    error_message = "The subject condition must hold exactly the given values."
  }

  assert {
    condition     = aws_iam_role.vcs_oidc_role.name == "MyRepo-staging-oidc-github-eu-central-1-role" && aws_iam_policy.oidc_policy.name == "MyRepo-staging-oidc-github-eu-central-1-policy"
    error_message = "Unexpected role or policy name."
  }
}

run "rejects_state_key_without_directory" {
  command = plan

  module {
    source = "../modules/oidc"
  }

  variables {
    oidc_provider_arn = "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com"
    managed_state_key = "terraform.tfstate"
  }

  expect_failures = [var.managed_state_key]
}

run "rejects_a_state_key_that_ends_with_a_slash" {
  command = plan

  module {
    source = "../modules/oidc"
  }

  variables {
    oidc_provider_arn = "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com"
    managed_state_key = "pipeline/"
  }

  expect_failures = [var.managed_state_key]
}
