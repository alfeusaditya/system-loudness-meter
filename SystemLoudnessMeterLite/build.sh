#!/bin/zsh
# Builds "Loudness Meter Lite.app" (universal) next to this script.
set -e
cd "$(dirname "$0")"
APP="build/Loudness Meter Lite.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build/obj
cp ../icon/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
for arch in arm64 x86_64; do
  swiftc -O -swift-version 5 -target $arch-apple-macos14.2 \
    Sources/*.swift -o build/obj/LoudnessMeterLite-$arch
done
lipo -create build/obj/LoudnessMeterLite-arm64 build/obj/LoudnessMeterLite-x86_64 \
  -output "$APP/Contents/MacOS/LoudnessMeterLite"
cp Info.plist "$APP/Contents/Info.plist"
plutil -replace CFBundleIconFile -string AppIcon "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
echo "Built: $APP"
# ./build.sh install  -> replaces /Applications copy and relaunches it
if [[ "$1" == install ]]; then pkill -x LoudnessMeterLite || true; rm -rf "/Applications/Loudness Meter Lite.app"; cp -R "$APP" /Applications/ && open "/Applications/Loudness Meter Lite.app" && echo "Installed"; fi
