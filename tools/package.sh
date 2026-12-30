#!/usr/bin/env bash
# Build the sidecar for a target, export the Godot client and put the sidecar
# next to the exported executable.
#
# Usage: tools/package.sh <linux|windows|macos>
# Requires: Go 1.27, Godot 4.8 WITH export templates installed (the templates are
# NOT bundled with the editor). The export step cannot run without them.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

GODOT_BIN="${GODOT_BIN:-godot}"
if ! command -v "$GODOT_BIN" >/dev/null 2>&1; then
  GODOT_MACOS_FALLBACK="${HOME:-}/Downloads/Godot.app/Contents/MacOS/Godot"
  if [ -x "$GODOT_MACOS_FALLBACK" ]; then
    GODOT_BIN="$GODOT_MACOS_FALLBACK"
  else
    echo "Godot 4.8 not found; set GODOT_BIN" >&2
    exit 1
  fi
fi

TARGET="${1:-}"
case "$TARGET" in
  linux)
    PRESET="Linux"
    GOOS="linux"; GOARCH="amd64"
    SERVER_DIR="$ROOT/godot/bin/linux-amd64"; SERVER_NAME="sonya-server"
    OUT_DIR="$ROOT/build/linux"; EXPORT_FILE="$OUT_DIR/sonya-adventures.x86_64"
    ;;
  windows)
    PRESET="Windows Desktop"
    GOOS="windows"; GOARCH="amd64"
    SERVER_DIR="$ROOT/godot/bin/windows-amd64"; SERVER_NAME="sonya-server.exe"
    OUT_DIR="$ROOT/build/windows"; EXPORT_FILE="$OUT_DIR/sonya-adventures.exe"
    ;;
  macos)
    PRESET="macOS"
    GOOS="darwin"; GOARCH="arm64"
    SERVER_DIR="$ROOT/godot/bin/darwin-arm64"; SERVER_NAME="sonya-server"
    OUT_DIR="$ROOT/build/macos"; EXPORT_FILE="$OUT_DIR/sonya-adventures.zip"
    ;;
  *)
    echo "Usage: tools/package.sh <linux|windows|macos>" >&2
    exit 2
    ;;
esac

if [ ! -d "$HOME/Library/Application Support/Godot/export_templates" ] && [ "$GOOS" = "darwin" ]; then
  echo "WARNING: Godot export templates directory is missing; the export below will likely fail." >&2
  echo "Install them via Editor -> Manage Export Templates (Godot 4.8.stable)." >&2
fi

echo "== build sidecar ($GOOS/$GOARCH)"
CGO_ENABLED=0 GOOS="$GOOS" GOARCH="$GOARCH" \
  go build -trimpath -ldflags "-s -w -X main.version=${SONYA_VERSION:-0.9.0}" \
  -o "$SERVER_DIR/$SERVER_NAME" ./cmd/sonya-server

mkdir -p "$OUT_DIR"
echo "== export preset '$PRESET' -> $EXPORT_FILE"
if ! "$GODOT_BIN" --headless --path "$ROOT/godot" --export-release "$PRESET" "$EXPORT_FILE"; then
  echo "Export failed. Is Godot 4.8.stable export templates installed and the preset name valid?" >&2
  exit 1
fi

if [ ! -f "$EXPORT_FILE" ]; then
  echo "Export reported success but $EXPORT_FILE does not exist." >&2
  exit 1
fi

case "$TARGET" in
  linux|windows)
    cp "$SERVER_DIR/$SERVER_NAME" "$OUT_DIR/$SERVER_NAME"
    echo "sidecar copied to $OUT_DIR/$SERVER_NAME"
    echo "Run: $EXPORT_FILE (from any directory; the sidecar is looked up next to the executable)"
    ;;
  macos)
    echo "== unpacking $EXPORT_FILE and adding the sidecar to the .app bundle"
    rm -rf "$OUT_DIR/unpacked"
    mkdir -p "$OUT_DIR/unpacked"
    unzip -q -o "$EXPORT_FILE" -d "$OUT_DIR/unpacked"
    APP_DIR="$(find "$OUT_DIR/unpacked" -maxdepth 2 -type d -name '*.app' | head -1 || true)"
    if [ -z "$APP_DIR" ]; then
      echo "No .app bundle found inside $EXPORT_FILE" >&2
      exit 1
    fi
    cp "$SERVER_DIR/$SERVER_NAME" "$APP_DIR/Contents/MacOS/$SERVER_NAME"
    echo "sidecar copied to $APP_DIR/Contents/MacOS/$SERVER_NAME"
    echo "Run: open '$APP_DIR'"
    ;;
esac
echo "package done: $TARGET"
