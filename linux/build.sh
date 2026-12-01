#!/bin/sh
set -eu

profile=${1:-release}
case "$profile" in
    debug|release) action=build ;;
    test) action=test; profile=debug ;;
    *) printf 'Unknown build profile %s\n' "$profile" >&2; exit 2 ;;
esac

linux_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
root=$(dirname "$linux_dir")
cargo=${CARGO:-cargo}
swift=${HDIFF_SWIFT:-swift}
target_dir=${HDIFF_TARGET_DIR:-"$root/target"}
rust_dir="$target_dir/linux-core"
swift_dir="$target_dir/linux-swift"

# Include the engine's fingerprint in the link flags so SwiftPM relinks
# after a Rust-only change.
"$cargo" build --manifest-path "$root/Cargo.toml" --target-dir "$rust_dir" \
    --locked --release --no-default-features --features bridge --lib
fingerprint=$(sha256sum "$rust_dir/release/libhdiff.a" | cut -c1-16)
# Use SwiftCrossUI's metadata hook so it doesn't scan the executable at startup.
# hdiff ships its version in hdiff-build-info and has no Swift Bundler metadata.
set -- --package-path "$linux_dir" --scratch-path "$swift_dir" --configuration "$profile" \
    --only-use-versions-from-resolved-file \
    -Xswiftc -DSWIFT_BUNDLER_METADATA \
    -Xlinker "-L$rust_dir/release" -Xlinker --defsym -Xlinker "hdiff_core_build=0x$fingerprint"
if [ "${HDIFF_STATIC_SWIFT:-0}" = 1 ]; then
    set -- "$@" --static-swift-stdlib
fi
if [ "$action" = test ]; then
    exec "$swift" test "$@"
fi
"$swift" build "$@" --product HDiffSharedUI
bin_dir=$("$swift" build "$@" --show-bin-path)
# Keep Poppler and its codecs in a separate process from SwiftPM's bundled codecs.
helper="$bin_dir/hdiff-pdf-preview"
temporary=$(mktemp "$bin_dir/hdiff-pdf-preview.XXXXXX")
trap 'rm -f "$temporary"' EXIT
# pkg-config emits the individual compiler flags for the system libraries.
flags=$("${PKG_CONFIG:-pkg-config}" --cflags --libs gio-2.0 cairo)
"${CC:-cc}" -O2 "$linux_dir/pdf-preview.c" $flags -ldl -lm -o "$temporary"
mv -f "$temporary" "$helper"
version=$(bash "$root/.github/scripts/release-version.sh" "$root/Cargo.toml")
printf '%s\nsource\n' "$version" > "$bin_dir/hdiff-build-info"
install -m 644 "$root/assets/hdiff.png" "$bin_dir/hdiff.png"
mkdir -p "$target_dir/$profile"
ln -sfn "$bin_dir/HDiffSharedUI" "$target_dir/$profile/hdiff"
