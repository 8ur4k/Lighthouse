#!/bin/bash
# Renders the README media in docs/media from made-up data only.
#
# A second copy of the app runs with `--demo` (Sources/Watchtower/Demo): it starts no monitor, helper, service or
# agent and shows invented apps, devices, files and addresses (documentation IP ranges), so nothing from this Mac can
# end up in a picture. It runs next to an installed Watchtower and keeps its data in a throwaway folder.
#
# Needs: dist/Watchtower.app (scripts/build.sh release), ffmpeg, and the screen recording permission for the app
# that runs this script (Terminal…), because the window is captured with `screencapture -l`.
# Usage: scripts/make-media.sh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="$ROOT/dist/Watchtower.app/Contents/MacOS/Watchtower"
OUT="$ROOT/docs/media"
WORK="$(mktemp -d)"
command -v ffmpeg >/dev/null || { echo "ffmpeg is needed (brew install ffmpeg)"; exit 1; }
[ -x "$BIN" ] || { echo "Build first: scripts/build.sh release"; exit 1; }
mkdir -p "$OUT"

"$BIN" --demo -AppleLanguages '(en)' -AppleLocale en_US >/dev/null 2>&1 &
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
  "installs:install-detective"
  "dpi:dpi-bypass"
  "replay:replay-buffer"
  "assistant:assistant"
)
for s in "${STILLS[@]}"; do
  show "${s%%:*}"; sleep 1.8
  shot "$WORK/still.png"
  sips -Z 1600 "$WORK/still.png" --out "$OUT/${s##*:}.png" >/dev/null
  echo "still ${s##*:}"
done

# ---- Recording helper: frames with their real durations (screencapture takes ~0.25 s a frame) -------------------
# record <name> <seconds> <route|caption>...   → $WORK/<name>/list.txt (ffmpeg concat list)
record() {
  local name=$1 secs=$2; shift 2
  local dir="$WORK/$name" n=0
  mkdir -p "$dir"; : > "$dir/list.txt"
  for route in "$@"; do
    show "$route"; sleep 0.35
    local end=$(( $(date +%s) + secs ))
    local prev
    prev=$(python3 -c 'import time; print(time.time())')
    while [ "$(date +%s)" -lt "$end" ]; do
      n=$((n + 1))
      local f; f=$(printf "%s/f%05d.png" "$dir" $n)
      shot "$f"
      local now; now=$(python3 -c 'import time; print(time.time())')
      printf "file '%s'\nduration %s\n" "$f" "$(python3 -c "print(round($now - $prev, 3))")" >> "$dir/list.txt"
      prev=$now
    done
  done
  printf "file '%s'\n" "$(printf "%s/f%05d.png" "$dir" $n)" >> "$dir/list.txt"   # concat needs the last file twice
  echo "recorded $name: $n frames"
}

# ---- Tour (captioned) -------------------------------------------------------------------------------------------
record tour 3 \
  "overview|Your Mac's health at a glance" \
  "network/apps|Which app uses the internet, live" \
  "network/connections|Every connection, with its purpose" \
  "performance/apps|CPU, memory, GPU and energy per app" \
  "storage/map|Map your disk, clean up safely" \
  "devices/radar|Bluetooth radar: what's around you" \
  "sound|A volume slider for every app" \
  "security/startup|Startup items, extensions, permissions" \
  "installs|What an installation left behind" \
  "replay|The last minutes of your screen, always ready" \
  "assistant|Ask about your Mac in plain words"
show "overview|"

# Feature loops (no caption).
record network 6 "network/apps|"
record sound 4 "sound|"
show "overview|"

# ---- Hero: the launch animation revealing the window, then the tour ---------------------------------------------
"$BIN" --intro-video "$WORK/intro" "$OUT/overview.png" 30 >/dev/null
INTRO_LAST=$(ls "$WORK/intro"/f*.png | tail -1)
read -r W H < <(sips -g pixelWidth -g pixelHeight "$OUT/overview.png" | awk '/pixelWidth/{w=$2} /pixelHeight/{h=$2} END{print w, h}')
WH=$(python3 -c "print(round(1320 * $H / $W))")
Y=$(python3 -c "print(round((1000 - $WH) / 2 + 10))")
ffmpeg -loglevel error -y -framerate 30 -i "$WORK/intro/f%04d.png" -c:v libx264 -pix_fmt yuv420p -crf 18 "$WORK/intro.mp4"
ffmpeg -loglevel error -y -loop 1 -i "$INTRO_LAST" -f concat -safe 0 -i "$WORK/tour/list.txt" \
  -filter_complex "[1:v]scale=1320:$WH:flags=lanczos[w];[0:v][w]overlay=140:$Y:shortest=1,fps=30,format=yuv420p" \
  -c:v libx264 -crf 18 "$WORK/tour.mp4"
printf "file '%s'\nfile '%s'\n" "$WORK/intro.mp4" "$WORK/tour.mp4" > "$WORK/hero.txt"
ffmpeg -loglevel error -y -f concat -safe 0 -i "$WORK/hero.txt" -c:v libx264 -crf 20 -pix_fmt yuv420p -movflags +faststart "$OUT/tour.mp4"

gif() {   # gif <input> <output> <width> <fps> <colors>  (ordered dither: error diffusion made the hero 19 MB)
  ffmpeg -loglevel error -y -i "$1" -vf "fps=$4,scale=$3:-1:flags=lanczos,split[a][b];[a]palettegen=max_colors=$5:stats_mode=diff[p];[b][p]paletteuse=dither=bayer:bayer_scale=3:diff_mode=rectangle" "$2"
}
gif "$OUT/tour.mp4" "$OUT/hero.gif" 760 10 128

for name in network sound; do
  ffmpeg -loglevel error -y -f concat -safe 0 -i "$WORK/$name/list.txt" -vf "fps=15,scale=1100:-2:flags=lanczos,format=yuv420p" -c:v libx264 -crf 18 "$WORK/$name.mp4"
  gif "$WORK/$name.mp4" "$OUT/$name-live.gif" 900 10 160
done
ls -lh "$OUT"
