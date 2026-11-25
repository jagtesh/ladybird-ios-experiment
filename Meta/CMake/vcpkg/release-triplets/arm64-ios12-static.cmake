# Keep target packages built with the 12.4 SDK in a separate ABI namespace.
include(${CMAKE_CURRENT_LIST_DIR}/arm64-ios-static.cmake)
list(APPEND VCPKG_ENV_PASSTHROUGH LADYBIRD_IOS_SDK LADYBIRD_IOS_CXX_HEADERS)
set(VCPKG_OSX_SYSROOT "$ENV{LADYBIRD_IOS_SDK}")
string(APPEND VCPKG_CXX_FLAGS " -isystem \"$ENV{LADYBIRD_IOS_CXX_HEADERS}\"")
