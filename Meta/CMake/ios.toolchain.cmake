# Cross-compile Ladybird for a physical arm64 iOS device. This file is intended
# to be passed as vcpkg's VCPKG_CHAINLOAD_TOOLCHAIN_FILE, or directly as
# CMAKE_TOOLCHAIN_FILE when dependencies are supplied separately.
set(CMAKE_SYSTEM_NAME iOS)
set(CMAKE_SYSTEM_PROCESSOR arm64)
set(CMAKE_OSX_ARCHITECTURES arm64 CACHE STRING "iOS target architectures")
set(CMAKE_OSX_DEPLOYMENT_TARGET 12.0 CACHE STRING "Minimum supported iOS version")

set(LADYBIRD_IOS_SDK "$ENV{LADYBIRD_IOS_SDK}" CACHE PATH "Path to an iPhoneOS SDK")
if (LADYBIRD_IOS_SDK)
    set(CMAKE_OSX_SYSROOT "${LADYBIRD_IOS_SDK}" CACHE PATH "iPhoneOS SDK" FORCE)
elseif (DEFINED ENV{SDKROOT} AND NOT "$ENV{SDKROOT}" STREQUAL "")
    set(CMAKE_OSX_SYSROOT "$ENV{SDKROOT}" CACHE PATH "iPhoneOS SDK" FORCE)
else()
    set(CMAKE_OSX_SYSROOT iphoneos CACHE STRING "iPhoneOS SDK")
endif()

# Dependency feature checks cannot execute target binaries while configuring.
set(CMAKE_TRY_COMPILE_TARGET_TYPE STATIC_LIBRARY)
