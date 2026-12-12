#!/usr/bin/env -S nix shell nixpkgs#bash nixpkgs#coreutils nixpkgs#git --command bash

set -euo pipefail

TEST_ROOT=$(mktemp -d)
trap 'rm -rf "${TEST_ROOT}"' EXIT

BASE_IMAGE_DIGEST="sha256:$(printf 'a%.0s' {1..64})"
BASE_IMAGE_HASH="sha256-$(printf 'c%.0s' {1..43})="
UPDATED_IMAGE_DIGEST="sha256:$(printf 'b%.0s' {1..64})"
UPDATED_IMAGE_HASH="sha256-$(printf 'd%.0s' {1..43})="

write_pin() {
  local FILE="${1}" VERSION="${2}" HASH="${3}"
  case "${PIN_FORMAT:-}" in
  oci)
    printf '%s\n' \
      '{' \
      "  imageDigest = \"${BASE_IMAGE_DIGEST}\";" \
      "  imageHash = \"${BASE_IMAGE_HASH}\";" \
      '}' >"${FILE}"
    return
    ;;
  oci-versioned)
    printf '%s\n' \
      '{' \
      "  version = \"${VERSION}\";" \
      "  imageDigest = \"${BASE_IMAGE_DIGEST}\";" \
      "  imageHash = \"${BASE_IMAGE_HASH}\";" \
      '}' >"${FILE}"
    return
    ;;
  esac
  printf '%s\n' \
    '{' \
    "  version = \"${VERSION}\";" \
    "  assets.fixture = \"${HASH}\";" \
    '}' >"${FILE}"
}

initialize_repository() {
  PIN_FORMAT="${1:-}"
  CASE_ROOT=$(mktemp -d "${TEST_ROOT}/case.XXXXXX")
  REMOTE="${CASE_ROOT}/remote.git"
  CHECKOUT="${CASE_ROOT}/checkout"

  git init -q --bare "${REMOTE}"
  git init -q -b main "${CHECKOUT}"
  git -C "${CHECKOUT}" remote add origin "${REMOTE}"
  write_pin "${CHECKOUT}/pin.nix" "1.0.0" "original-hash"
  printf '%s\n' '{ "fixture": "original" }' >"${CHECKOUT}/flake.lock"
  git -C "${CHECKOUT}" add pin.nix flake.lock
  git -C "${CHECKOUT}" -c user.name=test -c user.email=test@example.com commit -qm initial
  git -C "${CHECKOUT}" push -q -u origin main
}

install_push_wrapper() {
  TEST_REAL_GIT=$(command -v git)
  TEST_GIT_BIN="${CASE_ROOT}/git-bin"
  TEST_PUSH_COUNT_FILE="${CASE_ROOT}/push-count"
  mkdir -p "${TEST_GIT_BIN}"
  printf '#!%s\n' "$(command -v bash)" >"${TEST_GIT_BIN}/git"
  cat >>"${TEST_GIT_BIN}/git" <<'EOF'
set -euo pipefail

if [[ "${1:-}" == push && -n "${TEST_PUSH_REF:-}" ]]; then
  REFSPEC="${!#}"
  if [[ "${REFSPEC}" == *":refs/heads/${TEST_PUSH_REF}" ]]; then
    PUSH_COUNT=$(cat "${TEST_PUSH_COUNT_FILE}" 2>/dev/null || printf '%s\n' 0)
    PUSH_COUNT=$((PUSH_COUNT + 1))
    printf '%s\n' "${PUSH_COUNT}" >"${TEST_PUSH_COUNT_FILE}"
    case "${TEST_PUSH_MODE}" in
      transient)
        if (( PUSH_COUNT <= TEST_PUSH_FAILURES )); then
          printf '%s\n' 'remote: Internal Server Error' >&2
          exit 1
        fi
        ;;
      applied)
        if (( PUSH_COUNT == 1 )); then
          DESIRED=$("${TEST_REAL_GIT}" rev-parse --verify "${REFSPEC%%:*}^{commit}")
          "${TEST_REAL_GIT}" push --quiet origin "${DESIRED}:refs/heads/__test-transfer"
          "${TEST_REAL_GIT}" --git-dir="${TEST_REMOTE}" update-ref "refs/heads/${TEST_PUSH_REF}" "${DESIRED}"
          "${TEST_REAL_GIT}" --git-dir="${TEST_REMOTE}" update-ref -d refs/heads/__test-transfer
          printf '%s\n' "remote: ref applied before the response failed" >&2
          exit 1
        fi
        ;;
      conflict)
        if (( PUSH_COUNT == 1 )); then
          "${TEST_REAL_GIT}" --git-dir="${TEST_REMOTE}" update-ref "refs/heads/${TEST_PUSH_REF}" "${TEST_PUSH_CONFLICT_SHA}"
          printf '%s\n' 'remote: ref changed concurrently' >&2
          exit 1
        fi
        ;;
    esac
  fi
fi

exec "${TEST_REAL_GIT}" "${@}"
EOF
  chmod +x "${TEST_GIT_BIN}/git"
  export TEST_REAL_GIT TEST_GIT_BIN TEST_PUSH_COUNT_FILE
  export TEST_REMOTE="${REMOTE}"
}

clear_test_failures() {
  unset TEST_GIT_BIN TEST_PUSH_COUNT_FILE TEST_PUSH_CONFLICT_SHA TEST_PUSH_FAILURES TEST_PUSH_MODE TEST_PUSH_REF TEST_REAL_GIT TEST_REMOTE
  unset TEST_TRANSIENT_ATTEMPT_DIR TEST_TRANSIENT_FAILURE_MODE TEST_TRANSIENT_UPDATE_VERSIONS
  unset TEST_DELETE_OWNED TEST_STAGE_OWNED
}

seed_exact_branch() {
  local VERSION="${1}"
  git -C "${CHECKOUT}" switch -q -C "v${VERSION}" main
  write_pin "${CHECKOUT}/pin.nix" "${VERSION}" "original-hash"
  git -C "${CHECKOUT}" add pin.nix
  git -C "${CHECKOUT}" -c user.name=test -c user.email=test@example.com commit -qm "${VERSION}"
  git -C "${CHECKOUT}" push -q origin "v${VERSION}"
  git -C "${CHECKOUT}" switch -q main
}

point_aggregate() {
  local AGGREGATE="${1}" VERSION="${2}"
  git --git-dir="${REMOTE}" update-ref "refs/heads/${AGGREGATE}" "refs/heads/v${VERSION}"
}

invoke_update() {
  local VERSIONS="${1}" TAG_PREFIXES="${2}" FAILED_VERSIONS="${3}"
  local FAILED_REFRESH_VERSIONS="${4}"
  local OVERRIDES="${VERSION_OVERRIDES:-}"
  shift 4
  [[ -n ${OVERRIDES} ]] || OVERRIDES='{}'
  (
    cd "${CHECKOUT}"
    BRANCH_OWNED_FILES="${BRANCH_OWNED_FILES_OVERRIDE:-pin.nix flake.lock}" \
      GH_OWNER=example \
      GH_REPO=example \
      GITLAB_OWNER="${GITLAB_OWNER:-example}" \
      GITLAB_REPO="${GITLAB_REPO:-example}" \
      GH_TAG_PREFIXES="${TAG_PREFIXES}" \
      MINIMUM_TRACKING_VERSION="${MINIMUM_TRACKING_VERSION:-1.0.0}" \
      MIN_VERSION_COMPONENTS=3 \
      TRACK_STABLE_ONLY="${TRACK_STABLE_ONLY:-false}" \
      PIN_SCHEMA="${PIN_SCHEMA:-version-only}" \
      SOURCE_TYPE="${SOURCE_TYPE:-github}" \
      VERSION_SOURCE_TYPE="${VERSION_SOURCE_TYPE:-}" \
      VERSION_TRACK="${VERSION_TRACK:-release}" \
      TEST_GH_ENDPOINTS="${CASE_ROOT}/gh-endpoints" \
      TEST_VERSIONS="${VERSIONS}" \
      TEST_FAILED_VERSIONS="${FAILED_VERSIONS}" \
      TEST_FAILED_REFRESH_VERSIONS="${FAILED_REFRESH_VERSIONS}" \
      TEST_UPDATE_VERSION_LOG="${CASE_ROOT}/update-version.log" \
      PATH="${TEST_GIT_BIN:+${TEST_GIT_BIN}:}${PATH}" \
      PUSH_RETRY_DELAY_SECONDS=0 \
      GITHUB_REF_RETRY_DELAY_SECONDS=0 \
      TRANSIENT_RETRY_DELAY_SECONDS=0 \
      VERSION_CANON='' \
      VERSION_OVERRIDES="${OVERRIDES}" \
      bash "${UPDATE_BRANCHES_CORE}" "${@}"
  )
}

