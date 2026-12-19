#!/bin/bash
# Renders the README media in docs/media from made-up data only.
#
# A second copy of the app runs with `--demo` (Sources/Lighthouse/Demo): it starts no monitor, helper, service or
# agent and shows invented apps, devices, files and addresses (documentation IP ranges), so nothing from this Mac can
# end up in a picture. It runs next to an installed Lighthouse and keeps its data in a throwaway folder.
#
# Needs: dist/Lighthouse.app (scripts/build.sh release), ffmpeg, Pillow (python3), and the screen recording permission for the app
# that runs this script (Terminal…), because the window is captured with `screencapture -l`.
# Usage: scripts/make-media.sh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="$ROOT/dist/Lighthouse.app/Contents/MacOS/Lighthouse"
OUT="$ROOT/docs/media"
WORK="$(mktemp -d)"
command -v ffmpeg >/dev/null || { echo "ffmpeg is needed (brew install ffmpeg)"; exit 1; }
[ -x "$BIN" ] || { echo "Build first: scripts/build.sh release"; exit 1; }
mkdir -p "$OUT"

# A made-up screen recording for the Replay Buffer scene: a chat app stays sharp, the censored WhatsApp is pixelated while
# it opens and is dragged around (both windows are drawn by the script). Also the README's replay-censor.gif.
python3 "$ROOT/scripts/make-censor-clip.py" "$WORK/censor.mp4" "$OUT/replay-censor.gif" >/dev/null

"$BIN" --demo --demo-clip "$WORK/censor.mp4" -AppleLanguages '(en)' -AppleLocale en_US >/dev/null 2>&1 &
PID=$!
trap 'kill $PID 2>/dev/null || true; rm -rf "$WORK"' EXIT
sleep 14   # launch animation, then the window
WIN="$("$BIN" --window-id $PID)"
[ "$WIN" != "0" ] || { echo "The demo window did not appear"; exit 1; }

show() { "$BIN" --demo-show "$1"; }
shot() { screencapture -l "$WIN" -o -x "$1"; }

# ---- Stills ---------------------------------------------------------------------------------------------------
STILLS=(
  "overview:overview"
  "network/apps:network-apps"
  "network/connections:network-connections"
  "network/history:network-history"
  "performance/apps:performance"
  "storage/map:storage-map"
  "storage/cleanup:storage-cleanup"
  "devices/bluetooth:devices-bluetooth"
  "devices/radar:devices-radar"
  "sound:sound-mixer"
  "security/overview:security"
  "security/startup:security-startup"
  "rules:rules"
  "installs/report:install-detective"
  "lab/report:analysis-lab"
  "dpi:dpi-bypass"
  "replay:replay-buffer"
  "replay/play:replay-censor"
  "selfControl/features:self-control"
  "assistant:assistant"
)
for s in "${STILLS[@]}"; do
  show "${s%%:*}|"; sleep 1.8
  shot "$WORK/still.png"
  sips -Z 1600 "$WORK/still.png" --out "$OUT/${s##*:}.png" >/dev/null
  echo "still ${s##*:}"
done
read -r WW WH0 < <(sips -g pixelWidth -g pixelHeight "$WORK/still.png" | awk '/pixelWidth/{w=$2} /pixelHeight/{h=$2} END{print w, h}')
[ "$WW" = "1595" ] || echo "! The window is ${WW}×${WH0}; the tour's zoom regions were measured on 1595×936 and may need new values."

# ---- Recording helper: frames with their real times (screencapture takes ~0.25 s a frame) ----------------------
# record <dir> <seconds> <route>   → <dir>/f00001.png… and <dir>/times.txt (seconds since the scene started)
record() {
  local dir=$1 secs=$2 route=$3 n=0
  mkdir -p "$dir"; : > "$dir/times.txt"
  show "$route|"; sleep 0.6
  local t0; t0=$(python3 -c 'import time; print(time.time())')
  while :; do
    local now; now=$(python3 -c 'import time; print(time.time())')
    python3 -c "import sys; sys.exit(0 if $now - $t0 < $secs else 1)" || break
    n=$((n + 1))
    shot "$(printf "%s/f%05d.png" "$dir" $n)"
    python3 -c "print(round($now - $t0, 3))" >> "$dir/times.txt"
  done
  echo "recorded $route: $n frames"
}

