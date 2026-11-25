#!/bin/bash
set -euo pipefail
repo=$(cd "$(dirname "$0")/../.." && pwd)
cd "$repo"
out="$repo/Build/ios-sdk12"
export LADYBIRD_IOS_SDK="$repo/Build/Toolchain/iPhoneOS12.4.sdk"
export LADYBIRD_IOS_CXX_HEADERS="$(xcrun --sdk iphoneos --show-sdk-path)/usr/include/c++/v1"
test -r "$LADYBIRD_IOS_CXX_HEADERS/memory"
test "$(plutil -extract Version raw "$LADYBIRD_IOS_SDK/SDKSettings.plist")" = 12.4
mkdir -p "$out"
xcrun clang++ -std=c++23 -target arm64-apple-ios12.0 -mcpu=apple-a7 \
    -isysroot "$LADYBIRD_IOS_SDK" -isystem "$LADYBIRD_IOS_CXX_HEADERS" \
    Meta/iOS/sdk12_probe.cpp -o "$out/sdk12-probe"
xcrun vtool -show-build "$out/sdk12-probe"
xcrun clang++ -std=c++17 -fobjc-arc -target arm64-apple-ios12.0 -mcpu=apple-a7 \
    -isysroot "$LADYBIRD_IOS_SDK" -I"$repo" -framework Foundation -framework Metal \
    Meta/iOS/sdk12_metal_probe.mm -o "$out/sdk12-metal-probe"
case "${1:-build}" in
    probe) exit 0 ;;
    build) ;;
    *) echo 'usage: build_sdk12.sh [probe|build]' >&2; exit 2 ;;
esac
vcpkg="$repo/Build/vcpkg-release"
triplets="$repo/Meta/CMake/vcpkg/release-triplets"
"$vcpkg/vcpkg" install --triplet arm64-ios12-static --host-triplet arm64-osx-dynamic \
    --overlay-triplets="$triplets" --x-install-root="$out/dependencies" \
    --x-buildtrees-root="$out/buildtrees" --x-packages-root="$out/packages"
cmake -S . -B "$out/browser" -G Ninja \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_TOOLCHAIN_FILE="$vcpkg/scripts/buildsystems/vcpkg.cmake" \
    -DVCPKG_CHAINLOAD_TOOLCHAIN_FILE="$repo/Meta/CMake/ios.toolchain.cmake" \
    -DVCPKG_MANIFEST_INSTALL=OFF -DVCPKG_INSTALLED_DIR="$out/dependencies" \
    -DVCPKG_TARGET_TRIPLET=arm64-ios12-static -DVCPKG_HOST_TRIPLET=arm64-osx-dynamic \
    -DCMAKE_CXX_FLAGS="-isystem \"$LADYBIRD_IOS_CXX_HEADERS\"" \
    -DCMAKE_OBJCXX_FLAGS="-isystem \"$LADYBIRD_IOS_CXX_HEADERS\"" \
    -DRUST_TARGET_TRIPLE=aarch64-apple-ios
# Stage helpers before the app's swift-stdlib-tool scans the bundle.
cmake --build "$out/browser" --target AudioServer Compositor Hub ImageDecoder \
    MediaServer RequestServer SystemProbe VideoDecoderServer WebContent WebRTCClient
cmake --build "$out/browser" --target ladybird
python3 Meta/iOS/validate_app.py "$out/browser/bin/LadybirdBrowser.app"
