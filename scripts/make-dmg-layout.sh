#!/bin/bash
# Regenerate Resources/dmg: the background of the disk image's window and the Finder layout (a .DS_Store) that shows
# it. Only needed after changing dmg-background.swift or dmg-layout.py; release.sh just copies the results, so that
# releases need neither Finder nor Python packages.
# Needs a Python with ds_store and mac_alias: PYTHON=<venv>/bin/python ./scripts/make-dmg-layout.sh
set -euo pipefail
cd "$(dirname "$0")/.."
PYTHON="${PYTHON:-python3}"
"$PYTHON" -c 'import ds_store, mac_alias' || { echo "error: $PYTHON needs: pip install ds_store mac_alias" >&2; exit 1; }
# The layout refers to the volume by its name
[ ! -e /Volumes/Bifold ] || { echo "error: eject the Bifold disk image first" >&2; exit 1; }

WORK="$(mktemp -d)"
trap 'hdiutil detach -quiet /Volumes/Bifold 2>/dev/null || true; rm -rf "$WORK"' EXIT
mkdir -p Resources/dmg "$WORK/dmg"
swift scripts/dmg-background.swift "$WORK/1x.png" 1
swift scripts/dmg-background.swift "$WORK/2x.png" 2
tiffutil -cathidpicheck "$WORK/1x.png" "$WORK/2x.png" -out Resources/dmg/background.tiff
cp Resources/dmg/background.tiff "$WORK/dmg/.background.tiff"
hdiutil create -quiet -volname Bifold -srcfolder "$WORK/dmg" -fs HFS+ "$WORK/layout.dmg"
hdiutil attach -quiet -nobrowse -noautoopen "$WORK/layout.dmg"
"$PYTHON" scripts/dmg-layout.py /Volumes/Bifold Resources/dmg/DS_Store
echo "Built Resources/dmg"
