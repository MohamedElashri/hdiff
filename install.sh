#!/bin/sh
set -eu

fail() {
    printf 'hdiff installer: %s\n' "$*" >&2
    exit 1
}

download() {
    curl --fail --silent --show-error --location --retry 2 \
        --proto '=https' --proto-redir '=https' --output "$2" "$1"
}

check_link() {
    if [ -e "$1" ] || [ -L "$1" ]; then
        [ -L "$1" ] && [ "$(readlink "$1")" = "$2" ] || fail "Already exists: $1"
    fi
}

cleanup() {
    if [ -n "$stage" ]; then
        if [ -e "$stage/previous" ] && [ ! -e "$destination" ]; then
            if ! mv "$stage/previous" "$destination"; then
                printf 'Previous installation is at %s\n' "$stage/previous" >&2
                stage=
            fi
        fi
        if [ -n "$stage" ]; then rm -rf "$stage"; fi
    fi
    if [ ! -x "$cli" ]; then
        if [ "$linked_cli" = yes ]; then rm -f "$bins/hdelta"; fi
        if [ "$linked_app" = yes ]; then rm -f "$bins/hdiff"; fi
    fi
    if [ -n "$lock" ]; then rmdir "$lock"; fi
    rm -rf "$scratch"
}

main() {
    [ "$(id -u)" -ne 0 ] || fail 'Run this installer from your regular user account.'
    archive_source=
    if [ "$#" -ne 0 ]; then
        [ "$#" -eq 3 ] && [ "$1" = --archive ] || fail 'Usage: install.sh [--archive PATH SHA256]'
        case "$2" in /*) ;; *) fail 'The update archive path must be absolute.' ;; esac
        archive_source=$2
        expected=$3
    fi
    prefix=${HDIFF_INSTALL_PREFIX:-"$HOME/.local"}
    case "$prefix" in /*) ;; *) fail 'HDIFF_INSTALL_PREFIX must be an absolute path.' ;; esac
    bins="$prefix/bin"
    platform=$(uname -s)
    architecture=$(uname -m)
    case "$platform/$architecture" in
        Darwin/arm64)
            asset=hdiff-macos-arm64.zip
            app_parent="$HOME/Applications"
            if [ -n "${HDIFF_INSTALL_PREFIX:-}" ]; then app_parent="$prefix/Applications"; fi
            destination="$app_parent/hdiff.app"
            cli="$destination/Contents/MacOS/hdelta"
            ;;
        Linux/x86_64)
            asset=hdiff-linux-x86_64.tar.gz
            app_parent="$prefix/lib"
            destination="$app_parent/hdiff"
            cli="$destination/linux/hdelta"
            app="$destination/target/release/hdiff"
            command -v python3 >/dev/null || fail 'Install Python 3 to use the CLI and desktop launcher.'
            ;;
        *) fail "Unsupported platform $platform/$architecture. The release supports macOS arm64 and Linux x86_64." ;;
    esac

    check_link "$bins/hdelta" "$cli"
    if [ "$platform" = Linux ]; then check_link "$bins/hdiff" "$app"; fi
    if [ -e "$destination" ] || [ -L "$destination" ]; then
        if [ -L "$destination" ] || [ ! -x "$cli" ]; then
            fail "Unexpected installation at $destination"
        fi
    fi

    scratch=$(mktemp -d)
    lock=
    stage=
    linked_cli=no
    linked_app=no
    trap cleanup 0
    trap 'exit 1' HUP INT TERM

    if [ -n "$archive_source" ]; then
        cp "$archive_source" "$scratch/$asset" || fail 'Could not read the update archive.'
    else
        printf 'Downloading %s\n' "$asset"
        if [ "${HDIFF_PRIVATE_RELEASE:-0}" = 1 ]; then
            command -v gh >/dev/null || fail 'Install and sign in to GitHub CLI to download a private release.'
            gh release download --repo github.com/MohamedElashri/hdiff --dir "$scratch" \
                --pattern "$asset" --pattern "$asset.sha256" ||
                fail 'Could not download the latest private release. Check your GitHub CLI access.'
        else
            release=https://github.com/MohamedElashri/hdiff/releases/latest/download
            if ! download "$release/$asset" "$scratch/$asset" ||
                ! download "$release/$asset.sha256" "$scratch/$asset.sha256"; then
                fail 'Could not download the latest release and its checksum.'
            fi
        fi
        expected=$(awk 'NR == 1 { print $1 }' "$scratch/$asset.sha256")
    fi
    case "$platform" in
        Darwin) digest=$(shasum -a 256 "$scratch/$asset") ;;
        Linux) digest=$(sha256sum "$scratch/$asset") ;;
    esac
    [ -n "$expected" ] && [ "${digest%% *}" = "$expected" ] || fail 'Checksum mismatch.'

    mkdir -p "$app_parent" "$bins"
    lock_path="$app_parent/.hdiff-install.lock"
    mkdir "$lock_path" || fail "Another installation is using $lock_path"
    lock=$lock_path
    if [ -n "$archive_source" ] && [ -n "${HDIFF_UPDATE_FROM:-}" ]; then
        current_info="$destination/target/release/hdiff-build-info"
        if [ ! -f "$current_info" ] || ! IFS= read -r installed_version < "$current_info" ||
            [ "$installed_version" != "$HDIFF_UPDATE_FROM" ]; then
            fail 'The installation has changed. Reopen hdiff and check for updates again.'
        fi
    fi
    stage=$(mktemp -d "$app_parent/.hdiff-install.XXXXXX")
    case "$platform" in
        Darwin)
            ditto -x -k "$scratch/$asset" "$stage"
            payload="$stage/hdiff.app"
            [ -x "$payload/Contents/MacOS/hdiff" ] && [ -x "$payload/Contents/MacOS/hdelta" ] ||
                fail 'The archive does not contain the macOS app and CLI.'
            codesign --verify --deep --strict "$payload"
            ;;
        Linux)
            mkdir "$stage/hdiff"
            payload="$stage/hdiff"
            tar -xzf "$scratch/$asset" -C "$payload"
            [ -x "$payload/target/release/hdiff" ] && [ -x "$payload/linux/hdelta" ] ||
                fail 'The archive does not contain the Linux app and CLI.'
            build_info="$payload/target/release/hdiff-build-info"
            if [ -f "$build_info" ]; then
                IFS= read -r version < "$build_info"
                printf '%s\ninstaller\n' "$version" > "$build_info"
                printf '%s' "$prefix" > "$payload/target/release/hdiff-install-prefix"
            fi
            ;;
    esac

    # The stable command links also work for subsequent upgrades.
    if [ ! -L "$bins/hdelta" ]; then
        ln -s "$cli" "$bins/hdelta"
        linked_cli=yes
    fi
    if [ "$platform" = Linux ] && [ ! -L "$bins/hdiff" ]; then
        ln -s "$app" "$bins/hdiff"
        linked_app=yes
    fi
    if [ -d "$destination" ]; then mv "$destination" "$stage/previous"; fi
    mv "$payload" "$destination"

    if [ "$platform" = Linux ]; then
        if ! "$cli" install-desktop >/dev/null; then
            printf 'The CLI is installed. Run hdelta install-desktop to retry adding the desktop launcher.\n' >&2
        fi
    fi
    printf 'Installed hdiff at %s\n' "$destination"
    case ":$PATH:" in
        *":$bins:"*) ;;
        *) printf 'Add %s to PATH to use the command-line tools.\n' "$bins" ;;
    esac
}

main "$@"
