#!/bin/bash
# First install: builds Lighthouse (if needed), copies it to /Applications and opens it.
# Later: scripts/test-update.sh offers a new build to the installed app on this Mac ("Test build ready").
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

if [ ! -d dist/Lighthouse.app ] || [ "${1:-}" = "--rebuild" ]; then
  scripts/build.sh release
fi

DEST="/Applications/Lighthouse.app"
if pgrep -xq Lighthouse; then
  echo "▸ Quitting the running Lighthouse"
  pkill -TERM -x Lighthouse || true
  for _ in $(seq 1 30); do pgrep -xq Lighthouse || break; sleep 0.3; done
  # Still running (e.g. stuck on a dialog): stop it hard so `open` below starts the new copy, not the old one.
  if pgrep -xq Lighthouse; then pkill -KILL -x Lighthouse || true; sleep 0.5; fi
fi

rm -rf "$DEST.new"
/usr/bin/ditto dist/Lighthouse.app "$DEST.new"
rm -rf "$DEST"
mv "$DEST.new" "$DEST"
open "$DEST"
echo "✓ Lighthouse installed: $DEST"
