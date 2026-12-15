# citrus build library

The shared `./build` for the 1121citrus image repositories. It lints,
builds, tests, and scans an image. It does on a workstation what the
shared CI pipeline does on GitHub. Publishing an image is a separate,
manual step.

## Contents

- [Run a build](#run-a-build)
- [Files in a repository](#files-in-a-repository)
- [Settings: build.conf](#settings-buildconf)
- [Stages](#stages)
- [Customize the build: build.hooks.sh](#customize-the-build-buildhookssh)
- [Update the library](#update-the-library)
- [Develop the library](#develop-the-library)

## Run a build

You need Docker and Bash, any version from 3.2 (the macOS default) on.
Nothing else is installed on the host: the build runs in a toolchain
image, and every tool runs from its own pinned image.

```bash
./build                  # lint, build, test, gating scans
./build --dry-run        # print every command without running it
./build --advise all     # also run the advisory scans
./build --no-scan        # skip the scans while iterating
./build --help           # every option, for this repository
```

A gating scan that finds a HIGH or CRITICAL vulnerability fails the
build, but only after the remaining scans and advisory stages have run,
so one report never hides another.

The build also fails while the repository has an open Dependabot pull
request (Stage 4d), as CI does: an update that was neither applied nor
declined may be a missing fix. Apply it, or close the pull request when
it is superseded or declined. Dependabot opens its pull requests against
`main` and closes one only when the change lands there, so off `main` a
pull request passes once every line it adds is already in the same file
of the working tree (whitespace ignored): a fix can be proved on `dev`
before it is released. On `main`, on a detached HEAD, and when the
branch cannot be read, any open pull request fails. The check needs
network access to `api.github.com`; `--no-scan` skips it with the scans.

`./build` does not publish the image. Publishing is a separate, manual
step of a release.

### Where the build runs

- **In the toolchain image (the default).** `./build` builds
  `localhost/citrus-build/toolchain:<hash>` from `toolchain.Dockerfile`
  the first time it is needed, then runs every stage in it. The image
  holds Bash, the Docker client, Git, and GNU tools at pinned versions,
  so the host's versions do not matter. The container uses the host's
  Docker daemon, so tool images and the scanner caches are shared with
  the host. The repository and `/tmp` are mounted at their own paths.
- **Docker Scout runs on the host, after the container.** Scout needs
  its CLI plugin and your Docker login, which live on the host. When the
  plugin is not installed, or no Bash 4.4 or later is on `PATH`, Scout
  is reported as skipped and the build goes on. A repository whose
  `build.conf` does not use Scout has no host step.
- **On the host: `BUILD_TOOLCHAIN=host ./build`.** Every stage runs in
  the calling shell, which needs Bash 4.4 or later. Use it to debug the
  library or where containers cannot reach the Docker socket.

On a Linux host, files that the container writes into the repository
(test reports, for example) are owned by root.

Scanner databases are cached in Docker volumes named
`<image>-trivy-cache` and `<image>-grype-cache`. Use
`./build --cache reset=all` to download fresh databases before a
release scan.

## Files in a repository

- `build`: the entry point, a copy of `build.entry`. It starts the
  toolchain container (through `toolchain.sh`), or sources the library
  and runs it. Owned by the library.
- `lib/citrus-build/`: this directory, copied unchanged. Owned by the
  library.
- `build.conf`: the repository's settings. Owned by the repository.
- `build.hooks.sh` (optional): hooks and replacements for library
  functions.
  Owned by the repository.

Never edit the files under `lib/citrus-build/` in a repository.
`lib/citrus-build/VERSION` records a SHA-256 for each of them, so an
edited copy is detected when the library is next updated. Put changes in
`build.conf` or `build.hooks.sh`, or make them in the library itself.

## Settings: build.conf

`build.conf` is plain Bash: it is sourced, not parsed. Values that
contain `$(...)` are evaluated when it is sourced. Every setting except
`IMAGE_NAME` has a default, shown in parentheses. An array is written
`NAME=(one two)`.

### Image

- `IMAGE_NAME` (required): the image name, without the registry.
- `IMAGE_LATEST_ON_LOCAL` (`false`): also tag local builds `:latest`.
- `IMAGE_VERSION_BUILD_ARG` (`false`): pass
  `--build-arg VERSION=<version>`.
- `IMAGE_BUILD_ARGS` (empty array): fixed build arguments, each
  `NAME=value`.
- `IMAGE_BUILD_ARGS_FROM_ENV` (empty array): names passed as build
  arguments only when they are set in the environment.

### Stage 1: lint

- `LINT_SHELLCHECK_TARGETS` (empty array): files for ShellCheck. Glob
  patterns are expanded in the repository root.
- `LINT_SHELLCHECK_DISCOVER` (`false`): instead of targets, lint every
  script under `bin/`, `include/`, and `lib/`, except this library.
- `LINT_SHELLCHECK_FLAGS` (empty array): ShellCheck options, one word
  per element.
- `LINT_SHELLCHECK_READ_ONLY` (`false`): mount the repository read-only
  for ShellCheck.
- `LINT_SHELLCHECK_WORKDIR` (`/mnt`): where ShellCheck sees the
  repository.
- `LINT_HADOLINT_CONFIG` (empty): a hadolint configuration file,
  relative to the repository.

### Stage 3: test

- `TEST_MODE` (`bats`): how tests run when `test/run-all` is absent:
  `bats`, `bats-docker-cli`, `run-all`, or `run-all-image`.
- `TEST_BATS_FILES` (empty array): Bats files for the `bats` modes.
- `TEST_CHMOD_TARGETS` (empty array): files made executable before the
  tests. A trailing `/*` means every file in that directory.
- `TEST_RUN_ALL_CMD` (`./test/run-all`): the command for the `run-all`
  modes.

### Stage 3b: smoke

- `SMOKE_TYPE` (empty, which turns the stage off): `commands`,
  `entrypoint`, or `binary`.
- `SMOKE_COMMANDS` (empty array): for `commands`, shell code; each
  element is run with `eval`.
- `SMOKE_ENTRYPOINT` (empty): for `entrypoint`, the binary that the
  exec-form ENTRYPOINT must name.
- `SMOKE_BINARY` (empty): for `binary`, a path that must be executable.
- `SMOKE_HELP_BINARY` (empty): for `binary`, the program run with
  `SMOKE_HELP_ARG`.
- `SMOKE_HELP_ARG` (`--help`): an argument the image must answer
  without failing.

### Coverage

- `COVERAGE_STAGE` (empty, which turns coverage off): `3c` when the
  image runs its own `bats-coverage`; `5d` when the shared bats-kcov
  image runs it as the `coverage` advisement.
- `COVERAGE_ARGS` (empty array): extra `bats-coverage` options.
- `COVERAGE_TEST_FILES` (empty array): Bats files for coverage.

### Stages 4 and 5: scans

- `SCAN_GATING` (`(trivy grype scout)`): the gating scanners. `trivy`
  is required.
- `SCAN_ADVISORY` (empty array): the advisements offered: `churn`,
  `coverage` (needs `COVERAGE_STAGE=5d`), `dive`, `metrics`, and
  `scout` (only when Scout does not gate).
- `SCAN_CACHE_WARN_DAYS` (empty, no warning): warn when a scanner
  database is older than this many days.
- `SCAN_DEPENDABOT_REPOSITORY` (empty: from the `origin` remote): the
  GitHub repository, as `OWNER/NAME`, that Stage 4d checks for open
  Dependabot pull requests.
- `SCAN_DEPENDABOT_STRICT_BRANCH` (`main`): the branch on which any
  open Dependabot pull request fails Stage 4d, applied or not.
- `SCAN_TRIVY_IGNOREFILE` (empty): a Trivy ignorefile, relative to the
  repository.

### Tool images and other inputs

Tool images are pinned by the library (`HADOLINT_IMAGE`/`HADOLINT_TAG`,
`SHELLCHECK_*`, `MARKDOWNLINT_*`, `TRIVY_*`, `GRYPE_*`, `DIVE_*`,
`SCC_*`, `BATS_*`, `BATS_KCOV_*`, `CURL_*`, `JQ_*`, `ALPINE_CACHE_*`,
`ALPINE_RESET_*`).
Set one in `build.conf` only to test a different version.

A scan also reads these optional files from the repository root:
`.grype.yaml` (Grype configuration and ignore list), `.scoutignore`
(reviewed Scout finding IDs, one per line, `#` comments),
`.scout.vex.json` (a VEX document for Scout), and `.dive-ci` (Dive
thresholds).

The environment overrides a default, and a command-line option
overrides the environment: `BUILD_VERSION`, `BUILD_REGISTRY`,
`BUILD_LINT`, `BUILD_TEST`,
`BUILD_SMOKE`, `BUILD_COVERAGE`, `BUILD_SCAN`, `BUILD_SCAN_GRYPE`,
`BUILD_SCAN_SCOUT`, `BUILD_RUN_STAGING`, `BUILD_CACHE_WARN_DAYS`,
`BUILD_REPORT_JSON`, `BUILD_TEST_SUMMARY_JSON`,
`BUILD_STAGING_SUMMARY_JSON`, and `BUILD_EXTRA_ARGS` (extra words for
`docker buildx build`). Every `BUILD_*` variable is passed into the
toolchain container. `BUILD_TOOLCHAIN` (`container` or `host`) chooses
where the build runs; see [Where the build runs](#where-the-build-runs).

Stage 4d sends a GitHub token from `GH_TOKEN` or `GITHUB_TOKEN`, when
one is set, on curl's standard input; it is passed into the toolchain
container by name, so the value never appears on a command line. A
public repository needs no token.

## Stages

`citrus_build_main` runs these functions in order. Each one returns at
once when it is switched off.

| Stage | Function | Notes |
| --- | --- | --- |
| Banner | `cb_banner` | Applies `--cache` resets |
| 1 | `cb_stage_lint` | hadolint, ShellCheck, markdownlint |
| 2 | `cb_stage_build` | Host platform, local daemon |
| 3 | `cb_stage_test` | `test/run-all`, else `TEST_MODE` |
| 3b | `cb_stage_smoke` | `SMOKE_TYPE` |
| 3c | `cb_stage_coverage_own_image` | Advisory |
| 3d | `cb_stage_staging` | Only with `--run-staging` |
| 4a | `cb_scan_archive` | Image archive for Trivy and Grype |
| 4a | `cb_stage_prime_trivy` | Trivy DB, three attempts |
| 4 | `cb_stage_scan_trivy` | Trivy, gating |
| 4b | `cb_stage_scan_grype` | Grype, gating when listed |
| 4c | `cb_stage_scan_scout` | Scout, gating when listed |
| 4d | `cb_stage_dependabot` | Open Dependabot pull requests, gating |
| 5b | `cb_stage_advise_scout` | Scout, advisory when listed |
| 5c | `cb_stage_advise_dive` | Dive, advisory |
| 5d | `cb_stage_coverage` | bats-kcov, advisory |
| 5f | `cb_stage_advise_metrics` | scc, advisory |
| 5h | `cb_stage_advise_churn` | Git history, advisory |
| Result | `cb_finish` | Fails after a failed gating scan |

Stage 4c filters Scout's findings through `.scoutignore`. When the
Docker Scout plugin is not installed, Stages 4c and 5b report a skip
and the build goes on; any other Scout failure fails the gate.

In the toolchain image, Stages 4c and 5b move out of this order: the
container runs every other stage, and the host then runs these two and
the result line. The container's `cb_finish` ends with "Container stages
done" instead of "Done". Scout runs only when the container reached
Stage 4c's place, as it would on the host: a failed lint, build, test,
or smoke stage ends the build without it. The build's exit status is
the container's when that failed, and Scout's otherwise, and the last
line reports the result of the whole build.

Stages, smoke commands, hooks, and replacement functions can read
`script_dir` (the repository), `full_image` (`REGISTRY/IMAGE_NAME`),
`VERSION`, and `DRY_RUN`, and can call `run` (runs a command, or prints
it in a dry run).

## Customize the build: build.hooks.sh

`build.hooks.sh` is optional. It is sourced after the library and
`build.conf`, and can do two things for this repository only: add steps
with named hooks, and replace library functions. Prefer a hook.

### Hooks

Define a function named after a hook, and the build calls it at that
point. A hook belongs to a stage and is skipped when the stage is
switched off.

| Hook | Called | Skipped with |
| --- | --- | --- |
| `hook_pre_lint` | Before stage 1 | `--no-lint` |
| `hook_lint_extra` | After stage 1 | `--no-lint` |
| `hook_pre_build` | Before stage 2 | (never) |
| `hook_post_build` | After stage 2 | (never) |
| `hook_test_extra` | After stage 3 | `--no-test` |
| `hook_smoke_extra` | After stage 3b | `--no-smoke`, or no smoke stage |
| `hook_scan_extra` | After stage 4c | `--no-scan` |
| `hook_report_extra` | After the advisory stages | (never) |

- Hooks run in a dry run too, so run commands through `run`, which only
  prints them in a dry run.
- A hook that fails stops the build, like a stage does.
- `hook_scan_extra` can fail the gate with `cb_gate_fail [STATUS]`: the
  build continues through the advisory stages, then fails with STATUS
  (default 1). The image archive is
  still at `${_scan_tar}` during this hook. In the toolchain image this
  hook runs in the container, before the host's Scout stages.
- A `hook_` function whose name is not in the table stops the build, so
  a misspelled hook cannot silently never run.

```bash
# build.hooks.sh — repository-specific build steps.

# Check the Node entry point's syntax along with the other linters.
hook_lint_extra() {
    echo "    node --check src/index.js" >&2
    run docker run --rm -v "${script_dir}/src:/src:ro" \
        node:22.12.0-alpine node --check /src/index.js
}
```

### Replace a library function

A function defined in `build.hooks.sh` with the name of a library
function, such as `cb_stage_lint`, replaces it. Replace as little as
possible: a replaced function no longer receives library fixes. Hooks
are called from `citrus_build_main`, not from the stages, so they still
run around a replaced stage.

## Update the library

The library is maintained in the `shared-github-workflows` repository,
under `lib/citrus-build/`, and ships with its releases. A repository
takes a new version when it next releases: copy `lib/citrus-build/`
from the chosen release and `lib/citrus-build/build.entry` to `build`.
`VERSION` names the release and the SHA-256 of each copied file.

## Develop the library

- Tests: `test/citrus-build.bats` in `shared-github-workflows`, with a
  stub `docker`. Run them as the repository's CI does:
  `docker run --rm -v "$PWD:/repo:ro" -w /repo bats/bats:1.13.0 test/citrus-build.bats`.
- After changing a file here, refresh `VERSION` with
  `dev/bin/citrus-build-version`; a test fails while it is stale.
- Keep `build.sh` and `toolchain.sh` ShellCheck clean, and
  `toolchain.Dockerfile` hadolint clean.
- `toolchain.sh` and the entry point, up to the line that sources
  `build.sh`, run on the host under any Bash from 3.2 on; a test rejects
  Bash 4 syntax there.
- When Alpine drops a version pinned in `toolchain.Dockerfile`, the
  toolchain build fails and names the package; update the pin. A
  changed Dockerfile is a new image tag, so every repository rebuilds it
  once.
