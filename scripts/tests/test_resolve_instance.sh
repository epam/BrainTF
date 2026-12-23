#!/usr/bin/env bash
# Tests for scripts/resolve_instance.sh.
#
# Runs every case of routing_cases.json that applies to the pipeline, plus a few checks of the
# script itself (output format, unusual input, shell-injection attempts in branch names).
#
# Usage: bash scripts/tests/test_resolve_instance.sh
# Needs: bash 3.2 or newer, jq.

set -u

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$TEST_DIR/../resolve_instance.sh"
CASES="$TEST_DIR/routing_cases.json"

command -v jq >/dev/null 2>&1 || { echo "jq is required"; exit 2; }
[[ -f "$SCRIPT" ]] || { echo "script not found: $SCRIPT"; exit 2; }
[[ -f "$CASES" ]] || { echo "cases not found: $CASES"; exit 2; }

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

PASSED=0
FAILED=0

# run_script <event> <head_ref> <head_repository> <base_ref> <ref_name> <ref_type> <repository> <variables json>
# Sets RUN_EXIT, RUN_OUTPUT (content of the output file) and RUN_LOG (stdout and stderr).
run_script() {
  local output_file="$WORK_DIR/github_output"
  : > "$output_file"
  RUN_LOG="$(
    cd "$WORK_DIR" && env -i PATH="$PATH" \
      EVENT_NAME="$1" HEAD_REF="$2" HEAD_REPOSITORY="$3" BASE_REF="$4" \
      REF_NAME="$5" REF_TYPE="$6" GITHUB_REPOSITORY="$7" REPOSITORY_VARIABLES="$8" \
      GITHUB_OUTPUT="$output_file" \
      bash "$SCRIPT" 2>&1
  )"
  RUN_EXIT=$?
  RUN_OUTPUT="$(cat "$output_file")"
}

# check <name> <expected: primary|none|error|KEY>
check() {
  local name="$1" expect="$2" expected_exit expected_output
  case "$expect" in
    error)
      expected_exit=1
      expected_output=""
      ;;
    none)
      expected_exit=0
      expected_output=$'instance=out-of-scope\nvariable_suffix='
      ;;
    primary)
      expected_exit=0
      expected_output=$'instance=primary\nvariable_suffix='
      ;;
    *)
      expected_exit=0
      expected_output=$'instance=additional\nvariable_suffix=__'"$expect"
      ;;
  esac

  if [[ "$RUN_EXIT" -eq "$expected_exit" && "$RUN_OUTPUT" == "$expected_output" ]]; then
    PASSED=$((PASSED + 1))
    echo "ok    $name -> $expect"
  else
    FAILED=$((FAILED + 1))
    echo "FAIL  $name -> expected $expect (exit $expected_exit), got exit $RUN_EXIT"
    echo "      output: $(printf '%s' "$RUN_OUTPUT" | tr '\n' ' ')"
    echo "      log:    $(printf '%s' "$RUN_LOG" | tr '\n' ' ')"
  fi
}

# 1. The reference cases.
REPOSITORY="$(jq -r '.repository' "$CASES")"
DEFAULT_MARKERS="$(jq -c '.default_markers' "$CASES")"
CASE_COUNT="$(jq '[.cases[] | select(.applies_to | index("pipeline"))] | length' "$CASES")"

for ((i = 0; i < CASE_COUNT; i++)); do
  CASE="$(jq -c --argjson i "$i" '[.cases[] | select(.applies_to | index("pipeline"))][$i]' "$CASES")"
  field() { jq -r --arg name "$1" '.[$name] // ""' <<<"$CASE"; }
  MARKERS="$(jq -c --argjson default "$DEFAULT_MARKERS" 'if has("markers") then .markers else $default end' <<<"$CASE")"

  run_script "$(field event)" "$(field head_ref)" "$(field head_repo)" "$(field base_ref)" \
    "$(field ref_name)" "branch" "$REPOSITORY" "$MARKERS"
  check "case $(field id): $(field title)" "$(field expect)"
done

# 2. Checks of the script itself.
MARKERS='{"BRAINTF_SCOPE__STAGING":"base:staging","BRAINTF_SCOPE__TICKET_1":"head:ticket-1","RUN_TERRAFORM_PLAN":"true"}'

run_script pull_request feature-x "$REPOSITORY" main "" branch "$REPOSITORY" ""
check "empty variable set is read as no markers" primary

run_script pull_request feature-x "$REPOSITORY" main "" branch "$REPOSITORY" "not json"
check "variables that are not JSON stop the run" error

run_script "" feature-x "$REPOSITORY" main "" branch "$REPOSITORY" "$MARKERS"
check "missing event name stops the run" error

run_script push "" "" "" staging tag "$REPOSITORY" "$MARKERS"
check "a tag named like a scoped branch belongs to the primary instance" primary

run_script pull_request ticket-1 "Example-Org/Example-Repo" main "" branch "$REPOSITORY" "$MARKERS"
check "repository names are compared without case" TICKET_1

