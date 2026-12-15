#!/bin/bash
# Builds a new Watchtower version, publishes it to the local update feed and as a GitHub Release.
# A running copy shows its "Update and Restart" banner within a few seconds.
#
#   scripts/release.sh "Release note"              (1.0.0 → 1.0.1; separate several notes with |)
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
ZIP="Watchtower-$VERSION-$BUILD.zip"
rm -f "$UPD/$ZIP"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$ROOT/dist/Watchtower.app" "$UPD/$ZIP"
SHA="$(shasum -a 256 "$UPD/$ZIP" | awk '{print $1}')"
SIZE="$(stat -f %z "$UPD/$ZIP")"

/usr/bin/python3 - "$UPD" "$VERSION" "$BUILD" "$ZIP" "$SHA" "$SIZE" "$NOTES" <<'PY'
import datetime, json, os, sys
upd, version, build, zipname, sha, size, notes = sys.argv[1:8]
feed = os.path.join(upd, "appcast.json")
history = []
if os.path.exists(feed):
    try:
        old = json.load(open(feed, encoding="utf-8"))
        history = old.get("history") or [old["latest"]]
    except Exception:
        history = []
entry = {
    "version": version,
    "build": int(build),
    "date": datetime.date.today().isoformat(),
    "notes": [n.strip() for n in notes.replace("\n", "|").split("|") if n.strip()],
    "url": zipname,
    "sha256": sha,
    "size": int(size),
}
history = [h for h in history if h.get("build") != entry["build"]]
history.insert(0, entry)
tmp = feed + ".tmp"
with open(tmp, "w", encoding="utf-8") as f:
    json.dump({"latest": entry, "history": history[:40]}, f, ensure_ascii=False, indent=2)
os.replace(tmp, feed)
PY

# Keep only the 5 newest archives
ls -1t "$UPD"/Watchtower-*.zip 2>/dev/null | tail -n +6 | while read -r old; do rm -f "$old"; done

echo "✓ Released: Watchtower $VERSION ($BUILD) — $(du -h "$UPD/$ZIP" | cut -f1)"
echo "  Install it from the update banner inside the app."

# Also publish it as a GitHub Release (only warns without gh)
"$ROOT/scripts/github-release.sh" "$VERSION" || echo "⚠︎ GitHub Release failed; later by hand: scripts/github-release.sh $VERSION"
