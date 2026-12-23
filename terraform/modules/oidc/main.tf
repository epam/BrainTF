locals {
  # An AWS account can hold only one IAM OIDC provider per issuer. The module creates the provider
  # unless the ARN of an existing one is passed in.
  create_oidc_provider = var.oidc_provider_arn == ""
  oidc_provider_arn    = local.create_oidc_provider ? aws_iam_openid_connect_provider.vcs_oidc_provider[0].arn : var.oidc_provider_arn

  # The role may read and write objects only in the directory of its own state key
  # (the state file and its lock file). The key is split as text at its last slash: dirname()
  # would clean the path and use backslashes on Windows, and the result would not match the S3 key.
  managed_state_prefix = regex("^(.*)/[^/]+$", var.managed_state_key)[0]
}

# Fetch thumbprint using an external script
data "external" "get_thumbprint" {
  count   = local.create_oidc_provider ? 1 : 0
  program = ["bash", "${path.module}/get_thumbprint.sh", var.oidc_provider]
}

# Create the OIDC provider
resource "aws_iam_openid_connect_provider" "vcs_oidc_provider" {
  count           = local.create_oidc_provider ? 1 : 0
  url             = "https://${var.oidc_provider}"
  client_id_list  = var.client_id_list
  thumbprint_list = [data.external.get_thumbprint[0].result.thumbprint]
}

# The provider had no count before: keep the existing provider of installed systems in place.
moved {
  from = aws_iam_openid_connect_provider.vcs_oidc_provider
  to   = aws_iam_openid_connect_provider.vcs_oidc_provider[0]
}

# IAM AssumeRole policy for OIDC
data "aws_iam_policy_document" "vcs_assume_role_policy" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [local.oidc_provider_arn]
    }

    # 'aud' condition
    condition {
      test     = "StringEquals"
      variable = var.aud_variable
      values   = var.client_id_list
    }

    # 'sub' condition
    condition {
      test     = "StringLike"
      variable = var.sub_variable
      values   = var.sub_values
    }
  }
}

# Create IAM role for OIDC
resource "aws_iam_role" "vcs_oidc_role" {
  name               = var.oidc_role_name
  assume_role_policy = data.aws_iam_policy_document.vcs_assume_role_policy.json
}

# Define IAM policy for OIDC integration
data "aws_iam_policy_document" "oidc_policy" {

  statement {
    sid    = "ArtifactsBucketAccess"
    effect = "Allow"
    actions = [
      "s3:ListBucket",
      "s3:GetObject",
      "s3:PutObject"
    ]
    resources = [
      "arn:aws:s3:::${var.artifacts_bucket}",
      "arn:aws:s3:::${var.artifacts_bucket}/*"
    ]
  }

  # Bucket-level actions stay on the whole bucket: terraform init lists the bucket.
  statement {
    sid    = "ManagedStateBucketAccess"
    effect = "Allow"
    actions = [
      "s3:ListBucket",
      "s3:GetBucketVersioning",
      "s3:GetBucketLocation"
    ]
    resources = [
      "arn:aws:s3:::${var.managed_state_bucket}"
    ]
  }

  # Object access is limited to the directory of the managed state key.
  statement {
    sid    = "ManagedStateObjectAccess"
    effect = "Allow"
    actions = [
      "s3:GetObject",
      "s3:PutObject",
      "s3:DeleteObject",
      "s3:GetObjectVersion"
    ]
    resources = [
      "arn:aws:s3:::${var.managed_state_bucket}/${local.managed_state_prefix}/*"
    ]
  }

  statement {
    effect = "Allow"
    actions = [
      "sts:AssumeRoleWithWebIdentity"
    ]
    resources = [aws_iam_role.vcs_oidc_role.arn]
  }

  statement {
    effect = "Allow"
    actions = [
      "kms:GenerateDataKey",
      "kms:Decrypt",
      "kms:Encrypt",
      "kms:DescribeKey"
    ]
    resources = [var.kms_key_arn]
  }
}

# Create IAM policy for the OIDC role
resource "aws_iam_policy" "oidc_policy" {
  name        = var.oidc_policy_name
  description = "IAM policy for ${var.vcs_provider} OIDC integration"
  policy      = data.aws_iam_policy_document.oidc_policy.json
}

# Attach the IAM policy to the role
resource "aws_iam_role_policy_attachment" "vcs_oidc_policy_attachment" {
  role       = aws_iam_role.vcs_oidc_role.name
  policy_arn = aws_iam_policy.oidc_policy.arn
}
