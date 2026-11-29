#!/bin/bash
set -euo pipefail

if [[ "${GITHUB_REF_TYPE:-}" == tag ]]; then
    version=${GITHUB_REF_NAME#v}
else
    version=$(sed -n '/^\[package\]$/,/^\[/s/^version = "\([^"]*\)"$/\1/p' "${1:-Cargo.toml}")
fi
if [[ ! "$version" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] ||
   [[ "${GITHUB_REF_TYPE:-}" == tag && "$GITHUB_REF_NAME" != "v$version" ]]; then
    printf 'Expected a vMAJOR.MINOR.PATCH release tag or a numeric Cargo package version.\n' >&2
    exit 1
fi
printf '%s\n' "$version"
