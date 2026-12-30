#!/usr/bin/env bash
# Build the Windows x64 MSI for Sonya Adventures.
#
# Usage:
#   tools/release/windows-msi.sh
#
# Environment (all optional unless noted):
#   GODOT_BIN                 Godot 4.8 executable (default: godot)
#   WIX_BIN                   WiX 5.0.2 CLI: a Wine wrapper such as /usr/local/bin/wix
#                             in the container, or native wix.exe (default: wix).
#                             The CLI is called as: $WIX_BIN build -arch x64 -ext
#                             WixToolset.UI.wixext/5.0.2 -culture ru-RU -loc ... -d ...
#   WIX_PATH_STYLE            auto (default) | windows | host. How paths passed to
#                             the WiX CLI are converted: cygpath -m on Windows
#                             (Git Bash), winepath -w on Linux/macOS when winepath
#                             exists, otherwise unchanged.
#   PYTHON                    Python 3 interpreter (default: python3, then python)
#   MSI_SCOPE                 perUser (default) | perMachine
#   DESKTOP_SHORTCUT          0 (default) | 1  — optional desktop shortcut component
#   README_SRC                optional file installed as README.txt (IncludeReadme=1)
#   RCEDIT_BIN                rcedit executable (default: rcedit/rcedit.exe on PATH).
#                             Needed when Godot did not embed the icon/version in the
#                             exported exe, and to put the icon on uninstall.exe.
#   WINE_BIN                  wine/wine64 used to run rcedit on Linux/macOS
#                             (default: wine, then wine64)
#   REQUIRE_UNINSTALLER_ICON  1 => fail if uninstall.exe still has no icon resource
#                             after the rcedit attempt (default: only warn)
#   SONYA_KEEP_WORK=1         keep the build staging folder for inspection
#   RELEASE_SIGN / RELEASE_REQUIRE_SIGNING, WINDOWS_CERT_PFX,
#   WINDOWS_CERT_PFX_BASE64, WINDOWS_CERT_PASSWORD, WINDOWS_TIMESTAMP_URL
#                             Authenticode signing (see tools/release/common.sh)
#   WINDOWS_SIGNING_TOOL      auto (default) | signtool | osslsigncode
#   SIGNTOOL_BIN              explicit signtool.exe path (optional)
#
# Output:
#   $DIST_DIR/sonya-adventures-<VERSION>-windows-x86_64.msi
#   record_artifact <msi> windows x86_64 msi <signed> false   (one fragment in
#   $MANIFEST_PARTS_DIR; RECORD_REQUIRED_BYTES = staged payload + 10 %).
#
# Only the MSI is written to $DIST_DIR; uninstall.exe, the icon and the sidecar
# are MSI payload, not separate artifacts.
#
# Notes for the build environment:
#   * WiX 5.0.2 cannot build an MSI natively on Linux/macOS (it needs Windows
#     msi.dll and its path validation assumes C:\). In the release container
#     WIX_BIN must therefore be the Wine wrapper around the Windows wix.exe.
#   * The WiX UI extension is added to the global extension cache when possible
#     and must be available offline for builds without network access:
#         wix extension add -g WixToolset.UI.wixext/5.0.2
#   * On Windows Git Bash (CI windows-latest) this script runs with a native
#     wix.exe from the dotnet tool and uses cygpath for path arguments.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=/dev/null
source "$SCRIPT_DIR/common.sh"

log "windows-msi: Sonya Adventures $VERSION"

have() { command -v "$1" >/dev/null 2>&1; }

# --- tool resolution -------------------------------------------------------
PYTHON="${PYTHON:-}"
if [ -z "$PYTHON" ]; then
  if have python3; then PYTHON=python3
  elif have python; then PYTHON=python
  else die "python3/python not found; set PYTHON to a Python 3 interpreter"
  fi
fi
have "$PYTHON" || die "PYTHON=$PYTHON is not executable"

GODOT_BIN="${GODOT_BIN:-godot}"
if ! have "$GODOT_BIN" && [ ! -x "$GODOT_BIN" ]; then
  # On Git Bash GODOT_BIN may arrive with Windows backslashes.
  _godot_fwd="${GODOT_BIN//\\//}"
  if have "$_godot_fwd" || [ -x "$_godot_fwd" ]; then GODOT_BIN="$_godot_fwd"; else
    die "Godot 4.8 not found: set GODOT_BIN (tried '$GODOT_BIN')"
  fi
  unset _godot_fwd
