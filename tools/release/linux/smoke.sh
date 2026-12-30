#!/usr/bin/env bash
# Smoke checks for the Linux release artifacts.
#
#   tools/release/linux/smoke.sh appimage <path.AppImage> [version]
#   tools/release/linux/smoke.sh deb      <path.deb>      [version]
#   tools/release/linux/smoke.sh appdir   <extracted AppDir> [version]
#
# Common checks: x86_64 ELF game executable and sidecar, AppRun, the .desktop
# entry, the 16..512 px hicolor icons generated from paw.png, the AppStream
# metadata, and an isolated headless run of the packaged game. The AppImage
# and AppDir layouts must also carry the top-level .desktop/icon/.DirIcon used
# by appimagetool; the .deb additionally has its control file, maintainer
# scripts and launcher checked.
#
# The headless run uses `--headless -- --pack-check` with a timeout: App reads
# the user argument `--pack-check`, isolates its data in a temporary folder,
# starts in the main menu and runs res://checks/pack_check.gd (shipped inside
# the PCK; only tests/* and bin/* are excluded by the export preset). Release
# export templates of Godot 4.8 do not support `--script`, so the check is a
# mode of the packaged game itself. It runs with an isolated HOME/XDG
# directory and the SONYA_SAVE_DIR/SONYA_SETTINGS_PATH dev overrides so it
# never touches real user data and does not depend on first-run bootstrap
# state.
#
# Environment:
#   SMOKE_PACK_CHECK=0          skip pack_check.gd (only --headless --quit)
#   SMOKE_PACK_CHECK_TIMEOUT=240 timeout for pack_check.gd (it has its own
#                               120 s watchdog)
#   SMOKE_QUIT_TIMEOUT=45       timeout for the --headless --quit sanity run
#   SMOKE_KEEP=1                keep the temporary extraction directory
#
# Requires: bash, file, timeout, dpkg-deb (deb mode only); ldd, python3,
# desktop-file-validate and appstreamcli are used when available.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

HICOLOR_SIZES=(16 24 32 48 64 128 256 512)
SMOKE_PACK_CHECK="${SMOKE_PACK_CHECK:-1}"
SMOKE_PACK_CHECK_TIMEOUT="${SMOKE_PACK_CHECK_TIMEOUT:-240}"
SMOKE_QUIT_TIMEOUT="${SMOKE_QUIT_TIMEOUT:-45}"
SMOKE_KEEP="${SMOKE_KEEP:-0}"

TMP_ROOT=""

log() { printf '\n== smoke: %s\n' "$*"; }
warn() { printf 'SMOKE WARNING: %s\n' "$*" >&2; }
die() { printf 'SMOKE ERROR: %s\n' "$*" >&2; exit 1; }

cleanup() {
  if [ -n "${TMP_ROOT:-}" ] && [ -d "$TMP_ROOT" ]; then
    if [ "$SMOKE_KEEP" = "1" ]; then
      printf 'smoke: kept temporary directory %s\n' "$TMP_ROOT" >&2
    else
      rm -rf -- "$TMP_ROOT"
    fi
  fi
}
trap cleanup EXIT

usage() {
  sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//'
}

# --- assertions -------------------------------------------------------------

assert_elf() {
  local f="$1" what="$2" desc
  [ -f "$f" ] || die "$what not found: $f"
  [ -x "$f" ] || die "$what is not executable: $f"
  desc="$(file -b "$f")"
  case "$desc" in
    *ELF*64-bit*) ;;
    *) die "$what is not a 64-bit ELF file: $desc" ;;
  esac
  case "$desc" in
    *x86-64*) ;;
    *) die "$what is not x86-64: $desc" ;;
  esac
}

assert_png() {
  local f="$1" size="$2" desc
  [ -s "$f" ] || die "icon missing or empty: $f"
  desc="$(file -b "$f")"
  case "$desc" in
    *PNG*image*) ;;
    *) die "not a PNG image: $f ($desc)" ;;
  esac
  case "$desc" in
    *"${size} x ${size}"*) ;;
    *) die "icon $f has unexpected dimensions (want ${size}x${size}): $desc" ;;
  esac
}

