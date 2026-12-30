#!/usr/bin/env bash
# Single release entry point: version check, tests, per-platform installers,
# SHA256SUMS and release-manifest.json.
#
# Usage:
#   tools/release.sh [options]
#
# Options:
#   --targets linux,windows,macos|all   platforms to build (default: all)
#   --output DIR                        output directory (default: dist/<version>)
#   --sign                              sign artifacts when credentials exist
#   --require-signing                   fail unless every artifact is signed
#   --skip-tests                        skip tools/test.sh and icon checks
#   --skip-docker                       macOS-only: do not run the Docker targets
#   --clean                             remove dist/<version> before building
#   --bump                              sync version markers from buildinfo.go
#                                       and exit (unless --targets is also set)
#   --manifest-only                     only (re)build manifest + SHA256SUMS
#                                       from existing dist/ and manifest parts
#   --skip-manifest                     build artifacts, do not write manifest
#                                       (used by CI jobs that publish fragments)
#   --draft                             accepted for compatibility; no effect
#   -h, --help
#
# Environment:
#   GODOT_BIN, GO, PYTHON, DOCKER, GOCACHE ... see tools/release/common.sh
#
# Host behavior: on macOS the macOS artifacts are built natively and the
# Linux/Windows artifacts inside the Docker image from tools/release/docker;
# on Linux everything (except macOS) is built directly.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export ROOT
# shellcheck source=tools/release/common.sh
. "$ROOT/tools/release/common.sh"

TARGETS="all"
OUTPUT=""
SIGN=0
REQUIRE_SIGNING=0
SKIP_TESTS=0
SKIP_DOCKER=0
CLEAN=0
BUMP=0
MANIFEST_ONLY=0
SKIP_MANIFEST=0
TARGETS_GIVEN=0

usage() {
  sed -n '2,38p' "$0" | sed 's/^# \{0,1\}//'
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --targets)
      [ "$#" -ge 2 ] || die "--targets needs a value"
      TARGETS="$2"; TARGETS_GIVEN=1; shift 2 ;;
    --targets=*) TARGETS="${1#*=}"; TARGETS_GIVEN=1; shift ;;
    --output)
      [ "$#" -ge 2 ] || die "--output needs a value"
      OUTPUT="$2"; shift 2 ;;
    --output=*) OUTPUT="${1#*=}"; shift ;;
    --sign) SIGN=1; shift ;;
    --require-signing) SIGN=1; REQUIRE_SIGNING=1; shift ;;
    --skip-tests) SKIP_TESTS=1; shift ;;
    --skip-docker) SKIP_DOCKER=1; shift ;;
    --clean) CLEAN=1; shift ;;
    --bump) BUMP=1; shift ;;
    --manifest-only) MANIFEST_ONLY=1; shift ;;
    --skip-manifest) SKIP_MANIFEST=1; shift ;;
    --draft) shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown option: $1 (try --help)" ;;
  esac
done

PYTHON="${PYTHON:-python3}"
require_cmd "$PYTHON"
require_cmd git

VERSION="$(version_from_buildinfo)"
[ -n "$VERSION" ] || die "cannot read AppVersion from internal/buildinfo/buildinfo.go (tools/release.sh must live in <repo>/tools/)"
export VERSION