run_update() {
  local VERSIONS="${1}" TAG_PREFIXES="${2:-[\"v\",\"V\",\"\"]}" FAILED_VERSIONS="${3:-}"
  local FAILED_REFRESH_VERSIONS="${4:-}"
  invoke_update "${VERSIONS}" "${TAG_PREFIXES}" "${FAILED_VERSIONS}" "${FAILED_REFRESH_VERSIONS}" "${@:5}"
}

run_command() {
  local VERSIONS="${1}"
  shift
  invoke_update "${VERSIONS}" '["v","V",""]' '' '' "${@}"
}

assert_ref_version() {
  local REF="${1}" VERSION="${2}"
  git --git-dir="${REMOTE}" show "refs/heads/${REF}:pin.nix" | grep -Fq "version = \"${VERSION}\";"
}

assert_ref_oci_pin() {
  local REF="${1}" VERSION="${2}" DIGEST="${3}" HASH="${4}"
  local PIN
  PIN=$(git --git-dir="${REMOTE}" show "refs/heads/${REF}:pin.nix")
  grep -Fq "version = \"${VERSION}\";" <<<"${PIN}"
  grep -Fq "imageDigest = \"${DIGEST}\";" <<<"${PIN}"
  grep -Fq "imageHash = \"${HASH}\";" <<<"${PIN}"
}

assert_same_ref() {
  local LEFT="${1}" RIGHT="${2}"
  [[ "$(git --git-dir="${REMOTE}" rev-parse "refs/heads/${LEFT}")" == "$(git --git-dir="${REMOTE}" rev-parse "refs/heads/${RIGHT}")" ]]
}

commit_specification() {
  git -C "${CHECKOUT}" fetch -q origin
  git -C "${CHECKOUT}" reset --hard -q origin/main
  printf '%s\n' 'new packaging patch' >"${CHECKOUT}/patch.fixture"
  git -C "${CHECKOUT}" add patch.fixture
  git -C "${CHECKOUT}" -c user.name=test -c user.email=test@example.com commit -qm 'Apply packaging patch'
  git -C "${CHECKOUT}" push -q origin main
  SPECIFICATION_SHA=$(git -C "${CHECKOUT}" rev-parse HEAD)
}

assert_contains_specification() {
  local REF="${1}"
  git --git-dir="${REMOTE}" merge-base --is-ancestor "${SPECIFICATION_SHA}" "refs/heads/${REF}"
  [[ "$(git --git-dir="${REMOTE}" show "refs/heads/${REF}:patch.fixture")" == 'new packaging patch' ]]
}

assert_ref_sha() {
  local REF="${1}" SHA="${2}"
  local ACTUAL_SHA
  ACTUAL_SHA=$(git --git-dir="${REMOTE}" rev-parse "refs/heads/${REF}")
  if [[ ${ACTUAL_SHA} != "${SHA}" ]]; then
    echo "${REF}: expected ${SHA}, got ${ACTUAL_SHA}" >&2
    return 1
  fi
}

assert_missing_ref() {
  local REF="${1}"
  if git --git-dir="${REMOTE}" show-ref --verify --quiet "refs/heads/${REF}"; then
    echo "${REF}: expected no published branch" >&2
    return 1
  fi
}

run_failed_update() {
  local UPDATE_EXIT=0
  # Run outside a conditional: bash would otherwise disable errexit throughout run_update.
  set +e
  (
    set -e
    run_update "${@}"
  ) >"${CASE_ROOT}/update.log" 2>&1
  UPDATE_EXIT=${?}
  set -e
  cat "${CASE_ROOT}/update.log"
  if [[ ${UPDATE_EXIT} != 1 ]]; then
    echo "Expected updater exit 1, got ${UPDATE_EXIT}" >&2
    return 1
  fi
}

initialize_repository
run_update '1.2.3-rc1'
assert_same_ref v1.2 v1.2.3-rc1
assert_same_ref v1 v1.2.3-rc1
assert_ref_version main 1.0.0
assert_ref_version v1.2.3-rc1 1.2.3-rc1
git --git-dir="${REMOTE}" show 'refs/heads/v1.2.3-rc1:pin.nix' | grep -Fq 'assets.fixture = "updated-hash";'

initialize_repository
seed_exact_branch 1.2.3-rc1
point_aggregate v1.2 1.2.3-rc1
point_aggregate v1 1.2.3-rc1
point_aggregate main 1.2.3-rc1
run_update $'1.2.3-rc1\n1.2.4-rc1'
assert_same_ref v1.2 v1.2.4-rc1
assert_same_ref v1 v1.2.4-rc1
assert_same_ref main v1.2.4-rc1

initialize_repository
seed_exact_branch 1.2.1-rc1
seed_exact_branch 1.2.2
point_aggregate v1.2 1.2.1-rc1
point_aggregate v1 1.2.2
point_aggregate main 1.2.2
run_update $'1.2.1-rc1\n1.2.2\n1.2.3-rc1'
assert_same_ref v1.2 v1.2.3-rc1
assert_same_ref v1 v1.2.2
assert_same_ref main v1.2.2

initialize_repository
seed_exact_branch 1.2.3-rc1
point_aggregate v1.2 1.2.3-rc1
point_aggregate v1 1.2.3-rc1
point_aggregate main 1.2.3-rc1
run_update $'1.2.3-rc1\n1.2.3'
assert_same_ref v1.2 v1.2.3
assert_same_ref v1 v1.2.3
assert_same_ref main v1.2.3

# A failed input refresh on an older branch stops the version updater and the partial lockfile for that branch. A newer healthy branch still advances main.
initialize_repository
seed_exact_branch 1.1.0
seed_exact_branch 1.2.0
point_aggregate v1.1 1.1.0
point_aggregate main 1.2.0
OLD_EXACT_SHA=$(git --git-dir="${REMOTE}" rev-parse refs/heads/v1.1.0)
commit_specification
export GITHUB_STEP_SUMMARY="${CASE_ROOT}/summary.md"
run_failed_update $'1.1.0\n1.2.0' '["v",""]' '' '1.1.0'
assert_ref_sha v1.1.0 "${OLD_EXACT_SHA}"
assert_ref_sha v1.1 "${OLD_EXACT_SHA}"
assert_contains_specification main
assert_same_ref main v1.2.0
assert_same_ref v1 v1.2.0
assert_same_ref v1.2 v1.2.0
[[ "$(cat "${CASE_ROOT}/update-version.log")" == '1.2.0' ]]
grep -Fq 'nix flake update failed for 1.1.0 (exit 42)' "${CASE_ROOT}/update.log"
grep -Fqx -- '- `v1.1.0`: nix flake update failed (exit 42)' "${GITHUB_STEP_SUMMARY}"
unset GITHUB_STEP_SUMMARY

# A failed input refresh on the only new branch publishes neither its partial lockfile nor its version updater.
initialize_repository
commit_specification
export GITHUB_STEP_SUMMARY="${CASE_ROOT}/summary.md"
run_failed_update '1.2.0' '["v",""]' '' '1.2.0'
assert_ref_sha main "${SPECIFICATION_SHA}"
assert_missing_ref v1.2.0
assert_missing_ref v1.2
assert_missing_ref v1
[[ ! -e "${CASE_ROOT}/update-version.log" ]]
grep -Fqx -- '- `v1.2.0`: nix flake update failed (exit 42)' "${GITHUB_STEP_SUMMARY}"
unset GITHUB_STEP_SUMMARY

