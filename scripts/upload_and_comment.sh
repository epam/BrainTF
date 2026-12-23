#!/bin/bash

set -e  # Exit immediately if a command exits with a non-zero status
#set -x  # Print commands and their arguments as they are executed

# Input arguments
VCS_PROVIDER="$(echo "${1}" | xargs | tr -d '\r\n')"   # Specify VCS provider: "gitlab" or "github"
ACTION="$(echo "${2}" | xargs)"                        # Specify action: "both", "post"
LOG_FILE_PATH="$(echo "${3}" | xargs)"                 # Path to the log file (e.g., log for S3)
LOG_NAME="$(echo "${4}" | xargs)"                      # Log file name (e.g., terraform-validate.log)
AWS_S3_BUCKET="$(echo "${5}" | xargs | sed 's:/*$::')" # The S3 bucket name
BASE_REPO_NAME="$(echo "${6}" | xargs)"                # Repository name (optional, for metadata)
BASE_REPO_OWNER="$(echo "${7}" | xargs)"               # Repository owner (optional, for metadata)
HEAD_BRANCH_NAME="$(echo "${8}" | xargs)"              # Branch name (optional, for metadata)
COMMIT_SHA="$(echo "${9}" | xargs)"                    # Commit SHA (optional, for metadata)
JOB_TOKEN="$(echo "${10}" | xargs)"                    # VCS job token (optional, for MR/PR comments)
PROJECT_ID_OR_REPOSITORY="$(echo "${11}" | xargs)"     # Project ID for GitLab or Repository (owner/repo) for GitHub
PIPELINE_ID_OR_RUN_ID="$(echo "${12}" | xargs)"        # Pipeline ID for GitLab or Run ID for GitHub
MR_OR_PR_NUMBER="$(echo "${13}" | xargs)"              # Merge Request IID for GitLab or Pull Request number for GitHub
OIDC_ROLE_ARN="$(echo "${14}" | xargs)"                # OIDC role ARN (kept for argument compatibility)
TOOL_NAME="$(echo "${15}" | xargs)"                    # Tool name (e.g., TFLint)
PLAIN_TEXT_LOG_FILE="$(echo "${16}" | xargs)"          # Plain text log file
JOB_URL="$(echo "${17}" | xargs)"                      # Job URL for linking console logs

# Validate VCS_PROVIDER
if [ "$VCS_PROVIDER" != "gitlab" ] && [ "$VCS_PROVIDER" != "github" ]; then
  echo -e "\033[31mError: Unsupported VCS_PROVIDER value: $VCS_PROVIDER. Must be 'gitlab' or 'github'.\033[0m"
  exit 1
fi

# Check if PLAIN_TEXT_LOG_FILE exists and read its content
if [ -f "$PLAIN_TEXT_LOG_FILE" ]; then
  PLAIN_TEXT_LOG=$(<"$PLAIN_TEXT_LOG_FILE")
else
  echo -e "\033[31mError: File '$PLAIN_TEXT_LOG_FILE' does not exist.\033[0m"
  exit 1
fi

# Ensure VCS API endpoint is configured before attempting to comment
if [ -z "${VCS_API_ENDPOINT:-}" ]; then
  echo -e "\033[31mError: VCS_API_ENDPOINT is not set.\033[0m"
  exit 1
fi

COMMIT_AUTHOR=""
  # Determine API endpoint based on VCS_PROVIDER
if [ "$VCS_PROVIDER" = "gitlab" ]; then
  AUTH_HEADER="PRIVATE-TOKEN: $JOB_TOKEN"
  COMMIT_AUTHOR="${CI_COMMIT_AUTHOR:-}"

  # Resolve MR IID from commit SHA when MR context is absent (post-merge push pipeline)
  if [ -z "$MR_OR_PR_NUMBER" ] && [ -n "$COMMIT_SHA" ]; then
    echo -e "\033[34mNo MR IID in context. Resolving MR from commit ${COMMIT_SHA}...\033[0m"
    MR_LOOKUP_URL="${VCS_API_ENDPOINT}/projects/${PROJECT_ID_OR_REPOSITORY}/repository/commits/${COMMIT_SHA}/merge_requests"
    MR_LOOKUP_RESPONSE=$(curl -L -s -H "$AUTH_HEADER" "$MR_LOOKUP_URL" || true)
    MR_OR_PR_NUMBER=$(printf '%s' "$MR_LOOKUP_RESPONSE" \
      | jq -r '[.[] | select(.state == "merged")] | sort_by(.merged_at) | last | .iid // empty' 2>/dev/null || true)
  fi

  # Skip commenting gracefully if MR still cannot be determined
  if [ -z "$MR_OR_PR_NUMBER" ]; then
    echo -e "\033[33mNo associated MR found for this commit. Skipping comment publication.\033[0m"
    exit 0
  fi

  COMMENTS_URL="${VCS_API_ENDPOINT}/projects/${PROJECT_ID_OR_REPOSITORY}/merge_requests/${MR_OR_PR_NUMBER}/notes"

