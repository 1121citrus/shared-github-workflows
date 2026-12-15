# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [1.6.4] - 2026-12-15

### Fixed

- `lib/citrus-build`: `toolchain.Dockerfile` pins `docker-cli` 29.10.2-r0
  (from 29.10.1-r0). Alpine 3.25 dropped 29.10.1-r0, so the toolchain
  image could not be built and every `./build` and every test that
  starts the library failed with "unable to select packages". All other
  pins are unchanged. The Dockerfile hash changed, so each repository
  rebuilds the toolchain image once.

## [1.6.3] - 2026-12-15

### Changed

- `lib/citrus-build`: Stage 4d (open Dependabot pull requests) now
  applies the rule `scan.yml` has had since 1.6.2. Off `main`, a pull
  request whose added lines are all present in the same file of the
  working tree passes with a notice; on `main`, on a detached HEAD, or
  when the branch cannot be read, any open pull request still fails.
  The strict branch is the new setting `SCAN_DEPENDABOT_STRICT_BRANCH`
  (default `main`). A pull request that cannot be read, adds no lines,
  or is not applied still fails.

## [1.6.2] - 2026-12-15

### Changed

- `scan.yml`: the open-Dependabot-pull-request check now passes, with a
  notice, for a pull request that the commit under test already applies,
  on any ref except the default branch and tags. Dependabot opens its
  pull requests against `main` and closes one only when the change lands
  there, so the check used to stay red on `dev` and `staging` after the
  fix was applied, and a fix could not be proved before release. A pull
  request counts as applied when every line it adds is present in the
  same file at the commit, ignoring whitespace. A pull request that
  cannot be read, adds no lines, or is not applied still fails, and
  `main` and tags stay strict.

## [1.6.1] - 2026-12-08

### Fixed

- `lib/citrus-build`: the `_timed` watchdog no longer leaves a `sleep`
  process running after a build. A stop signal that arrived just after
  the watchdog started its sleep, but before it saved the sleep's
  process ID, left the sleep running; the test that checks for stray
  sleeps failed about once in 25 runs. The watchdog now kills and
  reaps its own jobs.
- `lib/citrus-build`: the toolchain phase removes its temporary state
  directory through a function trap instead of a trap string with the
  expanded path, so the library passes projects that forbid
  string traps.

## [1.6.0] - 2026-12-08

### Added

- `lib/citrus-build`: Stage 4d fails the build while the repository has
  an open Dependabot pull request, the same gate as `scan.yml`, so a
  local `./build` and CI agree. It lists the open pull requests through
  the GitHub REST API with pinned `curlimages/curl` (8.23.0) and
  `ghcr.io/jqlang/jq` (1.8.2) images, for the repository named by the
  new `SCAN_DEPENDABOT_REPOSITORY` setting or, by default, the `origin`
  remote. A failed query fails the gate, and `--no-scan` skips it.
  `GH_TOKEN` or `GITHUB_TOKEN`, when set, is sent on curl's standard
  input and passed into the toolchain container by name; a public
  repository needs none. A failure here no longer replaces an earlier
  gate's exit status, and the final line now reads "a gating check
  failed".
- `workflow-tests.yml`: checks the library's Dependabot jq filter with
  the pinned jq image against `test/fixtures/dependabot-pulls.json`.

## [1.5.0] - 2026-12-08

### Added

- `scan.yml`: the scan job fails while the repository has an open
  Dependabot pull request, reported with the scanners by the final
  gate step. An open one is an update that was neither applied nor
  declined, so the image may be missing a fix: apply it on the
  development branch, or close the pull request when it is superseded
  or declined. The step queries with the job's `GITHUB_TOKEN`; a
  failed query fails the gate. Effect on callers: a repository with an
  open Dependabot pull request fails its next CI run.

### Fixed

- `scan.yml`: the Docker Scout scan never ran in CI. The install step
  piped `curl` into `sh` from a pinned commit that does not exist in
  `docker/scout-cli`; `curl` got a 404, and without `pipefail` the step
  passed with nothing installed. The step now downloads Scout 1.30.0's
  release archive, checks its SHA-256, and fails when either fails.
  (Pinning `install.sh` never pinned Scout: it installs the latest
  release.)
- `scan.yml`: the Scout step failed on every finding, reviewed or not,
  and printed nothing. Actions runs it with `bash -e`, so the failing
  `docker scout cves` command substitution ended the script before its
  status handling; three loops whose last command was a false test
  did the same. A Scout failure that reports no finding (an
  authentication error, for example) now fails the gate with Scout's
  output, as in the library, instead of passing as "every finding
  reviewed".
