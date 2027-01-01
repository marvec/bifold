#!/bin/bash
# Build Bifold.app (release by default; pass "debug" for a debug build).
# "test" builds build/BifoldTest.app (debug, its own bundle id, settings and privacy permissions) for automated checks,
# so it never touches the real app or its saved state.
# UNIVERSAL=1 builds for both Apple silicon and Intel. The version comes from the VERSION file.
set -euo pipefail
cd "$(dirname "$0")/.."
CONF="${1:-release}"
NAME="Bifold"; BID="cz.vecera.bifold"
if [ "$CONF" = "test" ]; then CONF="debug"; NAME="BifoldTest"; BID="cz.vecera.bifold.test"; fi
VERSION="$(cat VERSION)"
BUILD="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
if [ "${UNIVERSAL:-0}" = 1 ]; then
  # one build per architecture, joined with lipo: SwiftPM's own universal build can't handle SwiftTerm's build plugin
  # (side by side, each in its own folder)
  BIN="$(mktemp -d)/Bifold"
  slice() {
    local opts=(-c "$CONF" --triple "$1-apple-macosx14.0" --scratch-path ".build/universal-$1")
    swift build "${opts[@]}" && cp "$(swift build "${opts[@]}" --show-bin-path)/Bifold" "$BIN-$1"
  }
  slice arm64 & ARM=$!
  slice x86_64 & INTEL=$!
  wait $ARM; wait $INTEL
  lipo -create "$BIN-arm64" "$BIN-x86_64" -output "$BIN"
else
  swift build -c "$CONF"
  BIN="$(swift build -c "$CONF" --show-bin-path)/Bifold"
fi
APP="build/$NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/$NAME"
# app icon: .icns for Finder; both PNG masters so the running app's Dock icon follows its light/dark theme
cp Resources/AppIcon.icns Resources/Icon/Bifold-Light.png Resources/Icon/Bifold-Dark.png "$APP/Contents/Resources/"
# the licences ask to be shipped with the program
cp LICENSE "$APP/Contents/Resources/LICENSE.txt"
cp "$(ls -d .build/checkouts/SwiftTerm .build/universal-arm64/checkouts/SwiftTerm 2>/dev/null | head -1)/LICENSE" "$APP/Contents/Resources/SwiftTerm-LICENSE.txt"
cp "$(ls -d .build/checkouts/swift-cmark .build/universal-arm64/checkouts/swift-cmark 2>/dev/null | head -1)/COPYING" "$APP/Contents/Resources/cmark-gfm-LICENSE.txt"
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
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
  <key>NSAppleEventsUsageDescription</key><string>A program running in Bifold's terminal wants to control another app.</string>
  <key>NSLocalNetworkUsageDescription</key><string>Bifold offers the file servers on your network in the list of volumes. Programs running in its terminal may use the network too.</string>
  <key>NSBonjourServices</key><array><string>_smb._tcp</string></array>
  <key>NSCameraUsageDescription</key><string>A program running in Bifold's terminal wants to use the camera.</string>
  <key>NSMicrophoneUsageDescription</key><string>A program running in Bifold's terminal wants to use the microphone.</string>
  <key>NSHumanReadableCopyright</key><string>© 2026 Martin Večeřa</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST
codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true
echo "Built $APP"
