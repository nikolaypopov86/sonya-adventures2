#!/usr/bin/env bash
# Builds the macOS release artifacts (universal .app inside a .pkg, a .dmg and
# an .app.zip). Runs natively on macOS (Apple Silicon or Intel) and is driven by
# tools/release.sh; all inputs are environment variables.
#
# Artifacts written to $DIST_DIR (default $ROOT/dist/$VERSION):
#   sonya-adventures-<v>-macos-universal.pkg      Installer (app + uninstaller)
#   sonya-adventures-<v>-macos-universal.dmg      Drag-to-Applications image
#   sonya-adventures-<v>-macos-universal.app.zip  App bundle for testers
# Each file is recorded with record_artifact (platform macos, arch universal,
# kind pkg/dmg/appzip, signed/notarized true/false) only after it passed the
# structural smoke checks in tools/release/macos/smoke.sh.
#
# Inputs (see tools/release/common.sh): ROOT, VERSION, DIST_DIR,
# MANIFEST_PARTS_DIR, RELEASE_SIGN, RELEASE_REQUIRE_SIGNING.
#
# macOS-specific inputs:
#   GODOT_BIN                    Godot 4.8 executable (auto-detected when unset;
#                                release.sh sets it to "godot" or a .app path)
#   MACOS_PRESET                 export preset name (default: macOS)
#   MACOS_MIN_SYSTEM_VERSION     LSMinimumSystemVersion + pkg minimum (11.0)
#   MACOS_SIGN_IDENTITY          "Developer ID Application: ..." (or SHA-1)
#   MACOS_INSTALLER_IDENTITY     "Developer ID Installer: ..." (or SHA-1)
#   MACOS_TEAM_ID                Apple team id (Apple ID notarization route)
#   MACOS_NOTARY_KEY_ID          App Store Connect API key id
#   MACOS_NOTARY_ISSUER_ID       App Store Connect issuer id
#   MACOS_NOTARY_KEY             path to the .p8 key, the key content itself,
#                                or its base64 encoding (never printed)
#   MACOS_NOTARY_APPLE_ID        Apple ID for the Apple ID route (alias MACOS_APPLE_ID)
#   MACOS_NOTARY_PASSWORD        app-specific password (alias MACOS_NOTARY_APP_PASSWORD)
#   MACOS_NOTARY_KEYCHAIN_PROFILE  notarytool keychain profile (alternative)
#   MACOS_RUN_SMOKE              1 (default) -> run smoke.sh on staged artifacts
#                                before publishing; 0 -> skip
#
# Signing rules:
#   * Signing (and notarization) is attempted only when RELEASE_SIGN=1 (or
#     RELEASE_REQUIRE_SIGNING=1). The identity must be present in a keychain.
#   * RELEASE_REQUIRE_SIGNING=1 fails when an identity, the installer identity
#     or notarization credentials are missing.
#   * Without credentials the app is ad-hoc signed (arm64 macOS requires at
#     least an ad-hoc signature), the .pkg/.dmg stay unsigned and the manifest
#     records signed=false / notarized=false with an explicit warning.
#   * Secrets are never echoed. notarytool output is written to a log under the
#     temporary work directory only.
#
# Limitations: the standard Installer cannot target an arbitrary folder; the
# .pkg offers /Applications (all users) and ~/Applications (current user), and
# the .dmg allows dragging the app anywhere.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tools/release/common.sh
. "$SCRIPT_DIR/common.sh"

: "${ROOT:?tools/release/common.sh must export ROOT}"
: "${VERSION:?tools/release/common.sh must export VERSION}"
export ROOT VERSION

PYTHON="${PYTHON:-python3}"
RELEASE_DIR="$ROOT/tools/release"
MACOS_RELEASE_DIR="$RELEASE_DIR/macos"
UNINSTALLER_SRC_DIR="$ROOT/tools/uninstaller/macos"
ICON_ICNS="$ROOT/godot/icons/icon.icns"
GEN_ICONS="$RELEASE_DIR/gen_icons.py"
GODOT_PROJECT="$ROOT/godot"
MACOS_PRESET="${MACOS_PRESET:-macOS}"
MACOS_MIN_SYSTEM_VERSION="${MACOS_MIN_SYSTEM_VERSION:-11.0}"

GAME_BUNDLE_NAME="Sonya Adventures.app"
GAME_DISPLAY_NAME="Sonya Adventures"
GAME_BUNDLE_ID="com.sonya.adventures2"
UNINSTALLER_BUNDLE_NAME="Uninstall Sonya Adventures.app"
PKG_ID="com.sonya.adventures2.pkg"

PKG_NAME="sonya-adventures-$VERSION-macos-universal.pkg"
DMG_NAME="sonya-adventures-$VERSION-macos-universal.dmg"
APP_ZIP_NAME="sonya-adventures-$VERSION-macos-universal.app.zip"

DIST_DIR="${DIST_DIR:-$ROOT/dist/$VERSION}"
export DIST_DIR
mkdir -p "$DIST_DIR"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/sonya-macos.XXXXXX")"
WORK="$(cd "$WORK" && pwd -P)"
LOG_DIR="$WORK/logs"
mkdir -p "$LOG_DIR"
DMG_MOUNT=""
cleanup() {
  if [ -n "${DMG_MOUNT:-}" ] && [ -d "${DMG_MOUNT:-}" ]; then
    hdiutil detach "$DMG_MOUNT" -quiet >/dev/null 2>&1 || hdiutil detach "$DMG_MOUNT" -force -quiet >/dev/null 2>&1 || true
  fi
  if [ -n "${WORK:-}" ] && [ -d "${WORK:-}" ]; then
    rm -rf "$WORK"
  fi
}
trap cleanup EXIT

show_log() {
  local file="$1"
  [ -f "$file" ] || return 0
  printf -- '---- last lines of %s ----\n' "$file" >&2
  tail -n 40 "$file" >&2 || true
  printf -- '-----------------------------\n' >&2
}

# ---------------------------------------------------------------------------
# 1. Host, tools, Godot, signing mode
# ---------------------------------------------------------------------------
[ "$(uname -s)" = "Darwin" ] || die "macos.sh runs only on macOS (host: $(uname -s))"

