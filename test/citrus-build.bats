#!/usr/bin/env bats
# Unit tests for lib/citrus-build: each test builds a throwaway repository
# that vendors the library, and replaces docker with a stub that records
# every call and answers from environment variables.
# shellcheck disable=SC2030,SC2031

bats_require_minimum_version 1.5.0

LIB_DIR="${BATS_TEST_DIRNAME}/../lib/citrus-build"

setup() {
    REPO="${BATS_TEST_TMPDIR}/repo"
    STUB_DIR="${BATS_TEST_TMPDIR}/stub"
    DOCKER_LOG="${BATS_TEST_TMPDIR}/docker.log"
    export DOCKER_LOG
    mkdir -p "${REPO}/lib/citrus-build" "${REPO}/src" "${STUB_DIR}"
    cp "${LIB_DIR}/build.sh" "${LIB_DIR}/toolchain.sh" \
        "${LIB_DIR}/toolchain.Dockerfile" "${REPO}/lib/citrus-build/"
    cp "${LIB_DIR}/build.entry" "${REPO}/build"
    chmod +x "${REPO}/build"
    printf 'FROM scratch\n' > "${REPO}/Dockerfile"
    printf '#!/bin/sh\n' > "${REPO}/src/tool"
    : > "${DOCKER_LOG}"

    # The stub fails a call whose arguments match STUB_FAIL (an ERE), and
    # answers the queries the library makes. A run of the toolchain image
    # runs its command here, with the --env and --workdir it was given,
    # the way the container would.
    cat > "${STUB_DIR}/docker" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${DOCKER_LOG}"
printf '|%s' "$@" >> "${DOCKER_LOG}.argv"; printf '|\n' >> "${DOCKER_LOG}.argv"
if [[ -n "${STUB_FAIL:-}" && "$*" =~ ${STUB_FAIL} ]]; then
    exit 1
fi
# The Dependabot check: curl keeps its standard input (a token, if any)
# for the test to read, and jq answers with STUB_DEPENDABOT_OUT.
if [[ "$1" == run && "$*" == *" curlimages/curl:"* ]]; then
    cat > "${DOCKER_LOG}.curl-stdin"
    # A pull request's files query echoes its URL, so the jq stub can tell
    # which pull request it answers; the list query answers [].
    if [[ "$*" == *"/files?"* ]]; then
        printf '["%s"]\n' "${*: -1}"
    else
        echo '[]'
    fi
    exit 0
fi
if [[ "$1" == run && "$*" == *" ghcr.io/jqlang/jq:"* ]]; then
    stdin=$(cat)
    # The applied check's filter reads a pull request's files; every
    # other jq call lists the open pull requests. The answer for pull
    # request N is STUB_PR_ADDED_OUT_N, else STUB_PR_ADDED_OUT.
    if [[ "$*" == *".filename"* ]]; then
        number="${stdin#*pulls/}"
        number="${number%%/*}"
        per_pr="STUB_PR_ADDED_OUT_${number}"
        if [[ -n "${!per_pr+x}" ]]; then
            printf '%s' "${!per_pr}"
        else
            printf '%s' "${STUB_PR_ADDED_OUT:-}"
        fi
        exit 0
    fi
    printf '%s' "${STUB_DEPENDABOT_OUT:-}"
    exit 0
fi
if [[ "$1" == run && "$*" == *" localhost/citrus-build/toolchain:"* ]]; then
    shift
    envs=(CITRUS_BUILD_IN_TOOLCHAIN=1) wd=.
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --env)
                if [[ "$2" == *=* ]]; then envs+=("$2"); else envs+=("$2=${!2}"); fi
                shift 2 ;;
            --workdir) wd="$2"; shift 2 ;;
            --volume) shift 2 ;;
            localhost/citrus-build/toolchain:*) shift; break ;;
            *) shift ;;
        esac
    done
    cd "${wd}" && exec env "${envs[@]}" "$@"
fi
case "$1 ${2:-}" in
    "info "*) echo "linux/amd64" ;;
    "version "*) echo "1.24" ;;
    "scout version") exit "${STUB_SCOUT_PLUGIN_STATUS:-0}" ;;
    "scout "*)
        printf '%s\n' "${STUB_SCOUT_OUT:-}"
        exit "${STUB_SCOUT_STATUS:-0}"
        ;;
esac
exit 0
EOF
    chmod +x "${STUB_DIR}/docker"
    PATH="${STUB_DIR}:${PATH}"

    write_conf
    unset BUILD_VERSION BUILD_SCAN BUILD_SMOKE BUILD_EXTRA_ARGS
    # Most tests exercise the library itself; the toolchain tests unset it.
    export BUILD_TOOLCHAIN=host
}

# Write build.conf: a minimal valid configuration plus any extra lines.
write_conf() {
    {
        echo 'IMAGE_NAME=demo'
        echo 'LINT_SHELLCHECK_TARGETS=(src/tool)'
        echo 'SCAN_ADVISORY=(dive metrics)'
        echo 'SCAN_DEPENDABOT_REPOSITORY=owner/demo'
        printf '%s\n' "$@"
    } > "${REPO}/build.conf"
}

# Run ./build in the repository.
build() {
    cd "${REPO}" && ./build "$@"
}

@test "a repository without build.conf fails and names the file" {
    rm "${REPO}/build.conf"
    run build --dry-run
    [[ "${status}" -eq 1 ]]
    [[ "${output}" == "build: missing "*"/repo/build.conf" ]]
}

@test "build.conf must set IMAGE_NAME" {
    printf 'IMAGE_NAME=\n' > "${REPO}/build.conf"
    run build --dry-run
    [[ "${status}" -eq 1 ]]
    [[ "${output}" == *"must set IMAGE_NAME"* ]]
}

