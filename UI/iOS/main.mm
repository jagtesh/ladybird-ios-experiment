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

        // Ask sites for their lighter legacy-tablet frontend. Large desktop
        // application shells such as Google's depend on web-platform features
        // this early iOS port does not yet render reliably.
        application->set_user_agent_string(MUST(String::from_utf8(
            "Mozilla/5.0 (iPad; CPU OS 12_5_4 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/12.0 Mobile/15E148 Safari/604.1"sv)));

        Ladybird::IOS::keep_application_alive(move(application));
        return UIApplicationMain(arguments.argc, arguments.argv, nil, NSStringFromClass(LadybirdAppDelegate.class));
    }
}
