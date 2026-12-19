#!/bin/bash
# Publishes a version from dist/updates/appcast.json as a GitHub Release (tag v<version>) with its zip attached.
# Called by scripts/release.sh after every release; can also be run by hand:
#   scripts/github-release.sh            (latest entry of the feed)
#   scripts/github-release.sh 1.5.10     (a given version, if its zip is still in dist/updates)
# Needs the GitHub CLI (`brew install gh`) signed in once with `gh auth login`. Without it, it only prints a warning:
# the local release is already done and the in-app update works regardless.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
FEED="$ROOT/dist/updates/appcast.json"

if ! command -v gh >/dev/null 2>&1 || ! gh auth status >/dev/null 2>&1; then
  echo "⚠︎ GitHub Release skipped: GitHub CLI missing or not signed in (brew install gh && gh auth login)."
  echo "  Then by hand: scripts/github-release.sh"
  exit 0
fi

read -r VERSION BUILD ZIP < <(/usr/bin/python3 - "$FEED" "${1:-}" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
want = sys.argv[2]
e = next((h for h in d.get("history", [d["latest"]]) if not want or h["version"] == want), None)
if e is None: sys.exit("no such version in the feed: " + want)
print(e["version"], e["build"], e["url"])
PY
)
NOTES_FILE="$(mktemp)"
trap 'rm -f "$NOTES_FILE"' EXIT
/usr/bin/python3 - "$FEED" "$VERSION" "$(gh release list --limit 100 --json tagName -q '.[].tagName' 2>/dev/null | tr '\n' ' ')" > "$NOTES_FILE" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
hist = d.get("history", [d["latest"]])
e = next(h for h in hist if h["version"] == sys.argv[2])
published = set(sys.argv[3].split())
print("## What's new\n")
for n in e["notes"]: print(f"- {n}")   # English: the app shows the translations itself
# The full list of changes since the previous published release (the app's "See all changes" opens this page).
prev = next((h["version"] for h in hist if h["build"] < e["build"] and "v" + h["version"] in published and h["version"] != e["version"]), None)
if prev:
    print(f"\n**Full changelog:** https://github.com/8ur4k/Lighthouse/compare/v{prev}...v{e['version']}")
print(f"""
---

**Install:** download `{e['url']}`, unzip it and drag **Lighthouse.app** into your Applications folder.
If macOS warns on first launch: System Settings › Privacy & Security › **Open Anyway**.
Already using Lighthouse? It updates itself from inside the app.

<sub>Version {e['version']} (build {e['build']}) · {e['date']} · SHA-256 `{e['sha256']}`</sub>""")
PY

TAG="v$VERSION"
ASSET="$ROOT/dist/updates/$ZIP"
[ -f "$ASSET" ] || { echo "✗ Archive not found: $ASSET"; exit 1; }
if gh release view "$TAG" >/dev/null 2>&1; then
  gh release upload "$TAG" "$ASSET" --clobber
  gh release edit "$TAG" --notes-file "$NOTES_FILE" --title "Lighthouse $VERSION"
else
  # Tag the current commit when GitHub already has it, otherwise the default branch's tip.
  TARGET=()
  if git branch -r --contains HEAD 2>/dev/null | grep -q .; then TARGET=(--target "$(git rev-parse HEAD)"); fi
  gh release create "$TAG" "$ASSET" --title "Lighthouse $VERSION" --notes-file "$NOTES_FILE" --latest ${TARGET[@]+"${TARGET[@]}"}
fi
# The feed rides along on the newest release: installed copies read releases/latest/download/appcast.json.
LATEST="$(/usr/bin/python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["latest"]["version"])' "$FEED")"
if [ "$LATEST" = "$VERSION" ]; then gh release upload "$TAG" "$FEED" --clobber; fi
echo "✓ GitHub Release: $(gh release view "$TAG" --json url -q .url)"
