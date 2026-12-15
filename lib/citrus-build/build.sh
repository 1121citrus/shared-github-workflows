# shellcheck shell=bash
# citrus-build — the shared build stages for the 1121citrus image
# repositories, sourced by each repository's ./build entry point.
#
# Copyright (C) 2025-2026 James Hanlon [mailto:jim@hanlonsoftware.com]
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# A repository vendors this file unmodified under lib/citrus-build/ and
# describes itself in build.conf (plain Bash assignments). The entry point
# sources this file and calls citrus_build_main. Every stage is a function,
# so a repository can redefine one in build.hooks.sh without editing this
# copy. See lib/citrus-build/README.md for the settings and the stages.
#
# Variables that stages, smoke commands, and hooks may read:
#   script_dir   absolute path of the repository (the build context)
#   full_image   REGISTRY/IMAGE_NAME
#   VERSION      the image tag being built
#   DRY_RUN      true when commands are printed instead of run

# ---------------------------------------------------------------------------
# Tool image pins. build.conf may override any of them.
# ---------------------------------------------------------------------------
# Print the default tool image pins as assignments for the caller to apply.
# Args:
#   None
# Returns:
#   0; sets the *_IMAGE and *_TAG globals that build.conf left unset
_cb_default_pins() {
    : "${ALPINE_CACHE_IMAGE:=alpine}"
    : "${ALPINE_CACHE_TAG:=3.20}"
    : "${ALPINE_RESET_IMAGE:=alpine}"
    : "${ALPINE_RESET_TAG:=3.21}"
    : "${BATS_IMAGE:=bats/bats}"
    : "${BATS_TAG:=1.13.0}"
    : "${BATS_KCOV_IMAGE:=1121citrus/bats-kcov}"
    : "${BATS_KCOV_TAG:=1.0.6}"
    : "${CURL_IMAGE:=curlimages/curl}"
    : "${CURL_TAG:=8.23.0}"
    : "${DIVE_DOCKER_CLIENT_API:=1.47}"
    : "${DIVE_IMAGE:=wagoodman/dive}"
    : "${DIVE_TAG:=v0.13.1}"
    : "${GRYPE_IMAGE:=anchore/grype}"
    : "${GRYPE_TAG:=v0.112.0}"
    : "${HADOLINT_IMAGE:=hadolint/hadolint}"
    : "${HADOLINT_TAG:=v2.15.0}"
    : "${JQ_IMAGE:=ghcr.io/jqlang/jq}"
    : "${JQ_TAG:=1.8.2}"
    : "${MARKDOWNLINT_IMAGE:=ghcr.io/igorshubovych/markdownlint-cli}"
    : "${MARKDOWNLINT_TAG:=v0.48.0}"
    : "${SCC_IMAGE:=ghcr.io/boyter/scc}"
    : "${SCC_TAG:=v3.7.0}"
    : "${SHELLCHECK_IMAGE:=koalaman/shellcheck}"
    : "${SHELLCHECK_TAG:=v0.11.0}"
    : "${TRIVY_IMAGE:=aquasec/trivy}"
    : "${TRIVY_TAG:=0.71.2}"
}

# Set every build.conf setting that the repository did not set.
# Args:
#   None
# Returns:
#   0; sets the settings globals documented in README.md
_cb_default_settings() {
    : "${IMAGE_NAME:=}"
    : "${IMAGE_LATEST_ON_LOCAL:=false}"
    : "${IMAGE_VERSION_BUILD_ARG:=false}"
    [[ -v IMAGE_BUILD_ARGS ]] || IMAGE_BUILD_ARGS=()
    [[ -v IMAGE_BUILD_ARGS_FROM_ENV ]] || IMAGE_BUILD_ARGS_FROM_ENV=()
    : "${LINT_HADOLINT_CONFIG:=}"
    : "${LINT_SHELLCHECK_DISCOVER:=false}"
    [[ -v LINT_SHELLCHECK_FLAGS ]] || LINT_SHELLCHECK_FLAGS=()
    : "${LINT_SHELLCHECK_READ_ONLY:=false}"
    [[ -v LINT_SHELLCHECK_TARGETS ]] || LINT_SHELLCHECK_TARGETS=()
    : "${LINT_SHELLCHECK_WORKDIR:=/mnt}"
    : "${TEST_MODE:=bats}"
    [[ -v TEST_BATS_FILES ]] || TEST_BATS_FILES=()
    [[ -v TEST_CHMOD_TARGETS ]] || TEST_CHMOD_TARGETS=()
    : "${TEST_RUN_ALL_CMD:=./test/run-all}"
    : "${SMOKE_TYPE:=}"
    : "${SMOKE_BINARY:=}"
    [[ -v SMOKE_COMMANDS ]] || SMOKE_COMMANDS=()
    : "${SMOKE_ENTRYPOINT:=}"
    : "${SMOKE_HELP_ARG:=--help}"
    : "${SMOKE_HELP_BINARY:=}"
    : "${COVERAGE_STAGE:=}"
    [[ -v COVERAGE_ARGS ]] || COVERAGE_ARGS=()
    [[ -v COVERAGE_TEST_FILES ]] || COVERAGE_TEST_FILES=()
    [[ -v SCAN_ADVISORY ]] || SCAN_ADVISORY=()
    : "${SCAN_CACHE_WARN_DAYS:=}"
    : "${SCAN_DEPENDABOT_REPOSITORY:=}"
    : "${SCAN_DEPENDABOT_STRICT_BRANCH:=main}"
    [[ -v SCAN_GATING ]] || SCAN_GATING=(trivy grype scout)
    : "${SCAN_TRIVY_IGNOREFILE:=}"
}

# ---------------------------------------------------------------------------
# Small helpers
# ---------------------------------------------------------------------------
# Return 0 when the word is one of the remaining arguments.
# Args:
#   $1 - the word to look for
#   $@ - the list to search
# Returns:
#   0 when found, 1 otherwise
_cb_contains() {
    local word="$1" item
    shift
    for item in "$@"; do
        [[ "${item}" == "${word}" ]] && return 0
    done
    return 1
}

# Print a message and stop the build.
# Args:
#   $@ - message words
# Returns:
#   Does not return; exits 1
_cb_die() {
    echo "build: $*" >&2
    exit 1
}

# Return 0 when the advisement is available to this repository.
# Args:
#   $1 - advisement name (churn, coverage, dive, metrics, scout)
# Returns:
#   0 when available, 1 otherwise
_cb_has_advisement() {
    _cb_contains "$1" "${_cb_advisements[@]}"
}

# Return 0 when the named scanner gates the build.
# Args:
#   $1 - scanner name (trivy, grype, scout)
# Returns:
#   0 when it gates, 1 otherwise
_cb_gates() {
    _cb_contains "$1" "${SCAN_GATING[@]}"
}

# Portable absolute-path resolver (macOS BSD readlink lacks -f).
# Args:
#   $1 - path
# Returns:
#   0 and writes the absolute path to stdout
_portable_readlink() {
    if command -v realpath >/dev/null 2>&1; then
        realpath "$1"
    elif readlink -f "$1" >/dev/null 2>&1; then
        readlink -f "$1"
    else
        (cd "$(dirname "$1")" && printf '%s/%s\n' "$(pwd -P)" "$(basename "$1")")
    fi
}

# Set every advisement flag to the same value.
# Args:
#   $1 - true or false
# Returns:
#   0
_cb_set_advisements() {
    local adv
    for adv in "${_cb_advisements[@]}"; do
        printf -v "ADVISE_${adv^^}" '%s' "$1"
    done
}

# Reject a build.conf that names a value the library does not know.
# Args:
#   None
# Returns:
#   0 when the settings are consistent; exits 1 otherwise
_cb_validate_settings() {
    local item

    [[ -n "${IMAGE_NAME}" ]] || _cb_die "build.conf must set IMAGE_NAME"
    case "${TEST_MODE}" in
        bats|bats-docker-cli|run-all|run-all-image) ;;
        *) _cb_die "unknown TEST_MODE: ${TEST_MODE}" ;;
    esac
    case "${SMOKE_TYPE}" in
        ''|binary|commands|entrypoint) ;;
        *) _cb_die "unknown SMOKE_TYPE: ${SMOKE_TYPE}" ;;
    esac
    case "${COVERAGE_STAGE}" in
        ''|3c|5d) ;;
        *) _cb_die "unknown COVERAGE_STAGE: ${COVERAGE_STAGE}" ;;
    esac
    _cb_gates trivy || _cb_die "SCAN_GATING must include trivy"
    if [[ "${COVERAGE_STAGE}" == "5d" ]]; then
        _cb_contains coverage "${SCAN_ADVISORY[@]}" \
            || _cb_die "COVERAGE_STAGE=5d needs coverage in SCAN_ADVISORY"
    fi
    for item in "${SCAN_GATING[@]}"; do
        case "${item}" in
            trivy|grype|scout) ;;
            *) _cb_die "unknown gating scanner: ${item}" ;;
        esac
    done
    for item in "${SCAN_ADVISORY[@]}"; do
        case "${item}" in
            churn|dive|metrics) ;;
            coverage)
                [[ "${COVERAGE_STAGE}" == "5d" ]] \
                    || _cb_die "advisement coverage needs COVERAGE_STAGE=5d"
                ;;
            scout)
                ! _cb_gates scout \
                    || _cb_die "scout cannot be both gating and advisory"
                ;;
            *) _cb_die "unknown advisement: ${item}" ;;
        esac
    done
}

