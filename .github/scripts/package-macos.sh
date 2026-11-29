#!/bin/bash
set -euo pipefail

dist=${1:?Pass the output directory}
version=${2:?Pass the release version}
mkdir -p "$dist"
dist=$(cd "$dist" && pwd)
app=target/macos/hdiff.app
scratch=$(mktemp -d)
mount="$scratch/mount"
mounted=no
cleanup() {
    if [[ "$mounted" == yes ]]; then
        hdiutil detach "$mount" || return 1
    fi
    rm -rf "$scratch"
}
trap cleanup EXIT

mkdir "$scratch/volume" "$mount"
ditto "$app" "$scratch/volume/hdiff.app"
ln -s /Applications "$scratch/volume/Applications"
hdiutil create -ov -volname "hdiff $version" -fs HFS+ -format UDZO \
    -srcfolder "$scratch/volume" "$dist/hdiff-macos-arm64.dmg"
ditto -c -k --keepParent "$app" "$dist/hdiff-macos-arm64.zip"

hdiutil verify "$dist/hdiff-macos-arm64.dmg"
hdiutil attach "$dist/hdiff-macos-arm64.dmg" -readonly -nobrowse -mountpoint "$mount"
mounted=yes
[[ "$(readlink "$mount/Applications")" == /Applications ]]
codesign --verify --deep --strict "$mount/hdiff.app"
[[ "$("$mount/hdiff.app/Contents/MacOS/hdelta" --version)" == "hdelta $version" ]]
hdiutil detach "$mount"
mounted=no

cd "$dist"
for asset in hdiff-macos-arm64.{dmg,zip}; do
    shasum -a 256 "$asset" > "$asset.sha256"
done
