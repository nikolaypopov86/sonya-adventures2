#!/usr/bin/env bash
# Build the Linux release artifacts: AppImage, .deb and the standalone
# uninstaller copy. Runs on Linux, normally inside tools/release/docker/Dockerfile
# (Go 1.27, Godot 4.8 + export templates, appimagetool/linuxdeploy, dpkg-deb).
#
#   tools/release/linux.sh
#
# Inputs (environment, all optional unless noted):
#   DIST_DIR                  final artifact directory (default $ROOT/dist/$VERSION)
#   MANIFEST_PARTS_DIR        manifest fragments (default set by common.sh)
#   RELEASE_SIGN              1 -> GPG-sign AppImage and .deb when possible
#   RELEASE_REQUIRE_SIGNING   1 -> fail when signing is requested but impossible
#   LINUX_GPG_KEY             GPG key id/fingerprint/email used for signing
#   GODOT_BIN                 Godot 4.8 executable (default: godot on PATH)
#   APPIMAGE_TOOL             appimagetool override (default: appimagetool on PATH)
#   LINUXDEPLOY               linuxdeploy override (only with APPIMAGE_DEPLOY_LIBS=1)
#   APPIMAGE_DEPLOY_LIBS      1 -> let linuxdeploy copy shared-library deps into
#                             the AppDir before packing (default 0: system libs,
#                             the .deb declares the same runtime dependencies)
#   DEB_MAINTAINER            Maintainer field (default below)
#   DEB_HOMEPAGE              Homepage field (default: git origin)
#   RUN_SMOKE                 0 -> skip tools/release/linux/smoke.sh (default 1)
#   SMOKE_PACK_CHECK          forwarded to smoke.sh (default 1)
#
# The version is always read from internal/buildinfo.AppVersion (VERSION, when
# set by the orchestrator, must match it). Everything is staged in a mktemp
# directory: nothing is moved into DIST_DIR until the artifacts, the smoke
# checks and the manifest fragments have been produced. The temporary
# directory is removed on exit; set KEEP_WORK=1 to keep it for debugging.
#
# Release signing: with RELEASE_SIGN=1 and LINUX_GPG_KEY set, a detached
# armored signature (<file>.asc) is written next to the AppImage, the .deb and
# the uninstaller copy, verified, recorded as its own manifest artifact
# (kind "signature") and the artifacts are recorded with signed=true. Signing
# the uninstaller too matters because manifest.py --require-signing rejects
# any unsigned record. Without a usable key the build stays unsigned
# (warning) unless RELEASE_REQUIRE_SIGNING=1, in which case it fails.
#
# Artifacts written to DIST_DIR:
#   sonya-adventures-<version>-linux-x86_64.AppImage
#   sonya-adventures-<version>-linux-amd64.deb
#   sonya-adventures-uninstall.sh
#   [<artifact>.asc when signed]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tools/release/common.sh
if [ ! -f "$SCRIPT_DIR/common.sh" ]; then
  printf 'ERROR: %s is missing (shared release helpers)\n' "$SCRIPT_DIR/common.sh" >&2
  exit 1
fi
# shellcheck disable=SC1091
. "$SCRIPT_DIR/common.sh"

log "Linux release build (AppImage + .deb)"

if [ "$(uname -s)" != "Linux" ]; then
  die "tools/release/linux.sh builds Linux artifacts and must run on Linux (use the Docker image from tools/release/docker/Dockerfile elsewhere)"
fi
[ -d "$ROOT/godot" ] || die "Godot project not found: $ROOT/godot"
[ -f "$ROOT/tools/release/gen_icons.py" ] || die "missing icon generator: tools/release/gen_icons.py"
[ -f "$ROOT/tools/release/linux/smoke.sh" ] || die "missing smoke script: tools/release/linux/smoke.sh"
[ -f "$ROOT/tools/uninstaller/linux-uninstall.sh" ] || die "missing uninstaller: tools/uninstaller/linux-uninstall.sh"

cd "$ROOT"
umask 022

