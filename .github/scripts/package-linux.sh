#!/bin/bash
set -euo pipefail

dist=${1:?Pass the output directory}
version=${2:?Pass the release version}
mkdir -p "$dist"
dist=$(cd "$dist" && pwd)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT

stage="$scratch/package"
payload="$stage/usr/lib/hdiff"
desktop=dev.hdiff.shared-ui
mkdir -p "$stage/usr/bin" "$payload"/{target/release,assets,linux}
install -m 755 target/release/hdiff "$payload/target/release/hdiff"
install -m 755 "$(dirname "$(readlink -f target/release/hdiff)")/hdiff-pdf-preview" "$payload/target/release/"
install -m 644 assets/hdiff.png "$payload/target/release/"
install -m 755 linux/{hdelta,hdiff-open,companion,gnome-shortcut} "$payload/linux/"
cp -a linux/browser "$payload/linux/"
install -m 644 assets/hdiff.svg "$payload/assets/"
install -m 644 LICENCE.md "$payload/"
ln -s target/release/hdiff "$payload/hdiff"
ln -s linux/hdelta "$payload/hdelta"
ln -s ../lib/hdiff/target/release/hdiff "$stage/usr/bin/hdiff"
ln -s ../lib/hdiff/linux/hdelta "$stage/usr/bin/hdelta"
install -Dm644 "linux/packaging/$desktop.desktop" "$stage/usr/share/applications/$desktop.desktop"
install -Dm644 assets/hdiff.svg "$stage/usr/share/icons/hicolor/scalable/apps/$desktop.svg"
desktop-file-validate "$stage/usr/share/applications/$desktop.desktop"

for program in hdiff hdiff-pdf-preview; do
    dependencies=$(ldd "$payload/target/release/$program")
    printf '%s\n' "$dependencies"
    if grep -E 'not found|/hdiff-swift/|libswift' <<< "$dependencies"; then
        printf '%s has missing libraries or depends on the Swift toolchain.\n' "$program" >&2
        exit 1
    fi
    needed=$(readelf -d "$payload/target/release/$program")
    if grep -E 'NEEDED.*libcurl\.so' <<< "$needed"; then
        printf '%s links to a distribution-specific libcurl ABI.\n' "$program" >&2
        exit 1
    fi
done

stamp_installation() {
    printf '%s\n%s\n' "$version" "$1" > "$payload/target/release/hdiff-build-info"
}

stamp_installation portable
install -m 755 install.sh "$payload/"
tar -czf "$dist/hdiff-linux-x86_64.tar.gz" -C "$payload" .
rm "$payload/install.sh"

stamp_installation rpm
rpmbuild -bb --define "_topdir $scratch/rpm" --define "hdiff_stage $stage" \
    --define "hdiff_version $version" --define 'debug_package %{nil}' linux/packaging/hdiff.spec
cp "$scratch/rpm/RPMS/x86_64/hdiff-$version-"*.x86_64.rpm "$dist/hdiff-linux-x86_64.rpm"

appdir="$scratch/hdiff.AppDir"
mkdir "$appdir"
stamp_installation appimage
cp -a "$stage/usr" "$appdir/"
ln -s "usr/share/applications/$desktop.desktop" "$appdir/$desktop.desktop"
install -m 644 assets/hdiff.png "$appdir/$desktop.png"
ln -s "$desktop.png" "$appdir/.DirIcon"
cat > "$appdir/AppRun" <<'APPIMAGE'
#!/bin/sh
set -eu
appdir=$(dirname -- "$(readlink -f -- "$0")")
exec "$appdir/usr/bin/hdelta" "$@"
APPIMAGE
chmod 755 "$appdir/AppRun"

# Pin both executables so packaging cannot pick up a new continuous build.
fetch_appimage_tool() {
    local url=$1 file=$2 digest=$3
    curl --fail --silent --show-error --location --retry 3 --proto '=https' --proto-redir '=https' \
        --output "$scratch/$file" "$url"
    printf '%s  %s\n' "$digest" "$scratch/$file" | sha256sum --strict --check
}
fetch_appimage_tool https://github.com/AppImage/appimagetool/releases/download/1.9.1/appimagetool-x86_64.AppImage \
    appimagetool ed4ce84f0d9caff66f50bcca6ff6f35aae54ce8135408b3fa33abfc3cb384eb0
fetch_appimage_tool https://github.com/AppImage/type2-runtime/releases/download/20251108/runtime-x86_64 \
    runtime-x86_64 2fca8b443c92510f1483a883f60061ad09b46b978b2631c807cd873a47ec260d
chmod 755 "$scratch/appimagetool"
(cd "$scratch" && ./appimagetool --appimage-extract >/dev/null)
ARCH=x86_64 VERSION="$version" "$scratch/squashfs-root/AppRun" --runtime-file "$scratch/runtime-x86_64" \
    "$appdir" "$dist/hdiff-linux-x86_64.AppImage"

# Let dpkg derive ELF dependencies and enforce the documented GTK baseline.
mkdir -p "$scratch/deps/debian" "$stage/DEBIAN" "$stage/usr/share/doc/hdiff"
cat > "$scratch/deps/debian/control" <<'DEBIAN'
Source: hdiff
Maintainer: Mohamed Elashri <mail@elashri.com>

Package: hdiff
Architecture: amd64
Description: Desktop diff and merge
DEBIAN
depends=$(cd "$scratch/deps" && dpkg-shlibdeps -O -e"$payload/target/release/hdiff" \
    -e"$payload/target/release/hdiff-pdf-preview")
ln -s ../../../lib/hdiff/LICENCE.md "$stage/usr/share/doc/hdiff/copyright"
cat > "$stage/DEBIAN/control" <<DEBIAN
Package: hdiff
Version: $version
Architecture: amd64
Maintainer: Mohamed Elashri <mail@elashri.com>
Section: utils
Priority: optional
Homepage: https://github.com/MohamedElashri/hdiff
Depends: curl, python3, libgtk-4-1 (>= 4.14), ${depends#shlibs:Depends=}
Recommends: libpoppler-glib8t64, libheif1, libheif-plugin-libde265, libheif-plugin-aomdec, liblcms2-2
Description: Desktop diff and merge
 Compare text, images, folders, and Git changes, and resolve three-way merges.
DEBIAN
stamp_installation deb
dpkg-deb --root-owner-group --build "$stage" "$dist/hdiff-linux-x86_64.deb"

cd "$dist"
for asset in hdiff-linux-x86_64.{tar.gz,AppImage,deb,rpm}; do
    sha256sum "$asset" > "$asset.sha256"
done
