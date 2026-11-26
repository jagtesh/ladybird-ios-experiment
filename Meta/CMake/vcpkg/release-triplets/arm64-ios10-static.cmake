# Keep iOS 10 dependencies separate from the iOS 12 build.
include(${CMAKE_CURRENT_LIST_DIR}/arm64-ios-static.cmake)
set(VCPKG_OSX_DEPLOYMENT_TARGET 10.0)
