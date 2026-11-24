set(VCPKG_CMAKE_SYSTEM_NAME iOS)
set(VCPKG_TARGET_ARCHITECTURE arm64)
set(VCPKG_OSX_ARCHITECTURES arm64)
set(VCPKG_CRT_LINKAGE dynamic)
set(VCPKG_LIBRARY_LINKAGE static)
set(VCPKG_OSX_DEPLOYMENT_TARGET 12.0)

# The first arm64 iPads implement ARMv8.0 and cannot execute ARMv8.1 LSE
# atomics (casal, ldadd, and friends). Keep every C/C++ dependency at the same
# A7 baseline as Ladybird itself; otherwise libraries such as mimalloc trap
# before main even though the application sources were compiled correctly.
string(APPEND VCPKG_C_FLAGS " -mcpu=apple-a7")
string(APPEND VCPKG_CXX_FLAGS " -mcpu=apple-a7")

if (DEFINED ENV{LADYBIRD_IOS_SDK} AND NOT "$ENV{LADYBIRD_IOS_SDK}" STREQUAL "")
    set(VCPKG_OSX_SYSROOT "$ENV{LADYBIRD_IOS_SDK}")
elseif (DEFINED ENV{SDKROOT} AND NOT "$ENV{SDKROOT}" STREQUAL "")
    set(VCPKG_OSX_SYSROOT "$ENV{SDKROOT}")
else()
    set(VCPKG_OSX_SYSROOT iphoneos)
endif()

include(${CMAKE_CURRENT_LIST_DIR}/base.cmake)
include(${CMAKE_CURRENT_LIST_DIR}/../user-variables.cmake OPTIONAL)
include(${_VCPKG_INSTALLED_DIR}/../build-vcpkg-variables.cmake OPTIONAL)
include(${CMAKE_CURRENT_LIST_DIR}/serialize-tool-acquisition.cmake)
include(${CMAKE_CURRENT_LIST_DIR}/jobserver.cmake)