# ---------------------------------------------------------------------------
# Version, paths, tools
# ---------------------------------------------------------------------------
BUILDINFO_VERSION="$(version_from_buildinfo)"
[ -n "$BUILDINFO_VERSION" ] || die "cannot read AppVersion from internal/buildinfo/buildinfo.go"
if [ -n "${VERSION:-}" ] && [ "$VERSION" != "$BUILDINFO_VERSION" ]; then
  die "VERSION=$VERSION does not match internal/buildinfo.AppVersion=$BUILDINFO_VERSION"
fi
VERSION="$BUILDINFO_VERSION"
export VERSION

DIST_DIR="${DIST_DIR:-$ROOT/dist/$VERSION}"
MANIFEST_PARTS_DIR="${MANIFEST_PARTS_DIR:-$ROOT/build/release-parts/$VERSION}"
export DIST_DIR MANIFEST_PARTS_DIR
mkdir -p "$MANIFEST_PARTS_DIR"

GODOT_BIN="${GODOT_BIN:-godot}"
APPIMAGE_TOOL="${APPIMAGE_TOOL:-appimagetool}"
LINUXDEPLOY="${LINUXDEPLOY:-linuxdeploy}"
APPIMAGE_DEPLOY_LIBS="${APPIMAGE_DEPLOY_LIBS:-0}"
APPIMAGE_EXTRACT_AND_RUN="${APPIMAGE_EXTRACT_AND_RUN:-1}"
export APPIMAGE_EXTRACT_AND_RUN
DEB_MAINTAINER="${DEB_MAINTAINER:-Sonya Adventures Team <noreply@sonya-adventures.invalid>}"
DEB_HOMEPAGE="${DEB_HOMEPAGE:-https://github.com/nikolaypopov86/sonya-adventures2}"
RUN_SMOKE="${RUN_SMOKE:-1}"
SMOKE_PACK_CHECK="${SMOKE_PACK_CHECK:-1}"
KEEP_WORK="${KEEP_WORK:-0}"

WANT_SIGN=0
case "${RELEASE_SIGN:-0}" in 1|true|TRUE|yes|YES) WANT_SIGN=1 ;; esac
REQUIRE_SIGNING=0
case "${RELEASE_REQUIRE_SIGNING:-0}" in 1|true|TRUE|yes|YES)
  REQUIRE_SIGNING=1
  WANT_SIGN=1
  ;;
esac

# resolve_tool <name> <override>: an executable path, a name on PATH, or one of
# the known image locations.
resolve_tool() {
  local name="$1" override="$2" candidate
  if [ -x "$override" ]; then
    printf '%s\n' "$override"
    return 0
  fi
  if command -v "$override" >/dev/null 2>&1; then
    command -v "$override"
    return 0
  fi
  for candidate in "/usr/local/bin/$name" "/usr/bin/$name" "/opt/appimage-tools/$name"; do
    if [ -x "$candidate" ]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 1
}

require_cmd go
require_cmd python3
require_cmd file
require_cmd dpkg-deb
require_cmd timeout
require_cmd install
require_cmd du
require_cmd cmp
require_cmd awk
require_cmd sed

GODOT="$(resolve_tool godot "$GODOT_BIN")" \
  || die "Godot 4.8 not found: set GODOT_BIN (tried '$GODOT_BIN' and /usr/local/bin/godot). In the container it is installed at /usr/local/bin/godot."
APPIMAGETOOL="$(resolve_tool appimagetool "$APPIMAGE_TOOL")" \
  || die "appimagetool not found: set APPIMAGE_TOOL or put appimagetool on PATH. In the container it is installed at /usr/local/bin/appimagetool."

GODOT_VERSION="$("$GODOT" --version 2>/dev/null | head -n 1 || true)"
case "$GODOT_VERSION" in
  4.8*) ;;
  *) die "Godot 4.8 is required to export the 'Linux' preset; '$GODOT --version' reported '${GODOT_VERSION:-nothing}'" ;;
esac
log "Godot: $GODOT ($GODOT_VERSION)"