- `scan.yml` and `pipeline.yml`: Scout needs a Docker Hub login, which
  the scan job never had. `pipeline.yml` now passes the caller's
  secrets to the scan job, and `scan.yml` declares
  `DOCKERHUB_USERNAME` and `DOCKERHUB_TOKEN` and logs in with them.
  Without them, Scout is skipped with a warning.
- `test/scan-gating.bats`: runs each extracted step script the way
  Actions does (`bash -eo pipefail`), which these defects needed, and
  covers the install step and the login skip.

## [1.4.0] - 2026-12-08

### Added

- `lib/citrus-build/`: the citrus build library, the shared `./build` for
  the image repositories. A repository vendors the directory unchanged,
  copies `build.entry` to `build`, and describes itself in `build.conf`;
  `build.hooks.sh` can replace any stage function. It runs the same
  stages as the generated `build` scripts it replaces, with three
  differences: a dry run no longer runs `scc` for the metrics
  advisement, the entrypoint smoke check's dry run shows the real image
  instead of unexpanded variables, and the scan timeout no longer leaves
  a `sleep` process running after each timed scan. It never publishes:
  the generated scripts' `--push` stage and its `--platform`,
  `--no-sbom`, and `--no-provenance` options are gone, because images
  are published by hand with the release checks. `VERSION` records a
  SHA-256 for each vendored file, written by
  `dev/bin/citrus-build-version`.
- `lib/citrus-build`: named hooks. `build.hooks.sh` can define
  `hook_pre_lint`, `hook_lint_extra`, `hook_pre_build`, `hook_post_build`,
  `hook_test_extra`, `hook_smoke_extra`, `hook_scan_extra`, and
  `hook_report_extra`; each runs at a fixed point and is skipped with its
  stage. `cb_gate_fail` lets a scan hook fail the gate. A misspelled
  `hook_` function stops the build.
- `lib/citrus-build`: Stage 4c no longer passes when Scout itself fails.
  The generated `build` scripts treated any Scout failure that listed no
  finding IDs as "every finding reviewed", so a missing `docker scout`
  plugin (`'scout' is not a docker command`) or an authentication error
  passed the gate. A missing plugin is now reported as a skip, like an
  unavailable Scout image, and any other failure without findings fails
  the gate. The Scout advisement (Stage 5b) reports a missing plugin as
  a skip too, instead of printing Docker's error.
- `lib/citrus-build`: the toolchain image. By default `./build` builds
  `localhost/citrus-build/toolchain:<hash>` locally from
  `toolchain.Dockerfile` (Alpine 3.25 by digest, every package pinned)
  and runs the stages in it through the host's Docker daemon, so a build
  no longer depends on the host's Bash, coreutils, or grep. Any Bash from
  3.2 starts it. Docker Scout, which needs the host's CLI plugin and
  login, runs on the host after the container stages, and is reported
  as skipped when the plugin, or a Bash 4.4 for the library, is missing.
  `BUILD_TOOLCHAIN=host` runs every stage on the host as before.
- `test/citrus-build.bats`: unit tests for the library with a stub
  `docker`, run by `workflow-tests.yml`, which also lints the library
  with ShellCheck and hadolint at the library's pinned versions.

### Changed