# ---------------------------------------------------------------------------
# Command execution
# ---------------------------------------------------------------------------
# Execute a command, or print it for --dry-run.
# Args:
#   $@ - the command
# Returns:
#   The command's status; 0 in dry-run mode
run() {
    if [[ "${DRY_RUN}" == "true" ]]; then
        echo "[DRY RUN]" "$@" >&2
    else
        "$@"
    fi
}

# Run a command with a timeout (no external 'timeout' binary required).
# Backgrounds the command, starts a watchdog that kills it after SECONDS,
# then waits.  In --dry-run mode just prints the command.
# Args:
#   $1 - seconds
#   $@ - the command
# Returns:
#   The command's status; 0 in dry-run mode
_timed() {
    local secs="$1"; shift
    if [[ "${DRY_RUN}" == "true" ]]; then
        echo "[DRY RUN] (${secs}s timeout)" "$@" >&2
        return 0
    fi
    "$@" &
    local _pid=$!
    # The watchdog kills its own sleep when it is stopped, so no sleep
    # outlives the command (a stray one also holds the caller's output
    # open, which stalls anything waiting for that output to end). The
    # trap kills the subshell's jobs rather than a saved PID: Bash runs
    # a trap only between commands, and a TERM that lands after the
    # sleep starts but before its PID is saved would find no PID. The
    # job table already holds the sleep at that point. The wait reaps
    # it, so no sleep remains once _timed returns.
    (
        trap 'kill $(jobs -p) 2>/dev/null; wait; exit 0' TERM
        sleep "${secs}" &
        wait "$!" && kill "${_pid}" 2>/dev/null
    ) >/dev/null 2>&1 &
    local _watcher=$!
    wait "${_pid}" 2>/dev/null; local _rc=$?
    kill "${_watcher}" 2>/dev/null
    wait "${_watcher}" 2>/dev/null || true
    return "${_rc}"
}

# ---------------------------------------------------------------------------
# Scanner database caches
# ---------------------------------------------------------------------------
# Return 0 if the Grype vulnerability database is present and valid inside
# the cache volume. Always returns 1 in dry-run mode (safe-fail).
# Args:
#   $1 - volume name
# Returns:
#   0 when ready, non-zero otherwise
grype_db_ready() {
    local volume_name="$1"

    if [[ "${DRY_RUN}" == "true" ]]; then
        return 1
    fi

    docker run --rm \
        -e "GRYPE_DB_CACHE_DIR=${GRYPE_DB_CACHE_DIR}" \
        -v "${volume_name}:${GRYPE_DB_CACHE_DIR}" \
        "${GRYPE_IMAGE}:${GRYPE_TAG}" db status >/dev/null 2>&1
}

# Print the age in whole days of the Grype DB, or fail when it is absent.
# All date arithmetic runs inside the container for host portability.
# Args:
#   None
# Returns:
#   0 and writes the age to stdout; -1 in dry-run mode
grype_cache_age_days() {
    if [[ "${DRY_RUN}" == "true" ]]; then echo -1; return 0; fi
    # shellcheck disable=SC2016
    docker run --rm \
        -v "${GRYPE_CACHE_VOLUME}:/grype-db" \
        "${ALPINE_CACHE_IMAGE}:${ALPINE_CACHE_TAG}" sh -c '
            ts=$(grep built /grype-db/*/metadata.json 2>/dev/null \
                | head -1 \
                | sed "s/.*\"built\":[[:space:]]*\"\([^\"]*\)\".*/\1/") || exit 1
            [ -z "$ts" ] && exit 1
            ts=$(printf "%s" "$ts" | sed "s/\.[^Z]*Z$//" | tr -d Z | tr T " ")
            epoch=$(date -d "$ts" +%s 2>/dev/null) || exit 1
            echo $(( ($(date +%s) - epoch) / 86400 ))
        ' 2>/dev/null
}

# Parse the --cache flag value and set the cache-control flags.
# Accepts semicolon-separated key=value pairs, such as
# "reset=trivy;skip-update=grype".
# Args:
#   $1 - the rules
# Returns:
#   0; exits 1 on malformed input
parse_cache_rules() {
    local rules="$1"
    local entry key value
    local -a _cache_rules
    IFS=';' read -ra _cache_rules <<< "${rules}"

    for entry in "${_cache_rules[@]}"; do
        key="${entry%%=*}"
        value="${entry#*=}"
        key="${key//[[:space:]]/}"
        value="${value//[[:space:]]/}"
        key="${key,,}"
        value="${value,,}"

        if [[ -z "${key}" && -z "${value}" ]]; then
            continue
        fi

        if [[ "${entry}" != *=* || -z "${key}" || -z "${value}" ]]; then
            echo "Invalid --cache rule: ${entry}" >&2
            exit 1
        fi

        case "${key}" in
            reset|skip-update)
                set_cache_targets "${key}" "${value}"
                ;;
            *)
                echo "Unknown --cache rule key: ${key}" >&2
                exit 1
                ;;
        esac
    done
}

# Wipe and recreate a Docker volume used as a scanner DB cache.
# Args:
#   $1 - volume name
# Returns:
#   The container's status
reset_cache_db() {
    local volume_name="$1"
    run docker run --rm \
        -v "${volume_name}:/cache" \
        "${ALPINE_RESET_IMAGE}:${ALPINE_RESET_TAG}" \
        sh -c "rm -rf /cache/* && mkdir -p /cache"
}

# Set cache-control flags for the named scanner targets.
# Args:
#   $1 - mode (reset or skip-update)
#   $2 - comma-separated targets (trivy, grype, all)
# Returns:
#   0; exits 1 on an unknown target
set_cache_targets() {
    local mode="$1"
    local targets_csv="$2"
    local target
    local -a _cache_targets
    IFS=',' read -ra _cache_targets <<< "${targets_csv}"

    for target in "${_cache_targets[@]}"; do
        case "${target}" in
            trivy|grype|all) ;;
            *)
                echo "Unknown cache target: ${target}" >&2
                exit 1
                ;;
        esac
        if [[ "${target}" == "trivy" || "${target}" == "all" ]]; then
            [[ "${mode}" == "reset" ]] && CACHE_RESET_TRIVY=true
            [[ "${mode}" == "skip-update" ]] && CACHE_SKIP_UPDATE_TRIVY=true
        fi
        if [[ "${target}" == "grype" || "${target}" == "all" ]]; then
            [[ "${mode}" == "reset" ]] && CACHE_RESET_GRYPE=true
            [[ "${mode}" == "skip-update" ]] && CACHE_SKIP_UPDATE_GRYPE=true
        fi
    done
    return 0
}

# Print the age in whole days of the Trivy DB, or fail when it is absent.
# Args:
#   None
# Returns:
#   0 and writes the age to stdout; -1 in dry-run mode
trivy_cache_age_days() {
    if [[ "${DRY_RUN}" == "true" ]]; then echo -1; return 0; fi
    # shellcheck disable=SC2016
    docker run --rm \
        -v "${TRIVY_CACHE_VOLUME}:/cache" \
        "${ALPINE_CACHE_IMAGE}:${ALPINE_CACHE_TAG}" sh -c '
            meta=$(cat /cache/db/metadata.json 2>/dev/null) || exit 1
            ts=$(printf "%s" "$meta" \
                | sed -n "s/.*\"DownloadedAt\":\"\([^\"]*\)\".*/\1/p") || exit 1
            [ -z "$ts" ] && exit 1
            ts=$(printf "%s" "$ts" | sed "s/\.[^Z]*Z$//" | tr -d Z | tr T " ")
            epoch=$(date -d "$ts" +%s 2>/dev/null) || exit 1
            echo $(( ($(date +%s) - epoch) / 86400 ))
        ' 2>/dev/null
}

# Return 0 if a file exists inside a Docker volume. Always returns 1 in
# dry-run mode (safe-fail).
# Args:
#   $1 - volume name
#   $2 - absolute path inside the volume
# Returns:
#   0 when present, non-zero otherwise
volume_has_file() {
    local volume_name="$1"
    local file_path="$2"

    if [[ "${DRY_RUN}" == "true" ]]; then
        return 1
    fi

    docker run --rm \
        -v "${volume_name}:/cache" \
        "${ALPINE_CACHE_IMAGE}:${ALPINE_CACHE_TAG}" \
        sh -c "test -f \"${file_path}\""
}

# Warn about each scanner DB older than CACHE_WARN_DAYS. Skips DBs that
# are absent or whose age cannot be determined.
# Args:
#   None
# Returns:
#   0
warn_stale_cache() {
    local warn_days="${CACHE_WARN_DAYS}"
    if [[ "${warn_days}" -le 0 ]]; then return 0; fi

    local trivy_age grype_age
    trivy_age=$(trivy_cache_age_days 2>/dev/null) || trivy_age=-1
    grype_age=$(grype_cache_age_days 2>/dev/null) || grype_age=-1

    if [[ "${trivy_age}" -ge 0 && "${trivy_age}" -ge "${warn_days}" ]]; then
        echo "    WARNING: Trivy DB is ${trivy_age} day(s) old" \
             "— consider: ./build --cache reset=trivy" >&2
    fi
    if [[ "${grype_age}" -ge 0 && "${grype_age}" -ge "${warn_days}" ]]; then
        echo "    WARNING: Grype DB is ${grype_age} day(s) old" \
             "— consider: ./build --cache reset=grype" >&2
    fi
}

