#!/bin/sh
set -eu

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
assets=$(CDPATH='' cd -- "${1:?Pass the directory containing the release assets}" && pwd)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT

case "$(uname -s)" in
    Darwin) asset=hdiff-macos-arm64.zip ;;
    Linux) asset=hdiff-linux-x86_64.tar.gz ;;
    *) exit 2 ;;
esac

mkdir "$scratch/tools"
cp "$assets/$asset.sha256" "$scratch/asset.sha256"
export HDIFF_TEST_ASSET="$assets/$asset"
export HDIFF_TEST_CHECKSUM="$scratch/asset.sha256"
export HDIFF_INSTALL_PREFIX="$scratch/install path"
export XDG_DATA_HOME="$scratch/data"
cat > "$scratch/tools/curl" <<'MOCK'
#!/bin/sh
set -eu
while [ "$1" != --output ]; do shift; done
asset=${HDIFF_TEST_ASSET##*/}
base=https://github.com/MohamedElashri/hdiff/releases/latest/download
case "$3" in
    "$base/$asset") cp "$HDIFF_TEST_ASSET" "$2" ;;
    "$base/$asset.sha256") cp "$HDIFF_TEST_CHECKSUM" "$2" ;;
    *) exit 2 ;;
esac
MOCK
cat > "$scratch/tools/gh" <<'MOCK'
#!/bin/sh
set -eu
asset=${HDIFF_TEST_ASSET##*/}
[ "$*" = "release download --repo github.com/MohamedElashri/hdiff --dir $6 --pattern $asset --pattern $asset.sha256" ]
cp "$HDIFF_TEST_ASSET" "$6/$asset"
cp "$HDIFF_TEST_CHECKSUM" "$6/$asset.sha256"
MOCK
chmod +x "$scratch/tools/curl" "$scratch/tools/gh"
export PATH="$scratch/tools:$PATH"

HDIFF_PRIVATE_RELEASE=0 sh "$root/install.sh"
HDIFF_PRIVATE_RELEASE=1 sh "$root/install.sh"
printf '%064d\n' 0 > "$HDIFF_TEST_CHECKSUM"
if HDIFF_PRIVATE_RELEASE=0 sh "$root/install.sh" > "$scratch/bad-checksum.log" 2>&1; then
    printf 'Installer accepted an invalid checksum.\n' >&2
    exit 1
fi
grep -F 'Checksum mismatch.' "$scratch/bad-checksum.log"

bin="$HDIFF_INSTALL_PREFIX/bin"
"$bin/hdelta" --help > "$scratch/help"
grep -E '^([[:space:]]*Usage: )?hdelta ' "$scratch/help" >/dev/null
case "$(uname -s)" in
    Darwin)
        "$bin/hdelta" --version
        app="$HDIFF_INSTALL_PREFIX/Applications/hdiff.app"
        "$app/Contents/MacOS/hdiffctl" --help > "$scratch/legacy-help"
        codesign --verify --deep --strict "$app"
        ;;
    Linux)
        "$bin/hdiff" --check
        "$HDIFF_INSTALL_PREFIX/lib/hdiff/linux/hdiffctl" --help > "$scratch/legacy-help"
        test -f "$XDG_DATA_HOME/applications/dev.hdiff.shared-ui.desktop"
        ;;
esac
cmp "$scratch/help" "$scratch/legacy-help"
