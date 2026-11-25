#import <UI/iOS/AppDelegate.h>
#import <UI/iOS/BrowserViewController.h>

// The hardware-comparison build uses pre-scene UIKit headers. The simulator
// converter uses the modern-SDK build for its scene-based launch path.
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 130000
API_AVAILABLE(ios(13.0))
@interface LadybirdSimulatorSceneDelegate : UIResponder <UIWindowSceneDelegate>
@property (nonatomic, strong) UIWindow* window;
@end

@implementation LadybirdSimulatorSceneDelegate
- (void)scene:(UIScene*)scene willConnectToSession:(UISceneSession*)session options:(UISceneConnectionOptions*)options
{
    self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene*)scene];
    self.window.rootViewController = [[LadybirdBrowserViewController alloc] init];
    ((LadybirdAppDelegate*)UIApplication.sharedApplication.delegate).window = self.window;
    [self.window makeKeyAndVisible];
}
- (void)sceneDidBecomeActive:(UIScene*)scene
{
    [(LadybirdBrowserViewController*)self.window.rootViewController setApplicationActive:YES];
}
- (void)sceneDidEnterBackground:(UIScene*)scene
{
    [(LadybirdBrowserViewController*)self.window.rootViewController setApplicationActive:NO];
}
@end
#endif
