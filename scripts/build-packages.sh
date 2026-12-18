#!/usr/bin/env -S nix shell nixpkgs#bash nixpkgs#jq nixpkgs#coreutils --command bash

# Builds every package a flake publishes for one system, which is the part of a flake's published surface that `nix flake check` only evaluates. See "Gate a pull request" in README.md for the gate this belongs to and for what it deliberately leaves out.
#
# Like the workflow refresher this is flake-lib's own tool rather than a copy each producer republishes, because nothing about the calling flake is baked into it: what to build is read from the flake at the revision the runner checked out.

set -euo pipefail

FLAKE='.'
SYSTEM=''
ONLY=''
DRY_RUN=false
REQUIRE_BUILD=false

die() {
  printf 'error: %s\n' "${1}" >&2
  exit 1
}

usage() {
  cat >&2 <<'USAGE'
usage: build-packages [--flake URL] [--system SYSTEM] [--only NAME] [--dry-run] [--require-build]

  --flake URL        flake to build, default: the working directory
  --system SYSTEM    system whose packages are built, default: the building system
  --only NAME        build one published package by name instead of the family, excusing nothing
  --dry-run          report what would be built and build nothing
  --require-build    fail when nothing would be built, for a caller whose verdict is that
                     something was built
USAGE
  exit 2
}

while [[ ${#} -gt 0 ]]; do
  case ${1} in
  --flake)
    FLAKE=${2:-}
    [[ -n ${FLAKE} ]] || usage
    shift 2
    ;;
  --system)
    SYSTEM=${2:-}
    [[ -n ${SYSTEM} ]] || usage
    shift 2
    ;;
  --only)
    ONLY=${2:-}
    [[ -n ${ONLY} ]] || usage
    shift 2
    ;;
  --dry-run)
    DRY_RUN=true
    shift
    ;;
  --require-build)
    REQUIRE_BUILD=true
    shift
    ;;
  -h | --help) usage ;;
  *) die "unrecognized argument: ${1}" ;;
  esac
done

SELECT=${BUILD_PACKAGES_SELECT:?required env var}
FAST=${BUILD_PACKAGES_FAST:-}

compose_selection() {
  local ADAPTER=${1} SYSTEM_ARG=${2:-}
  if [[ -n ${SYSTEM_ARG} ]]; then
    printf '(%s)(%s) %s' "$(cat "${ADAPTER}")" "$(cat "${SELECT}")" "${SYSTEM_ARG}"
  else
    printf '(%s)(%s)' "$(cat "${ADAPTER}")" "$(cat "${SELECT}")"
  fi
}

fast_select_expression() {
  local PLAN_EXPRESSION=${1}
  printf 'packages: let plan = %s packages; in builtins.listToAttrs (map (name: { inherit name; value = packages.${name}; }) plan.fast)' "${PLAN_EXPRESSION}"
}

HOST_SYSTEM=''
if [[ -z ${SYSTEM} ]]; then
  SYSTEM=$(nix config show system) || die "this nix does not report the system it builds for"
  HOST_SYSTEM=${SYSTEM}
fi

# The selection travels as text because a pure evaluation refuses a path literal. An absent output family and a flake that fails to evaluate reach this point with the same exit status, and only the first is named alone among the candidates in nix's message.
STDERR=$(mktemp)
trap 'rm -f "${STDERR}" "${STDERR}.lock"' EXIT
if ! SELECTION=$(nix eval --no-write-lock-file --json --apply "$(cat "${SELECT}")" "${FLAKE}#packages.${SYSTEM}" 2>"${STDERR}"); then
  cat "${STDERR}" >&2
  if grep -Fq "or 'packages.${SYSTEM}'" "${STDERR}"; then
    if [[ ${REQUIRE_BUILD} == true ]]; then
      die "a build was required, and ${FLAKE} publishes no packages for ${SYSTEM}"
    fi
    printf 'publishes no packages for %s, so there is nothing to build.\n' "${SYSTEM}"
    exit 0
  fi
  die "evaluating ${FLAKE}#packages.${SYSTEM} failed"
fi
cat "${STDERR}" >&2

# The lists below are read through a process substitution, whose exit status this shell cannot see, so the shape is required before it is read rather than trusted afterwards.
jq -e 'has("build") and has("skip")' >/dev/null <<<"${SELECTION}" ||
  die "the selection did not report a build list and a skip list"
mapfile -t BUILD_NAMES < <(jq -r '.build[]' <<<"${SELECTION}")
mapfile -t SKIPPED_NAMES < <(jq -r '.skip[]' <<<"${SELECTION}")