# Write the optional aggregate JSON report combining the test and staging
# summary artifacts.
# Args:
#   None
# Returns:
#   0
write_build_report() {
    if [[ -z "${BUILD_REPORT_JSON:-}" ]]; then
        return 0
    fi

    local test_json="null"
    local staging_json="null"

    if [[ -n "${TEST_SUMMARY_JSON:-}" && -f "${TEST_SUMMARY_JSON}" ]]; then
        test_json=$(cat "${TEST_SUMMARY_JSON}")
    fi

    if [[ -n "${STAGING_SUMMARY_JSON:-}" && -f "${STAGING_SUMMARY_JSON}" ]]; then
        staging_json=$(cat "${STAGING_SUMMARY_JSON}")
    fi

    mkdir -p "$(dirname "${BUILD_REPORT_JSON}")"

    cat > "${BUILD_REPORT_JSON}" <<EOF
{
  "kind": "build-report",
  "timestamp": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
  "image": "${full_image}:${VERSION}",
  "test": ${test_json},
  "staging": ${staging_json}
}
EOF

    echo "    report: ${BUILD_REPORT_JSON}" >&2
    if [[ -n "${TEST_SUMMARY_JSON:-}" ]]; then
        echo "    report section test: ${TEST_SUMMARY_JSON}" >&2
    fi
    if [[ -n "${STAGING_SUMMARY_JSON:-}" ]]; then
        echo "    report section staging: ${STAGING_SUMMARY_JSON}" >&2
    fi
}

# ---------------------------------------------------------------------------
# Start-up: runtime defaults, arguments, version, tags, banner
# ---------------------------------------------------------------------------
# Print the help text for this repository's settings.
# Args:
#   None
# Returns:
#   0 and writes the help to stdout
_cb_usage() {
    local advisements="none" quoted
    if [[ ${#_cb_advisements[@]} -gt 0 ]]; then
        advisements="${_cb_advisements[*]}"
        quoted=$(printf "'%s', " "${_cb_advisements[@]}")
        quoted="${quoted%, }"
    else
        quoted="(none)"
    fi
    cat << EOF
build — local CI equivalent for ${IMAGE_NAME}.

SYNOPSIS
  build [--version VERSION] [--registry REGISTRY]
        [--no-lint] [--no-test] [--run-staging]
EOF
    [[ -n "${SMOKE_TYPE}" ]] && echo "        [--no-smoke]"
    [[ "${COVERAGE_STAGE}" == "3c" ]] && echo "        [--no-coverage]"
    cat << EOF
        [--no-scan]
        [--advise [ADVISEMENTS]] [--advice [ADVISEMENTS]] [--no-advise]
        [--cache CACHE_RULES]
        [--dry-run] [--help]

STAGES (run in order)
  1.  Lint      — hadolint (Dockerfile) + shellcheck + markdownlint
  2.  Build     — single-platform --load into local Docker daemon
  3.  Test      — test/run-all, or the configured bats suite
EOF
    [[ -n "${SMOKE_TYPE}" ]] \
        && echo "  3b. Smoke     — built-image sanity check (blocking)"
    [[ "${COVERAGE_STAGE}" == "3c" ]] \
        && echo "  3c. Coverage  — bats-coverage report (advisory only)"
    cat << EOF
  3d. Staging   — optional integration harness (only with --run-staging)
  4.  Scan      — gating scans: ${SCAN_GATING[*]}
  4d. Dependabot — fails while a Dependabot pull request is open
  5.  Advise    — advisory scans, off by default: ${advisements}

OPTIONS
  --version VERSION   Tag the image with VERSION, e.g. "1.2.3". Default:
                      "dev-<git-short-sha>", so local builds are never
                      confused with released artifacts.
  --registry REGISTRY Prefix of the local image name. Default: 1121citrus
  --no-lint           Skip Stage 1.
  --no-test           Skip Stage 3.
  --run-staging       Run test/staging after Stage 3.
EOF
    [[ -n "${SMOKE_TYPE}" ]] \
        && echo "  --no-smoke          Skip the built-image smoke test."
    [[ "${COVERAGE_STAGE}" == "3c" ]] \
        && echo "  --no-coverage       Skip the bats-coverage report."
    cat << EOF
  --no-scan           Skip the gating scans and the Dependabot check.
                      Also skips advisory scans unless --advise is
                      given as well.
  --advise [ADVISEMENTS], --advice [ADVISEMENTS]
                      Run advisory scans: a comma-separated list from
                      ${quoted}, or 'all' or 'none'.
                      Default list: 'all'.
  --no-advise         Disable all advisory scans.
  --cache CACHE_RULES One-run scanner DB cache controls, as
                      'reset=<targets>;skip-update=<targets>' with targets
                      trivy, grype, or all.
  --dry-run           Print each command without executing it.
  --help              Print this message and exit.

ENVIRONMENT
  BUILD_VERSION, BUILD_REGISTRY, BUILD_LINT,
  BUILD_TEST, BUILD_SCAN, BUILD_SCAN_GRYPE, BUILD_SCAN_SCOUT,
  BUILD_REPORT_JSON, BUILD_TEST_SUMMARY_JSON, BUILD_RUN_STAGING,
  BUILD_STAGING_SUMMARY_JSON, BUILD_CACHE_WARN_DAYS, BUILD_EXTRA_ARGS.
  GH_TOKEN or GITHUB_TOKEN: a GitHub token for Stage 4d (optional for
  a public repository).
  A matching command-line option overrides each of them.

SETTINGS
  build.conf (this repository's settings), build.hooks.sh (optional
  hooks and overrides). See lib/citrus-build/README.md.
EOF
}

# Set the runtime flags from the environment and the settings.
# Args:
#   None
# Returns:
#   0
_cb_runtime_defaults() {
    local adv

    # Advisements this repository offers, in the fixed help order.
    _cb_advisements=()
    for adv in churn coverage dive metrics scout; do
        _cb_contains "${adv}" "${SCAN_ADVISORY[@]}" && _cb_advisements+=("${adv}")
    done

    SCAN=${BUILD_SCAN:-true}
    SCAN_GRYPE=false
    SCAN_SCOUT=false
    _cb_gates grype && SCAN_GRYPE=${BUILD_SCAN_GRYPE:-true}
    _cb_gates scout && SCAN_SCOUT=${BUILD_SCAN_SCOUT:-true}
    _cb_set_advisements false
    COVERAGE=false
    [[ "${COVERAGE_STAGE}" == "3c" ]] && COVERAGE=${BUILD_COVERAGE:-true}
    _ADVISE_EXPLICIT=false
    CACHE_RESET_TRIVY=false
    CACHE_RESET_GRYPE=false
    CACHE_SKIP_UPDATE_TRIVY=false
    CACHE_SKIP_UPDATE_GRYPE=false
    CACHE_WARN_DAYS=${BUILD_CACHE_WARN_DAYS:-${SCAN_CACHE_WARN_DAYS}}
    DRY_RUN=false
    # Set by a failed gating scan so advisory stages still run and the
    # final exit code still reflects the failure; checked by cb_finish.
    _gate_failed=0
    _gate_exit=0
    BUILD_REPORT_JSON=${BUILD_REPORT_JSON:-}
    LINT=${BUILD_LINT:-true}
    REGISTRY=${BUILD_REGISTRY:-1121citrus}
    SMOKE=false
    [[ -n "${SMOKE_TYPE}" ]] && SMOKE=${BUILD_SMOKE:-true}
    TEST=${BUILD_TEST:-true}
    TEST_SUMMARY_JSON=${BUILD_TEST_SUMMARY_JSON:-}
    RUN_STAGING=${BUILD_RUN_STAGING:-false}
    STAGING_SUMMARY_JSON=${BUILD_STAGING_SUMMARY_JSON:-}
    if [[ -n "${BUILD_REPORT_JSON}" && -z "${TEST_SUMMARY_JSON}" ]]; then
        TEST_SUMMARY_JSON="${BUILD_REPORT_JSON%.json}.test.json"
    fi
    if [[ -n "${BUILD_REPORT_JSON}" && -z "${STAGING_SUMMARY_JSON}" ]]; then
        STAGING_SUMMARY_JSON="${BUILD_REPORT_JSON%.json}.staging.json"
    fi
    VERSION=${BUILD_VERSION:-}

    TRIVY_CACHE_VOLUME="${IMAGE_NAME}-trivy-cache"
    GRYPE_CACHE_VOLUME="${IMAGE_NAME}-grype-cache"
    GRYPE_DB_CACHE_DIR=/grype-db
    return 0
}

# Fail when an option that needs a value has none.
# Args:
#   $1 - option name
#   $2 - candidate value
# Returns:
#   0; exits 1 when the value is missing
_require_value() {
    local option="$1"
    local value="${2:-}"
    if [[ -z "${value}" || "${value}" == --* ]]; then
        echo "${option} requires a value" >&2
        exit 1
    fi
}

# Apply one --advise list.
# Args:
#   $1 - comma-separated advisements
# Returns:
#   0; exits 1 on an unknown advisement
_cb_parse_advisements() {
    local adv
    local -a adv_list
    _cb_set_advisements false
    IFS=',' read -ra adv_list <<< "$1"
    for adv in "${adv_list[@]}"; do
        adv="${adv//[[:space:]]/}"
        adv="${adv,,}"
        case "${adv}" in
            all)  _cb_set_advisements true ;;
            none) _cb_set_advisements false ;;
            *)
                _cb_has_advisement "${adv}" \
                    || { echo "Unknown advisement: ${adv}" >&2; exit 1; }
                printf -v "ADVISE_${adv^^}" '%s' true
                ;;
        esac
    done
}

