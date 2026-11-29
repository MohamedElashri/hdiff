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
checksum=$(awk 'NR == 1 { print $1 }' "$scratch/asset.sha256")
export HDIFF_TEST_ASSET="$assets/$asset"
export HDIFF_TEST_CHECKSUM="$scratch/asset.sha256"
export HOME="$scratch/user home"
mkdir "$HOME"
unset HDIFF_INSTALL_PREFIX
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
test -L "$HOME/.local/bin/hdelta"
HDIFF_PRIVATE_RELEASE=1 sh "$root/install.sh"
printf '%064d\n' 0 > "$HDIFF_TEST_CHECKSUM"
if HDIFF_PRIVATE_RELEASE=0 sh "$root/install.sh" > "$scratch/bad-checksum.log" 2>&1; then
    printf 'Installer accepted an invalid checksum.\n' >&2
    exit 1
fi
grep -F 'Checksum mismatch.' "$scratch/bad-checksum.log"

bin="$HOME/.local/bin"
"$bin/hdelta" --help > "$scratch/help"
grep -E '^([[:space:]]*Usage: )?hdelta ' "$scratch/help" >/dev/null
case "$(uname -s)" in
    Darwin)
        "$bin/hdelta" --version
        app="$HOME/Applications/hdiff.app"
        codesign --verify --deep --strict "$app"
        ;;
    Linux)
        test "$(readlink "$bin/hdiff")" = "$HOME/.local/lib/hdiff/target/release/hdiff"
        test "$(readlink "$bin/hdelta")" = "$HOME/.local/lib/hdiff/linux/hdelta"
        "$bin/hdiff" --version | grep -F '(User-local installer)'
        user_install="$HOME/.local/lib/hdiff"
        test "$(cat "$user_install/target/release/hdiff-install-prefix")" = "$HOME/.local"
        version=$(sed -n '1p' "$user_install/target/release/hdiff-build-info")
        HDIFF_UPDATE_FROM="$version" sh "$user_install/install.sh" --archive "$HDIFF_TEST_ASSET" "$checksum"
        if HDIFF_UPDATE_FROM=0.0.0 sh "$user_install/install.sh" --archive "$HDIFF_TEST_ASSET" "$checksum" > "$scratch/stale-update.log" 2>&1; then
            printf 'Installer accepted an update for a different installed version.\n' >&2
            exit 1
        fi
        grep -F 'The installation has changed.' "$scratch/stale-update.log"
        "$bin/hdiff" --version | grep -F '(User-local installer)'
        "$bin/hdiff" --check
        test -f "$XDG_DATA_HOME/applications/dev.hdiff.shared-ui.desktop"
        ;;
esac
