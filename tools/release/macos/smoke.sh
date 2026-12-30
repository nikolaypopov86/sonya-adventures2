#!/usr/bin/env bash
# Structural smoke checks for the macOS release artifacts. Needs no
# administrator rights, no dialogs, no Godot templates and never touches
# /Applications, ~/Applications or the real user data: the uninstaller is
# exercised in its non-interactive test mode against temporary folders.
#
# What is checked:
#   .pkg  pkgutil --expand-full -> Distribution (Russian title, per-user and
#         all-users domains, version), preinstall/postinstall scripts, payload
#         app + "Uninstall Sonya Adventures.app"; bundle Info.plist fields,
#         icns icon, universal sidecar (lipo -info), universal game binary,
#         codesign --verify --deep --strict. With --require-notarized also
#         pkgutil --check-signature, stapler validate and spctl.
#   .dmg  mount read-only, assert app + uninstaller + Applications symlink +
#         README.txt, run the same bundle checks, then detach.
#   .app.zip  unpack and run the same bundle checks.
#   uninstaller  test mode: keep data, delete data, refusal for a missing
#         marker / relative path / non-normalised path / foreign bundle, and
#         usage errors.
#
# Usage:
#   tools/release/macos/smoke.sh [--pkg PATH] [--dmg PATH] [--app-zip PATH]
#                                [--version V] [--dist DIR]
#                                [--require-notarized] [--keep-temp] [-h]
#
# Defaults: --version from internal/buildinfo, paths under dist/<version>/.
# The .pkg and .dmg are required; a missing .app.zip is skipped with a warning
# unless it was requested explicitly.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../../.." && pwd)"
# shellcheck source=tools/release/common.sh
if [ -f "$ROOT/tools/release/common.sh" ]; then
  . "$ROOT/tools/release/common.sh"
fi
if ! command -v die >/dev/null 2>&1; then
  log() { printf '\n== %s\n' "$*"; }
  warn() { printf 'WARNING: %s\n' "$*" >&2; }
  die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
  version_from_buildinfo() {
    sed -nE 's/^[[:space:]]*const[[:space:]]+AppVersion[[:space:]]*=[[:space:]]*"([^"]+)".*/\1/p' \
      "$ROOT/internal/buildinfo/buildinfo.go" | sed -n '1p'
  }
fi

usage() {
  sed -n '2,28p' "$0" | sed 's/^# \{0,1\}//'
}

PKG=""
DMG=""
APP_ZIP=""
APP_ZIP_EXPLICIT=0
VERSION_ARG=""
DIST_ARG=""
REQUIRE_NOTARIZED=0
KEEP_TMP=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --pkg) [ "$#" -ge 2 ] || die "--pkg requires a value"; PKG="$2"; shift 2 ;;
    --pkg=*) PKG="${1#*=}"; shift ;;
    --dmg) [ "$#" -ge 2 ] || die "--dmg requires a value"; DMG="$2"; shift 2 ;;
    --dmg=*) DMG="${1#*=}"; shift ;;
    --app-zip) [ "$#" -ge 2 ] || die "--app-zip requires a value"; APP_ZIP="$2"; APP_ZIP_EXPLICIT=1; shift 2 ;;
    --app-zip=*) APP_ZIP="${1#*=}"; APP_ZIP_EXPLICIT=1; shift ;;
    --version) [ "$#" -ge 2 ] || die "--version requires a value"; VERSION_ARG="$2"; shift 2 ;;
    --version=*) VERSION_ARG="${1#*=}"; shift ;;
    --dist) [ "$#" -ge 2 ] || die "--dist requires a value"; DIST_ARG="$2"; shift 2 ;;
    --dist=*) DIST_ARG="${1#*=}"; shift ;;
    --require-notarized) REQUIRE_NOTARIZED=1; shift ;;
    --keep-temp) KEEP_TMP=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown option: $1 (try --help)" ;;
  esac
done

if [ -n "$VERSION_ARG" ]; then
  VERSION="$VERSION_ARG"