@test "inconsistent settings are rejected with the setting named" {
    local conf
    for conf in 'TEST_MODE=custom' 'SMOKE_TYPE=other' 'COVERAGE_STAGE=9z' \
        'SCAN_GATING=(grype)' 'SCAN_ADVISORY=(gitleaks)' \
        'SCAN_ADVISORY=(scout)' 'SCAN_ADVISORY=(coverage)' \
        'COVERAGE_STAGE=5d'; do
        write_conf "${conf}"
        run build --dry-run
        [[ "${status}" -eq 1 ]] || { echo "accepted: ${conf}"; return 1; }
        [[ "${output}" == build:* ]]
    done
}

@test "a dry run prints every default stage and runs only docker info" {
    run build --dry-run --version 1.2.3
    [[ "${status}" -eq 0 ]]
    local stage
    for stage in "Stage 1: Lint" "Stage 2: Build" "Stage 3: Test" \
        "Stage 4: Scan" "Stage 4b: Scan (Grype)" "Stage 4c: Scan (Scout)" \
        "Stage 4d: Open Dependabot pull requests (owner/demo)" \
        "Done: 1121citrus/demo:1.2.3"; do
        [[ "${output}" == *"${stage}"* ]] || { echo "missing ${stage}"; return 1; }
    done
    [[ "${output}" != *"Stage 5"* ]]
    [[ "$(cat "${DOCKER_LOG}")" == "info --format {{.OSType}}/{{.Architecture}}" ]]
}

@test "the build never publishes: --push and its options are unknown" {
    local option
    for option in --push --platform --no-sbom --no-provenance; do
        run build --dry-run --version 1.2.3 "${option}"
        [[ "${status}" -ne 0 ]] || { echo "accepted: ${option}"; return 1; }
    done
    run build --version 1.2.3 --no-lint --no-test --advise all
    [[ "${status}" -eq 0 ]]
    run ! grep -qE -- '--push|buildx build --platform [^ ]*,' "${DOCKER_LOG}"
    run build --help
    [[ "${output}" != *"--push"* ]]
}

@test "--no-scan skips the scans and the advisements unless --advise follows" {
    run build --dry-run --version 1.2.3 --no-scan
    [[ "${status}" -eq 0 ]]
    [[ "${output}" != *"Stage 4"* ]]
    run build --dry-run --version 1.2.3 --no-scan --advise dive
    [[ "${output}" == *"Stage 5c: Advise (Dive)"* ]]
    [[ "${output}" != *"Stage 5f"* ]]
}

@test "--advise all selects every configured advisement and no other" {
    run build --dry-run --version 1.2.3 --advise all
    [[ "${output}" == *"Stage 5c: Advise (Dive)"* ]]
    [[ "${output}" == *"Stage 5f: Advise (metrics)"* ]]
    [[ "${output}" != *"Stage 5h"* ]]
}

@test "the metrics advisement only prints its command in a dry run" {
    run build --dry-run --version 1.2.3 --advise metrics
    [[ "${output}" == *"[DRY RUN] docker run --rm -v "*"/repo:/data:ro ghcr.io/boyter/scc"* ]]
    run ! grep -q scc "${DOCKER_LOG}"
}

@test "an advisement the repository does not offer is rejected" {
    run build --dry-run --advise churn
    [[ "${status}" -eq 1 ]]
    [[ "${output}" == *"Unknown advisement: churn"* ]]
}

@test "--no-smoke and --no-coverage exist only when those stages do" {
    run build --dry-run --no-smoke
    [[ "${status}" -eq 1 ]]
    [[ "${output}" == *"Unknown option: --no-smoke"* ]]
    run build --dry-run --no-coverage
    [[ "${status}" -eq 1 ]]
    write_conf 'SMOKE_TYPE=entrypoint' 'SMOKE_ENTRYPOINT=/bin/demo'
    run build --dry-run --version 1.2.3 --no-smoke
    [[ "${status}" -eq 0 ]]
    [[ "${output}" != *"Stage 3b"* ]]
}

@test "local builds tag latest only when IMAGE_LATEST_ON_LOCAL is true" {
    run build --dry-run --version 1.2.3 --no-lint --no-test --no-scan
    [[ "${output}" != *"demo:latest"* ]]
    write_conf 'IMAGE_LATEST_ON_LOCAL=true'
    run build --dry-run --version 1.2.3 --no-lint --no-test --no-scan
    [[ "${output}" == *"1121citrus/demo:latest"* ]]
}

@test "dev versions add dev-latest; release versions add no other tag" {
    run build --dry-run --version dev-abc --no-lint --no-test --no-scan
    [[ "${output}" == *"1121citrus/demo:dev-latest"* ]]
    run build --dry-run --version 1.2.3 --no-lint --no-test --no-scan
    [[ "${status}" -eq 0 ]]
    [[ "${output}" != *"dev-latest"* ]]
    [[ "${output}" != *"demo:latest"* ]]
}

@test "build arguments come in order: version, from the environment, fixed" {
    write_conf 'IMAGE_VERSION_BUILD_ARG=true' \
        'IMAGE_BUILD_ARGS_FROM_ENV=(PIN_A PIN_B)' \
        'IMAGE_BUILD_ARGS=("FIXED=one")'
    PIN_B=7 run build --dry-run --version 1.2.3 --no-lint --no-test --no-scan
    [[ "${status}" -eq 0 ]]
    local args
    args=$(grep -E '^  (VERSION|PIN_|FIXED)' <<< "${output}" | tr -d '\\ ' | tr '\n' ' ')
    [[ "${args}" == "VERSION=1.2.3 PIN_B=7 FIXED=one " ]]
}

@test "ShellCheck targets are patterns expanded in the repository root" {
    mkdir -p "${REPO}/test/bin"
    : > "${REPO}/test/bin/a"
    : > "${REPO}/test/bin/b"
    : > "${REPO}/src/my tool"
    write_conf 'LINT_SHELLCHECK_TARGETS=(src/tool "test/bin/*" "src/my tool")'
    run build --version 1.2.3 --no-test --no-scan
    [[ "${status}" -eq 0 ]]
    grep -q 'koalaman/shellcheck:v0.11.0 src/tool test/bin/a test/bin/b src/my tool$' "${DOCKER_LOG}"
    # A name with a space stays one argument.
    grep -q -F '|src/my tool|' "${DOCKER_LOG}.argv"
}

