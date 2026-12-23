# Tests for the permission policy of the pipeline role of modules/oidc: the access to the state of
# the managed workload is limited to the directory of the state key.
#
# The permission policy refers to the ARN of the role, so it is rendered only during an apply.
# Every run here therefore uses "command = apply" with EVERY resource of the module overridden:
# Terraform then creates nothing and calls no API. Keep it that way when you add a run. The AWS
# provider is the real one, because it renders the policy documents itself; it gets dummy
# credentials, every remote check is switched off and its endpoints point at a closed local port.
# No AWS account and no network access are needed.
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

run "state_access_is_limited_to_the_directory_of_the_state_key" {
  command = apply

  module {
    source = "../modules/oidc"
  }

  variables {
    oidc_provider_arn = "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com"
    managed_state_key = "pipeline-staging/terraform.tfstate"
  }

  override_resource {
    target = aws_iam_role.vcs_oidc_role
    values = {
      arn = "arn:aws:iam::111122223333:role/MyRepo-oidc-github-eu-central-1-role"
    }
  }

  override_resource {
    target = aws_iam_policy.oidc_policy
    values = {
      arn = "arn:aws:iam::111122223333:policy/MyRepo-oidc-github-eu-central-1-policy"
    }
  }

  override_resource {
    target = aws_iam_role_policy_attachment.vcs_oidc_policy_attachment
  }

  # Bucket-level actions on the bucket itself, and nothing else in that statement
  assert {
    condition = {
      for statement in jsondecode(aws_iam_policy.oidc_policy.policy).Statement :
      statement.Sid => "${join(",", sort(flatten([statement.Action])))} on ${join(",", sort(flatten([statement.Resource])))}"
      if can(statement.Sid)
    }["ManagedStateBucketAccess"] == "s3:GetBucketLocation,s3:GetBucketVersioning,s3:ListBucket on arn:aws:s3:::example-state-bucket"
    error_message = "ManagedStateBucketAccess must hold the three bucket-level actions on the state bucket."
  }

  # Object actions only below the directory of the state key (the state file and its lock file)
  assert {
    condition = {
      for statement in jsondecode(aws_iam_policy.oidc_policy.policy).Statement :
      statement.Sid => "${join(",", sort(flatten([statement.Action])))} on ${join(",", sort(flatten([statement.Resource])))}"
      if can(statement.Sid)
    }["ManagedStateObjectAccess"] == "s3:DeleteObject,s3:GetObject,s3:GetObjectVersion,s3:PutObject on arn:aws:s3:::example-state-bucket/pipeline-staging/*"
    error_message = "ManagedStateObjectAccess must hold the object actions on the directory of the state key only."
  }

  # No statement may reach every object of the state bucket
  assert {
    condition = alltrue([
      for statement in jsondecode(aws_iam_policy.oidc_policy.policy).Statement :
      !contains(flatten([statement.Resource]), "arn:aws:s3:::example-state-bucket/*")
    ])
    error_message = "No statement may grant access to all objects of the state bucket."
  }

  # The access to the artifacts bucket is unchanged
  assert {
    condition = {
      for statement in jsondecode(aws_iam_policy.oidc_policy.policy).Statement :
      statement.Sid => "${join(",", sort(flatten([statement.Action])))} on ${join(",", sort(flatten([statement.Resource])))}"
      if can(statement.Sid)
    }["ArtifactsBucketAccess"] == "s3:GetObject,s3:ListBucket,s3:PutObject on arn:aws:s3:::example-artifacts-bucket,arn:aws:s3:::example-artifacts-bucket/*"
    error_message = "ArtifactsBucketAccess must not change."
  }

  assert {
    condition     = length(jsondecode(aws_iam_policy.oidc_policy.policy).Statement) == 5
    error_message = "The policy must have five statements: artifacts bucket, state bucket, state objects, role, KMS key."
  }
}

run "nested_state_key_directory" {
  command = apply

  module {
    source = "../modules/oidc"
  }

  variables {
    oidc_provider_arn = "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com"
    managed_state_key = "workloads/network/terraform.tfstate"
  }

  override_resource {
    target = aws_iam_role.vcs_oidc_role
    values = {
      arn = "arn:aws:iam::111122223333:role/MyRepo-oidc-github-eu-central-1-role"
    }
  }

  override_resource {
    target = aws_iam_policy.oidc_policy
    values = {
      arn = "arn:aws:iam::111122223333:policy/MyRepo-oidc-github-eu-central-1-policy"
    }
  }

  override_resource {
    target = aws_iam_role_policy_attachment.vcs_oidc_policy_attachment
  }

  assert {
    condition = {
      for statement in jsondecode(aws_iam_policy.oidc_policy.policy).Statement :
      statement.Sid => join(",", flatten([statement.Resource]))
      if can(statement.Sid)
    }["ManagedStateObjectAccess"] == "arn:aws:s3:::example-state-bucket/workloads/network/*"
    error_message = "The object access must follow the whole directory of the state key."
  }
}

# The directory is the text before the last slash of the key. It is not cleaned like a file path,
# because S3 compares the key as it is written.
run "state_key_directory_is_taken_as_text" {
  command = apply

  module {
    source = "../modules/oidc"
  }

  variables {
    oidc_provider_arn = "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com"
    managed_state_key = "./a/../b/terraform.tfstate"
  }

  override_resource {
    target = aws_iam_role.vcs_oidc_role
    values = {
      arn = "arn:aws:iam::111122223333:role/MyRepo-oidc-github-eu-central-1-role"
    }
  }

  override_resource {
    target = aws_iam_policy.oidc_policy
    values = {
      arn = "arn:aws:iam::111122223333:policy/MyRepo-oidc-github-eu-central-1-policy"
    }
  }

  override_resource {
    target = aws_iam_role_policy_attachment.vcs_oidc_policy_attachment
  }

  assert {
    condition = {
      for statement in jsondecode(aws_iam_policy.oidc_policy.policy).Statement :
      statement.Sid => join(",", flatten([statement.Resource]))
      if can(statement.Sid)
    }["ManagedStateObjectAccess"] == "arn:aws:s3:::example-state-bucket/./a/../b/*"
    error_message = "The directory of the state key must be used as it is written."
  }
}
