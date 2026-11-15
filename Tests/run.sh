#!/bin/zsh
# Runs the BS.1770 / true-peak reference signals through the Lite DSP.
set -e
cd "$(dirname "$0")/.."
mkdir -p build
swiftc -O -swift-version 5 Tests/main.swift Tests/fmt.swift SystemLoudnessMeterLite/Sources/Loudness.swift -o build/loudness-tests
./build/loudness-tests
