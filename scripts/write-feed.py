#!/usr/bin/env python3
"""Adds a build to an update feed (appcast.json) next to its zip.

    write-feed.py <folder> <version> <build> <zip name> <sha256> <size> <English notes separated by |> [--test]
                  [--tr "<Turkish notes separated by |>"]

`notes` is English (also the GitHub release text); `localizedNotes` holds the same notes per interface language, which
the app shows in the user's language (English when a language is missing).
"""
import datetime, json, os, sys

argv = sys.argv[1:]
test = "--test" in argv
localized = {}
args = []
i = 0
while i < len(argv):
    a = argv[i]
    if a == "--test":
        pass
    elif a == "--tr":
        i += 1
        localized["tr"] = argv[i]
    else:
        args.append(a)
    i += 1
folder, version, build, zipname, sha, size, notes = args[:7]


def split(text):
    return [n.strip() for n in text.replace("\n", "|").split("|") if n.strip()]

feed = os.path.join(folder, "appcast.json")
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
    "notes": split(notes),
    "url": zipname,
    "sha256": sha,
    "size": int(size),
}
loc = {k: split(v) for k, v in localized.items() if split(v)}
if loc:
    entry["localizedNotes"] = loc
if test:
    entry["test"] = True
history = [h for h in history if h.get("build") != entry["build"]]
history.insert(0, entry)
tmp = feed + ".tmp"
with open(tmp, "w", encoding="utf-8") as f:
    json.dump({"latest": entry, "history": history[:40]}, f, ensure_ascii=False, indent=2)
os.replace(tmp, feed)
