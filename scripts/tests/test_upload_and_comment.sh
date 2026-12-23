#!/usr/bin/env bash
# Tests for the part of scripts/upload_and_comment.sh that decides on which pull request a run
# reports: whether a run without a pull request may look for one through the commit, which one
# it may take, and that a run reports only on a pull request of its own BrainTF instance.
# The last part checks that the workflows pass on what the script reads.
#
# curl and aws are replaced by doubles that record their calls, so nothing leaves the machine.
#
# Usage: bash scripts/tests/test_upload_and_comment.sh
# Needs: bash 3.2 or newer, jq.

set -u

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$TEST_DIR/../upload_and_comment.sh"

command -v jq >/dev/null 2>&1 || { echo "jq is required"; exit 2; }
[[ -f "$SCRIPT" ]] || { echo "script not found: $SCRIPT"; exit 2; }

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

PASSED=0
FAILED=0

REPOSITORY="example-org/example-repo"
API="https://api.example.test"
COMMIT="0123456789abcdef0123456789abcdef01234567"

mkdir -p "$WORK_DIR/bin"
CALLS="$WORK_DIR/calls.log"

# The double of curl records its arguments. It answers the lookup of a commit with the list in
# PULLS_OF_COMMIT (empty by default). It answers the request for a pull request with the one in
# PULL_REQUEST; by default that is one that was closed without a merge, so the script stops
# before it would upload or comment. A comment is accepted with the status 201.
cat > "$WORK_DIR/bin/curl" <<'DOUBLE'
#!/usr/bin/env bash
echo "curl $*" >> "$CALLS"
CLOSED='{"state":"closed","merged_at":null}'
for argument in "$@"; do
  case "$argument" in
    */commits/*/pulls) printf '%s' "${PULLS_OF_COMMIT:-[]}"; exit 0 ;;
    */commits/*/merge_requests) printf '[]'; exit 0 ;;
    */issues/*/comments) printf '201'; exit 0 ;;
    */pulls/[0-9]*) printf '%s\n200' "${PULL_REQUEST:-$CLOSED}"; exit 0 ;;
  esac
done
echo "unexpected request" >&2
exit 1
DOUBLE
# The double of aws records its arguments. The upload fails unless AWS_EXIT is 0.
cat > "$WORK_DIR/bin/aws" <<'DOUBLE'
#!/usr/bin/env bash
echo "aws $*" >> "$CALLS"
exit "${AWS_EXIT:-1}"
DOUBLE
chmod +x "$WORK_DIR/bin/curl" "$WORK_DIR/bin/aws"

echo "a log line" > "$WORK_DIR/tool.log"
echo "a log line" > "$WORK_DIR/plain.log"