# A failed existing exact branch does not roll back the specification. Aggregates shared with a lower successful stable advance to that successful branch.
initialize_repository
seed_exact_branch 1.1.0
seed_exact_branch 1.2.0
point_aggregate v1.1 1.1.0
point_aggregate v1.2 1.2.0
point_aggregate v1 1.2.0
point_aggregate main 1.2.0
OLD_EXACT_SHA=$(git --git-dir="${REMOTE}" rev-parse refs/heads/v1.2.0)
commit_specification
run_failed_update $'1.1.0\n1.2.0\n1.3.0-rc1' '["v",""]' '1.2.0'
assert_contains_specification main
assert_same_ref main v1.1.0
assert_ref_sha v1.2.0 "${OLD_EXACT_SHA}"
assert_ref_sha v1.2 "${OLD_EXACT_SHA}"
assert_same_ref v1 v1.1.0
assert_contains_specification v1.1.0
assert_same_ref v1.1 v1.1.0
assert_contains_specification v1.3.0-rc1
assert_same_ref v1.3 v1.3.0-rc1

# A failed new branch has no published target. The successful version can still advance all its aggregates.
initialize_repository
seed_exact_branch 1.1.0
point_aggregate main 1.1.0
commit_specification
run_failed_update $'1.1.0\n1.2.0' '["v",""]' '1.2.0'
assert_missing_ref v1.2.0
assert_contains_specification main
assert_same_ref main v1.1.0
assert_same_ref v1 v1.1.0
assert_same_ref v1.1 v1.1.0

# When all existing versions fail, the orchestrator retains the new specification and leaves the exact branches untouched.
initialize_repository
seed_exact_branch 1.2.0
point_aggregate main 1.2.0
OLD_EXACT_SHA=$(git --git-dir="${REMOTE}" rev-parse refs/heads/v1.2.0)
commit_specification
export GITHUB_STEP_SUMMARY="${CASE_ROOT}/summary.md"
run_failed_update '1.2.0' '["v",""]' '1.2.0'
assert_ref_sha main "${SPECIFICATION_SHA}"
assert_ref_sha v1.2.0 "${OLD_EXACT_SHA}"
assert_missing_ref v1
[[ "$(grep -Fxc 1.2.0 "${CASE_ROOT}/update-version.log")" == 1 ]]
grep -Fqx -- '- `v1.2.0`: update-version failed (exit 1)' "${GITHUB_STEP_SUMMARY}"
unset GITHUB_STEP_SUMMARY

# A successful prerelease does not select its failed stable counterpart when the orchestrator chooses aggregate targets.
initialize_repository
seed_exact_branch 1.2.3
point_aggregate main 1.2.3
commit_specification
run_failed_update $'1.2.3\n1.2.3-rc1' '["v",""]' '1.2.3'
assert_ref_sha main "${SPECIFICATION_SHA}"
assert_contains_specification v1.2.3-rc1
assert_same_ref v1.2 v1.2.3-rc1

# Keeping an aggregate stable can choose an exact branch outside the tracked set. An aggregate already carrying that branch's tip plus a newer main-only commit needs no move.
initialize_repository
seed_exact_branch 1.1.0
point_aggregate main 1.1.0
commit_specification
run_update '1.2.0-rc1'
assert_ref_sha main "${SPECIFICATION_SHA}"
assert_contains_specification v1.2.0-rc1
assert_same_ref v1.2 v1.2.0-rc1
assert_same_ref v1 v1.2.0-rc1

# Successful refreshes publish the specification and remain idempotent on the next run.
initialize_repository
seed_exact_branch 1.2.0
point_aggregate main 1.2.0
commit_specification
run_update '1.2.0'
assert_contains_specification main
assert_same_ref main v1.2.0
assert_same_ref v1 v1.2.0
assert_same_ref v1.2 v1.2.0
PUBLISHED_SHA=$(git --git-dir="${REMOTE}" rev-parse refs/heads/main)
run_update '1.2.0'
assert_ref_sha main "${PUBLISHED_SHA}"

# A main-only commit that landed after discovery is not orphaned by publication.
initialize_repository
seed_exact_branch 1.2.0
point_aggregate main 1.2.0
PLAN=$(run_command '1.2.0' list)
BASE_SHA=$(jq -r '.baseSha' <<<"${PLAN}")
VERSIONS_JSON=$(jq -c '.versions' <<<"${PLAN}")
commit_specification
run_command '1.2.0' refresh --base-sha "${BASE_SHA}" --version 1.2.0 --upstream-version 1.2.0
export GITHUB_STEP_SUMMARY="${CASE_ROOT}/summary.md"
PUBLISH_EXIT=0
set +e
run_command '1.2.0' publish --base-sha "${BASE_SHA}" --versions-json "${VERSIONS_JSON}" >"${CASE_ROOT}/publish.log" 2>&1
PUBLISH_EXIT=${?}
set -e
cat "${CASE_ROOT}/publish.log"
[[ ${PUBLISH_EXIT} == 1 ]]
assert_ref_sha main "${SPECIFICATION_SHA}"
grep -Fq 'would orphan its current tip' "${CASE_ROOT}/publish.log"
grep -Fq -- '- `main`: current tip' "${GITHUB_STEP_SUMMARY}"
unset GITHUB_STEP_SUMMARY

# The next run absorbs the retained main tip into the exact branch and republishes.
run_update '1.2.0'
assert_same_ref main v1.2.0
assert_contains_specification main
assert_contains_specification v1.2.0

# A main-only commit on top of the published target leaves main ahead of the target. Publication leaves every ref alone.
initialize_repository
seed_exact_branch 1.2.0
PLAN=$(run_command '1.2.0' list)
BASE_SHA=$(jq -r '.baseSha' <<<"${PLAN}")
VERSIONS_JSON=$(jq -c '.versions' <<<"${PLAN}")
run_command '1.2.0' refresh --base-sha "${BASE_SHA}" --version 1.2.0 --upstream-version 1.2.0
run_command '1.2.0' publish --base-sha "${BASE_SHA}" --versions-json "${VERSIONS_JSON}"
commit_specification
run_command '1.2.0' publish --base-sha "${BASE_SHA}" --versions-json "${VERSIONS_JSON}"
assert_ref_sha main "${SPECIFICATION_SHA}"
assert_contains_specification main
assert_same_ref v1.2 v1.2.0
assert_same_ref v1 v1.2.0

initialize_repository
run_update $'V1.2.2\nv1.2.3'
assert_same_ref v1.2 v1.2.3
assert_same_ref v1 v1.2.3
assert_same_ref main v1.2.3

initialize_repository
run_update $'v9.9.9\nrust-v1.2.3' '["rust-v"]'
assert_same_ref v1.2 v1.2.3
assert_same_ref v1 v1.2.3
assert_same_ref main v1.2.3

# Discovery is clean JSON, newest-first, and carries one immutable specification SHA plus the canonical/raw version mapping.
initialize_repository
seed_exact_branch 1.2.1
seed_exact_branch 1.2.2
point_aggregate v1.2 1.2.2
point_aggregate v1 1.2.2
point_aggregate main 1.2.2
commit_specification
UNREFRESHED_SHA=$(git --git-dir="${REMOTE}" rev-parse refs/heads/v1.2.1)
VERSIONS=$'1.2.1\n1.2.2\n1.2.3\n1.3.0-rc1'
PLAN=$(run_command "${VERSIONS}" list)
BASE_SHA=$(jq -r '.baseSha' <<<"${PLAN}")
VERSIONS_JSON=$(jq -c '.versions' <<<"${PLAN}")
[[ ${BASE_SHA} == "${SPECIFICATION_SHA}" ]]
[[ "$(jq -c '[.versions[].version]' <<<"${PLAN}")" == '["1.3.0-rc1","1.2.3","1.2.2","1.2.1"]' ]]