fi
[ -n "${VERSION:-}" ] || VERSION="$(version_from_buildinfo)"
[ -n "${VERSION:-}" ] || die "cannot determine the release version (use --version)"
if [ -n "$DIST_ARG" ]; then
  DIST_DIR="$DIST_ARG"
elif [ -n "$VERSION_ARG" ]; then
  DIST_DIR="$ROOT/dist/$VERSION"
fi
DIST_DIR="${DIST_DIR:-$ROOT/dist/$VERSION}"
[ -n "$PKG" ] || PKG="$DIST_DIR/sonya-adventures-$VERSION-macos-universal.pkg"
[ -n "$DMG" ] || DMG="$DIST_DIR/sonya-adventures-$VERSION-macos-universal.dmg"
[ -n "$APP_ZIP" ] || APP_ZIP="$DIST_DIR/sonya-adventures-$VERSION-macos-universal.app.zip"

for tool in pkgutil plutil lipo file codesign ditto hdiutil unzip; do
  command -v "$tool" >/dev/null 2>&1 || die "required command not found: $tool"
done

GAME_BUNDLE_NAME="Sonya Adventures.app"
UNINSTALLER_BUNDLE_NAME="Uninstall Sonya Adventures.app"
GAME_BUNDLE_ID="com.sonya.adventures2"
UNINSTALLER_BUNDLE_ID="com.sonya.adventures2.uninstall"

[ -f "$PKG" ] || die "package not found: $PKG (build it with tools/release.sh --targets macos, or pass --pkg)"
[ -f "$DMG" ] || die "dmg not found: $DMG (or pass --dmg)"

SMOKE_TMP="$(mktemp -d "${TMPDIR:-/tmp}/sonya-macos-smoke.XXXXXX")"
# Canonicalise (collapse a trailing slash in TMPDIR, resolve /var -> /private/var)
# so paths written into fake bootstrap.json files are normalised absolute paths.
SMOKE_TMP="$(cd "$SMOKE_TMP" && pwd -P)"
SMOKE_MOUNT=""
cleanup() {
  if [ -n "${SMOKE_MOUNT:-}" ] && [ -d "${SMOKE_MOUNT:-}" ]; then
    hdiutil detach "$SMOKE_MOUNT" -quiet >/dev/null 2>&1 || hdiutil detach "$SMOKE_MOUNT" -force -quiet >/dev/null 2>&1 || true
  fi
  if [ "$KEEP_TMP" = 1 ]; then
    printf 'smoke: kept temporary files in %s\n' "$SMOKE_TMP"
  else
    rm -rf "$SMOKE_TMP"
  fi
}
trap cleanup EXIT

plist_get() {
  /usr/bin/plutil -extract "$2" raw -o - "$1" 2>/dev/null || true
}

show_file() {
  if [ -f "$1" ]; then
    printf -- '---- %s ----\n' "$1" >&2
    tail -n 30 "$1" >&2 || true
    printf -- '----------------\n' >&2
  fi
}

