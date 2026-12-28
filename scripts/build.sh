#!/bin/bash
# Builds and signs dist/Lighthouse.app (app + root helper + DPI bypass service + Replay Buffer service + PharOS Connect service + Analysis Lab + MCP bridge). Usage: scripts/build.sh [release|debug]
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG="${1:-release}"
VERSION="$(tr -d '[:space:]' < VERSION)"
BUILD="$(tr -d '[:space:]' < BUILD_NUMBER)"
ROOT="$(pwd)"

echo "▸ Building ($CONFIG) — version $VERSION ($BUILD)"
ALL=(Lighthouse LighthouseHelper LighthouseDPI LighthouseReplay LighthouseConnect LighthouseLab lighthouse-mcp)
build() {   # architecture, folder, products
  local ARCH="$1" DIR="$2"; shift 2
  for P in "$@"; do
    swift build --build-system native --arch "$ARCH" --scratch-path "$DIR" -c "$CONFIG" --product "$P" 2>&1 | grep -E "error:|warning: unre|Compiling|Build of" | grep -v "Swift 6 language mode" || true
  done
}
BIN=.build/arm64-apple-macosx/$CONFIG
build arm64 .build "${ALL[@]}"
for f in "${ALL[@]}"; do [ -x "$BIN/$f" ] || { echo "✗ $f did not build"; exit 1; }; done
# Release builds also run on Macs with an Intel processor. The Lab does not: only Apple's own chips run macOS in a virtual machine.
if [ "$CONFIG" = release ]; then
  INTEL=.build/intel/x86_64-apple-macosx/release
  BOTH=.build/universal
  rm -rf "$BOTH"; mkdir -p "$BOTH"
  build x86_64 .build/intel $(printf '%s\n' "${ALL[@]}" | grep -v LighthouseLab)
  for f in "${ALL[@]}"; do
    if [ "$f" = LighthouseLab ]; then cp "$BIN/$f" "$BOTH/$f"; continue; fi
    [ -x "$INTEL/$f" ] || { echo "✗ $f did not build for Intel"; exit 1; }
    lipo -create "$BIN/$f" "$INTEL/$f" -output "$BOTH/$f"
  done
  BIN="$BOTH"
fi

APP="$ROOT/dist/Lighthouse.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Helpers"
cp "$BIN/Lighthouse" "$APP/Contents/MacOS/Lighthouse"
cp "$BIN/LighthouseHelper" "$APP/Contents/Helpers/LighthouseHelper"
cp "$BIN/LighthouseDPI" "$APP/Contents/Helpers/LighthouseDPI"
cp "$BIN/lighthouse-mcp" "$APP/Contents/Helpers/lighthouse-mcp"
# Replay Buffer service: its own small app bundle (menu bar item, notifications, its own privacy permissions).
RAPP="$APP/Contents/Helpers/Lighthouse Replay.app"
mkdir -p "$RAPP/Contents/MacOS" "$RAPP/Contents/Resources"
cp "$BIN/LighthouseReplay" "$RAPP/Contents/MacOS/LighthouseReplay"
cp Resources/ReplayIcon.icns "$RAPP/Contents/Resources/ReplayIcon.icns"
sed -e "s|__VERSION__|$VERSION|g" -e "s|__BUILD__|$BUILD|g" Resources/ReplayInfo.plist > "$RAPP/Contents/Info.plist"
printf "APPL????" > "$RAPP/Contents/PkgInfo"
# PharOS Connect service: its own small app bundle (menu bar item, Accessibility and Local Network permissions of its own).
CAPP="$APP/Contents/Helpers/Lighthouse Connect.app"
mkdir -p "$CAPP/Contents/MacOS" "$CAPP/Contents/Resources"
cp "$BIN/LighthouseConnect" "$CAPP/Contents/MacOS/LighthouseConnect"
cp Resources/AppIcon.icns "$CAPP/Contents/Resources/AppIcon.icns"
sed -e "s|__VERSION__|$VERSION|g" -e "s|__BUILD__|$BUILD|g" Resources/ConnectInfo.plist > "$CAPP/Contents/Info.plist"
printf "APPL????" > "$CAPP/Contents/PkgInfo"
# Its plug-in for Core Audio, the devices of the other computers; the app installs it when somebody wants them.
SAPP="$APP/Contents/Helpers/Lighthouse Connect Audio.driver"
SOUND="$(sed -n 's/.*soundBuild = \([0-9]*\).*/\1/p' Sources/LighthouseKit/ConnectShared.swift)"
mkdir -p "$SAPP/Contents/MacOS"
clang -bundle -arch arm64 -arch x86_64 -O2 -Wall -Wextra -Wno-four-char-constants -fvisibility=hidden -mmacosx-version-min=26.0 \
  -o "$SAPP/Contents/MacOS/ConnectAudio" Drivers/ConnectAudio.c -framework CoreAudio -framework CoreFoundation
