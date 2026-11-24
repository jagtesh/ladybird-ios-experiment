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
        Ladybird::IOS::keep_application_alive(move(application));
        return UIApplicationMain(arguments.argc, arguments.argv, nil, NSStringFromClass(LadybirdAppDelegate.class));
    }
}
