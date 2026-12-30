#!/usr/bin/env bash
# Build and package "Приключения кошки Сони" into build/ as a self-contained bundle:
# the Godot game pack (game.pck with all scripts/scenes/images/sounds/content),
# the Go sidecar, a portable Godot runtime and ready-to-run launchers.
#
#   ./build.sh [--clean] [--no-verify] [--no-archive]
#
# Flags:
#   --clean       remove the whole build/ directory before building
#   --no-verify   skip the packaged-game self-check (headless, PCK + sidecar + runtime)
#   --no-archive  do not create build/<package>.tar.gz
#
# Environment:
#   GODOT_BIN     path to the Godot 4.8 executable (auto-detected when omitted)
#   SONYA_VERSION package version (default 0.9.0)
#
# Notes:
#   * Works without Godot export templates: resources are packed with
#     `--export-pack` and the bundle carries the local Godot runtime
#     (on macOS the whole Godot.app, which is used as `--main-pack` runner).
#   * Requires: Go 1.27, Godot 4.8, bash, tar. No Python. Network is not used.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$SCRIPT_DIR"
cd "$ROOT"

CLEAN=0
VERIFY=1
ARCHIVE=1
while [ "$#" -gt 0 ]; do
  case "$1" in
    --clean) CLEAN=1 ;;
    --no-verify) VERIFY=0 ;;
    --no-archive) ARCHIVE=0 ;;
    -h|--help)
      sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "Unknown option: $1 (try --help)" >&2
      exit 2
      ;;
  esac
  shift
done

die() {
  echo "ERROR: $*" >&2
  exit 1
}

step() {
  echo
  echo "== $*"
}

show_log() {
  local file="$1"
  echo "---- last lines of $file ----" >&2
  tail -40 "$file" >&2 || true
  echo "-----------------------------" >&2
}

# ---------------------------------------------------------------------------
# Prerequisites and host detection
# ---------------------------------------------------------------------------
command -v go >/dev/null 2>&1 || die "Go 1.27 is not installed (go not found in PATH)"

VERSION="${SONYA_VERSION:-0.9.0}"

case "$(uname -s)" in
  Darwin)
    HOST_OS="macos"; GOOS="darwin"; PRESET="macOS"
    ;;
  Linux)
    HOST_OS="linux"; GOOS="linux"; PRESET="Linux"
    ;;
  MINGW*|MSYS*|CYGWIN*)
    HOST_OS="windows"; GOOS="windows"; PRESET="Windows Desktop"
    ;;
  *)
    die "Unsupported host OS: $(uname -s). This script packages for the host platform."
    ;;
esac

case "$(uname -m)" in
  arm64|aarch64)
    GOARCH="arm64"; HOST_ARCH="arm64"
    ;;
  x86_64|amd64)
    GOARCH="amd64"; HOST_ARCH="x86_64"
    ;;
  *)
    GOARCH="$(go env GOARCH)"
    HOST_ARCH="$GOARCH"
    ;;
esac

# Find Godot: $GODOT_BIN, `godot` in PATH, known application locations.
GODOT="${GODOT_BIN:-}"
if [ -z "$GODOT" ] || [ ! -x "$GODOT" ]; then
  if command -v godot >/dev/null 2>&1; then
    GODOT="$(command -v godot)"
  elif [ -x "/Applications/Godot.app/Contents/MacOS/Godot" ]; then
    GODOT="/Applications/Godot.app/Contents/MacOS/Godot"
  elif [ -x "$HOME/Applications/Godot.app/Contents/MacOS/Godot" ]; then
    GODOT="$HOME/Applications/Godot.app/Contents/MacOS/Godot"
  elif [ -x "$HOME/Downloads/Godot.app/Contents/MacOS/Godot" ]; then
    GODOT="$HOME/Downloads/Godot.app/Contents/MacOS/Godot"
  elif [ -x "/usr/local/bin/godot" ]; then
    GODOT="/usr/local/bin/godot"
  elif [ -x "/opt/homebrew/bin/godot" ]; then
    GODOT="/opt/homebrew/bin/godot"
  else
    GODOT=""
  fi
