#!/usr/bin/env bash
set -euo pipefail

macos_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
destination="$1"
group="$2"
identity="$3"
minimum="$4"
cache="$5"

if [[ ! "$group" =~ ^[A-Za-z0-9._-]+$ ]]; then
    printf '%s\n' 'Set HDIFF_APP_GROUP to an app group identifier.' >&2
    exit 2
fi

mkdir -p "$destination" "$cache"
arch="$(uname -m)"
sdk="$(xcrun --sdk macosx --show-sdk-path)"
entitlements="$cache/hdiff-extensions.entitlements"
cat > "$entitlements" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>com.apple.security.app-sandbox</key><true/>
    <key>com.apple.security.application-groups</key><array><string>$group</string></array>
</dict></plist>
PLIST

build_extension() {
    local name="$1"
    local executable="$2"
    local display="$3"
    local point="$4"
    local principal="$5"
    local source="$6"
    local bundle="$destination/$name.appex"
    local attributes=''
    if [[ "$name" == HDiffShare ]]; then
        attributes='<key>NSExtensionAttributes</key><dict><key>NSExtensionActivationRule</key><dict>
            <key>NSExtensionActivationSupportsFileWithMaxCount</key><integer>24</integer>
            <key>NSExtensionActivationSupportsImageWithMaxCount</key><integer>24</integer>
            <key>NSExtensionActivationSupportsWebURLWithMaxCount</key><integer>8</integer>
            <key>NSExtensionActivationSupportsText</key><true/>
        </dict></dict>'
    fi
    mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
    cat > "$bundle/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleIdentifier</key><string>org.hdiff.app.$name</string>
    <key>CFBundleExecutable</key><string>$executable</string>
    <key>CFBundleName</key><string>$display</string>
    <key>CFBundleDisplayName</key><string>$display</string>
    <key>CFBundlePackageType</key><string>XPC!</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>CFBundleShortVersionString</key><string>0.1.2</string>
    <key>LSMinimumSystemVersion</key><string>$minimum</string>
    <key>HDiffAppGroup</key><string>$group</string>
    <key>NSExtension</key><dict>
        <key>NSExtensionPointIdentifier</key><string>$point</string>
        <key>NSExtensionPrincipalClass</key><string>$principal</string>
        $attributes
    </dict>
</dict></plist>
PLIST
    swiftc -O -sdk "$sdk" -target "$arch-apple-macos$minimum" -module-cache-path "$cache/modules" \
        -parse-as-library -application-extension -module-name "$executable" \
        -Xlinker -e -Xlinker _NSExtensionMain \
        "$macos_dir/Sources/HDiffIntake/Intake.swift" "$macos_dir/Sources/HDiffIntake/SharedInbox.swift" "$source" \
        -o "$bundle/Contents/MacOS/$executable"
    if [[ "$name" == HDiffSafari ]]; then
        cp "$macos_dir/Extensions/Safari/Web/"* "$bundle/Contents/Resources/"
    fi
    /usr/bin/plutil -lint "$bundle/Contents/Info.plist"
    /usr/bin/codesign --force --options runtime --sign "$identity" --entitlements "$entitlements" "$bundle"
}

build_extension HDiffShare HDiffShare "Compare in hdiff" com.apple.share-services HDiffShareController \
    "$macos_dir/Extensions/Share/ShareController.swift"
build_extension HDiffSafari HDiffSafari "hdiff Capture" com.apple.Safari.web-extension HDiffSafariHandler \
    "$macos_dir/Extensions/Safari/SafariHandler.swift"
