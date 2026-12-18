#!/usr/bin/env bash
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "${DIR}"
swift build -c release
BIN="${DIR}/.build/release/MacSnip"
APP="${DIR}/build/Mac Snip.app"
rm -rf "${APP}"
mkdir -p "${APP}/Contents/MacOS" "${APP}/Contents/Resources"
cp "${BIN}" "${APP}/Contents/MacOS/MacSnip"
chmod +x "${APP}/Contents/MacOS/MacSnip"
cp "${DIR}/Resources/AppIcon.icns" "${APP}/Contents/Resources/AppIcon.icns"
cat > "${APP}/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>MacSnip</string>
    <key>CFBundleIdentifier</key>
    <string>com.macostools.MacSnip</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Mac Snip</string>
    <key>CFBundleDisplayName</key>
    <string>Mac Snip</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSSupportsAutomaticGraphicsSwitching</key>
    <true/>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>NSScreenCaptureUsageDescription</key><string>Mac Snip captures screenshots of your displays and windows.</string>
</dict>
</plist>
PLIST
codesign --force --deep --sign - "${APP}"
codesign --verify --deep --strict "${APP}"
echo "Packaged: ${APP}"
