#!/usr/bin/env bash
# Smoke-test an installed Windows MSI and the Go uninstall helper.
#
# Usage:
#   bash tools/release/windows/smoke.sh <path-to-msi> [--per-machine]
#
# Runs on Windows (Git Bash / MSYS2, e.g. the windows-latest CI runner) and,
# best-effort, on Linux/macOS with Wine. Requires Python 3 (PYTHON overrides
# python3/python) for check_pe.py and computing the ProductCode.
#
# What it checks (Windows branch):
#   * msiexec /i ... /qn INSTALLDIR=<temp> succeeds;
#   * sonya-adventures.exe, sonya-server.exe, uninstall.exe and icon.ico are
#     installed; the game exe has icon + version resources and uninstall.exe
#     has an icon resource (check_pe.py);
#   * the ARP entry exists with DisplayName "Sonya Adventures", the expected
#     DisplayVersion and an UninstallString for this ProductCode/version;
#   * the Start Menu folder has shortcuts whose targets are the installed game
#     and uninstall.exe;
#   * the installed game passes `--headless -- --pack-check` (res://checks/pack_check.gd)
#     (SMOKE_PACK_CHECK=0 disables this step);
#   * uninstall.exe --test-mode --keep-data leaves saves/settings/bootstrap
#     untouched and exits 0;
#   * uninstall.exe --test-mode --delete-data removes the data dir + bootstrap
#     and exits 0; a second run is idempotent;
#   * --test-mode --delete-data WITHOUT the .sonya-data.json marker exits
#     non-zero and deletes nothing;
#   * msiexec /x <ProductCode> /qn removes program files, shortcuts and the ARP
#     entry and leaves an arbitrary bootstrap+data directory untouched.
#
# Environment:
#   PYTHON                 Python 3 interpreter (default: python3, then python)
#   SMOKE_KEEP_WORK=1      keep the temporary work directory
#   SMOKE_PACK_CHECK=0     skip the installed-game pack check
#   PRODUCT_CODE           override the computed ProductCode ({GUID})
#   SMOKE_VERSION          override the version parsed from the MSI file name
#   REQUIRE_UNINSTALLER_ICON=1  fail if uninstall.exe has no icon resource
#
# Exit codes: 0 ok, 1 smoke failure, 2 usage, 77 unsupported host.
set -uo pipefail

usage() {
  sed -n '2,40p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

MSI_ARG=""
PER_MACHINE=0
for arg in "$@"; do
  case "$arg" in
    --per-machine) PER_MACHINE=1 ;;
    -h|--help) usage; exit 0 ;;
    -*) echo "smoke: unknown option: $arg" >&2; usage >&2; exit 2 ;;
    *)
      if [ -n "$MSI_ARG" ]; then echo "smoke: only one MSI may be given" >&2; exit 2; fi
      MSI_ARG="$arg" ;;
  esac
done
if [ -z "$MSI_ARG" ]; then
  usage >&2
  exit 2
fi
if [ ! -f "$MSI_ARG" ]; then
  echo "smoke: no such MSI: $MSI_ARG" >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
MSI="$(cd "$(dirname "$MSI_ARG")" && pwd)/$(basename "$MSI_ARG")"
UPGRADE_CODE="62DFC676-F1E8-4EB5-B4C9-C979AD5B1D0D"

have() { command -v "$1" >/dev/null 2>&1; }
PYTHON="${PYTHON:-}"
if [ -z "$PYTHON" ]; then
  if have python3; then PYTHON=python3
  elif have python; then PYTHON=python
  else PYTHON=""
  fi
fi

MSI_NAME="$(basename "$MSI")"
VERSION="${SMOKE_VERSION:-}"
if [ -z "$VERSION" ] && [[ "$MSI_NAME" =~ ^sonya-adventures-(.+)-windows-x86_64\.msi$ ]]; then
  VERSION="${BASH_REMATCH[1]}"
fi
if [ -z "$VERSION" ]; then
  echo "smoke: cannot derive the version from '$MSI_NAME'; set SMOKE_VERSION" >&2
  exit 2
