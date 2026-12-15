#!/bin/bash
# Lists interface texts that have no Turkish translation yet.
# English is the development language (the texts in the code); Turkish lives in
# Resources/Localization/tr.lproj/Localizable.strings. The compiler extracts every localizable text
# (Text("…"), Button("…"), String(localized: "…") …) together with its key, e.g. "%lld connections".
# Usage: scripts/l10n-check.sh   (a full rebuild of the sources, about a minute)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
find Sources -name '*.swift' -exec touch {} +
swift build --build-system native -Xswiftc -emit-localized-strings -Xswiftc -emit-localized-strings-path -Xswiftc "$OUT" >/dev/null
plutil -convert json -o "$OUT/tr.json" Resources/Localization/tr.lproj/Localizable.strings
python3 - "$OUT" <<'PY'
import glob, json, re, sys
out = sys.argv[1]
tr = json.load(open(out + "/tr.json"))
missing = {}
for sd in glob.glob(out + "/**/*.stringsdata", recursive=True):
    d = json.load(open(sd))
    if "/Sources/Watchtower/Demo/" in d["source"]:
        continue   # demo data (README media) is English only
    for items in d["tables"].values():
        for it in items:
            k = it["key"]
            # Texts without words (numbers, units, names) look the same in both languages.
            if k not in tr and re.search(r"[A-Za-z]{3,}", re.sub(r"%(\d+\$)?(lld|@|lf|ld|d|f)", "", k)):
                missing.setdefault(k, f'{d["source"].split("/Sources/")[-1]}:{it["location"]["startingLine"]}')
for k, where in sorted(missing.items(), key=lambda kv: kv[1]):
    print(f"{where}\t{json.dumps(k, ensure_ascii=False)}")
print(f"{len(missing)} texts without a Turkish translation (names such as \"DeepSeek\" may stay as they are).", file=sys.stderr)
PY
