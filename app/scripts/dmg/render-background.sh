#!/bin/zsh
# Render background.html into background.tiff, a 660×400 image with a Retina (2×) version
# inside, so the DMG window looks sharp on every Mac. Needs Google Chrome and the internet
# (for the fonts). Run it after editing background.html, and commit the new background.tiff.
set -euo pipefail
cd "${0:A:h}"

CHROME=${CHROME:-"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"}
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

for scale in 1 2; do
  "$CHROME" --headless=new --disable-gpu --hide-scrollbars --no-first-run \
    --user-data-dir="$TMP/profile" --window-size=660,400 --force-device-scale-factor=$scale \
    --virtual-time-budget=6000 --screenshot="$TMP/bg@${scale}x.png" \
    "file://$PWD/background.html" >/dev/null 2>&1
done

sips -g pixelWidth -g pixelHeight "$TMP/bg@1x.png" "$TMP/bg@2x.png" | grep pixel
tiffutil -cathidpicheck "$TMP/bg@1x.png" "$TMP/bg@2x.png" -out background.tiff >/dev/null
cp "$TMP/bg@2x.png" preview@2x.png   # for looking at the design; not used by the DMG
echo "Wrote $PWD/background.tiff"
