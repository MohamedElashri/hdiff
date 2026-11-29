#!/usr/bin/env bash
set -euo pipefail

macos_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
app_dir="$(dirname "$macos_dir")"
target_dir="$app_dir/target"
cargo="${CARGO:-cargo}"
rust_dir="$target_dir/macos-rust"
rust_lock="$target_dir/.rust-build.lock"

# The standalone Rust cache can build alongside the native cache.
if [[ "${1:-}" == cargo ]]; then
    shift
    mkdir -p "$target_dir"
    exec /usr/bin/lockf -k "$rust_lock" "$cargo" "$@"
fi

# Serialize builds and cleanup so a linker cannot lose its archive during use.
if [[ "${1:-}" != --locked ]]; then
    mkdir -p "$target_dir"
    exec /usr/bin/lockf -k "$target_dir/.macos-build.lock" /bin/bash "$macos_dir/build.sh" --locked "$@"
fi
shift

profile="${1:-release}"
action="build"
if [[ "$profile" == clean ]]; then
    /usr/bin/lockf -k "$rust_lock" /bin/rm -rf -- "$target_dir/debug" "$target_dir/release"
    for cache in macos-rust macos-link macos-extensions swift-macos swift-module-cache swiftpm-cache shared-swift-tests; do
        rm -rf -- "${target_dir:?}/$cache"
    done
    exit
fi
if [[ "$profile" == test ]]; then
    profile=debug
    action="test"
fi
cargo_args=(--manifest-path "$app_dir/Cargo.toml" --locked --lib
    --no-default-features --features bridge --target-dir "$rust_dir")
case "$profile" in
    release) cargo_args+=(--release); swift_configuration=Release ;;
    debug) swift_configuration=Debug ;;
    *) printf 'Usage: %s [debug|release|test|clean]\n' "$0" >&2; exit 2 ;;
esac

identity="${HDIFF_CODESIGN_IDENTITY:--}"
if [[ "$action" == build && -n "${HDIFF_APP_GROUP:-}" && "$identity" == - ]]; then
    printf '%s\n' 'HDIFF_APP_GROUP requires HDIFF_CODESIGN_IDENTITY for a signed extension build.' >&2
    exit 2
fi

MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-14.0}" \
    "$cargo" build "${cargo_args[@]}"

archive="$rust_dir/$profile/libhdiff.a"
digest="$(shasum -a 256 "$archive" | cut -d ' ' -f 1)"
link_dir="$target_dir/macos-link/$profile/$digest"
swift_dir="$target_dir/swift-macos"
module_cache="$target_dir/swift-module-cache"
mkdir -p "$link_dir" "$module_cache"
if [[ ! -e "$link_dir/libhdiff.a" ]]; then
    ln "$archive" "$link_dir/libhdiff.a"
fi

minimum_file="$link_dir/deployment-target"
if [[ ! -s "$minimum_file" ]]; then
    # The linked Rust standard library can have a higher deployment floor than SwiftUI.
    minimum="$(/usr/bin/otool -l "$archive" | awk '
    BEGIN { best = 14000000; version = "14.0" }
    $1 == "minos" || $1 == "version" && previous == "cmd LC_VERSION_MIN_MACOSX" {
        split($2, p, ".")
        weight = p[1] * 1000000 + p[2] * 1000 + p[3]
        if (weight > best) { best = weight; version = $2 }
    }
    $1 == "cmd" { previous = $1 " " $2 }
    END { print version }
')"
    printf '%s\n' "$minimum" > "$minimum_file"
fi
minimum="$(<"$minimum_file")"

prune_link_archives() {
    for stale in "$target_dir/macos-link/$profile/"*; do
        if [[ "${stale##*/}" =~ ^[0-9a-f]{64}$ && ! -L "$stale" && "$stale" != "$link_dir" && -f "$stale/libhdiff.a" ]]; then
            rm -f -- "$stale/libhdiff.a" "$stale/deployment-target"
            rmdir "$stale" 2>/dev/null || true
        fi
    done
}

export CLANG_MODULE_CACHE_PATH="$module_cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$module_cache"
swift_args=(--package-path "$macos_dir" --scratch-path "$swift_dir"
    --cache-path "$target_dir/swiftpm-cache" --disable-sandbox
    --configuration "$profile" -Xlinker "-L$link_dir")
if [[ "$profile" == release ]]; then
    swift_args+=(-debug-info-format none)
else
    testing_plugins="$(dirname "$(xcrun --find swiftc)")/../lib/swift/host/plugins/testing"
    if [[ -d "$testing_plugins" ]]; then
        swift_args+=(-Xswiftc -plugin-path -Xswiftc "$testing_plugins")
    fi