elif [ "$VCS_PROVIDER" = "github" ]; then
  AUTH_HEADER="Authorization: Bearer $JOB_TOKEN"
  COMMIT_AUTHOR="${GITHUB_ACTOR:-}"

  # One repository can hold several BrainTF instances (docs/multiple_instances.md). The workflows
  # pass two values on: BRAINTF_VARIABLE_SUFFIX, the variable suffix of the instance of this run
  # (empty for the primary instance), and BRAINTF_REPOSITORY_VARIABLES, the repository variables
  # as JSON when the text BRAINTF_SCOPE__ occurs in them and "{}" otherwise. A regular
  # installation has no scope markers and no suffix, and nothing below changes for it. Anything
  # else than one set of variables without markers is treated as a repository with additional
  # instances.
  SCOPE_MARKERS="false"
  if [ -n "${BRAINTF_REPOSITORY_VARIABLES:-}" ] && [ "$BRAINTF_REPOSITORY_VARIABLES" != "{}" ] \
    && ! printf '%s' "$BRAINTF_REPOSITORY_VARIABLES" \
      | jq -e -s 'length == 1 and (.[0] | type == "object" and (keys | any(startswith("BRAINTF_SCOPE__")) | not))' >/dev/null 2>&1; then
    SCOPE_MARKERS="true"
  fi
  # A run of an additional instance comes from a repository with scope markers, also when the
  # variables show none any more, for example in a job that is run again after the marker of the
  # instance was removed. Its pull request is checked like every other one.
  if [ -n "${BRAINTF_VARIABLE_SUFFIX:-}" ]; then
    SCOPE_MARKERS="true"
  fi

  # An additional instance reports only on the pull requests that it serves, and those runs know
  # their pull request. A run without one, for example a manual run on the branch of the
  # instance, would find a pull request through the commit, and that pull request can belong to
  # another instance. Such a run publishes nothing.
  if [ -z "$MR_OR_PR_NUMBER" ] && [ -n "${BRAINTF_VARIABLE_SUFFIX:-}" ]; then
    echo -e "\033[33mThis run has no pull request and uses an additional BrainTF instance. Skipping log upload and comment publication.\033[0m"
    exit 0
  fi

  # Resolve PR number from commit SHA when PR context is absent (post-merge push pipeline).
  # Only PRs of this repository count: in a fork the lookup also returns upstream PRs (e.g. after Sync fork).
  if [ -z "$MR_OR_PR_NUMBER" ] && [ -n "$COMMIT_SHA" ]; then
    # In a repository with additional BrainTF instances a pull request that was merged into
    # another branch belongs to the instance of that branch. Only a pull request that was merged
    # into the branch of this run counts then. In a regular installation the lookup is as before.
    MERGED_INTO_BRANCH=""
    if [ "$SCOPE_MARKERS" = "true" ]; then
      MERGED_INTO_BRANCH="${GITHUB_REF_NAME:-}"
      if [ -z "$MERGED_INTO_BRANCH" ]; then
        echo -e "\033[33mThe branch of this run is unknown, so its pull request cannot be found. Skipping log upload and comment publication.\033[0m"
        exit 0
      fi
    fi

    echo -e "\033[34mNo PR number in context. Resolving PR from commit ${COMMIT_SHA}...\033[0m"
    PR_LOOKUP_URL="${VCS_API_ENDPOINT}/repos/${BASE_REPO_NAME}/commits/${COMMIT_SHA}/pulls"
    PR_LOOKUP_RESPONSE=$(curl -L -s -H "Accept: application/vnd.github+json" -H "$AUTH_HEADER" "$PR_LOOKUP_URL" || true)
    MR_OR_PR_NUMBER=$(printf '%s' "$PR_LOOKUP_RESPONSE" \
      | jq -r --arg repo "$BASE_REPO_NAME" --arg branch "$MERGED_INTO_BRANCH" \
        '[.[] | select(.merged_at != null and .base.repo.full_name == $repo and ($branch == "" or .base.ref == $branch))] | sort_by(.merged_at) | last | .number // empty' 2>/dev/null || true)
    if ! printf '%s' "$PR_LOOKUP_RESPONSE" | jq -e 'type == "array"' >/dev/null 2>&1; then
      echo -e "\033[33mWarning: unexpected GitHub API response while looking up the PR by commit. Check the token permissions (pull requests: read).\033[0m"
    fi
  fi

  # Skip commenting gracefully if PR still cannot be determined
  if [ -z "$MR_OR_PR_NUMBER" ]; then
    echo -e "\033[33mNo associated PR found for this commit. Skipping comment publication.\033[0m"
    exit 0
  fi

  # Fail before the S3 upload if the PR number is not a positive integer
  if ! [[ "$MR_OR_PR_NUMBER" =~ ^[1-9][0-9]*$ ]]; then
    echo -e "\033[31mError: Invalid PR number: '${MR_OR_PR_NUMBER}'.\033[0m"
    exit 1
  fi

  # Skip commenting on a PR that was closed without merge; fail on API errors
  PR_STATE_RESPONSE=$(curl -L -s -w "\n%{http_code}" -H "Accept: application/vnd.github+json" -H "$AUTH_HEADER" \
    "${VCS_API_ENDPOINT}/repos/${BASE_REPO_NAME}/pulls/${MR_OR_PR_NUMBER}" || true)
  PR_STATE_HTTP_CODE=$(printf '%s' "$PR_STATE_RESPONSE" | tail -n 1)
  PR_STATE_RESPONSE=$(printf '%s' "$PR_STATE_RESPONSE" | sed '$d')
  if [ "$PR_STATE_HTTP_CODE" != "200" ]; then
    echo -e "\033[31mError: Failed to get PR ${MR_OR_PR_NUMBER} from GitHub. HTTP status code: ${PR_STATE_HTTP_CODE}\033[0m"
    exit 1
  fi
  PR_STATE=$(printf '%s' "$PR_STATE_RESPONSE" \
    | jq -r 'if .state == "closed" and (.merged_at == null) then "closed" else empty end' 2>/dev/null || true)
  if [ "$PR_STATE" = "closed" ]; then
    echo -e "\033[33mPR ${MR_OR_PR_NUMBER} is closed without merge. Skipping comment publication.\033[0m"
    exit 0
  fi

  # In a repository with additional BrainTF instances a run reports only on a pull request of its
  # own instance: the rule of scripts/resolve_instance.sh, applied to the base and head branch
  # that the pull request has now, must select the instance of this run. It does not when the
  # base branch was changed after the run started, or when a run without a pull request found
  # one that another instance serves. When the owner cannot be determined, nothing is published;
  # that includes a rule that ends with an error.
  if [ "$SCOPE_MARKERS" = "true" ]; then
    PR_BASE_REF=$(printf '%s' "$PR_STATE_RESPONSE" | jq -r '.base.ref // empty' 2>/dev/null || true)
    PR_HEAD_REF=$(printf '%s' "$PR_STATE_RESPONSE" | jq -r '.head.ref // empty' 2>/dev/null || true)
    PR_HEAD_REPOSITORY=$(printf '%s' "$PR_STATE_RESPONSE" | jq -r '.head.repo.full_name // empty' 2>/dev/null || true)
    PR_OWNER=""
    if [ -n "$PR_BASE_REF" ] && [ -n "$PR_HEAD_REF" ]; then
      PR_OWNER=$(EVENT_NAME="pull_request" HEAD_REF="$PR_HEAD_REF" BASE_REF="$PR_BASE_REF" \
        HEAD_REPOSITORY="$PR_HEAD_REPOSITORY" GITHUB_REPOSITORY="$BASE_REPO_NAME" \
        REPOSITORY_VARIABLES="$BRAINTF_REPOSITORY_VARIABLES" GITHUB_OUTPUT=/dev/stdout \
        bash "$(dirname "${BASH_SOURCE[0]}")/resolve_instance.sh" 2>/dev/null) || PR_OWNER=""
    fi
    PR_OWNER_INSTANCE=$(printf '%s\n' "$PR_OWNER" | sed -n 's/^instance=//p')
    PR_OWNER_SUFFIX=$(printf '%s\n' "$PR_OWNER" | sed -n 's/^variable_suffix=//p')
    if [ -n "${BRAINTF_VARIABLE_SUFFIX:-}" ]; then
      OWN_INSTANCE="additional"
    else
      OWN_INSTANCE="primary"
    fi
    if [ -z "$PR_OWNER_INSTANCE" ]; then
      echo -e "\033[33mThe BrainTF instance that serves PR ${MR_OR_PR_NUMBER} cannot be determined. Check the scope markers of the repository. Skipping log upload and comment publication.\033[0m"
      exit 0
    fi
    if [ "$PR_OWNER_INSTANCE" != "$OWN_INSTANCE" ] || [ "$PR_OWNER_SUFFIX" != "${BRAINTF_VARIABLE_SUFFIX:-}" ]; then
      echo -e "\033[33mPR ${MR_OR_PR_NUMBER} is not served by the BrainTF instance of this run. Skipping log upload and comment publication.\033[0m"
      exit 0
    fi
  fi

  COMMENTS_URL="${VCS_API_ENDPOINT}/repos/${BASE_REPO_NAME}/issues/${MR_OR_PR_NUMBER}/comments"
