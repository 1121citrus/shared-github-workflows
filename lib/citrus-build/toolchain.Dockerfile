# toolchain.Dockerfile — the image ./build runs the citrus build library
# in, so a build does not depend on the host's Bash, coreutils, or grep.
#
# Copyright (C) 2026 James Hanlon [mailto:jim@hanlonsoftware.com]
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# ./build builds this image locally, tagged with a hash of this file, the
# first time it is needed. The scanners and linters are not in it: each
# still runs from its own pinned image, through the host's Docker daemon.
#
# The base image is pinned by digest and every package by version, so a
# change to the toolchain is a change to this file. When Alpine drops a
# pinned version, the image build fails and names the package: update
# the version here.

FROM alpine:3.25@sha256:69447917796609cfd4bc55d0e4989e311549510ca3c5ee4eb768e25dce5f78bc

RUN apk add --no-cache \
        bash=5.3.9-r2 \
        coreutils=9.11-r3 \
        docker-cli=29.10.1-r0 \
        docker-cli-buildx=0.39.1-r0 \
        findutils=4.11.0-r2 \
        gawk=5.3.2-r2 \
        git=2.56.1-r0 \
        grep=3.12-r0 \
        gzip=1.15-r0 \
        sed=4.10-r0 \
        tar=1.35-r5 \
    # The repository is mounted from the host and owned by another user;
    # git refuses to read such a repository unless it is marked safe.
    && git config --system --add safe.directory '*'

ENV CITRUS_BUILD_IN_TOOLCHAIN=1
