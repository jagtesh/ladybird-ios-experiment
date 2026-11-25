string(TOLOWER "${CMAKE_OSX_SYSROOT}" ios_sysroot)
if (ios_sysroot MATCHES "iphonesimulator")
    set(ios_platform iphonesimulator)
    set(ios_bundle_platform iPhoneSimulator)
else()
    set(ios_platform iphoneos)
    set(ios_bundle_platform iPhoneOS)
    set(ios_required_capabilities "<key>UIRequiredDeviceCapabilities</key><array><string>arm64</string></array>")
endif()

configure_file(Info.plist.in "${CMAKE_CURRENT_BINARY_DIR}/Info.plist" @ONLY)

add_executable(ladybird MACOSX_BUNDLE
    Compatibility/Simulator/SceneDelegate.mm
    AppDelegate.mm
    BrowserViewController.mm
    IOSApplication.cpp
    IOSWebView.mm
    main.mm
)

set(LADYBIRD_IOS_APP_ICONS
    Icons/ToolbarBack@2x.png
    Icons/ToolbarForward@2x.png
    Icons/ToolbarNightMode@2x.png
    Icons/ToolbarReload@2x.png
    Icons/ToolbarStartPage@2x.png
    Icons/ToolbarStop@2x.png
    Icons/AppIcon20.png
    Icons/AppIcon20@2x.png
    Icons/AppIcon29.png
    Icons/AppIcon29@2x.png
    Icons/AppIcon40.png
    Icons/AppIcon40@2x.png
    Icons/AppIcon76.png
    Icons/AppIcon76@2x.png
    Icons/AppIcon83.5@2x.png
)
target_sources(ladybird PRIVATE ${LADYBIRD_IOS_APP_ICONS})
set_source_files_properties(${LADYBIRD_IOS_APP_ICONS} PROPERTIES MACOSX_PACKAGE_LOCATION ".")

set_target_properties(ladybird PROPERTIES
    # The resource directory is named "ladybird". Give the executable a
    # distinct name so the two do not collide on case-insensitive APFS.
    OUTPUT_NAME "LadybirdBrowser"
    MACOSX_BUNDLE_BUNDLE_NAME "Ladybird"
    MACOSX_BUNDLE_GUI_IDENTIFIER "org.ladybird.Ladybird"
    MACOSX_BUNDLE_BUNDLE_VERSION "${LADYBIRD_BROWSER_VERSION}"
    MACOSX_BUNDLE_SHORT_VERSION_STRING "${LADYBIRD_BROWSER_VERSION}"
    MACOSX_BUNDLE_INFO_PLIST "${CMAKE_CURRENT_BINARY_DIR}/Info.plist"
    XCODE_ATTRIBUTE_CODE_SIGNING_ALLOWED "NO"
    XCODE_ATTRIBUTE_IPHONEOS_DEPLOYMENT_TARGET "${CMAKE_OSX_DEPLOYMENT_TARGET}"
    XCODE_ATTRIBUTE_TARGETED_DEVICE_FAMILY "2"
)

# The iOS 27 CoreMedia stub deliberately links deployment targets older than
# iOS 12.2 against Apple's Swift 5 compatibility overlays. iOS 12.5.4 does not
# ship that runtime, so embed the exact transitive closure selected by Apple's
# swift-stdlib-tool. Helpers find this directory through their ../Frameworks
# rpath configured by ladybird_sign_helper_process().
set_property(TARGET ladybird APPEND PROPERTY BUILD_RPATH "/usr/lib/swift")
set_property(TARGET ladybird APPEND PROPERTY INSTALL_RPATH "/usr/lib/swift")
set_property(TARGET ladybird APPEND PROPERTY BUILD_RPATH "@executable_path/Frameworks")
set_property(TARGET ladybird APPEND PROPERTY INSTALL_RPATH "@executable_path/Frameworks")

execute_process(
    COMMAND xcrun --find swift-stdlib-tool
    OUTPUT_VARIABLE LADYBIRD_SWIFT_STDLIB_TOOL
    OUTPUT_STRIP_TRAILING_WHITESPACE
    COMMAND_ERROR_IS_FATAL ANY
)
get_filename_component(LADYBIRD_SWIFT_TOOL_BIN_DIR "${LADYBIRD_SWIFT_STDLIB_TOOL}" DIRECTORY)
get_filename_component(LADYBIRD_SWIFT_TOOL_USR_DIR "${LADYBIRD_SWIFT_TOOL_BIN_DIR}" DIRECTORY)
set(LADYBIRD_SWIFT_5_IOS_LIBRARIES "${LADYBIRD_SWIFT_TOOL_USR_DIR}/lib/swift-5.0/${ios_platform}")
if (NOT EXISTS "${LADYBIRD_SWIFT_5_IOS_LIBRARIES}/libswiftCoreMedia.dylib")
    message(FATAL_ERROR "Xcode does not contain the Swift 5 iOS compatibility runtime")
endif()

add_custom_command(TARGET ladybird POST_BUILD
    COMMAND "${CMAKE_COMMAND}" -E rm -rf "$<TARGET_BUNDLE_DIR:ladybird>/Frameworks"
    COMMAND "${CMAKE_COMMAND}" -E make_directory "$<TARGET_BUNDLE_DIR:ladybird>/Frameworks"
    COMMAND "${LADYBIRD_SWIFT_STDLIB_TOOL}"
        --copy
        --scan-folder "$<TARGET_BUNDLE_DIR:ladybird>"
        --platform "${ios_platform}"
        --source-libraries "${LADYBIRD_SWIFT_5_IOS_LIBRARIES}"
        --destination "$<TARGET_BUNDLE_DIR:ladybird>/Frameworks"
    VERBATIM
)

target_include_directories(ladybird PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}")
target_link_libraries(ladybird PRIVATE
    "-framework CoreGraphics"
    "-framework Foundation"
    "-framework QuartzCore"
    "-framework UIKit"
)

set_source_files_properties(
    Compatibility/Simulator/SceneDelegate.mm
    AppDelegate.mm
    BrowserViewController.mm
    IOSWebView.mm
    main.mm
    PROPERTIES COMPILE_FLAGS "-fobjc-arc"
)

# Do not call create_ladybird_bundle() here: its Apple branch performs macOS-only
# iconutil, symlink, Sparkle, and codesign steps. This helper only attaches the
# resource files to the iOS bundle and makes ladybird depend on their copy target.
copy_resources_to_build("$<TARGET_BUNDLE_DIR:ladybird>" ladybird)
