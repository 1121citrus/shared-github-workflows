#!/usr/bin/env bats
# Guard the scan job: the Scout, Grype, and Dependabot steps, their
# deferred-exit wiring, and the Scout ignore-list filter.

bats_require_minimum_version 1.5.0

WORKFLOW="${BATS_TEST_DIRNAME}/../.github/workflows/scan.yml"

@test "Trivy, Scout, and Grype steps all continue-on-error so the gate step always runs" {
    local trivy_line scout_line grype_line gate_line
    trivy_line=$(grep -n '^      - name: Trivy vulnerability scan$' "${WORKFLOW}" \
        | cut -d: -f1)
    scout_line=$(grep -n '^      - name: Docker Scout CVE scan$' "${WORKFLOW}" \
        | cut -d: -f1)
    grype_line=$(grep -n '^      - name: Grype vulnerability scan$' "${WORKFLOW}" \
        | cut -d: -f1)
    gate_line=$(grep -n '^      - name: Fail if any scanner' "${WORKFLOW}" \
        | cut -d: -f1)

    [[ "${trivy_line}" -lt "${scout_line}" ]]
    [[ "${scout_line}" -lt "${grype_line}" ]]
    [[ "${grype_line}" -lt "${gate_line}" ]]

    sed -n "${trivy_line},${scout_line}p" "${WORKFLOW}" \
        | grep -q 'continue-on-error: true'
    sed -n "${scout_line},${grype_line}p" "${WORKFLOW}" \
        | grep -q 'continue-on-error: true'
    sed -n "${grype_line},${gate_line}p" "${WORKFLOW}" \
        | grep -q 'continue-on-error: true'
}

@test "gate step checks all three step outcomes" {
    local gate_line gate_onward
    gate_line=$(grep -n '^      - name: Fail if any scanner' "${WORKFLOW}" \
        | cut -d: -f1)
    gate_onward=$(sed -n "${gate_line},\$p" "${WORKFLOW}")

    [[ "${gate_onward}" == *"steps.trivy.outcome == 'failure'"* ]]
    [[ "${gate_onward}" == *"steps.scout.outcome == 'failure'"* ]]
    [[ "${gate_onward}" == *"steps.grype.outcome == 'failure'"* ]]
}

@test "Grype step fails on high severity and respects a caller's .grype.yaml" {
    local grype_line gate_line grype_block
    grype_line=$(grep -n '^      - name: Grype vulnerability scan$' "${WORKFLOW}" \
        | cut -d: -f1)
    gate_line=$(grep -n '^      - name: Fail if any scanner' "${WORKFLOW}" \
        | cut -d: -f1)
    grype_block=$(sed -n "${grype_line},${gate_line}p" "${WORKFLOW}")

    [[ "${grype_block}" == *'id: grype'* ]]
    [[ "${grype_block}" == *'--fail-on high'* ]]
    [[ "${grype_block}" == *'.grype.yaml'* ]]
}

# Extract a step's `run: |` block into a standalone script, with a stubbed
# `docker` in PATH, so its filtering logic is tested without a real image
# or CLI. Bounded at the next `- name:` step, not the final gate step, so
# a later step's own run block is never swept into the extraction.
_extract_step_script() {
    local step_pattern="$1" outfile="$2"
    local step_line next_step_line
    step_line=$(grep -n "${step_pattern}" "${WORKFLOW}" | cut -d: -f1)
    next_step_line=$(tail -n "+$((step_line + 1))" "${WORKFLOW}" \
        | grep -n '^      - name:' | head -1 | cut -d: -f1)
    next_step_line=$((step_line + next_step_line))

    sed -n "${step_line},${next_step_line}p" "${WORKFLOW}" \
        | sed -n '/^        run: |$/,/^      - name:/p' \
        | sed '1d;$d;s/^          //' \
        | sed 's/\${{ inputs\.image }}/test-image/' > "${outfile}"
}