# Parse the command line into the runtime flags.
# Args:
#   $@ - the build arguments
# Returns:
#   0; exits 0 after --help and 1 on an unknown option
_cb_parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --version)          _require_value "$1" "${2:-}"; VERSION="$2"; shift ;;
            --registry)         _require_value "$1" "${2:-}"; REGISTRY="$2"; shift ;;
            --no-lint)          LINT=false ;;
            --no-test)          TEST=false ;;
            --run-staging)      RUN_STAGING=true ;;
            --no-smoke)
                [[ -n "${SMOKE_TYPE}" ]] \
                    || { echo "Unknown option: $1" >&2; exit 1; }
                SMOKE=false
                ;;
            --no-coverage)
                [[ "${COVERAGE_STAGE}" == "3c" ]] \
                    || { echo "Unknown option: $1" >&2; exit 1; }
                COVERAGE=false
                ;;
            --no-scan)
                SCAN=false
                SCAN_GRYPE=false
                SCAN_SCOUT=false
                ;;
            --advise|--advice)
                _ADVISE_EXPLICIT=true
                # The next argument is a list unless it is another option.
                if [[ $# -gt 1 && ! "$2" =~ ^-- ]]; then
                    _cb_parse_advisements "$2"
                    shift
                else
                    _cb_parse_advisements all
                fi
                ;;
            --no-advise)
                _cb_set_advisements false
                _ADVISE_EXPLICIT=true
                ;;
            --cache)
                if [[ $# -lt 2 || "$2" =~ ^-- ]]; then
                    echo "--cache requires CACHE_RULES" >&2
                    exit 1
                fi
                parse_cache_rules "$2"
                shift
                ;;
            --dry-run)          DRY_RUN=true ;;
            --help|-h)          _cb_usage; exit 0 ;;
            *)
                echo "Unknown option: $1" >&2
                exit 1 ;;
        esac
        shift
    done
}

# Resolve the version, the build arguments, and the tag list.
# Args:
#   None
# Returns:
#   0; sets VERSION, full_image, tags, and _cb_build_args
_cb_post_parse() {
    local name sha

    # --no-scan implies --no-advise unless --advise was given explicitly.
    if [[ "${SCAN}" == "false" && "${_ADVISE_EXPLICIT}" == "false" ]]; then
        _cb_set_advisements false
    fi

    if [[ -z "${VERSION}" ]]; then
        sha=$(git -C "${script_dir}" rev-parse --short HEAD 2>/dev/null \
            || echo "unknown")
        VERSION="dev-${sha}"
    fi

    # Build arguments, in a fixed order: the version, those taken from the
    # environment when set, then the fixed ones from build.conf.
    _cb_build_args=()
    if [[ "${IMAGE_VERSION_BUILD_ARG}" == "true" ]]; then
        _cb_build_args+=("--build-arg" "VERSION=${VERSION}")
    fi
    for name in "${IMAGE_BUILD_ARGS_FROM_ENV[@]}"; do
        if [[ -n "${!name:-}" ]]; then
            _cb_build_args+=("--build-arg" "${name}=${!name}")
        fi
    done
    for name in "${IMAGE_BUILD_ARGS[@]}"; do
        _cb_build_args+=("--build-arg" "${name}")
    done

    # Dev builds are also tagged dev-latest. Local builds are tagged
    # latest when IMAGE_LATEST_ON_LOCAL is true (test scripts default to
    # IMAGE:latest).
    full_image="${REGISTRY}/${IMAGE_NAME}"
    tags=("--tag" "${full_image}:${VERSION}")
    if [[ "${IMAGE_LATEST_ON_LOCAL}" == "true" ]]; then
        tags+=("--tag" "${full_image}:latest")
    fi
    if [[ "${VERSION}" == dev-* ]]; then
        tags+=("--tag" "${full_image}:dev-latest")
    fi
}

# Apply queued cache operations and print the start-up banner.
# Args:
#   None
# Returns:
#   0
cb_banner() {
    if [[ "${CACHE_RESET_TRIVY}" == "true" ]]; then
        echo "==> Cache: reset Trivy DB" >&2
        reset_cache_db "${TRIVY_CACHE_VOLUME}"
    fi
    if [[ "${CACHE_RESET_GRYPE}" == "true" ]]; then
        echo "==> Cache: reset Grype DB" >&2
        reset_cache_db "${GRYPE_CACHE_VOLUME}"
    fi
    if [[ "${CACHE_SKIP_UPDATE_TRIVY}" == "true" ]]; then
        echo "    Trivy DB update skipped (--cache skip-update=trivy)" >&2
    fi
    if [[ "${CACHE_SKIP_UPDATE_GRYPE}" == "true" ]]; then
        echo "    Grype DB update skipped (--cache skip-update=grype)" >&2
    fi

    echo "Image:     ${full_image}:${VERSION}" >&2
    [[ "${_cb_scout_on_host}" == "true" ]] \
        && echo "Scout:     on the host, after the container stages" >&2
    echo "Trivy DB:  volume:${TRIVY_CACHE_VOLUME}" >&2
    echo "Grype DB:  volume:${GRYPE_CACHE_VOLUME}" >&2
    if [[ -n "${SCAN_CACHE_WARN_DAYS}" ]] \
        && [[ "${SCAN}" == "true" || "${SCAN_GRYPE}" == "true" ]]; then
        warn_stale_cache
    fi
    echo "" >&2
}

