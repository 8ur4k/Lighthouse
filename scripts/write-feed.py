#!/usr/bin/env python3
"""Adds a build to an update feed (appcast.json) next to its zip.

    write-feed.py <folder> <version> <build> <zip name> <sha256> <size> <notes separated by |> [--test]
"""
import datetime, json, os, sys

args = [a for a in sys.argv[1:] if a != "--test"]
test = "--test" in sys.argv
folder, version, build, zipname, sha, size, notes = args[:7]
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
    "notes": [n.strip() for n in notes.replace("\n", "|").split("|") if n.strip()],
    "url": zipname,
    "sha256": sha,
    "size": int(size),
}
if test:
    entry["test"] = True
history = [h for h in history if h.get("build") != entry["build"]]
history.insert(0, entry)
tmp = feed + ".tmp"
with open(tmp, "w", encoding="utf-8") as f:
    json.dump({"latest": entry, "history": history[:40]}, f, ensure_ascii=False, indent=2)
os.replace(tmp, feed)