# ---------------------------------------------------------------------------
# Bundle checks
# ---------------------------------------------------------------------------
check_app_bundle() {
  local app="$1" label="$2" info exec_name icon sidecar out lipo_info display
  [ -d "$app" ] || die "$label: app bundle not found: $app"
  info="$app/Contents/Info.plist"
  [ -f "$info" ] || die "$label: missing Contents/Info.plist"
  plutil -lint "$info" >/dev/null 2>&1 || die "$label: Contents/Info.plist is not a valid property list"
  [ "$(plist_get "$info" CFBundleIdentifier)" = "$GAME_BUNDLE_ID" ] || die "$label: CFBundleIdentifier must be $GAME_BUNDLE_ID"
  [ "$(plist_get "$info" CFBundleShortVersionString)" = "$VERSION" ] || die "$label: CFBundleShortVersionString must be $VERSION"
  [ "$(plist_get "$info" CFBundleVersion)" = "$VERSION" ] || die "$label: CFBundleVersion must be $VERSION"
  [ "$(plist_get "$info" CFBundleIconFile)" = "icon.icns" ] || die "$label: CFBundleIconFile must be icon.icns"
  display="$(plist_get "$info" CFBundleDisplayName)"
  case "$display" in
    "Sonya Adventures"|"Приключения кошки Сони") ;;
    *) die "$label: unexpected CFBundleDisplayName '$display'" ;;
  esac
  [ -n "$(plist_get "$info" LSMinimumSystemVersion)" ] || die "$label: LSMinimumSystemVersion is missing"
  [ "$(plist_get "$info" NSHighResolutionCapable)" = "true" ] || die "$label: NSHighResolutionCapable must be true"
  [ "$(plist_get "$info" LSApplicationCategoryType)" = "public.app-category.games" ] || die "$label: LSApplicationCategoryType must be public.app-category.games"

  exec_name="$(plist_get "$info" CFBundleExecutable)"
  [ "$exec_name" = "sonya-adventures" ] || die "$label: CFBundleExecutable must be sonya-adventures (got '$exec_name')"
  [ -x "$app/Contents/MacOS/$exec_name" ] || die "$label: game executable is missing or not executable: Contents/MacOS/$exec_name"
  case "$(file -b "$app/Contents/MacOS/$exec_name" 2>/dev/null || true)" in
    *Mach-O*) ;;
    *) die "$label: game executable is not a Mach-O binary" ;;
  esac
  out="$(lipo -info "$app/Contents/MacOS/$exec_name" 2>&1 || true)"
  case " $out " in
    *" arm64 "*) ;;
    *) die "$label: game executable has no arm64 slice: $out" ;;
  esac
  case " $out " in
    *" x86_64 "*) ;;
    *) die "$label: game executable has no x86_64 slice: $out" ;;
  esac

  # Godot loads Contents/Resources/<CFBundleExecutable>.pck. After renaming the
  # executable the PCK must carry the same base name, otherwise the installed
  # app stops with "Couldn't load project data ... Is the pck file missing?".
  pck="$app/Contents/Resources/$exec_name.pck"
  [ -s "$pck" ] || die "$label: Contents/Resources/$exec_name.pck is missing (Godot needs the PCK named after CFBundleExecutable)"

  icon="$app/Contents/Resources/icon.icns"
  [ -s "$icon" ] || die "$label: Contents/Resources/icon.icns is missing or empty"
  [ "$(head -c 4 "$icon")" = "icns" ] || die "$label: Contents/Resources/icon.icns does not start with the icns magic"

  sidecar="$app/Contents/MacOS/sonya-server"
  [ -x "$sidecar" ] || die "$label: sidecar is missing or not executable: Contents/MacOS/sonya-server"
  case "$(file -b "$sidecar" 2>/dev/null || true)" in
    *Mach-O*universal*) ;;
    *) die "$label: sidecar is not a universal Mach-O binary: $(file -b "$sidecar" 2>/dev/null || true)" ;;
  esac
  lipo_info="$(lipo -info "$sidecar" 2>&1 || true)"
  case " $lipo_info " in
    *" arm64 "*) ;;
    *) die "$label: sidecar has no arm64 slice: $lipo_info" ;;
  esac
  case " $lipo_info " in
    *" x86_64 "*) ;;
    *) die "$label: sidecar has no x86_64 slice: $lipo_info" ;;
  esac

  if ! codesign --verify --deep --strict "$app" >"$SMOKE_TMP/codesign-verify.log" 2>&1; then
    show_file "$SMOKE_TMP/codesign-verify.log"
    die "$label: codesign --verify --deep --strict failed for $app"
  fi
  printf '  ok  app bundle [%s]: %s\n' "$label" "$app"
  printf '      sidecar: %s\n' "$lipo_info"
}

