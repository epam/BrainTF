# Lambda execution role permissions

Defined in `terraform/modules/iam/main.tf` (`aws_iam_policy_document.lambda_exec_policy`), attached to the role `Terraform-AI-Handler-Role-<repo>-<region>`.
Both Lambdas share this one role. The tables below list every permission the role has.

## KMS (key: `var.kms_key_arn`)

The Python code never calls KMS directly. KMS is used on the role's behalf by S3 and DynamoDB, which encrypt with this key.

| Action | Used for | Used by |
|---|---|---|
| `kms:Decrypt` | Reading objects from the artifacts bucket (`logs/` and the artifacts prefix) and reading chat history from DynamoDB | TF-errors Lambda (reads `logs/`, `get_file_content_with_metadata_from_s3`; reads chat history in `create_context_memory_window`); Comment Lambda (`bot show`, `bot diff`, `bot approve` read S3; `bot prompt` reads chat history). `bot list` only lists keys and needs no KMS |
| `kms:GenerateDataKey*` | Writing encrypted data: S3 `put_object` and DynamoDB `PutItem` | Both Lambdas: `upload_files_to_s3` (TF-errors, and Comment via `bot prompt`) and `transact_write_items` in `put_messages_to_db` |

- SSM parameters are `SecureString`, but use the AWS-managed `aws/ssm` key and do not depend on these permissions.
- `kms_key_arn` is also passed to the Lambda module to encrypt environment variables. The role has no other KMS permission for it.

## SSM (parameters created by `module "ssm_parameters"`)

| Action | Resource | Used for | Used by |
|---|---|---|---|
| `ssm:GetParameter` | ARNs of the three parameters, taken from the `ssm_parameters` module outputs (`ssm_parameter_arns` input of the `iam` module) | Reading three `SecureString` parameters with `WithDecryption=True`: `/<repo>/vcs_token`, `/<repo>/ai_token`, `/<repo>/webhook_secret` (`config.py`) | VCS token: both Lambdas (VCS API calls). AI token: both Lambdas (`chat_completions.py:48`). Webhook secret: Comment Lambda only (`utilities/auth.py:58`, `:63`) |

The ARNs come from the module outputs, so the policy follows the real parameters. A parameter added to `local.ssm_parameters`
in `main_module/main.tf` is covered automatically.

## S3 (bucket: `var.artifacts_bucket`)

`<artifacts_path>` is `var.artifacts_path` (default `artifacts`), the same value the Lambdas get as `ARTIFACTS_PATH`. The `logs/` prefix is fixed: it is hardcoded in the policy and is the S3 notification filter in `modules/lambdas/main.tf`.

| Action | Resource | Used for | Used by |
|---|---|---|---|
| `s3:GetObject` | `<bucket>/logs/*` | Reading the pipeline log that triggered the Lambda: `get_file_content_with_metadata_from_s3` (`get_object`, `head_object`; `head_object` is authorized by `s3:GetObject`) | TF-errors Lambda |
| `s3:GetObject` | `<bucket>/<artifacts_path>/*` | Reading stored fixes: `get_all_files_from_s3_directory`, `get_particular_files_from_s3_directory` | Comment Lambda (`bot show`, `bot diff`, `bot approve`) |
| `s3:PutObject` | `<bucket>/<artifacts_path>/*` | Storing corrected files: `upload_files_to_s3` (`put_object`, key `<artifacts_path>/<pr>/<file>`) | TF-errors Lambda and Comment Lambda (`bot prompt`), both through `handle_ai_response_message` |
| `s3:DeleteObject` | `<bucket>/<artifacts_path>/*` | Deleting stored artifacts: `delete_files_from_s3` calls `delete_objects` | TF-errors Lambda and Comment Lambda (`bot prompt`) clear the old artifacts before uploading new ones (`handlers.py:64`); Comment Lambda (`bot approve` after committing, `handlers.py:425`, `:463`) |
| `s3:ListBucket` | the bucket (no prefix condition) | Listing artifacts: `list_objects_v2` with `Prefix=<artifacts_path>/<id>/` in `get_file_names_from_s3_directory`, `get_all_files_from_s3_directory`, `delete_files_from_s3` | Both Lambdas (TF-errors only through `delete_files_from_s3`) |

`s3:ListBucket` is kept unscoped: the bucket is created by this project and holds only `logs/` and `<artifacts_path>/`, and the role can already read `logs/`.

## DynamoDB (table: chat history, `module "ai_dynamodb_table"`)

| Action | Resource | Used for | Used by |
|---|---|---|---|
| `dynamodb:Query` | Table ARN, taken from the `dynamodb` module output (`dynamodb_table_arn` input of the `iam` module) | Reading the chat history for a commit: `get_messages_from_db` calls `table.query` (`utilities/aws.py`) | TF-errors Lambda (`create_context_memory_window`, `context.py:78`); Comment Lambda (`bot prompt`: `get_context_memory_window`, `context.py:182` via `handlers.py:322`, and `create_context_memory_window` via `handlers.py:337`) |
| `dynamodb:PutItem` | Same table ARN | Saving messages: `put_messages_to_db` calls `transact_write_items` with `Put` items, which needs `PutItem` | TF-errors Lambda (`create_context_memory_window`); Comment Lambda (`bot prompt`, `handlers.py:337`) |

## CloudWatch Logs (log groups `/aws/lambda/AI_Handler_TF_Errors_<repo>` and `/aws/lambda/AI_Handler_Comment_<repo>`)

| Action | Resource | Used for | Used by |
|---|---|---|---|
| `logs:CreateLogStream` | `<log group ARN>:*` | Lambda runtime creates a log stream per execution environment | Both Lambdas |
| `logs:PutLogEvents` | `<log group ARN>:*` | Lambda runtime writes the function output and logs | Both Lambdas |

The ARN ends with `:*` because log streams are sub-resources of the log group. Log stream has its own ARN, which is the log group ARN plus a suffix: `arn:aws:logs:<region>:<account>:log-group:/aws/lambda/AI_Handler_Comment_<repo>:log-stream:<stream name>`.

## EC2 network interfaces (Lambdas attached to a VPC)

| Action | Resource | Used for | Used by |
|---|---|---|---|
| `ec2:CreateNetworkInterface` | `*` | Lambda creates ENIs in the private subnets (`private_subnet_ids`, `security_groups`) | Both Lambdas |
| `ec2:DescribeNetworkInterfaces` | `*` | Lambda checks existing ENIs | Both Lambdas |
| `ec2:DescribeSubnets` | `*` | Lambda checks the subnets when attaching a function to the VPC | Both Lambdas |
| `ec2:DeleteNetworkInterface` | `*` | Lambda removes ENIs it no longer needs | Both Lambdas |
| `ec2:AssignPrivateIpAddresses` | `*` | Lambda manages the private IPs of its ENIs | Both Lambdas |
| `ec2:UnassignPrivateIpAddresses` | `*` | Lambda manages the private IPs of its ENIs | Both Lambdas |

`Resource: "*"` is used because the Lambda requires these actions on all resources for a custom execution role, as in the AWS managed policy `AWSLambdaVPCAccessExecutionRole`.
The Lambda service creates and deletes the ENIs when a function is created or its VPC config changes (not on each invocation), under the `awslambda_<n>_<timestamp>` session of this role.
These permissions are also available to the function code. The policy therefore has a `Deny` for the same EC2 actions when `lambda:SourceFunctionArn` is one of the two functions.
