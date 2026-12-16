#!/usr/bin/env bash
# Builds the game code (rrolf/Client, the native build) as a static library for the iOS Simulator and
# for devices: ios/build/core-simulator/librrolf-core.a and ios/build/core-device/librrolf-core.a.
# The Xcode project (project.yml) links the one that fits the SDK it builds for.
#   ./build-core.sh [simulator|device|both]
set -euo pipefail
cd "$(dirname "$0")"
API_URL="${API_URL:-https://api-game.parshwa.blog/}"
build() { # <name> <sdk> <target triple>
    local name="$1" sdk="$2" triple="$3"
    echo "==> $name"
    local root; root="$(xcrun --sdk "$sdk" --show-sdk-path)"
    rm -rf "build/core-$name"
    # (the compiler is told what to build for with flags: the game's CMake file has its own idea of a toolchain)
    cmake -S ../rrolf/Client -B "build/core-$name" \
        -DCMAKE_C_FLAGS="-target $triple -isysroot $root" \
        -DRR_NATIVE=1 -DDEBUG_BUILD=0 -DRR_API_URL="$API_URL" >/dev/null
    cmake --build "build/core-$name" -j "$(sysctl -n hw.ncpu)" 2>&1 | grep -E "error|Built target" || true
}
case "${1:-both}" in
simulator) build simulator iphonesimulator arm64-apple-ios15.0-simulator ;;
device) build device iphoneos arm64-apple-ios15.0 ;;
both) build simulator iphonesimulator arm64-apple-ios15.0-simulator; build device iphoneos arm64-apple-ios15.0 ;;
*) echo "usage: $0 [simulator|device|both]"; exit 2 ;;
esac