check_uninstaller_bundle() {
  local app="$1" label="$2" info
  [ -d "$app" ] || die "$label: uninstaller bundle not found: $app"
  info="$app/Contents/Info.plist"
  [ -f "$info" ] || die "$label: uninstaller has no Contents/Info.plist"
  plutil -lint "$info" >/dev/null 2>&1 || die "$label: uninstaller Info.plist is not a valid property list"
  [ "$(plist_get "$info" CFBundleIdentifier)" = "$UNINSTALLER_BUNDLE_ID" ] || die "$label: uninstaller CFBundleIdentifier must be $UNINSTALLER_BUNDLE_ID"
  [ "$(plist_get "$info" CFBundleExecutable)" = "uninstall" ] || die "$label: uninstaller CFBundleExecutable must be uninstall"
  [ "$(plist_get "$info" CFBundleIconFile)" = "icon.icns" ] || die "$label: uninstaller CFBundleIconFile must be icon.icns"
  [ "$(plist_get "$info" CFBundleShortVersionString)" = "$VERSION" ] || die "$label: uninstaller CFBundleShortVersionString must be $VERSION"
  [ -x "$app/Contents/MacOS/uninstall" ] || die "$label: uninstaller executable is missing or not executable"
  [ -s "$app/Contents/Resources/icon.icns" ] || die "$label: uninstaller icon.icns is missing or empty"
  [ "$(head -c 4 "$app/Contents/Resources/icon.icns")" = "icns" ] || die "$label: uninstaller icon.icns does not start with the icns magic"
  if ! codesign --verify --deep --strict "$app" >"$SMOKE_TMP/codesign-verify.log" 2>&1; then
    show_file "$SMOKE_TMP/codesign-verify.log"
    die "$label: codesign --verify --deep --strict failed for $app"
  fi
  printf '  ok  uninstaller [%s]: %s\n' "$label" "$app"
}

# ---------------------------------------------------------------------------
# .pkg
# ---------------------------------------------------------------------------
log "Checking $PKG"
PKG_EXPAND="$SMOKE_TMP/pkg-expand"
pkgutil --expand-full "$PKG" "$PKG_EXPAND" >"$SMOKE_TMP/pkgutil-expand.log" 2>&1 || {
  show_file "$SMOKE_TMP/pkgutil-expand.log"
  die "pkgutil --expand-full failed for $PKG"
}
PKG_DISTRIBUTION="$PKG_EXPAND/Distribution"
if [ ! -f "$PKG_DISTRIBUTION" ]; then
  PKG_DISTRIBUTION="$(find "$PKG_EXPAND" -maxdepth 2 -type f -name Distribution -print | sed -n '1p')"
fi
[ -f "$PKG_DISTRIBUTION" ] || die "pkg: Distribution file not found in the expanded archive"
grep -q '<title>Приключения кошки Сони</title>' "$PKG_DISTRIBUTION" || die "pkg: Distribution must use the Russian title"
grep -q 'enable_currentUserHome="true"' "$PKG_DISTRIBUTION" || die "pkg: Distribution must enable the current-user-home domain"
grep -q 'enable_localSystem="true"' "$PKG_DISTRIBUTION" || die "pkg: Distribution must enable the local-system domain"
grep -q "$VERSION" "$PKG_DISTRIBUTION" || die "pkg: Distribution does not mention version $VERSION"
if grep -q '@[A-Z_]*@' "$PKG_DISTRIBUTION"; then
  die "pkg: unsubstituted placeholder left in Distribution.xml"
fi

PKG_PREINSTALL="$(find "$PKG_EXPAND" -type f -path '*/Scripts/preinstall' -print | sed -n '1p')"
PKG_POSTINSTALL="$(find "$PKG_EXPAND" -type f -path '*/Scripts/postinstall' -print | sed -n '1p')"
[ -f "$PKG_PREINSTALL" ] || die "pkg: preinstall script is missing from the component package"
[ -f "$PKG_POSTINSTALL" ] || die "pkg: postinstall script is missing from the component package"
grep -q 'REQUIRED_BYTES=[0-9][0-9]*' "$PKG_PREINSTALL" || die "pkg: preinstall does not carry the payload size"
if grep -q '@[A-Z_]*@' "$PKG_PREINSTALL" || grep -q '@[A-Z_]*@' "$PKG_POSTINSTALL"; then
  die "pkg: unsubstituted placeholder left in the installer scripts"
fi
grep -q "VERSION=\"$VERSION\"" "$PKG_POSTINSTALL" || die "pkg: postinstall does not carry the expected version"

