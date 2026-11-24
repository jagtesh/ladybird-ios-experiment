include(${CMAKE_CURRENT_LIST_DIR}/../base-triplets/arm64-ios.cmake)
include(${CMAKE_CURRENT_LIST_DIR}/release.cmake)

# iOS applications cannot load arbitrary dylibs from the host or package tree.
set(VCPKG_LIBRARY_LINKAGE static)
