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
if [ -f "$PKG_DIR/Resources/AppIcon.icns" ]; then
  cp "$PKG_DIR/Resources/AppIcon.icns" "$DIST_APP/Contents/Resources/AppIcon.icns"
fi
chmod +x "$DIST_APP/Contents/MacOS/TriSwarmBar"

if command -v codesign >/dev/null 2>&1; then
  SIGN_IDENTITY="${TRI_SWARM_CODESIGN_IDENTITY:-}"
  if [ -z "$SIGN_IDENTITY" ]; then
    SIGN_IDENTITY="$(
      security find-identity -v -p codesigning 2>/dev/null \
        | sed -n 's/.*"\(Developer ID Application:[^"]*\|Apple Development:[^"]*\)".*/\1/p' \
        | head -n 1 || true
    )"
  fi
  if [ -z "$SIGN_IDENTITY" ]; then
    SIGN_IDENTITY="$(
      security find-identity -p codesigning 2>/dev/null \
        | sed -n 's/.*"\(TriSwarm Local CodeSign\)".*/\1/p' \
        | head -n 1 || true
    )"
  fi
  if [ -n "$SIGN_IDENTITY" ]; then
    echo "[build-macos] Signing with identity: $SIGN_IDENTITY"
    codesign --force --deep --sign "$SIGN_IDENTITY" "$DIST_APP"
  else
    echo "[build-macos] Signing ad-hoc (-)"
    codesign --force --deep --sign - "$DIST_APP" >/dev/null 2>&1 || true
  fi
fi

echo "[build-macos] Built: $DIST_APP"