@test "ShellCheck discovery skips the vendored library" {
    mkdir -p "${REPO}/bin"
    printf '#!/bin/sh\n' > "${REPO}/bin/demo"
    write_conf 'LINT_SHELLCHECK_DISCOVER=true' 'LINT_SHELLCHECK_WORKDIR=/src'
    run build --version 1.2.3 --no-test --no-scan
    [[ "${status}" -eq 0 ]]
    grep -q ' /src/bin/demo$' "${DOCKER_LOG}"
    run ! grep -q 'citrus-build' "${DOCKER_LOG}"
}

@test "test/run-all is preferred over TEST_MODE when it is executable" {
    mkdir -p "${REPO}/test"
    # shellcheck disable=SC2016
    printf '#!/bin/sh\necho "run-all IMAGE=${IMAGE}"\n' > "${REPO}/test/run-all"
    chmod +x "${REPO}/test/run-all"
    run build --version 1.2.3 --no-lint --no-scan
    [[ "${status}" -eq 0 ]]
    [[ "${output}" == *"run-all IMAGE=1121citrus/demo:1.2.3"* ]]
    run ! grep -q 'bats/bats' "${DOCKER_LOG}"
}

@test "without test/run-all, TEST_MODE=bats runs the listed files" {
    write_conf 'TEST_MODE=bats' 'TEST_BATS_FILES=(test/a.bats test/b.bats)'
    run build --version 1.2.3 --no-lint --no-scan
    [[ "${status}" -eq 0 ]]
    grep -q "bats/bats:1.13.0 test/a.bats test/b.bats$" "${DOCKER_LOG}"
}

@test "smoke commands run with the image expanded, and a failure stops the build" {
    write_conf 'SMOKE_TYPE=commands' \
        "SMOKE_COMMANDS=('docker run --rm \"\${full_image}:\${VERSION}\" demo --version')"
    run build --dry-run --version 1.2.3 --no-lint --no-test --no-scan
    [[ "${output}" == *'[DRY RUN] docker run --rm "1121citrus/demo:1.2.3" demo --version'* ]]
    run build --version 1.2.3 --no-lint --no-test --no-scan
    [[ "${status}" -eq 0 ]]
    grep -q '^run --rm 1121citrus/demo:1.2.3 demo --version$' "${DOCKER_LOG}"
    STUB_FAIL='demo --version' run build --version 1.2.3 --no-lint --no-test --no-scan
    [[ "${status}" -ne 0 ]]
    [[ "${output}" != *"Done:"* ]]
}

@test "the entrypoint smoke check prints the real image in a dry run" {
    write_conf 'SMOKE_TYPE=entrypoint' 'SMOKE_ENTRYPOINT=/bin/demo'
    run build --dry-run --version 1.2.3 --no-lint --no-test --no-scan
    [[ "${output}" == *'1121citrus/demo:1.2.3 | grep -Fx ["/bin/demo"]'* ]]
    [[ "${output}" == *'docker run --rm 1121citrus/demo:1.2.3 --help > /dev/null'* ]]
}

@test "a Trivy finding fails the build after the advisements" {
    STUB_FAIL='aquasec/trivy.*--exit-code 1' \
        run build --version 1.2.3 --no-lint --no-test --advise dive
    [[ "${status}" -eq 1 ]]
    [[ "${output}" == *"Stage 5c: Advise (Dive)"* ]]
    [[ "${output}" == *"FAILED: 1121citrus/demo:1.2.3"* ]]
}

@test "a missing Trivy DB stops the scan with the cause" {
    STUB_FAIL='test -f "/cache/db/trivy.db"' \
        run build --version 1.2.3 --no-lint --no-test --cache skip-update=trivy
    [[ "${status}" -eq 1 ]]
    [[ "${output}" == *"no Trivy vulnerability DB is cached"* ]]
}

@test "the Trivy ignorefile is mounted under its own basename" {
    write_conf 'SCAN_TRIVY_IGNOREFILE=.trivyignore.yaml'
    run build --dry-run --version 1.2.3 --no-lint --no-test
    [[ "${output}" == *"${REPO}/.trivyignore.yaml:/.trivyignore.yaml:ro"* ]]
    [[ "${output}" == *"--ignorefile /.trivyignore.yaml"* ]]
}

@test "Scout fails the build only on findings missing from .scoutignore" {
    export STUB_SCOUT_STATUS=2
    export STUB_SCOUT_OUT=$'  ✗ HIGH CVE-2026-0001\n  ✗ CRITICAL GHSA-abcd-efgh-ijkl'
    run build --version 1.2.3 --no-lint --no-test
    [[ "${status}" -eq 2 ]]
    [[ "${output}" == *"not in .scoutignore: CVE-2026-0001 GHSA-abcd-efgh-ijkl"* ]]

    printf 'CVE-2026-0001  # reviewed\nGHSA-abcd-efgh-ijkl\n' > "${REPO}/.scoutignore"
    run build --version 1.2.3 --no-lint --no-test
    [[ "${status}" -eq 0 ]]
    [[ "${output}" == *"reviewed and accepted in .scoutignore"* ]]
}

@test "--cache resets volumes and rejects malformed rules" {
    run build --dry-run --version 1.2.3 --no-lint --no-test --no-scan \
        --cache 'reset=all'
    [[ "${output}" == *"Cache: reset Trivy DB"* ]]
    [[ "${output}" == *"Cache: reset Grype DB"* ]]
    run build --dry-run --cache 'reset'
    [[ "${status}" -eq 1 ]]
    [[ "${output}" == *"Invalid --cache rule: reset"* ]]
    run build --dry-run --cache 'reset=nope'
    [[ "${status}" -eq 1 ]]
    [[ "${output}" == *"Unknown cache target: nope"* ]]
}

@test "--help lists this repository's advisements and exits 0" {
    run build --help
    [[ "${status}" -eq 0 ]]
    [[ "${output}" == *"local CI equivalent for demo"* ]]
    [[ "${output}" == *"'dive', 'metrics', or 'all' or 'none'"* ]]
    [[ "${output}" != *"--no-smoke"* ]]
}