_extract_scout_script() {
    _extract_step_script '^      - name: Docker Scout CVE scan$' "${1}"
}

_stub_docker() {
    # A fake `docker scout cves` (or, for Grype tests, a fake `docker run
    # ... anchore/grype ...`) reporting exactly the findings this test
    # wants, in the same table format the real step's grep parses.
    cat > "${BATS_TEST_TMPDIR}/docker" << EOF
#!/usr/bin/env bash
cat << 'SCOUT_OUT'
${1}
SCOUT_OUT
exit ${2}
EOF
    chmod +x "${BATS_TEST_TMPDIR}/docker"
}

# Run an extracted step script the way GitHub Actions runs `shell: bash`
# (bash --noprofile --norc -eo pipefail), so a command that fails outside
# a condition ends the script here exactly as it would in CI.
_run_step() {
    run bash --noprofile --norc -eo pipefail "$@"
}

@test "scout script passes when every HIGH finding is in .scoutignore" {
    local script="${BATS_TEST_TMPDIR}/scout.sh"
    _extract_scout_script "${script}"
    _stub_docker '    ✗ HIGH CVE-2021-33503 [Uncontrolled Resource Consumption]' 1

    cd "${BATS_TEST_TMPDIR}"
    printf 'CVE-2021-33503\n' > .scoutignore

    SCOUT_READY=true PATH="${BATS_TEST_TMPDIR}:${PATH}" _run_step "${script}"
    [[ "${status}" -eq 0 ]]
    [[ "${output}" == *'every HIGH/CRITICAL finding is reviewed'* ]]
}

@test "scout script passes when the last of several findings is reviewed" {
    local script="${BATS_TEST_TMPDIR}/scout.sh"
    _extract_scout_script "${script}"
    _stub_docker '    ✗ HIGH CVE-2021-00001 [First]
    ✗ CRITICAL CVE-2021-00002 [Second]' 1

    cd "${BATS_TEST_TMPDIR}"
    # Blank and comment-only lines last: under bash -e, a loop whose
    # last body command is a false test would end the script.
    printf 'CVE-2021-00002\nCVE-2021-00001\n# reviewed\n\n' > .scoutignore

    SCOUT_READY=true PATH="${BATS_TEST_TMPDIR}:${PATH}" _run_step "${script}"
    [[ "${status}" -eq 0 ]]
    [[ "${output}" == *'every HIGH/CRITICAL finding is reviewed'* ]]
}

@test "scout script fails on a HIGH finding absent from .scoutignore" {
    local script="${BATS_TEST_TMPDIR}/scout.sh"
    _extract_scout_script "${script}"
    _stub_docker '    ✗ HIGH CVE-2099-00001 [Made-up finding for this test]' 1

    cd "${BATS_TEST_TMPDIR}"
    printf 'CVE-2021-33503\n' > .scoutignore

    SCOUT_READY=true PATH="${BATS_TEST_TMPDIR}:${PATH}" _run_step "${script}"
    [[ "${status}" -ne 0 ]]
    [[ "${output}" == *'unreviewed HIGH/CRITICAL finding'*'CVE-2099-00001'* ]]
}

@test "scout script with no .scoutignore fails on any HIGH finding" {
    local script="${BATS_TEST_TMPDIR}/scout.sh"
    _extract_scout_script "${script}"
    _stub_docker '    ✗ HIGH CVE-2099-00002 [Made-up finding for this test]' 1

    cd "${BATS_TEST_TMPDIR}"

    SCOUT_READY=true PATH="${BATS_TEST_TMPDIR}:${PATH}" _run_step "${script}"
    [[ "${status}" -ne 0 ]]
    [[ "${output}" == *'CVE-2099-00002'* ]]
}

@test "scout script passes cleanly when the CLI itself reports no findings" {
    local script="${BATS_TEST_TMPDIR}/scout.sh"
    _extract_scout_script "${script}"
    _stub_docker 'No vulnerable packages detected' 0

    cd "${BATS_TEST_TMPDIR}"

    SCOUT_READY=true PATH="${BATS_TEST_TMPDIR}:${PATH}" _run_step "${script}"
    [[ "${status}" -eq 0 ]]
}

