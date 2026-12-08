# shellcheck shell=bash
# toolchain.sh — run ./build inside the citrus build toolchain image, then
# run the Docker Scout stages on the host.
#
# Copyright (C) 2026 James Hanlon [mailto:jim@hanlonsoftware.com]
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Sourced by the entry point on the host, before any check of the Bash
# version, so this file must run under Bash 3.2 (macOS /bin/bash): no
# associative arrays, no ${var^^}, and no "${array[@]}" of an empty array
# under nounset.
#
# The container reaches the host's Docker daemon through its socket, so
# every tool image still runs on the host. Bind-mount paths that the
# library passes to `docker run` are resolved by that daemon, so the
# repository and /tmp are mounted at the same paths inside the container.

# Remove the state directory of this build, if any. The EXIT trap calls
# this function, so the path is read when the trap fires and never
# becomes part of the trap's code.
# Args:
#   None
# Returns:
#   0
cb_toolchain_cleanup() {
    if [ -n "${_CB_TOOLCHAIN_STATE:-}" ]; then
        rm -rf -- "${_CB_TOOLCHAIN_STATE}"
    fi
    return 0
}

# Run the build's stages, except Docker Scout, in the toolchain image.
# Args:
#   $1 - repository path; $2 - state directory; $3 - image reference
#   $4... - ./build arguments
# Returns:
#   the container's exit status
cb_toolchain_container() {
    local repo="$1" state="$2" image="$3" common name
    shift 3
    local -a opts=(
        --rm --init
        --volume "$(cb_toolchain_socket):/var/run/docker.sock"
        --volume /tmp:/tmp
        --volume "${repo}:${repo}"
        --workdir "${repo}"
        --env CITRUS_BUILD_PHASE=container
        --env "CITRUS_BUILD_STATE=${state}"
    )

    # A linked worktree keeps its Git data outside the repository; mount
    # it too, so the dev version (dev-<commit>) resolves in the container.
    common=$(git -C "${repo}" rev-parse --path-format=absolute \
        --git-common-dir 2>/dev/null || true)
    case "${common}" in
        ""|"${repo}"/*) ;;
        *) opts+=(--volume "${common}:${common}:ro") ;;
    esac

    # Pass every BUILD_* setting through; the library reads them.
    for name in $(env | sed -n 's/^\(BUILD_[A-Za-z0-9_]*\)=.*/\1/p'); do
        opts+=(--env "${name}")
    done
    # A GitHub token for the Dependabot check, by name only, so its value
    # never appears on a command line.
    for name in GH_TOKEN GITHUB_TOKEN; do
        if [ -n "$(printenv "${name}")" ]; then
            opts+=(--env "${name}")
        fi
    done

    docker run "${opts[@]}" "${image}" bash ./build "$@"
}

# Build the toolchain image unless the daemon already has it.
# Args:
#   $1 - image reference; $2 - path of toolchain.Dockerfile
# Returns:
#   0 when the image is present; the docker build status otherwise
cb_toolchain_ensure() {
    docker image inspect "$1" >/dev/null 2>&1 && return 0
    echo "==> Toolchain: building $1 (once per toolchain version)" >&2
    docker build --quiet --tag "$1" - < "$2" >/dev/null
}

# The local tag of the toolchain image: a hash of its Dockerfile, so a
# changed Dockerfile is a new image and an unchanged one is reused.
# Args:
#   $1 - path of toolchain.Dockerfile
# Returns:
#   0 and writes the image reference to stdout
cb_toolchain_image() {
    local sum
    if command -v sha256sum >/dev/null 2>&1; then
        sum=$(sha256sum "$1")
    else
        sum=$(shasum -a 256 "$1")
    fi
    printf 'localhost/citrus-build/toolchain:%s\n' \
        "$(printf '%s' "${sum}" | cut -c 1-12)"
}