if [ "$APPIMAGE_DEPLOY_LIBS" = "1" ]; then
  LINUXDEPLOY_BIN="$(resolve_tool linuxdeploy "$LINUXDEPLOY")" \
    || die "APPIMAGE_DEPLOY_LIBS=1 but linuxdeploy was not found (set LINUXDEPLOY)"
else
  LINUXDEPLOY_BIN=""
fi

# ---------------------------------------------------------------------------
# Icons: regenerate from paw.png (deterministic) and verify the committed set
# ---------------------------------------------------------------------------
log "Icons from paw.png"
# The generator is deterministic and Python-stdlib-only; regenerate the
# committed outputs first (idempotent), then verify them. Both steps must pass.
python3 "$ROOT/tools/release/gen_icons.py" --source "$ROOT/paw.png" --out "$ROOT/godot" \
  || die "python3 tools/release/gen_icons.py failed"
python3 "$ROOT/tools/release/gen_icons.py" --source "$ROOT/paw.png" --out "$ROOT/godot" --check \
  || die "icons do not match paw.png after generation (tools/release/gen_icons.py --check)"

HICOLOR_SIZES=(16 24 32 48 64 128 256 512)
# icon_source <size>: the generator writes godot/icons/hicolor/<size>/apps/...;
# also accept the standard <size>x<size> directory name if it ever moves.
icon_source() {
  local size="$1"
  local plain="$ROOT/godot/icons/hicolor/${size}/apps/sonya-adventures.png"
  local xdir="$ROOT/godot/icons/hicolor/${size}x${size}/apps/sonya-adventures.png"
  if [ -f "$plain" ]; then
    printf '%s\n' "$plain"
  elif [ -f "$xdir" ]; then
    printf '%s\n' "$xdir"
  else
    return 1
  fi
}
for size in "${HICOLOR_SIZES[@]}"; do
  icon_source "$size" >/dev/null || die "icon for ${size}px is missing under godot/icons/hicolor; run tools/release/gen_icons.py"
done

# ---------------------------------------------------------------------------
# Staging
# ---------------------------------------------------------------------------
WORK="$(mktemp -d "${TMPDIR:-/tmp}/sonya-linux.XXXXXX")"
cleanup() {
  if [ "${KEEP_WORK:-0}" = "1" ] && [ -d "$WORK" ]; then
    printf 'linux.sh: kept working directory %s\n' "$WORK" >&2
  else
    rm -rf -- "$WORK"
  fi
}
trap cleanup EXIT
mkdir -p "$WORK/bin" "$WORK/export" "$WORK/out" "$WORK/logs"

show_log_and_die() {
  local logfile="$1" what="$2"
  printf '%s\n' "---- last lines of $logfile ----" >&2
  tail -n 50 "$logfile" >&2 || true
  die "$what (log: $logfile)"
}

# ---------------------------------------------------------------------------
# Sidecar (Go, linux/amd64, static)
# ---------------------------------------------------------------------------
log "Building sidecar (CGO_ENABLED=0 GOOS=linux GOARCH=amd64)"
if ! ( cd "$ROOT" && CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -trimpath \
    -ldflags "-s -w -X main.version=$VERSION" \
    -o "$WORK/bin/sonya-server" ./cmd/sonya-server ) >"$WORK/logs/sidecar-build.log" 2>&1; then
  show_log_and_die "$WORK/logs/sidecar-build.log" "sidecar build failed"
fi
[ -s "$WORK/bin/sonya-server" ] || die "sidecar build produced no file"
SIDECAR_DESC="$(file -b "$WORK/bin/sonya-server")"
case "$SIDECAR_DESC" in
  *ELF*64-bit*x86-64*) ;;
  *) die "sidecar is not an x86-64 ELF: $SIDECAR_DESC" ;;
esac
chmod 0755 "$WORK/bin/sonya-server"