# ---------------------------------------------------------------------------
# Stages, in the order citrus_build_main runs them
# ---------------------------------------------------------------------------
# Stage 1: hadolint, ShellCheck, and markdownlint.
# Args:
#   None
# Returns:
#   0; a lint failure stops the build
cb_stage_lint() {
    [[ "${LINT}" == "true" ]] || return 0
    echo "==> Stage 1: Lint" >&2

    echo "    hadolint Dockerfile" >&2
    if [[ "${DRY_RUN}" == "true" ]]; then
        echo "[DRY RUN] docker run --rm -i ${HADOLINT_IMAGE}:${HADOLINT_TAG} < Dockerfile" >&2
    elif [[ -n "${LINT_HADOLINT_CONFIG}" ]]; then
        docker run --rm -i \
            -v "${script_dir}/${LINT_HADOLINT_CONFIG}:/.hadolint.yaml:ro" \
            --entrypoint /bin/hadolint \
            "${HADOLINT_IMAGE}:${HADOLINT_TAG}" \
            --config /.hadolint.yaml \
            - < "${script_dir}/Dockerfile"
    else
        docker run --rm -i "${HADOLINT_IMAGE}:${HADOLINT_TAG}" \
            < "${script_dir}/Dockerfile"
    fi

    echo "    shellcheck bash scripts" >&2
    local mount="${script_dir}:${LINT_SHELLCHECK_WORKDIR}"
    [[ "${LINT_SHELLCHECK_READ_ONLY}" == "true" ]] && mount+=":ro"
    local -a targets=()
    local file
    if [[ "${LINT_SHELLCHECK_DISCOVER}" == "true" ]]; then
        # The vendored library is linted where it is maintained.
        while IFS= read -r -d "" file; do
            targets+=("${LINT_SHELLCHECK_WORKDIR}/${file}")
        done < <(cd "${script_dir}" && find bin/ include/ lib/ \
            -path lib/citrus-build -prune -o \
            -type f \( -name "*.sh" -o -name "*.bash" -o ! -name "*.*" \) \
            -print0 2>/dev/null)
    elif [[ ${#LINT_SHELLCHECK_TARGETS[@]} -gt 0 ]]; then
        # Targets are patterns, expanded in the repository root; an empty
        # IFS keeps each one a single word while it is expanded.
        # shellcheck disable=SC2068
        readarray -t targets < <(cd "${script_dir}" && IFS= \
            && printf '%s\n' ${LINT_SHELLCHECK_TARGETS[@]})
    fi
    if [[ ${#targets[@]} -gt 0 ]]; then
        (cd "${script_dir}" && run docker run --rm \
            -v "${mount}" \
            --workdir "${LINT_SHELLCHECK_WORKDIR}" \
            "${SHELLCHECK_IMAGE}:${SHELLCHECK_TAG}" \
            "${LINT_SHELLCHECK_FLAGS[@]}" \
            "${targets[@]}")
    fi

    echo "    markdownlint **/*.md" >&2
    run docker run --rm \
        -v "${script_dir}:/md:ro" \
        --workdir /md \
        "${MARKDOWNLINT_IMAGE}:${MARKDOWNLINT_TAG}" \
        '**/*.md'
}

# Stage 2: build the image for the host platform into the local daemon.
# Args:
#   None
# Returns:
#   0; a build failure stops the build
cb_stage_build() {
    echo "==> Stage 2: Build ${full_image}:${VERSION}" >&2

    local host_platform
    host_platform=$(docker info --format '{{.OSType}}/{{.Architecture}}' 2>/dev/null \
        || echo "linux/amd64")

    local -a build_cmd=(
        docker buildx build
        --platform "${host_platform}"
        "${tags[@]}"
        "${_cb_build_args[@]}"
        --load
    )
    if [[ -n "${BUILD_EXTRA_ARGS:-}" ]]; then
        # shellcheck disable=SC2206
        build_cmd+=(${BUILD_EXTRA_ARGS})
    fi
    build_cmd+=("${script_dir}")

    if [[ "${DRY_RUN}" == "true" ]]; then
        echo "[DRY RUN] Would execute:" >&2
        printf '  %s \\\n' "${build_cmd[@]}"
    else
        "${build_cmd[@]}"
    fi
}

# Stage 3: the test suite. test/run-all is preferred when it exists;
# otherwise TEST_MODE selects how the bats files run.
# Args:
#   None
# Returns:
#   0; a test failure stops the build
cb_stage_test() {
    [[ "${TEST}" == "true" ]] || return 0
    echo "==> Stage 3: Test" >&2

    local target
    local -a chmod_targets=()
    for target in "${TEST_CHMOD_TARGETS[@]}"; do
        if [[ "${target}" == *'/*' ]]; then
            chmod_targets+=("${script_dir}/${target%/*}/"*)
        else
            chmod_targets+=("${script_dir}/${target}")
        fi
    done
    if [[ ${#chmod_targets[@]} -gt 0 ]]; then
        run chmod +x "${chmod_targets[@]}"
    fi

    if [[ -x "${script_dir}/test/run-all" ]]; then
        (cd "${script_dir}" && IMAGE="${full_image}:${VERSION}" TEST_SUMMARY_JSON="${TEST_SUMMARY_JSON}" run ./test/run-all)
    else
        case "${TEST_MODE}" in
            bats)
                run docker run -i --rm \
                    -v "${script_dir}:/code:ro" \
                    -w /code \
                    "${BATS_IMAGE}:${BATS_TAG}" \
                    "${TEST_BATS_FILES[@]}"
                ;;
            bats-docker-cli)
                run docker run -i --rm \
                    -v "${script_dir}:${script_dir}" \
                    -v /tmp:/tmp \
                    -v /var/run/docker.sock:/var/run/docker.sock \
                    -e "IMAGE=${full_image}:${VERSION}" \
                    --workdir "${script_dir}" \
                    --entrypoint sh \
                    "${BATS_IMAGE}:${BATS_TAG}" \
                    -c "apk add --quiet --no-cache docker-cli >/dev/null 2>&1 \
            && bats ${TEST_BATS_FILES[*]}"
                ;;
            run-all)
                # shellcheck disable=SC2086
                (cd "${script_dir}" && run ${TEST_RUN_ALL_CMD})
                ;;
            run-all-image)
                # shellcheck disable=SC2086
                (cd "${script_dir}" && IMAGE="${full_image}:${VERSION}" run ${TEST_RUN_ALL_CMD})
                ;;
        esac
    fi
    write_build_report
}

# Stage 3b: a fast check that the built image starts.
#   commands   — each SMOKE_COMMANDS entry is shell code, run with eval
#   entrypoint — the ENTRYPOINT is exec-form SMOKE_ENTRYPOINT, and the
#                image answers SMOKE_HELP_ARG
#   binary     — SMOKE_BINARY is executable and SMOKE_HELP_BINARY answers
#                SMOKE_HELP_ARG
# Args:
#   None
# Returns:
#   0; a smoke failure stops the build
cb_stage_smoke() {
    [[ "${SMOKE}" == "true" ]] || return 0
    echo "==> Stage 3b: Smoke ${full_image}:${VERSION}" >&2

    local image="${full_image}:${VERSION}" cmd
    case "${SMOKE_TYPE}" in
        commands)
            for cmd in "${SMOKE_COMMANDS[@]}"; do
                if [[ "${DRY_RUN}" == "true" ]]; then
                    # Show the command as the shell would expand it.
                    eval "printf '[DRY RUN] %s\n' \"${cmd//\"/\\\"}\"" >&2
                else
                    eval "${cmd}"
                fi
            done
            ;;
        entrypoint)
            if [[ "${DRY_RUN}" == "true" ]]; then
                printf '[DRY RUN] docker inspect --format {{json .Config.Entrypoint}} %s | grep -Fx ["%s"]\n' \
                    "${image}" "${SMOKE_ENTRYPOINT}" >&2
                printf '[DRY RUN] docker run --rm %s %s > /dev/null\n' \
                    "${image}" "${SMOKE_HELP_ARG}" >&2
            else
                docker inspect --format '{{json .Config.Entrypoint}}' "${image}" \
                    | grep -Fx "[\"${SMOKE_ENTRYPOINT}\"]"
                docker run --rm "${image}" "${SMOKE_HELP_ARG}" > /dev/null
            fi
            ;;
        binary)
            if [[ "${DRY_RUN}" == "true" ]]; then
                echo "[DRY RUN] docker run --rm --entrypoint /bin/sh '${image}' -c 'test -x ${SMOKE_BINARY}'" >&2
                echo "[DRY RUN] docker run --rm --entrypoint ${SMOKE_HELP_BINARY} '${image}' ${SMOKE_HELP_ARG} > /dev/null" >&2
            else
                docker run --rm --entrypoint /bin/sh \
                    "${image}" \
                    -c "test -x ${SMOKE_BINARY}"
                docker run --rm --entrypoint "${SMOKE_HELP_BINARY}" \
                    "${image}" "${SMOKE_HELP_ARG}" > /dev/null
            fi
            ;;
    esac
}

# Run bats-coverage, advisory only: a failure is reported, never fatal.
# Args:
#   $1 - stage label (3c or 5d)
#   $2 - image that holds bats-coverage
# Returns:
#   0
_cb_coverage() {
    local label="$1" image="$2"
    echo "==> Stage ${label}: Coverage" >&2

    if [[ "${DRY_RUN}" == "true" ]]; then
        echo "[DRY RUN] docker run --rm --cap-add SYS_PTRACE --security-opt seccomp=unconfined \\" >&2
        echo "[DRY RUN]   -v ${script_dir}:/code:ro -w /code ${image} bats-coverage <test files>" >&2
    else
        docker run --rm \
            --cap-add SYS_PTRACE \
            --security-opt seccomp=unconfined \
            -v "${script_dir}:/code:ro" \
            -w /code \
            "${image}" \
            bats-coverage \
            "${COVERAGE_ARGS[@]}" \
            "${COVERAGE_TEST_FILES[@]}" \
            >&2 || echo "    Coverage run failed (advisory only)" >&2
    fi
}

# Stage 3c: coverage with bats-coverage from the just-built image, for a
# repository whose image is itself the coverage tool.
# Args:
#   None
# Returns:
#   0
cb_stage_coverage_own_image() {
    [[ "${COVERAGE_STAGE}" == "3c" ]] || return 0
    [[ "${TEST}" == "true" && "${COVERAGE}" == "true" ]] || return 0
    _cb_coverage 3c "${full_image}:${VERSION}"
}

# Stage 3d: test/staging, only with --run-staging.
# Args:
#   None
# Returns:
#   0; a staging failure stops the build
cb_stage_staging() {
    [[ "${RUN_STAGING}" == "true" ]] || return 0
    echo "==> Stage 3d: Staging" >&2
    if [[ ! -x "${script_dir}/test/staging" ]]; then
        echo "    SKIP: test/staging not found or not executable" >&2
    else
        (cd "${script_dir}" && run env IMAGE="${full_image}:${VERSION}" STAGING_SUMMARY_JSON="${STAGING_SUMMARY_JSON}" ./test/staging)
    fi
    write_build_report
}

# Export the image to a temporary archive shared by Trivy and Grype. An
# archive avoids the Docker socket, which hangs on macOS Docker Desktop.
# Args:
#   None
# Returns:
#   0; sets _scan_tar and an EXIT trap that removes it
cb_scan_archive() {
    _scan_tar=""
    [[ "${SCAN}" == "true" || "${SCAN_GRYPE}" == "true" ]] || return 0
    _scan_tar=$(mktemp /tmp/image-scan-XXXXXX)
    trap 'rm -f "${_scan_tar}"' EXIT
    if [[ "${DRY_RUN}" == "true" ]]; then
        echo "[DRY RUN] docker save ${full_image}:${VERSION} > ${_scan_tar}" >&2
    else
        docker save "${full_image}:${VERSION}" > "${_scan_tar}"
    fi
}

# Stage 4a: make sure the Trivy DB is cached before the scan. The download
# is the scan's only network dependency, so it is retried a fixed number of
# times with a fixed delay and stops on the first success.
# Args:
#   None
# Returns:
#   0; Stage 4 reports a DB that is still missing
cb_stage_prime_trivy() {
    [[ "${SCAN}" == "true" ]] || return 0
    [[ "${CACHE_SKIP_UPDATE_TRIVY}" != "true" ]] || return 0
    volume_has_file "${TRIVY_CACHE_VOLUME}" "/cache/db/trivy.db" && return 0

    echo "==> Stage 4a: Prime Trivy DB" >&2
    echo "    Priming Trivy DB cache (first run)" >&2
    local attempt
    for attempt in 1 2 3; do
        run docker run --rm \
            -v "${TRIVY_CACHE_VOLUME}:/root/.cache/trivy" \
            "${TRIVY_IMAGE}:${TRIVY_TAG}" image \
                --quiet --download-db-only --timeout 10m \
            && break
        echo "    Trivy DB download failed (attempt ${attempt}/3)" >&2
        if [[ "${attempt}" -lt 3 ]]; then
            sleep 15
        fi
    done
    return 0
}

# Stage 4: Trivy, gating on CRITICAL and HIGH findings. A failure is
# recorded rather than fatal, so the later scans still run; the saved
# status fails the build at the end.
# Args:
#   None
# Returns:
#   0; sets _gate_failed and _gate_exit on findings
cb_stage_scan_trivy() {
    [[ "${SCAN}" == "true" ]] || return 0
    echo "==> Stage 4: Scan ${full_image}:${VERSION}" >&2

    # The scan runs with --skip-db-update, which Trivy rejects when no DB
    # is cached. Fail with the real cause instead of Trivy's message.
    if [[ "${DRY_RUN}" != "true" ]] \
        && ! volume_has_file "${TRIVY_CACHE_VOLUME}" "/cache/db/trivy.db"; then
        echo "    Error: no Trivy vulnerability DB is cached, so the gating scan cannot run" >&2
        echo "    Check network access to mirror.gcr.io, then rerun the build" >&2
        exit 1
    fi

    # Trivy picks its ignorefile parser (plain list or YAML) from the file
    # extension, so the mount keeps the source basename.
    local -a ignore_mount=() ignore_flag=()
    if [[ -n "${SCAN_TRIVY_IGNOREFILE}" ]]; then
        local base
        base=$(basename "${SCAN_TRIVY_IGNOREFILE}")
        ignore_mount=(-v "${script_dir}/${SCAN_TRIVY_IGNOREFILE}:/${base}:ro")
        ignore_flag=(--ignorefile "/${base}")
    fi

    if ! run docker run --rm \
        -v "${_scan_tar}:/scan.tar:ro" \
        -v "${TRIVY_CACHE_VOLUME}:/root/.cache/trivy" \
        "${ignore_mount[@]}" \
        "${TRIVY_IMAGE}:${TRIVY_TAG}" image \
            --quiet \
            --no-progress \
            --exit-code 1 \
            --ignore-unfixed \
            "${ignore_flag[@]}" \
            --severity HIGH,CRITICAL \
            --timeout 5m \
            --skip-db-update --skip-java-db-update \
            --input /scan.tar; then
        _gate_failed=1
        _gate_exit=1
    fi
}

# Stage 4b: Grype, gating with --fail-on high. A .grype.yaml ignore list
# filters accepted findings first. A failure is recorded, as in Stage 4.
# Args:
#   None
# Returns:
#   0; sets _gate_failed and _gate_exit on findings
cb_stage_scan_grype() {
    _cb_gates grype || return 0
    [[ "${SCAN_GRYPE}" == "true" ]] || return 0
    echo "==> Stage 4b: Scan (Grype) ${full_image}:${VERSION}" >&2

    local run_scan=true
    if ! grype_db_ready "${GRYPE_CACHE_VOLUME}"; then
        echo "    No Grype DB cache found; priming ${GRYPE_CACHE_VOLUME}" >&2
    fi

    if [[ "${CACHE_SKIP_UPDATE_GRYPE}" == "true" ]]; then
        if ! grype_db_ready "${GRYPE_CACHE_VOLUME}"; then
            echo "    Warning: Grype DB cache is empty; skipping Grype scan" >&2
            run_scan=false
        fi
    elif ! grype_db_ready "${GRYPE_CACHE_VOLUME}"; then
        echo "    Priming Grype DB cache (first run)" >&2
        if ! _timed 300 docker run --rm \
            -e "GRYPE_DB_CACHE_DIR=${GRYPE_DB_CACHE_DIR}" \
            -v "${GRYPE_CACHE_VOLUME}:${GRYPE_DB_CACHE_DIR}" \
            "${GRYPE_IMAGE}:${GRYPE_TAG}" db update --quiet; then
            echo "    Warning: could not initialize Grype DB cache; skipping Grype scan" >&2
            run_scan=false
        fi
    fi

    [[ "${run_scan}" == "true" ]] || return 0
    local -a config_mount=() config_flag=()
    if [[ -f "${script_dir}/.grype.yaml" ]]; then
        config_mount=(-v "${script_dir}/.grype.yaml:/.grype.yaml:ro")
        config_flag=(--config /.grype.yaml)
    fi
    if ! _timed 600 docker run --rm \
        -v "${_scan_tar}:/scan.tar:ro" \
        -e "GRYPE_DB_CACHE_DIR=${GRYPE_DB_CACHE_DIR}" \
        -v "${GRYPE_CACHE_VOLUME}:${GRYPE_DB_CACHE_DIR}" \
        "${config_mount[@]}" \
        -e GRYPE_DB_AUTO_UPDATE=false \
        "${GRYPE_IMAGE}:${GRYPE_TAG}" \
            "${config_flag[@]}" \
            --fail-on high \
            docker-archive:/scan.tar; then
        _gate_failed=1
        _gate_exit=1
    fi
}

# Print the HIGH and CRITICAL finding ids in a Scout report that are not
# listed in .scoutignore.
# Args:
#   $1 - the Scout report
# Returns:
#   0 and writes one id per line to stdout
_cb_scout_unreviewed() {
    local report="$1" line id
    local -a ignored=()
    if [[ -f "${script_dir}/.scoutignore" ]]; then
        while IFS= read -r line; do
            line="${line%%#*}"
            line="${line//[[:space:]]/}"
            [[ -n "${line}" ]] && ignored+=("${line}")
        done < "${script_dir}/.scoutignore"
    fi
    while IFS= read -r id; do
        [[ -z "${id}" ]] && continue
        _cb_contains "${id}" "${ignored[@]}" || printf '%s\n' "${id}"
    done < <(grep -E '✗ (HIGH|CRITICAL)' <<< "${report}" \
        | grep -oE '(CVE-[0-9]{4}-[0-9]+|GHSA-[a-z0-9]{4}-[a-z0-9]{4}-[a-z0-9]{4})' \
        | sort -u || true)
}

# Stage 4c: Docker Scout, gating on HIGH and CRITICAL findings that are not
# reviewed and accepted in .scoutignore. Scout has no native ignorefile, so
# its report is filtered here instead of trusting its exit code. Skips
# cleanly when the Scout CLI plugin is unavailable.
# Args:
#   None
# Returns:
#   0; sets _gate_failed and _gate_exit on unreviewed findings
cb_stage_scan_scout() {
    _cb_gates scout || return 0
    [[ "${SCAN_SCOUT}" == "true" ]] || return 0
    echo "==> Stage 4c: Scan (Scout) ${full_image}:${VERSION}" >&2

    # A VEX document is Scout's equivalent of an ignorefile; it is scoped
    # to the image name, so one file covers every VERSION.
    local -a vex=()
    if [[ -f "${script_dir}/.scout.vex.json" ]]; then
        vex=(
            --vex-location "${script_dir}/.scout.vex.json"
            --vex-author "1121 Citrus Avenue"
        )
    fi

    if [[ "${DRY_RUN}" == "true" ]]; then
        run docker scout cves "${vex[@]}" "${full_image}:${VERSION}"
        return 0
    fi

    local out status unreviewed
    set +e
    out=$(docker scout cves --exit-code --only-severity critical,high \
        "${vex[@]}" "${full_image}:${VERSION}" 2>&1)
    status=$?
    set -e
    if [[ ${status} -ne 0 ]] \
        && grep -qiE 'not found|cannot pull|failed to resolve|is not a docker command' \
            <<< "${out}"; then
        echo "    Scout scan skipped: the Docker Scout CLI plugin or its image" \
             "is unavailable." >&2
        return 0
    fi
    echo "${out}" >&2
    [[ ${status} -ne 0 ]] || return 0

    # A failure that names no HIGH/CRITICAL finding is Scout itself
    # failing; there is nothing to check against .scoutignore, so the
    # gate fails rather than reporting every finding as reviewed.
    if ! grep -qE '✗ (HIGH|CRITICAL)' <<< "${out}"; then
        echo "    Scout failed (status ${status}) without reporting a" \
             "HIGH/CRITICAL finding; failing the gate" >&2
        _gate_failed=1
        _gate_exit="${status}"
        return 0
    fi

    unreviewed=$(_cb_scout_unreviewed "${out}")
    if [[ -n "${unreviewed}" ]]; then
        echo "    Scout: unreviewed HIGH/CRITICAL finding(s)," \
             "not in .scoutignore: ${unreviewed//$'\n'/ }" >&2
        _gate_failed=1
        _gate_exit="${status}"
    else
        echo "    Scout: every HIGH/CRITICAL finding is" \
             "reviewed and accepted in .scoutignore;" \
             "not failing the build" >&2
    fi
}

# The jq filter for Stage 4d: one line per open Dependabot pull request.
# shellcheck disable=SC2016  # jq string interpolation, not Bash
_CB_DEPENDABOT_FILTER='.[] | select(.user.login == "dependabot[bot]") | "#\(.number) \(.title) \(.html_url)"'

# The jq filter for Stage 4d's applied check: one "file<TAB>line" per
# line a pull request adds.
# shellcheck disable=SC2016  # jq variables and interpolation, not Bash
_CB_PR_ADDED_FILTER='.[] | .filename as $f | (.patch // "") | split("\n")[] | select(startswith("+")) | "\($f)\t\(.[1:])"'

# Say whether Stage 4d is strict: any open Dependabot pull request fails.
# Dependabot opens its pull requests against the default branch and
# closes one only when the change lands there. So that a fix can be
# proved on dev before it is released, only the strict branch
# (SCAN_DEPENDABOT_STRICT_BRANCH, default main), a detached HEAD (a tag
# checkout), or a checkout whose branch cannot be read is strict.
# Args:
#   None
# Returns:
#   0 when strict; 1 when a pull request the tree applies may pass
_cb_dependabot_strict() {
    local branch
    branch=$(git -C "${script_dir}" branch --show-current 2>/dev/null) \
        || return 0
    [[ -n "${branch}" ]] || return 0
    [[ "${branch}" != "${SCAN_DEPENDABOT_STRICT_BRANCH}" ]] || return 0
    return 1
}

# Print the GitHub repository Stage 4d checks, as OWNER/NAME: the
# SCAN_DEPENDABOT_REPOSITORY setting, else the last two parts of the
# origin remote's URL (an HTTPS URL, or host:OWNER/NAME for SSH, which
# also covers SSH host aliases).
# Args:
#   None
# Returns:
#   0 and writes OWNER/NAME; writes nothing when it cannot tell
_cb_github_repository() {
    local url
    if [[ -n "${SCAN_DEPENDABOT_REPOSITORY}" ]]; then
        printf '%s\n' "${SCAN_DEPENDABOT_REPOSITORY}"
        return 0
    fi
    url=$(git -C "${script_dir}" remote get-url origin 2>/dev/null) \
        || return 0
    url="${url%/}"
    url="${url%.git}"
    url="${url//://}"
    if [[ "${url}" =~ ([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)$ ]]; then
        printf '%s\n' "${BASH_REMATCH[1]}"
    fi
    return 0
}

# List a repository's open Dependabot pull requests through the pinned
# curl and jq images, as the CI scan job does with gh. A token in
# GH_TOKEN or GITHUB_TOKEN reaches curl on its standard input, never on
# a command line; without one, the query works for a public repository.
# Args:
#   $1 - OWNER/NAME
# Returns:
#   0 and writes one line per pull request (nothing when none is open);
#   1 when the query fails
cb_dependabot_open_prs() {
    local repo="$1" token="${GH_TOKEN:-${GITHUB_TOKEN:-}}" json
    local url="https://api.github.com/repos/${repo}/pulls?state=open&per_page=100"

    json=$(
        if [[ -n "${token}" ]]; then
            printf 'header = "Authorization: Bearer %s"\n' "${token}"
        fi | docker run --rm -i "${CURL_IMAGE}:${CURL_TAG}" --config - \
            -fsS -H 'Accept: application/vnd.github+json' "${url}"
    ) || return 1
    docker run --rm -i "${JQ_IMAGE}:${JQ_TAG}" -r "${_CB_DEPENDABOT_FILTER}" \
        <<< "${json}"
}

# Say whether the working tree already applies a pull request: every
# line the pull request adds is present in the same file of the tree,
# ignoring whitespace. Anything that cannot be read counts as not
# applied.
# Args:
#   $1 - OWNER/NAME
#   $2 - pull request number
# Returns:
#   0 when applied; 1 when not applied or unreadable
cb_dependabot_pr_applied() {
    local repo="$1" number="$2" token="${GH_TOKEN:-${GITHUB_TOKEN:-}}"
    local url="https://api.github.com/repos/${repo}/pulls/${number}/files?per_page=100"
    local json added file line wanted current loaded=""

    # The files the pull request changes, through the same pinned images.
    json=$(
        if [[ -n "${token}" ]]; then
            printf 'header = "Authorization: Bearer %s"\n' "${token}"
        fi | docker run --rm -i "${CURL_IMAGE}:${CURL_TAG}" --config - \
            -fsS -H 'Accept: application/vnd.github+json' "${url}"
    ) || return 1
    added=$(docker run --rm -i "${JQ_IMAGE}:${JQ_TAG}" -r \
        "${_CB_PR_ADDED_FILTER}" <<< "${json}") || return 1
    [[ -n "${added}" ]] || return 1

    # Compare each added line with the file in the tree. The lines come
    # on descriptor 3 so nothing inside the loop can read them.
    while IFS=$'\t' read -r -u 3 file line; do
        [[ -f "${script_dir}/${file}" ]] || return 1
        if [[ "${file}" != "${loaded}" ]]; then
            current=$(tr -d '[:blank:]' < "${script_dir}/${file}")
            loaded="${file}"
        fi
        wanted=$(printf '%s' "${line}" | tr -d '[:blank:]')
        [[ -n "${wanted}" ]] || continue
        grep -qxF -- "${wanted}" <<< "${current}" || return 1
    done 3<<< "${added}"
}

# Stage 4d: fail the gate while the repository has an open Dependabot
# pull request, as the CI scan job does. An update that was neither
# applied nor declined may be a missing fix: apply it, or close the pull
# request when it is superseded or declined. A failed query fails the
# gate too. Skipped with the scans (--no-scan).
# Args:
#   None
# Returns:
#   0; records a gating failure as the scans do
cb_stage_dependabot() {
    [[ "${SCAN}" == "true" ]] || return 0
    local repo prs
    repo=$(_cb_github_repository)
    echo "==> Stage 4d: Open Dependabot pull requests" \
         "(${repo:-repository unknown})" >&2

    if [[ "${DRY_RUN}" == "true" ]]; then
        echo "[DRY RUN] docker run --rm -i ${CURL_IMAGE}:${CURL_TAG}" \
             "https://api.github.com/repos/${repo:-OWNER/NAME}/pulls" \
             "| docker run --rm -i ${JQ_IMAGE}:${JQ_TAG}" >&2
        return 0
    fi
    if [[ -z "${repo}" ]]; then
        echo "    Cannot tell the GitHub repository from the origin" \
             "remote; set SCAN_DEPENDABOT_REPOSITORY in build.conf" >&2
        _cb_gate_fail_keep
        return 0
    fi
    if ! prs=$(cb_dependabot_open_prs "${repo}"); then
        echo "    Could not list the pull requests of ${repo}; for a" \
             "private repository, set GH_TOKEN" >&2
        _cb_gate_fail_keep
        return 0
    fi
    # Off the strict branch, a pull request the tree applies is no
    # failure: Dependabot closes it when the change reaches that branch.
    local applied_all=false
    if [[ -n "${prs}" ]] && ! _cb_dependabot_strict; then
        local pr number unapplied=""
        while IFS= read -r -u 4 pr; do
            [[ -n "${pr}" ]] || continue
            number="${pr%% *}"
            if cb_dependabot_pr_applied "${repo}" "${number#\#}"; then
                echo "    ${number} is applied in this tree; Dependabot" \
                     "closes it when the change reaches" \
                     "${SCAN_DEPENDABOT_STRICT_BRANCH}" >&2
            else
                unapplied+="${pr}"$'\n'
            fi
        done 4<<< "${prs}"
        prs="${unapplied%$'\n'}"
        [[ -n "${prs}" ]] || applied_all=true
    fi
    if [[ -n "${prs}" ]]; then
        echo "    Open Dependabot pull requests; apply or close each:" >&2
        echo "      ${prs//$'\n'/$'\n'      }" >&2
        _cb_gate_fail_keep
        return 0
    fi
    if [[ "${applied_all}" == true ]]; then
        echo "    Every open Dependabot pull request is applied" >&2
        return 0
    fi
    echo "    No open Dependabot pull requests" >&2
}

# Record a gating failure without replacing an earlier gate's exit
# status (Scout's, for example).
# Args:
#   None
# Returns:
#   0
_cb_gate_fail_keep() {
    _gate_failed=1
    [[ "${_gate_exit}" != "0" ]] || _gate_exit=1
}

# Remove the shared scan archive and clear its EXIT trap.
# Args:
#   None
# Returns:
#   0
cb_scan_cleanup() {
    if [[ -n "${_scan_tar:-}" ]]; then
        rm -f "${_scan_tar}"
        trap - EXIT
    fi
}

# Stage 5b: Docker Scout, advisory, for a repository where it does not gate.
# Args:
#   None
# Returns:
#   0
cb_stage_advise_scout() {
    _cb_has_advisement scout || return 0
    [[ "${ADVISE_SCOUT}" == "true" ]] || return 0
    echo "==> Stage 5b: Advise (Scout) ${full_image}:${VERSION}" >&2
    if [[ "${DRY_RUN}" == "true" ]]; then
        run docker scout cves "${full_image}:${VERSION}" || true
        return 0
    fi
    local out status
    set +e
    out=$(docker scout cves "${full_image}:${VERSION}" 2>&1)
    status=$?
    set -e
    if [[ ${status} -ne 0 ]] \
        && grep -qiE 'not found|cannot pull|failed to resolve|is not a docker command' \
            <<< "${out}"; then
        echo "    Scout advisory skipped: the Docker Scout CLI plugin or its" \
             "image is unavailable." >&2
    else
        echo "${out}" >&2
    fi
}

# Stage 5c: Dive layer analysis, advisory. Skips cleanly when the daemon
# requires a newer API than Dive's Docker client speaks.
# Args:
#   None
# Returns:
#   0
cb_stage_advise_dive() {
    _cb_has_advisement dive || return 0
    [[ "${ADVISE_DIVE}" == "true" ]] || return 0
    echo "==> Stage 5c: Advise (Dive) ${full_image}:${VERSION}" >&2
    local daemon_min_api
    daemon_min_api=$(docker version \
        --format '{{.Server.MinAPIVersion}}' 2>/dev/null || true)
    if [[ -n "${daemon_min_api}" ]] \
        && [[ "$(printf '%s\n' \
                "${DIVE_DOCKER_CLIENT_API}" \
                "${daemon_min_api}" \
                | sort -V | tail -n1)" == "${daemon_min_api}" ]] \
        && [[ "${daemon_min_api}" != "${DIVE_DOCKER_CLIENT_API}" ]]; then
        echo "    Skipping Dive: daemon requires API >= ${daemon_min_api}," \
             "but ${DIVE_IMAGE}:${DIVE_TAG} uses ${DIVE_DOCKER_CLIENT_API}." >&2
        return 0
    fi
    local -a config=()
    if [[ -f "${script_dir}/.dive-ci" ]]; then
        config=(-v "${script_dir}/.dive-ci:/.dive-ci:ro")
    fi
    run docker run --rm \
        -v /var/run/docker.sock:/var/run/docker.sock:ro \
        "${config[@]}" \
        "${DIVE_IMAGE}:${DIVE_TAG}" \
            --source docker \
            --ci \
            --ci-config /.dive-ci \
            "${full_image}:${VERSION}" || true
}

# Stage 5d: coverage through the shared bats-kcov image, advisory.
# Args:
#   None
# Returns:
#   0
cb_stage_coverage() {
    _cb_has_advisement coverage || return 0
    [[ "${ADVISE_COVERAGE}" == "true" ]] || return 0
    _cb_coverage 5d "${BATS_KCOV_IMAGE}:${BATS_KCOV_TAG}"
}

# Stage 5f: scc code metrics, advisory.
# Args:
#   None
# Returns:
#   0
cb_stage_advise_metrics() {
    _cb_has_advisement metrics || return 0
    [[ "${ADVISE_METRICS}" == "true" ]] || return 0
    echo "==> Stage 5f: Advise (metrics) ${full_image}:${VERSION}" >&2
    run docker run --rm \
        -v "${script_dir}:/data:ro" \
        "${SCC_IMAGE}:${SCC_TAG}" \
        scc --by-file /data >&2 || true
}

# Stage 5h: the 40 most-changed files in the Git history, advisory.
# Args:
#   None
# Returns:
#   0
cb_stage_advise_churn() {
    _cb_has_advisement churn || return 0
    [[ "${ADVISE_CHURN}" == "true" ]] || return 0
    echo "==> Stage 5h: Advise (churn) ${full_image}:${VERSION}" >&2
    local out
    out=$(
        git -C "${script_dir}" log \
            --all --name-only --pretty=format: 2>/dev/null \
        | grep -v '^[[:space:]]*$' \
        | sort \
        | uniq -c \
        | sort -rn \
        | awk 'length($0) > 0 { printf "%s,%d\n", $2, $1 }' \
        | head -40
    ) || true
    if [[ -n "${out}" ]]; then
        echo "entity,n-revs" >&2
        printf '%s\n' "${out}" >&2
    else
        echo "    Churn analysis skipped: no git history" >&2
    fi
}

# Report the overall result. A failed gating scan fails the build here,
# after every advisory stage has run.
# Args:
#   None
# Returns:
#   0; exits with the gating status after a failed scan
cb_finish() {
    if [[ "${_gate_failed}" == "1" ]]; then
        echo "" >&2
        echo "FAILED: ${full_image}:${VERSION} — a gating check failed" \
             "(see the Stage 4 output above)" >&2
        exit "${_gate_exit}"
    fi
    echo "" >&2
    if [[ "${_cb_scout_on_host:-false}" == "true" ]]; then
        echo "Container stages done: ${full_image}:${VERSION}; Docker Scout" \
             "runs on the host next" >&2
        return 0
    fi
    echo "Done: ${full_image}:${VERSION}" >&2
}

# ---------------------------------------------------------------------------
# Phases. By default ./build runs the library in the toolchain container
# (CITRUS_BUILD_PHASE=container) for every stage except Docker Scout,
# whose CLI plugin and login live on the host. The entry point then runs
# the Scout stages on the host (CITRUS_BUILD_PHASE=scout). Unset, the
# phase is "all": every stage, in one process, as BUILD_TOOLCHAIN=host
# runs it.
# ---------------------------------------------------------------------------
# In the container phase, hand the Scout stages to the host: note
# whether they apply to this build, then switch them off here.
# Args:
#   None
# Returns:
#   0; sets _cb_scout_on_host and may clear SCAN_SCOUT and ADVISE_SCOUT
_cb_defer_scout() {
    _cb_scout_on_host=false
    [[ "${CITRUS_BUILD_PHASE:-all}" == "container" ]] || return 0
    if [[ "${SCAN_SCOUT}" == "true" || "${ADVISE_SCOUT:-false}" == "true" ]]; then
        _cb_scout_on_host=true
    fi
    SCAN_SCOUT=false
    ADVISE_SCOUT=false
}

# In the container phase, at the point where Stage 4c would run, tell the
# host which image and version to scan. Without this file the host runs
# no Scout stage: like a build on the host, a build that stops earlier (a
# failed lint, build, test, or smoke stage) never reaches Scout.
# Args:
#   None
# Returns:
#   0; writes ${CITRUS_BUILD_STATE}/built when Scout runs on the host
_cb_record_built() {
    [[ "${_cb_scout_on_host}" == "true" ]] || return 0
    printf 'IMAGE=%s\nVERSION=%s\n' "${full_image}" "${VERSION}" \
        > "${CITRUS_BUILD_STATE:?}/built"
}

# The host's Scout phase: Stage 4c and Stage 5b, with the options of the
# whole build, then the result line for the whole build. The entry point
# passes the container's exit status in CITRUS_BUILD_CONTAINER_STATUS, so
# a failure there is reported here, after Scout's own output.
# Args:
#   None
# Returns:
#   0; exits with the gating status when Scout or the container failed
_cb_scout_phase() {
    local container_status="${CITRUS_BUILD_CONTAINER_STATUS:-0}"
    cb_stage_scan_scout
    cb_stage_advise_scout
    if [[ "${container_status}" != "0" && "${_gate_failed}" != "1" ]]; then
        echo "" >&2
        echo "FAILED: ${full_image}:${VERSION} — the container stages failed" \
             "(status ${container_status}; see above)" >&2
        exit "${container_status}"
    fi
    cb_finish
}

# ---------------------------------------------------------------------------
# Hooks: optional hook_<name> functions in build.hooks.sh
# ---------------------------------------------------------------------------
# The hook names, in the order the build calls them.
_CB_HOOKS=(pre_lint lint_extra pre_build post_build test_extra smoke_extra
    scan_extra report_extra)

# Record a gating failure from a hook, the way the gating scans do: the
# build goes on through the advisory stages, then fails.
# Args:
#   $1 - exit status for the build (optional, default 1)
# Returns:
#   0
cb_gate_fail() {
    _gate_failed=1
    _gate_exit="${1:-1}"
}

# Stop when build.hooks.sh defines a hook_ function that is not a hook,
# so a misspelled hook fails loudly instead of never running.
# Args:
#   None
# Returns:
#   0 when every hook_ function is known; exits 1 otherwise
_cb_check_hooks() {
    local name
    while read -r _ _ name; do
        [[ "${name}" == hook_* ]] || continue
        _cb_contains "${name#hook_}" "${_CB_HOOKS[@]}" \
            || _cb_die "build.hooks.sh defines ${name}, which is not a hook;" \
                "hooks are: ${_CB_HOOKS[*]/#/hook_}"
    done < <(declare -F)
}

# Call hook_<name> when it is defined and the condition is true.
# Args:
#   $1 - condition: true or false (a stage's switch)
#   $2 - hook name, without the hook_ prefix
# Returns:
#   0; a failing hook stops the build
_cb_hook_when() {
    [[ "$1" == "true" ]] || return 0
    declare -F "hook_$2" >/dev/null || return 0
    echo "==> Hook: hook_$2" >&2
    "hook_$2"
}

# ---------------------------------------------------------------------------
# Entry point
# ---------------------------------------------------------------------------
# Load the settings, parse the arguments, and run every stage in order.
# Args:
#   $@ - the build arguments
# Returns:
#   0 on success; exits non-zero on the first failure
citrus_build_main() {
    script_dir=$(dirname "$(_portable_readlink "$0")")

    [[ -f "${script_dir}/build.conf" ]] \
        || _cb_die "missing ${script_dir}/build.conf"
    # shellcheck source=/dev/null
    source "${script_dir}/build.conf"
    _cb_default_settings
    _cb_default_pins
    _cb_validate_settings
    if [[ -f "${script_dir}/build.hooks.sh" ]]; then
        # shellcheck source=/dev/null
        source "${script_dir}/build.hooks.sh"
    fi

    _cb_check_hooks

    _cb_runtime_defaults
    _cb_parse_args "$@"
    _cb_post_parse
    if [[ "${CITRUS_BUILD_PHASE:-all}" == "scout" ]]; then
        _cb_scout_phase
        return 0
    fi
    _cb_defer_scout
    cb_banner

    _cb_hook_when "${LINT}" pre_lint
    cb_stage_lint
    _cb_hook_when "${LINT}" lint_extra
    _cb_hook_when true pre_build
    cb_stage_build
    _cb_hook_when true post_build
    cb_stage_test
    _cb_hook_when "${TEST}" test_extra
    cb_stage_smoke
    _cb_hook_when "${SMOKE}" smoke_extra
    cb_stage_coverage_own_image
    cb_stage_staging
    cb_scan_archive
    cb_stage_prime_trivy
    cb_stage_scan_trivy
    cb_stage_scan_grype
    _cb_record_built
    cb_stage_scan_scout
    cb_stage_dependabot
    _cb_hook_when "${SCAN}" scan_extra
    cb_scan_cleanup
    cb_stage_advise_scout
    cb_stage_advise_dive
    cb_stage_coverage
    cb_stage_advise_metrics
    cb_stage_advise_churn
    _cb_hook_when true report_extra
    cb_finish
}
