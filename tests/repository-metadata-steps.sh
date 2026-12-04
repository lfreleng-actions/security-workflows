#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2026 The Linux Foundation

# Holds the shape of the repository-metadata job each lane runs. The
# job is informational and sets continue-on-error, so nothing in a run
# would fail if it drifted from the lane it reports on; these cases
# pin it to the lane's validation job, runner, hardening and checkout.
# It lives in its own file only because tests/workflow-steps.sh is an
# executable file this change could not edit; folding these cases into
# it is a mechanical follow-up.
#
# Usage: bash tests/repository-metadata-steps.sh    (needs mikefarah yq v4)

set -euo pipefail

root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cases=0
failures=0

if ! yq --version 2> /dev/null | grep -q 'mikefarah'; then
  echo '::error::tests/repository-metadata-steps.sh needs mikefarah yq v4' >&2
  exit 2
fi

check() {
  local label="$1"
  shift
  cases=$((cases + 1))
  if "$@"; then
    printf '  ok    %s\n' "${label}"
  else
    failures=$((failures + 1))
    printf '  FAIL  %s\n' "${label}"
  fi
}

echo '== repository-metadata job (informational, never gating)'
# <lane>:<validation job>:<main job>:<job whose hardening it copies>
for lane in \
  'codeql.yaml:validate:analyze:analyze' \
  'action-pin-audit.yaml:validate:audit:audit' \
  'package-hardening-audit.yaml:validate:audit:audit' \
  'zizmor.yaml:validate:audit:audit' \
  'sonarqube-cloud.yaml:validate:scan:scan' \
  'sonatype-lifecycle.yaml:gerrit-validate:scan:scan'; do
  IFS=: read -r file validate main harden <<< "${lane}"
  echo "-- ${file}"
  wf="${root}/.github/workflows/${file}"
  md() { yq "$1" "${wf}"; }
  check 'job exists and is named Repository Metadata' test \
    "$(md '.jobs.repository-metadata.name')" = 'Repository Metadata'
  check 'directly follows the validation job' test \
    "$(md '.jobs | keys | .[1]')" = repository-metadata
  check "needs ${validate} and nothing else" test \
    "$(md '[.jobs.repository-metadata.needs] | flatten | join(",")')" \
    = "${validate}"
  check 'runs only when repository_metadata is true' test \
    "$(md '.jobs.repository-metadata.if')" = 'inputs.repository_metadata'
  check 'cannot fail the run' test \
    "$(md '.jobs.repository-metadata.continue-on-error')" = true
  check 'holds contents: read and nothing else' test \
    "$(md '.jobs.repository-metadata.permissions | to_entries
      | map(.key + "=" + .value) | join(",")')" = 'contents=read'
  check "runs where ${main} runs" test \
    "$(md '.jobs.repository-metadata.runs-on')" \
    = "$(MAIN="${main}" md '.jobs[strenv(MAIN)].runs-on')"
  check 'no job needs it' test "$(md '[.jobs[] | [.needs] | flatten
    | .[] | select(. == "repository-metadata")] | length')" = 0
  check 'repository_metadata is a boolean input defaulting to true' test \
    "$(md '.on.workflow_call.inputs.repository_metadata
      | .type + "," + (.default | tostring)')" = 'boolean,true'
  for name in 'Load egress allow-list' 'Harden runner'; do
    check "  '${name}' matches the ${harden} job" test \
      "$(NAME="${name}" md '.jobs.repository-metadata.steps[]
        | select(.name == strenv(NAME)) | [.uses, .with] | tojson')" \
      = "$(NAME="${name}" JOB="${harden}" md '.jobs[strenv(JOB)].steps[]
        | select(.name == strenv(NAME)) | [.uses, .with] | tojson')"
  done
  check '  hardening comes first' test \
    "$(md '.jobs.repository-metadata.steps[0:2] | map(.name) | join(",")')" \
    = 'Load egress allow-list,Harden runner'
  check '  every actions/checkout fetches all history without credentials' \
    test "$(md '[.jobs.repository-metadata.steps[]
      | select(.uses // "" | test("^actions/checkout@"))
      | select(.with."fetch-depth" != 0
          or .with."persist-credentials" != false)] | length')" = 0
  gerrit="$(md '.on.workflow_call.inputs | has("gerrit_refspec")')"
  meta='.jobs.repository-metadata.steps[]
    | select(.uses // "" | test("^lfreleng-actions/repository-metadata-action@"))'
  check '  writes the summary, uploads nothing, passes no token' test \
    "$(md "${meta} | [.with.github_summary, .with.artifact_upload,
      (.with | has(\"github_token\"))] | join(\",\")")" = 'true,false,false'
  if [ "${gerrit}" = true ]; then
    check '  Gerrit checkout matches the main job' test \
      "$(md '.jobs.repository-metadata.steps[]
        | select(.name == "Checkout Gerrit change") | [.if, .uses, .with]
        | tojson')" = "$(MAIN="${main}" md '.jobs[strenv(MAIN)].steps[]
        | select(.name == "Checkout Gerrit change") | [.if, .uses, .with]
        | tojson')"
    check '  plain checkout runs only without a Gerrit change' test \
      "$(md '.jobs.repository-metadata.steps[]
        | select(.uses // "" | test("^actions/checkout@")) | .if')" \
      = "inputs.gerrit_refspec == ''"
    check '  reports the Gerrit change when there is one' test \
      "$(md "${meta} | [.with.gerrit_summary, .with.gerrit_refspec]
        | join(\",\")")" \
      = "\${{ inputs.gerrit_refspec != '' }},\${{ inputs.gerrit_refspec }}"
  else
    check '  reports no Gerrit change' test \
      "$(md "${meta} | .with.gerrit_summary")" = false
  fi
done
pins="$(yq -N '.jobs[].steps[].uses // ""
  | select(test("^lfreleng-actions/repository-metadata-action@"))' \
  "${root}"/.github/workflows/*.yaml | sort -u | wc -l)"
check 'every lane uses the same repository-metadata-action pin' \
  test "${pins}" -eq 1

echo
if [ "${failures}" -gt 0 ]; then
  echo "${failures} of ${cases} cases FAILED"
  exit 1
fi
echo "All ${cases} cases passed"