- `scan.yml`: add a Docker Scout CRITICAL/HIGH CVE scan alongside Trivy.
  Previously this workflow ran Trivy only, so Docker Scout findings were
  never gated in CI even on repos whose local `build` script already
  treats Scout as a gating scan. The
  Scout step installs the `docker-scout` CLI plugin (not present on
  GitHub-hosted runners' plain Docker Engine), then mirrors the local
  `build` script's Stage 4c exactly: loads a caller repo's
  `.scout.vex.json` if present, filters Scout's HIGH/CRITICAL findings
  against its `.scoutignore` if present, and fails only on a finding in
  neither. A caller with neither file fails on any HIGH/CRITICAL Scout
  finding. Both the Trivy and Scout steps now `continue-on-error`, and a
  final gate step fails the job if either found an unreviewed finding
  (deferred exit, the same rule the local `build` script already
  applies) — one scanner failing no longer hides the other's report.
- `scan.yml`: add a Grype scan alongside Trivy and Scout, gating, with
  its own cached vulnerability DB and a caller repo's `.grype.yaml`
  passed through via `--config` when present — mirroring the local
  `build` script's Stage 4b, fixed in the same commit (see below).
  `--fail-on high` matches Trivy's `HIGH,CRITICAL` and Scout's
  `critical,high`. A caller with no `.grype.yaml` fails on any
  HIGH/CRITICAL Grype finding, same as Scout with no `.scoutignore`.
  Both the local Stage 4b and this step were, until now, labeled
  "gating" (the stage's own comment, and most callers' build
  configuration) without enforcing it — neither passed
  `--fail-on`/`--fail-on-severity`, and neither checked Grype's exit
  code, so Grype had never actually blocked a build on a finding
  anywhere this pattern is used (verified directly: `grype` itself
  exits 0 even against a known-vulnerable image unless that flag is
  set). Audited every repo on `pipeline.yml@v1` by running `grype
  --fail-on high` with each repo's current `.grype.yaml` against its
  published `:latest` image before enabling this: `aws-backup-base`,
  `bats-kcov`, `canonicalize-json`, `github-cli`, `ha-offsite-backups`,
  `mokerlink-backup`, `pg-volume-backup`, and `usb-explore` already
  pass; `bwx`, `pfsense-backup`, and `rotate-aws-backups` do not yet
  (fixable findings — base image/package bumps — tracked and fixed
  alongside this change, not suppressed).
- `workflow-tests.yml`: also run the renamed `test/scan-gating.bats`.
- `README.md`: document `scan.yml`'s Scout and Grype gating behavior,
  the `.scout.vex.json`/`.scoutignore`/`.grype.yaml` conventions, and
  the now-fixed label/behavior history for both local Stage 4b and
  this workflow.
- `test/scan-scout.bats` renamed to `test/scan-gating.bats` (it now
  covers Grype too). Static checks that all three scan steps
  `continue-on-error` and that the gate step checks all three
  outcomes; a static check that the Grype step carries `--fail-on
  high` and references `.grype.yaml`; behavioral checks (stubbed
  `docker`) that the extracted Scout script passes a blessed finding,
  fails an unreviewed one, fails with no `.scoutignore` present at
  all, passes a clean report, and skips cleanly when the scout-cli
  image is unavailable.

Effect on callers: a repository on `pipeline.yml@v1` gets the Scout and
Grype gates at its next CI run. Five such repositories have no
`.scoutignore` (`aws-backup-base`, `bwx`, `github-cli`,
`rotate-aws-backups`, `usb-explore`), so any HIGH or CRITICAL Scout
finding fails their CI until it is fixed or reviewed. Four of them
(`aws-backup-base`, `bwx`, `github-cli`, `rotate-aws-backups`) treated
Scout as advisory in their local `build` script; CI now gates it for
every caller, which is the intended rule (every scanner gates release
and candidate tags).

## [1.3.5] - 2026-11-23

### Changed

- `pipeline.yml`, `lint.yml`, `build.yml`, `scan.yml`, and `push.yml`:
  upgrade `actions/checkout` from v4 to v7.0.1, pinned to its full commit
  SHA. Checkout v7 runs on Node.js 24 and requires Actions Runner 2.327.1
  or later. Callers receive the update when the floating `v1` tag
  advances; no inputs, secrets, or outputs change.
- `README.md`: update the pinning example and document the checkout
  runner requirement and the floating-tag rollout boundary.

## [1.3.4] - 2026-11-15

### Fixed

- `gitleaks-ci.yml`: check out full history and scan every commit in the
  pushed or pull-request range, instead of only the tip of a shallow
  clone. A secret added and then removed within one push is now
  detected. Upgrades `actions/checkout` to v7.0.1 and gitleaks to
  v8.30.1, and adds a 15-minute job timeout.
- `tag-floating.yml`: advance the floating `v1` tag with `PROMOTE_TOKEN`
  instead of the default `GITHUB_TOKEN`, which the protected `v*` tag
  ruleset rejects. The job now fails with a clear error when the secret
  is absent.

### Added

- `workflow-tests.yml` and `test/tag-floating.bats`: BATS tests for the
  floating-tag workflow, run on every push and pull request.
- `CONTRIBUTING.md`: protected branch and tag policy and the release
  credential requirements.

## [1.3.3] - 2026-10-29

### Fixed

- `build.yml` and `push.yml`: pre-pull `moby/buildkit:buildx-stable-1`
  with up to 3 retries before the `Set up Docker Buildx` step. Both
  workflows pull this image anonymously from Docker Hub to bootstrap
  the builder; anonymous pulls from shared GitHub Actions IP ranges
  intermittently time out (`net/http: TLS handshake timeout`), as seen
  in usb-explore's `v1.6.1` tag-push run (`build` job, same commit
  that had just passed on the `main` push). `setup-buildx-action`
  reuses whatever is already cached locally, so a successful pre-pull
  makes the subsequent bootstrap a no-op network-wise.