fi
if [[ "$action" == test ]]; then
    swift test "${swift_args[@]}" --disable-xctest --enable-swift-testing
    prune_link_archives
    exit
fi

hash_files() {
    local file
    if IFS= read -r file; then
        local files=("$file")
        while IFS= read -r file; do files+=("$file"); done
        shasum -a 256 "${files[@]}"
    fi
}

digest_stream() {
    shasum -a 256 | cut -d ' ' -f 1
}

swift_products="$swift_dir/$profile"
swift_module="$swift_dir/out/Intermediates.noindex/HDiffMac.build/$swift_configuration/HDiffMac-p.build"
swift_stamp="$swift_dir/$profile.hdiff-build"

swift_products_digest() {
    {
        for product in HDiffMac hdelta HDiffCompanion; do
            [[ -x "$swift_products/$product" ]] || exit 1
            shasum -a 256 "$swift_products/$product" || exit
        done
        if [[ -d "$swift_module" ]]; then
            find "$swift_module" -type f -name '*.swiftconstvalues' -print | LC_ALL=C sort | hash_files || exit
        fi
    } | digest_stream
}

# This package only uses local targets. Let SwiftPM handle dependency resolution
# if a dependency lockfile or a local configuration is added later.
swift_input=
if [[ ! -e "$macos_dir/Package.resolved" && ! -d "$macos_dir/.swiftpm/configuration" ]]; then
    swift_input="$(
        {
            printf '%s\0' "$macos_dir" "$digest" "${swift_args[@]}"
            printf '%s\0' "$PATH" "${DEVELOPER_DIR:-}" "${TOOLCHAINS:-}" "${SDKROOT:-}" \
                "${MACOSX_DEPLOYMENT_TARGET:-}" "${SWIFT_EXEC:-}" "${SWIFT_EXEC_MANIFEST:-}" \
                "${SWIFTPM_CUSTOM_BIN_DIR:-}" "${CC:-}" "${CXX:-}" "${CFLAGS:-}" "${LDFLAGS:-}"
            swift --version 2>&1 || exit
            xcrun --sdk macosx --show-sdk-path || exit
            xcrun --sdk macosx --show-sdk-build-version || exit
            shasum -a 256 "$macos_dir/Package.swift" "$app_dir/shared-swift/Package.swift" "$app_dir/include/hdiff_core.h" || exit
            find "$macos_dir/Sources" "$app_dir/shared-swift/Sources" -type f -print | LC_ALL=C sort | hash_files || exit
        } | digest_stream
    )"
fi

if [[ -n "$swift_input" && -f "$swift_stamp" ]] &&
    products_digest="$(swift_products_digest)" &&
    [[ "$(<"$swift_stamp")" == "$swift_input $products_digest" ]]; then
    printf 'Reusing Swift %s build\n' "$profile"
else
    swift build "${swift_args[@]}"
    if [[ -n "$swift_input" ]]; then
        products_digest="$(swift_products_digest)"
        printf '%s %s\n' "$swift_input" "$products_digest" > "$swift_stamp"
    fi
fi
prune_link_archives

product_dir="$target_dir/macos"
mkdir -p "$product_dir"
published="$product_dir/hdiff.app"
package_stamp="$product_dir/.local-package"
staging="$(mktemp -d "$product_dir/.package.XXXXXX")"
previous="$staging/previous.app"
cleanup_package() {
    if [[ ! -e "$published" && ! -L "$published" && ( -e "$previous" || -L "$previous" ) ]]; then
        if ! mv -- "$previous" "$published"; then
            printf 'Previous app is available at %s\n' "$previous" >&2
            return
        fi
    fi
    rm -rf -- "$staging"
}
trap cleanup_package EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

bundle="$staging/hdiff.app"
mkdir -p "$bundle/Contents/MacOS"
install -m 755 "$swift_products/HDiffMac" "$bundle/Contents/MacOS/hdiff"
install -m 755 "$swift_products/hdelta" "$bundle/Contents/MacOS/hdelta"
ln -s hdelta "$bundle/Contents/MacOS/hdiffctl"
install -m 644 "$macos_dir/Info.plist" "$bundle/Contents/Info.plist"
if [[ -n "${HDIFF_UPDATE_FEED_URL:-}" ]]; then
    /usr/bin/plutil -insert HDiffUpdateFeedURL -string "$HDIFF_UPDATE_FEED_URL" "$bundle/Contents/Info.plist"