@test "build.hooks.sh can replace a stage function" {
    printf 'cb_stage_lint() { echo "custom lint" >&2; }\n' > "${REPO}/build.hooks.sh"
    run build --dry-run --version 1.2.3 --no-test --no-scan
    [[ "${status}" -eq 0 ]]
    [[ "${output}" == *"custom lint"* ]]
    [[ "${output}" != *"Stage 1: Lint"* ]]
}

@test "the library contains no reference to a private repository" {
    run ! grep -n -i '1121-citrus\.main\|1121-citrus/1121' \
        "${LIB_DIR}/build.sh" "${LIB_DIR}/build.entry"
}

# Count the processes whose command line is exactly "sleep N".
# Args:
#   $1 - N, the sleep duration in seconds
# Returns:
#   0 and writes the count to stdout
count_sleeps() {
    pgrep -f -x "sleep $1" | wc -l | tr -d " "
}

# Run _timed from build.sh in a fresh Bash, outside dry-run mode.
# Args:
#   $@ - _timed's arguments: seconds, then the command
# Returns:
#   _timed's status
run_timed() {
    bash -c 'DRY_RUN=false; source "$0"; _timed "$@"' \
        "${LIB_DIR}/build.sh" "$@"
}

@test "no watchdog sleep outlives a build that runs a timed scan" {
    local before
    before="$(count_sleeps 300) $(count_sleeps 600)"
    run build --version 1.2.3 --no-lint --no-test
    [[ "${status}" -eq 0 ]]
    grep -q 'anchore/grype' "${DOCKER_LOG}"
    [[ "$(count_sleeps 300) $(count_sleeps 600)" == "${before}" ]]
}

@test "_timed returns the command's status when it finishes in time" {
    run run_timed 30 sh -c 'exit 7'
    [[ "${status}" -eq 7 ]]
}

@test "_timed kills a command that outlives its timeout" {
    local start
    start=$(date +%s)
    run run_timed 1 sleep 37
    [[ "${status}" -ne 0 ]]
    (( $(date +%s) - start < 20 ))
    [[ "$(count_sleeps 37)" -eq 0 ]]
}

# The watchdog is stopped the moment a fast command ends, which is the
# window in which an unreaped sleep used to escape. Each call is checked,
# not only the last, and a sleep that escaped could not have exited yet.
@test "_timed leaves no watchdog sleep behind when the command is fast" {
    local before i
    before=$(count_sleeps 307)
    for i in $(seq 1 100); do
        run_timed 307 true
        [[ "$(count_sleeps 307)" -eq "${before}" ]] \
            || { echo "a watchdog sleep survived call ${i}"; return 1; }
    done
}

@test "the _timed watchdog kills its jobs, not a saved PID" {
    grep -q -F "trap 'kill \$(jobs -p) 2>/dev/null; wait; exit 0' TERM" \
        "${LIB_DIR}/build.sh"
}

@test "VERSION records the current SHA-256 of every vendored file" {
    run "${BATS_TEST_DIRNAME}/../dev/bin/citrus-build-version" --check
    [[ "${status}" -eq 0 ]] \
        || { echo "stale: run dev/bin/citrus-build-version"; return 1; }
    local file
    for file in build.entry build.sh README.md; do
        grep -q -E "^sha256 [0-9a-f]{64} ${file}$" "${LIB_DIR}/VERSION"
    done
}

# Write build.hooks.sh defining every named hook; each prints its name.
write_all_hooks() {
    local hook
    : > "${REPO}/build.hooks.sh"
    for hook in pre_lint lint_extra pre_build post_build test_extra \
        smoke_extra scan_extra report_extra; do
        printf 'hook_%s() { echo "HOOK %s" >&2; }\n' "${hook}" "${hook}" \
            >> "${REPO}/build.hooks.sh"
    done
}

@test "every named hook runs once, at its point between the stages" {
    write_conf 'SMOKE_TYPE=entrypoint' 'SMOKE_ENTRYPOINT=/bin/demo'
    write_all_hooks
    run build --dry-run --version 1.2.3 --advise all
    [[ "${status}" -eq 0 ]]
    local sequence
    sequence=$(grep -E '^(==> Stage [0-9a-z]+:|HOOK )' <<< "${output}" \
        | sed -E 's/^==> (Stage [0-9a-z]+):.*/\1/' | tr '\n' ',')
    [[ "${sequence}" == "HOOK pre_lint,Stage 1,HOOK lint_extra,HOOK pre_build,Stage 2,HOOK post_build,Stage 3,HOOK test_extra,Stage 3b,HOOK smoke_extra,Stage 4a,Stage 4,Stage 4b,Stage 4c,Stage 4d,HOOK scan_extra,Stage 5c,Stage 5f,HOOK report_extra," ]] \
        || { echo "sequence: ${sequence}"; return 1; }
}

@test "a stage's hooks are skipped when the stage is switched off" {
    write_all_hooks
    run build --dry-run --version 1.2.3 --no-lint --no-test --no-scan
    [[ "${status}" -eq 0 ]]
    local hook
    for hook in pre_lint lint_extra test_extra smoke_extra scan_extra; do
        [[ "${output}" != *"HOOK ${hook}"* ]] || { echo "ran: ${hook}"; return 1; }
    done
    [[ "${output}" == *"HOOK pre_build"* ]]
    [[ "${output}" == *"HOOK report_extra"* ]]
}

@test "a misspelled hook stops the build and names the known hooks" {
    printf 'hook_pre_lnt() { :; }\n' > "${REPO}/build.hooks.sh"
    run build --dry-run
    [[ "${status}" -eq 1 ]]
    [[ "${output}" == *"defines hook_pre_lnt, which is not a hook"* ]]
    [[ "${output}" == *"hook_pre_lint hook_lint_extra"* ]]
}

@test "a failing hook stops the build" {
    printf 'hook_post_build() { return 3; }\n' > "${REPO}/build.hooks.sh"
    run build --dry-run --version 1.2.3
    [[ "${status}" -eq 3 ]]
    [[ "${output}" != *"Stage 3: Test"* ]]
}

