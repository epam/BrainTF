# Several BrainTF instances in one repository

## Overview

A regular installation puts one BrainTF instance into a repository. It serves the pull requests into `main`.

The same repository and the same AWS account can hold more instances. Every instance is a complete, separate copy of the resources created by `terraform/main_module`: its own Lambda functions, artifacts bucket, chat history table, SSM parameters, pipeline role and repository variables. Typical uses:

- a staging instance that serves the pull requests into a long-lived branch such as `staging` or `develop`;
- a temporary instance that serves the pull requests from one feature branch, for example to try a new model or new settings without touching the instance that everybody uses.

The feature is optional and is available for GitHub only. An installation that does not set the inputs described here behaves as before.

Terms used on this page:

| Term | Meaning |
|---|---|
| Primary instance | The regular installation: `instance_id` is empty. It serves `main`. |
| Additional instance | An instance with a non-empty `instance_id`. |
| Scope | The pull requests an additional instance serves: into one branch (`base:<branch>`) or from one branch (`head:<branch>`). |
| Scope marker | The repository variable `BRAINTF_SCOPE__<KEY>` that publishes the scope of an additional instance to the pipeline. Terraform writes it. |

## Inputs

All four inputs belong to `terraform/main_module` and are optional.

| Input | Default | Description |
|---|---|---|
| `instance_id` | `""` | Empty for the primary instance. For an additional instance: lowercase letters, digits and hyphens, starting and ending with a letter or digit, for example `staging`. Needs `vcs_provider = "github"`, `instance_scope` and `oidc_provider_arn`. |
| `instance_scope` | `""` | `base:<branch>` or `head:<branch>`. Required for an additional instance, not allowed for the primary instance. The branch cannot be `main`. Its name may contain letters, digits, `.`, `_`, `/` and `-`, and must start with a letter or digit; a branch with another character in its name cannot get an instance. |
| `oidc_provider_arn` | `""` | ARN of an existing IAM OIDC provider. Empty: the instance creates the provider. Required for an additional instance, see [OIDC provider](#oidc-provider). |
| `vcs_webhook_create` | `true` | Whether the instance creates the repository webhook for comments, see [Comments](#comments). Works for GitHub and GitLab. The default is `true` for an additional instance as well: set it to `false` there unless that instance is the one that answers comments. |

## What an additional instance creates

The instance name is `<vcs_repo_name>-<instance_id>`. It replaces the repository name in every resource name. Example for `vcs_repo_name = "my-repo"`, `instance_id = "staging"` and the region `eu-central-1`:

| Resource | Primary instance | Additional instance |
|---|---|---|
| Lambda functions | `AI_Handler_Comment_my-repo`, `AI_Handler_TF_Errors_my-repo` | `AI_Handler_Comment_my-repo-staging`, `AI_Handler_TF_Errors_my-repo-staging` |
| Lambda role | `Terraform-AI-Handler-Role-my-repo-eu-central-1` | `Terraform-AI-Handler-Role-my-repo-staging-eu-central-1` |
| Artifacts bucket | `ai-handler-artifacts-bucket-my-repo-eu-central-1` | `ai-handler-artifacts-bucket-my-repo-staging-eu-central-1` |
| DynamoDB table | `ai-chat-history-my-repo-eu-central-1` | `ai-chat-history-my-repo-staging-eu-central-1` |
| SSM parameters | `/my-repo/...` | `/my-repo-staging/...` |
| Pipeline role | `my-repo-oidc-github-eu-central-1-role` | `my-repo-staging-oidc-github-eu-central-1-role` |

An additional instance does not create the resources of `terraform/bootstrap`. It uses the state bucket and the KMS key of the primary instance, so `vcs_repo_name` and `region` must have the same values as in the primary instance. All its resources carry the tag `Instance = <instance_id>` in addition to the usual tags.

AWS limits the length of names (S3 bucket: 63 characters, IAM role and Lambda function: 64). If the ID makes a name too long, `terraform plan` stops with a message that starts with `instance_id is too long` and shows the name and its length. The instance name must be unique among all BrainTF installations of the AWS account and region. It must not be the `vcs_repo_name` of another installation, and not the instance name of an instance of another repository (`my-repo` with the ID `a-b` and `my-repo-a` with the ID `b` would both be `my-repo-a-b`).

## Repository variables

The primary instance writes its repository variables and the `JOB_TOKEN` secret under their usual names. An additional instance writes the same set under names with a suffix, so that the sets do not overwrite each other:

- the suffix is `__<KEY>`, where `<KEY>` is the instance ID in upper case with hyphens replaced by underscores (`staging` becomes `__STAGING`, `ticket-123` becomes `__TICKET_123`);
- every variable gets the suffix, for example `ARTIFACTS_BUCKET__STAGING`, `OIDC_ROLE_ARN__STAGING`, `RUN_TERRAFORM_PLAN__STAGING`;
- the secret is `JOB_TOKEN__<KEY>`;
- one more variable, the scope marker `BRAINTF_SCOPE__<KEY>`, holds the value of `instance_scope`.

All of them are managed by Terraform. `terraform destroy` of the instance removes them.

## How the pipeline selects the instance

The first job of [pipeline.yml](../.github/workflows/pipeline.yml) reads the scope markers and selects one instance for the run ([scripts/resolve_instance.sh](../scripts/resolve_instance.sh)). The later jobs read the variables of that instance.

For a pull request:

1. If the head branch is in the same repository and a marker has the value `head:<head branch>`, that instance serves the pull request.
2. Otherwise, if a marker has the value `base:<base branch>`, that instance serves it.
3. Otherwise, if the base branch is `main`, the primary instance serves it.
4. Otherwise no instance serves it and the workflow runs no further jobs.

For a push to `main` and for a manual run (`workflow_dispatch`) on a branch: a marker `head:<branch>` or `base:<branch>` selects that instance, otherwise the primary instance is used.

Examples with two additional instances, `staging` (`base:staging`) and `ticket-123` (`head:ticket-123-new-module`):

| Event | Selected instance |
|---|---|
| Pull request from `feature-x` into `main` | primary |
| Pull request from `feature-x` into `staging` | `staging` |
| Pull request from `ticket-123-new-module` into `staging` | `ticket-123` (the head rule comes first) |
| Pull request from `ticket-123-new-module` into `main` | `ticket-123` |
| Pull request from a fork, branch `ticket-123-new-module`, into `main` | primary (the head rule needs the same repository) |
| Pull request from `feature-x` into `release/1` | none, no jobs run |
| Pull request from `staging` into `main` | primary |
| Push to `main` | primary |
| Manual run on `staging` | `staging` |

Things to know:

- `main` always belongs to the primary instance. Terraform rejects `base:main` and `head:main`.
- Branch names are compared exactly, including upper and lower case.
- Two instances must not have the same scope. If two markers have the same value, or a marker has an invalid name or value, the first job fails with a message that names the marker, and no instance is used until the markers are fixed. This also stops the primary instance: runs for pull requests into `main` and for pushes to `main` fail in the first job. It cannot happen when the markers are written by Terraform only and every instance has its own scope. A value is valid when Terraform accepts it as `instance_scope`: `base:` or `head:` followed by a branch name of letters, digits, `.`, `_`, `/` and `-` that starts with a letter or digit.
- The pipeline starts for pull requests into every branch. When the repository has no scope markers, a pull request into a branch other than `main` runs no jobs.
- The `terraform-apply` stage still runs only for a push to `main`, so only the primary instance applies. Additional instances run the checks and `terraform plan`, and `run_terraform_apply` has no effect for them. The plan of an additional instance uses the state key of that instance (see [Terraform state](#terraform-state)). The pipeline never applies to that key, so the plan lists every resource as new unless you maintain that state by other means.
- Changing the base branch of an open pull request does not start a run. The next push to the pull request, or closing and reopening it, starts a run for the instance of the new base branch. A run that started before the change, and a later re-run of such a run, still uses the variables of the old instance; it publishes nothing when the pull request now belongs to another instance (see the next point).
- When the repository has scope markers, a run reports on a pull request only if the rule above selects the instance of the run for that pull request, with the base and head branch that the pull request has at that moment. [scripts/upload_and_comment.sh](../scripts/upload_and_comment.sh) checks this before it uploads a log or publishes a comment, and says so in the job log when it publishes nothing. A run that uses an additional instance is checked in the same way when the repository has no scope marker any more, for example a job that is run again after the instance was removed: it publishes nothing. In a repository without additional instances nothing is checked, as before.
- Without additional instances the pipeline uses the unsuffixed variables, as before.
- A manual run on the branch of an additional instance checks the code with the variables of that instance, but it publishes nothing: no comment and no log for the analysis. A run without a pull request would have to find one through the commit, and that pull request can belong to another instance. Runs for pull requests are not affected, and the primary instance keeps its behaviour.
- After a pull request is merged into `main`, the run for the push to `main` belongs to the primary instance. It reports on the merged pull request as before. The exception follows from the point above: a pull request from the branch of a `head:` instance belongs to that instance for as long as the instance exists, also after the merge, so the run for the push publishes nothing for it.
- When the repository has scope markers, a run without a pull request (a push or a manual run) reports only on a pull request that was merged into the branch of that run. A commit that reaches `main` in another way gets no comment and no log. An example is a fast-forward of `main` to a branch whose pull requests were merged into the branch of an additional instance: those pull requests belong to that instance. Without scope markers the latest merged pull request of the commit is used, as before.
- The first job hands its result to the other jobs as job outputs, and GitHub does not pass on a job output that contains the value of a secret of the repository or organisation. If that happens, for example with a secret whose value is `STAGING` and the instance ID `staging`, the job `Setup Tools` stops the run with a message. It never continues with the variables of another instance. Choose another instance ID or change the secret. The same happens with a secret whose value is part of one of the fixed words in that result: `primary`, `additional` and `out-of-scope`.
- When the repository has scope markers, the first job and every job that runs a scanner or a Terraform stage receive all Actions variables that the job can see, and their logs show the names and values. Variables are not secrets: keep sensitive values in secrets. Variables of the organisation are part of that set: an organisation variable whose name starts with `BRAINTF_SCOPE__` is a scope marker for every repository that can see it. For the `terraform-apply` stage the variables of its environment are part of the set as well. Such a job receives the whole set as one environment value, and Linux limits such a value to 131,072 bytes. If the names and values of all visible variables together come close to that size, the steps that receive them fail, as a rule already in the first job, and no instance is used until the set is smaller.

## Terraform state

There are two kinds of state, and every instance needs its own copy of both.

**State of the instance itself (`terraform/main_module`).** The backend file generated by `bootstrap` points to the key `main-module/terraform.tfstate`, which is the state of the primary instance. Give every additional instance its own key when you run `terraform init`, see [Deploying an additional instance](#deploying-an-additional-instance).

> **Warning.** Never run `terraform apply` for an additional instance against the state of the primary instance. Terraform would then rename, which means destroy and create again, the resources of the primary instance. The first plan of a new additional instance must only add resources. If it wants to change or destroy anything, stop and check the state key.

**State of the code under `WORK_DIRS` (written by the pipeline).** The module derives the key from `managed_state_key`: the instance ID is appended to the directory. With the default `pipeline/terraform.tfstate`, the instance `staging` uses `pipeline-staging/terraform.tfstate`. The pipeline role of an instance can read and write only the directory of its own key, see [State Management](./state_management.md#access-of-the-pipeline-role). Keep `managed_state_key` the same in all instances of a repository (the default is fine): the directories are separate only then. With different keys the directory of one instance can lie inside the directory of another, for example `pipeline/staging-a/` inside `pipeline/`.

## OIDC provider

An AWS account can hold only one IAM OIDC provider for an issuer such as `token.actions.githubusercontent.com`. The primary instance creates it. Every additional instance must reuse it:

```bash
# in terraform/main_module of the primary instance
terraform output oidc_provider_arn
```

Pass the value as `oidc_provider_arn` to the additional instance. The same input helps when the account already had the provider before BrainTF was installed: set it for the primary instance from the start and BrainTF does not try to create the provider. Such a provider must already list the audience of the pipeline (`sts.amazonaws.com` for GitHub, `https://<oidc_provider>` for GitLab): BrainTF sets the audience only on a provider that it creates.

> **Warning.** Do not set `oidc_provider_arn` for an instance that created the provider itself. Terraform would then plan to delete the provider, and every role in the account that trusts it would stop working. For the same reason, remove the additional instances before you destroy the primary instance.

The pipeline role of an additional instance trusts pull request runs of the repository and runs on the branch named in its scope. The role of the primary instance is unchanged.

> **Note.** GitHub issues the same identity (`repo:<owner>/<repository>:pull_request`) to every pull request run of a repository, whatever its branches are. AWS therefore cannot tell the pull requests of one instance from those of another: the separation is made by the pipeline, which selects the variables of one instance. Treat all instances in one repository as one trust zone. Do not use an additional instance to keep data away from people who can open pull requests in the same repository.

## Comments

The pipeline path is separated by the scope rule. The comment path is different: a repository webhook has no branch filter, so GitHub sends every comment event of the repository to every webhook of the repository.

If two instances both create a webhook (`vcs_webhook_create = true`, which is the default for every instance), both receive every comment and both answer. Choose one of these setups:

- **One instance answers comments.** Keep the webhook on one instance, normally the primary one, and set `vcs_webhook_create = false` on the others. The other instances still analyse pipeline results and post their findings. Bot commands in comments are processed only by the instance that has the webhook, for every pull request of the repository and with its own data: on a pull request that another instance serves, it does not know the pipeline results and the conversation that the other instance has stored.
- **Your own dispatcher.** Set `vcs_webhook_create = false` on every instance and send the events yourself to exactly one instance, selected with the rule above. The outputs `comment_lambda_function_url` and `ssm_parameter_prefix` (the webhook secret is the parameter `<prefix>/webhook_secret`) give what such a dispatcher needs. BrainTF does not contain one.

## Deploying an additional instance

The steps assume that the primary instance is installed as described in [Installation](./installation.md).

1. Read the ARN of the OIDC provider from the primary instance (`terraform output oidc_provider_arn`).
2. Use a separate copy of the repository for the additional instance, so that its Terraform working directory cannot be mixed up with the one of the primary instance. Copy the files that `bootstrap` generated in the primary copy, `backend.generated.tf` and `terraform.auto.tfvars`, into `terraform/main_module` of the new copy. Do not run `bootstrap` again.
3. In `terraform/main_module` of the new copy, create `terraform.tfvars` and `secrets.auto.tfvars` as for a regular installation and add the instance inputs:

   ```hcl
   instance_id        = "staging"
   instance_scope     = "base:staging"
   oidc_provider_arn  = "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com"
   vcs_webhook_create = false
   ```

4. Initialise Terraform with the state key of the instance:

   ```bash
   terraform init -backend-config="key=main-module/staging/terraform.tfstate"
   ```

5. Run `terraform plan`. Check that it only adds resources and that the names contain the instance ID. Then run `terraform apply`.
6. The pipeline needs the workflow files and the `scripts` directory of this version on every branch it runs for. Make sure the scope branch contains them.

To remove the instance, run `terraform destroy` in the same directory with the same state key. The resources, the repository variables, the secret and the scope marker of the instance are removed. The primary instance is not touched.

Before you destroy, run `terraform output instance_id` and check that it prints the ID of the instance. A directory that was initialised from scratch or with `terraform init -reconfigure`, without the `-backend-config` option, points to the state of the primary instance, and `terraform destroy` would then remove the primary instance.

## Upgrading an existing installation

Nothing has to be configured. Next to the usual rebuild of the Lambda packages, the next `terraform apply` in `terraform/main_module` shows:

- an in-place update of the policy of the pipeline role (see [State Management](./state_management.md#access-of-the-pipeline-role));
- new outputs;
- a new address of the IAM OIDC provider inside the Terraform state (`moved` block). This does not change the provider.

As with any apply, Terraform may also update the certificate thumbprint of the IAM OIDC provider in place, if the issuer has renewed its certificate since the last apply. No other resource changes.

Update the workflow files (`pipeline.yml`, `run-scanner.yml`, `run-terraform.yml`) and the `scripts` directory together: the new workflow calls `scripts/resolve_instance.sh`.