run_script pull_request Ticket-1 "$REPOSITORY" release "" branch "$REPOSITORY" "$MARKERS"
check "branch names are compared with case" none

run_script pull_request ticket-1 "$REPOSITORY" staging "" branch "$REPOSITORY" \
  '{"BRAINTF_SCOPE__staging":"base:staging"}'
check "lower-case marker name is rejected" error

run_script pull_request feature-x "$REPOSITORY" main "" branch "$REPOSITORY" \
  '{"BRAINTF_SCOPE__A":"base:staging\nbase:other"}'
check "marker value with a line break is rejected" error

run_script schedule "" "" "" main branch "$REPOSITORY" "$MARKERS"
check "other events follow the rule for a branch" primary

# 3. Branch names are data: nothing in them may be executed or change the result.
CANARY="$WORK_DIR/canary"
# The names below are meant literally, so they are single-quoted on purpose.
# shellcheck disable=SC2016
for name in '$(touch canary)' '`touch canary`' 'a";touch canary;"' "a';touch canary;'" 'a|touch canary' \
  'a&&touch canary' '${IFS}touch${IFS}canary' 'staging" or "1"=="1' 'a\nstaging' '*' '-n'; do
  run_script pull_request "$name" "$REPOSITORY" "$name" "" branch "$REPOSITORY" "$MARKERS"
  check "hostile branch name $name" none
  run_script workflow_dispatch "" "" "" "$name" branch "$REPOSITORY" "$MARKERS"
  check "hostile ref name $name" primary
done
if [[ -e "$CANARY" ]]; then
  FAILED=$((FAILED + 1))
  echo "FAIL  a branch name was executed (canary file exists)"
else
  PASSED=$((PASSED + 1))
  echo "ok    no branch name was executed"
fi

# A marker value with shell characters is a configuration error, and it is never executed.
# shellcheck disable=SC2016
run_script pull_request '$(touch canary)' "$REPOSITORY" main "" branch "$REPOSITORY" \
  '{"BRAINTF_SCOPE__ODD":"head:$(touch canary)"}'
check "marker value with shell characters is rejected" error
[[ -e "$CANARY" ]] && { FAILED=$((FAILED + 1)); echo "FAIL  a marker value was executed"; }

# A marker value is valid when Terraform accepts it as instance_scope. Examples of both kinds;
# terraform/main_module/tests/instances.tftest.hcl has the examples for the Terraform side.
for value in 'base:release/1.2_x-y' 'head:0-day' 'base:A'; do
  run_script pull_request feature-x "$REPOSITORY" main "" branch "$REPOSITORY" "{\"BRAINTF_SCOPE__OK\":\"${value}\"}"
  check "marker value ${value} is accepted" primary
done
# shellcheck disable=SC2016
for value in 'base:-x' 'base:.x' 'head:/x' 'base:_x' 'head:_x' 'base:a b' 'base:a?' 'base:a+b' 'base:a@b' \
  'base:a~b' 'base:a:b' $'base:d\xc3\xa9velop' 'base:${x}' 'base:' 'head:' 'tail:x' 'BASE:x' 'xbase:a'; do
  run_script pull_request feature-x "$REPOSITORY" main "" branch "$REPOSITORY" "{\"BRAINTF_SCOPE__NO\":\"${value}\"}"
  check "marker value ${value} is rejected" error
done
# A valid value after a line break is no valid value. The value is written as JSON here.
run_script pull_request feature-x "$REPOSITORY" main "" branch "$REPOSITORY" '{"BRAINTF_SCOPE__NO":"x\nbase:a"}'
check "marker value with a line break before base: is rejected" error
if [[ "$RUN_LOG" == *"BRAINTF_SCOPE__NO: the value must be"* ]]; then
  PASSED=$((PASSED + 1))
  echo "ok    it is the value that is refused, not the JSON"
else
  FAILED=$((FAILED + 1))
  echo "FAIL  the value with a line break was not refused as a value: $(printf '%s' "$RUN_LOG" | tr '\n' ' ')"
fi

