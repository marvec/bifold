#!/bin/bash
# Regenerate Resources/AppIcon.icns (light artwork, what Finder shows) from the 1024px masters in Resources/Icon.
# The running app swaps its Dock icon between Bifold-Light.png and Bifold-Dark.png to follow its theme.
set -euo pipefail
cd "$(dirname "$0")/.."
IS=$(mktemp -d)/AppIcon.iconset; mkdir -p "$IS"
for s in 16 32 128 256 512; do
  sips -z $s $s Resources/Icon/Bifold-Light.png --out "$IS/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) Resources/Icon/Bifold-Light.png --out "$IS/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$IS" -o Resources/AppIcon.icns
echo "Built Resources/AppIcon.icns"