fi

WIX_BIN="${WIX_BIN:-wix}"
have "$WIX_BIN" || die "WiX CLI 5.x not found: set WIX_BIN (Wine wrapper or native wix)"
require_cmd go

WIX_VERSION="${WIX_VERSION:-5.0.2}"
WIX_UI_EXT="WixToolset.UI.wixext/${WIX_VERSION}"

case "$(uname -s)" in
  MINGW*|MSYS*|CYGWIN*) HOST_WINDOWS=1 ;;
  *) HOST_WINDOWS=0 ;;
esac

# wixpath converts a host path for the WiX executable. On Git Bash the native
# wix.exe needs C:/... paths; under Wine the Windows wix.exe needs Z:/... paths.
WIX_PATH_STYLE="${WIX_PATH_STYLE:-auto}"
wixpath() {
  local p="$1"
  case "$WIX_PATH_STYLE" in
    host) printf '%s' "$p" ;;
    windows)
      if [ "$HOST_WINDOWS" = 1 ]; then cygpath -m "$p"; else winepath -w "$p" | tr -d '\r'; fi ;;
    auto)
      if [ "$HOST_WINDOWS" = 1 ]; then
        cygpath -m "$p"
      elif have winepath; then
        winepath -w "$p" 2>/dev/null | tr -d '\r'
      else
        printf '%s' "$p"
      fi ;;
    *) die "WIX_PATH_STYLE must be auto, windows or host (got '$WIX_PATH_STYLE')" ;;
  esac
}

# winpath always targets a Windows executable (rcedit under Wine or natively).
winpath() {
  if [ "$HOST_WINDOWS" = 1 ]; then
    cygpath -m "$1"
  elif have winepath; then
    winepath -w "$1" 2>/dev/null | tr -d '\r'
  else
    printf '%s' "$1"
  fi
}

# --- configuration ---------------------------------------------------------
VERSION4="$(version4_from "$VERSION")"
if ! printf '%s' "$VERSION4" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$'; then
  die "version '$VERSION' does not convert to a four-part numeric MSI version (got '$VERSION4')"
fi

UPGRADE_CODE="62DFC676-F1E8-4EB5-B4C9-C979AD5B1D0D"
# ProductCode = UUIDv5(namespace = UpgradeCode, name = "sonya-adventures2-<VERSION>")
# upper-case, in braces; the same value goes to WiX and into uninstall.exe.
PRODUCT_CODE="$("$PYTHON" - "$UPGRADE_CODE" "$VERSION" <<'PY'
import sys
import uuid

upgrade_code, version = sys.argv[1], sys.argv[2]
name = "sonya-adventures2-" + version
print("{" + str(uuid.uuid5(uuid.UUID(upgrade_code), name)).upper() + "}")
PY
)"
if ! printf '%s' "$PRODUCT_CODE" | grep -Eq '^\{[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}\}$'; then
  die "computed ProductCode '$PRODUCT_CODE' is not a GUID"
fi
log "version $VERSION ($VERSION4), UpgradeCode {$UPGRADE_CODE}, ProductCode $PRODUCT_CODE"

MSI_SCOPE="${MSI_SCOPE:-perUser}"
case "$MSI_SCOPE" in
  perUser) PER_MACHINE=0 ;;
  perMachine) PER_MACHINE=1 ;;
  *) die "MSI_SCOPE must be perUser or perMachine (got '$MSI_SCOPE')" ;;
esac

DESKTOP_SHORTCUT="${DESKTOP_SHORTCUT:-0}"
case "$DESKTOP_SHORTCUT" in
  0|1) ;;
  *) die "DESKTOP_SHORTCUT must be 0 or 1 (got '$DESKTOP_SHORTCUT')" ;;
esac

mkdir -p "$DIST_DIR" "$MANIFEST_PARTS_DIR"

WORK_ROOT="${WORK_ROOT:-$ROOT/build}"
mkdir -p "$WORK_ROOT"
WORK="$(mktemp -d "$WORK_ROOT/sonya-windows.XXXXXX")"
STAGE="$WORK/stage"
mkdir -p "$STAGE"

cleanup() {
  local rc=$?
  if [ "${SONYA_KEEP_WORK:-0}" = "1" ]; then
    warn "keeping build workspace: $WORK"
  else
    rm -rf "$WORK"
  fi
  exit "$rc"
}
trap cleanup EXIT

