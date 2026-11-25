#import <UI/iOS/AppDelegate.h>
#import <UI/iOS/BrowserViewController.h>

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