# The entry point's host side: the container phase, then Scout.
# Args:
#   $1 - repository path; $2... - ./build arguments
# Returns:
#   the first non-zero status of the two phases, else 0
cb_toolchain_main() {
    local repo="$1" lib state image status=0 scout_status=0 version reference
    shift
    lib="${repo}/lib/citrus-build"
    image=$(cb_toolchain_image "${lib}/toolchain.Dockerfile")
    cb_toolchain_ensure "${image}" "${lib}/toolchain.Dockerfile" || return $?

    # The state directory is under /tmp, which the container shares.
    state=$(mktemp -d /tmp/citrus-build-XXXXXX)
    _CB_TOOLCHAIN_STATE="${state}"
    trap cb_toolchain_cleanup EXIT

    cb_toolchain_container "${repo}" "${state}" "${image}" "$@" || status=$?

    # The container phase writes state/built after Stage 2 when a Scout
    # stage applies; without it there is no image, or nothing to scan.
    if [[ -f "${state}/built" ]]; then
        version=$(sed -n 's/^VERSION=//p' "${state}/built")
        reference="$(sed -n 's/^IMAGE=//p' "${state}/built"):${version}"
        cb_toolchain_scout "${repo}" "${version}" "${status}" "$@" \
            || scout_status=$?
        # A skipped Scout prints no result line; give the build one.
        if [[ ${scout_status} -eq 3 ]]; then
            scout_status=0
            if [[ ${status} -eq 0 ]]; then
                printf '\nDone: %s\n' "${reference}" >&2
            else
                printf '\nFAILED: %s — the container stages failed (status %s;' \
                    "${reference}" "${status}" >&2
                printf ' see above)\n' >&2
            fi
        fi
    fi
    [[ ${status} -ne 0 ]] && return "${status}"
    return "${scout_status}"
}

# Print a Bash of version 4.4 or later: this one, or the first on PATH.
# Args:
#   None
# Returns:
#   0 and writes its path to stdout; 1 when there is none
cb_toolchain_modern_bash() {
    local candidate
    for candidate in "${BASH}" $(type -ap bash 2>/dev/null); do
        # shellcheck disable=SC2016  # Expands in the candidate shell.
        "${candidate}" -c '(( BASH_VERSINFO[0] > 4 || (BASH_VERSINFO[0] == 4
            && BASH_VERSINFO[1] >= 4) ))' 2>/dev/null || continue
        printf '%s\n' "${candidate}"
        return 0
    done
    return 1
}

# Run the Scout stages on the host, with the build's own arguments. Scout
# is optional: without its CLI plugin, or without a Bash 4.4 for the
# library, the stages are reported as skipped.
# Args:
#   $1 - repository path; $2 - the version the container built
#   $3 - the container's exit status; $4... - ./build arguments
# Returns:
#   3 when skipped; otherwise the Scout phase's exit status
cb_toolchain_scout() {
    local repo="$1" version="$2" container_status="$3" bash
    shift 3
    echo "" >&2
    if ! docker scout version >/dev/null 2>&1; then
        echo "==> Docker Scout: skipped; the Docker Scout CLI plugin is not" \
             "installed on this host" >&2
        return 3
    fi
    if ! bash=$(cb_toolchain_modern_bash); then
        echo "==> Docker Scout: skipped; it needs Bash 4.4 or later on the" \
             "host (found ${BASH_VERSION})" >&2
        return 3
    fi
    echo "==> Docker Scout, on the host" >&2
    CITRUS_BUILD_PHASE=scout BUILD_VERSION="${version}" \
        CITRUS_BUILD_CONTAINER_STATUS="${container_status}" \
        "${bash}" "${repo}/build" "$@"
}

# Print the host path of the Docker daemon's socket.
# Args:
#   None
# Returns:
#   0 and writes the path to stdout
cb_toolchain_socket() {
    case "${DOCKER_HOST:-}" in
        unix://*) printf '%s\n' "${DOCKER_HOST#unix://}" ;;
        *) printf '/var/run/docker.sock\n' ;;
    esac
}