fi
if [[ -n "${HDIFF_RELEASE_VERSION:-}" ]]; then
    /usr/bin/plutil -replace CFBundleShortVersionString -string "$HDIFF_RELEASE_VERSION" "$bundle/Contents/Info.plist"
fi
if [[ -n "${HDIFF_RELEASE_BUILD:-}" ]]; then
    /usr/bin/plutil -replace CFBundleVersion -string "$HDIFF_RELEASE_BUILD" "$bundle/Contents/Info.plist"
fi
mkdir -p "$bundle/Contents/Resources"
install -m 644 "$app_dir/assets/hdiff.icns" "$bundle/Contents/Resources/hdiff.icns"
install -m 644 "$app_dir/LICENCE.md" "$bundle/Contents/Resources/LICENCE.md"
install -m 644 "$macos_dir/hdiff.sdef" "$bundle/Contents/Resources/hdiff.sdef"
companion="$bundle/Contents/Library/LoginItems/hdiff Companion.app"
mkdir -p "$companion/Contents/MacOS"
install -m 755 "$swift_products/HDiffCompanion" "$companion/Contents/MacOS/HDiffCompanion"
install -m 644 "$macos_dir/CompanionInfo.plist" "$companion/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :LSMinimumSystemVersion $minimum" "$bundle/Contents/Info.plist"

signature_hash() {
    /usr/bin/codesign --display --verbose=4 "$1" 2>&1 | awk -F= '$1 == "CDHash" { print $2 }'
}

input_digest=
if [[ "$identity" == - && -n "$swift_input" ]]; then
    # App Intents extraction can vary between runs. Key the package on its inputs.
    input_digest="$(
        {
            printf '%s\0' "$swift_input" "$products_digest"
            shasum -a 256 "$macos_dir/build-shortcuts.sh" || exit
            "$macos_dir/build-shortcuts.sh" --fingerprint "$swift_module" || exit
            cd -- "$bundle" && find . -type f -print | LC_ALL=C sort | hash_files || exit
        } | digest_stream
    )"
    if [[ -f "$package_stamp" && -x "$published/Contents/MacOS/hdiff" &&
          -x "$published/Contents/MacOS/hdelta" &&
          -L "$published/Contents/MacOS/hdiffctl" &&
          -x "$published/Contents/Library/LoginItems/hdiff Companion.app/Contents/MacOS/HDiffCompanion" ]] &&
        current_hash="$(signature_hash "$published")" && [[ -n "$current_hash" ]] &&
        [[ "$(<"$package_stamp")" == "$input_digest $current_hash" ]] &&
        /usr/bin/codesign --verify --deep --strict "$published"; then
        printf 'Reusing verified app at %s\n' "$published"
        exit
    fi
fi

"$macos_dir/build-shortcuts.sh" "$swift_module" "$bundle/Contents/Resources" "$minimum"
signing=(--force --sign "$identity")
if [[ "$identity" != - ]]; then
    signing+=(--options runtime --timestamp)
fi
host_signing=("${signing[@]}")
if [[ -n "${HDIFF_APP_GROUP:-}" ]]; then
    extension_cache="$target_dir/macos-extensions"
    "$macos_dir/build-extensions.sh" "$bundle/Contents/PlugIns" "$HDIFF_APP_GROUP" "$identity" \
        "$minimum" "$extension_cache"
    /usr/libexec/PlistBuddy -c "Add :HDiffAppGroup string $HDIFF_APP_GROUP" "$bundle/Contents/Info.plist"
    host_entitlements="$extension_cache/hdiff-host.entitlements"
    /usr/bin/plutil -create xml1 "$host_entitlements"
    /usr/libexec/PlistBuddy -c 'Add :com.apple.security.application-groups array' \
        -c "Add :com.apple.security.application-groups:0 string $HDIFF_APP_GROUP" "$host_entitlements"
    host_signing+=(--entitlements "$host_entitlements")
fi
/usr/bin/codesign "${signing[@]}" "$bundle/Contents/MacOS/hdelta"
/usr/bin/codesign "${signing[@]}" "$companion"
/usr/bin/codesign "${host_signing[@]}" "$bundle"
/usr/bin/codesign --verify --deep --strict "$bundle"
if [[ -n "$input_digest" ]]; then
    printf '%s %s\n' "$input_digest" "$(signature_hash "$bundle")" > "$staging/local-package"
fi

if [[ -e "$published" || -L "$published" ]]; then
    mv -- "$published" "$previous"
fi
mv -- "$bundle" "$published"
if [[ -n "$input_digest" ]]; then
    mv -- "$staging/local-package" "$package_stamp"
else
    rm -f -- "$package_stamp"
fi
printf '%s\n' "$published"
