#!/bin/bash
# Builds a test version and offers it only to Lighthouse on this Mac: within a second or two the running app shows
# "Test build ready" in the sidebar. Nothing is published. When you are happy with it, publish with scripts/release.sh.
#
#   scripts/test-update.sh "What changed" "Ne değişti"   (separate several notes with |; the second text is the
#                                                         same notes in Turkish, shown in the app to Turkish users)
#
# Test builds live in ~/Library/Application Support/Lighthouse/Local Updates (the app finds that folder by itself).
# The first test build after a release moves VERSION to the next patch version; scripts/release.sh then publishes it.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
NOTES="${1:-Test build}"
NOTES_TR="${2:-}"

VERSION="$(tr -d '[:space:]' < VERSION)"
RELEASED="$(/usr/bin/python3 -c 'import json,sys
try: print(json.load(open(sys.argv[1]))["latest"]["version"])
except Exception: print("")' "$ROOT/dist/updates/appcast.json")"
if [ "$RELEASED" = "$VERSION" ]; then
  IFS=. read -r MAJ MIN PAT <<< "$VERSION"
  VERSION="$MAJ.$MIN.$((PAT + 1))"
  echo "$VERSION" > VERSION
fi
BUILD=$(( $(tr -d '[:space:]' < BUILD_NUMBER) + 1 ))
echo "$BUILD" > BUILD_NUMBER

scripts/build.sh release

# The data folder of the installed copy: "Lighthouse", or "Watchtower" until a copy from before the rename has updated
# (the new version renames it at its first start).
SUPPORT="$HOME/Library/Application Support"
LOCAL="$SUPPORT/Lighthouse/Local Updates"
if [ ! -d "$SUPPORT/Lighthouse" ] && [ -d "$SUPPORT/Watchtower" ]; then LOCAL="$SUPPORT/Watchtower/Local Updates"; fi
mkdir -p "$LOCAL"
ZIP="Lighthouse-$VERSION-$BUILD-test.zip"
rm -f "$LOCAL/$ZIP"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$ROOT/dist/Lighthouse.app" "$LOCAL/$ZIP"
SHA="$(shasum -a 256 "$LOCAL/$ZIP" | awk '{print $1}')"
SIZE="$(stat -f %z "$LOCAL/$ZIP")"
/usr/bin/python3 "$ROOT/scripts/write-feed.py" "$LOCAL" "$VERSION" "$BUILD" "$ZIP" "$SHA" "$SIZE" "$NOTES" ${NOTES_TR:+--tr "$NOTES_TR"} --test

# Keep only the 3 newest test archives
ls -1t "$LOCAL"/Lighthouse-*.zip "$LOCAL"/Watchtower-*.zip 2>/dev/null | tail -n +4 | while read -r old; do rm -f "$old"; done

echo "✓ Test build $VERSION ($BUILD) is offered to Lighthouse on this Mac — $(du -h "$LOCAL/$ZIP" | cut -f1)"
