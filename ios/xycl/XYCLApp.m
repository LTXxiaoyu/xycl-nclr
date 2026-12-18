#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import "XYCLWebViewController.h"

@interface XYCLSceneDelegate : UIResponder <UIWindowSceneDelegate>
@property (nonatomic, strong) UIWindow *window;
@end
@implementation XYCLSceneDelegate
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)connectionOptions {
    if (![scene isKindOfClass:UIWindowScene.class]) return;
    NCLRLog(@"scene connected");
    UIWindowScene *windowScene = (UIWindowScene *)scene;
    NCLRThemeLoad();
    self.window = [[UIWindow alloc] initWithWindowScene:windowScene];
    self.window.overrideUserInterfaceStyle = NCLRThemeOverrideStyle();
    NCLRThemeResolveFromTraitCollection(self.window.traitCollection);
    self.window.rootViewController = [[XYCLWebViewController alloc] init];
    self.window.windowLevel = UIWindowLevelNormal;
    [self.window makeKeyAndVisible];
    [[NCLRHardwareInput shared] start];
    dispatch_async(dispatch_get_main_queue(), ^{
        if ([NSUserDefaults.standardUserDefaults boolForKey:@"NCLRNetworkWarmupDone"]) return;
        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"https://nclauncher.top/"]];
        request.timeoutInterval = 3.0;
        NSURLSession *session = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration];
        [[session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            (void)data; (void)response; (void)error;
            [session finishTasksAndInvalidate];
            [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"NCLRNetworkWarmupDone"];
        }] resume];
    });
}
- (void)sceneDidBecomeActive:(UIScene *)scene {
    NCLRRecoverGameAudio(@"returning to the foreground");
}
@end

@interface XYCLApplication : UIApplication
@end
@implementation XYCLApplication
- (void)sendEvent:(UIEvent *)event {
    NCLRHardwareInput *input = NCLRHardwareInput.shared;
    BOOL legacyTouch = NCLRLegacyTouchDispatch();
    if (legacyTouch) {
        NCLRLegacyUIKitDispatchDepth += 1;
        NCLRTouchForwarder *forwarder = input.touchForwarder;
        BOOL logEvent = NO;
        if (NCLRHardwareGameActive && event.type == UIEventTypeTouches) {
            static NSUInteger directEvents, otherEvents;
            for (UITouch *touch in event.allTouches) {
                if (touch.phase != UITouchPhaseBegan) continue;
                NSUInteger *count = touch.type == UITouchTypeDirect ? &directEvents : &otherEvents;
                if (*count >= 16) continue;
                *count += 1;
                logEvent = YES;
                break;
            }
        }
        if (logEvent) NCLRLogLegacyTouchEvent(event, input.touchOverlayWindow, forwarder.gameView.window, @"before UIKit");
        NSSet<UITouch *> *previousTouches = forwarder.preDispatchedTouches;
        [forwarder dispatchLegacyTouchEvent:event];
        [super sendEvent:event];
        if (logEvent) NCLRLogLegacyTouchEvent(event, input.touchOverlayWindow, input.touchForwarder.gameView.window, @"after UIKit");
        forwarder.preDispatchedTouches = previousTouches;
        UITouch *mouseContact = forwarder.mouseContact;
        if (mouseContact && (mouseContact.phase == UITouchPhaseEnded || mouseContact.phase == UITouchPhaseCancelled)) {
            forwarder.mouseContact = nil;
        }
    } else {
        if ([input consumePhoneMouseTouchEvent:event]) return;
        [super sendEvent:event];
    }
    [input handlePointerEvent:event];
    if (legacyTouch) NCLRLegacyUIKitDispatchDepth -= 1;
}
@end

@interface XYCLAppDelegate : UIResponder <UIApplicationDelegate>
@end
@implementation XYCLAppDelegate
- (UIInterfaceOrientationMask)application:(UIApplication *)application supportedInterfaceOrientationsForWindow:(UIWindow *)window {
    return UIInterfaceOrientationMaskLandscape;
}
- (UIInterfaceOrientationMask)supportedInterfaceOrientationsForWindowScene:(UIWindowScene *)windowScene API_AVAILABLE(ios(27.0)) {
    return UIInterfaceOrientationMaskLandscape;
}
- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    NCLRInstallCrashHandlers();
    NSOperatingSystemVersion os = NSProcessInfo.processInfo.operatingSystemVersion;
    NCLRLog(@"xycl build: %@", [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleVersion"]);
    NCLRLog(@"xycl build: input profiles iOS %ld.%ld.%ld (route=%ld)",
            (long)os.majorVersion, (long)os.minorVersion, (long)os.patchVersion,
            (long)NCLRCurrentInputRoute());
    NCLRLog(@"launch iOS %@ model %@", UIDevice.currentDevice.systemVersion, UIDevice.currentDevice.model);
    [NCLRHardwareInput.shared startMouseObservation];
    horizon_ios_set_text_input_hooks(NCLRTextInputBeginHook, NCLRTextInputEndHook);
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(audioSessionInterrupted:)
                                               name:AVAudioSessionInterruptionNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(audioRouteChanged:)
                                               name:AVAudioSessionRouteChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(audioMediaServicesReset:)
                                               name:AVAudioSessionMediaServicesWereResetNotification object:nil];
    if ([NCLRActiveTouchController() isEqualToString:@"touchpad"] &&
        ![NSFileManager.defaultManager fileExistsAtPath:NCLRTouchpadPath()]) {
        NSError *error = nil;
        if (![NCLRReadTouchpadProfile() prepareForGameWithError:&error]) {
            NSLog(@"Unable to create the default touchpad layout: %@", error);
        }
    }
    (void)NCLRInputPreferences.shared;
    return YES;
}
- (void)applicationDidEnterBackground:(UIApplication *)application {
    [[NCLRTextInput shared] end];
}
- (void)application:(UIApplication *)application handleEventsForBackgroundURLSession:(NSString *)identifier completionHandler:(void (^)(void))completionHandler {
    completionHandler();
}
- (void)audioSessionInterrupted:(NSNotification *)note {
    if (!NCLRGameAudioActive) return;
    NSNumber *type = note.userInfo[AVAudioSessionInterruptionTypeKey];
    if (type.unsignedIntegerValue != AVAudioSessionInterruptionTypeEnded) return;
    NCLRRecoverGameAudio(@"the interruption");
}
- (void)audioRouteChanged:(NSNotification *)note {
    if (!NCLRGameAudioActive) return;
    NSNumber *reason = note.userInfo[AVAudioSessionRouteChangeReasonKey];
    if (reason.unsignedIntegerValue != AVAudioSessionRouteChangeReasonOldDeviceUnavailable) return;
    NCLRRecoverGameAudio(@"losing the output route");
}
- (void)audioMediaServicesReset:(NSNotification *)note {
    (void)note;
    if (!NCLRGameAudioActive) return;
    NCLRRecoverGameAudio(@"a media-services reset");
}
@end

int main(int argc, char *argv[]) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, NSStringFromClass(XYCLApplication.class), NSStringFromClass(XYCLAppDelegate.class));
    }
}
