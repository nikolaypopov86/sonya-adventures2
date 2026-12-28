#!/bin/sh
# Sync content-src/ from the upstream Python data directory, refresh
# content-src/source.lock, then rebuild godot/content, godot/assets and the
# embedded Go JSON (the converter does all of this after syncing).
#
# Usage: tools/sync-content.sh [path-to-upstream-data]
# Default upstream: ../sonya-adventures/data (commit cea9def).
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
DATA=${1:-../sonya-adventures/data}
cd "$ROOT"
exec go run ./cmd/sonya-convert -sync-source "$DATA"