# A name outside the published family is refused here rather than reaching nix as a build error over a target nobody chose. The gate's excuse is not asked of it: the name says what to build, not what to gate.
if [[ -n ${ONLY} ]]; then
  ONLY_PUBLISHED=false
  for NAME in "${BUILD_NAMES[@]}" "${SKIPPED_NAMES[@]}"; do
    [[ ${NAME} == "${ONLY}" ]] && ONLY_PUBLISHED=true
  done
  if [[ ${ONLY_PUBLISHED} != true ]]; then
    die "${FLAKE} publishes no package named ${ONLY} for ${SYSTEM}"
  fi
  BUILD_NAMES=("${ONLY}")
  SKIPPED_NAMES=()
fi

if ((${#SKIPPED_NAMES[@]} > 0)); then
  printf 'skipped by passthru.ciBuildSkip: %s\n' "${SKIPPED_NAMES[*]}" >&2
fi

# Quoted because an attribute name is not necessarily an identifier: a name with a dot in it would otherwise read as a nested attribute, and one starting with a digit would not read at all. nix resolves either form once quoted.
TARGETS=()
for NAME in "${BUILD_NAMES[@]}"; do
  TARGETS+=("${FLAKE}#packages.${SYSTEM}.\"${NAME}\"")
done

if ((${#TARGETS[@]} == 0)); then
  if [[ ${REQUIRE_BUILD} == true ]]; then
    die "a build was required, and ${FLAKE} publishes no package for ${SYSTEM} that a runner builds"
  fi
  printf 'publishes no package for %s that a runner builds.\n' "${SYSTEM}"
  exit 0
fi

if [[ ${DRY_RUN} == true ]]; then
  printf '%s\n' "${TARGETS[@]}"
  exit 0
fi

FAST_NAMES=()
REMAINDER_NAMES=("${BUILD_NAMES[@]}")
FAST_PLAN_EXPRESSION=''
FAST_SELECT_EXPRESSION=''
if [[ -n ${FAST} && -z ${ONLY} ]]; then
  if [[ -z ${HOST_SYSTEM} ]]; then
    HOST_SYSTEM=$(nix config show system) || die "this nix does not report the system it builds for"
  fi
  if [[ ${SYSTEM} == "${HOST_SYSTEM}" ]]; then
    FAST_PLAN_EXPRESSION=$(compose_selection "${BUILD_PACKAGES_FAST_PLAN:?required env var}" "\"${SYSTEM}\"")
    FAST_SELECT_EXPRESSION=$(fast_select_expression "${FAST_PLAN_EXPRESSION}")
    FAST_PLAN=$(nix eval --no-write-lock-file --json --apply "${FAST_PLAN_EXPRESSION}" "${FLAKE}#packages.${SYSTEM}" 2>/dev/null) || FAST_PLAN='{}'
    if jq -e 'has("fast") and has("remainder")' >/dev/null 2>&1 <<<"${FAST_PLAN}"; then
      mapfile -t FAST_NAMES < <(jq -r '.fast[]' <<<"${FAST_PLAN}")
      mapfile -t REMAINDER_NAMES < <(jq -r '.remainder[]' <<<"${FAST_PLAN}")
    fi
  fi
fi

REMAINDER_TARGETS=()
for NAME in "${REMAINDER_NAMES[@]}"; do
  REMAINDER_TARGETS+=("${FLAKE}#packages.${SYSTEM}.\"${NAME}\"")
done

printf 'building %d package(s) for %s.\n' "${#TARGETS[@]}" "${SYSTEM}"
if ((${#FAST_NAMES[@]} > 0)); then
  LOCK="${STDERR}.lock"
  if nix flake lock --output-lock-file "${LOCK}" "${FLAKE}" 2>"${STDERR}"; then
    cat "${STDERR}" >&2
    "${BUILD_PACKAGES_FAST_BUILD:?required env var}" \
      --flake "${FLAKE}#packages.${SYSTEM}" \
      --reference-lock-file "${LOCK}" \
      --select "${FAST_SELECT_EXPRESSION}" \
      --systems "${SYSTEM}" \
      --eval-workers 2 \
      --eval-max-memory-size 2048 \
      --max-jobs 2
  else
    cat "${STDERR}" >&2
    REMAINDER_TARGETS=("${TARGETS[@]}")
  fi
fi

if ((${#REMAINDER_TARGETS[@]} > 0)); then
  nix build --no-link -L --no-write-lock-file "${REMAINDER_TARGETS[@]}"
fi