fi
case "$VERSION" in
  *.*.*.*) VERSION4="$VERSION" ;;
  *.*.*) VERSION4="$VERSION.0" ;;
  *) VERSION4="$VERSION" ;;
esac

if [ -z "${PRODUCT_CODE:-}" ]; then
  if [ -z "$PYTHON" ]; then
    echo "smoke: python is required to compute the ProductCode (or set PRODUCT_CODE)" >&2
    exit 2
  fi
  PRODUCT_CODE="$("$PYTHON" - "$UPGRADE_CODE" "$VERSION" <<'PY'
import sys
import uuid

upgrade_code, version = sys.argv[1], sys.argv[2]
print("{" + str(uuid.uuid5(uuid.UUID(upgrade_code), "sonya-adventures2-" + version)).upper() + "}")
PY
)"
fi

smoke_fail() {
  echo "SMOKE FAILED: $*" >&2
  exit 1
}

case "$(uname -s)" in
  MINGW*|MSYS*|CYGWIN*) SMOKE_MODE=windows ;;
  *)
    if have wine && have winepath; then
      SMOKE_MODE=wine
    else
      echo "smoke: runs only on Windows (Git Bash) or with Wine (wine + winepath)" >&2
      exit 77
    fi ;;
esac

if [ "$SMOKE_MODE" = windows ]; then
  wp() { cygpath -w "$1"; }
  MSIEXEC=(msiexec.exe)
  if [ "$PER_MACHINE" = 1 ]; then START_MENU=CommonPrograms; else START_MENU=Programs; fi
else
  wp() { winepath -w "$1" 2>/dev/null | tr -d '\r'; }
  MSIEXEC=(wine msiexec)
  START_MENU=""
fi

WORK_ROOT="${TMPDIR:-/tmp}"
if [ "$SMOKE_MODE" = windows ]; then
  WORK_ROOT="$ROOT/build"
  mkdir -p "$WORK_ROOT"
fi
WORK="$(mktemp -d "$WORK_ROOT/sonya-smoke-windows.XXXXXX")"
INSTALL="$WORK/install"
mkdir -p "$INSTALL" "$WORK/data/saves"

cleanup() {
  local rc=$?
  if [ "${SMOKE_KEEP_WORK:-0}" = "1" ]; then
    echo "smoke: keeping work dir $WORK" >&2
  else
    rm -rf "$WORK"
  fi
  exit "$rc"
}
trap cleanup EXIT

log() { printf '\n== %s\n' "$*"; }

run_msi() {
  # run_msi <msiexec args...>; tolerates 3010 (reboot required).
  local rc=0
  "${MSIEXEC[@]}" "$@" >"$WORK/msiexec-last.log" 2>&1
  rc=$?
  if [ "$rc" -ne 0 ] && [ "$rc" -ne 3010 ]; then
    echo "smoke: msiexec $* failed with exit code $rc" >&2
    tail -30 "$WORK/msiexec-last.log" >&2 2>/dev/null || true
    return 1
  fi
  return 0
}

write_bootstrap() {
  # write_bootstrap <bootstrap-file> <data-dir-as-seen-by-the-uninstaller>
  "$PYTHON" - "$1" "$2" <<'PY'
import json
import sys

with open(sys.argv[1], "w", encoding="utf-8") as fh:
    json.dump({"schema_version": 1, "data_dir": sys.argv[2]}, fh, ensure_ascii=False)
    fh.write("\n")
PY
}

make_data() {
  local dir="$1"
  mkdir -p "$dir/saves"
  printf '{"level":7}\n' >"$dir/saves/slot1.json"
  printf '{"volume":0.5}\n' >"$dir/settings.json"
  printf '{"schema_version":1}\n' >"$dir/.sonya-data.json"
}

run_uninstaller_test() {
  # run_uninstaller_test <flag> <bootstrap-windows-path> -> exit code
  local flag="$1" boot="$2" rc=0
  "${UNINSTALLER[@]}" --test-mode "$flag" --bootstrap "$boot" >"$WORK/uninstaller.log" 2>&1
  rc=$?
  return "$rc"
}

