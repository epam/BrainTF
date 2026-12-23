#!/usr/bin/env bash
# Decides which BrainTF instance serves the current pipeline run.
#
# One repository can hold several BrainTF instances (docs/multiple_instances.md). Every
# additional instance publishes a scope marker: a repository variable BRAINTF_SCOPE__<KEY> with
# the value "base:<branch>" (pull requests into the branch) or "head:<branch>" (pull requests
# from the branch). The primary instance has no marker and serves everything else that targets
# the main branch.
#
# Rule for a pull request:
#   1. the head branch is in this repository and a marker "head:<head branch>" exists -> that instance
#   2. a marker "base:<base branch>" exists                                           -> that instance
#   3. the base branch is main                                                        -> the primary instance
#   4. otherwise                                                                      -> no instance
# Rule for a push or a manual run on a branch:
#   a marker "head:<branch>" or "base:<branch>" exists -> that instance, otherwise the primary instance
#
# An invalid marker, a marker that names main and two markers with the same value are
# configuration errors: the script fails, so that no run uses the variables of a wrong instance.
# A marker value is valid when Terraform accepts it as instance_scope (terraform/main_module).
#
# Input (environment):
#   EVENT_NAME            github.event_name
#   HEAD_REF, BASE_REF    github.head_ref, github.base_ref (pull requests)
#   HEAD_REPOSITORY       github.event.pull_request.head.repo.full_name (empty if the fork is gone)
#   REF_NAME, REF_TYPE    github.ref_name, github.ref_type (other events)
#   GITHUB_REPOSITORY     owner/name of this repository
#   REPOSITORY_VARIABLES  toJSON(vars)
#
# Output (appended to $GITHUB_OUTPUT):
#   instance=primary|additional|out-of-scope  which instance serves this run ("out-of-scope": none)
#   variable_suffix=<text>                    suffix of the variable and secret names of that instance
#                                             ("" for the primary instance, "__<KEY>" for an additional one)
#
# The workflow passes both values on as job outputs. GitHub drops a job output that contains the
# value of a secret, so the first value is a word and not "true" or "false", and the workflow
# checks that the two values fit together before it uses them.
#
# Branch names come from the event and are untrusted: they are passed to jq as data and are
# never evaluated by the shell.

set -euo pipefail

EVENT_NAME="${EVENT_NAME:-}"
HEAD_REF="${HEAD_REF:-}"
BASE_REF="${BASE_REF:-}"
HEAD_REPOSITORY="${HEAD_REPOSITORY:-}"
REF_NAME="${REF_NAME:-}"
REF_TYPE="${REF_TYPE:-branch}"
GITHUB_REPOSITORY="${GITHUB_REPOSITORY:-}"
REPOSITORY_VARIABLES="${REPOSITORY_VARIABLES:-}"
GITHUB_OUTPUT="${GITHUB_OUTPUT:-/dev/stdout}"

if [[ -z "$EVENT_NAME" ]]; then
  echo "::error::EVENT_NAME is not set."
  exit 1
fi

if [[ -z "$REPOSITORY_VARIABLES" ]]; then
  REPOSITORY_VARIABLES='{}'
fi

command -v jq >/dev/null 2>&1 || { echo "::error::jq is required but was not found on the runner."; exit 1; }

read -r -d '' RESOLVE_PROGRAM <<'JQ' || true
def branch_of: sub("\\A(base|head):"; "");

($variables
  | to_entries
  | map(select(.key | startswith("BRAINTF_SCOPE__")))
  | map({name: .key, key: (.key | ltrimstr("BRAINTF_SCOPE__")), value: (.value | tostring)})
) as $markers