@test "cb_gate_fail in a scan hook fails the build after the advisements" {
    printf 'hook_scan_extra() { cb_gate_fail 4; }\n' > "${REPO}/build.hooks.sh"
    run build --version 1.2.3 --no-lint --no-test --advise dive
    [[ "${status}" -eq 4 ]]
    [[ "${output}" == *"Stage 5c: Advise (Dive)"* ]]
    [[ "${output}" == *"FAILED: 1121citrus/demo:1.2.3"* ]]
}

@test "hooks run in a dry run and can use run to print their commands" {
    printf 'hook_lint_extra() { run docker run --rm node:22.12.0-alpine node --check /src/x.js; }\n' \
        > "${REPO}/build.hooks.sh"
    run build --dry-run --version 1.2.3 --no-test --no-scan
    [[ "${status}" -eq 0 ]]
    [[ "${output}" == *"[DRY RUN] docker run --rm node:22.12.0-alpine node --check /src/x.js"* ]]
    run ! grep -q node "${DOCKER_LOG}"
}

@test "a missing Scout plugin is reported as a skip, not as reviewed findings" {
    export STUB_SCOUT_STATUS=1
    export STUB_SCOUT_OUT="docker: 'scout' is not a docker command."
    run build --version 1.2.3 --no-lint --no-test
    [[ "${status}" -eq 0 ]]
    [[ "${output}" == *"Scout scan skipped"* ]]
    [[ "${output}" != *"reviewed and accepted"* ]]
}

@test "a missing Scout plugin is reported as a skip by the Scout advisement" {
    write_conf 'SCAN_GATING=(trivy grype)' 'SCAN_ADVISORY=(scout)'
    export STUB_SCOUT_STATUS=1
    export STUB_SCOUT_OUT="docker: 'scout' is not a docker command."
    run build --version 1.2.3 --no-lint --no-test --advise scout
    [[ "${status}" -eq 0 ]]
    [[ "${output}" == *"Scout advisory skipped"* ]]
    [[ "${output}" != *"is not a docker command"* ]]
}

@test "a Scout failure that names no finding fails the gate" {
    export STUB_SCOUT_STATUS=3
    export STUB_SCOUT_OUT="ERROR: authentication required"
    run build --version 1.2.3 --no-lint --no-test
    [[ "${status}" -eq 3 ]]
    [[ "${output}" == *"without reporting a HIGH/CRITICAL finding"* ]]
    [[ "${output}" == *"FAILED: 1121citrus/demo:1.2.3"* ]]
}

@test "an open Dependabot pull request fails the build after the advisements, naming each" {
    export STUB_DEPENDABOT_OUT=$'#18 Bump a https://example.invalid/18\n#16 Bump b https://example.invalid/16'
    run build --version 1.2.3 --no-lint --no-test --advise dive
    [[ "${status}" -eq 1 ]]
    [[ "${output}" == *"Stage 4d: Open Dependabot pull requests (owner/demo)"* ]]
    [[ "${output}" == *$'      #18 Bump a https://example.invalid/18\n      #16 Bump b'* ]]
    [[ "${output}" == *"Stage 5c: Advise (Dive)"* ]]
    [[ "${output}" == *"FAILED: 1121citrus/demo:1.2.3 — a gating check failed"* ]]
    grep -qF 'https://api.github.com/repos/owner/demo/pulls?state=open&per_page=100' \
        "${DOCKER_LOG}"
}

@test "with no Dependabot pull request open, the check passes" {
    run build --version 1.2.3 --no-lint --no-test
    [[ "${status}" -eq 0 ]]
    [[ "${output}" == *"No open Dependabot pull requests"* ]]
}

@test "a failed Dependabot query fails the build" {
    STUB_FAIL='curlimages/curl' run build --version 1.2.3 --no-lint --no-test
    [[ "${status}" -eq 1 ]]
    [[ "${output}" == *"Could not list the pull requests of owner/demo"* ]]
    [[ "${output}" == *"FAILED: 1121citrus/demo:1.2.3"* ]]
}

@test "a Dependabot failure keeps an earlier gate's exit status" {
    export STUB_SCOUT_STATUS=2 STUB_SCOUT_OUT='  ✗ HIGH CVE-2026-0001'
    export STUB_DEPENDABOT_OUT='#18 Bump a https://example.invalid/18'
    run build --version 1.2.3 --no-lint --no-test
    [[ "${status}" -eq 2 ]]
}

@test "the Dependabot check takes the repository from the origin remote" {
    write_conf 'SCAN_DEPENDABOT_REPOSITORY='
    # A git stub (the test image has no git) that answers the one query
    # the check makes with STUB_ORIGIN_URL.
    cat > "${STUB_DIR}/git" <<'EOF'
#!/usr/bin/env bash
[[ "$*" == *"remote get-url origin" ]] || exit 128
printf '%s\n' "${STUB_ORIGIN_URL}"
EOF
    chmod +x "${STUB_DIR}/git"
    local url
    for url in git@github.com:owner/one.git \
        alias.github.com:owner/two.git \
        https://github.com/owner/three.git \
        https://github.com/owner/four/; do
        STUB_ORIGIN_URL="${url}" run build --dry-run --version 1.2.3
        [[ "${status}" -eq 0 ]]
        local want="${url%/}"
        want="${want%.git}"
        want="owner/${want##*/}"
        [[ "${output}" == *"Stage 4d: Open Dependabot pull requests (${want})"* ]] \
            || { echo "${url}: wanted ${want}"; return 1; }
    done
}

@test "without a repository, the Dependabot check fails and names the setting" {
    write_conf 'SCAN_DEPENDABOT_REPOSITORY='
    run build --version 1.2.3 --no-lint --no-test
    [[ "${status}" -eq 1 ]]
    [[ "${output}" == *"(repository unknown)"* ]]
    [[ "${output}" == *"set SCAN_DEPENDABOT_REPOSITORY in build.conf"* ]]
}