for tool in go lipo ditto unzip codesign pkgutil pkgbuild productbuild hdiutil file plutil xcrun security; do
  require_cmd "$tool"
done
require_cmd "$PYTHON"

log "macOS artifacts for Sonya Adventures $VERSION"
printf '  Root:     %s\n' "$ROOT"
printf '  Dist:     %s\n' "$DIST_DIR"
printf '  Manifest: %s\n' "$MANIFEST_PARTS_DIR"
printf '  Work:     %s\n' "$WORK"

if [ -z "${GODOT_BIN:-}" ]; then
  for candidate in "$(command -v godot 2>/dev/null || true)" \
    "/Applications/Godot.app/Contents/MacOS/Godot" \
    "$HOME/Applications/Godot.app/Contents/MacOS/Godot" \
    "$HOME/Downloads/Godot.app/Contents/MacOS/Godot" \
    "/opt/homebrew/bin/godot"; do
    if [ -n "$candidate" ] && [ -x "$candidate" ]; then
      GODOT_BIN="$candidate"
      break
    fi
  done
fi
if [ -n "${GODOT_BIN:-}" ] && [ ! -x "$GODOT_BIN" ]; then
  resolved="$(command -v "$GODOT_BIN" 2>/dev/null || true)"
  if [ -n "$resolved" ] && [ -x "$resolved" ]; then
    GODOT_BIN="$resolved"
  fi
fi
[ -n "${GODOT_BIN:-}" ] && [ -x "$GODOT_BIN" ] || die "Godot 4.8 not found (GODOT_BIN='${GODOT_BIN:-}'). Set GODOT_BIN=/path/to/Godot."
GODOT_VERSION="$("$GODOT_BIN" --version 2>/dev/null | head -n 1 || true)"
case "$GODOT_VERSION" in
  4.8*) printf '  Godot:    %s (%s)\n' "$GODOT_BIN" "$GODOT_VERSION" ;;
  *) die "Godot 4.8 is required, found '${GODOT_VERSION:-unknown}' at $GODOT_BIN" ;;
esac
printf '  Go:       %s\n' "$(go version 2>/dev/null || printf 'unknown')"

identity_available() {
  local identity="$1" purpose="$2" listing=""
  [ -n "$identity" ] || return 1
  if [ "$purpose" = "codesigning" ]; then
    listing="$(security find-identity -v -p codesigning 2>/dev/null || true)"
  else
    listing="$(security find-identity -v 2>/dev/null || true)"
  fi
  case "$listing" in
    *"$identity"*) return 0 ;;
    *) return 1 ;;
  esac
}

REQUIRE_SIGNING=0
if [ "${RELEASE_REQUIRE_SIGNING:-0}" = "1" ]; then
  REQUIRE_SIGNING=1
fi

MACOS_SIGN_IDENTITY="${MACOS_SIGN_IDENTITY:-}"
MACOS_INSTALLER_IDENTITY="${MACOS_INSTALLER_IDENTITY:-}"
SIGN_APP=0
if [ "${RELEASE_SIGN:-0}" = "1" ] || [ "$REQUIRE_SIGNING" = 1 ]; then
  if [ -z "$MACOS_SIGN_IDENTITY" ]; then
    if [ "$REQUIRE_SIGNING" = 1 ]; then
      die "signing is required (RELEASE_REQUIRE_SIGNING=1) but MACOS_SIGN_IDENTITY is not set"
    fi
    warn "RELEASE_SIGN=1 but MACOS_SIGN_IDENTITY is not set: building unsigned artifacts"
  elif ! identity_available "$MACOS_SIGN_IDENTITY" codesigning; then
    if [ "$REQUIRE_SIGNING" = 1 ]; then
      die "signing is required but no code-signing identity matches MACOS_SIGN_IDENTITY in any keychain (check: security find-identity -v -p codesigning)"
    fi
    warn "MACOS_SIGN_IDENTITY was not found among the code-signing identities; building unsigned artifacts"
  else
    SIGN_APP=1
  fi
elif [ -n "$MACOS_SIGN_IDENTITY" ]; then
  warn "MACOS_SIGN_IDENTITY is set but signing was not requested (RELEASE_SIGN=0): building unsigned artifacts"
fi

SIGN_PKG=0
if [ "$SIGN_APP" = 1 ]; then
  if [ -z "$MACOS_INSTALLER_IDENTITY" ]; then
    if [ "$REQUIRE_SIGNING" = 1 ]; then
      die "signing is required but MACOS_INSTALLER_IDENTITY is not set"
    fi
    warn "MACOS_INSTALLER_IDENTITY is not set: the .pkg will stay unsigned and will not be notarized"
  elif ! identity_available "$MACOS_INSTALLER_IDENTITY" any; then
    if [ "$REQUIRE_SIGNING" = 1 ]; then
      die "signing is required but no identity matches MACOS_INSTALLER_IDENTITY in any keychain"
    fi
    warn "MACOS_INSTALLER_IDENTITY was not found among the signing identities; the .pkg will stay unsigned and will not be notarized"
  else
    SIGN_PKG=1
  fi
fi

# Notarization credentials (never print their values).
NOTARIZE=0
NOTARY_ARGS=()
NOTARY_KEY_FILE=""
NOTARY_KEYCHAIN_PROFILE="${MACOS_NOTARY_KEYCHAIN_PROFILE:-}"
NOTARY_KEY_RAW="${MACOS_NOTARY_KEY:-}"
NOTARY_KEY_ID="${MACOS_NOTARY_KEY_ID:-}"
NOTARY_ISSUER_ID="${MACOS_NOTARY_ISSUER_ID:-}"
NOTARY_APPLE_ID="${MACOS_NOTARY_APPLE_ID:-${MACOS_APPLE_ID:-}}"
NOTARY_PASSWORD="${MACOS_NOTARY_PASSWORD:-${MACOS_NOTARY_APP_PASSWORD:-}}"
NOTARY_TEAM_ID="${MACOS_TEAM_ID:-}"