# --- icons -----------------------------------------------------------------
log "check icons from paw.png (gen_icons.py --check)"
if ! "$PYTHON" "$ROOT/tools/release/gen_icons.py" --check >"$WORK/icons.log" 2>&1; then
  cat "$WORK/icons.log" >&2
  die "generated icons do not match paw.png; run: $PYTHON tools/release/gen_icons.py"
fi
ICON="$ROOT/godot/icons/icon.ico"
[ -f "$ICON" ] || die "missing $ICON after the icon check"
cp "$ICON" "$STAGE/icon.ico"

# ---------------------------------------------------------------------------
# Build payload: sidecar, uninstaller, exported game, optional README
# ---------------------------------------------------------------------------
log "build sidecar (windows/amd64)"
(
  cd "$ROOT"
  CGO_ENABLED=0 GOOS=windows GOARCH=amd64 go build -trimpath \
    -ldflags "-s -w -X main.version=$VERSION" \
    -o "$STAGE/sonya-server.exe" ./cmd/sonya-server
)
[ -s "$STAGE/sonya-server.exe" ] || die "sidecar build produced no file"

log "build uninstall.exe (windows/amd64, ProductCode $PRODUCT_CODE)"
(
  cd "$ROOT"
  CGO_ENABLED=0 GOOS=windows GOARCH=amd64 go build -trimpath \
    -ldflags "-s -w -H=windowsgui -X main.productCode=$PRODUCT_CODE" \
    -o "$STAGE/uninstall.exe" ./tools/uninstaller
)
[ -s "$STAGE/uninstall.exe" ] || die "uninstaller build produced no file"

INCLUDE_README=0
if [ -n "${README_SRC:-}" ]; then
  [ -f "$README_SRC" ] || die "README_SRC is not a file: $README_SRC"
  cp "$README_SRC" "$STAGE/README.txt"
  INCLUDE_README=1
fi

log "Godot import (headless)"
if ! "$GODOT_BIN" --headless --path "$ROOT/godot" --import >"$WORK/godot-import.log" 2>&1; then
  tail -60 "$WORK/godot-import.log" >&2
  die "Godot import failed"
fi

log "Godot export preset 'Windows Desktop' -> stage/sonya-adventures.exe"
if ! "$GODOT_BIN" --headless --path "$ROOT/godot" --export-release "Windows Desktop" \
  "$STAGE/sonya-adventures.exe" >"$WORK/godot-export.log" 2>&1; then
  tail -80 "$WORK/godot-export.log" >&2
  die "Godot export failed (is the Windows export template 4.8 installed?)"
fi
[ -s "$STAGE/sonya-adventures.exe" ] || { tail -40 "$WORK/godot-export.log" >&2; die "Godot export reported success but produced no exe"; }

# --- PE resources (icon + version) -----------------------------------------
PE_CHECK="$ROOT/tools/release/windows/check_pe.py"

pe_icon() { "$PYTHON" "$PE_CHECK" --require-icon "$1" >/dev/null 2>&1; }
pe_icon_version() { "$PYTHON" "$PE_CHECK" --require-icon --require-version "$1" >/dev/null 2>&1; }

RCEDIT_BIN="${RCEDIT_BIN:-}"
if [ -z "$RCEDIT_BIN" ]; then
  for _cand in rcedit rcedit.exe rcedit-x64.exe; do
    if have "$_cand"; then RCEDIT_BIN="$(command -v "$_cand")"; break; fi
  done
  unset _cand
fi
WINE_BIN="${WINE_BIN:-}"
if [ "$HOST_WINDOWS" = 0 ] && [ -z "$WINE_BIN" ]; then
  if have wine; then WINE_BIN=wine
  elif have wine64; then WINE_BIN=wine64
  fi
