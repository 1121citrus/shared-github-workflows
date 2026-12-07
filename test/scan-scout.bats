#!/usr/bin/env bats
# Guard the Scout stage's deferred-exit wiring and its .scoutignore filter.

WORKFLOW="${BATS_TEST_DIRNAME}/../.github/workflows/scan.yml"

@test "Trivy and Scout steps both continue-on-error so the gate step always runs" {
    local trivy_line scout_line gate_line
    trivy_line=$(grep -n '^      - name: Trivy vulnerability scan$' "${WORKFLOW}" \
        | cut -d: -f1)
    scout_line=$(grep -n '^      - name: Docker Scout CVE scan$' "${WORKFLOW}" \
        | cut -d: -f1)
    gate_line=$(grep -n '^      - name: Fail if either scanner' "${WORKFLOW}" \
        | cut -d: -f1)

    [[ "${trivy_line}" -lt "${scout_line}" ]]
    [[ "${scout_line}" -lt "${gate_line}" ]]

    sed -n "${trivy_line},${scout_line}p" "${WORKFLOW}" \
        | grep -q 'continue-on-error: true'
    sed -n "${scout_line},${gate_line}p" "${WORKFLOW}" \
        | grep -q 'continue-on-error: true'
}

@test "gate step checks both step outcomes" {
    local gate_line
    gate_line=$(grep -n '^      - name: Fail if either scanner' "${WORKFLOW}" \
        | cut -d: -f1)
    sed -n "${gate_line},\$p" "${WORKFLOW}" | grep -q "steps.trivy.outcome == 'failure'"
    sed -n "${gate_line},\$p" "${WORKFLOW}" | grep -q "steps.scout.outcome == 'failure'"
}

@test "Grype step is informational: no id, and the gate step ignores it" {
    local grype_line gate_line
    grype_line=$(grep -n '^      - name: Grype vulnerability scan' "${WORKFLOW}" \
        | cut -d: -f1)
    gate_line=$(grep -n '^      - name: Fail if either scanner' "${WORKFLOW}" \
        | cut -d: -f1)

    [[ "${grype_line}" -lt "${gate_line}" ]]

    # No `id: grype` — the gate step has nothing to reference, so a
    # future edit cannot accidentally wire Grype's outcome into it.
    local grype_block gate_onward
    grype_block=$(sed -n "${grype_line},${gate_line}p" "${WORKFLOW}")
    gate_onward=$(sed -n "${gate_line},\$p" "${WORKFLOW}")

    [[ "${grype_block}" != *'id: grype'* ]]
    [[ "${gate_onward}" != *'steps.grype'* ]]

    # `|| true` guards the job even if Grype's own exit behavior changes.
    sed -n "${grype_line},${gate_line}p" "${WORKFLOW}" | grep -q '|| true'
}

# Extract the Scout step's `run: |` block into a standalone script, with a
# stubbed `docker` in PATH, so its .scoutignore/.scout.vex.json filtering
# logic is tested without a real image or the Scout CLI.
_extract_scout_script() {
    local scout_line next_step_line
    scout_line=$(grep -n '^      - name: Docker Scout CVE scan$' "${WORKFLOW}" \
        | cut -d: -f1)
    # Next step after Scout's (its run block's own terminator), not the
    # final gate step — a later step's run block (e.g. Grype's) must not
    # be swept into this extraction.
    next_step_line=$(tail -n "+$((scout_line + 1))" "${WORKFLOW}" \
        | grep -n '^      - name:' | head -1 | cut -d: -f1)
    next_step_line=$((scout_line + next_step_line))

    sed -n "${scout_line},${next_step_line}p" "${WORKFLOW}" \
        | sed -n '/^        run: |$/,/^      - name:/p' \
        | sed '1d;$d;s/^          //' \
        | sed 's/\${{ inputs\.image }}/test-image/' > "${1}"
}

_stub_docker() {
    # A fake `docker scout cves` reporting exactly the findings this test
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