prepare_notary_key() {
  local raw="$NOTARY_KEY_RAW"
  case "$raw" in
    "~/"*) raw="$HOME/${raw#\~/}" ;;
  esac
  if [ -f "$raw" ]; then
    NOTARY_KEY_FILE="$raw"
    return 0
  fi
  NOTARY_KEY_FILE="$WORK/notary-key.p8"
  ( umask 077; printf '%b' "$NOTARY_KEY_RAW" >"$NOTARY_KEY_FILE" )
  if ! grep -q 'BEGIN' "$NOTARY_KEY_FILE" 2>/dev/null; then
    # Maybe the secret is base64-encoded .p8 content.
    if printf '%s' "$NOTARY_KEY_RAW" | base64 -D >"$NOTARY_KEY_FILE.decoded" 2>/dev/null &&
      grep -q 'BEGIN' "$NOTARY_KEY_FILE.decoded" 2>/dev/null; then
      mv "$NOTARY_KEY_FILE.decoded" "$NOTARY_KEY_FILE"
      chmod 600 "$NOTARY_KEY_FILE"
    else
      rm -f "$NOTARY_KEY_FILE.decoded"
    fi
  fi
  grep -q 'BEGIN' "$NOTARY_KEY_FILE" 2>/dev/null || return 1
  return 0
}

NOTARY_PROBLEM=""
if [ "$SIGN_APP" = 1 ]; then
  if [ -n "$NOTARY_KEYCHAIN_PROFILE" ]; then
    NOTARIZE=1
    NOTARY_ARGS=(--keychain-profile "$NOTARY_KEYCHAIN_PROFILE")
  elif [ -n "$NOTARY_KEY_RAW" ] && [ -n "$NOTARY_KEY_ID" ] && [ -n "$NOTARY_ISSUER_ID" ]; then
    if prepare_notary_key; then
      NOTARIZE=1
      NOTARY_ARGS=(--key "$NOTARY_KEY_FILE" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID")
    else
      NOTARY_PROBLEM="MACOS_NOTARY_KEY is neither a readable .p8 file nor valid key content"
    fi
  elif [ -n "$NOTARY_APPLE_ID" ] && [ -n "$NOTARY_PASSWORD" ] && [ -n "$NOTARY_TEAM_ID" ]; then
    NOTARIZE=1
    NOTARY_ARGS=(--apple-id "$NOTARY_APPLE_ID" --password "$NOTARY_PASSWORD" --team-id "$NOTARY_TEAM_ID")
  else
    NOTARY_PROBLEM="set MACOS_NOTARY_KEY + MACOS_NOTARY_KEY_ID + MACOS_NOTARY_ISSUER_ID, or MACOS_NOTARY_APPLE_ID + MACOS_NOTARY_PASSWORD + MACOS_TEAM_ID, or MACOS_NOTARY_KEYCHAIN_PROFILE"
  fi
  if [ "$NOTARIZE" = 0 ]; then
    if [ "$REQUIRE_SIGNING" = 1 ]; then
      die "notarization is required by RELEASE_REQUIRE_SIGNING=1 but credentials are missing/incomplete: $NOTARY_PROBLEM"
    fi
    warn "notarization credentials are missing/incomplete ($NOTARY_PROBLEM): artifacts will be signed but NOT notarized"
  fi
fi

if [ "$SIGN_APP" = 1 ]; then
  printf '  Signing:  Developer ID Application; pkg signing: %s; notarization: %s\n' \
    "$(if [ "$SIGN_PKG" = 1 ]; then printf 'yes'; else printf 'no'; fi)" \
    "$(if [ "$NOTARIZE" = 1 ]; then printf 'yes'; else printf 'no'; fi)"
else
  warn "building UNSIGNED macOS artifacts (ad-hoc code signature only): Gatekeeper will warn users and the manifest will record signed=false / notarized=false"
fi

# ---------------------------------------------------------------------------
# 2. Version and icon
# ---------------------------------------------------------------------------
log "Version and icon check"
[ -f "$GEN_ICONS" ] || die "missing $GEN_ICONS"
"$PYTHON" "$GEN_ICONS" --check || die "icon check failed: $PYTHON tools/release/gen_icons.py --check"
[ -f "$ICON_ICNS" ] || die "missing $ICON_ICNS (run: $PYTHON tools/release/gen_icons.py)"
[ -d "$UNINSTALLER_SRC_DIR" ] || die "missing $UNINSTALLER_SRC_DIR"
for template in Distribution.xml README.txt preinstall postinstall; do
  [ -f "$MACOS_RELEASE_DIR/$template" ] || die "missing template $MACOS_RELEASE_DIR/$template"
done
[ -f "$MACOS_RELEASE_DIR/smoke.sh" ] || die "missing $MACOS_RELEASE_DIR/smoke.sh"
printf '  Version:  %s\n  Icon:     %s\n' "$VERSION" "$ICON_ICNS"

# ---------------------------------------------------------------------------
# 3. Universal Go sidecar (darwin/arm64 + darwin/amd64, merged with lipo)
# ---------------------------------------------------------------------------
log "Building the universal sidecar (darwin/arm64 + darwin/amd64)"
SIDECAR_DIR="$WORK/sidecar"
mkdir -p "$SIDECAR_DIR"
build_sidecar() {
  local goarch="$1" out="$2"
  printf '  go build ./cmd/sonya-server -> darwin/%s\n' "$goarch"
  ( cd "$ROOT" && CGO_ENABLED=0 GOOS=darwin GOARCH="$goarch" go build -trimpath \
    -ldflags "-s -w -X main.version=${VERSION}" -o "$out" ./cmd/sonya-server ) ||
    die "Go sidecar build failed for darwin/$goarch"
}
build_sidecar arm64 "$SIDECAR_DIR/sonya-server.arm64"
build_sidecar amd64 "$SIDECAR_DIR/sonya-server.amd64"
lipo -create -output "$SIDECAR_DIR/sonya-server" \
  "$SIDECAR_DIR/sonya-server.arm64" "$SIDECAR_DIR/sonya-server.amd64" || die "lipo -create failed"
chmod 755 "$SIDECAR_DIR/sonya-server"
SIDECAR_LIPO_INFO="$(lipo -info "$SIDECAR_DIR/sonya-server" 2>&1 || true)"
SIDECAR_FILE_INFO="$(file -b "$SIDECAR_DIR/sonya-server" 2>&1 || true)"
printf '  lipo -info: %s\n' "$SIDECAR_LIPO_INFO"
case " $SIDECAR_LIPO_INFO " in
  *" arm64 "*) ;;
  *) die "universal sidecar is missing the arm64 slice: $SIDECAR_LIPO_INFO" ;;