fi
rcedit_available() {
  [ -n "${RCEDIT_BIN:-}" ] || return 1
  if [ "$HOST_WINDOWS" = 1 ]; then return 0; fi
  [ -n "${WINE_BIN:-}" ]
}
rcedit_embed() {
  # rcedit <exe> --set-icon <ico> [--set-file-version X --set-product-version X --set-version-string K V ...]
  local exe="$1" icon="$2" version="${3:-}"
  local exe_w icon_w rc=0
  exe_w="$(winpath "$exe")"
  icon_w="$(winpath "$icon")"
  local args=(--set-icon "$icon_w")
  if [ -n "$version" ]; then
    args+=(--set-file-version "$version" --set-product-version "$version"
      --set-version-string "CompanyName" "Sonya Adventures"
      --set-version-string "ProductName" "Sonya Adventures"
      --set-version-string "FileDescription" "Sonya Adventures"
      --set-version-string "LegalCopyright" "Copyright (c) 2026 Sonya Adventures")
  fi
  if [ "$HOST_WINDOWS" = 1 ]; then
    "$RCEDIT_BIN" "$exe_w" "${args[@]}" >>"$WORK/rcedit.log" 2>&1 || rc=$?
  else
    "$WINE_BIN" "$RCEDIT_BIN" "$exe_w" "${args[@]}" >>"$WORK/rcedit.log" 2>&1 || rc=$?
  fi
  if [ "$rc" -ne 0 ] && [ -f "$WORK/rcedit.log" ]; then
    tail -20 "$WORK/rcedit.log" >&2 || true
  fi
  return "$rc"
}

if pe_icon_version "$STAGE/sonya-adventures.exe"; then
  log "game exe has icon and version resources (embedded by Godot)"
else
  log "game exe lacks icon/version resources; embedding them with rcedit"
  if ! rcedit_available; then
    die "Godot did not embed icon/version into sonya-adventures.exe and rcedit is unavailable; set RCEDIT_BIN (and WINE_BIN on Linux/macOS) or fix the Godot rcedit/wine export settings"
  fi
  rcedit_embed "$STAGE/sonya-adventures.exe" "$STAGE/icon.ico" "$VERSION4" \
    || die "rcedit failed on sonya-adventures.exe"
  pe_icon_version "$STAGE/sonya-adventures.exe" \
    || die "sonya-adventures.exe still lacks icon/version resources after rcedit"
fi

if pe_icon "$STAGE/uninstall.exe"; then
  log "uninstall.exe already has an icon resource"
else
  if rcedit_available; then
    log "embedding icon into uninstall.exe with rcedit"
    rcedit_embed "$STAGE/uninstall.exe" "$STAGE/icon.ico" "$VERSION4" \
      || warn "rcedit failed on uninstall.exe (continuing without its embedded icon)"
  else
    warn "uninstall.exe has no embedded icon and rcedit is unavailable (set RCEDIT_BIN + WINE_BIN on Linux/macOS); shortcuts and the ARP entry still use icon.ico"
  fi
  if ! pe_icon "$STAGE/uninstall.exe"; then
    if [ "${REQUIRE_UNINSTALLER_ICON:-0}" = "1" ]; then
      die "uninstall.exe lacks its icon resource and REQUIRE_UNINSTALLER_ICON=1"
    fi
    warn "uninstall.exe will ship without an embedded icon resource"
  fi
fi

# ---------------------------------------------------------------------------
# Authenticode signing (optional)
# ---------------------------------------------------------------------------
SIGN_TOOL=""
SIGNTOOL=""
CERT_FILE=""
SIGN_REQUESTED="${RELEASE_SIGN:-0}"
REQUIRE_SIGNING="${RELEASE_REQUIRE_SIGNING:-0}"
TIMESTAMP_URL="${WINDOWS_TIMESTAMP_URL:-http://timestamp.digicert.com}"
SIGNED=false

if [ "$REQUIRE_SIGNING" = "1" ] && [ "$SIGN_REQUESTED" != "1" ]; then
  die "RELEASE_REQUIRE_SIGNING=1 requires RELEASE_SIGN=1"
fi

find_signtool() {
  local f
  if [ -n "${SIGNTOOL_BIN:-}" ] && { [ -x "${SIGNTOOL_BIN}" ] || have "$SIGNTOOL_BIN"; }; then
    printf '%s' "$SIGNTOOL_BIN"; return 0
  fi
  if have signtool; then command -v signtool; return 0; fi
  if have signtool.exe; then command -v signtool.exe; return 0; fi
  for f in "/c/Program Files (x86)/Windows Kits/10/bin"/*/x64/signtool.exe \
           "/c/Program Files (x86)/Windows Kits/10/bin"/*/x86/signtool.exe; do
    if [ -x "$f" ]; then printf '%s' "$f"; return 0; fi
  done
  return 1
}

signing_give_up() {
  if [ "$REQUIRE_SIGNING" = "1" ]; then die "$1"; fi
  warn "$1 -- continuing with an UNSIGNED build (manifest will record signed=false)"
  SIGN_TOOL=""
}