| ($markers | map(
    if (.key | test("\\A[A-Z0-9]([A-Z0-9_]*[A-Z0-9])?\\z") | not) then
      "\(.name): the name after BRAINTF_SCOPE__ must consist of upper-case letters, digits and underscores"
    elif (.value | test("\\A(base|head):[A-Za-z0-9][A-Za-z0-9._/-]*\\z") | not) then
      "\(.name): the value must be base:<branch> or head:<branch>; a branch name may contain letters, digits, '.', '_', '/' and '-' and starts with a letter or digit"
    elif (.value | branch_of) == "main" then
      "\(.name): the main branch always belongs to the primary instance"
    else empty end
  )) as $invalid

| ($markers
    | group_by(.value)
    | map(select(length > 1) | "\(map(.name) | join(", ")): more than one instance claims the same scope")
  ) as $duplicates

| ($invalid + $duplicates) as $errors

| def key_for($value): ([$markers[] | select(.value == $value) | .key] | first) // null;

  if ($errors | length) > 0 then
    {errors: $errors}
  elif $event == "pull_request" then
    (if $head_repository != "" and ($head_repository | ascii_downcase) == ($repository | ascii_downcase)
     then key_for("head:" + $head_ref) else null end) as $by_head
    | key_for("base:" + $base_ref) as $by_base
    | if $by_head != null then {decision: "instance", key: $by_head, matched: "head"}
      elif $by_base != null then {decision: "instance", key: $by_base, matched: "base"}
      elif $base_ref == "main" then {decision: "primary"}
      else {decision: "none"} end
  else
    (if $ref_type == "branch" then (key_for("head:" + $ref_name) // key_for("base:" + $ref_name)) else null end) as $by_ref
    | if $by_ref != null then {decision: "instance", key: $by_ref, matched: "ref"}
      else {decision: "primary"} end
  end
JQ

if ! RESULT="$(jq -c -n \
  --argjson variables "$REPOSITORY_VARIABLES" \
  --arg event "$EVENT_NAME" \
  --arg head_ref "$HEAD_REF" \
  --arg base_ref "$BASE_REF" \
  --arg head_repository "$HEAD_REPOSITORY" \
  --arg repository "$GITHUB_REPOSITORY" \
  --arg ref_name "$REF_NAME" \
  --arg ref_type "$REF_TYPE" \
  "$RESOLVE_PROGRAM")"; then
  echo "::error::The repository variables could not be read as JSON."
  exit 1
fi

if [[ "$(jq -r 'has("errors")' <<<"$RESULT")" == "true" ]]; then
  echo "::error::Invalid BrainTF instance scope markers. No instance is selected until they are fixed."
  jq -r '.errors[] | " - " + .' <<<"$RESULT"
  exit 1
fi

DECISION="$(jq -r '.decision' <<<"$RESULT")"
KEY="$(jq -r '.key // ""' <<<"$RESULT")"

if [[ "$EVENT_NAME" == "pull_request" ]]; then
  echo "Event: pull request into '${BASE_REF}' from '${HEAD_REF}' (repository '${HEAD_REPOSITORY:-unknown}')."
else
  echo "Event: ${EVENT_NAME} on ${REF_TYPE} '${REF_NAME}'."
fi

case "$DECISION" in
  primary)
    echo "This run is served by the primary BrainTF instance."
    {
      echo "instance=primary"
      echo "variable_suffix="
    } >> "$GITHUB_OUTPUT"
    ;;
  instance)
    echo "This run is served by the BrainTF instance with the scope marker BRAINTF_SCOPE__${KEY}."
    echo "Its variables and its secret carry the suffix __${KEY}."
    {
      echo "instance=additional"
      echo "variable_suffix=__${KEY}"
    } >> "$GITHUB_OUTPUT"
    ;;
  none)
    echo "No BrainTF instance serves this pull request. The remaining jobs are skipped."
    {
      echo "instance=out-of-scope"
      echo "variable_suffix="
    } >> "$GITHUB_OUTPUT"
    ;;
  *)
    echo "::error::Unexpected result of the instance resolution."
    exit 1
    ;;
esac