@test "a GitHub token reaches curl on standard input, never on a command line" {
    GH_TOKEN=token-for-this-test run build --version 1.2.3 --no-lint --no-test
    [[ "${status}" -eq 0 ]]
    run ! grep -qF 'token-for-this-test' "${DOCKER_LOG}"
    grep -qxF 'header = "Authorization: Bearer token-for-this-test"' \
        "${DOCKER_LOG}.curl-stdin"
}

@test "without a token, curl gets no Authorization header" {
    unset GH_TOKEN GITHUB_TOKEN
    run build --version 1.2.3 --no-lint --no-test
    [[ "${status}" -eq 0 ]]
    [[ ! -s "${DOCKER_LOG}.curl-stdin" ]]
}

@test "--no-scan skips the Dependabot check" {
    export STUB_DEPENDABOT_OUT='#18 Bump a https://example.invalid/18'
    run build --version 1.2.3 --no-lint --no-test --no-scan
    [[ "${status}" -eq 0 ]]
    [[ "${output}" != *"Stage 4d"* ]]
}

# ---------------------------------------------------------------------------
# The toolchain image (BUILD_TOOLCHAIN=container, the default)
# ---------------------------------------------------------------------------

@test "by default the stages run in the toolchain image, built once" {
    unset BUILD_TOOLCHAIN
    STUB_FAIL='^image inspect' run build --dry-run --version 1.2.3
    [[ "${status}" -eq 0 ]]
    local image
    image=$(sed -n 's/^build --quiet --tag \(localhost[^ ]*\) -$/\1/p' "${DOCKER_LOG}")
    [[ "${image}" =~ ^localhost/citrus-build/toolchain:[0-9a-f]{12}$ ]]
    grep -qF "|run|--rm|--init|--volume|/var/run/docker.sock:/var/run/docker.sock|--volume|/tmp:/tmp|--volume|${REPO}:${REPO}|--workdir|${REPO}|--env|CITRUS_BUILD_PHASE=container|" \
        "${DOCKER_LOG}.argv"
    grep -qF "|${image}|bash|./build|--dry-run|--version|1.2.3|" "${DOCKER_LOG}.argv"

    # An image that is already present is not built again.
    : > "${DOCKER_LOG}"
    run build --dry-run --version 1.2.3
    [[ "${status}" -eq 0 ]]
    run ! grep -q '^build ' "${DOCKER_LOG}"
}

@test "the toolchain image tag follows the Dockerfile's content" {
    unset BUILD_TOOLCHAIN
    run build --dry-run --version 1.2.3
    local before after
    before=$(grep -o 'localhost/citrus-build/toolchain:[0-9a-f]*' "${DOCKER_LOG}" | head -n 1)
    printf '# changed\n' >> "${REPO}/lib/citrus-build/toolchain.Dockerfile"
    : > "${DOCKER_LOG}"
    run build --dry-run --version 1.2.3
    after=$(grep -o 'localhost/citrus-build/toolchain:[0-9a-f]*' "${DOCKER_LOG}" | head -n 1)
    [[ -n "${before}" && -n "${after}" && "${before}" != "${after}" ]]
}

@test "Scout runs once, on the host, after the container stages" {
    unset BUILD_TOOLCHAIN
    run build --dry-run --version 1.2.3
    [[ "${status}" -eq 0 ]]
    [[ "$(grep -c 'Stage 4c: Scan (Scout)' <<< "${output}")" -eq 1 ]]
    local grype done_line host scout
    grype=$(grep -n 'Stage 4b: Scan (Grype)' <<< "${output}" | cut -d: -f1)
    done_line=$(grep -n 'Container stages done: 1121citrus/demo:1.2.3' <<< "${output}" | cut -d: -f1)
    host=$(grep -n '==> Docker Scout, on the host' <<< "${output}" | cut -d: -f1)
    scout=$(grep -n 'Stage 4c: Scan (Scout) 1121citrus/demo:1.2.3' <<< "${output}" | cut -d: -f1)
    [[ "${grype}" -lt "${done_line}" && "${done_line}" -lt "${host}" && "${host}" -lt "${scout}" ]]
    [[ "${output}" == *"Scout:     on the host, after the container stages"* ]]
    [[ "$(tail -n 1 <<< "${output}")" == "Done: 1121citrus/demo:1.2.3" ]]
}

@test "the host scans the version the container built" {
    unset BUILD_TOOLCHAIN
    run build --dry-run
    [[ "${status}" -eq 0 ]]
    local version
    version=$(sed -n 's/^Image: *1121citrus\/demo:\(dev-[^ ]*\)$/\1/p' <<< "${output}" | head -n 1)
    [[ -n "${version}" ]]
    [[ "${output}" == *"Stage 4c: Scan (Scout) 1121citrus/demo:${version}"* ]]
}

@test "without the Scout plugin on the host, Scout is reported as skipped" {
    unset BUILD_TOOLCHAIN
    export STUB_SCOUT_PLUGIN_STATUS=1
    run build --version 1.2.3 --no-lint --no-test
    [[ "${status}" -eq 0 ]]
    [[ "${output}" == *"Docker Scout: skipped; the Docker Scout CLI plugin is not installed"* ]]
    [[ "${output}" != *"Stage 4c"* ]]
    [[ "$(tail -n 1 <<< "${output}")" == "Done: 1121citrus/demo:1.2.3" ]]
    # A container failure keeps its own result line and status.
    STUB_FAIL='aquasec/trivy.*--exit-code 1' \
        run build --version 1.2.3 --no-lint --no-test
    [[ "${status}" -eq 1 ]]
    [[ "${output}" == *"FAILED: 1121citrus/demo:1.2.3"* ]]
    [[ "${output}" != *"Done: 1121citrus/demo:1.2.3"* ]]
}

@test "a Scout finding on the host fails the build" {
    unset BUILD_TOOLCHAIN
    export STUB_SCOUT_STATUS=2
    export STUB_SCOUT_OUT=$'  ✗ HIGH CVE-2026-0001'
    run build --version 1.2.3 --no-lint --no-test
    [[ "${status}" -eq 2 ]]
    [[ "${output}" == *"not in .scoutignore: CVE-2026-0001"* ]]
    [[ "$(tail -n 1 <<< "${output}")" == *"FAILED: 1121citrus/demo:1.2.3"* ]]
}

