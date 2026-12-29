#!/bin/bash
# Build dist/Bifold-<version>.dmg: universal, signed with Developer ID, notarized and stapled.
#   ./scripts/release.sh            the real thing
#   ./scripts/release.sh --dry-run  ad hoc signature, no notarization: only checks that everything else works
#
# Needed once:
#   1. a "Developer ID Application" certificate (Xcode > Settings > Accounts > Manage Certificates)
#   2. notarization credentials in the keychain, under the profile name "bifold-notary":
#      xcrun notarytool store-credentials bifold-notary --apple-id <Apple ID> --team-id <Team ID>
#      (asks for an app-specific password from account.apple.com)
# SIGN_IDENTITY and NOTARY_PROFILE override the certificate and the profile name, NOTARY_KEYCHAIN the keychain
# with the profile. GitHub Actions runs this script too, see .github/workflows.
set -euo pipefail
cd "$(dirname "$0")/.."
PROFILE="${NOTARY_PROFILE:-bifold-notary}"
NOTARY=(--keychain-profile "$PROFILE")
[ -n "${NOTARY_KEYCHAIN:-}" ] && NOTARY+=(--keychain "$NOTARY_KEYCHAIN")
VERSION="$(cat VERSION)"
DRY=0; [ "${1:-}" = "--dry-run" ] && DRY=1
die() { echo "error: $*" >&2; exit 1; }

if [ $DRY = 1 ]; then
  IDENTITY="-"; STAMP="--timestamp=none"; DMG="dist/Bifold-$VERSION-dry-run.dmg"
else
  IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: .*\)"$/\1/p' | head -1)}"
  STAMP="--timestamp"; DMG="dist/Bifold-$VERSION.dmg"
  [ -n "$IDENTITY" ] || die "no Developer ID Application certificate in the keychain (see the top of this script)"
  [ -z "$(git status --porcelain)" ] || die "there are uncommitted changes"
  xcrun notarytool history "${NOTARY[@]}" >/dev/null || die "notarization profile \"$PROFILE\" doesn't work (see the top of this script)"
fi

# Sign outside the project: synced folders add extended attributes that codesign refuses
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
mkdir -p dist "$WORK/dmg"

notarize() {   # <file to upload> <file to staple>
  [ $DRY = 1 ] && return 0
  echo "Notarizing $(basename "$1")..."
  xcrun notarytool submit "$1" "${NOTARY[@]}" --wait --output-format json > "$WORK/result.json" || true
  local id status
  id="$(plutil -extract id raw "$WORK/result.json")" || die "the upload failed: $(cat "$WORK/result.json")"
  status="$(plutil -extract status raw "$WORK/result.json")"
  if [ "$status" != "Accepted" ]; then
    xcrun notarytool log "$id" "${NOTARY[@]}" >&2 || true
    die "notarization ended with status $status (submission $id)"
  fi
  xcrun stapler staple "$2"
}

UNIVERSAL=1 ./scripts/bundle.sh release
APP="$WORK/dmg/Bifold.app"
ditto --norsrc --noextattr build/Bifold.app "$APP"
codesign --force --options runtime "$STAMP" --entitlements Resources/Bifold.entitlements --sign "$IDENTITY" "$APP"
codesign --verify --strict --verbose=2 "$APP"

# The app gets its own ticket, so that it opens offline once copied out of the disk image
ditto -c -k --keepParent "$APP" "$WORK/Bifold.zip"
notarize "$WORK/Bifold.zip" "$APP"

ln -s /Applications "$WORK/dmg/Applications"
# How Finder shows the window: made by make-dmg-layout.sh, refers to the volume name and to .background.tiff
cp Resources/dmg/background.tiff "$WORK/dmg/.background.tiff"
cp Resources/dmg/DS_Store "$WORK/dmg/.DS_Store"
hdiutil create -quiet -ov -volname Bifold -srcfolder "$WORK/dmg" -fs HFS+ -format UDZO "$WORK/Bifold.dmg"
codesign --force "$STAMP" --sign "$IDENTITY" "$WORK/Bifold.dmg"
notarize "$WORK/Bifold.dmg" "$WORK/Bifold.dmg"
hdiutil verify -quiet "$WORK/Bifold.dmg"

if [ $DRY = 0 ]; then
  spctl --assess --type execute --verbose=2 "$APP"
  spctl --assess --type open --context context:primary-signature --verbose=2 "$WORK/Bifold.dmg"
fi
mv -f "$WORK/Bifold.dmg" "$DMG"
echo "Built $DMG"
shasum -a 256 "$DMG"