# --- checks shared by the AppImage/AppDir and .deb layouts -------------------

check_shared_files() {
  local root="$1" version="${2:-}"
  local desktop="$root/usr/share/applications/sonya-adventures.desktop"
  local meta="$root/usr/share/metainfo/com.sonya.adventures2.appdata.xml"

  [ -f "$desktop" ] || die "desktop entry missing: $desktop"
  grep -qxF 'Type=Application' "$desktop" || die "desktop entry has no Type=Application"
  grep -qxF 'Name=Приключения кошки Сони' "$desktop" || die "desktop entry has no Russian Name"
  grep -qxF 'Name[en]=Sonya Adventures' "$desktop" || die "desktop entry has no English Name"
  grep -qxF 'Exec=sonya-adventures' "$desktop" || die "desktop Exec is not sonya-adventures"
  grep -qxF 'Icon=sonya-adventures' "$desktop" || die "desktop Icon is not sonya-adventures"
  grep -qxF 'Terminal=false' "$desktop" || die "desktop entry must set Terminal=false"
  grep -q '^Categories=Game;' "$desktop" || die "desktop Categories must include Game"
  if command -v desktop-file-validate >/dev/null 2>&1; then
    desktop-file-validate "$desktop" || die "desktop-file-validate failed for $desktop"
  else
    warn "desktop-file-validate not available; skipped"
  fi

  local size
  for size in "${HICOLOR_SIZES[@]}"; do
    assert_png "$root/usr/share/icons/hicolor/${size}x${size}/apps/sonya-adventures.png" "$size"
  done

  [ -f "$meta" ] || die "AppStream metadata missing: $meta"
  grep -q '<id>com.sonya.adventures2</id>' "$meta" || die "AppStream metadata has no <id>com.sonya.adventures2</id>"
  grep -q '<launchable type="desktop-id">sonya-adventures.desktop</launchable>' "$meta" \
    || die "AppStream metadata has no launchable desktop-id"
  grep -q '<binary>sonya-adventures</binary>' "$meta" || die "AppStream metadata has no <binary>"
  grep -q '<name xml:lang="en">Sonya Adventures</name>' "$meta" || die "AppStream metadata has no English name"
  if [ -n "$version" ]; then
    grep -q "<release version=\"${version}\"" "$meta" \
      || die "AppStream metadata release version does not match $version"
  fi
  if command -v python3 >/dev/null 2>&1; then
    python3 -c 'import sys, xml.etree.ElementTree as ET; ET.parse(sys.argv[1])' "$meta" \
      || die "AppStream metadata is not well-formed XML: $meta"
  fi
  if command -v appstreamcli >/dev/null 2>&1; then
    local out
    if ! out="$(appstreamcli validate --no-net "$meta" 2>&1)"; then
      warn "appstreamcli validate reported problems (not fatal):"
      printf '%s\n' "$out" >&2 || true
    fi
  else
    warn "appstreamcli not available; AppStream validation skipped"
  fi
}

ldd_warn() {
  local f="$1" label="$2" out
  if ! command -v ldd >/dev/null 2>&1; then
    warn "ldd not available; skipped shared-library check for $label"
    return 0
  fi
  out="$(ldd "$f" 2>&1 || true)"
  case "$out" in
    *"not a dynamic executable"*|*"statically linked"*) return 0 ;;
  esac
  if printf '%s\n' "$out" | grep -q 'not found'; then
    warn "$label: unresolved shared libraries on this host (the .deb declares the runtime deps; expected on a minimal builder):"
    printf '%s\n' "$out" | grep 'not found' >&2 || true
  fi
  return 0
}

