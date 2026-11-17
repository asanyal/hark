#!/bin/zsh
# Download the local text-to-speech pieces:
#   1. sherpa-onnx runtime (C library + onnxruntime + CLI tools) → app/Vendor/sherpa-onnx
#   2. Kokoro v1.0 model + voices                                  → ~/Library/Application Support/Hark/kokoro
# Safe to re-run; skips anything already present.
set -euo pipefail

# Pinned to 1.x on purpose: 1.x falls back to espeak-ng for words missing from
# the lexicon (numbers, "$12.50", acronyms, unusual names). 2.0 dropped that
# fallback and silently skips such words.
SHERPA_VERSION="1.13.8"
SHERPA_PKG="sherpa-onnx-v${SHERPA_VERSION}-osx-arm64-shared"
SHERPA_URL="https://github.com/k2-fsa/sherpa-onnx/releases/download/v${SHERPA_VERSION}/${SHERPA_PKG}.tar.bz2"

MODEL_PKG="kokoro-multi-lang-v1_0"
MODEL_URL="https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/${MODEL_PKG}.tar.bz2"

APP_DIR="${0:A:h:h}"
VENDOR_DIR="$APP_DIR/Vendor/sherpa-onnx"
MODEL_DIR="$HOME/Library/Application Support/Hark/kokoro"

fetch() { # url, destination dir
  local url="$1" dest="$2" tmp
  tmp="$(mktemp -d)"
  echo "Downloading $(basename "$url")…"
  curl -fL --progress-bar "$url" -o "$tmp/pkg.tar.bz2"
  mkdir -p "$tmp/x"
  tar -xjf "$tmp/pkg.tar.bz2" -C "$tmp/x"
  rm -rf "$dest"
  mkdir -p "${dest:h}"
  mv "$tmp/x/"* "$dest"   # archive has a single top-level folder
  rm -rf "$tmp"
}

if [[ "$(cat "$VENDOR_DIR/.version" 2>/dev/null)" == "$SHERPA_VERSION" ]]; then
  echo "sherpa-onnx $SHERPA_VERSION already in $VENDOR_DIR"
else
  fetch "$SHERPA_URL" "$VENDOR_DIR"
  echo "$SHERPA_VERSION" > "$VENDOR_DIR/.version"
fi

if [[ -f "$MODEL_DIR/model.onnx" ]]; then
  echo "Kokoro model already in $MODEL_DIR"
else
  fetch "$MODEL_URL" "$MODEL_DIR"
fi

echo "Done."
echo "  runtime: $VENDOR_DIR"
echo "  model:   $MODEL_DIR"