# ---------------------------------------------------------------------------
# Godot import + export of the "Linux" preset (PCK embedded)
# ---------------------------------------------------------------------------
# The 'Linux' preset's binary_format/embed_pck lives in its [preset.N.options]
# block, after the [preset.N] block that carries name="Linux".
preset_embeds_pck() {
  awk -v want="Linux" '
    /^\[preset\.[0-9]+\]$/ { target = 0; opts = 0; next }
    /^\[preset\.[0-9]+\.options\]$/ { opts = target; next }
    /^\[/ { next }
    $0 == "name=\"" want "\"" { target = 1; next }
    target && opts && $0 == "binary_format/embed_pck=true" { found = 1 }
    END { exit(found ? 0 : 1) }
  ' "$ROOT/godot/export_presets.cfg"
}
[ -f "$ROOT/godot/export_presets.cfg" ] || die "missing godot/export_presets.cfg"
preset_embeds_pck || die "godot/export_presets.cfg: the 'Linux' preset must set binary_format/embed_pck=true (the AppImage/.deb ship a single self-contained executable)"

log "Godot import"
if ! "$GODOT" --headless --path "$ROOT/godot" --import >"$WORK/logs/godot-import.log" 2>&1; then
  show_log_and_die "$WORK/logs/godot-import.log" "Godot import failed (are the 4.8 export templates installed?)"
fi

EXPORTED="$WORK/export/sonya-adventures.x86_64"
log "Exporting Godot preset 'Linux' -> staging"
if ! "$GODOT" --headless --path "$ROOT/godot" --export-release "Linux" "$EXPORTED" \
    >"$WORK/logs/godot-export.log" 2>&1; then
  show_log_and_die "$WORK/logs/godot-export.log" "Godot export failed (preset 'Linux'; are the 4.8 export templates installed?)"
fi
if [ ! -s "$EXPORTED" ]; then
  show_log_and_die "$WORK/logs/godot-export.log" "Godot export reported success but $EXPORTED is missing or empty"
fi
EXPORTED_DESC="$(file -b "$EXPORTED")"
case "$EXPORTED_DESC" in
  *ELF*64-bit*x86-64*) ;;
  *) die "exported Linux game is not an x86-64 ELF: $EXPORTED_DESC" ;;
esac
if compgen -G "$WORK/export/*.pck" >/dev/null; then
  die "Godot export wrote a separate .pck although 'Linux' has embed_pck=true; the release must ship a single self-contained executable"
fi
chmod 0755 "$EXPORTED"

# ---------------------------------------------------------------------------
# Shared files: desktop entry, AppStream metadata, hicolor icons
# ---------------------------------------------------------------------------
render_template() { # <src> <dest> <mode>
  local src="$1" dest="$2" mode="$3"
  sed -e "s/@VERSION@/$VERSION/g" "$src" >"$dest"
  chmod "$mode" "$dest"
}
install_icons() { # <dest-root>
  local dest_root="$1" size src
  for size in "${HICOLOR_SIZES[@]}"; do
    src="$(icon_source "$size")" || die "icon for ${size}px is missing"
    install -D -m 0644 "$src" "$dest_root/usr/share/icons/hicolor/${size}x${size}/apps/sonya-adventures.png"
  done
}

# ---------------------------------------------------------------------------
# AppDir + AppImage
# ---------------------------------------------------------------------------
APPDIR="$WORK/AppDir"
install -d "$APPDIR/usr/bin" "$APPDIR/usr/share/applications" "$APPDIR/usr/share/metainfo"
install -m 0755 "$EXPORTED" "$APPDIR/usr/bin/sonya-adventures"
install -m 0755 "$WORK/bin/sonya-server" "$APPDIR/usr/bin/sonya-server"
install -m 0755 "$ROOT/tools/release/linux/AppRun" "$APPDIR/AppRun"
install_icons "$APPDIR"
render_template "$ROOT/tools/release/linux/sonya-adventures.desktop.in" \
  "$APPDIR/usr/share/applications/sonya-adventures.desktop" 0644
render_template "$ROOT/tools/release/linux/com.sonya.adventures2.appdata.xml.in" \
  "$APPDIR/usr/share/metainfo/com.sonya.adventures2.appdata.xml" 0644
