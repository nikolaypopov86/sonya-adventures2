#!/usr/bin/env bash
# Build the Go sidecar into godot/bin for a target platform.
# Usage: tools/build-server.sh [GOOS] [GOARCH]
#   default: host OS/arch, output godot/bin/sonya-server(.exe)
# Examples:
#   tools/build-server.sh linux amd64   -> godot/bin/linux-amd64/sonya-server
#   tools/build-server.sh windows amd64 -> godot/bin/windows-amd64/sonya-server.exe
#   tools/build-server.sh darwin arm64  -> godot/bin/darwin-arm64/sonya-server
# With no arguments the binary is placed at godot/bin/sonya-server(.exe), which is where
# the dev build of Godot looks for it.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

HOST_OS="$(go env GOOS)"
HOST_ARCH="$(go env GOARCH)"
TARGET_OS="${1:-$HOST_OS}"
TARGET_ARCH="${2:-$HOST_ARCH}"

EXE="sonya-server"
if [ "$TARGET_OS" = "windows" ]; then
  EXE="sonya-server.exe"
fi

if [ "$#" -eq 0 ]; then
  OUT_DIR="$ROOT/godot/bin"
else
  OUT_DIR="$ROOT/godot/bin/${TARGET_OS}-${TARGET_ARCH}"
fi
mkdir -p "$OUT_DIR"

VERSION="${SONYA_VERSION:-0.2.0}"
CGO_ENABLED=0 GOOS="$TARGET_OS" GOARCH="$TARGET_ARCH" \
  go build -trimpath -ldflags "-s -w -X main.version=${VERSION}" \
  -o "$OUT_DIR/$EXE" ./cmd/sonya-server

echo "built $OUT_DIR/$EXE (${TARGET_OS}/${TARGET_ARCH})"