# The examples cannot show that no other character is accepted. Here every character from code
# 1 to 127 stands first, last and in the middle of a branch name, and so do a few characters
# beyond ASCII that a pattern with "any letter" or "any digit" would accept: letters and digits
# of other scripts, and a line separator. There is one marker per character in a single run,
# because the script names every marker whose value it refuses. The expected names come from a
# plain list of the accepted characters and not from a pattern.
FIRST_CHARACTERS='ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789'
LATER_CHARACTERS="${FIRST_CHARACTERS}._/-"
CHARACTER_CODES="$(jq -c -n '[range(1; 128), 128, 170, 181, 233, 1076, 1633, 8232, 65297, 65313]')"
# check_characters <position> <accepted characters> <text before the character> <text after it>
check_characters() {
  local position="$1" accepted="$2" variables expected refused
  variables="$(jq -c -n --argjson codes "$CHARACTER_CODES" --arg before "$3" --arg after "$4" \
    '[$codes[] | {key: "BRAINTF_SCOPE__C\(.)", value: ($before + ([.] | implode) + $after)}] | from_entries')"
  expected="$(jq -r -n --argjson codes "$CHARACTER_CODES" --arg accepted "$accepted" \
    '[$codes[] | select(([.] | implode) as $c | ($accepted | index($c)) == null)] | join(" ")')"
  run_script pull_request feature-x "$REPOSITORY" main "" branch "$REPOSITORY" "$variables"
  refused="$(printf '%s\n' "$RUN_LOG" \
    | sed -n 's/^ - BRAINTF_SCOPE__C\([0-9]*\): the value must be .*/\1/p' | sort -n | tr '\n' ' ')"
  refused="${refused% }"
  if [[ "$RUN_EXIT" -eq 1 && -n "$expected" && "$refused" == "$expected" ]]; then
    PASSED=$((PASSED + 1))
    echo "ok    every ASCII character and some beyond, $position in a branch name: only the documented ones are accepted"
  else
    FAILED=$((FAILED + 1))
    echo "FAIL  every ASCII character and some beyond, $position in a branch name (exit $RUN_EXIT)"
    echo "      codes that must be refused: $expected"
    echo "      codes that were refused:    $refused"
  fi
}
check_characters first "$FIRST_CHARACTERS" 'base:' 'x'
check_characters last "$LATER_CHARACTERS" 'head:x' ''
check_characters "in the middle" "$LATER_CHARACTERS" 'base:x' 'y'
# The accepted characters together, each first and last in a branch name, are no error.
ACCEPTED_VALUES="$(jq -c -n --arg first "$FIRST_CHARACTERS" --arg later "$LATER_CHARACTERS" \
  '[($first | explode[] | {key: "BRAINTF_SCOPE__F\(.)", value: ("base:" + ([.] | implode) + "x")}),
    ($later | explode[] | {key: "BRAINTF_SCOPE__L\(.)", value: ("head:x" + ([.] | implode))})] | from_entries')"
run_script pull_request feature-x "$REPOSITORY" main "" branch "$REPOSITORY" "$ACCEPTED_VALUES"
check "every accepted character, first and last in a branch name" primary

# 4. The pipeline gives the script its input in one step and hands the result on to the other
# jobs. Without these lines a run would use the primary instance, or none, whatever the markers
# say, and no other test would notice.
PIPELINE="$TEST_DIR/../../.github/workflows/pipeline.yml"
# lines_with <text>: how many lines of the pipeline are the text, with or without a comment behind it.
lines_with() {
  awk -v text="$1" '$0 == text || index($0, text " #") == 1 { n++ } END { print n + 0 }' "$PIPELINE"
}
# steps_with <text>: the numbers of the steps of the pipeline that have a line with the text.
steps_with() {
  awk -v text="$1" '/^      - / { step++ } index($0, text) { print step + 0 }' "$PIPELINE"
}
# The expressions of GitHub Actions below are meant literally.
# shellcheck disable=SC2016
RESOLVE_STEP="$(steps_with '        run: bash "$GITHUB_WORKSPACE/scripts/resolve_instance.sh"')"
# shellcheck disable=SC2016
for line in \
  '        id: resolve-instance' \
  '          EVENT_NAME: ${{ github.event_name }}' \
  '          HEAD_REF: ${{ github.head_ref }}' \
  '          BASE_REF: ${{ github.base_ref }}' \
  '          HEAD_REPOSITORY: ${{ github.event.pull_request.head.repo.full_name }}' \
  '          REF_NAME: ${{ github.ref_name }}' \
  '          REF_TYPE: ${{ github.ref_type }}' \
  "          REPOSITORY_VARIABLES: \${{ contains(toJSON(vars), 'BRAINTF_SCOPE__') && toJSON(vars) || '{}' }}"; do
  name="${line#"${line%%[! ]*}"}"
  if [[ "$RESOLVE_STEP" =~ ^[0-9]+$ && "$(lines_with "$line")" -eq 1 && "$(steps_with "$line")" == "$RESOLVE_STEP" ]]; then
    PASSED=$((PASSED + 1))
    echo "ok    pipeline.yml: the step that runs the script has ${name%%:*}"
  else
    FAILED=$((FAILED + 1))
    echo "FAIL  pipeline.yml: the step that runs the script does not have exactly this line: ${name}"
  fi
done
# shellcheck disable=SC2016
for line in \
  '      instance: ${{ steps.resolve-instance.outputs.instance }}' \
  '      variable-suffix: ${{ steps.resolve-instance.outputs.variable_suffix }}' \
  '      variable-suffix: ${{ needs.validate-work-dirs.outputs.variable-suffix }}'; do
  name="${line#"${line%%[! ]*}"}"
  if [[ "$(lines_with "$line")" -eq 1 ]]; then
    PASSED=$((PASSED + 1))
    echo "ok    pipeline.yml hands on: ${name}"
  else
    FAILED=$((FAILED + 1))
    echo "FAIL  pipeline.yml does not have exactly one job output: ${name}"
  fi
done

echo
echo "passed: $PASSED  failed: $FAILED"
[[ "$FAILED" -eq 0 ]]