@test "a container gate failure still runs Scout, and its status wins" {
    unset BUILD_TOOLCHAIN
    export STUB_SCOUT_STATUS=2
    export STUB_SCOUT_OUT=$'  ✗ HIGH CVE-2026-0001'
    STUB_FAIL='aquasec/trivy.*--exit-code 1' \
        run build --version 1.2.3 --no-lint --no-test
    [[ "${status}" -eq 1 ]]
    [[ "${output}" == *"Stage 4c: Scan (Scout)"* ]]
    [[ "${output}" == *"not in .scoutignore: CVE-2026-0001"* ]]
}

@test "a container gate failure ends the build FAILED after a clean Scout" {
    unset BUILD_TOOLCHAIN
    STUB_FAIL='aquasec/trivy.*--exit-code 1' \
        run build --version 1.2.3 --no-lint --no-test
    [[ "${status}" -eq 1 ]]
    [[ "${output}" == *"Stage 4c: Scan (Scout)"* ]]
    [[ "$(tail -n 1 <<< "${output}")" == "FAILED: 1121citrus/demo:1.2.3 — the container stages failed (status 1; see above)" ]]
    [[ "${output}" != *"Done: "* ]]
}

@test "a build that stops before its image runs no Scout stage" {
    unset BUILD_TOOLCHAIN
    STUB_FAIL='^buildx build' run build --version 1.2.3 --no-lint
    [[ "${status}" -ne 0 ]]
    [[ "${output}" != *"Docker Scout"* ]]
    [[ "${output}" != *"Stage 4c"* ]]
}

@test "a failed test stage runs no Scout stage, as on the host" {
    unset BUILD_TOOLCHAIN
    write_conf 'TEST_BATS_FILES=(test/x.bats)'
    STUB_FAIL='bats/bats:' run build --version 1.2.3 --no-lint
    [[ "${status}" -ne 0 ]]
    [[ "${output}" == *"Stage 3: Test"* ]]
    [[ "${output}" != *"Docker Scout"* ]]
    [[ "${output}" != *"Stage 4c"* ]]
    [[ "${output}" != *"Done: "* ]]
}

@test "--help and option errors come from the container alone" {
    unset BUILD_TOOLCHAIN
    run build --help
    [[ "${status}" -eq 0 ]]
    [[ "${output}" == *"SYNOPSIS"* ]]
    [[ "${output}" != *"Docker Scout"* ]]
    run build --bogus
    [[ "${status}" -eq 1 ]]
    [[ "${output}" == *"Unknown option: --bogus"* ]]
    [[ "${output}" != *"Docker Scout"* ]]
}

@test "a repository that does not use Scout has no host phase" {
    unset BUILD_TOOLCHAIN
    write_conf 'SCAN_GATING=(trivy grype)'
    run build --dry-run --version 1.2.3
    [[ "${status}" -eq 0 ]]
    [[ "${output}" != *"Docker Scout"* ]]
    [[ "$(tail -n 1 <<< "${output}")" == "Done: 1121citrus/demo:1.2.3" ]]
}

@test "BUILD_* settings reach the container" {
    unset BUILD_TOOLCHAIN
    BUILD_LINT=false run build --dry-run --version 1.2.3
    [[ "${status}" -eq 0 ]]
    grep -qF '|--env|BUILD_LINT|' "${DOCKER_LOG}.argv"
    [[ "${output}" == *"Stage 2: Build"* ]]
    [[ "${output}" != *"Stage 1: Lint"* ]]
}

@test "no trap embeds an expanded path in its code" {
    # trap "rm -rf '${dir}'" pastes the path into shell code when the
    # trap is set; a quote in the path would run as code when it fires.
    # Traps call a function, or single-quote their body, instead.
    run grep -nE 'trap[[:space:]]+"' "${LIB_DIR}/build.sh" \
        "${LIB_DIR}/build.entry" "${LIB_DIR}/toolchain.sh"
    [[ "${status}" -eq 1 ]] || { echo "${output}"; return 1; }
}

@test "a toolchain build removes its state directory when it ends" {
    unset BUILD_TOOLCHAIN
    local before after
    before=$(find /tmp -maxdepth 1 -name 'citrus-build-*' | sort)
    run build --dry-run --version 1.2.3
    [[ "${status}" -eq 0 ]]
    after=$(find /tmp -maxdepth 1 -name 'citrus-build-*' | sort)
    [[ "${before}" == "${after}" ]]
}

@test "a GitHub token reaches the container by name, never by value" {
    unset BUILD_TOOLCHAIN
    GH_TOKEN=token-for-this-test run build --version 1.2.3 --no-lint --no-test
    [[ "${status}" -eq 0 ]]
    grep -qF '|--env|GH_TOKEN|' "${DOCKER_LOG}.argv"
    run ! grep -qF 'token-for-this-test' "${DOCKER_LOG}"
    grep -qxF 'header = "Authorization: Bearer token-for-this-test"' \
        "${DOCKER_LOG}.curl-stdin"
}

@test "BUILD_TOOLCHAIN accepts only container or host" {
    BUILD_TOOLCHAIN=docker run build --dry-run
    [[ "${status}" -eq 2 ]]
    [[ "${output}" == *"BUILD_TOOLCHAIN must be container or host"* ]]
}

@test "the host side avoids Bash 4 syntax, so macOS /bin/bash can run it" {
    # toolchain.sh and the entry point up to the library run under Bash
    # 3.2: no case conversion, associative arrays, mapfile, or readarray.
    local host_code
    host_code=$({
        sed '/^source "\${_cb_repo}\/lib\/citrus-build\/build.sh"/q' \
            "${LIB_DIR}/build.entry"
        cat "${LIB_DIR}/toolchain.sh"
    } | grep -vE '^ *#')
    [[ "${host_code}" == *cb_toolchain_main* ]]
    run ! grep -nE '\$\{[^}]*(\^\^|,,)|declare -A|local -A|mapfile|readarray' \
        <<< "${host_code}"
}