# run_script <provider> <pull request number> <variable suffix or "unset"> [NAME=value ...]
# The optional assignments are added to the environment of the script.
# Sets RUN_EXIT, RUN_LOG and RUN_CALLS. Runs SCRIPT_UNDER_TEST, which is the script itself
# except where a test needs a copy of it.
SCRIPT_UNDER_TEST="$SCRIPT"
run_script() {
  local provider="$1" number="$2" suffix="$3"
  shift 3
  local environment=(PATH="$WORK_DIR/bin:$PATH" CALLS="$CALLS" VCS_API_ENDPOINT="$API")
  if [[ "$suffix" != "unset" ]]; then
    environment+=(BRAINTF_VARIABLE_SUFFIX="$suffix")
  fi
  if [[ $# -gt 0 ]]; then
    environment+=("$@")
  fi
  : > "$CALLS"
  RUN_LOG="$(
    cd "$WORK_DIR" && env -i "${environment[@]}" \
      bash "$SCRIPT_UNDER_TEST" "$provider" both "$WORK_DIR/tool.log" tool.log example-bucket/logs "$REPOSITORY" example-org \
      feature "$COMMIT" a-token "$REPOSITORY" 1 "$number" role TFLint "$WORK_DIR/plain.log" https://example.test/run 2>&1
  )"
  RUN_EXIT=$?
  RUN_CALLS="$(cat "$CALLS")"
}

# check <name> <condition as a string for eval>
check() {
  local name="$1"
  shift
  if "$@"; then
    PASSED=$((PASSED + 1))
    echo "ok    $name"
  else
    FAILED=$((FAILED + 1))
    echo "FAIL  $name"
    echo "      exit: $RUN_EXIT"
    echo "      log:  $RUN_LOG"
    echo "      calls: $RUN_CALLS"
  fi
}

no_calls() { [[ "$RUN_EXIT" -eq 0 && -z "$RUN_CALLS" ]]; }
says_skipped() { [[ "$RUN_LOG" == *"uses an additional BrainTF instance. Skipping log upload and comment publication."* ]]; }
looked_up_by_commit() { [[ "$RUN_EXIT" -eq 0 && "$RUN_CALLS" == *"/commits/${COMMIT}/"* && "$RUN_CALLS" != *"aws "* ]]; }
asked_for_pull_request_7() { [[ "$RUN_EXIT" -eq 0 && "$RUN_CALLS" == *"/pulls/7"* && "$RUN_CALLS" != *"/commits/"* ]]; }
not_skipped_as_additional() { [[ "$RUN_LOG" != *"additional BrainTF instance"* ]]; }

# An additional instance without a pull request: nothing is looked up, uploaded or posted.
run_script github "" "__STAGING"
check "additional instance, no pull request: no request and no upload" no_calls
check "additional instance, no pull request: the log says why" says_skipped

# The primary instance keeps the lookup through the commit, with the variable empty or unset.
run_script github "" ""
check "primary instance (empty suffix), no pull request: the commit is looked up as before" looked_up_by_commit
check "primary instance (empty suffix): not treated as an additional instance" not_skipped_as_additional
run_script github "" unset
check "regular installation (variable unset), no pull request: the commit is looked up as before" looked_up_by_commit
check "regular installation (variable unset): not treated as an additional instance" not_skipped_as_additional

# A pull request run of an additional instance goes on as before.
run_script github 7 "__STAGING"
check "additional instance with a pull request: the pull request is used" asked_for_pull_request_7
check "additional instance with a pull request: not skipped" not_skipped_as_additional

# GitLab has no additional instances; the variable changes nothing there.
run_script gitlab "" "__STAGING"
check "GitLab ignores the variable: the commit is looked up as before" looked_up_by_commit
check "GitLab ignores the variable: not skipped as an additional instance" not_skipped_as_additional

# Which pull request a run without one may take. The commit below came in through pull request
# 98, which was merged into the branch "staging", and through pull request 120, which was merged
# into "main" earlier. A third one belongs to another repository, a fourth one is not merged.
pull() { # <number> <base branch> <merged at, or null> [repository]
  local merged_at="null"
  [[ "$3" == "null" ]] || merged_at="\"$3\""
  printf '{"number":%s,"merged_at":%s,"base":{"ref":"%s","repo":{"full_name":"%s"}}}' "$1" "$merged_at" "$2" "${4:-$REPOSITORY}"
}
ONLY_STAGING="[$(pull 98 staging 2026-03-02T10:00:00Z)]"
BOTH="[$(pull 98 staging 2026-03-02T10:00:00Z),$(pull 120 main 2026-03-01T10:00:00Z)]"
FOREIGN_MAIN="[$(pull 98 staging 2026-03-02T10:00:00Z),$(pull 55 main 2026-03-03T10:00:00Z other-org/other-repo)]"
NOT_MERGED="[$(pull 77 main null)]"

# The repository variables as the workflows pass them on: "{}" without scope markers.
STAGING_MARKER='{"BRAINTF_SCOPE__STAGING":"base:staging","RUN_TFLINT_ANALYSIS":"true"}'
TICKET_MARKER='{"BRAINTF_SCOPE__TICKET_1":"head:ticket-1"}'
NO_MARKER='{"RUN_TFLINT_ANALYSIS":"true","MY_BRAINTF_SCOPE__X":"base:staging"}'

# took <number>: the script asked GitHub for exactly this pull request (the address ends a line of the calls).
took() { [[ "$RUN_EXIT" -eq 0 && "$RUN_CALLS"$'\n' == *"/pulls/$1"$'\n'* ]]; }
took_98() { took 98; }
took_120() { took 120; }
took_none() { [[ "$RUN_EXIT" -eq 0 && "$RUN_CALLS" == *"/commits/${COMMIT}/pulls"* && "$RUN_CALLS" != *"/pulls/"[0-9]* && "$RUN_CALLS" != *"aws "* ]]; }
says_no_pull_request() { [[ "$RUN_LOG" == *"No associated PR found for this commit."* ]]; }
says_branch_unknown() { [[ "$RUN_LOG" == *"The branch of this run is unknown"* ]]; }

# A regular installation takes the pull request that was merged last, whatever its branch.
run_script github "" unset PULLS_OF_COMMIT="$BOTH" GITHUB_REF_NAME=main
check "regular installation: the pull request that was merged last is taken, as before" took_98
run_script github "" "" PULLS_OF_COMMIT="$BOTH" GITHUB_REF_NAME=main BRAINTF_REPOSITORY_VARIABLES='{}'
check "no scope markers: the pull request that was merged last is taken, as before" took_98
run_script github "" "" PULLS_OF_COMMIT="$BOTH" GITHUB_REF_NAME=main BRAINTF_REPOSITORY_VARIABLES="$NO_MARKER"
check "variables without a scope marker: the pull request that was merged last is taken, as before" took_98
run_script github "" unset PULLS_OF_COMMIT="$NOT_MERGED" GITHUB_REF_NAME=main
check "a pull request that is not merged is never taken" took_none

# With additional instances the primary instance takes only a pull request of its own branch.
run_script github "" "" PULLS_OF_COMMIT="$BOTH" GITHUB_REF_NAME=main BRAINTF_REPOSITORY_VARIABLES="$STAGING_MARKER"
check "scope markers: the pull request that was merged into the branch of the run is taken" took_120
run_script github "" "" PULLS_OF_COMMIT="$ONLY_STAGING" GITHUB_REF_NAME=main BRAINTF_REPOSITORY_VARIABLES="$STAGING_MARKER"
check "scope markers: a pull request that was merged into another branch is not taken" took_none
check "scope markers: the log says that no pull request was found" says_no_pull_request
run_script github "" "" PULLS_OF_COMMIT="$ONLY_STAGING" GITHUB_REF_NAME=staging BRAINTF_REPOSITORY_VARIABLES="$TICKET_MARKER"
check "scope markers: a run on that other branch finds it" took_98
run_script github "" "" PULLS_OF_COMMIT="$FOREIGN_MAIN" GITHUB_REF_NAME=main BRAINTF_REPOSITORY_VARIABLES="$STAGING_MARKER"
check "scope markers: a pull request of another repository still does not count" took_none
run_script github "" "" PULLS_OF_COMMIT="$BOTH" BRAINTF_REPOSITORY_VARIABLES="$STAGING_MARKER"
check "scope markers and an unknown branch: nothing is looked up or uploaded" no_calls
check "scope markers and an unknown branch: the log says why" says_branch_unknown
run_script github "" "" PULLS_OF_COMMIT="$BOTH" GITHUB_REF_NAME=main BRAINTF_REPOSITORY_VARIABLES='not json'
check "variables that cannot be read count as scope markers: only the branch of the run" took_120

# A run that knows its pull request never uses the lookup.
run_script github 7 "" PULLS_OF_COMMIT="$BOTH" GITHUB_REF_NAME=main BRAINTF_REPOSITORY_VARIABLES="$STAGING_MARKER"
check "scope markers with a pull request: the pull request is used" asked_for_pull_request_7

# A run reports only on a pull request of its own instance. The answer of GitHub for the pull
# request says which base and head branch it has now.
pull_request() { # <state> <merged at, or null> <base branch> <head branch> [head repository]
  local merged_at="null"
  [[ "$2" == "null" ]] || merged_at="\"$2\""
  printf '{"state":"%s","merged_at":%s,"base":{"ref":"%s"},"head":{"ref":"%s","repo":{"full_name":"%s"}}}' \
    "$1" "$merged_at" "$3" "$4" "${5:-$REPOSITORY}"
}
STEP_OUTPUT="$WORK_DIR/step_output"
# report_run <pull request number> <variable suffix or "unset"> <answer for the pull request> [NAME=value ...]
report_run() {
  local number="$1" suffix="$2" answer="$3"
  shift 3
  : > "$STEP_OUTPUT"
  run_script github "$number" "$suffix" AWS_EXIT=0 PULL_REQUEST="$answer" GITHUB_OUTPUT="$STEP_OUTPUT" "$@"
}
reported_on() { [[ "$RUN_EXIT" -eq 0 && "$RUN_CALLS" == *"aws s3 cp "*"/$1/tool.log"* && "$RUN_CALLS" == *"-X POST"*"/issues/$1/comments"* ]]; }
reported_on_7() { reported_on 7; }
not_served() {
  [[ "$RUN_EXIT" -eq 0 && "$RUN_CALLS" != *"aws "* && "$RUN_CALLS" != *"-X POST"* \
    && "$RUN_LOG" == *"is not served by the BrainTF instance of this run. Skipping log upload and comment publication."* ]]
}
owner_unknown() {
  [[ "$RUN_EXIT" -eq 0 && "$RUN_CALLS" != *"aws "* && "$RUN_CALLS" != *"-X POST"* \
    && "$RUN_LOG" == *"The BrainTF instance that serves PR 7 cannot be determined."*"Skipping log upload and comment publication."* ]]
}
step_output_untouched() { [[ ! -s "$STEP_OUTPUT" ]]; }

report_run 7 unset "$(pull_request open null staging feature-x)"
check "regular installation: a pull request into any branch is reported on, as before" reported_on_7
report_run 7 "" "$(pull_request open null staging feature-x)" BRAINTF_REPOSITORY_VARIABLES='{}'
check "no scope markers: a pull request into any branch is reported on, as before" reported_on_7

report_run 7 "__STAGING" "$(pull_request open null staging feature-x)" BRAINTF_REPOSITORY_VARIABLES="$STAGING_MARKER"
check "additional instance: its own pull request is reported on" reported_on_7
check "the check of the owner writes nothing into the outputs of the step" step_output_untouched
report_run 7 "__STAGING" "$(pull_request open null main feature-x)" BRAINTF_REPOSITORY_VARIABLES="$STAGING_MARKER"
check "additional instance: a pull request whose base branch was changed to main is left alone" not_served
report_run 7 "" "$(pull_request open null main feature-x)" BRAINTF_REPOSITORY_VARIABLES="$STAGING_MARKER"
check "primary instance: a pull request into main is reported on" reported_on_7
report_run 7 "" "$(pull_request open null staging feature-x)" BRAINTF_REPOSITORY_VARIABLES="$STAGING_MARKER"
check "primary instance: a pull request whose base branch was changed to that of an instance is left alone" not_served
report_run 7 "" "$(pull_request open null release feature-x)" BRAINTF_REPOSITORY_VARIABLES="$STAGING_MARKER"
check "primary instance: a pull request that no instance serves is left alone" not_served
report_run 7 "__OTHER" "$(pull_request open null staging feature-x)" BRAINTF_REPOSITORY_VARIABLES="$STAGING_MARKER"
check "additional instance: a pull request of another additional instance is left alone" not_served

report_run 7 "__TICKET_1" "$(pull_request open null staging ticket-1)" BRAINTF_REPOSITORY_VARIABLES="$TICKET_MARKER"
check "instance of a head branch: the pull request stays its own when the base branch changes" reported_on_7
report_run 7 "" "$(pull_request open null main ticket-1 someone-else/example-repo)" BRAINTF_REPOSITORY_VARIABLES="$TICKET_MARKER"
check "primary instance: a pull request from a fork with the branch name of an instance is its own" reported_on_7
report_run 7 "" "$(pull_request open null main ticket-1)" BRAINTF_REPOSITORY_VARIABLES="$TICKET_MARKER"
check "primary instance: a pull request from the branch of an instance is left alone" not_served

# After a merge into main the run for the push finds the pull request through the commit.
report_run "" "" "$(pull_request closed 2026-03-01T10:00:00Z main feature-x)" \
  PULLS_OF_COMMIT="[$(pull 130 main 2026-03-01T10:00:00Z)]" GITHUB_REF_NAME=main BRAINTF_REPOSITORY_VARIABLES="$TICKET_MARKER"
reported_on_130() { reported_on 130; }
check "primary instance after a merge: its own merged pull request is reported on" reported_on_130
report_run "" "" "$(pull_request closed 2026-03-01T10:00:00Z main ticket-1)" \
  PULLS_OF_COMMIT="[$(pull 130 main 2026-03-01T10:00:00Z)]" GITHUB_REF_NAME=main BRAINTF_REPOSITORY_VARIABLES="$TICKET_MARKER"
check "primary instance after a merge: a pull request that the instance of its head branch served is left alone" not_served

# The branches that count are those that the pull request has now. The run below started for a
# pull request into "staging" (the variables of the event still say so) that targets "main" now.
report_run 7 "__STAGING" "$(pull_request open null main feature-x)" BRAINTF_REPOSITORY_VARIABLES="$STAGING_MARKER" \
  GITHUB_EVENT_NAME=pull_request GITHUB_BASE_REF=staging GITHUB_HEAD_REF=feature-x GITHUB_REF_NAME=7/merge \
  EVENT_NAME=pull_request BASE_REF=staging HEAD_REF=feature-x REF_NAME=7/merge REF_TYPE=branch
check "additional instance: the base branch of the event does not count" not_served
report_run 7 "" "$(pull_request open null staging feature-x)" BRAINTF_REPOSITORY_VARIABLES="$STAGING_MARKER" \
  GITHUB_EVENT_NAME=pull_request GITHUB_BASE_REF=main GITHUB_HEAD_REF=feature-x GITHUB_REF_NAME=7/merge \
  EVENT_NAME=pull_request BASE_REF=main HEAD_REF=feature-x REF_NAME=7/merge REF_TYPE=branch
check "primary instance: the base branch of the event does not count" not_served
report_run 7 "__TICKET_1" "$(pull_request open null staging ticket-1)" BRAINTF_REPOSITORY_VARIABLES="$TICKET_MARKER" \
  GITHUB_EVENT_NAME=pull_request GITHUB_BASE_REF=staging GITHUB_HEAD_REF=another-branch \
  EVENT_NAME=pull_request BASE_REF=staging HEAD_REF=another-branch
check "instance of a head branch: the head branch of the event does not count" reported_on_7

# A run of an additional instance comes from a repository with scope markers. Its pull request
# is checked also when the variables show no marker any more, for example in a job that is run
# again after the marker of the instance was removed. Such a run publishes nothing.
report_run 7 "__STAGING" "$(pull_request open null staging feature-x)" BRAINTF_REPOSITORY_VARIABLES='{}'
check "additional instance without scope markers: a pull request into its old branch is left alone" not_served
report_run 7 "__STAGING" "$(pull_request open null main feature-x)" BRAINTF_REPOSITORY_VARIABLES='{}'
check "additional instance without scope markers: a pull request into main is left alone" not_served
report_run 7 "__STAGING" "$(pull_request open null staging feature-x)" BRAINTF_REPOSITORY_VARIABLES="$NO_MARKER"
check "additional instance, variables without a scope marker: the pull request is left alone" not_served
report_run 7 "__STAGING" "$(pull_request open null staging feature-x)"
check "additional instance, variables not passed on: the pull request is left alone" not_served
report_run 7 "__STAGING" "$(pull_request open null staging feature-x)" BRAINTF_REPOSITORY_VARIABLES=
check "additional instance, empty variables: the pull request is left alone" not_served

# When the owner cannot be determined, nothing is published.
report_run 7 "" "$(pull_request open null main feature-x)" BRAINTF_REPOSITORY_VARIABLES='{"BRAINTF_SCOPE__BAD":"staging"}'
check "an invalid scope marker: nothing is published" owner_unknown
report_run 7 "" "$(pull_request open null main feature-x)" BRAINTF_REPOSITORY_VARIABLES='not json'
check "variables that cannot be read: nothing is published" owner_unknown
report_run 7 "" "$(pull_request open null main feature-x)" BRAINTF_REPOSITORY_VARIABLES='["BRAINTF_SCOPE__STAGING"]'
check "variables that are a list: nothing is published" owner_unknown
report_run 7 "" "$(pull_request open null main feature-x)" BRAINTF_REPOSITORY_VARIABLES='null'
check "variables that are null: nothing is published" owner_unknown
report_run 7 "" "$(pull_request open null main feature-x)" BRAINTF_REPOSITORY_VARIABLES='{"BRAINTF_SCOPE__STAGING":"base:staging"} {}'
check "variables that are two documents: nothing is published" owner_unknown
report_run 7 "" '{"state":"open","merged_at":null}' BRAINTF_REPOSITORY_VARIABLES="$STAGING_MARKER"
check "an answer without the branches of the pull request: nothing is published" owner_unknown
report_run 7 "" '{"state":"open","merged_at":null,"base":{"ref":"main"}}' BRAINTF_REPOSITORY_VARIABLES="$STAGING_MARKER"
check "an answer without the head branch of the pull request: nothing is published" owner_unknown
report_run 7 "" '{"state":"open","merged_at":null,"head":{"ref":"feature-x","repo":{"full_name":"example-org/example-repo"}}}' \
  BRAINTF_REPOSITORY_VARIABLES="$STAGING_MARKER"
check "an answer without the base branch of the pull request: nothing is published" owner_unknown

# The result of the rule counts only when scripts/resolve_instance.sh succeeded. A copy of the
# script under test runs next to a double of that script, which prints a result and then ends
# with the status in RESOLVER_EXIT.
mkdir -p "$WORK_DIR/copy"
cp "$SCRIPT" "$WORK_DIR/copy/upload_and_comment.sh"
cat > "$WORK_DIR/copy/resolve_instance.sh" <<'DOUBLE'
#!/usr/bin/env bash
printf 'instance=primary\nvariable_suffix=\n' >> "$GITHUB_OUTPUT"
exit "$RESOLVER_EXIT"
DOUBLE
SCRIPT_UNDER_TEST="$WORK_DIR/copy/upload_and_comment.sh"
report_run 7 "" "$(pull_request open null main feature-x)" BRAINTF_REPOSITORY_VARIABLES="$STAGING_MARKER" RESOLVER_EXIT=0
check "the rule succeeded: its result is used" reported_on_7
report_run 7 "" "$(pull_request open null main feature-x)" BRAINTF_REPOSITORY_VARIABLES="$STAGING_MARKER" RESOLVER_EXIT=1
check "the rule failed after it printed a result: nothing is published" owner_unknown
SCRIPT_UNDER_TEST="$SCRIPT"

# The workflows pass on what the script reads. Without these lines every check above is void,
# and no other test would notice.
WORKFLOWS="$TEST_DIR/../../.github/workflows"
# lines_with <file> <text>: how many lines are the text, with or without a comment behind it.
lines_with() {
  awk -v text="$2" '$0 == text || index($0, text " #") == 1 { n++ } END { print n + 0 }' "$1"
}
# steps_with <file> <text>: the numbers of the steps that have a line with the text.
steps_with() {
  awk -v text="$2" '/^      - / { step++ } index($0, text) { print step + 0 }' "$1"
}
# The expressions of GitHub Actions below are meant literally.
# shellcheck disable=SC2016
SUFFIX_LINE='BRAINTF_VARIABLE_SUFFIX: ${{ inputs.variable-suffix }}'
VARIABLES_LINE="BRAINTF_REPOSITORY_VARIABLES: \${{ contains(toJSON(vars), 'BRAINTF_SCOPE__') && toJSON(vars) || '{}' }}"
for workflow in run-scanner.yml run-terraform.yml; do
  # The step that calls the script, as a number. The values must be set for this step.
  SCRIPT_STEP="$(steps_with "$WORKFLOWS/$workflow" 'scripts/upload_and_comment.sh"')"
  for line in "$SUFFIX_LINE" "$VARIABLES_LINE"; do
    if [[ "$(lines_with "$WORKFLOWS/$workflow" "          ${line}")" -eq 1 ]] \
      && [[ "$SCRIPT_STEP" =~ ^[0-9]+$ && "$(steps_with "$WORKFLOWS/$workflow" "          ${line}")" == "$SCRIPT_STEP" ]]; then
      PASSED=$((PASSED + 1))
      echo "ok    $workflow passes ${line%%:*} to the script"
    else
      FAILED=$((FAILED + 1))
      echo "FAIL  $workflow does not pass ${line%%:*} exactly once to the step that calls the script"
    fi
  done
done
# Every variable and the token are read with the suffix of the instance of the run. A read
# without it, such as vars.NAME, takes the value of the primary instance for every run. An
# expression can say the same in many ways (VARS.NAME, vars['NAME'], fromJSON(toJSON(vars)).NAME),
# so the check does not look for wrong forms. It knows the forms that the workflows use, takes
# them out of the text, and after that no line but a comment may name "vars" or "secrets".
# other_reads <workflow file> <suffix of the run> <read of the token>: prints the lines that
# still name one of the two.
other_reads() {
  local line form
  local -a accepted=(
    "vars[format('NAME{0}', $2)]"
    "\${{ contains(toJSON(vars), 'BRAINTF_SCOPE__') && toJSON(vars) || '{}' }}"
    "contains(toJSON(vars), 'BRAINTF_SCOPE__')"
    "$3"
  )
  grep -v '^[[:space:]]*#' "$1" | sed "s/vars\[format('[A-Z][A-Z0-9_]*{0}'/vars[format('NAME{0}'/g" \
    | while IFS= read -r line; do
      # The key under which a workflow declares or passes its secrets is no read.
      [[ "$line" == "    secrets:" ]] && continue
      for form in "${accepted[@]}"; do
        line=${line//"$form"/}
      done
      printf '%s\n' "$line"
    done | grep -iE '(^|[^A-Za-z0-9_-])(vars|secrets)([^A-Za-z0-9_-]|$)'
}
for workflow in pipeline.yml run-scanner.yml run-terraform.yml; do
  if [[ "$workflow" == "pipeline.yml" ]]; then
    OTHER_READS="$(other_reads "$WORKFLOWS/$workflow" 'needs.setup.outputs.variable-suffix' \
      "secrets[format('JOB_TOKEN{0}', needs.setup.outputs.variable-suffix)]")"
  else
    OTHER_READS="$(other_reads "$WORKFLOWS/$workflow" 'inputs.variable-suffix' "\${{ secrets.job-token }}")"
  fi
  SUFFIX_READS="$(grep -cF "vars[format('" "$WORKFLOWS/$workflow")"
  if [[ -z "$OTHER_READS" && "$SUFFIX_READS" -gt 0 ]]; then
    PASSED=$((PASSED + 1))
    echo "ok    $workflow reads the variables and the token only with the suffix of the instance"
  else
    FAILED=$((FAILED + 1))
    echo "FAIL  $workflow: $SUFFIX_READS lines read a variable with the suffix of the instance; these lines read a variable or a secret in another way:"
    printf '%s\n' "${OTHER_READS:-(none)}" | sed 's/^/      /'
  fi
done
# Every job of pipeline.yml that calls one of the two workflows names the instance of the run.
CALLS_OF_WORKFLOWS="$(grep -cE '^    uses: \./\.github/workflows/run-(scanner|terraform)\.yml$' "$WORKFLOWS/pipeline.yml")"
# shellcheck disable=SC2016
SUFFIX_INPUTS="$(grep -cF -- '      variable-suffix: ${{ needs.setup.outputs.variable-suffix }}' "$WORKFLOWS/pipeline.yml")"
TOKEN_SECRETS="$(grep -cF -- "      job-token: \${{ secrets[format('JOB_TOKEN{0}', needs.setup.outputs.variable-suffix)] }}" "$WORKFLOWS/pipeline.yml")"
if [[ "$CALLS_OF_WORKFLOWS" -gt 0 && "$SUFFIX_INPUTS" -eq "$CALLS_OF_WORKFLOWS" && "$TOKEN_SECRETS" -eq "$CALLS_OF_WORKFLOWS" ]]; then
  PASSED=$((PASSED + 1))
  echo "ok    pipeline.yml passes the variable suffix and the token of the instance to all $CALLS_OF_WORKFLOWS jobs"
else
  FAILED=$((FAILED + 1))
  echo "FAIL  pipeline.yml: $CALLS_OF_WORKFLOWS jobs call the workflows, $SUFFIX_INPUTS pass the variable suffix, $TOKEN_SECRETS pass the token of the instance"
fi
# A job gets the outputs and the result of another job only when it names that job under
# "needs". Without the name the expression is empty and nothing fails: the suffix of the
# instance would be empty, and the job would read the variables and the token of the primary
# instance for every run.
# needs_of_jobs <gaps|reads> <workflow file, or - for standard input>: "gaps" prints every job
# that reads from a job it does not name, and every read in a form that this check does not
# know; "reads" prints "<job> <job it reads from>" for everything that the check has seen.
needs_of_jobs() {
  awk -v mode="$1" -v quote="'" '
    function report(   name) {
      for (name in used) {
        if (mode == "reads") {
          printf "%s %s\n", job, name
        } else if (!(name in listed)) {
          printf "job %s reads needs.%s and does not name %s under needs\n", job, name, name
        }
      }
      split("", used)
      split("", listed)
    }
    /^[^ \t#]/ { if (in_jobs) report(); in_jobs = ($0 ~ /^jobs:/); in_needs = 0; next }
    !in_jobs || /^[ \t]*#/ { next }
    /^  [A-Za-z0-9_-]+:/ { report(); job = $1; sub(/:.*$/, "", job); in_needs = 0; next }
    /^    needs:/ {
      in_needs = 1
      rest = $0
      sub(/^    needs:/, "", rest)
      sub(/#.*$/, "", rest)
      gsub("[][,\"" quote "]", " ", rest)
      count = split(rest, parts, " ")
      for (i = 1; i <= count; i++) listed[tolower(parts[i])] = 1
      next
    }
    in_needs && /^ +- / {
      name = $0
      sub(/^ +- +/, "", name)
      sub(/[ \t]*(#.*)?$/, "", name)
      gsub("[\"" quote "]", "", name)
      listed[tolower(name)] = 1
      next
    }
    { in_needs = 0 }
    {
      line = " " tolower($0)
      if (line ~ /[^a-z0-9_.-]needs[ \t]*\[/ && mode == "gaps") {
        printf "job %s reads needs in a form that this check does not know: %s\n", job, $0
      }
      while (match(line, /[^a-z0-9_.-]needs\.[a-z0-9_-]+/)) {
        name = substr(line, RSTART, RLENGTH)
        sub(/^.*needs\./, "", name)
        used[name] = 1
        line = substr(line, RSTART + RLENGTH)
      }
    }
    END { if (in_jobs) report() }
  ' "$2"
}
NEEDS_GAPS="$(for workflow in pipeline.yml run-scanner.yml run-terraform.yml; do
  needs_of_jobs gaps "$WORKFLOWS/$workflow" | sed "s/^/$workflow: /"
done)"
# The check must have seen the read of every job that calls one of the two workflows; a check
# that sees no read finds no gap either.
READS_FROM_SETUP="$(needs_of_jobs reads "$WORKFLOWS/pipeline.yml" | grep -c ' setup$')"
if [[ -z "$NEEDS_GAPS" && "$CALLS_OF_WORKFLOWS" -gt 0 && "$READS_FROM_SETUP" -ge "$CALLS_OF_WORKFLOWS" ]]; then
  PASSED=$((PASSED + 1))
  echo "ok    every job names the jobs that it reads from under needs ($READS_FROM_SETUP jobs read from the job setup)"
else
  FAILED=$((FAILED + 1))
  echo "FAIL  jobs must name the jobs that they read from under needs; $READS_FROM_SETUP jobs of pipeline.yml read from the job setup, $CALLS_OF_WORKFLOWS call the workflows:"
  printf '%s\n' "${NEEDS_GAPS:-(no gap found)}" | sed 's/^/      /'
fi

echo
echo "passed: $PASSED  failed: $FAILED"
[[ "$FAILED" -eq 0 ]]
