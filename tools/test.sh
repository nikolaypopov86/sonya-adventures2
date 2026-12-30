#!/usr/bin/env bash
# Full verification pipeline (CI entry point).
#   tools/test.sh            Go tests + vet, converter --check, Go build to godot/bin,
#                            Godot import, headless Godot test suites.
# Requires: go, Godot 4.8 on PATH as `godot` or $GODOT_BIN.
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
echo "== Godot: $("$GODOT_BIN" --version)"

echo "== gofmt check"
UNFORMATTED="$(gofmt -l cmd internal || true)"
if [ -n "$UNFORMATTED" ]; then
  echo "gofmt needed for:" >&2
  echo "$UNFORMATTED" >&2
  exit 1
fi

echo "== go vet"
go vet ./...

echo "== go test -race"
if [ "$(go env CGO_ENABLED)" != "1" ]; then
  echo "ERROR: go test -race requires cgo (CGO_ENABLED=1 and a C compiler such as gcc/clang)." >&2
  exit 1
fi
go test -race ./...

echo "== converter --check"
go run ./cmd/sonya-convert -check

echo "== build sidecar (host)"
bash tools/build-server.sh

echo "== Godot import"
"$GODOT_BIN" --headless --path godot --import >/tmp/sonya-godot-import.log 2>&1 || {
  echo "Godot import failed; log:" >&2
  tail -40 /tmp/sonya-godot-import.log >&2
  exit 1
}

echo "== icons (paw.png -> godot/paw.png, godot/icons)"
command -v python3 >/dev/null 2>&1 || { echo "python3 is required for the icon checks" >&2; exit 1; }
python3 tools/release/gen_icons.py --check
python3 tools/release/check_icons.py

# Every suite that starts an App writes saves through SONYA_SAVE_DIR and settings
# through SONYA_SETTINGS_PATH (normally saved next to saves). Keep both out of
# the developer's real user://saves / user://settings.json and separate suites.
SAVE_TEST_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/sonya-saves-test.XXXXXX")"
trap 'rm -rf "$SAVE_TEST_ROOT"' EXIT

for SCRIPT in res://tests/run_ui_kit_checks.gd res://tests/run_saves_checks.gd res://tests/run_data_dir_checks.gd res://tests/run_settings_checks.gd res://tests/run_core_checks.gd res://tests/run_world_checks.gd res://tests/run_net_checks.gd res://tests/run_rules_checks.gd res://tests/run_multiplayer_checks.gd res://tests/run_lan_e2e_checks.gd res://tests/run_lan_23levels_checks.gd res://tests/run_all.gd; do
  if [ -f "godot/${SCRIPT#res://}" ]; then
    echo "== Godot headless: $SCRIPT"
    SUITE_DIR="$SAVE_TEST_ROOT/${SCRIPT##*/}"
    mkdir -p "$SUITE_DIR/saves"
    SONYA_SAVE_DIR="$SUITE_DIR/saves" SONYA_SETTINGS_PATH="$SUITE_DIR/settings.json" \
      "$GODOT_BIN" --headless --path godot --script "$SCRIPT"
  fi
done

echo "ALL CHECKS PASSED"