## [1.3.2] - 2026-08-02

### Fixed

- `build.yml`: added `ignore-error=true` to the `cache-to: type=gha,mode=max`
  exporter attribute. BuildKit's GitHub Actions cache backend
  intermittently fails a completed build with `ERROR: failed to build:
  failed to solve: error writing layer blob: not_found` during the
  "exporting to GitHub Actions Cache" step, after the image itself has
  already been built and imported into the local Docker daemon
  successfully. `ignore-error=true` makes that cache-export write
  failure non-fatal, since a cache-write failure has no bearing on the
  correctness of the built image and the export is purely a build-time
  optimization, not something under test.

## [1.3.1] - 2026-06-14

### Fixed

- `pipeline.yml`, `dev/bin/promote`: in `full` mode, degrade to `bump-only`
  when `PROMOTE_TOKEN` is absent. Pushes made by `GITHUB_TOKEN` are silently
  ignored by the GitHub Actions workflow engine, so the tag-triggered Docker
  push job never fires without a real PAT. The degradation path logs a clear
  message and pushes only the bump commit to dev. Set `PROMOTE_TOKEN` (a
  fine-grained PAT with `contents: write`) to enable full promotion.
- `pipeline.yml`: pass `PROMOTE_TOKEN` secret as env var to the promote step.

## [1.3.0] - 2026-06-14

### Added

- `pipeline.yml`: new `auto-promote` string input (`off|bump-only|full`,
  default `off`) and optional `PROMOTE_TOKEN` secret. A new Stage 6
  `promote` job runs after a successful CI run on the `dev` branch:
  computes the next semver from conventional commit prefixes since the
  last tag, rewrites `version.txt` and promotes `CHANGELOG.md`
  `[Unreleased]` to the new version, commits, and — when set to `full`
  — fast-forward merges `dev→main` and pushes `dev/main/vX.Y.Z`
  atomically. The tag push triggers the existing push job for Docker
  image publication. Absent token degrades to `bump-only` automatically.
- `dev/bin/promote`: standalone bash script implementing the promote
  logic, inlined in the pipeline job and runnable locally with
  `PROMOTE_DRY_RUN=1`.

## [1.2.3] - 2026-06-13

### Fixed

- `pipeline.yml`: add `always()` to the push job `if` condition. GitHub
  auto-skips a dependent job when any job in its `needs` list is skipped,
  **regardless of how the `if` condition evaluates**, unless `always()` is
  present in the expression. Because `smoke-test` is skipped when
  `smoke-enabled` is false (the default), the push job was always
  auto-skipped before this fix. This was the root cause; the 1.2.2
  `github.event_name` fix was a necessary but not sufficient change.

## [1.2.2] - 2026-06-13

### Fixed

- `pipeline.yml`: remove `github.event_name == 'push'` from the push
  job condition; within a reusable workflow `github.event_name` is always
  `'workflow_call'`, so the condition always evaluated to false and the
  push job was silently skipped on every tag push. Replace with
  `!startsWith(github.ref, 'refs/pull/')` to correctly exclude PRs
  while allowing tag and (optionally) branch builds through.

### Added

- `pipeline.yml`: new `force-push` boolean input (default `false`).
  When true, the push stage also runs on branch builds (not just v*
  tags), enabling dev-branch DockerHub pushes for debugging. PRs are
  always excluded regardless of this flag.
- `push.yml`: new `force-push` boolean input; when true, adds a
  `type=ref,event=branch` tag so branch builds receive a `:dev`-style
  tag rather than trying to push with no tags.

## [1.2.1] - 2026-06-10

### Fixed

- `scan.yml`, `lint.yml`: remove `FORCE_JAVASCRIPT_ACTIONS_TO_NODE24=true`
  env; Node 24 is now the default runtime on current Actions runners
- `pipeline.yml`: add checkout step to smoke-test job so smoke commands
  that mount `$PWD` (e.g. bats-kcov E2E) resolve the workspace correctly

## [1.2.0] - 2026-06-10

### Added

