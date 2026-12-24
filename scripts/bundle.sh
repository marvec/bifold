#!/bin/bash
# Build Bifold.app (release by default; pass "debug" for a debug build).
# "test" builds build/BifoldTest.app (debug, its own bundle id, settings and privacy permissions) for automated checks,
# so it never touches the real app or its saved state.
set -euo pipefail
cd "$(dirname "$0")/.."
CONF="${1:-release}"
NAME="Bifold"; BID="cz.vecera.bifold"
if [ "$CONF" = "test" ]; then CONF="debug"; NAME="BifoldTest"; BID="cz.vecera.bifold.test"; fi
swift build -c "$CONF"
BIN="$(swift build -c "$CONF" --show-bin-path)/Bifold"
APP="build/$NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/$NAME"
# app icon: .icns for Finder; both PNG masters so the running app's Dock icon follows its light/dark theme
cp Resources/AppIcon.icns Resources/Icon/Bifold-Light.png Resources/Icon/Bifold-Dark.png "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundleDisplayName</key><string>$NAME</string>
  <key>CFBundleIdentifier</key><string>$BID</string>
  <key>CFBundleExecutable</key><string>$NAME</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST
codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true
echo "Built $APP"
