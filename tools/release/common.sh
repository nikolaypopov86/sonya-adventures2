#!/usr/bin/env bash
# Shared helpers for the release scripts (tools/release/*.sh).
#
# Source this file:  . "$ROOT/tools/release/common.sh"
#
# Inputs understood by the platform scripts (set by tools/release.sh or the CI
# job, all optional unless noted):
#   ROOT                  repository root (auto-detected)
#   VERSION               release version (auto-read from buildinfo.go)
#   DIST_DIR              where final artifacts go (default: $ROOT/dist/$VERSION)
#   MANIFEST_PARTS_DIR    where record_artifact writes per-file JSON fragments
#   RELEASE_SIGN          1 -> sign when credentials are available
#   RELEASE_REQUIRE_SIGNING 1 -> fail when signing is requested but impossible
#   RELEASE_PLATFORM      "linux" | "windows" | "macos" (informational)
#
# Never echo secrets. All functions are prefixed or intentionally short and
# generic (log/die/require_cmd/sha256_file/version_from_buildinfo/
# record_artifact/release_commit).

# shellcheck shell=bash

if [ -z "${ROOT:-}" ]; then
  _common_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  ROOT="$(cd "$_common_dir/../.." && pwd)"
  unset _common_dir
fi
export ROOT

log() {
  printf '\n== %s\n' "$*"
}

warn() {
  printf 'WARNING: %s\n' "$*" >&2
}

die() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

require_cmd() {
  local cmd="$1"
  command -v "$cmd" >/dev/null 2>&1 || die "required command not found: $cmd"
}

# Reads internal/buildinfo.AppVersion — the single source of the version.
version_from_buildinfo() {
  local file="$ROOT/internal/buildinfo/buildinfo.go"
  [ -f "$file" ] || die "buildinfo.go not found at $file"
  sed -nE 's/^[[:space:]]*const[[:space:]]+AppVersion[[:space:]]*=[[:space:]]*"([^"]+)".*/\1/p' "$file" | head -n 1
}

# SHA-256 of a file, lowercase hex. Works with sha256sum (Linux) and shasum (macOS).
sha256_file() {
  local file="$1"
  [ -f "$file" ] || die "sha256_file: no such file: $file"
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$file" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$file" | awk '{print $1}'
  else
    die "sha256sum/shasum not found"
  fi
}

release_commit() {
  git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || printf 'unknown'
}

# Converts "0.8.1" / "0.8.1-rc1" to the four-part numeric form needed by MSI
# and Windows version resources: "0.8.1.0" / "0.8.1.0" (suffix dropped).
version4_from() {
  local raw="${1:-$VERSION}"
  local core="${raw%%[-+]*}"
  local a b c
  IFS=. read -r a b c _ <<<"$core"
  [ -n "$a" ] || a=0
  [ -n "$b" ] || b=0
  [ -n "$c" ] || c=0
  printf '%s.%s.%s.0' "$a" "$b" "$c"
}

# record_artifact <file> <platform> <arch> <kind> <signed:true|false> <notarized:true|false>
#
# Writes one JSON fragment into $MANIFEST_PARTS_DIR describing a final artifact
# (name, platform, arch, kind, size, sha256, signed, notarized, and optionally
# required_bytes from $RECORD_REQUIRED_BYTES). tools/release/manifest.py later
# merges the fragments into release-manifest.json. The fragment is named after
# the file hash so concurrent/duplicate records are idempotent.
record_artifact() {
  local file="$1" platform="$2" arch="$3" kind="$4" signed="${5:-false}" notarized="${6:-false}"
  [ -f "$file" ] || die "record_artifact: missing file: $file"
  [ -n "${MANIFEST_PARTS_DIR:-}" ] || die "record_artifact: MANIFEST_PARTS_DIR is not set"
  local name size sha required="${RECORD_REQUIRED_BYTES:-}"
  name="$(basename "$file")"
  size="$(wc -c <"$file" | tr -d ' ')"
  sha="$(sha256_file "$file")"
  mkdir -p "$MANIFEST_PARTS_DIR"
  if command -v "${PYTHON:-python3}" >/dev/null 2>&1; then
    "${PYTHON:-python3}" - "$MANIFEST_PARTS_DIR" "$name" "$platform" "$arch" "$kind" \
      "$signed" "$notarized" "$size" "$sha" "$required" <<'PY'
import json
import os
import sys

(parts, name, platform, arch, kind, signed, notarized, size, sha, required) = sys.argv[1:11]
record = {
    "name": name,
    "platform": platform,
    "arch": arch,
    "kind": kind,
    "size": int(size),
    "sha256": sha,
    "signed": signed.lower() == "true",
    "notarized": notarized.lower() == "true",
}
if required:
    record["required_bytes"] = int(required)
out = os.path.join(parts, "%s-%s.json" % (sha[:16], name))
with open(out, "w", encoding="utf-8") as fh:
    json.dump(record, fh, ensure_ascii=False, indent=2, sort_keys=True)
    fh.write("\n")
PY
  else
    # Minimal fallback without Python: fields here are ASCII and need no escaping.
    local out="$MANIFEST_PARTS_DIR/${sha:0:16}-${name}.json"
    {
      printf '{\n'
      printf '  "name": "%s",\n' "$name"
      printf '  "platform": "%s",\n' "$platform"
      printf '  "arch": "%s",\n' "$arch"
      printf '  "kind": "%s",\n' "$kind"
      printf '  "size": %s,\n' "$size"
      printf '  "sha256": "%s",\n' "$sha"
      if [ "$signed" = "true" ] || [ "$signed" = "True" ]; then
        printf '  "signed": true,\n'
      else
        printf '  "signed": false,\n'
      fi
      if [ "$notarized" = "true" ] || [ "$notarized" = "True" ]; then
        printf '  "notarized": true\n'
      else
        printf '  "notarized": false\n'
      fi
      printf '}\n'
    } >"$out"
  fi
}

if [ -z "${VERSION:-}" ]; then
  VERSION="$(version_from_buildinfo)"
  export VERSION
fi

if [ -z "${DIST_DIR:-}" ]; then
  DIST_DIR="$ROOT/dist/$VERSION"
  export DIST_DIR
fi

if [ -z "${MANIFEST_PARTS_DIR:-}" ]; then
  MANIFEST_PARTS_DIR="$ROOT/build/release-parts/$VERSION"
  export MANIFEST_PARTS_DIR
fi

PYTHON="${PYTHON:-python3}"
export PYTHON

RELEASE_SIGN="${RELEASE_SIGN:-0}"
RELEASE_REQUIRE_SIGNING="${RELEASE_REQUIRE_SIGNING:-0}"
export RELEASE_SIGN RELEASE_REQUIRE_SIGNING
