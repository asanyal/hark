#!/bin/zsh
# Build Hark.app from the Swift package.
#   ./build.sh          build into build/Hark.app
#   ./build.sh --run    build, quit any running copy, and launch it
#   ./build.sh --logs   same as --run, then stream the app's logs here (Ctrl-C stops the stream, not the app)
#
# Signing: uses the self-signed "VoiceInstinct Dev" certificate (named before
# the app became Hark; keep it, since permissions are tied to it) if it's in your
# keychain (or SIGN_IDENTITY if set), so macOS permissions survive rebuilds.
# Falls back to ad-hoc, where every rebuild looks like a new app to macOS.
set -euo pipefail
cd "${0:A:h}"

if [[ ! -f Vendor/sherpa-onnx/lib/libsherpa-onnx-c-api.dylib ]]; then
  echo "Missing the sherpa-onnx runtime. Run scripts/fetch-kokoro.sh first." >&2
  exit 1
fi

swift build -c release

APP=build/Hark.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Frameworks" "$APP/Contents/Resources"
cp .build/release/Hark "$APP/Contents/MacOS/Hark"
cp Resources/Info.plist "$APP/Contents/Info.plist"
# App icon, made from Resources/h@1x.png by scripts/make-icon.swift.
[[ -f Resources/AppIcon.icns ]] || swift scripts/make-icon.swift
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
# Local TTS runtime (the Kokoro model itself stays in ~/Library/Application Support/Hark).
cp Vendor/sherpa-onnx/lib/libsherpa-onnx-c-api.dylib Vendor/sherpa-onnx/lib/libonnxruntime.dylib "$APP/Contents/Frameworks/"

# Prefer the self-signed "VoiceInstinct Dev" certificate when it exists.
if [[ -z "${SIGN_IDENTITY:-}" ]] && security find-identity -p codesigning 2>/dev/null | grep -q '"VoiceInstinct Dev"'; then
  SIGN_IDENTITY="VoiceInstinct Dev"
fi
echo "Signing with: ${SIGN_IDENTITY:-ad-hoc}"
# Sign nested libraries first, then the app.
for lib in "$APP"/Contents/Frameworks/*.dylib; do
  codesign --force --sign "${SIGN_IDENTITY:--}" "$lib"
done
codesign --force --sign "${SIGN_IDENTITY:--}" --identifier com.atins.VoiceInstinct "$APP"
echo "Built $PWD/$APP"

if [[ "${1:-}" == "--run" || "${1:-}" == "--logs" ]]; then
  pkill -x Hark 2>/dev/null || true
  sleep 0.3

  if [[ "${1:-}" == "--logs" ]]; then
    # Start streaming before launch so startup lines aren't missed.
    echo "Streaming logs (Ctrl-C stops the stream; the app keeps running)…"
    # Full path: zsh has an unrelated `log` builtin.
    /usr/bin/log stream --style compact --level debug --predicate 'subsystem == "com.atins.hark"' &
    sleep 1
  fi

  # Launched via `open` (not by running the binary) so macOS attributes
  # mic/speech permissions to Hark, not to your terminal.
  open "$APP"
  echo "Launched — tap Right ⌥ twice to talk, once to send."

  [[ "${1:-}" == "--logs" ]] && wait
fi
