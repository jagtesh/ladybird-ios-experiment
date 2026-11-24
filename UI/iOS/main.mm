/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <UI/iOS/AppDelegate.h>
#import <TargetConditionals.h>

#if !TARGET_OS_IOS
#    error "The UI/iOS frontend must be compiled for an iOS target"
#endif

#include <LibMain/Main.h>
#include <UI/iOS/IOSApplication.h>

ErrorOr<int> ladybird_main(Main::Arguments arguments)
{
    @autoreleasepool {
        auto application = TRY(Ladybird::IOS::Application::create(arguments));

        // The legacy iOS frontend cannot yet hand a live page's backing stores
        // across a same-tab WebContent process swap reliably. Keep navigations
        // in one renderer until that Mach/IOSurface handoff is implemented.
        // This also avoids the extra renderer memory on older A7 devices.
        auto tab_settings = application->settings().tab_settings();
        tab_settings.tab_processes = WebView::TabProcesses::PerTabWithoutSiteIsolation;
        application->settings().set_tab_settings(move(tab_settings));

        Ladybird::IOS::keep_application_alive(move(application));
        return UIApplicationMain(arguments.argc, arguments.argv, nil, NSStringFromClass(LadybirdAppDelegate.class));
    }
}
