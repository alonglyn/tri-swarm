#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PKG_DIR="$ROOT_DIR/macos/TriSwarmBar"
DIST_APP="$ROOT_DIR/dist/TriSwarmBar.app"

echo "[build-macos] Building TriSwarmBar (release)..."
cd "$PKG_DIR"
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/TriSwarmBar"
if [ ! -x "$BIN_PATH" ]; then
  echo "Error: compiled binary not found at $BIN_PATH" >&2
  exit 1
fi

echo "[build-macos] Assembling $DIST_APP..."
rm -rf "$DIST_APP"
mkdir -p "$DIST_APP/Contents/MacOS" "$DIST_APP/Contents/Resources"
cp "$BIN_PATH" "$DIST_APP/Contents/MacOS/TriSwarmBar"
cp "$PKG_DIR/Resources/Info.plist" "$DIST_APP/Contents/Info.plist"
chmod +x "$DIST_APP/Contents/MacOS/TriSwarmBar"

if command -v codesign >/dev/null 2>&1; then
  codesign --force --deep --sign - "$DIST_APP" >/dev/null 2>&1 || true
fi

echo "[build-macos] Built: $DIST_APP"