# Runs the packaged game headless with an isolated HOME/XDG and dev path
# overrides. $1 = directory containing the game executable and sonya-server,
# $2 = label used for the isolate/log directory.
run_game_checks() {
  local bindir="$1" label="$2"
  local game="$bindir/sonya-adventures"
  local isolate="$TMP_ROOT/run-$label"
  mkdir -p "$isolate/home" "$isolate/config" "$isolate/data" "$isolate/cache" \
    "$isolate/run" "$isolate/saves"
  chmod 700 "$isolate/run"
  local logfile

  log "headless --quit ($label)"
  logfile="$isolate/headless-quit.log"
  if ! env -u SONYA_SERVER_PATH -u SONYA_BOOTSTRAP_PATH \
      HOME="$isolate/home" \
      XDG_CONFIG_HOME="$isolate/config" \
      XDG_DATA_HOME="$isolate/data" \
      XDG_CACHE_HOME="$isolate/cache" \
      XDG_RUNTIME_DIR="$isolate/run" \
      SONYA_SAVE_DIR="$isolate/saves/saves" \
      SONYA_SETTINGS_PATH="$isolate/saves/settings.json" \
      timeout --kill-after=10 "$SMOKE_QUIT_TIMEOUT" "$game" --headless --quit \
      >"$logfile" 2>&1; then
    tail -n 60 "$logfile" >&2 || true
    die "$label: packaged game failed to start headless (--headless --quit); log: $logfile"
  fi
  printf 'headless --quit: OK\n'

  if [ "$SMOKE_PACK_CHECK" != "1" ]; then
    warn "SMOKE_PACK_CHECK=$SMOKE_PACK_CHECK: skipping res://checks/pack_check.gd"
    return 0
  fi

  log "pack_check.gd in the packaged game ($label)"
  logfile="$isolate/pack-check.log"
  if ! env -u SONYA_SERVER_PATH -u SONYA_BOOTSTRAP_PATH \
      HOME="$isolate/home" \
      XDG_CONFIG_HOME="$isolate/config" \
      XDG_DATA_HOME="$isolate/data" \
      XDG_CACHE_HOME="$isolate/cache" \
      XDG_RUNTIME_DIR="$isolate/run" \
      SONYA_SAVE_DIR="$isolate/saves/saves" \
      SONYA_SETTINGS_PATH="$isolate/saves/settings.json" \
      timeout --kill-after=10 "$SMOKE_PACK_CHECK_TIMEOUT" "$game" \
      --headless -- --pack-check >"$logfile" 2>&1; then
    tail -n 80 "$logfile" >&2 || true
    die "$label: res://checks/pack_check.gd failed in the packaged game; log: $logfile"
  fi
  grep -q 'PACK CHECK OK' "$logfile" || {
    tail -n 80 "$logfile" >&2 || true
    die "$label: pack_check.gd did not report PACK CHECK OK; log: $logfile"
  }
  grep -E 'PACK CHECK' "$logfile" | tail -n 2
}