sed -e "s|__VERSION__|$VERSION|g" -e "s|__SOUND__|$SOUND|g" Resources/ConnectAudioInfo.plist > "$SAPP/Contents/Info.plist"
# Analysis Lab: its own app bundle (the virtual machine window; needs the virtualization entitlement).
LAPP="$APP/Contents/Helpers/Lighthouse Lab.app"
mkdir -p "$LAPP/Contents/MacOS" "$LAPP/Contents/Resources"
cp "$BIN/LighthouseLab" "$LAPP/Contents/MacOS/LighthouseLab"
cp Resources/AppIcon.icns "$LAPP/Contents/Resources/AppIcon.icns"
sed -e "s|__VERSION__|$VERSION|g" -e "s|__BUILD__|$BUILD|g" Resources/LabInfo.plist > "$LAPP/Contents/Info.plist"
printf "APPL????" > "$LAPP/Contents/PkgInfo"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
sed -e "s|__VERSION__|$VERSION|g" -e "s|__BUILD__|$BUILD|g" Resources/Info.plist > "$APP/Contents/Info.plist"
printf "APPL????" > "$APP/Contents/PkgInfo"
# Interface languages: English is in the code; Turkish comes from tr.lproj (every bundle reads the same table).
for B in "$APP" "$RAPP" "$CAPP" "$LAPP"; do
  cp -R Resources/Localization/en.lproj Resources/Localization/tr.lproj "$B/Contents/Resources/"
done
# Replay asks for its own permissions: its prompts must not show the app's (Sound Mixer) text.
cp Resources/Localization/replay/InfoPlist.tr.strings "$RAPP/Contents/Resources/tr.lproj/InfoPlist.strings"
cp Resources/Localization/connect/InfoPlist.tr.strings "$CAPP/Contents/Resources/tr.lproj/InfoPlist.strings"

KC="$HOME/.lighthouse-signing/lighthouse-signing.keychain-db"
ID="Lighthouse Local Code Signing"
if [ -f "$KC" ]; then
  security unlock-keychain -p "$(cat "$HOME/.lighthouse-signing/keychain.pass")" "$KC"
  SIGN=(codesign --force --keychain "$KC" -s "$ID" -o runtime --timestamp=none)
else
  echo "! No signing identity, using an ad-hoc signature (run scripts/setup-signing.sh)"
  SIGN=(codesign --force -s - -o runtime)
fi
"${SIGN[@]}" -i io.lighthouse.helper "$APP/Contents/Helpers/LighthouseHelper"
"${SIGN[@]}" -i io.lighthouse.dpi "$APP/Contents/Helpers/LighthouseDPI"
"${SIGN[@]}" -i io.lighthouse.mcp "$APP/Contents/Helpers/lighthouse-mcp"
"${SIGN[@]}" --entitlements Resources/Replay.entitlements "$RAPP"
"${SIGN[@]}" "$SAPP"
"${SIGN[@]}" --entitlements Resources/Connect.entitlements "$CAPP"
"${SIGN[@]}" --entitlements Resources/Lab.entitlements "$LAPP"
"${SIGN[@]}" --entitlements Resources/Lighthouse.entitlements "$APP"
codesign --verify --deep --strict "$APP"
echo "✓ $APP ready"
