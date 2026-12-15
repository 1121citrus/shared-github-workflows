# shared-github-workflows

Reusable GitHub Actions workflows for [1121citrus](https://github.com/1121citrus) Docker image repos.

## Workflows

| Workflow | Purpose | Key inputs |
| -------- | ------- | ---------- |
| `lint.yml` | Hadolint, ShellCheck, markdownlint-cli | `node-syntax-check-file` (optional) |
| `build.yml` | Build image, upload `docker-image` artifact | `image` (required), `inject-metadata` |
| `scan.yml` | Trivy, Docker Scout, and Grype CRITICAL/HIGH scans of the `:latest` artifact, and the open Dependabot pull request check | `image` (required), `trivyignore` |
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
    secrets: inherit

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

Runs Trivy, Docker Scout, and Grype. All three gate: the job fails if
any reports an unreviewed HIGH/CRITICAL finding, and each still runs
even if another failed (deferred exit), so a run reports every
scanner's findings together.

The job also fails while the repository has an open Dependabot pull
request that the commit under test does not apply: apply the update on
the development branch, or close the pull request when it is superseded
or declined. Dependabot opens its pull requests against `main` and
closes one only when the change lands there, so on any other branch a
pull request passes once every line it adds is already in the same file
(ignoring whitespace). On `main` and on tags, any open pull request
fails.

Docker Scout needs a Docker Hub login. Pass the `DOCKERHUB_USERNAME` and
`DOCKERHUB_TOKEN` secrets (`secrets: inherit`); without them, Scout is
skipped with a warning and the other checks still gate. The step
installs a pinned Scout release, checked against its SHA-256. A Scout
failure that reports no finding, such as an authentication error,
fails the gate.

Scout has no input for an ignore file; a caller repo instead provides,
at its root:

- `.scout.vex.json` — an OpenVEX document for verified false positives,
  loaded automatically when present.
- `.scoutignore` — CVE/GHSA ids reviewed and accepted as currently
  unfixable, one per line, `#` starts a comment. Scout's findings are
  filtered against this list before the step decides pass/fail.

A caller with neither file fails on any HIGH/CRITICAL Scout finding.

Grype instead uses its own native `--config` support: a caller repo's
`.grype.yaml`, if present, is passed straight through (`--fail-on
high`, matching Trivy's `HIGH,CRITICAL` and Scout's `critical,high`). A
caller with no `.grype.yaml` fails on any HIGH/CRITICAL Grype finding,
same as Scout.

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