@test "scout script fails, with Scout's output, when Scout fails without a finding" {
    local script="${BATS_TEST_TMPDIR}/scout.sh"
    _extract_scout_script "${script}"
    _stub_docker "docker: 'scout' is not a docker command." 125

    cd "${BATS_TEST_TMPDIR}"

    SCOUT_READY=true PATH="${BATS_TEST_TMPDIR}:${PATH}" _run_step "${script}"
    [[ "${status}" -eq 1 ]]
    [[ "${output}" == *"'scout' is not a docker command"* ]]
    [[ "${output}" == *'Scout failed (status 125) without reporting a finding'* ]]
}

@test "scout script skips, without calling docker, when there is no login" {
    local script="${BATS_TEST_TMPDIR}/scout.sh"
    _extract_scout_script "${script}"
    _stub_docker '    ✗ HIGH CVE-2099-00003 [Must not be reached]' 1

    cd "${BATS_TEST_TMPDIR}"

    SCOUT_READY=false PATH="${BATS_TEST_TMPDIR}:${PATH}" _run_step "${script}"
    [[ "${status}" -eq 0 ]]
    [[ "${output}" == *'Scout scan skipped: no Docker Hub login'* ]]
    [[ "${output}" != *'CVE-2099-00003'* ]]
}

_extract_install_script() {
    _extract_step_script '^      - name: Install Docker Scout CLI$' "${1}"
}

@test "Scout install pins a release archive by SHA-256 and pipes nothing into a shell" {
    local install="${BATS_TEST_TMPDIR}/install.sh"
    _extract_install_script "${install}"

    run ! grep -qE '\|[[:space:]]*(ba)?sh\b' "${install}"
    grep -q 'sha256sum --check --strict' "${install}"
    # Without `shell: bash`, Actions runs `bash -e` with no pipefail.
    sed -n '/^      - name: Install Docker Scout CLI$/,/^        run: |$/p' \
        "${WORKFLOW}" | grep -qx '        shell: bash'
    grep -qE '^          SCOUT_VERSION: [0-9]+\.[0-9]+\.[0-9]+$' "${WORKFLOW}"
    grep -qE '^          SCOUT_SHA256: [0-9a-f]{64}$' "${WORKFLOW}"
}

@test "Scout install reports not ready, and downloads nothing, without credentials" {
    local install="${BATS_TEST_TMPDIR}/install.sh"
    _extract_install_script "${install}"
    printf '#!/usr/bin/env bash\necho curl-called\nexit 0\n' \
        > "${BATS_TEST_TMPDIR}/curl"
    chmod +x "${BATS_TEST_TMPDIR}/curl"

    GITHUB_OUTPUT="${BATS_TEST_TMPDIR}/output" DOCKERHUB_USERNAME='' \
        DOCKERHUB_TOKEN='' PATH="${BATS_TEST_TMPDIR}:${PATH}" \
        _run_step "${install}"
    [[ "${status}" -eq 0 ]]
    [[ "${output}" == *'::warning::Docker Scout skipped'* ]]
    [[ "${output}" != *'curl-called'* ]]
    grep -qx 'ready=false' "${BATS_TEST_TMPDIR}/output"
}

@test "Scout install fails when the download fails" {
    local install="${BATS_TEST_TMPDIR}/install.sh"
    _extract_install_script "${install}"
    printf '#!/usr/bin/env bash\necho "curl: (22) 404" >&2\nexit 22\n' \
        > "${BATS_TEST_TMPDIR}/curl"
    chmod +x "${BATS_TEST_TMPDIR}/curl"

    GITHUB_OUTPUT="${BATS_TEST_TMPDIR}/output" DOCKERHUB_USERNAME=user \
        DOCKERHUB_TOKEN=token RUNNER_TEMP="${BATS_TEST_TMPDIR}" \
        SCOUT_VERSION=1.0.0 SCOUT_SHA256=0 \
        PATH="${BATS_TEST_TMPDIR}:${PATH}" _run_step "${install}"
    [[ "${status}" -eq 22 ]]
    run ! grep -q ready=true "${BATS_TEST_TMPDIR}/output"
}

