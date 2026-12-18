#!/usr/bin/env -S nix shell nixpkgs#bash nixpkgs#coreutils nixpkgs#gnugrep nixpkgs#jq --command bash

set -euo pipefail

# This suite exercises the build gate against a nix that answers from fixtures. What the tool owes its caller is the exact set of installables it hands to `nix build`, which packages it names as excused from the build, and which failures it refuses to mistake for a flake that publishes nothing.

# This suite runs the script through bash for determinism, so nothing else here would notice a missing executable bit. flake.nix's package wrapper execs the script directly, so a missing bit breaks every producer's run.
[[ -x ${BUILD_PACKAGES:?} ]] || {
  printf 'build script is not executable, so the package wrapper cannot exec it: %s\n' "${BUILD_PACKAGES}" >&2
  exit 1
}

CASES=$(mktemp -d)
STUB_NIX=$(mktemp -d)
trap 'rm -rf "${CASES}" "${STUB_NIX}"' EXIT
mkdir -p "${STUB_NIX}/bin"
# The stub is a script the tool execs by name, so its shebang has to resolve where the test runs. The bash already on PATH is the one that does.
{
  printf '#!%s\n' "$(command -v bash)"
  cat <<'STUB'
set -euo pipefail
printf '%s\n' "${*}" >>"${STUB_NIX_LOG:?}"
printf '%s\n' "${@}" >"${STUB_NIX_ARGV:?}"
if [[ ${1} == config && ${2} == show ]]; then
  if [[ -n ${STUB_NIX_NO_SYSTEM:-} ]]; then
    printf 'error: no system configured\n' >&2
    exit 1
  fi
  printf '%s\n' "${STUB_NIX_SYSTEM:?fixture: no system to report}"
  exit 0
fi
if [[ ${1} == eval ]]; then
  [[ -z ${STUB_NIX_EVAL_STDERR:-} ]] || printf '%s\n' "${STUB_NIX_EVAL_STDERR}" >&2
  if [[ -n ${STUB_NIX_FAST_PLAN:-} ]]; then
    COUNT_FILE="${STUB_NIX_LOG}.eval-count"
    COUNT=0
    if [[ -f ${COUNT_FILE} ]]; then COUNT=$(cat "${COUNT_FILE}"); fi
    COUNT=$((COUNT + 1))
    printf '%s\n' "${COUNT}" >"${COUNT_FILE}"
    if ((COUNT > 1)); then
      printf '%s\n' "${STUB_NIX_FAST_PLAN}"
      exit "${STUB_NIX_FAST_PLAN_STATUS:-0}"
    fi
  fi
  [[ -z ${STUB_NIX_SELECTION:-} ]] || printf '%s\n' "${STUB_NIX_SELECTION}"
  exit "${STUB_NIX_EVAL_STATUS:-0}"
fi
if [[ ${1} == flake && ${2} == lock ]]; then
  [[ -z ${STUB_NIX_LOCK_STDERR:-} ]] || printf '%s\n' "${STUB_NIX_LOCK_STDERR}" >&2
  exit "${STUB_NIX_LOCK_STATUS:-0}"
fi
exit "${STUB_NIX_BUILD_STATUS:-0}"
STUB
} >"${STUB_NIX}/bin/nix"
{
  printf '#!%s\n' "$(command -v bash)"
  cat <<'FAST_STUB'
set -euo pipefail
printf '%s\n' "${*}" >>"${STUB_FAST_LOG:?}"
printf '%s\n' "${@}" >"${STUB_FAST_ARGV:?}"
exit "${STUB_FAST_STATUS:-0}"
FAST_STUB
} >"${STUB_NIX}/bin/nix-fast-build"
chmod +x "${STUB_NIX}/bin/nix" "${STUB_NIX}/bin/nix-fast-build"