# A per-version invocation refreshes only the requested exact branch. A publication between refreshes therefore advances each aggregate only as far as the lines that already have one.
run_command "${VERSIONS}" refresh \
  --base-sha "${BASE_SHA}" \
  --version 1.2.3 \
  --upstream-version 1.2.3
[[ "$(cat "${CASE_ROOT}/update-version.log")" == '1.2.3' ]]
assert_ref_sha v1.2.1 "${UNREFRESHED_SHA}"
assert_missing_ref v1.3.0-rc1
run_command "${VERSIONS}" publish --base-sha "${BASE_SHA}" --versions-json "${VERSIONS_JSON}"
assert_same_ref main v1.2.3
assert_same_ref v1 v1.2.3
assert_same_ref v1.2 v1.2.3
assert_missing_ref v1.3.0-rc1

# Even after a publication moves main, the later exact job branches from the discovery SHA, not the live main aggregate. The publisher guards that same SHA and keeps stable aggregates on the highest successful stable.
STABLE_SHA=$(git --git-dir="${REMOTE}" rev-parse refs/heads/v1.2.3)
run_command "${VERSIONS}" refresh \
  --base-sha "${BASE_SHA}" \
  --version 1.2.1 \
  --upstream-version 1.2.1
assert_contains_specification v1.2.1
if git --git-dir="${REMOTE}" merge-base --is-ancestor "${STABLE_SHA}" refs/heads/v1.2.1; then
  echo 'v1.2.1 unexpectedly merged the published main target' >&2
  exit 1
fi
run_command "${VERSIONS}" refresh \
  --base-sha "${BASE_SHA}" \
  --version 1.3.0-rc1 \
  --upstream-version 1.3.0-rc1
assert_contains_specification v1.3.0-rc1
if git --git-dir="${REMOTE}" merge-base --is-ancestor "${STABLE_SHA}" refs/heads/v1.3.0-rc1; then
  echo 'v1.3.0-rc1 unexpectedly branched from the published main target' >&2
  exit 1
fi
run_command "${VERSIONS}" publish --base-sha "${BASE_SHA}" --versions-json "${VERSIONS_JSON}"
assert_same_ref main v1.2.3
assert_same_ref v1 v1.2.3
assert_same_ref v1.2 v1.2.3
assert_same_ref v1.3 v1.3.0-rc1

# Publication retains an aggregate whose every exact branch predates the specification, and moves the ones the refreshed version carries. The next refresh releases the retained one.
initialize_repository
seed_exact_branch 1.2.1
point_aggregate v1.2 1.2.1
point_aggregate v1 1.2.1
point_aggregate main 1.2.1
commit_specification
VERSIONS=$'1.2.1\n1.3.0'
PLAN=$(run_command "${VERSIONS}" list)
BASE_SHA=$(jq -r '.baseSha' <<<"${PLAN}")
VERSIONS_JSON=$(jq -c '.versions' <<<"${PLAN}")
STALE_V121_SHA=$(git --git-dir="${REMOTE}" rev-parse refs/heads/v1.2.1)
run_command "${VERSIONS}" refresh --base-sha "${BASE_SHA}" --version 1.3.0 --upstream-version 1.3.0
PUBLISH_EXIT=0
set +e
run_command "${VERSIONS}" publish --base-sha "${BASE_SHA}" --versions-json "${VERSIONS_JSON}" >"${CASE_ROOT}/publish.log" 2>&1
PUBLISH_EXIT=${?}
set -e
grep -Fq 'No candidate for v1.2 contains discovery base' "${CASE_ROOT}/publish.log"
[[ ${PUBLISH_EXIT} == 1 ]]
assert_same_ref main v1.3.0
assert_same_ref v1 v1.3.0
assert_ref_sha v1.2 "${STALE_V121_SHA}"
run_command "${VERSIONS}" refresh --base-sha "${BASE_SHA}" --version 1.2.1 --upstream-version 1.2.1
run_command "${VERSIONS}" publish --base-sha "${BASE_SHA}" --versions-json "${VERSIONS_JSON}"
assert_same_ref v1.2 v1.2.1

# The fan-out retains GitHub tags the existing version grammar accepts, even when they are not PEP 440. A final release sorts ahead of its same-core prerelease.
initialize_repository
PLAN=$(run_command $'1.2.3-ubuntu1\n1.2.3' list)
[[ "$(jq -c '[.versions[].version]' <<<"${PLAN}")" == '["1.2.3","1.2.3-ubuntu1"]' ]]

# TRACK_STABLE_ONLY removes prereleases from the fan-out the maintenance matrix and publication are built from, so they get neither. TRACK_STABLE_ONLY off keeps them tracked.
initialize_repository
VERSIONS=$'1.2.1\n1.2.2\n1.2.3\n1.3.0-rc1'
[[ "$(jq -c '[.versions[].version]' <<<"$(run_command "${VERSIONS}" list)")" == '["1.3.0-rc1","1.2.3","1.2.2","1.2.1"]' ]]
commit_specification
PLAN=$(TRACK_STABLE_ONLY=true run_command "${VERSIONS}" list)
[[ "$(jq -c '[.versions[].version]' <<<"${PLAN}")" == '["1.2.3","1.2.2","1.2.1"]' ]]
BASE_SHA=$(jq -r '.baseSha' <<<"${PLAN}")
VERSIONS_JSON=$(jq -c '.versions' <<<"${PLAN}")
TRACK_STABLE_ONLY=true run_command "${VERSIONS}" refresh --base-sha "${BASE_SHA}" --version 1.2.3 --upstream-version 1.2.3
TRACK_STABLE_ONLY=true run_command "${VERSIONS}" publish --base-sha "${BASE_SHA}" --versions-json "${VERSIONS_JSON}"
assert_same_ref main v1.2.3
assert_missing_ref v1.3.0-rc1
assert_missing_ref v1.3

# The all-in-one run tracks the same set, so a prerelease there gets no branch, no maintenance job, and no publication either.
initialize_repository
VERSIONS=$'1.2.1\n1.2.2\n1.2.3\n1.3.0-rc1'
TRACK_STABLE_ONLY=true run_update "${VERSIONS}"
assert_ref_version v1.2.2 1.2.2
assert_same_ref main v1.2.3
assert_missing_ref v1.3.0-rc1
assert_missing_ref v1.3

# A stable-only run advances an aggregate stranded on a prerelease tip. No prerelease branch is tracked, so the tip's own prerelease branch is what retains it, and advancing to the highest stable candidate replaces it.
initialize_repository
VERSIONS=$'1.2.2\n1.2.3\n1.3.0-rc1'
seed_exact_branch 1.2.2
git -C "${CHECKOUT}" switch -q -C v1.3.0-rc1 main
write_pin "${CHECKOUT}/pin.nix" "1.3.0-rc1" "original-hash"
git -C "${CHECKOUT}" add pin.nix
git -C "${CHECKOUT}" -c user.name=test -c user.email=test@example.com commit -qm '1.3.0-rc1'
git -C "${CHECKOUT}" push -q origin v1.3.0-rc1
git -C "${CHECKOUT}" switch -q main
point_aggregate v1.3 1.3.0-rc1
PLAN=$(TRACK_STABLE_ONLY=true run_command "${VERSIONS}" list)
BASE_SHA=$(jq -r '.baseSha' <<<"${PLAN}")
VERSIONS_JSON=$(jq -c '.versions' <<<"${PLAN}")
TRACK_STABLE_ONLY=true run_command "${VERSIONS}" refresh --base-sha "${BASE_SHA}" --version 1.2.3 --upstream-version 1.2.3
TRACK_STABLE_ONLY=true run_command "${VERSIONS}" publish --base-sha "${BASE_SHA}" --versions-json "${VERSIONS_JSON}"
assert_same_ref v1.3 v1.2.3
assert_same_ref main v1.2.3