esac
case " $SIDECAR_LIPO_INFO " in
  *" x86_64 "*) ;;
  *) die "universal sidecar is missing the x86_64 slice: $SIDECAR_LIPO_INFO" ;;
esac
case "$SIDECAR_FILE_INFO" in
  *Mach-O*universal*) ;;
  *) die "sidecar is not a Mach-O universal binary: $SIDECAR_FILE_INFO" ;;
esac

# ---------------------------------------------------------------------------
# 4. Godot import and macOS export
# ---------------------------------------------------------------------------
log "Importing Godot assets"
IMPORT_LOG="$LOG_DIR/godot-import.log"
if ! "$GODOT_BIN" --headless --path "$GODOT_PROJECT" --import >"$IMPORT_LOG" 2>&1; then
  show_log "$IMPORT_LOG"
  die "Godot asset import failed"
fi

log "Exporting preset '$MACOS_PRESET' (release)"
EXPORT_DIR="$WORK/godot-export"
mkdir -p "$EXPORT_DIR"
EXPORT_ZIP="$EXPORT_DIR/Sonya Adventures.zip"
EXPORT_LOG="$LOG_DIR/godot-export.log"
if ! "$GODOT_BIN" --headless --path "$GODOT_PROJECT" --export-release "$MACOS_PRESET" "$EXPORT_ZIP" >"$EXPORT_LOG" 2>&1; then
  show_log "$EXPORT_LOG"
  die "Godot macOS export failed (preset '$MACOS_PRESET'; are the Godot 4.8 export templates installed?)"
fi
if [ ! -s "$EXPORT_ZIP" ]; then
  show_log "$EXPORT_LOG"
  die "Godot export reported success but did not produce $EXPORT_ZIP"
fi
printf '  Exported: %s (%s bytes)\n' "$EXPORT_ZIP" "$(wc -c <"$EXPORT_ZIP" | tr -d ' ')"

# ---------------------------------------------------------------------------
# 5. Unpack and normalise the app bundle
# ---------------------------------------------------------------------------
log "Unpacking and normalising $GAME_BUNDLE_NAME"
UNPACK_DIR="$WORK/unpack"
mkdir -p "$UNPACK_DIR"
ditto -x -k "$EXPORT_ZIP" "$UNPACK_DIR" || die "failed to unpack $EXPORT_ZIP"

APP_SRC=""
APP_COUNT=0
while IFS= read -r -d '' bundle; do
  APP_COUNT=$((APP_COUNT + 1))
  APP_SRC="$bundle"
done < <(find "$UNPACK_DIR" -maxdepth 4 -type d -name '*.app' -not -path '*/Contents/*' -print0)
if [ "$APP_COUNT" -ne 1 ]; then
  die "expected exactly one .app bundle in the Godot export, found $APP_COUNT"
fi
APP_DIR="$WORK/app"
mkdir -p "$APP_DIR"
APP="$APP_DIR/$GAME_BUNDLE_NAME"
if [ "$APP_SRC" != "$APP" ]; then
  mv "$APP_SRC" "$APP" || die "failed to rename '$APP_SRC' to '$APP'"
fi
printf '  Source bundle: %s\n' "$APP_SRC"

INFO_PLIST="$APP/Contents/Info.plist"
[ -f "$INFO_PLIST" ] || die "exported bundle has no Contents/Info.plist: $APP"

plist_read() {
  /usr/bin/plutil -extract "$2" raw -o - "$1" 2>/dev/null || true
}

OLD_EXEC="$(plist_read "$INFO_PLIST" CFBundleExecutable)"
[ -n "$OLD_EXEC" ] || die "CFBundleExecutable is missing in $INFO_PLIST"
[ -f "$APP/Contents/MacOS/$OLD_EXEC" ] || die "CFBundleExecutable '$OLD_EXEC' was not found in $APP/Contents/MacOS"
if [ "$OLD_EXEC" != "sonya-adventures" ]; then
  mv "$APP/Contents/MacOS/$OLD_EXEC" "$APP/Contents/MacOS/sonya-adventures" || die "failed to rename the game executable"
fi
chmod 755 "$APP/Contents/MacOS/sonya-adventures"

# Normalise Info.plist (version, icon, bundle id, display name, category, ...).
"$PYTHON" - "$INFO_PLIST" "$VERSION" "$MACOS_MIN_SYSTEM_VERSION" "$GAME_BUNDLE_ID" "$GAME_DISPLAY_NAME" <<'PY' || die "failed to normalise $INFO_PLIST"
import plistlib
import sys

path, version, min_os, bundle_id, display_name = sys.argv[1:6]
with open(path, "rb") as fh:
    info = plistlib.load(fh)
info["CFBundleExecutable"] = "sonya-adventures"
info["CFBundleIdentifier"] = bundle_id
info["CFBundleName"] = display_name
info["CFBundleDisplayName"] = display_name
info["CFBundleIconFile"] = "icon.icns"
info["CFBundleShortVersionString"] = version
info["CFBundleVersion"] = version
info["CFBundleInfoDictionaryVersion"] = "6.0"
info["CFBundlePackageType"] = "APPL"
info["LSMinimumSystemVersion"] = min_os
info["NSHighResolutionCapable"] = True
info["LSApplicationCategoryType"] = "public.app-category.games"
info.setdefault("CFBundleDevelopmentRegion", "ru")
with open(path, "wb") as fh:
    plistlib.dump(info, fh, fmt=plistlib.FMT_XML, sort_keys=False)
PY