if [ "$SIGN_REQUESTED" = "1" ]; then
  # Certificate: path or base64 of a PFX.
  if [ -n "${WINDOWS_CERT_PFX:-}" ]; then
    if [ -f "$WINDOWS_CERT_PFX" ]; then
      CERT_FILE="$WINDOWS_CERT_PFX"
    else
      signing_give_up "WINDOWS_CERT_PFX does not exist: $WINDOWS_CERT_PFX"
    fi
  elif [ -n "${WINDOWS_CERT_PFX_BASE64:-}" ]; then
    CERT_FILE="$WORK/code-signing.pfx"
    ( umask 077
      printf '%s' "$WINDOWS_CERT_PFX_BASE64" | "$PYTHON" -c 'import base64,sys; sys.stdout.buffer.write(base64.b64decode(sys.stdin.buffer.read()))' > "$CERT_FILE" ) \
      || signing_give_up "could not decode WINDOWS_CERT_PFX_BASE64"
    [ -s "$CERT_FILE" ] || signing_give_up "WINDOWS_CERT_PFX_BASE64 decoded to an empty file"
  else
    signing_give_up "signing requested but no certificate is configured (set WINDOWS_CERT_PFX or WINDOWS_CERT_PFX_BASE64)"
  fi

  REQUESTED_TOOL="${WINDOWS_SIGNING_TOOL:-auto}"
  case "$REQUESTED_TOOL" in
    auto)
      if [ "$HOST_WINDOWS" = 1 ] && SIGNTOOL="$(find_signtool 2>/dev/null || true)" && [ -n "$SIGNTOOL" ]; then
        SIGN_TOOL=signtool
      elif have osslsigncode; then
        SIGN_TOOL=osslsigncode
      elif SIGNTOOL="$(find_signtool 2>/dev/null || true)" && [ -n "$SIGNTOOL" ]; then
        SIGN_TOOL=signtool
      fi ;;
    signtool)
      SIGNTOOL="$(find_signtool 2>/dev/null || true)"
      [ -n "$SIGNTOOL" ] && SIGN_TOOL=signtool ;;
    osslsigncode)
      have osslsigncode && SIGN_TOOL=osslsigncode ;;
    *) die "WINDOWS_SIGNING_TOOL must be auto, signtool or osslsigncode" ;;
  esac
  if [ -z "$SIGN_TOOL" ]; then
    signing_give_up "signing requested but neither signtool nor osslsigncode is available"
  else
    log "signing with $SIGN_TOOL (timestamp: $TIMESTAMP_URL)"
  fi
fi

sign_one() {
  local file="$1" rc=0 out
  [ -n "$SIGN_TOOL" ] || return 1
  [ -n "$CERT_FILE" ] || return 1
  if [ "$SIGN_TOOL" = "osslsigncode" ]; then
    out="${file}.signed"
    rm -f "$out"
    osslsigncode sign -pkcs12 "$CERT_FILE" -pass "${WINDOWS_CERT_PASSWORD:-}" \
      -n "Sonya Adventures" -h sha256 -ts "$TIMESTAMP_URL" \
      -in "$file" -out "$out" >>"$WORK/sign.log" 2>&1 || rc=$?
    if [ "$rc" -eq 0 ]; then mv -f "$out" "$file"; else rm -f "$out"; fi
  else
    local args=(sign /fd sha256 /f "$(winpath "$CERT_FILE")" /tr "$TIMESTAMP_URL" /td sha256)
    if [ -n "${WINDOWS_CERT_PASSWORD:-}" ]; then
      args+=(/p "$WINDOWS_CERT_PASSWORD")
    fi
    "$SIGNTOOL" "${args[@]}" "$(winpath "$file")" >>"$WORK/sign.log" 2>&1 || rc=$?
  fi
  if [ "$rc" -ne 0 ]; then
    warn "signing failed for $(basename "$file")"
    tail -8 "$WORK/sign.log" >&2 || true
  fi
  return "$rc"
}

verify_signed() {
  local file="$1" rc=0
  [ -n "$SIGN_TOOL" ] || return 0
  if [ "$SIGN_TOOL" = "osslsigncode" ]; then
    osslsigncode verify -in "$file" >>"$WORK/verify.log" 2>&1 || rc=$?
  else
    "$SIGNTOOL" verify /pa "$(winpath "$file")" >>"$WORK/verify.log" 2>&1 || rc=$?
  fi
  if [ "$rc" -ne 0 ]; then
    warn "signature verification of $(basename "$file") did not pass (self-signed certificate?)"
    tail -8 "$WORK/verify.log" >&2 || true
  fi
  return 0
}

