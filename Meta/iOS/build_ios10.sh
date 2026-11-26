#!/bin/bash
set -euo pipefail
repo=$(cd "$(dirname "$0")/../.." && pwd)
cd "$repo"
out="$repo/Build/ios10-release"
vcpkg="$repo/Build/vcpkg-release"
triplets="$repo/Meta/CMake/vcpkg/release-triplets"

"$vcpkg/vcpkg" install --triplet arm64-ios10-static --host-triplet arm64-osx-dynamic \
    --overlay-triplets="$triplets" --x-install-root="$out/dependencies" \
    --x-buildtrees-root="$out/buildtrees" --x-packages-root="$out/packages"
cmake -S . -B "$out/browser" -G Ninja \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_TOOLCHAIN_FILE="$vcpkg/scripts/buildsystems/vcpkg.cmake" \
    -DVCPKG_CHAINLOAD_TOOLCHAIN_FILE="$repo/Meta/CMake/ios.toolchain.cmake" \
    -DVCPKG_MANIFEST_INSTALL=OFF -DVCPKG_INSTALLED_DIR="$out/dependencies" \
    -DVCPKG_TARGET_TRIPLET=arm64-ios10-static -DVCPKG_HOST_TRIPLET=arm64-osx-dynamic \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=10.0 -DRUST_TARGET_TRIPLE=aarch64-apple-ios
# Stage helpers before the app's swift-stdlib-tool scans the bundle.
cmake --build "$out/browser" --target AudioServer Compositor Hub ImageDecoder \
    MediaServer RequestServer SystemProbe VideoDecoderServer WebContent WebRTCClient
cmake --build "$out/browser" --target ladybird
python3 Meta/iOS/validate_app.py "$out/browser/bin/LadybirdBrowser.app" --maximum-minimum-os 10.0