@test "pipeline passes the Docker Hub secrets to the scan job" {
    local pipeline="${BATS_TEST_DIRNAME}/../.github/workflows/pipeline.yml"
    sed -n '/^  scan:$/,/^  # ──/p' "${pipeline}" | grep -qx '    secrets: inherit'
}

# Extract the Dependabot step and select the strict case by default: a run
# on the default branch. Tests that exercise another ref override these.
_extract_dependabot_script() {
    _extract_step_script '^      - name: Open Dependabot pull requests$' "${1}"
    export REF_TYPE="${REF_TYPE:-branch}" REF_NAME="${REF_NAME:-main}"
    export DEFAULT_BRANCH=main COMMIT_SHA=abc123
}

# A fake gh for the applied-on-ref rule. Arguments: the `pr list` output.
# Files the fake serves, under ${BATS_TEST_TMPDIR}/gh-data:
#   files-<number>   tab-separated "<file><TAB><added line>" per added line
#   content/<file>   the file at the commit under test
# A pull request with no files-<number> makes its file query fail.
_stub_gh_applied() {
    mkdir -p "${BATS_TEST_TMPDIR}/gh-data/content"
    printf '%s' "$1" > "${BATS_TEST_TMPDIR}/gh-data/pr-list"
    cat > "${BATS_TEST_TMPDIR}/gh" << 'EOF'
#!/usr/bin/env bash
data="${BATS_TEST_TMPDIR}/gh-data"
# The real gh reads stdin; drain it so a caller that leaves its own input
# attached to gh loses data here, as it would in production.
[[ -t 0 ]] || cat > /dev/null
if [[ "$1" == pr ]]; then
    cat "${data}/pr-list"
    exit 0
fi
for arg in "$@"; do
    if [[ "${arg}" == */pulls/*/files ]]; then
        number="${arg%/files}"
        number="${number##*/}"
        [[ -f "${data}/files-${number}" ]] || exit 1
        cat "${data}/files-${number}"
        exit 0
    fi
    if [[ "${arg}" == */contents/* ]]; then
        path="${arg#*/contents/}"
        path="${path%%\?*}"
        [[ -f "${data}/content/${path}" ]] || exit 1
        cat "${data}/content/${path}"
        exit 0
    fi
done
exit 1
EOF
    chmod +x "${BATS_TEST_TMPDIR}/gh"
}

_run_dependabot_step() {
    local script="${BATS_TEST_TMPDIR}/dependabot.sh"
    _extract_dependabot_script "${script}"
    REPOSITORY=owner/repo PATH="${BATS_TEST_TMPDIR}:${PATH}" \
        _run_step "${script}"
}

# A fake `gh pr list` printing $1 and exiting $2.
_stub_gh() {
    printf '#!/usr/bin/env bash\nprintf "%%s" "%s"\nexit %s\n' "$1" "$2" \
        > "${BATS_TEST_TMPDIR}/gh"
    chmod +x "${BATS_TEST_TMPDIR}/gh"
}

@test "Dependabot check fails, naming each pull request, while one is open" {
    local script="${BATS_TEST_TMPDIR}/dependabot.sh"
    _extract_dependabot_script "${script}"
    _stub_gh '#18 Bump a from 1 to 2 https://example.invalid/18' 0

    REPOSITORY=owner/repo PATH="${BATS_TEST_TMPDIR}:${PATH}" \
        _run_step "${script}"
    [[ "${status}" -eq 1 ]]
    [[ "${output}" == *'Open Dependabot pull requests'*'#18 Bump a from 1 to 2'* ]]
}

@test "Dependabot check passes when none is open" {
    local script="${BATS_TEST_TMPDIR}/dependabot.sh"
    _extract_dependabot_script "${script}"
    _stub_gh '' 0

    REPOSITORY=owner/repo PATH="${BATS_TEST_TMPDIR}:${PATH}" \
        _run_step "${script}"
    [[ "${status}" -eq 0 ]]
    [[ "${output}" == *'No open Dependabot pull requests'* ]]
}

@test "Dependabot check fails when the query fails" {
    local script="${BATS_TEST_TMPDIR}/dependabot.sh"
    _extract_dependabot_script "${script}"
    _stub_gh 'HTTP 403: Resource not accessible by integration' 1

    REPOSITORY=owner/repo PATH="${BATS_TEST_TMPDIR}:${PATH}" \
        _run_step "${script}"
    [[ "${status}" -ne 0 ]]
}

@test "Dependabot check continues on error and the gate checks its outcome" {
    local line gate_line
    line=$(grep -n '^      - name: Open Dependabot pull requests$' "${WORKFLOW}" \
        | cut -d: -f1)
    gate_line=$(grep -n '^      - name: Fail if any scanner' "${WORKFLOW}" \
        | cut -d: -f1)
    [[ "${line}" -lt "${gate_line}" ]]
    sed -n "${line},${gate_line}p" "${WORKFLOW}" \
        | grep -q 'continue-on-error: true'
    sed -n "${gate_line},\$p" "${WORKFLOW}" \
        | grep -qF "steps.dependabot.outcome == 'failure'"
}

# A dev run: a pull request already applied on the commit passes.
@test "Dependabot check passes on dev when the pull request is applied" {
    _stub_gh_applied '#34 Bump golang https://example.invalid/34'
    printf 'Dockerfile\tFROM golang:1.27.5-alpine AS builder\n' \
        > "${BATS_TEST_TMPDIR}/gh-data/files-34"
    printf 'FROM scratch\nFROM golang:1.27.5-alpine AS builder\n' \
        > "${BATS_TEST_TMPDIR}/gh-data/content/Dockerfile"

    REF_NAME=dev _run_dependabot_step
    [[ "${status}" -eq 0 ]]
    [[ "${output}" == *'#34 is applied on dev'*'reaches main'* ]]
}

# Whitespace differs between the pull request and the repository.
@test "Dependabot check ignores whitespace when matching added lines" {
    _stub_gh_applied '#43 Update idna https://example.invalid/43'
    printf 'requirements.txt\tidna >=3.22\n' \
        > "${BATS_TEST_TMPDIR}/gh-data/files-43"
    printf 'idna >= 3.22\n' \
        > "${BATS_TEST_TMPDIR}/gh-data/content/requirements.txt"

    REF_NAME=dev _run_dependabot_step
    [[ "${status}" -eq 0 ]]
}

# Negative control: the branch still has the old version.
@test "Dependabot check fails on dev when the pull request is not applied" {
    _stub_gh_applied '#34 Bump golang https://example.invalid/34'
    printf 'Dockerfile\tFROM golang:1.27.5-alpine AS builder\n' \
        > "${BATS_TEST_TMPDIR}/gh-data/files-34"
    printf 'FROM golang:1.27.4-alpine AS builder\n' \
        > "${BATS_TEST_TMPDIR}/gh-data/content/Dockerfile"

    REF_NAME=dev _run_dependabot_step
    [[ "${status}" -eq 1 ]]
    [[ "${output}" == *'not applied on dev'*'#34 Bump golang'* ]]
}

@test "Dependabot check fails on dev when one of two pull requests is not applied" {
    _stub_gh_applied "$(printf '#34 A https://x/34\n#35 B https://x/35\n')"
    printf 'Dockerfile\tFROM a:2\n' > "${BATS_TEST_TMPDIR}/gh-data/files-34"
    printf 'FROM a:2\n' > "${BATS_TEST_TMPDIR}/gh-data/content/Dockerfile"
    printf 'req.txt\tb>=2\n' > "${BATS_TEST_TMPDIR}/gh-data/files-35"
    printf 'b>=1\n' > "${BATS_TEST_TMPDIR}/gh-data/content/req.txt"

    REF_NAME=dev _run_dependabot_step
    [[ "${status}" -eq 1 ]]
    [[ "${output}" == *'#34 is applied on dev'* ]]
    [[ "${output}" == *'#35 B'* ]]
}

@test "Dependabot check fails when a file the pull request changes is missing" {
    _stub_gh_applied '#34 Bump golang https://example.invalid/34'
    printf 'Dockerfile\tFROM golang:1.27.5-alpine\n' \
        > "${BATS_TEST_TMPDIR}/gh-data/files-34"

    REF_NAME=dev _run_dependabot_step
    [[ "${status}" -eq 1 ]]
}

@test "Dependabot check fails when the pull request file list cannot be read" {
    _stub_gh_applied '#34 Bump golang https://example.invalid/34'

    REF_NAME=dev _run_dependabot_step
    [[ "${status}" -eq 1 ]]
}

@test "Dependabot check fails when the pull request adds no lines" {
    _stub_gh_applied '#34 Remove x https://example.invalid/34'
    : > "${BATS_TEST_TMPDIR}/gh-data/files-34"

    REF_NAME=dev _run_dependabot_step
    [[ "${status}" -eq 1 ]]
}

# main and tags stay strict even when the change is applied.
@test "Dependabot check fails on the default branch even when applied" {
    _stub_gh_applied '#34 Bump golang https://example.invalid/34'
    printf 'Dockerfile\tFROM golang:1.27.5-alpine\n' \
        > "${BATS_TEST_TMPDIR}/gh-data/files-34"
    printf 'FROM golang:1.27.5-alpine\n' \
        > "${BATS_TEST_TMPDIR}/gh-data/content/Dockerfile"

    REF_NAME=main _run_dependabot_step
    [[ "${status}" -eq 1 ]]
    [[ "${output}" == *'apply or close each'*'#34 Bump golang'* ]]
}

@test "Dependabot check fails on a tag even when applied" {
    _stub_gh_applied '#34 Bump golang https://example.invalid/34'
    printf 'Dockerfile\tFROM golang:1.27.5-alpine\n' \
        > "${BATS_TEST_TMPDIR}/gh-data/files-34"
    printf 'FROM golang:1.27.5-alpine\n' \
        > "${BATS_TEST_TMPDIR}/gh-data/content/Dockerfile"

    REF_TYPE=tag REF_NAME=v1.2.3 _run_dependabot_step
    [[ "${status}" -eq 1 ]]
}

@test "Dependabot check still fails on dev when the pull request query fails" {
    _stub_gh 'HTTP 403: Resource not accessible by integration' 1

    REF_NAME=dev _run_dependabot_step
    [[ "${status}" -ne 0 ]]
}

# A pull request that changes two files, each read from the commit.
@test "Dependabot check reads every file of a multi-file pull request" {
    _stub_gh_applied "$(printf '#50 A https://x/50\n#51 B https://x/51\n')"
    printf 'a.txt\tx=2\nb.txt\ty=2\n' > "${BATS_TEST_TMPDIR}/gh-data/files-50"
    printf 'x=2\n' > "${BATS_TEST_TMPDIR}/gh-data/content/a.txt"
    printf 'y=2\n' > "${BATS_TEST_TMPDIR}/gh-data/content/b.txt"
    printf 'c.txt\tz=2\n' > "${BATS_TEST_TMPDIR}/gh-data/files-51"
    printf 'z=1\n' > "${BATS_TEST_TMPDIR}/gh-data/content/c.txt"

    REF_NAME=dev _run_dependabot_step
    [[ "${status}" -eq 1 ]]
    [[ "${output}" == *'#50 is applied on dev'* ]]
    [[ "${output}" == *'#51 B'* ]]
}
