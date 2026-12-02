#======================= IAM for AI Handler =======================#
data "aws_iam_policy_document" "lambda_assume_role_policy" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "lambda_exec_role" {
  count              = var.ai_handler_create ? 1 : 0
  name               = "Terraform-AI-Handler-Role-${var.vcs_repo_name}-${var.region}"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume_role_policy.json
}

data "aws_iam_policy_document" "lambda_exec_policy" {
  statement {
    actions = [
      "logs:CreateLogStream",
      "logs:PutLogEvents",
    ]
    effect = "Allow"
    resources = [
      "arn:aws:logs:${var.region}:${var.account_id}:log-group:/aws/lambda/AI_Handler_Comment_${var.vcs_repo_name}:*",
      "arn:aws:logs:${var.region}:${var.account_id}:log-group:/aws/lambda/AI_Handler_TF_Errors_${var.vcs_repo_name}:*",
    ]
  }

  statement {
    actions = [
      "s3:ListBucket",
    ]
    resources = ["arn:aws:s3:::${var.artifacts_bucket}"]
    effect    = "Allow"
  }

  statement {
    actions = [
      "s3:GetObject",
    ]
    resources = ["arn:aws:s3:::${var.artifacts_bucket}/logs/*"]
    effect    = "Allow"
  }

  statement {
    actions = [
      "s3:GetObject",
      "s3:PutObject",
      "s3:DeleteObject",
    ]
    resources = ["arn:aws:s3:::${var.artifacts_bucket}/${var.artifacts_path}/*"]
    effect    = "Allow"
  }

  statement {
    actions = [
      "kms:Decrypt",
      "kms:GenerateDataKey*",
    ]
    resources = [var.kms_key_arn]
    effect    = "Allow"
  }

  statement {
    actions = [
      "ssm:GetParameter",
    ]
    effect    = "Allow"
    resources = var.ssm_parameter_arns
  }

  # Required by Lambda to attach a function to a VPC; AWS requires Resource "*" for a custom execution role:
  statement {
    effect = "Allow"
    actions = [
      "ec2:CreateNetworkInterface",
      "ec2:DescribeNetworkInterfaces",
      "ec2:DescribeSubnets",
      "ec2:DeleteNetworkInterface",
      "ec2:AssignPrivateIpAddresses",
      "ec2:UnassignPrivateIpAddresses",
    ]
    resources = ["*"]
  }

  # Blocks function code from making EC2 calls
  statement {
    effect = "Deny"
    actions = [
      "ec2:CreateNetworkInterface",
      "ec2:DeleteNetworkInterface",
      "ec2:DescribeNetworkInterfaces",
      "ec2:DescribeSubnets",
      "ec2:AssignPrivateIpAddresses",
      "ec2:UnassignPrivateIpAddresses",
    ]
    resources = ["*"]
    condition {
      test     = "ArnEquals"
      variable = "lambda:SourceFunctionArn"
      values = [
        "arn:aws:lambda:${var.region}:${var.account_id}:function:AI_Handler_Comment_${var.vcs_repo_name}",
        "arn:aws:lambda:${var.region}:${var.account_id}:function:AI_Handler_TF_Errors_${var.vcs_repo_name}",
      ]
    }
  }

  statement {
    effect = "Allow"
    actions = [
      "dynamodb:Query",
      "dynamodb:PutItem",
    ]
    resources = [
      var.dynamodb_table_arn,
    ]
  }
}

resource "aws_iam_policy" "lambda_exec_policy" {
  count       = var.ai_handler_create ? 1 : 0
  name        = "Terraform-AI-Handler-Policy-${var.vcs_repo_name}-${var.region}"
  description = "Allow Lambda function execution"
  policy      = data.aws_iam_policy_document.lambda_exec_policy.json
}

resource "aws_iam_role_policy_attachment" "lambda_exec_policy_attach" {
  count      = var.ai_handler_create ? 1 : 0
  role       = aws_iam_role.lambda_exec_role[count.index].name
  policy_arn = aws_iam_policy.lambda_exec_policy[count.index].arn
}