# A temporary server-side push failure makes the publisher retry without rebuilding the branch.
initialize_repository
install_push_wrapper
export TEST_PUSH_MODE=transient TEST_PUSH_REF=v1.2.0 TEST_PUSH_FAILURES=2
run_update '1.2.0'
assert_same_ref main v1.2.0
[[ "$(cat "${TEST_PUSH_COUNT_FILE}")" == 3 ]]
[[ "$(grep -Fxc 1.2.0 "${CASE_ROOT}/update-version.log")" == 1 ]]
clear_test_failures

# The same bounded retry covers force-with-lease publication of aggregates.
initialize_repository
install_push_wrapper
export TEST_PUSH_MODE=transient TEST_PUSH_REF=main TEST_PUSH_FAILURES=2
run_update '1.2.0'
assert_same_ref main v1.2.0
[[ "$(cat "${TEST_PUSH_COUNT_FILE}")" == 3 ]]
clear_test_failures

# When a push reports failure after the ref it wanted is already in place, the publisher treats the push as successful.
initialize_repository
install_push_wrapper
export TEST_PUSH_MODE=applied TEST_PUSH_REF=v1.2.0 TEST_PUSH_FAILURES=0
run_update '1.2.0'
assert_same_ref main v1.2.0
[[ "$(cat "${TEST_PUSH_COUNT_FILE}")" == 1 ]]
clear_test_failures

# A genuinely different concurrent ref fails at once and the publisher leaves it untouched.
initialize_repository
seed_exact_branch 1.2.0
EXPECTED_SHA=$(git --git-dir="${REMOTE}" rev-parse refs/heads/v1.2.0)
commit_specification
PLAN=$(run_command '1.2.0' list)
BASE_SHA=$(jq -r '.baseSha' <<<"${PLAN}")
install_push_wrapper
export TEST_PUSH_MODE=conflict TEST_PUSH_REF=v1.2.0 TEST_PUSH_FAILURES=0
export TEST_PUSH_CONFLICT_SHA="${SPECIFICATION_SHA}"
REFRESH_EXIT=0
set +e
run_command '1.2.0' refresh --base-sha "${BASE_SHA}" --version 1.2.0 --upstream-version 1.2.0 >"${CASE_ROOT}/conflict.log" 2>&1
REFRESH_EXIT=${?}
set -e
[[ ${REFRESH_EXIT} == 1 ]]
[[ "$(cat "${TEST_PUSH_COUNT_FILE}")" == 1 ]]
assert_ref_sha v1.2.0 "${SPECIFICATION_SHA}"
[[ ${SPECIFICATION_SHA} != "${EXPECTED_SHA}" ]]
grep -Fq 'changed concurrently' "${CASE_ROOT}/conflict.log"
clear_test_failures

# The orchestrator retries an update-version invocation only when its output names a transient network failure.
initialize_repository
mkdir -p "${CASE_ROOT}/transient-attempts"
export TEST_TRANSIENT_UPDATE_VERSIONS=1.2.0
export TEST_TRANSIENT_ATTEMPT_DIR="${CASE_ROOT}/transient-attempts"
run_update '1.2.0'
assert_same_ref main v1.2.0
[[ "$(grep -Fxc 1.2.0 "${CASE_ROOT}/update-version.log")" == 2 ]]
[[ "$(cat "${CASE_ROOT}/transient-attempts/update-version-1.2.0")" == 2 ]]
clear_test_failures

initialize_repository
mkdir -p "${CASE_ROOT}/transient-attempts"
export TEST_TRANSIENT_UPDATE_VERSIONS=1.2.0
export TEST_TRANSIENT_ATTEMPT_DIR="${CASE_ROOT}/transient-attempts"
export TEST_TRANSIENT_FAILURE_MODE=python-tls-eof
run_update '1.2.0'
assert_same_ref main v1.2.0
[[ "$(grep -Fxc 1.2.0 "${CASE_ROOT}/update-version.log")" == 2 ]]
[[ "$(cat "${CASE_ROOT}/transient-attempts/update-version-1.2.0")" == 2 ]]
clear_test_failures

# The commits-API lag behind a just-pushed sibling ref ("No commit found for SHA") gets its own longer bounded retry.
initialize_repository
mkdir -p "${CASE_ROOT}/transient-attempts"
export TEST_TRANSIENT_UPDATE_VERSIONS=1.2.0
export TEST_TRANSIENT_ATTEMPT_DIR="${CASE_ROOT}/transient-attempts"
export TEST_TRANSIENT_FAILURE_MODE=github-ref
run_update '1.2.0'
assert_same_ref main v1.2.0
[[ "$(grep -Fxc 1.2.0 "${CASE_ROOT}/update-version.log")" == 2 ]]
[[ "$(cat "${CASE_ROOT}/transient-attempts/update-version-1.2.0")" == 2 ]]
clear_test_failures

initialize_repository
BRANCH_OWNED_FILES_OVERRIDE='pin.nix flake.lock wheels-*.json missing.txt' run_update '1.2.3-rc1'
assert_ref_version v1.2.3-rc1 1.2.3-rc1
! git --git-dir="${REMOTE}" cat-file -e 'refs/heads/v1.2.3-rc1:.gitattributes'

initialize_repository
seed_exact_branch 1.2.3-rc1
point_aggregate main 1.2.3-rc1
BRANCH_OWNED_FILES_OVERRIDE='pin.nix flake.lock wheels-*.json' run_update '1.2.4-rc1'
! git --git-dir="${REMOTE}" cat-file -e 'refs/heads/v1.2.4-rc1:.gitattributes'
assert_ref_version v1.2.4-rc1 1.2.4-rc1

initialize_repository
printf '%s\n' 'pin.nix merge=ours' 'flake.lock merge=ours' >"${CHECKOUT}/.gitattributes"
git -C "${CHECKOUT}" add .gitattributes
git -C "${CHECKOUT}" -c user.name=test -c user.email=test@example.com commit -qm 'legacy ownership attributes'
git -C "${CHECKOUT}" push -q origin main
seed_exact_branch 1.2.0
git -C "${CHECKOUT}" rm -q .gitattributes
git -C "${CHECKOUT}" -c user.name=test -c user.email=test@example.com commit -qm 'remove legacy ownership attributes'
git -C "${CHECKOUT}" push -q origin main
BRANCH_OWNED_FILES_OVERRIDE='pin.nix flake.lock' run_update '1.2.0'
! git --git-dir="${REMOTE}" cat-file -e 'refs/heads/v1.2.0:.gitattributes'
assert_ref_version v1.2.0 1.2.0

initialize_repository
printf '%s\n' ancestor >"${CHECKOUT}/owned-modified.txt"
printf '%s\n' ancestor >"${CHECKOUT}/owned-deleted.txt"
git -C "${CHECKOUT}" add owned-modified.txt owned-deleted.txt
git -C "${CHECKOUT}" -c user.name=test -c user.email=test@example.com commit -qm 'common owned files'
git -C "${CHECKOUT}" push -q origin main
seed_exact_branch 1.2.0
git -C "${CHECKOUT}" switch -q v1.2.0
printf '%s\n' branch >"${CHECKOUT}/owned-modified.txt"
git -C "${CHECKOUT}" rm -q owned-deleted.txt
git -C "${CHECKOUT}" add owned-modified.txt
git -C "${CHECKOUT}" -c user.name=test -c user.email=test@example.com commit -qm 'branch owned state'
git -C "${CHECKOUT}" push -q origin v1.2.0
git -C "${CHECKOUT}" switch -q main
printf '%s\n' base >"${CHECKOUT}/owned-modified.txt"
printf '%s\n' base >"${CHECKOUT}/owned-deleted.txt"
printf '%s\n' base >"${CHECKOUT}/owned-absent.txt"
git -C "${CHECKOUT}" add owned-modified.txt owned-deleted.txt owned-absent.txt
git -C "${CHECKOUT}" -c user.name=test -c user.email=test@example.com commit -qm 'base owned changes'
git -C "${CHECKOUT}" push -q origin main
BRANCH_OWNED_FILES_OVERRIDE='pin.nix flake.lock owned-*.txt' run_update '1.2.0'
[[ "$(git --git-dir="${REMOTE}" show 'refs/heads/v1.2.0:owned-modified.txt')" == branch ]]
! git --git-dir="${REMOTE}" cat-file -e 'refs/heads/v1.2.0:owned-deleted.txt'
! git --git-dir="${REMOTE}" cat-file -e 'refs/heads/v1.2.0:owned-absent.txt'