check_appdir() {
  local root="$1" version="${2:-}"
  local desktop="$root/sonya-adventures.desktop"
  [ -d "$root" ] || die "AppDir not found: $root"

  assert_elf "$root/usr/bin/sonya-adventures" "game executable"
  assert_elf "$root/usr/bin/sonya-server" "sidecar"
  [ "$(dirname "$root/usr/bin/sonya-adventures")" = "$(dirname "$root/usr/bin/sonya-server")" ] \
    || die "sidecar is not next to the game executable"

  [ -f "$root/AppRun" ] || die "AppRun missing: $root/AppRun"
  [ -x "$root/AppRun" ] || die "AppRun is not executable"
  sh -n "$root/AppRun" || die "AppRun is not valid POSIX sh"

  check_shared_files "$root" "$version"

  # Top-level files used by appimagetool and the AppImage runtime.
  [ -f "$desktop" ] || die "top-level desktop entry missing: $desktop"
  # appimagetool injects X-AppImage-* keys (for example X-AppImage-Version)
  # into the top-level .desktop it packs; every other line must match the
  # installed usr/share/applications copy.
  local top_compared usr_compared
  top_compared="$(grep -v '^X-AppImage-' "$desktop" || true)"
  usr_compared="$(grep -v '^X-AppImage-' "$root/usr/share/applications/sonya-adventures.desktop" || true)"
  [ "$top_compared" = "$usr_compared" ] \
    || die "top-level desktop entry differs from usr/share/applications copy (ignoring X-AppImage-* keys)"
  if command -v desktop-file-validate >/dev/null 2>&1; then
    desktop-file-validate "$desktop" || die "desktop-file-validate failed for $desktop"
  fi
  [ -s "$root/sonya-adventures.png" ] || die "top-level icon missing: $root/sonya-adventures.png"
  cmp -s "$root/sonya-adventures.png" \
    "$root/usr/share/icons/hicolor/256x256/apps/sonya-adventures.png" \
    || die "top-level icon is not the 256 px icon"
  if [ -e "$root/.DirIcon" ] || [ -L "$root/.DirIcon" ]; then
    :
  else
    die "top-level .DirIcon missing"
  fi

  ldd_warn "$root/usr/bin/sonya-adventures" "game executable"
  ldd_warn "$root/usr/bin/sonya-server" "sidecar"

  run_game_checks "$root/usr/bin" "appdir"
}

check_appimage() {
  local image="$1" version="${2:-}"
  [ -f "$image" ] || die "AppImage not found: $image"
  [ -x "$image" ] || die "AppImage is not executable: $image"
  local extract="$TMP_ROOT/appimage-extract"
  mkdir -p "$extract"
  log "extract AppImage ($(basename "$image"))"
  # --appimage-extract is handled by the runtime itself and does not need FUSE.
  if ! (cd "$extract" && "$image" --appimage-extract >"$TMP_ROOT/appimage-extract.log" 2>&1); then
    tail -n 40 "$TMP_ROOT/appimage-extract.log" >&2 || true
    die "AppImage --appimage-extract failed"
  fi
  local root="$extract/squashfs-root"
  [ -d "$root" ] || die "AppImage extraction did not produce squashfs-root"
  check_appdir "$root" "$version"
}