else
  echo -e "\033[31mError: Unsupported VCS_PROVIDER value: $VCS_PROVIDER. Must be 'gitlab' or 'github'.\033[0m"
  exit 1
fi

# Upload log file to S3 using AWS credentials already present in the environment
if [ "$ACTION" != "post" ] && [ -n "$AWS_S3_BUCKET" ]; then
  echo -e "\033[34mUploading $LOG_NAME to S3 bucket $AWS_S3_BUCKET in folder $MR_OR_PR_NUMBER...\033[0m"
  aws s3 cp "$LOG_FILE_PATH" "s3://$AWS_S3_BUCKET/$MR_OR_PR_NUMBER/$LOG_NAME" \
    --metadata "PULL_NUM=$MR_OR_PR_NUMBER,BASE_REPO_NAME=$BASE_REPO_NAME,BASE_REPO_OWNER=$BASE_REPO_OWNER,HEAD_BRANCH_NAME=$HEAD_BRANCH_NAME,TOOL_NAME=$TOOL_NAME,COMMIT_SHA=${COMMIT_SHA}" || {
    echo -e "\033[31mError: Failed to upload log to S3.\033[0m"
    exit 1
  }
  echo -e "\033[34mLog uploaded to S3 successfully.\033[0m"
else
  echo -e "\033[34mSkipping S3 upload (ACTION='$ACTION').\033[0m"