data_handling_checks() {
  local data="$WORK/data" boot="$WORK/bootstrap.json"
  local boot_w
  boot_w="$(wp "$boot")"
  log "uninstaller --test-mode --keep-data"
  if ! run_uninstaller_test --keep-data "$boot_w"; then
    cat "$WORK/uninstaller.log" >&2
    smoke_fail "--test-mode --keep-data must exit 0 for a valid bootstrap"
  fi
  [ -f "$data/.sonya-data.json" ] || smoke_fail "keep-data removed the marker"
  [ -f "$data/saves/slot1.json" ] || smoke_fail "keep-data removed saves"
  [ -f "$data/settings.json" ] || smoke_fail "keep-data removed settings"
  [ -f "$boot" ] || smoke_fail "keep-data removed the bootstrap"

  log "uninstaller --test-mode --delete-data"
  if ! run_uninstaller_test --delete-data "$boot_w"; then
    cat "$WORK/uninstaller.log" >&2
    smoke_fail "--test-mode --delete-data must exit 0 for a valid bootstrap + marker"
  fi
  [ ! -e "$data" ] || smoke_fail "delete-data did not remove the data directory"
  [ ! -e "$boot" ] || smoke_fail "delete-data did not remove the bootstrap"

  log "uninstaller --test-mode --delete-data is idempotent"
  if ! run_uninstaller_test --delete-data "$boot_w"; then
    cat "$WORK/uninstaller.log" >&2
    smoke_fail "second --test-mode --delete-data must exit 0"
  fi

  log "uninstaller refuses to delete a directory without the marker"
  mkdir -p "$data/saves"
  printf '{"level":7}\n' >"$data/saves/slot1.json"
  write_bootstrap "$boot" "$(wp "$data")"
  if run_uninstaller_test --delete-data "$boot_w"; then
    cat "$WORK/uninstaller.log" >&2
    smoke_fail "--test-mode --delete-data without .sonya-data.json must exit non-zero"
  fi
  [ -f "$data/saves/slot1.json" ] || smoke_fail "data without marker was deleted"
  [ -f "$boot" ] || smoke_fail "bootstrap was removed after a refused delete"
  rm -rf "$data" "$boot"
}

check_installed_files() {
  local f
  for f in sonya-adventures.exe sonya-server.exe uninstall.exe icon.ico; do
    [ -s "$INSTALL/$f" ] || smoke_fail "installed file missing or empty: $f"
  done
  [ -s "$ROOT/tools/release/windows/check_pe.py" ] || smoke_fail "missing tools/release/windows/check_pe.py"
  "$PYTHON" "$ROOT/tools/release/windows/check_pe.py" --require-icon --require-version "$INSTALL/sonya-adventures.exe" \
    || smoke_fail "game exe lacks icon/version resources"
  if ! "$PYTHON" "$ROOT/tools/release/windows/check_pe.py" --require-icon "$INSTALL/uninstall.exe"; then
    if [ "${REQUIRE_UNINSTALLER_ICON:-0}" = "1" ]; then
      smoke_fail "uninstall.exe lacks an icon resource (REQUIRE_UNINSTALLER_ICON=1)"
    fi
    echo "smoke: WARNING: uninstall.exe has no embedded icon resource (shortcuts/ARP still use icon.ico)" >&2
  fi
}

pack_check_installed_game() {
  if [ "${SMOKE_PACK_CHECK:-1}" = "0" ]; then
    echo "smoke: skipping installed-game pack check (SMOKE_PACK_CHECK=0)"
    return 0
  fi
  log "installed game: headless res://checks/pack_check.gd"
  local rc=0
  (
    cd "$WORK" || exit 1
    SONYA_SERVER_PATH="$(wp "$INSTALL/sonya-server.exe")" \
      "$INSTALL/sonya-adventures.exe" --headless -- --pack-check >"$WORK/pack-check.log" 2>&1
  )
  rc=$?
  if [ "$rc" -ne 0 ]; then
    tail -40 "$WORK/pack-check.log" >&2 2>/dev/null || true
    smoke_fail "installed game pack_check failed (set SMOKE_PACK_CHECK=0 to skip)"
  fi
  echo "smoke: pack_check passed"
}

