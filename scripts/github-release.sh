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
  echo "⚠︎ GitHub Release atlandı: GitHub CLI kurulu ya da oturum açık değil (brew install gh && gh auth login)."
  echo "  Sonra elle: scripts/github-release.sh"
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
/usr/bin/python3 - "$FEED" "$VERSION" > "$NOTES_FILE" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
e = next(h for h in d.get("history", [d["latest"]]) if h["version"] == sys.argv[2])
print("## Yenilikler\n")
for n in e["notes"]: print(f"- {n}")
print(f"""
---

**Kurulum:** `{e['url']}` dosyasını indirin, açın ve **Watchtower.app**'i Uygulamalar klasörüne sürükleyin.
İlk açılışta macOS uyarırsa: Sistem Ayarları › Gizlilik ve Güvenlik › **Yine de Aç**.
Watchtower zaten kuruluysa uygulama içinden güncelleyebilirsiniz.

<sub>Sürüm {e['version']} (yapı {e['build']}) · {e['date']} · SHA-256 `{e['sha256']}`</sub>""")
PY

TAG="v$VERSION"
ASSET="$ROOT/dist/updates/$ZIP"
[ -f "$ASSET" ] || { echo "✗ Arşiv bulunamadı: $ASSET"; exit 1; }
if gh release view "$TAG" >/dev/null 2>&1; then
  gh release upload "$TAG" "$ASSET" --clobber
  gh release edit "$TAG" --notes-file "$NOTES_FILE" --title "Watchtower $VERSION"
else
  # Tag the current commit when GitHub already has it, otherwise the default branch's tip.
  TARGET=()
  if git branch -r --contains HEAD 2>/dev/null | grep -q .; then TARGET=(--target "$(git rev-parse HEAD)"); fi
  gh release create "$TAG" "$ASSET" --title "Watchtower $VERSION" --notes-file "$NOTES_FILE" --latest ${TARGET[@]+"${TARGET[@]}"}
fi
# The feed rides along on the newest release: installed copies read releases/latest/download/appcast.json.
LATEST="$(/usr/bin/python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["latest"]["version"])' "$FEED")"
if [ "$LATEST" = "$VERSION" ]; then gh release upload "$TAG" "$FEED" --clobber; fi
echo "✓ GitHub Release: $(gh release view "$TAG" --json url -q .url)"