# Top-level duplicates required by appimagetool / the AppImage runtime.
install -m 0644 "$APPDIR/usr/share/applications/sonya-adventures.desktop" "$APPDIR/sonya-adventures.desktop"
install -m 0644 "$APPDIR/usr/share/icons/hicolor/256x256/apps/sonya-adventures.png" "$APPDIR/sonya-adventures.png"
ln -sf sonya-adventures.png "$APPDIR/.DirIcon"

if [ -n "$LINUXDEPLOY_BIN" ]; then
  log "Deploying shared-library dependencies with linuxdeploy"
  if ! ( cd "$WORK" && "$LINUXDEPLOY_BIN" --appdir "$APPDIR" \
      --executable "$APPDIR/usr/bin/sonya-adventures" \
      --desktop-file "$APPDIR/usr/share/applications/sonya-adventures.desktop" \
      --icon-file "$APPDIR/usr/share/icons/hicolor/256x256/apps/sonya-adventures.png" ) \
      >"$WORK/logs/linuxdeploy.log" 2>&1; then
    show_log_and_die "$WORK/logs/linuxdeploy.log" "linuxdeploy failed"
  fi
fi

APPIMAGE_NAME="sonya-adventures-$VERSION-linux-x86_64.AppImage"
OUT_APPIMAGE_STAGE="$WORK/out/$APPIMAGE_NAME"
log "Packing AppImage with appimagetool"
if ! ( cd "$WORK/out" && ARCH=x86_64 "$APPIMAGETOOL" --no-appstream "$APPDIR" "$OUT_APPIMAGE_STAGE" ) \
    >"$WORK/logs/appimagetool.log" 2>&1; then
  show_log_and_die "$WORK/logs/appimagetool.log" "appimagetool failed"
fi
[ -s "$OUT_APPIMAGE_STAGE" ] || die "appimagetool produced no AppImage"
chmod 0755 "$OUT_APPIMAGE_STAGE"

# ---------------------------------------------------------------------------
# .deb
# ---------------------------------------------------------------------------
log "Building .deb"
DEBROOT="$WORK/debroot"
install -d "$DEBROOT/DEBIAN" "$DEBROOT/opt/sonya-adventures" "$DEBROOT/usr/bin" \
  "$DEBROOT/usr/share/applications" "$DEBROOT/usr/share/metainfo"
install -m 0755 "$EXPORTED" "$DEBROOT/opt/sonya-adventures/sonya-adventures"
install -m 0755 "$WORK/bin/sonya-server" "$DEBROOT/opt/sonya-adventures/sonya-server"
ln -s ../../opt/sonya-adventures/sonya-adventures "$DEBROOT/usr/bin/sonya-adventures"
install_icons "$DEBROOT"
render_template "$ROOT/tools/release/linux/sonya-adventures.desktop.in" \
  "$DEBROOT/usr/share/applications/sonya-adventures.desktop" 0644
render_template "$ROOT/tools/release/linux/com.sonya.adventures2.appdata.xml.in" \
  "$DEBROOT/usr/share/metainfo/com.sonya.adventures2.appdata.xml" 0644
sh -n "$ROOT/tools/uninstaller/linux-uninstall.sh" \
  || die "tools/uninstaller/linux-uninstall.sh is not valid POSIX sh"
install -m 0755 "$ROOT/tools/uninstaller/linux-uninstall.sh" \
  "$DEBROOT/usr/bin/sonya-adventures-uninstall"

# Installed-Size in KiB, computed from the actual staged tree (DEBIAN excluded).
INSTALLED_KIB="$(du -sk "$DEBROOT/opt" "$DEBROOT/usr" | awk '{ total += $1 } END { print total }')"
[ -n "$INSTALLED_KIB" ] || die "could not compute Installed-Size"