initialize_repository
mkdir -p "${CHECKOUT}/owned-dir" "${CHECKOUT}/absent-dir"
printf '%s\n' ancestor >"${CHECKOUT}/owned-dir/retained.txt"
printf '%s\n' ancestor >"${CHECKOUT}/owned-dir/removed.txt"
printf '%s\n' ancestor >"${CHECKOUT}/absent-dir/file.txt"
git -C "${CHECKOUT}" add owned-dir absent-dir
git -C "${CHECKOUT}" -c user.name=test -c user.email=test@example.com commit -qm 'common owned directories'
git -C "${CHECKOUT}" push -q origin main
seed_exact_branch 1.2.0
git -C "${CHECKOUT}" switch -q v1.2.0
printf '%s\n' branch >"${CHECKOUT}/owned-dir/retained.txt"
mkdir -p "${CHECKOUT}/owned-dir/nested"
printf '%s\n' branch >"${CHECKOUT}/owned-dir/nested/added.txt"
git -C "${CHECKOUT}" rm -q "owned-dir/removed.txt" "absent-dir/file.txt"
git -C "${CHECKOUT}" add owned-dir
git -C "${CHECKOUT}" -c user.name=test -c user.email=test@example.com commit -qm 'branch owned directories'
git -C "${CHECKOUT}" push -q origin v1.2.0
git -C "${CHECKOUT}" switch -q main
printf '%s\n' base >"${CHECKOUT}/owned-dir/retained.txt"
printf '%s\n' base >"${CHECKOUT}/owned-dir/removed.txt"
printf '%s\n' base >"${CHECKOUT}/owned-dir/base-only.txt"
printf '%s\n' base >"${CHECKOUT}/absent-dir/file.txt"
printf '%s\n' base >"${CHECKOUT}/absent-dir/base-only.txt"
git -C "${CHECKOUT}" add owned-dir absent-dir
git -C "${CHECKOUT}" -c user.name=test -c user.email=test@example.com commit -qm 'base owned directory changes'
git -C "${CHECKOUT}" push -q origin main
BRANCH_OWNED_FILES_OVERRIDE='pin.nix flake.lock owned-dir absent-dir' run_update '1.2.0'
[[ "$(git --git-dir="${REMOTE}" show 'refs/heads/v1.2.0:owned-dir/retained.txt')" == branch ]]
[[ "$(git --git-dir="${REMOTE}" show 'refs/heads/v1.2.0:owned-dir/nested/added.txt')" == branch ]]
! git --git-dir="${REMOTE}" cat-file -e 'refs/heads/v1.2.0:owned-dir/removed.txt'
! git --git-dir="${REMOTE}" cat-file -e 'refs/heads/v1.2.0:owned-dir/base-only.txt'
! git --git-dir="${REMOTE}" cat-file -e 'refs/heads/v1.2.0:absent-dir'

initialize_repository
printf '%s\n' legacy >"${CHECKOUT}/wheels-3.14.json"
git -C "${CHECKOUT}" add wheels-3.14.json
git -C "${CHECKOUT}" -c user.name=test -c user.email=test@example.com commit -qm 'legacy artifact layout'
git -C "${CHECKOUT}" push -q origin main
seed_exact_branch 1.2.0
git -C "${CHECKOUT}" rm -q wheels-3.14.json
printf '%s\n' base >"${CHECKOUT}/wheels-3.14-x86_64-linux.json"
git -C "${CHECKOUT}" add wheels-3.14-x86_64-linux.json
git -C "${CHECKOUT}" -c user.name=test -c user.email=test@example.com commit -qm 'system-qualified artifact layout'
git -C "${CHECKOUT}" push -q origin main
export TEST_STAGE_OWNED=1
BRANCH_OWNED_FILES_OVERRIDE='pin.nix flake.lock wheels-*.json' run_update '1.2.0'
[[ "$(git --git-dir="${REMOTE}" show 'refs/heads/v1.2.0:wheels-3.14-x86_64-linux.json')" == migrated ]]
! git --git-dir="${REMOTE}" cat-file -e 'refs/heads/v1.2.0:wheels-3.14.json'
clear_test_failures

initialize_repository
seed_exact_branch 1.2.0
git -C "${CHECKOUT}" switch -q v1.2.0
printf '%s\n' obsolete >"${CHECKOUT}/removed-by-update.txt"
git -C "${CHECKOUT}" add removed-by-update.txt
git -C "${CHECKOUT}" -c user.name=test -c user.email=test@example.com commit -qm 'add removable artifact'
git -C "${CHECKOUT}" push -q origin v1.2.0
git -C "${CHECKOUT}" switch -q main
export TEST_DELETE_OWNED=removed-by-update.txt
BRANCH_OWNED_FILES_OVERRIDE='pin.nix flake.lock removed-by-update.txt never-existed.txt' run_update '1.2.0'
! git --git-dir="${REMOTE}" cat-file -e 'refs/heads/v1.2.0:removed-by-update.txt'
clear_test_failures

# A schema with a placeholder template of its own carries every declared extra hash into the new branch. The pin therefore has one shape from the branch's first commit, and an empty field is what re-runs the producer's hook. This fixture carries no formatter, though a real flake root would, so the seeded lines are the flat ones the writer emitted. The formatter seam is the update-version suite's to cover.
initialize_repository
export PIN_SCHEMA=github EXTRA_HASHES='["v8.archive.aarch64-linux","v8.archive.x86_64-linux","v8.version"]'
export TEST_CAPTURED_PIN="${CASE_ROOT}/placeholder-pin"
run_update '1.2.3-rc1'
diff -u <(printf '%s\n' \
  '# Auto-managed by `nix run .#update-version`. Manual edits will be overwritten by the next bump.' \
  '{' \
  '  version = "1.2.3-rc1";' \
  '  sourceRev = "";' \
  '  sourceHash = "";' \
  '  v8.archive.aarch64-linux = "";' \
  '  v8.archive.x86_64-linux = "";' \
  '  v8.version = "";' \
  '}') "${CASE_ROOT}/placeholder-pin"
unset PIN_SCHEMA EXTRA_HASHES TEST_CAPTURED_PIN

# An oci producer enumerates its tree from the release source named in source.versions, so a source type with no enumeration of its own still discovers.
initialize_repository oci
export PIN_SCHEMA=oci SOURCE_TYPE=oci VERSION_SOURCE_TYPE=github
PLAN=$(run_command $'2026.9.4\n2026.10.0\n2026.10.1' list)
[[ "$(jq -c '[.versions[].version]' <<<"${PLAN}")" == '["2026.10.1","2026.10.0","2026.9.4"]' ]]
jq -e '.versions[0] == {version:"2026.10.1", upstreamVersion:"2026.10.1", stable:true}' <<<"${PLAN}" >/dev/null
unset PIN_SCHEMA SOURCE_TYPE VERSION_SOURCE_TYPE

# A version source the orchestrator cannot enumerate fails discovery by name, whatever the producer's own source type is.
initialize_repository oci
export PIN_SCHEMA=oci SOURCE_TYPE=github VERSION_SOURCE_TYPE=oci
run_failed_update '1.2.0'
grep -Fq 'error: update-branches cannot enumerate versions for source type oci' "${CASE_ROOT}/update.log"
unset PIN_SCHEMA SOURCE_TYPE VERSION_SOURCE_TYPE

