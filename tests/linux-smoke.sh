#!/bin/sh
set -eu
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
app=${1:-"$root/target/debug/hdiff"}
scratch=$(mktemp -d)
cleanup() {
    if rm -rf -- "$scratch" 2>/dev/null; then
        return
    fi
    # The document portal can still be releasing its mount after the private bus exits.
    sleep 1
    rm -rf -- "$scratch"
}
trap cleanup EXIT
export GDK_BACKEND=x11 GSK_RENDERER=cairo GTK_A11Y=none G_DEBUG=fatal-criticals
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export XDG_RUNTIME_DIR="$scratch/runtime"
mkdir -m 700 "$XDG_RUNTIME_DIR"
flags=$("${PKG_CONFIG:-pkg-config}" --cflags --libs gtk4)
# pkg-config emits separate compiler arguments.
# shellcheck disable=SC2086
"${CC:-cc}" -Wall -Wextra -O2 -shared -fPIC "$root/tests/gtk-smoke-probe.c" $flags -o "$scratch/probe.so"
xvfb-run -a -s "-screen 0 1440x960x24" dbus-run-session -- \
    python3 "$root/tests/linux-smoke.py" "$app" "$scratch"
