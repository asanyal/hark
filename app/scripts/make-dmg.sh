#!/bin/zsh
# Package Hark.app into a DMG people can download. Opening it shows a small branded window:
# Hark on the left, Applications on the right, and an arrow saying to drag one onto the other.
#
#   scripts/make-dmg.sh              build the app, then make build/Hark-<version>.dmg
#   scripts/make-dmg.sh --no-build   package the existing build/Hark.app as it is
#
# The window's look lives in scripts/dmg/: settings.py (size, icon positions) and
# background.html → background.tiff (re-render with scripts/dmg/render-background.sh).
# It's built with dmgbuild, which the script installs into app/.venv-dmg on first run.
#
# The DMG is also copied to website/downloads/Hark.dmg so the site's download button works
# locally (git ignores *.dmg; real builds are uploaded to R2).
#
# Unsigned test build (default): fine for your own Mac and a few testers, but on other Macs
# macOS blocks it as unverified until they allow it in System Settings → Privacy & Security.
#
# Public build: set DEVELOPER_ID and NOTARY_PROFILE, and the script re-signs the app with
# the hardened runtime, signs the DMG, has Apple notarize it, and staples the ticket.
#   DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)"
#   NOTARY_PROFILE=hark-notary   # saved once with:
#     xcrun notarytool store-credentials hark-notary --apple-id you@example.com --team-id TEAMID
# NOTE: this signed path is written but not yet tested; there was no Developer ID
# certificate to try it with. Expect to adjust it on the first real run.
set -euo pipefail
cd "${0:A:h}/.."   # the app/ folder

if [[ "${1:-}" != "--no-build" ]]; then
  ./build.sh
fi

APP=build/Hark.app
[[ -d "$APP" ]] || { echo "No $APP. Run ./build.sh first." >&2; exit 1; }

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
DMG="build/Hark-$VERSION.dmg"

if [[ -n "${DEVELOPER_ID:-}" ]]; then
  echo "Signing for distribution with: $DEVELOPER_ID"
  for lib in "$APP"/Contents/Frameworks/*.dylib; do
    codesign --force --timestamp --options runtime --sign "$DEVELOPER_ID" "$lib"
  done
  codesign --force --timestamp --options runtime \
    --entitlements Resources/Hark.entitlements \
    --sign "$DEVELOPER_ID" --identifier com.atins.VoiceInstinct "$APP"
  codesign --verify --deep --strict --verbose=2 "$APP"
fi

# dmgbuild writes the window's layout into the DMG directly (no Finder scripting needed).
VENV=.venv-dmg
if [[ ! -x "$VENV/bin/dmgbuild" ]]; then
  echo "Setting up dmgbuild in app/$VENV (first run only)…"
  python3 -m venv "$VENV"
  "$VENV/bin/pip" install --quiet --disable-pip-version-check -r scripts/dmg/requirements.txt
fi
rm -f "$DMG"
"$VENV/bin/dmgbuild" -s scripts/dmg/settings.py -D app="$APP" "Hark" "$DMG"

if [[ -n "${DEVELOPER_ID:-}" ]]; then
  codesign --force --timestamp --sign "$DEVELOPER_ID" "$DMG"
  if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    echo "Notarizing (usually a few minutes)…"
    xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$DMG"
    spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"
  else
    echo "NOTARY_PROFILE not set: signed but not notarized, so other Macs will still warn." >&2
  fi
else
  echo "Unsigned test build: other Macs will block it until allowed in Privacy & Security." >&2
fi

mkdir -p ../website/downloads
cp "$DMG" ../website/downloads/Hark.dmg
echo "Made $PWD/$DMG ($(du -h "$DMG" | cut -f1 | tr -d ' ')), copied to website/downloads/Hark.dmg"
