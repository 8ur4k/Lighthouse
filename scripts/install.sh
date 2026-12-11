#!/bin/bash
# İlk kurulum: Watchtower'ı derler (gerekirse), /Applications klasörüne kopyalar ve açar.
# Sonraki güncellemeler için scripts/release.sh kullanın; uygulama kendini günceller.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

if [ ! -f dist/updates/appcast.json ]; then
  scripts/release.sh "İlk sürüm: ağ, performans, depolama, cihazlar, güvenlik, kurallar ve yapay zeka asistanı"
elif [ ! -d dist/Watchtower.app ] || [ "${1:-}" = "--rebuild" ]; then
  scripts/build.sh release
fi

DEST="/Applications/Watchtower.app"
if pgrep -xq Watchtower; then
  echo "▸ Açık olan Watchtower kapatılıyor"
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
echo "✓ Watchtower kuruldu: $DEST"
