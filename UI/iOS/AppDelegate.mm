/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <UI/iOS/AppDelegate.h>
#import <UI/iOS/BrowserViewController.h>

#include <UI/iOS/IOSApplication.h>

@implementation LadybirdAppDelegate {
    NSTimer* _eventPump;
}

- (void)startEventPump
{
    if (_eventPump)
        return;
    VERIFY(NSThread.isMainThread);
    _eventPump = [NSTimer timerWithTimeInterval:0.005
                                        repeats:YES
                                          block:^(NSTimer*) {
                                              Ladybird::IOS::application().pump_events();
                                          }];
    // Default-mode timers stop while UIKit tracks a pan. IPC and compositor
    // traffic must keep flowing throughout touch tracking.
    [NSRunLoop.mainRunLoop addTimer:_eventPump forMode:NSRunLoopCommonModes];
}

- (BOOL)application:(UIApplication*)application didFinishLaunchingWithOptions:(NSDictionary*)launchOptions
{
    (void)application;
    (void)launchOptions;
    if ([NSBundle.mainBundle objectForInfoDictionaryKey:@"UIApplicationSceneManifest"]) {
        [self startEventPump];
        return YES;
    }
    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    self.window.rootViewController = [[LadybirdBrowserViewController alloc] init];
    [self.window makeKeyAndVisible];

    [self startEventPump];
    return YES;
}

- (void)applicationDidEnterBackground:(UIApplication*)application
{
    (void)application;
    [(LadybirdBrowserViewController*)self.window.rootViewController setApplicationActive:NO];
}

- (void)applicationDidBecomeActive:(UIApplication*)application
{
    (void)application;
    [(LadybirdBrowserViewController*)self.window.rootViewController setApplicationActive:YES];
    [self startEventPump];
}

@end