- `pipeline.yml`: reusable full CI pipeline (lint → build → test ‖ scan
  ‖ smoke-test → push) parameterised over five test modes; callers
  provide image name, test mode, and per-repo inputs via a thin ci.yml

## [1.1.0] - 2026-06-10

### Changed

- `push.yml`: upgrade `docker/build-push-action` from v6.19.2 to v7.2.0;
  v7 runs on Node 24 natively
- `build.yml`: same `build-push-action` upgrade
- `push.yml`, `build.yml`: remove `FORCE_JAVASCRIPT_ACTIONS_TO_NODE24=true`
  env; redundant with v7

### Removed

- `push.yml`: `staging-use-timestamp` input and all staging-branch tag
  entries (`:staging`, `:staging-<sha>`, `:staging-<ts>`); staging images
  served no external purpose and polluted the DockerHub tag namespace

## [1.0.2] - 2026-04-25

### Removed

- `release-please.yml`: reusable release-please workflow removed; consumers
  version by hand using `version.txt` and `CHANGELOG.md`

## [1.0.1] - 2026-04-25

### Fixed

- `lint.yml`: pin shellcheck to `v0.11.0` to prevent transient download
  failures caused by the `stable` release alias resolving at runtime

### Added

- `version.txt`, `CHANGELOG.md`: manual versioning infrastructure
- `.github/workflows/tag-floating.yml`: CI workflow that force-updates the
  floating `vN` tag on every push to `main`
- `dev/git-hooks/pre-commit`: warns when a workflow file is staged without
  a corresponding `version.txt` bump
- `dev/git-hooks/install`: installs the pre-commit hook via symlink

## [1.0.0] - 2026-03-26

### Added

- `lint.yml`: Hadolint, ShellCheck (`stable`), markdownlint-cli; optional
  Node.js syntax check
- `build.yml`: linux/amd64 image build with GHA cache; uploads
  `docker-image` artifact; optional `VERSION`/`GIT_COMMIT`/`BUILD_DATE`
  build-arg injection
- `scan.yml`: Trivy CRITICAL/HIGH scan of `:latest` artifact; optional
  `.trivyignore` support
- `push.yml`: multi-platform push (amd64 + arm64) with SBOM and provenance;
  semver sub-tags; staging SHA/timestamp tag modes
- `release-please.yml`: reusable release-please automation

[Unreleased]: https://github.com/1121citrus/shared-github-workflows/compare/v1.6.1...HEAD
[1.6.1]: https://github.com/1121citrus/shared-github-workflows/compare/v1.6.0...v1.6.1
[1.6.0]: https://github.com/1121citrus/shared-github-workflows/compare/v1.5.0...v1.6.0
[1.5.0]: https://github.com/1121citrus/shared-github-workflows/compare/v1.4.0...v1.5.0
[1.4.0]: https://github.com/1121citrus/shared-github-workflows/compare/v1.3.5...v1.4.0
[1.3.5]: https://github.com/1121citrus/shared-github-workflows/compare/v1.3.4...v1.3.5
[1.3.4]: https://github.com/1121citrus/shared-github-workflows/compare/v1.3.3...v1.3.4
[1.3.3]: https://github.com/1121citrus/shared-github-workflows/compare/v1.3.2...v1.3.3
[1.3.2]: https://github.com/1121citrus/shared-github-workflows/compare/v1.3.1...v1.3.2
[1.3.1]: https://github.com/1121citrus/shared-github-workflows/compare/v1.3.0...v1.3.1
[1.3.0]: https://github.com/1121citrus/shared-github-workflows/compare/v1.2.3...v1.3.0
[1.2.3]: https://github.com/1121citrus/shared-github-workflows/compare/v1.2.2...v1.2.3
[1.2.2]: https://github.com/1121citrus/shared-github-workflows/compare/v1.2.1...v1.2.2
[1.2.1]: https://github.com/1121citrus/shared-github-workflows/compare/v1.2.0...v1.2.1
[1.2.0]: https://github.com/1121citrus/shared-github-workflows/compare/v1.1.0...v1.2.0
[1.1.0]: https://github.com/1121citrus/shared-github-workflows/compare/v1.0.2...v1.1.0
[1.0.2]: https://github.com/1121citrus/shared-github-workflows/compare/v1.0.1...v1.0.2
[1.0.1]: https://github.com/1121citrus/shared-github-workflows/compare/v1.0.0...v1.0.1
[1.0.0]: https://github.com/1121citrus/shared-github-workflows/releases/tag/v1.0.0