# A registry's tag list names the images it publishes, so an oci producer whose version tree is that registry discovers from it, tracks the version each tag spells, and hands its updater the tag rather than the version, because the tag is the name that image has.
initialize_repository oci
export PIN_SCHEMA=oci SOURCE_TYPE=oci VERSION_SOURCE_TYPE=registry OCI_IMAGE_NAME=registry.example/image
export TEST_REGISTRY_TAGS=$'v1.2.3\nv1.2.2\nnightly'
PLAN=$(run_update '9.9.9' '["v"]' '' '' list)
[[ "$(jq -c '[.versions[].version]' <<<"${PLAN}")" == '["1.2.3","1.2.2"]' ]]
jq -e '.versions[0] == {version:"1.2.3", upstreamVersion:"v1.2.3", stable:true}' <<<"${PLAN}" >/dev/null
unset PIN_SCHEMA SOURCE_TYPE VERSION_SOURCE_TYPE OCI_IMAGE_NAME TEST_REGISTRY_TAGS

# The exact refresh job carries the registry's own tag to the version updater, which is the name it has to fetch: the canonical version is a branch name and a pin field, not an image.
initialize_repository oci
export PIN_SCHEMA=oci SOURCE_TYPE=oci VERSION_SOURCE_TYPE=registry OCI_IMAGE_NAME=registry.example/image
export TEST_REGISTRY_TAGS=$'v1.2.3' TEST_EXPECTED_UPSTREAM_VERSION='v1.2.3'
run_update '9.9.9' '["v"]'
assert_ref_oci_pin v1.2.3 '1.2.3' "${UPDATED_IMAGE_DIGEST}" "${UPDATED_IMAGE_HASH}"
[[ "$(cat "${CASE_ROOT}/update-version.log")" == '1.2.3' ]]
unset PIN_SCHEMA SOURCE_TYPE VERSION_SOURCE_TYPE OCI_IMAGE_NAME TEST_REGISTRY_TAGS TEST_EXPECTED_UPSTREAM_VERSION

# A registry publishing a version under two spellings has no single name for its image, so discovery stops instead of picking one of them by page order.
initialize_repository oci
export PIN_SCHEMA=oci SOURCE_TYPE=oci VERSION_SOURCE_TYPE=registry OCI_IMAGE_NAME=registry.example/image
export TEST_REGISTRY_TAGS=$'v1.2.3\n1.2.3'
run_failed_update '9.9.9' '["v",""]' '' '' list
grep -Fq 'are both tags of 1.2.3, so its image has no single name' "${CASE_ROOT}/update.log"
unset PIN_SCHEMA SOURCE_TYPE VERSION_SOURCE_TYPE OCI_IMAGE_NAME TEST_REGISTRY_TAGS

# The orchestrator seeds a new oci branch with the base pin's image content alone, even when the base branch already claims a version. The branch's own updater resolves that version's image and only then writes it.
initialize_repository oci-versioned
export PIN_SCHEMA=oci SOURCE_TYPE=oci VERSION_SOURCE_TYPE=github TEST_EXPECT_SEEDED_PIN=1
export VERSION_OVERRIDES='{"1.2.3+oe": "1.2.3"}' TEST_EXPECTED_UPSTREAM_VERSION='1.2.3+oe'
run_update '1.2.3+oe'
assert_ref_oci_pin v1.2.3 '1.2.3' "${UPDATED_IMAGE_DIGEST}" "${UPDATED_IMAGE_HASH}"
[[ "$(cat "${CASE_ROOT}/update-version.log")" == '1.2.3' ]]
assert_same_ref main v1.2.3
unset PIN_SCHEMA SOURCE_TYPE VERSION_SOURCE_TYPE TEST_EXPECT_SEEDED_PIN VERSION_OVERRIDES TEST_EXPECTED_UPSTREAM_VERSION

# Releases that share one image digest are each published as their own branch carrying its own version.
initialize_repository oci
export PIN_SCHEMA=oci SOURCE_TYPE=oci VERSION_SOURCE_TYPE=github
run_update $'1.2.3\n1.2.4'
assert_ref_oci_pin v1.2.3 '1.2.3' "${UPDATED_IMAGE_DIGEST}" "${UPDATED_IMAGE_HASH}"
assert_ref_oci_pin v1.2.4 '1.2.4' "${UPDATED_IMAGE_DIGEST}" "${UPDATED_IMAGE_HASH}"
assert_same_ref main v1.2.4
unset PIN_SCHEMA SOURCE_TYPE VERSION_SOURCE_TYPE

# A failed image resolution publishes nothing: no exact ref, no aggregate advance, and no base branch movement.
initialize_repository oci
BASE_MAIN_SHA=$(git --git-dir="${REMOTE}" rev-parse refs/heads/main)
export PIN_SCHEMA=oci SOURCE_TYPE=oci VERSION_SOURCE_TYPE=github
export GITHUB_STEP_SUMMARY="${CASE_ROOT}/summary.md"
run_failed_update '1.2.0' '["v",""]' '1.2.0'
assert_ref_sha main "${BASE_MAIN_SHA}"
assert_missing_ref v1.2.0
assert_missing_ref v1.2
assert_missing_ref v1
[[ "$(cat "${CASE_ROOT}/update-version.log")" == '1.2.0' ]]
grep -Fqx -- '- `v1.2.0`: update-version failed (exit 1)' "${GITHUB_STEP_SUMMARY}"
unset PIN_SCHEMA SOURCE_TYPE VERSION_SOURCE_TYPE GITHUB_STEP_SUMMARY

# A github source tracked by tags enumerates git tags, not GitHub Releases. An upstream that ships tags without releases has an empty releases list, so discovering from it tracks nothing.
initialize_repository
export VERSION_TRACK=tag TEST_TAGS_VERSIONS=$'v1.6.0\nv1.5.0\nnot-a-version'
PLAN=$(run_command '9.9.9' list)
[[ "$(jq -c '[.versions[].version]' <<<"${PLAN}")" == '["1.6.0","1.5.0"]' ]]
grep -Fqx -- '/repos/example/example/tags?per_page=30&page=1' "${CASE_ROOT}/gh-endpoints"
unset VERSION_TRACK TEST_TAGS_VERSIONS

# Without a tracking mode the github vocabulary names releases, matching the updater's own default.
initialize_repository
export TEST_TAGS_VERSIONS=$'v9.9.9'
PLAN=$(run_command '1.2.0' list)
[[ "$(jq -c '[.versions[].version]' <<<"${PLAN}")" == '["1.2.0"]' ]]
grep -Fqx -- '/repos/example/example/releases?per_page=30&page=1' "${CASE_ROOT}/gh-endpoints"
unset TEST_TAGS_VERSIONS

# GitHub answers one numbered page per request and names nothing that follows it. The enumeration keeps asking until a page comes back short of the page size.
initialize_repository
export GITHUB_PAGE_SIZE=2 TEST_VERSIONS_NEXT=$'v1.7.0'
PLAN=$(run_command $'v1.9.0\nv1.8.0' list)
[[ "$(jq -c '[.versions[].version]' <<<"${PLAN}")" == '["1.9.0","1.8.0","1.7.0"]' ]]
[[ "$(wc -l <"${CASE_ROOT}/gh-endpoints")" == 2 ]]
unset GITHUB_PAGE_SIZE TEST_VERSIONS_NEXT

# When one page fails, the retry covers that page alone, so the versions the other pages carried survive.
initialize_repository
export GITHUB_PAGE_SIZE=2 TEST_VERSIONS_NEXT=$'v1.7.0' TEST_GH_FLAKY_PAGES=2
PLAN=$(run_command $'v1.9.0\nv1.8.0' list)
[[ "$(jq -c '[.versions[].version]' <<<"${PLAN}")" == '["1.9.0","1.8.0","1.7.0"]' ]]
unset GITHUB_PAGE_SIZE TEST_VERSIONS_NEXT TEST_GH_FLAKY_PAGES

# A page that never answers ends discovery in failure. An enumeration that stopped partway would otherwise be taken for upstream's whole version list, and the versions it never reached would stay unbranched.
initialize_repository
export GITHUB_PAGE_SIZE=2 TEST_VERSIONS_NEXT=$'v1.7.0' TEST_GH_DEAD_PAGES=2
run_failed_update $'v1.9.0\nv1.8.0' '["v","V",""]' '' '' list
grep -Fq -- 'gh failed after 5 attempts' "${CASE_ROOT}/update.log"
grep -Fq -- '/repos/example/example/releases?per_page=2&page=2' "${CASE_ROOT}/gh-endpoints"
unset GITHUB_PAGE_SIZE TEST_VERSIONS_NEXT TEST_GH_DEAD_PAGES