# Icon: the preset points at res://icons/icon.icns, but make sure the bundle
# carries it even if the export did not copy it.
RESOURCES_DIR="$APP/Contents/Resources"
mkdir -p "$RESOURCES_DIR"
# Godot looks for the project PCK at Contents/Resources/<CFBundleExecutable>.pck.
# The export names it after the original executable/project, so rename it
# together with the executable (otherwise the app shows "Couldn't load project
# data ... Is the pck file missing?" after installing from the .pkg/.dmg).
NEW_PCK="$RESOURCES_DIR/sonya-adventures.pck"
OLD_PCK="$RESOURCES_DIR/$OLD_EXEC.pck"
if [ "$OLD_EXEC" != "sonya-adventures" ] && [ -f "$OLD_PCK" ] && [ ! -f "$NEW_PCK" ]; then
  mv "$OLD_PCK" "$NEW_PCK" || die "failed to rename $OLD_EXEC.pck to sonya-adventures.pck"
fi
if [ ! -f "$NEW_PCK" ]; then
  for _pck_candidate in "$RESOURCES_DIR"/*.pck; do
    [ -f "$_pck_candidate" ] || continue
    if [ "$_pck_candidate" != "$NEW_PCK" ]; then
      mv "$_pck_candidate" "$NEW_PCK" || die "failed to rename $_pck_candidate to sonya-adventures.pck"
    fi
    break
  done
fi
[ -s "$NEW_PCK" ] || die "Contents/Resources/sonya-adventures.pck is missing: the Godot macOS export must ship the PCK named after CFBundleExecutable (sonya-adventures.pck)"
printf '  PCK: Contents/Resources/sonya-adventures.pck (%s bytes)\n' "$(wc -c <"$NEW_PCK" | tr -d ' ')"
if [ ! -f "$RESOURCES_DIR/icon.icns" ]; then
  cp "$ICON_ICNS" "$RESOURCES_DIR/icon.icns" || die "failed to copy icon.icns into the app bundle"
  chmod 644 "$RESOURCES_DIR/icon.icns"
fi

# The sidecar must sit next to the game executable: ProcessSupervisor looks
# for "sonya-server" in the directory of OS.get_executable_path().
cp "$SIDECAR_DIR/sonya-server" "$APP/Contents/MacOS/sonya-server" || die "failed to copy the sidecar into the app bundle"
chmod 755 "$APP/Contents/MacOS/sonya-server"

# Debug leftovers that must not ship.
find "$APP" -name '.DS_Store' -type f -delete 2>/dev/null || true
find "$APP" -name '*.dSYM' -type d -prune -exec rm -rf {} + 2>/dev/null || true
find "$APP" -type f \( -name '*.map' -o -name '*.debug' \) -delete 2>/dev/null || true
xattr -cr "$APP" 2>/dev/null || true

[ -x "$APP/Contents/MacOS/sonya-adventures" ] || die "game executable is missing or not executable"
[ -x "$APP/Contents/MacOS/sonya-server" ] || die "sidecar is missing or not executable next to the game executable"
[ -f "$RESOURCES_DIR/icon.icns" ] || die "Contents/Resources/icon.icns is missing"
printf '  Bundle: %s\n  Executable: Contents/MacOS/sonya-adventures\n  Sidecar: Contents/MacOS/sonya-server\n' "$APP"

# ---------------------------------------------------------------------------
# 6. Uninstaller app bundle
# ---------------------------------------------------------------------------
log "Building $UNINSTALLER_BUNDLE_NAME"
UNINSTALLER="$APP_DIR/$UNINSTALLER_BUNDLE_NAME"
bash "$UNINSTALLER_SRC_DIR/build.sh" --output "$UNINSTALLER" --version "$VERSION" \
  --icon "$ICON_ICNS" --no-sign || die "failed to assemble the uninstaller app bundle"
plutil -lint "$UNINSTALLER/Contents/Info.plist" >/dev/null || die "uninstaller Info.plist is invalid"
[ -x "$UNINSTALLER/Contents/MacOS/uninstall" ] || die "uninstaller executable is missing"

# ---------------------------------------------------------------------------
# 7. Code signing (sidecar -> other Mach-O -> nested bundles -> app bundle)
# ---------------------------------------------------------------------------
sign_target() {
  local target="$1"
  if [ "$SIGN_APP" = 1 ]; then
    if ! codesign --force --timestamp --options runtime --sign "$MACOS_SIGN_IDENTITY" "$target" >"$LOG_DIR/codesign.log" 2>&1; then
      show_log "$LOG_DIR/codesign.log"
      die "codesign failed for $target (Developer ID Application identity; see: security find-identity -v -p codesigning)"
    fi
  else
    if ! codesign --force --sign - "$target" >"$LOG_DIR/codesign.log" 2>&1; then
      show_log "$LOG_DIR/codesign.log"
      die "ad-hoc codesign failed for $target"
    fi
  fi
}

# Signs everything inside a bundle, then the bundle itself.
sign_bundle() {
  local bundle="$1" f nested kind
  if [ -f "$bundle/Contents/MacOS/sonya-server" ]; then
    sign_target "$bundle/Contents/MacOS/sonya-server"
  fi
  while IFS= read -r -d '' f; do
    case "$f" in
      "$bundle/Contents/MacOS/sonya-server") continue ;;
    esac
    kind="$(file -b "$f" 2>/dev/null || true)"
    case "$kind" in
      *Mach-O*) sign_target "$f" ;;
    esac
  done < <(find "$bundle" -type f -print0)
  # Nested code bundles (frameworks, helper apps, XPC services): innermost first.
  while IFS= read -r nested; do
    [ -n "$nested" ] || continue
    sign_target "$nested"
  done < <(find "$bundle" -type d \( -name '*.framework' -o -name '*.app' -o -name '*.xpc' -o -name '*.appex' -o -name '*.bundle' \) -not -path "$bundle" -print 2>/dev/null | awk -F/ '{ print NF "\t" $0 }' | sort -rn | cut -f 2-)
  sign_target "$bundle"
}

verify_code() {
  local target="$1" out="$LOG_DIR/codesign-verify.log"
  if ! codesign --verify --deep --strict --verbose=2 "$target" >"$out" 2>&1; then
    show_log "$out"
    die "codesign verification failed for $target"
  fi
}

if [ "$SIGN_APP" = 1 ]; then
  log "Signing $GAME_BUNDLE_NAME and $UNINSTALLER_BUNDLE_NAME (Developer ID Application, hardened runtime, timestamp)"
else
  log "Ad-hoc signing $GAME_BUNDLE_NAME and $UNINSTALLER_BUNDLE_NAME (unsigned build)"
fi
sign_bundle "$APP"
verify_code "$APP"
sign_bundle "$UNINSTALLER"
verify_code "$UNINSTALLER"
if [ "$SIGN_APP" = 1 ]; then
  APP_SIGNED=1
else
  APP_SIGNED=0
fi
APP_NOTARIZED=0

notarize_file() {
  local path="$1" log_file
  log_file="$LOG_DIR/notary-$(basename "$path").log"
  printf '  notarytool submit %s (this can take a few minutes)\n' "$(basename "$path")"
  if ! xcrun notarytool submit "$path" ${NOTARY_ARGS[@]+"${NOTARY_ARGS[@]}"} --wait >"$log_file" 2>&1; then
    show_log "$log_file"
    die "notarytool submission failed for $(basename "$path")"
  fi
  if ! grep -q 'status: Accepted' "$log_file"; then
    show_log "$log_file"
    die "notarization was not accepted for $(basename "$path")"
  fi
}

if [ "$NOTARIZE" = 1 ]; then
  log "Notarizing $GAME_BUNDLE_NAME"
  ditto -c -k --keepParent "$APP" "$WORK/notarize-app.zip" || die "failed to create the app archive for notarization"
  notarize_file "$WORK/notarize-app.zip"
  xcrun stapler staple "$APP" || die "stapler could not attach the notarization ticket to $APP"
  xcrun stapler validate "$APP" || die "stapler validate failed for $APP"
  APP_NOTARIZED=1
  if ! spctl -a -vvv -t execute "$APP" >"$LOG_DIR/spctl-app.log" 2>&1; then
    warn "spctl assessment did not pass for the notarized app (Gatekeeper can be slow to pick up new tickets)"
    tail -n 5 "$LOG_DIR/spctl-app.log" >&2 || true
  fi
fi

# ---------------------------------------------------------------------------
# 8. .app.zip (from the final signed/notarized/stapled bundle)
# ---------------------------------------------------------------------------
OUT_DIR="$WORK/out"
mkdir -p "$OUT_DIR"
log "Creating $APP_ZIP_NAME"
APP_ZIP_OUT="$OUT_DIR/$APP_ZIP_NAME"
ditto -c -k --keepParent "$APP" "$APP_ZIP_OUT" || die "ditto failed to create $APP_ZIP_NAME"
[ -s "$APP_ZIP_OUT" ] || die "$APP_ZIP_NAME is empty"

# ---------------------------------------------------------------------------
# 9. .pkg (pkgbuild component + productbuild Distribution, Russian UI)
# ---------------------------------------------------------------------------
log "Building $PKG_NAME"
PKG_ROOT="$WORK/pkgroot"
PKG_APPS="$PKG_ROOT/Applications"
mkdir -p "$PKG_APPS"
ditto "$APP" "$PKG_APPS/$GAME_BUNDLE_NAME" || die "failed to stage the game app for the pkg"
ditto "$UNINSTALLER" "$PKG_APPS/$UNINSTALLER_BUNDLE_NAME" || die "failed to stage the uninstaller app for the pkg"

# Installed footprint and the size required on disk (~10% headroom, the same
# rule preinstall applies). Used for the README, the Distribution text and the
# manifest's required_bytes.
PAYLOAD_KB="$(du -sk "$PKG_APPS" | awk '{ print $1 }')"
case "$PAYLOAD_KB" in
  ''|*[!0-9]*) die "cannot determine the payload size of $PKG_APPS" ;;
esac
REQUIRED_BYTES=$((PAYLOAD_KB * 1024))
NEEDED_KB=$((PAYLOAD_KB + (PAYLOAD_KB + 9) / 10))
NEEDED_BYTES=$((NEEDED_KB * 1024))
REQUIRED_SPACE_MB=$(( (NEEDED_KB + 1023) / 1024 ))
REQUIRED_SPACE="${REQUIRED_SPACE_MB} МБ"
printf '  Installed footprint: %s KB (required on disk with headroom: %s KB)\n' "$PAYLOAD_KB" "$NEEDED_KB"

PKG_SCRIPTS="$WORK/pkgscripts"
mkdir -p "$PKG_SCRIPTS"
sed "s/@REQUIRED_BYTES@/$REQUIRED_BYTES/g" "$MACOS_RELEASE_DIR/preinstall" >"$PKG_SCRIPTS/preinstall"
sed -e "s/@VERSION@/$VERSION/g" -e "s/@MIN_OS@/$MACOS_MIN_SYSTEM_VERSION/g" \
  "$MACOS_RELEASE_DIR/postinstall" >"$PKG_SCRIPTS/postinstall"
chmod 755 "$PKG_SCRIPTS/preinstall" "$PKG_SCRIPTS/postinstall"
for script in preinstall postinstall; do
  if grep -q '@[A-Z_]*@' "$PKG_SCRIPTS/$script"; then
    die "unsubstituted placeholder left in the generated $script script"
  fi
done

PKG_WORK="$WORK/pkg"
mkdir -p "$PKG_WORK"
COMPONENT_PKG="$PKG_WORK/sonya-adventures-component.pkg"
if ! pkgbuild --root "$PKG_ROOT" --identifier "$PKG_ID" --version "$VERSION" \
  --install-location "/" --scripts "$PKG_SCRIPTS" --ownership recommended \
  "$COMPONENT_PKG" >"$LOG_DIR/pkgbuild.log" 2>&1; then
  show_log "$LOG_DIR/pkgbuild.log"
  die "pkgbuild failed"
fi
[ -s "$COMPONENT_PKG" ] || die "pkgbuild did not produce $COMPONENT_PKG"

DIST_XML="$PKG_WORK/Distribution.xml"
sed -e "s/@VERSION@/$VERSION/g" -e "s/@PKG_ID@/$PKG_ID/g" \
  -e "s/@MIN_OS@/$MACOS_MIN_SYSTEM_VERSION/g" -e "s/@REQUIRED_SPACE@/$REQUIRED_SPACE/g" \
  "$MACOS_RELEASE_DIR/Distribution.xml" >"$DIST_XML"
if grep -q '@[A-Z_]*@' "$DIST_XML"; then
  die "unsubstituted placeholder left in the generated Distribution.xml"
fi
"$PYTHON" -c 'import sys, xml.etree.ElementTree as ET; ET.parse(sys.argv[1])' "$DIST_XML" ||
  die "generated Distribution.xml is not well-formed XML"

UNSIGNED_PKG="$PKG_WORK/sonya-adventures-unsigned.pkg"
if ! productbuild --distribution "$DIST_XML" --package-path "$PKG_WORK" "$UNSIGNED_PKG" >"$LOG_DIR/productbuild.log" 2>&1; then
  show_log "$LOG_DIR/productbuild.log"
  die "productbuild failed"
fi
[ -s "$UNSIGNED_PKG" ] || die "productbuild did not produce $UNSIGNED_PKG"

FINAL_PKG="$OUT_DIR/$PKG_NAME"
PKG_SIGNED=0
PKG_NOTARIZED=0
if [ "$SIGN_PKG" = 1 ]; then
  log "Signing $PKG_NAME with Developer ID Installer"
  if ! productsign --sign "$MACOS_INSTALLER_IDENTITY" "$UNSIGNED_PKG" "$FINAL_PKG" >"$LOG_DIR/productsign.log" 2>&1; then
    show_log "$LOG_DIR/productsign.log"
    die "productsign failed"
  fi
  PKG_SIGNED=1
else
  mv "$UNSIGNED_PKG" "$FINAL_PKG" || die "failed to move the unsigned pkg into place"
fi
[ -s "$FINAL_PKG" ] || die "$PKG_NAME is empty"

if [ "$PKG_SIGNED" = 1 ]; then
  if ! pkgutil --check-signature "$FINAL_PKG" >"$LOG_DIR/pkg-signature.log" 2>&1; then
    warn "pkgutil --check-signature reported a problem for $PKG_NAME (the package is signed; trust evaluation can fail on CI hosts)"
    tail -n 5 "$LOG_DIR/pkg-signature.log" >&2 || true
  fi
  if [ "$NOTARIZE" = 1 ]; then
    log "Notarizing $PKG_NAME"
    notarize_file "$FINAL_PKG"
    xcrun stapler staple "$FINAL_PKG" || die "stapler could not attach the notarization ticket to $PKG_NAME"
    xcrun stapler validate "$FINAL_PKG" || die "stapler validate failed for $PKG_NAME"
    PKG_NOTARIZED=1
  fi
fi

# ---------------------------------------------------------------------------
# 10. .dmg (app + Applications symlink + uninstaller + README)
# ---------------------------------------------------------------------------
log "Building $DMG_NAME"
DMG_ROOT="$WORK/dmgroot"
mkdir -p "$DMG_ROOT"
ditto "$APP" "$DMG_ROOT/$GAME_BUNDLE_NAME" || die "failed to stage the game app for the dmg"
ditto "$UNINSTALLER" "$DMG_ROOT/$UNINSTALLER_BUNDLE_NAME" || die "failed to stage the uninstaller app for the dmg"
ln -s /Applications "$DMG_ROOT/Applications" || die "failed to create the Applications symlink"
sed -e "s/@VERSION@/$VERSION/g" -e "s/@MIN_OS@/$MACOS_MIN_SYSTEM_VERSION/g" \
  -e "s/@REQUIRED_SPACE@/$REQUIRED_SPACE/g" "$MACOS_RELEASE_DIR/README.txt" >"$DMG_ROOT/README.txt"
if grep -q '@[A-Z_]*@' "$DMG_ROOT/README.txt"; then
  die "unsubstituted placeholder left in the generated README.txt"
fi
# Optional custom volume icon (requires SetFile from the Xcode command line tools).
cp "$ICON_ICNS" "$DMG_ROOT/.VolumeIcon.icns" || true
if command -v SetFile >/dev/null 2>&1; then
  SetFile -a C "$DMG_ROOT" >/dev/null 2>&1 || true
fi

FINAL_DMG="$OUT_DIR/$DMG_NAME"
if ! hdiutil create -volname "Sonya Adventures" -srcfolder "$DMG_ROOT" -ov -format UDZO \
  "$FINAL_DMG" >"$LOG_DIR/hdiutil-create.log" 2>&1; then
  show_log "$LOG_DIR/hdiutil-create.log"
  die "hdiutil create failed"
fi
[ -s "$FINAL_DMG" ] || die "$DMG_NAME is empty"

# Verify that the image mounts read-only and contains what the README promises.
log "Verifying the .dmg by mounting it read-only"
DMG_MOUNT="$WORK/dmg-mount"
mkdir -p "$DMG_MOUNT"
if ! hdiutil attach -nobrowse -readonly -noautoopen -mountpoint "$DMG_MOUNT" "$FINAL_DMG" >"$LOG_DIR/hdiutil-attach.log" 2>&1; then
  show_log "$LOG_DIR/hdiutil-attach.log"
  die "hdiutil attach failed for $FINAL_DMG"
fi
[ -d "$DMG_MOUNT/$GAME_BUNDLE_NAME" ] || die "the .dmg does not contain $GAME_BUNDLE_NAME"
[ -d "$DMG_MOUNT/$UNINSTALLER_BUNDLE_NAME" ] || die "the .dmg does not contain $UNINSTALLER_BUNDLE_NAME"
[ -L "$DMG_MOUNT/Applications" ] || die "the .dmg does not contain the Applications symlink"
[ "$(readlink "$DMG_MOUNT/Applications")" = "/Applications" ] || die "the Applications symlink in the .dmg does not point at /Applications"
[ -s "$DMG_MOUNT/README.txt" ] || die "the .dmg does not contain README.txt"
grep -q 'bootstrap.json' "$DMG_MOUNT/README.txt" || die "README.txt does not describe the bootstrap.json location"
codesign --verify --deep --strict "$DMG_MOUNT/$GAME_BUNDLE_NAME" >/dev/null 2>&1 || die "the app inside the .dmg does not pass codesign --verify"
codesign --verify --deep --strict "$DMG_MOUNT/$UNINSTALLER_BUNDLE_NAME" >/dev/null 2>&1 || die "the uninstaller inside the .dmg does not pass codesign --verify"
if ! hdiutil detach "$DMG_MOUNT" -quiet >/dev/null 2>&1; then
  hdiutil detach "$DMG_MOUNT" -force -quiet >/dev/null 2>&1 || die "hdiutil detach failed for $DMG_MOUNT"
fi
DMG_MOUNT=""

DMG_SIGNED=0
DMG_NOTARIZED=0
if [ "$SIGN_APP" = 1 ]; then
  log "Signing $DMG_NAME"
  if ! codesign --force --timestamp --sign "$MACOS_SIGN_IDENTITY" "$FINAL_DMG" >"$LOG_DIR/codesign-dmg.log" 2>&1; then
    show_log "$LOG_DIR/codesign-dmg.log"
    die "codesign failed for $DMG_NAME"
  fi
  DMG_SIGNED=1
  if [ "$NOTARIZE" = 1 ]; then
    log "Notarizing $DMG_NAME"
    notarize_file "$FINAL_DMG"
    xcrun stapler staple "$FINAL_DMG" || die "stapler could not attach the notarization ticket to $DMG_NAME"
    xcrun stapler validate "$FINAL_DMG" || die "stapler validate failed for $DMG_NAME"
    DMG_NOTARIZED=1
    if ! spctl -a -vvv -t open --context context:primary-signature "$FINAL_DMG" >"$LOG_DIR/spctl-dmg.log" 2>&1; then
      warn "spctl assessment did not pass for the notarized .dmg (Gatekeeper can be slow to pick up new tickets)"
      tail -n 5 "$LOG_DIR/spctl-dmg.log" >&2 || true
    fi
  fi
fi

# ---------------------------------------------------------------------------
# 11. Structural smoke checks (staged files, before publishing)
# ---------------------------------------------------------------------------
bool_text() {
  if [ "$1" = 1 ]; then
    printf 'true'
  else
    printf 'false'
  fi
}
APP_SIGNED_TEXT="$(bool_text "$APP_SIGNED")"
APP_NOTARIZED_TEXT="$(bool_text "$APP_NOTARIZED")"
PKG_SIGNED_TEXT="$(bool_text "$PKG_SIGNED")"
PKG_NOTARIZED_TEXT="$(bool_text "$PKG_NOTARIZED")"
APP_ZIP_SIGNED_TEXT="$APP_SIGNED_TEXT"
APP_ZIP_NOTARIZED_TEXT="$APP_NOTARIZED_TEXT"
DMG_SIGNED_TEXT="$(bool_text "$DMG_SIGNED")"
DMG_NOTARIZED_TEXT="$(bool_text "$DMG_NOTARIZED")"

if [ "${MACOS_RUN_SMOKE:-1}" = "1" ]; then
  log "Smoke-checking the staged macOS artifacts (no admin rights needed)"
  SMOKE_ARGS=(--pkg "$FINAL_PKG" --dmg "$FINAL_DMG" --app-zip "$APP_ZIP_OUT" --version "$VERSION")
  if [ "$APP_NOTARIZED" = 1 ] && [ "$PKG_NOTARIZED" = 1 ] && [ "$DMG_NOTARIZED" = 1 ]; then
    SMOKE_ARGS+=(--require-notarized)
  fi
  bash "$MACOS_RELEASE_DIR/smoke.sh" ${SMOKE_ARGS[@]+"${SMOKE_ARGS[@]}"} || die "macOS artifact smoke checks failed"
else
  warn "MACOS_RUN_SMOKE=0: skipping the structural smoke checks (run tools/release/macos/smoke.sh manually)"
fi

# ---------------------------------------------------------------------------
# 12. Publish to DIST_DIR and record artifacts for release-manifest.json
# ---------------------------------------------------------------------------
log "Publishing artifacts to $DIST_DIR"
publish() {
  local src="$1" name="$2" dst
  dst="$DIST_DIR/$name"
  [ -s "$src" ] || die "refusing to publish an empty/missing artifact: $src"
  rm -f "$dst" || die "cannot replace $dst"
  mv -f "$src" "$dst" || die "failed to publish $name to $DIST_DIR"
  [ -s "$dst" ] || die "published artifact is empty: $dst"
}
publish "$FINAL_PKG" "$PKG_NAME"
publish "$FINAL_DMG" "$DMG_NAME"
publish "$APP_ZIP_OUT" "$APP_ZIP_NAME"

# Required disk space is recorded for each artifact (the installer's payload
# plus the ~10% headroom). record_artifact reads RECORD_REQUIRED_BYTES.
RECORD_REQUIRED_BYTES="$NEEDED_BYTES"
export RECORD_REQUIRED_BYTES
record_artifact "$DIST_DIR/$PKG_NAME" macos universal pkg "$PKG_SIGNED_TEXT" "$PKG_NOTARIZED_TEXT"
record_artifact "$DIST_DIR/$DMG_NAME" macos universal dmg "$DMG_SIGNED_TEXT" "$DMG_NOTARIZED_TEXT"
record_artifact "$DIST_DIR/$APP_ZIP_NAME" macos universal appzip "$APP_ZIP_SIGNED_TEXT" "$APP_ZIP_NOTARIZED_TEXT"

log "macOS artifacts ready"
for artifact in "$DIST_DIR/$PKG_NAME" "$DIST_DIR/$DMG_NAME" "$DIST_DIR/$APP_ZIP_NAME"; do
  printf '  %-55s %s bytes\n' "$(basename "$artifact")" "$(wc -c <"$artifact" | tr -d ' ')"
done
printf '  signed:   pkg=%s dmg=%s appzip=%s\n' "$PKG_SIGNED_TEXT" "$DMG_SIGNED_TEXT" "$APP_ZIP_SIGNED_TEXT"
printf '  notarized: pkg=%s dmg=%s appzip=%s\n' "$PKG_NOTARIZED_TEXT" "$DMG_NOTARIZED_TEXT" "$APP_ZIP_NOTARIZED_TEXT"
