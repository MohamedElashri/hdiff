#!/usr/bin/env bash
set -euo pipefail

action=build
if [[ "${1:-}" == --fingerprint ]]; then
    action=fingerprint
    shift
fi
module_dir="$1"
sources="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/Sources/HDiffMac"

skip_metadata() {
    if [[ "$action" == build ]]; then
        printf '%s\n' "$1" >&2
    else
        printf '%s\n' "$1"
    fi
    exit
}

developer="${HDIFF_XCODE_DEVELOPER_DIR:-}"
if [[ -z "$developer" ]]; then
    for candidate in /Applications/Xcode.app /Applications/Xcode-*.app; do
        if [[ -x "$candidate/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/appintentsmetadataprocessor" ]]; then
            developer="$candidate/Contents/Developer"
            break
        fi
    done
fi
if [[ -z "$developer" ]]; then
    skip_metadata 'Xcode App Intents tools unavailable. The app bundle will omit Shortcuts metadata.'
fi

toolchain="$developer/Toolchains/XcodeDefault.xctoolchain"
processor="$toolchain/usr/bin/appintentsmetadataprocessor"
sdk="$(DEVELOPER_DIR="$developer" xcrun --sdk macosx --show-sdk-path)"
version="$(/usr/bin/plutil -extract ProductBuildVersion raw "$developer/../version.plist")"
if [[ ! -d "$module_dir" ]]; then
    skip_metadata 'SwiftPM did not emit App Intents metadata inputs. Shortcuts metadata was omitted.'
fi
if [[ "$action" == fingerprint ]]; then
    printf '%s\0' "$developer" "$sdk" "$version"
    shasum -a 256 "$processor"
    exit
fi

resources="$2"
minimum="$3"
input_dir="$(mktemp -d "$resources/../.shortcuts.XXXXXX")"
trap 'rm -rf -- "$input_dir"' EXIT
constants="$input_dir/const-values"
source_list="$input_dir/sources"

find "$sources" -name '*.swift' -type f -print | LC_ALL=C sort > "$source_list"
find "$module_dir" -name '*.swiftconstvalues' -type f -print | LC_ALL=C sort > "$constants"
if [[ ! -s "$constants" ]]; then
    printf '%s\n' 'Swift App Intents constant values are unavailable.' >&2
    exit 1
fi
arch="$(/usr/bin/lipo -archs "$resources/../MacOS/hdiff")"
"$processor" --output "$resources" --toolchain-dir "$toolchain" \
    --module-name HDiffMac --sdk-root "$sdk" --xcode-version "$version" \
    --platform-family macOS --deployment-target "$minimum" --target-triple "$arch-apple-macos$minimum" \
    --source-file-list "$source_list" --swift-const-vals-list "$constants" --no-app-shortcuts-localization