# An empty enumeration says which endpoint was queried and how the source tracks, rather than guessing at why it came back empty.
initialize_repository
export VERSION_TRACK=tag TEST_TAGS_VERSIONS=''
run_failed_update '' '["v",""]' '' '' list
grep -Fq -- 'error: upstream discovery found no version names at /repos/example/example/tags for source type github tracking tag' "${CASE_ROOT}/update.log"
unset VERSION_TRACK TEST_TAGS_VERSIONS

# A gitlab project names its versions in its git tags, the same place its updater resolves a release from. Discovery therefore queries that endpoint instead of GitHub's.
initialize_repository
export SOURCE_TYPE=gitlab TEST_GITLAB_ENDPOINTS="${CASE_ROOT}/gitlab-endpoints" TEST_GITLAB_TAGS=$'v4.7.2\nv4.7.1'
PLAN=$(run_command '4.7.0' list)
[[ "$(jq -c '[.versions[].version]' <<<"${PLAN}")" == '["4.7.2","4.7.1"]' ]]
grep -Fqx -- 'https://gitlab.com/api/v4/projects/example%2Fexample/repository/tags?per_page=100&page=1' "${CASE_ROOT}/gitlab-endpoints"
[[ ! -s "${CASE_ROOT}/gh-endpoints" ]]
unset SOURCE_TYPE TEST_GITLAB_ENDPOINTS TEST_GITLAB_TAGS

# A self-hosted instance named by GITLAB_DOMAIN is the host discovery queries. Naming no domain keeps it on gitlab.com, which the case above covers.
initialize_repository
export SOURCE_TYPE=gitlab GITLAB_DOMAIN=invent.kde.org TEST_GITLAB_ENDPOINTS="${CASE_ROOT}/gitlab-endpoints" TEST_GITLAB_TAGS=$'v4.7.2'
PLAN=$(run_command '4.7.0' list)
[[ "$(jq -c '[.versions[].version]' <<<"${PLAN}")" == '["4.7.2"]' ]]
grep -Fqx -- 'https://invent.kde.org/api/v4/projects/example%2Fexample/repository/tags?per_page=100&page=1' "${CASE_ROOT}/gitlab-endpoints"
unset SOURCE_TYPE GITLAB_DOMAIN TEST_GITLAB_ENDPOINTS TEST_GITLAB_TAGS

# GitLab pages by number and names the page that follows in a response header. The enumeration ends only when a page stops pointing onward.
initialize_repository
export SOURCE_TYPE=gitlab TEST_GITLAB_ENDPOINTS="${CASE_ROOT}/gitlab-endpoints"
export TEST_GITLAB_TAGS=$'v4.7.2' TEST_GITLAB_NEXT_PAGE=2 TEST_GITLAB_TAGS_NEXT=$'v4.7.1\nv4.7.0'
PLAN=$(run_command '4.6.0' list)
[[ "$(jq -c '[.versions[].version]' <<<"${PLAN}")" == '["4.7.2","4.7.1","4.7.0"]' ]]
grep -Fqx -- 'https://gitlab.com/api/v4/projects/example%2Fexample/repository/tags?per_page=100&page=2' "${CASE_ROOT}/gitlab-endpoints"
unset SOURCE_TYPE TEST_GITLAB_ENDPOINTS TEST_GITLAB_TAGS TEST_GITLAB_NEXT_PAGE TEST_GITLAB_TAGS_NEXT

# An empty tag enumeration says which gitlab endpoint was queried rather than guessing at why it came back empty.
initialize_repository
export SOURCE_TYPE=gitlab TEST_GITLAB_TAGS=''
run_failed_update '' '["v",""]' '' '' list
grep -Fq -- 'error: upstream discovery found no version names at https://gitlab.com/api/v4/projects/example%2Fexample/repository/tags for source type gitlab tracking release' "${CASE_ROOT}/update.log"
unset SOURCE_TYPE TEST_GITLAB_TAGS

# An API that never stops pointing at a next page ends the run rather than letting the walk go on forever.
initialize_repository
export SOURCE_TYPE=gitlab GITLAB_MAX_PAGES=2 TEST_GITLAB_TAGS=$'v4.7.2' TEST_GITLAB_NEXT_PAGE=2 TEST_GITLAB_ALWAYS_NEXT_PAGE=1
run_failed_update '' '["v",""]' '' '' list
grep -Fq -- 'error: gitlab tag enumeration did not end within 2 pages' "${CASE_ROOT}/update.log"
unset SOURCE_TYPE GITLAB_MAX_PAGES TEST_GITLAB_TAGS TEST_GITLAB_NEXT_PAGE TEST_GITLAB_ALWAYS_NEXT_PAGE

# Under Actions, discovery also writes the fan-out that the workflow's later jobs read. That keeps the version logic here rather than in the workflow file.
initialize_repository
export GITHUB_OUTPUT="${CASE_ROOT}/outputs"
OUTPUTS="${GITHUB_OUTPUT}"
run_command $'1.2.3\n1.3.0' list
unset GITHUB_OUTPUT
[[ "$(sed -nE 's/^base_sha=//p' "${OUTPUTS}")" == "$(git --git-dir="${REMOTE}" rev-parse refs/heads/main)" ]]
[[ "$(sed -nE 's/^versions=//p' "${OUTPUTS}" | jq -c '[.[].version]')" == '["1.3.0","1.2.3"]' ]]

# A refreshed branch is built before it is pushed, so the pin an unbuildable package comes from is never what a consumer resolves. The run withholds the refresh instead of rolling it back. The version stays undiscovered and the next run retries it.
initialize_repository
export TEST_NIX_BUILD_FAILURES='1.2.0'
run_failed_update '1.2.0'
assert_missing_ref v1.2.0
assert_missing_ref v1.2
assert_missing_ref v1
assert_ref_version main 1.0.0
[[ "$(cat "${CASE_ROOT}/update-version.log")" == '1.2.0' ]]
grep -Fq -- 'a build or check failed at 1.2.0, so v1.2.0 was not published' "${CASE_ROOT}/update.log"
unset TEST_NIX_BUILD_FAILURES

# A producer whose deliverable is an overlay publishes no payload of its own, so the same gate that withheld the pin above has nothing to build here. Nothing to build is a pass, and this keeps an overlay-published producer from publishing a package just to satisfy the path that pushes it.
initialize_repository
export TEST_NIX_SELECTION='{"build":[],"skip":[]}'
run_command '1.2.0'
assert_ref_version v1.2.0 1.2.0
unset TEST_NIX_SELECTION

# The opt-out publishes anyway and says so on every run that honors it, so a pin nobody built stays visible in the log rather than being a silent default.
initialize_repository
export TEST_NIX_BUILD_FAILURES='1.2.0'
export BUILD_VERIFICATION_SKIP=true
LOG=$(run_command '1.2.0')
assert_ref_version v1.2.0 1.2.0
assert_same_ref main v1.2.0
grep -Fq -- 'publication verification skipped' <<<"${LOG}"
unset TEST_NIX_BUILD_FAILURES BUILD_VERIFICATION_SKIP

# The refresh formats what it changed before it commits, so a machine commit never leaves a repository failing its own formatting check. When formatting fails, nothing is committed and the version stays undiscovered for the next run.
initialize_repository
export TEST_NIX_FMT_FAILURES='1.2.0'
run_failed_update '1.2.0'
assert_missing_ref v1.2.0
assert_missing_ref v1.2
assert_missing_ref v1
assert_ref_version main 1.0.0
[[ "$(cat "${CASE_ROOT}/update-version.log")" == '1.2.0' ]]
grep -Fq -- 'nix fmt failed for v1.2.0' "${CASE_ROOT}/update.log"
unset TEST_NIX_FMT_FAILURES
