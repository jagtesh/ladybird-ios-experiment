#!/bin/bash
# iOS 12 simulators use Intel binaries even on an Apple-silicon host.
set -euo pipefail
repo=$(cd "$(dirname "$0")/../.." && pwd)
cd "$repo"
out="$repo/Build/ios-simulator-x64"
vcpkg="${VCPKG_ROOT:-$repo/Build/vcpkg-release}"
sdk=$(xcrun --sdk iphonesimulator --show-sdk-path)
triplet=x64-ios-simulator-static
host_triplet="$(uname -m)-osx-dynamic"
[[ "$host_triplet" != x86_64-osx-dynamic ]] || host_triplet=x64-osx-dynamic
# Resolve the repo-pinned Rust tools explicitly. Homebrew rustc may be ahead
# of rustup on PATH and cannot see standard libraries installed by rustup.
rustup target add x86_64-apple-ios
rustc=$(rustup which rustc)
cargo=$(rustup which cargo)
mkdir -p "$out"
"$vcpkg/vcpkg" install --triplet "$triplet" --host-triplet "$host_triplet" \
    --overlay-triplets="$repo/Meta/CMake/vcpkg/release-triplets" \
    --x-install-root="$out/dependencies" --x-buildtrees-root="$out/buildtrees" \
    --x-packages-root="$out/packages" --clean-buildtrees-after-build --clean-packages-after-build
cmake -S . -B "$out/browser" -G Ninja \
    -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_SYSTEM_PROCESSOR=x86_64 \
    -DCMAKE_OSX_ARCHITECTURES=x86_64 -DCMAKE_OSX_SYSROOT="$sdk" \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=12.0 -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_TOOLCHAIN_FILE="$vcpkg/scripts/buildsystems/vcpkg.cmake" \
    -DVCPKG_MANIFEST_INSTALL=OFF -DVCPKG_INSTALLED_DIR="$out/dependencies" \
    -DVCPKG_TARGET_TRIPLET="$triplet" -DVCPKG_HOST_TRIPLET="$host_triplet" \
    -DRUST_RUSTC:FILEPATH="$rustc" -DRUST_CARGO:FILEPATH="$cargo" \
    -DRUST_TARGET_TRIPLE=x86_64-apple-ios -DLADYBIRD_BASELINE_CPU_TARGET=ON \
    -DENABLE_JS_JIT=OFF -DLADYBIRD_GENERATE_DSYM=OFF
cmake --build "$out/browser" --target AudioServer Compositor Hub ImageDecoder \
    MediaServer RequestServer SystemProbe VideoDecoderServer WebContent WebRTCClient
cmake --build "$out/browser" --target ladybird