SIGN_PAYLOAD="0"
if [ -n "$SIGN_TOOL" ]; then
  SIGN_PAYLOAD=1
  for _f in sonya-server.exe uninstall.exe sonya-adventures.exe; do
    if ! sign_one "$STAGE/$_f"; then
      if [ "$REQUIRE_SIGNING" = "1" ]; then die "signing of $_f failed and RELEASE_REQUIRE_SIGNING=1"; fi
      warn "signing $_f failed -- no payload file is signed any more and the MSI stays unsigned"
      SIGN_PAYLOAD=0
      SIGN_TOOL=""
      break
    fi
  done
  if [ "$SIGN_PAYLOAD" = "1" ]; then
    for _f in sonya-server.exe uninstall.exe sonya-adventures.exe; do verify_signed "$STAGE/$_f"; done
  fi
  unset _f
fi

# ---------------------------------------------------------------------------
# WiX build
# ---------------------------------------------------------------------------
log "build MSI with WiX $WIX_VERSION (scope $MSI_SCOPE, desktop shortcut $DESKTOP_SHORTCUT, readme $INCLUDE_README)"
MSI_WORK="$WORK/sonya-adventures-$VERSION-windows-x86_64.msi"

# The UI extension is normally pre-installed in the image/CI cache. Adding it is
# idempotent; if this fails (offline cache only), the build below can still
# resolve it from the cache, so only warn.
if ! "$WIX_BIN" extension add -g "$WIX_UI_EXT" >"$WORK/wix-extension.log" 2>&1; then
  warn "could not add WiX extension $WIX_UI_EXT (offline?); trying to build with the cached extension"
fi

STAGE_WIN="$(wixpath "$STAGE")"
ROOT_WIX="$(wixpath "$ROOT")"
WIX_ARGS=(
  build
  -arch x64
  -ext "$WIX_UI_EXT"
  -culture ru-RU
  -loc "$ROOT_WIX/tools/release/wix/ui_ru.wxl"
  -d "Version=$VERSION4"
  -d "ProductCode=$PRODUCT_CODE"
  -d "StageDir=$STAGE_WIN"
  -d "PerMachine=$PER_MACHINE"
  -d "DesktopShortcut=$DESKTOP_SHORTCUT"
  -d "IncludeReadme=$INCLUDE_README"
  -o "$(wixpath "$MSI_WORK")"
  "$ROOT_WIX/tools/release/wix/Product.wxs"
  "$ROOT_WIX/tools/release/wix/ui.wxs"
)
if ! "$WIX_BIN" "${WIX_ARGS[@]}" >"$WORK/wix-build.log" 2>&1; then
  grep -v -i 'WIX0000' "$WORK/wix-build.log" | tail -60 >&2 || cat "$WORK/wix-build.log" >&2
  die "WiX build failed"
fi
[ -s "$MSI_WORK" ] || die "WiX build produced no MSI"

# Sign the MSI itself (after the payload files are inside it).
if [ "$SIGN_PAYLOAD" = "1" ]; then
  if sign_one "$MSI_WORK"; then
    SIGNED=true
    verify_signed "$MSI_WORK"
  else
    SIGNED=false
    if [ "$REQUIRE_SIGNING" = "1" ]; then die "signing of the MSI failed and RELEASE_REQUIRE_SIGNING=1"; fi
    warn "the MSI is unsigned (payload files may still be signed)"
  fi
fi

# --- publish ---------------------------------------------------------------
FINAL="$DIST_DIR/sonya-adventures-$VERSION-windows-x86_64.msi"
cp "$MSI_WORK" "$FINAL"

# Space needed for the installed payload: staged bytes + 10 % headroom.
STAGE_BYTES="$("$PYTHON" - "$STAGE" <<'PY'
import os
import sys

total = 0
for base, _dirs, files in os.walk(sys.argv[1]):
    for name in files:
        total += os.path.getsize(os.path.join(base, name))
print(total)
PY
)"
RECORD_REQUIRED_BYTES=$(( (STAGE_BYTES * 11 + 9) / 10 ))
export RECORD_REQUIRED_BYTES

record_artifact "$FINAL" windows x86_64 msi "$SIGNED" false

log "Windows MSI ready: $FINAL ($(wc -c <"$FINAL" | tr -d ' ') bytes, sha256 $(sha256_file "$FINAL"), signed=$SIGNED)"