# Runtime dependencies: Godot 4.8 GL/audio/display libraries, the X11/Wayland
# stack and the glibc/libstdc++ the game links against. The Go sidecar is
# static. libasound2t64 is the Ubuntu 24.04 name, libasound2 the Debian 12 /
# Ubuntu 22.04 name. libgl1/libegl1 pull in libglx0/libglapi/libegl vendor libs.
DEB_DEPENDS="libc6, libstdc++6, libgcc-s1, libx11-6, libxext6, libxrandr2, libxcursor1, libxinerama1, libxi6, libxrender1, libxfixes3, libgl1, libegl1, libasound2t64 | libasound2, libpulse0, libfontconfig1, libfreetype6, libudev1, libdbus-1-3, libwayland-client0, libwayland-cursor0, libwayland-egl1, libxkbcommon0"

{
  cat <<EOF
Package: sonya-adventures
Version: $VERSION
Architecture: amd64
Maintainer: $DEB_MAINTAINER
Installed-Size: $INSTALLED_KIB
Depends: $DEB_DEPENDS
Section: games
Priority: optional
EOF
  if [ -n "$DEB_HOMEPAGE" ]; then
    printf 'Homepage: %s\n' "$DEB_HOMEPAGE"
  fi
  cat <<EOF
Description: Arcade platformer "Sonya Adventures" / «Приключения кошки Сони»
 Arcade platformer about a cat named Sonya: collect coins and fruit, clear
 the levels and keep her hearts.
 .
 «Приключения кошки Сони» — аркадный платформер о кошке Соне: собирайте
 монеты и фрукты, проходите уровни и берегите жизни.
EOF
} >"$DEBROOT/DEBIAN/control"
chmod 0644 "$DEBROOT/DEBIAN/control"

cat >"$DEBROOT/DEBIAN/postinst" <<'EOF'
#!/bin/sh
# Refresh the desktop/icon caches after install or upgrade. Never touches
# user data (saves, settings, bootstrap).
set -e
if command -v update-desktop-database >/dev/null 2>&1; then
  update-desktop-database -q /usr/share/applications >/dev/null 2>&1 || true
fi
if command -v gtk-update-icon-cache >/dev/null 2>&1; then
  gtk-update-icon-cache -q -t -f /usr/share/icons/hicolor >/dev/null 2>&1 || true
fi
exit 0
EOF
cat >"$DEBROOT/DEBIAN/postrm" <<'EOF'
#!/bin/sh
# Refresh caches after removal. User data (saves, settings, bootstrap) is
# never deleted here: sonya-adventures-uninstall asks separately, validates
# the directory and only then removes it. Plain apt remove/purge keeps data.
set -e
if [ "${1:-}" = "remove" ] || [ "${1:-}" = "purge" ]; then
  if command -v update-desktop-database >/dev/null 2>&1; then
    update-desktop-database -q /usr/share/applications >/dev/null 2>&1 || true
  fi
  if command -v gtk-update-icon-cache >/dev/null 2>&1; then
    gtk-update-icon-cache -q -t -f /usr/share/icons/hicolor >/dev/null 2>&1 || true
  fi
fi
exit 0
EOF
chmod 0755 "$DEBROOT/DEBIAN/postinst" "$DEBROOT/DEBIAN/postrm"

DEB_NAME="sonya-adventures-$VERSION-linux-amd64.deb"
OUT_DEB_STAGE="$WORK/out/$DEB_NAME"
DPKG_DEB_HELP="$(dpkg-deb --help 2>&1 || true)"
case "$DPKG_DEB_HELP" in
  *--root-owner-group*)
    if ! dpkg-deb --root-owner-group --build "$DEBROOT" "$OUT_DEB_STAGE" \
        >"$WORK/logs/dpkg-deb.log" 2>&1; then
      show_log_and_die "$WORK/logs/dpkg-deb.log" "dpkg-deb build failed"
    fi
    ;;
  *)
    require_cmd fakeroot
    if ! fakeroot -- dpkg-deb --build "$DEBROOT" "$OUT_DEB_STAGE" \
        >"$WORK/logs/dpkg-deb.log" 2>&1; then
      show_log_and_die "$WORK/logs/dpkg-deb.log" "fakeroot dpkg-deb build failed"
    fi
    ;;