check_deb() {
  local deb="$1" version="${2:-}"
  [ -f "$deb" ] || die ".deb not found: $deb"
  local root="$TMP_ROOT/deb-root"
  local ctrl="$TMP_ROOT/deb-control"
  local info="$TMP_ROOT/deb-info.txt"

  log "inspect .deb ($(basename "$deb"))"
  dpkg-deb -I "$deb" >"$info" || die "dpkg-deb -I failed"
  dpkg-deb -x "$deb" "$root" || die "dpkg-deb -x failed"
  dpkg-deb -e "$deb" "$ctrl" || die "dpkg-deb -e failed"

  local pkg arch ver installed
  pkg="$(dpkg-deb -f "$deb" Package)"
  arch="$(dpkg-deb -f "$deb" Architecture)"
  ver="$(dpkg-deb -f "$deb" Version)"
  installed="$(dpkg-deb -f "$deb" Installed-Size)"
  [ "$pkg" = "sonya-adventures" ] || die "Package is not sonya-adventures: $pkg"
  [ "$arch" = "amd64" ] || die "Architecture is not amd64: $arch"
  if [ -n "$version" ]; then
    [ "$ver" = "$version" ] || die "Version is $ver, expected $version"
  fi
  case "$installed" in
    ''|*[!0-9]*) die "Installed-Size is not a plain integer: $installed" ;;
  esac
  local actual
  actual="$(du -sk "$root" | awk '{print $1}')"
  if [ "$installed" -lt $((actual * 75 / 100)) ] || [ "$installed" -gt $((actual * 125 / 100 + 1)) ]; then
    die "Installed-Size ($installed KiB) is implausible for the unpacked tree (~$actual KiB)"
  fi
  [ "$(dpkg-deb -f "$deb" Section)" = "games" ] || die "Section is not games"
  [ -n "$(dpkg-deb -f "$deb" Maintainer)" ] || die "Maintainer is empty"
  [ -n "$(dpkg-deb -f "$deb" Description)" ] || die "Description is empty"
  local deps
  deps="$(dpkg-deb -f "$deb" Depends)"
  [ -n "$deps" ] || die "Depends is empty"
  local lib
  for lib in libc6 libstdc++6 libx11-6 libxrandr2 libxcursor1 libxinerama1 libxi6 \
      libgl1 libegl1 libasound2 libpulse0 libfontconfig1 libfreetype6 libudev1 \
      libdbus-1-3 libwayland-client0; do
    printf '%s\n' "$deps" | grep -q -- "$lib" || die "Depends does not mention $lib: $deps"
  done
  printf 'Package: %s  Version: %s  Architecture: %s  Installed-Size: %s KiB\n' \
    "$pkg" "$ver" "$arch" "$installed"

  [ -f "$ctrl/postinst" ] || die "DEBIAN/postinst missing"
  [ -f "$ctrl/postrm" ] || die "DEBIAN/postrm missing"
  sh -n "$ctrl/postinst" || die "DEBIAN/postinst is not valid POSIX sh"
  sh -n "$ctrl/postrm" || die "DEBIAN/postrm is not valid POSIX sh"

  assert_elf "$root/opt/sonya-adventures/sonya-adventures" "game executable"
  assert_elf "$root/opt/sonya-adventures/sonya-server" "sidecar"
  [ "$(dirname "$root/opt/sonya-adventures/sonya-adventures")" = \
    "$(dirname "$root/opt/sonya-adventures/sonya-server")" ] \
    || die "sidecar is not next to the game executable"

  local launcher="$root/usr/bin/sonya-adventures"
  [ -e "$launcher" ] || [ -L "$launcher" ] || die "launcher missing: $launcher"
  if [ -L "$launcher" ]; then
    local target
    target="$(readlink "$launcher")"
    case "$target" in
      *opt/sonya-adventures/sonya-adventures) ;;
      *) die "unexpected /usr/bin/sonya-adventures symlink target: $target" ;;
    esac
  else
    [ -x "$launcher" ] || die "launcher is not executable: $launcher"
    grep -q '/opt/sonya-adventures/sonya-adventures' "$launcher" \
      || die "launcher does not exec /opt/sonya-adventures/sonya-adventures"
  fi

  local uninstaller="$root/usr/bin/sonya-adventures-uninstall"
  [ -f "$uninstaller" ] || die "uninstaller missing: $uninstaller"
  [ -x "$uninstaller" ] || die "uninstaller is not executable"
  sh -n "$uninstaller" || die "uninstaller is not valid POSIX sh"
  if [ -f "$SCRIPT_DIR/../../uninstaller/linux-uninstall.sh" ]; then
    cmp -s "$uninstaller" "$SCRIPT_DIR/../../uninstaller/linux-uninstall.sh" \
      || die "installed uninstaller differs from tools/uninstaller/linux-uninstall.sh"
  fi

  check_shared_files "$root" "$version"

  ldd_warn "$root/opt/sonya-adventures/sonya-adventures" "game executable"
  ldd_warn "$root/opt/sonya-adventures/sonya-server" "sidecar"

  run_game_checks "$root/opt/sonya-adventures" "deb"
}

# --- main --------------------------------------------------------------------

MODE="${1:-}"
case "$MODE" in
  appimage|deb|appdir)
    [ "$#" -ge 2 ] || { usage >&2; exit 2; }
    ARTIFACT="$2"
    VERSION="${3:-}"
    ;;
  -h|--help)
    usage
    exit 0
    ;;
  *)
    usage >&2
    exit 2
    ;;
esac

TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/sonya-smoke.XXXXXX")"

case "$MODE" in
  appimage) check_appimage "$ARTIFACT" "$VERSION" ;;
  deb) check_deb "$ARTIFACT" "$VERSION" ;;
  appdir) check_appdir "$ARTIFACT" "$VERSION" ;;
esac

log "all checks passed for $MODE artifact"