CASE=''
OUT=''
ERR=''
run_tool() {
  CASE=$(mktemp -d -p "${CASES}")
  OUT="${CASE}/stdout"
  ERR="${CASE}/stderr"
  (
    cd "${CASE}"
    PATH="${STUB_NIX}/bin:${PATH}" \
      BUILD_PACKAGES_SELECT="${BUILD_PACKAGES_SELECT:?}" \
      BUILD_PACKAGES_FAST="${BUILD_PACKAGES_FAST:-}" \
      BUILD_PACKAGES_FAST_BUILD="${BUILD_PACKAGES_FAST_BUILD:-nix-fast-build}" \
      BUILD_PACKAGES_FAST_PLAN="${BUILD_PACKAGES_FAST_PLAN:?}" \
      BUILD_PACKAGES_FAST_SELECT="${BUILD_PACKAGES_FAST_SELECT:?}" \
      STUB_NIX_LOG="${CASE}/nix-log" \
      STUB_NIX_ARGV="${CASE}/nix-argv" \
      STUB_NIX_SYSTEM="${STUB_NIX_SYSTEM:-x86_64-linux}" \
      STUB_NIX_SELECTION="${STUB_NIX_SELECTION:-}" \
      STUB_NIX_FAST_PLAN="${STUB_NIX_FAST_PLAN:-}" \
      STUB_NIX_FAST_PLAN_STATUS="${STUB_NIX_FAST_PLAN_STATUS:-0}" \
      STUB_NIX_EVAL_STATUS="${STUB_NIX_EVAL_STATUS:-0}" \
      STUB_NIX_EVAL_STDERR="${STUB_NIX_EVAL_STDERR:-}" \
      STUB_NIX_LOCK_STATUS="${STUB_NIX_LOCK_STATUS:-0}" \
      STUB_NIX_LOCK_STDERR="${STUB_NIX_LOCK_STDERR:-}" \
      STUB_NIX_BUILD_STATUS="${STUB_NIX_BUILD_STATUS:-0}" \
      STUB_NIX_NO_SYSTEM="${STUB_NIX_NO_SYSTEM:-}" \
      STUB_FAST_LOG="${CASE}/fast-log" \
      STUB_FAST_ARGV="${CASE}/fast-argv" \
      STUB_FAST_STATUS="${STUB_FAST_STATUS:-0}" \
      bash "${BUILD_PACKAGES}" "${@}" >"${OUT}" 2>"${ERR}"
  )
}

build_lines() { grep -E '^build ' "${CASE}/nix-log" || true; }

# This helper prints the arguments of the last nix call, one per line, so an argument that split on a space shows up as two.
last_call() { cat "${CASE}/nix-argv"; }