# A previous (possibly failed) smoke run may have left the product installed;
# reinstall-over-existing changes INSTALLDIR semantics, so remove it first.
# This only uninstalls the program; user data and the bootstrap are untouched.
log "remove any pre-existing installation of $PRODUCT_CODE"
"${MSIEXEC[@]}" /x "$PRODUCT_CODE" /qn /norestart >/dev/null 2>&1 || true

# ---------------------------------------------------------------------------
# Windows (Git Bash / MSYS2) branch with full ARP and shortcut checks
# ---------------------------------------------------------------------------
if [ "$SMOKE_MODE" = windows ]; then
  cat >"$WORK/arp.ps1" <<'PS1'
param([string]$ProductCode)
$keys = @(
  "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\$ProductCode",
  "HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\$ProductCode",
  "HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\$ProductCode"
)
$key = $null
foreach ($k in $keys) { if (Test-Path -LiteralPath $k) { $key = $k; break } }
if (-not $key) { Write-Output 'ARP=missing'; exit 0 }
$p = Get-ItemProperty -LiteralPath $key
Write-Output 'ARP=present'
Write-Output ("DISPLAYNAME=" + [string]$p.DisplayName)
Write-Output ("DISPLAYVERSION=" + [string]$p.DisplayVersion)
Write-Output ("PUBLISHER=" + [string]$p.Publisher)
Write-Output ("UNINSTALLSTRING=" + [string]$p.UninstallString)
Write-Output ("DISPLAYICON=" + [string]$p.DisplayIcon)
Write-Output ("INSTALLLOCATION=" + [string]$p.InstallLocation)
PS1
  cat >"$WORK/shortcuts.ps1" <<'PS1'
