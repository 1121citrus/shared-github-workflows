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
    cp "${LIB_DIR}/build.sh" "${REPO}/lib/citrus-build/build.sh"
    cp "${LIB_DIR}/build.entry" "${REPO}/build"
    chmod +x "${REPO}/build"
    printf 'FROM scratch\n' > "${REPO}/Dockerfile"
    printf '#!/bin/sh\n' > "${REPO}/src/tool"
    : > "${DOCKER_LOG}"

    # The stub fails a call whose arguments match STUB_FAIL (an ERE), and
    # answers the queries the library makes.
    cat > "${STUB_DIR}/docker" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${DOCKER_LOG}"
printf '|%s' "$@" >> "${DOCKER_LOG}.argv"; printf '|\n' >> "${DOCKER_LOG}.argv"
if [[ -n "${STUB_FAIL:-}" && "$*" =~ ${STUB_FAIL} ]]; then
    exit 1
fi
case "$1" in
    info) echo "linux/amd64" ;;
    version) echo "1.24" ;;
    scout)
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
}

# Write build.conf: a minimal valid configuration plus any extra lines.
write_conf() {
    {
        echo 'IMAGE_NAME=demo'
        echo 'LINT_SHELLCHECK_TARGETS=(src/tool)'
        echo 'SCAN_ADVISORY=(dive metrics)'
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

@test "no watchdog sleep outlives a build that runs a timed scan" {
    run build --version 1.2.3 --no-lint --no-test
    [[ "${status}" -eq 0 ]]
    grep -q 'anchore/grype' "${DOCKER_LOG}"
    run ! grep -q -E '^sleep (300|600)$' < <(ps -o args 2>/dev/null)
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
    [[ "${sequence}" == "HOOK pre_lint,Stage 1,HOOK lint_extra,HOOK pre_build,Stage 2,HOOK post_build,Stage 3,HOOK test_extra,Stage 3b,HOOK smoke_extra,Stage 4a,Stage 4,Stage 4b,Stage 4c,HOOK scan_extra,Stage 5c,Stage 5f,HOOK report_extra," ]] \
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