@test "the toolchain image pins its base by digest and every package" {
    local file="${LIB_DIR}/toolchain.Dockerfile"
    grep -qE '^FROM alpine:[0-9.]+@sha256:[0-9a-f]{64}$' "${file}"
    local packages unpinned
    packages=$(sed -n '/^RUN apk add/,/&&/p' "${file}" \
        | grep -oE '^ +[a-z][a-z0-9-]*[^ \\]*' | tr -d ' ')
    [[ -n "${packages}" ]]
    unpinned=$(grep -vE '^[a-z0-9-]+=[0-9][^ ]*$' <<< "${packages}" || true)
    [[ -z "${unpinned}" ]] || { echo "unpinned: ${unpinned}"; return 1; }
}

# A git stub that reports the checked-out branch, and nothing else (the
# test image has no git).
stub_git_branch() {
    cat > "${STUB_DIR}/git" <<'STUBEOF'
#!/usr/bin/env bash
[[ "$*" == *"branch --show-current" ]] || exit 128
printf '%s\n' "${STUB_BRANCH}"
STUBEOF
    chmod +x "${STUB_DIR}/git"
}

@test "off the strict branch, an open Dependabot pull request the tree applies passes" {
    stub_git_branch
    export STUB_BRANCH=dev
    export STUB_DEPENDABOT_OUT='#18 Bump a https://example.invalid/18'
    export STUB_PR_ADDED_OUT=$'src/tool\tVERSION=2'
    printf 'VERSION = 2\n' > "${REPO}/src/tool"
    run build --version 1.2.3 --no-lint --no-test
    [[ "${status}" -eq 0 ]]
    [[ "${output}" == *"#18 is applied in this tree"* ]]
    [[ "${output}" == *"Every open Dependabot pull request is applied"* ]]
}

# Negative control: the tree still has the old version.
@test "off the strict branch, a pull request the tree does not apply still fails" {
    stub_git_branch
    export STUB_BRANCH=dev
    export STUB_DEPENDABOT_OUT='#18 Bump a https://example.invalid/18'
    export STUB_PR_ADDED_OUT=$'src/tool\tVERSION=2'
    printf 'VERSION=1\n' > "${REPO}/src/tool"
    run build --version 1.2.3 --no-lint --no-test
    [[ "${status}" -eq 1 ]]
    [[ "${output}" == *$'      #18 Bump a https://example.invalid/18'* ]]
}

@test "off the strict branch, each pull request is judged on its own" {
    stub_git_branch
    export STUB_BRANCH=dev
    export STUB_DEPENDABOT_OUT=$'#18 Bump a https://x/18\n#16 Bump b https://x/16'
    export STUB_PR_ADDED_OUT_18=$'src/tool\tA=2'
    export STUB_PR_ADDED_OUT_16=$'src/tool\tB=2'
    printf 'A=2\nB=1\n' > "${REPO}/src/tool"
    run build --version 1.2.3 --no-lint --no-test
    [[ "${status}" -eq 1 ]]
    [[ "${output}" == *"#18 is applied in this tree"* ]]
    [[ "${output}" == *"#16 Bump b"* ]]
}

@test "off the strict branch, a file the pull request changes must exist in the tree" {
    stub_git_branch
    export STUB_BRANCH=dev
    export STUB_DEPENDABOT_OUT='#18 Bump a https://example.invalid/18'
    export STUB_PR_ADDED_OUT=$'missing.txt\tVERSION=2'
    run build --version 1.2.3 --no-lint --no-test
    [[ "${status}" -eq 1 ]]
}

@test "off the strict branch, a pull request that adds no lines fails" {
    stub_git_branch
    export STUB_BRANCH=dev
    export STUB_DEPENDABOT_OUT='#18 Remove a https://example.invalid/18'
    export STUB_PR_ADDED_OUT=''
    run build --version 1.2.3 --no-lint --no-test
    [[ "${status}" -eq 1 ]]
}

@test "on the strict branch, an applied pull request still fails" {
    stub_git_branch
    export STUB_BRANCH=main
    export STUB_DEPENDABOT_OUT='#18 Bump a https://example.invalid/18'
    export STUB_PR_ADDED_OUT=$'src/tool\tVERSION=2'
    printf 'VERSION=2\n' > "${REPO}/src/tool"
    run build --version 1.2.3 --no-lint --no-test
    [[ "${status}" -eq 1 ]]
}

@test "on a detached HEAD, an applied pull request still fails" {
    stub_git_branch
    export STUB_BRANCH=''
    export STUB_DEPENDABOT_OUT='#18 Bump a https://example.invalid/18'
    export STUB_PR_ADDED_OUT=$'src/tool\tVERSION=2'
    printf 'VERSION=2\n' > "${REPO}/src/tool"
    run build --version 1.2.3 --no-lint --no-test
    [[ "${status}" -eq 1 ]]
}

@test "when the branch cannot be read, an applied pull request still fails" {
    export STUB_DEPENDABOT_OUT='#18 Bump a https://example.invalid/18'
    export STUB_PR_ADDED_OUT=$'src/tool\tVERSION=2'
    printf 'VERSION=2\n' > "${REPO}/src/tool"
    run build --version 1.2.3 --no-lint --no-test
    [[ "${status}" -eq 1 ]]
}

@test "SCAN_DEPENDABOT_STRICT_BRANCH names the strict branch" {
    stub_git_branch
    write_conf 'SCAN_DEPENDABOT_STRICT_BRANCH=release'
    export STUB_BRANCH=release
    export STUB_DEPENDABOT_OUT='#18 Bump a https://example.invalid/18'
    export STUB_PR_ADDED_OUT=$'src/tool\tVERSION=2'
    printf 'VERSION=2\n' > "${REPO}/src/tool"
    run build --version 1.2.3 --no-lint --no-test
    [[ "${status}" -eq 1 ]]
}
