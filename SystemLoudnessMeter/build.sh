#!/bin/zsh
# Builds "System Loudness Meter.app" (universal) next to this script.
set -e
cd "$(dirname "$0")"
APP="build/System Loudness Meter.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build/obj
cp ../icon/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
for arch in arm64 x86_64; do
  swiftc -O -parse-as-library -swift-version 5 \
    -target $arch-apple-macos14.2 \
    Sources/*.swift ../SystemLoudnessMeterLite/Sources/Loudness.swift ../SystemLoudnessMeterLite/Sources/SystemAudioTap.swift -o build/obj/SystemLoudnessMeter-$arch
done
lipo -create build/obj/SystemLoudnessMeter-arm64 build/obj/SystemLoudnessMeter-x86_64 \
  -output "$APP/Contents/MacOS/SystemLoudnessMeter"
cp Info.plist "$APP/Contents/Info.plist"
plutil -replace CFBundleIconFile -string AppIcon "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
echo "Built: $APP"
# ./build.sh install  -> replaces /Applications copy
if [[ "$1" == install ]]; then pkill -x SystemLoudnessMeter || true; rm -rf "/Applications/System Loudness Meter.app"; cp -R "$APP" /Applications/ && echo "Installed"; fi
