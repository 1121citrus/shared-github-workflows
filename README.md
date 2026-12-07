# shared-github-workflows

Reusable GitHub Actions workflows for [1121citrus](https://github.com/1121citrus) Docker image repos.

## Workflows

| Workflow | Purpose | Key inputs |
| -------- | ------- | ---------- |
| `lint.yml` | Hadolint, ShellCheck, markdownlint-cli | `node-syntax-check-file` (optional) |
| `build.yml` | Build image, upload `docker-image` artifact | `image` (required), `inject-metadata` |
| `scan.yml` | Trivy + Docker Scout CRITICAL/HIGH scan of `:latest` artifact | `image` (required), `trivyignore` |
| `push.yml` | Multi-platform push to Docker Hub | `image` (required), `staging-use-timestamp` |

## Usage

Calling workflows reference the floating major-version tag `@v1`:

```yaml
jobs:
  lint:
    uses: 1121citrus/shared-github-workflows/.github/workflows/lint.yml@v1

  build:
    needs: lint
    uses: 1121citrus/shared-github-workflows/.github/workflows/build.yml@v1
    with:
      image: 1121citrus/myapp

  scan:
    needs: build
    uses: 1121citrus/shared-github-workflows/.github/workflows/scan.yml@v1
    with:
      image: 1121citrus/myapp

  push:
    needs: [test, scan]
    if: >
      github.event_name == 'push' && (
        startsWith(github.ref, 'refs/tags/v') ||
        github.ref == 'refs/heads/staging'
      )
    uses: 1121citrus/shared-github-workflows/.github/workflows/push.yml@v1
    with:
      image: 1121citrus/myapp
    secrets: inherit
```

The `test` job (and optional `smoke` job) remain in each repo's `ci.yml` since they are custom per project.

## Inputs reference

### `lint.yml`

| Input | Type | Default | Description |
| ----- | ---- | ------- | ----------- |
| `node-syntax-check-file` | string | `''` | Path passed to `node --check`; skipped when empty |

### `build.yml`

| Input | Type | Default | Description |
| ----- | ---- | ------- | ----------- |
| `image` | string | required | Docker Hub image name |
| `inject-metadata` | boolean | `false` | Inject `VERSION`, `GIT_COMMIT`, `BUILD_DATE` build-args at build time |

### `scan.yml`

| Input | Type | Default | Description |
| ----- | ---- | ------- | ----------- |
| `image` | string | required | Docker Hub image name (scans `:latest` tag) |
| `trivyignore` | string | `''` | Path to `.trivyignore.yaml`; skipped when empty |

Runs Trivy, Docker Scout, and Grype. Trivy and Scout gate: the job fails
if either reports an unreviewed CRITICAL/HIGH finding, and each still
runs even if the other failed (deferred exit), so a run reports both
scanners' findings together. Grype is informational only and never
fails the job — see "Grype is informational, not gating" below.

Scout has no input for an ignore file; a caller repo instead provides,
at its root:

- `.scout.vex.json` — an OpenVEX document for verified false positives,
  loaded automatically when present.
- `.scoutignore` — CVE/GHSA ids reviewed and accepted as currently
  unfixable, one per line, `#` starts a comment. Scout's findings are
  filtered against this list before the step decides pass/fail.

A caller with neither file fails on any HIGH/CRITICAL Scout finding.

Grype instead uses its own native `--config` support: a caller repo's
`.grype.yaml`, if present, is passed straight through.

#### Grype is informational, not gating

The local `build` script's own Grype stage is commonly described as
"gating" (its stage comment), but
it never passes `--fail-on-severity` and nothing checks its exit code —
so it has never actually blocked a build on a finding. Grype's own exit
code is 0 even against a known-vulnerable image unless
`--fail-on-severity` is set (verified directly). This workflow's Grype
step matches that real behavior rather than the label, so CI does not
claim a gate that does not fire. This is a pre-existing gap in the
generated local `build` script, not something introduced
or fixed here — fixing it means deciding whether to make Grype truly
gating everywhere it is currently labeled so, which is a separate,
org-wide change.

### `push.yml`

| Input | Type | Default | Description |
| ----- | ---- | ------- | ----------- |
| `image` | string | required | Docker Hub image name |
| `staging-use-timestamp` | boolean | `false` | Use `YYYY.MM.DD.HHmmSS` in staging tag instead of short SHA |
| `platforms` | string | `linux/amd64,linux/arm64` | Docker build platforms |

Secrets `DOCKERHUB_USERNAME` and `DOCKERHUB_TOKEN` are consumed via `secrets: inherit`.

## Action version policy

All actions are pinned to full commit SHAs with a version comment, e.g.:

```yaml
uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
```

Update pins here to update every consuming repo in one PR.

The pipeline and its reusable helper workflows use checkout 7.0.1.
Checkout uses Node.js 24 and requires Actions Runner 2.327.1 or later.

Callers using `@v1` receive an update only after it is released and the floating
major-version tag is advanced. A local commit does not change the workflow
executed by those callers.
