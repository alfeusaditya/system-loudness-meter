#!/bin/zsh
# Builds "System Loudness Meter.app" (universal) next to this script.
set -e
cd "$(dirname "$0")"
APP="build/System Loudness Meter.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" build/obj
for arch in arm64 x86_64; do
  swiftc -O -parse-as-library -swift-version 5 \
    -target $arch-apple-macos14.2 \
    Sources/*.swift -o build/obj/SystemLoudnessMeter-$arch
done
lipo -create build/obj/SystemLoudnessMeter-arm64 build/obj/SystemLoudnessMeter-x86_64 \
  -output "$APP/Contents/MacOS/SystemLoudnessMeter"
cp Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
echo "Built: $APP"