param([string]$StartMenu)
$folder = Join-Path ([Environment]::GetFolderPath($StartMenu)) 'Sonya Adventures'
if (-not (Test-Path -LiteralPath $folder)) { Write-Output 'SHORTCUTDIR=missing'; exit 0 }
Write-Output 'SHORTCUTDIR=present'
$shell = New-Object -ComObject WScript.Shell
$targets = @(Get-ChildItem -LiteralPath $folder -Filter *.lnk -ErrorAction SilentlyContinue | ForEach-Object { $shell.CreateShortcut($_.FullName).TargetPath })
$targets | ForEach-Object { Write-Output ("SHORTCUT=" + $_) }
if ($targets -match 'sonya-adventures\.exe$') { Write-Output 'SHORTCUT_GAME=present' } else { Write-Output 'SHORTCUT_GAME=missing' }
if ($targets -match 'uninstall\.exe$') { Write-Output 'SHORTCUT_UNINSTALL=present' } else { Write-Output 'SHORTCUT_UNINSTALL=missing' }
PS1

  ps_script() {
    # ps_script <script.ps1> [extra args...] -> stdout with CR stripped
    local script="$1"; shift
    powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "$(wp "$script")" "$@" 2>&1 | tr -d '\r'
  }

  log "install MSI silently into $INSTALL"
  run_msi /i "$(wp "$MSI")" /qn /norestart "INSTALLDIR=$(wp "$INSTALL")" /l*v "$(wp "$WORK/install.log")" \
    || { tail -30 "$WORK/install.log" >&2 2>/dev/null || true; smoke_fail "msiexec /i failed"; }

  log "verify installed files and PE resources"
  check_installed_files

  log "verify ARP entry and Start Menu shortcuts"
  ARP_OUT="$(ps_script "$WORK/arp.ps1" -ProductCode "$PRODUCT_CODE")"
  printf '%s\n' "$ARP_OUT"
  printf '%s\n' "$ARP_OUT" | grep -qx 'ARP=present' || smoke_fail "ARP entry not found for $PRODUCT_CODE"
  printf '%s\n' "$ARP_OUT" | grep -qx 'DISPLAYNAME=Sonya Adventures' || smoke_fail "ARP DisplayName is not 'Sonya Adventures'"
  if ! printf '%s\n' "$ARP_OUT" | grep -Eqx "DISPLAYVERSION=($VERSION4|$VERSION)"; then
    smoke_fail "ARP DisplayVersion is not $VERSION4"
  fi
  printf '%s\n' "$ARP_OUT" | grep -q '^PUBLISHER=Sonya Adventures$' || smoke_fail "ARP Publisher is not 'Sonya Adventures'"
  UNINSTALL_LINE="$(printf '%s\n' "$ARP_OUT" | grep -i '^UNINSTALLSTRING=' | head -n 1 || true)"
  case "$UNINSTALL_LINE" in
    *msiexec*|*MsiExec*) ;;
    *) smoke_fail "ARP UninstallString does not point at msiexec" ;;
  esac
  case "$UNINSTALL_LINE" in
    *"$PRODUCT_CODE"*) ;;
    *) smoke_fail "ARP UninstallString does not reference $PRODUCT_CODE" ;;
  esac
  if printf '%s\n' "$ARP_OUT" | grep -qx 'DISPLAYICON='; then
    echo "smoke: WARNING: ARP DisplayIcon is empty in this environment (ARPPRODUCTICON may be resolved only by Explorer)" >&2
  fi

  SC_OUT="$(ps_script "$WORK/shortcuts.ps1" -StartMenu "$START_MENU")"
  printf '%s\n' "$SC_OUT"
  printf '%s\n' "$SC_OUT" | grep -qx 'SHORTCUTDIR=present' || smoke_fail "Start Menu folder 'Sonya Adventures' is missing"
  printf '%s\n' "$SC_OUT" | grep -qx 'SHORTCUT_GAME=present' || smoke_fail "Start Menu shortcut to sonya-adventures.exe is missing"
  printf '%s\n' "$SC_OUT" | grep -qx 'SHORTCUT_UNINSTALL=present' || smoke_fail "Start Menu shortcut to uninstall.exe is missing"

  pack_check_installed_game

  UNINSTALLER=("$INSTALL/uninstall.exe")
  log "prepare data + bootstrap for uninstaller test mode"
  make_data "$WORK/data"
  write_bootstrap "$WORK/bootstrap.json" "$(wp "$WORK/data")"
  data_handling_checks

  log "prepare data that must survive msiexec /x"
  make_data "$WORK/data2"
  write_bootstrap "$WORK/bootstrap2.json" "$(wp "$WORK/data2")"

  log "msiexec /x $PRODUCT_CODE (ARP uninstall)"
  run_msi /x "$PRODUCT_CODE" /qn /norestart /l*v "$(wp "$WORK/uninstall.log")" \
    || { tail -30 "$WORK/uninstall.log" >&2 2>/dev/null || true; smoke_fail "msiexec /x failed"; }

  log "verify uninstall removed the program but not user data by default"
  for f in sonya-adventures.exe sonya-server.exe uninstall.exe; do
    [ ! -e "$INSTALL/$f" ] || smoke_fail "msiexec /x left $f in the install directory"
  done
  [ -f "$WORK/data2/.sonya-data.json" ] || smoke_fail "msiexec /x removed the data directory"
  [ -f "$WORK/data2/saves/slot1.json" ] || smoke_fail "msiexec /x removed saves"
  [ -f "$WORK/bootstrap2.json" ] || smoke_fail "msiexec /x removed the bootstrap"

  ARP_AFTER="$(ps_script "$WORK/arp.ps1" -ProductCode "$PRODUCT_CODE")"
  printf '%s\n' "$ARP_AFTER"
  printf '%s\n' "$ARP_AFTER" | grep -qx 'ARP=missing' || smoke_fail "ARP entry still exists after msiexec /x"
  SC_AFTER="$(ps_script "$WORK/shortcuts.ps1" -StartMenu "$START_MENU")"
  printf '%s\n' "$SC_AFTER"
  printf '%s\n' "$SC_AFTER" | grep -qx 'SHORTCUTDIR=missing' || smoke_fail "Start Menu shortcuts still exist after msiexec /x"

  echo
  echo "WINDOWS MSI SMOKE OK"
  exit 0
fi