fi
[ -n "$GODOT" ] && [ -x "$GODOT" ] || die "Godot 4.8 not found. Set GODOT_BIN=/path/to/Godot executable."
GODOT_VERSION="$("$GODOT" --version 2>/dev/null | head -1 || true)"

# Resolve symlinks so a .app bundle can be located from the real executable path.
resolve_symlink() {
  local p="$1" target
  while [ -L "$p" ]; do
    target="$(readlink "$p")"
    case "$target" in
      /*) p="$target" ;;
      *) p="$(dirname "$p")/$target" ;;
    esac
  done
  printf '%s\n' "$p"
}
GODOT_REAL="$(resolve_symlink "$GODOT")"

PKG_NAME="sonya-adventures-${VERSION}-${HOST_OS}-${HOST_ARCH}"
SIDECAR_NAME="sonya-server"
if [ "$GOOS" = "windows" ]; then
  SIDECAR_NAME="sonya-server.exe"
fi

if [ "$CLEAN" = 1 ]; then
  [ -d "$ROOT/build" ] || true
  echo "Removing $ROOT/build"
  rm -rf "$ROOT/build"
fi

mkdir -p "$ROOT/build"
STAGE="$ROOT/build/.staging-${PKG_NAME}-$$"
LOG_DIR="$(mktemp -d "${TMPDIR:-/tmp}/sonya-build.XXXXXX")"
rm -rf "$STAGE"
mkdir -p "$STAGE"
cleanup() {
  if [ -n "${STAGE:-}" ] && [ -d "$STAGE" ]; then
    rm -rf "$STAGE"
  fi
  if [ -n "${LOG_DIR:-}" ] && [ -d "$LOG_DIR" ]; then
    rm -rf "$LOG_DIR"
  fi
  if [ -n "${GODOT_IMPORT_DONE:-}" ] && [ "${GODOT_IMPORT_DONE:-0}" = 1 ] && [ "${BUILD_OK:-0}" != 1 ]; then
    echo "Build failed; generated Godot import cache may have been refreshed (re-run the build after fixing the error)." >&2
  fi
}
trap cleanup EXIT

echo "Sonya Adventures $VERSION -> $HOST_OS/$HOST_ARCH"
echo "  Godot: $GODOT ($GODOT_VERSION)"
echo "  Go:    $(go version)"
echo "  Package: build/$PKG_NAME"

# ---------------------------------------------------------------------------
# 1. Content: regenerate from content-src and verify determinism
# ---------------------------------------------------------------------------
step "1/6 Regenerating content from content-src"
go run ./cmd/sonya-convert || die "content conversion failed"
go run ./cmd/sonya-convert -check || die "content check failed"

# ---------------------------------------------------------------------------
# 2. Go sidecar
# ---------------------------------------------------------------------------
step "2/6 Building Go sidecar ($GOOS/$GOARCH, CGO_ENABLED=0)"
CGO_ENABLED=0 GOOS="$GOOS" GOARCH="$GOARCH" \
  go build -trimpath -ldflags "-s -w -X main.version=${VERSION}" \
  -o "$STAGE/$SIDECAR_NAME" ./cmd/sonya-server || die "sidecar build failed"

# ---------------------------------------------------------------------------
# 3. Godot import + PCK (all scenes, scripts, images, fonts, sounds, JSON)
# ---------------------------------------------------------------------------
step "3/6 Importing assets and packing game.pck (preset: $PRESET)"
if ! "$GODOT" --headless --path "$ROOT/godot" --import > "$LOG_DIR/import.log" 2>&1; then
  show_log "$LOG_DIR/import.log"
  die "Godot asset import failed"
fi
GODOT_IMPORT_DONE=1
if ! "$GODOT" --headless --path "$ROOT/godot" --export-pack "$PRESET" "$STAGE/game.pck" > "$LOG_DIR/pack.log" 2>&1; then
  show_log "$LOG_DIR/pack.log"
  die "Godot PCK export failed"
fi
[ -s "$STAGE/game.pck" ] || die "game.pck was not produced"

# ---------------------------------------------------------------------------
# 4. Portable Godot runtime + launchers
# ---------------------------------------------------------------------------
step "4/6 Copying Godot runtime and writing launchers"
RUNTIME_DIR="$STAGE/runtime"
mkdir -p "$RUNTIME_DIR"

APP_BUNDLE=""
if [[ "$GODOT_REAL" =~ ^(.+\.app)/Contents/MacOS/[^/]+$ ]]; then
  APP_BUNDLE="${BASH_REMATCH[1]}"
elif [ "$HOST_OS" = "macos" ] && [ -d "$(dirname "$GODOT_REAL")/../Resources" ]; then
  APP_BUNDLE="$(cd "$(dirname "$GODOT_REAL")/.." && pwd -P | sed 's#/Contents$##')"
fi

if [ -n "$APP_BUNDLE" ] && [ -d "$APP_BUNDLE" ]; then
  # Copy the whole .app bundle so the runtime is a normal, self-contained macOS app.
  cp -R "$APP_BUNDLE" "$RUNTIME_DIR/Godot.app" || die "failed to copy Godot.app"
  RUNTIME_EXEC="$RUNTIME_DIR/Godot.app/Contents/MacOS/$(basename "$GODOT_REAL")"
else
  case "$GOOS" in
    windows)
      cp "$GODOT_REAL" "$RUNTIME_DIR/Godot.exe" || die "failed to copy Godot runtime"
      RUNTIME_EXEC="$RUNTIME_DIR/Godot.exe"
      ;;
    *)
      cp "$GODOT_REAL" "$RUNTIME_DIR/Godot" || die "failed to copy Godot runtime"
      chmod +x "$RUNTIME_DIR/Godot"
      RUNTIME_EXEC="$RUNTIME_DIR/Godot"
      ;;
  esac
fi
[ -x "$RUNTIME_EXEC" ] || die "portable runtime is not executable: $RUNTIME_EXEC"

# run.sh: works on Linux, macOS and (Git Bash / WSL) on Windows.
cat > "$STAGE/run.sh" <<'LAUNCHER'
#!/usr/bin/env bash
# Запуск упакованной игры «Приключения кошки Сони».
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SIDE="sonya-server"
case "$(uname -s)" in
  MINGW*|MSYS*|CYGWIN*) SIDE="sonya-server.exe" ;;
esac
if [ -f "$DIR/$SIDE" ]; then
  export SONYA_SERVER_PATH="$DIR/$SIDE"
fi
if [ -x "$DIR/runtime/Godot.app/Contents/MacOS/Godot" ]; then
  RUNTIME="$DIR/runtime/Godot.app/Contents/MacOS/Godot"
elif [ -x "$DIR/runtime/Godot" ]; then
  RUNTIME="$DIR/runtime/Godot"
elif [ -x "$DIR/runtime/Godot.exe" ]; then
  RUNTIME="$DIR/runtime/Godot.exe"
elif command -v godot >/dev/null 2>&1; then
  RUNTIME="$(command -v godot)"
else
  echo "Godot runtime not found in $DIR/runtime" >&2
  exit 1
fi
exec "$RUNTIME" --main-pack "$DIR/game.pck" "$@"
LAUNCHER
chmod +x "$STAGE/run.sh"

if [ "$HOST_OS" = "macos" ]; then
  # Double-clickable launcher for Finder.
  cat > "$STAGE/run.command" <<'LAUNCHER2'
#!/usr/bin/env bash
DIR="$(cd "$(dirname "$0")" && pwd)"
exec "$DIR/run.sh" "$@"
LAUNCHER2
  chmod +x "$STAGE/run.command"
fi

if [ "$HOST_OS" = "windows" ]; then
  # CRLF batch launcher for cmd.exe / Explorer.
  cat > "$STAGE/run.bat" <<'LAUNCHER3'
@echo off
setlocal
set "DIR=%~dp0"
if exist "%DIR%sonya-server.exe" set "SONYA_SERVER_PATH=%DIR%sonya-server.exe"
if exist "%DIR%runtime\Godot.exe" (
  set "RUNTIME=%DIR%runtime\Godot.exe"
) else (
  set "RUNTIME=godot"
)
"%RUNTIME%" --main-pack "%DIR%game.pck" %*
LAUNCHER3
fi

cat > "$STAGE/README.txt" <<EOF
Приключения кошки Сони — упакованная сборка ${VERSION} (${HOST_OS}/${HOST_ARCH})

Запуск:
  macOS:   ./run.command (двойной клик) или ./run.sh
  Linux:   ./run.sh
  Windows: run.bat

Состав пакета:
  game.pck         все ресурсы игры: сцены, скрипты, графика, шрифты, звуки, JSON-контент
  ${SIDECAR_NAME}  игровой сервер на Go (правила партии, таймер, очки/жизни/переходы уровней)
  runtime/         портативный runtime Godot 4.8 (запускает game.pck через --main-pack)
  run.sh / run.command / run.bat — лаунчеры: выставляют SONYA_SERVER_PATH и запускают игру

Требования к системе: та же ОС/архитектура, что в имени папки. Go, Python и Godot
устанавливать не нужно — всё необходимое уже внутри. Интернет не используется.

Одиночный прогресс сохраняется автоматически; LAN-матчи не сохраняются.

Сборка использует PCK (godot --export-pack) и локальный runtime Godot, поэтому не
требует экспортных шаблонов Godot. Для «нативного» экспорта без вложенного runtime
установите export templates 4.8 и используйте tools/package.sh.
EOF

# ---------------------------------------------------------------------------
# 5. Self-check of the packaged bundle
# ---------------------------------------------------------------------------
if [ "$VERIFY" = 1 ]; then
  step "5/6 Verifying the packaged bundle (PCK + runtime + sidecar, headless)"
  VERIFY_LOG="$LOG_DIR/pack_check.log"
  # Isolated data paths: the packaged self-check must start in the main menu
  # (env overrides skip the first-run data-folder wizard) and must never read
  # or write the player's real saves/settings/bootstrap.
  VERIFY_DATA="$LOG_DIR/verify-data"
  mkdir -p "$VERIFY_DATA/saves"
  if ! SONYA_SERVER_PATH="$STAGE/$SIDECAR_NAME" \
      SONYA_SAVE_DIR="$VERIFY_DATA/saves" \
      SONYA_SETTINGS_PATH="$VERIFY_DATA/settings.json" \
      SONYA_BOOTSTRAP_PATH="$VERIFY_DATA/bootstrap.json" \
      "$RUNTIME_EXEC" \
      --headless --main-pack "$STAGE/game.pck" --script res://checks/pack_check.gd \
      > "$VERIFY_LOG" 2>&1; then
    show_log "$VERIFY_LOG"
    die "packaged bundle self-check failed"
  fi
  if ! grep -q "PACK CHECK OK" "$VERIFY_LOG"; then
    show_log "$VERIFY_LOG"
    die "packaged bundle self-check did not report success"
  fi
  grep -E "PACK CHECK" "$VERIFY_LOG" | tail -2
else
  step "5/6 Verification skipped (--no-verify)"
fi

# ---------------------------------------------------------------------------
# 6. Install into build/ and archive
# ---------------------------------------------------------------------------
step "6/6 Installing into build/"
TARGET="$ROOT/build/$PKG_NAME"
rm -rf "$TARGET"
mv "$STAGE" "$TARGET"
STAGE=""   # moved; do not let the EXIT trap delete the installed package
BUILD_OK=1
GODOT_IMPORT_DONE=0

echo
echo "Package:  $TARGET"
du -sh "$TARGET" "$TARGET/game.pck" "$TARGET/$SIDECAR_NAME" 2>/dev/null | sed 's/^/          /'
case "$HOST_OS" in
  macos)   echo "Run:      \"$TARGET/run.command\"  (or ./run.sh)" ;;
  windows) echo "Run:      $TARGET/run.bat" ;;
  *)       echo "Run:      \"$TARGET/run.sh\"" ;;
esac

if [ "$ARCHIVE" = 1 ] && command -v tar >/dev/null 2>&1; then
  ARCHIVE_PATH="$ROOT/build/$PKG_NAME.tar.gz"
  tar -C "$ROOT/build" -czf "$ARCHIVE_PATH" "$PKG_NAME"
  echo "Archive:  $ARCHIVE_PATH ($(du -h "$ARCHIVE_PATH" | cut -f1 | tr -d ' '))"
fi

echo
echo "BUILD OK: $PKG_NAME"
