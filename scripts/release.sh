#!/bin/bash
# Builds a new Lighthouse version and publishes it as a GitHub Release (dist/updates holds the zips and the feed that
# scripts/github-release.sh uploads). Copies everywhere offer it within ~10 minutes ("Update and Restart").
# To try a change on this Mac first, without publishing anything, use scripts/test-update.sh.
#
#   scripts/release.sh "Release note" "Sürüm notu"  (1.0.0 → 1.0.1; separate several notes with |; the second text is
#                                                  the same notes in Turkish, shown in the app to Turkish users)
#   scripts/release.sh --minor "New features"      (1.0.x → 1.1.0)
#   scripts/release.sh --major "Big update"        (1.x → 2.0.0)
# A version not yet released (first release, or VERSION edited by hand) is used as it is.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

BUMP="patch"
case "${1:-}" in
  --minor) BUMP="minor"; shift ;;
  --major) BUMP="major"; shift ;;
esac
NOTES="${1:-Bug fixes and improvements}"
NOTES_TR="${2:-}"
[ -n "$NOTES_TR" ] || echo "⚠︎ No Turkish notes given (second argument): Turkish users will see the English notes."

VERSION="$(tr -d '[:space:]' < VERSION)"
IFS=. read -r MAJ MIN PAT <<< "$VERSION"
MAJ=${MAJ:-1}; MIN=${MIN:-0}; PAT=${PAT:-0}
RELEASED="$(/usr/bin/python3 -c 'import json,sys
try: print(json.load(open(sys.argv[1]))["latest"]["version"])
except Exception: print("")' "$ROOT/dist/updates/appcast.json")"
if [ "$RELEASED" = "$VERSION" ]; then
  case "$BUMP" in
    patch) VERSION="$MAJ.$MIN.$((PAT + 1))" ;;
    minor) VERSION="$MAJ.$((MIN + 1)).0" ;;
    major) VERSION="$((MAJ + 1)).0.0" ;;
  esac
fi
echo "$VERSION" > VERSION
BUILD=$(( $(tr -d '[:space:]' < BUILD_NUMBER) + 1 ))
echo "$BUILD" > BUILD_NUMBER

scripts/build.sh release

UPD="$ROOT/dist/updates"
mkdir -p "$UPD"
ZIP="Lighthouse-$VERSION-$BUILD.zip"
rm -f "$UPD/$ZIP"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$ROOT/dist/Lighthouse.app" "$UPD/$ZIP"
SHA="$(shasum -a 256 "$UPD/$ZIP" | awk '{print $1}')"
SIZE="$(stat -f %z "$UPD/$ZIP")"

/usr/bin/python3 "$ROOT/scripts/write-feed.py" "$UPD" "$VERSION" "$BUILD" "$ZIP" "$SHA" "$SIZE" "$NOTES" ${NOTES_TR:+--tr "$NOTES_TR"}

# Keep only the 5 newest archives
ls -1t "$UPD"/Lighthouse-*.zip 2>/dev/null | tail -n +6 | while read -r old; do rm -f "$old"; done

echo "✓ Released: Lighthouse $VERSION ($BUILD) — $(du -h "$UPD/$ZIP" | cut -f1)"

# Also publish it as a GitHub Release (only warns without gh)
"$ROOT/scripts/github-release.sh" "$VERSION" || echo "⚠︎ GitHub Release failed; later by hand: scripts/github-release.sh $VERSION"