# ---- Tour: one short scene per feature, gliding in to the detail that matters ----------------------------------
# route | zoom region on the 1595×936 window (x0 y0 x1 y1) | title | line under it
SCENES=(
  "overview|262 80 1560 660|Your Mac's health in one score|Network, performance, storage, devices and security, with what needs a look"
  "network/apps|262 385 1240 720|Which app uses your internet, live|Speed and data per app, even behind a VPN; limit or block any of them"
  "network/connections|262 385 1260 700|Every connection, explained|Where each app connects and why: updates, sync, video, ads"
  "performance/apps|262 335 1250 640|What's slowing your Mac down|CPU, memory, GPU, disk and energy for every app"
  "storage/map|262 250 1100 800|See what fills your disk|A ring map of every folder; click a ring to go inside"
  "storage/cleanup|262 250 1570 700|Clean up safely|Caches and leftovers that apps recreate; everything goes to the Trash first"
  "devices/bluetooth|262 170 1245 410|Every battery at a glance|Each earbud and the case, keyboard, mouse"
  "devices/radar|262 170 1570 700|Is an AirTag following you?|The Bluetooth radar warns when an unknown tracker stays near you"
  "sound|262 455 1570 740|A volume slider for every app|Lower, mute or boost an app up to 300%, or send it to another output"
  "security/startup|262 160 1570 470|Catch what sneaks into startup|Unsigned and hidden login items are flagged; turn them off in one click"
  "installs/report|262 110 1560 600|What did that installer really do?|Every file, background item and server it touched, an AI review and an undo"
  "lab/report|262 110 1560 600|Try a suspicious file in a throwaway Mac|A disposable virtual Mac runs it and reports what it did; yours stays clean"
  "dpi|262 120 1560 420|Open blocked sites without a VPN|DPI Bypass works on this Mac itself; no server in between"
  "replay/play|60 150 1540 860|Replay Buffer that respects privacy|Save the last minutes of your screen; WhatsApp stays pixelated, even while it moves"
  "selfControl/features|262 115 1560 560|Lighthouse watches itself too|What each feature costs this Mac, with lighter modes when you need them"
  "assistant|262 60 1360 340|Ask about your Mac in plain words|The AI sees only names and numbers, never your files, and acts only with your OK"
)
python3 - "$WORK/scenes.json" "$WORK" "${SCENES[@]}" <<'PY'
import json, sys
out, work, rows = sys.argv[1], sys.argv[2], sys.argv[3:]
scenes = []
for i, r in enumerate(rows):
    route, region, title, text = r.split("|")
    scenes.append({"route": route, "dir": f"{work}/scene{i:02d}", "region": [int(v) for v in region.split()], "title": title, "text": text})
json.dump(scenes, open(out, "w"), indent=1)
PY
i=0
for s in "${SCENES[@]}"; do
  record "$(printf "%s/scene%02d" "$WORK" $i)" 3.8 "${s%%|*}"
  i=$((i + 1))
done

# Feature loops (no caption).
record "$WORK/network" 6 "network/apps"
record "$WORK/sound" 4 "sound"
show "overview|"

# ---- Hero: the launch animation revealing the window, then the scenes, then a closing card ---------------------
"$BIN" --intro-video "$WORK/intro" "$OUT/overview.png" 30 >/dev/null
python3 "$ROOT/scripts/compose-tour.py" "$WORK/scenes.json" "$WORK/intro" "$WORK/tour" 15
ffmpeg -loglevel error -y -framerate 15 -i "$WORK/tour/t%05d.png" -vf "scale=1280:-2:flags=lanczos,format=yuv420p" \
  -c:v libx264 -crf 20 -movflags +faststart "$OUT/tour.mp4"

gif() {   # gif <input> <output> <width> <fps> <colors> [bayer scale]  (ordered dither: error diffusion made the hero 19 MB)
  ffmpeg -loglevel error -y -i "$1" -vf "fps=$4,scale=$3:-1:flags=lanczos,split[a][b];[a]palettegen=max_colors=$5:stats_mode=diff[p];[b][p]paletteuse=dither=bayer:bayer_scale=${6:-3}:diff_mode=rectangle" "$2"
}
gif "$OUT/tour.mp4" "$OUT/hero.gif" 780 8 96 5   # ~9 MB

# The feature loops keep the old frame list format: one "file/duration" pair per frame.
for name in network sound; do
  python3 - "$WORK/$name" <<'PY'
import glob, os, sys
d = sys.argv[1]
fs = sorted(glob.glob(os.path.join(d, "f*.png")))
ts = [float(t) for t in open(os.path.join(d, "times.txt")).read().split()]
with open(os.path.join(d, "list.txt"), "w") as f:
    for i, p in enumerate(fs):
        dur = (ts[i + 1] - ts[i]) if i + 1 < len(ts) else 0.25
        f.write(f"file '{p}'\nduration {dur:.3f}\n")
    f.write(f"file '{fs[-1]}'\n")
PY
  ffmpeg -loglevel error -y -f concat -safe 0 -i "$WORK/$name/list.txt" -vf "fps=15,scale=1100:-2:flags=lanczos,format=yuv420p" -c:v libx264 -crf 18 "$WORK/$name.mp4"
  gif "$WORK/$name.mp4" "$OUT/$name-live.gif" 900 10 160
done
ls -lh "$OUT"
