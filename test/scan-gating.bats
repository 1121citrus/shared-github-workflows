#!/usr/bin/env bats
# Guard the Scout and Grype stages' deferred-exit wiring and ignore-list
# filters.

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

@test "scout script passes when every HIGH finding is in .scoutignore" {
    local script="${BATS_TEST_TMPDIR}/scout.sh"
    _extract_scout_script "${script}"
    _stub_docker '    ✗ HIGH CVE-2021-33503 [Uncontrolled Resource Consumption]' 1

    cd "${BATS_TEST_TMPDIR}"
    printf 'CVE-2021-33503\n' > .scoutignore

    PATH="${BATS_TEST_TMPDIR}:${PATH}" run bash "${script}"
    [[ "${status}" -eq 0 ]]
    [[ "${output}" == *'every HIGH/CRITICAL finding is reviewed'* ]]
}

@test "scout script fails on a HIGH finding absent from .scoutignore" {
    local script="${BATS_TEST_TMPDIR}/scout.sh"
    _extract_scout_script "${script}"
    _stub_docker '    ✗ HIGH CVE-2099-00001 [Made-up finding for this test]' 1

    cd "${BATS_TEST_TMPDIR}"
    printf 'CVE-2021-33503\n' > .scoutignore

    PATH="${BATS_TEST_TMPDIR}:${PATH}" run bash "${script}"
    [[ "${status}" -ne 0 ]]
    [[ "${output}" == *'unreviewed HIGH/CRITICAL finding'*'CVE-2099-00001'* ]]
}

@test "scout script with no .scoutignore fails on any HIGH finding" {
    local script="${BATS_TEST_TMPDIR}/scout.sh"
    _extract_scout_script "${script}"
    _stub_docker '    ✗ HIGH CVE-2099-00002 [Made-up finding for this test]' 1

    cd "${BATS_TEST_TMPDIR}"

    PATH="${BATS_TEST_TMPDIR}:${PATH}" run bash "${script}"
    [[ "${status}" -ne 0 ]]
    [[ "${output}" == *'CVE-2099-00002'* ]]
}

@test "scout script passes cleanly when the CLI itself reports no findings" {
    local script="${BATS_TEST_TMPDIR}/scout.sh"
    _extract_scout_script "${script}"
    _stub_docker 'No vulnerable packages detected' 0

    cd "${BATS_TEST_TMPDIR}"

    PATH="${BATS_TEST_TMPDIR}:${PATH}" run bash "${script}"
    [[ "${status}" -eq 0 ]]
}

@test "scout script skips cleanly when the scout-cli image is unavailable" {
    local script="${BATS_TEST_TMPDIR}/scout.sh"
    _extract_scout_script "${script}"
    _stub_docker 'Error: failed to resolve docker/scout-cli' 1

    cd "${BATS_TEST_TMPDIR}"

    PATH="${BATS_TEST_TMPDIR}:${PATH}" run bash "${script}"
    [[ "${status}" -eq 0 ]]
    [[ "${output}" == *'Scout scan skipped: docker/scout-cli image unavailable.'* ]]
}