esac
[ -s "$OUT_DEB_STAGE" ] || die "dpkg-deb produced no .deb"

# ---------------------------------------------------------------------------
# Standalone uninstaller copy
# ---------------------------------------------------------------------------
install -m 0755 "$ROOT/tools/uninstaller/linux-uninstall.sh" \
  "$WORK/out/sonya-adventures-uninstall.sh"

# ---------------------------------------------------------------------------
# Smoke checks on the staged artifacts (extraction, layout, headless pack_check)
# ---------------------------------------------------------------------------
if [ "$RUN_SMOKE" = "1" ]; then
  log "Smoke-checking staged AppImage"
  SMOKE_PACK_CHECK="$SMOKE_PACK_CHECK" bash "$ROOT/tools/release/linux/smoke.sh" \
    appimage "$OUT_APPIMAGE_STAGE" "$VERSION" \
    || die "AppImage smoke checks failed for $OUT_APPIMAGE_STAGE"
  log "Smoke-checking staged .deb"
  SMOKE_PACK_CHECK="$SMOKE_PACK_CHECK" bash "$ROOT/tools/release/linux/smoke.sh" \
    deb "$OUT_DEB_STAGE" "$VERSION" \
    || die ".deb smoke checks failed for $OUT_DEB_STAGE"
else
  warn "RUN_SMOKE=$RUN_SMOKE: artifact smoke checks skipped by request"
fi

# ---------------------------------------------------------------------------
# Optional GPG detached signatures (.asc)
# ---------------------------------------------------------------------------
signing_unavailable() {
  if [ "$REQUIRE_SIGNING" = "1" ]; then
    die "RELEASE_REQUIRE_SIGNING=1 but signing is impossible: $*"
  fi
  warn "signing requested but impossible: $* — continuing with unsigned artifacts"
}

maybe_sign() {
  local file="$1" sig="$1.asc" logfile="$WORK/logs/gpg-sign.log"
  rm -f -- "$sig"
  [ "$WANT_SIGN" = "1" ] || return 0
  if ! command -v gpg >/dev/null 2>&1; then
    signing_unavailable "gpg is not installed"
    return 0
  fi
  if [ -z "${LINUX_GPG_KEY:-}" ]; then
    signing_unavailable "LINUX_GPG_KEY is not set"
    return 0
  fi
  log "Signing $(basename "$file") with GPG key $LINUX_GPG_KEY"
  if ! gpg --batch --yes --pinentry-mode loopback --armor --detach-sign \
      --local-user "$LINUX_GPG_KEY" --output "$sig" "$file" >"$logfile" 2>&1; then
    rm -f -- "$sig"
    tail -n 20 "$logfile" >&2 || true
    signing_unavailable "gpg --detach-sign failed for $(basename "$file")"
    return 0
  fi
  if [ ! -s "$sig" ] || ! gpg --batch --verify "$sig" "$file" >/dev/null 2>&1; then
    rm -f -- "$sig"
    signing_unavailable "the signature of $(basename "$file") could not be verified"
    return 0
  fi
}

OUT_UNINSTALLER_STAGE="$WORK/out/sonya-adventures-uninstall.sh"
maybe_sign "$OUT_APPIMAGE_STAGE"
maybe_sign "$OUT_DEB_STAGE"
maybe_sign "$OUT_UNINSTALLER_STAGE"

APPIMAGE_SIGNED=false
if [ -f "$OUT_APPIMAGE_STAGE.asc" ]; then APPIMAGE_SIGNED=true; fi
DEB_SIGNED=false
if [ -f "$OUT_DEB_STAGE.asc" ]; then DEB_SIGNED=true; fi
UNINSTALLER_SIGNED=false
if [ -f "$OUT_UNINSTALLER_STAGE.asc" ]; then UNINSTALLER_SIGNED=true; fi
if [ "$APPIMAGE_SIGNED" = "true" ] && [ "$DEB_SIGNED" = "true" ] && [ "$UNINSTALLER_SIGNED" = "true" ]; then
  log "Signed: AppImage, .deb and uninstaller (.asc)"
