#!/usr/bin/env bash
# Build a local, ad-hoc signed copy without installing or publishing it.
set -euo pipefail
case "${1:-}" in
    ""|--build-only) ;;
    *) echo "Usage: bash scripts/run-fork.sh [--build-only]" >&2; exit 2 ;;
esac
project="$(cd "$(dirname "$0")/.." && pwd)"
if [[ -z "${DEVELOPER_DIR:-}" ]]; then
    DEVELOPER_DIR="$(xcode-select -p)"
    export DEVELOPER_DIR
fi
if [[ ! -d "$DEVELOPER_DIR/Platforms/MacOSX.platform" ]] || ! xcrun --find metal >/dev/null; then
    echo "Select full Xcode with the Metal Toolchain installed, or set DEVELOPER_DIR." >&2
    exit 1
fi
output="$(mktemp -d "${TMPDIR:-/tmp}/pace-fork.XXXXXXXX")"
PACE_LOCAL_DEVELOPMENT_BUILD=1 PACE_DEVELOPER_ID=- PACE_PREPARE_OUTPUT_DIR="$output" \
    bash "$project/scripts/prepare-release.sh"
if [[ "${1:-}" == "--build-only" ]]; then exit 0; fi
if pgrep -u "$(id -u)" -x Pace >/dev/null; then
    echo "Pace is already running. Quit it before opening $output/Pace.app. Both copies share local data."
    exit 0
fi
open "$output/Pace.app"