fi

# S3 link is only relevant when the log was actually uploaded
if [ "$ACTION" = "both" ] && [ -n "$AWS_S3_BUCKET" ]; then
  LOG_LINK_TEXT="s3://$AWS_S3_BUCKET/$MR_OR_PR_NUMBER/$LOG_NAME"
else
  LOG_LINK_TEXT="No log uploaded to S3"
fi

COMMENT_BODY=$(cat <<EOF

  :arrow_up: Job message

  ---

  The analysis process is complete for $TOOL_NAME stage

  ---

  <details><summary>Show utility outputs</summary>

  \`\`\`hcl
  $PLAIN_TEXT_LOG
  \`\`\`

  </details>

  ___

  <details><summary>Show job details</summary>

  - **Job Name:** $TOOL_NAME
  - **Merge/Pull Request Number:** $MR_OR_PR_NUMBER
  - **Commit SHA:** $COMMIT_SHA
  - **Commit Author:** $COMMIT_AUTHOR
  - **Log file:** $LOG_LINK_TEXT
  - **Console Logs:** [View the job log]($JOB_URL)

  </details>
EOF
)

# Post comment to the VCS provider (GitHub or GitLab)
if [ "$VCS_PROVIDER" = "gitlab" ]; then
  echo -e "\033[34mPosting job comment to GitLab MR $MR_OR_PR_NUMBER...\033[0m"
  HTTP_CODE=$(curl -L -s -o /dev/null -w "%{http_code}" -X POST \
    -H "$AUTH_HEADER" \
    --data-urlencode "body=$COMMENT_BODY" \
    "$COMMENTS_URL")

elif [ "$VCS_PROVIDER" = "github" ]; then
  echo -e "\033[34mPosting job comment to GitHub PR $MR_OR_PR_NUMBER...\033[0m"
  COMMENT_BODY_JSON=$(jq -n --arg body "$COMMENT_BODY" '{"body": $body}')
  HTTP_CODE=$(curl -L -s -o /dev/null -w "%{http_code}" -X POST \
    -H "Accept: application/vnd.github+json" \
    -H "$AUTH_HEADER" \
    -H "Content-Type: application/json" \
    -d "$COMMENT_BODY_JSON" \
    "$COMMENTS_URL")
else
  echo -e "\033[33mSkipping comment as the log is empty.\033[0m"
fi

# Treat any 2xx response as success
if [ "$HTTP_CODE" -lt 200 ] || [ "$HTTP_CODE" -ge 300 ]; then
  echo -e "\033[31mError: Failed to post comment to $VCS_PROVIDER. HTTP status code: $HTTP_CODE\033[0m"
  exit 1
else
  echo -e "\033[32mComment posted to $VCS_PROVIDER successfully.\033[0m"
fi
