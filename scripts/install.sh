#!/bin/bash
# First install: builds Watchtower (if needed), copies it to /Applications and opens it.
# For later updates use scripts/release.sh; the app updates itself.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

if [ ! -f dist/updates/appcast.json ]; then
  scripts/release.sh "First release"
elif [ ! -d dist/Watchtower.app ] || [ "${1:-}" = "--rebuild" ]; then
  scripts/build.sh release
fi

DEST="/Applications/Watchtower.app"
if pgrep -xq Watchtower; then
  echo "▸ Quitting the running Watchtower"
  pkill -TERM -x Watchtower || true
  for _ in $(seq 1 30); do pgrep -xq Watchtower || break; sleep 0.3; done
  # Still running (e.g. stuck on a dialog): stop it hard so `open` below starts the new copy, not the old one.
  if pgrep -xq Watchtower; then pkill -KILL -x Watchtower || true; sleep 0.5; fi
fi

rm -rf "$DEST.new"
/usr/bin/ditto dist/Watchtower.app "$DEST.new"
rm -rf "$DEST"
mv "$DEST.new" "$DEST"
open "$DEST"
echo "✓ Watchtower installed: $DEST"