PKG_APP="$(find "$PKG_EXPAND" -type d -name "$GAME_BUNDLE_NAME" -not -path '*/Contents/*' -print | sed -n '1p')"
PKG_UNINSTALLER="$(find "$PKG_EXPAND" -type d -name "$UNINSTALLER_BUNDLE_NAME" -not -path '*/Contents/*' -print | sed -n '1p')"
[ -n "$PKG_APP" ] || die "pkg: $GAME_BUNDLE_NAME not found in the expanded payload"
[ -n "$PKG_UNINSTALLER" ] || die "pkg: $UNINSTALLER_BUNDLE_NAME not found in the expanded payload"
check_app_bundle "$PKG_APP" "pkg payload"
check_uninstaller_bundle "$PKG_UNINSTALLER" "pkg payload"
if [ "$REQUIRE_NOTARIZED" = 1 ]; then
  pkgutil --check-signature "$PKG" >"$SMOKE_TMP/pkg-signature.log" 2>&1 || {
    show_file "$SMOKE_TMP/pkg-signature.log"
    die "pkg: pkgutil --check-signature failed"
  }
  xcrun stapler validate "$PKG" >"$SMOKE_TMP/pkg-stapler.log" 2>&1 || {
    show_file "$SMOKE_TMP/pkg-stapler.log"
    die "pkg: stapler validate failed"
  }
  spctl -a -vvv -t install "$PKG" >"$SMOKE_TMP/pkg-spctl.log" 2>&1 || {
    show_file "$SMOKE_TMP/pkg-spctl.log"
    die "pkg: spctl assessment failed"
  }
  printf '  ok  pkg is signed, notarized and stapled\n'
fi

# ---------------------------------------------------------------------------
# .dmg
# ---------------------------------------------------------------------------
log "Checking $DMG"
SMOKE_MOUNT="$SMOKE_TMP/dmg-mount"
mkdir -p "$SMOKE_MOUNT"
if ! hdiutil attach -nobrowse -readonly -noautoopen -mountpoint "$SMOKE_MOUNT" "$DMG" >"$SMOKE_TMP/hdiutil-attach.log" 2>&1; then
  show_file "$SMOKE_TMP/hdiutil-attach.log"
  die "hdiutil attach failed for $DMG"
fi
[ -d "$SMOKE_MOUNT/$GAME_BUNDLE_NAME" ] || die "dmg: $GAME_BUNDLE_NAME is missing"
[ -d "$SMOKE_MOUNT/$UNINSTALLER_BUNDLE_NAME" ] || die "dmg: $UNINSTALLER_BUNDLE_NAME is missing"
[ -L "$SMOKE_MOUNT/Applications" ] || die "dmg: the Applications symlink is missing"
[ "$(readlink "$SMOKE_MOUNT/Applications")" = "/Applications" ] || die "dmg: the Applications symlink does not point at /Applications"
[ -s "$SMOKE_MOUNT/README.txt" ] || die "dmg: README.txt is missing or empty"
grep -q "$VERSION" "$SMOKE_MOUNT/README.txt" || die "dmg: README.txt does not mention version $VERSION"
grep -q 'bootstrap.json' "$SMOKE_MOUNT/README.txt" || die "dmg: README.txt does not explain where bootstrap.json lives"
check_app_bundle "$SMOKE_MOUNT/$GAME_BUNDLE_NAME" "dmg"
check_uninstaller_bundle "$SMOKE_MOUNT/$UNINSTALLER_BUNDLE_NAME" "dmg"
if [ "$REQUIRE_NOTARIZED" = 1 ]; then
  codesign --verify --verbose=2 "$DMG" >"$SMOKE_TMP/dmg-codesign.log" 2>&1 || {
    show_file "$SMOKE_TMP/dmg-codesign.log"
    die "dmg: codesign --verify failed"
  }
  xcrun stapler validate "$DMG" >"$SMOKE_TMP/dmg-stapler.log" 2>&1 || {
    show_file "$SMOKE_TMP/dmg-stapler.log"
    die "dmg: stapler validate failed"
  }
  spctl -a -vvv -t open --context context:primary-signature "$DMG" >"$SMOKE_TMP/dmg-spctl.log" 2>&1 || {
    show_file "$SMOKE_TMP/dmg-spctl.log"
    die "dmg: spctl assessment failed"
  }
  printf '  ok  dmg is signed, notarized and stapled\n'