elif [ "$WANT_SIGN" = "1" ]; then
  warn "release is only partially signed or unsigned (AppImage signed=$APPIMAGE_SIGNED, .deb signed=$DEB_SIGNED, uninstaller signed=$UNINSTALLER_SIGNED)"
fi

# ---------------------------------------------------------------------------
# Manifest fragments (written before the files are moved into DIST_DIR)
# ---------------------------------------------------------------------------
APPIMAGE_BYTES="$(wc -c <"$OUT_APPIMAGE_STAGE" | tr -d ' ')"
DEB_REQUIRED_BYTES="$(du -sb "$DEBROOT/opt" "$DEBROOT/usr" | awk '{ total += $1 } END { printf "%d\n", total * 11 / 10 }')"
[ -n "$APPIMAGE_BYTES" ] || die "could not compute the AppImage size"
[ -n "$DEB_REQUIRED_BYTES" ] || die "could not compute the .deb install footprint"

RECORD_REQUIRED_BYTES="$APPIMAGE_BYTES" record_artifact \
  "$OUT_APPIMAGE_STAGE" "linux" "x86_64" "appimage" "$APPIMAGE_SIGNED" "false"
RECORD_REQUIRED_BYTES="$DEB_REQUIRED_BYTES" record_artifact \
  "$OUT_DEB_STAGE" "linux" "amd64" "deb" "$DEB_SIGNED" "false"
RECORD_REQUIRED_BYTES='' record_artifact \
  "$OUT_UNINSTALLER_STAGE" "linux" "any" "uninstaller" "$UNINSTALLER_SIGNED" "false"
if [ "$APPIMAGE_SIGNED" = "true" ]; then
  RECORD_REQUIRED_BYTES='' record_artifact \
    "$OUT_APPIMAGE_STAGE.asc" "linux" "any" "signature" "true" "false"
fi
if [ "$DEB_SIGNED" = "true" ]; then
  RECORD_REQUIRED_BYTES='' record_artifact \
    "$OUT_DEB_STAGE.asc" "linux" "any" "signature" "true" "false"
fi
if [ "$UNINSTALLER_SIGNED" = "true" ]; then
  RECORD_REQUIRED_BYTES='' record_artifact \
    "$OUT_UNINSTALLER_STAGE.asc" "linux" "any" "signature" "true" "false"
fi

# ---------------------------------------------------------------------------
# Commit: only now move the verified files into DIST_DIR
# ---------------------------------------------------------------------------
log "Moving verified artifacts into $DIST_DIR"
mkdir -p "$DIST_DIR"
for f in "$WORK/out"/*; do
  [ -f "$f" ] || continue
  mv -f -- "$f" "$DIST_DIR/"
done

for f in "$DIST_DIR/$APPIMAGE_NAME" "$DIST_DIR/$DEB_NAME" "$DIST_DIR/sonya-adventures-uninstall.sh"; do
  [ -s "$f" ] || die "artifact missing after commit: $f"
  printf '  %s  %s  sha256=%s\n' "$(wc -c <"$f" | tr -d ' ')" "$(basename "$f")" "$(sha256_file "$f")"
done
if [ "$APPIMAGE_SIGNED" = "true" ]; then
  printf '  %s  %s\n' "$(wc -c <"$DIST_DIR/$APPIMAGE_NAME.asc" | tr -d ' ')" "$APPIMAGE_NAME.asc"
fi
if [ "$DEB_SIGNED" = "true" ]; then
  printf '  %s  %s\n' "$(wc -c <"$DIST_DIR/$DEB_NAME.asc" | tr -d ' ')" "$DEB_NAME.asc"
fi
if [ "$UNINSTALLER_SIGNED" = "true" ]; then
  printf '  %s  %s\n' "$(wc -c <"$DIST_DIR/sonya-adventures-uninstall.sh.asc" | tr -d ' ')" "sonya-adventures-uninstall.sh.asc"
fi

log "Linux artifacts done ($VERSION): $DIST_DIR"