# ---------------------------------------------------------------------------
# Wine branch (Linux/macOS): filesystem checks, data handling, msiexec /x.
# ARP registry and .lnk target inspection are not available without PowerShell,
# so this mode checks the installed files, the Start Menu folder and the helper.
# ---------------------------------------------------------------------------
log "install MSI under Wine into $INSTALL"
run_msi /i "$(wp "$MSI")" /qn /norestart "INSTALLDIR=$(wp "$INSTALL")" /l*v "$(wp "$WORK/install.log")" \
  || { tail -30 "$WORK/install.log" >&2 2>/dev/null || true; smoke_fail "msiexec /i failed under Wine"; }

log "verify installed files and PE resources"
check_installed_files

SHORTCUT_FOLDER="$(find "${WINEPREFIX:-$HOME/.wine}/drive_c/users" -type d -path '*Start Menu/Programs/Sonya Adventures' 2>/dev/null | head -n 1 || true)"
if [ -z "$SHORTCUT_FOLDER" ]; then
  smoke_fail "Start Menu folder 'Sonya Adventures' not found in the Wine prefix"
fi
SHORTCUT_COUNT="$(find "$SHORTCUT_FOLDER" -maxdepth 1 -name '*.lnk' 2>/dev/null | wc -l | tr -d ' ')"
if [ "$SHORTCUT_COUNT" -lt 2 ]; then
  smoke_fail "expected 2 Start Menu shortcuts, found $SHORTCUT_COUNT in $SHORTCUT_FOLDER"
fi
echo "smoke: Start Menu shortcuts: $(find "$SHORTCUT_FOLDER" -maxdepth 1 -name '*.lnk' -exec basename {} \; 2>/dev/null | tr '\n' ' ')"

if [ "${SMOKE_PACK_CHECK:-0}" = "1" ]; then
  pack_check_installed_game
else
  echo "smoke: skipping installed-game pack check under Wine (set SMOKE_PACK_CHECK=1 to try)"
fi

UNINSTALLER=(wine "$INSTALL/uninstall.exe")
log "prepare data + bootstrap for uninstaller test mode"
make_data "$WORK/data"
write_bootstrap "$WORK/bootstrap.json" "$(wp "$WORK/data")"
data_handling_checks

log "prepare data that must survive msiexec /x"
make_data "$WORK/data2"
write_bootstrap "$WORK/bootstrap2.json" "$(wp "$WORK/data2")"

log "msiexec /x $PRODUCT_CODE under Wine"
run_msi /x "$PRODUCT_CODE" /qn /norestart /l*v "$(wp "$WORK/uninstall.log")" \
  || { tail -30 "$WORK/uninstall.log" >&2 2>/dev/null || true; smoke_fail "msiexec /x failed under Wine"; }

log "verify uninstall removed the product registration but not user data by default"
# Wine's msiexec /x removes the ARP registration and shortcuts but may leave the
# program files behind (a Wine limitation, not an MSI authoring issue). The
# Windows branch above checks file removal strictly, so only warn here.
WINE_LEFTOVER=0
for f in sonya-adventures.exe sonya-server.exe uninstall.exe; do
  if [ -e "$INSTALL/$f" ]; then WINE_LEFTOVER=1; fi
done
if [ "$WINE_LEFTOVER" = "1" ]; then
  echo "smoke: WARNING: Wine's msiexec /x left program files behind (known Wine limitation; file removal is checked strictly on Windows)" >&2
fi
for key in "HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\$PRODUCT_CODE" \
           "HKLM\\Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\$PRODUCT_CODE" \
           "HKLM\\Software\\WOW6432Node\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\$PRODUCT_CODE"; do
  if wine reg query "$key" >/dev/null 2>&1; then
    smoke_fail "ARP key still exists under Wine after msiexec /x: $key"
  fi
done
[ -f "$WORK/data2/.sonya-data.json" ] || smoke_fail "msiexec /x removed the data directory"
[ -f "$WORK/data2/saves/slot1.json" ] || smoke_fail "msiexec /x removed saves"
[ -f "$WORK/bootstrap2.json" ] || smoke_fail "msiexec /x removed the bootstrap"
if [ -n "$SHORTCUT_FOLDER" ] && [ -d "$SHORTCUT_FOLDER" ]; then
  smoke_fail "Start Menu folder still exists after msiexec /x"
fi

echo
echo "WINE MSI SMOKE OK"