fi
if ! hdiutil detach "$SMOKE_MOUNT" -quiet >/dev/null 2>&1; then
  hdiutil detach "$SMOKE_MOUNT" -force -quiet >/dev/null 2>&1 || die "hdiutil detach failed for $SMOKE_MOUNT"
fi
SMOKE_MOUNT=""
printf '  ok  dmg contents: app, uninstaller, Applications symlink, README.txt\n'

# ---------------------------------------------------------------------------
# .app.zip
# ---------------------------------------------------------------------------
if [ ! -f "$APP_ZIP" ]; then
  if [ "$APP_ZIP_EXPLICIT" = 1 ]; then
    die "app zip not found: $APP_ZIP"
  fi
  warn "app zip not found at $APP_ZIP; skipping its check"
else
  log "Checking $APP_ZIP"
  APPZIP_DIR="$SMOKE_TMP/appzip"
  mkdir -p "$APPZIP_DIR"
  ditto -x -k "$APP_ZIP" "$APPZIP_DIR" || die "failed to unpack $APP_ZIP"
  APPZIP_APP="$(find "$APPZIP_DIR" -maxdepth 3 -type d -name '*.app' -not -path '*/Contents/*' -print | sed -n '1p')"
  [ -n "$APPZIP_APP" ] || die "app zip does not contain an .app bundle"
  [ "$(basename "$APPZIP_APP")" = "$GAME_BUNDLE_NAME" ] || die "app zip bundle must be named $GAME_BUNDLE_NAME (found $(basename "$APPZIP_APP"))"
  check_app_bundle "$APPZIP_APP" "app zip"
  if [ "$REQUIRE_NOTARIZED" = 1 ]; then
    xcrun stapler validate "$APPZIP_APP" >"$SMOKE_TMP/appzip-stapler.log" 2>&1 || {
      show_file "$SMOKE_TMP/appzip-stapler.log"
      die "app zip: stapler validate failed for the app inside"
    }
    printf '  ok  app inside the zip is notarized and stapled\n'
  fi
fi

# ---------------------------------------------------------------------------
# Uninstaller in test mode (keep / delete / refusals) with temporary folders
# ---------------------------------------------------------------------------
log "Testing the uninstaller in test mode (temporary folders only)"
UNINSTALLER_SCRIPT="$PKG_UNINSTALLER/Contents/MacOS/uninstall"
[ -f "$UNINSTALLER_SCRIPT" ] || die "cannot find the uninstaller script for the test-mode checks"
mkdir -p "$SMOKE_TMP/home"

make_fake_game_app() {
  local app="$1"
  mkdir -p "$app/Contents/MacOS"
  cat >"$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleIdentifier</key>
	<string>com.sonya.adventures2</string>
	<key>CFBundleExecutable</key>
	<string>fake</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
</dict>
</plist>
PLIST
  printf '#!/bin/sh\nexit 0\n' >"$app/Contents/MacOS/fake"
  chmod 755 "$app/Contents/MacOS/fake"
}

make_fake_data_dir() {
  local dir="$1"
  mkdir -p "$dir/saves"
  printf '{"schema_version":1}\n' >"$dir/.sonya-data.json"
  printf '{"lang":"ru"}\n' >"$dir/settings.json"
  printf 'save\n' >"$dir/saves/slot1.txt"
}

write_bootstrap() {
  local file="$1" data_dir="$2"
  printf '{"schema_version": 1, "data_dir": "%s"}\n' "$data_dir" >"$file"
}

run_uninstaller() {
  # run_uninstaller <log> <args...>; HOME is redirected to a temp folder.
  local log="$1"
  shift
  HOME="$SMOKE_TMP/home" bash "$UNINSTALLER_SCRIPT" "$@" </dev/null >"$log" 2>&1
}