if [ -n "$OUTPUT" ]; then
  case "$OUTPUT" in
    /*) DIST_DIR="$OUTPUT" ;;
    *) DIST_DIR="$ROOT/$OUTPUT" ;;
  esac
else
  DIST_DIR="${DIST_DIR:-$ROOT/dist/$VERSION}"
fi
export DIST_DIR
MANIFEST_PARTS_DIR="${MANIFEST_PARTS_DIR:-$ROOT/build/release-parts/$VERSION}"
export MANIFEST_PARTS_DIR
export RELEASE_SIGN="$SIGN" RELEASE_REQUIRE_SIGNING="$REQUIRE_SIGNING"

HOST_OS="$(uname -s)"
GODOT_BIN="${GODOT_BIN:-godot}"
if ! command -v "$GODOT_BIN" >/dev/null 2>&1; then
  _mac_godot="${HOME:-}/Downloads/Godot.app/Contents/MacOS/Godot"
  if [ -x "$_mac_godot" ]; then
    GODOT_BIN="$_mac_godot"
  fi
fi
export GODOT_BIN

log "release $VERSION (commit $(release_commit), host $HOST_OS)"
log "dist: $DIST_DIR"
log "manifest parts: $MANIFEST_PARTS_DIR"

# ---------------------------------------------------------------------------
# Version markers
# ---------------------------------------------------------------------------
if [ "$BUMP" = "1" ]; then
  "$PYTHON" "$ROOT/tools/release/version_tool.py" bump --root "$ROOT" --version "$VERSION"
  if [ "$TARGETS_GIVEN" = "0" ] && [ "$MANIFEST_ONLY" = "0" ]; then
    exit 0
  fi
else
  "$PYTHON" "$ROOT/tools/release/version_tool.py" check --root "$ROOT" --version "$VERSION"
fi

# ---------------------------------------------------------------------------
# Manifest-only mode (CI publish job / local re-assembly)
# ---------------------------------------------------------------------------
run_manifest() {
  local extra=()
  if [ "$REQUIRE_SIGNING" = "1" ]; then
    extra=(--require-signing 1)
  fi
  "$PYTHON" "$ROOT/tools/release/manifest.py" \
    --dist "$DIST_DIR" \
    --parts "$MANIFEST_PARTS_DIR" \
    --root "$ROOT" \
    --version "$VERSION" \
    --out "$DIST_DIR/release-manifest.json" \
    --sums "$DIST_DIR/SHA256SUMS" \
    --sign-requested "$SIGN" \
    ${extra[@]+"${extra[@]}"}
}

if [ "$MANIFEST_ONLY" = "1" ]; then
  run_manifest
  exit 0
fi

# ---------------------------------------------------------------------------
# Clean
# ---------------------------------------------------------------------------
if [ "$CLEAN" = "1" ]; then
  case "$DIST_DIR" in
    /|"${HOME:-/nonexistent}"|"$ROOT") die "refusing to clean unsafe output directory: $DIST_DIR" ;;
  esac
  case "$DIST_DIR" in
    "$ROOT"/dist/*|"$ROOT"/build/*|/tmp/*|"$TMPDIR"*) ;;
    *) die "refusing to --clean a directory outside dist/, build/ or a temp dir: $DIST_DIR" ;;
  esac
  log "cleaning $DIST_DIR and $MANIFEST_PARTS_DIR"
  rm -rf -- "$DIST_DIR" "$MANIFEST_PARTS_DIR"
fi

# ---------------------------------------------------------------------------
# Tests
# ---------------------------------------------------------------------------
if [ "$SKIP_TESTS" = "0" ]; then
  if [ -f "$ROOT/tools/release/gen_icons.py" ]; then
    log "icon generator check"
    "$PYTHON" "$ROOT/tools/release/gen_icons.py" --check
    if [ -f "$ROOT/tools/release/check_icons.py" ]; then
      "$PYTHON" "$ROOT/tools/release/check_icons.py"
    fi
  fi
  if [ "$HOST_OS" = "Linux" ] || [ -x "$(command -v "$GODOT_BIN" 2>/dev/null || true)" ] || command -v "$GODOT_BIN" >/dev/null 2>&1; then
    log "verification pipeline (tools/test.sh)"
    GODOT_BIN="$GODOT_BIN" bash "$ROOT/tools/test.sh"
  else
    warn "Godot not found (set GODOT_BIN); skipping tools/test.sh. Use --skip-tests to silence this warning."
    if [ "$REQUIRE_SIGNING" = "1" ]; then
      die "refusing to continue with --require-signing while tests could not run"
    fi
  fi
else
  warn "tests skipped (--skip-tests)"
fi

# ---------------------------------------------------------------------------
# Per-platform builds
# ---------------------------------------------------------------------------
HAS_LINUX=0; HAS_WINDOWS=0; HAS_MACOS=0
IFS=',' read -r -a _target_list <<<"$TARGETS"
for t in "${_target_list[@]}"; do
  case "$t" in
    all) HAS_LINUX=1; HAS_WINDOWS=1; HAS_MACOS=1 ;;
    linux) HAS_LINUX=1 ;;
    windows) HAS_WINDOWS=1 ;;
    macos|darwin) HAS_MACOS=1 ;;
    none) ;;
    "") ;;
    *) die "unknown target: $t (use linux,windows,macos,all)" ;;
  esac
done

mkdir -p "$DIST_DIR" "$MANIFEST_PARTS_DIR"

build_in_docker() {
  local script_list="$1"
  local target="${2:-linux}"
  require_cmd docker
  docker info >/dev/null 2>&1 || die "Docker daemon is not available (start Docker or pass --skip-docker)"
  local dockerfile="$ROOT/tools/release/docker/Dockerfile"
  [ -f "$dockerfile" ] || die "missing $dockerfile"
  local tag
  tag="sonya-release-tools-${target}:$(sha256_file "$dockerfile" | cut -c1-12)"
  if ! docker image inspect "$tag" >/dev/null 2>&1; then
    log "docker build --target $target $tag"
    docker build --target "$target" -t "$tag" -f "$dockerfile" "$ROOT"
  fi
  local mounts=(-v "$ROOT:$ROOT" -w "$ROOT")
  case "$DIST_DIR" in
    "$ROOT"/*) ;;
    *) mounts+=(-v "$DIST_DIR:$DIST_DIR") ;;
  esac
  case "$MANIFEST_PARTS_DIR" in
    "$ROOT"/*) ;;
    *) mounts+=(-v "$MANIFEST_PARTS_DIR:$MANIFEST_PARTS_DIR") ;;
  esac
  local gpg_mounts=()
  local gpg_source="${GNUPGHOME:-$HOME/.gnupg}"
  if [ -n "${LINUX_GPG_KEY:-}" ] && [ -d "$gpg_source" ]; then
    # Read-only keyring for in-container GPG signing of AppImage/.deb.
    gpg_mounts=(-v "$gpg_source:/tmp/gnupg:ro" -e GNUPGHOME=/tmp/gnupg -e LINUX_GPG_KEY="${LINUX_GPG_KEY}")
  fi
  log "docker run: $script_list"
  local uid_args=()
  if [ "$(id -u)" != "0" ]; then
    uid_args=(--user "$(id -u):$(id -g)")
  fi
  docker run --rm "${uid_args[@]}" "${mounts[@]}" "${gpg_mounts[@]}" \
    -e HOME=/tmp \
    -e VERSION="$VERSION" \
    -e DIST_DIR="$DIST_DIR" \
    -e MANIFEST_PARTS_DIR="$MANIFEST_PARTS_DIR" \
    -e RELEASE_SIGN="$RELEASE_SIGN" \
    -e RELEASE_REQUIRE_SIGNING="$RELEASE_REQUIRE_SIGNING" \
    -e SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-}" \
    "$tag" bash -c "$script_list"
}

if [ "$HOST_OS" = "Linux" ]; then
  # Everything except macOS is built directly (CI linux job / container).
  if [ "$HAS_LINUX" = "1" ]; then
    log "linux artifacts"
    bash "$ROOT/tools/release/linux.sh"
  fi
  if [ "$HAS_WINDOWS" = "1" ]; then
    log "windows artifacts"
    bash "$ROOT/tools/release/windows-msi.sh"
  fi
  if [ "$HAS_MACOS" = "1" ]; then
    if [ "$TARGETS" = "all" ]; then
      warn "macOS artifacts are built only on a macOS runner; skipping macos"
    else
      die "macOS artifacts must be built on macOS (requested target: macos)"
    fi
  fi
elif [ "$HOST_OS" = "MINGW64_NT" ] || [ "$HOST_OS" = "MINGW32_NT" ] || [ "${HOST_OS#MINGW}" != "$HOST_OS" ] || [ "${HOST_OS#MSYS}" != "$HOST_OS" ] || [ "${HOST_OS#CYGWIN}" != "$HOST_OS" ]; then
  # Windows Git Bash (CI windows runner): MSI is built natively; Linux/macOS
  # artifacts need Linux/macOS hosts or Docker.
  if [ "$HAS_WINDOWS" = "1" ]; then
    log "windows artifacts (native Windows host)"
    bash "$ROOT/tools/release/windows-msi.sh"
  fi
  if [ "$HAS_LINUX" = "1" ]; then
    if [ "$SKIP_DOCKER" = "1" ]; then
      warn "--skip-docker: skipping Linux artifacts"
    else
      build_in_docker "bash tools/release/linux.sh" linux
    fi
  fi
  if [ "$HAS_MACOS" = "1" ]; then
    if [ "$TARGETS" = "all" ]; then
      warn "macOS artifacts are built only on a macOS runner; skipping macos"
    else
      die "macOS artifacts must be built on macOS (requested target: macos)"
    fi
  fi
else
  # macOS (or Windows Git Bash): macOS natively, Linux/Windows via Docker.
  if [ "$HAS_MACOS" = "1" ]; then
    if [ "$HOST_OS" = "Darwin" ]; then
      log "macos artifacts"
      bash "$ROOT/tools/release/macos.sh"
    else
      warn "macOS artifacts are built only on macOS; skipping macos"
    fi
  fi
  if [ "$HAS_LINUX" = "1" ] || [ "$HAS_WINDOWS" = "1" ]; then
    if [ "$SKIP_DOCKER" = "1" ]; then
      warn "--skip-docker: skipping Linux/Windows artifacts"
    else
      if [ "$HAS_LINUX" = "1" ]; then
        # Default image stage: Linux tools only, no Wine/WiX.
        build_in_docker "bash tools/release/linux.sh" linux
      fi
      if [ "$HAS_WINDOWS" = "1" ]; then
        # "wine" stage adds Wine + the WiX 5.0.2 CLI + rcedit.
        build_in_docker "bash tools/release/windows-msi.sh" wine
      fi
    fi
  fi
fi

# ---------------------------------------------------------------------------
# Manifest + checksums
# ---------------------------------------------------------------------------
if [ "$SKIP_MANIFEST" = "1" ]; then
  warn "manifest skipped (--skip-manifest); run tools/release.sh --manifest-only later"
  exit 0
fi
run_manifest

log "done: $DIST_DIR"
ls -lh "$DIST_DIR" | sed '1d'