# The tool reports a package excused by passthru.ciBuildSkip with its reason, and still builds its siblings.
STUB_NIX_SELECTION='{"build": ["a", "z"], "skip": ["model"]}' run_tool
grep -Fxq 'skipped by passthru.ciBuildSkip: model' "${ERR}"
grep -Fxq 'building 2 package(s) for x86_64-linux.' "${OUT}"
[[ "$(last_call)" == "$(
  printf '%s\n' build --no-link -L --no-write-lock-file \
    '.#packages.x86_64-linux."a"' '.#packages.x86_64-linux."z"'
)" ]]
grep -Fq "eval --no-write-lock-file --json --apply" "${CASE}/nix-log"

# The tool evaluates and builds the flake the caller named.
STUB_NIX_SELECTION='{"build": ["a"], "skip": []}' run_tool --flake 'github:eg/other'
grep -Fq 'eval --no-write-lock-file --json --apply' "${CASE}/nix-log"
grep -Fq 'github:eg/other#packages.x86_64-linux."a"' "${CASE}/nix-argv"

# --dry-run reports the same installables and orders no build.
STUB_NIX_SELECTION='{"build": ["a", "z"], "skip": ["model"]}' run_tool --dry-run
grep -Fxq '.#packages.x86_64-linux."a"' "${OUT}"
grep -Fxq '.#packages.x86_64-linux."z"' "${OUT}"
[[ -z $(build_lines) ]]

# --system is what selects the family, so a cross-system audit reads the names it asks for.
STUB_NIX_SELECTION='{"build": ["a"], "skip": []}' run_tool --system aarch64-linux
grep -Fq '.#packages.aarch64-linux' "${CASE}/nix-log"
grep -Fxq 'build --no-link -L --no-write-lock-file .#packages.aarch64-linux."a"' "${CASE}/nix-log"

# An attribute name is not necessarily an identifier. A dot is not a nesting level and a leading digit is not a syntax error, so each name has to arrive as one argument.
STUB_NIX_SELECTION='{"build": ["8bitdo-2c-re", "a.b"], "skip": []}' run_tool
[[ "$(last_call)" == "$(
  printf '%s\n' build --no-link -L --no-write-lock-file \
    '.#packages.x86_64-linux."8bitdo-2c-re"' '.#packages.x86_64-linux."a.b"'
)" ]]

# A flake with no packages family for this system is not a failure. The run says what it found and builds nothing, which is what lets every published flake carry the gate.
STUB_NIX_EVAL_STATUS=1 \
  STUB_NIX_EVAL_STDERR="error: flake 'github:eg/x' does not provide attribute 'packages.x86_64-linux.packages.aarch64-darwin', 'legacyPackages.x86_64-linux.packages.aarch64-darwin' or 'packages.aarch64-darwin'" \
  run_tool --system aarch64-darwin
grep -Fxq 'publishes no packages for aarch64-darwin, so there is nothing to build.' "${OUT}"
[[ -z $(build_lines) ]]

# The same absent family is a failure for a caller that needs a build. That caller would read a clean exit as something having been built.
STUB_NIX_EVAL_STATUS=1 \
  STUB_NIX_EVAL_STDERR="error: flake 'github:eg/x' does not provide attribute 'packages.x86_64-linux.packages.aarch64-darwin', 'legacyPackages.x86_64-linux.packages.aarch64-darwin' or 'packages.aarch64-darwin'" \
  run_tool --system aarch64-darwin --require-build && {
  printf 'a required build over a flake with no family must not pass\n' >&2
  exit 1
}
grep -Fxq 'error: a build was required, and . publishes no packages for aarch64-darwin' "${ERR}"
[[ -z $(build_lines) ]]

# A flake that fails to evaluate is a failure, not an absent family. The reason reaches the caller, and the run does not pass.
STUB_NIX_EVAL_STATUS=1 STUB_NIX_EVAL_STDERR='error: boom' run_tool && {
  printf 'an evaluating flake that throws must not pass the build gate\n' >&2
  exit 1
}
grep -Fq 'error: boom' "${ERR}"
grep -Fq 'error: evaluating .#packages.x86_64-linux failed' "${ERR}"
[[ -z $(build_lines) ]]

# A selection the tool cannot read builds nothing, so the tool fails rather than reporting a gate that passed.
STUB_NIX_SELECTION='the selection expression is not the only thing that can go wrong' run_tool && {
  printf 'a selection that does not parse must not pass the build gate\n' >&2
  exit 1
}
grep -Fxq 'error: the selection did not report a build list and a skip list' "${ERR}"
[[ -z $(build_lines) ]]

# A nix that will not name the system it builds for cannot be asked what to build. It says so itself rather than evaluating an installable nobody asked for.
STUB_NIX_NO_SYSTEM=1 run_tool && {
  printf 'a nix that reports no system must not pass the build gate\n' >&2
  exit 1
}
grep -Fxq 'error: this nix does not report the system it builds for' "${ERR}"
[[ -z $(build_lines) ]]

# A family with every package excused leaves nothing to build, and the tool still names the reason.
STUB_NIX_SELECTION='{"build": [], "skip": ["model"]}' run_tool
grep -Fxq 'skipped by passthru.ciBuildSkip: model' "${ERR}"
grep -Fxq 'publishes no package for x86_64-linux that a runner builds.' "${OUT}"
[[ -z $(build_lines) ]]

# The all-excused family is the same failure.
STUB_NIX_SELECTION='{"build": [], "skip": ["model"]}' run_tool --require-build && {
  printf 'a required build with every package excused must not pass\n' >&2
  exit 1
}
grep -Fxq 'error: a build was required, and . publishes no package for x86_64-linux that a runner builds' "${ERR}"
[[ -z $(build_lines) ]]

# --require-build over a family that does exist builds exactly what the tool would build without the flag.
STUB_NIX_SELECTION='{"build": ["a"], "skip": []}' run_tool --require-build
grep -Fxq 'build --no-link -L --no-write-lock-file .#packages.x86_64-linux."a"' "${CASE}/nix-log"

# A failing build fails the gate, and the tool passes the builder's own output through.
STUB_NIX_SELECTION='{"build": ["a"], "skip": []}' STUB_NIX_BUILD_STATUS=17 run_tool && {
  printf 'a failed build must fail the gate\n' >&2
  exit 1
}
grep -Fxq 'build --no-link -L --no-write-lock-file .#packages.x86_64-linux."a"' "${CASE}/nix-log"

# --only builds the one named package and leaves its published siblings alone.
STUB_NIX_SELECTION='{"build": ["a", "z"], "skip": ["model"]}' run_tool --only z
grep -Fxq 'build --no-link -L --no-write-lock-file .#packages.x86_64-linux."z"' "${CASE}/nix-log"
grep -Fxq 'building 1 package(s) for x86_64-linux.' "${OUT}"

# A package excused from the gate is still built when named. The name says what to build, not what to gate.
STUB_NIX_SELECTION='{"build": ["a"], "skip": ["model"]}' run_tool --only model
grep -Fxq 'build --no-link -L --no-write-lock-file .#packages.x86_64-linux."model"' "${CASE}/nix-log"

# The tool refuses a name this flake does not publish instead of letting nix report it as a build error.
STUB_NIX_SELECTION='{"build": ["a"], "skip": []}' run_tool --only nope && {
  printf 'a package outside the published family must not be built\n' >&2
  exit 1
}
grep -Fxq 'error: . publishes no package named nope for x86_64-linux' "${ERR}"
[[ -z $(build_lines) ]]

STUB_NIX_SELECTION='{"build":["a"],"skip":[]}' \
  STUB_NIX_FAST_PLAN='{"fast":true,"systems":{"a":"x86_64-linux"}}' \
  BUILD_PACKAGES_FAST=1 run_tool
grep -Fq -- '--flake .#packages.x86_64-linux' "${CASE}/fast-log"
grep -Fq -- '--reference-lock-file' "${CASE}/fast-log"
grep -Fq -- '--systems x86_64-linux' "${CASE}/fast-log"
[[ -z $(build_lines) ]]

STUB_NIX_SELECTION='{"build":["a"],"skip":[]}' \
  STUB_NIX_FAST_PLAN='{"fast":false,"systems":{"a":null}}' \
  BUILD_PACKAGES_FAST=1 run_tool
grep -Fxq 'build --no-link -L --no-write-lock-file .#packages.x86_64-linux."a"' "${CASE}/nix-log"
[[ ! -e ${CASE}/fast-log ]]

STUB_NIX_SELECTION='{"build":["a"],"skip":[]}' \
  STUB_NIX_FAST_PLAN='{"fast":true,"systems":{"a":"aarch64-linux"}}' \
  BUILD_PACKAGES_FAST=1 run_tool
grep -Fxq 'build --no-link -L --no-write-lock-file .#packages.x86_64-linux."a"' "${CASE}/nix-log"
[[ ! -e ${CASE}/fast-log ]]

STUB_NIX_SELECTION='{"build":["a"],"skip":[]}' \
  STUB_NIX_FAST_PLAN='{"fast":true,"systems":{"a":"x86_64-linux"}}' \
  STUB_NIX_LOCK_STATUS=1 BUILD_PACKAGES_FAST=1 run_tool
grep -Fxq 'build --no-link -L --no-write-lock-file .#packages.x86_64-linux."a"' "${CASE}/nix-log"
[[ ! -e ${CASE}/fast-log ]]

STUB_NIX_SELECTION='{"build":["a"],"skip":[]}' \
  STUB_NIX_FAST_PLAN='{"fast":true,"systems":{"a":"x86_64-linux"}}' \
  STUB_NIX_FAST_PLAN_STATUS=1 BUILD_PACKAGES_FAST=1 run_tool
grep -Fxq 'build --no-link -L --no-write-lock-file .#packages.x86_64-linux."a"' "${CASE}/nix-log"
[[ ! -e ${CASE}/fast-log ]]

STUB_NIX_SELECTION='{"build":["a"],"skip":[]}' \
  STUB_NIX_FAST_PLAN='{"fast":true,"systems":{"a":"x86_64-linux"}}' \
  STUB_FAST_STATUS=17 BUILD_PACKAGES_FAST=1 run_tool && {
  printf 'a failed fast build must fail the gate\n' >&2
  exit 1
}
grep -Fq -- '--flake .#packages.x86_64-linux' "${CASE}/fast-log"

STUB_NIX_SELECTION='{"build":["a"],"skip":[]}' \
  STUB_NIX_FAST_PLAN='{"fast":true,"systems":{"a":"x86_64-linux"}}' \
  BUILD_PACKAGES_FAST=1 run_tool --only a
grep -Fxq 'build --no-link -L --no-write-lock-file .#packages.x86_64-linux."a"' "${CASE}/nix-log"
[[ ! -e ${CASE}/fast-log ]]

STUB_NIX_SELECTION='{"build":["a"],"skip":[]}' \
  STUB_NIX_FAST_PLAN='{"fast":true,"systems":{"a":"x86_64-linux"}}' \
  BUILD_PACKAGES_FAST=1 run_tool --system aarch64-linux
grep -Fxq 'build --no-link -L --no-write-lock-file .#packages.aarch64-linux."a"' "${CASE}/nix-log"
[[ ! -e ${CASE}/fast-log ]]

STUB_NIX_SELECTION='{"build":["a"],"skip":[]}' \
  STUB_NIX_FAST_PLAN='{"fast":true,"systems":{"a":"x86_64-linux"}}' \
  BUILD_PACKAGES_FAST=1 run_tool --dry-run
grep -Fxq '.#packages.x86_64-linux."a"' "${OUT}"
[[ ! -e ${CASE}/fast-log ]]
[[ -z $(build_lines) ]]
echo 'build-packages tests passed'