# --- keep data -------------------------------------------------------------
KEEP_DIR="$SMOKE_TMP/uninstall-keep"
KEEP_APP="$KEEP_DIR/Applications/Sonya Adventures.app"
KEEP_DATA="$KEEP_DIR/SonyaData"
KEEP_BOOT="$KEEP_DIR/bootstrap.json"
make_fake_game_app "$KEEP_APP"
make_fake_data_dir "$KEEP_DATA"
write_bootstrap "$KEEP_BOOT" "$KEEP_DATA"
if ! run_uninstaller "$SMOKE_TMP/keep.log" --test-mode --app-path "$KEEP_APP" --bootstrap "$KEEP_BOOT" --keep-data; then
  show_file "$SMOKE_TMP/keep.log"
  die "uninstaller --keep-data failed"
fi
[ ! -e "$KEEP_APP" ] || die "uninstaller --keep-data did not remove the app bundle"
[ -f "$KEEP_DATA/.sonya-data.json" ] && [ -f "$KEEP_DATA/settings.json" ] && [ -f "$KEEP_BOOT" ] ||
  die "uninstaller --keep-data removed data or bootstrap.json"
printf '  ok  uninstaller --keep-data: app removed, data and bootstrap kept\n'

# --- delete data -----------------------------------------------------------
DELETE_DIR="$SMOKE_TMP/uninstall-delete"
DELETE_APP="$DELETE_DIR/Applications/Sonya Adventures.app"
DELETE_DATA="$DELETE_DIR/SonyaData"
DELETE_BOOT="$DELETE_DIR/bootstrap.json"
make_fake_game_app "$DELETE_APP"
make_fake_data_dir "$DELETE_DATA"
write_bootstrap "$DELETE_BOOT" "$DELETE_DATA"
if ! run_uninstaller "$SMOKE_TMP/delete.log" --test-mode --app-path "$DELETE_APP" --bootstrap "$DELETE_BOOT" --delete-data; then
  show_file "$SMOKE_TMP/delete.log"
  die "uninstaller --delete-data failed"
fi
[ ! -e "$DELETE_APP" ] || die "uninstaller --delete-data did not remove the app bundle"
[ ! -e "$DELETE_DATA" ] || die "uninstaller --delete-data did not remove the data directory"
[ ! -e "$DELETE_BOOT" ] || die "uninstaller --delete-data did not remove bootstrap.json"
printf '  ok  uninstaller --delete-data: app, data directory and bootstrap removed\n'

# --- refuses a data directory without the marker ----------------------------
NOMARK_DIR="$SMOKE_TMP/uninstall-nomarker"
NOMARK_APP="$NOMARK_DIR/Applications/Sonya Adventures.app"
NOMARK_DATA="$NOMARK_DIR/NotSonyaData"
NOMARK_BOOT="$NOMARK_DIR/bootstrap.json"
make_fake_game_app "$NOMARK_APP"
mkdir -p "$NOMARK_DATA"
printf '{"lang":"ru"}\n' >"$NOMARK_DATA/settings.json"
write_bootstrap "$NOMARK_BOOT" "$NOMARK_DATA"
if run_uninstaller "$SMOKE_TMP/nomarker.log" --test-mode --app-path "$NOMARK_APP" --bootstrap "$NOMARK_BOOT" --delete-data; then
  show_file "$SMOKE_TMP/nomarker.log"
  die "uninstaller must refuse to delete a directory without .sonya-data.json"
fi
[ -f "$NOMARK_DATA/settings.json" ] && [ -f "$NOMARK_BOOT" ] ||
  die "uninstaller removed a data directory without the .sonya-data.json marker"
printf '  ok  uninstaller refuses a directory without .sonya-data.json\n'

# --- refuses a relative data path -------------------------------------------
REL_DIR="$SMOKE_TMP/uninstall-relative"
REL_APP="$REL_DIR/Applications/Sonya Adventures.app"
REL_DATA="$REL_DIR/SonyaData"
REL_BOOT="$REL_DIR/bootstrap.json"
make_fake_game_app "$REL_APP"
make_fake_data_dir "$REL_DATA"
write_bootstrap "$REL_BOOT" "SonyaData"
if ( cd "$REL_DIR" && run_uninstaller "$SMOKE_TMP/relative.log" --test-mode --app-path "$REL_APP" --bootstrap "$REL_BOOT" --delete-data ); then
  show_file "$SMOKE_TMP/relative.log"
  die "uninstaller must refuse a relative data_dir path"
