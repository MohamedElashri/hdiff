#!/bin/bash
set -euo pipefail

swift_dir="$RUNNER_TEMP/hdiff-swift"
mkdir "$swift_dir"
curl --fail --silent --show-error --location --retry 3 \
    https://download.swift.org/swift-6.4.3-release/ubuntu2404/swift-6.4.3-RELEASE/swift-6.4.3-RELEASE-ubuntu24.04.tar.gz \
    | tar -xz --strip-components=1 -C "$swift_dir"
printf '%s\n' "$swift_dir/usr/bin" >> "$GITHUB_PATH"
