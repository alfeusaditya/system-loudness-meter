#!/bin/zsh
# Builds "Loudness Meter Lite.app" (universal) next to this script.
set -e
cd "$(dirname "$0")"
APP="build/Loudness Meter Lite.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" build/obj
for arch in arm64 x86_64; do
  swiftc -O -swift-version 5 -target $arch-apple-macos14.2 \
    Sources/*.swift -o build/obj/LoudnessMeterLite-$arch
done
lipo -create build/obj/LoudnessMeterLite-arm64 build/obj/LoudnessMeterLite-x86_64 \
  -output "$APP/Contents/MacOS/LoudnessMeterLite"
cp Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
echo "Built: $APP"