fi
[ -f "$REL_DATA/.sonya-data.json" ] && [ -f "$REL_BOOT" ] || die "uninstaller deleted data for a relative data_dir path"
printf '  ok  uninstaller refuses a relative data_dir path\n'

# --- refuses a non-normalised path ("..", ".") ------------------------------
DOTS_DIR="$SMOKE_TMP/uninstall-dots"
DOTS_APP="$DOTS_DIR/Applications/Sonya Adventures.app"
DOTS_DATA="$DOTS_DIR/precious"
DOTS_BOOT="$DOTS_DIR/bootstrap.json"
make_fake_game_app "$DOTS_APP"
make_fake_data_dir "$DOTS_DATA"
write_bootstrap "$DOTS_BOOT" "$DOTS_DIR/./precious"
if run_uninstaller "$SMOKE_TMP/dots.log" --test-mode --app-path "$DOTS_APP" --bootstrap "$DOTS_BOOT" --delete-data; then
  show_file "$SMOKE_TMP/dots.log"
  die "uninstaller must refuse a non-normalised data_dir path ('.'/'..')"
fi
[ -f "$DOTS_DATA/.sonya-data.json" ] && [ -f "$DOTS_BOOT" ] || die "uninstaller deleted data for a non-normalised data_dir path"
printf '  ok  uninstaller refuses a non-normalised data_dir path\n'

# --- refuses to delete a bundle with another identifier ---------------------
FOREIGN_DIR="$SMOKE_TMP/uninstall-foreign"
FOREIGN_APP="$FOREIGN_DIR/Applications/Other.app"
mkdir -p "$FOREIGN_APP/Contents/MacOS"
cat >"$FOREIGN_APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleIdentifier</key>
	<string>com.example.other</string>
</dict>
</plist>
PLIST
if run_uninstaller "$SMOKE_TMP/foreign.log" --test-mode --app-path "$FOREIGN_APP" --keep-data; then
  show_file "$SMOKE_TMP/foreign.log"
  die "uninstaller must refuse to remove a bundle with a foreign CFBundleIdentifier"
fi
[ -d "$FOREIGN_APP" ] || die "uninstaller removed a bundle with a foreign CFBundleIdentifier"
printf '  ok  uninstaller refuses to remove a foreign app bundle\n'

# --- usage errors -----------------------------------------------------------
if run_uninstaller "$SMOKE_TMP/usage1.log" --test-mode --delete-data; then
  die "uninstaller --test-mode without --app-path must fail"
fi
if run_uninstaller "$SMOKE_TMP/usage2.log" --test-mode --app-path "$SMOKE_TMP/none" --delete-data; then
  die "uninstaller --test-mode --delete-data without --bootstrap must fail"
fi
printf '  ok  uninstaller test-mode usage validation\n'

# --- missing bootstrap: nothing to delete, success --------------------------
NOBOOT_DIR="$SMOKE_TMP/uninstall-nobootstrap"
NOBOOT_APP="$NOBOOT_DIR/Applications/Sonya Adventures.app"
make_fake_game_app "$NOBOOT_APP"
if ! run_uninstaller "$SMOKE_TMP/nobootstrap.log" --test-mode --app-path "$NOBOOT_APP" --bootstrap "$NOBOOT_DIR/missing/bootstrap.json" --delete-data; then
  show_file "$SMOKE_TMP/nobootstrap.log"
  die "uninstaller --delete-data must succeed when bootstrap.json is absent"
fi
[ ! -e "$NOBOOT_APP" ] || die "uninstaller did not remove the app when bootstrap.json was absent"
printf '  ok  uninstaller --delete-data without bootstrap.json: app removed, nothing else to do\n'

log "macOS smoke checks passed"
