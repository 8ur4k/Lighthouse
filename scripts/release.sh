#!/bin/bash
# Yeni bir Watchtower sürümü derler ve yerel güncelleme kanalına yayınlar.
# Çalışan uygulama birkaç saniye içinde "Güncelle ve Yeniden Başlat" bandını gösterir.
#
#   scripts/release.sh "Türkçe değişiklik notu"            (1.0.0 → 1.0.1; birden çok not için | ile ayırın)
#   scripts/release.sh --minor "Yeni özellikler"            (1.0.x → 1.1.0)
#   scripts/release.sh --major "Büyük güncelleme"           (1.x → 2.0.0)
# Sürüm henüz yayınlanmamışsa (ilk yayın ya da VERSION elle değiştirildiyse) olduğu gibi kullanılır.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

BUMP="patch"
case "${1:-}" in
  --minor) BUMP="minor"; shift ;;
  --major) BUMP="major"; shift ;;
esac
NOTES="${1:-Hata düzeltmeleri ve iyileştirmeler}"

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

# Yalnızca en yeni 5 arşivi tut
ls -1t "$UPD"/Watchtower-*.zip 2>/dev/null | tail -n +6 | while read -r old; do rm -f "$old"; done

echo "✓ Yayınlandı: Watchtower $VERSION ($BUILD) — $(du -h "$UPD/$ZIP" | cut -f1)"
echo "  Uygulama içindeki güncelleme bandından kurabilirsiniz."

# GitHub'da da bir Release olarak yayınla (gh yoksa yalnızca uyarır)
"$ROOT/scripts/github-release.sh" "$VERSION" || echo "⚠︎ GitHub Release yayınlanamadı; sonra elle: scripts/github-release.sh $VERSION"
