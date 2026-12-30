#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export MACOSX_DEPLOYMENT_TARGET=15.0
out=../../out/widgets
mkdir -p "$out"
clang -fobjc-arc -c ../mac.m -o "$out/mac.o"
swift=(swiftc -target "$(uname -m)-apple-macosx15.0" -O -Xlinker -dead_strip -import-objc-header Bridge.h Metrics.swift "$out/mac.o" -framework CoreAudio -framework AppKit)
if [[ ${1:-} == test ]]; then
    "${swift[@]}" Face.swift Tests.swift -o "$out/tests"
    exec "$out/tests"
fi
app="$out/Blood Trail Widgets.app"
ext="$app/Contents/PlugIns/Gauges.appex"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$ext/Contents/MacOS"
plist() {
    cat > "$1/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Blood Trail Widgets</string>
<key>CFBundleIdentifier</key><string>io.github.bloodtrail.widgets$2</string>
<key>CFBundleExecutable</key><string>$3</string>
<key>CFBundlePackageType</key><string>$4</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
$5
</dict></plist>
EOF
}
plist "$app" "" Desktop APPL '<key>LSUIElement</key><true/><key>CFBundleIconFile</key><string>BloodTrail</string>'
plist "$ext" .gauges Gauges 'XPC!' '<key>NSExtension</key><dict><key>NSExtensionPointIdentifier</key><string>com.apple.widgetkit-extension</string></dict>'
if [[ -f /Applications/BloodTrail.app/Contents/Resources/BloodTrail.icns ]]; then
    cp /Applications/BloodTrail.app/Contents/Resources/BloodTrail.icns "$app/Contents/Resources/"
fi
"${swift[@]}" Face.swift Desktop.swift -o "$app/Contents/MacOS/Desktop"
"${swift[@]}" -D GALLERY -application-extension Face.swift Gallery.swift -o "$ext/Contents/MacOS/Gauges"
codesign -fs "${SIGN_ID:--}" --entitlements Gallery.entitlements "$ext"
codesign -fs "${SIGN_ID:--}" "$app"
codesign --verify --deep --strict "$app"
if [[ ${1:-} == install ]]; then
    mkdir -p ~/Applications
    ditto "$app" "$HOME/Applications/Blood Trail Widgets.app"
    open "$HOME/Applications/Blood Trail Widgets.app"
fi
